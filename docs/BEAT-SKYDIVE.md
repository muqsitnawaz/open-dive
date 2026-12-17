# How OpenDive aims to match Skydive

Date: 2026-12-15. Status: plan, not a claim. Skydive shipped 2026-12-14 and
is ahead on raw see-to-click latency today. This plan says where it is
structurally weak, where an open stack could win, and the build
order to close the latency gap enough that the open advantages matter.
Later head-to-head runs are in experiments/README.md (experiments 9 to
12). Read them with their caveats: OpenDive gets typed text while Skydive
pays for speech recognition, Skydive's clock starts when speech ends,
each task ran three times, and results are mixed per task.

## Where we stand, measured

Grounding accuracy is already usable. Latency is not.

| Test | Target | Predicted | Ground truth | Error | Latency |
|---|---|---|---|---|---|
| Exp 1 | File menu, macOS menu bar | 79,16 | 79,17 | 1 | 5.3s |
| Exp 2a | Star button, GitHub repo page | 858,185 | 862,184 | 4 | 7.4s |
| Exp 2b | Wiki link, GitHub repo nav | 506,134 | 500,134 | 6 | 3.4s |

Coordinates are normalized 0 to 1000. All three predictions landed inside
the target element bounds from the Accessibility tree. Model was Inkling 2
Small via OpenRouter. Skydive claims about 276 ms see-to-click on Default
and about 178 ms on Fastest, 17x to 26x faster than legacy screenshot
computer use, about 2 minutes per OSWorld task versus about 11 minutes
before, and 300+ clicks per minute on Fastest.

So the honest gap: we are roughly 12x to 40x slower per step today, and
we have no continuous video, no native voice, no overlay, and no
multi-step task loop yet. Accuracy is not the bottleneck. The loop is.

## Where Skydive is structurally weak

1. Closed and capped. It lives only inside the ChatGPT Mac app, on
   GPT-6.1 Terra, with weekly hour caps that shrink in Fastest mode.
   There is no API, no self-hosting, no model choice, and no way to run
   it inside your own agent fleet, CI, or product.
2. Region and plan gated. Business Premium worldwide, Pro outside the
   EEA, Britain, and Switzerland at launch. Whole markets cannot use it.
3. Privacy by trust. Live desktop video and raw mic audio stream to
   OpenAI. Screen content is the most sensitive data on a machine:
   messages, code, banking, health. Enterprises and regulated users
   will not accept that without a local or VPC option Skydive does not
   offer.
4. Mac only, one seat, one screen. No Windows, no Linux, no headless
   fleet, no parallel sessions, no scriptable runs at 3am.
5. Safety is proprietary. The internal-activation probe plus reasoning
   monitor is impressive and un-auditable. Users cannot inspect, tune,
   or extend the policy, and cannot add their own gates per app.
6. Cost is opaque. Usage draws on ChatGPT and Codex allowances. A
   heavy user cannot predict cost per task or buy more hours at will.

None of these are bugs OpenAI forgot. They follow from a closed,
hosted, consumer product. That is exactly the surface an open project
can own.

## Where OpenDive could win

1. Any model, including local. Inkling 2 Small via Cerebras for speed,
   Inkling 2 Mini locally for privacy, or any vision model behind an
   OpenAI-compatible endpoint. When a better open model ships, we swap
   a config value. Skydive users wait for OpenAI.
2. Self-hosted and private by default. Frames go only to the endpoint
   the user configured, named in config, never hardcoded. Local mode
   sends nothing off the machine. That is a feature Skydive cannot
   copy without changing its business.
3. Scriptable and fleet-native. OpenDive is a CLI and a library on
   top of computer-cli, so it runs in agent fleets, CI, and cron, in
   parallel across machines, with logs and replay. Skydive is a human
   watching one screen.
4. Cross-platform reach. computer-cli already drives Mac apps by
   element, Windows over SSH, and any desktop over VNC. Skydive is
   Mac only.
5. Grounding you can verify. We fuse model vision with the
   Accessibility tree: role, label, and bounds for every element. When
   the model points near an element, we snap to its real bounds and
   verify after the click. Pure video models guess pixels. We can
   prove where we clicked and why.
6. Cheap and predictable. Inkling 2 Small on Cerebras is $0.19 per
   million input tokens and $1.50 per million output. A grounding call
   is a few thousand tokens, so a task is cents, not a capped hour
   budget. Publish cost per task next to latency per task.
7. Open safety policy. Confirmation gates for send, delete, spend,
   sign-in, and permissions, plus an app allowlist, instant stop, and
   a full action log, all in code anyone can read and fork.

The pitch is not "faster than Skydive on day one". The pitch is:
open, private, scriptable, cross-platform, and fast enough to feel
live, with the latency numbers published honestly every release.

## Closing the latency gap, in order of leverage

