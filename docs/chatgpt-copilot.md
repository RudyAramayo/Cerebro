# ChatGPT Copilot

Address ROB by voice while Cerebro runs on the robot Mac. The Copilot window is optional. Astra can check the current robot state and propose a named operation. The development build uses GPT-6.2 Astra through a local Codex installation signed in to ChatGPT. Gemini Live and OpenAI Realtime are disabled, including configurations migrated from earlier builds.

## 1. Set up the robot Mac

On the robot Mac, sign in to Codex with the ChatGPT account you intend to use. In Terminal, `codex login status` shows the current sign-in method. If sign-in is required, run `codex login` and complete the ChatGPT sign-in. The account must have access to Astra.

For a motion request, open **Cerebro → Settings… → Astra Copilot**. Enter the exact name of an existing iMessage group in **Filming group** and select **Verify Group**. Choose a unique group name with at least two participants. Allow Cerebro to control Messages when macOS asks. If previously denied, check **System Settings → Privacy & Security → Automation → Cerebro → Messages**. Verification pins that group on the robot Mac for future filming notices.

Choose **Open Astra Copilot** or **Window → ChatGPT Copilot** to see the conversation and current voice state. You can give commands without using the window.

![The Astra Copilot settings show the Filming group field, Verify Group button and confirmation for the synthetic Workshop Demo group.](images/chatgpt-copilot/settings.webp)

*The Settings tab verifies the filming group and opens the Copilot window. The example group is synthetic.*

## 2. Wake ROB and keep talking

1. Say **“Hey Rob.”** When Cerebro answers **“Listening,”** give a request such as **“Turn the camera left and right.”** You can also say **“Hey Rob, turn the camera left and right”** in one sentence.
2. After Cerebro answers, continue in your own words. For example, ask **“Can the head pan right now?”** and then **“Is there a fresh front-camera image?”** You can leave the Copilot window closed.
3. Say **“stop listening”** to end the conversation. You can also say **“end conversation.”** Cerebro returns to standby after 45 seconds without a new request. The timer pauses while Astra works and speaks. Say **“Hey Rob”** to start again. **“ROB stop”** requests an immediate robot hold. If the speech recognizer hears only **“stop”** first, Cerebro also requests a hold and ends the conversation. For a conversation-only close, say **“end conversation.”**

![The Voice commands area shows that the open conversation is listening for a request.](images/chatgpt-copilot/command.webp)

*The optional Copilot window shows the voice state. The example is an isolated AppKit demonstration.*

![The Voice commands area says the conversation closed and prompts the operator to say Hey Rob again.](images/chatgpt-copilot/conversation-closed.webp)

*After the conversation closes, say “Hey Rob” to start the next one.*

If **Voice commands** shows **Waiting for local microphone input**, check the selected microphone and its input level in **System Settings → Sound → Input**. Allow Cerebro in **System Settings → Privacy & Security → Microphone** and **Speech Recognition**, then say **“Hey Rob”** again. Apple recognizes the command on the Mac. The final command text goes to the ChatGPT account used by Codex. Nearby voices can be heard during an open conversation. Movement approval accepts a fresh final microphone transcript containing the spoken challenge. Speaker identity is unverified.

![The synthetic microphone recovery state shows Waiting for local microphone input in the Voice commands area.](images/chatgpt-copilot/microphone.webp)

*This status appears when Cerebro is waiting for fresh microphone input after a spoken reply.*

To type instead, enter the request in **Command** and choose **Send to Astra** or press **Command-Return**. Codex may supply the user-wide instructions configured for that macOS account. Review those instructions for private material before using this connection.

### What ROB recalls after relaunch

The bundled **Cerebro-Copilot.md** profile tells Astra which Cerebro tools it can ask for and what each result means. On your first spoken request after relaunch, Cerebro loads the signed-in account’s saved conversation context from the robot Mac. You can say **“Remember that I prefer short status replies.”** After restarting and waking ROB, ask **“What reply style did I ask you to remember?”**

Cerebro keeps text from up to six recent exchanges, condensed text from up to twelve older exchanges, and up to eight explicit notes. Start a note with **“remember,” “from now on,”** or **“I prefer.”** A thread starts fresh at twelve turns or 24 KB of conversation text. The retained text can accompany your next model request. A remembered motion request or approval grants no permission to move. A new movement needs a current request, fresh review and live hardware checks.

![The actual Copilot window shows a synthetic question about a previously stated preference and the example reply.](images/chatgpt-copilot/recall.webp)

