import Darwin
import Foundation

/// Local, one-way integration with ROB Viper. Only the fixed-format heartbeat
/// is consumed. A missing observer cannot establish a network outage.
enum ROBViperNetworkStatus: Sendable {
    struct Heartbeat: Decodable, Sendable {
        struct Sample: Decodable, Sendable {
            let at: Date
            let state: String?
            let interface: String?
            let latencyMS: Int?
            let gateway: Bool?
            let dns: Bool?
        }
        let version: Int
        let updatedAt: Date
        let enabled: Bool
        let state: String
        let speech: Bool
        let speechError: Bool?
        let historyError: Bool?
        let sample: Sample?
    }

    case loading, missing, invalid
    case report(Heartbeat)

    static var statusURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/ROB Viper/Threats/network-watch/status.json")
    }

    static func read(from url: URL = statusURL) -> Self {
        // Open the atomic publication once. Never block on a pipe or follow
        // a substituted status symlink. Bound reads even if the file grows.
        let fd = open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { return errno == ENOENT ? .missing : .invalid }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        let limit = 16 * 1024
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_uid == getuid(), info.st_nlink == 1,
              info.st_size > 0, info.st_size <= limit,
              let bytes = try? file.read(upToCount: limit + 1), bytes.count == info.st_size else {
            return .invalid
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let heartbeat = try? decoder.decode(Heartbeat.self, from: bytes),
              heartbeat.version == 1 else { return .invalid }
        return .report(heartbeat)
    }

    func card(now: Date) -> ROBSystemServiceCardSnapshot {
        func row(_ condition: ROBSystemServiceState, _ label: String, _ detail: String,
                 age: TimeInterval? = nil, metrics: [ROBSystemStatusMetric] = []) -> ROBSystemServiceCardSnapshot {
            ROBSystemServiceCardSnapshot(
                id: "rob-viper-network", displayName: "ROB Viper", category: .connectivity,
                state: condition, detail: detail, age: age,
                metrics: [.init(label: "Network", value: label)] + metrics
            )
        }

        switch self {
        case .loading:
            return row(.working, "Reading", "Reading the local Network watch report…")
        case .missing:
            return row(.unknown, "No report", "Check ROB Viper → Preferences… → Network watch for a first report.")
        case .invalid:
            return row(.unknown, "Unreadable", "Cerebro could not read a compatible report. Check ROB Viper for a fresh update.")
        case .report(let heartbeat):
            let age = now.timeIntervalSince(heartbeat.updatedAt)
            let sampleAge = heartbeat.sample.map { now.timeIntervalSince($0.at) }
            guard age >= -5, (sampleAge ?? 0) >= -5 else {
                return row(.unknown, "Clock mismatch", "Check the Mac’s time. The report is dated in the future.")
            }
            let measurementAge = heartbeat.enabled ? max(age, sampleAge ?? 0) : max(age, 0)
            guard measurementAge <= 45 else {
                return row(.unknown, "Stale", "No fresh report within 45 seconds. Check Network watch in ROB Viper.",
                           age: measurementAge)
            }
            guard heartbeat.enabled, heartbeat.state != "disabled" else {
                return row(.disabled, "Watch off", "Turn on “Monitor this Mac’s network” in ROB Viper → Preferences… → Network watch.",
                           age: max(0, age))
            }
            let speechFailed = heartbeat.speech && heartbeat.speechError == true
            let historyFailed = heartbeat.historyError == true
            let voice = speechFailed ? "Last alert failed" : (heartbeat.speech ? "On" : "Off")
            var metrics: [ROBSystemStatusMetric] = [.init(label: "Speech", value: voice)]
            if historyFailed { metrics.append(.init(label: "History", value: "Write failed")) }
            let state: ROBSystemServiceState
            let label: String
            let detail: String
            switch heartbeat.state {
            case "starting":
                return row(.working, "Starting", "Waiting for ROB Viper to confirm the first result.", age: max(0, age), metrics: metrics)
            case "online":
                (state, label, detail) = (.healthy, "Online", "ROB Viper reports internet access from this Mac.")
            case "degraded":
                (state, label, detail) = (.degraded, "Degraded", "ROB Viper reports reduced connectivity. Check its latest measurements.")
            case "dns":
                (state, label, detail) = (.degraded, "DNS failure", "ROB Viper reports failed name lookups on this Mac.")
            case "local":
                (state, label, detail) = (.unavailable, "Local path down", "ROB Viper cannot reach the local network from this Mac.")
            case "internet":
                (state, label, detail) = (.unavailable, "Internet down", "ROB Viper can reach the gateway but its internet checks failed.")
            case "unreachable":
                (state, label, detail) = (.unavailable, "Unreachable", "ROB Viper cannot reach its targets. The cause is undetermined.")
            default:
                return row(.unknown, "Unknown", "ROB Viper has no confirmed network status for this Mac.", age: max(0, age), metrics: metrics)
            }
            // During debounce, the most recent check may legitimately disagree
            // with the last confirmed condition. Hide contradictory readings.
            if let observed = heartbeat.sample?.state, observed != heartbeat.state {
                return row(.working, "Checking", "The latest check differs from the last confirmed status. Waiting for confirmation.",
                           age: measurementAge, metrics: [.init(label: "Last confirmed", value: label)] + metrics)
            }
            if let sample = heartbeat.sample {
                if let name = sample.interface,
                   name.wholeMatch(of: #/(?:en|utun|bridge|vlan|bond|ppp)[0-9]{1,3}/#) != nil {
                    metrics.append(.init(label: "Interface", value: name))
                }
                if let latency = sample.latencyMS, (0...60_000).contains(latency) {
                    metrics.append(.init(label: "Latency", value: "\(latency) ms"))
                }
                if let gateway = sample.gateway {
                    metrics.append(.init(label: "Gateway", value: gateway ? "Replied" : "No reply"))
                }
                if let dns = sample.dns {
                    metrics.append(.init(label: "DNS", value: dns ? "Resolved" : "Failed"))
                }
            }
            let status: ROBSystemServiceState = state == .healthy && (speechFailed || historyFailed) ? .degraded : state
            return row(status, label, detail, age: measurementAge, metrics: metrics)
        }
    }
}

/// The panel's existing refresh cadence drives reads only while it is open.
/// A refresh renders memory immediately and never waits on the file system.
@MainActor
final class ROBViperNetworkStatusCache {
    private var latest: ROBViperNetworkStatus = .loading
    private var pending = false

    func snapshot(now: Date) -> ROBSystemServiceCardSnapshot {
        if !pending {
            pending = true
            Task { [weak self] in
                let result = await Task.detached(priority: .utility) { ROBViperNetworkStatus.read() }.value
                self?.latest = result
                self?.pending = false
            }
        }
        return latest.card(now: now)
    }
}
