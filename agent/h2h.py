#!/usr/bin/env python3
"""
h2h: the same tasks, the same Mac, the same stopwatch, for every contestant.

An odax daemon watches the task's app; it presses only to reset the task's
starting state before the clock starts. The clock starts when the goal is
submitted and stops when the task's expected text appears in the app's
accessibility tree, so no contestant grades itself. First change is the
first moment the tree differs from the starting state.

Contestants:
  odrun     open-dive: Inkling 2 Small on Cerebras -> odax semantic actions
  computer  computer-cli's own loop, `computer run` (needs the app allow-listed
            for computer-cli and ANTHROPIC_API_KEY)
  skydive   OpenAI Skydive in the ChatGPT Mac app: posts its launcher hotkey,
            waits for Skydive to take keyboard focus, types the goal, checks
            focus again and presses Return. Without focus it stops, closing
            the launcher again only if a new Skydive window appeared. It takes the keyboard, so it refuses
            to start unless the Mac has been idle for --idle seconds; the check
            runs once per session, since Skydive's own input resets the clock. There is
            no mid-run abort from this script; Skydive's own stop (Esc twice,
            or moving the mouse) is the way to interrupt it.
  manual    a person gives the goal to any agent (Skydive by voice or text,
            for example), since Skydive cannot be started by synthetic input.
            The clock starts at the person's last keyboard or mouse input
            before the app first changes. For a spoken goal there is no such
            input, so it starts at the first change, which flatters the agent;
            the result says which start it used.

    secrets exec cerebras.ai -- python3 agent/h2h.py --contestant odrun --only calc
    python3 agent/h2h.py --contestant skydive --only calc-mul
"""

import argparse
import ctypes
import ctypes.util
import json
import os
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
    """Polls the odax render until the expected text shows up."""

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
                return {"pass": False, "aborted": True, "total_s": round(now - t0, 3)}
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
    proc = subprocess.Popen(cmd, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, text=True)
    try:
        def exited():
            if proc.poll() is None:
                return False
            odax.q("settle 200")  # let the last action reach the tree before calling it a miss
            return not w.expect.search(odax.render(400))
        res = w.until(t0, args.timeout, abort=exited)
        if res.get("aborted"):
            res["aborted"] = "computer run exited without the expected result"
    finally:
        if proc.poll() is None:
            proc.kill()
        proc.wait()
    res["exit"] = proc.returncode
    res["stderr"] = proc.stderr.read()[-300:]
    return res


SKYDIVE = "com.openai.sky.dive"


def focused_app():
    r = subprocess.run([str(odrun.ODAX), "focus"], capture_output=True, text=True)
    if r.returncode:
        raise SystemExit(r.stderr.strip())
    return r.stdout.strip()


def skydive_windows():
    out = subprocess.run([str(odrun.ODAX), "windows", "Skydive"], capture_output=True, text=True).stdout
    return {l.split()[0] for l in out.splitlines() if l.strip()}


def poll(cond, timeout):
    end = time.perf_counter() + timeout
    while time.perf_counter() < end:
        if cond():
            return True
        time.sleep(0.05)
    return cond()


def contestant_skydive(task, odax, args):
    if not args.idle_checked:
        idle = idle_seconds()
        if idle < args.idle:
            return {"pass": False, "skipped": f"Mac used {idle:.0f}s ago, needs {args.idle:.0f}s idle"}
        args.idle_checked = True
    w = Watch(odax, task["expect"])
    before = skydive_windows()
    key(SPACE, OPTION | SHIFT)
    if not poll(lambda: focused_app().startswith(SKYDIVE), args.launcher_wait):
        # Typing now would land in another app. The hotkey toggles, so close the launcher
        # only if a new Skydive window really appeared, and confirm it went away.
        if skydive_windows() - before:
            key(SPACE, OPTION | SHIFT)
            closed = poll(lambda: not (skydive_windows() - before), 2)
            state = "launcher closed again" if closed else "launcher may still be open"
        else:
            state = "no launcher window appeared"
        return {"pass": False, "skipped": f"Skydive did not take keyboard focus ({focused_app() or 'unknown'} has it), {state}"}
    goal = task["goal"]
    for i in range(0, len(goal), 8):  # a focus change can leak at most one chunk
        if not focused_app().startswith(SKYDIVE):
            return {"pass": False, "skipped": "Skydive lost keyboard focus while typing, Return not pressed"}
        type_text(goal[i:i + 8])
    if not focused_app().startswith(SKYDIVE):
        return {"pass": False, "skipped": "Skydive lost keyboard focus while typing, Return not pressed"}
    key(RETURN)
    t0 = time.perf_counter()
    return w.until(t0, args.timeout)


def contestant_manual(task, odax, args):
    w = Watch(odax, task["expect"])
    if w.expect.search(w.start_tree):
        return {"pass": False, "skipped": "expected result already showing before the goal was given"}
    print(f"\n>>> Give the agent this goal now: {task['goal']}", file=sys.stderr, flush=True)
    shown = time.perf_counter()
    end = shown + args.timeout
    last_input, first = None, None
    while time.perf_counter() < end:
        now = time.perf_counter()
        event = now - idle_seconds()  # when the latest keyboard or mouse input happened
        if first is None and event > shown:
            last_input = event
        tree = odax.render(400)
        if first is None and tree != w.start_tree:
            first = time.perf_counter()
        if w.expect.search(tree):
            t0, start = (last_input, "last input") if last_input else (first, "first change")
            return {"pass": True, "total_s": round(time.perf_counter() - t0, 3), "clock_start": start,
                    "first_change_s": round(first - t0, 3) if first else None}
        time.sleep(0.02)
    return {"pass": False, "timeout_s": args.timeout}


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--contestant", required=True, choices=["odrun", "computer", "skydive", "manual"])
    ap.add_argument("--tasks", default=str(Path(__file__).parent / "testdata/tasks.json"))
    ap.add_argument("--only", help="regex on task ids")
    ap.add_argument("--repeat", type=int, default=1)
    ap.add_argument("--timeout", type=float, default=180)
    ap.add_argument("--idle", type=float, default=60, help="skydive: required seconds without user input")
    ap.add_argument("--launcher-wait", type=float, default=2.0, help="skydive: max seconds for the launcher to take focus")
    ap.add_argument("--model", default="inkling-2-small")
    ap.add_argument("--effort", default="low")
    ap.add_argument("--computer-model", default="claude-sonnet-5-5")
    ap.add_argument("--out")
    args = ap.parse_args()
    args.idle_checked = False
    if args.contestant == "odrun":
        if "CEREBRAS_API_KEY" not in os.environ:
            raise SystemExit("run under: secrets exec cerebras.ai -- python3 agent/h2h.py ...")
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
                if "skipped" in r and args.contestant == "skydive":
                    return
    finally:
        for d in daemons.values():
            d.close()
        if args.out:
            Path(args.out).write_text(json.dumps(results, indent=1))


if __name__ == "__main__":
    main()