Current loop: full screenshot, one API call, parse JSON, done. 3.4s to
7.4s. Each step below attacks a named slice of that.

1. Move from OpenRouter to Cerebras. OpenRouter routes to providers at
   roughly 90 to 250 output tokens per second. Cerebras claims up to
   2,000 for Inkling 2 Small. Our output is tiny, so time to first
   token and vision encoding dominate, but this is still the single
   biggest lever and it is a config change, not a rewrite. Measure
   Exp 2 again on Cerebras before building anything else.
2. Stop sending full frames. Send a downscaled frame plus crops.
   Grounding a button does not need a 1800x1169 image at full quality.
   Test 1024 wide, then 768, and record accuracy against latency.
   Smaller image, faster vision encoding, fewer image tokens.
3. Use the Accessibility tree first, vision second. For labeled
   elements, AX bounds are exact and free. Vision is the fallback for
   unlabeled, canvas, and web content. A hybrid router that answers
   from AX when confidence is high skips the model call entirely on
   many steps. Skydive cannot do this from video alone.
4. Diff frames, send only change. Sample at 2 to 5 fps, hash regions,
   and only call the model when the screen changed in a way that
   matters to the current goal. Idle screens cost zero.
5. Crop around the last action. After a click, the next target is
   usually nearby or in the newly opened panel. A region crop is a
   fraction of the tokens of a full frame.
6. Parallelize the loop. While the model thinks about step N, prefetch
   the AX tree, screenshot, and likely next targets for step N+1.
   Stream the model output and act on the first complete action JSON,
   do not wait for trailing explanation text. Ask for coordinates
   first in the schema so streaming output is actionable early.
7. Cache aggressively. Same app, same window layout, same element:
   reuse the last grounding result and verify with a cheap AX check
   instead of a fresh vision call.
8. Persistent session, not per-step calls. Replace request-response
   with a long-lived WebSocket to the harness, and WebRTC H.264 up for
   video when a model accepts it. Even with sampled frames, killing
   per-call connection and auth overhead saves real milliseconds.
9. Local Mini for the hot path. Inkling 2 Mini locally removes network
   round trip entirely for simple grounding, with Cerebras as the
   escalation path for hard frames. Measure Mini on the author's laptop
   and on DGX Spark.
10. Voice in parallel, never in series. Streaming speech-to-text runs
    alongside the vision loop, and partial transcripts steer the goal
    mid-task. The user should never wait for transcription to finish
    before the agent starts moving.

Target ladder, publish each rung: under 2s per step on Cerebras, under
1s with crops plus AX routing, under 500 ms median see-to-click on
common tasks, then compare honestly against Skydive Default at about
276 ms. We may not beat Fastest on raw latency. The aim is to compete on
openness, privacy, cost, and fleet use while being close enough to feel
live.

## Benchmark plan

1. OSWorld subset. Run the same tasks Skydive is measured on, report
   success rate, median time per task, clicks per task, and cost per
   task. Start with 20 tasks, then the full set. Publish the harness
   so anyone can rerun it.
2. Grounding set. 10 screenshots x 3 queries per the experiments
   README, scored against AX bounds, with latency percentiles, not
   just means. Add web, canvas, and unlabeled-icon cases where AX
   cannot save us.
3. Latency budget breakdown. For every step, log frame capture, encode,
   network, model time to first token, parse, action, and verify.
   No optimizing blind.
4. Head to head, same tasks, same machine. Skydive versus OpenDive
   on the same Mac, screen recorded, timings published. If Skydive
   wins a task, say so and say why.

## Milestones

- Week 1 (by 2026-12-22): Cerebras key live, Exp 2 rerun on Cerebras,
  frame downscale sweep, latency breakdown logging. Publish numbers.
- Week 2 (by 2026-12-29): AX-first router, diff-frame sampler at 2 to
  5 fps, crop grounding, streaming output with coordinates first.
  First multi-step task end to end on the author's laptop, with confirmation gates.
- Week 3 (by 2027-01-05): overlay window (circles, arrows, notes),
  instant stop, action log with replay, voice steering via streaming
  STT. OSWorld 20-task run published.
- Week 4 (by 2027-01-12): local Inkling 2 Mini hot path, Windows over
  SSH and VNC targets, fleet mode across several Macs, cost per
  task dashboard. Public launch post with head-to-head video.

## Risks

1. Inkling has no live video or audio-token interface. We approximate
   with sampled frames plus separate STT. If a rival open model ships
   true streaming first, swap models, the harness is model-agnostic.
2. Cerebras speed claims are vendor numbers. Measure before promising.
   If Cerebras is not much faster end to end, local Mini and AX routing
   carry more weight.
3. Accessibility coverage is uneven in Electron and canvas apps.
   Vision fallback must be strong, and we should publish per-app
   grounding accuracy.
