//
//  ROBMessagesAIResponder.swift
//  Cerebro
//
//  Isolated on-device text and image inference for the Messages bridge.
//  Each chat owns its own state and never shares conversation history.
//

import Foundation

enum ROBMessagesAIResponderError: LocalizedError {
    case busy, rejected, stopped
    var errorDescription: String? {
        switch self {
        case .busy: return "The Messages AI profile is at its isolated-chat limit."
        case .rejected: return "The Messages AI profile rejected the request."
        case .stopped: return "The Messages AI profile stopped before replying."
        }
    }
}

struct ROBMessagesAIStatusSnapshot: Sendable {
    let isConfigured: Bool
    let activeChatCount: Int
    let pendingTurnCount: Int
    let readyChatCount: Int
    let activeProvider: String?
    let lastProvider: String?
    let lastError: String?
}

@MainActor
final class ROBMessagesAIResponder: NSObject {
    typealias Completion = @MainActor (Result<String, Error>) -> Void

    private final class ChatSession {
        struct QueuedTurn: Sendable {
            let prompt: String
            let image: ROBMessagesImageInput?
            let memoryContext: String?
            let contextID: String
        }

        let chatID: String
        var turnsByContextID: [String: QueuedTurn] = [:]
        var pendingContextIDs: Set<String> = []
        var localQueue: [String] = []
        var localInFlightContextID: String?
        var localHistory: [ROBIsolatedLocalTextTurn] = []
        var lastUsed = Date()

        init(chatID: String) {
            self.chatID = chatID
        }
    }

    private static let maximumChatSessions = 4
    private static let maximumLocalHistoryTurns = 12
    private static let maximumLocalHistoryCharacters = 8_000
    private static let maximumMemoryContextCharacters = 8_000
    private var sessionsByChatID: [String: ChatSession] = [:]
    private var completionByContextID: [String: Completion] = [:]
    private var chatIDByContextID: [String: String] = [:]
    private var localTasks: [String: Task<Void, Never>] = [:]
    private var lastProvider: String?
    private(set) var lastError: String?

    func submit(
        prompt: String,
        image: ROBMessagesImageInput? = nil,
        memoryContext: String? = nil,
        chatID: String,
        contextID: String,
        completion: @escaping Completion
    ) {
        let trimmedPrompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPrompt.isEmpty, !chatID.isEmpty, contextID.hasPrefix("messages:") else {
            completion(.failure(ROBMessagesAIResponderError.rejected))
            return
        }
        guard completionByContextID[contextID] == nil else {
            completion(.failure(ROBMessagesAIResponderError.rejected))
            return
        }
        guard let session = session(for: chatID) else {
            lastError = ROBMessagesAIResponderError.busy.localizedDescription
            completion(.failure(ROBMessagesAIResponderError.busy))
            return
        }

        let turn = ChatSession.QueuedTurn(
            prompt: trimmedPrompt,
            image: image,
            memoryContext: boundedMemoryContext(memoryContext),
            contextID: contextID
        )
        completionByContextID[contextID] = completion
        chatIDByContextID[contextID] = chatID
        session.turnsByContextID[contextID] = turn
        session.pendingContextIDs.insert(contextID)
        session.lastUsed = Date()

        session.localQueue.append(contextID)
        drainLocalQueue(for: session)
    }

    func shutdown() {
        for task in localTasks.values { task.cancel() }
        localTasks.removeAll()
        let completions = Array(completionByContextID.values)
        completionByContextID.removeAll()
        chatIDByContextID.removeAll()
        sessionsByChatID.removeAll()
        for completion in completions { completion(.failure(ROBMessagesAIResponderError.stopped)) }
    }

    func statusSnapshot() -> ROBMessagesAIStatusSnapshot {
        let available = ROBIsolatedLocalTextProvider.isAvailable
        return ROBMessagesAIStatusSnapshot(
            isConfigured: available,
            activeChatCount: sessionsByChatID.count,
            pendingTurnCount: completionByContextID.count,
            readyChatCount: available ? sessionsByChatID.count : 0,
            activeProvider: completionByContextID.isEmpty ? nil : "On-device local",
            lastProvider: lastProvider,
            lastError: lastError
        )
    }

