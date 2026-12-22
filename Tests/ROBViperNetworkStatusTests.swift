import AppKit
import Foundation

/// Offline fixtures in a disposable directory. No live service owner is used.
@main @MainActor
private struct ROBViperNetworkStatusTests {
    static func main() throws {
        let manager = FileManager.default
        let directory = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try manager.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: directory) }
        let file = directory.appendingPathComponent("status.json")
        let now = Date()
        let formatter = ISO8601DateFormatter()
        func read() -> ROBSystemServiceCardSnapshot { ROBViperNetworkStatus.read(from: file).card(now: now) }
        func snapshot(_ state: String, age: Double = 3, enabled: Bool = true,
                      version: Int = 1, speech: Bool = true, interface: String = "en0",
                      sampleAge: Double? = nil, omitSample: Bool = false, sampleState: String? = nil,
                      errors: Bool = false) throws -> ROBSystemServiceCardSnapshot {
            var payload: [String: Any] = [
                "version": version, "updatedAt": formatter.string(from: now.addingTimeInterval(-age)),
                "state": state, "enabled": enabled, "speech": speech, "message": "PRIVATE_VALUE",
                "speechError": errors, "historyError": errors
            ]
            if !omitSample {
                var sample: [String: Any] = [
                    "at": formatter.string(from: now.addingTimeInterval(-(sampleAge ?? age))), "state": sampleState ?? state,
                    "interface": interface, "gateway": true, "internetChecks": state == "internet" ? 0 : 2
                ]
                if state == "online" { sample["latencyMS"] = 24; sample["dns"] = true }
                payload["sample"] = sample
            }
            try JSONSerialization.data(withJSONObject: payload).write(to: file, options: .atomic)
            let result = read()
            precondition(result.id == "rob-viper-network" && result.displayName == "ROB Viper")
            precondition(result.category == .connectivity && !String(describing: result).contains("PRIVATE_VALUE"))
            return result
        }

        precondition(read().state == .unknown && read().metrics.first?.value == "No report")
        try Data("malformed".utf8).write(to: file)
        precondition(read().metrics.first?.value == "Unreadable")
        try Data(repeating: 32, count: 16_385).write(to: file)
        precondition(read().metrics.first?.value == "Unreadable")
        let realFile = directory.appendingPathComponent("other.json")
        try manager.moveItem(at: file, to: realFile)
        try manager.createSymbolicLink(at: file, withDestinationURL: realFile)
        precondition(read().metrics.first?.value == "Unreadable")
        try manager.removeItem(at: file)
        let expected: [String: ROBSystemServiceState] = [
            "starting": .working, "online": .healthy, "degraded": .degraded,
            "dns": .degraded, "internet": .unavailable, "local": .unavailable,
            "unreachable": .unavailable, "unknown": .unknown, "disabled": .disabled,
            "unrecognized": .unknown
        ]
        for (name, condition) in expected {
            let card = try snapshot(name)
            precondition(card.state == condition, name)
        }
        let disabled = try snapshot("online", enabled: false)
        precondition(disabled.state == .disabled && disabled.metrics.count == 1)
        let wrongVersion = try snapshot("online", version: 2)
        precondition(wrongVersion.state == .unknown)
        let future = try snapshot("online", age: -60)
        precondition(future.state == .unknown)
        let oldSample = try snapshot("online", sampleAge: 46)
        precondition(oldSample.state == .unknown && oldSample.metrics.first?.value == "Stale")
        let redacted = try snapshot("online", speech: false, interface: "PRIVATE_VALUE")
        precondition(redacted.metrics.contains(.init(label: "Speech", value: "Off")))
        let starting = try snapshot("starting", omitSample: true)
        precondition(starting.state == .working)
        let pending = try snapshot("online", sampleState: "local")
        precondition(pending.state == .working && pending.metrics.first?.value == "Checking")
        let failed = try snapshot("online", errors: true)
        precondition(failed.state == .degraded && failed.metrics.contains(.init(label: "Speech", value: "Last alert failed")))
        precondition(failed.metrics.contains(.init(label: "History", value: "Write failed")))
        let online = try snapshot("online")
        precondition(online.metrics.contains(.init(label: "Latency", value: "24 ms")))
        let down = try snapshot("internet")
        let stale = try snapshot("internet", age: 93)
        precondition(stale.state == .unknown && stale.metrics.count == 1)

        let application = NSApplication.shared
        application.setActivationPolicy(.prohibited)
        application.appearance = NSAppearance(named: .aqua)
        var selected = online
        let controller = ROBSystemStatusWindowController {
            ROBSystemStatusSnapshot(services: [selected], controllers: [])
        }
        controller.loadWindow()
        controller.refreshNow(nil)
        guard let window = controller.window, let root = window.contentView else {
            fatalError("System Services window missing")
        }
        window.setContentSize(NSSize(width: 840, height: 380))
        // The content view is transparent over the window's own background.
        // Offscreen captures must include that same background for dark readers.
        root.wantsLayer = true
        root.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        root.layoutSubtreeIfNeeded()
        guard let disclosure = descendants(root).compactMap({ $0 as? NSButton }).first(where: {
            $0.accessibilityLabel() == "Show details"
        }) else { fatalError("Missing service disclosure") }
        disclosure.performClick(nil)
        for (name, fixture) in [("online", online), ("internet", down), ("stale", stale)] {
            selected = fixture
            controller.refreshNow(nil)
            root.layoutSubtreeIfNeeded()
            let fields = descendants(root).compactMap { $0 as? NSTextField }.map(\.stringValue)
            precondition(fields.contains("ROB Viper") && fields.contains("Connections"))
            precondition(fields.contains(fixture.detail) && fields.contains(fixture.state.displayName))
            precondition(disclosure.accessibilityLabel() == "Hide details")
            if CommandLine.arguments.count == 2 {
                let destination = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
                try manager.createDirectory(at: destination, withIntermediateDirectories: true)
                guard let bitmap = root.bitmapImageRepForCachingDisplay(in: root.bounds) else {
                    fatalError("Cannot allocate AppKit screenshot")
                }
                root.cacheDisplay(in: root.bounds, to: bitmap)
                guard let bytes = bitmap.representation(using: .png, properties: [:]) else {
                    fatalError("Cannot encode AppKit screenshot")
                }
                try bytes.write(to: destination.appendingPathComponent("cerebro-viper-\(name).png"), options: .atomic)
            }
        }
        precondition(!window.isVisible)
        print("ROB Viper heartbeat decoding, freshness, redaction and offscreen System Services checks passed")
    }

    private static func descendants(_ view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap(descendants)
    }
}
