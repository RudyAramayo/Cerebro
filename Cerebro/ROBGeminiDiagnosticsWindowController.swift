import AppKit

@objc public protocol ROBGeminiRuntimeControlDelegate: AnyObject {
    func reloadRealtimeConfiguration()
    func setGeminiConnectionEnabled(_ enabled: Bool)
    func setGeminiMicrophoneStreamingEnabled(_ enabled: Bool)
    func setGeminiCameraStreamingEnabled(_ enabled: Bool)
}

/// Maintains the existing settings-tab identity across upgrades.
@objcMembers public final class ROBGeminiSettingsViewController: NSViewController {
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
        let verify = NSButton(title: "Verify Group", target: self, action: #selector(verifyGroup(_:)))
        let row = NSStackView(views: [groupField, verify])
        groupStatus.stringValue = ROBCopilotFilmingNotice.configured
            ? "Group saved. Cerebro checks the destination again when it sends the filming notice."
            : "Before requesting motion, verify the group that should receive the filming notice."
        let stack = NSStackView(views: [heading, description, open, groupLabel, row, groupStatus, retired])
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
            retired.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ])
        view = content
    }
    public func refreshSettings() { loadViewIfNeeded() }

    @objc private func verifyGroup(_ button: NSButton) {
        button.isEnabled = false
        groupField.isEnabled = false
        ROBCopilotFilmingNotice.configure(group: groupField.stringValue) { [weak self] ok in
            button.isEnabled = true
            self?.groupField.isEnabled = true
            self?.groupStatus.stringValue = ok ? "Group verified and saved." :
                "Group could not be verified. Check the exact name and Messages Automation permission. The saved destination is unchanged."
        }
    }

    @objc private func openCopilot() {
        NotificationCenter.default.post(name: Notification.Name("ROBAstraCopilotShowRequested"), object: nil)
    }
}
