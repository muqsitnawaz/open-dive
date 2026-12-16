# Experiments

## 1. Click grounding (grounding.py)

Question: can Inkling 2 Small locate a named UI element in a desktop
screenshot, accurately enough to click it?

```bash
export CEREBRAS_API_KEY=...   # your key; never commit it
python3 experiments/grounding.py screenshot.png "the Send button"
```

Output is JSON: `{"found": true, "x": 0-1000, "y": 0-1000, "confidence": ..., "label": ...}`
with x/y normalized to the image. Score hit/miss by checking whether
(x, y) lands inside the element's real bounds — ideally from the
Accessibility tree via computer-cli, not by eyeballing alone.

Suggested first run:
- 10 screenshots (Finder, Safari/Arc, Mail, a code editor, System Settings)
- 3 element queries each (one obvious, one small icon, one absent element)
- Record: found correct / found wrong / correctly absent / hallucinated,
  plus latency per call and token usage from the API response.

That tells us whether sampled-frame grounding is viable before building
the streaming harness.

## Results

### Experiment 1: macOS menu bar (2026-12-15)

- Model: Thinking Machines Lab Inkling 2 Small (`thinkingmachines/inkling-2-small`)
- Provider: OpenRouter, using the existing key via `secrets exec openrouter.ai`
- Screenshot: whole display on Zion, 1800x1169, frontmost app ChatGPT
- Target: the File menu in the top menu bar
- Predicted center: x=79, y=16 (normalized 0-1000), confidence 0.98
- Accessibility ground truth: bounds [122, 0, 42, 39], center x=79, y=17
- Error: about 1 normalized unit. Inside the element bounds.
- Latency: 5.3s total, including secrets injection and the API call
- Nothing was clicked. The screenshot was not committed.

### Experiment 2: small elements inside a web page (2026-12-15)

Harder test: a real web page in Arc on Zion, the public GitHub repo
page for muqsitnawaz/open-dive. No clicks, no login, no personal info
entered. Screenshot: whole display, 1800x1169, saved locally as
`experiments/screenshot-exp2.jpg` and not committed. Ground truth came
from `computer describe` Accessibility bounds for Arc. Model and
provider were the same as experiment 1.

Target A: the Star button near the top right of the GitHub repository
page, next to Fork and Watch.

- Predicted center: x=858, y=185, confidence 0.95
- Accessibility ground truth: bounds [1508, 201, 88, 28] pixels,
  center x=862, y=184 normalized
- Error: dx=-4, dy=+1, about 4 normalized units. Inside the bounds.
- Latency: 7.4s total, including secrets injection and the API call

Target B: the Wiki link in the GitHub repository navigation bar,
between Projects and Security.

- Predicted center: x=506, y=134, confidence 0.97
- Accessibility ground truth: bounds [865, 141, 70, 32] pixels,
  center x=500, y=134 normalized
- Error: dx=+6, dy=0, about 6 normalized units. Inside the bounds.
- Latency: 3.4s total, including secrets injection and the API call

Takeaway so far: sampled frame grounding with Inkling 2 Small is
accurate enough to land inside small in-page elements on these tests.
Latency is the open problem. A few seconds per frame is far from the
sub-second see-to-click loop this project is aiming at, so the next
work is latency: smaller crops, faster providers, and using the
Accessibility tree to avoid asking the model at all when the element
is already known.

### Experiment 3: Cerebras speed test, same targets (2026-12-15)

Same screenshot setup and same two targets as experiment 2, now via
Cerebras `inkling-2-small` with the key from `secrets exec cerebras.ai`.
Exactly two API calls were made, one per target, with no retries.
Screenshot: `experiments/screenshot-exp3.jpg`, 1800x1169, not committed.
Token counts were not returned by the grounding script, so cost per call
was not recorded.

Target A: the Star button in the repo header.

- Predicted center: x=858, y=183, confidence 0.95
- Accessibility ground truth: bounds [1508, 201, 88, 28] pixels,
  center x=862, y=184 normalized
- Error: dx=-4, dy=-1, about 4 normalized units. Inside the bounds.
- Latency: 1.722s API, 2.150s total including secrets injection
- OpenRouter comparison: 7.4s total in experiment 2, so about 3.4x
  faster end to end on this run
- Actions per minute upper bound: about 35 by API time, about 28 by
  total time, before click execution and verification

Target B: the Wiki link in the repo navigation bar.

- Predicted center: x=505, y=134, confidence 0.95
- Accessibility ground truth: bounds [865, 141, 70, 32] pixels,
  center x=500, y=134 normalized
- Error: dx=+5, dy=0, about 5 normalized units. Inside the bounds.
- Latency: 0.940s API, 1.390s total including secrets injection
- OpenRouter comparison: 3.4s total in experiment 2, so about 2.4x
  faster end to end on this run
- Actions per minute upper bound: about 64 by API time, about 43 by
  total time, before click execution and verification

Takeaway: Cerebras cut total latency from 3.4 to 7.4s down to 1.4 to
2.2s on the same targets, with similar grounding error. That is a real
improvement and still far from a sub-second see-to-click loop. Next
latency work is smaller crops, downscaled frames, and using the
Accessibility tree to skip the model call when the element is known.
