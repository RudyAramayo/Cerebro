import Foundation
import SQLite3

private let FixtureSQLiteTransient = unsafeBitCast(
    -1,
    to: sqlite3_destructor_type.self
)

private enum ProductionFixtureFailure: Error, CustomStringConvertible {
    case failed(String)

    var description: String {
        switch self {
        case .failed(let message): return message
        }
    }
}

private extension Result {
    var fixtureIsSuccess: Bool {
        if case .success = self { return true }
        return false
    }

    var fixtureIsFailure: Bool {
        if case .failure = self { return true }
        return false
    }
}

// Test double compiled in place of Cerebro/ROBMessagesAIResponder.swift. This
// lets the real bridge and inbox run without opening Gemini or Messages.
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

    struct Submission {
        let prompt: String
        let image: ROBMessagesImageInput?
        let memoryContext: String?
        let chatID: String
        let contextID: String
    }

    private(set) var submissions: [Submission] = []
    private(set) var shutdownCount = 0
    private var completions: [String: Completion] = [:]

    override init() {
        super.init()
    }

    func submit(
        prompt: String,
        image: ROBMessagesImageInput? = nil,
        memoryContext: String? = nil,
        chatID: String,
        contextID: String,
        completion: @escaping Completion
    ) {
        submissions.append(.init(
            prompt: prompt,
            image: image,
            memoryContext: memoryContext,
            chatID: chatID,
            contextID: contextID
        ))
        completions[contextID] = completion
    }

    func shutdown() {
        shutdownCount += 1
        let pending = completions.values
        completions.removeAll()
        for completion in pending {
            completion(.failure(ProductionFixtureFailure.failed("Fixture AI stopped")))
        }
    }

    func statusSnapshot() -> ROBMessagesAIStatusSnapshot {
        ROBMessagesAIStatusSnapshot(
            isConfigured: true,
            activeChatCount: Set(submissions.map(\.chatID)).count,
            pendingTurnCount: completions.count,
            readyChatCount: Set(submissions.map(\.chatID)).count,
            activeProvider: nil,
            lastProvider: nil,
            lastError: nil
        )
    }

    @discardableResult
    func complete(contextID: String, response: String) -> Bool {
        guard let completion = completions.removeValue(forKey: contextID) else {
            return false
        }
        completion(.success(response))
        return true
    }
}

private final class FixtureTranscriptStore: ROBMessagesTranscriptStoring, @unchecked Sendable {
    struct OperatorReply {
        let contextID: String
        let scope: ROBMessagesTranscriptScope
        let text: String
        let deliveryStatus: String
        let deliveryError: String?
    }

    private let lock = NSLock()
    private var inboundContextIDs: [String] = []
    private var replyContextIDs: [String] = []
    private var deliveredContextIDs: [String] = []
    private var cancelledContextIDs: [String] = []
    private var operatorReplies: [OperatorReply] = []
    private var rejectsReplies = false
    var suppliedMemory = "Same-sender fixture memory: favorite constellation is Orion."

    func recordInbound(
        contextID: String,
        messageGUID: String,
        scope: ROBMessagesTranscriptScope,
        text: String,
        hasImage: Bool,
        receivedAt: Date
    ) throws {
        lock.lock()
        inboundContextIDs.append(contextID)
        lock.unlock()
    }

    func memoryContext(
        scope: ROBMessagesTranscriptScope,
        query: String,
        excludingContextID: String
    ) throws -> String? {
        suppliedMemory
    }

    func recordReply(contextID: String, text: String, createdAt: Date) throws {
        lock.lock()
        if rejectsReplies {
            lock.unlock()
            throw ROBMessagesTranscriptError.database("Fixture reply write rejected")
        }
        replyContextIDs.append(contextID)
        lock.unlock()
    }

    func markDelivered(contextID: String, at date: Date) throws {
        lock.lock()
        deliveredContextIDs.append(contextID)
        lock.unlock()
    }

    func markFailed(contextID: String, error: String, at date: Date) throws {}

    func markCancelled(contextIDs: [String], at date: Date) throws {
        lock.lock()
        cancelledContextIDs.append(contentsOf: contextIDs)
        lock.unlock()
    }

    func recordOperatorReply(
        contextID: String,
        scope: ROBMessagesTranscriptScope,
        text: String,
        createdAt: Date,
        deliveryStatus: String,
        deliveryError: String?
    ) throws {
        lock.lock()
        operatorReplies.append(.init(
            contextID: contextID,
            scope: scope,
            text: text,
            deliveryStatus: deliveryStatus,
            deliveryError: deliveryError
        ))
        lock.unlock()
    }

    func statistics() throws -> ROBMessagesTranscriptStatistics {
        lock.lock()
        defer { lock.unlock() }
        return .init(
            transactionCount: inboundContextIDs.count,
            deliveredCount: deliveredContextIDs.count
        )
    }

    func exportDecryptedJSON(to url: URL) throws {}
    func deleteAll() throws {}

    func recordedInbound(_ contextID: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return inboundContextIDs.contains(contextID)
    }

    func recordedReply(_ contextID: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return replyContextIDs.contains(contextID)
    }

    func markedDelivered(_ contextID: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return deliveredContextIDs.contains(contextID)
    }

    func setRejectsReplies(_ value: Bool) {
        lock.lock()
        rejectsReplies = value
        lock.unlock()
    }

    func operatorReplySnapshot() -> [OperatorReply] {
        lock.lock()
        defer { lock.unlock() }
        return operatorReplies
    }
}

private final class FixtureAutomationProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var calls: [Bool] = []
    private let answer: @Sendable (Int) -> String?

    init(answer: @escaping @Sendable (Int) -> String? = { _ in nil }) {
        self.answer = answer
    }

    func check(_ askUserIfNeeded: Bool) -> String? {
        let number = lock.withLock {
            calls.append(askUserIfNeeded)
            return calls.count
        }
        precondition(!Thread.isMainThread, "Messages startup queried Apple Events on the main thread")
        return answer(number)
    }

    var prompts: [Bool] { lock.withLock { calls } }
}

private final class FixtureReplySender: ROBMessagesReplySending, @unchecked Sendable {
    struct Reply: Equatable {
        let text: String
        let chatID: String
        let account: String
        let originatingAccountAliases: [String]
        let expectedSender: String
    }

    private let lock = NSLock()
    private var replies: [Reply] = []
    private let beforeSend: (@Sendable (Reply) throws -> Void)?

    init(beforeSend: (@Sendable (Reply) throws -> Void)? = nil) {
        self.beforeSend = beforeSend
    }

    func send(
        text: String,
        toChat chatID: String,
        account: String,
        originatingAccountAliases: [String],
        expectedSender: String
    ) throws {
        let reply = Reply(
            text: text, chatID: chatID, account: account,
            originatingAccountAliases: originatingAccountAliases, expectedSender: expectedSender
        )
        try beforeSend?(reply)
        lock.lock()
        replies.append(reply)
        lock.unlock()
    }

    func snapshot() -> [Reply] {
        lock.lock()
        defer { lock.unlock() }
        return replies
    }
}

private final class FixtureAdministratorCommandExecutor:
    ROBMessagesAdministratorCommandExecuting, @unchecked Sendable {
    private let lock = NSLock()
    private var scripts: [String] = []
    private let beforeExecute: (@Sendable (String) throws -> Void)?

    init(beforeExecute: (@Sendable (String) throws -> Void)? = nil) {
        self.beforeExecute = beforeExecute
    }

    func execute(script: String) throws {
        lock.lock()
        scripts.append(script)
        lock.unlock()
        try beforeExecute?(script)
    }

    func snapshot() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return scripts
    }
}

private final class FixtureImageLoader: ROBMessagesImageLoading, @unchecked Sendable {
    private let lock = NSLock()
    private var attachments: [ROBMessagesInboundAttachment] = []

    func loadImage(_ attachment: ROBMessagesInboundAttachment) throws -> ROBMessagesImageInput {
        lock.lock()
        attachments.append(attachment)
        lock.unlock()
        return ROBMessagesImageInput(
            jpegData: Data([0xFF, 0xD8, 0xFF, 0xD9]),
            pixelWidth: 640,
            pixelHeight: 480
        )
    }

    func snapshot() -> [ROBMessagesInboundAttachment] {
        lock.lock()
        defer { lock.unlock() }
        return attachments
    }
}

private final class FixtureMessagesDatabase {
    let url: URL
    private let directoryURL: URL
    private var database: OpaquePointer?

    init() throws {
        directoryURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("ROBMessagesBridgeFixture-\(UUID().uuidString)", isDirectory: true)
        url = directoryURL.appendingPathComponent("chat.db")
        try FileManager.default.createDirectory(
            at: directoryURL,
            withIntermediateDirectories: true
        )
        guard sqlite3_open(url.path, &database) == SQLITE_OK else {
            throw ProductionFixtureFailure.failed("Could not create the synthetic chat.db")
        }
        sqlite3_busy_timeout(database, 2_000)
        try execute("PRAGMA journal_mode = WAL;")
        try execute("""
        CREATE TABLE message (
            ROWID INTEGER PRIMARY KEY AUTOINCREMENT,
            guid TEXT,
            text TEXT,
            attributedBody BLOB,
            handle_id INTEGER,
            is_from_me INTEGER DEFAULT 0,
            date INTEGER,
            account TEXT,
            destination_caller_id TEXT,
            associated_message_guid TEXT,
            item_type INTEGER DEFAULT 0,
            group_action_type INTEGER DEFAULT 0
        );
        CREATE TABLE chat (
            ROWID INTEGER PRIMARY KEY AUTOINCREMENT,
            guid TEXT,
            account_id TEXT,
            last_addressed_handle TEXT
        );
        CREATE TABLE handle (
            ROWID INTEGER PRIMARY KEY AUTOINCREMENT,
            id TEXT
        );
        CREATE TABLE attachment (
            ROWID INTEGER PRIMARY KEY,
            filename TEXT,
            mime_type TEXT,
            uti TEXT,
            total_bytes INTEGER,
            is_sticker INTEGER DEFAULT 0
        );
        CREATE TABLE chat_message_join (chat_id INTEGER, message_id INTEGER);
        CREATE TABLE chat_handle_join (chat_id INTEGER, handle_id INTEGER);
        CREATE TABLE message_attachment_join (message_id INTEGER, attachment_id INTEGER);
        """)
    }

