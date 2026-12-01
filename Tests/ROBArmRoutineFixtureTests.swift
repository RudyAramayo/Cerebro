import AppKit
import simd

// Hardware-free workspace-gate fixtures do not fabricate pixel evidence.
// Pure verifier fixtures separately exercise actual RGB-D tracking. Any legacy
// travel-positive case reaching this adapter must stop instead of inventing it.
enum ROBRecyclingVisualInspection {
    enum TargetMoved:Error {case displacement(Double)}
    static var fixedContext=false
    @MainActor static func fixedHeadContextIsCurrent(model:ROBGhostRobotModel,map:ROBWorkspaceCollisionSnapshot)->Bool {fixedContext}
    struct Context {}
    @MainActor static func begin(model:ROBGhostRobotModel,can:ROBWorkspaceLocatedObject,gatewayArm:String,check:() throws ->Void) async throws ->Context {
        throw ROBArmRoutineError.blocked("No synthetic visual baseline has been supplied to this fixture.")
    }
    @MainActor static func verifyAfterLift(context:Context,model:ROBGhostRobotModel,gatewayArm:String,check:() throws ->Void) async throws ->ROBVisualGraspVerifier.Evidence {
        throw ROBArmRoutineError.blocked("No synthetic visual motion evidence has been supplied to this fixture.")
    }
}

final class ROBShowMotionCoordinator {
    static let shared = ROBShowMotionCoordinator()
    static let greetingSummary = "Fixture combined greeting"
    var isRunning = false
    func stop() { isRunning = false }
}

// The left trial has its own production-runtime fixture suite. This suite
// exercises the paired coordinator and must not depend on its visual-servo IO.
final class ROBLeftArmTrial {
    static let shared = ROBLeftArmTrial()
    static let commands: [String] = []
    static let currentLimitKey = "ROBLeftArmCurrentJumpLimitRaw"
    var isRunning = false, isPreparingPreviewedCanObservation = false
    var status = "Fixture idle", lastRecordingPath = ""
    var statusChanged: ((String) -> Void)?
    func cancel(reason: String) {}
    func performCopilotCanPickup(completion: @escaping (NSDictionary) -> Void) {
        completion(["status": "blocked", "detail": "Separate right pickup fixture"])
    }
    func performReviewedCopilotCommand(_ scope: ROBSpokenCopilotArmCommand, completion: @escaping (NSDictionary) -> Void) {
        completion(["status": "blocked", "detail": "Separate left arm fixture"])
    }
    func perform(_ command: String, target: String, completion: @escaping (NSDictionary) -> Void) {
        completion(["status": "blocked", "detail": "Separate left-arm fixture owns this action"])
    }
}

