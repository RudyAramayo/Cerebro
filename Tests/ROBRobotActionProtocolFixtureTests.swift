import Foundation

#if os(macOS)
import Network

enum ROBVideoTransport {
    static let applicationProtocol = "robvideo/1"
}

@available(macOS 12.0, *)
final class ROBVideoFramer: NWProtocolFramerImplementation {
    static let definition = NWProtocolFramer.Definition(implementation: ROBVideoFramer.self)
    static var label: String { "ROBVideoActionFixture" }

    required init(framer: NWProtocolFramer.Instance) {}
    func start(framer: NWProtocolFramer.Instance) -> NWProtocolFramer.StartResult { .ready }
    func wakeup(framer: NWProtocolFramer.Instance) {}
    func stop(framer: NWProtocolFramer.Instance) -> Bool { true }
    func cleanup(framer: NWProtocolFramer.Instance) {}
    func handleInput(framer: NWProtocolFramer.Instance) -> Int { 0 }
    func handleOutput(
        framer: NWProtocolFramer.Instance,
        message: NWProtocolFramer.Message,
        messageLength: Int,
        isComplete: Bool
    ) {}
}
#endif

// The standalone fixture deliberately avoids loading Vision/camera code. These
// two no-op scene types satisfy ROBAutonomyCoordinator's diagnostic publishing
// seam while the tests exercise only its bounded Lidar/session decisions.
struct ROBFreeSpaceRegion {
    let id: String
    let direction: String
    let minimumClearanceMeters: Double
    let clearFraction: Double
    let traversable: Bool
    let confidence: Double
    let source: String
}

final class ROBSceneSnapshotStore {
    static let shared = ROBSceneSnapshotStore()
    func updateLidarFreeSpace(_ regions: [ROBFreeSpaceRegion]) {}
    func snapshot() -> Snapshot { Snapshot() }
    struct Snapshot {
        let sidewalkConfidence = 0.0
        let sidewalkCenterDeviation = 0.0
        let mlxIdentifiedPeople: [String] = []
    }
}

final class ROBMLXRuntime {
    static let shared = ROBMLXRuntime()
    let rudyGreetingTitle = "friend"
}

enum ROBNavigationGuidance {
    case waiting(String)
    case ready(headingOffset: Double, distanceRemainingMeters: Double)
    case arrived
    case unavailable(String)
}

final class ROBNavigationRuntime {
    static let shared = ROBNavigationRuntime()
    func updateLocalPose(x: Double, y: Double, yaw: Double, receivedAtUptime: TimeInterval) {}
    func configure(destinationLatitude: Double, destinationLongitude: Double, destinationName: String?, authorizedRadiusMeters: Double) {}
    func clear() {}
    func guidance(now: TimeInterval) -> ROBNavigationGuidance { .unavailable("fixture") }
}

struct ROBTraversabilityDirection {
    let headingOffset: Double
    let depthClearanceMeters: Double
    let geometryConfidence: Double
    let learnedScore: Double
    let learnedConfidence: Double
}

struct ROBTraversabilitySnapshot {
    let directions: [ROBTraversabilityDirection]
    let receivedAtUptime: TimeInterval
    let trainingSampleCount: Int
}

final class ROBTraversabilityRuntime {
    static let shared = ROBTraversabilityRuntime()
    static let minimumTrainingSamples = 12
    func setAutonomousMotionActive(_ active: Bool) {}
    func updateLocalPose(x: Double, y: Double, yaw: Double, receivedAtUptime: TimeInterval) {}
    func snapshot() -> ROBTraversabilitySnapshot? { nil }
}

final class ROBRecordingCoordinator {
    static let shared = ROBRecordingCoordinator()
    func recordLidarScanData(
        _ data: Data,
        x: Double,
        y: Double,
        yaw: Double,
        receivedAtUptime: TimeInterval,
        pointCount: Int
    ) {}
}

private enum FixtureFailure: Error, CustomStringConvertible {
    case failed(String)

    var description: String {
        switch self {
        case .failed(let message): return message
        }
    }
}

