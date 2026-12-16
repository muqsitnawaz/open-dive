#!/usr/bin/env python3
"""
open-dive frame sampler stub.

Skydive streams continuous desktop video to its model. Inkling 2 Small
has no native continuous-video interface, so open-dive samples frames
at 2-5 fps and sends the latest frame(s) plus Accessibility element
data to the model. This stub defines the interface; the real sampler
will sit on computer-cli's ScreenCaptureKit daemon.

TODO:
- Wire to computer-cli helper: request frames at a target fps, downscale
  to a model-friendly resolution, skip unchanged frames (diff threshold).
- Attach Accessibility element list (role, label, bounds) per frame.
- Emit frames over the streaming harness (WebRTC up / WebSocket down),
  with timestamps so see-to-click latency can be measured.
- Never store frames by default; in-memory ring buffer only.
"""

from dataclasses import dataclass, field
import time


@dataclass
class Frame:
    captured_at: float          # time.monotonic() at capture
    image_path: str | None      # stub: path to a screenshot file, if any
    width: int = 0
    height: int = 0
    ax_elements: list[dict] = field(default_factory=list)  # role/label/bounds


class FrameSampler:
    """Stub sampler. Replace `next_frame` with a computer-cli call."""

    def __init__(self, target_fps: float = 3.0):
        if not 0 < target_fps <= 10:
            raise ValueError("target_fps should be in (0, 10]; open-dive targets 2-5")
        self.target_fps = target_fps
        self._last_emit = 0.0

    def next_frame(self) -> Frame | None:
        """Return a frame if the fps budget allows, else None.

        Stub implementation: no capture yet, always returns None.
        """
        now = time.monotonic()
        if now - self._last_emit < 1.0 / self.target_fps:
            return None
        self._last_emit = now
        return None  # TODO: capture via computer-cli ScreenCaptureKit helper


if __name__ == "__main__":
    sampler = FrameSampler(target_fps=3.0)
    print("frame sampler stub: no capture wired yet; see module docstring")
    print("next_frame() ->", sampler.next_frame())