// The production coordinator and planner run unchanged, with no sockets,
// cameras or hardware SDK. Mock commands acknowledge asynchronously so races
// between dispatch, cancellation, telemetry and leases remain exercised.
extension Notification.Name {
    static let ROBAmberGatewayCommandDidComplete = Notification.Name("FixtureAck")
    static let ROBAmberGatewayTelemetryDidUpdate = Notification.Name("FixtureTelemetry")
}
enum ROBControlLiveSessionRegistry {
    static func isActiveOperator(controllerID: UUID, sessionID: UUID) -> Bool { true }
}
enum ROBArmSide: Hashable { case left, right }
final class ROBAmberArmMotionArbiter {
    static let shared = ROBAmberArmMotionArbiter()
    var owners: [ROBArmSide: UUID] = [:]
    func reserve(_ arm: ROBArmSide, owner: UUID) -> Bool {
        guard owners[arm] == nil else { return false }; owners[arm] = owner; return true
    }
    func release(_ arm: ROBArmSide, owner: UUID) { if owners[arm] == owner { owners.removeValue(forKey: arm) } }
}
final class ROBAmberGestureExecutor {
    static let shared = ROBAmberGestureExecutor()
    var isExecuting = false
    func cancelCurrentGesture(reason: String) -> Bool { isExecuting = false; return true }
}
final class ROBGripperStartupCalibration {
    static let shared = ROBGripperStartupCalibration()
    var isRunning = false
    var status = "Fixture startup setup"
    func stop(reason: String) {}
    func calibrationReady(forArm arm: String) -> Bool { ROBAmberGatewayClient.shared.calibrated.contains(arm) }
    @MainActor func ensureReady(whileParkedBy owner: UUID) async throws {
        ROBAmberGatewayClient.shared.calibrated = ["left","right"]
    }
}
final class ROBAmberGatewayTunnel {
    static let shared = ROBAmberGatewayTunnel()
    var failureDetail: String?
    func connect(host: String? = nil) {}
}
final class ROBAmberGatewayTelemetry {
    let arm = "right"
    var currents = Array(repeating: NSNumber(value: 0.2), count: 7)
    let sequence: UInt64
    let positionsRadians: [NSNumber]
    let statuses: [NSNumber]
    let effectiveSampleAgeMilliseconds: Double
    var sampleAgeAtReceiptMilliseconds: Double { effectiveSampleAgeMilliseconds }
    let effectiveGripperFeedbackAgeMilliseconds = 1.0
    init(sequence: UInt64, positions: [Double], stale: Bool, status: Int) {
        self.sequence = sequence; positionsRadians = positions.map(NSNumber.init(value:))
        statuses = Array(repeating: NSNumber(value: status), count: 7)
        effectiveSampleAgeMilliseconds = stale ? 1000 : 1
    }
}
final class ROBAmberGatewayClient: NSObject {
    static let shared = ROBAmberGatewayClient()
    var generation: UInt64 = 1
    var ready = true, stale = false, rejectRenewal = false
    var q = ["left": Array(repeating: 0.0, count: 7), "right": Array(repeating: 0.0, count: 7)]
    var mode = ["left": 0, "right": 0]
    var commands: [String] = []
    var calibrated: Set<String> = []
    var rejectRelease = false
    var afterRelease: (() -> Void)?
    var afterStateQuery: (() -> Void)?
    var sequence: UInt64 = 1, nextID: UInt64 = 1
    var feedbackReadyAt = 0.0
    var currentRaw = 0.2
    var verifyReadyLeases = false
    var activeReadyLeases: Set<String> = []
    var endedLeaseRenewals = 0
    var simulateReadyOvershoot = false
    var readyOvershootSamples = 0
    var readyOvershoot: (arm: String, until: Double)?
    var readyEndpointLag = false
    var torsoPreparationRejection: String?
    var modeFeedbackDelay = 0.0
    var modeFeedbackReadyAt: [String: Double] = [:]
    func isReady() -> Bool { ready }
    func manualArmControlReadiness(forUDPPort: Int, expectedSessionGeneration: UInt64) -> NSDictionary {
        ["allowed": ready && !stale && expectedSessionGeneration == generation]
    }
    func connectionSnapshot() -> NSDictionary { ["sessionGeneration": NSNumber(value: generation)] }
    func telemetry(forArm arm: String) -> ROBAmberGatewayTelemetry? {
        guard ProcessInfo.processInfo.systemUptime >= feedbackReadyAt else { return nil }
        sequence += 1
        let status = ProcessInfo.processInfo.systemUptime < (modeFeedbackReadyAt[arm] ?? 0) ? 1 : mode[arm]!
        var positions = q[arm]!
        if let overshoot = readyOvershoot, overshoot.arm == arm,
           ProcessInfo.processInfo.systemUptime < overshoot.until {
            positions[5] -= 0.0264
            readyOvershootSamples += 1
        }
        if readyEndpointLag && arm == "right" && activeReadyLeases.contains(arm) { positions[4] -= 0.014 }
        let sample = ROBAmberGatewayTelemetry(sequence: sequence, positions: positions, stale: stale, status: status)
        sample.currents = Array(repeating: NSNumber(value: currentRaw), count: 7)
        return sample
    }
    func modes(forArm arm: String) -> [NSNumber] { Array(repeating: NSNumber(value: mode[arm]!), count: 7) }
    func ack(_ operation: String, _ arm: String, accepted: Bool = true, delay: TimeInterval = 0) -> UInt64 {
        let id = nextID; nextID += 1
        commands.append("\(operation):\(arm)")
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            NotificationCenter.default.post(name: .ROBAmberGatewayCommandDidComplete, object: self,
                userInfo: ["commandID": NSNumber(value: id), "accepted": accepted, "operation": operation])
        }
        return id
    }
    func queryMode(forArm arm: String) -> UInt64 { ack("mode_query", arm) }
    var afterReadyDispatch: (() -> Void)?
    func sendTorsoPreparationStep(arm: String, index: Int, duration: Double, expectedSessionGeneration: UInt64) -> UInt64 {
        guard let sample = telemetry(forArm: arm) else { return 0 }
        guard let target = ROBArmRoutineCoordinator.shared.approvedTorsoPreparationTarget(arm: arm, index: index,
            duration: duration, generation: expectedSessionGeneration) else { return 0 }
        guard let minimum = ROBArmRoutinePlan.duration(from: sample.positionsRadians.map(\.doubleValue), to: target),
              duration >= minimum - 0.05 else {
            torsoPreparationRejection = "Synthetic gateway rejected unpadded cubic timing"; return 0
        }
        precondition(mode.values.allSatisfy { $0 == 2 })
        q[arm] = target
        activeReadyLeases.insert(arm)
        if simulateReadyOvershoot && arm == "right" && index == 6 {
            readyOvershoot = (arm, ProcessInfo.processInfo.systemUptime + 0.35)
        }
        let id = ack("ready_\(index)", arm)
        afterReadyDispatch?()
        return id
    }
    func sendApprovedLeftGestureStep(proposalID: UUID, index: Int, duration: Double, expectedSessionGeneration: UInt64) -> UInt64 { 0 }
    func enterPositionMode(forArm arm: String) -> UInt64 {
        mode[arm] = 2
        modeFeedbackReadyAt[arm] = ProcessInfo.processInfo.systemUptime + modeFeedbackDelay
        return ack("position_mode", arm)
    }
    func sendRoutineWaypoint(arm: String, index: Int, duration: Double, expectedSessionGeneration: UInt64) -> UInt64 {
        precondition(expectedSessionGeneration == generation && mode[arm] == 2)
        precondition(q.keys.allSatisfy { telemetry(forArm: $0)!.statuses.allSatisfy { $0.intValue == 2 } },
                     "Waypoint sent before both arms reported position mode")
        q[arm] = ROBArmRoutinePlan.target(index: index, physicalLeft: arm == "right")!
        return ack("waypoint_\(index)", arm)
    }
    func priorityHold(forArm arm: String) -> UInt64 {
        activeReadyLeases.remove(arm)
        return ack("priority_hold", arm, delay: verifyReadyLeases ? 0.65 : 0)
    }
    func renewLease(forArm arm: String, leaseMilliseconds: UInt32) -> UInt64 {
        let ended = verifyReadyLeases && !activeReadyLeases.contains(arm)
        if ended { endedLeaseRenewals += 1 }
        return ack("renew_lease", arm, accepted: !rejectRenewal && !ended)
    }
    func deactivateArm(_ arm: String) -> UInt64 {
        precondition(ROBArmRoutinePlan.near(q[arm]!, Array(repeating: 0, count: 7)), "Torque removed away from hanging")
        mode[arm] = 0; return ack("deactivate", arm)
    }
    func queryGripperState(forArm arm: String) -> UInt64 {
        let id = ack("gripper_state", arm); afterStateQuery?(); return id
    }
    func gripperSnapshot(forArm arm: String) -> NSDictionary {
        ["calibrationState": calibrated.contains(arm) ? "command_accepted_unverified" : "required"]
    }
    func calibrateGripper(forArm arm: String) -> UInt64 {
        precondition(q.allSatisfy { ROBArmRoutinePlan.near($0.value, ROBArmRoutinePlan.target(index: 6, physicalLeft: $0.key == "right")!) }, "Calibration before BOTH arms reached front")
        calibrated.insert(arm)
        return ack("calibrate", arm)
    }
    func controlGripper(forArm arm: String, action: String, force: Int) -> UInt64 {
        precondition(force == 10)
        precondition(calibrated.contains(arm), "Uncalibrated jaw command")
        let id = ack("gripper_\(action)", arm, accepted: action != "release" || !rejectRelease)
        if action == "release" { afterRelease?() }
        return id
    }
}

