import Foundation

/// Ephemeral, anonymous observations from the front camera. No image or identity survives inference.
@objc(ROBCopilotRoomAttention)
final class ROBCopilotRoomAttention: NSObject {
    struct Scene {
        let captured: TimeInterval
        let people: Int
        let headX: Double?
        let interestX: Double?

        var observation: String {
            if people > 1 { return "multiple_people" }
            if people == 1 { return headX == nil ? "uncertain_person" : "one_head" }
            return interestX == nil ? "no_person_detected" : "room_detail"
        }
    }

    private static let lock = NSLock()
    private static var latest: Scene?
    private static var invalidateBefore: TimeInterval = 0
    private static let freshSeconds: TimeInterval = 1.25

    static func record(captured: TimeInterval, people: Int, headX: Double?, interestX: Double?) {
        let age = ProcessInfo.processInfo.systemUptime - captured
        guard (0...freshSeconds).contains(age), people >= 0 else { return }
        let valid: (Double?) -> Double? = { value in
            guard let value, value.isFinite, (0...1).contains(value) else { return nil }
            return value
        }
        lock.lock()
        defer { lock.unlock() }
        guard captured > invalidateBefore, latest.map({ captured > $0.captured }) ?? true else { return }
        latest = Scene(captured: captured, people: people, headX: people == 1 ? valid(headX) : nil,
                       interestX: people == 0 ? valid(interestX) : nil)
    }

    static func invalidate() {
        lock.lock()
        latest = nil
        invalidateBefore = ProcessInfo.processInfo.systemUptime
        lock.unlock()
    }

    fileprivate static func scene() -> Scene? {
        lock.lock()
        defer { lock.unlock() }
        return latest
    }

    @objc static func sceneStatus() -> NSDictionary {
        describe(scene: scene(), now: ProcessInfo.processInfo.systemUptime) as NSDictionary
    }

    static func describe(scene: Scene?, now: TimeInterval) -> [String: Any] {
        guard let scene else { return ["available": false, "observation": "unavailable"] }
        let age = now - scene.captured
        guard age.isFinite, (0...freshSeconds).contains(age) else {
            return ["available": false, "observation": "stale"]
        }
        var status: [String: Any] = ["available": true, "observation": scene.observation,
                                     "people_seen": scene.people, "age_ms": Int(age * 1000)]
        if let x = scene.headX ?? scene.interestX {
            status["view_region"] = x < 0.40 ? "left" : x > 0.60 ? "right" : "center"
        }
        return status
    }

    private var lastObserved: TimeInterval = -.infinity
    private var dwellUntil: TimeInterval = 0
    private var seenSectors = [0, 0, 0]
    private var surveyTarget: Double?
    private var interestRegion: Int?

    /// Output is a relative pan suggestion. The reviewed native session owns range, expiry and all writes.
    @objc(nextPanAt:since:current:leftLimit:rightLimit:)
    func nextPan(at now: TimeInterval, since settled: TimeInterval, current: Double, leftLimit: Double,
                 rightLimit: Double) -> NSNumber? {
        guard let sample = Self.scene(),
              let target = plan(sample, at: now, since: settled, current: current, left: leftLimit, right: rightLimit)
        else { return nil }
        return NSNumber(value: target)
    }

