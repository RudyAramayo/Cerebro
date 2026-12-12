# ChatGPT Copilot

Address ROB by voice while Cerebro runs on the robot Mac. The Copilot window is optional. Start a question or instruction with **“Rob.”** Cerebro can [read weather and news aloud](#ask-for-weather-and-news-by-voice). For ordinary conversation and robot tasks, Astra receives your words and can choose an action within the robot’s current limits. The development build uses GPT-6.2 Astra through a local Codex installation signed in to ChatGPT. The optional [Gemini Live comparison](#compare-with-gemini-live) uses a separate Google API key. Astra handles the robot’s regular conversations and autonomous camera sessions.

## Start an autonomous camera session

The December 10, 2026 development build opens **ChatGPT Copilot** at launch. Under **Autonomous camera**, Cerebro can take the first turn. It sends a recent front-camera still to GPT-6.2 Astra through the signed-in Codex account, speaks a short observation or question, and listens for a reply. To measure one image before starting ongoing observations, see [Test one front-camera frame](#test-one-front-camera-frame).

1. **Choose the task and allocation.** In **% of remaining Codex credits**, enter a whole number from 1 to 100. A blank task tells Cerebro to observe and talk while stationary. Enter a task to let Astra propose supported native head, arm, gripper, torso or base operations. The motion readback, hardware interlocks and **Robot Stop** apply. Filming announcements are optional. Select **Start now** to begin. Ordinary manually initiated Copilot conversations remain available without an autonomous allocation.

![The native Autonomous camera controls show a task, a percentage field, Start now, Start next launch and End allocation.](images/chatgpt-copilot/credit-setup.webp)

*Enter your own percentage. The 2% allocation and card task are synthetic examples in the earlier development panel. The updated controls appear under Test one front-camera frame.*

2. **Schedule the next startup.** Choose **Start next launch** to reserve the task for one launch. The status confirms the schedule. **End allocation** cancels it. Cerebro consumes the schedule before connecting, so repeated launches cannot silently renew it.

![The scheduled state disables the task and percentage fields and enables End allocation.](images/chatgpt-copilot/credit-queued.webp)

*The confirmation appears after Start next launch. This isolated AppKit example uses a test preference domain.*

3. **Follow a turn.** The first admitted turn fixes the allocation at the chosen percentage of the reported balance. Cerebro checks the remaining account balance before each turn and reads Codex’s estimated thread cost afterward. It stops when the threshold is reached or there is less left than the previous turn cost. Codex bills completed work in arrears, so a single turn can exceed the selected percentage. The limit applies to Cerebro’s autonomous session and its Copilot follow-ups. Other apps have their own usage.

![The native meter displays estimated credits used, allocated credits and elapsed time from camera capture to the model’s final reply.](images/chatgpt-copilot/credit-meter.webp)

*This example uses a synthetic receipt and timing. On the robot, frame-to-reply time includes model reasoning and any tool review within the turn. Speech playback follows.*

4. **Respond or end the task.** Answer a spoken question during the listening window. Once the room is idle again, Cerebro checks for a changed local person count or view region and revisits a stable room at most once every 20 seconds. Each camera turn takes the newest available image, resizes it to at most 640 pixels on the long side, and allows one model turn in flight. Astra can stay quiet. **End allocation** ends the session and requests a hold. **Robot Stop** is available throughout.

5. **Recover an incomplete session.** If Codex cannot report a positive numeric balance, check the account signed in to Codex. If it cannot attribute usage, inspect Codex usage before starting again. If the status says the camera is waiting, follow [Recover a missing front-camera frame](#recover-a-missing-front-camera-frame). If standby ended that allocation, say **“Rob, cameras on”** and then choose **Start now**. If another robot operation owns the camera or body, the status identifies the wait.

![The native recovery state reports that Codex did not return a positive numeric credit balance.](images/chatgpt-copilot/credit-blocked.webp)

*The missing-balance state is simulated. A failed balance check stops the allocation before a camera turn is submitted.*

## Test one front-camera frame

1. **Set an allowance.** Open **Window → ChatGPT Copilot**. Under **Autonomous camera**, enter the largest percentage of your remaining Codex credits you want to allocate. For example, 5% of a hypothetical 200-credit balance gives the session a 10-credit allowance. Entering 5% spends zero credits. Finish any active turn or allocation before starting this test.

2. **Choose Test one frame.** Cerebro requests one fresh image from its front camera and asks Astra to describe one visible object in a short sentence. The test has no robot tools and submits at most one model turn. It ends after this sample.

![The percentage field shows 5 and the button row starts with Test one frame, followed by Start now.](images/chatgpt-copilot/one-frame-controls.webp)

*Choose Test one frame for a single observation. The 5% shown in this installed development build is the selected allowance.*

3. **Read the result.** The **Conversation** box shows Astra’s answer. When Codex supplies the turn’s estimate, **Autonomous camera** displays **One-frame test complete**, followed by **Estimated … credits** and **Frame to final reply … ms**. These values show the cost Codex attributed to that one turn and the elapsed time from the camera’s sensor timestamp to Astra’s final reply. This timing includes preparing and sharing the image and model response time. Time spent waiting before that frame was captured and time spent speaking afterward fall outside this measurement.

![One-frame test ended. Frame to final reply 9779 ms. Estimated credit usage unavailable.](images/chatgpt-copilot/one-frame-receipt.webp)

*The installed build received one Astra reply in 9.779 seconds on December 10, 2026. Codex supplied no attributable credit estimate to the app during that test.*

Codex reports attributable usage after a submitted turn. During ongoing autonomy, Cerebro checks the remaining allocation before starting another turn. The provider can report a cost above that amount for one completed turn. If the status reads **Estimated credit usage unavailable**, the elapsed time is still valid. A charge may appear in the account’s Codex usage. Check there before submitting another sample.

## Compare with Gemini Live

1. **Set up Google access.** From the Cerebro source checkout on the robot Mac, run `Scripts/set-gemini-api-key.sh` and enter your Google AI Studio API key at the secure Keychain prompt. Cerebro reads the key when you choose **Test Gemini Live**. An operator-managed launch can also supply `GEMINI_API_KEY` in the app’s environment.

2. **Choose Test Gemini Live.** Finish any Astra turn or allocation first. Cerebro establishes a Google Live session, then sends one fresh front-camera still and the same short visual question. It requests Gemini 4 Live first. If model setup fails, it can check Google’s model list for another supported Live model before sharing the image. It then closes the Live connection after the reply. The test sends no microphone input and has no robot tools. Select **Cancel Gemini test** to stop a test in progress.

![Test Gemini Live sits beside the label “One still to Google. Gemini API billing is separate.”](images/chatgpt-copilot/gemini-frame-controls.webp)

*Choose Test Gemini Live for a separate Google API request. This crop shows the installed comparison control.*

3. **Compare the receipts.** **Gemini test status** shows the model used. **Frame to first audio** measures when the first audio reached Cerebro. **Frame to complete turn** measures when Google finished the reply. Both start at the sensor exposure. Use the complete-turn value alongside Astra’s **Frame to final reply**. Each provider receives a separately captured frame. One sample per provider measures that run.

4. **If setup fails, read the status.** In the December 10 check, the Google project listed Gemini 4 Live and four other supported models. The Live server closed during setup with code 1011. The app produced no Gemini audio, complete-turn time or usage receipt. Once the provider accepts setup, choose **Test Gemini Live** again for a fresh comparison.

![Gemini reports an internal Live server error during setup, with WebSocket close 1011 after a successful upgrade.](images/chatgpt-copilot/gemini-live-setup-result.webp)

*December 10, 2026, robot Mac. Google listed five Live models for the configured key. Session setup ended with code 1011, including on the last model tried. Cerebro had not sent the image.*

Google meters the request under the Gemini project’s API plan. The Codex percentage applies to Astra. Gemini can report input, output and total tokens. Google’s paid rate varies by model and by text, images or audio, so a mixed token total alone cannot establish a dollar charge. Check the Google project’s usage and billing for that amount. [Google model pricing](https://aistudio.google.com/docs/models/gemini-4-live#pricing).

## Recover a missing front-camera frame

Copilot uses the robot’s front-facing Luxonis camera for visual questions and autonomous camera turns. The arms and Insta360 panorama can stay off.

1. **Try one visual question.** In **Window → ChatGPT Copilot**, type a question about something currently in front of the robot, select **Include Front Camera**, then choose **Send to Astra**. This sends one fresh color image and the question to the ChatGPT account used by Codex. The checkbox clears after each send.

![The Command field and Include Front Camera checkbox in the installed Copilot window.](images/chatgpt-copilot/attach-front-camera.webp)

*Type the question first, then select Include Front Camera for this turn. This crop shows the controls on the robot Mac.*

2. **Give the front stream time to start.** Copilot uses a fresh frame immediately when one is ready. While the stream starts or the image encoder is busy, Copilot waits up to eight seconds for another frame. Each image must still be at most 1.2 seconds old when shared.

3. **Read the camera status.** If the status says **No live front-camera frame arrived**, check the front camera’s power and USB connection. Open **Camera Capture** from Cerebro’s main window and look for a changing preview. If the Luxonis stream was working and stops, the December 11 development build restarts its front-camera helper after 12 seconds without another frame. A changing preview confirms recovery. Camera standby keeps capture off. A typed request that ended without an image can be sent again with **Include Front Camera** selected. If a spoken visual question cannot get a frame, Copilot can explain the camera problem by voice.

4. **Check your autonomous allocation.** An active allocation can show **Waiting for a fresh front-camera frame** as the stream starts, or **Waiting for the front camera** with a capture error. Leave it running. A failed capture before submission uses no model turn. Cerebro keeps the allocation and its recorded spend, then retries after a two-second pause when a fresh image is available. To cancel, select **End allocation**. Putting cameras in standby ends the allocation. To resume after standby, say **“Rob, cameras on,”** check the percentage, then choose **Start now**.

![Earlier Copilot status reading “A fresh front camera frame was unavailable. You can continue by voice.”](images/chatgpt-copilot/front-frame-earlier-message.webp)

*This was the entire message in the earlier December 10 build on the robot Mac. Voice and typed conversation remain available while the camera recovers.*

## 1. Set up the robot Mac

On the robot Mac, sign in to Codex with the ChatGPT account you intend to use. In Terminal, `codex login status` shows the current sign-in method. If sign-in is required, run `codex login` and complete the ChatGPT sign-in. The account must have access to Astra.

Choose **Open Astra Copilot** or **Window → ChatGPT Copilot** to see the current voice state and typed conversation. The main window’s **Main AI** transcript shows spoken requests and replies. [Read a complete Main AI reply](#read-a-complete-main-ai-reply). You can give commands without using the window.

### Read a complete Main AI reply

1. In Cerebro’s main window, find **Main AI** to the left of **Text Messages**. To read a previous exchange, scroll inside **Main AI**. To start a new one, type in the field at the bottom and choose **Send to ROB** or press **Command-Return**.

![The Main AI message field contains a question about a walk in the park beside the Send to ROB button.](images/chatgpt-copilot/main-ai-message.webp)

*Choose Send to ROB after typing your question. This example uses a synthetic conversation.*

2. Find **ROB AI** above the purple reply. Drag the divider between **Main AI** and **Text Messages** to change the reading width. Each line wraps to the space available. If the reply is taller than the visible transcript, scroll inside it to read the last sentence. In this example it ends with **“Before you leave, check when the park gates close.”**

![The ROB AI bubble wraps the park checklist and includes the full sentence about checking when the park gates close.](images/chatgpt-copilot/main-ai-reply.webp)

*The final sentence fits inside the purple bubble even with Main AI at its narrowest supported width.*

3. If an older build cuts a sentence off at the bubble’s edge, open the updated Cerebro development build and find the same reply in **Main AI**. Existing replies still in the conversation history pick up the corrected layout when reopened.

![In the earlier build, the purple bubble cuts through the word “pocket” and hides the final sentence.](images/chatgpt-copilot/main-ai-earlier-clipping.webp)

*Earlier development build, same synthetic reply. The bubble ends in the middle of the fourth bullet.*

### Check privacy access after reinstalling

1. **Open the installed copy.** Quit Cerebro and open **Applications → Cerebro** on the robot Mac. For a development reinstall, the installer checks the app identifier, signature and compatibility with the previous build before replacement. If it reports incompatible signing identities, keep using the previous installation and give the error to the person supplying the update. macOS manages consent separately for each service.

2. **Check the feature you use.** From the Cerebro checkout in Terminal, run `python3 Scripts/cerebroctl.py privacy.status`. The read-only report identifies the running app and lists microphone, speech recognition, camera, Accessibility, screen capture and Messages inbox access. An enabled bridge also reports its state and Messages Automation status. Compare `result.bundle_path` with the copy you opened and read `result.permissions`. A readable inbox reports `readable`; a disabled bridge reports `bridge_disabled`. A `pending` result can be checked again. The report returns no message text and opens no permission prompt. For voice, use [Set up voice input on this Mac](#set-up-voice-input-on-this-mac). For remote desktop mouse and keyboard control, use **System Settings → Privacy & Security → Accessibility → Cerebro**. Screen capture applies to viewing that desktop.

![Sample privacy report shows readable Messages inbox, allowed microphone and speech recognition, and unavailable remote desktop permissions.](images/chatgpt-copilot/messages-privacy-report.webp)

*This terminal excerpt shows the permissions section from the actual command with simulated values. The inbox check runs only when the bridge is enabled.*

3. **For Messages replies,** confirm Messages is signed in to the same macOS login. On the first enabled launch or after you re-enable the bridge, Cerebro can open Messages once in the background. If you later quit Messages, reopen it to resume the bridge. In **Cerebro → Settings… → Messages**, choose **Open Full Disk Access Settings** if the bridge reports it cannot read the inbox. Enable the installed Cerebro app and reopen it after granting access. **Request Messages Automation Access** checks permission to send through Messages and can show Apple’s consent prompt. If access was denied, choose **Open Automation Settings** and enable **Cerebro → Messages**, then check again. [Apple’s guide to Full Disk Access](https://support.apple.com/en-us/149699).

![The Messages settings permissions box offers Open Full Disk Access Settings, Open Automation Settings and Request Messages Automation Access.](images/chatgpt-copilot/messages-privacy-controls.webp)

*Use the Messages request button for replies. This is the native permissions panel rendered in isolation.*

4. **Distinguish waiting from a missing grant.** Open **Window → Service Status…**, find **Messages AI Bridge** under **Connections**, and expand its disclosure arrow. At launch the card shows **Working** while an enabled bridge checks Automation in the background. If macOS takes longer than five seconds, the card shows **Degraded** and the bridge checks again after 10, 20, 40 and then 60 seconds between attempts. The expanded card gives the next retry delay. A closed Messages app can also leave the check waiting with an unknown decision. **Unavailable** with a message about Automation directs you to the permission controls above.

![The expanded Messages AI Bridge card shows Degraded and explains that macOS has yet to return a decision.](images/chatgpt-copilot/messages-privacy-waiting.webp)

*This simulated timeout shows the delay before Cerebro checks again.*

![The Messages AI Bridge card shows Unavailable and explains that returning replies requires Automation permission.](images/chatgpt-copilot/messages-privacy-denied.webp)

*When the permission check calls for action, use the controls in Settings → Messages. This is an isolated service-card example.*

5. **Verify the result.** The expanded card shows **Healthy** when the bridge is listening. To test replies, have an approved sender send a new, ordinary text in an existing one-to-one chat. Check that the reply appears there. If the bridge reports a delivery error, expand the card and read **Last delivery error**.

![The Messages AI Bridge card shows Healthy and says it is listening for approved one-to-one conversations.](images/chatgpt-copilot/messages-privacy-ready.webp)

*Healthy confirms the bridge is listening. This example uses a simulated state. To verify delivery, check a reply in the intended conversation.*

### Choose filming announcements

1. Open **Cerebro → Settings… → Astra Copilot**. **Announce filming before motion** starts off, including on Macs with a saved filming group. Leave it cleared for quiet Copilot movements. The Mac remembers the setting.

![Astra Copilot settings show the Announce filming before motion checkbox cleared and the filming group controls disabled.](images/chatgpt-copilot/settings.webp)

*The default setting skips the spoken filming cue and group message. This isolated settings panel uses an empty group field.*

2. To hear and send a filming notice before a Copilot movement, select **Announce filming before motion**. Enter the exact name of an existing iMessage group with at least two participants in **Filming group** and choose **Verify Group**. With a verified destination, Cerebro sends the movement notice to that group and speaks it aloud before dispatch.

![Announce filming before motion is selected. The Filming group field contains Workshop Demo and the panel confirms verification.](images/chatgpt-copilot/filming-group-opt-in.webp)

*With announcements enabled, the operator can verify the group. This isolated example uses a synthetic group and simulated verification.*

3. If verification fails, check the group name and **System Settings → Privacy & Security → Automation → Cerebro → Messages**. Clear **Announce filming before motion** to turn off both notices. Spoken movement approval, hardware checks and **Robot Stop** still apply.

![With announcements on, group verification reports a problem with the group name or Messages Automation permission.](images/chatgpt-copilot/filming-group-unavailable.webp)

*If verification fails, check the exact group name and the Mac’s Messages Automation permission. This isolated example simulates a failed check.*

## Set up voice input on this Mac

1. Open **Window → ChatGPT Copilot**. Under **Voice commands**, select **Set Up Voice Input**. Start here if Cerebro is missing from the Speech Recognition list in System Settings.

When the Messages AI Bridge is enabled, Cerebro checks permission to control Messages in the background at launch. You can open **Window → ChatGPT Copilot** and choose **Set Up Voice Input** while the bridge waits. The bridge starts reading and replying to messages after its own access checks succeed. Speech Recognition and Messages Automation have separate controls.

![The Voice commands section in ChatGPT Copilot includes the Set Up Voice Input button for requesting speech access.](images/chatgpt-copilot/speech-permission.webp)

*Select Set Up Voice Input in Cerebro. This capture shows the native development panel with a simulated permission state.*

2. If macOS asks whether Cerebro may use speech recognition, approve the request to enable spoken commands. Return to Copilot and say **“Hey Rob.”** Cerebro answers **“Listening”** when it hears the wake phrase.
3. If macOS declines the request, open **System Settings → Privacy & Security → Speech Recognition**. If there is a **Cerebro** switch, turn it on and return to Copilot. If Cerebro is missing, reopen **Cerebro** from **Applications** and choose **Set Up Voice Input** again. If the request still fails, record the message under **Voice commands** for support. A restriction may require help from the Mac’s administrator. The **Command** field accepts typed requests while speech input is unavailable.

![After a simulated denial, Voice commands displays the macOS Speech Recognition settings path and the steps for a missing Cerebro entry.](images/chatgpt-copilot/speech-request-result.webp)

*This isolated AppKit example shows the response when macOS returns denied. The button remains available to retry.*

On one robot Mac, **Set Up Voice Input** immediately returned denied and the Speech Recognition list was empty. Support confirmed that macOS could not read a saved **Allow** decision for Cerebro. After the operator signed out of macOS and signed back in, **Cerebro** reappeared in **System Settings → Privacy & Security → Speech Recognition** with its existing switch on. After **Set Up Voice Input** was selected in the installed development build, Copilot displayed **Ready for “Hey Rob.”** Three live checks confirmed that the on-device recognizer was available and its active speech request was receiving fresh microphone audio. If support confirms the same failure on your Mac, save your work, sign out and sign back in, then check for the **Cerebro** switch. Reopen **Cerebro** from **Applications** and select **Set Up Voice Input**.

![The macOS Speech Recognition list contains a Cerebro row with its switch on.](images/chatgpt-copilot/speech-access-after-login.jpg)

*The Cerebro switch was on after the operator signed back in on December 10, 2026. This crop comes from System Settings on the robot Mac.*

## 2. Wake ROB and keep talking

For a forecast or publisher headlines, see [Ask for weather and news by voice](#ask-for-weather-and-news-by-voice). To have ROB notice a visitor first, see [Greet people and turn toward them](#greet-people-and-turn-toward-them).

1. Start with **“Rob”** and ask your question or give an instruction in the same sentence, for example **“Rob, tell me a story”** or **“Rob, what can you do?”** You can also say **“Rob”** on its own, wait for **“Listening,”** then give the request. **“Hey Rob”** still works. In standby, a mention in **“I asked Rob”** or a name such as **“Robert”** leaves the conversation closed. Head attention can begin with your next request. [If ROB misses your follow-up](#if-rob-misses-your-follow-up), check the voice status.
2. After Cerebro answers, continue in your own words. You can say **“Say hello to Sam”**, **“Look over here,”** or **“What color is the card I’m holding?”** You can leave the Copilot window closed.
3. Say **“stop listening”** or **“end conversation”** to close dialogue and end room attention. The Mac stays awake. An open conversation also returns to standby after 45 seconds without a new request. The timer pauses while Astra works and speaks. Say **“Rob”** to start again, or [ask another question during a visit](#ask-another-question-during-a-visit). **“ROB stop”** requests an immediate robot hold. If the speech recognizer hears only **“stop”** first, Cerebro also requests a hold and ends the conversation. For a conversation-only close, say **“end conversation.”** To put the Mac to sleep, use the spoken power command below.

![The Voice commands area shows that the open conversation is listening for a request.](images/chatgpt-copilot/command.webp)

*After “Listening,” the optional Copilot window shows this state. For a two-part sleep request, say “go to sleep” now. This is an isolated AppKit example.*

![Voice commands reports that the conversation closed and prompts the operator to say Rob to begin again.](images/chatgpt-copilot/conversation-closed.webp)

*After the conversation closes, start the next request with “Rob.”*

If **Voice commands** shows **Waiting for local microphone input**, check the selected microphone and its input level in **System Settings → Sound → Input**. Check **System Settings → Privacy & Security → Microphone** for microphone access. For speech access, follow **Set up voice input on this Mac** above. Then say **“Hey Rob”** again. Apple recognizes speech on the Mac. General conversation requests go to the ChatGPT account used by Codex. Spoken weather and news lookups use the providers described below. Cerebro handles wake, stop and power commands locally. Nearby voices can be heard during an open conversation. For actions that require approval, Cerebro accepts a fresh final microphone transcript containing the spoken challenge. It does not authenticate the speaker.

### Ask for weather and news by voice

1. **Ask for the weather.** Say **“Rob, what’s the weather?”** When ROB asks which city or postal code to use, answer with your place. Say **“Pasadena California”** as you would in conversation. You can also give the city and state in one request, such as **“Rob, what’s the weather in Pasadena California?”** **Window → ChatGPT Copilot → Voice commands** shows the reply. The main window’s **Main AI** transcript shows the accepted words.

![Voice commands asks which city or postal code to use for the weather.](images/chatgpt-copilot/spoken-info-city.webp)

*When ROB asks for a place, say the city or postal code as your next reply.*

2. **Listen for the location.** ROB reads the place and the forecast returned by Open-Meteo. For **“our location,”** supply a city or postal code. If several cities share a name, add the state or country. Cerebro matches those words against the provider’s location and uses its coordinates for the forecast. Listen for the place ROB names before using the forecast. Saying **“end conversation”** clears a pending location question.

![Voice commands shows sample current conditions and two dated forecast entries for Pasadena.](images/chatgpt-copilot/spoken-info-weather.webp)

*This example uses synthetic Pasadena weather data. ROB names the resolved city, state and country before reading the temperatures and forecast dates.*

3. **Ask for headlines.** Say **“Rob, give me three BBC headlines.”** The news service fetches the selected publisher’s feed, and ROB reads the publisher and available titles. Spoken weather and news lookups need an internet connection and use no model credits. The **Command** field still sends typed requests to Astra.

![Voice commands shows a sample headline prefixed with BBC News.](images/chatgpt-copilot/spoken-info-news.webp)

*ROB names the publisher when he reads a headline. This fixture contains an invented headline.*

4. **If the lookup fails,** listen to ROB’s explanation or read **Voice commands**. If the place could not be found, ask again with the city and state or country, or use a postal code. If the provider is unavailable, retry later. If no words appeared in **Main AI**, [check the silent voice request](#check-a-silent-voice-request).

![Voice commands explains that the weather location could not be matched.](images/chatgpt-copilot/spoken-info-location.webp)

*This synthetic example shows the response to an unrecognized place. Ask again using the city and region or a postal code.*

![Voice commands says the weather provider returned HTTP status 503.](images/chatgpt-copilot/spoken-info-error.webp)

*This simulated provider outage shows where ROB explains a failed lookup.*

### Greet people and turn toward them

1. **Enable the greeting.** Open **Window → ChatGPT Copilot**. Under **Voice commands**, select **Greet people on sight**. The checkbox starts off and remembers your choice. Clear it to silence arrival greetings.

![Voice commands shows Set Up Voice Input and an unchecked Greet people on sight checkbox.](images/chatgpt-copilot/social-greeting-control.webp)

*Select Greet people on sight to enable a local greeting. This native panel shows the default setting.*

2. **Try a visit.** With the front camera awake and **End allocation** disabled, step into view for about two seconds. ROB says **“Hello!”** once per visit. Local body detection and speech run on the Mac. This greeting needs no face enrollment, image upload or AI credits. When ROB finishes, [answer his greeting](#answer-a-visitor-greeting) or start a new request with **“Rob.”**

![Greet people on sight is checked. Voice commands says Greeted someone in view. Listening for a reply.](images/chatgpt-copilot/social-greeting-spoken.webp)

*After ROB says hello, this status shows where to answer him. This native panel shows a simulated visit.*

   If ROB stays quiet, open **Camera Capture** and check that the front view changes. Let any current speech, motion or autonomous camera session finish. To try a second arrival, give the camera ten continuous seconds with nobody in view and allow at least one minute between greetings. A lost camera feed does not count as an empty room.

3. **Restore the neck pose.** With the neck powered and its path clear, open **Settings → Arms** and select **Run saved neck startup sequence after connecting**. It takes effect at launch or Maestro reconnect. To run the saved sequence on an already connected robot, open **Servos → Open Servo Control…** and choose **Run Startup**. Allow the clearance, centering and final pose to settle. The **Commanded P / L / U** values record the targets sent. Watch the head or compare fresh front views to check physical movement.

![Arms and motion shows Run saved neck startup sequence after connecting checked, with its explanation below.](images/chatgpt-copilot/social-neck-startup.webp)

*This example enables the saved three-phase startup for the next Maestro connection.*

4. **Turn toward people.** Open **Servos → Torso Servo Controls…**. In the **Head** panel select **Head Tracking**. Cerebro remembers this choice when the panel is closed and across launches. Step to one side within the front camera's view. ROB uses visual observations and the active neck limits to center a person. A centered person may need no adjustment. If **Servo Control** says **Commanded neck pose unknown**, check the Maestro connection and the saved startup sequence before retrying. Clear **Head Tracking** to stop automatic visual centering.

![The Head panel has a checked Head Tracking box beneath three servo sliders.](images/chatgpt-copilot/social-head-tracking.webp)

*Select Head Tracking to let ROB center visible people. The slider positions in this storyboard fixture are illustrative.*

In a December 11 workshop check, a single pan command shifted 57 stationary background features by a median of 52 pixels across the 640-pixel front image. This verified physical pan for that command.

### Answer a visitor greeting

1. **Answer in your own words.** Wait for ROB’s **“Hello!”** to finish. When the microphone resumes, anyone within earshot has ten seconds to give a first reply without saying ROB’s name. Ask **“What’s the weather?”** and ROB asks for your city or postal code. You can answer **“Pasadena California.”**

![With Greet people on sight checked, Voice commands asks which city or postal code to use for the weather.](images/chatgpt-copilot/social-greeting-weather.webp)

*A visitor who asks for the weather immediately gets a location question. This native panel shows a simulated request.*

2. **If you say hello back,** ROB replies **“Hi! How can I help?”** once. **“Hello,” “Hi,”** and **“Hey there”** work. Both sides of this greeting exchange run locally and use no model credits.

![Voice commands shows the local reply Hi! How can I help?](images/chatgpt-copilot/social-greeting-reply.webp)

*This isolated Copilot panel shows what ROB says when a visitor answers his greeting.*

3. **Keep talking after his reply.** When **Voice commands** displays **Listening for your next request**, you can say **“What’s the weather in Pasadena California?”** An open conversation accepts follow-ups for 45 seconds after ROB finishes speaking. During a visitor exchange, general replies without his name use the on-device text model. Spoken weather and news use their online providers. A visitor turn sends no camera image, uses no Astra credits and requests no motion. Addressing ROB by name can start a regular Astra turn. Movement requests follow the [spoken approval and hardware checks](#4-approve-a-task-movement).

![Greet people on sight is checked. Voice commands says Listening for your next request.](images/chatgpt-copilot/social-greeting-followup.webp)

*When this status appears, ask a question in your own words. This is a simulated listening state.*

4. **If ROB stays quiet**, open **Window → ChatGPT Copilot** and look under **Voice commands**. During the same visit, you can [ask another question after a pause](#ask-another-question-during-a-visit). You can also say **“Rob, what’s the weather?”** in one sentence. If there is still no accepted request in **Main AI**, [check the microphone and recognition status](#check-a-silent-voice-request).

### Ask another question during a visit

1. In **Window → ChatGPT Copilot → Voice commands**, turn on **Greet people on sight** and wait for ROB to say **“Hello!”** If you miss the first ten seconds, or the conversation pauses after 45 seconds of silence, stay in view of the front camera and ask a question in your own words. Try **“Why are clouds white?”** When a conversation pauses during a visit, look for **Conversation paused. You can still ask a question while in view.**

![Voice commands shows Greet people on sight selected and says the conversation is paused and you can still ask a question while in view.](images/chatgpt-copilot/visitor-questions-paused.webp)

*After a pause, a visitor can start with a question. This native panel shows a simulated visit.*

2. Anyone in the group can ask. The camera checks whether someone is still present. ROB does not identify who spoke. An accepted conversational turn while someone is in view starts another five-minute interval. A question can resume the exchange during that interval. After five quiet minutes, start with **“Rob”** again. **“End conversation”** closes the visit explicitly.

![The Main AI transcript shows “What’s the weather?” and ROB asking for a city or postal code.](images/chatgpt-copilot/visitor-questions-weather.webp)

*Check the blue bubble for the words ROB accepted and the purple bubble for his answer. This example uses a synthetic question and the weather service’s location prompt.*

3. If ROB heard the question but you missed the answer, look in **Main AI**. When the speaker is busy or the microphone is still picking up someone’s words, Cerebro holds the existing answer for up to 45 seconds. If it still cannot speak, **Voice commands** points you to the transcript. A new addressed turn supersedes an old reply. [Read a complete Main AI reply](#read-a-complete-main-ai-reply).

![Voice commands says the speaker was busy and directs you to the conversation window for the reply.](images/chatgpt-copilot/visitor-questions-speaker.webp)

*This example shows the status when ROB already has an answer and cannot play it. Read it in Main AI.*

### If ROB misses your follow-up

1. In **Window → ChatGPT Copilot**, say **“Rob”** or **“Hey Rob.”** Wait for **“Listening”** to finish, then ask your question. The 45-second listening period begins when the acknowledgement finishes and the microphone is ready. If the speaker or microphone stays busy for three seconds, **Voice commands** asks you to say **“Rob”** again. You can also give his name and your question together. Check **Main AI** for the words Cerebro accepted.

![Voice commands says the speaker was busy and asks the operator to say Rob again.](images/chatgpt-copilot/visitor-questions-wake.webp)

*If ROB could not say “Listening,” wait for a quiet moment and say his name again. This native panel shows a simulated busy speaker.*

2. If 45 seconds pass without an accepted first request, **Voice commands** shows a retry. When voice is ready and idle, ROB says the retry once. It stays quiet if you are already speaking or the conversation has had a reply. Say **“Rob, look over at me”** in one sentence. If the microphone wasn’t ready, select **Set Up Voice Input**. If the status says input was interrupted, let recognition restart, then repeat the whole sentence.

![Voice commands says the request was missed and suggests saying Rob and the request together.](images/chatgpt-copilot/voice-missed-followup.webp)

*The missed first request appears here after the listening window closes. This native Copilot panel shows a simulated timeout.*

3. If your words appear but the head stays still, check ROB’s reply. Camera attention needs fresh front-camera observations and a known, active neck pose. Open **Camera Capture** and check for a changing front view. ROB can hold its gaze when the view contains several people or the head location is uncertain.

![The synthetic microphone recovery state shows Waiting for local microphone input in the Voice commands area.](images/chatgpt-copilot/microphone.webp)

*This status appears when Cerebro is waiting for fresh microphone input after a spoken reply.*

To type instead, enter the request in **Command** and choose **Send to Astra** or press **Command-Return**. Codex may supply the user-wide instructions configured for that macOS account. Review those instructions for private material before using this connection.

### Ask a question in one sentence

1. Say **“Rob, why is the sky blue?”** in one sentence. In the main Cerebro window, look under **Main AI** for the words ROB accepted. For the current processing state, open **Window → ChatGPT Copilot** and look under **Voice commands**. A finalized general question normally goes to the signed-in Astra session.

![Voice commands reads “Spoken command received. Astra is responding.”](images/chatgpt-copilot/spoken-question-accepted.webp)

*Voice commands shows when a finalized general question has reached Astra. This native panel uses a simulated turn.*

2. If Apple Speech hears a complete question but fails to finalize it, **Voice commands** can show **Answering the recovered question on this Mac.** ROB sends the settled words to the local text model. After ROB says **“Hello!”**, stay in view and try **“Why is the sky blue?”** With **Greet people on sight** enabled, ROB can recover this question without his name during the same visit, for up to five minutes after his greeting or the last accepted question. This recovery requires a recent person detection and uses no camera upload, paid model or robot action.

![Voice commands reads “Answering the recovered question on this Mac.”](images/chatgpt-copilot/spoken-question-recovered.webp)

*Cerebro can answer a settled informational question locally if Apple Speech fails to finalize it. This native panel shows the recovery status.*

3. If ROB hears his name and only part of a question, he can say **“I heard my name. Please repeat my name and the whole question.”** Say **“Rob, why is the sky blue?”** again. An incomplete reply without his name can leave **Main AI** unchanged.

![Voice commands shows the request to repeat ROB’s name and the whole question.](images/chatgpt-copilot/spoken-question-clarify.webp)

*Repeat the complete sentence after this cue. The native Voice commands panel shows a simulated, incomplete named request.*

4. Read the answer under **ROB AI**. If the speaker is busy, ROB can wait up to 45 seconds to read the prepared answer. When **Voice commands** says **The speaker was busy. Check the conversation window for the reply.**, the answer is available in **Main AI**.

![Main AI shows a complete question about the blue sky and a reply about how air scatters light.](images/chatgpt-copilot/spoken-question-answer.webp)

*Read the accepted question under YOU and the answer under ROB AI. This is a synthetic exchange rendered in Main AI.*

5. To diagnose silence, [check the microphone and recognition status](#check-a-silent-voice-request) before and after speaking. In `copilotVoiceInput`, compare `asr_submitted_ms` (audio sent to Apple Speech for this request) with `asr_processed_ms` (duration Apple reports processing). `asr_decoder_activity_age_ms` is the time since Apple last reported activity, with −1 before its first callback. `asr_stalled_decoder_repairs` counts automatic restarts for stalled decoding.

 `asr_recovered_question_count` counts questions admitted through local recovery. `asr_last_question_recovery_reason` describes the latest recovery. Read `asr_last_question_recovery_scope` for `named` or `visitor`. When a question goes unanswered, `asr_last_endpoint_decision` can distinguish a closed visitor window (`no_visitor_window`) from an incomplete or unaddressed phrase (`unaddressed_or_incomplete`). `answer_sequence` increments when a conversational answer enters the speaker queue. For the same sequence, `answer_state` changes from `queued` to `finished` or `cancelled`. These values reset when Cerebro restarts.

![The status excerpt shows 13,500 milliseconds submitted, 12,500 processed, a recovered visitor question and a finished answer.](images/chatgpt-copilot/spoken-question-diagnostics.webp)

*This status command used simulated values. Finished means macOS reported that synthesis completed. Someone in the room can confirm what they heard.*

### Check a silent voice request

For a complete spoken question, [compare what ROB heard, answered and played](#ask-a-question-in-one-sentence).

1. **Check the app first.** Open **Window → ChatGPT Copilot** and read **Voice commands**. When ROB is quiet, say **“Rob, what’s the weather?”** Check **Main AI** in the main window for the accepted request. If it is missing, check the microphone and recognition separately.

2. **Compare two status readings.** In Terminal on the robot Mac, from the Cerebro checkout, run `python3 Scripts/cerebro-agent.py status | jq .copilotVoiceInput` before and immediately after speaking. This read-only status contains levels, event ages and classifications. It omits the recorded sound and the words people said. Ages are milliseconds, and −1 means the event has not occurred since launch. A fresh microphone buffer gives a numeric `tap_rms_dbfs`; a missing or stale level shows `null`. If `tap_last_signal_age_ms` stays old, check the selected device and input level in **System Settings → Sound → Input**. The signal clock restarts when any channel reaches −45 dBFS.

![Status excerpt shows recent microphone frames, a signal 15 milliseconds ago and a level of −32 dBFS.](images/chatgpt-copilot/voice-status-mic.webp)

*This synthetic microphone reading crossed the signal threshold. Background sound can do that too.*

3. **Look for a final result.** Compare `asr_last_partial_age_ms` and `asr_last_final_age_ms` with the time you spoke. Cerebro gives an unfinished phrase a little longer while sound continues. Only a final result goes to the request handler. A recent `asr_last_final_kind` of `starts_with_name` means the recognizer heard a wake phrase at the beginning. `asr_last_addressed_final_age_ms` tracks that event even if a later result replaces it. In standby, `no_leading_name` means the recognized phrase would leave ROB waiting. Try saying **“Rob”** on its own and listen for **“Listening.”**

![Status excerpt shows a final result 320 milliseconds ago, classified no_leading_name, and no addressed final since launch.](images/chatgpt-copilot/voice-status-recognition.webp)

*In this synthetic example Apple returned a final result. In standby these opening words would keep the conversation closed.*

4. **Check for an interruption.** A final kind of `none` means no final has arrived. `during_output` means it overlapped ROB’s own speech or the brief interval afterward. Wait for the reply to finish. The top-level `copilotMicrophoneReady` in the full `status` output shows when normal conversation can resume. If microphone levels change but recognition stays silent, compare `asr_last_error_age_ms` with the attempt. Give support the error domain and code if the times match. The latest recognition events survive a recognizer restart and clear when Cerebro quits.

### Save camera power or put the Mac to sleep

Give these commands aloud at the robot microphone. Start with **“Rob”** or **“Hey Rob”** and give the power command in the same utterance. For Mac sleep, you can also wake ROB first and give the sleep command after its listening cue. Cerebro handles these requests on the Mac. The command and the current camera picture stay out of the Astra turn. If a hologram recorder has exclusive use of the microphone, give the command after microphone input returns.

1. **Keep talking with cameras off.** Say **“Rob, cameras off.”** The Mac and local microphone stay available. Continue with an ordinary follow-up during the open listening window, without repeating the wake phrase. Address ROB again for a power command. ROB reports **“Cameras are off. I’m still listening.”** once its capture services confirm shutdown. Cerebro stops front and belly camera capture, closes its OAK/DepthAI capture helpers and AVFoundation fallback sessions, and requests confirmation that any Insta360 network preview it owns has ended. A disconnected 360 camera with no active Cerebro session does not need to acknowledge the request. With capture suspended, visual questions have no current picture.

![The Voice commands area shows the example camera-off result.](images/chatgpt-copilot/cameras-off.webp)

*The native status area shows the result of camera suspension. This example uses simulated devices.*

2. **Put the robot Mac to sleep.** Say **“Hey Rob, go to sleep”** in one breath. Or say **“Hey Rob,”** let **“Listening”** finish, then say **“go to sleep”** as your next utterance within ten seconds. Cerebro accepts *go to* or *goto* in the transcript, including punctuation after the name. If you speak other words first or wait longer, say the whole phrase **“Rob, go to sleep.”** Outside that first reply, **“go to sleep”** by itself closes the conversation and leaves the Mac awake.

   Once Cerebro accepts a power command for sleep, it closes the conversation, finishes active training and footage recordings, and waits for camera shutdown. An active voxel movie is saved in a new **Hologram-…** folder under **Movies → ROB Recordings** when possible. It says **“Cameras are off. Putting the Mac to sleep.”** before asking macOS to sleep. The cue is audible evidence that camera shutdown completed. If you only hear **“Listening”** and the Mac stays awake, repeat **“Hey Rob, go to sleep”** as one request. The macOS response records whether the system accepted that request.

![The Voice commands area shows an example local Mac sleep request.](images/chatgpt-copilot/sleep-request.webp)

*For either spoken form, this is the cue after camera shutdown and before the request to macOS. The native panel is shown with a simulated status.*

3. **Wake and restore video when needed.** Wake the Mac using its normal wake control. A sleeping Mac cannot hear a wake phrase. After macOS is awake, **“Hey Rob”** opens voice conversation and leaves the cameras suspended. Say **“Rob, cameras on”** when you want Cerebro to resume its configured cameras. Allow time for cameras and helpers to reopen and produce a fresh frame before asking about the view.

![The Voice commands area shows an example request to resume cameras.](images/chatgpt-copilot/cameras-on.webp)

*The camera restore request allows capture to resume. A fresh front-camera image confirms that a view is available.*

4. **Read an incomplete power request.** If a recording cannot finish saving or a camera does not confirm standby, Cerebro reports the reason and keeps the Mac awake. Check the affected recording or camera before repeating the command. If a hologram export panel is already open, finish or dismiss that export and give the power command again. A request made while the robot is moving, settling or may hold a can can stop the active task and defer Mac sleep. Ask again once the robot is idle and any payload is safe. A new addressed request or priority stop can cancel a pending sleep before Cerebro hands it to macOS. If macOS declines sleep after camera shutdown, the cameras stay off.

![The Voice commands area gives the reason the example power request could not complete.](images/chatgpt-copilot/sleep-busy.webp)

*This is a simulated incomplete request. Read the local result before assuming the cameras are off or the Mac is asleep.*

To check a particular attempt after wake, use the read-only local agent status from the Cerebro checkout, `python3 Scripts/cerebro-agent.py status`. **cameraPowerStatus** reports current state, such as **“The Mac is awake. Camera standby is on.”** **lastCameraPowerOperation** gives the latest operation ID, command, status and its start and update times in Unix seconds. Match that operation to the time you spoke. A prior sleep receipt belongs to the earlier request.

Camera suspension persists across Mac wake and Cerebro relaunch. USB ports and externally powered cameras can continue supplying power when Cerebro releases capture. The Insta360 camera may stay powered independently. These commands control Cerebro’s use of the devices. Verify the device’s own power control when electrical isolation or prevention of USB wake is required.

### What ROB recalls after relaunch

The bundled **Cerebro-Copilot.md** profile tells Astra which Cerebro tools it can ask for and what each result means. On your first spoken request after relaunch, Cerebro loads the signed-in account’s saved conversation context from the robot Mac. You can say **“Remember that I prefer short status replies.”** After restarting and waking ROB, ask **“What reply style did I ask you to remember?”**

Cerebro keeps text from up to six recent exchanges, condensed text from up to twelve older exchanges, and up to eight explicit notes. Start a note with **“remember,” “from now on,”** or **“I prefer.”** A thread starts fresh at twelve turns or 24 KB of conversation text. The retained text can accompany your next model request. A saved conversation cannot restart motion. Cerebro checks current hardware before each new action. Task movements that require spoken approval need a fresh review.

![The actual Copilot window shows a synthetic question about a previously stated preference and the example reply.](images/chatgpt-copilot/recall.webp)

*This fixture illustrates the conversation after relaunch. The example preference and response are synthetic.*

## 3. Use the result to choose an action

**1. Describe the view you want.** Say **“Turn your head around as far as you can.”** Astra reads the actual neck status and chooses up to four pan positions relative to where the head starts. The available travel changes with lower-neck posture. Cerebro fits the sequence to the current envelope and removes repeated targets. A spoken head-only pan can proceed without a separate approval. Cerebro gives a filming notice if you enabled it. A request for a full turn can result in a much smaller one. To ask about the result, say “How far did you command the head to turn?”

![The Copilot transcript shows an example head command and the available travel from its starting posture.](images/chatgpt-copilot/response.webp)

*The fixture has six degrees available to the left and eleven to the right. Ask for status to hear the range on your robot.*

**2. Talk and ask for attention.** Say **“Hey Rob”**, then **“Look at me”** or **“Say hello to Sam.”** ROB can speak to a person you name and use its pan axis to participate in the conversation. A spoken challenge is unnecessary for either. The name comes from the conversation. A visible head alone does not tell ROB who spoke.

With the front camera available, local vision looks for a visible head or a visually interesting area. During a conversation ROB can start a camera-only attention interval when the head and recent local observation are ready. A bare **“Hey Rob”** gets an immediate **“Listening.”** Give your request. If you ask for attention, ROB can start it during that turn. After an ordinary social reply, it can begin attending automatically when the camera and head are ready. With **Announce filming before motion** enabled, ROB announces each new camera sequence in the verified group and aloud. An attention interval already in progress continues when you ask again.

![Main AI shows a greeting to Sam and an example spoken request for camera attention. ROB acknowledges that the controller is simulated.](images/chatgpt-copilot/awareness.webp)

*These Main AI message bubbles replay a test conversation. Astra greeted Sam, then requested camera attention. Both exchanges used the local room description and sent zero images.*

Within an interval, fresh front-camera observations guide small turns toward one visible head, a visual detail or a less-observed sector. Each interval covers up to 45 seconds and eight degrees on either side of the starting pan. When several people are visible or the head position is uncertain, ROB holds its gaze. A stale camera frame, another controller taking the head or the end of the conversation ends attention. If you enabled announcements and give a new request while a filming notice is pending, the new turn takes precedence. Ordinary conversation still works with the arms offline and the RPLidar powered off. A head request keeps the base parked.

**3. Ask which parts can help.** Say **“Which parts can you use for this task?”** Astra can inspect the physical left and right arms and grippers, treads, torso yaw, neck pan, lower neck and upper neck. A native status reply describes the movement available now. For ordinary conversation ROB assumes the camera is level and the neck upright when describing its viewpoint. This is an operating assumption. A measured pose or calibrated tilt needs separate evidence. A motor listed in the inventory still needs the feedback, calibration and clearance of its own routine.

![The Copilot transcript shows a synthetic example with available head pan, offline arms and lidar powered down.](images/chatgpt-copilot/body.webp)

*Ask for the state of a particular part when a task needs it. The example reports a ready pan axis.*

**4. Choose a viewpoint or preview a reach.** To frame the hands or work surface, ask ROB to look there. This three-axis task needs a spoken review. The framing operation centers pan, stages the lower neck upright and sets upper camera tilt to the reviewed viewpoint. It checks neck calibration and the saved limits. The controller can report commanded positions and elapsed settling time. It has no position sensor for these three neck axes. If the framing check fails, ROB gives the reason. Lower and upper tilt use the supervised task viewpoints. Independent arbitrary tilt angles still require commissioning.

For an arm-relative move, say **“Preview raising your left hand three centimeters.”** Either arm can preview an offset up to ten centimeters in total, using a fresh set of arm encoders when available and a labeled saved model reference otherwise. The modeled reach is position-only. It has no freeform physical execution path.

![A synthetic Arm reach preview receipt is labeled simulated in the Copilot transcript.](images/chatgpt-copilot/reach.webp)

*The illustrated reach uses fixture data. No motor command is issued by a preview.*

**Torso and base.** For a small body turn, say **“Turn your torso five degrees left.”** Cerebro reviews one relative yaw of up to fifteen degrees in either direction, with fresh torso feedback, arm clearance and people clearance. For a supervised roam, describe the desired time or radius. The local base session accepts 1–30 seconds and a radius of 0.25–1 meter at 10% speed. The paired treads stay under local lidar and planner control. Powering down the lidar saves power and makes lidar-dependent navigation unavailable. Bounded left or right steering, pause and resume refer to the active session.

For a power-saving setup, run `defaults write com.orbitusrobotics.Cerebro ROBRPLidarAutoLaunchEnabled -bool NO` on the robot Mac and relaunch Cerebro. This keeps the optional RPLidar helper from reopening after app launch or Mac wake. To resume helper supervision, use the same command with `YES` and relaunch. The scanner has its own power switch.

**Searching with the arms.** For a can on the table, start with “Search the left workspace for a can.” ROB can also prepare both empty arms for a task. Its readback covers any empty-jaw calibration and opening that the routine requires. The search can move the neck. Request recycling only when the orange bucket is the intended destination. For a right-arm pickup and short lift, the one-shot spoken route requires empty jaws, measured camera registration, current can geometry, fresh feedback and a clear path. An active authorized right-can campaign can also supply its bounded pickup routine. A paused job or uncertain payload blocks the request. For an object already aligned between the jaws, identify it explicitly in the grasp request.

**Ask a visual question.** Say **“What color is the card I’m holding?”** during the conversation. Astra can request a fresh front-camera still if the local observation lacks the detail needed to answer. A greeting or an ordinary audio-only question can proceed without a still. Cerebro can send one front-camera JPEG, captured within 1.2 seconds, to the ChatGPT account used by Codex for the current spoken turn. Camera depth, other cameras and the Mac screen are outside that request. If a fresh image is unavailable, ROB can explain what it needs. For a typed command, use **Include Front Camera** to attach one still. The checkbox resets after sending.

![The native Main AI transcript shows a question about card color and the answer “It’s yellow.”](images/chatgpt-copilot/observe.webp)

*Astra requested one generated yellow-card image in this test. The screenshot replays its recorded answer in the Main AI transcript.*

A camera still identifies a possible object. Physical reachability, clearance and grasp need current evidence. Cerebro checks current sensing, controller ownership, position and approval requirements for the chosen routine. Astra receives the native status and available evidence. A workspace search can report which targets were seen or localized, candidate counts and whether the observations included depth. These results help Astra decide whether a new observation is needed. Reported acceptance begins a request. A successful physical pickup needs evidence that the object followed the gripper. A complete pour additionally needs evidence of the container’s position and actual liquid transfer.

Ask “Preview the can pour” for a ghost rehearsal using the saved example scene. This computes an offline modeled trajectory. Physical pouring still requires a separate commissioned workflow. A spoken request can start a short local social roam after approval and fresh all-around lidar clearance. For a destination route, use the separate controller navigation workflow.

## 4. Approve a task movement

For an arm task, torso turn, base roam or a three-axis head framing task, listen to the complete proposed movement and its fresh two-word challenge. A head-only pan or attention interval from the open voice conversation can start without a spoken approval. Typed movement requests retain their spoken review. When ROB finishes the readback and is listening for your decision, say **“ROB approve”** followed by both words you just heard. To decline, say **“ROB cancel.”** You have 15 seconds once listening opens. A mismatched approval, cancellation or timeout consumes the challenge. Make a fresh request to receive new words. The example in the illustration applies only to that proposal.

After approval, Cerebro rechecks the operation before dispatch. If you enabled [filming announcements](#choose-filming-announcements), Cerebro first sends the action-specific notice to the verified group and speaks the same cue. If the enabled notice fails, the motion request stops. The Messages conversation shows the delivery status.

![The Voice commands panel shows a synthetic five-degree left torso turn and its spoken challenge.](images/chatgpt-copilot/proposal.webp)

*Listen to the complete proposal. Confirm the movement and its ending position before speaking the requested phrase.*

![Voice commands lists the two-word challenge for the synthetic torso-turn proposal.](images/chatgpt-copilot/listening.webp)

*Speak only after the readback ends. Each new review uses different words.*

![The Voice commands panel confirms that the synthetic review closed with no dispatch.](images/chatgpt-copilot/voice-closed.webp)

*The fixture declined the proposal. A new request starts a fresh review.*

For a separate spoken pan request, ROB can report the commanded angle in **Main AI** after dispatch. For a typed pan request, the Copilot window still opens the spoken review and shows **Camera head · commanded** when the targets have been sent. Ask for a fresh view if the task depends on what the camera actually sees.

![The synthetic Main AI conversation shows ROB reporting a commanded 11-degree pan and the lack of shaft feedback.](images/chatgpt-copilot/pan-commanded.webp)

*The guide fixture supplies this example response. No servo command was sent during the capture.*

Say **“ROB stop”** to request a priority stop. **Robot Stop** is also available on screen. Status checks and the offline pour preview need no movement approval.

## 5. Stop a turn or recover a connection

Say **“ROB cancel”** to end Astra’s turn, or use **Stop Turn** in the window. An interrupted command appears in the transcript. Use **Robot Stop** for an active robot operation. If the reply reports missing sign-in, a missing Codex executable or unavailable model access, resolve the stated issue first, then send a new status-only command. Review the current robot state before repeating a motion request.

If the robot stops hearing you after a long idle period or sleep, give the audio input time to reconnect. Cerebro checks for recent microphone samples even when macOS reports the engine running. Sustained input loss closes the voice conversation, cancels any pending motion review and invalidates a pending camera view. An active supervised movement is held. Once microphone input recovers, say **“Hey Rob”** and give the request again. If the task needs review, use its new challenge.

![Cerebro displays a blocked camera framing receipt and the synthetic calibration reason.](images/chatgpt-copilot/recovery.webp)

*The demo simulates a standalone lower/upper framing request with unconfirmed neck calibration. A status check explains which axes are currently available.*

## 6. Use the desktop assistant

For a computer task outside the in-app robot tools, say **“Hey Rob, open ChatGPT with”** followed by your task. You can also type the task in **Command** and choose **Open ChatGPT**. Cerebro opens a fresh desktop draft populated with the current command text. Review it and send it inside the desktop app. The front-camera still and Copilot transcript stay out of this handoff. Desktop computer use requires the desktop app’s own tools and macOS permissions. If opening fails, verify that the desktop app is installed.

## Other input and billing

In the main robot window, **Send to ROB** also submits an operator message. Apple Speech recognizes your voice on the Mac. Cerebro sends general requests to the signed-in Astra session after final transcription. Spoken weather and news requests use their dedicated lookups. The model reports text and image input, and the sound of your voice stays on the Mac. The automatic scene summary provides anonymous detection counts, horizontal region and freshness. When a spoken question needs visual details, Astra can request a front-camera still for that turn. Images stay out of the local conversation checkpoint. Spoken replies play through ROB’s local speech output. Messages conversations use their own local inference. Background robot and show dialogue stays local. Astra turns use the account selected in Codex. The separate Test Gemini Live button uses the Google project associated with its API key. Credit purchases and usage from other applications appear in the relevant provider account.

## Development verification

December 11 isolated tests covered a stalled front-camera helper and an Apple Speech request that stopped after partial words. If the microphone still receives audio, Cerebro restarts recognition. It sends the follow-up to Astra only on a final transcript. The signed development build was installed on the robot Mac.

December 10 camera recovery tests used synthetic frames and a simulated account. They covered a ready frame, a delayed next frame, an old frame, missing image data, the retry deadline and camera standby. A failed autonomous capture preserved the allocation and submitted zero model turns. A subsequent fresh frame could be used after the two-second retry delay.

Tests of the rebuilt native speech handler accepted “Hey Rob goto sleep,” “Hey, Rob. Go to sleep.” and a separate “go to sleep” after a fresh wake. The first-reply test also covered an expired ten-second window, an intervening utterance and a closed conversation. These tests supplied transcripts and intercepted the power request before it could reach macOS. After installing the signed build, loudspeaker playback of “Hey Rob” reached the local microphone. Cerebro finished saying “Listening” and opened the first-reply window. “End conversation” closed it. Cameras stayed suspended throughout this acoustic check.

In a workshop test of the preceding camera-power build, loudspeaker playback reached the robot’s local microphone. After the camera-off command, the running front-camera helper exited, fresh frames stopped arriving and the last image cleared. The Mac remained awake with local microphone input available. With cameras still off, a spoken follow-up without the wake phrase received the requested “Microphone check complete” reply. A subsequent “Rob, cameras on” started a new helper and its front-camera frames resumed. The belly and panorama cameras were already idle during this check. A separate spoken sleep command reached macOS. Its power log recorded software sleep and, later, a full wake from local input.

The November 30 camera-power build passed isolated checks for the order of recording finalization, camera shutdown, spoken notification and host sleep. Tests covered a failed save, a camera that could not confirm shutdown and cancellation before macOS received a request. The production movie writer wrote synthetic frames to a readable MOV. These recording and sleep tests used generated data and a simulated host sleep request.

The November 30 conversation-attention development build was signed, installed and restarted on the robot Mac. After startup, its microphone reported fresh samples, pan was available, the arms were offline and the RPLidar helper was configured to stay off. No motion, mission or voice review was active at the status check. Physical head tracking and conversation over moving motors were not exercised.

In a November 30 signed-in Astra test, a greeting to Sam used no images, a question about a colored card used one generated image and received the correct answer, and an attention request checked head status and activated the simulated camera controller without sending another image. The test used no real people, microphones or motors.

The earlier November 30 dynamic-motion development build was installed on the robot Mac and restarted with the robot idle. It received fresh microphone samples, transcribed an addressed request, and answered a follow-up without a second wake phrase. A separate loudspeaker question asking about the robot’s body capabilities could not be confirmed in that test. The head, arms, torso and treads were not exercised.

That room test uncovered a request to go to sleep reaching Astra while the conversation stayed open. In that earlier release, both observed forms closed the conversation locally. The current power workflow accepts the sleep phrase with the name or immediately after the wake cue. A status-only workshop check reported available pan travel and separately identified the missing calibration and feedback for other movement requests.

On November 30 the previous signed development build passed isolated tests for operator-selected pan paths, clipping to the live envelope, calibrated framing, camera-room attention, cancellation and time limits. In an isolated conversation signed-in Astra chose the preparation routine for a request to present both arms, the right-side transfer routine for an empty can requested in the orange bucket, and a six-second, half-meter roam. The native substitutes recorded its choices without moving hardware. The signed-in model advertised text and image inputs; a separate audio attachment probe returned no recognized test word.

The November 30 wake-and-pan development build was installed and restarted on the robot Mac. Its code signature verified and the installed library and bundled steering profile matched the validated build. With the robot idle in the workshop, a loudspeaker played “Hey Rob,” then a separate question about the previous discussion. The installed app’s microphone received the follow-up without a second wake phrase. Astra answered about the earlier camera conversation. Human speech over motor noise, physical head motion and person tracking still need observation.

On-device Apple Speech recognized “Hey Rob,” a one-sentence camera request and “stop listening” from streamed synthetic audio. In a separate test, real signed-in Astra recalled a synthetic name after reconnection. When asked to turn the camera left and right, Astra checked the native pan status and requested the left-right sweep. Isolated fixture tools declined the sweep and sent no hardware output.

In the preceding voice release on November 30, the signed development build was installed on the robot Mac and restarted under supervision. A status-only request in **Window → ChatGPT Copilot** with **Include Front Camera** off displayed **Robot capabilities · idle**. Astra reported that the camera and arm gateway were unavailable. The local robot service reported an inactive mission and no motion in progress. A second request ran the saved ghost-only pour rehearsal and returned **Pour preview · simulated**. Its moving-path checks failed, execution was unavailable, and the planner produced no motor output.

The installed voice update received fresh frames from the USB microphone with on-device recognition enabled. **Verify Group** succeeded inside the installed app. An isolated test fed a synthesized status question through Apple’s on-device recognition and the installed Cerebro code. Signed-in Astra read simulated camera and gateway status, and the speech synthesizer produced reply audio. An operator subsequently reported waking the installed app with “Hey Rob” and receiving a response. The compiled app’s isolated review tests accepted one matching final response and rejected stale answers, cancellations, timeouts and failed cues. Live spoken operation over motor noise and a physical pickup or pour still need verification.

In a separate two-turn test with a real signed-in Astra session and simulated robot tools, the first pickup request returned a moved can and no grasp. After the operator changed the instruction, Astra requested a new workspace search. The fixture returned one unverified candidate. Physical pickup, base motion and liquid transfer require separate hardware verification.

## Screenshot provenance

December 11, 2026 speech diagnostics. The two terminal excerpts show output from Cerebro’s status command with a simulated local bridge response. Both examples use invented microphone and recognition readings. The filming illustrations use the native Astra Copilot settings panel with simulated group verification. The Messages permissions panel and service cards were rendered from Cerebro’s native UI with isolated example states.

Main AI transcript · December 11, 2026 development build. The message and reply screenshots show native AppKit controls with a synthetic question and checklist. The earlier-build capture uses the same checklist to show where the text was clipped.

Complete spoken questions · December 11, 2026 development build. The Voice commands and Main AI images use native controls with synthetic text. The diagnostic excerpt comes from the status command with simulated values.

Visitor questions after a pause · December 11, 2026 development build. The Voice commands and Main AI illustrations use native AppKit views, simulated presence and speaker states, and an offline weather example.

Visitor replies · December 11, 2026 development build. The hello, local reply and open listening illustrations use Cerebro’s native Copilot window with simulated visitor and microphone events. The city-and-state forecast and missing-location examples use synthetic geocoding responses.

Spoken weather, publisher headlines and direct “Rob” address · December 11, 2026 development build. The examples use Cerebro’s native Copilot window. Weather, news and provider-error screens use synthetic provider responses. The greeting, close and retry screens show the revised local speech states.

Visitor greeting and neck tracking · December 11, 2026 development build. The four illustrations use Cerebro’s native Copilot and Arms panels and the Head group from its storyboard. The examples use isolated settings and simulated completion, with robot and model connections absent.

Voice follow-up update · December 11, 2026. The missed-request illustration uses Cerebro’s native Copilot window with a simulated timeout.

Camera recovery update · December 10, 2026. The Test one frame and Test Gemini Live controls, both provider statuses, Command field and earlier missing-frame message are crops from the installed Cerebro window. The test outcome includes only latency and credit status.

Guide edition 8 · November 30, 2026. The November illustrations render Cerebro’s AppKit controls with synthetic commands, replies and timestamps. The greeting, attention, card and commanded-pan examples use the Main AI transcript rows. The greeting, attention and card replies come from a separate signed-in Astra test with simulated controllers and a generated image. The four camera power illustrations use Cerebro’s Voice commands label with simulated native outcomes. Other examples use the Settings and Copilot panels. Rendering the illustrations used no robot hardware, camera capture or model connection.
