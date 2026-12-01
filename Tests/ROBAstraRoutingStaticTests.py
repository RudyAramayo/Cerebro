"""Check every operator ingress and prevent legacy settings from opening paid transports."""
from pathlib import Path

SOURCES = Path(__file__).resolve().parents[1] / "Cerebro"
facade = (SOURCES / "ROBAI.swift").read_text()
messages = (SOURCES / "ROBMessagesAIResponder.swift").read_text()
controller = (SOURCES / "ROBMainViewController.mm").read_text()

# Existing socket implementations remain available to the offline wire fixtures.
# Catch new call sites (including hot reload and isolated Apple Messages) anywhere
# in the app even when both legacy credentials and the old Dual preference exist.
for path in SOURCES.glob("*.swift"):
    source = path.read_text()
    for constructor in ["GeminiRoboticsLiveSession(", "ROBOpenAIRealtimeSession("]:
        assert constructor not in source, f"{path.name} can construct {constructor}"

for route in ["sendOperatorText:textInput", "sendOperatorText:watchText", "sendOperatorText:text]"]:
    assert route in controller, route
assert "sendCopilotText(prompt, includeFrontCamera: false)" in facade
assert "ROBAstraCopilot.shared.send(text, includeFrontCamera: includeFrontCamera" in facade
assert 'voiceContext["source"] as? String == "local_microphone"' in facade
assert 'delegate?.robAI?(self, hasCurrentSpokenInteraction: interactionID)' in facade
assert 'if name == "camera_control", let interactionID' in facade
assert 'dispatch(self, interactionID, args, reply)' in facade
for forbidden in ["ROBAstraCopilot", "GeminiRoboticsConfiguration", "ROBAI(", "URLSession"]:
    assert forbidden not in messages, f"Apple Messages gained {forbidden}"
assert "ROBAstraCopilotOperatorStop" in controller
assert "ROBAstraCopilotTurnCancelled" in controller
dispatch = controller.split("copilotTool:(NSString *)name", 1)[1].split("- (void)copilotToolCancelled:", 1)[0]
assert "ROBArmRoutineCoordinator shared] performCopilotSpokenCommand:command" in dispatch
receipt = dispatch.split("void (^finish)(NSDictionary *)", 1)[1].split("performCopilotSpokenCommand:command", 1)[0]
assert "reply(summary)" in receipt and "reply(result)" not in receipt
assert "[ROBCopilotSearchEvidence summary:search]" in receipt and "![searchID isEqual:previousSearchID]" in receipt
assert 'NSString *previousSearchID = [ROBWorkspaceSearch shared].lastReport[@"search_id"];' in dispatch
for required in ["applyLoiterControl:arguments", "runCopilotPourPreviewWithCompletion:",
                 "reviewCopilotAction:action", "sayCopilotCue:cue", "assistantStatusInputSuppressed",
                 "startSpokenCopilotRoam", "currentCampaign", "unavailableStates"]:
    assert required in dispatch, required
assert all(ui not in dispatch for ui in ["beginSheetModal", "NSAlert", "keyWindow"])
assert "sendCue:cue" in dispatch and "sayCopilotCue:review.prompt" in dispatch
trusted = controller.split("- (BOOL)acceptLocalMicrophoneAuthorization:", 1)[1].split("- (BOOL)shouldFinalize", 1)[0]
assert controller.count("decisionFor:transcript") == 1 and "decisionFor:transcript" in trusted
routine = (SOURCES / "ROBLeftArmTrial.swift").read_text().split("func performCopilotCanPickup(", 1)[1].split("func performNearbyCanGraspAndHold", 1)[0]
for required in ['state["state"] as? String == "active"', 'state["targetCanCount"]', "!broker.standingCanCampaignMayHoldPayload", "performNearbyCanGraspAndHold"]:
    assert required in routine, required
for forbidden in ["controlGripper", "sendRoutineWaypoint", "requestPriorityHold", "NSTask", "NSWorkspace"]:
    assert forbidden not in dispatch, f"Copilot gained direct access to {forbidden}"
print("Cerebro copilot routing and provider isolation passed")
