import AppKit
import Speech

@MainActor
final class ROBAstraCopilotWindow: NSWindowController, NSTextViewDelegate {
    typealias Send = (String, Bool, @escaping (String) -> Void) -> Void

    typealias RequestVoiceInput = (@escaping (SFSpeechRecognizerAuthorizationStatus) -> Void) -> Void

    private static var current: ROBAstraCopilotWindow?
    private weak var aiOwner: ROBAI?
    private let send: Send
    private let cancel: () -> Void
    private let stopRobot: () -> Void
    private let openDesktop: (String, @escaping (Bool) -> Void) -> Void
    private let transcript = NSTextView()
    private let command = NSTextView()
    private let includeCamera = NSButton(checkboxWithTitle: "Include Front Camera", target: nil, action: nil)
    private let submit = NSButton(title: "Send to Astra", target: nil, action: nil)
    private let interrupt = NSButton(title: "Stop Turn", target: nil, action: nil)
    private let setUpVoice = NSButton(title: "Set Up Voice Input", target: nil, action: nil)
    private let authorizationStatus: () -> SFSpeechRecognizerAuthorizationStatus
    private let requestVoiceInput: RequestVoiceInput?
    private var checkingVoiceAccess = false
    private var checkedVoiceAccess = false
    private var lastVoiceAuthorization: SFSpeechRecognizerAuthorizationStatus?
    private let voiceStatus = NSTextField(wrappingLabelWithString: ROBCopilotMotionReview.currentStatus)
    private let status = NSTextField(wrappingLabelWithString: "Ready for a command.")
    private let allocation: ROBCreditAutonomy
    private let percentField = NSTextField(string: "")
    private let taskField = NSTextField(string: "")
    private let startCamera = NSButton(title: "Start now", target: nil, action: nil)
    private let testCamera = NSButton(title: "Test one frame", target: nil, action: nil)
    private let geminiTest = NSButton(title: "Test Gemini Live", target: nil, action: nil)
    private let geminiResult = NSTextField(wrappingLabelWithString: "One still to Google. Gemini API billing is separate.")
    private var waitingForGemini = false
    private let queueCamera = NSButton(title: "Start next launch", target: nil, action: nil)
    private let endCamera = NSButton(title: "End allocation", target: nil, action: nil)
    private let creditStatus = NSTextField(wrappingLabelWithString: "")
    private var pending: UUID?

    @objc(showFor:speechBox:)
    static func show(for ai: ROBAI, speechBox: ROBSpeechBox) {
        if current?.aiOwner !== ai {
            current?.cancel()
            let panel = ROBAstraCopilotWindow(requestVoiceInput: { [weak speechBox] reply in
                guard let speechBox else { reply(SFSpeechRecognizer.authorizationStatus()); return }
                speechBox.requestLocalVoiceInputAuthorization(reply)
            }, send: { [weak ai] text, camera, reply in
                guard let ai else { reply("Cerebro disconnected. Reopen ChatGPT Copilot."); return }
                ai.sendCopilotText(text, includeFrontCamera: camera, completion: reply)
            }, cancel: { [weak ai] in ai?.cancelCopilot() }, stopRobot: {
                NotificationCenter.default.post(name: .init("ROBAstraCopilotOperatorStop"), object: nil)
            }, openDesktop: openDesktopDraft)
            current?.close()
            panel.aiOwner = ai
            current = panel
        }
        current?.updateVoiceStatus()
        current?.showWindow(nil)
        current?.window?.makeKeyAndOrderFront(nil)
        current?.focusCommand()
    }

    @objc(openDesktopDraft:completion:)
    static func openDesktopDraft(_ draft: String, completion: @escaping (Bool) -> Void) {
        let workspace = NSWorkspace.shared
        guard let application = workspace.urlForApplication(withBundleIdentifier: "com.openai.codex"),
              let link = desktopDraftURL(draft) else { completion(false); return }
        workspace.open([link], withApplicationAt: application, configuration: .init()) { _, error in
            DispatchQueue.main.async { completion(error == nil) }
        }
    }

