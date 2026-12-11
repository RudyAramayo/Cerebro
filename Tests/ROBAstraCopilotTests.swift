import Foundation

/// The test executable also impersonates the CLI child over stdin/stdout.
/// No provider, camera, socket or hardware is used.
final class ROBLocalObservationStore {
    static let shared = ROBLocalObservationStore()
    var snapshots = 0
    var ageMilliseconds = 0.0
    var afterSnapshot: (() -> Void)?
    static let jpeg = "/9j/Zml4dHVyZf/Z"
    var nextError: Error?
    func cancelFrontCapture(owner: UUID) {}
    func captureFront(owner: UUID, maximumAge: Double, maximumVisualEdge: Int?,
                  completion: @escaping (Result<[String: Any], Error>) -> Void) {
        precondition(maximumAge == 1200)
        snapshots += 1
        if let error = nextError { nextError = nil; completion(.failure(error)); return }
        let capture = Date().timeIntervalSince1970 * 1000 - ageMilliseconds
        afterSnapshot?()
        completion(.success(["camera": "front", "timestamp_kind": "sensor_capture",
                             "captured_at_ms": capture, "jpeg_base64": Self.jpeg]))
    }
}

/// For test agents detached from their login session's preferences service.
/// Settings writes are visible to the next budget instance in this process.
private final class InProcessFixtureDefaults: UserDefaults {
    override func synchronize() -> Bool { true }
}

@main
enum ROBAstraCopilotTests {
    typealias Object = [String: Any]

    static let profile = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Cerebro/Cerebro-Copilot.md")
    static let history = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    static func emit(_ packet: Object) {
        var bytes = try! JSONSerialization.data(withJSONObject: packet)
        bytes.append(10)
        FileHandle.standardOutput.write(bytes)
    }

