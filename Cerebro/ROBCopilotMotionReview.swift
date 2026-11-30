import AppKit

@MainActor @objcMembers final class ROBCopilotMotionReview: NSObject {
    static func makeAlert(action: String, cue: String) -> NSAlert {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Review robot action"
        alert.informativeText = """
            Astra proposes \(action).

            Send this notice to your designated robot Messages group before requesting the action.

            “\(cue)”

            Cerebro will speak the cue. If controller approval is delayed, repeat the notice immediately before approving. Keep the workspace visible and the robot Stop within reach.
            """
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Cue Sent — Request Action")
        alert.addButton(withTitle: "Robot Stop")
        return alert
    }
}
