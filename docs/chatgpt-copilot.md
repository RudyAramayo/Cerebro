# ChatGPT Copilot

Send a command in Cerebro and read Astra’s reply in the same window. The development build uses GPT-6.2 Astra through a local Codex installation signed in to ChatGPT. Gemini Live and OpenAI Realtime are disabled, including configurations migrated from earlier builds.

## 1. Open the Copilot window

On the robot Mac, sign in to Codex with the ChatGPT account you intend to use. In Terminal, `codex login status` shows the current sign-in method. If sign-in is required, run `codex login` and complete the ChatGPT sign-in. The account must have access to Astra. The in-app connection requires ChatGPT sign-in.

Choose **Window → ChatGPT Copilot** in Cerebro. You can also choose **Cerebro → Settings… → Astra Copilot → Open Astra Copilot**.

![Astra Copilot settings explain ChatGPT sign-in, the camera option and the disabled Live providers. The Open Astra Copilot button opens the conversation.](images/chatgpt-copilot/settings.webp)

*The native Settings tab offers a second way to open the window.*

## 2. Send a command

Type **Which robot actions are available right now? Check status only.** in **Command**, then choose **Send to Astra** or press **Command-Return**. Your command leaves the Mac for the ChatGPT account used by Codex. Astra can ask Cerebro for current capabilities and use the result in its reply. A follow-up can refer to an earlier turn. Codex may also supply the user-wide instructions configured for that macOS account. Review those instructions for private material before using this connection.

![The Copilot window contains a typed status question, camera control and Send to Astra button.](images/chatgpt-copilot/command.webp)

*The first example asks for a status check and keeps the camera off.*

## 3. Use the result to choose an action

Read the native tool name and status before the model reply in the transcript. For example, **Arm routine · blocked** means Cerebro declined the request. For a can on the table, start with “Search the left workspace for a can.” The search can move the neck. Request recycling only when the orange bucket is the intended destination. A right-arm pickup ending in a short verification lift and hold requires an already authorized right-can campaign and empty jaws. For an object already aligned between the jaws, identify it explicitly in the grasp request.

A front-camera still can help Astra understand what “this” refers to. Check **Include Front Camera** for that turn before sending. The still goes to the signed-in model with the command. If fresh imagery is unavailable, check the camera or resend with the camera option off. The checkbox resets after the send.

![The transcript shows the Cerebro status Robot capabilities · unavailable, followed by the synthetic Copilot reply.](images/chatgpt-copilot/response.webp)

*This reply comes from a synthetic status fixture. A real robot session supplies its own tool results.*

A camera still identifies a possible object. Physical reachability, clearance and grasp need current evidence. Cerebro checks current sensing, controller ownership, position and approval requirements for the chosen routine. Astra receives the native status and available evidence. A workspace search can report which targets were seen or localized, candidate counts and whether the observations included depth. These results help Astra decide whether a new observation is needed. Reported acceptance begins a request. A successful physical pickup needs evidence that the object followed the gripper. A complete pour additionally needs evidence of the container’s position and actual liquid transfer.

Ask “Preview the can pour” for a ghost rehearsal using the saved example scene. This computes an offline modeled trajectory. Physical pouring still requires a separate commissioned workflow. When an operator has already authorized a social-roam session, the Copilot can report its status, pause or resume it, or request a bounded left or right turn. Base travel to an arbitrary location is outside these Copilot operations.

## 4. Review a proposed movement

Read the complete action in **Review robot action**. To proceed, send the displayed **Start filming now** notice to your designated robot Messages group. Return to the sheet and choose **Cue Sent — Request Action**. Cerebro speaks the cue and sends the request through the native routine after speech and microphone suppression finish. When a controller approval arrives after a delay, repeat the filming notice immediately before approving. The operator confirms the Messages send in this sheet. The operator must check delivery in Messages.

![The native Review robot action sheet shows an example single right-arm pickup proposal, filming notice and buttons for Robot Stop, Cue Sent — Request Action and Cancel.](images/chatgpt-copilot/proposal.webp)

*The example proposes a right-arm search, grasp and short verification lift. The fixture dismissed it with Cancel.*

Choose **Cancel** to decline the proposal, or **Robot Stop** to request Cerebro’s priority stop. A preview or status check can run without this movement sheet.

## 5. Stop a turn or recover a connection

Choose **Stop Turn** to cancel Astra’s turn. An interrupted command appears in the transcript. Use **Robot Stop** for an active robot operation. If the reply reports missing sign-in, a missing Codex executable or unavailable model access, resolve the stated issue first, then send a new status-only command. Review the current robot state before repeating a motion request.

![The real Copilot controls show a cancelled status request and a simulated failure to open ChatGPT desktop.](images/chatgpt-copilot/recovery.webp)

*A cancelled follow-up and a simulated missing desktop app. The status below the buttons identifies the desktop problem.*

## 6. Use the desktop assistant

For a computer task outside the in-app robot tools, type the task in **Command** and choose **Open ChatGPT**. Cerebro opens a fresh desktop draft populated with the current command text. Review it and send it inside the desktop app. The front-camera still and Copilot transcript stay out of this handoff. Desktop computer use requires the desktop app’s own tools and macOS permissions. If opening fails, verify that the desktop app is installed.

## Other input and billing

In the main robot window, **Send to ROB** also submits an operator message. Addressed speech uses locally recognized text. The dedicated Copilot window provides the optional front-camera attachment. Messages conversations use their own local inference. Background robot and show dialogue stays local. Each Copilot turn uses the account selected in Codex. Changing Cerebro’s routing stops its Live API calls. Existing Google project billing, credit purchases and other applications using those credentials are managed separately.

## Development verification

On November 30, the signed development build was installed on the robot Mac and restarted under supervision. A status-only request in **Window → ChatGPT Copilot** with **Include Front Camera** off displayed **Robot capabilities · idle**. Astra reported that the camera and arm gateway were unavailable. The local robot service reported an inactive mission and no motion in progress. A second request ran the saved ghost-only pour rehearsal and returned **Pour preview · simulated**. Its moving-path checks failed, execution was unavailable, and the planner produced no motor output.

In a separate two-turn test with a real signed-in Astra session and simulated robot tools, the first pickup request returned a moved can and no grasp. After the operator changed the instruction, Astra requested a new workspace search. The fixture returned one unverified candidate. Physical pickup, base motion and liquid transfer require separate hardware verification.

## Screenshot provenance

Guide edition 1 · November 30, 2026. The illustrations render Cerebro’s actual AppKit controls with synthetic commands and replies in an isolated fixture. No robot hardware, camera capture or external model was used to produce them.