    private func session(for chatID: String) -> ChatSession? {
        if let session = sessionsByChatID[chatID] { return session }
        if sessionsByChatID.count >= Self.maximumChatSessions {
            let evictable = sessionsByChatID.values
                .filter { $0.pendingContextIDs.isEmpty }
                .min { $0.lastUsed < $1.lastUsed }
            guard let evictable else { return nil }
            sessionsByChatID.removeValue(forKey: evictable.chatID)
        }

        let session = ChatSession(chatID: chatID)
        sessionsByChatID[chatID] = session
        return session
    }

    private func boundedMemoryContext(_ value: String?) -> String? {
        guard let value else { return nil }
        return ROBIsolatedLocalTextProvider.boundedText(
            value,
            maximum: Self.maximumMemoryContextCharacters
        )
    }

    private func drainLocalQueue(for session: ChatSession) {
        guard session.localInFlightContextID == nil else { return }
        while !session.localQueue.isEmpty {
            let contextID = session.localQueue.removeFirst()
            guard completionByContextID[contextID] != nil,
                  let turn = session.turnsByContextID[contextID] else {
                continue
            }

            session.localInFlightContextID = contextID
            let history = session.localHistory
            localTasks[contextID] = Task { @MainActor [weak self] in
                let result: Result<String, Error>
                do {
                    if let image = turn.image {
                        result = .success(try await ROBIsolatedLocalVisionProvider.respond(
                            prompt: turn.prompt,
                            image: image,
                            history: history,
                            memoryContext: turn.memoryContext
                        ))
                    } else {
                        result = .success(try await ROBIsolatedLocalTextProvider.respond(
                            prompt: turn.prompt,
                            history: history,
                            memoryContext: turn.memoryContext
                        ))
                    }
                } catch {
                    result = .failure(error)
                }
                guard !Task.isCancelled else { return }
                self?.completeLocalTurn(contextID: contextID, result: result)
            }
            return
        }
    }

    private func completeLocalTurn(
        contextID: String,
        result: Result<String, Error>
    ) {
        localTasks.removeValue(forKey: contextID)
        guard let chatID = chatIDByContextID[contextID],
              let session = sessionsByChatID[chatID] else {
            return
        }
        if session.localInFlightContextID == contextID {
            session.localInFlightContextID = nil
        }

        switch result {
        case .success(let reply):
            if let turn = session.turnsByContextID[contextID] {
                appendHistory(prompt: turn.prompt, reply: reply, to: session)
            }
            lastProvider = "On-device local"
            finish(contextID: contextID, result: .success(reply))
        case .failure(let localError):
            finish(contextID: contextID, result: .failure(localError))
        }

        if sessionsByChatID[chatID] === session {
            drainLocalQueue(for: session)
        }
    }

    private func appendHistory(prompt: String, reply: String, to session: ChatSession) {
        session.localHistory.append(.init(role: .user, text: prompt))
        session.localHistory.append(.init(role: .assistant, text: reply))
        while session.localHistory.count > Self.maximumLocalHistoryTurns ||
                session.localHistory.reduce(0, { $0 + $1.text.count }) >
                    Self.maximumLocalHistoryCharacters {
            session.localHistory.removeFirst(min(2, session.localHistory.count))
        }
    }

    private func finish(contextID: String, result: Result<String, Error>) {
        guard let completion = completionByContextID.removeValue(forKey: contextID) else {
            return
        }
        localTasks.removeValue(forKey: contextID)?.cancel()
        if let chatID = chatIDByContextID.removeValue(forKey: contextID),
           let session = sessionsByChatID[chatID] {
            session.pendingContextIDs.remove(contextID)
            session.turnsByContextID.removeValue(forKey: contextID)
            session.localQueue.removeAll { $0 == contextID }
            if session.localInFlightContextID == contextID {
                session.localInFlightContextID = nil
            }
            session.lastUsed = Date()
        }
        if case .failure(let error) = result {
            lastError = error.localizedDescription
        } else {
            lastError = nil
        }
        completion(result)
    }
}
