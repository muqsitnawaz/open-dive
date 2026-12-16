#!/usr/bin/env python3
"""
open-dive experiment 4: fast grounding paths.

Three paths, measured separately:
1. AX-first: ask computer-cli for the Accessibility tree and search it
   for the element label. No model call if the element is there.
2. Crop: cut a small region around the known Accessibility bounds out
   of a full screenshot and send only that crop to Cerebras
   inkling-2-small, then map the answer back to full-screen coords.
3. Full frame: experiment 3 baseline, for comparison in the README.

Usage (crop path needs the key, via secrets on Zion):
    secrets exec cerebras.ai python3 experiments/fast_grounding.py --crop
    python3 experiments/fast_grounding.py --ax-only

Credit guard: --crop makes exactly one API call per target (two
targets), with no retries. Do not loop this script.

No key is hardcoded. grounding.locate reads CEREBRAS_API_KEY from the
environment. Nothing here clicks anything.
"""

import argparse
import json
import subprocess
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from grounding import locate  # noqa: E402

SCREEN_W = 1800
SCREEN_H = 1169
SCREENSHOT = Path(__file__).resolve().parent / "screenshot-exp3.jpg"
CROP_W = 400
CROP_H = 200

TARGETS = [
    {
        "slug": "star",
        "element": "the Star button in the repo header",
        "ax_labels": ["star"],
        "bounds": [1508, 201, 88, 28],
    },
    {
        "slug": "wiki",
        "element": "the Wiki link in the repo navigation bar",
        "ax_labels": ["wiki"],
        "bounds": [865, 141, 70, 32],
    },
]


def truth_norm(bounds):
    x, y, w, h = bounds
    cx = x + w / 2
    cy = y + h / 2
    return round(cx / SCREEN_W * 1000, 1), round(cy / SCREEN_H * 1000, 1), cx, cy


def ax_lookup(bundle="company.thebrowser.Browser"):
    """Time one computer describe call and search it for the targets."""
    start = time.perf_counter()
    proc = subprocess.run(
        ["computer", "describe", "--bundle", bundle, "--json"],
        capture_output=True,
        text=True,
        timeout=30,
    )
    seconds = time.perf_counter() - start
    found = {}
    element_count = None
    truncated = None
    if proc.returncode == 0:
        try:
            data = json.loads(proc.stdout)
            element_count = data.get("element_count")
            truncated = data.get("truncated")

            def walk(node):
                if isinstance(node, dict):
                    label = str(node.get("label", "")).strip().lower()
                    for target in TARGETS:
                        if label in target["ax_labels"] and node.get("bounds"):
                            found[target["slug"]] = node["bounds"]
                    for value in node.values():
                        walk(value)
                elif isinstance(node, list):
                    for value in node:
                        walk(value)

            walk(data)
        except json.JSONDecodeError:
            pass
    return {
        "ax_seconds": round(seconds, 3),
        "ax_returncode": proc.returncode,
        "ax_element_count": element_count,
        "ax_truncated": truncated,
        "ax_found": found,
    }


def crop_for_target(target, downscale=1.0):
    from PIL import Image

    _, _, cx, cy = truth_norm(target["bounds"])
    x0 = max(0, min(SCREEN_W - CROP_W, int(cx - CROP_W / 2)))
    y0 = max(0, min(SCREEN_H - CROP_H, int(cy - CROP_H / 2)))
    suffix = "" if downscale == 1.0 else f"-{downscale:g}x"
    out = Path(__file__).resolve().parent / f"crop-exp4-{target['slug']}{suffix}.jpg"
    start = time.perf_counter()
    with Image.open(SCREENSHOT) as img:
        crop = img.crop((x0, y0, x0 + CROP_W, y0 + CROP_H))
        if downscale != 1.0:
            crop = crop.resize(
                (int(CROP_W * downscale), int(CROP_H * downscale)),
                Image.LANCZOS,
            )
        crop.save(out, "JPEG", quality=85)
    prep = time.perf_counter() - start
    return out, x0, y0, prep


def crop_ground(target, downscale=1.0):
    crop_path, x0, y0, prep = crop_for_target(target, downscale)
    start = time.perf_counter()
    result = locate(str(crop_path), target["element"])
    api = time.perf_counter() - start
    tx, ty, _, _ = truth_norm(target["bounds"])
    mapped = None
    error = None
    if result.get("found") and result.get("x") is not None:
        full_x = (x0 + result["x"] / 1000 * CROP_W) / SCREEN_W * 1000
        full_y = (y0 + result["y"] / 1000 * CROP_H) / SCREEN_H * 1000
        mapped = [round(full_x, 1), round(full_y, 1)]
        error = [round(full_x - tx, 1), round(full_y - ty, 1)]
    total = prep + api
    return {
        "slug": target["slug"],
        "element": target["element"],
        "crop_box_px": [x0, y0, CROP_W, CROP_H],
        "crop_file": crop_path.name,
        "crop_bytes": crop_path.stat().st_size,
        "prep_seconds": round(prep, 3),
        "api_seconds": round(api, 3),
        "crop_total_seconds": round(total, 3),
        "actions_per_min_api": round(60 / api, 1) if api else None,
        "actions_per_min_total": round(60 / total, 1) if total else None,
        "raw_crop_result": result,
        "mapped_full_norm": mapped,
        "truth_norm": [tx, ty],
        "error_norm": error,
    }


def main(argv):
    parser = argparse.ArgumentParser()
    parser.add_argument("--ax-only", action="store_true", help="AX lookup only, no API calls")
    parser.add_argument("--crop", action="store_true", help="AX lookup plus one crop API call per target")
    parser.add_argument("--downscale", type=float, default=1.0, help="crop image scale, same field of view")
    args = parser.parse_args(argv)
    if not (args.ax_only or args.crop):
        parser.error("pick --ax-only or --crop")

    report = {"ax": ax_lookup(), "targets": []}
    if args.crop:
        for target in TARGETS:
            row = crop_ground(target, args.downscale)
            row["with_ax_seconds"] = round(report["ax"]["ax_seconds"] + row["crop_total_seconds"], 3)
            report["targets"].append(row)
    print(json.dumps(report, indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
