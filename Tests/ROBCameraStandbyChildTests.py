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
client = braced_declaration(manager, "func stop(completion: ((Bool) -> Void)? = nil)")
standby = braced_declaration(manager, "func stopForStandby(completion:")
assert "childStopped = self.stopPythonProcess()" in client and "completion?(childStopped)" in client
assert "self.stopFallbackCaptureAndDrainCallbacks()" in standby and "completion(fallbackStopped && childStopped)" in standby

fixture = '''
import Foundation

final class HelperFixture {
    static let pythonGracefulShutdownSeconds = 0.5
    static let pythonForcedShutdownSeconds = 0.5
    var pythonProcess: Process?
    var relaunchCancelled = false
    func cancelPythonRelaunch() { relaunchCancelled = true }
    func stop() -> Bool { stopPythonProcess() }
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
    static func main() throws {
        let owner = HelperFixture()
        let foreign = try sleeper()
        defer { foreign.terminate(); foreign.waitUntilExit() }
        let owned = try sleeper()
        owner.pythonProcess = owned
        precondition(owner.stop() && !owned.isRunning && owner.pythonProcess == nil)
        precondition(owner.relaunchCancelled && foreign.isRunning)
        precondition(owner.stop() && foreign.isRunning)
        print("Verified shutdown retires only the owned child, cancels relaunch and accepts already-idle helpers.")
    }
}
'''.replace("METHODS", stop + "\n" + wait)

with tempfile.TemporaryDirectory(prefix="cerebro-camera-child-") as folder:
    directory = Path(folder)
    source, binary = directory / "Child.swift", directory / "fixture"
    source.write_text(fixture)
    command = ["xcrun", "swiftc", "-swift-version", "5", "-parse-as-library"]
    if cache := os.environ.get("CLANG_MODULE_CACHE_PATH"):
        command.extend(["-module-cache-path", cache])
    subprocess.run(command + [str(source), "-o", str(binary)], check=True)
    subprocess.run([str(binary)], check=True, timeout=5)
