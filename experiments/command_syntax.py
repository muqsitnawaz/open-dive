#!/usr/bin/env python3
"""
open-dive experiment 7: can Inkling 2 Small answer in the compact text
command syntax (daemon/Sources/odstream/Commands.swift) instead of JSON?

Two paths, exactly one Cerebras call each, no retries:
1. AX path: the model gets the pruned AX rendering from a warm odax daemon
   and a goal, and must answer with one line, `press #REF`.
2. Vision path: the model gets a window screenshot downscaled to a picture
   size and must answer with one line, `@FENCE click X,Y` in picture pixels.
   Scored against the AX bounds odax reports for the same element.

Every reply is fed through `odstream parse` to check it is valid syntax.
Nothing is clicked. The key comes from the environment:

    secrets exec cerebras.ai python3 experiments/command_syntax.py
    secrets exec cerebras.ai python3 experiments/command_syntax.py --vision-only --reasoning-effort low
"""

import base64
import io
import json
import os
import subprocess
import sys
import time
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
ODAX = ROOT / "daemon/.build/release/odax"
ODSTREAM = ROOT / "daemon/.build/release/odstream"
SOCK = "/tmp/odax-exp5.sock"
APP = "Arc"
BUNDLE = "company.thebrowser.Browser"
TARGET_ROLE, TARGET_LABEL = "button", "Gmail"
GOAL = "Open Gmail."
PICTURE_W = 1200
# odstream parse starts its fence at generation 50, so 50 is a fresh frame.
FENCE = 50

GRAMMAR = """You control a Mac. Reply with exactly one command line and nothing else.
Commands:
  press #REF            press the accessibility element with that ref number
  @FENCE click X,Y      click at picture pixel X,Y. Replace FENCE with the frame
                        number you were given, for example @17 click 40,80
  type "TEXT"
  key CHORD
Picture coordinates are pixels in the image, origin top left."""

calls = 0
VISION_ONLY = "--vision-only" in sys.argv
EFFORT = sys.argv[sys.argv.index("--reasoning-effort") + 1] if "--reasoning-effort" in sys.argv else None


def chat(content):
    """One Cerebras call. Hard cap of two per run, no retries."""
    global calls
    if calls >= 2:
        raise SystemExit("call budget for this experiment is spent")
    calls += 1
    body = {
        "model": os.environ.get("OPEN_DIVE_MODEL", "inkling-2-small"),
        "messages": [{"role": "user", "content": content}],
        "temperature": 0,
    }
    if EFFORT:
        body["reasoning_effort"] = EFFORT
    req = urllib.request.Request(
        os.environ.get("CEREBRAS_BASE_URL", "https://api.cerebras.ai/v1").rstrip("/") + "/chat/completions",
        data=json.dumps(body).encode(),
        headers={"Authorization": "Bearer " + os.environ["CEREBRAS_API_KEY"], "Content-Type": "application/json"},
    )
    start = time.perf_counter()
    try:
        with urllib.request.urlopen(req, timeout=60) as r:
            data = json.loads(r.read())
    except urllib.error.HTTPError as e:
        return {"error": f"HTTP {e.code}: {e.read()[:300].decode(errors='replace')}", "seconds": time.perf_counter() - start}
    except urllib.error.URLError as e:
        return {"error": f"URL error: {e.reason}", "seconds": time.perf_counter() - start}
    seconds = time.perf_counter() - start
    choice = data["choices"][0]
    msg = choice.get("message", {})
    text = (msg.get("content") or "").strip().strip("`").strip()
    return {"text": text, "seconds": round(seconds, 3), "finish_reason": choice.get("finish_reason"),
            "message_keys": sorted(msg), "reasoning_chars": len(msg.get("reasoning") or ""),
            "usage": data.get("usage"), "time_info": data.get("time_info")}


def odax(cmd):
    return subprocess.run([str(ODAX), "q", cmd, "--sock", SOCK], capture_output=True, text=True).stdout


def parse_check(line, picture):
    r = subprocess.run([str(ODSTREAM), "parse", "--picture", picture], input=line + "\n", capture_output=True, text=True)
    return r.stdout.strip()


