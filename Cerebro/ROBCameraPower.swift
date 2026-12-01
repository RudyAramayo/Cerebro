// Local microphone commands enter through ROBMainViewController on the main queue.
import AppKit

@objc(ROBCameraPower)
final class ROBCameraPower: NSObject {
    private static let standbyKey = "ROBCameraCaptureStandby"
    @objc static var isStandby: Bool { UserDefaults.standard.bool(forKey: standbyKey) }
    private static let receiptStore = ROBCameraPowerReceiptStore(defaults: .standard)
    @objc static var statusText: String { receiptStore.currentStatus(standby: isStandby) }
    @objc static var lastOperation: [String: Any] { receiptStore.lastOperation }
    @objc static func noteMacAwake() { receiptStore.noteMacAwake() }

    typealias Announce = (String, @escaping () -> Void) -> Void
    private static let controller = ROBCameraPowerController(
        persist: { UserDefaults.standard.set($0, forKey: standbyKey) },
        report: { receiptStore.report(id: $0, command: $1, status: $2) },
        finishRecordings: { done in
            ROBRecordingCoordinator.shared.finishForCameraStandby { saved in
                ROBHologramExporter.shared.finishForCameraStandby { movieSaved in done(saved && movieSaved) }
            }
        },
        setCapture: { standby, done in
            guard let delegate = NSApp.delegate as? AppDelegate else { done(false); return }
            delegate.applyLegacyCameraStandby(standby)
            CameraViewController.setCameraStandby(standby, completion: done)
        },
        sleep: { done in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
            process.arguments = ["sleepnow"]
            process.terminationHandler = { task in
                let accepted = task.terminationStatus == 0
                DispatchQueue.main.async { done(accepted) }
            }
            do { try process.run() } catch { done(false) }
        }
    )

    @objc(performCommand:announce:completion:)
    static func performCommand(_ command: String, announce: @escaping Announce,
                               completion: @escaping (String) -> Void) {
        controller.perform(command, announce: announce, completion: completion)
    }

    @objc static func cancelPendingSleep() { controller.cancelPendingSleep() }
}

/// All entries and dependency completions run on the main queue. No sleep intent is persisted.
final class ROBCameraPowerController {
    typealias Finish = (Bool) -> Void
    typealias Announce = (String, @escaping () -> Void) -> Void
    private let persist: (Bool) -> Void
    private let report: (UUID, String, String) -> Void
    private let finishRecordings: (@escaping Finish) -> Void
    private let setCapture: (Bool, @escaping Finish) -> Void
    private let sleep: (@escaping Finish) -> Void
    private var active: UUID?
    private var activeCommand: String?
    private var queuedCommand: String?
    private var sleepIntent: UUID?
    private var afterAnnouncementCancelled: (() -> Void)?
    private var next: (() -> Void)?

    init(persist: @escaping (Bool) -> Void, report: @escaping (UUID, String, String) -> Void,
         finishRecordings: @escaping (@escaping Finish) -> Void,
         setCapture: @escaping (Bool, @escaping Finish) -> Void,
         sleep: @escaping (@escaping Finish) -> Void) {
        self.persist = persist
        self.report = report
        self.finishRecordings = finishRecordings
        self.setCapture = setCapture
        self.sleep = sleep
    }

    func cancelPendingSleep() {
        dispatchPrecondition(condition: .onQueue(.main))
        sleepIntent = nil
        afterAnnouncementCancelled?()
    }

