import AppKit

@objc public protocol ROBGeminiRuntimeControlDelegate: AnyObject {
    func reloadRealtimeConfiguration()
    func setGeminiConnectionEnabled(_ enabled: Bool)
    func setGeminiMicrophoneStreamingEnabled(_ enabled: Bool)
    func setGeminiCameraStreamingEnabled(_ enabled: Bool)
}

/// Maintains the existing settings-tab identity across upgrades.
@objcMembers public final class ROBGeminiSettingsViewController: NSViewController {
    private lazy var announce = NSButton(checkboxWithTitle: "Announce filming before motion", target: self, action: #selector(toggleAnnouncements(_:)))
    private lazy var verify = NSButton(title: "Verify Group", target: self, action: #selector(verifyGroup(_:)))
    private var verifying = false
    private let groupField = NSTextField()
    private let groupStatus = NSTextField(wrappingLabelWithString: "")
    public weak var controlDelegate: ROBGeminiRuntimeControlDelegate?

    public init(robAI: ROBAI) {
        super.init(nibName: nil, bundle: nil)
    }
    public required init?(coder: NSCoder) { super.init(coder: coder) }

    public override func loadView() {
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 680, height: 580))
        let heading = NSTextField(labelWithString: "Astra Copilot")
        heading.font = .boldSystemFont(ofSize: 19)
        let description = NSTextField(wrappingLabelWithString:
            "Astra uses your signed-in ChatGPT account through Codex. Start with “Rob” and your request. ROB can turn its head toward the conversation automatically. Say “stop listening” to end it, or let it close after 45 seconds of inactivity. Say “ROB stop” to request an immediate hold.")
        let retired = NSTextField(wrappingLabelWithString:
            "Gemini Live and OpenAI Realtime are disabled. Saved API keys and previous microphone or camera settings cannot open either connection.")
        let open = NSButton(title: "Open Astra Copilot", target: self, action: #selector(openCopilot))
        let groupLabel = NSTextField(labelWithString: "Filming group")
        groupLabel.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
        groupField.placeholderString = "Exact iMessage group name"
        groupField.stringValue = ROBCopilotFilmingNotice.configuredName
        groupField.setAccessibilityLabel("Filming group")
        groupField.widthAnchor.constraint(equalToConstant: 245).isActive = true
        let row = NSStackView(views: [groupField, verify])
        let stack = NSStackView(views: [heading, description, open, announce, groupLabel, row, groupStatus, retired])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 14
        stack.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 24),
            description.widthAnchor.constraint(equalTo: stack.widthAnchor),
            retired.widthAnchor.constraint(equalTo: stack.widthAnchor),
            groupStatus.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ])
        view = content
        updateFilmingControls()
    }

    public func refreshSettings() {
        loadViewIfNeeded()
        updateFilmingControls()
    }

    private func updateFilmingControls() {
        let enabled = ROBCopilotFilmingNotice.enabled
        announce.state = enabled ? .on : .off
        groupField.isEnabled = enabled && !verifying
        verify.isEnabled = enabled && !verifying
        if !enabled {
            groupStatus.stringValue = "Filming announcements are off. Motion uses its usual approval and readiness checks."
        } else if verifying {
            groupStatus.stringValue = "Verifying the group in Messages…"
        } else {
            groupStatus.stringValue = ROBCopilotFilmingNotice.configured
                ? "ROB will message the saved group and speak the filming cue before motion."
                : "Verify an iMessage group to use filming announcements."
        }
    }

    @objc private func toggleAnnouncements(_ button: NSButton) {
        ROBCopilotFilmingNotice.enabled = button.state == .on
        updateFilmingControls()
    }

    @objc private func verifyGroup(_ button: NSButton) {
        guard ROBCopilotFilmingNotice.enabled, !verifying else { return }
        verifying = true
        updateFilmingControls()
        ROBCopilotFilmingNotice.configure(group: groupField.stringValue) { [weak self] ok in
            guard let self else { return }
            verifying = false
            updateFilmingControls()
            if ROBCopilotFilmingNotice.enabled {
                groupStatus.stringValue = ok ? "Group verified and saved." :
                    "Group could not be verified. Check the exact name and Messages Automation permission. The saved destination is unchanged."
            }
        }
    }

    @objc private func openCopilot() {
        NotificationCenter.default.post(name: Notification.Name("ROBAstraCopilotShowRequested"), object: nil)
    }
}