*This fixture illustrates the conversation after relaunch. The example preference and response are synthetic.*

## 3. Use the result to choose an action

**Panning the camera.** The front camera rides on the moving head. A horizontal pan uses the neck servo controller. Camera-image availability describes whether Astra can receive a fresh still. The arm gateway serves arm routines. Ask for the head-pan status when you want to move the camera, and for a front-camera still when you want Astra to describe the view. Say **“Hey Rob, turn the camera left and right.”** Cerebro checks for a connected head controller, a settled commanded neck pose, configured pan bounds, idle motion ownership and accessory relays already commanded off. From the starting command, each side can travel up to eight degrees within the current posture limits. The sweep visits the left target and finishes at the right target. A blocked side prevents the sweep from starting. ROB reads the available angles for spoken review in step 4. **Camera pan · commanded** records servo commands. Observable head movement requires physical verification.

![The Copilot transcript shows the native camera tool receipt and a synthetic status reply about pan and image availability.](images/chatgpt-copilot/response.webp)

*This example illustrates separate hardware and image states. An installed robot supplies its own current readings.*

**Glancing and following a person.** Say **“Glance left and return.”** ROB can pan up to four degrees left and return to the starting command. Say **“Track the person with your head.”** ROB can pan for up to eight seconds, within eight degrees of its starting command, while the main camera detects exactly one person with visible head landmarks observed within the last 0.75 seconds. Local tracking moves only the horizontal head axis. These movement requests send no camera images to Astra. Tracking ends if the head observation is lost or becomes ambiguous. Ordinary pans and glances do not need a camera image. Listen to the proposed action and approve the specific movement in step 4.

**Searching with the arms.** For a can on the table, start with “Search the left workspace for a can.” The search can move the neck. Request recycling only when the orange bucket is the intended destination. For a right-arm pickup and short lift, the one-shot spoken route requires empty jaws, measured camera registration, current can geometry, fresh feedback and a clear path. An active authorized right-can campaign can also supply its bounded pickup routine. A paused job or uncertain payload blocks the request. For an object already aligned between the jaws, identify it explicitly in the grasp request.

A front-camera still can help Astra understand what “this” refers to. For speech, say **“Hey Rob, share front camera and describe what you can see.”** The explicit **“share front camera”** prefix requests one still. For a typed command, check **Include Front Camera** before sending. The still goes to the signed-in model with the command. If fresh imagery is unavailable, check the camera or resend with the camera option off. The checkbox resets after the send.

A camera still identifies a possible object. Physical reachability, clearance and grasp need current evidence. Cerebro checks current sensing, controller ownership, position and approval requirements for the chosen routine. Astra receives the native status and available evidence. A workspace search can report which targets were seen or localized, candidate counts and whether the observations included depth. These results help Astra decide whether a new observation is needed. Reported acceptance begins a request. A successful physical pickup needs evidence that the object followed the gripper. A complete pour additionally needs evidence of the container’s position and actual liquid transfer.

Ask “Preview the can pour” for a ghost rehearsal using the saved example scene. This computes an offline modeled trajectory. Physical pouring still requires a separate commissioned workflow. A spoken request can start a short local social roam after approval and fresh all-around lidar clearance. It lasts up to 30 seconds in a 1 m radius with at most 10% tread speed scale. The Copilot can check an authorized roam, pause or resume it, and request bounded left or right turns. For a destination route, use the separate controller navigation workflow.

## 4. Approve or decline a proposed movement

Listen to the complete proposed movement and its fresh two-word challenge. When ROB finishes the readback and is listening for your decision, say **“ROB approve”** followed by both words you just heard. To decline, say **“ROB cancel.”** You have 15 seconds once listening opens. A mismatched approval, cancellation or timeout consumes the challenge. Make a fresh request to receive new words. The example in the illustration applies only to that proposal.

After approval, Cerebro sends the filming notice to the configured robot Messages group, speaks the same cue, then rechecks the operation before dispatch. Only the action-specific notice is sent to the pinned group. If Messages cannot accept the notice, the motion request stops. Messages acceptance records the outgoing send. Check the conversation for delivery status.

![The Voice commands panel shows the camera movement that Cerebro describes aloud.](images/chatgpt-copilot/proposal.webp)

*Listen to the complete proposal. Confirm the movement and its ending position before speaking the requested phrase.*

![Voice commands lists the exact two-word approval phrase for this synthetic camera-pan proposal.](images/chatgpt-copilot/listening.webp)

*Speak only after the readback ends. Each new review uses different words.*