    static func fixture() {
        var number = 0
        var features: [String: Bool] = [:]
        for (key, value) in zip(CommandLine.arguments, CommandLine.arguments.dropFirst()) where key == "--disable" {
            features[value] = false
        }
        var thread = UUID().uuidString
        let child = URL(fileURLWithPath: CommandLine.arguments[0])
        let mode = child.lastPathComponent
        let frameTest = mode == "one-frame"
        func record(_ event: String) {
            let file = child.deletingLastPathComponent().appendingPathComponent("frame-wire-events")
            let prior = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
            try! (prior + event + "\n").write(to: file, atomically: true, encoding: .utf8)
        }
        var turn = ""
        var utterance = ""
        func call(_ request: Int, _ callID: String, _ tool: String, _ arguments: Object, turnID: String? = nil) {
            emit(["id": request, "method": "item/tool/call", "params": ["threadId": thread,
                 "turnId": turnID ?? turn, "callId": callID, "tool": tool, "arguments": arguments]])
        }
        func done(_ text: String) {
            emit(["method": "item/completed", "params": ["threadId": thread, "turnId": turn,
                                                          "item": ["type": "agentMessage", "text": text, "phase": "final_answer"]]])
            emit(["method": "turn/completed", "params": ["threadId": thread, "turn": ["id": turn, "status": "completed"]]])
        }
        while let line = readLine() {
            let packet = try! JSONSerialization.jsonObject(with: Data(line.utf8)) as! Object
            guard let id = packet["id"] as? Int else { continue }
            let args = packet["params"] as? Object ?? [:]
            func reply(_ value: Object) { emit(["id": id, "result": value]) }
            switch packet["method"] as? String {
            case "initialize": reply([:])
            case "account/read": reply(["account": ["type": mode == "api-key" ? "apiKey" : "chatgpt"], "userId": "synthetic"])
            case "thread/unsubscribe":
                precondition((mode == "credit" || frameTest) && args["threadId"] as? String == thread)
                thread = UUID().uuidString
                reply(["status": "unsubscribed"])
            case "account/rateLimits/read":
                precondition(mode == "credit" || mode == "unknown-balance" || frameTest)
                let credits: Object = ["hasCredits": true, "unlimited": false, "balance": mode == "unknown-balance" ? "unknown" : "100"]
                reply(["rateLimits": ["credits": credits]])
            case "account/usage/read":
                precondition((mode == "credit" || frameTest) && args["threadId"] as? String == thread)
                if frameTest { record("usage") }
                reply(["threadUsage": ["threadId": thread, "estimatedUsageCreditsMicros": 450000]])
            case "config/read":
                reply(["config": ["features": features, "web_search": "disabled", "forced_login_method": "chatgpt",
                                  "mcp_servers": ["external": ["enabled": true]]]])
            case "thread/start":
                precondition((args["baseInstructions"] as? String)?.contains("Expressive head and attention") == true)
                precondition((number == 0 || mode == "credit" || frameTest) && args["model"] as? String == "gpt-6.2-astra")
                precondition(args["ephemeral"] as? Bool == true && args["sandbox"] as? String == "read-only")
                let config = args["config"] as! Object, servers = config["mcp_servers"] as! Object
                precondition((servers["external"] as! Object)["enabled"] as? Bool == false)
                let tools = args["dynamicTools"] as! [Object]
                if frameTest {
                    precondition(tools.isEmpty)
                    record("restricted-thread")
                } else {
                    precondition(tools.contains { $0["name"] as? String == "front_view" })
                }
                reply(["thread": ["id": thread], "model": "gpt-6.2-astra", "modelProvider": "openai",
                       "sandbox": ["type": "readOnly", "networkAccess": false]])
            case "mcpServerStatus/list":
                reply(["data": [["runtimeStatus": mode == "extra-tools" ? "connected" : "disabled", "tools": [:]]], "nextCursor": NSNull()])
            case "turn/start":
                number += 1
                turn = UUID().uuidString
                let items = args["input"] as! [Object]
                utterance = items.last!["text"] as! String
                precondition(args["threadId"] as? String == thread)
                if frameTest {
                    precondition(number == 1 && args["effort"] as? String == "ultra")
                    precondition(args["model"] as? String == "gpt-6.2-astra")
                    precondition(items.compactMap { $0["type"] as? String } == ["text", "image", "text"])
                    precondition(items[1]["url"] as? String == "data:image/jpeg;base64," + ROBLocalObservationStore.jpeg)
                    precondition(items[0]["text"] as? String != nil && utterance.hasPrefix("Describe one visible object"))
                    let prompt = items.compactMap { $0["text"] as? String }.joined()
                    precondition(!prompt.contains("fixture-prior-dialogue") && !prompt.contains("Cerebro historical conversation checkpoint"))
                    record("image-turn")
                    reply(["turn": ["id": turn]])
                    call(605, "unsolicited-robot-control", "arm_control", ["command": "prepare"])
                    continue
                }
                if mode == "credit" {
                    precondition(args["effort"] as? String == "ultra")
                    precondition(items.filter { $0["type"] as? String == "image" }.count == 1)
                    reply(["turn": ["id": turn]])
                    done("WAIT")
                    continue
                }
                if mode == "visual" {
                    precondition(items.allSatisfy { $0["type"] as? String != "image" })
                    let context = items.compactMap { $0["text"] as? String }.joined()
                    precondition(!context.contains("private-fixture-uuid") && !context.contains(ROBLocalObservationStore.jpeg))
                    reply(["turn": ["id": turn]])
                    switch utterance {
                    case "Say hi to Keirie.":
                        precondition(number == 1 && context.contains("Do these colors match?"))
                        done("Hi, Keirie!")
                    case "Do these colors match?":
                        call(601, "old-quote", "front_view", ["request_quote":"What am I holding?"])
                    default: call(604, "one-attempt", "front_view", ["request_quote":utterance])
                    }
                    continue
                }
                if mode == "continuity" {
                    let current = items.last!["text"] as! String
                    let historyAttached = (items.first?["text"] as? String)?.hasPrefix("Cerebro historical conversation") == true
                    if current == "Check after restart" || current == "Check after rotation" {
                        precondition(number == 1 && historyAttached)
                        let checkpoint = items.first!["text"] as! String
                        precondition(checkpoint.contains("Remember my bench label is Tangerine") && checkpoint.contains("Previous reply"))
                    } else { precondition(!historyAttached) }
                    reply(["turn": ["id": turn]])
                    done("Previous reply from a completed turn.")
                    continue
                }
                if utterance == "Cancellation fixture" {
                    precondition(number == 1 && items.count == 2 && (items.first?["text"] as? String)?.contains("Second fixture turn") == true)
                    reply(["turn": ["id": turn]])
                    call(504, "active", "arm_control", ["command": "left_search_workspace"])
                    continue
                }
                if number == 1 {
                    precondition(items.last?["text"] as? String == "First fixture turn")
                    precondition((items.first?["text"] as? String)?.contains("uncertain_person") == true)
                }
                precondition(items.compactMap { $0["type"] as? String }.contains("image") == (number == 2))
                reply(["turn": ["id": turn]])
                switch number {
                case 1: call(498, "early-head", "camera_control", ["command": "orient", "pan_offsets_degrees": [-3]])
                case 2: done("Second turn in the same thread with one synthetic frame.")
                default: fatalError("Unexpected turn")
                }
            case nil:
                let result = packet["result"] as! Object
                switch id {
                case 605:
                    let items = result["contentItems"] as! [Object]
                    precondition(frameTest && result["success"] as? Bool == false && items.count == 1)
                    let body = try! JSONSerialization.jsonObject(with: Data((items[0]["text"] as! String).utf8)) as! Object
                    precondition(body["status"] as? String == "rejected" &&
                                 body["detail"] as? String == "Robot controls are unavailable during a camera test.")
                    record("native-call-rejected")
                    done("A synthetic green cup is visible.")
                case 601:
                    precondition(result["success"] as? Bool == false)
                    call(602, "new-quote", "front_view", ["request_quote":"these colors match"])
                case 602:
                    let items = result["contentItems"] as! [Object]
                    precondition(result["success"] as? Bool == true && items.count == 2)
                    precondition(items[0]["type"] as? String == "inputText" && items[1]["type"] as? String == "inputImage")
                    precondition(items[1]["imageUrl"] as? String == "data:image/jpeg;base64," + ROBLocalObservationStore.jpeg)
                    call(603, "another-frame", "front_view", ["request_quote":"these colors match"])
                case 603:
                    precondition(result["success"] as? Bool == false)
                    done("I inspected one synthetic view.")
                case 604:
                    precondition(result["success"] as? Bool == false)
                    precondition((result["contentItems"] as! [Object]).allSatisfy { $0["type"] as? String == "inputText" })
                    done("I received no image.")
                case 498:
                    precondition(result["success"] as? Bool == false)
                    call(499, "early-torso", "torso_control", ["command":"turn_relative", "degrees": 2])
                case 499:
                    precondition(result["success"] as? Bool == false)
                    call(501, "one", "arm_control", ["command": "raw_joint"])
                case 501:
                    precondition(result["success"] as? Bool == false)
                    call(502, "two", "arm_control", ["command": "status"], turnID: "stale-turn")
                case 502:
                    precondition(result["success"] as? Bool == false)
                    call(503, "three", "arm_control", ["command": "status"])
                case 503:
                    precondition(result["success"] as? Bool == true)
                    call(505, "three", "arm_control", ["command": "status"])
                case 505:
                    precondition(result["success"] as? Bool == false)
                    done("Fresh native state received once.")
                default: fatalError("Unexpected fixture response")
                }
            default: fatalError("Unexpected request")
            }
        }
    }