    func plan(_ sample: Scene, at now: TimeInterval, since settled: TimeInterval, current: Double,
              left: Double, right: Double) -> Double? {
        guard now.isFinite, settled.isFinite, current.isFinite, right.isFinite, left.isFinite,
              right <= 0, left >= 0, right <= current + 0.05, current <= left + 0.05,
              left - right >= 0.1, now >= dwellUntil, sample.captured > max(lastObserved, settled),
              (0...Self.freshSeconds).contains(now - sample.captured) else { return nil }
        lastObserved = sample.captured
        let sector = current > left * 0.45 ? 0 : current < right * 0.45 ? 2 : 1
        seenSectors[sector] += 1

        let target: Double
        if sample.people > 0 {
            surveyTarget = nil
            interestRegion = nil
            guard sample.people == 1, let x = sample.headX, abs(x - 0.5) > 0.10 else { return nil }
            target = current + (0.5 - x) * 9
        } else {
            let region = sample.interestX.map { $0 < 0.34 ? 0 : $0 > 0.66 ? 2 : 1 }
            let newDetail = region != nil && region != 1 && region != interestRegion
            interestRegion = region
            if newDetail, let x = sample.interestX {
                surveyTarget = nil
                target = current + (0.5 - x) * 8
            } else {
                if let goal = surveyTarget, abs(goal - current) <= 0.15 { surveyTarget = nil }
                if surveyTarget == nil {
                    let candidates = [(0, left), (2, right)].filter { abs($0.1 - current) > 0.15 }
                    surveyTarget = candidates.min { lhs, rhs in
                        if seenSectors[lhs.0] != seenSectors[rhs.0] { return seenSectors[lhs.0] < seenSectors[rhs.0] }
                        return abs(lhs.1 - current) > abs(rhs.1 - current)
                    }?.1
                }
                guard let goal = surveyTarget else { return nil }
                target = goal
            }
        }
        let step = min(3.0, max(-3.0, target - current))
        let result = min(left, max(right, current + step))
        guard abs(result - current) >= 0.10 else { return nil }
        dwellUntil = now + (sample.people == 0 ? 0.85 : 0.45)
        return result
    }
}

/// A visit starts with sustained front-camera body observations and ends only
/// after the camera actually observes an empty area. Lost frames cannot rearm it.
@objc(ROBVisitorGreeting)
final class ROBVisitorGreeting: NSObject {
    static let preference = "ROBGreetPeopleOnSight"
    private static let questionIdleInterval: TimeInterval = 5 * 60
    @objc static var enabled: Bool { UserDefaults.standard.bool(forKey: preference) }

    private var lastCapture: TimeInterval?
    private var occupied: Bool?
    private var intervalStart: TimeInterval = 0
    private var dismissed = false
    private var nextGreeting: TimeInterval = 0
    private var greetingQueued = false
    private var replyDeadline: TimeInterval?
    private var questionDeadline: TimeInterval?
    private var replyMicrophoneGeneration: UInt = 0
    @objc private(set) var completedGreetings = 0
    @objc var hasGreetedVisit: Bool { questionDeadline != nil }

    @objc func dismissVisit() {
        dismissed = true
        occupied = nil
        cancelGreetingReply()
    }

    @objc func didQueue(at now: TimeInterval) {
        dismissed = true
        nextGreeting = now + 60
        cancelGreetingReply()
        greetingQueued = true
    }

    @objc func cancelGreetingReply() {
        questionDeadline = nil
        cancelImmediateReply()
    }

    @objc func cancelImmediateReply() {
        greetingQueued = false
        replyDeadline = nil
    }

    @objc(didFinishSpeakingAt:microphoneGeneration:)
    func didFinishSpeaking(at now: TimeInterval, microphoneGeneration: UInt) -> Bool {
        guard greetingQueued else { return false }
        greetingQueued = false
        completedGreetings += 1
        replyDeadline = now + 10
        questionDeadline = now + Self.questionIdleInterval
        replyMicrophoneGeneration = microphoneGeneration
        return true
    }

    @objc(consumeGreetingReply:at:microphoneGeneration:)
    func consumeGreetingReply(_ text: String, at now: TimeInterval, microphoneGeneration: UInt) -> Bool {
        guard replyDeadline != nil || questionDeadline != nil else { return false }
        guard microphoneGeneration == replyMicrophoneGeneration else {
            cancelGreetingReply()
            return false
        }
        guard let deadline = replyDeadline, now < deadline else { return false }
        guard text.rangeOfCharacter(from: .alphanumerics) != nil else { return false }
        replyDeadline = nil
        return true
    }

    @objc(canResumeQuestionsAt:microphoneGeneration:)
    func canResumeQuestions(at now: TimeInterval, microphoneGeneration: UInt) -> Bool {
        canResumeQuestions(in: ROBCopilotRoomAttention.scene(), at: now, microphoneGeneration: microphoneGeneration)
    }