    deinit {
        if let database {
            sqlite3_close(database)
        }
        try? FileManager.default.removeItem(at: directoryURL)
    }

    func addHandle(_ identifier: String) throws -> Int64 {
        try execute("INSERT INTO handle (id) VALUES (?)", values: [.text(identifier)])
        return sqlite3_last_insert_rowid(database)
    }

    func addChat(guid: String, account: String, participants: [Int64]) throws -> Int64 {
        try execute(
            "INSERT INTO chat (guid, account_id, last_addressed_handle) VALUES (?, ?, ?)",
            values: [.text(guid), .text("opaque-account-id"), .text(account)]
        )
        let rowID = sqlite3_last_insert_rowid(database)
        for participant in participants {
            try execute(
                "INSERT INTO chat_handle_join (chat_id, handle_id) VALUES (?, ?)",
                values: [.integer(rowID), .integer(participant)]
            )
        }
        return rowID
    }

    @discardableResult
    func addMessage(
        guid: String,
        text: String?,
        senderHandleRowID: Int64,
        chatRowID: Int64,
        account: String,
        isFromMe: Bool = false,
        attributedBody: Data? = nil,
        date: Date? = Date()
    ) throws -> Int64 {
        let messagesDate = date.map {
            Value.integer(Int64($0.timeIntervalSinceReferenceDate * 1_000_000_000))
        } ?? .null
        try execute(
            """
            INSERT INTO message
                (guid, text, attributedBody, handle_id, is_from_me, date, account,
                 destination_caller_id, associated_message_guid, item_type, group_action_type)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, '', 0, 0)
            """,
            values: [
                .text(guid),
                text.map(Value.text) ?? .null,
                attributedBody.map(Value.blob) ?? .null,
                .integer(senderHandleRowID),
                .integer(isFromMe ? 1 : 0),
                messagesDate,
                .text(account),
                .text(account),
            ]
        )
        let rowID = sqlite3_last_insert_rowid(database)
        try execute(
            "INSERT INTO chat_message_join (chat_id, message_id) VALUES (?, ?)",
            values: [.integer(chatRowID), .integer(rowID)]
        )
        return rowID
    }

    func addAttachment(
        to messageRowID: Int64,
        attachmentID: Int64 = 1,
        filename: String = "/fixture/Messages/Attachments/image.jpg",
        mimeType: String = "image/jpeg",
        uti: String = "public.jpeg",
        byteCount: Int64 = 128,
        isSticker: Bool = false
    ) throws {
        try execute(
            "INSERT OR REPLACE INTO attachment (ROWID, filename, mime_type, uti, total_bytes, is_sticker) VALUES (?, ?, ?, ?, ?, ?)",
            values: [
                .integer(attachmentID),
                .text(filename),
                .text(mimeType),
                .text(uti),
                .integer(byteCount),
                .integer(isSticker ? 1 : 0),
            ]
        )
        try execute(
            "INSERT INTO message_attachment_join (message_id, attachment_id) VALUES (?, ?)",
            values: [.integer(messageRowID), .integer(attachmentID)]
        )
    }

    func joinMessage(_ messageRowID: Int64, toChat chatRowID: Int64) throws {
        try execute(
            "INSERT INTO chat_message_join (chat_id, message_id) VALUES (?, ?)",
            values: [.integer(chatRowID), .integer(messageRowID)]
        )
    }

    private enum Value {
        case text(String)
        case integer(Int64)
        case blob(Data)
        case null
    }

    private func execute(_ sql: String, values: [Value] = []) throws {
        guard let database else {
            throw ProductionFixtureFailure.failed("Synthetic chat.db was closed")
        }
        if values.isEmpty {
            var errorMessage: UnsafeMutablePointer<CChar>?
            let result = sqlite3_exec(database, sql, nil, nil, &errorMessage)
            defer { sqlite3_free(errorMessage) }
            guard result == SQLITE_OK else {
                let detail = errorMessage.map { String(cString: $0) } ?? "unknown SQLite error"
                throw ProductionFixtureFailure.failed(detail)
            }
            return
        }

        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK,
              let statement else {
            throw ProductionFixtureFailure.failed(String(cString: sqlite3_errmsg(database)))
        }
        defer { sqlite3_finalize(statement) }
        for (offset, value) in values.enumerated() {
            let index = Int32(offset + 1)
            switch value {
            case .text(let string):
                let utf8 = Data(string.utf8)
                _ = utf8.withUnsafeBytes { bytes in
                    sqlite3_bind_text(
                        statement,
                        index,
                        bytes.bindMemory(to: CChar.self).baseAddress,
                        Int32(bytes.count),
                        FixtureSQLiteTransient
                    )
                }
            case .integer(let integer):
                sqlite3_bind_int64(statement, index, integer)
            case .blob(let data):
                _ = data.withUnsafeBytes { bytes in
                    sqlite3_bind_blob(
                        statement,
                        index,
                        bytes.baseAddress,
                        Int32(bytes.count),
                        FixtureSQLiteTransient
                    )
                }
            case .null:
                sqlite3_bind_null(statement, index)
            }
        }
        guard sqlite3_step(statement) == SQLITE_DONE else {
            throw ProductionFixtureFailure.failed(String(cString: sqlite3_errmsg(database)))
        }
    }
}

@main
@MainActor
private struct ROBMessagesBridgeProductionFixtureTests {
    private static let account = "rob@orbitusrobotics.com"
    private static let defaultsKeys = [
        "ROBMessagesBridgeEnabled",
        "ROBMessagesBridgeReceivingAccount",
        "ROBMessagesBridgeAllowedSenders",
        "ROBMessagesBridgeAllowAllSenders",
        "ROBMessagesBridgeAllowsImages",
        "ROBMessagesBridgeAllowsGeminiImages",
        "ROBMessagesBridgeArchivesTranscripts",
        "ROBMessagesBridgeLastMessageRowID",
        "ROBMessagesBridgeRecentMessageGUIDs",
        "ROBMessagesBridgeAdministratorCommandsV1",
        "ROBMessagesBridgeAdministratorCommandsV2",
        "ROBMessagesBridgeAdministratorCommandsV3",
    ]