    static func main() {
        if CommandLine.arguments.contains("app-server") { fixture(); return }
        precondition(ROBAstraCopilot.admits("robot_capabilities", [:]))
        precondition(ROBAstraCopilot.admits("front_view", ["request_quote":"these colors match"]))
        precondition(!ROBAstraCopilot.admits("front_view", ["request_quote":"   "]))
        precondition(!ROBAstraCopilot.admits("front_view", ["request_quote":"this", "camera":"belly"]))
        precondition(ROBAstraCopilot.admits("arm_control", ["command": "right_pickup_can"]))
        precondition(ROBAstraCopilot.admits("camera_control", ["command": "status"]))
        precondition(ROBAstraCopilot.admits("camera_control", ["command": "orient", "pan_offsets_degrees": [-19.5, 8.0, 0.0]]))
        precondition(ROBAstraCopilot.admits("camera_control", ["command": "frame", "viewpoint": "hands"]))
        precondition(ROBAstraCopilot.admits("camera_control", ["command": "attention"]))
        for invalid in [["command": "pan_left_right"], ["command": "orient", "pan_offsets_degrees": [true]],
                        ["command": "orient", "pan_offsets_degrees": []], ["command": "frame", "viewpoint": "raw"]] as [Object] {
            precondition(!ROBAstraCopilot.admits("camera_control", invalid))
        }
        precondition(ROBAstraCopilot.admits("torso_control", ["command": "turn_relative", "degrees": -3.5]))
        precondition(!ROBAstraCopilot.admits("torso_control", ["command": "turn_relative", "degrees": 16]))
        precondition(!ROBAstraCopilot.admits("torso_control", ["command": "turn_relative", "degrees": true]))
        precondition(ROBAstraCopilot.admits("arm_reach_preview", ["arm": "left", "forward_cm": 6, "left_cm": 8, "up_cm": 0]))
        precondition(!ROBAstraCopilot.admits("arm_reach_preview", ["arm": "right", "forward_cm": 6, "left_cm": 8, "up_cm": 1]))
        precondition(ROBAstraCopilot.admits("arm_control", ["command": "right_recycle_can"]))
        precondition(ROBAstraCopilot.admits("loiter_control", ["command":"start", "duration_seconds":7, "radius_m":0.4]))
        precondition(!ROBAstraCopilot.admits("loiter_control", ["command":"start", "duration_seconds":1.5]))
        precondition(ROBAstraCopilot.admits("pour_preview", [:]))
        precondition(!ROBAstraCopilot.admits("pour_preview", ["execute": true]))
        precondition(!ROBAstraCopilot.admits("arm_control", ["command": "grab", "object": 42]))
        precondition(!ROBAstraCopilot.admits("arm_control", ["command": "left_recycle_can", "object": "unrelated"]))
        precondition(ROBAstraCopilot.admits("loiter_control", ["command": "start"]))
        precondition(!ROBAstraCopilot.admits("loiter_control", ["command": "start", "session_id": "prior"]))
        precondition(!ROBAstraCopilot.admits("loiter_control", ["command": "start", "speed": 1.0]))
        precondition(!ROBAstraCopilot.admits("loiter_control", ["command": "turn_left"]))
        precondition(ROBAstraCopilot.admits("loiter_control", ["command": "turn_right", "session_id": "current"]))
        let executable = URL(fileURLWithPath: CommandLine.arguments[0])
        let app = ROBAstraCopilot(executable: { executable }, profileURL: profile, historyDirectory: history)
        var calls = 0
        var cancellations = 0
        let observer = NotificationCenter.default.addObserver(forName: Notification.Name("ROBAstraCopilotTurnCancelled"),
                                                             object: app, queue: .main) { _ in cancellations += 1 }
        let tool: ROBAstraCopilot.Tool = { name, arguments, done in
            calls += 1
            precondition(name == "arm_control")
            if arguments["command"] as? String == "status" { done(["status": "fixture"]); return }
            precondition(arguments["command"] as? String == "left_search_workspace")
            app.cancel()
            done(["status": "stale"])
        }
        app.send("First fixture turn", includeFrontCamera: false, voiceContext: ["room_attention": ["observation":"uncertain_person"]], tool: tool) { first in
            precondition(first == "Fresh native state received once." && calls == 1)
            let stored = try! ROBCopilotHistory(directory: history).recall(account: "synthetic")!
            precondition(!stored.contains("uncertain_person") && stored.contains("First fixture turn"))
            app.send("Second fixture turn", includeFrontCamera: true, tool: tool) { second in
                precondition(second.hasPrefix("Second turn in the same thread") && ROBLocalObservationStore.shared.snapshots == 1)
                app.send("Cancellation fixture", includeFrontCamera: false, tool: tool) { last in
                    precondition(last == "Astra conversation stopped." && cancellations == 1 && calls == 2)
                    NotificationCenter.default.removeObserver(observer)
                    verifyRotationAndRestart(executable)
                }
            }
        }
        app.send("Overlapping message", includeFrontCamera: false, tool: tool) { precondition($0.contains("still responding")) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 12) { fatalError("Astra fixture timed out") }
        RunLoop.main.run()
    }

