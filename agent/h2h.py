#!/usr/bin/env python3
"""
h2h: the same tasks, the same Mac, the same stopwatch, for every contestant.

A read-only odax daemon watches the task's app. The clock starts when the
goal is submitted and stops when the task's expected text appears in the
app's accessibility tree, so no contestant grades itself. First change is the
first moment the tree differs from the starting state.

Contestants:
  odrun     open-dive: Inkling 2 Small on Cerebras -> odax semantic actions
  computer  computer-cli's own loop, `computer run` (needs the app allow-listed
            for computer-cli and ANTHROPIC_API_KEY)
  skydive   OpenAI Skydive in the ChatGPT Mac app: posts its launcher hotkey,
            types the goal and presses Return. It takes the keyboard, so it
            refuses to start unless the Mac has been idle for --idle seconds,
            and stops if anyone touches the mouse or keyboard mid-run.

    secrets exec cerebras.ai -- python3 agent/h2h.py --contestant odrun --only calc
    python3 agent/h2h.py --contestant skydive --only calc-mul
"""

import argparse
import ctypes
import ctypes.util
import json
import re
import subprocess
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import odrun  # noqa: E402

BUNDLES = {"Calculator": "com.apple.calculator", "Finder": "com.apple.finder"}

cg = ctypes.CDLL(ctypes.util.find_library("CoreGraphics"))
cg.CGEventCreateKeyboardEvent.restype = ctypes.c_void_p
cg.CGEventCreateKeyboardEvent.argtypes = [ctypes.c_void_p, ctypes.c_uint16, ctypes.c_bool]
cg.CGEventSetFlags.argtypes = [ctypes.c_void_p, ctypes.c_uint64]
cg.CGEventKeyboardSetUnicodeString.argtypes = [ctypes.c_void_p, ctypes.c_ulong, ctypes.c_wchar_p]
cg.CGEventPost.argtypes = [ctypes.c_uint32, ctypes.c_void_p]
cg.CGEventSourceSecondsSinceLastEventType.restype = ctypes.c_double
cg.CGEventSourceSecondsSinceLastEventType.argtypes = [ctypes.c_int32, ctypes.c_uint32]
cf = ctypes.CDLL(ctypes.util.find_library("CoreFoundation"))
cf.CFRelease.argtypes = [ctypes.c_void_p]

OPTION, SHIFT = 0x80000, 0x20000
SPACE, RETURN = 49, 36
HID, ANY_EVENT = 0, 0xFFFFFFFF


def idle_seconds():
    """Seconds since the last real user input (HID state, so our own posts count too)."""
    return cg.CGEventSourceSecondsSinceLastEventType(1, ANY_EVENT)


def key(code, flags=0):
    for down in (True, False):
        e = cg.CGEventCreateKeyboardEvent(None, code, down)
        cg.CGEventSetFlags(e, flags)
        cg.CGEventPost(HID, e)
        cf.CFRelease(e)
        time.sleep(0.01)


def type_text(text):
    for ch in text:
        for down in (True, False):
            e = cg.CGEventCreateKeyboardEvent(None, 0, down)
            cg.CGEventKeyboardSetUnicodeString(e, 1, ch)
            cg.CGEventPost(HID, e)
            cf.CFRelease(e)
        time.sleep(0.005)


class Watch:
    """Polls a read-only odax render until the expected text shows up."""

    def __init__(self, odax, expect):
        self.odax, self.expect = odax, re.compile(expect)
        self.start_tree = odax.render(400)

    def until(self, t0, timeout, abort=None):
        first = None
        while time.perf_counter() - t0 < timeout:
            tree = self.odax.render(400)
            now = time.perf_counter()
            if first is None and tree != self.start_tree:
                first = now - t0
            if self.expect.search(tree):
                return {"pass": True, "total_s": round(now - t0, 3), "first_change_s": first and round(first, 3)}
            if abort and abort():
                return {"pass": False, "aborted": "user input", "total_s": round(now - t0, 3)}
            time.sleep(0.02)
        return {"pass": False, "timeout_s": timeout, "first_change_s": first and round(first, 3)}


