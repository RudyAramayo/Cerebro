# Messages AI bridge

The Messages bridge lets ROB answer new text messages and optionally analyze a
single still image without speaking in the room. It is intentionally disabled
until an operator configures it locally.

## Setup

1. In Messages, confirm that `rob@orbitusrobotics.com` is signed in and enabled
   as an address that can receive messages.
2. Open **Cerebro → Settings…** (Command-,), then select **Messages**.
3. Keep the receiving account as `rob@orbitusrobotics.com`, or enter the exact
   Messages account Cerebro should monitor.
4. Three administrator handles are always authorized:
   `orbitus@orbitusrobotics.com`, `+1 (925) 323-8322`, and
   `mkierie@gmail.com`. Enter any additional approved sender's exact Messages
   email address or phone handle, one per line.
5. Click **Administrator Commands…** to review the command table. The initial
   `Shutdown`, `Reboot`, and `Sleep` commands ask the originating administrator to reply
   `YES` within 90 seconds, then run their locally editable zsh scripts. The
   command phrases, questions, confirmation replies, scripts, and enabled states
   are configurable.
6. In **System Settings → Privacy & Security → Full Disk Access**, add and
   enable the same Cerebro app build that will run the bridge, then restart it.
7. Click **Request Messages Automation Access**. Cerebro checks the current
   macOS TCC decision, requests consent when it is undecided, and displays an
   explicit granted/required result. Then turn on **Enable replies received by
   ROB in Messages**.
8. To accept images, enable **Allow one image from approved Messages senders**.
   Cerebro analyzes eligible images on this Mac.
9. Open **Window → Service Status…** and expand **Connections → Messages AI Bridge**.
   The card shows **Healthy** when it is listening. Replies use local inference. Administrator commands use the
   configured local command table.
10. Optional: enable **Store encrypted transcript memory** and
   accept the retention/privacy warning. Click **View Transcripts…** in the
   Messages settings tab for the readable people/conversation browser. Use
   **Export…** for a plaintext JSON copy or **Clear…** to permanently remove
   the stored transactions.

At launch, an enabled bridge checks permission to control Messages in the
background. An enabled bridge can open Messages once in the background after launch or manual re-enable. If you later quit Messages, reopen it to resume. Retries leave it closed. The check does not open a permission prompt. While it is pending,
**Window → ChatGPT Copilot** remains available for typed commands and
**Set Up Voice Input**. The bridge waits for its Automation and inbox access
checks before entering **Listening**. To request Messages access, use
**Request Messages Automation Access** in Cerebro’s Messages settings. If the passive check takes more than five seconds, Cerebro reports **Waiting for Messages Automation**. It retries without a new consent prompt after 10, 20 and 40 seconds, then every 60 seconds while the bridge is enabled.