    static func verifyRotationAndRestart(_ executable: URL) {
        let folder = history.appendingPathComponent("checkpoint-fixture")
        try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let child = folder.appendingPathComponent("continuity")
        try! FileManager.default.createSymbolicLink(at: child, withDestinationURL: executable)
        func make() -> ROBAstraCopilot {
            ROBAstraCopilot(executable: { child }, profileURL: profile, historyDirectory: folder)
        }
        var app = make()
        let messages = ["Remember my bench label is Tangerine"] + (1...11).map { "Question " + String($0) }
            + ["Check after rotation", "Check after restart"]
        func run(_ index: Int) {
            if index == messages.count { app.cancel(); verifyVisualScope(executable); return }
            if index == messages.count - 1 { app.cancel(); app = make() }
            app.send(messages[index], includeFrontCamera: false, tool: { _, _, _ in fatalError("Recall requested an action") }) { reply in
                precondition(reply == "Previous reply from a completed turn.", reply)
                run(index + 1)
            }
        }
        run(0)
    }

    static func verifyVisualScope(_ executable: URL) {
        let folder = history.appendingPathComponent("visual-fixture")
        try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let child = folder.appendingPathComponent("visual")
        try! FileManager.default.createSymbolicLink(at: child, withDestinationURL: executable)
        let app = ROBAstraCopilot(executable: { child }, profileURL: profile, historyDirectory: folder)
        let store = ROBLocalObservationStore.shared
        let baseline = store.snapshots
        var receipts: [String] = []
        let observer = NotificationCenter.default.addObserver(forName: Notification.Name("ROBAstraCopilotNativeReceipt"),
                                                             object: app, queue: .main) { notice in
            precondition(notice.userInfo?.count == 2 && notice.userInfo?["tool"] as? String == "front_view")
            receipts.append(notice.userInfo!["status"] as! String)
        }
        let cases = [
            ("Do these colors match?", true, 1, "I inspected one synthetic view."),
            ("Say hi to Keirie.", true, 1, "Hi, Keirie!"),
            ("What is on the table?", false, 1, "I received no image."),
            ("Don't use the camera. What is on the table?", true, 1, "I received no image."),
            ("Have I moved the card?", true, 2, "I received no image."),
            ("Is my card in view?", true, 3, "I received no image.")
        ]
        func run(_ index: Int) {
            if index == cases.count {
                let checkpoint = try! ROBCopilotHistory(directory: folder).recall(account: "synthetic")!
                precondition(!checkpoint.contains(ROBLocalObservationStore.jpeg) && !checkpoint.contains("private-fixture-uuid"))
                precondition(receipts == ["rejected", "observed", "rejected", "rejected", "rejected", "unavailable", "rejected"])
                NotificationCenter.default.removeObserver(observer)
                app.cancel()
                verifyAuthenticationAndScope(executable)
                return
            }
            let (text, spoken, total, expected) = cases[index]
            var active = spoken
            store.ageMilliseconds = index == 4 ? 2_500 : 0
            store.afterSnapshot = index == 5 ? { active = false } : nil
            let context: Object = spoken ? ["source":"local_microphone", "interaction_id":"private-fixture-uuid",
                                            "room_attention":["available":true, "observation":"one_head"]] : [:]
            app.send(text, includeFrontCamera: index == 3, voiceContext: context, currentMicrophoneTurn: { active },
                     tool: { _, _, _ in fatalError("Vision invoked a native motion tool") }) { reply in
                precondition(reply == expected && store.snapshots == baseline + total, text + " " + reply)
                run(index + 1)
            }
        }
        run(0)
    }