    static func main() async throws {
        try expect(
            Bundle.main.bundleIdentifier != "com.orbitusrobotics.Cerebro",
            "The fixture must run as its standalone test executable, not inside Cerebro"
        )
        try testAttributedBodyDecoder()
        try testAttributedBodyInboxSelection()
        try testBoundedImageLoader()
        try expect(
            ROBMessagesBridgeConfiguration.canonicalHandle("+1 (925) 323-8322")
                == "+19253238322",
            "Formatted E.164 sender handles are not canonicalized"
        )
        try testAdministratorCommandConfiguration()
        try await testSleepAdministratorCommand()
        resetFixtureDefaults()
        defer { resetFixtureDefaults() }

        let database = try FixtureMessagesDatabase()
        let owner = try database.addHandle("owner@example.com")
        let trustedFriend = try database.addHandle("friend@example.com")
        let outsider = try database.addHandle("outsider@example.com")
        let localAccountHandle = try database.addHandle(account)
        let messagesAdministrator = try database.addHandle("mkierie@gmail.com")
        let chatA = try database.addChat(
            guid: "fixture-chat-A",
            account: account,
            participants: [owner]
        )
        let chatB = try database.addChat(
            guid: "fixture-chat-B",
            account: account,
            participants: [trustedFriend]
        )
        let outsiderChat = try database.addChat(
            guid: "fixture-outsider-chat",
            account: account,
            participants: [outsider]
        )
        let wrongAccountChat = try database.addChat(
            guid: "fixture-wrong-account-chat",
            account: "other@example.com",
            participants: [owner]
        )
        let groupChat = try database.addChat(
            guid: "fixture-group-chat",
            account: account,
            participants: [owner, trustedFriend]
        )
        let selfHandleChat = try database.addChat(
            guid: "fixture-self-handle-chat",
            account: account,
            participants: [localAccountHandle]
        )
        let administratorChat = try database.addChat(
            guid: "fixture-administrator-chat",
            account: account,
            participants: [messagesAdministrator]
        )
        let historicalRowID = try database.addMessage(
            guid: "historical-guid",
            text: "Do not replay history",
            senderHandleRowID: owner,
            chatRowID: chatA,
            account: account
        )

        ROBMessagesBridge.setConfiguredAccountIdentifier(account)
        ROBMessagesBridge.setConfiguredAllowedSendersText(
            "owner@example.com\nfriend@example.com"
        )
        ROBMessagesBridge.setConfiguredEnabled(true)

        let ai = ROBMessagesAIResponder()
        let replies = FixtureReplySender()
        let administratorCommandExecutor = FixtureAdministratorCommandExecutor()
        let imageLoader = FixtureImageLoader()
        let transcriptStore = FixtureTranscriptStore()
        let inbox = ROBMessagesSQLiteInbox(databaseURL: database.url)
        let automationProbe = FixtureAutomationProbe()
        let bridge = ROBMessagesBridge(
            inbox: inbox,
            imageLoader: imageLoader,
            transcriptStore: transcriptStore,
            replySender: replies,
            administratorCommandExecutor: administratorCommandExecutor,
            aiResponder: ai,
            automationPermissionCheck: { automationProbe.check($0) }
        )
        bridge.start()
        defer { bridge.stop() }

        try await waitUntil("The production bridge did not seed its first-start cursor") {
            bridge.statusSnapshot().state == "listening"
        }
        let listeningStatus = bridge.statusSnapshot()
        try expect(
            automationProbe.prompts == [false],
            "Bridge initialization did not perform one non-prompting Automation check"
        )
        try expect(!listeningStatus.allowAllSenders, "Restricted mode was reported as public")
        try expect(listeningStatus.activeAIProvider == nil, "A fixture AI provider was reported active")
        try expect(listeningStatus.lastAIProvider == nil, "A fixture AI provider was reported as last")
        try expect(listeningStatus.lastAIError == nil, "A fixture AI error was reported")
        try expect(listeningStatus.lastDeliveryError == nil, "A fixture delivery error was reported")
        try expect(
            ROBMessagesReplyError.failed("Originating chat participant changed\n")
                .diagnosticDescription == "Originating chat participant changed",
            "Messages delivery diagnostics were not flattened safely"
        )
        try expect(
            ai.submissions.isEmpty,
            "First startup replayed an existing Messages history row into the AI"
        )
        try expect(
            UserDefaults.standard.object(forKey: "ROBMessagesBridgeLastMessageRowID") as? Int64
                == historicalRowID,
            "The production bridge did not persist the initial high-water row"
        )

        let validARow = try database.addMessage(
            guid: "valid-A-guid",
            text: "Question A",
            senderHandleRowID: owner,
            chatRowID: chatA,
            account: account
        )
        _ = try database.addMessage(
            guid: "valid-B-guid",
            text: "Question B",
            senderHandleRowID: trustedFriend,
            chatRowID: chatB,
            account: account
        )
        _ = try database.addMessage(
            guid: "wrong-account-guid",
            text: "Wrong account",
            senderHandleRowID: owner,
            chatRowID: wrongAccountChat,
            account: "other@example.com"
        )
        _ = try database.addMessage(
            guid: "unapproved-sender-guid",
            text: "Unapproved sender",
            senderHandleRowID: outsider,
            chatRowID: outsiderChat,
            account: account
        )
        _ = try database.addMessage(
            guid: "group-guid",
            text: "Group message",
            senderHandleRowID: owner,
            chatRowID: groupChat,
            account: account
        )
        _ = try database.addMessage(
            guid: "outbound-guid",
            text: "Outbound echo",
            senderHandleRowID: owner,
            chatRowID: chatA,
            account: account,
            isFromMe: true
        )
        _ = try database.addMessage(
            guid: "self-handle-guid",
            text: "Local account must not become a remote sender",
            senderHandleRowID: localAccountHandle,
            chatRowID: selfHandleChat,
            account: account
        )

        let policyBatch = try inbox.messages(after: historicalRowID, limit: 100)
        let policyConfiguration = ROBMessagesBridgeConfiguration(
            enabled: true,
            receivingAccount: account,
            allowedSenders: ["owner@example.com", "friend@example.com"],
            allowAllSenders: false
        )
        let rejectionByGUID = Dictionary(uniqueKeysWithValues: policyBatch.messages.map {
            (
                $0.guid,
                ROBMessagesBridgePolicy.rejection(
                    for: $0,
                    configuration: policyConfiguration,
                    now: Date(),
                    seenGUIDs: []
                )
            )
        })
        try expect(rejectionByGUID["valid-A-guid"]! == nil, "A valid account/sender row was rejected")
        try expect(rejectionByGUID["valid-B-guid"]! == nil, "The second approved chat was rejected")
        try expect(
            rejectionByGUID["wrong-account-guid"]! == .wrongAccount,
            "A row for a different receiving account passed policy"
        )
        try expect(
            rejectionByGUID["unapproved-sender-guid"]! == .senderNotAllowed,
            "An unapproved sender passed policy"
        )
        try expect(
            rejectionByGUID["group-guid"]! == .groupChat,
            "A group chat passed the one-to-one policy"
        )
        try expect(
            rejectionByGUID["outbound-guid"]! == .outboundOrSelf,
            "An outgoing echo passed the inbound policy"
        )
        try expect(
            rejectionByGUID["self-handle-guid"]! == .outboundOrSelf,
            "The local receiving account was conflated with a remote sender"
        )

        let senderModeCases: [(
            name: String,
            configuration: ROBMessagesBridgeConfiguration,
            outsiderRejection: ROBMessagesMessageRejection?
        )] = [
            (
                "restricted",
                ROBMessagesBridgeConfiguration(
                    enabled: true,
                    receivingAccount: account,
                    allowedSenders: ["owner@example.com", "friend@example.com"],
                    allowAllSenders: false
                ),
                .senderNotAllowed
            ),
            (
                "public",
                ROBMessagesBridgeConfiguration(
                    enabled: true,
                    receivingAccount: account,
                    allowedSenders: [],
                    allowAllSenders: true
                ),
                nil
            ),
        ]
        for senderMode in senderModeCases {
            func rejection(_ guid: String) -> ROBMessagesMessageRejection? {
                guard let message = policyBatch.messages.first(where: { $0.guid == guid }) else {
                    return .duplicate
                }
                return ROBMessagesBridgePolicy.rejection(
                    for: message,
                    configuration: senderMode.configuration,
                    now: Date(),
                    seenGUIDs: []
                )
            }
            try expect(
                rejection("unapproved-sender-guid") == senderMode.outsiderRejection,
                "\(senderMode.name) sender policy produced the wrong outsider disposition"
            )
            try expect(
                rejection("wrong-account-guid") == .wrongAccount,
                "\(senderMode.name) mode bypassed receiving-account isolation"
            )
            try expect(
                rejection("self-handle-guid") == .outboundOrSelf,
                "\(senderMode.name) mode accepted the local account as a remote sender"
            )
        }

        bridge.reloadConfiguration()
        try await waitUntil("The production bridge did not submit both approved rows") {
            ai.submissions.count == 2
        }
        try expect(
            Set(ai.submissions.map(\.prompt)) == ["Question A", "Question B"],
            "A rejected account, sender, group, or outbound row reached the AI"
        )
        try expect(
            ai.submissions.allSatisfy { $0.contextID.hasPrefix("messages:") },
            "A production Messages request lost its protected context prefix"
        )

        let submissionByPrompt = Dictionary(
            uniqueKeysWithValues: ai.submissions.map { ($0.prompt, $0) }
        )
        let requestA = try require(submissionByPrompt["Question A"], "Missing request A")
        let requestB = try require(submissionByPrompt["Question B"], "Missing request B")
        try expect(
            ai.complete(contextID: requestB.contextID, response: "Answer B"),
            "Could not finish fixture request B"
        )
        try await waitUntil("Reply B was not sent") { replies.snapshot().count == 1 }
        try expect(
            ai.complete(contextID: requestA.contextID, response: "Answer A"),
            "Could not finish fixture request A"
        )
        try await waitUntil("Reply A was not sent") { replies.snapshot().count == 2 }
        try expect(
            replies.snapshot() == [
                .init(
                    text: "Answer B",
                    chatID: "fixture-chat-B",
                    account: account,
                    originatingAccountAliases: [account, "opaque-account-id"],
                    expectedSender: "friend@example.com"
                ),
                .init(
                    text: "Answer A",
                    chatID: "fixture-chat-A",
                    account: account,
                    originatingAccountAliases: [account, "opaque-account-id"],
                    expectedSender: "owner@example.com"
                ),
            ],
            "Concurrent production replies crossed chats, accounts, or expected participants"
        )

        _ = try database.addMessage(
            guid: "administrator-shutdown-guid",
            text: "Shutdown",
            senderHandleRowID: messagesAdministrator,
            chatRowID: administratorChat,
            account: account
        )
        _ = try database.addMessage(
            guid: "administrator-premature-confirmation-guid",
            text: "YES",
            senderHandleRowID: messagesAdministrator,
            chatRowID: administratorChat,
            account: account
        )
        bridge.reloadConfiguration()
        try await waitUntil("The Shutdown confirmation question was not sent") {
            replies.snapshot().count == 3
        }
        let confirmationReply = try require(
            replies.snapshot().last,
            "The administrator confirmation reply was missing"
        )
        try expect(
            confirmationReply == .init(
                text: ROBMessagesAdministratorCommand.shutdown.confirmationPrompt,
                chatID: "fixture-administrator-chat",
                account: account,
                originatingAccountAliases: [account, "opaque-account-id"],
                expectedSender: "mkierie@gmail.com"
            ),
            "The administrator confirmation was not correlated to its exact sender and chat"
        )
        try expect(
            administratorCommandExecutor.snapshot().isEmpty,
            "A confirmation already queued before ROB's question executed a command"
        )
        try expect(
            ai.submissions.count == 2,
            "The Shutdown trigger or its premature confirmation reached the AI"
        )

        _ = try database.addMessage(
            guid: "administrator-confirmation-guid",
            text: "yes",
            senderHandleRowID: messagesAdministrator,
            chatRowID: administratorChat,
            account: account
        )
        try await waitUntil(
            "The confirmed Shutdown script was not executed",
            attempts: 2_000
        ) {
            administratorCommandExecutor.snapshot().count == 1
        }
        try expect(
            administratorCommandExecutor.snapshot() == [
                ROBMessagesAdministratorCommand.shutdown.script
            ],
            "The confirmed administrator command executed anything except its saved script"
        )
        try expect(
            ai.submissions.count == 2,
            "The confirmed administrator command was also submitted to the AI"
        )

        _ = try database.addMessage(
            guid: "administrator-reboot-guid",
            text: "Reboot",
            senderHandleRowID: messagesAdministrator,
            chatRowID: administratorChat,
            account: account
        )
        try await waitUntil("The Reboot confirmation question was not sent") {
            replies.snapshot().count == 4
        }
        try expect(
            replies.snapshot().last == .init(
                text: ROBMessagesAdministratorCommand.reboot.confirmationPrompt,
                chatID: "fixture-administrator-chat",
                account: account,
                originatingAccountAliases: [account, "opaque-account-id"],
                expectedSender: "mkierie@gmail.com"
            ),
            "The Reboot confirmation was not correlated to its exact sender and chat"
        )

        _ = try database.addMessage(
            guid: "administrator-reboot-confirmation-guid",
            text: "YES",
            senderHandleRowID: messagesAdministrator,
            chatRowID: administratorChat,
            account: account
        )
        try await waitUntil(
            "The confirmed Reboot script was not executed",
            attempts: 2_000
        ) {
            administratorCommandExecutor.snapshot().count == 2
        }
        try expect(
            administratorCommandExecutor.snapshot() == [
                ROBMessagesAdministratorCommand.shutdown.script,
                ROBMessagesAdministratorCommand.reboot.script,
            ],
            "The confirmed Reboot command executed anything except its saved script"
        )
        try expect(
            ai.submissions.count == 2,
            "The Reboot command or confirmation was also submitted to the AI"
        )

        _ = try database.addMessage(
            guid: "valid-A-guid",
            text: "Duplicate GUID",
            senderHandleRowID: owner,
            chatRowID: chatA,
            account: account
        )
        bridge.reloadConfiguration()
        try await waitUntil("The duplicate fixture row was not polled") {
            let cursor = UserDefaults.standard.object(
                forKey: "ROBMessagesBridgeLastMessageRowID"
            ) as? Int64
            return cursor.map { $0 > validARow } ?? false
        }
        try expect(ai.submissions.count == 2, "A persisted duplicate GUID reached the AI twice")

        _ = try database.addMessage(
            guid: "pending-settings-guid",
            text: "Cancel on settings change",
            senderHandleRowID: owner,
            chatRowID: chatA,
            account: account
        )
        bridge.reloadConfiguration()
        try await waitUntil("The settings-cancellation request was not submitted") {
            ai.submissions.count == 3
        }
        let settingsRequest = ai.submissions[2]
        let repliesBeforeSettingsChange = replies.snapshot().count
        let shutdownsBeforeSettingsChange = ai.shutdownCount
        ROBMessagesBridge.setConfiguredAccountIdentifier("replacement@example.com")
        try await waitUntil("Account settings did not reload the bridge") {
            bridge.statusSnapshot().configuredAccount == "replacement@example.com"
        }
        let lateSettingsCompletion = ai.complete(
            contextID: settingsRequest.contextID,
            response: "Must not escape after account change"
        )
        try await settleWorkerQueues()
        try expect(
            bridge.statusSnapshot().pendingReplyCount == 0,
            "An account settings change retained a pending route"
        )
        try expect(
            ai.shutdownCount > shutdownsBeforeSettingsChange,
            "An account settings change did not cancel the isolated AI request"
        )
        try expect(
            !lateSettingsCompletion && replies.snapshot().count == repliesBeforeSettingsChange,
            "A late AI completion escaped after the receiving account changed"
        )

        let reauthorizedHighWater = try inbox.highestRowID()
        ROBMessagesBridge.setConfiguredAccountIdentifier(account)
        try await waitUntil("Reauthorizing the account did not seed a fresh cursor") {
            let savedCursor = UserDefaults.standard.object(
                forKey: "ROBMessagesBridgeLastMessageRowID"
            ) as? Int64
            return bridge.statusSnapshot().state == "listening" &&
                savedCursor == reauthorizedHighWater
        }
        _ = try database.addMessage(
            guid: "pending-disable-guid",
            text: "Cancel on disable",
            senderHandleRowID: owner,
            chatRowID: chatA,
            account: account
        )
        bridge.reloadConfiguration()
        try await waitUntil("The disable-cancellation request was not submitted") {
            ai.submissions.count == 4
        }
        let disableRequest = ai.submissions[3]
        let repliesBeforeDisable = replies.snapshot().count
        let shutdownsBeforeDisable = ai.shutdownCount
        ROBMessagesBridge.setConfiguredEnabled(false)
        try await waitUntil("Disabling did not reload the bridge") {
            bridge.statusSnapshot().state == "disabled"
        }
        let lateDisabledCompletion = ai.complete(
            contextID: disableRequest.contextID,
            response: "Must not escape after disable"
        )
        try await settleWorkerQueues()
        try expect(
            bridge.statusSnapshot().pendingReplyCount == 0,
            "Disabling retained a pending Messages reply route"
        )
        try expect(
            ai.shutdownCount > shutdownsBeforeDisable,
            "Disabling did not cancel the isolated AI request"
        )
        try expect(
            !lateDisabledCompletion && replies.snapshot().count == repliesBeforeDisable,
            "A late AI completion sent a Messages reply after the bridge was disabled"
        )

        let disabledGapRow = try database.addMessage(
            guid: "disabled-gap-guid",
            text: "Must not replay after re-enable",
            senderHandleRowID: owner,
            chatRowID: chatA,
            account: account
        )
        ROBMessagesBridge.setConfiguredEnabled(true)
        try await waitUntil("Re-enabling did not seed past the disabled interval") {
            let savedCursor = UserDefaults.standard.object(
                forKey: "ROBMessagesBridgeLastMessageRowID"
            ) as? Int64
            return bridge.statusSnapshot().state == "listening" && savedCursor == disabledGapRow
        }
        try expect(
            ai.submissions.count == 4,
            "A message received during the disabled interval was replayed into the AI"
        )
        _ = try database.addMessage(
            guid: "post-enable-guid",
            text: "Allowed after re-enable",
            senderHandleRowID: owner,
            chatRowID: chatA,
            account: account
        )
        bridge.reloadConfiguration()
        try await waitUntil("A new post-enable message was not submitted") {
            ai.submissions.count == 5
        }
        try expect(
            ai.submissions.last?.prompt == "Allowed after re-enable",
            "The post-enable prompt was not the newly authorized message"
        )

        ROBMessagesBridge.setConfiguredAllowedSendersText("")
        ROBMessagesBridge.setConfiguredAllowAllSenders(true)
        try await waitUntil("Public mode did not become ready") {
            bridge.statusSnapshot().state == "listening"
                && bridge.statusSnapshot().allowAllSenders
        }
        _ = try database.addMessage(
            guid: "public-reply-guid",
            text: "Public sender reply",
            senderHandleRowID: outsider,
            chatRowID: outsiderChat,
            account: account
        )
        bridge.reloadConfiguration()
        try await waitUntil("A public sender did not reach the AI") {
            ai.submissions.count == 6
        }
        let publicRequest = ai.submissions[5]
        let repliesBeforePublicCompletion = replies.snapshot().count
        try expect(
            ai.complete(contextID: publicRequest.contextID, response: "Public reply"),
            "The public sender AI request could not be completed"
        )
        try await waitUntil("The public sender reply was discarded by the final gate") {
            replies.snapshot().count == repliesBeforePublicCompletion + 1
        }
        try expect(
            replies.snapshot().last?.expectedSender == "outsider@example.com",
            "The public reply lost its immutable originating sender"
        )

        ROBMessagesBridge.setConfiguredAllowsImages(true)
        // Legacy cloud opt-in must have no effect on the local-only responder.
        UserDefaults.standard.set(true, forKey: "ROBMessagesBridgeAllowsGeminiImages")
        try await waitUntil("Local inference after upgrade did not become ready") {
            let status = bridge.statusSnapshot()
            return status.state == "listening" &&
                status.allowsImages
        }
        let captionedImageRow = try database.addMessage(
            guid: "cloud-image-guid",
            text: "What is in this picture?",
            senderHandleRowID: owner,
            chatRowID: chatA,
            account: account
        )
        try database.addAttachment(
            to: captionedImageRow,
            attachmentID: 20,
            filename: "/fixture/Messages/Attachments/cloud-image.jpg"
        )
        bridge.reloadConfiguration()
        try await waitUntil("An captioned image did not reach the AI") {
            ai.submissions.count == 7
        }
        let captionedImageRequest = ai.submissions[6]
        try expect(
            captionedImageRequest.prompt == "What is in this picture?" &&
                captionedImageRequest.image?.pixelWidth == 640,
            "The image and caption were not correlated for local inference"
        )
        try expect(
            imageLoader.snapshot().last?.filename.hasSuffix("cloud-image.jpg") == true,
            "The bridge did not use its bounded image loader"
        )
        try expect(
            ai.complete(contextID: captionedImageRequest.contextID, response: "Captioned image reply"),
            "The captioned image fixture could not complete"
        )
        try await waitUntil("The captioned image reply was not delivered") {
            replies.snapshot().last?.text == "Captioned image reply"
        }

        try await waitUntil("Local image mode did not become ready") {
            let status = bridge.statusSnapshot()
            return status.state == "listening" &&
                status.allowsImages
        }
        let localImageRow = try database.addMessage(
            guid: "local-image-guid",
            text: nil,
            senderHandleRowID: owner,
            chatRowID: chatA,
            account: account
        )
        try database.addAttachment(
            to: localImageRow,
            attachmentID: 21,
            filename: "/fixture/Messages/Attachments/local-image.heic",
            mimeType: "image/heic",
            uti: "public.heic"
        )
        bridge.reloadConfiguration()
        try await waitUntil("An approved local-only image did not reach the AI") {
            ai.submissions.count == 8
        }
        let localImageRequest = ai.submissions[7]
        try expect(
            localImageRequest.prompt ==
                "Analyze this image and respond appropriately to the sender." &&
                localImageRequest.image != nil,
            "An image-only turn lost its local-only privacy mode or default prompt"
        )
        try expect(
            ai.complete(contextID: localImageRequest.contextID, response: "Local image reply"),
            "The local image fixture could not complete"
        )
        try await waitUntil("The local image reply was not delivered") {
            replies.snapshot().last?.text == "Local image reply"
        }

        ROBMessagesBridge.setConfiguredArchivesTranscripts(true)
        try await waitUntil("Encrypted transcript mode did not become ready") {
            let status = bridge.statusSnapshot()
            return status.state == "listening" && status.archivesTranscripts
        }
        _ = try database.addMessage(
            guid: "archive-memory-guid",
            text: "What is my favorite constellation?",
            senderHandleRowID: owner,
            chatRowID: chatA,
            account: account
        )
        bridge.reloadConfiguration()
        try await waitUntil("An archived turn did not reach the isolated AI") {
            ai.submissions.count == 9
        }
        let archivedRequest = ai.submissions[8]
        try expect(
            transcriptStore.recordedInbound(archivedRequest.contextID),
            "The accepted inbound turn was not archived before AI submission"
        )
        try expect(
            archivedRequest.memoryContext == transcriptStore.suppliedMemory,
            "The bounded same-sender transcript context did not reach the responder"
        )
        try expect(
            ai.complete(contextID: archivedRequest.contextID, response: "Orion"),
            "The archived fixture request could not complete"
        )
        try await waitUntil("The archived reply was not committed and delivered") {
            transcriptStore.recordedReply(archivedRequest.contextID) &&
                transcriptStore.markedDelivered(archivedRequest.contextID) &&
                replies.snapshot().last?.text == "Orion"
        }
        let archiveStatus = bridge.statusSnapshot()
        try expect(
            archiveStatus.archivedTransactionCount == 1 &&
                archiveStatus.lastTranscriptError == nil,
            "The bridge did not report the encrypted archive transaction"
        )

        let operatorRoute = ROBMessagesTranscriptRecord(
            contextID: archivedRequest.contextID,
            receivingAccount: account,
            sender: "owner@example.com",
            chatID: "fixture-chat-A",
            receivedAt: Date(),
            inboundText: "What is my favorite constellation?",
            hasImage: false,
            replyText: "Orion",
            replyCreatedAt: Date(),
            deliveryStatus: "delivered",
            deliveryFinishedAt: Date(),
            deliveryError: nil
        )
        let repliesBeforeOperator = replies.snapshot().count
        var operatorResult: Result<Void, Error>?
        bridge.sendOperatorReply(
            text: "An operator-authored follow-up",
            to: operatorRoute
        ) { result in
            operatorResult = result
        }
        try await waitUntil("The operator reply did not finish") {
            operatorResult != nil
        }
        try expect(
            replies.snapshot().count == repliesBeforeOperator + 1 &&
                replies.snapshot().last == .init(
                    text: "An operator-authored follow-up",
                    chatID: "fixture-chat-A",
                    account: account,
                    originatingAccountAliases: [account, "opaque-account-id"],
                    expectedSender: "owner@example.com"
                ),
            "An operator reply lost its live native Messages account route"
        )
        try expect(
            operatorResult?.fixtureIsSuccess == true &&
                transcriptStore.operatorReplySnapshot().last?.text
                    == "An operator-authored follow-up" &&
                transcriptStore.operatorReplySnapshot().last?.deliveryStatus == "delivered",
            "A delivered operator reply was not committed to encrypted transcript storage"
        )

        let repliesBeforeRejectedOperator = replies.snapshot().count
        var rejectedOperatorResult: Result<Void, Error>?
        let mismatchedRoute = ROBMessagesTranscriptRecord(
            contextID: operatorRoute.contextID,
            receivingAccount: "other@example.com",
            sender: operatorRoute.sender,
            chatID: operatorRoute.chatID,
            receivedAt: operatorRoute.receivedAt,
            inboundText: operatorRoute.inboundText,
            hasImage: operatorRoute.hasImage,
            replyText: operatorRoute.replyText,
            replyCreatedAt: operatorRoute.replyCreatedAt,
            deliveryStatus: operatorRoute.deliveryStatus,
            deliveryFinishedAt: operatorRoute.deliveryFinishedAt,
            deliveryError: operatorRoute.deliveryError
        )
        bridge.sendOperatorReply(text: "Must not send", to: mismatchedRoute) { result in
            rejectedOperatorResult = result
        }
        try expect(
            rejectedOperatorResult?.fixtureIsFailure == true &&
                replies.snapshot().count == repliesBeforeRejectedOperator,
            "An operator reply bypassed receiving-account authorization"
        )

        transcriptStore.setRejectsReplies(true)
        let repliesBeforeArchiveFailure = replies.snapshot().count
        _ = try database.addMessage(
            guid: "archive-reply-failure-guid",
            text: "This reply must fail closed",
            senderHandleRowID: owner,
            chatRowID: chatA,
            account: account
        )
        bridge.reloadConfiguration()
        try await waitUntil("The archive failure turn did not reach the isolated AI") {
            ai.submissions.count == 10
        }
        let failedArchiveRequest = ai.submissions[9]
        try expect(
            ai.complete(contextID: failedArchiveRequest.contextID, response: "Do not send"),
            "The archive failure fixture request could not complete"
        )
        try await waitUntil("A transcript reply-write failure was not reported") {
            bridge.statusSnapshot().state == "Transcript archive error"
        }
        try expect(
            replies.snapshot().count == repliesBeforeArchiveFailure &&
                !transcriptStore.recordedReply(failedArchiveRequest.contextID),
            "A reply was sent even though its transcript could not be persisted"
        )
        transcriptStore.setRejectsReplies(false)

        // Hold the first system check across reloads. Its stale grant must not open the inbox.
        let releaseCheck = DispatchSemaphore(value: 0)
        let completedThirdCheck = DispatchSemaphore(value: 0)
        let delayedProbe = FixtureAutomationProbe { call in
            if call == 1 || call == 3 {
                guard releaseCheck.wait(timeout: .now() + 5) == .success else { return "Fixture check timed out" }
                if call == 3 { completedThirdCheck.signal() }
                return nil
            }
            return "Fixture Automation permission denied"
        }
        let delayedBridge = ROBMessagesBridge(
            inbox: inbox, transcriptStore: transcriptStore, replySender: FixtureReplySender(),
            aiResponder: ROBMessagesAIResponder(),
            automationPermissionCheck: { delayedProbe.check($0) }
        )
        delayedBridge.start()
        defer { releaseCheck.signal(); delayedBridge.stop() }
        try expect(delayedBridge.statusSnapshot().state == "Checking Messages Automation",
                   "Bridge startup waited for a system response")
        try await waitUntil("Background check did not begin") { delayedProbe.prompts.count == 1 }
        delayedBridge.reloadConfiguration()
        delayedBridge.reloadConfiguration()
        try expect(delayedProbe.prompts == [false], "Reload opened another pending Automation probe")
        releaseCheck.signal()
        try await waitUntil("The latest configuration did not report Automation denied") {
            delayedBridge.statusSnapshot().state == "Automation permission required"
        }
        try expect(delayedProbe.prompts == [false, false],
                   "Reloads did not coalesce into one fresh, non-prompting check")
        delayedBridge.reloadConfiguration()
        try await waitUntil("The third delayed check did not begin") { delayedProbe.prompts.count == 3 }
        delayedBridge.stop()
        releaseCheck.signal()
        try await waitUntil("The system did not return its stale grant") {
            completedThirdCheck.wait(timeout: .now()) == .success
        }
        // A restart needs its own check even when the earlier grant returns late.
        try expect(delayedBridge.statusSnapshot().state == "stopped", "A stale grant reopened a stopped bridge")
        delayedBridge.start()
        try await waitUntil("Restart consumed a grant from before stop") {
            delayedBridge.statusSnapshot().state == "Automation permission required"
        }
        try expect(delayedProbe.prompts == [false, false, false, false], "Startup requested a consent prompt")

        // Exercise a real, disposable child process, with no Apple Events or personal inbox.
        bridge.stop()
        delayedBridge.stop()
        let blockedReply = FixtureReplySender { _ in throw ROBMessagesReplyError.automationPermissionRequired }
        let blockedAI = ROBMessagesAIResponder()
        let startupProbe = FixtureAutomationProbe()
        let recoveringProbe = FixtureAutomationProbe { call in
            if call == 1 {
                return ROBMessagesPassiveAutomationCheck.check(
                    executable: URL(fileURLWithPath: "/bin/sleep"), arguments: ["30"], deadline: 0.05)
            }
            if call == 3 { return "Fixture Automation permission denied" }
            return nil
        }
        let recovering = ROBMessagesBridge(
            inbox: inbox, transcriptStore: transcriptStore, replySender: blockedReply, aiResponder: blockedAI,
            automationRetryInterval: 0.35,
            startupAutomationCheck: { askUser in
                _ = startupProbe.check(askUser)
                return recoveringProbe.check(askUser)
            },
            automationPermissionCheck: { recoveringProbe.check($0) }
        )
        recovering.start()
        defer { recovering.stop() }
        try await waitUntil("Stalled permission check did not time out") {
            recovering.statusSnapshot().state == "Waiting for Messages Automation"
        }
        try expect(recovering.statusSnapshot().detail.contains("Cerebro Settings → Messages") &&
                   recovering.privacyDiagnostics["automation"] as? String == "pending" &&
                   blockedReply.snapshot().isEmpty && blockedAI.submissions.isEmpty,
                   "A timed-out check hid the remedy or dispatched a turn")
        try await waitUntil("Bridge did not recover when the delayed system grant returned") {
            recovering.statusSnapshot().state == "listening"
        }
        try expect(recoveringProbe.prompts == [false, false], "Passive recovery requested consent")
        try expect(recovering.privacyDiagnostics["automation"] as? String == "allowed" &&
                   Set(recovering.privacyDiagnostics.keys) == ["enabled", "state", "automation"],
                   "Read-only privacy diagnostics exposed identifiers, a false event, or a stale grant")
        _ = try database.addMessage(guid: "revoked-synthetic-grant", text: "Synthetic question",
                                    senderHandleRowID: owner, chatRowID: chatA, account: account)
        try await waitUntil("Synthetic inbound message was not processed after recovery") {
            blockedAI.submissions.count == 1
        }
        let request = blockedAI.submissions[0]
        try expect(blockedAI.complete(contextID: request.contextID, response: "Synthetic answer"),
                   "Synthetic responder was not connected")
        try await waitUntil("A denied send left a stale permission grant") {
            recovering.privacyDiagnostics["automation"] as? String == "denied"
        }
        try await waitUntil("Bridge did not notice restored permission") {
            recovering.privacyDiagnostics["automation"] as? String == "allowed"
        }
        try expect(blockedReply.snapshot().isEmpty && blockedAI.submissions.count == 1 &&
                   recoveringProbe.prompts == [false, false, false, false] && startupProbe.prompts == [false],
                   "Recovery replayed a rejected send or prompted for permission")
        let launch = ROBMessagesPassiveAutomationCheck.backgroundLaunchConfiguration()
        try expect(!launch.activates && launch.hides && !launch.promptsUserIfNeeded &&
                   !launch.createsNewApplicationInstance && !launch.addsToRecentItems,
                   "An opted-in cold start could steal focus, duplicate Messages, or prompt")
        recovering.stop()
        let unavailable = FixtureAutomationProbe { _ in "Messages is unavailable. Open Messages, then check Automation access again." }
        let passive = FixtureAutomationProbe { _ in "Messages is unavailable. Open Messages, then check Automation access again." }
        let closed = ROBMessagesBridge(
            inbox: inbox, transcriptStore: transcriptStore, replySender: blockedReply, aiResponder: blockedAI,
            automationRetryInterval: 0.15, startupAutomationCheck: { unavailable.check($0) },
            automationPermissionCheck: { passive.check($0) }
        )
        closed.start()
        defer { closed.stop() }
        try await waitUntil("A closed target did not finish a passive retry") {
            passive.prompts.count >= 1 && closed.privacyDiagnostics["automation"] as? String == "unknown"
        }
        try expect(closed.privacyDiagnostics["state"] as? String == "Waiting for Messages Automation" &&
                   closed.privacyDiagnostics["automation"] as? String == "unknown" && unavailable.prompts == [false],
                   "A closed target was called denied or the bridge kept relaunching Messages")
        let emptyResult = ROBMessagesPassiveAutomationCheck.check(
            executable: URL(fileURLWithPath: "/usr/bin/true"), arguments: [], deadline: 1)
        try expect(emptyResult != nil, "An unrelated process exit was treated as an Automation grant")

        print("ROB production Messages bridge fixtures passed")
    }