@main
struct ROBRobotActionProtocolFixtureTests {
    static func main() throws {
        try testControllerHelloRoundTrip()
        try testRequestRoundTrip()
        try testStatusAndCancellationRoundTrip()
        try testInvalidAndExpiredRequests()
        try testActionArgumentKeysAreExact()
        try testOversizedPayloadsAreRejected()
        try testEnvelopeSenderBinding()
        try testStrictModelActionProposals()
        try testAutonomySessionRoundTripAndBounds()
        try testAutonomyCoordinatorSessionAndLidar()
        try testLoiterControlAndClearance()
        print("ROB robot-action protocol fixtures passed")
    }

    private static func testControllerHelloRoundTrip() throws {
        let hello = ROBRobotActionMessage.controllerHello(
            senderID: "controller-1",
            acceptsActions: true,
            capabilities: ROBRobotActionMessage.supportedActions
        )
        let decoded = try roundTrip(hello)
        try expect(decoded.kind == .controllerHello, "Hello kind was not preserved")
        try expect(decoded.acceptsActions, "Hello acceptance state was not preserved")
        try expect(decoded.capabilities == ROBRobotActionMessage.supportedActions, "Capabilities changed")
    }

    private static func testRequestRoundTrip() throws {
        let request = ROBRobotActionMessage.actionRequest(
            callID: "gemini-call-1",
            action: "navigate_relative",
            arguments: [
                "distance_m": 0.25,
                "yaw_rad": -0.5,
                "speed_scale": 0.2
            ],
            senderID: "cerebro-1",
            recipientID: "controller-1",
            expiresAt: Date(timeIntervalSinceNow: 30)
        )
        let decoded = try roundTrip(request)
        try expect(decoded.callID == "gemini-call-1", "Call ID was not preserved")
        try expect(decoded.action == "navigate_relative", "Action was not preserved")
        try expect(decoded.senderID == "cerebro-1", "Sender was not preserved")
        try expect(decoded.recipientID == "controller-1", "Recipient was not preserved")
        try expect(decoded.state == .pending, "Request state must be pending")
        try expect(!decoded.isExpired, "Fresh request was marked expired")
    }

    private static func testStatusAndCancellationRoundTrip() throws {
        let accepted = ROBRobotActionMessage.actionStatus(
            callID: "gemini-call-2",
            state: .accepted,
            detail: "Approved once by operator",
            result: [:],
            senderID: "controller-1",
            recipientID: "cerebro-1"
        )
        let acceptedDecoded = try roundTrip(accepted)
        try expect(!acceptedDecoded.isTerminal, "Accepted must be an intermediate state")

        let cerebroExecuting = ROBRobotActionMessage.actionStatus(
            callID: "gemini-call-gesture",
            state: .executing,
            detail: "Cerebro owns supervised gesture execution",
            result: ["authorization": "controller_approved_one_shot"],
            senderID: "cerebro-1",
            recipientID: "controller-1"
        )
        let cerebroExecutingDecoded = try roundTrip(cerebroExecuting)
        try expect(!cerebroExecutingDecoded.isTerminal, "Executing must remain intermediate")
        try expect(
            cerebroExecutingDecoded.senderID == "cerebro-1"
                && cerebroExecutingDecoded.recipientID == "controller-1",
            "Cerebro-owned execution status lost its controller routing"
        )

        let measuredCompletion = ROBRobotActionMessage.actionStatus(
            callID: "gemini-call-gesture",
            state: .completed,
            detail: "Measured joints settled",
            result: ["measured": true, "maximum_tracking_error_rad": 0.02],
            senderID: "cerebro-1",
            recipientID: "controller-1"
        )
        let measuredCompletionDecoded = try roundTrip(measuredCompletion)
        try expect(measuredCompletionDecoded.isTerminal, "Measured completion must be terminal")
        try expect(
            measuredCompletionDecoded.result["measured"] as? Bool == true,
            "Measured completion evidence changed"
        )

        let completed = ROBRobotActionMessage.actionStatus(
            callID: "gemini-call-2",
            state: .completed,
            detail: "Operator confirmed physical completion",
            result: ["confirmed_by": "operator"],
            senderID: "controller-1",
            recipientID: "cerebro-1"
        )
        let completedDecoded = try roundTrip(completed)
        try expect(completedDecoded.isTerminal, "Completed must be terminal")
        try expect(completedDecoded.result["confirmed_by"] as? String == "operator", "Result changed")

        let cancel = ROBRobotActionMessage.actionCancel(
            callID: "gemini-call-2",
            reason: "Gemini cancelled the tool call",
            senderID: "cerebro-1",
            recipientID: "controller-1"
        )
        let cancelDecoded = try roundTrip(cancel)
        try expect(cancelDecoded.kind == .actionCancel, "Cancellation kind was not preserved")
        try expect(cancelDecoded.callID == "gemini-call-2", "Cancellation call ID changed")
        try expect(cancelDecoded.senderID == "cerebro-1", "Cancellation sender changed")
        try expect(cancelDecoded.recipientID == "controller-1", "Cancellation recipient changed")
    }

