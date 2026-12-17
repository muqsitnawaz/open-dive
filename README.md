# open-dive

An open-source experiment in real-time Mac computer use: a Skydive-like system you can run, read, and fork.

> Status: experimental scaffold. Not published yet. Nothing here controls your Mac until you wire it up and grant permissions yourself.

## Goal

OpenAI's Skydive (launched 2026-12-14, in the ChatGPT Mac app) replaced the
screenshot turn loop (screenshot → think → click → new screenshot) with a
persistent, full-duplex session: live desktop video + raw voice audio tokens
stream up to GPT-6.1 Terra, and actions / overlay drawings / speech stream
back down, at a claimed 17x (Default) to 26x (Fastest) lower see-to-click
latency than legacy computer use.

open-dive asks: how close can we get with open components?

- **Mac client:** [phnx-labs computer-cli](https://www.npmjs.com/package/@phnx-labs/computer-cli),
  Accessibility + ScreenCaptureKit + HID-tap event synthesis, observe → act → verify,
  Mac apps by element, Windows over SSH, any desktop over VNC.
- **Streaming harness (to build):** WebRTC up for desktop video + mic audio,
  WebSocket down for actions / overlay / speech. One persistent session,
  mid-task steering and interruption, instead of per-step API calls.
- **Brain:** Thinking Machines Lab **Inkling 2 Small / Mini** via Cerebras
  (OpenAI-compatible API, model `inkling-2-small`, vendor-reported up to
  2,000 output tokens/sec), fed sampled desktop frames at 2–5 fps plus
  Accessibility element data for precise grounding.
- **Voice:** a separate fast speech-to-text path in parallel (see honesty note).

## Honesty note: this is an approximation, not a clone

Inkling 2 Small is **text + image input, text output, no audio input**, and
no native continuous-video interface was disclosed at launch. Full Inkling
(975B total / 41B active) was pretrained on text, images, audio, and video,
but no live video inference interface is public, and it is a multi-node
deployment, not a laptop model.

Skydive's Terra, by contrast, natively consumes a live video feed and raw
audio tokens in one continuous session, with internal-activation safety
probes OpenAI built for real-time operation. OpenAI has not released that
model, harness, or code.

So open-dive approximates the feel:

| Piece | Skydive | open-dive (v0 experiment) |
|---|---|---|
| Seeing | Continuous live desktop video | Sampled frames, 2–5 fps, + Accessibility tree |
| Hearing | Raw audio tokens, no STT step | Separate fast STT, streamed in parallel |
| Acting | Continuous action + overlay stream | WebSocket action/overlay events |
| Model | GPT-6.1 Terra (closed) | Inkling 2 Small/Mini (Apache 2.0 weights) via Cerebras or self-hosted |
| Safety | Two-stage internal-activation probes + reasoning monitor | Action classifier + human confirmation gates + action log (see below) |
| Latency target | ~276 ms Default / ~178 ms Fastest see-to-click (vendor) | Measure it; expect higher, aim to close the gap |

That gap is the experiment. If frame sampling + a very fast vision model +
Accessibility grounding gets close enough to feel live, that's a win for an
open stack. If it doesn't, we will have measured why.

## Architecture

```
┌──────────────────────────── Mac (Zion / your Mac) ────────────────────────────┐
│                                                                              │
│  ScreenCaptureKit ──► frame sampler (2–5 fps, diff-aware) ──┐                │
│  Accessibility tree ──► element list (role, label, bounds) ─┤                │
│  Microphone ──► fast STT (streaming) ───────────────────────┤                │
│                                                             ▼                │
│                                                    ┌─────────────────┐       │
│                                                    │ streaming       │       │
│                                                    │ harness         │       │
│  HID / Accessibility actions ◄── action events ────│ WebRTC up:      │       │
│  Transparent overlay window  ◄── overlay events ───│  video + mic    │       │
│  (circles, arrows, notes)                          │ WebSocket down: │       │
│                                                    │  actions/overlay│       │
│  Stop: Esc x2 / Stop button / user mouse override   └────────┬────────┘       │
└──────────────────────────────────────────────────────────────┼───────────────┘
                                                               │
                                                               ▼
                                              ┌──────────────────────────────┐
                                              │ Brain                        │
                                              │ Inkling 2 Small / Mini       │
                                              │ via Cerebras (OpenAI-compat) │
                                              │ or self-hosted weights       │
                                              │                              │
                                              │ in:  frames + AX elements    │
                                              │      + transcript + goal     │
                                              │ out: command lines, e.g.     │
                                              │ press #REF, @FENCE click X,Y │
                                              └──────────────────────────────┘
                                                               │
                                              safety gate ─────┘
                                              (confirm send / delete / spend,
                                               action log, allowlist)
```

Mac client foundation is computer-cli: it already owns ScreenCaptureKit
frames, Accessibility element access, HID input synthesis, and an app
allowlist. open-dive adds the streaming session, the overlay window, and the
model loop on top. It does not replace computer-cli.

## Safety gates (non-negotiable)

Real-time control without turn breaks needs explicit gates:

1. **Human confirmation** before: sending a message/email, permanently
   deleting files, spending money, granting permissions, signing in, or
   exposing secrets. The agent pauses and asks; it does not proceed on a timeout.
2. **Allowlist:** only apps the user explicitly allows (computer-cli's
   existing model). Everything else is invisible / un-actionable.
3. **Instant stop:** on-screen Stop, Esc twice within 1 second, and physical
   mouse/keyboard input overrides the agent immediately.
4. **Action log:** every proposed and executed action, with frame reference,
   timestamp, and confirmation state. Screen video/audio are not stored by
   default; transcripts and action logs are local unless the user opts in.
5. **No silent exfiltration:** frames go only to the model endpoint the user
   configured (Cerebras, self-hosted, or other), named in config, never hardcoded.

## First experiment: click grounding

Before building the full harness, answer the smallest question:
**can Inkling 2 Small locate a named UI element in a desktop screenshot,
accurately enough to click it?**

`experiments/grounding.py` takes a screenshot file and an element name,
sends the image to Cerebras `inkling-2-small`, and asks for coordinates as
JSON. Run it against a handful of real screenshots and element names, and
score hit/miss by hand. See `experiments/README.md`.

```bash
export CEREBRAS_API_KEY=...   # your key; never commit it
python3 experiments/grounding.py screenshot.png "the Send button"
```

## Grounding results so far

Runs on 2026-12-15, Inkling 2 Small, scored against Accessibility
bounds from computer-cli. Experiments 1 and 2 used OpenRouter.
Experiment 3 repeated the experiment 2 targets via Cerebras, exactly
two API calls. Full detail in `experiments/README.md`.

- Experiment 1, File menu in the macOS menu bar: predicted 79,16 vs
  ground truth 79,17. Error about 1 normalized unit, 5.3s.
- Experiment 2, Star button inside the GitHub repo page in Arc:
  predicted 858,185 vs ground truth 862,184. Error about 4 normalized
  units, 7.4s. The Wiki link in the same page: predicted 506,134 vs
  ground truth 500,134. Error about 6 normalized units, 3.4s.
- Experiment 3, same targets via Cerebras: Star predicted 858,183 vs
  ground truth 862,184, error about 4 normalized units, 1.722s API and
  2.150s total. Wiki predicted 505,134 vs ground truth 500,134, error
  about 5 normalized units, 0.940s API and 1.390s total. That is about
  3.4x and 2.4x faster end to end than experiment 2. Token counts were
  not returned, so cost per call was not recorded.

- Experiment 4, AX-first and cropped grounding, four Cerebras calls
  total: one Accessibility tree lookup took about 0.44s with no model
  call, but Star and Wiki were not in the tree on that run because
  the front Arc tab was not the repo page. A 400x200 crop around the
  known bounds took 1.412s total for Star and 1.873s for Wiki, both
  still inside the element bounds with larger error than full frame.
  Downscaling the crop to 200x100 missed both elements, at 5.972s
  and 0.990s total. Cropping alone did not reliably get under 1s.

Accuracy looks usable on full frame. The only sub-second path
measured so far is AX-first at about 0.44s, and only when the
element is in the Accessibility tree. That is about 136 actions per
minute before clicking and verifying, still far from 300 per
minute, which needs 200ms per action end to end. Closing that gap
looks like a persistent local session with a warm Accessibility
tree, semantic press by element reference, a local model fallback,
and pipelined verification, not a faster cloud crop.

## Warm AX daemon and streaming shell

Target: 200 to 250 clicks per minute on apps with an Accessibility
tree, and 30 to 60 per minute with vision on canvas apps. The plan
comes from `docs/REVERSE-SKYDIVE.md` and
`docs/REVERSE-SKYDIVE-BINARY.md`. The first two pieces are in
`daemon/`, a Swift package. Details are in `daemon/README.md` and
experiments 5 to 7 in `experiments/README.md`. Nothing in it clicks
or types yet.

- `odax`, the warm AX daemon: one persistent process per app keeps
  the tree in memory, applies incremental diffs from AX notifications,
  and answers targeted queries. Measured on Zion over 1800 queries in
  six apps, `find` with a live verify of the hit was p95 0.071ms to
  0.56ms and at most 4.5ms. Over the daemon socket on Arc's 3022 node
  tree it was p50 0.093ms, where `computer describe` took 0.39s to
  0.59s. Notification to diff was p50 10.2ms, including an 8ms
  coalescing window.
- `odstream`, the streaming shell sketch: ScreenCaptureKit into
  hardware H.264 with no B frames, a frame fence, model cadence
  sampling, and a text command syntax (`@FENCE click X,Y`,
  `press #REF`, `type "TEXT"` and others) that is parsed line by line
  and fence checked. Encode was p50 6.5ms on a synthetic source, and
  ffprobe showed 0 B frames. Live capture on Zion is blocked until
  Screen Recording is granted.
- Inkling 2 Small via Cerebras answered `press #120`, the correct
  ref, from the pruned AX render in 0.295s server time, 212 of its 220
  tokens hidden reasoning. On a screenshot at default reasoning it
  missed by 154 pixels and took 4.4s. With `reasoning_effort` low and
  a fixed prompt it answered `@50 click 22,45`, exactly on the element
  center, in 1.135s wall, about 53 per minute, inside the 30 to 60 per
  minute vision fallback target. That is one call on one target.

Where that leaves the rate: finding is about 0.1ms, so the per action
budget goes to deciding and acting. A model call per click (0.3s plus
network) caps out near 150 per minute even on the AX path. Reaching
200 to 250 needs the model to plan several commands per call and
stream them line by line while the daemon presses and verifies
locally.

## First acting loop

`agent/odrun.py` turns a goal into semantic AX actions: Inkling 2 Small
on Cerebras streams command lines and the warm daemon presses each one
the moment it arrives, with no pointer movement and no focus change.
Experiment 8 has the details.

- Calculator, six tasks, three reps: 18/18, total p50 0.71s, p90 0.98s,
  first press p50 0.48s, one model call per task in all but one run.
  12345 × 6789 is 11 presses and finishes in about 0.6s.
- Finder navigation in a scratch window, three tasks, three reps: 8/9,
  total p50 0.93s. The miss is the two step sibling task.
- Skydive claims about 276ms see-to-click on Default. Per press, odrun is
  far under that once the plan streams (about 10ms per press after the
  first). Per task, the first press waits for the model, 0.4s to 0.6s.
- Head to head on the same tasks and stopwatch (experiments 9 to 11):
  open-dive 18/18 at median 0.74s, computer-cli's `computer run` with
  Claude Sonnet 5.5 6/6 at median 5.45s (one run per task, 3.6x to 15.7x
  slower). Against Skydive on a quiet Mac mini, Skydive given voice through a
  virtual mic: both 18/18, medians level (open-dive 0.62s, Skydive 0.64s
  from end of speech), worst run 0.88s against 7.21s. Skydive wins
  two of the four long spoken goals by about 0.25s because it acts while
  the goal is still being spoken; open-dive wins the short ones by 2x to
  3x and 2 to the 10th by 11x. open-dive was given typed text, so its
  time has no speech recognition in it; Skydive's has, minus the speaking
  itself.
- YouTube in Safari (experiment 12), four tasks, three runs: both 12/12,
  open-dive median 0.97s, Skydive 1.33s, mostly from pausing (open-dive
  0.66s, Skydive 6.35s). Skydive opens a video from results within 0.26s
  of speech ending, acting while the goal is spoken (open-dive 1.00s), and
  goes home faster (1.42s against 1.76s). Search is level.

```bash
swift build -c release --package-path daemon
secrets exec cerebras.ai -- python3 agent/odrun.py --app Calculator --task "What is 17 x 23?"
secrets exec cerebras.ai -- python3 agent/odrun.py --bench agent/testdata/tasks.json --repeat 3
python3 agent/h2h.py --contestant skydive --only calc-mul   # speaks the goal; Mac idle 60s
```

## Roadmap

- [x] Grounding experiment (first runs done, see above): Inkling 2 Small vs Mini, frame resolution / crop tradeoffs
- [x] Warm AX daemon: cached tree, targeted query under 1ms, incremental diffs with a line budget (`daemon/`, `odax`)
- [x] Streaming shell sketch: ScreenCaptureKit, zero B frame H.264, frame fence, text command syntax, dry run (`odstream`)
- [x] Semantic press by AX ref or label, scoped to one window (`odax serve --act --window`)
- [x] Multi-command plans per model call, streamed and executed line by line (`agent/odrun.py`)
- [x] Skydive and computer-cli head to head on the same tasks (`agent/h2h.py`, experiments 9 to 11)
- [ ] Plan from partial input (streamed speech or keystrokes) to match Skydive acting mid-sentence
- [ ] Live capture on Zion (Screen Recording grant), then WebRTC or WebSocket transport
- [ ] WebSocket action/overlay channel + transparent overlay window
- [ ] Streaming STT voice path, mid-task steering
- [ ] Safety gate + action log
- [ ] Latency measurement: see-to-click, end-to-end task time, cost per hour
- [ ] Compare: sampled frames + AX grounding vs screenshot turn loop (computer-cli today)

## License

Apache-2.0 (proposed, matching browser-cli / Inkling weights). To be
confirmed when the public repo is created.

## Related

- computer-cli: `@phnx-labs/computer-cli`, Mac client foundation
- browser-cli: https://github.com/phnx-labs/browser-cli, signed-in browser control
- agi-cli / agents-cli: https://github.com/phnx-labs/agi-cli, agent fleet
- Inkling: Thinking Machines Lab, Apache 2.0 weights; Cerebras preview model `inkling-2-small`