After an update, the read-only command `python3 Scripts/cerebroctl.py privacy.status` identifies the running app and reports its feature-specific permissions. The illustrated guide shows the native settings, wait state, missing permission and healthy result. [Check privacy access after reinstalling](chatgpt-copilot.md#check-privacy-access-after-reinstalling)

The first successful start records the current Messages database high-water
mark. It does not replay or answer existing conversation history.
Rows are consumed with at-most-once semantics: if Cerebro exits after accepting
a message but before Messages confirms its reply, the sender should send the
request again. If Messages replaces its database and ROWIDs regress, Cerebro
reseeds at the replacement database's current high-water mark rather than
replaying that database as history.

## Isolation and authorization

### Administrator commands

Administrator commands are a separate, deterministic path and never enter an
AI prompt. A trigger must be the entire plain-text message in an eligible
one-to-one chat from one of the three exact administrator handles. Matching is
case-insensitive after trimming surrounding whitespace; attachments, partial
phrases, group chats, stale rows, outgoing messages, and duplicate GUIDs cannot
trigger a command.

Cerebro sends the command's configured confirmation question back to the same
immutable chat. Only the configured exact confirmation reply from the same
sender, receiving account, and chat within 90 seconds can execute the saved
script. A reply already queued before ROB finishes delivering the question is
ignored, and each confirmation is one-shot. Disabling the bridge or changing
Messages/command settings cancels pending confirmations. Authorization is
rechecked on the worker immediately before both the question and script.

Scripts are locally authored in the settings editor and run as the signed-in
Cerebro user with the fixed `/bin/zsh -f -s` interpreter and a 30-second limit.
The script arrives through standard input; no inbound message text is ever
interpolated into a shell command, argument, environment variable, or path.
Because scripts have the user's macOS authority, saving changes presents a
local critical warning. The initial Shutdown, Reboot, and Sleep scripts ask System
Events to shut down, restart, or sleep macOS, respectively, which may cause macOS to
request Automation access the first time. Command and confirmation messages are
consumed by this deterministic path and are not supplied to the AI.

To put ROB's Mac to sleep, text **Sleep** to **rob@orbitusrobotics.com** from an
administrator account, then reply **YES** in the same chat within 90 seconds of
ROB's question. Before running the default sleep script, ROB sends:
“Confirmed. ROB's Mac will enter sleep mode shortly.” The script gives Messages
two seconds to transmit the acknowledgement, then requests system sleep (not
just display sleep). Messages accepting a reply is not a network delivery receipt.
If the acknowledgement cannot be sent, the Mac is not put to sleep. Authorization
is checked again after sending. If the sleep request fails while the bridge is
still authorized, ROB sends a failure notice to the same chat.

Existing V1/V2 command tables migrate once to V3, adding Sleep while retaining
custom scripts, disabled commands, and existing Sleep triggers/IDs. A full
32-command table is preserved without adding an extra row. Removing Sleep after
migration keeps it removed. The pre-sleep acknowledgement applies to the default
Sleep script; replacing that script locally disables that specific announcement.

- Each approved one-to-one chat uses local inference. Eligible sender text,
  optional still images and same-sender history stay out of the Astra operator
  session. Explicit current-information requests can query the fixed news
  and weather services described below.
- Messages replies never call `ROBSpeechBox` and do not appear in the room
  conversation transcript.
- Only incoming plain text, or one JPEG/PNG/HEIC image with optional text, sent
  to the configured receiving account from an exact locally approved handle is
  eligible.
- Only one-to-one chats are accepted. Cerebro rechecks the account, participant
  count, and expected participant handle immediately before Messages sends a
  reply.
- Outgoing messages, self-messages, groups, multiple or non-image attachments,
  stickers, reactions, edits, deletions, service events, stale messages,
  duplicates, oversized text, and unsafe image files fail closed.
- Disabling the bridge or changing its account or allowlist revokes queued
  routes, disconnects the isolated sessions, and prevents their late responses
  from being sent.
- A global five-message-per-minute intake limit bounds automated reply loops.

The inbox adapter opens only `~/Library/Messages/chat.db`, using SQLite
read-only and `query_only` modes. Cerebro never writes that database. Reply text
is sent through the installed Messages scripting interface to the immutable
originating chat; it never falls back to the selected conversation or a new
participant lookup.

Images are accepted only from the Messages attachments directory, limited to
10 MB and 24 megapixels, decoded through ImageIO, resized to at most 2048 pixels
on the longest edge, and re-encoded as metadata-free JPEG before inference.
The normalized bytes are discarded with the completed or cancelled turn.

## Encrypted transcript and same-sender memory

Transcript retention is opt-in and defaults off. When enabled, Cerebro records
an accepted inbound turn before inference and records the generated reply
before asking Messages to deliver it. If either required archive write fails,
the reply fails closed and is not sent without a corresponding transaction.
Delivery failures and cancellations remain visible in an export for diagnosis,
but only successfully prepared/delivered history is eligible as model memory.

The archive is stored at
`~/Library/Application Support/Cerebro/MessagesTranscript.sqlite3`. Message
text, reply text, delivery errors, sender/account handles, and chat identifiers
are encrypted individually with AES-GCM. Exact-match indexes use keyed HMACs,
and the random 256-bit encryption key is kept in the login Keychain as a
device-only item. The database and its directory are created with owner-only
permissions. Cerebro stores only an image-present flag and optional caption;
it never stores image pixels in this archive.

Memory lookup is restricted to the same canonical sender and receiving account.
It selects a bounded mix of recent and text-relevant exchanges, labels them as
private/untrusted historical data, and never uses archived text to trigger a
news or weather network lookup. The current message determines that request. This helps answer sender-specific questions
such as previously shared preferences, but the model is told not to treat the
archive as verified truth. The excerpts may span that sender's one-to-one chats
with the same receiving account, but can never be retrieved for another sender.

Local text inference receives those bounded excerpts. For images, Apple Foundation Models receives the excerpts alongside Swift MLX's visual analysis. Exported
JSON is deliberately plaintext (with owner-only file permissions), so protect
or delete it separately. **Clear Archive…** deletes all retained transactions;
turning retention off stops future writes but does not silently destroy history.

The **Messages Transcripts** window decrypts records only while displaying them
locally. Its sidebar groups history by remote sender and receiving account; the
search field matches people, inbound messages, replies, delivery states, and
errors. Each transaction shows its date, sender text, ROB reply, delivery state,
and whether an image was attached. Because image pixels are deliberately not
archived, the browser shows the caption and an image-present notice rather than
the original picture.

Cerebro's main communication window keeps the primary ROB AI transcript and the
Text Messages workspace visible side by side in a resizable split view. The text
pane includes archive search, conversation and turn counts, sender/account
details, full timestamps, delivery status, and an inline reply field. Selecting
a conversation focuses that field, and Return sends through the same immutable
route authorization used by automatic replies; opening the separate transcript
browser is not required for everyday replies.

Cerebro runs each eligible image through the on-device
Swift MLX Qwen2-VL model. Apple Foundation Models never receives pixels: it
receives the bounded Swift MLX visual analysis as untrusted data and turns that
analysis plus the sender's text into the final reply. If Apple Intelligence is
unavailable, the bounded MLX response is used directly.
If Apple Foundation Models returns a generic acknowledgement,
apology, image-access disclaimer, or a reply with no concrete overlap with the
grounded MLX analysis, Cerebro rejects that rewrite and returns the MLX result
instead.

For eligible text requests, Cerebro recognizes explicit
publisher-news and weather intents before inference. News uses the existing
fixed publisher registry, including CNN's current-news sitemap. Weather uses
fixed Open-Meteo geocoding and forecast endpoints and requires the sender to
name a city, region, or postal code; Cerebro never supplies the Mac's location.
The bounded result is passed to Apple Foundation Models and, if needed, Swift
MLX as untrusted data. Neither model can choose an arbitrary URL. If both local
models are unavailable after a successful lookup, Cerebro returns a bounded,
deterministically formatted result instead of inventing current information.

The Messages database and its legacy attributed-text archive are private macOS
implementation details. Cerebro recognizes a narrow, bounded plain-text shape
without instantiating archived classes and fails closed if Apple changes that
shape. Non-image attachments and rich app-message payloads are never decoded.

## Status and troubleshooting

The Services card reports only state, counts, and event age. It does not expose
message bodies, sender handles, account addresses, or provider error payloads.
Expected states include Disabled, Configuration Required, Full Disk Access
Required, Checking Messages Automation, Waiting for Messages Automation, Starting, Listening, Processing, Rate Limited, Automation Permission
Required, AI Unavailable, Transcript Archive Error, and Error.

If the card remains unavailable:

- **Full Disk Access required:** verify the exact running app is enabled, quit
  Cerebro completely, and reopen it.
- **Automation permission required:** click **Request Messages Automation
  Access**. If access was previously denied, use the alert's **Open Automation
  Settings** action and enable Cerebro → Messages, then click the request button
  again so the bridge rechecks and reloads its configuration.
- **AI unavailable:** check the local model availability in Services.
- **Listening but no response:** confirm the sender text exactly matches its
  Messages handle, the chat is one-to-one, and the message contains plain text.
- **Services reports a delivery error:** expand **Messages AI Bridge** and read
  **Last delivery error**. It distinguishes Automation denial, send timeout,
  chat/account correlation changes, and Messages AppleScript failures without
  displaying the message body.
- **Transcript Archive Error:** expand the card and read **Last transcript
  error**. Cerebro does not send a reply when the transaction cannot first be
  persisted. Reopen the login Keychain if it is locked and verify the app can
  write its Application Support directory.

## Validation

The deterministic tests use a synthetic WAL-mode `chat.db`, a controlled AI
responder, and a fake reply sender. They do not open the user's Messages data,
contact Gemini, invoke Apple Events, or produce speech.

```sh
xcrun swiftc -parse-as-library -swift-version 5 -warnings-as-errors \
  Cerebro/ROBMessagesBridge.swift \
  Cerebro/ROBMessagesTranscriptStore.swift \
  Tests/ROBMessagesBridgeProductionFixtureTests.swift \
  -o /tmp/ROBMessagesBridgeProductionFixtureTests
/tmp/ROBMessagesBridgeProductionFixtureTests

xcrun swiftc -parse-as-library -swift-version 5 -warnings-as-errors \
  Tests/ROBMessagesBridgeFixtureTests.swift \
  -o /tmp/ROBMessagesBridgeFixtureTests
/tmp/ROBMessagesBridgeFixtureTests

xcrun swiftc -parse-as-library -swift-version 5 -warnings-as-errors \
  Cerebro/ROBNewsSearchService.swift \
  Cerebro/ROBWeatherSearchService.swift \
  Cerebro/ROBMessagesCurrentInformationService.swift \
  Tests/ROBMessagesCurrentInformationFixtureTests.swift \
  -o /tmp/ROBMessagesCurrentInformationFixtureTests
/tmp/ROBMessagesCurrentInformationFixtureTests

xcrun swiftc -parse-as-library -swift-version 5 -warnings-as-errors \
  Cerebro/ROBMessagesTranscriptStore.swift \
  Tests/ROBMessagesTranscriptStoreFixtureTests.swift \
  -o /tmp/ROBMessagesTranscriptStoreFixtureTests
/tmp/ROBMessagesTranscriptStoreFixtureTests

xcrun swiftc -parse-as-library -swift-version 5 -warnings-as-errors \
  Cerebro/ROBMessagesVisionReplyPolicy.swift \
  Tests/ROBMessagesVisionReplyPolicyFixtureTests.swift \
  -o /tmp/ROBMessagesVisionReplyPolicyFixtureTests
/tmp/ROBMessagesVisionReplyPolicyFixtureTests

xcrun swiftc -parse-as-library -swift-version 5 -warnings-as-errors \
  Cerebro/ROBMessagesTranscriptStore.swift \
  Cerebro/ROBMessagesTranscriptWindowController.swift \
  Tests/ROBMessagesTranscriptWindowSmokeTests.swift \
  -o /tmp/ROBMessagesTranscriptWindowSmokeTests
/tmp/ROBMessagesTranscriptWindowSmokeTests

python3 Tests/ROBMessagesBridgeStaticTests.py
```
