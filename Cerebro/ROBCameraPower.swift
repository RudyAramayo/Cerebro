// Local microphone commands enter through ROBMainViewController on the main queue.
import AppKit

@objc(ROBCameraPower)
final class ROBCameraPower: NSObject {
    private static let standbyKey = "ROBCameraCaptureStandby"
    @objc static var isStandby: Bool { UserDefaults.standard.bool(forKey: standbyKey) }
    @objc static var statusText: String {
        UserDefaults.standard.string(forKey: "ROBCameraPowerStatus")
            ?? (isStandby ? "Camera standby is on." : "Camera standby is off.")
    }

    typealias Announce = (String, @escaping () -> Void) -> Void
    private static let controller = ROBCameraPowerController(
        persist: { UserDefaults.standard.set($0, forKey: standbyKey) },
        report: { UserDefaults.standard.set($0, forKey: "ROBCameraPowerStatus") },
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
    private let report: (String) -> Void
    private let finishRecordings: (@escaping Finish) -> Void
    private let setCapture: (Bool, @escaping Finish) -> Void
    private let sleep: (@escaping Finish) -> Void
    private var active: UUID?
    private var activeCommand: String?
    private var queuedCommand: String?
    private var sleepIntent: UUID?
    private var afterAnnouncementCancelled: (() -> Void)?
    private var next: (() -> Void)?

    init(persist: @escaping (Bool) -> Void, report: @escaping (String) -> Void,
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
        report(standby ? "Preparing camera standby." : "Restoring camera access.")

        func finish(_ receipt: String, speak: Bool = true) {
            guard active == id else { return }
            afterAnnouncementCancelled = nil
            active = nil
            activeCommand = nil
            sleepIntent = nil
            report(receipt)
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
                    self.report("Mac sleep requested with cameras off.")
                    self.sleep { ok in
                        finish(ok ? "macOS accepted sleep with cameras off." : "The cameras are off, but macOS declined the sleep request.", speak: !ok)
                    }
                }
            }
        }
    }
}