def main():
    if "CEREBRAS_API_KEY" not in os.environ:
        raise SystemExit("run under: secrets exec cerebras.ai python3 experiments/command_syntax.py")
    daemon = subprocess.Popen([str(ODAX), "serve", APP, "--sock", SOCK], stdout=subprocess.PIPE, text=True)
    try:
        daemon.stdout.readline()
        render = odax("render 120")
    finally:
        daemon.terminate()
        daemon.wait()
    # Render lines look like `  120 AXButton "Gmail" @5,83,50,47`. Several elements can share
    # the label, so ground truth is the largest one.
    cands = []
    for l in render.splitlines():
        if f'AXButton "{TARGET_LABEL}" @' in l:
            r = int(l.split()[0])
            b = [int(v) for v in l.split("@")[1].split(",")]
            cands.append((b[2] * b[3], r, b))
    if not cands:
        raise SystemExit(f"no {TARGET_LABEL} button in the AX render, nothing sent")
    _, ref, (bx, by, bw, bh) = max(cands)
    all_refs = [c[1] for c in cands]
    print(f"AX ground truth: ref {ref}, bounds {bx},{by},{bw},{bh}")

    # Path 1: AX text.
    render_lines = [l for l in render.splitlines() if not l.startswith("ok ")]
    ax = {"skipped": "--vision-only"} if VISION_ONLY else chat(GRAMMAR + "\n\nAccessibility tree, one element per line as `REF ROLE \"LABEL\" @X,Y,W,H`:\n"
              + "\n".join(render_lines) + f"\n\nGoal: {GOAL}")
    ax["valid"] = "" if VISION_ONLY else parse_check(ax.get("text", ""), "1800x1169")
    ax["correct"] = ax.get("text", "") in [f"press #{r}" for r in all_refs]
    ax["gmail_refs"] = all_refs
    print("AX path:", json.dumps(ax, indent=1))

    # Path 2: vision, window screenshot downscaled to a picture.
    from PIL import Image

    listing = subprocess.run(["computer", "screenshot", "--bundle", BUNDLE, "--list"], capture_output=True, text=True).stdout
    win = listing.splitlines()[0]
    wid = int(win.split()[0])
    wx, wy, ww, wh = (int(v) for v in win.split("[")[1].split("]")[0].split(","))
    shot = "/tmp/odx-exp5.jpg"
    t0 = time.perf_counter()
    subprocess.run(["computer", "screenshot", "--bundle", BUNDLE, "--window-id", str(wid), "--out", shot], capture_output=True, check=True)
    with Image.open(shot) as img:
        ph = round(wh * PICTURE_W / ww)
        pic = img.convert("RGB").resize((PICTURE_W, ph), Image.LANCZOS)
        buf = io.BytesIO()
        pic.save(buf, "JPEG", quality=80)
    prep = time.perf_counter() - t0
    os.remove(shot)
    k = PICTURE_W / ww
    tx, ty = (bx + bw / 2 - wx) * k, (by + bh / 2 - wy) * k
    url = "data:image/jpeg;base64," + base64.b64encode(buf.getvalue()).decode()
    vis = chat([
        {"type": "text", "text": GRAMMAR + f"\n\nFrame {FENCE}, picture {PICTURE_W}x{ph} pixels. Goal: click the {TARGET_LABEL} button in the left sidebar."},
        {"type": "image_url", "image_url": {"url": url}},
    ])
    vis["prep_seconds"] = round(prep, 3)
    vis["picture_bytes"] = len(buf.getvalue())
    vis["valid"] = parse_check(vis.get("text", ""), f"{PICTURE_W}x{ph}")
    vis["truth_picture"] = [round(tx, 1), round(ty, 1)]
    vis["truth_box_picture"] = [round((bx - wx) * k, 1), round((by - wy) * k, 1), round(bw * k, 1), round(bh * k, 1)]
    try:
        xy = vis["text"].split("click", 1)[1].split()[0].split(",")
        px, py = float(xy[0]), float(xy[1])
        vis["error_px"] = [round(px - tx, 1), round(py - ty, 1)]
        bx0, by0, bw0, bh0 = vis["truth_box_picture"]
        vis["inside"] = bx0 <= px <= bx0 + bw0 and by0 <= py <= by0 + bh0
    except (KeyError, IndexError, ValueError):
        vis["inside"] = False
    print("Vision path:", json.dumps(vis, indent=1))
    print(f"Cerebras calls made: {calls}, reasoning_effort {EFFORT or 'default'}")
    out = ROOT / ("experiments/results-exp7-vision.json" if VISION_ONLY else "experiments/results-exp7.json")
    out.write_text(json.dumps({"ax": ax, "vision": vis, "calls": calls}, indent=1))
    print(f"wrote {out}")


if __name__ == "__main__":
    main()
