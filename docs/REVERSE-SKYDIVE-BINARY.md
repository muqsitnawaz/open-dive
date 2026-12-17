# Reverse engineering the Skydive binary

Read-only local analysis of the installed app on the author's laptop, Dec 15 2026.
No launch, no modification, no sign-in, no tokens read, no code copied.
Method: bundle inventory, Info.plist, codesign entitlements, otool -L,
strings with targeted greps. Counts below are strings hits in the main
Skydive binary, 59,717 strings total, 18 MB arm64 Mach-O.

## What it is

- Separate native Swift app, not Electron, not a mode inside the
  ChatGPT renderer. Bundle id com.openai.sky.dive, version
  26.1213.1002518, build 1002518, min macOS 26.0, 43 MB total.
- Signed Developer ID Application: OpenAI OpCo, LLC, team 2DC432GLL2,
  timestamp Dec 13 2026. Commit SHA in Info.plist: 8669f6d1.
- Shipped inside ChatGPT.app at Contents/Resources/Skydive.app, with
  Hyperdrive.app as a symlink to Skydive.app. The copy under
  ~/.agents/.codex-homes/0.153.4/.codex/skydive/Skydive.app is the
  same version and commit. ChatGPT.app itself is 1.5 GB, Electron /
  Codex framework, app.asar, cua_node, codex-cli.
- Info.plist flags: SkydiveSupportsBackgroundLaunch,
  SkydiveSupportsHostReturn, SkydiveSupportsSettingsHelper,
  SkydiveSupportsWorkspaceLaunch. Mic and screen capture usage
  strings are in the plist.
- Helper: Contents/SharedSupport/SkydiveHelper.app, 249 KB,
  com.openai.sky.dive.agent, LSUIElement, LaunchAgent with
  RunAtLoad, KeepAlive on unsuccessful exit, Mach service
  com.openai.sky.dive.agent. This is the always-on agent that lets
  ChatGPT launch Skydive in the background.
- Entitlements: app group 2DC432GLL2.com.openai.sky.Skydive,
  automation apple-events, device audio-input. Group containers on
  disk also include 2DC432GLL2.com.openai.sky.CUAService.

## Frameworks, the latency tell

Only one bundled framework: LiveKitWebRTC.framework.
Everything else is system: ScreenCaptureKit, VideoToolbox,
AVFoundation, CoreMedia, Metal, ApplicationServices, Carbon,
IOKit, Network, SwiftUI.

That is the whole architecture in one line: native capture,
hardware encode, WebRTC transport. No screenshot files, no
request-response loop.

Swift modules visible in strings: Skydive, SkydiveTransceiver
(20 hits), DesktopControl (73), DesktopCapture, DesktopCodec,
DesktopVideo, DesktopAudio, DesktopInput, DesktopSession,
ComputerUseCore, AccessibilitySupport, SkyPermissions, SkyUI.

## Transport: Transceiver over WebRTC

- Endpoint in binary: https+skydive-v1://chatgpt.com/realtime/sd
  and path /realtime/sd. That custom scheme is the signaling URL.
- Other URLs: chatgpt.com/backend-api/conversation/voice/skydive/
  feedback/complete, backend-api/tbo/primary, backend-api/wham/usage,
  ces/v1/rgstr, pricing/credits?source=skydive, ab.chatgpt.com,
  api.openai.com/auth, api.openai.com/profile. No model name in
  the binary: gpt-6 hits 0, terra hits are only characterRange
  false positives. Model selection is server side. Local keys exist
  for skydive.modelName, skydive.modelSpeed., skydive.reasoning,
  skydive.startupModels, so speed and reasoning are client settings
  sent to the server, not a local model.
- WebRTC strings: 34 hits. Reserved channel flow: "Skydive WebRTC
  reservation v1", "Used the reserved WebRTC answer", "Reserved
  WebRTC channel did not open. Trying a regular offer", "Transceiver
  refused the WebRTC reservation (STUN ...)", "Transceiver rejected
  the WebRTC offer (HTTP ...)". Speculation, marked as such: the
  client pre-negotiates a WebRTC session before the user speaks, so
  session start does not pay ICE plus DTLS plus offer/answer latency.
  That is a copyable trick.
- Field trials string: WebRTC-ForceDtls13, WebRTC-Sctp-Snap,
  WebRTC-IceHandshakeDtls, WebRTC-ProbingScreenshareBwe/2.0,2875,
  80,40,-60,3, WebRTC-Pacer-PadInSilence,
  WebRTC-Bwe-ProbingBehavior/min_packet_size:0. Screenshare-tuned
  bandwidth estimation and pacing, not default WebRTC.
- Data channel: SkydiveDataChannel, LKRTCDataChannel delegate,
  session.created handshake over it, telemetry key
  data_channel_open_to_session_created_ms. Actions and events ride
  the data channel, media rides RTP tracks.
- Telemetry keys include firstTokenMilliseconds, timedTokens,
  decode samples. They measure token latency client side.

## Video up

- ScreenCaptureKit capture, PaddedScreenCapture,
  ScreenCaptureSettings, hide own windows from capture.
- H.264 only in strings: LKRTCVideoEncoderH264, H264AnnexBSamples,
  DesktopCodec, PrepareH264. VP8 hits 0. "Cannot negotiate Opus
  and H.264" is an error string, so the negotiated pair is fixed.
