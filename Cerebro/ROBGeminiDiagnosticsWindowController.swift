import AppKit

@objc public protocol ROBGeminiRuntimeControlDelegate: AnyObject {
    func reloadRealtimeConfiguration()
    func setGeminiConnectionEnabled(_ enabled: Bool)
    func setGeminiMicrophoneStreamingEnabled(_ enabled: Bool)
    func setGeminiCameraStreamingEnabled(_ enabled: Bool)
}

/// Maintains the existing settings-tab identity across upgrades.
@objcMembers public final class ROBGeminiSettingsViewController: NSViewController {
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
            "Astra uses your signed-in ChatGPT account through Codex. Send an operator message to request a native robot routine. The copilot window lets you include one front-camera image with a message.")
        let retired = NSTextField(wrappingLabelWithString:
            "Gemini Live and OpenAI Realtime are disabled. Saved API keys and previous microphone or camera settings cannot open either connection.")
        let open = NSButton(title: "Open Astra Copilot", target: self, action: #selector(openCopilot))
        let stack = NSStackView(views: [heading, description, open, retired])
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

    @objc private func openCopilot() {
        NotificationCenter.default.post(name: Notification.Name("ROBAstraCopilotShowRequested"), object: nil)
    }
}
