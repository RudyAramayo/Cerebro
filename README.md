# Cerebro

## Network alerts on a headless robot

Use **ROB Viper → Preferences… → Network watch** to enable network checks and spoken alerts. In Cerebro, open **Window → Service Status… → Connections → ROB Viper** to check the last confirmed result and speech setting. The panel can stay closed during live operation. See [Set up and verify network announcements](docs/network-watch.md) for voice testing, stale reports and outage history.

## ChatGPT Copilot

The December 10 development build opens **ChatGPT Copilot** on launch. Under **Autonomous camera**, enter a percentage of remaining Codex credits and choose **Start now** or **Start next launch**. Astra Ultra can observe, ask questions and propose supported native actions for the task. Usage settles between turns, so the final turn can exceed the threshold. See the [illustrated autonomous camera guide](docs/chatgpt-copilot.md#start-an-autonomous-camera-session). Use [Test one frame](docs/chatgpt-copilot.md#test-one-front-camera-frame) to measure a stationary sample’s time and estimated credit cost. If a visual turn ends before Astra receives an image, see [Recover a missing front-camera frame](docs/chatgpt-copilot.md#recover-a-missing-front-camera-frame).

The development build sends operator commands to GPT-6.2 Astra through a local Codex installation signed in with ChatGPT. Start with **“Rob”** and your request, or say **“Rob,”** wait for **“Listening,”** and then speak. **“Hey Rob”** also works. You can also say **“Hey Rob, turn your head around as far as you can”** in one sentence. Continue without repeating the wake phrase until you say **“stop listening”** or the conversation has been idle for 45 seconds. **Window → ChatGPT Copilot** shows the voice state and accepts typed requests. Copilot opens while the Messages AI Bridge checks its own Automation access. If Cerebro is missing from the macOS Speech Recognition list, open **Voice commands → Set Up Voice Input** in that window. On the affected robot Mac, signing out and back in restored the existing grant. Copilot then reported ready and its on-device recognizer received microphone audio. [Voice setup and recovery](docs/chatgpt-copilot.md#set-up-voice-input-on-this-mac). If ROB says “Listening” and then goes quiet, check **Voice commands** and the **Main AI** transcript. [Recover a missed follow-up](docs/chatgpt-copilot.md#if-rob-misses-your-follow-up). If the request is missing there, compare microphone and recognition status before and after speaking. [Check a silent voice request](docs/chatgpt-copilot.md#check-a-silent-voice-request). [Trace a named or post-greeting question through recognition and playback](docs/chatgpt-copilot.md#ask-a-question-in-one-sentence).

The main window’s **Main AI** panel keeps long replies readable when you resize the conversation. Scroll inside it to reach the end of a message. [Read a complete Main AI reply](docs/chatgpt-copilot.md#read-a-complete-main-ai-reply).

With **Greet people on sight** enabled, answer ROB’s **“Hello!”** in your own words within ten seconds after he finishes. You can ask a question directly or say **“Hi”** for a local greeting. ROB handles an ordinary first reply without his name using an on-device text model. [Answer a visitor greeting](docs/chatgpt-copilot.md#answer-a-visitor-greeting). During the same visit, anyone in view can ask another question after a pause. An accepted turn renews the five-minute interval. [Ask another question during a visit](docs/chatgpt-copilot.md#ask-another-question-during-a-visit).

Spoken weather and news requests use Cerebro’s dedicated provider lookups. Say **“Rob, what’s the weather?”** and answer with a city and state in your own words, such as **“Pasadena California,”** or ask **“Rob, give me three BBC headlines.”** [Spoken weather and news](docs/chatgpt-copilot.md#ask-for-weather-and-news-by-voice)

General requests go to Astra. It reads live travel limits and chooses a pan for the requested view. A conversation can start a short room-attention interval automatically. ROB can speak to a person you name, orient its head toward one visible person and inspect the front camera when a visual question needs more detail. Conversation and head-only pan need no spoken approval. Filming announcements start off. To enable a group message and local cue before Copilot moves, select **Cerebro → Settings… → Astra Copilot → Announce filming before motion** and verify the destination. [Choose filming announcements](docs/chatgpt-copilot.md#choose-filming-announcements). These features work with the arms offline and the lidar powered off. Ask what the arms, grippers, treads, torso and three neck axes can do for your task. The body inventory distinguishes supervised motion from model-only previews. To approve an arm, torso, base or three-axis framing task, listen to the complete readback, then say **“ROB approve”** and its fresh two-word challenge.

Use **“Rob, cameras off”** to suspend camera capture and keep talking. **“Hey Rob, go to sleep”** requests camera shutdown and Mac sleep. You can also say **“Hey Rob,”** let **“Listening”** finish, then say **“go to sleep”** as your first request within ten seconds. Wake the Mac normally when you return. Bare **“Hey Rob”** can resume conversation while capture stays off. Say **“Rob, cameras on”** to restore the configured cameras. These power commands run locally. A camera can still receive power through USB after capture stops.

Cerebro restores bounded conversation text for the signed-in account after relaunch. Both previous Live APIs are disabled. For setup, camera sharing, supported actions and recovery, read the [illustrated Copilot guide](docs/chatgpt-copilot.md) or the [Orbitus operator guide](https://www.orbitusrobotics.com/products/cerebro/#chatgpt-copilot).

## Always-on macOS operation

Cerebro takes an atomic per-user process lock before AppKit starts, so an
installed copy and an Xcode Debug copy cannot initialize robot hardware or
network listeners at the same time. After macOS wakes, health checks respect the
operator’s camera suspension and RPLidar helper setting.

The shared **Cerebro** Xcode scheme installs every successful Debug or Release
build into `/Applications/Cerebro.app`. Its **Install Cerebro** target depends on
the finished application, so the install build phase runs after code signing.
It verifies and stages the entire app, then atomically replaces the installed
bundle. Failed builds/signature checks keep the old app; an installation failure
fails the build. Existing files are replaced rather than merged, so removed
resources cannot linger in the installed app.

Normal Xcode Build/Run and `xcodebuild -project Cerebro.xcodeproj -scheme Cerebro
build` include installation. The default project target is also **Install
Cerebro**. Archives and Analyze do not install. For CI or build-only work, pass
`CEREBRO_INSTALL_AFTER_BUILD=NO`; isolated builds can instead set
`CEREBRO_INSTALL_DIRECTORY=/some/writable/directory`. Explicitly building only
the native `-target Cerebro` omits the dependent installer; use the scheme or
`-target 'Install Cerebro'` for installation. No sudo or desktop dialog is used;
the build user needs write access to the destination directory.

Installing does not stop or restart a running robot session. Relaunch Cerebro
to load the installed update. The existing Xcode Run handoff below still handles
switching between the production app and the debugger.

After building a signed Release configuration, enable the user LaunchAgent once:

```sh
./Scripts/install-cerebro-launch-agent.sh
```

The agent starts a show-availability supervisor at login. After a crash it
relaunches Cerebro in two seconds. The tenth consecutive crash opens the
circuit and stops automatic restarts until the agent is explicitly started
again or the user logs in again. A run lasting at least five minutes resets the
crash count. Intentional exits never trigger a restart. Cerebro also does not
restore AppKit window state, because hardware startup must not be blocked by a
stale-window crash dialog.
The shared Xcode scheme automatically unloads the production agent before a
Debug run and restores it afterward. A detached watchdog also restores the
production agent if Xcode or the debugged process crashes before the scheme's
post-action runs.

Run `python3 Tests/CerebroBuildInstallTests.py` for signed-bundle installation,
replacement, verification-failure rollback and scheme integration checks in
temporary directories; these tests never start Cerebro or access robot hardware.

Cerebro is the macOS controller and operator interface for the R.O.B. droid.

For iPhone-only stage operation, see [Follow without a robot monitor](docs/iphone-headless-follow.md).

For local CLI commands, camera/depth files, offline mission execution and passive
overnight profiling, see [Local robot control](docs/local-control.md).

<img width="2393" height="1063" alt="Screenshot 2025-08-05 at 3 58 58 PM" src="https://github.com/user-attachments/assets/951fcac3-bdcf-470d-927f-fce3f94018d1" />

## Training and camera recording

Use **Recording → Open Recording Control…** to start an explicit synchronized
training session or separate camera-footage recording. Training persists
timestamped face/belly RGB keyframes, lossless aligned depth, calibration,
rectified stereo views, RPLidar scans, local pose/odometry, tread commands, and
provenance-aware traversability labels. Autonomous commands are logged for
evaluation but cannot label their own images as training truth.

Face, belly, and optional Insta360 footage can be recorded independently at a
selected resolution, including sizes above the normal autonomy stream. The
manifest distinguishes requested/encoded dimensions from the camera's actual
observed source dimensions. See [Training sessions and camera footage](docs/recording-and-training.md)
for storage layout, label policy, resolution behavior, and recovery semantics.

## Base Arduino discovery

Base is the only Arduino role currently installed. At launch and when the
operator uses Refresh, Cerebro scans USB callout devices at 250,000 baud and
resets each candidate and passively waits for the existing firmware line
`BEGIN BASE STARTUP SEQUENCE`. The retired sketches identify themselves as
Head or Torso instead. Cerebro keeps only the Base-matching port, so a
different USB hub can change `/dev/cu.*` names without requiring a saved port
selection. No probe or command bytes are sent to unidentified boards, and no
Arduino firmware change or flash is required. Detection allows up to 15 seconds
for the existing IMU startup to finish.

Head and Torso names remain in the legacy interface for later cleanup, but
Cerebro does not automatically open them. The startup line is discovery metadata,
not authentication or evidence that wiring and motion safety have been tested.

## Existing IR obstacle warnings

No Base firmware flash is required for the current IR display. Cerebro recognizes
the existing `WARNING! FRONT`, `WARNING! BACK`, and corresponding blocking-error
lines. The SceneKit controller-input view highlights the front or rear sensor pair
in red for three seconds. When warnings become quiet it reports **clearance
unknown**, never **path clear**, because the legacy firmware emits no explicit
clear event or numeric distance. These grass-sensitive IR warnings are advisory;
RPLidar remains the source for room geometry and traversable-path decisions.

## Guided chess and game study

Build 3 adds **Development → Chess Study (Observe & Teach)…**, reviewed RGB-D
teaching data, a simple legal-move coach, and a bounded local CLI for status,
frame capture and small camera adjustments. It needs no pretrained chess
detector. See [the game-study workflow and command interface](docs/game-study.md).

## Python environment

Cerebro no longer assumes a developer-specific Python path. Open **Settings…**
from the button in the main window title bar or press **Command-,**
to configure the interpreter used by the DepthAI RGB-D service and bundled
Amber arm scripts.

The settings window can:

- select a Python 3.9+ executable or a virtualenv/Conda environment directory;
- use an automatically detected interpreter;
- create an app-managed virtual environment under
  `~/Library/Application Support/Cerebro/PythonEnvironment`;
- install or update the packages declared in
  `Cerebro/PythonRequirements.txt`; and
- validate both Python and the required `depthai` import. The camera service is
  pinned to DepthAI `3.8.0`, whose unified `Depth` node supplies aligned depth.

Package installation only occurs after the operator clicks an install/create
button. If a saved interpreter is deleted or inaccessible, Cerebro keeps
running, skips the affected Python task, and opens Python Settings instead of
raising an `NSTask` launch-path exception. Changing environments restarts the
RGB-D service with the new interpreter. The bundled `amber_api.zip` is added to
`PYTHONPATH` for arm scripts; compatibility between that vendor API and each
robot firmware/script remains a separate runtime requirement.

## Luxonis RGB-D camera

The old camera host exposed one RGB stream through UVC/AVFoundation, so it
could never deliver the OAK camera's calibrated depth image. Cerebro now runs
the DepthAI SDK in a supervised Python helper and receives timestamp-synchronized
RGB plus depth aligned to RGB over a local, user-only Unix socket. RGB enters
the existing `CMSampleBuffer` and Vision path. Depth is available in the
same `CameraFrameSet` as little-endian `UInt16` millimeters; zero is invalid.

Keeping DepthAI outside the Cerebro process is deliberate. A missing device,
USB disconnect, SDK exception, malformed IPC packet, or helper termination is
reported as camera state and retried with bounded backoff rather than crashing
robot control. `CameraManager` drops old frames while perception is busy and
retains AVFoundation as an RGB-only fallback for ordinary webcams. Legacy OAK
UVC fallback is explicit opt-in so it cannot race the SDK for exclusive device
ownership. Enabling that legacy option disables the DepthAI helper; only one
provider owns the OAK device at a time.

The integration targets Luxonis DepthAI `3.8.0`, the current stable release as
of 2026-08-01. See [Luxonis RGB-D integration](docs/depth-camera.md) for the
protocol, provider behavior, hardware validation checklist, and the tradeoff
between the current helper and a future native C++/XPC implementation.

## Vision Pro camera streaming

Cerebro can now vend the live RGB camera to a paired Vision Pro controller on
the separate `_robvideo._udp` / `robvideo/1` TLS 1.3 QUIC service. The initial
profile is H.264 AVCC over an ordered reliable stream, capped at 960 x 540,
20 frames per second, and 1.5 Mbps. Encoding starts only after an authenticated
operator requests a stream tied to that operator's currently live
`_robctl._udp` session.

Video has its own network connection, queue, framing, authentication domain,
and bounded send state, so a slow viewer cannot queue camera frames onto the
robot-control path. Camera delivery keeps only the newest pending source frame;
when the media sender falls behind, Cerebro drops unencoded raw frames without
building a backlog. Encoder drops and receiver recovery requests force a new
key frame. See [Vision Pro video transport](docs/vision-pro-video.md) for the
wire contract and the remaining Vision Pro adapter work.

## Text-only Apple Messages replies

Cerebro can opt in to new Messages from approved senders. **Settings… → Messages** configures the bridge. Each chat's text and allowed still images use local inference. Replies return to the originating conversation and confer no robot authority. The Messages bridge is separate from the [Copilot window](docs/chatgpt-copilot.md).

macOS does not expose incoming message bodies through the Messages scripting
API. The bridge therefore needs **Full Disk Access** to read the local Messages
database in read-only/query-only mode, and **Automation** permission to send a
reply through Messages. Grant Full Disk Access and restart Cerebro. An enabled bridge
checks Automation at launch and retries a slow check. Request undecided access in
**Settings… → Messages → Request Messages Automation Access**. [Check privacy access after reinstalling](docs/chatgpt-copilot.md#check-privacy-access-after-reinstalling). The bridge is disabled by default
and remains fail-closed when its sender allowlist is empty. Its cached state and
safe counts appear in the **Services** grid. See
[Messages AI bridge](docs/messages-ai-bridge.md) for setup, privacy boundaries,
failure states, and validation.

## Neck command safety

All manual, tracking, and Vision neck targets now pass through one command-space
gateway with hard bounds, a lower-tilt-dependent pan envelope, and configurable
upper-camera counter-rotation. Full pan is available for known active
lower-neck targets from `5000` through `6495`, including upright `6011`.
Targets below the band use the symmetric restriction; targets above it and an
off or unknown lower command use the −15.0°…+2.1° forward window. An explicit
pan-slider action can safely re-establish an enabled lower slider target in the
full-pan band after startup or reconnect before the pan envelope widens.
When the Maestro comes online—or after a deliberate Head recovery action with
an OFF/unknown axis—the service runs a configurable, validated three-phase
startup: pan stays OFF while lower/upper move to `6011`/`6906`, pan settles
forward at `5799`, and only then does the neck move to the `lean_forward` pose
at lower `7014` / upper `7698`.
Recognized-face and human-blob tracking begins inside the neck's currently
settled collision-safe pan envelope. If an outward correction reaches a
restricted edge, a known active neck animates through the safety gateway
toward the saved `fully_upright_right` or `fully_upright_left` limit. The lift
uses the mount-compensated `6011`/`6906` lower/upper values but advances pan
only 100 targets beyond the restricted edge. After that entry pose and its widened
envelope settle, proportional tracking resumes and approaches the saved pan
limit gradually. The vertical controller rebases around `6906`, avoiding a
post-lift camera jump. This reviewed pose can run when general neck calibration
has not yet been confirmed; arbitrary automatic lower-neck targets remain
blocked. The two saved pan values remain the final tracking limits (shipped as
`4000` right and `7652` left). After 15 seconds without a tracking update, the
non-preemptive safe centered sequence returns the neck to `lean_forward`.
Vision runs on the raw, unmirrored sample buffer, so a face on ROB's physical
right lowers the installed servo target and pans right. Each acquisition
preserves the current uncompensated upper-camera demand instead of jumping to a
fixed tracking tilt. Vision/follow tilt uses the saved posture anchors: upper
`6906` at lower upright `6011`, and the `lean_forward` upper target (`7698` by
default) at lower `7014`, with a smooth interpolation between them. Recognized
faces take priority over legacy human blobs, while the generic face detector
runs only as an acquisition fallback and body boxes run only when neither face
source is active. The observation filter follows a face approaching center
quickly and stops immediately inside the dead band; a softened response curve
further reduces pan and tilt corrections near center. Bounded pan/tilt
responses, 12-percent center dead bands and the live pan envelope limit
corrections. One tracking sender waits for each estimated Maestro pulse ramp
before accepting another correction; the passive renderer cannot resend its
targets, and unchanged neck commands are suppressed. See the
[startup/tracking diagnostic procedure](docs/neck-command-safety.md#isolating-startup-and-face-tracking-stutter).
**Settings → Tracking** provides live horizontal
and vertical speed sliders. Horizontal ranges from `1500` to `6000` raw targets
per second with a `1500` default. Vertical ranges from `400` to `2000`, with a
`400` default; downward correction runs at one fifth of the selected vertical
speed and stays inside a 40-target upper-camera range to avoid the prior dip.
Upward centering uses the upper camera's 200-target acquisition range and does
not change lower-neck posture after full-pan clearance. The
separately controller-authorized follow mode retains its reviewed
upright/full-pan preparation sequence.
The **Servos → Open Servo Control…** window edits named camera positions,
servo-sequence phases, and relative `YES`/`NO` gestures. Gesture deltas are
applied around the current pose, so a nod or head shake remains relative to
who ROB is already facing. Every action remains subject to the live neck
safety window.
The Head panel also has a persistent **Keep upright** toggle for coupled
lower/upper camera commands. The torso readouts show commands sent, not
measured shaft positions; calibration and physical supervision are still
required. See
[Neck command safety](docs/neck-command-safety.md).

## Supervised Amber arms, grippers, and wake-up

**Settings → Arms** offers one 15-minute supervised left-arm session at launch
and wake. ROB asks **“Can I move my arms?”** Authorize it once by saying
**“yes, proceed”** to its local microphone, or approve on the paired controller.
The complete scope remains in Settings/controller details. Preparation,
bounded gestures, local search/recycling and empty-arm lowering then share that
session without per-routine or per-waypoint approval. Stop ends the session.
The experimental **Recycle can → orange bucket** task uses on-device vision,
neck sweeps, RGB-D confirmation, pointing assistance and local IK; no live cloud
conversation is required. Search-only and hanging-arm inspection never activate
an arm and need no arm grant. Returning empty arms to hanging also runs without
another approval, while retaining the registered route and feedback checks.
Placement remains unverified pending physical commissioning. See
[local recycling and spoken sessions](docs/local-recycling-task.md).

Development mode now includes **Amber Arm Diagnostics…** for authenticated
telemetry, modes, bounded arm actions, per-session gripper calibration/control,
plots, and controller-stack recovery. The diagnostics window keeps explicit
**Calibrate Left…** and **Calibrate Right…** controls visible together and shows
left/right position, velocity, current, and sample-age graphs simultaneously.
Vision Pro can operate either gripper
only after its calibration command has been accepted locally in Cerebro; force
is shown as a conservative vendor intensity, not measured newtons.

**ROB Wake-Up Calibration (Dry Run)…** previews the ordered WALL-E-like startup
concept without sending actuator commands. It distinguishes measured B1 arm
feedback from acknowledgement-only grippers and from legacy mechanisms that do
not yet have a bounded stop and measured-outcome adapter. See
[ROB wake-up calibration](docs/rob-wake-up-calibration.md) and
[Amber gateway deployment](docs/amber-gateway-deployment.md).

## System tools

At launch, Cerebro also checks for `sshpass`, which is required by the existing
Amber password-authenticated SSH controls. It searches the GUI process `PATH`
and standard Homebrew locations (`/opt/homebrew` on Apple Silicon and
`/usr/local` on Intel) as well as the default MacPorts location
(`/opt/local/bin`). Cerebro never starts a package installation at launch.

When `sshpass` is missing, open **Settings…** and explicitly choose Homebrew or
MacPorts. Homebrew installation runs only after the operator confirms the exact
`brew install sshpass` command. The standard MacPorts workflow requires
administrator authorization, so Cerebro displays and copies
`sudo /opt/local/bin/port install sshpass`, opens Terminal, and leaves password
entry to macOS; Cerebro never receives the administrator password. Before
offering that privileged command, Cerebro requires the canonical MacPorts path
and verifies that it and its parent directories are root-owned and not writable
by a group or other users. If the selected package manager is absent, Cerebro
opens only its official installation page and does not bootstrap it. The
`sshpass` Homebrew formula and MacPorts port
are documented at <https://formulae.brew.sh/formula/sshpass> and
<https://ports.macports.org/port/sshpass/>.

Until `sshpass` is available, Amber log connections are skipped without
crashing. Cerebro rechecks when the app becomes active and then resolves either
the selected package manager's installation or any valid `sshpass` on `PATH`.
The SSH login password is supplied to `sshpass` through an anonymous pipe
instead of the process argument list. SSH connection attempts also use bounded
connect and keepalive settings so an unreachable robot does not wait forever.

Amber SSH connections automatically save a first-time host key using OpenSSH's
[`StrictHostKeyChecking=accept-new`](https://man.openbsd.org/ssh_config#StrictHostKeyChecking).
This covers the arm log/core controls, gateway tunnel, and stack recovery, so a
new controller address does not require a Terminal prompt before use. The key is
remembered in the SSH known-hosts database (normally `~/.ssh/known_hosts`). A
different key for a previously trusted address is still rejected; Cerebro does
not delete or overwrite trusted keys. If a controller was reinstalled or its
address was reused, verify its new fingerprint before updating that entry.
`Host is down` is a separate reachability error: power on the Amber controller
and check its configured address and network connection before reconnecting.

The optional Pololu `ticcmd` controls likewise validate the executable and
report an unavailable tool instead of raising an `NSTask` exception. A custom
path can be supplied with the `ROBTiccmdExecutablePath` user default.
Conversation and front-camera attention work with the RPLidar scanner powered off. To keep Cerebro from reopening the optional RPLidar companion after launch or wake, set `defaults write com.orbitusrobotics.Cerebro ROBRPLidarAutoLaunchEnabled -bool NO`. Set it to `YES` and relaunch Cerebro to resume the existing helper supervision. When enabled, Cerebro looks in the system and user Applications folders or at `ROBRPLidarApplicationPath`. The preference controls the helper app. The scanner has its own power control.

Every compiled subprocess launch uses the same final preflight: the executable
path must be absolute, present, not a directory, and executable immediately
before launch. Launch failures and legacy `NSTask` exceptions are converted to
recoverable errors, so a missing optional dependency disables only its feature
instead of terminating Cerebro.

For the September 25 demo, see the current
[IK, chess, loiter and performance assessment](docs/maker-faire-2026-robot-intelligence.md).
It records the dual-arm boot URDFs, the new **URDF Pose IK** workbench,
Foundation Models in Show mode, approved arm cues, and bounded Gemini loiter
commands. Physical chess and whole-body choreography still depend on the
calibration now in progress.

The development build includes an operator-started [Gemini Live one-frame comparison](docs/chatgpt-copilot.md#compare-with-gemini-live). Operator text uses the [ChatGPT Copilot](docs/chatgpt-copilot.md). On-device Apple Speech supplies addressed transcripts. Background stage and social prompts use the existing local conversation path. **Run Offline** plays authored show cues and **Run Local** uses the configured local stage director. The [Gemini protocol reference](docs/gemini-robotics-live.md) records behavior in earlier builds.

The robot/controller control plane now defaults to `_robctl._udp`: a reliable
QUIC stream over UDP with TLS 1.3, an exactly pinned Cerebro certificate, and a
fresh challenge/proof using a 256-bit pairing secret. Identity and pairing
material are stored in Keychain.
The old `_roboNet._tcp` name and plaintext UDP framing exist only in an explicit
legacy adapter and are disabled by default. There is no automatic downgrade.

On first launch, Cerebro creates its persistent transport identity and a
server-side device registry. Click **Manage Paired Devices…** below the camera
view and issue a new code for either an operator ROBController or a telemetry-only
RPLidar publisher. Use a fresh code for every device; each has an independent
ID, secret, role, and revocation record. The code is not logged or placed in
Bonjour. Bonjour advertises only the protocol version, ALPN, and non-secret
robot ID, so each client selects its paired robot rather than the first
discovered service.

The RPLidar app accepts only a `lidarPublisher` credential and sends compact
binary scan frames. Same-Mac scans prefer the shared App Group Unix socket and
automatically use the already-authenticated QUIC connection when local IPC is
unavailable or fails. Full occupancy maps stay local to the RPLidar app instead
of consuming the control link. Cerebro resolves the role from its own Keychain registry, so
editing the role in a copied pairing payload cannot grant control authority.
Revoking a device persists a tombstone, disconnects its live session, and does
not disturb unrelated paired devices.

The separate **Autonomy** control in ROBController authorizes one bounded
session instead of requiring approval for every planner tick or conversational
gesture. The `social_roam` profile uses fresh RPLidar scans, captures the
activation pose as the center of a designated radius, keeps tread speed low,
turns around nearby obstacles and can use local dialogue for social interaction. A manual control request or explicit
Autonomy stop ends the session. Cerebro restart also defaults to autonomy off.

The same control can select a nearby OpenStreetMap destination. ROBController
uses an explicit Nominatim search; Cerebro computes a pedestrian Valhalla route
from ROB's own location and fuses route heading, belly depth, and fresh RPLidar
before emitting tread commands. Terrain acceptability is learned automatically
from manually driven ground that RPLidar odometry later confirms ROB crossed;
no camera frames or manual annotations are persisted. See
[controller-activated autonomy](docs/controller-activated-autonomy.md) for the
50 m pilot boundary, provisional heading alignment, confidence gates, endpoint
configuration, and validation requirements.

`ROBSerialBox` now expires 5 Hz controller snapshots after three missed updates.
It writes one neutral/braked base frame and then stops USB writes, allowing the
existing Arduino heartbeat deadman to de-energize the treads instead of keeping
it alive with a stale nonzero command.

The Copilot can request a bounded left-arm can-recycling routine, right-arm pickup and hold, or a grasp for an object already between the jaws. Admission depends on the chosen operation and current sensing, registration, clearance, ownership and approval. Physical grasp and placement require observed evidence. [Supported Copilot actions](docs/chatgpt-copilot.md)

For current operator conversation setup, see the [ChatGPT Copilot guide](docs/chatgpt-copilot.md). To greet arrivals locally and center the head on visible people, see [Greet people and turn toward them](docs/chatgpt-copilot.md#greet-people-and-turn-toward-them). Local perception and authenticated controller video are independent of operator chat.
See [Gemini robotics, stage-show, and local action plan](docs/gemini-robotics-stage-action-plan.md)
for the show workflow and phased gesture, robot-state, URDF, IK, RGB-D, and
offline-model architecture.
See [local improvisation provider](docs/local-improvisation-provider.md) for
llama.cpp launch/setup, runtime modes, schema and fallback behavior, diagnostics,
validation commands, and the native MLX Swift adapter seam.
See [local face identity](docs/face-identity.md) for consent-based enrollment,
encrypted biometric storage, headless recognition, name recall, deletion, and
the strict separation between an administrator identity label and controller
authorization.
See [ROB control transport v2](docs/rob-control-v2.md) for pairing and migration,
and [controller-activated autonomy](docs/controller-activated-autonomy.md) for
the current behavior and the arm/servo integration roadmap.

## Robot geometry calibration

**Development → Robot Geometry Lab (Simulation)** provides a SceneKit workbench
for body and arm mounting transforms, joint previews, scan registration, LACT
anchor geometry, approximate collision envelopes, and URDF export. It includes
position-only ball-reach previews and optional calibrated-depth overlays. It
does not issue actuator commands or grant motion authority. The same sources
build an independent offline app with `Scripts/build-robot-geometry-lab.sh`.

Start with the [capture and commissioning guide](docs/calibration/capture-and-commissioning.md)
and [explicitly uncalibrated model drafts](robot_description/README.md). Hanging
startup angles and session encoder references remain separate from fixed URDF
mount geometry. Run `Scripts/test-robot-geometry.sh` for the geometry fixtures.
See the [validation and remaining commissioning work](docs/calibration/implementation-status.md)
before using the draft outside the offline workbench.
