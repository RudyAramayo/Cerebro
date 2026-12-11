import Foundation
import CoreFoundation

/// Main-queue ownership. A launch allocation is consumed once, before the first
/// network request. Relaunch and connection failures cannot refill it.
@objc(ROBCreditAutonomy)
final class ROBCreditAutonomy: NSObject {
    @objc static let shared = ROBCreditAutonomy()
    static let changed = Notification.Name("ROBCreditAutonomyChanged")
    private static let settingsKey = "ROBAstraAutonomySettingsV1"
    private let defaults: UserDefaults
    private(set) var percent: Int
    private(set) var queued: Bool
    private(set) var task: String
    private(set) var session: UUID?
    private(set) var testingOneFrame = false
    @objc var queuedForLaunch: Bool { queued }
    @objc var active: Bool { session != nil }
    private(set) var status = "Choose a percentage of remaining Codex credits to start."
    private(set) var lastSettledSession: UUID?
    private var lastObservation: String?
    private var lastObservationAt = -Double.infinity
    private var cameraRetryAt: TimeInterval?
    private(set) var recentExchange = ""
    private var account: String?
    private var openingBalance: Double?
    private(set) var estimatedSpend = 0.0
    private var lastCharge = 0.0
    private var floorReached = false
    private(set) var frameLatency: Int?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let settings = defaults.dictionary(forKey: Self.settingsKey)
        percent = settings?["percent"] as? Int ?? 0
        queued = settings?["queued"] as? Bool ?? false
        task = settings?["task"] as? String ?? ""
        super.init()
    }

    private func persist() -> Bool {
        defaults.set(["percent": percent, "queued": queued, "task": task], forKey: Self.settingsKey)
        return defaults.synchronize()
    }

    func configure(percent: Int, task: String, nextLaunch: Bool, oneFrame: Bool = false) {
        guard !active, (1...100).contains(percent), task.utf8.count <= 2048 else {
            report("Enter a whole percentage from 1 to 100 and a task of up to 2 KB."); return
        }
        self.percent = percent
        self.task = task.trimmingCharacters(in: .whitespacesAndNewlines)
        queued = nextLaunch
        guard persist() else { stop("Could not save the credit allocation."); return }
        testingOneFrame = oneFrame && !nextLaunch
        if queued { report("Scheduled once for the next Cerebro launch.") } else { begin() }
    }

    @objc func launch() {
        guard queued else { return }
        queued = false
        guard persist(), (1...100).contains(percent) else {
            stop("Could not consume the saved launch allocation."); return
        }
        begin()
    }

    private func begin() {
        lastSettledSession = nil
        account = nil
        openingBalance = nil
        estimatedSpend = 0
        lastCharge = 0
        floorReached = false
        frameLatency = nil
        recentExchange = ""
        lastObservation = nil
        lastObservationAt = -.infinity
        cameraRetryAt = nil
        session = UUID()
        report("Waiting for a fresh front-camera frame.")
    }

    @objc func stop(_ reason: String) {
        let wasActive = active
        testingOneFrame = false
        queued = false
        session = nil
        _ = persist()
        report(reason)
        if wasActive { NotificationCenter.default.post(name: .init("ROBCreditAutonomyEnded"), object: self) }
    }

    @objc func report(_ text: String) {
        if status == text { return }
        status = text
        NotificationCenter.default.post(name: Self.changed, object: self)
    }

    func waitForFrontCamera(_ id: UUID, reason: String, at now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        guard id == session else { return }
        cameraRetryAt = now + 2
        report("Waiting for the front camera. " + reason)
    }

    func observe(scene: NSDictionary, at now: TimeInterval) -> Bool {
        if let retryAt = cameraRetryAt {
            guard now >= retryAt else { return false }
            cameraRetryAt = nil
            lastObservationAt = -.infinity
        }
        let key = ["observation", "people_seen", "view_region"].map { String(describing: scene[$0] ?? "") }.joined(separator: "/")
        let elapsed = now - lastObservationAt
        guard elapsed >= 20 || (key != lastObservation && elapsed >= 2) else { return false }
        lastObservation = key
        lastObservationAt = now
        return true
    }

    func remember(_ exchange: String) {
        recentExchange = String(exchange.prefix(750))
    }

    /// The backend reports usage in arrears. Compare both the account floor
    /// (includes concurrent consumers) and this session's attributed usage.
    func admit(_ id: UUID, account user: String, limits: [String: Any]) -> String? {
        guard session == id, account == nil || account == user else { return "Credit session or ChatGPT account changed." }
        let buckets = limits["rateLimitsByLimitId"] as? [String: Any]
        guard let bucket = (buckets?["codex"] ?? limits["rateLimits"]) as? [String: Any],
              bucket["spendControlReached"] as? Bool != true,
              let credits = bucket["credits"] as? [String: Any], credits["unlimited"] as? Bool == false,
              credits["hasCredits"] as? Bool == true, let raw = credits["balance"] as? String,
              let balance = Double(raw), balance.isFinite, balance > 0 else {
            return "Codex did not report a positive numeric credit balance. Check the signed-in account."
        }
        account = user
        if openingBalance == nil { openingBalance = balance }
        let opening = openingBalance!
        let allocation = opening * (Double(percent) / 100)
        let remaining = min(allocation - estimatedSpend, balance - (opening - allocation))
        guard !floorReached, remaining > 0, remaining >= lastCharge else {
            return "Credit threshold reached or the remaining allocation is below the previous turn’s cost."
        }
        return nil
    }

    func settle(_ id: UUID, thread: String, result: [String: Any], frameLatency: Int?) -> Bool {
        guard session == id, let usage = result["threadUsage"] as? [String: Any],
              usage["threadId"] as? String == thread,
              let micros = usage["estimatedUsageCreditsMicros"] as? NSNumber,
              CFGetTypeID(micros) != CFBooleanGetTypeID(), micros.doubleValue.isFinite,
              micros.doubleValue > 0, let openingBalance else { return false }
        // Each metered turn has a new ephemeral thread, so its total is this turn's charge.
        lastSettledSession = id
        lastCharge = micros.doubleValue / 1_000_000
        estimatedSpend += lastCharge
        let allocation = openingBalance * (Double(percent) / 100)
        floorReached = estimatedSpend + lastCharge > allocation || estimatedSpend >= allocation
        self.frameLatency = frameLatency
        let usageText = String(format: "Estimated %.3f of %.3f credits used.", estimatedSpend, allocation)
        let timing = frameLatency.map { " Frame to final reply \($0) ms." } ?? ""
        if testingOneFrame {
            let cost = String(format: "Estimated %.6f credits.", lastCharge)
            stop("One-frame test complete. " + cost + timing)
        } else if floorReached { stop("Credit session ended. " + usageText + timing) }
        else { report(usageText + timing) }
        return true
    }
}