    private static func testAdministratorCommandConfiguration() throws {
        resetFixtureDefaults()
        defer { resetFixtureDefaults() }
        for sender in [
            "orbitus@orbitusrobotics.com",
            "+1 (925) 323-8322",
            "mkierie@gmail.com",
        ] {
            try expect(
                ROBMessagesAdministratorPolicy.isAdministrator(sender),
                "A requested administrator handle was not recognized: \(sender)"
            )
        }
        try expect(
            !ROBMessagesAdministratorPolicy.isAdministrator("owner@example.com"),
            "An ordinary approved sender was elevated to administrator"
        )

        UserDefaults.standard.removeObject(
            forKey: ROBMessagesAdministratorCommandStore.defaultsKey
        )
        UserDefaults.standard.removeObject(
            forKey: ROBMessagesAdministratorCommandStore.legacyDefaultsKey
        )
        try expect(
            ROBMessagesAdministratorCommandStore.load() == [.shutdown, .reboot, .sleep],
            "The default Shutdown, Reboot and Sleep commands were not available"
        )

        UserDefaults.standard.set(
            try JSONEncoder().encode([ROBMessagesAdministratorCommand.shutdown]),
            forKey: ROBMessagesAdministratorCommandStore.legacyDefaultsKey
        )
        try expect(
            ROBMessagesAdministratorCommandStore.load() == [.shutdown, .reboot, .sleep],
            "Reboot and Sleep were not added to a V1 administrator command configuration"
        )
        try expect(
            UserDefaults.standard.data(
                forKey: ROBMessagesAdministratorCommandStore.defaultsKey
            ) != nil,
            "The migrated administrator command configuration was not persisted"
        )
        let custom = ROBMessagesAdministratorCommand(
            id: "fixture",
            isEnabled: true,
            command: "Fixture Command",
            confirmationPrompt: "Run fixture?",
            confirmationResponse: "CONFIRM",
            script: "echo fixture"
        )
        try ROBMessagesAdministratorCommandStore.save([custom])
        try expect(
            ROBMessagesAdministratorCommandStore.load() == [custom],
            "A locally edited administrator command did not persist"
        )
        do {
            try ROBMessagesAdministratorCommandStore.save([custom, custom])
            throw ProductionFixtureFailure.failed("Duplicate command triggers were accepted")
        } catch is ROBMessagesAdministratorCommandValidationError {
            // Expected.
        }

        var editedShutdown = ROBMessagesAdministratorCommand.shutdown
        editedShutdown.isEnabled = false
        editedShutdown.script = "echo custom shutdown"
        let previousCommands = [editedShutdown, .reboot, custom]
        UserDefaults.standard.removeObject(forKey: ROBMessagesAdministratorCommandStore.defaultsKey)
        UserDefaults.standard.set(
            try JSONEncoder().encode(previousCommands),
            forKey: ROBMessagesAdministratorCommandStore.previousDefaultsKey
        )
        try expect(
            ROBMessagesAdministratorCommandStore.load() == previousCommands + [.sleep],
            "V2 migration lost custom/disabled commands or did not add Sleep"
        )
        try ROBMessagesAdministratorCommandStore.save(previousCommands)
        try expect(
            ROBMessagesAdministratorCommandStore.load() == previousCommands,
            "An intentionally removed Sleep command was restored on a later load"
        )

        let customSleep = ROBMessagesAdministratorCommand(
            id: "custom-sleep", isEnabled: false, command: "sLeEp",
            confirmationPrompt: "Custom sleep?", confirmationResponse: "YES", script: "echo custom sleep"
        )
        for candidate in [customSleep, ROBMessagesAdministratorCommand(
            id: "sleep", isEnabled: false, command: "Nap",
            confirmationPrompt: "Nap?", confirmationResponse: "YES", script: "echo nap"
        )] {
            UserDefaults.standard.removeObject(forKey: ROBMessagesAdministratorCommandStore.defaultsKey)
            UserDefaults.standard.set(
                try JSONEncoder().encode([candidate]),
                forKey: ROBMessagesAdministratorCommandStore.previousDefaultsKey
            )
            try expect(
                ROBMessagesAdministratorCommandStore.load() == [candidate],
                "Migration replaced or duplicated an existing Sleep command"
            )
            try expect(candidate.sleepAcknowledgement == nil, "A custom script claimed the Mac would sleep")
        }

        let fullTable = (0..<ROBMessagesAdministratorCommandStore.maximumCommands).map { index in
            ROBMessagesAdministratorCommand(
                id: "fixture-\(index)", isEnabled: true, command: "Fixture \(index)",
                confirmationPrompt: "Run?", confirmationResponse: "YES", script: "true"
            )
        }
        UserDefaults.standard.removeObject(forKey: ROBMessagesAdministratorCommandStore.defaultsKey)
        UserDefaults.standard.set(
            try JSONEncoder().encode(fullTable),
            forKey: ROBMessagesAdministratorCommandStore.previousDefaultsKey
        )
        try expect(
            ROBMessagesAdministratorCommandStore.load() == fullTable,
            "Migration discarded custom commands from a full table"
        )
        UserDefaults.standard.removeObject(
            forKey: ROBMessagesAdministratorCommandStore.defaultsKey
        )
        UserDefaults.standard.removeObject(
            forKey: ROBMessagesAdministratorCommandStore.legacyDefaultsKey
        )
    }

