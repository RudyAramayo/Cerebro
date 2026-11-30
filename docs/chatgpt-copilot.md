# ChatGPT Copilot

Address ROB by voice while Cerebro runs on the robot Mac. The Copilot window is optional. Astra can check the current robot state and propose a named operation. The development build uses GPT-6.2 Astra through a local Codex installation signed in to ChatGPT. Gemini Live and OpenAI Realtime are disabled, including configurations migrated from earlier builds.

## 1. Set up the robot Mac

On the robot Mac, sign in to Codex with the ChatGPT account you intend to use. In Terminal, `codex login status` shows the current sign-in method. If sign-in is required, run `codex login` and complete the ChatGPT sign-in. The account must have access to Astra.

For a motion request, open **Cerebro → Settings… → Astra Copilot**. Enter the exact name of an existing iMessage group in **Filming group** and select **Verify Group**. Choose a unique group name with at least two participants. Allow Cerebro to control Messages when macOS asks. If previously denied, check **System Settings → Privacy & Security → Automation → Cerebro → Messages**. Verification pins that group on the robot Mac for future filming notices.

Choose **Open Astra Copilot** or **Window → ChatGPT Copilot** to see the conversation and current voice state. You can give commands without using the window.

![The Astra Copilot settings show the Filming group field, Verify Group button and confirmation for the synthetic Workshop Demo group.](images/chatgpt-copilot/settings.webp)

*The Settings tab verifies the filming group and opens the Copilot window. The example group is synthetic.*

## 2. Speak or type a command

Say **“ROB, which robot actions are available right now? Check status only.”** Pause at the end of the request. You can also say **“ROB”** on its own. After you hear **“Listening,”** give one request within 12 seconds. Local on-device recognition sends the final command text to the signed-in Astra session. Allow Cerebro in **System Settings → Privacy & Security → Microphone** and **Speech Recognition**. Cerebro accepts a motion approval only from a fresh final transcript from that microphone. Anyone within earshot can answer the challenge. Speaker identity is unverified.

For a typed request, enter **Which robot actions are available right now? Check status only.** in **Command**, then choose **Send to Astra** or press **Command-Return**. Your command leaves the Mac for the ChatGPT account used by Codex. Astra can ask Cerebro for current capabilities and use the result in its reply. A follow-up can refer to an earlier turn. Codex may also supply the user-wide instructions configured for that macOS account. Review those instructions for private material before using this connection.

![The Copilot window contains a typed status question, camera control and Send to Astra button.](images/chatgpt-copilot/command.webp)

*The first example asks for a status check and keeps the camera off.*

## 3. Use the result to choose an action

Read the native tool name and status before the model reply in the transcript. For example, **Arm routine · blocked** means Cerebro declined the request. For a can on the table, start with “Search the left workspace for a can.” The search can move the neck. Request recycling only when the orange bucket is the intended destination. For a right-arm pickup and short lift, the one-shot spoken route requires empty jaws, measured camera registration, current can geometry, fresh feedback and a clear path. An active authorized right-can campaign can also supply its bounded pickup routine. A paused job or uncertain payload blocks the request. For an object already aligned between the jaws, identify it explicitly in the grasp request.

A front-camera still can help Astra understand what “this” refers to. For speech, say **“ROB, share front camera and describe what you can see.”** The explicit **“share front camera”** prefix requests one still. For a typed command, check **Include Front Camera** before sending. The still goes to the signed-in model with the command. If fresh imagery is unavailable, check the camera or resend with the camera option off. The checkbox resets after the send.

![The transcript shows the Cerebro status Robot capabilities · unavailable, followed by the synthetic Copilot reply.](images/chatgpt-copilot/response.webp)

*This reply comes from a synthetic status fixture. A real robot session supplies its own tool results.*

A camera still identifies a possible object. Physical reachability, clearance and grasp need current evidence. Cerebro checks current sensing, controller ownership, position and approval requirements for the chosen routine. Astra receives the native status and available evidence. A workspace search can report which targets were seen or localized, candidate counts and whether the observations included depth. These results help Astra decide whether a new observation is needed. Reported acceptance begins a request. A successful physical pickup needs evidence that the object followed the gripper. A complete pour additionally needs evidence of the container’s position and actual liquid transfer.

Ask “Preview the can pour” for a ghost rehearsal using the saved example scene. This computes an offline modeled trajectory. Physical pouring still requires a separate commissioned workflow. A spoken request can start a short local social roam after approval and fresh all-around lidar clearance. It lasts up to 30 seconds in a 1 m radius with at most 10% tread speed scale. The Copilot can check an authorized roam, pause or resume it, and request bounded left or right turns. For a destination route, use the separate controller navigation workflow.