    static func verifyCreditTransport(_ executable: URL) {
        let suite = "CerebroCreditFixture-" + UUID().uuidString
        let defaults: UserDefaults = CommandLine.arguments.contains("--in-process-defaults")
            ? InProcessFixtureDefaults(suiteName: suite)! : UserDefaults(suiteName: suite)!
        let budget = ROBCreditAutonomy(defaults: defaults)
        budget.configure(percent: 1, task: "", nextLaunch: true)
        let resumed = ROBCreditAutonomy(defaults: defaults)
        precondition(resumed.queued && !resumed.active)
        resumed.launch()
        precondition(resumed.active && !ROBCreditAutonomy(defaults: defaults).queued)
        let session = resumed.session!
        precondition(resumed.observe(scene: [:], at: 100) && !resumed.observe(scene: [:], at: 101))
        precondition(resumed.observe(scene: ["people_seen": 1], at: 102))
        let limits: Object = ["rateLimits": ["credits": ["hasCredits": true, "unlimited": false, "balance": "100"]]]
        precondition(resumed.admit(session, account: "synthetic", limits: limits) == nil)
        precondition(resumed.admit(session, account: "different", limits: limits) != nil)
        let depleted: Object = ["rateLimits": ["credits": ["hasCredits": true, "unlimited": false, "balance": "99"]]]
        precondition(resumed.admit(session, account: "synthetic", limits: depleted) != nil)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        func transport(_ mode: String) -> ROBAstraCopilot {
            let path = dir.appendingPathComponent(mode)
            try! FileManager.default.createSymbolicLink(at: path, withDestinationURL: executable)
            return ROBAstraCopilot(executable: { path }, profileURL: profile, historyDirectory: dir, budget: resumed)
        }
        let app = transport("credit")
        let tool: ROBAstraCopilot.Tool = { _, _, _ in fatalError("Unexpected dispatch") }
        func run(_ count: Int) {
            app.send("Observe", includeFrontCamera: true, voiceContext: ["source": "autonomous_camera"], tool: tool) { reply in
                precondition(reply == "WAIT", reply)
                if count == 1 { precondition(resumed.active); run(2); return }
                precondition(!resumed.active && abs(resumed.estimatedSpend - 0.9) < 0.000001 && resumed.frameLatency != nil)
                app.cancel()
                resumed.configure(percent: 1, task: "", nextLaunch: false)
                let blocked = transport("unknown-balance")
                blocked.send("Observe", includeFrontCamera: true, tool: tool) { reason in
                    precondition(reason.contains("numeric credit balance") && !resumed.active)
                    verifyOneFrameTest(transport("one-frame"), budget: resumed, directory: dir) {
                        defaults.removePersistentDomain(forName: suite)
                        try! FileManager.default.removeItem(at: dir)
                        print("Astra fixtures passed, including Ultra image turns, warm rotation, account changes, unknown balance, one-shot launch, credit attribution and cutoff.")
                        exit(0)
                    }
                }
            }
        }
        let failure = "Camera frame is stale; timestamps are never refreshed."
        ROBLocalObservationStore.shared.nextError = NSError(domain: "fixture", code: 1,
                                                            userInfo: [NSLocalizedDescriptionKey: failure])
        app.send("Observe", includeFrontCamera: true, voiceContext: ["source": "autonomous_camera"], tool: tool) { answer in
            precondition(answer == "WAIT" && resumed.session == session && resumed.status.contains(failure))
            precondition(resumed.estimatedSpend == 0 && resumed.frameLatency == nil)
            let now = ProcessInfo.processInfo.systemUptime
            precondition(!resumed.observe(scene: [:], at: now + 1))
            precondition(resumed.observe(scene: [:], at: now + 2.1))
            run(1)
        }
    }