    private func canResumeQuestions(in scene: ROBCopilotRoomAttention.Scene?, at now: TimeInterval,
                                    microphoneGeneration: UInt) -> Bool {
        guard let questionDeadline, let scene else { return false }
        return now < questionDeadline && microphoneGeneration == replyMicrophoneGeneration &&
            scene.people > 0 && (0...1.25).contains(now - scene.captured)
    }

    @objc(didAcceptConversationAt:microphoneGeneration:)
    func didAcceptConversation(at now: TimeInterval, microphoneGeneration: UInt) {
        didAcceptConversation(in: ROBCopilotRoomAttention.scene(), at: now, microphoneGeneration: microphoneGeneration)
    }

    func didAcceptConversation(in scene: ROBCopilotRoomAttention.Scene?, at now: TimeInterval, microphoneGeneration: UInt) {
        if canResumeQuestions(in: scene, at: now, microphoneGeneration: microphoneGeneration) {
            questionDeadline = now + Self.questionIdleInterval
        }
    }

    @objc(canResumeQuestion:at:microphoneGeneration:)
    func canResumeQuestion(_ text: String, at now: TimeInterval, microphoneGeneration: UInt) -> Bool {
        canResumeQuestion(text, in: ROBCopilotRoomAttention.scene(), at: now, microphoneGeneration: microphoneGeneration)
    }

    func canResumeQuestion(_ text: String, in scene: ROBCopilotRoomAttention.Scene?, at now: TimeInterval,
                           microphoneGeneration: UInt) -> Bool {
        guard canResumeQuestions(in: scene, at: now, microphoneGeneration: microphoneGeneration) else { return false }
        // On-device dictation often omits question marks. Check the start of
        // the final utterance so a conversational statement cannot wake ROB.
        let words = text.lowercased().split { !$0.isLetter && !$0.isNumber }
        guard words.count >= 2 else { return false }
        if words[0] == "what", words[1] == "a" || words[1] == "an" { return false }
        let questionMark = text.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("?")
        let auxiliary: [Substring] = ["can", "could", "would", "will", "do", "does", "did", "is", "are", "have", "has", "should"]
        if ["what", "where", "when", "why", "who", "whose", "which", "how"].contains(words[0]) {
            if questionMark { return true }
            // “When I got home ...” and similar fragments occur in ordinary background conversation.
            if ["i", "we", "you", "he", "she", "they"].contains(words[1]) { return false }
            if words[0] == "how" {
                if ["to", "come", "about"].contains(words[1]) { return true }
                return words.dropFirst().prefix(5).contains { auxiliary.contains($0) || ["was", "were", "s", "re"].contains($0) }
            }
            return true
        }
        return auxiliary.contains(words[0]) && (words[1] == "you" || words[1] == "it" || questionMark)
    }

    @objc(isGreetingReply:)
    static func isGreetingReply(_ text: String) -> Bool {
        var words = text.lowercased().split { !$0.isLetter && !$0.isNumber }
        if words.first == "rob" { words.removeFirst() }
        if words.last == "rob" { words.removeLast() }
        return ["hello", "hello there", "hello back", "hi", "hi there", "hey there"].contains(words.joined(separator: " "))
    }

    @objc func hasArrival(at now: TimeInterval) -> Bool {
        hasArrival(in: ROBCopilotRoomAttention.scene(), at: now)
    }

    func hasArrival(in scene: ROBCopilotRoomAttention.Scene?, at now: TimeInterval) -> Bool {
        guard let scene, (0...1.25).contains(now - scene.captured) else {
            occupied = nil
            return false
        }
        if let lastCapture, scene.captured <= lastCapture { return false }
        let present = scene.people > 0
        if occupied != present || scene.captured - (lastCapture ?? scene.captured) > 2.25 {
            intervalStart = scene.captured
        }
        occupied = present
        lastCapture = scene.captured
        let duration = scene.captured - intervalStart
        if !present && duration >= 10 {
            dismissed = false
            cancelGreetingReply()
        }
        return present && duration >= 1.25 && !dismissed && now >= nextGreeting
    }
}