    private static func testInvalidAndExpiredRequests() throws {
        let mutableArguments: NSMutableDictionary = [
            "distance_m": 0.2,
            "yaw_rad": 0.0,
            "speed_scale": 0.1
        ]
        let immutableRequest = ROBRobotActionMessage.actionRequest(
            callID: "gemini-call-immutable",
            action: "navigate_relative",
            arguments: mutableArguments,
            senderID: "cerebro-1",
            recipientID: nil,
            expiresAt: Date(timeIntervalSinceNow: 30)
        )
        mutableArguments["distance_m"] = 0.8
        try expect(
            (immutableRequest.arguments["distance_m"] as? NSNumber)?.doubleValue == 0.2,
            "Protocol messages must defensively copy mutable arguments"
        )

        let invalid = ROBRobotActionMessage.actionRequest(
            callID: "gemini-call-3",
            action: "navigate_relative",
            arguments: [
                "distance_m": 4.0,
                "yaw_rad": 0.0,
                "speed_scale": 0.9
            ],
            senderID: "cerebro-1",
            recipientID: nil,
            expiresAt: Date(timeIntervalSinceNow: 30)
        )
        try expect(invalid.validationError != nil, "Out-of-bounds motion request was accepted")
        try expect(
            ROBRobotActionWireCodec.archive(invalid, legacySender: invalid.senderID) == nil,
            "Invalid request should not be serializable"
        )

        let expired = ROBRobotActionMessage.actionRequest(
            callID: "gemini-call-4",
            action: "stop_motion",
            arguments: [:],
            senderID: "cerebro-1",
            recipientID: nil,
            expiresAt: Date(timeIntervalSinceNow: -1)
        )
        try expect(expired.isExpired, "Past deadline was not recognized")

        let excessiveLifetime = ROBRobotActionMessage.actionRequest(
            callID: "gemini-call-5",
            action: "stop_motion",
            arguments: [:],
            senderID: "cerebro-1",
            recipientID: nil,
            expiresAt: Date(timeIntervalSinceNow: 121)
        )
        try expect(excessiveLifetime.validationError != nil, "Excessive request lifetime was accepted")
    }

    private static func testActionArgumentKeysAreExact() throws {
        let rawJointGesture = ROBRobotActionMessage.actionRequest(
            callID: "gemini-call-raw-joints",
            action: "play_gesture",
            arguments: [
                "gesture": "approved-wave",
                "positions_rad": [0.0, 0.1, 0.0, 0.0, 0.0, 0.0, 0.0],
            ],
            senderID: "cerebro-1",
            recipientID: "controller-1",
            expiresAt: Date(timeIntervalSinceNow: 30)
        )
        try expect(
            rawJointGesture.validationError != nil,
            "play_gesture accepted model-supplied raw joint data"
        )
        try expect(
            ROBRobotActionWireCodec.archive(
                rawJointGesture,
                legacySender: rawJointGesture.senderID
            ) == nil,
            "A play_gesture request with raw joint data was serialized"
        )

        let stopWithUnknownKey = ROBRobotActionMessage.actionRequest(
            callID: "gemini-call-stop-extra",
            action: "stop_motion",
            arguments: ["surprise": true],
            senderID: "cerebro-1",
            recipientID: "controller-1",
            expiresAt: Date(timeIntervalSinceNow: 30)
        )
        try expect(
            stopWithUnknownKey.validationError != nil,
            "stop_motion accepted an unknown argument"
        )

        let startup = ROBRobotActionMessage.actionRequest(
            callID: "headless-startup-1",
            action: "run_startup_test",
            arguments: ["gesture": "startup.wake-both"],
            senderID: "cerebro-1",
            recipientID: "controller-1",
            expiresAt: Date(timeIntervalSinceNow: 30)
        )
        try expect(startup.validationError == nil, "Fixed startup request was rejected")
        let startupDecoded = try roundTrip(startup)
        try expect(
            startupDecoded.action == "run_startup_test"
                && startupDecoded.arguments["gesture"] as? String == "startup.wake-both",
            "Fixed startup request changed across the wire"
        )

        let unsafeStartup = ROBRobotActionMessage.actionRequest(
            callID: "headless-startup-unsafe",
            action: "run_startup_test",
            arguments: ["gesture": "startup.wake-both", "positions_rad": [0.0]],
            senderID: "cerebro-1",
            recipientID: "controller-1",
            expiresAt: Date(timeIntervalSinceNow: 30)
        )
        try expect(unsafeStartup.validationError != nil, "Startup accepted raw joint data")
    }

