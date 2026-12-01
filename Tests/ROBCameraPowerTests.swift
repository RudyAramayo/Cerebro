import Foundation

@main enum ROBCameraPowerTests {
    final class Rig {
        var events: [String] = []
        var receipts: [String] = []
        var record: ((Bool) -> Void)?
        var camera: ((Bool) -> Void)?
        var proceed: (() -> Void)?
        var system: ((Bool) -> Void)?
        lazy var controller = ROBCameraPowerController(
            persist: { self.events.append("standby=\($0)") },
            report: { _, _, status in self.receipts.append(status) },
            finishRecordings: { self.events.append("recording"); self.record = $0 },
            setCapture: { self.events.append("camera=\($0)"); self.camera = $1 },
            sleep: { self.events.append("sleep"); self.system = $0 }
        )
        func command(_ name: String) {
            controller.perform(name, announce: { _, done in self.events.append("announce"); self.proceed = done },
                               completion: { _ in })
        }
    }

    static func main() {
        let normal = Rig()
        normal.command("sleep")
        precondition(normal.events == ["standby=true", "recording"])
        normal.record!(true)
        precondition(normal.events.last == "camera=true" && normal.proceed == nil)
        normal.camera!(true)
        precondition(normal.events.last == "announce" && normal.system == nil)
        normal.command("sleep")
        normal.proceed!()
        normal.proceed!()
        precondition(normal.events.filter { $0 == "sleep" }.count == 1)
        normal.system!(false)
        precondition(normal.receipts.last!.contains("declined"))

        for (saved, closed) in [(false, true), (true, false), (false, false)] {
            let rig = Rig()
            rig.command("sleep")
            rig.record!(saved)
            rig.camera!(closed)
            precondition(rig.proceed == nil && rig.system == nil)
            precondition(rig.receipts.last!.contains("staying awake"))
        }
        let canceled = Rig()
        canceled.command("sleep")
        canceled.record!(true)
        canceled.camera!(true)
        canceled.command("cameras_on")
        canceled.proceed!()
        canceled.camera!(true)
        precondition(canceled.system == nil && canceled.events.suffix(2) == ["standby=false","camera=false"])
        precondition(canceled.receipts.last == "Camera standby is off.")

        let stopped = Rig()
        stopped.command("sleep")
        stopped.controller.cancelPendingSleep()
        stopped.record!(true)
        stopped.camera!(true)
        precondition(stopped.system == nil && stopped.proceed == nil)

        let off = Rig()
        off.command("cameras_off")
        off.command("sleep") // A spoken sleep cannot be queued to replay later.
        off.record!(true)
        off.camera!(true)
        precondition(off.system == nil && off.proceed == nil)
        precondition(off.receipts.last!.contains("still listening"))
        let suite = "CerebroPowerFixture." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        var clock = Date(timeIntervalSince1970: 100)
        let receipts = ROBCameraPowerReceiptStore(defaults: defaults, now: { clock })
        let accepted = "macOS accepted sleep with cameras off."
        defaults.set(accepted, forKey: "ROBCameraPowerStatus") // migrate a legacy receipt
        receipts.noteMacAwake()
        precondition(receipts.currentStatus(standby: true) == "The Mac is awake. Camera standby is on.")
        let id = UUID()
        clock.addTimeInterval(1)
        receipts.report(id: id, command: "sleep", status: "Preparing camera standby.")
        clock.addTimeInterval(2)
        receipts.noteMacAwake()
        clock.addTimeInterval(1)
        receipts.report(id: id, command: "sleep", status: accepted) // a delayed pmset exit after wake
        precondition(receipts.currentStatus(standby: true).contains("Mac is awake"))
        precondition(receipts.lastOperation["status"] as? String == accepted)
        precondition(receipts.lastOperation["started_at"] as? Double == 101)
        precondition(receipts.lastOperation["updated_at"] as? Double == 104)
        let retry = UUID()
        receipts.report(id: retry, command: "sleep", status: accepted)
        precondition(receipts.currentStatus(standby: true) == accepted)
        precondition(receipts.lastOperation["id"] as? String == retry.uuidString)

        print("Power tests passed: ordered shutdown, independent failures, standby/restore, duplicates, stop and stale speech.")
    }
}