4. Safety incidents kill trust fast. Confirmation gates, allowlist,
   and instant stop ship before autonomy increases, not after.
5. Someone else ships the open clone first. Speed of publishing
   measured results matters more than feature completeness. Ship the
   benchmark, not just the code.

## Build next, in order

1. Cerebras rerun of Exp 2 with latency breakdown. One day, biggest
   signal per hour.
2. Downscale and crop sweep with accuracy scoring.
3. AX-first router in grounding.py, vision as fallback.
4. Diff-frame sampler wired to computer-cli ScreenCaptureKit.
5. Multi-step loop with confirmation gates and action log.
6. Overlay window and instant stop.
7. OSWorld 20-task harness and published results.
8. Local Mini evaluation on the author's laptop and DGX Spark.

Win condition: a developer can clone OpenDive, point it at Cerebras
or a local model, and run a real task on their Mac in under five
minutes, with published latency, cost, and success numbers next to
Skydive's. Open can beat closed when it is good enough and honest.

## Competitive landscape, checked 2026-12-15 evening

The clone wave is already here. This changes the plan: being an open
Skydive clone is no longer novel, being measurably better on a named
axis is.

Direct clones with public code:

- Freefall, Walid Boulanouar (@WalidBou07), repo created 2026-12-15,
  MIT, roughly 9k stars within about a day. Swift menu-bar app plus
  Python brain, ScreenCaptureKit change-gated frames, partial voice
  transcripts, acts while you talk, any model (OpenAI, Anthropic,
  Gemini, OpenRouter, Ollama, vLLM). Claim of building it in 30
  minutes by using Skydive to reverse engineer Skydive is self-reported
  and flagged unverified in coverage. Weakness: unsigned DMG, live
  mode preview at about 1 fps, very new.
  https://github.com/walidboulanouar/freefall
  https://x.com/WalidBou07/status/2132636600739778992
- Opensky, Saad Kamal (@saadkamal), repo created 2026-12-14, MIT,
  about 1.1k stars, v0.7.0. Electron, macOS, Windows, Linux, signed
  downloads, Gemini Live for true live audio plus video, offline
  Ollama plus Whisper path. Its own docs note public provider APIs do
  not expose a complete Skydive-style desktop session.
  https://github.com/saadkamal/opensky
- localdive, EschatiaLabs, repo created 2026-12-15, Apache-2.0, about
  200 stars. Fully local, no account or API key, separate Deixis
  grounding model, accessibility boxes first, visual fallback. Closest
  to OpenDive on separate grounding, but local-first.
  https://github.com/EschatiaLabs/localdive
- icode-dive, about 375 stars, Apache-2.0, local-first, push-to-talk
  whisper.cpp, strong safety surface (confirm pill, dry-run, replay).
  https://github.com/icodehq/icode-dive
- Long tail on 2026-12-15: wr-web/openskydive, lymvista/DeskDive
  (Rust, claims under 6 ms capture), BOT-HARI-01/opendive
  (TypeScript, Linux validated), weishuyue/SkydiveKit (safety
  experiment), ThinkFlowLab/openSkydive (alpha, scripted demos).

Adjacent infrastructure, larger than the clones:

- vercel-labs/agent-desktop, about 29k stars, Rust, Accessibility tree
  as JSON with refs, CLI and MCP. Substrate competitor to computer-cli.
- simular-ai/Agent-S, about 13k stars, OSWorld credibility, claims
  72.60 percent on OSWorld for Agent S3.
- iFurySt/open-computer-use, about 3.3k stars, MCP, Accessibility.
- vercel-labs/screen-relay, about 547 stars, up to 120 fps H.264
  desktop streaming plus input. The transport piece, already built.
- showlab/ShowUI, about 1.9k stars, grounding model only.

Two facts that shape positioning:

1. Nobody found is using Inkling in a Skydive clone. Inkling 2 Mini is
   Apache 2.0 open weights, runs on a 32 GB Mac or DGX Spark, and its
   Ollama listing cites 76.5 percent on ScreenSpot Pro. The Inkling
   plus Cerebras speed story is unclaimed. Own it with numbers.
2. Nobody has the hard part. Coverage consistently notes no public
   equivalent of live desktop video plus voice audio tokens into a
   Terra-class model. Gemini Live is the closest public channel.
   Everyone, including us, is running a capture, infer, act loop.
   So the race is loop latency, grounding accuracy, safety, and
   distribution, not who clones the demo first.

Revised positioning: do not fight Freefall on "open Skydive clone"
narrative, it owns that phrase today. Fight on three measurable axes
Freefall and Opensky do not publish: latency breakdown per step,
grounding accuracy against Accessibility ground truth, and cost per
task. Add the two structural axes they cannot match quickly: fleet
and scriptable runs on computer-cli, and Inkling on Cerebras or local
Mini with no account needed in local mode.