    private static func testOversizedPayloadsAreRejected() throws {
        let oversizedDetail = ROBRobotActionMessage.actionStatus(
            callID: "gemini-call-oversized-detail",
            state: .failed,
            detail: String(repeating: "x", count: 2_049),
            result: [:],
            senderID: "controller-1",
            recipientID: "cerebro-1"
        )
        try expect(oversizedDetail.validationError != nil, "Oversized detail was accepted")
        try expect(
            ROBRobotActionWireCodec.archive(oversizedDetail, legacySender: oversizedDetail.senderID) == nil,
            "Oversized detail should not be serializable"
        )

        let oversizedResult = ROBRobotActionMessage.actionStatus(
            callID: "gemini-call-oversized-result",
            state: .failed,
            detail: "Bounded detail",
            result: ["diagnostic": String(repeating: "x", count: 70_000)],
            senderID: "controller-1",
            recipientID: "cerebro-1"
        )
        try expect(
            ROBRobotActionWireCodec.archive(oversizedResult, legacySender: oversizedResult.senderID) == nil,
            "Payloads larger than 64 KiB should not be serializable"
        )
    }

    private static func testEnvelopeSenderBinding() throws {
        let message = ROBRobotActionMessage.controllerHello(
            senderID: "controller-1",
            acceptsActions: false,
            capabilities: []
        )
        try expect(
            ROBRobotActionWireCodec.archive(message, legacySender: "spoofed-controller") == nil,
            "Outer and inner senders must match"
        )
        try expect(ROBRobotActionWireCodec.decodeEnvelopeData(Data("not an archive".utf8) as NSData) == nil,
                   "Malformed archive was accepted")
    }

