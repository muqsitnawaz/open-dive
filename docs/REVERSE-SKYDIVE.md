# Reverse engineering Skydive: how 300 clicks per minute works

Date: 2026-12-15. Status: reconstruction from public sources, not OpenAI
source code. OpenAI has published no Skydive technical paper and no
server internals. Sources are separated below into official claims,
third party teardowns, and inference. Where a number is inferred, it
says so.

## Headline

300 clicks per minute is not a faster screenshot loop. It is the
removal of the loop. Skydive is a persistent full duplex session: the
Mac streams desktop video and microphone audio up continuously, and
the model streams small action, overlay, and speech events down
continuously, including while its own actions are executing and while
the user is still speaking. The model never waits for a screenshot
request, a speech to text pass, or a tool result to start seeing the
next state. That, plus a model trained inside that exact harness, is
the whole trick. A per click cloud API call cannot reach 200 ms, as
our own experiment 4 showed: 0.94 s to 5.95 s per Cerebras call.

The second headline: 300 per minute is a synthetic reaction ceiling,
not sustained useful work. OpenAI's own end to end number is OSWorld
2.1 at about 2 minutes per task versus about 11 minutes for the old
loop, about 5x, not 26x. Apps, page loads, and animations become the
bottleneck once reaction drops under about 300 ms.

## What OpenAI officially claims

- Launched 2026-12-14 in the ChatGPT desktop app for macOS, Pro users
  outside EEA, UK, and Switzerland, plus Business Premium globally.
- Model is GPT-6.1 Terra, the same base model as legacy ChatGPT
  computer use, in a fast continuous streaming harness. No model
  choice. Not GPT-6.3 Astra.
- Input is a live video feed of the entire desktop, seen continuously
  including while actions run. Voice goes in as a stream of audio
  tokens, no separate speech to text step. It often starts the first
  step while the user is still describing the task.
- Reaction time, new screen information to click: 17x faster on
  Default and 26x faster on Fastest versus GPT-6.1 Terra in the old
  computer use feature. Staff (Hanson Wang, to TechCrunch) put
  Fastest at about 300 clicks per minute. Secondary reporting
  reconstructs the baseline as about 12 clicks per minute, about
  4.7 s per click, giving about 210 per minute Default (about
  285 ms) and about 322 per minute Fastest (about 186 ms). Treat
  210 and 322 as reconstructions, 300 as the staff figure.
- OSWorld 2.1: about 2 minutes per task versus about 11 minutes,
  similar accuracy. Exact Skydive accuracy, task count, and runs are
  not published. Terra offline maximum effort is reported at 74.2
  percent on OSWorld 2.1, which is a model score, not a Skydive
  score.
- Overlay: it can draw graphics, circles, text, and annotations over
  the screen to teach or point, not only click. Overlay text color
  is user adjustable by voice.
- Control: user input always wins. Moving the mouse takes over.
  Stop button, Escape twice, or the session shortcut ends it. It
  pauses a few seconds for review before sending a message or
  permanently deleting files.
- Permissions: Screen Recording to see, Accessibility (or Device
  Control) to click and type, microphone optional. No Full Disk
  Access.
- Privacy: screen video and microphone audio are never stored.
  Transcript, a text summary of the screen, and an action log may be
  kept if a safety check flags a concern.
- Cost shape: draws on ChatGPT and Codex allowances. Reported full
  allowance use is about 5 hours per week on Pro 100, 10 on Pro 200,
  25 on Pro 500 Default, and only 2.7 hours per week on Pro 500
  Fastest. Continuous inference is the expensive part, and Fastest
  costs roughly 9x Default per hour by quota.

## Transport, from teardowns

OpenAI staff (Justin Uberti) said the transport is WebRTC. An
unofficial Rust client, colonelpanic8/freefall (not the Walid
Boulanouar Freefall clone, a different project with the same name),
reverse engineered the wire protocol against macOS build
26.1213.1002518 and published notes. This is third party evidence,
not an OpenAI spec, and it can break on any server update. Do not
build on the undocumented endpoint; it risks breakage and account
enforcement. What it reveals about the architecture is still the
best public evidence we have:

- Signaling: JSON offer posted to chatgpt.com/realtime/sd, SDP
  answer back, then a WebRTC peer. Offer declares type skydive,
  reasoning effort low, monotonic timing and frame freshness flags,
  and drawing support for ink and annotations.
- Video up: one way H.264, 90 kHz clock. Client analysis elsewhere
  reports zero B frame encoding, which matters: B frames need future
  reference frames and add 67 to 133 ms or more of lookahead at
  30 fps, which alone would eat a third to two thirds of a 200 ms
  budget. Low latency streams use IPPP, no B frames.
