import Foundation

/// The test executable also impersonates the CLI child over stdin/stdout.
/// No provider, camera, socket or hardware is used.
final class ROBLocalObservationStore {
    static let shared = ROBLocalObservationStore()
    var snapshots = 0
    func snapshot(camera: String, includeDepth: Bool, maximumAge: Double,
                  completion: @escaping (Result<[String: Any], Error>) -> Void) {
        precondition(camera == "front" && !includeDepth && maximumAge == 1200)
        snapshots += 1
        completion(.success(["captured_at_ms": Date().timeIntervalSince1970 * 1000, "jpeg_base64": "ZmFrZQ=="]))
    }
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
        let thread = UUID().uuidString
        let mode = URL(fileURLWithPath: CommandLine.arguments[0]).lastPathComponent
        var turn = ""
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
            case "config/read":
                reply(["config": ["features": features, "web_search": "disabled", "forced_login_method": "chatgpt",
                                  "mcp_servers": ["external": ["enabled": true]]]])
            case "thread/start":
                precondition((args["baseInstructions"] as? String)?.contains("Expressive head and attention") == true)
                precondition(number == 0 && args["model"] as? String == "gpt-6.2-astra")
                precondition(args["ephemeral"] as? Bool == true && args["sandbox"] as? String == "read-only")
                let config = args["config"] as! Object, servers = config["mcp_servers"] as! Object
                precondition((servers["external"] as! Object)["enabled"] as? Bool == false)
                reply(["thread": ["id": thread], "model": "gpt-6.2-astra", "modelProvider": "openai",
                       "sandbox": ["type": "readOnly", "networkAccess": false]])
            case "mcpServerStatus/list":
                reply(["data": [["runtimeStatus": mode == "extra-tools" ? "connected" : "disabled", "tools": [:]]], "nextCursor": NSNull()])
            case "turn/start":
                number += 1
                turn = UUID().uuidString
                let items = args["input"] as! [Object]
                precondition(args["threadId"] as? String == thread)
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
                if number == 1 {
                    precondition(items.last?["text"] as? String == "First fixture turn")
                    precondition((items.first?["text"] as? String)?.contains("uncertain_person") == true)
                }
                precondition(items.compactMap { $0["type"] as? String }.contains("image") == (number == 2))
                reply(["turn": ["id": turn]])
                switch number {
                case 1: call(498, "early-head", "camera_control", ["command": "orient", "pan_offsets_degrees": [-3]])
                case 2: done("Second turn in the same thread with one synthetic frame.")
                case 3: call(504, "active", "arm_control", ["command": "left_search_workspace"])
                default: fatalError("Unexpected turn")
                }
            case nil:
                let result = packet["result"] as! Object
                switch id {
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
            if index == messages.count { app.cancel(); verifyAuthenticationAndScope(executable); return }
            if index == messages.count - 1 { app.cancel(); app = make() }
            app.send(messages[index], includeFrontCamera: false, tool: { _, _, _ in fatalError("Recall requested an action") }) { reply in
                precondition(reply == "Previous reply from a completed turn.", reply)
                run(index + 1)
            }
        }
        run(0)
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
                print("Astra transport, scope, sign-in, turn continuity, camera opt-in, replay rejection and cancellation fixtures passed.")
                exit(0)
            }
        }
    }
}
