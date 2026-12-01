import AppKit
import simd

enum ROBArmRoutineError: LocalizedError {
    case blocked(String)
    var errorDescription: String? { if case .blocked(let detail) = self { return detail }; return nil }
}

/// One owner for startup, prepare/grab/hold and gentle relax. Both arms move
/// together with bounded, distance-based segment timing. Camera/telemetry monitoring and the
/// gateway watchdog continue independently of language-model latency.
@objcMembers final class ROBArmRoutineCoordinator: NSObject {
    static let shared = ROBArmRoutineCoordinator()
    private(set) var isRunning = false
    private(set) var status = "Arms idle"
    private(set) var inspectionPanDegrees = 0.0
    var ownsPhysicalMotion: Bool { (isRunning && activeCommand != "teach") || ROBShowMotionCoordinator.shared.isRunning || ROBLeftArmTrial.shared.isRunning || ROBLeftArmTrial.shared.isPreparingPreviewedCanObservation }
    var cameraDemand: ((Bool) -> Void)?
    var prepareView: (() -> Bool)?
    var viewIsStationary: (() -> Bool)?
    var viewStatus: (() -> String)?

    private let gateway = ROBAmberGatewayClient.shared
    private let vision = ROBArmRoutineVision.shared
    private var task: Task<Void, Never>?
    private var observer: NSObjectProtocol?
    private var timer: Timer?
    private var owner: UUID?
    private var generation: UInt64 = 0
    private var referencedGeneration: UInt64 = 0
    private var acknowledgements: [UInt64: Bool] = [:]
    private var expected: Set<UInt64> = []
    private var renewalIDs: Set<UInt64> = []
    private var renewalSentAt: [UInt64: Double] = [:]
    private var leased: Set<String> = []
    private var lastRenewal = 0.0
    private var deadline = 0.0
    private var failure: String?
    private var superviseCamera = false
    private var supervisedRoute = false
    private var moving = false
    private var completion: ((NSDictionary) -> Void)?
    private var startupTicket: UUID?
    private var activeCommand = ""
    private var activeRendition: ROBArmRendition?
    private let arms = ["left", "right"] // gateway keys; physical sides convert at the boundary
    private var torsoClearanceModels: [String: ROBGhostRobotModel] = [:]
    private var readyPreparationID: UUID?
    private var readyPreparationBody = ""
    private var readyPreparationPlans: [String: ROBOperatorObservedReadyPlan] = [:]
    private var readyPreparationArm: String?
    private var readyPreparationStep = -1
    private var readyDispatchStart: [Double]?
    private var readyLastCurrents: [String: [Double]] = [:]
    private var readyLastSequences: [String: UInt64] = [:]
    private var readyCurrentLimit = 0.0

    private func readyModel(_ key: String) throws -> ROBGhostRobotModel {
        let physical = key == "right" ? "left" : "right"
        if let cached = torsoClearanceModels[physical] { return cached }
        guard let directory = Bundle.main.url(forResource: "ShadowPlanner", withExtension: nil) else {
            throw ROBArmRoutineError.blocked("The arm geometry is unavailable.")
        }
        let model = try ROBGhostRobotModel(directory: directory, physicalSide: physical)
        torsoClearanceModels[physical] = model
        return model
    }

    private func torsoPreparationContext() throws -> String {
        guard !ownsPhysicalMotion, gateway.isReady(), !ROBGripperStartupCalibration.shared.isRunning else {
            throw ROBArmRoutineError.blocked("The arms must be connected and idle for a fresh preparation.")
        }
        var object: [String: Any] = ["gateway": gateway.connectionSnapshot()["sessionGeneration"] ?? 0,
            "body": ROBFixedHeadBodyMotionIdentity.currentIdentity, "ready": ROBCanRecyclingReadyPose.revision]
        for key in arms {
            let model = try readyModel(key), modes = gateway.modes(forArm: key).map(\.intValue)
            _ = try measured(key)
            guard modes.count == 7, modes.allSatisfy({ $0 == 0 }) || modes.allSatisfy({ $0 == 2 }) else {
                throw ROBArmRoutineError.blocked("Each arm must be inactive or holding uniformly before preparation.")
            }
            // Position feedback is reacquired for every full plan and segment.
            // Encoder quantization during a hold must not revoke task authority.
            object[key] = ["modes": modes, "model": model.modelID,
                           "geometry": model.geometryID, "mapping": model.selectedMappingID]
        }
        return ROBGhostRobotModel.hash(try JSONSerialization.data(withJSONObject: object, options: .sortedKeys))
    }

    @nonobjc func torsoPreparationTemplate() throws -> [String: Any] {
        ROBControllerArmApproval.shared.torsoPreparationTemplate(context: try torsoPreparationContext(), readyPoseRevision: ROBCanRecyclingReadyPose.revision)
    }

