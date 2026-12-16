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
