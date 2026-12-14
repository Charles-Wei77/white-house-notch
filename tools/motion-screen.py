#!/usr/bin/env python3
"""What the screen showed in each phase of a `--motion-bench` run.

    open -n build/Build/Products/Release/ClangNotch.app --args --motion-bench run.json
    record-notch 100 run.mp4 1500 960 --app <its pid>
    motion-screen.py run.json run.mp4 [open,close,…]

The bench counts the main thread's frames. The notch's outline and a window's own fade are
drawn by the system and keep moving while the main thread is busy, so a phase can drop
twenty of the bench's frames and none on the screen. This reads the recording instead: in
each phase the frames in which the picture moved, from the first to the last of that
burst of motion, how many of the display's frames it left out and the longest it stood
still in between. Needs ffmpeg and numpy.

A window the system zooms in as it appears (the brief) grows a whole pixel at a time, and at
the end of that a step takes several frames: those count as left out here, and are not.
"""

import json
import statistics
import subprocess
import sys
from itertools import pairwise
from pathlib import Path

import numpy as np

# Points at the top left out: what the closed notch shows there never stands still.
STRIP = 40
# A pixel changed when its grey moved by more than this, of 255.
PIXEL = 10
# A frame moved when it changed this share of what the phase's busiest frame changed, and at
# least FLOOR pixels (one per point): a spinner turning in the open panel is not the panel moving.
SHARE = 0.02
FLOOR = 40
# The burst of motion is over once nothing has moved for this long.
PAUSE = 0.1


def changes(video: Path, scale: int) -> list[int]:
    """For each frame of the recording, how many pixels differ from the frame before."""
    probe = subprocess.run(
        ["ffprobe", "-v", "error", "-select_streams", "v:0", "-show_entries", "stream=width,height",
         "-of", "csv=p=0", str(video)],
        check=True, capture_output=True, text=True)
    width, height = (int(value) // scale for value in probe.stdout.strip().split(","))
    decode = subprocess.Popen(
        ["ffmpeg", "-v", "error", "-i", str(video), "-vf", f"scale={width}:{height},format=gray",
         "-fps_mode", "passthrough", "-f", "rawvideo", "-"],
        stdout=subprocess.PIPE)
    assert decode.stdout is not None
    counts: list[int] = []
    before = None
    while len(raw := decode.stdout.read(width * height)) == width * height:
        frame = np.frombuffer(raw, dtype=np.uint8).reshape(height, width)[STRIP:].astype(np.int16)
        counts.append(0 if before is None else int((np.abs(frame - before) > PIXEL).sum()))
        before = frame
    if decode.wait() != 0:
        sys.exit(f"ffmpeg could not read {video}")
    return counts


def burst(phase: dict, stamps: list[float], counts: list[int], period: float) -> dict[str, float] | None:
    """The phase's first burst of motion on the screen, or None when nothing moved."""
    start = phase["start"]
    inside = [i for i, at in enumerate(stamps) if start - period <= at <= start + phase["seconds"]]
    if not inside:
        return None
    need = max(FLOOR, max(counts[i] for i in inside) * SHARE)
    moving = [stamps[i] for i in inside if counts[i] >= need]
    if len(moving) < 2:
        return None
    run = [moving[0]]
    for at in moving[1:]:
        if at - run[-1] > PAUSE:
            break
        run.append(at)
    due = round((run[-1] - run[0]) / period) + 1
    return {
        "first": (run[0] - start) * 1000,
        "lasted": (run[-1] - run[0]) * 1000,
        "skipped": max(due - len(run), 0),
        "pause": max((b - a for a, b in pairwise(run)), default=0) * 1000,
    }


def main() -> None:
    if len(sys.argv) not in (3, 4):
        sys.exit(__doc__)
    bench = json.loads(Path(sys.argv[1]).read_text())
    video = Path(sys.argv[2])
    only = set(sys.argv[3].split(",")) if len(sys.argv) == 4 else None
    recording = json.loads(video.with_suffix(".frames.json").read_text())
    stamps: list[float] = recording["frames"]
    counts = changes(video, recording["scale"])
    if len(counts) != len(stamps):
        sys.exit(f"{video} has {len(counts)} frames and its .frames.json {len(stamps)}")
    period = 1 / bench["refreshHz"]

    names: list[str] = []
    seen: dict[str, list[dict[str, float]]] = {}
    still: dict[str, int] = {}
    thread: dict[str, list[dict]] = {}
    for phase in bench["phases"]:
        name = phase["name"]
        if only is not None and name not in only:
            continue
        if name not in seen:
            names.append(name)
            seen[name], still[name], thread[name] = [], 0, []
        thread[name].append(phase)
        found = burst(phase, stamps, counts, period)
        if found is None:
            still[name] += 1
        else:
            seen[name].append(found)

    print("屏幕：开始动、动了多久、少画的帧、中途最长停顿，各为中位（最差）；主线程：测速数的掉帧和最长忙")
    for name in names:
        runs = seen[name]
        main_thread = (f"主线程掉 {statistics.median(p['droppedFrames'] for p in thread[name]):.0f} 帧、"
                       f"最长忙 {statistics.median(p['longestBusyMs'] for p in thread[name]):.0f} ms")
        if not runs:
            print(f"{name:18s} {len(thread[name]):2d} 次  屏幕上没动  | {main_thread}")
            continue

        def both(key: str, runs: list[dict[str, float]] = runs) -> str:
            values = [run[key] for run in runs]
            return f"{statistics.median(values):4.0f}（{max(values):4.0f}）"

        unmoved = f"，{still[name]} 次没动" if still[name] else ""
        print(f"{name:18s} {len(thread[name]):2d} 次  开始动 {both('first')} ms  动了 {both('lasted')} ms  "
              f"少画 {both('skipped')} 帧  最长停顿 {both('pause')} ms{unmoved}  | {main_thread}")


if __name__ == "__main__":
    main()