    static func desktopDraftURL(_ draft: String) -> URL? {
        var components = URLComponents()
        components.scheme = "codex"
        components.host = "threads"
        components.path = "/new"
        if !draft.isEmpty {
            components.queryItems = [URLQueryItem(name: "prompt", value: draft)]
            // Desktop's query parser treats an unescaped plus as a space.
            components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        }
        return components.url
    }

    init(allocation: ROBCreditAutonomy = .shared,
         authorizationStatus: @escaping () -> SFSpeechRecognizerAuthorizationStatus = SFSpeechRecognizer.authorizationStatus,
         requestVoiceInput: RequestVoiceInput? = nil, send: @escaping Send, cancel: @escaping () -> Void, stopRobot: @escaping () -> Void, openDesktop: @escaping (String, @escaping (Bool) -> Void) -> Void) {
        self.authorizationStatus = authorizationStatus
        self.requestVoiceInput = requestVoiceInput
        self.allocation = allocation
        self.send = send
        self.cancel = cancel
        self.stopRobot = stopRobot
        self.openDesktop = openDesktop
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 690, height: 760),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        super.init(window: window)
        window.title = "ChatGPT Copilot"
        window.minSize = NSSize(width: 650, height: 700)
        window.isReleasedWhenClosed = false
        buildInterface()
        NotificationCenter.default.addObserver(self, selector: #selector(receivedNativeReceipt(_:)),
            name: Notification.Name("ROBAstraCopilotNativeReceipt"), object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(updateVoiceStatus), name: .init("ROBCopilotVoiceStatusChanged"), object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(updateCreditStatus), name: ROBCreditAutonomy.changed, object: allocation)
        NotificationCenter.default.addObserver(self, selector: #selector(returnedToApp), name: NSApplication.didBecomeActiveNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(cancelGeminiTest), name: .init("ROBAstraCopilotOperatorStop"), object: nil)
        updateCreditStatus()
        updateVoiceStatus()
        window.center()
    }

    required init?(coder: NSCoder) { nil }

    @objc static var speechPermissionNotice: String? {
        permissionNotice(SFSpeechRecognizer.authorizationStatus(), afterRequest: false)
    }

    private static func permissionNotice(_ permission: SFSpeechRecognizerAuthorizationStatus, afterRequest: Bool) -> String? {
        switch permission {
        case .denied where afterRequest:
            return "macOS denied speech access. Check System Settings → Privacy & Security → Speech Recognition. If Cerebro is missing, reopen the signed app from Applications and try Set Up Voice Input again. You can type in Command."
        case .denied, .notDetermined:
            return "Choose Set Up Voice Input to request Speech Recognition from Cerebro. You can type in Command."
        case .restricted:
            return "macOS restricts Speech Recognition for Cerebro. Check with your Mac administrator. You can type in Command."
        case .authorized: return nil
        @unknown default: return "Speech Recognition authorization is unavailable. You can type in Command."
        }
    }

    @objc private func setUpVoiceInput() {
        guard !checkingVoiceAccess, let requestVoiceInput else { return }
        checkingVoiceAccess = true
        updateVoiceStatus()
        requestVoiceInput { [weak self] result in
            guard let self else { return }
            self.checkingVoiceAccess = false
            self.checkedVoiceAccess = true
            self.displayVoiceStatus(result)
        }
    }

    @objc private func changeVisitorGreeting(_ sender: NSButton) {
        UserDefaults.standard.set(sender.state == .on, forKey: ROBVisitorGreeting.preference)
    }

    @objc private func returnedToApp() {
        // Settings may have granted access while the recognizer was stopped.
        if let previous = lastVoiceAuthorization, previous != .authorized, authorizationStatus() == .authorized {
            setUpVoiceInput()
        } else {
            updateVoiceStatus()
        }
    }

    @objc private func updateVoiceStatus() {
        displayVoiceStatus(authorizationStatus())
    }

    private func displayVoiceStatus(_ permission: SFSpeechRecognizerAuthorizationStatus) {
        lastVoiceAuthorization = permission
        setUpVoice.isEnabled = requestVoiceInput != nil && !checkingVoiceAccess && permission != .restricted
        if checkingVoiceAccess {
            voiceStatus.stringValue = "Waiting for macOS to report Speech Recognition access…"
        } else {
            voiceStatus.stringValue = Self.permissionNotice(permission, afterRequest: checkedVoiceAccess) ?? ROBCopilotMotionReview.currentStatus
        }
    }