    private static func testStrictModelActionProposals() throws {
        let valid = Data(#"{"action":"navigate_relative","arguments":{"distance_m":0.2,"yaw_rad":0.1,"speed_scale":0.15}}"#.utf8)
        let proposal = try ROBRobotActionProposalCodec.decode(valid)
        try expect(proposal.kind == .actionRequest, "Valid model proposal was not converted to a pending request")
        try expect(proposal.validationError == nil, "Valid model proposal failed protocol validation")

        let rejected = [
            #"Here is the action: {"action":"stop_motion","arguments":{}}"#,
            #"{"action":"delete_robot","arguments":{}}"#,
            #"{"action":"stop_motion","arguments":{},"comment":"please"}"#,
            #"{"action":"stop_motion","arguments":{"surprise":true}}"#,
            #"```json\n{"action":"stop_motion","arguments":{}}\n```"#,
            #"{"action":"navigate_relative","arguments":{"distance_m":8,"yaw_rad":0,"speed_scale":1}}"#,
            #"{"action":"run_startup_test","arguments":{"gesture":"startup.wake-both"}}"#
        ]
        for document in rejected {
            var wasRejected = false
            do {
                _ = try ROBRobotActionProposalCodec.decode(Data(document.utf8))
            } catch {
                wasRejected = true
            }
            try expect(
                wasRejected,
                "Unsafe or non-JSON-only model proposal was accepted: \(document)"
            )
        }
    }

    private static func testAutonomySessionRoundTripAndBounds() throws {
        let start = ROBAutonomySessionMessage.start(
            sessionID: "autonomy-1",
            sequence: 1,
            senderID: "controller-1",
            recipientID: "cerebro-1",
            profile: .socialRoam,
            zoneRadiusMeters: 5,
            maximumSpeedScale: 0.2,
            behaviors: ["talk", "look_at_person", "idle_gesture", "roam", "stop_motion"],
            expiresAt: Date(timeIntervalSinceNow: 8 * 60 * 60)
        )
        let archive = try require(
            ROBAutonomySessionWireCodec.archive(start, legacySender: start.senderID),
            "Could not encode a valid autonomy start"
        )
        let decoded = try require(
            ROBAutonomySessionWireCodec.decodeEnvelopeData(archive),
            "Could not decode a valid autonomy start"
        )
        try expect(decoded.kind == .start, "Autonomy start kind changed")
        try expect(decoded.profile == .socialRoam, "Autonomy profile changed")
        try expect(decoded.zoneRadiusMeters == 5, "Autonomy radius changed")
        try expect(decoded.maximumSpeedScale == 0.2, "Autonomy speed changed")
        try expect(decoded.behaviors.contains("roam"), "Autonomy behaviors changed")

        let navigation = ROBAutonomySessionMessage.startNavigation(
            sessionID: "navigation-1",
            sequence: 1,
            senderID: "controller-1",
            recipientID: "cerebro-1",
            zoneRadiusMeters: 50,
            maximumSpeedScale: 0.14,
            behaviors: ["roam", "navigate_destination", "use_learned_traversability", "stop_motion"],
            destinationLatitude: 37.3317,
            destinationLongitude: -122.0301,
            destinationName: "Nearby path",
            expiresAt: Date(timeIntervalSinceNow: 60)
        )
        let navigationArchive = try require(
            ROBAutonomySessionWireCodec.archive(navigation, legacySender: navigation.senderID),
            "Could not encode a destination navigation session"
        )
        let decodedNavigation = try require(
            ROBAutonomySessionWireCodec.decodeEnvelopeData(navigationArchive),
            "Could not decode a destination navigation session"
        )
        try expect(decodedNavigation.hasDestination, "Navigation destination presence changed")
        try expect(decodedNavigation.destinationLatitude == 37.3317, "Destination latitude changed")
        try expect(decodedNavigation.destinationLongitude == -122.0301, "Destination longitude changed")
        try expect(decodedNavigation.destinationName == "Nearby path", "Destination name changed")

        let invalidNavigation = ROBAutonomySessionMessage.start(
            sessionID: "navigation-without-destination",
            sequence: 1,
            senderID: "controller-1",
            recipientID: "cerebro-1",
            profile: .socialRoam,
            zoneRadiusMeters: 50,
            maximumSpeedScale: 0.14,
            behaviors: ["roam", "navigate_destination", "use_learned_traversability"],
            expiresAt: Date(timeIntervalSinceNow: 60)
        )
        try expect(invalidNavigation.validationError != nil, "Navigation without a bound destination was accepted")

        let invalidRadius = ROBAutonomySessionMessage.start(
            sessionID: "autonomy-invalid",
            sequence: 1,
            senderID: "controller-1",
            recipientID: "cerebro-1",
            profile: .socialRoam,
            zoneRadiusMeters: 100,
            maximumSpeedScale: 0.2,
            behaviors: ["roam"],
            expiresAt: Date(timeIntervalSinceNow: 60)
        )
        try expect(invalidRadius.validationError != nil, "Oversized autonomy zone was accepted")
        try expect(
            ROBAutonomySessionWireCodec.archive(invalidRadius, legacySender: invalidRadius.senderID) == nil,
            "Invalid autonomy request was serialized"
        )
        try expect(
            ROBAutonomySessionWireCodec.archive(start, legacySender: "spoofed-controller") == nil,
            "Autonomy envelope sender binding was not enforced"
        )

        let stop = ROBAutonomySessionMessage.stop(
            sessionID: start.sessionID,
            sequence: 2,
            senderID: start.senderID,
            recipientID: start.recipientID,
            reason: "Operator stopped autonomy"
        )
        let stopArchive = try require(
            ROBAutonomySessionWireCodec.archive(stop, legacySender: stop.senderID),
            "Could not encode autonomy stop"
        )
        let decodedStop = try require(
            ROBAutonomySessionWireCodec.decodeEnvelopeData(stopArchive),
            "Could not decode autonomy stop"
        )
        try expect(decodedStop.kind == .stop && decodedStop.sequence == 2, "Autonomy stop changed")
    }

    private final class AutonomyDelegate: NSObject, ROBAutonomyCoordinatorDelegate {
        var commands: [(Double, Double, Double)] = []
        var statuses: [ROBAutonomySessionMessage] = []
        var stopCount = 0

        func autonomyCoordinator(
            _ coordinator: ROBAutonomyCoordinator,
            applyLeftTread leftTread: Double,
            rightTread: Double,
            speedScale: Double
        ) {
            commands.append((leftTread, rightTread, speedScale))
        }

        func autonomyCoordinatorDidRequestBaseStop(_ coordinator: ROBAutonomyCoordinator) {
            stopCount += 1
        }

        func autonomyCoordinator(
            _ coordinator: ROBAutonomyCoordinator,
            publishStatus status: ROBAutonomySessionMessage
        ) {
            statuses.append(status)
        }

        func autonomyCoordinator(
            _ coordinator: ROBAutonomyCoordinator,
            requestConversationPrompt prompt: String
        ) {}
    }

    private static func testLoiterControlAndClearance() throws {
        let delegate = AutonomyDelegate(), coordinator = ROBAutonomyCoordinator(robotID: "cerebro-1")
        coordinator.delegate = delegate
        func command(_ name: String, _ id: String = UUID().uuidString, session: String = "loiter-fixture") -> NSDictionary {
            coordinator.applyLoiterControl(["command": name, "session_id": session], callID: id)
        }
        var source = UUID(), frameSequence: UInt64 = 0
        func scan(x: Float = 0, front: Float = 2, complete: Bool = true) throws {
            let angles: [Float] = complete
                ? [-3, -2.8, -1.9, -1.6, -1.2, -0.4, -0.1, 0.1, 0.4, 1.2, 1.6, 1.9, 2.8, 3]
                : [-1.9, -1.6, -1.2, 1.2, 1.6, 1.9, 2.8, 3]
            frameSequence += 1
            let frame = ROBLidarScanFrame(deviceID: source, sequence: frameSequence,
                sentAtMilliseconds: UInt64(Date().timeIntervalSince1970 * 1000),
                x: x, y: 0, z: 0, yaw: .pi, pitch: 0, roll: 0,
                points: angles.map { ROBLidarWirePoint(distanceMeters: abs($0) < 0.5 ? front : 2, angleRadians: $0) })
            coordinator.updateLidarScanData(try frame.encoded())
        }
        try expect(coordinator.startSpokenCopilotRoam()["status"] as? String == "blocked",
                   "Local spoken roam started with no lidar")
        try scan(complete: false)
        try expect(coordinator.startSpokenCopilotRoam()["status"] as? String == "blocked", "Missing sweep clearance started a roam")
        try scan()
        try expect(command("start")["status"] as? String == "rejected", "Generic tool started a new session")
        let startTime = Date()
        coordinator.now = { startTime }
        for (duration, radius) in [(0, 1.0), (31, 1.0), (3, 0.1), (3, 2.0), (3, Double.nan)] {
            try expect(coordinator.startSpokenCopilotRoam(durationSeconds: duration, radiusMeters: radius)["status"] as? String == "rejected" &&
                       !coordinator.active, "An invalid model-selected scope opened a roam")
        }
        let local = coordinator.startSpokenCopilotRoam()
        try expect(local["status"] as? String == "accepted" && local["duration_seconds"] as? Int == 30 &&
                   local["zone_radius_m"] as? Int == 1 && local["maximum_speed_scale"] as? Double == 0.10 &&
                   coordinator.controllerID == nil && delegate.statuses.isEmpty && !delegate.commands.isEmpty,
                   "Voice session fabricated a peer or exceeded its fixed scope")
        let localID = local["session_id"] as! String
        try expect(coordinator.startSpokenCopilotRoam()["status"] as? String == "blocked" &&
                   command("pause", session: localID)["status"] as? String == "accepted", "A second voice request replaced the local session")
        let atPause = delegate.commands.count
        for n in 1...6 { try scan(x: Float(n)*0.18) }; _ = command("resume", session: localID)
        try expect(delegate.commands.count == atPause, "One-metre local limit was bypassed")
        coordinator.now = { startTime.addingTimeInterval(31) }
        RunLoop.main.run(until: Date().addingTimeInterval(0.26))
        try expect(!coordinator.active && coordinator.sessionID == nil && delegate.statuses.isEmpty,
                   "Local session survived expiry or published a fictitious controller status")
        coordinator.now = Date.init
        try scan(); try scan()
        let shortened = coordinator.startSpokenCopilotRoam(durationSeconds: 4, radiusMeters: 0.4)
        try expect(shortened["status"] as? String == "accepted" && shortened["duration_seconds"] as? Int == 4 &&
                   shortened["zone_radius_m"] as? Double == 0.4, "The planner lost the reviewed duration or radius")
        source = UUID()
        try scan()
        try expect(!coordinator.active, "A replacement lidar reset the radius origin during local roam")
        try scan(); try scan()
        try expect(coordinator.startSpokenCopilotRoam()["status"] as? String == "accepted", "New stable source never became available")
        try scan(x: 0.45)
        try expect(!coordinator.active, "Discontinuous pose did not end local authority")
        try scan(); try scan()
        try expect(coordinator.startSpokenCopilotRoam()["status"] as? String == "accepted", "Fresh tracking never became available")
        for _ in 0..<12 where coordinator.active {
            RunLoop.main.run(until: Date().addingTimeInterval(0.1)); try scan()
        }
        try expect(!coordinator.active, "Continuously arriving scans with frozen odometry retained motion authority")

        try expect(command("resume")["status"] as? String == "rejected", "AI started unapproved autonomy")
        try scan()
        coordinator.handleSessionMessage(.start(sessionID: "loiter-fixture", sequence: 1,
            senderID: "controller-1", recipientID: "cerebro-1", profile: .socialRoam,
            zoneRadiusMeters: 5, maximumSpeedScale: 0.2, behaviors: ["roam", "talk"], expiresAt: Date(timeIntervalSinceNow: 60)))
        defer { coordinator.stop(reason: "fixture finished") }
        try expect(command("status")["session_id"] as? String == "loiter-fixture", "Status lacks exact session identity")
        let beforePause = delegate.commands.count
        _ = command("pause")
        try expect(delegate.commands.count == beforePause, "Pause emitted a motion command")
        try expect(command("turn_left")["status"] as? String == "rejected", "Turn silently resumed paused loiter")
        try expect(command("resume", session: "old-session")["status"] as? String == "rejected", "Old model session moved ROB")
        let accepted = command("resume", "dedup")
        let afterResume = delegate.commands.count
        _ = command("resume", "dedup")
        try expect(delegate.commands.count == afterResume, "Duplicate tool call repeated a physical request")
        try expect(accepted["measured_completion"] as? Bool == false, "Intent acceptance claimed measured motion")
        _ = command("turn_left", "cancelled-turn")
        try expect(delegate.commands.last!.0 < 0 && delegate.commands.last!.1 > 0, "Bounded AI turn did not reach the planner")
        let stopsBeforeCancel = delegate.stopCount
        coordinator.cancelLoiterControlCalls(["cancelled-turn"])
        try expect(delegate.stopCount > stopsBeforeCancel && command("status")["paused"] as? Bool == true,
                   "Cancelled AI turn did not pause and stop the base")
        try expect(command("turn_left", "cancelled-turn")["status"] as? String == "cancelled",
                   "Cancelled turn was replayed")
        coordinator.cancelLoiterControlCalls(["cancelled-before-dispatch"])
        try expect(command("resume", "cancelled-before-dispatch")["status"] as? String == "cancelled",
                   "A cancelled queued request mutated loiter")
        _ = command("resume", "new-intent")
        coordinator.cancelLoiterControlCalls(["cancelled-turn"])
        try expect(command("status")["paused"] as? Bool == false, "Old cancellation stopped a newer intent")
        let beforeMissing = delegate.commands.count
        try scan(complete: false)
        _ = command("resume")
        try expect(delegate.commands.count == beforeMissing, "Missing front sector was treated as clear")
        try scan(x: 4.3, front: 0.1)
        _ = command("resume")
        try expect(delegate.commands.count == beforeMissing, "Zone-return goal overrode an obstacle")
        try scan(x: 5.1)
        _ = command("resume")
        try expect(delegate.commands.count == beforeMissing, "AI escaped the authorized zone")
        try scan()
        Thread.sleep(forTimeInterval: 0.8)
        _ = command("resume")
        try expect(delegate.commands.count == beforeMissing, "Stale scan authorized motion")
        let unknown = coordinator.applyLoiterControl(["command": "resume", "session_id": "loiter-fixture", "speed": 1], callID: "extra")
        try expect(unknown["status"] as? String == "rejected", "Model motor parameter accepted")
    }

    private static func testAutonomyCoordinatorSessionAndLidar() throws {
        let delegate = AutonomyDelegate()
        let coordinator = ROBAutonomyCoordinator(robotID: "cerebro-1")
        coordinator.delegate = delegate
        let lidarFrame = ROBLidarScanFrame(
            deviceID: UUID(),
            sequence: 1,
            sentAtMilliseconds: UInt64(Date().timeIntervalSince1970 * 1_000),
            x: 0,
            y: 0,
            z: 0,
            yaw: 0,
            pitch: 0,
            roll: 0,
            points: [-1.2, -0.8, -0.4, -0.1, 0.1, 0.4, 0.8, 1.2].map {
                ROBLidarWirePoint(distanceMeters: 2, angleRadians: Float($0))
            }
        )
        coordinator.updateLidarScanData(try lidarFrame.encoded())
        let start = ROBAutonomySessionMessage.start(
            sessionID: "autonomy-coordinator",
            sequence: 1,
            senderID: "controller-1",
            recipientID: "cerebro-1",
            profile: .socialRoam,
            zoneRadiusMeters: 5,
            maximumSpeedScale: 0.2,
            behaviors: ["roam", "talk", "stop_motion"],
            expiresAt: Date(timeIntervalSinceNow: 60)
        )
        coordinator.handleSessionMessage(start)
        try expect(coordinator.active, "Coordinator did not activate")
        try expect(!delegate.commands.isEmpty, "Fresh clear Lidar did not produce a roam command")
        try expect(delegate.statuses.last?.state == .active, "Coordinator did not publish active status")

        // Duplicate start is idempotent and must not create a second session.
        coordinator.handleSessionMessage(start)
        try expect(coordinator.sessionID == start.sessionID, "Duplicate start replaced the session")

        let stop = ROBAutonomySessionMessage.stop(
            sessionID: start.sessionID,
            sequence: 2,
            senderID: start.senderID,
            recipientID: start.recipientID,
            reason: "Fixture stop"
        )
        coordinator.handleSessionMessage(stop)
        try expect(!coordinator.active, "Coordinator did not stop")
        try expect(delegate.stopCount > 0, "Coordinator stop did not reach the actuator delegate")
        try expect(delegate.statuses.last?.state == .inactive, "Coordinator did not publish inactive status")
    }

    private static func roundTrip(_ message: ROBRobotActionMessage) throws -> ROBRobotActionMessage {
        let archive = try require(
            ROBRobotActionWireCodec.archive(message, legacySender: message.senderID),
            "Could not archive message: \(message.validationError ?? "unknown validation error")"
        )
        return try require(
            ROBRobotActionWireCodec.decodeEnvelopeData(archive),
            "Could not decode archived message"
        )
    }

    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        if !condition() {
            throw FixtureFailure.failed(message)
        }
    }

    private static func require<T>(_ value: T?, _ message: String) throws -> T {
        guard let value else {
            throw FixtureFailure.failed(message)
        }
        return value
    }
}
