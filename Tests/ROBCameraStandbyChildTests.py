"""Exercise the actual DepthAI child shutdown with two independent harmless stand-ins."""
import os
from pathlib import Path
import subprocess
import tempfile

from ROBMainCameraHeadlessStaticTests import braced_declaration

root = Path(__file__).resolve().parents[1]
manager = (root / "Cerebro/CameraManager.swift").read_text()
stop = braced_declaration(manager, "@discardableResult private func stopPythonProcess()")
wait = braced_declaration(manager, "private func waitForPythonProcessExit(")
frame = braced_declaration(manager, "private func recordFrontHelperFrame()")
check = braced_declaration(manager, "private func checkFrontFrameStream(")
client = braced_declaration(manager, "func stop(completion: ((Bool) -> Void)? = nil)")
standby = braced_declaration(manager, "func stopForStandby(completion:")
assert "childStopped = self.stopPythonProcess()" in client and "completion?(childStopped)" in client
assert "self.stopFallbackCaptureAndDrainCallbacks()" in standby and "completion(fallbackStopped && childStopped)" in standby
assert "recordFrontHelperFrame()" in braced_declaration(manager, "private func drainBufferedPackets()")

fixture = '''
import Foundation

enum CameraRole { case face, belly }
enum CameraSourceState { case reconnecting }
enum ROBCameraPower { static var isStandby = false }

final class HelperFixture {
    static let pythonGracefulShutdownSeconds = 0.5
    static let pythonForcedShutdownSeconds = 0.5
    var pythonProcess: Process?
    var relaunchCancelled = false
    static let frontFrameStallSeconds = 12.0
    let queue = DispatchQueue(label: "fixture.camera")
    var role: CameraRole = .face
    var shouldLaunchPython = true
    var shouldRun = true
    var activeRunGeneration: UInt64 = 1
    var lastFrontFrameUptime: TimeInterval?
    var reconnectWorkItem: DispatchWorkItem?
    var onStateChange: ((CameraSourceState, String?, UInt64) -> Void)?
    var closedConnections = 0
    var relaunches = 0
    func cancelPythonRelaunch() { relaunchCancelled = true }
    func cancelConnection() { closedConnections += 1 }
    func schedulePythonRelaunch() { relaunches += 1 }
    func stop() -> Bool { stopPythonProcess() }
    func receiveFrame() { recordFrontHelperFrame() }
    func check(_ process: Process, generation: UInt64 = 1) {
        checkFrontFrameStream(process, generation: generation)
    }
    METHODS
}

@main enum ChildTests {
    static func sleeper() throws -> Process {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/sleep")
        child.arguments = ["30"]
        try child.run()
        return child
    }
    static func wedgedChild() throws -> Process {
        let child = Process()
        let ready = Pipe()
        child.standardOutput = ready
        child.executableURL = URL(fileURLWithPath: "/bin/sh")
        // SIG_IGN survives exec. The readiness byte guarantees TERM is already ignored.
        child.arguments = ["-c", "trap '' TERM; printf x; exec /bin/sleep 30"]
        try child.run()
        precondition(ready.fileHandleForReading.readData(ofLength: 1) == Data([120]))
        return child
    }
    static func main() throws {
        let owner = HelperFixture()
        let foreign = try sleeper()
        defer { foreign.terminate(); foreign.waitUntilExit() }
        let owned = try sleeper()
        owner.pythonProcess = owned
        precondition(owner.stop() && !owned.isRunning && owner.pythonProcess == nil)
        precondition(owner.relaunchCancelled && foreign.isRunning)
        precondition(owner.stop() && foreign.isRunning)
        let wedged = try wedgedChild()
        owner.pythonProcess = wedged
        owner.check(wedged)
        precondition(owner.relaunches == 0 && wedged.isRunning)  // Missing at startup gets native discovery/backoff.
        owner.role = .belly
        owner.receiveFrame()
        precondition(owner.lastFrontFrameUptime == nil)
        owner.role = .face
        owner.shouldLaunchPython = false
        owner.receiveFrame()
        precondition(owner.lastFrontFrameUptime == nil)
        owner.shouldLaunchPython = true
        owner.receiveFrame()
        precondition(owner.lastFrontFrameUptime != nil && owner.relaunches == 0)
        owner.lastFrontFrameUptime = ProcessInfo.processInfo.systemUptime - 20
        owner.receiveFrame()
        owner.check(wedged)
        precondition(owner.relaunches == 0 && wedged.isRunning) // New packets refresh the deadline.
        owner.lastFrontFrameUptime = ProcessInfo.processInfo.systemUptime - 20
        owner.check(foreign)
        owner.check(wedged, generation: 0)
        owner.shouldRun = false
        owner.check(wedged)
        owner.shouldRun = true
        ROBCameraPower.isStandby = true
        owner.check(wedged)
        precondition(owner.relaunches == 0 && wedged.isRunning && foreign.isRunning)
        ROBCameraPower.isStandby = false
        owner.check(wedged)
        owner.check(wedged)
        precondition(owner.closedConnections == 1 && owner.relaunches == 1 &&
                     owner.pythonProcess == nil && !wedged.isRunning && foreign.isRunning)
        precondition(wedged.terminationReason == .uncaughtSignal && wedged.terminationStatus == SIGKILL)
        print("Verified owned-child shutdown and one bounded restart of a stalled front stream; cold, external, other-role, standby and obsolete runs are preserved.")
    }
}
'''.replace("METHODS", "\n".join([stop, wait, frame, check]))

with tempfile.TemporaryDirectory(prefix="cerebro-camera-child-") as folder:
    directory = Path(folder)
    source, binary = directory / "Child.swift", directory / "fixture"
    source.write_text(fixture)
    command = ["xcrun", "swiftc", "-swift-version", "5", "-parse-as-library"]
    if cache := os.environ.get("CLANG_MODULE_CACHE_PATH"):
        command.extend(["-module-cache-path", cache])
    subprocess.run(command + [str(source), "-o", str(binary)], check=True)
    subprocess.run([str(binary)], check=True, timeout=5)