final class ROBWorkspaceSearch {
    static let shared = ROBWorkspaceSearch()
    var lastReport: NSDictionary = ["detail": "Fixture search only"]
    private var collisionSnapshotValue: ROBWorkspaceCollisionSnapshot?
    var collisionScanCalls = 0
    var failCollisionScan = false
    var onCollisionScan: (() -> Void)?
    var collisionSnapshot: ROBWorkspaceCollisionSnapshot? {
        guard let value = collisionSnapshotValue,
              value.cameraGeneration == ROBArmRoutineVision.shared.cameraGeneration,
              value.sessionGeneration == ROBAmberGatewayClient.shared.generation,
              (0...60_000).contains(Date().timeIntervalSince1970 * 1000 - value.oldestCapturedAtMilliseconds) else { return nil }
        return value
    }
    @MainActor func captureRegisteredCurrentScene(model:ROBGhostRobotModel,generation:UInt64,
        check:() throws->Void,progress:(String)->Void) async throws->ROBWorkspaceCollisionSnapshot {
        try await scanCollisionScene(model:model,generation:generation,check:check,progress:progress)
    }
    func clearCollisionScene() { collisionSnapshotValue = nil }
    @MainActor func scanCollisionScene(model: ROBGhostRobotModel, generation: UInt64,
        check: () throws -> Void, progress: (String) -> Void) async throws -> ROBWorkspaceCollisionSnapshot {
        collisionScanCalls += 1; collisionSnapshotValue = nil
        try check(); onCollisionScan?()
        if failCollisionScan { throw ROBArmRoutineError.blocked("Fixture RGB-D scene unavailable") }
        let now = Date().timeIntervalSince1970 * 1000
        let camera = ROBArmRoutineVision.shared.cameraGeneration
        var map = ROBWorkspaceDepthMap(modelID: model.modelID, geometryID: model.geometryID,
            mappingID: ROBGhostRobotModel.mappingID, sessionGeneration: generation,
            cameraGeneration: camera, nowMilliseconds: now - 200)
        let transform = ROBWorkspaceView(panDegrees: 0, upperTarget: 6306).cameraFrame(model: model)!
        for (sequence, age) in [(UInt64(1), 100.0), (UInt64(2), 50.0)] {
            try map.append(width: 24, height: 24, fx: 24, fy: 24, cx: 12, cy: 12,
                depth: { _, _ in 900 }, cameraToRobot: transform, capturedAtMilliseconds: now-age,
                sequence: sequence, cameraGeneration: camera, nowMilliseconds: now,
                recordedPanDegrees: 0, recordedUpperTarget: 6306)
        }
        let snapshot = map.snapshot(nowMilliseconds: now)!
        precondition(snapshot.observedFrameCount == 2 && snapshot.occupiedVoxelCount > 0 && snapshot.freeVoxelCount > 0)
        precondition(snapshot.registrationID == nil && snapshot.registrationUncertaintyMeters == nil,
            "Synthetic RGB-D must never manufacture measured camera-to-arm registration")
        try check()
        collisionSnapshotValue = snapshot
        lastReport = ["status": "depth_scene_captured", "detail": snapshot.registrationDetail,
            "collision_map_frames": snapshot.observedFrameCount, "arm_motion_sent": false]
        return snapshot
    }

    var announce: ((String) -> Void)?
    @MainActor func run(targets: [ROBWorkspaceTarget], model: ROBGhostRobotModel, requireDepth: Bool = true, check: () throws -> Void, progress: (String) -> Void) async throws -> [ROBWorkspaceTarget: ROBWorkspaceLocatedObject] {
        try check(); return [:]
    }
}

final class ROBArmRoutineVision {
    static let shared = ROBArmRoutineVision()
    var fresh = true, handsClear = true, blocked = false, objectInRight = false
    var cameraGeneration = UUID()
    var observationCount = 0
    var readinessDescription: String { "Simulated camera unavailable" }
    func healthSnapshot() -> NSDictionary { ["fixture": true] }
    var demonstrationSample: ROBArmDemonstrationSample?
    func setActive(_ active: Bool, teaching: Bool = false) {}
    func observe(target: String, grippers: Bool = true, progress: (@MainActor (String) -> Void)? = nil) async throws -> ROBArmRoutineObservation {
        observationCount += 1
        return ROBArmRoutineObservation(pathVisible: !blocked, pathClear: !blocked, hanging: true, armsInFront: !blocked,
            leftJawEmpty: !objectInRight, rightJawEmpty: !objectInRight,
            leftObjectBetweenJaws: false, rightObjectBetweenJaws: objectInRight,
            leftJawOpen: true, rightJawOpen: true, leftJawClosedOnObject: false, rightJawClosedOnObject: objectInRight,
            handsClear: handsClear, confidence: 0.99)
    }
}

