import Foundation

@main enum ROBCopilotRoomAttentionTests {
    static func main() {
        typealias Scene = ROBCopilotRoomAttention.Scene
        func sample(_ t: Double, _ people: Int = 0, _ x: Double? = nil, detail: Double? = nil) -> Scene {
            Scene(captured: t, people: people, headX: x, interestX: detail)
        }
        let planner = ROBCopilotRoomAttention()
        func next(_ s: Scene, now: Double, since: Double = 0, current: Double = 0,
                  left: Double = 8, right: Double = -8) -> Double? {
            planner.plan(s, at: now, since: since, current: current, left: left, right: right)
        }
        precondition(ROBCopilotRoomAttention.describe(scene: nil, now: 1)["available"] as? Bool == false)
        precondition(ROBCopilotRoomAttention.describe(scene: sample(1), now: 3)["observation"] as? String == "stale")
        precondition(ROBCopilotRoomAttention.describe(scene: sample(3, 1, 0.15), now: 3.1)["view_region"] as? String == "left")
        precondition(next(sample(1,1,0.2), now: 3) == nil)
        precondition(next(sample(3,1,0.2), now: 3, since: 3) == nil)
        precondition(next(sample(4,2), now: 4) == nil && next(sample(4.5,1), now: 4.5) == nil)
        precondition(next(sample(5,1,0.5), now: 5) == nil)
        precondition(next(sample(6,1,0.1), now: 6) == 3)
        precondition(next(sample(6,1,0.1), now: 7) == nil)
        precondition(next(sample(7,1,0.9), now: 7, current: 3) == 0)
        precondition(next(sample(7.1,1,0.1), now: 7.1) == nil)
        precondition(next(sample(8,0,detail:0), now: 8, left:1.5) == 1.5)
        let survey = ROBCopilotRoomAttention()
        var position = 0.0
        var extremes = Set<Int>()
        for i in 0..<12 {
            let t = 100 + Double(i)
            if let new = survey.plan(sample(t), at:t, since:t-0.1, current:position, left:5, right:-4) {
                precondition(abs(new - position) <= 3 && (-4...5).contains(new))
                position = new; extremes.insert(Int(new))
            }
        }
        precondition(extremes.contains(5) && extremes.contains(-4))

        ROBCopilotRoomAttention.invalidate()
        let first = ProcessInfo.processInfo.systemUptime
        ROBCopilotRoomAttention.record(captured:first, people:1, headX:0.7, interestX:nil)
        precondition(ROBCopilotRoomAttention.sceneStatus()["people_seen"] as? Int == 1)
        ROBCopilotRoomAttention.invalidate()
        ROBCopilotRoomAttention.record(captured:first, people:1, headX:0.7, interestX:nil)
        precondition(ROBCopilotRoomAttention.sceneStatus()["available"] as? Bool == false)
        print("Passive scene freshness and invalidation, dynamic orientation, ambiguous-person hold, survey coverage, settle and range limits passed.")

        let visit = ROBVisitorGreeting()
        func arrival(_ t: Double, _ people: Int) -> Bool {
            visit.hasArrival(in: sample(t, people), at: t + 0.35)
        }
        precondition(!arrival(1, 1) && !arrival(2, 1))
        precondition(!visit.hasArrival(in: sample(2, 1), at: 2.9))
        precondition(arrival(3, 1))
        visit.didQueue(at: 3.35)
        precondition(!arrival(4, 1) && !arrival(5, 0) && !arrival(6, 1))
        precondition(!visit.hasArrival(in: sample(6, 0), at: 75))
        precondition(!arrival(76, 0) && !arrival(77, 1) && !arrival(79, 1))
        for t in 80...90 { precondition(!arrival(Double(t), 0)) }
        precondition(!arrival(91, 2) && arrival(93, 2))
        visit.didQueue(at: 93.35)
        for t in 94...104 { precondition(!arrival(Double(t), 0)) }
        for t in 105...152 { precondition(!arrival(Double(t), 1)) }
        precondition(arrival(154, 1))
        visit.dismissVisit()
        precondition(!arrival(155, 1) && !arrival(157, 1))
        precondition(visit.completedGreetings == 0)
        precondition(!visit.didFinishSpeaking(at: 158, microphoneGeneration: 4))
        for greeting in ["Hello!", "Hi", "Hey there.", "Rob, hello", "Hi there, Rob!", "Hello back",
                         "What's the weather?", "What brings you here?", "It's lovely to see you"] {
            visit.didQueue(at: 200)
            precondition(!visit.consumeGreetingReply(greeting, at: 200.2, microphoneGeneration: 4))
            precondition(visit.didFinishSpeaking(at: 201, microphoneGeneration: 4))
            precondition(!visit.consumeGreetingReply("…", at: 202, microphoneGeneration: 4))
            precondition(visit.consumeGreetingReply(greeting, at: 210.99, microphoneGeneration: 4))
            precondition(!visit.consumeGreetingReply(greeting, at: 210.99, microphoneGeneration: 4))
        }
        precondition(visit.completedGreetings == 9)
        visit.didQueue(at: 220)
        precondition(visit.didFinishSpeaking(at: 221, microphoneGeneration: 4))
        precondition(!visit.consumeGreetingReply("hello", at: 231, microphoneGeneration: 4))
        visit.didQueue(at: 240)
        precondition(visit.didFinishSpeaking(at: 241, microphoneGeneration: 4))
        precondition(!visit.consumeGreetingReply("hello", at: 242, microphoneGeneration: 5))
        precondition(!visit.consumeGreetingReply("hello", at: 243, microphoneGeneration: 4))
        visit.didQueue(at: 260)
        precondition(visit.didFinishSpeaking(at: 261, microphoneGeneration: 5))
        visit.dismissVisit()
        precondition(!visit.consumeGreetingReply("hello", at: 262, microphoneGeneration: 5))
        func resume(_ text: String, at time: Double, people: Int = 1, age: Double = 0, microphone: UInt = 7) -> Bool {
            visit.canResumeQuestion(text, in: sample(time - age, people), at: time, microphoneGeneration: microphone)
        }
        visit.didQueue(at: 300)
        precondition(!resume("Where are we", at: 300.1))
        precondition(visit.didFinishSpeaking(at: 301, microphoneGeneration: 7))
        precondition(!visit.consumeGreetingReply("What can you tell me about clouds", at: 311, microphoneGeneration: 7))
        precondition(resume("What can you tell me about clouds", at: 311))
        visit.cancelImmediateReply() // The ordinary 45-second conversation idled.
        precondition(resume("How are rainbows made", at: 370))
        precondition(resume("Can you explain clouds", at: 599.99))
        precondition(!resume("What makes clouds", at: 601))
        precondition(!resume("I'm talking to someone else.", at: 380))
        precondition(!resume("What a sunny day", at: 380))
        precondition(!resume("When I got home it was sunny", at: 380))
        precondition(!resume("How lovely", at: 380))
        precondition(!resume("Look over here", at: 380))
        precondition(!resume("What makes clouds", at: 380, people: 0))
        precondition(resume("What makes clouds", at: 380, people: 2))
        precondition(!resume("What makes clouds", at: 380, age: 1.26))
        precondition(!resume("What makes clouds", at: 380, microphone: 8))
        for t in 390...401 { precondition(!arrival(Double(t), 0)) }
        precondition(!resume("What makes clouds", at: 403))
        visit.didQueue(at: 405)
        precondition(visit.didFinishSpeaking(at: 406, microphoneGeneration: 7))
        visit.dismissVisit()
        precondition(!resume("What makes clouds", at: 420))
        visit.didQueue(at: 700)
        precondition(visit.didFinishSpeaking(at: 701, microphoneGeneration: 7))
        visit.didAcceptConversation(in: sample(990, 3), at: 990, microphoneGeneration: 7)
        precondition(resume("How does that work", at: 1200, people: 2))
        visit.didAcceptConversation(in: sample(1250, 0), at: 1250, microphoneGeneration: 7)
        visit.didAcceptConversation(in: sample(1260, 2), at: 1263, microphoneGeneration: 7)
        precondition(!resume("How does that work", at: 1290))
        visit.didAcceptConversation(in: sample(1291, 2), at: 1291, microphoneGeneration: 7)
        precondition(!resume("How does that work", at: 1300))
        print("Visitor arrival, speech receipt, one-use greeting reply, timeout, recording change and Stop passed.")
        print("Same-visit questions after idle, fresh group presence, five-minute renewal and expiry, departure and dismissal passed.")
    }
}