- Audio: bidirectional Opus, 48 kHz, 20 ms frames. Voice in as
  audio tokens, speech out on the same session.
- Commands down: UTF-8 JSON over a pre negotiated ordered SCTP data
  channel, stream 0. Events include computer.commands (batched
  pointer moves, drags, key holds, typing), computer.ink (text,
  pen, eraser overlay tools), computer.safety.started and finished,
  and computer.hangup.
- Client replies computer.command.results with monotonic microsecond
  timestamps, after verifying a fresh video frame before executing.
  Frame freshness gating is how stale coordinates are rejected.
- Text input rides the same session as input.text.append, so voice
  and text switch mid session with no reconnect.

Frame rate: the stream is reported at 30 fps capture. Christian
Sparks (Omnara, ex Cloudflare) blind tested Fast mode, not Fastest:
five digits flashed in one second, Skydive recalled four, for an
effective perception rate of about 3 to 5 fps. In a separate test it
clicked a dot 502 ms after the dot turned green. So transport runs
at 30 fps, model perception effectively samples at 3 to 5 fps, and
a single visual change to click in Fast mode measured about 500 ms,
not 186 ms. The 300 per minute figure is a Fastest mode synthetic
moving target ceiling. Both can be true: pipelined clicks on a
known moving target can sustain 5 per second while a cold reaction
to a surprise change takes about 500 ms in a slower tier.

Why 30 fps up still helps if perception is 3 to 5 fps: the newest
frame is always already on the server when the model samples. There
is no capture request, no upload wait, and no stale screenshot from
before the last action. Freshness, not frame count, is the win.

## Model and safety, how it decides fast

- Same Terra base, different training and harness. Analysis of the
  launch points to co design: continuous video, raw voice, tiled
  multi display frames, and compact action sequences are in the
  model's training distribution, and the team trains with RL inside
  the real time harness, including starting mid sentence, braking on
  barge in, and yielding on mouse preemption. An external wrapper
  around a turn based model does not get these reflexes for free.
- Reasoning effort in the protocol offer is low. There is no room
  for verbose chain of thought in 200 ms: at 200 tokens per second
  decode, a 50 ms decode slice is about 10 tokens. Actions must be
  compact primitives, likely constrained decoding, emitted
  incrementally so overlay and text render while discrete clicks
  wait for readiness and safety.
- Safety is two stage and synchronous. Stage one is a probe on the
  model's internal activations, larger than usual probes, running
  in real time on the inference engine, scoring token by token and
  flagging possible misbehavior. Stage two is a sped up reasoning
  monitor that reviews flagged actions and can block before
  execution. OpenAI's published probe work describes residual
  stream activations from a middle layer, an MLP plus attention
  probe, streaming logits, and escalation to a reasoning model on
  threshold. Prompt by prompt checks were explicitly infeasible at
  this speed.
- Local preemption is the third tier: mouse movement pauses
  immediately on the client without a server round trip and reports
  back, double Escape aborts. Human review gates cover send and
  delete.

## Grounding: vision first, AX hybrid, unconfirmed mix

Public evidence points to vision first with an OS hybrid client:

- The wire protocol carries pixels up and coordinates plus input
  verbs down. The unofficial client ported to Linux, Windows, and
  Android quickly precisely because the cloud model consumes pixels
  and emits coordinates; platform code is only capture, synthetic
  input, and click through overlay. That proves vision grounding
  alone is sufficient for the server.
- macOS client static analysis (Gao Chenyan, via Folkbench) reports
  components named MultiDisplayComposition (active display high
  resolution, secondary displays tiled as thumbnails in one frame),
  DisplayFrameFence (frame generation counter so coordinates from a
  previous display layout are rejected), and ComputerUseCore with
  pruned Accessibility diffs for native and Electron or Chromium
  trees. Static analysis proves the client can compute AX diffs. It
  does not prove how often the cloud model consumes them. That
  needs black box ablation nobody has published.
- Accessibility permission is required, but that permission also
  gates synthetic input on macOS, so its presence does not by
  itself prove AX grounding.
- Canvas apps in demos (Blender, Figma, video editors) have sparse
  or empty AX trees, so vision must carry those. Structured apps
  could be faster and more reliable with AX refs, which is where an
  open stack can beat a pure vision design.

How it avoids a full screenshot plus model call per click: it never
makes one. Frames are already streaming, the model session and its
KV cache persist across actions, unchanged screen regions can be
pruned server side (inference, not disclosed), and the next action
is planned while the previous click executes and while the resulting
frame is already in flight. Verification is the next streamed
frame, not a new request. Pipelining plus persistence is the
difference between 200 ms and 2 s.

## Overlay, interruption, barge in