@main struct ArmRoutineFixtures {
    @MainActor static func testTorsoReady() async throws {
        let r = ROBArmRoutineCoordinator.shared, g = ROBAmberGatewayClient.shared, approval = ROBControllerArmApproval.shared
        let oldDebug = UserDefaults.standard.object(forKey: "ROBDevelopmentMode")
        let oldLimit = UserDefaults.standard.object(forKey: ROBLeftArmTrial.currentLimitKey)
        UserDefaults.standard.set(true, forKey: "ROBDevelopmentMode")
        UserDefaults.standard.set(4.0, forKey: ROBLeftArmTrial.currentLimitKey)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("torso-ready-fixture-"+UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        approval.localRecyclingApprovalAuditDirectory = directory.appendingPathComponent("audit")
        defer {
            if let oldDebug { UserDefaults.standard.set(oldDebug, forKey: "ROBDevelopmentMode") }
            else { UserDefaults.standard.removeObject(forKey: "ROBDevelopmentMode") }
            if let oldLimit { UserDefaults.standard.set(oldLimit, forKey: ROBLeftArmTrial.currentLimitKey) }
            else { UserDefaults.standard.removeObject(forKey: ROBLeftArmTrial.currentLimitKey) }
            try? FileManager.default.removeItem(at: directory)
        }
        var prompts = 0
        approval.announceApproval = { _ in prompts += 1 }
        g.verifyReadyLeases = true
        g.simulateReadyOvershoot = true
        ROBArmRoutineVision.shared.handsClear = false
        ROBArmRoutineVision.shared.fresh = false
        defer { ROBArmRoutineVision.shared.handsClear = true; ROBArmRoutineVision.shared.fresh = true }
        func runReady() async throws -> NSDictionary {
            var value = try r.torsoPreparationTemplate()
            let messages = ["Synthetic both-arm preparation instruction.", "Synthetic empty and clear observation."]
            value["sourceMessages"] = messages
            value["sourceMessageSHA256"] = messages.map { ROBGhostRobotModel.hash(Data($0.utf8)) }
            value["bothArmsEmpty"] = true; value["operatorObservesClearLift"] = true
            let url = directory.appendingPathComponent(UUID().uuidString+".json")
            try JSONSerialization.data(withJSONObject: value).write(to: url)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            return await withCheckedContinuation { continuation in
                r.prepareArmsForTorsoTest(receipt: url) { continuation.resume(returning: $0) }
            }
        }
        let result = try await runReady()
        precondition(result["status"] as? String == "completed", result.description)
        precondition(r.torsoRotationBlockReason == nil && prompts == 0)
        precondition(g.endedLeaseRenewals == 0, "A completed arm's lease was renewed while awaiting its final hold")
        precondition(g.readyOvershootSamples > 0, "Intermediate servo overshoot was not exercised")
        precondition(g.commands.filter { $0.hasPrefix("ready_") }.count == 16)
        precondition(!g.commands.contains { $0.hasPrefix("gripper") || $0.hasPrefix("calibrate") || $0.hasPrefix("deactivate") })
        print("PASS both measured ready holds, no jaw command or redundant approval, torso guard satisfied")
        g.simulateReadyOvershoot = false
        g.readyEndpointLag = true
        g.q["right"] = [0.25594, 1.66461, 0, 0.98393, -1.10692, -1.71083, -0.46278]
        g.commands = []
        let recovered = try await runReady()
        precondition(recovered["status"] as? String == "completed", recovered.description)
        precondition(g.q["right"]![4] > 0 && !g.commands.contains { $0.hasPrefix("ready_") && $0.hasSuffix(":left") })
        precondition(!g.commands.contains { $0.hasPrefix("position_mode") }, "Recovery cut torque on an already held arm")
        print("PASS mirrored LEFT recovery from measured hold leaves the ready RIGHT arm stationary")
        g.readyEndpointLag = false
        for fault in ["feedback", "current", "bounds", "stop"] {
            g.q = ["left": [Double](repeating: 0, count: 7), "right": [Double](repeating: 0, count: 7)]
            g.mode = ["left": 0, "right": 0]; g.commands = []; g.stale = false; g.currentRaw = 0.2
            g.afterReadyDispatch = {
                if fault == "feedback" { g.stale = true }
                if fault == "current" { g.currentRaw = 6 }
                if fault == "bounds" { g.q["left"]![5] = 1.76 }
                if fault == "stop" { r.cancel(reason: "Synthetic operator Stop") }
            }
            let result = try await runReady()
            precondition(result["status"] as? String == "blocked", result.description)
            precondition(g.commands.filter { $0.hasPrefix("ready_") }.count == 1, "A failure dispatched a later step")
            precondition(g.commands.contains("priority_hold:left") && g.commands.contains("priority_hold:right"))
            precondition(!r.isRunning && ROBAmberArmMotionArbiter.shared.owners.isEmpty)
            print("PASS \(fault) holds both arms and prevents the next step")
        }
        g.afterReadyDispatch = nil
    }
    @MainActor static func run(_ command: String, target: String = "fixture object") async -> NSDictionary {
        await withCheckedContinuation { continuation in
            ROBArmRoutineCoordinator.shared.performCommand(command, target: target) { continuation.resume(returning: $0) }
        }
    }
    static func testRenditions() {
        let now = 1_000_000.0
        func sample(_ n: Int, _ lift: Double, x: Double = 0.5) -> ROBArmDemonstrationSample {
            .init(sequence: UInt64(n + 1), capturedAt: now + Double(n) * 200,
                  elevation: lift, bodyCenterX: x, bodyCenterY: 0.5, torsoHeight: 0.3)
        }
        var builder = ROBArmDemonstrationBuilder()
        for n in 0...25 {
            let lift = n < 8 ? 0.0 : n < 16 ? 1.0 : 0.5
            precondition(builder.append(sample(n, lift), now: now + Double(n) * 200 + 50))
        }
        let clip = builder.rendition(name: "Slow demonstration")!
        precondition(clip.isValid && clip.levels == [4, 6, 5])
        precondition(clip.waypoints == [5, 4, 5, 6, 5, 6])
        precondition(clip.waypoints.count <= 8 && clip.nominalMotionSeconds <= 32)
        var invalid = ROBArmDemonstrationBuilder()
        precondition(!invalid.append(sample(0, .nan), now: now))
        precondition(!invalid.append(sample(0, 0), now: now + 701))
        precondition(!invalid.append(sample(0, 0), now: now - 1))
        precondition(invalid.append(sample(0, 0), now: now))
        precondition(!invalid.append(sample(0, 1), now: now)) // repeated pixels
        precondition(!invalid.append(sample(1, 1, x: 0.9), now: now + 200)) // body discontinuity
        precondition(!invalid.append(sample(5, 1), now: now + 1000)) // missing tracking interval
        precondition(invalid.rendition(name: "incomplete") == nil)
        let suite = "arm-rendition-fixture-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        for value in [-10.0, 0, 10] {
            defaults.set(value, forKey: ROBArmRoutinePlan.inspectionPanDefaultsKey)
            precondition(ROBArmRoutinePlan.inspectionPanDegrees(defaults: defaults) == value)
        }
        for value in [-100.0, -9, 1, 11, 100] {
            defaults.set(value, forKey: ROBArmRoutinePlan.inspectionPanDefaultsKey)
            precondition(ROBArmRoutinePlan.inspectionPanDegrees(defaults: defaults) == 0)
        }
        let store = ROBArmImitationStore(defaults: defaults)
        precondition(store.save(clip) && store.find("last") == clip && store.find(clip.id) == clip)
        precondition(store.find("unknown") == nil)
        let corrupt = ROBArmRendition(id: clip.id, name: "tampered", corridor: "unreviewed",
                                     levels: [0, 99], createdAt: Date())
        precondition(!store.save(corrupt))
        defaults.set(try! JSONEncoder().encode([corrupt]), forKey: "ROBArmFrontCorridorRenditionsV1")
        precondition(store.summaries().isEmpty && store.find("last") == nil)
        let zero = Array(repeating: 0.0, count: 7)
        precondition(ROBArmRoutinePlan.duration(from: [], to: zero) == nil)
        precondition(ROBArmRoutinePlan.duration(from: zero, to: [.nan, 0, 0, 0, 0, 0, 0]) == nil)
        var total = 0.0
        for n in 1...6 {
            let a = ROBArmRoutinePlan.rightWaypoints[n-1], b = ROBArmRoutinePlan.rightWaypoints[n]
            let time = ROBArmRoutinePlan.duration(from: a, to: b)!
            precondition(time >= 3.17 && time <= 4.01)
            total += time
        }
        precondition(total < 21 && total > 20)
        print("Renditions: stable bounded lift mapping, discontinuity/staleness rejection, stored-clip validation and timing passed")
    }
    @MainActor static func testCopilotReachPreview() async {
        let gateway = ROBAmberGatewayClient.shared, coordinator = ROBArmRoutineCoordinator.shared
        func preview(_ arm: String, _ forward: Double, _ left: Double) async -> NSDictionary {
            await withCheckedContinuation { continuation in
                coordinator.previewReach(arm: arm, forwardCM: forward, leftCM: left, upCM: 0) { continuation.resume(returning: $0) }
            }
        }
        let before = gateway.commands
        for side in ["left", "right"] {
            gateway.ready = false
            let saved = await preview(side, 1, 0)
            precondition(saved["status"] as? String == "simulated" && saved["baseline"] as? String == "saved_model_reference")
            let model = try! ROBGhostRobotModel(directory: Bundle.main.url(forResource: "ShadowPlanner", withExtension: nil)!, physicalSide: side)
            gateway.q[side == "left" ? "right" : "left"] = model.armUprightPrior
            gateway.ready = true
            let current = await preview(side, 1, 0)
            precondition(current["baseline"] as? String == "fresh_arm_encoders_and_model_body_reference")
            precondition(current["position_ik_solution"] as? Bool == true && (current["endpoint_error_cm"] as? Double ?? 20) <= 1.2)
            precondition(current["motor_output"] as? Bool == false && current["execution_available"] as? Bool == false)
        }
        let outside = await preview("left", 8, 8), malformed = await preview("right", .nan, 0)
        precondition(outside["status"] as? String == "rejected" && malformed["status"] as? String == "rejected")
        precondition(gateway.commands == before)
        print("Both physical-arm IK previews passed for saved and current-encoder baselines, displacement bounds and zero gateway writes.")
    }