    /// Only the dedicated native sandbox file action reaches this entry. The
    /// receipt is consumed once; neither ordinary model text nor a can grant
    /// can select this operator-observed route.
    @nonobjc func prepareArmsForTorsoTest(receipt: URL, completion: @escaping (NSDictionary) -> Void) {
        do {
            let context = try torsoPreparationContext()
            let limit = UserDefaults.standard.double(forKey: ROBLeftArmTrial.currentLimitKey)
            guard limit.isFinite, limit >= 0 else { throw ROBArmRoutineError.blocked("Invalid current-jump limit.") }
            let grant = try ROBControllerArmApproval.shared.consumeTorsoPreparationReceipt(receipt, context: context, readyPoseRevision: ROBCanRecyclingReadyPose.revision)
            let id = UUID()
            guard ROBAmberArmMotionArbiter.shared.reserve(.left, owner: id) else {
                throw ROBArmRoutineError.blocked("Another controller owns the left arm.")
            }
            guard ROBAmberArmMotionArbiter.shared.reserve(.right, owner: id) else {
                ROBAmberArmMotionArbiter.shared.release(.left, owner: id)
                throw ROBArmRoutineError.blocked("Another controller owns the right arm.")
            }
            owner = id; readyPreparationID = grant; readyPreparationBody = ROBFixedHeadBodyMotionIdentity.currentIdentity
            readyCurrentLimit = limit; readyLastCurrents = [:]; readyLastSequences = [:]; readyPreparationPlans = [:]
            isRunning = true; activeCommand = "torso-ready"; failure = nil; self.completion = completion
            deadline = ProcessInfo.processInfo.systemUptime + 180
            generation = 0; moving = false; supervisedRoute = false; superviseCamera = false
            vision.setActive(true); cameraDemand?(true)
            setStatus("Reviewing both coordinated empty-arm lifts; operator watching clearance")
            let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in self?.monitor() }
            self.timer = timer; RunLoop.main.add(timer, forMode: .common)
            task = Task { @MainActor [weak self] in
                guard let self else { return }
                do { self.finish(try await self.executeTorsoPreparation(), hold: true) }
                catch { self.finish(["status": "blocked", "detail": self.failure ?? error.localizedDescription], hold: true) }
            }
        } catch { completion(["status": "blocked", "detail": error.localizedDescription]) }
    }

    @MainActor private func executeTorsoPreparation() async throws -> NSDictionary {
        generation = (gateway.connectionSnapshot()["sessionGeneration"] as? NSNumber)?.uint64Value ?? 0
        guard generation > 0 else { throw ROBArmRoutineError.blocked("The arm gateway is not authenticated.") }
        try await accepted(arms.map { try send(gateway.queryMode(forArm: $0)) })
        // Review both complete paths before changing torque. Rebuild again
        // from actual position-mode feedback before dispatching any waypoint.
        for key in arms {
            let model = try readyModel(key), q = try measured(key)
            _ = try await Task.detached(priority: .userInitiated) {
                try ROBOperatorObservedReadyPlan.make(model: model, baseline: q)
            }.value
            try check()
        }
        for key in arms where !gateway.modes(forArm: key).allSatisfy({ $0.intValue == 2 }) {
            try await accepted([try send(gateway.enterPositionMode(forArm: key))])
        }
        let before = Dictionary(uniqueKeysWithValues: arms.map { ($0, gateway.telemetry(forArm: $0)?.sequence ?? 0) })
        try await wait(seconds: 3, reason: "Both arms did not report fresh position holds; no lift was sent.") {
            arms.allSatisfy { key in
                guard let sample = gateway.telemetry(forArm: key), sample.sequence > before[key]!,
                      (try? measured(key)) != nil, sample.statuses.count == 7,
                      sample.statuses.allSatisfy({ $0.intValue == 2 }) else { return false }
                return gateway.modes(forArm: key).count == 7 && gateway.modes(forArm: key).allSatisfy({ $0.intValue == 2 })
            }
        }
        for key in arms {
            let model = try readyModel(key), q = try measured(key)
            readyPreparationPlans[key] = try await Task.detached(priority: .userInitiated) {
                try ROBOperatorObservedReadyPlan.make(model: model, baseline: q)
            }.value
            try check()
        }
        // One complete arm at a time reduces simultaneous power demand. All
        // seven joints in that arm share each coordinated trajectory.
        for key in arms {
            let model = try readyModel(key), plan = readyPreparationPlans[key]!
            readyPreparationArm = key
            for (index, step) in plan.steps.enumerated() {
                readyPreparationStep = index
                let actual = try measured(key)
                let expected = index == 0 ? plan.baseline : plan.steps[index-1].positions
                guard ROBCanRecyclingReadyPose.reached(actual, goal: expected) else {
                    throw ROBArmRoutineError.blocked("The measured arm left the reviewed lift start; holding.")
                }
                try await Task.detached(priority: .userInitiated) {
                    try plan.review(from: actual, to: step.positions, final: index == plan.steps.count-1, model: model)
                }.value
                try check()
                readyDispatchStart = actual
                let sentAt = ProcessInfo.processInfo.systemUptime
                moving = true
                setStatus("Raising \(model.physicalSide) arm to grasp-ready · \(index+1)/\(plan.steps.count)")
                let command = gateway.sendTorsoPreparationStep(arm: key, index: index,
                    duration: step.seconds, expectedSessionGeneration: generation)
                guard command != 0 else {
                    throw ROBArmRoutineError.blocked(gateway.torsoPreparationRejection ?? "Grasp-ready dispatch was refused.")
                }
                try await accepted([try send(command)])
                readyDispatchStart = nil; leased.insert(key); lastRenewal = ProcessInfo.processInfo.systemUptime
                var settler = ROBArmRoutineSettler()
                try await wait(seconds: step.seconds + 3, reason: "The grasp-ready segment did not reach its measured target.") {
                    guard let sample = gateway.telemetry(forArm: key) else { return false }
                    let q = sample.positionsRadians.map(\.doubleValue)
                    return settler.observe(sequence: sample.sequence, positions: q, target: step.positions,
                        now: ProcessInfo.processInfo.systemUptime) && ROBCanRecyclingReadyPose.reached(q, goal: step.positions) &&
                        ProcessInfo.processInfo.systemUptime - sentAt >= step.seconds
                }
                moving = false
            }
            // The gateway ends its lease as soon as priority_hold is accepted.
            // Retire this serial arm's renewals BEFORE awaiting that reply, so
            // a timer cannot renew an already-ended lease during the handoff.
            leased.remove(key); renewalIDs.removeAll(); renewalSentAt.removeAll()
            try await accepted([try send(gateway.priorityHold(forArm: key))])
        }
        for key in arms {
            let model = try readyModel(key), q = try measured(key)
            guard ROBCanRecyclingReadyPose.matches(q, physicalSide: model.physicalSide),
                  model.torsoTurnVerticalClearance(vendorJoints: q).map({ $0 >= 0.03 }) == true else {
                throw ROBArmRoutineError.blocked("Both measured ready holds were not confirmed.")
            }
        }
        return ["status": "completed", "detail": "Both arms reached measured grasp-ready holds above the treads. Jaws unchanged. Torso test may now be selected in Torso Rotation.",
                "camera_registration_verified": false, "clearance_source": "operator_observed", "jaw_commands": 0]
    }

    @nonobjc func approvedTorsoPreparationTarget(arm: String, index: Int, duration: Double, generation: UInt64) -> [Double]? {
        guard Thread.isMainThread, isRunning, activeCommand == "torso-ready", readyPreparationID != nil,
              failure == nil, owner != nil, generation == self.generation,
              readyPreparationBody == ROBFixedHeadBodyMotionIdentity.currentIdentity,
              ProcessInfo.processInfo.systemUptime < deadline, readyPreparationArm == arm, readyPreparationStep == index,
              let plan = readyPreparationPlans[arm], plan.steps.indices.contains(index),
              plan.steps[index].seconds == duration, let reviewed = readyDispatchStart,
              let actual = try? measured(arm), ROBCanRecyclingReadyPose.reached(actual, goal: reviewed) else { return nil }
        readyDispatchStart = nil
        return plan.steps[index].positions
    }

    /// A torso turn may not sweep either hanging gripper across a tread.
    /// Use real motor feedback and each physical arm's own model mapping.
    var torsoRotationBlockReason: String? {
        if ownsPhysicalMotion { return "Finish the arm movement before turning the torso." }
        for physical in ["left", "right"] {
            let key = physical == "left" ? "right" : "left"
            guard let sample = gateway.telemetry(forArm: key), sample.sequence > 0,
                  sample.effectiveSampleAgeMilliseconds <= ROBArmFeedbackTiming.maximumAgeMilliseconds,
                  sample.positionsRadians.count == 7 else {
                return "Waiting for fresh \(physical)-arm feedback before torso rotation."
            }
            guard sample.statuses.count == 7, sample.statuses.allSatisfy({ $0.intValue == 2 }),
                  gateway.modes(forArm: key).count == 7, gateway.modes(forArm: key).allSatisfy({ $0.intValue == 2 }) else {
                return "Raise and hold both arms upright before turning; the \(physical) arm is not holding position."
            }
            if torsoClearanceModels[physical] == nil,
               let directory = Bundle.main.url(forResource: "ShadowPlanner", withExtension: nil) {
                torsoClearanceModels[physical] = try? ROBGhostRobotModel(directory: directory, physicalSide: physical)
            }
            guard let model = torsoClearanceModels[physical],
                  let clearance = model.torsoTurnVerticalClearance(vendorJoints: sample.positionsRadians.map(\.doubleValue)) else {
                return "The \(physical)-arm model cannot establish tread clearance for a torso turn."
            }
            guard clearance >= 0.03 else {
                return "Raise the \(physical) arm upright before turning; its arm/gripper envelope is below the tread clearance."
            }
        }
        return nil
    }

    var copilotPersonClearance: Bool { vision.fresh && vision.handsClear }

    func copilotArmInventory() -> NSDictionary {
        var result = [String: Any]()
        for side in ["left", "right"] {
            let key = side == "left" ? "right" : "left"
            let sample = gateway.telemetry(forArm: key)
            let fresh = gateway.isReady() && (sample?.sequence ?? 0) > 0 &&
                (sample?.effectiveSampleAgeMilliseconds ?? .infinity) <= ROBArmFeedbackTiming.maximumAgeMilliseconds &&
                (sample?.positionsRadians.count ?? 0) == 7
            result[side] = ["fresh_joint_feedback": fresh, "joints": 7, "gripper": true,
                "real_motion": side == "left" ? ["prepare (paired)", "grab (paired)", "left_recycle_can"] :
                    ["prepare (paired)", "grab (paired)", "right_pickup_can", "right_recycle_can"],
                "requires_task_preflight": true, "freeform_reach": "arm_reach_preview only"]
        }
        return result as NSDictionary
    }

    @objc(previewReachForArm:forwardCM:leftCM:upCM:completion:)
    func previewReach(arm: String, forwardCM: Double, leftCM: Double, upCM: Double,
                      completion: @escaping (NSDictionary) -> Void) {
        let offset = SIMD3(forwardCM, leftCM, upCM)
        let length = simd_length(offset)
        guard ["left", "right"].contains(arm), length.isFinite, length > 0, length <= 10 else {
            completion(["status": "rejected", "detail": "Choose a physical arm and a nonzero displacement of up to ten centimeters."]); return
        }
        guard let directory = Bundle.main.url(forResource: "ShadowPlanner", withExtension: nil) else {
            completion(["status": "unavailable", "motor_output": false, "detail": "The arm geometry is unavailable."]); return
        }
        let wire = arm == "left" ? "right" : "left"
        let sample = gateway.isReady() ? gateway.telemetry(forArm: wire) : nil
        let joints = sample?.positionsRadians.map(\.doubleValue) ?? []
        let live = (sample?.sequence ?? 0) > 0 && (sample?.effectiveSampleAgeMilliseconds ?? .infinity) <= ROBArmFeedbackTiming.maximumAgeMilliseconds &&
            joints.count == 7 && joints.allSatisfy(\.isFinite)
        // Freeze the input on the owner queue. Geometry loading and numerical IK must not stall motion watchdogs.
        DispatchQueue.global(qos: .userInitiated).async {
            let receipt: NSDictionary
            do {
                let model = try ROBGhostRobotModel(directory: directory, physicalSide: arm)
                let start = live ? model.positions(vendorLeft: joints) : model.reference
                guard let tip = model.toolPosition(start) else { throw ROBArmRoutineError.blocked("The modeled tool origin is unavailable.") }
                let target = tip + offset / 100
                let endpoint = model.solveLeft(target: target, from: start).flatMap { model.toolPosition($0) }
                var result: [String: Any] = ["status": "simulated", "arm": arm, "baseline": live ? "fresh_arm_encoders_and_model_body_reference" : "saved_model_reference",
                    "position_ik_solution": endpoint != nil, "motor_output": false, "execution_available": false,
                    "detail": "Position-only model preview. Freeform physical reaches need a calibrated, clutched motion executor with scene, payload and path clearance."]
                if let endpoint {
                    let delta = (endpoint - tip) * 100
                    result["modeled_offset_cm"] = ["forward": delta.x, "left": delta.y, "up": delta.z]
                    result["endpoint_error_cm"] = simd_distance(endpoint, target) * 100
                }
                receipt = result as NSDictionary
            } catch { receipt = ["status": "unavailable", "motor_output": false, "detail": error.localizedDescription] }
            DispatchQueue.main.async { completion(receipt) }
        }
    }

    func capabilitySnapshot() -> NSDictionary {
        ["status": isRunning || ROBLeftArmTrial.shared.isRunning ? "running" : "idle", "detail": status,
         "commands": ["status", "prepare", "grab", "hold", "relax", "wave", "teach", "replay", "stop", "arm_session", "end_arm_session"] + ROBLeftArmTrial.commands,
         "arm_session": ROBControllerArmApproval.shared.armSessionDetail,
         "left_arm_trial": ["status": ROBLeftArmTrial.shared.status, "running": ROBLeftArmTrial.shared.isRunning,
             "current_recording": ROBLeftArmTrial.shared.lastRecordingPath,
             "instructions": "left_wave moves only the physical left arm. left_prepare presents and opens empty jaws. left_grip closes on an operator-positioned object without arm travel. left_release opens after the receiver supports it. left_relax lowers the empty arm. left_object_cycle combines the five-segment raise, empty-jaw setup/opening, stationary intensity-2 grip and return, then empty-arm lowering and deactivation under one controller approval, bounded to 180 seconds. Use the local readiness controls when the object is placed with fingers clear, the receiver supports it, and the object is clear of the jaws. Readiness does not require another approval. Standalone commands each need one approval. Never grip a human hand; retention and force remain unverified."],
         "gateway_ready": gateway.isReady(), "camera": "main face RGB-D",
         "workspace_search": ROBWorkspaceSearch.shared.lastReport,
         "recycling_task": "left_recycle_can or right_recycle_can selects the physical arm explicitly and searches with offline object detection and neck sweeps, confirms the can and orange bucket twice with aligned depth, asks a nearby person to point if missing, then attempts a bounded locally planned transfer at intensity 2. One controller approval; no per-step Continue. Geometry is provisional; placement and retention are unmeasured. left_search_workspace and left_check_hanging never activate an arm. left_pick_place runs the saved tabletop route.",
         "camera_ready": vision.fresh, "camera_detail": vision.readinessDescription,
         "motion_owner": "local coordinator; paired arms and bounded segments",
         "corridor_revision": ROBArmRendition.revision,
         "route_supervision": "One explicit controller approval covers the taught route despite incomplete camera visibility. Operator watches clearance; live camera, hand/person veto, motor feedback and Stop remain active. Calibration and closing require a stationary camera assessment; every preparation automatically requests both calibrated jaws open under live camera and operator supervision.",
         "limits": "Fixed hanging/front corridor only. Teach/replay maps symmetric relative lift order; no general human joint copying, arbitrary reach or full-environment collision guarantee. Empty jaws required for greetings/replay.",
         "preparation": "Every prepare/startup/grab/hold opens both calibrated grippers at the stationary front pose. Current gateway calibration acceptance is reused, including manual diagnostics calibration. Opening is not measured jaw feedback.",
         "gripper_completion": "command acceptance and visual observations; force and secure grasp unverified"]
    }

    override init() {
        super.init()
        observer = NotificationCenter.default.addObserver(forName: .ROBAmberGatewayCommandDidComplete,
            object: gateway, queue: .main) { [weak self] note in
                guard let self, let id = (note.userInfo?["commandID"] as? NSNumber)?.uint64Value else { return }
                let accepted = note.userInfo?["accepted"] as? Bool == true
                if self.renewalIDs.remove(id) != nil {
                    self.renewalSentAt.removeValue(forKey: id)
                    if !accepted { self.abort("The arm motion lease could not be renewed.") }
                } else if self.expected.contains(id) {
                    self.acknowledgements[id] = accepted
                    if !accepted { self.abort(note.userInfo?["error"] as? String ?? "An arm command was rejected.") }
                }
            }
    }

    /// Only complete, named native shortcuts bypass Astra. Conversational
    /// pickup, hold, search, recycling and compound intentions go to the operator copilot.
    static func operatorShortcutForText(_ text: String) -> String? {
        guard let command = commandForText(text) else { return nil }
        switch command {
        case "manual_arm_session", "arm_session", "end_arm_session", "left_check_hanging",
             "left_pick_place", "left_object_cycle", "left_wave", "left_prepare", "left_grip",
             "left_release", "left_relax", "teach", "replay", "relax", "prepare":
            return command
        case "wave":
            let value = text.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
            let exactWave = #"^(?:(?:rob|robbie|robot)[, ]+)?(?:please )?wave(?: (?:to|at) (?:me|us))?[.!?]*$"#
            return value.range(of: exactWave, options: .regularExpression) != nil ? command : nil
        default:
            return nil
        }
    }

    /// Narrow local fallback for addressed speech and the chat composer. A
    /// discussion about grabbing, a negation, or 'hold on' is not a command.
    static func commandForText(_ text: String) -> String? {
        let value = text.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.range(of: "\\b(?:not|don't|don’t|stop|wait|never|unless|until|if|explain|quote|say)\\b", options: .regularExpression) == nil,
              !value.contains("\""), !value.contains("‘"), !value.contains("'") else { return nil }
        let prefix = "^(?:(?:rob|robbie|robot)[, ]+)?(?:(?:please|can you|could you|would you|i want you to) )?(?:please )?"
        if value.range(of: prefix + "(?:start|begin|enable) (?:a |the )?(?:15[- ]minute |fifteen[- ]minute )?manual arm(?:s)? (?:control )?session[.!?]*$", options: .regularExpression) != nil { return "manual_arm_session" }
        if value.range(of: prefix + "(?:start|begin|enable|authorize) (?:the |a )?(?:autonomous |rehearsal )?arm(?:s)? session[.!?]*$", options: .regularExpression) != nil { return "arm_session" }
        if value.range(of: prefix + "(?:end|disable|cancel) (?:the |this )?arm(?:s)? session[.!?]*$", options: .regularExpression) != nil { return "end_arm_session" }
        if value.range(of: prefix + "(?:recycle|clean up) (?:this |that |the |an? |empty )*(?:coke |soda )?can(?: in(?:to)? (?:the )?(?:orange )?bucket)?[.!?]*$", options: .regularExpression) != nil ||
            value.range(of: prefix + "(?:pick up|grab|take) .*(?:can|coke).*(?:put|place|drop|recycle).*(?:bucket|recycling)[.!?]*$", options: .regularExpression) != nil { return "left_recycle_can" }
        if value.range(of: prefix + "(?:find|look for|search for) (?:the |an? )?(?:orange bucket|coke can|can and (?:the )?orange bucket)[.!?]*$", options: .regularExpression) != nil { return "left_search_workspace" }
        if value.range(of: prefix + "(?:check|inspect|look at) (?:whether |if )?(?:the |your )?arms(?: are)? hanging[.!?]*$", options: .regularExpression) != nil { return "left_check_hanging" }
        if value.range(of: prefix + "(?:run|start) (?:the )?(?:saved )?(?:tabletop|can to bucket|can-to-bucket) task[.!?]*$", options: .regularExpression) != nil { return "left_pick_place" }
        for (pattern, command) in [
            ("(?:run |start )?(?:the )?left object cycle", "left_object_cycle"),
            ("(?:pick up|grip|take) (?:this|the object) (?:with (?:your |the )?left (?:arm|gripper|hand) )?and (?:return|give) it(?: back)?(?: to me)?(?:,? then lower (?:your |the )?left arm)?", "left_object_cycle"),
            ("pick up and return (?:this|the object)(?: with (?:your |the )?left (?:arm|gripper|hand))?", "left_object_cycle"),
            ("wave (?:with )?(?:your |the )?left arm", "left_wave"),
            ("(?:present|prepare|open) (?:your |the )?left (?:arm|gripper)", "left_prepare"),
            ("(?:grip|grab|hold) (?:this|the object) (?:with|in) (?:your |the )?left (?:arm|gripper|hand)", "left_grip"),
            ("(?:release|return) (?:the object|this|it)(?: from (?:your |the )?left (?:gripper|hand))?", "left_release"),
            ("(?:lower|relax) (?:your |the )?left arm", "left_relax")
        ] {
            if value.range(of: prefix + pattern + "[.!?]*$", options: .regularExpression) != nil { return command }
        }
        if value.range(of: prefix + "wave(?: (?:at|to) .+)?[.!?]*$", options: .regularExpression) != nil { return "wave" }
        if value.range(of: prefix + "(?:copy (?:me|my (?:pose|movement))|learn (?:this|my) (?:pose|movement)|record (?:this|my) (?:pose|movement))[.!?]*$", options: .regularExpression) != nil { return "teach" }
        if value.range(of: prefix + "(?:replay|repeat|imitate) (?:that|the|my|last|this) (?:pose|movement)[.!?]*$", options: .regularExpression) != nil { return "replay" }
        if value.range(of: prefix + "relax(?: (?:your |the )?arms)?[.!?]*$", options: .regularExpression) != nil { return "relax" }
        if value.range(of: prefix + "(?:prepare to (?:grab|hold)|bring (?:your |the )?arms (?:in |to the )?front)[.!?]*$", options: .regularExpression) != nil { return "prepare" }
        if value.range(of: prefix + "(?:grab|pick up|hold) (?:this|that|something|the|a|an|my)\\b.*$", options: .regularExpression) != nil {
            return value.contains("hold ") ? "hold" : "grab"
        }
        return nil
    }

    func wakeIfEnabled() {
        precondition(Thread.isMainThread)
        guard !UserDefaults.standard.bool(forKey: "ROBPassiveHardwareStartup") else { return }
        guard ROBArmRoutinePlan.sessionOnWake || UserDefaults.standard.bool(forKey: ROBArmRoutinePlan.startupDefaultsKey),
              !ROBControllerArmApproval.shared.armSessionActive,
              startupTicket == nil, !isRunning else { return }
        let ticket = UUID()
        startupTicket = ticket
        // Let cameras, serial discovery and the stored SSH tunnel recover once.
        // There is no indefinite retry or delayed surprise activation.
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            guard let self else { return }
            guard self.startupTicket == ticket else { return }
            self.startupTicket = nil
            guard !UserDefaults.standard.bool(forKey: "ROBPassiveHardwareStartup") else { return }
            guard ROBArmRoutinePlan.sessionOnWake || UserDefaults.standard.bool(forKey: ROBArmRoutinePlan.startupDefaultsKey) else { return }
            self.performCommand(ROBArmRoutinePlan.sessionOnWake ? "arm_session" : "startup", target: "") { _ in }
        }
    }

    func performCommand(_ command: String, target: String, completion: @escaping (NSDictionary) -> Void) {
        performCommand(command, target: target, reviewedCopilot: nil, completion: completion)
    }

    /// Only the foreground final-microphone proposal callback uses this route.
    @objc(performCopilotSpokenCommand:target:completion:)
    func performCopilotSpokenCommand(_ command: String, target: String, completion: @escaping (NSDictionary) -> Void) {
        precondition(Thread.isMainThread)
        guard let reviewed = ROBSpokenCopilotArmCommand(rawValue: command), target.utf8.count <= 160,
              reviewed == .grab || target.isEmpty else {
            completion(["status": "rejected", "detail": "Unsupported spoken arm command or target."]); return
        }
        let broker = ROBControllerArmApproval.shared
        let campaign = broker.standingLocalCanCampaignState
        if let state = campaign?["state"] as? String,
           ["paused", "executing", "recovering", "waiting_for_intervention", "blocked"].contains(state) {
            completion(["status": "blocked", "detail": "A can campaign is paused or occupied."]); return
        }
        if reviewed != .search && broker.standingCanCampaignMayHoldPayload {
            completion(["status": "blocked", "detail": "An unresolved payload may be held."]); return
        }
        if reviewed == .pickup, broker.standingLocalCanCampaignActive {
            ROBLeftArmTrial.shared.performCopilotCanPickup(completion: completion); return
        }
        performCommand(command, target: target, reviewedCopilot: reviewed, completion: completion)
    }

    private func performCommand(_ command: String, target: String, reviewedCopilot: ROBSpokenCopilotArmCommand?,
                                completion: @escaping (NSDictionary) -> Void) {
        precondition(Thread.isMainThread)
        if command == "manual_arm_session" {
            cancel(reason: "Operator requested a manual arm session")
            ROBShowMotionCoordinator.shared.stop()
            _ = ROBAmberGestureExecutor.shared.cancelCurrentGesture(reason: "Operator requested manual arm control")
            for arm in arms { _ = gateway.priorityHold(forArm: arm) }
            ROBControllerArmApproval.shared.beginManualArmSession { [weak self] result in
                self?.setStatus(result["detail"] as? String ?? "Manual session request ended")
                completion(result)
            }
            return
        }
        if command == "arm_session" {
            guard !ownsPhysicalMotion, !ROBControllerArmApproval.shared.isPending else {
                completion(["status": "busy", "detail": "Finish or stop the active motion before beginning an arm session."]); return
            }
            ROBControllerArmApproval.shared.beginArmSession { [weak self] result in
                self?.setStatus(result["detail"] as? String ?? "Arm-session request ended")
                // Authorization alone must not raise the arm or repeat jaw
                // calibration. Each selected sandbox test owns its motion.
                completion(result)
            }
            return
        }
        if command == "end_arm_session" {
            ROBControllerArmApproval.shared.cancel(reason: "Arm rehearsal session ended by operator")
            completion(["status": "completed", "detail": "Arm rehearsal authorization ended; hold requested for an active operation."]); return
        }
        if ROBGripperStartupCalibration.shared.isRunning {
            completion(["status": "busy", "detail": ROBGripperStartupCalibration.shared.status]); return
        }
        if let reviewedCopilot, reviewedCopilot != .grab, reviewedCopilot != .prepare {
            ROBLeftArmTrial.shared.statusChanged = { [weak self] in self?.setStatus($0) }
            ROBLeftArmTrial.shared.performReviewedCopilotCommand(reviewedCopilot, completion: completion)
            return
        }
        if ROBLeftArmTrial.commands.contains(command) {
            ROBLeftArmTrial.shared.statusChanged = { [weak self] in self?.setStatus($0) }
            ROBLeftArmTrial.shared.perform(command, target: target, completion: completion)
            return
        }
        guard !ROBLeftArmTrial.shared.isRunning else {
            completion(["status": "busy", "detail": "Left-arm trial is running; use Stop + hold first."]); return
        }
        guard !ROBShowMotionCoordinator.shared.isRunning else {
            completion(["status": "busy", "detail": "The show rehearsal owns motion. Use Stop + hold first."]); return
        }
        if command == "teach" { recordDemonstration(name: target, completion: completion); return }
        guard ["startup", "prepare", "grab", "hold", "relax", "wave", "replay"].contains(command) else {
            completion(["status": "rejected", "detail": "Unknown arm routine."]); return
        }
        if command == "relax" {
            if ROBControllerArmApproval.shared.isPending {
                ROBControllerArmApproval.shared.cancel(reason: "Empty-arm return requested")
            }
            cancelAuthorized(reason: "Empty-arm return requested")
            performAuthorizedCommand(command, target: target,
                inspectionPanDegrees: ROBArmRoutinePlan.inspectionPanDegrees(), completion: completion)
            return
        }
        guard !ROBControllerArmApproval.shared.isPending else {
            completion(["status": "busy", "detail": ROBControllerArmApproval.shared.status]); return
        }
        let rendition = command == "wave" ? ROBArmRendition.greeting
            : command == "replay" ? ROBArmImitationStore.shared.find(target.isEmpty ? "last" : target) : nil
        if command == "replay" && rendition == nil {
            completion(["status": "blocked", "detail": "Record a body demonstration first, or select a clip_id returned by robot_capabilities."]); return
        }
        let inspectionPan = ROBArmRoutinePlan.inspectionPanDegrees()
        var summary: String
        if let rendition {
            summary = "\(rendition.name): move both arms along the taught route, then replay \(rendition.waypoints.count) bounded front-corridor steps. Grippers stay unchanged; confirm they are empty. Both arms end in front."
        } else if command == "relax" { summary = "Return both arms gently to hanging, then deactivate position mode." }
        else { summary = "\(command.capitalized): bring both arms forward, calibrate both empty grippers if needed, and \(command == "grab" || command == "hold" ? "attempt a camera-checked grip of \(String(target.prefix(160)))" : "request both grippers open"). Both grippers open during preparation, including after an earlier grip; support any held object and clear the jaws." }
        if inspectionPan != 0 {
            summary += " Inspection camera pans 10° \(inspectionPan < 0 ? "right" : "left")."
        }
        summary += " " + ROBControllerArmApproval.supervisedRouteNotice
        let execute: (@escaping (NSDictionary) -> Void) -> Void = { [weak self] done in
            guard let self else { done(["status": "cancelled", "detail": "Arm runtime closed."]); return }
            self.performAuthorizedCommand(command, target: target, rendition: rendition,
                inspectionPanDegrees: inspectionPan, completion: done)
        }
        let cancel: () -> Void = { [weak self] in self?.cancelAuthorized(reason: "Operator cancelled or disconnected") }
        let finished: (NSDictionary) -> Void = { [weak self] result in
            if self?.isRunning != true { self?.setStatus(result["detail"] as? String ?? "Arm operation ended") }
            completion(result)
        }
        if let reviewedCopilot, reviewedCopilot == .grab || reviewedCopilot == .prepare {
            ROBControllerArmApproval.shared.requestReviewedCopilotArm(reviewedCopilot, summary: summary,
                execute: execute, cancel: cancel, completion: finished)
        } else {
            setStatus("Awaiting spoken or controller approval: \(summary)")
            ROBControllerArmApproval.shared.request(operation: rendition == nil ? command : "gesture", arm: "both",
                summary: summary, execute: execute, cancel: cancel, completion: finished)
        }
    }

    /// Continue only the exact, already-approved combined greeting. No public
    /// model tool can use this entry to skip the controller's one-shot grant.
    func continueApprovedGreeting(completion: @escaping (NSDictionary) -> Void) {
        guard ROBShowMotionCoordinator.shared.isRunning,
              ROBControllerArmApproval.shared.authorizesMotionPath(ROBShowMotionCoordinator.greetingSummary) else {
            completion(["status": "blocked", "detail": "The combined greeting has no active controller approval."]); return
        }
        performAuthorizedCommand("wave", target: "", rendition: .greeting, completion: completion)
    }

    /// Camera-only capture. Nothing in this path enters a motor mode or sends a
    /// target. Replay is a separate controller-approved operation.
    private func recordDemonstration(name: String, completion: @escaping (NSDictionary) -> Void) {
        guard !isRunning, !ROBControllerArmApproval.shared.isPending,
              !ROBAmberGestureExecutor.shared.isExecuting else {
            completion(["status": "busy", "detail": "Finish the current arm operation before teaching."]); return
        }
        isRunning = true; activeCommand = "teach"; self.completion = completion; failure = nil
        activeRendition = nil; generation = 0; superviseCamera = false; moving = false
        deadline = ProcessInfo.processInfo.systemUptime + 15
        vision.setActive(true, teaching: true); cameraDemand?(true)
        setStatus("Camera-only teaching: show both shoulders, hips and wrists; slowly raise and lower your arms for five seconds.")
        task = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await self.wait(seconds: 7, reason: "One clear body pose did not arrive in the forward camera.") {
                    guard let sample = self.vision.demonstrationSample else { return false }
                    return (0...700).contains(Date().timeIntervalSince1970 * 1000 - sample.capturedAt)
                }
                var builder = ROBArmDemonstrationBuilder(), lastSequence: UInt64 = 0
                var lastSeen = ProcessInfo.processInfo.systemUptime
                let end = lastSeen + 5
                while ProcessInfo.processInfo.systemUptime < end {
                    try self.check()
                    if let sample = self.vision.demonstrationSample, sample.sequence != lastSequence {
                        guard builder.append(sample, now: Date().timeIntervalSince1970 * 1000) else {
                            throw ROBArmRoutineError.blocked("Body tracking became stale or discontinuous; no rendition was saved.")
                        }
                        lastSequence = sample.sequence; lastSeen = ProcessInfo.processInfo.systemUptime
                    }
                    guard ProcessInfo.processInfo.systemUptime - lastSeen <= 0.8 else {
                        throw ROBArmRoutineError.blocked("The demonstrated body left view; no rendition was saved.")
                    }
                    try await Task.sleep(nanoseconds: 50_000_000)
                }
                guard let clip = builder.rendition(name: name.isEmpty ? "Camera demonstration" : name),
                      ROBArmImitationStore.shared.save(clip) else {
                    throw ROBArmRoutineError.blocked("The body demonstration did not provide enough stable poses.")
                }
                self.finish(["status": "recorded", "clip_id": clip.id,
                    "detail": "Recorded a symmetric front-corridor rendition. No motors moved. Replay needs controller approval and current camera clearance.",
                    "nominal_replay_motion_seconds": clip.nominalMotionSeconds, "operation_timeout_seconds": 90], hold: false)
            } catch {
                self.finish(["status": "blocked", "detail": self.failure ?? error.localizedDescription], hold: false)
            }
        }
    }

    private func performAuthorizedCommand(_ command: String, target: String, rendition: ROBArmRendition? = nil,
                                          inspectionPanDegrees: Double = 0, completion: @escaping (NSDictionary) -> Void) {
        precondition(Thread.isMainThread)
        guard ["startup", "prepare", "grab", "hold", "relax", "wave", "replay"].contains(command) else {
            completion(["status": "rejected", "detail": "Unknown arm routine."]); return
        }
        if isRunning {
            if command == "relax" && activeCommand != "relax" {
                // Stop the old trajectory first; wait for its task to release
                // reservations before planning from the new measured pose.
                cancelAuthorized(reason: "Relax requested")
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    let until = ProcessInfo.processInfo.systemUptime + 3
                    while self.isRunning && ProcessInfo.processInfo.systemUptime < until {
                        try? await Task.sleep(nanoseconds: 50_000_000)
                    }
                    if self.isRunning { completion(["status": "blocked", "detail": "The previous arm operation has not stopped."]) }
                    else { self.performAuthorizedCommand(command, target: target, rendition: rendition,
                        inspectionPanDegrees: inspectionPanDegrees, completion: completion) }
                }
            } else { completion(["status": "busy", "detail": status]) }
            return
        }
        let id = UUID()
        guard ROBAmberArmMotionArbiter.shared.reserve(.left, owner: id) else {
            completion(["status": "blocked", "detail": "Another controller owns the left arm."]); return
        }
        guard ROBAmberArmMotionArbiter.shared.reserve(.right, owner: id) else {
            ROBAmberArmMotionArbiter.shared.release(.left, owner: id)
            completion(["status": "blocked", "detail": "Another controller owns the right arm."]); return
        }
        startupTicket = nil
        activeRendition = rendition
        self.inspectionPanDegrees = inspectionPanDegrees
        supervisedRoute = command == "relax" || ROBControllerArmApproval.shared.authorizesSupervisedArmRoute()
        owner = id; isRunning = true; activeCommand = command; failure = nil; self.completion = completion
        deadline = ProcessInfo.processInfo.systemUptime + 90
        superviseCamera = false; moving = false; generation = 0
        vision.setActive(true); cameraDemand?(true)
        setStatus(command == "relax" ? "Returning arms gently to hanging" : "Checking cameras and arm feedback")
        if !gateway.isReady() { ROBAmberGatewayTunnel.shared.connect() }
        let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in self?.monitor() }
        self.timer = timer; RunLoop.main.add(timer, forMode: .common)
        task = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let result = try await self.execute(command, target: target)
                self.finish(result, hold: false)
            } catch {
                self.finish(["status": "blocked", "detail": self.failure ?? error.localizedDescription,
                             "camera": self.vision.healthSnapshot()], hold: true)
            }
        }
    }

    func cancel(reason: String) {
        ROBGripperStartupCalibration.shared.stop(reason: reason)
        ROBControllerArmApproval.shared.cancel(reason: reason)
        ROBLeftArmTrial.shared.cancel(reason: reason)
        cancelAuthorized(reason: reason)
    }

    /// Application maintenance stops execution without treating a restart as
    /// the operator's Stop. A standing campaign retains only its permission
    /// and object state; every old path and live execution still ends here.
    func suspendForApplicationRestart(reason: String) {
        ROBGripperStartupCalibration.shared.stop(reason: reason)
        ROBControllerArmApproval.shared.pauseStandingLocalCanCampaign(reason: reason)
        ROBLeftArmTrial.shared.cancel(reason: reason)
        cancelAuthorized(reason: reason)
    }

    private func cancelAuthorized(reason: String) {
        precondition(Thread.isMainThread)
        startupTicket = nil
        guard isRunning else { return }
        abort(reason)
    }

    private func abort(_ detail: String) {
        guard isRunning, failure == nil else { return }
        failure = detail; task?.cancel()
        if activeCommand != "teach" { for arm in arms { _ = gateway.priorityHold(forArm: arm) } }
        leased.removeAll(); moving = false
        setStatus(detail)
    }

    private func setStatus(_ detail: String) {
        status = detail
        NotificationCenter.default.post(name: Notification.Name("ROBArmRoutineDidChange"), object: self)
    }

    private func check() throws {
        try Task.checkCancellation()
        if let failure { throw ROBArmRoutineError.blocked(failure) }
        if activeCommand == "torso-ready" {
            guard readyPreparationID != nil, readyPreparationBody == ROBFixedHeadBodyMotionIdentity.currentIdentity else {
                throw ROBArmRoutineError.blocked("The supervised preparation lost its task or body context.")
            }
        }
        if supervisedRoute && activeCommand != "relax" && !ROBControllerArmApproval.shared.authorizesSupervisedArmRoute() {
            throw ROBArmRoutineError.blocked("Controller supervision ended; an arm hold was requested.")
        }
        if activeCommand != "teach", generation == 0, !gateway.isReady(),
           let connectionFailure = ROBAmberGatewayTunnel.shared.failureDetail {
            throw ROBArmRoutineError.blocked(connectionFailure)
        }
        guard ProcessInfo.processInfo.systemUptime < deadline else { throw ROBArmRoutineError.blocked("Arm operation exceeded its deadline.") }
        if superviseCamera {
            guard vision.fresh, viewIsStationary?() == true else {
                throw ROBArmRoutineError.blocked(cameraFailureDetail)
            }
            if moving && !vision.handsClear { throw ROBArmRoutineError.blocked("Person or hand clearance was lost.") }
        }
    }

    private var cameraFailureDetail: String {
        if !vision.fresh { return "Main-camera feedback lost. \(vision.readinessDescription)." }
        return "Inspection view changed. \(viewStatus?() ?? "The neck or torso moved.")"
    }

    @MainActor private func wait(seconds: Double, reason: String = "Timed out waiting for command acknowledgement or measured arrival.", until condition: () -> Bool) async throws {
        let until = ProcessInfo.processInfo.systemUptime + seconds
        while !condition() {
            try check()
            guard ProcessInfo.processInfo.systemUptime < until else { throw ROBArmRoutineError.blocked(reason) }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        try check()
    }

    private func send(_ id: UInt64) throws -> UInt64 {
        precondition(Thread.isMainThread)
        try check()
        guard id != 0 else { throw ROBArmRoutineError.blocked("The gateway refused an arm or gripper command.") }
        expected.insert(id); return id
    }

    @MainActor private func accepted(_ ids: [UInt64]) async throws {
        try await wait(seconds: 3) { ids.allSatisfy { acknowledgements[$0] == true } }
        for id in ids { expected.remove(id); acknowledgements.removeValue(forKey: id) }
    }

    private func measured(_ arm: String) throws -> [Double] {
        guard let sample = gateway.telemetry(forArm: arm), sample.sequence > 0,
              sample.effectiveSampleAgeMilliseconds <= ROBArmFeedbackTiming.maximumAgeMilliseconds,
              sample.effectiveGripperFeedbackAgeMilliseconds <= ROBArmFeedbackTiming.maximumAgeMilliseconds,
              sample.positionsRadians.count == 7 else { throw ROBArmRoutineError.blocked("Fresh per-motor feedback is missing on \(arm == "left" ? "ROB-right" : "ROB-left").") }
        return sample.positionsRadians.map(\.doubleValue)
    }

    private func verifyFrontBeforeGripperMotion() throws {
        try check()
        for arm in arms {
            let modes = gateway.modes(forArm: arm).map(\.intValue)
            let statuses = gateway.telemetry(forArm: arm)?.statuses.map(\.intValue) ?? []
            guard modes.count == 7, modes.allSatisfy({ $0 == 2 }),
                  statuses.count == 7, statuses.allSatisfy({ $0 == 2 }),
                  ROBArmRoutinePlan.near(try measured(arm), ROBArmRoutinePlan.target(index: 6, physicalLeft: arm == "right")!) else {
                throw ROBArmRoutineError.blocked("Both measured arms must remain in front and in position mode before gripper motion.")
            }
        }
    }

    @MainActor private func inspect(target: String, calibration: Bool = false, grippers: Bool = true) async throws -> ROBArmRoutineObservation {
        moving = false
        let observation = try await vision.observe(target: target, grippers: grippers) { [weak self] detail in
            self?.setStatus(detail)
        }
        try check()
        if grippers {
            if let reason = observation.gripperInspectionBlockReason { throw ROBArmRoutineError.blocked(reason) }
        } else if let reason = observation.motionBlockReason { throw ROBArmRoutineError.blocked(reason) }
        guard vision.handsClear else {
            throw ROBArmRoutineError.blocked("The live camera detector cannot confirm person and hand clearance. Keep hands away from the arms and grippers.")
        }
        if calibration && !observation.permitsCalibration {
            throw ROBArmRoutineError.blocked("Both grippers must be visible and empty in front, with hands clear, before calibration.")
        }
        return observation
    }

    @MainActor private func execute(_ command: String, target: String) async throws -> NSDictionary {
        try await wait(seconds: 12, reason: "The arm gateway did not connect. Check Amber Arm Diagnostics for the connection error.") { gateway.isReady() }
        let connectedGeneration = (gateway.connectionSnapshot()["sessionGeneration"] as? NSNumber)?.uint64Value ?? 0
        guard connectedGeneration > 0 else { throw ROBArmRoutineError.blocked("The arm gateway session is not authenticated.") }
        try await accepted(arms.map { try send(gateway.queryMode(forArm: $0)) })
        // A ready/ack packet can precede the first telemetry packet. Wait while
        // still non-actuating, then enable continuous freshness supervision.
        try await wait(seconds: 3, reason: "Fresh feedback from all arm and gripper motors did not arrive.") { arms.allSatisfy { (try? measured($0)) != nil } }
        guard gateway.isReady(),
              (gateway.connectionSnapshot()["sessionGeneration"] as? NSNumber)?.uint64Value == connectedGeneration else {
            throw ROBArmRoutineError.blocked("The gateway session changed during arm preflight.")
        }
        generation = connectedGeneration
        var routes: [String: [Int]] = [:]
        for arm in arms {
            let q = try measured(arm)
            guard let route = ROBArmRoutinePlan.route(from: q, physicalLeft: arm == "right", hanging: command == "relax") else {
                throw ROBArmRoutineError.blocked("An arm is outside the taught hanging/front route. No direct move to zero was sent.")
            }
            routes[arm] = route
        }
        // Already hanging: deactivate without energizing, camera motion or jaw motion.
        if command == "relax", routes.values.allSatisfy(\.isEmpty), arms.allSatisfy({ arm in
            let modes = gateway.modes(forArm: arm).map(\.intValue)
            return modes.count == 7 && modes.allSatisfy { $0 == 0 }
        }) {
            try await deactivateAtHanging()
            return ["status": "completed", "detail": "Both arms are measured at hanging zero and inactive."]
        }
        setStatus("Positioning the camera for arm inspection")
        try await wait(seconds: 12, reason: "The neck could not settle at the arm inspection view.") { prepareView?() == true }
        setStatus("Waiting for the main RGB-D inspection camera")
        do {
            try await wait(seconds: 10) { vision.fresh && viewIsStationary?() == true }
        } catch {
            try check()
            throw ROBArmRoutineError.blocked("Inspection cameras are not ready. \(vision.readinessDescription).")
        }
        superviseCamera = true
        let atHanging = arms.allSatisfy { arm in
            (try? measured(arm)).map { ROBArmRoutinePlan.near($0, Array(repeating: 0, count: 7)) } == true
        }
        if supervisedRoute {
            try check()
            guard vision.handsClear else { throw ROBArmRoutineError.blocked("A person or hand is too close to the arms. Clear the route before supervised movement.") }
            if referencedGeneration != generation {
                guard atHanging else {
                    throw ROBArmRoutineError.blocked("A new arm session must start at measured hanging zero with the operator confirming the physical pose. No unverified datum was accepted.")
                }
                referencedGeneration = generation
            }
            setStatus("Controller-approved taught route; operator watching clearance")
        } else {
            setStatus("Inspecting the complete arm path in the main camera")
            let observation = try await inspect(target: target, grippers: false)
            guard !atHanging || observation.hanging else {
                referencedGeneration = 0
                throw ROBArmRoutineError.blocked("Encoder zero does not match visually hanging arms; the session datum is invalid.")
            }
            if referencedGeneration != generation {
                guard observation.hanging, atHanging else {
                    throw ROBArmRoutineError.blocked("A new controller session needs camera-observed hanging arms at encoder zero. The B1 calibration was preserved.")
                }
                referencedGeneration = generation
            }
        }
        if command == "relax", routes.values.allSatisfy(\.isEmpty) {
            try await deactivateAtHanging()
            return ["status": "completed", "detail": "Both arms are at measured hanging zero and inactive."]
        }
        for arm in arms {
            let modes = gateway.modes(forArm: arm).map(\.intValue)
            guard modes.count == 7, modes.allSatisfy({ $0 == 0 }) || modes.allSatisfy({ $0 == 1 }) || modes.allSatisfy({ $0 == 2 }) else {
                throw ROBArmRoutineError.blocked("Arm modes are mixed or unsupported.")
            }
            if !modes.allSatisfy({ $0 == 2 }) {
                try await accepted([try send(gateway.enterPositionMode(forArm: arm))])
            }
        }
        // Mode acknowledgements and streamed CAN telemetry arrive separately.
        // Require a new matching sample after the acknowledgements before the
        // first waypoint, rather than treating a pre-entry sample as a fault.
        let modeSequences = Dictionary(uniqueKeysWithValues: arms.map {
            ($0, gateway.telemetry(forArm: $0)?.sequence ?? 0)
        })
        try await wait(seconds: 2, reason: "Fresh position-mode feedback did not arrive for both arms; no waypoint was sent.") {
            arms.allSatisfy { arm in
                guard let sample = gateway.telemetry(forArm: arm),
                      sample.sequence > modeSequences[arm]!,
                      sample.effectiveSampleAgeMilliseconds <= ROBArmFeedbackTiming.maximumAgeMilliseconds,
                      sample.statuses.count == 7,
                      sample.statuses.allSatisfy({ $0.intValue == 2 }) else { return false }
                let modes = gateway.modes(forArm: arm)
                return modes.count == 7 && modes.allSatisfy({ $0.intValue == 2 })
            }
        }
        try await moveRoutes(routes, detail: command == "relax" ? "Lowering both arms toward hanging" : "Bringing both arms into the camera view")
        if command == "relax" {
            try await deactivateAtHanging()
            return ["status": "completed", "detail": "Both arms reached hanging zero gently and are inactive."]
        }
        if let rendition = activeRendition, supervisedRoute {
            guard rendition.isValid else { throw ROBArmRoutineError.blocked("The taught rendition is invalid.") }
            try await moveRoutes(Dictionary(uniqueKeysWithValues: arms.map { ($0, rendition.waypoints) }),
                                 detail: "Replaying taught gesture under controller supervision")
            return ["status": "completed", "measured": true, "clip_id": rendition.id,
                "detail": "Both arms completed the taught gesture and reached the front pose under controller supervision. Grippers were unchanged; camera clearance was not certified."]
        }
        // The gateway owns calibration acceptance for this authenticated session.
        // Diagnostics may already have calibrated the jaws; a private routine
        // cache must not cause another full-travel calibration around an object.
        try verifyFrontBeforeGripperMotion()
        setStatus("Checking current gripper calibration")
        for arm in arms {
            try await accepted([try send(gateway.queryGripperState(forArm: arm))])
        }
        let uncalibrated = arms.filter {
            gateway.gripperSnapshot(forArm: $0)["calibrationState"] as? String != "command_accepted_unverified"
        }
        if !uncalibrated.isEmpty {
            _ = try await inspect(target: target, calibration: true)
            // Serial acknowledgements: the vendor globally serializes gripper commands.
            for arm in uncalibrated {
                moving = true
                try verifyFrontBeforeGripperMotion()
                setStatus("Calibrating \(arm == "left" ? "right" : "left") gripper in front")
                try await accepted([try send(gateway.calibrateGripper(forArm: arm))])
                let settledAt = ProcessInfo.processInfo.systemUptime + 2
                try await wait(seconds: 3) { ProcessInfo.processInfo.systemUptime >= settledAt }
                moving = false
            }
        }
        // Opening is preparation, not a side effect of first-time calibration.
        // The complete controller approval covers release of both jaws, including
        // support of any held object. Live camera/hand and motor checks stay on;
        // an MLX jaw label is not required to dispatch this supervised opening.
        for arm in arms {
            moving = true
            try verifyFrontBeforeGripperMotion()
            setStatus("Opening \(arm == "left" ? "right" : "left") gripper for the object")
            try await accepted([try send(gateway.controlGripper(forArm: arm, action: "release", force: 10))])
        }
        let openedAt = ProcessInfo.processInfo.systemUptime + 1.5
        try await wait(seconds: 3) { ProcessInfo.processInfo.systemUptime >= openedAt }
        moving = false
        if command == "prepare" || command == "startup" {
            return ["status": "completed", "gripper_calibration": "accepted_unverified",
                    "gripper_release": "accepted_unverified", "jaw_opening_verified": false,
                    "detail": "Both arms are measured in front and both gripper release commands were accepted. The jaws were commanded open for the object; jaw opening and force are not measured."]
        }
        let ready = try await inspect(target: target)
        guard ready.armsInFront, ready.leftJawOpen, ready.rightJawOpen else {
            throw ROBArmRoutineError.blocked("Gripper commands were accepted, but the cameras cannot verify both jaws opened.")
        }
        if let rendition = activeRendition {
            guard rendition.isValid, ready.permitsCalibration else {
                throw ROBArmRoutineError.blocked("Rendition requires both empty grippers and a visible clear corridor.")
            }
            try await moveRoutes(Dictionary(uniqueKeysWithValues: arms.map { ($0, rendition.waypoints) }),
                                 detail: "Replaying bounded front-arm rendition")
            return ["status": "completed", "measured": true, "clip_id": rendition.id,
                "detail": "Both arms reached the final front pose of the bounded rendition. This reproduces the order of relative lifts within the taught corridor, not the demonstrator's full joint pose or speed."]
        }
        if command == "grab" || command == "hold" {
            guard let arm = ready.graspArm else {
                return ["status": "ready_for_object", "detail": "Arms are in front and both grippers are open. The requested object is not clearly between one gripper's jaws. Reaching outside this pose needs camera-to-arm calibration.", "gripper_calibration": "accepted_unverified"]
            }
            moving = true
            try verifyFrontBeforeGripperMotion()
            try await accepted([try send(gateway.controlGripper(forArm: arm, action: "hold", force: 10))])
            let closedAt = ProcessInfo.processInfo.systemUptime + 1.5
            try await wait(seconds: 3) { ProcessInfo.processInfo.systemUptime >= closedAt }
            moving = false
            let after = try await inspect(target: target)
            let retained = arm == "left" ? after.rightJawClosedOnObject : after.leftJawClosedOnObject
            return ["status": "grip_attempted", "detail": retained
                ? "The close command was accepted and the camera sees the object between closed jaws. Grip force and a secure grasp are unverified."
                : "The close command was accepted, but the camera could not verify that the object was retained. The arms are holding position.",
                "visual_object_retained": retained, "physical_arm": arm == "left" ? "right" : "left"]
        }
        return ["status": "completed", "detail": "Both arms are measured in front; both gripper calibrations were accepted and both open jaws were observed. Absolute seven-joint camera calibration is unchanged.", "gripper_calibration": "accepted_unverified"]
    }

    @MainActor private func moveRoutes(_ initialRoutes: [String: [Int]], detail: String) async throws {
        var routes = initialRoutes
        while routes.values.contains(where: { !$0.isEmpty }) {
            moving = true
            try check()
            var targets: [String: [Double]] = [:], ids: [UInt64] = []
            let duration = try routes.compactMap { arm, route -> Double? in
                guard let index = route.first, let target = ROBArmRoutinePlan.target(index: index, physicalLeft: arm == "right") else { return nil }
                return ROBArmRoutinePlan.duration(from: try measured(arm), to: target)
            }.max() ?? ROBArmRoutinePlan.segmentSeconds
            moving = true
            for arm in arms where routes[arm]?.isEmpty == false {
                let index = routes[arm]!.removeFirst()
                guard let q = ROBArmRoutinePlan.target(index: index, physicalLeft: arm == "right") else { throw ROBArmRoutineError.blocked("Invalid route waypoint.") }
                targets[arm] = q
                let id = try send(gateway.sendRoutineWaypoint(arm: arm, index: index, duration: duration, expectedSessionGeneration: generation))
                ids.append(id)
            }
            setStatus(detail)
            let sentAt = ProcessInfo.processInfo.systemUptime
            try await accepted(ids)
            leased.formUnion(targets.keys)
            lastRenewal = ProcessInfo.processInfo.systemUptime
            var settlers = Dictionary(uniqueKeysWithValues: targets.keys.map { ($0, ROBArmRoutineSettler()) })
            var arrived: Set<String> = []
            try await wait(seconds: duration + 3) {
                for (arm, q) in targets {
                    guard let sample = gateway.telemetry(forArm: arm) else { continue }
                    if settlers[arm]!.observe(sequence: sample.sequence, positions: sample.positionsRadians.map(\.doubleValue),
                        target: q, now: ProcessInfo.processInfo.systemUptime) { arrived.insert(arm) }
                    else { arrived.remove(arm) }
                }
                return arrived.count == targets.count && ProcessInfo.processInfo.systemUptime - sentAt >= duration
            }
            moving = false
        }
    }

    @MainActor private func deactivateAtHanging() async throws {
        var settlers = Dictionary(uniqueKeysWithValues: arms.map { ($0, ROBArmRoutineSettler()) })
        try await wait(seconds: 2) {
            arms.allSatisfy { arm in
                guard let sample = gateway.telemetry(forArm: arm), sample.effectiveSampleAgeMilliseconds <= ROBArmFeedbackTiming.maximumAgeMilliseconds else { return false }
                return settlers[arm]!.observe(sequence: sample.sequence,
                    positions: sample.positionsRadians.map(\.doubleValue), target: Array(repeating: 0, count: 7),
                    now: ProcessInfo.processInfo.systemUptime)
            }
        }
        for arm in arms {
            guard ROBArmRoutinePlan.near(try measured(arm), Array(repeating: 0, count: 7)) else {
                throw ROBArmRoutineError.blocked("Hanging arrival is not verified; torque remains on.")
            }
        }
        moving = false; leased.removeAll()
        try await accepted(arms.map { try send(gateway.deactivateArm($0)) })
        try await wait(seconds: 2) {
            arms.allSatisfy { arm in
                let modes = gateway.modes(forArm: arm).map(\.intValue)
                return modes.count == 7 && modes.allSatisfy { $0 == 0 }
            }
        }
    }

    private func monitor() {
        precondition(Thread.isMainThread)
        guard isRunning, failure == nil else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if now > deadline { abort("Arm routine exceeded its execution deadline."); return }
        if activeCommand == "torso-ready" {
            do {
                try check()
                for key in arms {
                    guard let sample = gateway.telemetry(forArm: key), sample.currents.count == 7,
                          sample.currents.allSatisfy({ $0.doubleValue.isFinite }) else {
                        throw ROBArmRoutineError.blocked("Current feedback is missing during grasp-ready preparation.")
                    }
                    if sample.sequence > (readyLastSequences[key] ?? 0) {
                        let currents = sample.currents.map(\.doubleValue)
                        let jump = zip(currents, readyLastCurrents[key] ?? currents).map { abs($0-$1) }.max() ?? 0
                        readyLastCurrents[key] = currents; readyLastSequences[key] = sample.sequence
                        if readyCurrentLimit > 0 && jump > readyCurrentLimit {
                            throw ROBArmRoutineError.blocked("\(key == "left" ? "Right" : "Left") arm current jump \(jump) exceeded \(readyCurrentLimit) raw units; holding.")
                        }
                    }
                }
                if moving, let key = readyPreparationArm, let plan = readyPreparationPlans[key],
                   plan.steps.indices.contains(readyPreparationStep) {
                    // Intermediate servo overshoot may remain inside the full
                    // reviewed lift. Keep the authorized joint span as the
                    // live envelope; each waypoint still must settle to its
                    // measured target before the next segment is reviewed.
                    guard ROBCanRecyclingReadyPose.containsFeedback(try measured(key), from: plan.baseline,
                        to: plan.steps.last!.positions) else {
                        throw ROBArmRoutineError.blocked("A joint left its complete grasp-ready path bounds; holding.")
                    }
                }
            } catch { abort(error.localizedDescription); return }
        }
        if generation > 0 {
            guard gateway.isReady(), (gateway.connectionSnapshot()["sessionGeneration"] as? NSNumber)?.uint64Value == generation else {
                referencedGeneration = 0
                abort("The gateway session changed; the arm routine was stopped."); return
            }
            for arm in arms {
                if (try? measured(arm)) == nil {
                    referencedGeneration = 0
                    abort("Motor feedback went stale; an arm hold was requested."); return
                }
                if moving {
                    let modes = gateway.modes(forArm: arm).map(\.intValue)
                    let statuses = gateway.telemetry(forArm: arm)?.statuses.map(\.intValue) ?? []
                    guard modes.count == 7, modes.allSatisfy({ $0 == 2 }),
                          statuses.count == 7, statuses.allSatisfy({ $0 == 2 }) else {
                        referencedGeneration = 0
                        abort("An arm left position mode or reported a motor fault."); return
                    }
                }
            }
        }
        if superviseCamera && (!vision.fresh || viewIsStationary?() != true) { abort(cameraFailureDetail); return }
        // This exact empty-arm test uses the operator's observed clear sweep.
        // A global image flag (including failed inference or a person outside
        // that sweep) cannot replace that scoped clearance source. Ordinary
        // routes retain their camera veto. RGB-D stays diagnostic for this
        // operator-observed lift; motor feedback remains mandatory throughout.
        if moving && activeCommand != "torso-ready" && !vision.handsClear { abort("Person or hand clearance was lost; an arm hold was requested."); return }
        if !leased.isEmpty, now - lastRenewal >= 0.4 {
            if renewalSentAt.values.contains(where: { now - $0 > 1 }) { abort("An arm lease acknowledgement timed out."); return }
            lastRenewal = now
            for arm in leased {
                let id = gateway.renewLease(forArm: arm, leaseMilliseconds: 1500)
                if id == 0 { abort("The gateway refused lease renewal."); return }
                renewalIDs.insert(id)
                renewalSentAt[id] = now
            }
        }
    }

    private func finish(_ result: NSDictionary, hold: Bool) {
        precondition(Thread.isMainThread)
        timer?.invalidate(); timer = nil
        // End trajectory leases with a measured hold, including a successful
        // front pose. Relax has already verified torque off and needs no hold.
        for arm in arms where hold || leased.contains(arm) { _ = gateway.priorityHold(forArm: arm) }
        leased.removeAll(); renewalIDs.removeAll(); renewalSentAt.removeAll(); expected.removeAll(); acknowledgements.removeAll()
        vision.setActive(false); cameraDemand?(false)
        if let owner {
            ROBAmberArmMotionArbiter.shared.release(.left, owner: owner)
            ROBAmberArmMotionArbiter.shared.release(.right, owner: owner)
        }
        owner = nil; activeRendition = nil; isRunning = false; task = nil; moving = false; superviseCamera = false; supervisedRoute = false
        readyPreparationID = nil; readyPreparationPlans = [:]; readyPreparationArm = nil; readyPreparationStep = -1
        readyDispatchStart = nil; readyLastCurrents = [:]; readyLastSequences = [:]
        setStatus(result["detail"] as? String ?? "Arm routine ended")
        let callback = completion; completion = nil; callback?(result)
    }
}