    func perform(_ command: String, announce: @escaping Announce, completion: @escaping (String) -> Void) {
        dispatchPrecondition(condition: .onQueue(.main))
        guard ["cameras_on", "cameras_off", "sleep"].contains(command) else {
            completion("Unknown camera power command.")
            return
        }
        if active != nil {
            // Serialize asynchronous close/open operations. Keep at most one waiting command.
            if (command == activeCommand && next == nil) || command == queuedCommand { completion(""); return }
            // A sleep request must never wait in a queue and then fire after a wake or stop.
            guard command != "sleep", next == nil else { completion("Camera power is busy. Please try again."); return }
            queuedCommand = command
            next = { [weak self] in self?.perform(command, announce: announce, completion: completion) }
            cancelPendingSleep()
            return
        }
        let id = UUID()
        active = id
        activeCommand = command
        sleepIntent = command == "sleep" ? id : nil
        let standby = command != "cameras_on"
        persist(standby)
        report(id, command, standby ? "Preparing camera standby." : "Restoring camera access.")

        func finish(_ receipt: String, speak: Bool = true) {
            guard active == id else { return }
            afterAnnouncementCancelled = nil
            active = nil
            activeCommand = nil
            sleepIntent = nil
            report(id, command, receipt)
            let pending = next
            next = nil
            queuedCommand = nil
            completion(speak ? receipt : "")
            pending?()
        }
        guard standby else {
            setCapture(false) { ok in finish(ok ? "Camera standby is off." : "Camera access could not be restored.") }
            return
        }
        finishRecordings { saved in
            self.setCapture(true) { closed in
                guard saved && closed else {
                    let problem = [saved ? nil : "a recording did not finish saving",
                                   closed ? nil : "a camera did not confirm standby"].compactMap { $0 }.joined(separator: " and ")
                    finish("Camera standby was requested, but " + problem + ". The Mac is staying awake.")
                    return
                }
                guard command == "sleep" else { finish("Cameras are off. I’m still listening."); return }
                guard self.sleepIntent == id else { finish("Sleep canceled. Cameras are off."); return }
                self.afterAnnouncementCancelled = { finish("Sleep canceled. Cameras are off.") }
                // An interrupted speech device must never turn into a delayed sleep after wake.
                DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self] in
                    guard self?.sleepIntent == id, self?.afterAnnouncementCancelled != nil else { return }
                    self?.cancelPendingSleep()
                }
                announce("Cameras are off. Putting the Mac to sleep.") {
                    guard self.sleepIntent == id, self.afterAnnouncementCancelled != nil else { return }
                    self.afterAnnouncementCancelled = nil
                    self.sleepIntent = nil
                    self.report(id, command, "Mac sleep requested with cameras off.")
                    self.sleep { ok in
                        finish(ok ? "macOS accepted sleep with cameras off." : "The cameras are off, but macOS declined the sleep request.", speak: !ok)
                    }
                }
            }
        }
    }
}

/// Keep the last operation as evidence while reporting the current state after launch or wake.
final class ROBCameraPowerReceiptStore {
    private let defaults: UserDefaults
    private let now: () -> Date
    private let receiptKey = "ROBCameraPowerLastOperation"
    private let awakeKey = "ROBCameraPowerLastAwake"

    init(defaults: UserDefaults, now: @escaping () -> Date = Date.init) {
        self.defaults = defaults
        self.now = now
    }

    var lastOperation: [String: Any] { defaults.dictionary(forKey: receiptKey) ?? [:] }

    func noteMacAwake() { defaults.set(now().timeIntervalSince1970, forKey: awakeKey) }

    func report(id: UUID, command: String, status: String) {
        let updated = now().timeIntervalSince1970
        let prior = lastOperation
        let started = prior["id"] as? String == id.uuidString ? prior["started_at"] as? Double : nil
        defaults.set(["id": id.uuidString, "command": command, "status": status,
                      "started_at": started ?? updated, "updated_at": updated] as [String: Any], forKey: receiptKey)
        defaults.set(status, forKey: "ROBCameraPowerStatus")
    }

    func currentStatus(standby: Bool) -> String {
        let state = standby ? "Camera standby is on." : "Camera standby is off."
        let receipt = lastOperation
        guard let status = receipt["status"] as? String ?? defaults.string(forKey: "ROBCameraPowerStatus")
        else { return state }
        let wake = defaults.double(forKey: awakeKey)
        if wake > (receipt["started_at"] as? Double ?? 0) { return "The Mac is awake. " + state }
        return status
    }
}