    private static func testSleepAdministratorCommand() async throws {
        enum Scenario: CaseIterable, Sendable { case success, replyFails, sleepFails, revoked }
        let command = ROBMessagesAdministratorCommand.sleep
        let acknowledgement = try require(command.sleepAcknowledgement, "Sleep has no acknowledgement")
        for scenario in Scenario.allCases {
            resetFixtureDefaults()
            let database = try FixtureMessagesDatabase()
            let administrator = try database.addHandle("mkierie@gmail.com")
            let chat = try database.addChat(guid: "sleep-chat", account: account, participants: [administrator])
            let otherChat = try database.addChat(guid: "other-chat", account: account, participants: [administrator])
            let friend = try database.addHandle("friend@example.com")
            let friendChat = try database.addChat(guid: "friend-chat", account: account, participants: [friend])
            let acknowledgementStarted = DispatchSemaphore(value: 0)
            let releaseAcknowledgement = DispatchSemaphore(value: 0)
            let replies = FixtureReplySender { reply in
                if reply.text == acknowledgement {
                    acknowledgementStarted.signal()
                    if scenario == .replyFails {
                        throw ProductionFixtureFailure.failed("Fixture acknowledgement delivery failed")
                    }
                    if scenario == .revoked {
                        guard releaseAcknowledgement.wait(timeout: .now() + 5) == .success else {
                            throw ProductionFixtureFailure.failed("Fixture acknowledgement release timed out")
                        }
                    }
                }
            }
            let executor = FixtureAdministratorCommandExecutor { _ in
                guard replies.snapshot().last?.text == acknowledgement else {
                    throw ProductionFixtureFailure.failed("Sleep was requested before acknowledgement delivery")
                }
                if scenario == .sleepFails {
                    throw ProductionFixtureFailure.failed("Fixture macOS sleep request rejected")
                }
            }
            ROBMessagesBridge.setConfiguredAccountIdentifier(account)
            ROBMessagesBridge.setConfiguredAllowedSendersText("friend@example.com")
            ROBMessagesBridge.setConfiguredEnabled(true)
            let ai = ROBMessagesAIResponder()
            let bridge = ROBMessagesBridge(
                inbox: ROBMessagesSQLiteInbox(databaseURL: database.url),
                imageLoader: FixtureImageLoader(), transcriptStore: FixtureTranscriptStore(),
                replySender: replies, administratorCommandExecutor: executor,
                aiResponder: ai, automationPermissionCheck: { _ in nil }
            )
            bridge.start()
            defer {
                releaseAcknowledgement.signal()
                bridge.stop()
                resetFixtureDefaults()
            }
            try await waitUntil("Sleep fixture did not seed its inbox") {
                bridge.statusSnapshot().state == "listening"
            }

            var expectedAIPrompts: [String] = []
            if scenario == .success {
                _ = try database.addMessage(guid: "non-admin-sleep", text: "Sleep",
                    senderHandleRowID: friend, chatRowID: friendChat, account: account)
                _ = try database.addMessage(guid: "partial-sleep", text: "please Sleep",
                    senderHandleRowID: administrator, chatRowID: chat, account: account)
                bridge.reloadConfiguration()
                try await waitUntil("Ordinary text did not remain on the AI path") { ai.submissions.count == 2 }
                expectedAIPrompts = ["Sleep", "please Sleep"]
                try expect(replies.snapshot().isEmpty && executor.snapshot().isEmpty,
                    "Non-administrator or partial Sleep text triggered a power command")
            }

            _ = try database.addMessage(guid: "sleep-request", text: "  sLeEp  ",
                senderHandleRowID: administrator, chatRowID: chat, account: account)
            _ = try database.addMessage(guid: "premature-sleep-yes", text: "YES",
                senderHandleRowID: administrator, chatRowID: chat, account: account)
            bridge.reloadConfiguration()
            try await waitUntil("Sleep confirmation question was not delivered") {
                bridge.statusSnapshot().state == "awaiting administrator confirmation"
            }
            try expect(replies.snapshot().map(\.text) == [command.confirmationPrompt],
                "Sleep did not send exactly its confirmation question")
            try expect(executor.snapshot().isEmpty, "Sleep ran before a fresh confirmation")

            if scenario == .success {
                _ = try database.addMessage(guid: "wrong-chat-yes", text: "YES",
                    senderHandleRowID: administrator, chatRowID: otherChat, account: account)
                expectedAIPrompts.append("YES")
                try await waitUntil("Wrong-chat confirmation was not consumed", attempts: 2_000) {
                    ai.submissions.count == expectedAIPrompts.count
                }
                try expect(executor.snapshot().isEmpty, "A confirmation from another chat triggered Sleep")
            }

            _ = try database.addMessage(guid: "sleep-confirmation", text: "yes",
                senderHandleRowID: administrator, chatRowID: chat, account: account)
            if scenario == .revoked {
                try await waitUntil("Sleep acknowledgement did not start", attempts: 2_000) {
                    acknowledgementStarted.wait(timeout: .now()) == .success
                }
                ROBMessagesBridge.setConfiguredEnabled(false)
                bridge.reloadConfiguration()
                releaseAcknowledgement.signal()
                try await waitUntil("Sleep acknowledgement did not unblock") { replies.snapshot().count == 2 }
                try await settleWorkerQueues()
                try expect(executor.snapshot().isEmpty, "Sleep executed after authorization was revoked")
            } else if scenario == .replyFails {
                try await waitUntil("Failed Sleep acknowledgement was not reported", attempts: 2_000) {
                    bridge.statusSnapshot().state == "error"
                }
                try expect(executor.snapshot().isEmpty, "Sleep executed despite acknowledgement delivery failure")
                try expect(replies.snapshot().count == 1, "Failed acknowledgement was marked delivered")
            } else {
                let expectedState = scenario == .success ? "listening" : "error"
                try await waitUntil("Confirmed Sleep did not finish", attempts: 2_000) {
                    executor.snapshot().count == 1 && bridge.statusSnapshot().state == expectedState
                }
                try expect(executor.snapshot() == [command.script], "Sleep did not execute its exact saved script")
                try expect(replies.snapshot()[1].text == acknowledgement, "Sleep acknowledgement was missing")
                if scenario == .sleepFails {
                    try expect(replies.snapshot().last?.text.hasPrefix("ROB couldn't enter sleep mode.") == true,
                        "A rejected macOS sleep request did not correct the acknowledgement")
                } else {
                    _ = try database.addMessage(guid: "sleep-confirmation", text: "yes",
                        senderHandleRowID: administrator, chatRowID: chat, account: account)
                    bridge.reloadConfiguration()
                    let highWater = try ROBMessagesSQLiteInbox(databaseURL: database.url).highestRowID()
                    try await waitUntil("Duplicate confirmation was not polled") {
                        UserDefaults.standard.integer(forKey: "ROBMessagesBridgeLastMessageRowID") == highWater
                    }
                    try expect(executor.snapshot().count == 1, "Sleep confirmation executed twice")
                }
            }
            try expect(ai.submissions.map(\.prompt) == expectedAIPrompts,
                "Sleep trigger or its matching confirmation reached the AI")
            try expect(replies.snapshot().allSatisfy {
                $0.chatID == "sleep-chat" && $0.account == account && $0.expectedSender == "mkierie@gmail.com"
            }, "A Sleep reply escaped its originating administrator chat")
        }
    }