- Overlay is a first class output channel, ink commands over the
  data channel rendered in a transparent click through window:
  circles, pen strokes, text labels, eraser, annotations clear.
  Teaching mode points instead of acting.
- Voice barge in works because audio tokens are always flowing into
  the same session. A correction spoken mid action lands in the
  model's next input chunk. Reference full duplex designs use about
  200 ms micro turns: a correction arriving before the chunk
  boundary can change the next action, one arriving just after it
  can only cancel the following one, and only if local injection
  has not committed. Local mouse preemption covers that race.
- Opensky's clone work shows the open source version of the same
  idea: a generation counter. Moving the mouse more than 6 pixels,
  typing, or pressing Stop advances the counter, and any late model
  reply from an old generation is discarded instead of clicking.

## Latency budget to 200 ms

Back calculated from 300 per minute. Stage figures are engineering
estimates consistent with the sources above, not OpenAI disclosures.
OpenAI has not published a per stage breakdown.

| Stage | Estimate | Basis |
|---|---|---|
| Capture, ScreenCaptureKit frame | 5 to 15 ms | 30 fps frame interval is 33 ms, capture itself is faster |
| H.264 encode, zero B frame | 5 to 15 ms | Hardware encode, no lookahead |
| WebRTC uplink | 15 to 40 ms | Same region, jitter buffer kept small |
| Server decode and delta visual prefill | 20 to 40 ms | Only changed patches, persistent KV |
| Model decode, compact action | 30 to 60 ms | About 10 tokens at 200 tok/s in 50 ms |
| Safety probe, inline | 5 to 15 ms | Probe runs on activations during decode, mostly parallel |
| Data channel downlink | 15 to 40 ms | Same path as uplink |
| Client freshness check and HID injection | 5 to 15 ms | Local, no round trip |
| Display and app response | 16 to 50 ms | One to three frames at 60 Hz, app dependent |
| Total | about 120 to 290 ms | Center near 200 ms, tail explains 502 ms Fast test |

Honest gaps: server visual tokenization, patch pruning, attention
layout, action vocabulary, inference hardware, and exact tier
differences between Default, Fast, and Fastest are undisclosed.
Anyone quoting exact Skydive stage numbers is guessing. The budget
above shows the shape: no single stage can exceed about 60 ms, and
network plus model together must fit in about 120 ms. A request
response API with TLS setup, full image prefill, and JSON tool
output starts at 900 ms on a good day, per our experiment 4 and
Opensky's 1.16 to 1.31 s Gemini Live first action medians.

Sustained rate versus reaction: 300 per minute needs the pipeline
full, planning click N plus 1 while click N executes. Cold reaction
to a surprise is one full trip through the budget, which is why a
502 ms Fast mode dot test and a 300 per minute Fastest ceiling do
not contradict each other.

## What the clones inferred, and their ceilings

- Freefall (Walid Boulanouar): change gated ScreenCaptureKit
  frames, about 1 fps to the model in Live mode, push to talk,
  partial transcripts, acts while you talk, AX element tables with
  drift checks, background AX press so the pointer never moves.
  Simulated benchmark upper bound about 24 to 29 actions per minute.
  No real model latency or OSWorld published.
- Opensky (Saad Kamal): best published clone numbers. Local command
  path with no screenshot: 266 ms speech end to page scroll, of
  which 260 ms was deliberate endpoint silence in the earlier test.
  Vision path: Gemini Live median 1.16 to 1.31 s to first validated
  action, video capped at 1 fps by Google. Local Qwen3-VL 2B
  pointing 1.14 s. Generation counter for takeover.
- localdive: AX first, separate Deixis grounding model, at most
  1 fps sampler, no system latency published.
- Common ceiling: public realtime APIs cap video at 1 fps
  (Gemini Live) or take discrete images (GPT Realtime), and local
  vision models take over 1 s to point. Nobody open has a 3 to 5 fps
  effective perception stream into a model trained for it. That is
  the gap, not capture or clicking, both of which are fast locally:
  agent-desktop measured about 259 clicks per minute of pure tool
  execution with AX refs and no model.

## Replicable open source versus not

Replicable now with computer-cli, ScreenCaptureKit, and AX:

- Persistent session instead of turns: continuous capture, change
  gating, frame generation counter, stale coordinate rejection.
- Zero B frame H.264 over WebRTC, Opus 20 ms audio, JSON commands
  on a data channel, monotonic timestamps, command results.
- Overlay window with ink, text, and annotation clear.
- Local preemption: mouse move, keypress, double Escape, generation
  counter discarding late replies.