    @MainActor static func test() async {
        testRenditions()
        let r = ROBArmRoutineCoordinator.shared, g = ROBAmberGatewayClient.shared, v = ROBArmRoutineVision.shared
        let approvals = ROBControllerArmApproval.shared
        var requestCount = 0
        let device = UUID(), session = UUID()
        let hello = ROBRobotActionMessage.controllerHello(senderID: "fixture-controller", acceptsActions: true, capabilities: ["arm_operation"])
        _ = approvals.receive(hello, device: device, session: session)
        // Simulated controller heartbeat and explicit one-shot approval. This is
        // fixture-only; production never manufactures the accepted response.
        let heartbeat = Timer(timeInterval: 1, repeats: true) { _ in
            _ = approvals.receive(hello, device: device, session: session)
        }
        RunLoop.main.add(heartbeat, forMode: .common)
        approvals.send = { request, _, _ in
            if request.kind == .actionRequest {
                requestCount += 1
                DispatchQueue.main.async {
                    _ = approvals.receive(.actionStatus(callID: request.callID!, state: .accepted,
                        detail: "Fixture operator approves", result: [:], senderID: "fixture-controller", recipientID: request.senderID),
                        device: device, session: session)
                }
            }
            return true
        }
        r.prepareView = { true }; r.viewIsStationary = { true }
        // These complete user intentions must reach Astra instead of being reduced
        // to an early local grab/hold/wave by the legacy phrase recognizer.
        for intent in ["pick this up", "hold this can and tell me when it slips",
                       "find the coke can", "recycle this can", "right_recycle_can",
                       "pick up that can and put it in the orange bucket",
                       "wave at the can and then find a glass"] {
            precondition(ROBArmRoutineCoordinator.operatorShortcutForText(intent) == nil, intent)
        }
        precondition(ROBArmRoutineCoordinator.operatorShortcutForText("Rob, relax your arms") == "relax")
        precondition(ROBArmRoutineCoordinator.operatorShortcutForText("Rob, please wave at me!") == "wave")
        precondition(ROBArmRoutineCoordinator.commandForText("Rob, relax your arms") == "relax")
        for text in ["don't grab this", "hold on", "explain how to grab this", "do not relax", "I said 'grab this'", "grab the cup but do not move", "grab this if I say yes"] {
            precondition(ROBArmRoutineCoordinator.commandForText(text) == nil, text)
        }
        precondition(ROBArmRoutineCoordinator.commandForText("Rob, wave at Sam") == "wave")
        for text in ["left object cycle", "Rob, start the left object cycle", "pick up and return the object with your left hand", "take this with your left hand and give it back to me, then lower your left arm"] {
            precondition(ROBArmRoutineCoordinator.commandForText(text) == "left_object_cycle", text)
        }
        for text in ["explain the left object cycle", "do not start the left object cycle", "wait until I say left object cycle", "we discussed a left object cycle"] {
            precondition(ROBArmRoutineCoordinator.commandForText(text) == nil, text)
        }
        precondition(ROBArmRoutineCoordinator.commandForText("wave your left arm") == "left_wave")
        precondition(ROBArmRoutineCoordinator.commandForText("open your left gripper") == "left_prepare")
        precondition(ROBArmRoutineCoordinator.commandForText("hold this with your left hand") == "left_grip")
        precondition(ROBArmRoutineCoordinator.commandForText("return the object") == "left_release")
        precondition(ROBArmRoutineCoordinator.commandForText("lower your left arm") == "left_relax")
        precondition(ROBArmRoutineCoordinator.commandForText("copy my pose") == "teach")
        precondition(ROBArmRoutineCoordinator.commandForText("replay that movement") == "replay")
        precondition(ROBArmRoutineCoordinator.commandForText("hold this") == "hold")
        precondition(ROBArmRoutineCoordinator.commandForText("could you please grab that cup") == "grab")
        for left in [false, true] {
            let zero = ROBArmRoutinePlan.target(index: 0, physicalLeft: left)!
            precondition(ROBArmRoutinePlan.route(from: zero, physicalLeft: left, hanging: false) == [1,2,3,4,5,6])
            let mid = ROBArmRoutinePlan.target(index: 5, physicalLeft: left)!.enumerated().map { $0.offset == 0 ? (left ? -0.6 : 0.6) : $0.element }
            precondition(ROBArmRoutinePlan.route(from: mid, physicalLeft: left, hanging: true) == [4,3,2,1,0])
            var bad = zero; bad[5] = 0.7
            precondition(ROBArmRoutinePlan.progress(bad, physicalLeft: left) == nil)
            bad[5] = .nan; precondition(ROBArmRoutinePlan.progress(bad, physicalLeft: left) == nil)
        }
        var settler = ROBArmRoutineSettler()
        let zero = Array(repeating: 0.0, count: 7)
        for i in 0...10 { precondition(!settler.observe(sequence: 1, positions: zero, target: zero, now: Double(i))) }
        precondition(!settler.observe(sequence: 2, positions: zero, target: zero, now: 11))
        precondition(!settler.observe(sequence: 3, positions: zero, target: zero, now: 11.05))
        precondition(settler.observe(sequence: 4, positions: zero, target: zero, now: 11.2))

        g.ready = false
        ROBAmberGatewayTunnel.shared.failureDetail = "SSH login rejected for fixture robot"
        let connectionStarted = ProcessInfo.processInfo.systemUptime
        let disconnected = await run("grab")
        precondition(disconnected["status"] as? String == "blocked")
        precondition(disconnected["detail"] as? String == "SSH login rejected for fixture robot")
        precondition(ProcessInfo.processInfo.systemUptime - connectionStarted < 1,
                     "SSH failure waited through the generic 12-second timeout")
        precondition(!g.commands.contains { $0.hasPrefix("position_mode") || $0.hasPrefix("calibrate") || $0.hasPrefix("waypoint") || $0.hasPrefix("gripper_") })
        ROBAmberGatewayTunnel.shared.failureDetail = nil
        g.ready = true; g.commands = []
        print("Gateway failure: exact SSH error returned promptly with no activation or gripper motion")

        g.feedbackReadyAt = ProcessInfo.processInfo.systemUptime + 0.3
        let beforeInactiveReturn = requestCount
        let inactive = await run("relax")
        precondition(inactive["status"] as? String == "completed")
        precondition(requestCount == beforeInactiveReturn, "Already hanging arms requested approval")
        precondition(!g.commands.contains { $0.hasPrefix("position_mode") || $0.hasPrefix("calibrate") })
        g.q["left"]![4] = 0.5; g.commands = []
        let unknown = await run("prepare")
        precondition(unknown["status"] as? String == "blocked" && !g.commands.contains { $0.hasPrefix("waypoint") || $0.hasPrefix("position_mode") })
        g.q["left"] = zero; g.commands = []; g.modeFeedbackDelay = 10
        let missingPositionFeedback = await run("prepare")
        precondition(missingPositionFeedback["status"] as? String == "blocked")
        precondition((missingPositionFeedback["detail"] as? String)?.contains("Fresh position-mode feedback") == true)
        precondition(!g.commands.contains { $0.hasPrefix("waypoint") || $0.hasPrefix("calibrate") })
        g.modeFeedbackDelay = 0; g.modeFeedbackReadyAt = [:]; g.mode = ["left": 0, "right": 0]
        print("Mode entry: missing streamed position-mode confirmation cannot dispatch a waypoint")
        v.blocked = true; g.commands = []
        let occluded = await run("startup")
        precondition(occluded["status"] as? String == "blocked")
        precondition(g.commands.filter { $0.hasPrefix("waypoint") }.count == 12,
                     "Explicit controller supervision did not allow the taught route in poor visibility")
        precondition(!g.commands.contains { $0.hasPrefix("calibrate") || $0.hasPrefix("gripper_release") || $0.hasPrefix("gripper_hold") },
                     "Poor jaw visibility allowed a gripper operation")
        precondition(!ROBControllerArmApproval.shared.authorizesSupervisedArmRoute(), "Supervision survived completion")
        // Simulate both manual diagnostic calibrations accepted in this same
        // gateway session. Cropped MLX jaw labels must not block supervised
        // opening, and preparation must not recalibrate around a presented item.
        g.calibrated = ["left", "right"]; g.commands = []
        let inspectionsBefore = v.observationCount
        let manuallyCalibrated = await run("prepare")
        precondition(manuallyCalibrated["status"] as? String == "completed", manuallyCalibrated.description)
        precondition(manuallyCalibrated["jaw_opening_verified"] as? Bool == false)
        precondition(manuallyCalibrated["gripper_release"] as? String == "accepted_unverified")
        precondition(g.commands.filter { $0.hasPrefix("gripper_release:") } == ["gripper_release:left", "gripper_release:right"])
        precondition(!g.commands.contains { $0.hasPrefix("calibrate") || $0.hasPrefix("waypoint") || $0.hasPrefix("position_mode") || $0.hasPrefix("gripper_hold") })
        precondition(v.observationCount == inspectionsBefore, "Already calibrated preparation waited for semantic jaw recognition")
        for _ in 0..<2 {
            g.commands = []
            let again = await run("prepare")
            precondition(again["status"] as? String == "completed")
            precondition(g.commands.filter { $0.hasPrefix("gripper_release:") }.count == 2, "Repeated prepare failed to reopen both grippers")
            precondition(!g.commands.contains { $0.hasPrefix("calibrate") })
        }
        g.commands = []; v.handsClear = false
        let hands = await run("prepare")
        precondition(hands["status"] as? String == "blocked")
        precondition(!g.commands.contains { $0.hasPrefix("gripper_release") }, "Hand detector was bypassed")
        v.handsClear = true; g.commands = []
        g.afterStateQuery = { v.handsClear = false }
        let lateHand = await run("prepare")
        precondition(lateHand["status"] as? String == "blocked")
        precondition(!g.commands.contains { $0.hasPrefix("gripper_release") }, "Hand arrival after preflight allowed jaw dispatch")
        g.afterStateQuery = nil
        v.handsClear = true; g.commands = []; g.rejectRelease = true
        let rejectedOpening = await run("prepare")
        precondition(rejectedOpening["status"] as? String == "blocked")
        precondition(g.commands.filter { $0.hasPrefix("gripper_release:") }.count == 1, "A rejected opening was retried or followed by the second jaw")
        g.rejectRelease = false; g.commands = []
        g.afterRelease = { g.stale = true }
        let staleOpening = await run("prepare")
        precondition(staleOpening["status"] as? String == "blocked")
        precondition(g.commands.filter { $0.hasPrefix("gripper_release:") }.count == 1)
        g.afterRelease = nil; g.stale = false
        // Gateway revocation is authoritative even after successful preparation.
        g.calibrated = []; g.commands = []
        let revoked = await run("prepare")
        precondition(revoked["status"] as? String == "blocked")
        precondition(!g.commands.contains { $0.hasPrefix("calibrate") || $0.hasPrefix("gripper_release") })
        print("Preparation: manual calibration reused, both jaws reopened on every request, hand/freshness/rejection/revoked-calibration checks preserved")
        // A core may have entered active mode before a prior acknowledgement
        // failed. A whole active arm must still verify position mode to move.
        v.blocked = false; g.q = ["left": zero, "right": zero]; g.mode = ["left": 1, "right": 0]; g.commands = []
        g.modeFeedbackDelay = 0.3
        let startup = await run("startup")
        g.modeFeedbackDelay = 0
        precondition(startup["status"] as? String == "completed", startup.description)
        precondition(g.commands.filter { $0.hasPrefix("calibrate:") }.count == 2)
        precondition(g.commands.filter { $0.hasPrefix("waypoint") }.count == 12)
        precondition(g.commands.firstIndex(of: "calibrate:left")! > g.commands.lastIndex(of: "waypoint_6:right")!)
        precondition(g.mode.values.allSatisfy { $0 == 2 })
        print("Startup: both arms reached front before either gripper calibration")

        g.commands = []; g.calibrated = ["left"]
        let partialCalibration = await run("prepare")
        precondition(partialCalibration["status"] as? String == "completed")
        precondition(g.commands.filter { $0.hasPrefix("calibrate:") } == ["calibrate:right"], "Already accepted jaw recalibrated")
        precondition(g.commands.filter { $0.hasPrefix("gripper_release:") }.count == 2)
        g.commands = []; v.blocked = true
        let unobservedGrab = await run("grab")
        precondition(unobservedGrab["status"] as? String == "blocked")
        precondition(g.commands.filter { $0.hasPrefix("gripper_release:") }.count == 2)
        precondition(!g.commands.contains { $0.hasPrefix("gripper_hold") }, "Opening acceptance was used as authorization to close")
        g.commands = []
        let wave = await run("wave")
        precondition(wave["status"] as? String == "completed" && wave["measured"] as? Bool == true)
        precondition(g.commands.filter { $0.hasPrefix("waypoint") }.count == 8)
        precondition(!g.commands.contains { $0.hasPrefix("calibrate") }, "Greeting repeated gripper calibration")
        precondition(!g.commands.contains { $0.hasPrefix("gripper_") }, "Supervised gesture unexpectedly moved a jaw")
        v.blocked = false
        precondition(g.q.allSatisfy { ROBArmRoutinePlan.near($0.value, ROBArmRoutinePlan.target(index: 6, physicalLeft: $0.key == "right")!) })
        print("Greeting: locally timed paired motion returned to the measured front pose")
        // Camera-only capture must produce a reusable clip without emitting a
        // motor command. The production collector and builder run unchanged.
        let key = "ROBArmFrontCorridorRenditionsV1"
        let previousRecordings = UserDefaults.standard.data(forKey: key)
        defer {
            if let previousRecordings { UserDefaults.standard.set(previousRecordings, forKey: key) }
            else { UserDefaults.standard.removeObject(forKey: key) }
        }
        var poseSequence: UInt64 = 100
        let bodyFrames = Timer(timeInterval: 0.2, repeats: true) { _ in
            poseSequence += 1
            v.demonstrationSample = .init(sequence: poseSequence,
                capturedAt: Date().timeIntervalSince1970 * 1000, elevation: 0.5,
                bodyCenterX: 0.5, bodyCenterY: 0.5, torsoHeight: 0.3)
        }
        RunLoop.main.add(bodyFrames, forMode: .common)
        g.commands = []
        let taught = await run("teach")
        bodyFrames.invalidate(); v.demonstrationSample = nil
        precondition(taught["status"] as? String == "recorded" && g.commands.isEmpty, taught.description)
        precondition(!r.ownsPhysicalMotion)
        let replay = await run("replay", target: taught["clip_id"] as! String)
        precondition(replay["status"] as? String == "completed" && replay["measured"] as? Bool == true)
        precondition(g.commands.filter { $0.hasPrefix("waypoint") }.count == 4)
        if let previousRecordings { UserDefaults.standard.set(previousRecordings, forKey: key) }
        else { UserDefaults.standard.removeObject(forKey: key) }
        print("Teaching: no motor commands; saved bounded clip replayed with measured arrival")
        g.commands = []; v.objectInRight = true
        let grip = await run("grab")
        precondition(grip["status"] as? String == "grip_attempted", grip.description)
        precondition(g.commands.contains("gripper_hold:left"), "Physical right routed to wrong Amber core")
        precondition(g.commands.filter { $0.hasPrefix("gripper_release:") }.count == 2)
        precondition(g.commands.lastIndex(of: "gripper_release:right")! < g.commands.firstIndex(of: "gripper_hold:left")!, "Grab closed before automatically opening both jaws")
        precondition(!g.commands.contains { $0.hasPrefix("calibrate") }, "Recalibrated around a presented object")
        v.objectInRight = false; g.commands = []
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { v.fresh = false }
        let lostCamera = await run("relax")
        precondition(lostCamera["status"] as? String == "blocked")
        precondition(!g.commands.contains { $0.hasPrefix("deactivate") }, "Torque removed after failed return")
        precondition(g.commands.contains("priority_hold:left"))
        v.fresh = true; g.commands = []
        let sessionGrant: NSDictionary = await withCheckedContinuation { continuation in
            approvals.beginArmSession { continuation.resume(returning: $0) }
        }
        precondition(sessionGrant["status"] as? String == "completed" && approvals.armSessionActive)
        let beforeReturn = requestCount
        let relax = await run("relax")
        precondition(relax["status"] as? String == "completed", relax.description)
        precondition(requestCount == beforeReturn, "Returning empty arms requested approval")
        precondition(approvals.armSessionActive, "An empty-arm return needlessly discarded the active session")
        approvals.cancel(reason: "Fixture session ended")
        precondition(g.mode.values.allSatisfy { $0 == 0 })
        precondition(g.commands.firstIndex(of: "deactivate:left")! > g.commands.lastIndex(of: "waypoint_0:right")!)
        precondition(ROBAmberArmMotionArbiter.shared.owners.isEmpty)
        print("Relax: failed return held torque; successful return deactivated only at hanging")

        g.commands = []
        let missing = await run("replay")
        precondition(missing["status"] as? String == "blocked" && g.commands.isEmpty)
        g.stale = true
        let stale = await run("startup")
        precondition(stale["status"] as? String == "blocked" && !g.commands.contains { $0.hasPrefix("position_mode") })
        print("Arm routine fixtures passed (no hardware access)")
        exit(0)
    }
    static func main() {
        setbuf(stdout, nil)
        Task { @MainActor in
            if CommandLine.arguments.last == "copilot-reach-preview" {
                await testCopilotReachPreview(); exit(0)
            }
            if CommandLine.arguments.last == "torso-ready-preparation" {
                do { try await testTorsoReady(); exit(0) }
                catch { fatalError(error.localizedDescription) }
            }
            await test()
        }
        RunLoop.main.run()
    }
}