    private static func testAttributedBodyDecoder() throws {
        let immutable = try require(
            Data(base64Encoded: "BAtzdHJlYW10eXBlZIHoA4QBQISEhBJOU0F0dHJpYnV0ZWRTdHJpbmcAhIQITlNPYmplY3QAhZKEhIQITlNTdHJpbmcBlIQBKxZIZWxsbyBvcmRpbmFyeSBtZXNzYWdlhoQCaUkBFpKEhIQMTlNEaWN0aW9uYXJ5AJSEAWkAhoY="),
            "The immutable attributed-body fixture is invalid"
        )
        let mutable = try require(
            Data(base64Encoded: "BAtzdHJlYW10eXBlZIHoA4QBQISEhBlOU011dGFibGVBdHRyaWJ1dGVkU3RyaW5nAISEEk5TQXR0cmlidXRlZFN0cmluZwCEhAhOU09iamVjdACFkoSEhA9OU011dGFibGVTdHJpbmcBhIQITlNTdHJpbmcBlYQBKw1tdXRhYmxlIGhlbGxvhoQCaUkBDZKEhIQMTlNEaWN0aW9uYXJ5AJWEAWkAhoY="),
            "The mutable attributed-body fixture is invalid"
        )
        try expect(
            ROBMessagesAttributedBodyDecoder.plainText(from: immutable)
                == "Hello ordinary message",
            "The exact immutable NSAttributedString typed stream did not decode"
        )
        try expect(
            ROBMessagesAttributedBodyDecoder.plainText(from: mutable) == "mutable hello",
            "The exact mutable NSAttributedString typed stream did not decode"
        )

        let twoByteLengthText = String(repeating: "x", count: 200)
        try expect(
            ROBMessagesAttributedBodyDecoder.plainText(
                from: attributedArchive(text: twoByteLengthText)
            ) == twoByteLengthText,
            "A canonical 0x81 typed-stream length did not decode"
        )

        let utf16Text = "BOM text 👋"
        var utf16Payload = Data([0xFF, 0xFE])
        utf16Payload.append(utf16Text.data(using: .utf16LittleEndian)!)
        try expect(
            ROBMessagesAttributedBodyDecoder.plainText(
                from: attributedArchive(
                    encodedText: utf16Payload,
                    attributedLength: utf16Text.utf16.count
                )
            ) == utf16Text,
            "An explicitly BOM-tagged UTF-16LE typed-stream string did not decode"
        )

        var truncated = immutable
        truncated.removeLast()
        try expect(
            ROBMessagesAttributedBodyDecoder.plainText(from: truncated) == nil,
            "A truncated attributedBody archive was accepted"
        )
        try expect(
            ROBMessagesAttributedBodyDecoder.plainText(
                from: attributedArchive(
                    encodedText: Data("short".utf8),
                    attributedLength: 5,
                    encodedByteLength: [0x81, 0x05, 0x00]
                )
            ) == nil,
            "A noncanonical 0x81 length was accepted"
        )
        try expect(
            ROBMessagesAttributedBodyDecoder.plainText(
                from: attributedArchive(
                    encodedText: Data(repeating: 0x78, count: 200),
                    attributedLength: 200,
                    encodedByteLength: [0x82, 0xC8, 0x00, 0x00, 0x00]
                )
            ) == nil,
            "A noncanonical 0x82 length was accepted"
        )
        try expect(
            ROBMessagesAttributedBodyDecoder.plainText(
                from: attributedArchive(text: String(repeating: "x", count: 32_768))
            ) == nil,
            "A canonical 0x82 length bypassed the 4,000-character text boundary"
        )
        try expect(
            ROBMessagesAttributedBodyDecoder.plainText(
                from: attributedArchive(
                    encodedText: Data([0xC3, 0x28]),
                    attributedLength: 2
                )
            ) == nil,
            "Invalid UTF-8 was accepted from attributedBody"
        )
        try expect(
            ROBMessagesAttributedBodyDecoder.plainText(
                from: Data(repeating: 0, count: ROBMessagesAttributedBodyDecoder.maximumArchiveBytes + 1)
            ) == nil,
            "An oversize attributedBody blob was accepted"
        )
        try expect(
            ROBMessagesAttributedBodyDecoder.plainText(
                from: attributedArchive(text: "contains\u{0000}control")
            ) == nil,
            "A NUL control escaped the Messages text boundary"
        )
        try expect(
            ROBMessagesAttributedBodyDecoder.plainText(
                from: attributedArchive(text: "attachment\u{FFFC}")
            ) == nil,
            "An attachment placeholder was treated as an ordinary message"
        )
        try expect(
            ROBMessagesAttributedBodyDecoder.plainText(
                from: attributedArchive(text: "caption\u{FFFC}"),
                allowsAttachmentPlaceholder: true
            ) == "caption",
            "A proven single-image caption did not shed its Messages placeholder"
        )
        var ambiguous = immutable
        ambiguous.insert(contentsOf: [0x84, 0x01, 0x2B], at: ambiguous.count - 2)
        try expect(
            ROBMessagesAttributedBodyDecoder.plainText(from: ambiguous) == nil,
            "An archive with multiple candidate string markers was accepted"
        )
        var forgedLength = immutable
        let immutablePrefixLength = 73
        forgedLength[immutablePrefixLength] = 0x7F
        try expect(
            ROBMessagesAttributedBodyDecoder.plainText(from: forgedLength) == nil,
            "A forged payload length was accepted"
        )
    }