def contestant_odrun(task, odax, args):
    t0 = time.perf_counter()
    r = odrun.run(task["app"], task["goal"], args.model, args.effort, odax=odax, verbose=False)
    ok = bool(re.search(task["expect"], r["final_tree"]))
    return {"pass": ok, "total_s": round(time.perf_counter() - t0, 3), "first_change_s": r["first_action_s"],
            "turns": len(r["turns"]), "actions": r["actions"]}


def contestant_computer(task, odax, args):
    w = Watch(odax, task["expect"])
    cmd = ["computer", "run", "--bundle", BUNDLES[task["app"]], "--task", task["goal"],
           "--model", args.computer_model, "--json"]
    t0 = time.perf_counter()
    proc = subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    res = w.until(t0, args.timeout, abort=lambda: proc.poll() is not None and not w.expect.search(odax.render(400)))
    res["exit_s"] = round(time.perf_counter() - t0, 3) if proc.poll() is not None else None
    if proc.poll() is None:
        proc.wait(timeout=args.timeout)
    res["exit"] = proc.returncode
    res["stderr"] = proc.stderr.read()[-300:]
    return res


def contestant_skydive(task, odax, args):
    idle = idle_seconds()
    if idle < args.idle:
        raise SystemExit(f"skydive: the Mac was used {idle:.0f}s ago; it takes the keyboard, so it needs "
                         f"{args.idle}s idle. Rerun when nobody is at the keyboard.")
    w = Watch(odax, task["expect"])
    key(SPACE, OPTION | SHIFT)
    time.sleep(args.launcher_wait)
    type_text(task["goal"])
    last_post = time.perf_counter()
    key(RETURN)
    t0 = time.perf_counter()
    # Skydive moves the pointer and types, which also resets the idle clock; only a
    # long untouched stretch before the run proves nobody was there, so mid-run
    # aborts are left to Skydive's own instant stop (Esc twice, or moving the mouse).
    res = w.until(t0, args.timeout)
    res["typed_s"] = round(t0 - last_post, 3)
    return res


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--contestant", required=True, choices=["odrun", "computer", "skydive"])
    ap.add_argument("--tasks", default=str(Path(__file__).parent / "testdata/tasks.json"))
    ap.add_argument("--only", help="regex on task ids")
    ap.add_argument("--repeat", type=int, default=1)
    ap.add_argument("--timeout", type=float, default=180)
    ap.add_argument("--idle", type=float, default=60, help="skydive: required seconds without user input")
    ap.add_argument("--launcher-wait", type=float, default=0.6, help="skydive: seconds for the launcher to open")
    ap.add_argument("--model", default="inkling-2-small")
    ap.add_argument("--effort", default="low")
    ap.add_argument("--computer-model", default="claude-sonnet-5-5")
    ap.add_argument("--out")
    args = ap.parse_args()
    if args.contestant == "odrun":
        odrun.MODEL.connect()

    tasks = [t for t in json.loads(Path(args.tasks).read_text()) if not args.only or re.search(args.only, t["id"])]
    results, daemons = [], {}
    try:
        for task in tasks:
            key_ = (task["app"], task.get("window"))
            if key_ not in daemons:
                daemons[key_] = odrun.Odax(task["app"], f"/tmp/h2h-{len(daemons)}.sock", task.get("window"))
            odax = daemons[key_]
            for i in range(args.repeat):
                odax.q("\n".join(task.get("setup", []) + ["settle 200"]))
                r = globals()["contestant_" + args.contestant](task, odax, args)
                r.update(id=task["id"], rep=i, contestant=args.contestant)
                print(json.dumps(r), flush=True)
                results.append(r)
    finally:
        for d in daemons.values():
            d.close()
    if args.out:
        Path(args.out).write_text(json.dumps(results, indent=1))


if __name__ == "__main__":
    main()