    static func verifyOneFrameTest(_ app: ROBAstraCopilot, budget: ROBCreditAutonomy, directory: URL,
                                   completion: @escaping () -> Void) {
        let store = ROBLocalObservationStore.shared
        let history = ROBCopilotHistory(directory: directory)
        try! history.append(id: UUID(), operatorText: "fixture-prior-dialogue", reply: "A prior reply.", account: "synthetic")
        let baseline = store.snapshots
        store.ageMilliseconds = 80
        let events = directory.appendingPathComponent("frame-wire-events")
        func wireEvents() -> [String] {
            (try! String(contentsOf: events, encoding: .utf8)).split(separator: "\n").map(String.init)
        }
        let accepted = ["restricted-thread", "image-turn", "native-call-rejected", "usage"]
        app.testOneFrame(percent: 5) { answer in
            precondition(answer == "A synthetic green cup is visible." && store.snapshots == baseline + 1)
            precondition(wireEvents() == accepted)
            precondition(!app.busy && !budget.active && !budget.queued && !budget.testingOneFrame)
            precondition(abs(budget.estimatedSpend - 0.45) < 0.000001)
            guard let latency = budget.frameLatency, latency >= 80 else { fatalError("Missing exposure-to-answer latency") }
            precondition(budget.status == "One-frame test complete. Estimated 0.450000 credits. Frame to final reply \(latency) ms.")
            let checkpoint = try! history.recall(account: "synthetic")!
            precondition(checkpoint.contains("fixture-prior-dialogue") && !checkpoint.contains(answer))
            let failure = "No live front-camera frame arrived."
            store.nextError = NSError(domain: "fixture", code: 1, userInfo: [NSLocalizedDescriptionKey: failure])
            app.testOneFrame(percent: 5) { message in
                precondition(message == failure && budget.status == failure)
                precondition(store.snapshots == baseline + 2 && wireEvents() == accepted + ["restricted-thread"])
                precondition(!app.busy && !budget.active && !budget.queued && !budget.testingOneFrame)
                precondition(budget.estimatedSpend == 0 && budget.frameLatency == nil && budget.lastSettledSession == nil)
                app.cancel()
                print("PASS one-frame test: one Ultra image turn, no restored dialogue, native call refused, one metered latency receipt; missing frame ends without inference or charge")
                completion()
            }
        }
        precondition(app.busy && budget.active && budget.testingOneFrame)
        app.testOneFrame(percent: 50) { busy in
            precondition(busy.contains("Finish the current turn") && budget.percent == 5)
        }
    }

    static func verifyAuthenticationAndScope(_ executable: URL) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try! FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        func verify(_ mode: String, expectedMessage: String, next: @escaping () -> Void) {
            let path = directory.appendingPathComponent(mode)
            try! FileManager.default.createSymbolicLink(at: path, withDestinationURL: executable)
            let app = ROBAstraCopilot(executable: { path }, profileURL: profile, historyDirectory: history)
            app.send("No prompt may be sent", includeFrontCamera: false, tool: { _, _, _ in fatalError("Unexpected tool") }) { result in
                precondition(result.contains(expectedMessage), result)
                next()
            }
        }
        verify("api-key", expectedMessage: "ChatGPT sign-in") {
            verify("extra-tools", expectedMessage: "additional tools") {
                try! FileManager.default.removeItem(at: directory)
                try! FileManager.default.removeItem(at: history)
                verifyCreditTransport(executable)
            }
        }
    }
}