    @objc private func applyAllocation(_ sender: NSButton) {
        allocation.configure(percent: Int(percentField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0,
                             task: taskField.stringValue, nextLaunch: sender === queueCamera)
    }

    @objc private func endAllocation() {
        let wasActive = allocation.active
        let wasTesting = allocation.testingOneFrame
        allocation.stop("Allocation ended. Choose Start now or Start next launch to begin again.")
        if wasTesting { cancel() } else if wasActive { stopRobot() }
    }

    @objc private func testFrame() {
        guard pending == nil, !waitingForGemini else { return }
        let percent = Int(percentField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
        ROBAstraCopilot.shared.testOneFrame(percent: percent) { [weak self] answer in
            self?.append("Camera test", answer)
        }
    }

    @objc private func testGeminiFrame() {
        if waitingForGemini { cancelGeminiTest(); return }
        guard pending == nil, !allocation.active, !allocation.queued, !ROBAstraCopilot.shared.busy else {
            geminiResult.stringValue = "Finish the current Astra turn or allocation before testing Gemini Live."
            return
        }
        waitingForGemini = true
        geminiResult.stringValue = "Connecting to Google for one front-camera frame…"
        updateCreditStatus()
        ROBGeminiFrameTest.shared.begin(prompt: ROBAstraCopilot.frameTestPrompt) { [weak self] receipt in
            guard let self else { return }
            self.waitingForGemini = false
            self.geminiResult.stringValue = receipt
            self.updateCreditStatus()
        }
    }

    @objc private func cancelGeminiTest() {
        if waitingForGemini { ROBGeminiFrameTest.shared.cancel() }
    }

    @objc private func updateCreditStatus() {
        creditStatus.stringValue = allocation.status
        let editable = !allocation.active && !allocation.queued && !waitingForGemini
        startCamera.isEnabled = editable
        testCamera.isEnabled = editable && pending == nil
        geminiTest.title = waitingForGemini ? "Cancel Gemini test" : "Test Gemini Live"
        geminiTest.isEnabled = waitingForGemini || (editable && pending == nil)
        queueCamera.isEnabled = editable
        percentField.isEnabled = editable
        taskField.isEnabled = editable
        endCamera.isEnabled = allocation.active || allocation.queued
        updateControls()
    }

    private func buildInterface() {
        guard let content = window?.contentView else { return }
        let title = NSTextField(labelWithString: "ChatGPT Copilot")
        title.font = .systemFont(ofSize: 24, weight: .semibold)
        let introduction = NSTextField(wrappingLabelWithString: "Start with “Rob” and your question, or say “Rob” and wait for “Listening.” “Hey Rob” also works. ROB can look toward you during conversation. A visual question can use one current front-camera image.")
        introduction.textColor = .secondaryLabelColor
        let commandLabel = NSTextField(labelWithString: "Command")
        commandLabel.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
        let history = scrollView(for: transcript, label: "Conversation", editable: false)
        let input = scrollView(for: command, label: "Command", editable: true)
        command.delegate = self

        submit.target = self
        submit.action = #selector(sendCommand)
        submit.keyEquivalent = "\r"
        submit.keyEquivalentModifierMask = [.command]
        submit.toolTip = "Send command (Command-Return)"
        interrupt.target = self
        interrupt.action = #selector(stopTurn)
        interrupt.toolTip = "Cancel Astra's active turn. Use Robot Stop to request a hardware stop."
        let stop = NSButton(title: "Robot Stop", target: self, action: #selector(requestRobotStop))
        stop.toolTip = "Request Cerebro’s local priority stop immediately"
        let desktop = NSButton(title: "Open ChatGPT", target: self, action: #selector(showDesktop))
        desktop.toolTip = "Open the command as a new ChatGPT desktop draft for computer use"
        includeCamera.toolTip = "Attach a current front-camera image to this typed message"
        let actions = NSStackView(views: [submit, interrupt, stop, desktop])
        actions.spacing = 8
        let voiceLabel = NSTextField(labelWithString: "Voice commands")
        voiceLabel.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
        setUpVoice.target = self
        setUpVoice.action = #selector(setUpVoiceInput)
        let greet = NSButton(checkboxWithTitle: "Greet people on sight", target: self,
                            action: #selector(changeVisitorGreeting(_:)))
        greet.state = ROBVisitorGreeting.enabled ? .on : .off
        greet.toolTip = "Say “Hello!” once when someone appears in the front camera."
        let voiceControls = NSStackView(views: [voiceLabel, setUpVoice, greet])
        voiceControls.spacing = 10
        voiceStatus.maximumNumberOfLines = 4
        voiceStatus.lineBreakMode = .byWordWrapping
        voiceStatus.setContentCompressionResistancePriority(.required, for: .vertical)
        voiceStatus.setAccessibilityLabel("Voice status")
        let autonomyTitle = NSTextField(labelWithString: "Autonomous camera")
        autonomyTitle.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
        let budgetLabel = NSTextField(labelWithString: "% of remaining Codex credits")
        percentField.placeholderString = "0"
        percentField.stringValue = allocation.percent > 0 ? String(allocation.percent) : ""
        percentField.setAccessibilityLabel("Percentage of remaining Codex credits")
        percentField.widthAnchor.constraint(equalToConstant: 45).isActive = true
        taskField.placeholderString = "Optional task • leave empty to observe and talk"
        taskField.setAccessibilityLabel("Autonomous task")
        taskField.stringValue = allocation.task
        let budgetControls = NSStackView(views: [percentField, budgetLabel])
        let controls = NSStackView(views: [testCamera, startCamera, queueCamera, endCamera])
        testCamera.target = self
        testCamera.action = #selector(testFrame)
        testCamera.toolTip = "Send one front-camera still to Astra Ultra and measure reply time and estimated credits. Robot controls are disabled for this test."
        geminiTest.target = self
        geminiTest.action = #selector(testGeminiFrame)
        geminiTest.toolTip = "Send one front-camera still to Google with your Gemini API key. Measure first audio and complete reply. No microphone or robot controls."
        geminiResult.setAccessibilityLabel("Gemini test status")
        geminiResult.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let geminiRow = NSStackView(views: [geminiTest, geminiResult])
        for button in [startCamera, queueCamera] { button.target = self; button.action = #selector(applyAllocation(_:)) }
        endCamera.target = self
        endCamera.action = #selector(endAllocation)
        let disclosure = NSTextField(wrappingLabelWithString: "Test one frame measures one Astra Ultra reply. Start now runs repeated observations. Usage is charged per turn and the last turn can exceed the selected budget.")
        disclosure.textColor = .secondaryLabelColor
        creditStatus.setAccessibilityLabel("Autonomous camera status")
        let stack = NSStackView(views: [title, introduction, autonomyTitle, disclosure, taskField, budgetControls, controls, creditStatus, geminiRow, voiceControls, voiceStatus, history, commandLabel, input, includeCamera, actions, status])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(stack)
        status.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        status.textColor = .secondaryLabelColor
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 18),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -16),
            taskField.widthAnchor.constraint(equalTo: stack.widthAnchor),
            disclosure.widthAnchor.constraint(equalTo: stack.widthAnchor),
            creditStatus.widthAnchor.constraint(equalTo: stack.widthAnchor),
            geminiRow.widthAnchor.constraint(equalTo: stack.widthAnchor),
            introduction.widthAnchor.constraint(equalTo: stack.widthAnchor),
            voiceStatus.widthAnchor.constraint(equalTo: stack.widthAnchor),
            history.widthAnchor.constraint(equalTo: stack.widthAnchor),
            history.heightAnchor.constraint(greaterThanOrEqualToConstant: 75),
            input.widthAnchor.constraint(equalTo: stack.widthAnchor),
            input.heightAnchor.constraint(equalToConstant: 66),
            status.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ])
        history.setContentHuggingPriority(.defaultLow, for: .vertical)
        window?.initialFirstResponder = command
        updateControls()
    }

    private func scrollView(for view: NSTextView, label: String, editable: Bool) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.borderType = .bezelBorder
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        view.isEditable = editable
        view.isSelectable = true
        view.isRichText = false
        view.font = .systemFont(ofSize: 14)
        view.textContainerInset = NSSize(width: 6, height: 6)
        view.isHorizontallyResizable = false
        view.isVerticallyResizable = true
        view.autoresizingMask = [.width]
        view.textContainer?.widthTracksTextView = true
        view.setAccessibilityLabel(label)
        scroll.documentView = view
        return scroll
    }

    private func focusCommand() { window?.makeFirstResponder(command) }
    func textDidChange(_ notification: Notification) { updateControls() }

    private var commandRequestsStop: Bool {
        let text = command.string.lowercased().trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        return ["stop", "robot stop", "rob stop", "stop the robot", "do not move"].contains(text)
    }

    private func updateControls() {
        testCamera.isEnabled = pending == nil && !waitingForGemini && !allocation.active && !allocation.queued
        geminiTest.isEnabled = waitingForGemini || testCamera.isEnabled
        submit.isEnabled = ((pending == nil && !waitingForGemini) || commandRequestsStop) && !command.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        interrupt.isEnabled = pending != nil
    }

    private func announce(_ message: String) {
        status.stringValue = message
        NSAccessibility.post(element: status, notification: .announcementRequested,
                             userInfo: [.announcement: message, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
    }

    private func append(_ speaker: String, _ message: String) {
        let storage = transcript.textStorage
        let prefix = transcript.string.isEmpty ? "" : "\n\n"
        storage?.append(NSAttributedString(string: prefix + speaker + "\n",
            attributes: [.font: NSFont.boldSystemFont(ofSize: 13), .foregroundColor: NSColor.labelColor]))
        storage?.append(NSAttributedString(string: message,
            attributes: [.font: NSFont.systemFont(ofSize: 14), .foregroundColor: NSColor.labelColor]))
        transcript.scrollToEndOfDocument(nil)
    }

    @objc private func receivedNativeReceipt(_ notification: Notification) {
        guard let tool = notification.userInfo?["tool"] as? String,
              let state = notification.userInfo?["status"] as? String else { return }
        let names = ["robot_capabilities": "Robot capabilities", "loiter_control": "Base control",
                     "arm_control": "Arm routine", "camera_control": "Camera head", "front_view": "Front camera", "torso_control": "Torso yaw", "arm_reach_preview": "Arm reach preview", "pour_preview": "Pour preview"]
        append("Cerebro", "\(names[tool] ?? tool) · \(state)")
    }

    @objc private func sendCommand() {
        if commandRequestsStop {
            command.string = ""
            requestRobotStop()
            return
        }
        let text = command.string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard pending == nil, !waitingForGemini, !text.isEmpty else { return }
        let camera = includeCamera.state == .on
        let token = UUID()
        pending = token
        includeCamera.state = .off
        command.string = ""
        append(camera ? "You · camera requested" : "You", text)
        announce("Waiting for Astra…")
        updateControls()
        send(text, camera) { [weak self] result in
            guard let self, self.pending == token else { return }
            self.pending = nil
            self.append("Copilot", result)
            self.announce("Response received. Review the conversation.")
            self.updateControls()
        }
        focusCommand()
    }

    @objc private func stopTurn() {
        guard pending != nil else { return }
        pending = nil
        cancel()
        append("Cerebro", "Turn cancelled. Use Robot Stop for hardware already in motion.")
        announce("Turn cancelled.")
        updateControls()
    }

    @objc private func requestRobotStop() {
        pending = nil
        includeCamera.state = .off
        stopRobot()
        append("Cerebro", "Operator requested Robot Stop.")
        announce("Robot Stop requested.")
        updateControls()
    }

    @objc private func showDesktop() {
        let draft = command.string
        openDesktop(draft) { [weak self] opened in
            self?.announce(opened ? "Desktop chat requested. Review and send in ChatGPT." : "ChatGPT desktop could not open. Check that the app is installed.")
        }
    }
}