![The Voice commands panel confirms that the synthetic review closed with no dispatch.](images/chatgpt-copilot/voice-closed.webp)

*The fixture declined the proposal. A new request starts a fresh review.*

When both targets have been sent, **Camera pan · commanded** appears in the Copilot window. Ask for a fresh image if the task depends on what the head actually sees.

![The synthetic transcript shows Camera pan · commanded and a reply stating that physical movement is unmeasured.](images/chatgpt-copilot/pan-commanded.webp)

*The guide fixture supplies the receipt. No servo command was sent during the capture.*

Say **“ROB stop”** to request a priority stop. **Robot Stop** is also available on screen. Status checks and the offline pour preview need no movement approval.

## 5. Stop a turn or recover a connection

Say **“ROB cancel”** to end Astra’s turn, or use **Stop Turn** in the window. An interrupted command appears in the transcript. Use **Robot Stop** for an active robot operation. If the reply reports missing sign-in, a missing Codex executable or unavailable model access, resolve the stated issue first, then send a new status-only command. Review the current robot state before repeating a motion request.

![Cerebro displays the blocked camera-pan receipt and the synthetic reason for the failed preflight.](images/chatgpt-copilot/recovery.webp)

*The demo simulates an unavailable head controller. Check head-pan status again after correcting the reported condition.*

## 6. Use the desktop assistant

For a computer task outside the in-app robot tools, say **“Hey Rob, open ChatGPT with”** followed by your task. You can also type the task in **Command** and choose **Open ChatGPT**. Cerebro opens a fresh desktop draft populated with the current command text. Review it and send it inside the desktop app. The front-camera still and Copilot transcript stay out of this handoff. Desktop computer use requires the desktop app’s own tools and macOS permissions. If opening fails, verify that the desktop app is installed.

## Other input and billing

In the main robot window, **Send to ROB** also submits an operator message. Addressed speech uses locally recognized text and can request one front-camera still. Spoken replies play through ROB’s local speech output. Messages conversations use their own local inference. Background robot and show dialogue stays local. Each Copilot turn uses the account selected in Codex. Changing Cerebro’s routing stops its Live API calls. Existing Google project billing, credit purchases and other applications using those credentials are managed separately.

## Development verification

The November 30 wake-and-pan development build was installed and restarted on the robot Mac. Its code signature verified and the installed library and bundled steering profile matched the validated build. With the robot idle in the workshop, a loudspeaker played “Hey Rob,” then a separate question about the previous discussion. The installed app’s microphone received the follow-up without a second wake phrase. Astra answered about the earlier camera conversation. Human speech over motor noise, physical head motion and person tracking still need observation.

On-device Apple Speech recognized “Hey Rob,” a one-sentence camera request and “stop listening” from streamed synthetic audio. In a separate test, real signed-in Astra recalled a synthetic name after reconnection. When asked to turn the camera left and right, Astra checked the native pan status and requested the left-right sweep. Isolated fixture tools declined the sweep and sent no hardware output.

In the preceding voice release on November 30, the signed development build was installed on the robot Mac and restarted under supervision. A status-only request in **Window → ChatGPT Copilot** with **Include Front Camera** off displayed **Robot capabilities · idle**. Astra reported that the camera and arm gateway were unavailable. The local robot service reported an inactive mission and no motion in progress. A second request ran the saved ghost-only pour rehearsal and returned **Pour preview · simulated**. Its moving-path checks failed, execution was unavailable, and the planner produced no motor output.

The installed voice update received fresh frames from the USB microphone with on-device recognition enabled. **Verify Group** succeeded inside the installed app. An isolated test fed a synthesized status question through Apple’s on-device recognition and the installed Cerebro code. Signed-in Astra read simulated camera and gateway status, and the speech synthesizer produced reply audio. An operator subsequently reported waking the installed app with “Hey Rob” and receiving a response. The compiled app’s isolated review tests accepted one matching final response and rejected stale answers, cancellations, timeouts and failed cues. Live spoken operation over motor noise and a physical pickup or pour still need verification.

In a separate two-turn test with a real signed-in Astra session and simulated robot tools, the first pickup request returned a moved can and no grasp. After the operator changed the instruction, Astra requested a new workspace search. The fixture returned one unverified candidate. Physical pickup, base motion and liquid transfer require separate hardware verification.

## Screenshot provenance

Guide edition 4 · November 30, 2026. The illustrations render Cerebro’s actual AppKit controls with synthetic commands and replies in an isolated fixture. No robot hardware, camera capture or external model was used to produce them.
