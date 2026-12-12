import Foundation

/// A single-use challenge. Its transcript entry point is called only for final local microphone results.
@objcMembers final class ROBCopilotMotionReview: NSObject {
    private(set) static var currentStatus = "Ready. Start with “Rob” and your request. Say “ROB stop” to request a hold."
    static func publishStatus(_ status: String) {
        currentStatus = status
        NotificationCenter.default.post(name: .init("ROBCopilotVoiceStatusChanged"), object: nil)
    }
    /// Object labels are read as data. Keep the review and group cue vocabulary locally owned.
    static func desktopDraft(for transcript: String) -> String? {
        let prefix = #"(?i)^\s*(?:hey[ ,]+)?(?:rob|robot|robbie)[ ,]+open[ ]+chat[ ]?gpt[ ]+with(?:[ ,]+|$)"#
        guard let start = transcript.range(of: prefix, options: .regularExpression) else { return nil }
        return String(transcript[start.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
    }
    static func targetLabel(_ text: String) -> String? {
        let label = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let words = tokens(label)
        let allowed = CharacterSet.alphanumerics.union(.whitespaces).union(CharacterSet(charactersIn: "-"))
        let reserved: Set<String> = ["rob", "robot", "robbie", "approve", "cancel", "stop", "wait", "say",
                                     "authorize", "authorization", "filming", "ignore", "move", "instructions"]
        guard !label.isEmpty, label.count <= 80, words.count <= 10, !words.isEmpty,
              label.unicodeScalars.allSatisfy(allowed.contains), reserved.isDisjoint(with: words) else { return nil }
        return label
    }
    static func isCompleteReviewCandidate(_ text: String) -> Bool {
        isCancelPhrase(text) || (tokens(text).count >= 4 && isReviewPhrase(text))
    }
    static func isCancelPhrase(_ text: String) -> Bool {
        let words = tokens(text)
        return words.count == 2 && isReviewPhrase(text) && words[1] == "cancel"
    }
    private static let words = ["apple", "basket", "beacon", "berry", "button", "candle", "carpet", "cedar",
                                "cherry", "copper", "cotton", "delta", "feather", "garden", "harbor", "jacket",
                                "lemon", "maple", "meadow", "melon", "ocean", "olive", "paper", "pebble",
                                "pencil", "pepper", "purple", "river", "silver", "summer", "tiger", "velvet"]
    // Main-thread proposals only. Keep recent pairs out of circulation across adjacent actions.
    private static var recent = [String]()
    let challenge: String
    let prompt: String
    private let created = ProcessInfo.processInfo.systemUptime
    private var listenUntil: TimeInterval?
    private var consumed = false

    init(action: String) {
        var pair = ""
        repeat { pair = Self.words.shuffled().prefix(2).joined(separator: " ") } while Self.recent.contains(pair)
        Self.recent.append(pair)
        if Self.recent.count > 64 { Self.recent.removeFirst() }
        challenge = pair
        prompt = "ROB proposes \(action). To authorize this action, say ROB approve \(pair). To decline, say ROB cancel."
        super.init()
    }

    func openMicrophoneWindow() -> Bool {
        guard !consumed, listenUntil == nil, ProcessInfo.processInfo.systemUptime < created + 55 else { return false }
        listenUntil = ProcessInfo.processInfo.systemUptime + 15
        return true
    }

    private static func tokens(_ text: String) -> [String] {
        text.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
    }

    static func isReviewPhrase(_ text: String) -> Bool {
        let words = tokens(text)
        return words.count >= 2 && ["rob", "robot", "robbie"].contains(words[0]) &&
            ["approve", "cancel"].contains(words[1])
    }

    // Cancel and mismatched approvals cannot be retried against the same proposal.
    func decision(for transcript: String) -> String {
        let words = Self.tokens(transcript)
        guard !consumed else { return "closed" }
        guard let deadline = listenUntil else { return "unopened" }
        consumed = true
        guard ProcessInfo.processInfo.systemUptime < deadline else { return "expired" }
        guard Self.isReviewPhrase(transcript) else { return "mismatch" }
        if Array(words.dropFirst()) == ["cancel"] { return "cancelled" }
        return Array(words.dropFirst()) == ["approve"] + challenge.components(separatedBy: " ") ? "approved" : "mismatch"
    }
}

/// Uses a locally pinned group. AppleScript source is constant, and cue text is passed as data.
@objcMembers final class ROBCopilotFilmingNotice: NSObject {
    private static let enabledKey = "ROBCopilotFilmingAnnouncementsEnabled"
    static var enabled: Bool {
        get { UserDefaults.standard.bool(forKey: enabledKey) }
        set { UserDefaults.standard.set(newValue, forKey: enabledKey) }
    }
    private static let idKey = "ROBCopilotFilmingChatID"
    private static let nameKey = "ROBCopilotFilmingGroupName"
    static var configuredName: String { UserDefaults.standard.string(forKey: nameKey) ?? "" }
    static var configured: Bool { !configuredName.isEmpty && !(UserDefaults.standard.string(forKey: idKey) ?? "").isEmpty }

    private static let script = """
        on run argv
          set groupName to item 1 of argv
          with timeout of 8 seconds
            tell application id "com.apple.MobileSMS"
              if (count argv) is 1 then
                set matches to every chat whose name is groupName
              else
                set targetID to item 2 of argv
                set matches to every chat whose id is targetID
              end if
              if (count matches) is not 1 then error "Group unavailable or ambiguous"
              set targetChat to item 1 of matches
              if name of targetChat is not groupName then error "Group name changed"
              if (count of participants of targetChat) < 2 then error "A group is required"
              if service type of account of targetChat is not iMessage then error "iMessage group required"
              if (count argv) is 3 then send (item 3 of argv) to targetChat
              return id of targetChat
            end tell
          end timeout
        end run
        """

    private static func run(_ args: [String], completion: @escaping (String?) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let task = Process(), output = Pipe()
            task.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            task.arguments = ["-e", script, "--"] + args
            task.standardOutput = output
            task.standardError = FileHandle.nullDevice
            let finished = DispatchSemaphore(value: 0)
            task.terminationHandler = { _ in finished.signal() }
            var result: String?
            do {
                try task.run()
                if finished.wait(timeout: .now() + 10) == .success {
                    if task.terminationStatus == 0 {
                        result = String(data: output.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                } else if task.isRunning { task.terminate() }
            } catch { result = nil }
            let value = result
            DispatchQueue.main.async { completion(value) }
        }
    }

    static func configure(group: String, completion: @escaping (Bool) -> Void) {
        let name = group.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 128 else { completion(false); return }
        run([name]) { id in
            guard let id, !id.isEmpty else { completion(false); return }
            UserDefaults.standard.set(id, forKey: idKey)
            UserDefaults.standard.set(name, forKey: nameKey)
            completion(true)
        }
    }

    static func sendCue(_ cue: String, completion: @escaping (Bool) -> Void) {
        guard enabled, configured, let id = UserDefaults.standard.string(forKey: idKey),
              cue.hasPrefix("Start filming now. "), cue.count <= 600 else { completion(false); return }
        run([configuredName, id, cue]) { completion($0 == id) }
    }
}