## 4. Approve or decline a proposed movement

Listen to the complete proposed movement and its fresh two-word challenge. When ROB finishes the readback and is listening for your decision, say **“ROB approve”** followed by both words you just heard. To decline, say **“ROB cancel.”** You have 15 seconds once listening opens. A mismatched approval, cancellation or timeout consumes the challenge. Make a fresh request to receive new words. The example in the illustration applies only to that proposal.

After approval, Cerebro sends the filming notice to the configured robot Messages group, speaks the same cue, then rechecks the operation before dispatch. Only the action-specific notice is sent to the pinned group. If Messages cannot accept the notice, the motion request stops. Messages acceptance records the outgoing send. Check the conversation for delivery status.

![The Voice commands panel shows the beginning of the right-arm pickup that Cerebro is reading aloud.](images/chatgpt-copilot/proposal.webp)

*Listen to the entire proposal, including the arm, the object and the ending position. Here the right arm would finish holding the can.*

![Voice commands displays Listening and the exact two-word phrase for this synthetic proposal.](images/chatgpt-copilot/listening.webp)

*Speak only after the readback ends. Each new review uses different words.*

![The Voice commands panel confirms that the synthetic review closed with no dispatch.](images/chatgpt-copilot/voice-closed.webp)

*The fixture declined the proposal. A new request starts a fresh review.*

Say **“ROB stop”** to request a priority stop. **Robot Stop** is also available on screen. Status checks and the offline pour preview need no movement approval.

## 5. Stop a turn or recover a connection

Say **“ROB cancel”** to end Astra’s turn, or use **Stop Turn** in the window. An interrupted command appears in the transcript. Use **Robot Stop** for an active robot operation. If the reply reports missing sign-in, a missing Codex executable or unavailable model access, resolve the stated issue first, then send a new status-only command. Review the current robot state before repeating a motion request.

![The real Copilot controls show a cancelled status request and a simulated failure to open ChatGPT desktop.](images/chatgpt-copilot/recovery.webp)

*A cancelled follow-up and a simulated missing desktop app. The status below the buttons identifies the desktop problem.*

## 6. Use the desktop assistant

For a computer task outside the in-app robot tools, say **“ROB, open ChatGPT with”** followed by your task. You can also type the task in **Command** and choose **Open ChatGPT**. Cerebro opens a fresh desktop draft populated with the current command text. Review it and send it inside the desktop app. The front-camera still and Copilot transcript stay out of this handoff. Desktop computer use requires the desktop app’s own tools and macOS permissions. If opening fails, verify that the desktop app is installed.

## Other input and billing

In the main robot window, **Send to ROB** also submits an operator message. Addressed speech uses locally recognized text and can request one front-camera still. Spoken replies play through ROB’s local speech output. Messages conversations use their own local inference. Background robot and show dialogue stays local. Each Copilot turn uses the account selected in Codex. Changing Cerebro’s routing stops its Live API calls. Existing Google project billing, credit purchases and other applications using those credentials are managed separately.

## Development verification

On November 30, the signed development build was installed on the robot Mac and restarted under supervision. A status-only request in **Window → ChatGPT Copilot** with **Include Front Camera** off displayed **Robot capabilities · idle**. Astra reported that the camera and arm gateway were unavailable. The local robot service reported an inactive mission and no motion in progress. A second request ran the saved ghost-only pour rehearsal and returned **Pour preview · simulated**. Its moving-path checks failed, execution was unavailable, and the planner produced no motor output.

The installed voice update received fresh frames from the USB microphone with on-device recognition enabled. **Verify Group** succeeded inside the installed app. An isolated test fed a synthesized status question through Apple’s on-device recognition and the installed Cerebro code. Signed-in Astra read simulated camera and gateway status, and the speech synthesizer produced reply audio. A speaker-to-microphone check in the workshop did not produce a matching reply. The compiled app’s isolated review tests accepted one matching final response and rejected stale answers, cancellations, timeouts and failed cues. Live spoken operation over motor noise and a physical pickup or pour still need verification.

In a separate two-turn test with a real signed-in Astra session and simulated robot tools, the first pickup request returned a moved can and no grasp. After the operator changed the instruction, Astra requested a new workspace search. The fixture returned one unverified candidate. Physical pickup, base motion and liquid transfer require separate hardware verification.

## Screenshot provenance

Guide edition 3 · November 30, 2026. The illustrations render Cerebro’s actual AppKit controls with synthetic commands and replies in an isolated fixture. No robot hardware, camera capture or external model was used to produce them.
