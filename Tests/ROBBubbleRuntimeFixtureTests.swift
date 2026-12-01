import AppKit
import AVFoundation

// Headless hardware substitutes: these tests cannot open a serial port.
@objcMembers final class ROBSerialBox: NSObject {
    var bubbleHardwareReady = true
    var isNeckCommandStateKnown = true
    var commandedNeckPanTarget = 6000
    var commandedLowerNeckTiltTarget = 6000
    var commandedUpperNeckTiltTarget = 6000
    var writes: [[Int]] = []
    var failedChannels: Set<Int> = []
    func stopBubbleRelaysForWatchdog() { }
    func applyBubbleTarget(_ target: Int, channel: Int) -> Bool {
        writes.append([channel, target]); return bubbleHardwareReady && !failedChannels.contains(channel)
    }
}
extension Notification.Name {
    static let robControlLiveSessionDidEnd = Notification.Name("fixture-session-ended")
}
enum ROBControlLiveSessionNotification { static let sessionIDKey = "session" }
struct CameraDepthFrame {
    let width: Int; let height: Int; let millimetersLittleEndian: Data
    func distanceMillimeters(x: Int, y: Int) -> UInt16? {
        guard x >= 0, y >= 0, x < width, y < height else { return nil }
        let offset = 2 * (y * width + x)
        let mm = UInt16(millimetersLittleEndian[offset]) | UInt16(millimetersLittleEndian[offset + 1]) << 8
        return mm == 0 ? nil : mm
    }
}
struct CameraIntrinsics {
    let fx: Double; let fy: Double; let cx: Double; let cy: Double
    func isValid(forWidth: Int, height: Int) -> Bool { fx > 0 && fy > 0 }
}
struct CameraFrameSet {
    let rgbSampleBuffer: CMSampleBuffer
    let alignedDepth: CameraDepthFrame?
    let intrinsics: CameraIntrinsics?
}

