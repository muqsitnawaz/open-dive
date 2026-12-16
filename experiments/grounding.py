#!/usr/bin/env python3
"""
open-dive experiment 1: click grounding with Inkling 2 Small via Cerebras.

Takes a screenshot file and a named UI element, sends the image to
Cerebras' OpenAI-compatible API (model: inkling-2-small), and asks the
model to return the element's center coordinates as JSON.

Usage:
    export CEREBRAS_API_KEY=...          # required; never hardcode or commit a key
    python3 experiments/grounding.py screenshot.png "the Send button"

Optional env:
    CEREBRAS_BASE_URL   default: https://api.cerebras.ai/v1
    OPEN_DIVE_MODEL     default: inkling-2-small

No third-party dependencies: stdlib only (urllib, base64, json).

Note on honesty: Inkling 2 Small is text+image in, text out, with no
audio input and no native continuous-video interface. This experiment
tests sampled-frame grounding, which is how open-dive approximates
Skydive's live-video model. See ../README.md.
"""

import base64
import json
import mimetypes
import os
import sys
import urllib.error
import urllib.request


def image_data_url(path: str) -> str:
    mime, _ = mimetypes.guess_type(path)
    if mime not in ("image/png", "image/jpeg", "image/webp"):
        mime = "image/png"
    with open(path, "rb") as f:
        encoded = base64.b64encode(f.read()).decode("ascii")
    return f"data:{mime};base64,{encoded}"


def locate(screenshot_path: str, element: str) -> dict:
    api_key = os.environ.get("CEREBRAS_API_KEY")
    if not api_key:
        raise SystemExit(
            "CEREBRAS_API_KEY is not set. Export your Cerebras key first:\n"
            "  export CEREBRAS_API_KEY=...\n"
            "Do not hardcode keys in source or commit them."
        )

    base_url = os.environ.get("CEREBRAS_BASE_URL", "https://api.cerebras.ai/v1").rstrip("/")
    model = os.environ.get("OPEN_DIVE_MODEL", "inkling-2-small")

    prompt = (
        f"Locate this UI element in the screenshot: {element!r}.\n"
        "Reply with ONLY a JSON object, no prose, in this shape:\n"
        '{"found": true, "x": <0-1000>, "y": <0-1000>, "confidence": <0.0-1.0>, "label": "<what you see>"}\n'
        "x and y are the element center, normalized to 0-1000 across the image width/height. "
        'If the element is not visible, reply {"found": false, "x": null, "y": null, '
        '"confidence": 0.0, "label": "<why not>"}.'
    )

    payload = {
        "model": model,
        "messages": [
            {
                "role": "user",
                "content": [
                    {"type": "text", "text": prompt},
                    {"type": "image_url", "image_url": {"url": image_data_url(screenshot_path)}},
                ],
            }
        ],
        "temperature": 0,
    }

    request = urllib.request.Request(
        f"{base_url}/chat/completions",
        data=json.dumps(payload).encode("utf-8"),
        headers={
            "Content-Type": "application/json",
            "Authorization": f"Bearer {api_key}",
        },
        method="POST",
    )

    try:
        with urllib.request.urlopen(request, timeout=60) as response:
            body = json.loads(response.read().decode("utf-8"))
    except urllib.error.HTTPError as e:
        detail = e.read().decode("utf-8", errors="replace")[:2000]
        raise SystemExit(f"Cerebras API error {e.code}: {detail}") from e
    except urllib.error.URLError as e:
        raise SystemExit(f"Network error reaching Cerebras: {e}") from e

    content = body["choices"][0]["message"]["content"].strip()
    # Tolerate a fenced JSON block, but prefer bare JSON as instructed.
    if content.startswith("```"):
        content = content.strip("`")
        if content.lower().startswith("json"):
            content = content[4:].strip()
    try:
        return json.loads(content)
    except json.JSONDecodeError:
        return {"found": None, "raw": content, "parse_error": True}


def main(argv: list[str]) -> int:
    if len(argv) != 3:
        print(__doc__.strip(), file=sys.stderr)
        return 2
    screenshot_path, element = argv[1], argv[2]
    if not os.path.isfile(screenshot_path):
        print(f"No such screenshot file: {screenshot_path}", file=sys.stderr)
        return 2
    result = locate(screenshot_path, element)
    print(json.dumps(result, indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv))