- AX first grounding with semantic press by element ref, warm AX
  tree in a persistent daemon answering targeted queries in
  milliseconds instead of a 440 ms full describe dump (our
  experiment 4). This is the single biggest open win: structured
  apps do not need vision at all.
- Instant local grammar for commands that need no screen: scroll,
  open app, switch window. Opensky measured 266 ms end to end.
- Pipelining: plan the next step during click execution, verify
  from AX change events or the next streamed frame, batch compact
  actions line by line as they stream.
- Safety shape: fast local action classifier plus confirmation
  gates for send, delete, pay, plus action log. Same shape as
  OpenAI's, weaker signal.

Not replicable without OpenAI internals:

- Internal activation probes. They need Terra's residual stream.
  An external classifier sees only inputs and outputs and will be
  slower and less accurate. Cerebras and local Mini expose no
  activations.
- A model trained and RL tuned inside the streaming harness.
  Inkling 2 Small on Cerebras is text plus image in, text out,
  request response. Inkling 2 Mini locally is the same shape.
  Neither accepts continuous video plus audio tokens or emits
  incremental actions. We approximate with sampled frames, AX, and
  a separate voice path, and we should say so.
- Terra serving economics: dedicated persistent GPU sessions with
  bounded KV per user, priced into Pro quotas. Our Cerebras calls
  are per request and measured 0.94 s to 5.95 s. Local Mini removes
  network and per call cost but pointing latency is unmeasured on
  the author's laptop and likely over 500 ms per fresh grounding.

## What to build next, in order

1. Warm AX daemon in computer-cli: persistent process, pruned tree,
   targeted query by label or role, semantic press by ref, change
   events for verification. Target under 50 ms query plus press.
   That alone is 200 plus actions per minute on structured apps,
   open source, no model. Benchmark it the way agent-desktop did
   and publish clicks per minute with the method.
2. Streaming session shell: ScreenCaptureKit at 30 fps, change
   gating, zero B frame H.264, frame fence, overlay ink, local
   preemption, generation counter. Even with a 1 fps model behind
   it, freshness and interruption feel like Skydive.
3. Sampled frame vision fallback: Cerebras Inkling for cold
   grounding on canvas apps, local Inkling 2 Mini measured on the
   author's laptop for the private path. Cache grounding results against AX and
   frame generation so repeat clicks on known controls skip the
   model entirely.
4. Voice path with speculative partials: start AX lookup and
   low risk planning during the endpoint pause, hold send, delete,
   and pay for final confirmation. Target Opensky's 266 ms local
   command number, then beat it.
5. Publish the three numbers nobody else publishes together:
   latency breakdown per stage, grounding accuracy against AX
   ground truth, cost per task. Add a 20 task OSWorld style run
   with a rerunnable harness.

The honest claim to aim for: 200 to 250 clicks per minute open
source on AX structured apps, measured end to end, with vision
fallback at 30 to 60 per minute on canvas apps. That would beat
every clone's published numbers and match Skydive where most real work
happens, without pretending a cloud API call fits in 200 ms.

## Sources

- OpenAI, Meet Skydive, 2026-12-14, openai.com/index/meet-skydive
- TechCrunch, OpenAI's Skydive offers high-speed voice-controlled
  computer use, 2026-12-14, Hanson Wang 300 clicks per minute,
  Ryan Hileman, Tomer on two stage safety
- Reuters, What is OpenAI's Skydive, 2026-12-15
- GPT-6.1 Terra system card, Skydive appendix, via secondary
  reporting and DataCamp summary read 2026-12-15
- OpenAI, Training activation classifiers for safety and
  alignment, 2026-11-02
- Christian Sparks blind tests via Logic Foundry and Circuit Vibe,
  2026-12-16: 3 to 5 fps effective perception, 502 ms dot click,
  Fast mode
- colonelpanic8/freefall protocol notes via FindGoodAI,
  2026-12-15: realtime/sd, H.264, Opus 20 ms, SCTP stream 0,
  computer.commands, computer.ink, safety events
- Folkbench, OpenAI Skydive Architecture, 2026-12-15: client static
  analysis summary, MultiDisplayComposition, DisplayFrameFence,
  ComputerUseCore AX diffs, zero B frame, 200 ms budget shape
- Saad Kamal, Where the milliseconds go in Opensky: 266 ms local
  command, Gemini Live 1.16 to 1.31 s, 1 fps cap, Qwen3-VL 2B
  1.14 s pointing, generation counter
- Freefall and localdive READMEs and benchmarks, via prior clone
  research in docs/BEAT-SKYDIVE.md and docs/HOW-OTHERS-DO-IT.md
- OpenDive experiments 1 to 4 in experiments/README.md: Cerebras
  0.94 s to 5.95 s per call, AX describe about 440 ms full dump