@main struct BubbleRuntimeTests {
    static func main() throws {
        let domain = "ROB.BubbleFixtures.\(UUID())"
        let defaults = UserDefaults(suiteName: domain)!
        defer { defaults.removePersistentDomain(forName: domain) }
        let runtime = ROBBubbleRuntime(context: CIContext(options: [.useSoftwareRenderer: true, .cacheIntermediates: false]), defaults: defaults)
        let box = ROBSerialBox(); runtime.serialBox = box
        let a = UUID(), b = UUID(), sessionA = UUID(), sessionB = UUID()
        func request(_ operation: ROBBubbleOperation, sequence: UInt64, controller: UUID = a, session: UUID = sessionA,
                     frame: UUID? = nil, u: Double? = nil, v: Double? = nil) {
            runtime.receive(.init(controllerID: controller, sessionID: session, sequence: sequence,
                command: .init(operation, frameID: frame, u: u, v: v)))
        }
        request(.spinOn, sequence: 1)
        precondition(!runtime.snapshot().spin)
        request(.authorize, sequence: 2)
        precondition(runtime.snapshot().armed)
        request(.spinOn, sequence: 1, controller: b, session: sessionB)
        precondition(!runtime.snapshot().spin, "A second controller cannot use another session's authorization")
        request(.spinOn, sequence: 3)
        precondition(runtime.snapshot().spin)
        request(.spinOff, sequence: 3)
        precondition(runtime.snapshot().spin, "Duplicate sequences cannot change motor outputs")
        request(.stop, sequence: 2, controller: b, session: sessionB)
        precondition(!runtime.snapshot().armed && !runtime.snapshot().spin)
        request(.authorize, sequence: 4)
        precondition(runtime.snapshot().armed)

        var pixel: CVPixelBuffer?
        precondition(CVPixelBufferCreate(nil, 20, 20, kCVPixelFormatType_32BGRA, nil, &pixel) == kCVReturnSuccess)
        var format: CMVideoFormatDescription?
        precondition(CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: pixel!, formatDescriptionOut: &format) == noErr)
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: .zero, decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        precondition(CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: pixel!, formatDescription: format!,
            sampleTiming: &timing, sampleBufferOut: &sample) == noErr)
        let depth = CameraDepthFrame(width: 20, height: 20, millimetersLittleEndian: Data((0..<400).flatMap { _ in [UInt8(0xd0), 0x07] }))
        runtime.setLocalPreview(true)
        runtime.offer(.init(rgbSampleBuffer: sample!, alignedDepth: depth,
                            intrinsics: .init(fx: 10, fy: 10, cx: 9.5, cy: 9.5)))
        let deadline = Date().addingTimeInterval(1.5)
        while runtime.snapshot(includeFrame: true).frameID == nil && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        guard let frameID = runtime.snapshot(includeFrame: true).frameID else { fatalError("No preview frame") }
        request(.aim, sequence: 5, frame: UUID(), u: 0.5, v: 0.5)
        precondition(runtime.pan == 4000, "Unrecognized frame IDs must fail closed")
        request(.aim, sequence: 6, frame: frameID, u: 0.5, v: 0.5)
        precondition(runtime.pan == 6000 && runtime.tilt == 6000)
        precondition(runtime.snapshot().targetDescription.contains("UNCALIBRATED"))
        precondition(box.writes.isEmpty, "Dry-run aiming and motor commands must never write hardware")
        NotificationCenter.default.post(name: .robControlLiveSessionDidEnd, object: nil,
            userInfo: [ROBControlLiveSessionNotification.sessionIDKey: sessionA])
        precondition(!runtime.snapshot().armed)
        request(.authorize, sequence: 7)
        request(.releaseMount, sequence: 8)
        precondition(!runtime.snapshot().armed && !runtime.snapshot().spin && !runtime.snapshot().blower)
        precondition(box.writes == [[6, 0], [7, 0]], "Explicit OFF must still release servo pulses in dry run")

        var now = ProcessInfo.processInfo.systemUptime
        final class Scheduler {
            var pending: [(Double, () -> Void)] = []
            func next() { let work = pending.removeFirst(); precondition(work.0 >= 0.75); work.1() }
            func drain() { var count = 0; while !pending.isEmpty { next(); count += 1; precondition(count < 100) } }
        }
        func mountFixture() -> (ROBBubbleRuntime, ROBSerialBox, Scheduler) {
            let clock = Scheduler()
            let runtime = ROBBubbleRuntime(context: CIContext(options: [.useSoftwareRenderer: true]), defaults: defaults,
                uptime: { now }, scheduleMountStep: { clock.pending.append(($0, $1)) })
            let box = ROBSerialBox(); runtime.serialBox = box
            return (runtime, box, clock)
        }
        defaults.set(true, forKey: "ROBPassiveHardwareStartup")
        let (passive, passiveHardware, clock) = mountFixture()
        precondition(!passive.accessoryOutputsParkedForCamera, "Unknown relay state blocks camera automation")
        precondition(passive.automaticMountStartupEnabled)
        passive.maestroReconnected()
        precondition(passiveHardware.writes == [[9, 4000], [8, 4000], [7, 6000]])
        for target in [7000, 5000, 7000, 5000, 4000] {
            precondition(!passive.accessoryOutputsParkedForCamera, "Running accessory startup blocks camera automation")
            precondition(passive.mountStartupStatus()["startup_in_progress"] as? Bool == true)
            clock.next()
            precondition(passiveHardware.writes.last == [7, target])
            precondition(!passiveHardware.writes.contains { $0[0] == 6 }, "Tilt must remain untouched until final pan settles")
        }
        clock.next()
        precondition(passiveHardware.writes.last == [6, 8000])
        precondition(passive.mountStartupStatus()["startup_state"] as? String == "tilt")
        clock.next()
        precondition(passive.mountStartupStatus()["startup_state"] as? String == "complete")
        precondition(!passive.snapshot().armed && !passive.liveOutputs && !passive.liveMountOutputs)
        precondition(passive.accessoryOutputsParkedForCamera, "Idle state with established OFF permits an independent camera pan")
        precondition(clock.pending.isEmpty)
        let savedCalibration = defaults.data(forKey: "ROBBubbleCalibration.v1")
        var custom = ROBBubbleCalibration(); custom.stowTilt = 7810; custom.stowPan = 4210
        let customData = try JSONEncoder().encode(custom)
        defaults.set(customData, forKey: "ROBBubbleCalibration.v1")
        let (saved, savedBox, savedClock) = mountFixture()
        saved.maestroReconnected()
        var animation = ROBLaserStartupAnimation(); animation.oscillate = false
        precondition(saved.saveStartupAnimation(animation))
        savedClock.drain()
        precondition(savedBox.writes == [[9, 4000], [8, 4000], [7, 6000], [7, 7000], [7, 5000], [7, 7000], [7, 5000], [7, 4210], [6, 7810]], "In-flight configuration must stay frozen")
        precondition(defaults.data(forKey: "ROBBubbleCalibration.v1") == customData)
        let (direct, directBox, directClock) = mountFixture()
        direct.maestroReconnected(); directClock.drain()
        precondition(directBox.writes == [[9, 4000], [8, 4000], [7, 4210], [6, 7810]])
        animation.oscillate = true; animation.cycles = 3; animation.frontRightPan = 6800
        precondition(saved.saveStartupAnimation(animation))
        let (configured, configuredBox, configuredClock) = mountFixture()
        configured.maestroReconnected(); configuredClock.drain()
        precondition(configuredBox.writes.filter { $0 == [7, 6800] }.count == 3)
        animation.panSettleSeconds = .nan
        precondition(!saved.saveStartupAnimation(animation))
        defaults.set(Data("bad".utf8), forKey: ROBLaserStartupAnimation.defaultsKey)
        let (invalid, invalidBox, invalidClock) = mountFixture()
        invalid.maestroReconnected(); invalidClock.drain()
        precondition(invalidBox.writes == [[9, 4000], [8, 4000]])
        precondition(invalid.mountStartupStatus()["startup_state"] as? String == "failed")
        defaults.removeObject(forKey: ROBLaserStartupAnimation.defaultsKey)
        for phase in 0...6 {
            let (stopped, stoppedBox, stoppedClock) = mountFixture()
            stopped.maestroReconnected()
            for _ in 0..<phase { stoppedClock.next() }
            stopped.stop(reason: "fixture stop")
            let before = stoppedBox.writes; stoppedClock.drain()
            precondition(stoppedBox.writes == before)
            precondition(stopped.mountStartupStatus()["startup_state"] as? String == "cancelled")
        }
        for action in 0...2 {
            let (cancelled, cancelledBox, cancelledClock) = mountFixture()
            cancelled.maestroReconnected()
            if action == 0 { cancelled.releaseMount() }
            if action == 1 { cancelled.manualPan(6100, tilt: 5900) }
            if action == 2 { NotificationCenter.default.post(name: NSApplication.willTerminateNotification, object: nil) }
            let before = cancelledBox.writes; cancelledClock.drain()
            precondition(cancelledBox.writes == before)
        }
        for channel in [6, 7, 8, 9] {
            let (failed, failedBox, failedClock) = mountFixture()
            failedBox.failedChannels = [channel]; failed.maestroReconnected(); failedClock.drain()
            precondition(failed.mountStartupStatus()["startup_state"] as? String == "failed")
            if channel != 6 { precondition(!failedBox.writes.contains { $0[0] == 6 }) }
            precondition(failed.mountStartupStatus()[channel == 6 ? "commanded_tilt" : "commanded_pan"] is NSNull)
        }
        let (delayed, delayedBox, delayedClock) = mountFixture()
        delayed.maestroReconnected()
        now += 120 // An overdue main-queue callback is not completion.
        delayed.localCommand(.init(.spinOn))
        delayed.receive(.init(controllerID: UUID(), sessionID: UUID(), sequence: 1,
                             command: .init(.authorizeMount)))
        precondition(!delayed.snapshot().armed && delayed.snapshot().mountAuthorized != true)
        precondition(!delayedBox.writes.contains([8, 8000]))
        delayed.stop(reason: "test completed"); delayedClock.drain()
        let (lateFailure, lateBox, lateClock) = mountFixture()
        lateFailure.maestroReconnected()
        for _ in 0..<4 { lateClock.next() }
        lateBox.failedChannels = [7] // Fail the final park, after the sweeps succeeded.
        lateClock.drain()
        precondition(!lateBox.writes.contains { $0[0] == 6 })
        precondition(lateFailure.mountStartupStatus()["startup_state"] as? String == "failed")
        let (sleeping, sleepingBox, sleepingClock) = mountFixture()
        sleeping.maestroReconnected()
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.willSleepNotification, object: nil)
        let beforeSleep = sleepingBox.writes; sleepingClock.drain()
        precondition(sleepingBox.writes == beforeSleep)
        let (disconnected, disconnectedBox, disconnectedClock) = mountFixture()
        disconnected.maestroReconnected(); disconnectedBox.bubbleHardwareReady = false; disconnectedClock.drain()
        precondition(!disconnectedBox.writes.contains { $0[0] == 6 })
        precondition(disconnected.mountStartupStatus()["startup_state"] as? String == "failed")
        let (reconnected, reconnectedBox, reconnectedClock) = mountFixture()
        reconnected.maestroReconnected(); reconnected.maestroReconnected(); reconnectedClock.drain()
        precondition(reconnectedBox.writes.filter { $0[0] == 6 } == [[6, 7810]])
        let beforeSetting = savedBox.writes
        saved.automaticMountStartupEnabled = false
        precondition(savedBox.writes == beforeSetting)
        for setting: Any in [false, "invalid"] {
            defaults.set(setting, forKey: "ROBLaserMountAutomaticStartupEnabled")
            let (disabled, disabledBox, disabledClock) = mountFixture()
            disabled.maestroReconnected(); disabledClock.drain()
            precondition(disabledBox.writes == [[9, 4000], [8, 4000]])
        }
        defaults.removeObject(forKey: "ROBLaserMountAutomaticStartupEnabled")
        defaults.set(savedCalibration, forKey: "ROBBubbleCalibration.v1")
        defaults.set(false, forKey: "ROBPassiveHardwareStartup")
        let (live, hardware, liveClock) = mountFixture()
        live.maestroReconnected(); liveClock.drain()
        live.localCommand(.init(.stow)); precondition(hardware.writes.last == [7, 4000])
        liveClock.drain(); precondition(hardware.writes.last == [6, 8000])
        now += 2
        var sequence: UInt64 = 0
        func liveRequest(_ operation: ROBBubbleOperation, pan: Int? = nil, tilt: Int? = nil) {
            sequence += 1
            live.receive(.init(controllerID: a, sessionID: sessionA, sequence: sequence,
                command: .init(operation, pan: pan, tilt: tilt)))
        }
        hardware.writes.removeAll()
        liveRequest(.authorizeMount)
        precondition(live.snapshot().mountAuthorized == true && !live.snapshot().armed)
        precondition(live.snapshot().depthReady == false && live.snapshot().cooldownSeconds > 0)
        precondition(hardware.writes.isEmpty, "Enabling mount permission alone must not move anything")
        liveRequest(.manual, pan: 6100, tilt: 5900)
        precondition(hardware.writes == [[7, 6100], [6, 5900]], "Manual motion needs neither depth nor motor cooldown completion")
        liveRequest(.spinOn)
        precondition(!live.snapshot().spin, "Mount authorization does not authorize motors")
        live.receive(.init(controllerID: b, sessionID: sessionB, sequence: 1,
            command: .init(.manual, pan: 7000, tilt: 7000)))
        precondition(live.pan == 6100, "Other sessions cannot borrow mount authorization")
        now += 2.1
        liveRequest(.heartbeat)
        liveRequest(.manual, pan: 7000, tilt: 7000)
        precondition(live.pan == 6100 && live.snapshot().mountAuthorized == false, "Late heartbeat cannot revive a mount lease")

        live.manualPan(6200, tilt: 5800)
        precondition(live.pan == 6200 && hardware.writes.suffix(2) == [[7, 6200], [6, 5800]])
        liveRequest(.manual, pan: 7100, tilt: 7100)
        precondition(live.pan == 6200, "Local movement does not grant remote permission")
        live.localCommand(.init(.spinOn))
        precondition(!live.snapshot().spin, "Local controls still respect the reconnect cooldown")
        now += 61
        live.localCommand(.init(.spinOn))
        precondition(live.snapshot().spin && hardware.writes.contains([8, 8000]), "Cerebro can start the verified fan without a controller")
        precondition(live.snapshot().remainingSeconds == ROBBubbleSafety.workBudget)
        live.localCommand(.init(.blowerOn))
        precondition(!live.snapshot().blower)
        now += 0.51
        live.localCommand(.init(.blowerOn))
        precondition(live.snapshot().blower && hardware.writes.contains([9, 8000]))
        precondition(live.snapshot().remainingSeconds == ROBBubbleSafety.workBudget, "Published countdown stays full until the blower starts")
        for _ in 0..<6 {
            now += 0.5
            RunLoop.main.run(until: Date().addingTimeInterval(0.06))
        }
        precondition(live.snapshot().spin && live.snapshot().blower, "Local operation does not need remote heartbeats")
        let usedBeforeStop = live.safety.used
        live.localCommand(.init(.stop))
        precondition(!live.snapshot().spin && !live.snapshot().blower)
        precondition(hardware.writes.suffix(2) == [[9, 4000], [8, 4000]])

        liveRequest(.authorizeMount)
        liveRequest(.authorizeMotors)
        precondition(live.snapshot().armed && live.snapshot().mountAuthorized == true)
        precondition(!live.snapshot().spin && !live.snapshot().blower, "Remote authorization alone never starts motors")
        precondition(live.safety.used >= usedBeforeStop, "Changing authorization must preserve the duty budget")
        liveRequest(.spinOn)
        precondition(live.snapshot().spin)
        now += 2.1
        liveRequest(.heartbeat)
        precondition(!live.snapshot().spin && !live.snapshot().armed && live.snapshot().mountAuthorized == false)
        liveRequest(.releaseMount)
        precondition(hardware.writes.suffix(2) == [[6, 0], [7, 0]] && !live.liveMountOutputs)

        var captureTime = ProcessInfo.processInfo.systemUptime
        let capture = ROBBubbleRuntime(context: CIContext(options: [.useSoftwareRenderer: true]), defaults: defaults,
                                       uptime: { captureTime })
        let captureBox = ROBSerialBox(); capture.serialBox = captureBox
        capture.setLaserCaptureActive(true)
        precondition(captureBox.writes.isEmpty, "Opening calibration must not write any actuator")
        capture.manualPan(5836, tilt: 5191)
        let commandedWrites = captureBox.writes
        func captureImage() {
            captureTime += 0.5
            let previous = capture.snapshot(includeFrame: true).frameID
            capture.offer(.init(rgbSampleBuffer: sample!, alignedDepth: depth,
                                intrinsics: .init(fx: 10, fy: 10, cx: 9.5, cy: 9.5)))
            let deadline = Date().addingTimeInterval(1.5)
            while capture.snapshot(includeFrame: true).frameID == previous && Date() < deadline {
                RunLoop.main.run(until: Date().addingTimeInterval(0.01))
            }
            precondition(capture.snapshot(includeFrame: true).frameID != previous, "A new RGB frame must arrive")
        }
        captureImage()
        let captured = capture.laserCalibrationFrame()!
        precondition(captured.pan == 5836 && captured.tilt == 5191 && captured.neck == [6000, 6000, 6000])
        precondition(captured.panChannel == 7 && captured.tiltChannel == 6)
        precondition(captured.width == 20 && captured.height == 20 && NSImage(data: captured.png) != nil)
        precondition(captureBox.writes == commandedWrites, "Reading images and pose must not command actuators")
        captureBox.commandedNeckPanTarget = 6100
        precondition(capture.laserCalibrationFrame() == nil, "Changed head commands invalidate the current image")
        captureBox.commandedNeckPanTarget = 6000
        capture.manualPan(5840, tilt: 5191)
        precondition(capture.laserCalibrationFrame() == nil, "Changed nozzle commands require a new image")
        captureImage()
        precondition(capture.laserCalibrationFrame() != nil)
        captureTime += 2.1
        precondition(capture.laserCalibrationFrame() == nil, "Stale calibration images are rejected")
        captureBox.isNeckCommandStateKnown = false
        captureImage()
        precondition(capture.laserCalibrationFrame() == nil, "Unknown neck commands cannot become a calibration sample")
        captureBox.isNeckCommandStateKnown = true
        captureImage()
        capture.releaseMount()
        precondition(capture.laserCalibrationFrame() == nil, "Released mount pulses cannot be recorded as a known pose")
        capture.setLaserCaptureActive(false)

        let watchdog = ROBBubbleRelayWatchdog()
        let cutoff = DispatchSemaphore(value: 0)
        watchdog.update(deadline: ProcessInfo.processInfo.systemUptime + 0.05) { cutoff.signal() }
        // Deliberately do not run the main run loop: cutoff must be independent.
        precondition(cutoff.wait(timeout: .now() + 1) == .success)
        precondition(watchdog.didTrip && !watchdog.performIfUntripped { true })
        print("Bubble runtime fixtures passed: local controls, separate remote permissions, camera-free movement, leases, relay delay, cooldown, RGB-D targeting, release, watchdog")
    }
}