- Config keys: skydive.displayFrameRate, fpsCap, configuredFPSCap,
  ModelVideoCadence, "Choose a remote video scale of at least 64 px
  that fits the model video budget", "Local video encoding cannot
  keep up. Choose a lower FPS." So frame rate and scale are capped
  to a model video budget, not sent at full display rate blindly.
  Exact FPS value is not in strings, it is a setting or server value.
- ExternalScreenEncoderFactory, ExternalScreenFrame, FrameMetadata
  in SkydiveTransceiver: frames carry metadata, likely timestamp
  and geometry, so the server can map picture coordinates back.
  Speculation on metadata contents.

## Audio up and down

- "Skydive audio requires 48 kHz stereo PCM", Opus encoder,
  skydive.opusPacketMilliseconds, skydive.audioSampleRate,
  skydive.audioWindowSeconds, nativeMic, sendSystemAudio,
  saveVoiceAudio, saveSystemAudio. Voice is a media track, not
  transcribed locally first. No local STT framework in otool output.

## Actions down: a text command syntax

This is the most copyable finding. The model does not emit JSON
tool calls per click in the client strings, it emits a compact
text command language, DesktopCommandSyntax, parsed locally:

- move X,Y [SPEED], relative + or - offsets, absolute must be
  within the picture
- confirm MILLISECONDS X,Y, confirm.cancel
- Drawing: circle CX,CY,R, line X1,Y1,X2,Y2, arc, polyline,
  label X,Y : TEXT, platter X1,Y1,X2,Y2, with color, stroke,
  width, id. "Drawing sizes use picture pixels, the same units
  as click coordinates." "Use picture coordinates. 100 picture
  pixels span ..." truncated in strings.
- Drag guidance in prompt strings: hold button, one timed move,
  intermediate waypoints for remote drags.

Picture coordinates, not 0-1000 normalized and not AX refs, for
clicks. That matches vision grounding on the video frame.

Input synthesis, two paths: IOHIDPostEvent plus HID Manager
(IOHIDMouse, 19 IOHID hits, "Allow Skydive in Accessibility to
use IOHIDPostEvent") and CGEvent (43 hits, cgEvent,
cgEventPointerLock). Settings choose between them. IOHID is the
low-level path, CGEvent is the fallback.

Pacing is explicit: DesktopControl/ClickPacing.swift, InkPacing,
Click Quiet Period, Keyboard Quiet Period, Pointer Quiet Period,
skydive.clickQuietPeriodMilliseconds,
skydive.keyboardQuietPeriodMilliseconds,
skydive.pointerQuietPeriodMilliseconds,
skydive.textEventMilliseconds. Extra time before clicks after
the user moves the mouse, and similar user-input override rules.
So 300 clicks/min is paced, not raw HID spam, and user input
pauses the agent.

## Accessibility: yes, but as context

AX is present and serious: AccessibilitySupport, AXUIElement
protocol, LMReadableElement, UIElementTree,
UIElementTreeTransaction, UIElementTreeInvalidationMonitor,
UIElementTreeRevision, MacUIElementTreeTransformation,
AccessibilityDifferenceLineBudgetExceeded, ComputerUseCore
AccessibilityNode, AccessibilityRenderingContext.

Reading: a live AX tree with revisions and invalidation, rendered
into LM-readable text with a difference line budget. That is
incremental AX diffs to the model, not a full tree dump per step.
Our computer describe dump was 0.44 s and 411 KB for 513 elements.
They avoid that cost with transactions, revisions, and a diff
budget. Clicks still use picture coordinates, so AX is grounding
context and verification, vision is the pointer. Speculation on
the exact split, evidence is module and type names only.

## Safety in the client

- "Checking this action for safety", "Action blocked by
  auto-review", "Task stopped for safety", SafetyOutcome,
  computer.safety.started, computer.safety.finished,
  "A review is pending. Click or press a key when ready, or use
  confirm cancel to dismiss it."
- confirm MILLISECONDS X,Y is a timed confirmation command.
- Local history: SQLite tables for history_entries, tasks,
  context_inputs with audio and video flags, token_bytes,
  model_text. Task retention setting skydive.taskRetentionDays.
  We did not read the databases.

## Overlay and ink

DesktopDrawingOverlay, DrawingLabelLayer, InkTracking,
InkMotion, SubmittedInk.metallib, Metal shaders BlossomSurface
and DockMotionBlur, CUACursor.tiff, VirtualCursor,
SharedControlCursorPanel, AgentCursorView. Drawing is a native
Metal overlay, not a web view. That is how annotation stays at
display rate without touching the target app.

## What OpenDive should copy next, in order

1. Persistent session, not per-step calls. WebRTC or WebSocket
   with a pre-negotiated reserved channel, media up, compact
   text commands down. Our Cerebras call per grounding is 0.94
   to 1.86 s. Their per-action cost is a data channel message.
2. Compact text command syntax with picture coordinates:
   move, click, confirm, type, key, scroll, drag, draw.
   Cheaper to generate than JSON, streamable token by token,
   parse and execute as tokens arrive.
3. Incremental AX diffs with a line budget, warm tree in a
   local daemon, LM-readable rendering. Kill the 0.44 s full
   describe dump.
4. H.264 hardware encode with a model video budget: cap FPS
   and scale to what the model can consume, frame metadata
   with timestamp and geometry.
5. Opus voice track at 48 kHz, no local STT wait.
6. Click pacing and quiet periods, user input override.
   Safety confirm as a first-class command.
7. IOHIDPostEvent input path with CGEvent fallback.

Honest gap: we cannot copy Terra, internal activation probes,
or their server. We can copy every client trick above, and the
client is where most of the 200 ms budget is won or lost.