    private static func testBoundedImageLoader() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
            "ROBMessagesImageLoaderFixture-\(UUID().uuidString)",
            isDirectory: true
        )
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )
        defer { try? FileManager.default.removeItem(at: directory) }
        let imageURL = directory.appendingPathComponent("pixel.png")
        let png = try require(
            Data(base64Encoded:
                "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="),
            "Could not decode the image-loader fixture"
        )
        try png.write(to: imageURL, options: .atomic)
        let loader = ROBMessagesImageLoader(attachmentsRootURL: directory)
        let attachment = ROBMessagesInboundAttachment(
            filename: imageURL.path,
            mimeType: "image/png",
            uniformTypeIdentifier: "public.png",
            declaredByteCount: Int64(png.count),
            isSticker: false
        )
        let normalized = try loader.loadImage(attachment)
        try expect(
            normalized.pixelWidth == 1 && normalized.pixelHeight == 1 &&
                normalized.jpegData.starts(with: [0xFF, 0xD8]),
            "The bounded image loader did not decode and normalize an approved PNG"
        )

        do {
            _ = try loader.loadImage(ROBMessagesInboundAttachment(
                filename: "/tmp/outside-messages-image.png",
                mimeType: "image/png",
                uniformTypeIdentifier: "public.png",
                declaredByteCount: 10,
                isSticker: false
            ))
            throw ProductionFixtureFailure.failed(
                "The image loader accepted a path outside its Messages attachment root"
            )
        } catch ROBMessagesImageError.outsideMessagesAttachments {
            // Expected fail-closed path boundary.
        }
    }

    private static func testAttributedBodyInboxSelection() throws {
        let database = try FixtureMessagesDatabase()
        let owner = try database.addHandle("owner@example.com")
        let friend = try database.addHandle("friend@example.com")
        let chat = try database.addChat(
            guid: "attributed-fixture-chat",
            account: account,
            participants: [owner]
        )
        let friendChat = try database.addChat(
            guid: "participant-mismatch-chat",
            account: account,
            participants: [friend]
        )
        let secondChat = try database.addChat(
            guid: "second-matching-chat",
            account: account,
            participants: [owner]
        )
        let wrongRouteChat = try database.addChat(
            guid: "wrong-route-account-chat",
            account: "other@example.com",
            participants: [owner]
        )
        let plainArchive = attributedArchive(text: "Attributed-only question")
        _ = try database.addMessage(
            guid: "attributed-only",
            text: nil,
            senderHandleRowID: owner,
            chatRowID: chat,
            account: account,
            attributedBody: plainArchive
        )
        _ = try database.addMessage(
            guid: "text-precedence",
            text: "Canonical database text",
            senderHandleRowID: owner,
            chatRowID: chat,
            account: account,
            attributedBody: plainArchive
        )
        _ = try database.addMessage(
            guid: "malformed-attributed",
            text: nil,
            senderHandleRowID: owner,
            chatRowID: chat,
            account: account,
            attributedBody: Data([0x04, 0x0B, 0x73])
        )
        _ = try database.addMessage(
            guid: "oversize-attributed",
            text: nil,
            senderHandleRowID: owner,
            chatRowID: chat,
            account: account,
            attributedBody: Data(
                repeating: 0,
                count: ROBMessagesAttributedBodyDecoder.maximumArchiveBytes + 1
            )
        )
        _ = try database.addMessage(
            guid: "invalid-canonical-text",
            text: "safe\u{0000}truncated-if-c-string",
            senderHandleRowID: owner,
            chatRowID: chat,
            account: account,
            attributedBody: plainArchive
        )
        _ = try database.addMessage(
            guid: "oversize-canonical-text",
            text: String(repeating: "x", count: ROBMessagesPlainTextPolicy.maximumUTF8Bytes + 1),
            senderHandleRowID: owner,
            chatRowID: chat,
            account: account,
            attributedBody: plainArchive
        )
        let attachmentRow = try database.addMessage(
            guid: "attachment-row",
            text: "caption",
            senderHandleRowID: owner,
            chatRowID: chat,
            account: account
        )
        try database.addAttachment(to: attachmentRow)
        _ = try database.addMessage(
            guid: "participant-mismatch",
            text: "must not route",
            senderHandleRowID: owner,
            chatRowID: friendChat,
            account: account
        )
        _ = try database.addMessage(
            guid: "wrong-route-account",
            text: "message metadata cannot override the route",
            senderHandleRowID: owner,
            chatRowID: wrongRouteChat,
            account: account
        )
        let ambiguousRow = try database.addMessage(
            guid: "ambiguous-chat-join",
            text: "must have one route",
            senderHandleRowID: owner,
            chatRowID: chat,
            account: account
        )
        try database.joinMessage(ambiguousRow, toChat: secondChat)
        _ = try database.addMessage(
            guid: "missing-date",
            text: "must have a timestamp",
            senderHandleRowID: owner,
            chatRowID: chat,
            account: account,
            date: nil
        )
        _ = try database.addMessage(
            guid: "future-date",
            text: "too far in the future",
            senderHandleRowID: owner,
            chatRowID: chat,
            account: account,
            date: Date().addingTimeInterval(5 * 60)
        )

        let inbox = ROBMessagesSQLiteInbox(databaseURL: database.url)
        let rows = try inbox.messages(after: 0, limit: 100).messages
        let byGUID = Dictionary(grouping: rows, by: \.guid)
        try expect(
            byGUID["attributed-only"]?.first?.text == "Attributed-only question",
            "SQLite inbox did not use attributedBody when message.text was NULL"
        )
        try expect(
            byGUID["text-precedence"]?.first?.text == "Canonical database text",
            "SQLite inbox let attributedBody override a present message.text"
        )
        for guid in [
            "malformed-attributed", "oversize-attributed",
            "invalid-canonical-text", "oversize-canonical-text",
        ] {
            try expect(
                byGUID[guid]?.first?.text == nil,
                "SQLite inbox accepted or bypassed invalid text for \(guid)"
            )
        }

        let configuration = ROBMessagesBridgeConfiguration(
            enabled: true,
            receivingAccount: account,
            allowedSenders: ["owner@example.com"],
            allowAllSenders: false
        )
        func rejection(_ guid: String) -> ROBMessagesMessageRejection? {
            guard let row = byGUID[guid]?.first else { return .duplicate }
            return ROBMessagesBridgePolicy.rejection(
                for: row,
                configuration: configuration,
                now: Date(),
                seenGUIDs: []
            )
        }
        try expect(rejection("attachment-row") == .attachment, "An attachment row passed policy")
        let imageConfiguration = ROBMessagesBridgeConfiguration(
            enabled: true,
            receivingAccount: account,
            allowedSenders: ["owner@example.com"],
            allowAllSenders: false,
            allowsImages: true
        )
        let attachmentPolicyRow = try require(
            byGUID["attachment-row"]?.first,
            "Missing attachment policy row"
        )
        try expect(
            ROBMessagesBridgePolicy.rejection(
                for: attachmentPolicyRow,
                configuration: imageConfiguration,
                now: Date(),
                seenGUIDs: []
            ) == nil,
            "A supported single image with image permission did not pass policy"
        )
        try expect(
            rejection("participant-mismatch") == .participantMismatch,
            "A mismatched message sender/chat participant passed policy"
        )
        try expect(
            rejection("wrong-route-account") == .wrongAccount,
            "Message account metadata overrode a mismatched chat route account"
        )
        try expect(
            rejection("ambiguous-chat-join") == .ambiguousChat,
            "A message joined to multiple chats retained a routable destination"
        )
        try expect(rejection("missing-date") == .stale, "A row without a date passed policy")
        try expect(rejection("future-date") == .stale, "A far-future row passed policy")
    }

    private static func attributedArchive(text: String) -> Data {
        attributedArchive(
            encodedText: Data(text.utf8),
            attributedLength: text.utf16.count
        )
    }

    private static func attributedArchive(
        encodedText: Data,
        attributedLength: Int,
        encodedByteLength: [UInt8]? = nil
    ) -> Data {
        var archive = Data(base64Encoded: "BAtzdHJlYW10eXBlZIHoA4QBQISEhBJOU0F0dHJpYnV0ZWRTdHJpbmcAhIQITlNPYmplY3QAhZKEhIQITlNTdHJpbmcBlIQBKw==")!
        archive.append(contentsOf: encodedByteLength ?? typedStreamInteger(encodedText.count))
        archive.append(encodedText)
        archive.append(contentsOf: [0x86, 0x84, 0x02, 0x69, 0x49, 0x01])
        archive.append(contentsOf: typedStreamInteger(attributedLength))
        archive.append(contentsOf: [
            0x92, 0x84, 0x84, 0x84, 0x0C,
            0x4E, 0x53, 0x44, 0x69, 0x63, 0x74, 0x69, 0x6F, 0x6E, 0x61, 0x72, 0x79,
            0x00, 0x94, 0x84, 0x01, 0x69, 0x00, 0x86, 0x86,
        ])
        return archive
    }

    private static func typedStreamInteger(_ value: Int) -> [UInt8] {
        precondition(value >= 0 && value <= Int(UInt32.max))
        if value <= 0x7F { return [UInt8(value)] }
        if value <= 0x7FFF {
            return [0x81, UInt8(value & 0xFF), UInt8((value >> 8) & 0xFF)]
        }
        return [
            0x82,
            UInt8(value & 0xFF),
            UInt8((value >> 8) & 0xFF),
            UInt8((value >> 16) & 0xFF),
            UInt8((value >> 24) & 0xFF),
        ]
    }

    private static func resetFixtureDefaults() {
        for key in defaultsKeys {
            UserDefaults.standard.removeObject(forKey: key)
        }
    }

    private static func settleWorkerQueues() async throws {
        try await Task.sleep(nanoseconds: 50_000_000)
    }

    private static func waitUntil(
        _ failure: String,
        attempts: Int = 1_000,
        predicate: () -> Bool
    ) async throws {
        for _ in 0..<attempts {
            if predicate() { return }
            try await Task.sleep(nanoseconds: 2_000_000)
        }
        throw ProductionFixtureFailure.failed(failure)
    }

    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        if !condition() {
            throw ProductionFixtureFailure.failed(message)
        }
    }

    private static func require<T>(_ value: T?, _ message: String) throws -> T {
        guard let value else { throw ProductionFixtureFailure.failed(message) }
        return value
    }
}
