#!/usr/bin/env python3
"""Turn the frames of the showcase walkthrough into the README video.

`testShowcaseWalkthrough` saves the screen as `frame-<milliseconds>.png` and writes `marks.txt`:
one line per window change, `<milliseconds> <x> <y> <width> <height> <screen width>`, in screen
points. This script crops every frame to the window on screen at that moment, keeps the real
timing of each recorded step, and writes an MP4 and a GIF. It needs `ffmpeg`.
"""
import argparse
import pathlib
import struct
import subprocess
import tempfile

# The test records only while it holds a step. A longer gap is the test at work, not the app.
LONGEST_FRAME = 0.5
BACKGROUND = "0x1E1F29"
# The video carries its own edge, so it stands off both of GitHub's page colours.
EDGE = "0x3D4150"
END_HOLD = 0.5


def png_width(path):
    with open(path, "rb") as handle:
        return struct.unpack(">I", handle.read(24)[16:20])[0]


def read_marks(folder):
    marks = []
    for line in (folder / "marks.txt").read_text().split("\n"):
        if line.strip():
            marks.append(tuple(int(value) for value in line.split()))
    if not marks:
        raise SystemExit("marks.txt names no window")
    return marks


def segments(folder):
    """Groups of (frames, crop): consecutive frames that show the same window."""
    marks = read_marks(folder)
    frames = sorted(folder.glob("frame-*.png"))
    if not frames:
        raise SystemExit(f"no frames in {folder}")
    groups = []
    for frame in frames:
        at = int(frame.stem.split("-")[1])
        mark = [m for m in marks if m[0] <= at][-1] if marks[0][0] <= at else marks[0]
        if groups and groups[-1][1] == mark:
            groups[-1][0].append((at, frame))
        else:
            groups.append(([(at, frame)], mark))
    return groups


def run(arguments):
    subprocess.run(["ffmpeg", "-loglevel", "error", "-y", *arguments], check=True)


def build(folder, output, gif_width, gif_fps):
    groups = segments(folder)
    all_frames = [item for frames, _ in groups for item in frames]
    scale = png_width(all_frames[0][1]) / groups[0][1][5]
    # The first window on screen sets the size of the video
    width, height = groups[0][1][3], groups[0][1][4]
    with tempfile.TemporaryDirectory() as scratch:
        scratch = pathlib.Path(scratch)
        parts = []
        for index, (frames, (_, x, y, w, h, _)) in enumerate(groups):
            listing = scratch / f"part-{index}.txt"
            lines = []
            for position, (at, frame) in enumerate(frames):
                following = all_frames.index((at, frame)) + 1
                until = all_frames[following][0] if following < len(all_frames) else at + int(END_HOLD * 1000)
                lines += [f"file '{frame.resolve()}'", f"duration {min((until - at) / 1000, LONGEST_FRAME):.3f}"]
            lines.append(f"file '{frames[-1][1].resolve()}'")
            listing.write_text("\n".join(lines) + "\n")
            part = scratch / f"part-{index}.mp4"
            crop = f"crop={round(w * scale)}:{round(h * scale)}:{round(x * scale)}:{round(y * scale)}"
            fit = (f"scale={width}:{height}:force_original_aspect_ratio=decrease:flags=lanczos,"
                   f"pad={width}:{height}:(ow-iw)/2:(oh-ih)/2:color={BACKGROUND},"
                   f"drawbox=0:0:iw:ih:color={EDGE}:t=2")
            run(["-f", "concat", "-safe", "0", "-i", str(listing), "-vf", f"{crop},{fit},fps=30,format=yuv420p",
                 "-c:v", "libx264", "-crf", "18", str(part)])
            parts.append(part)
        joined = scratch / "parts.txt"
        joined.write_text("".join(f"file '{part}'\n" for part in parts))
        output.parent.mkdir(parents=True, exist_ok=True)
        run(["-f", "concat", "-safe", "0", "-i", str(joined), "-c", "copy", "-movflags", "+faststart", str(output)])
    gif = output.with_suffix(".gif")
    palette = f"fps={gif_fps},scale={gif_width}:-1:flags=lanczos,split[a][b];[a]palettegen=stats_mode=diff[p];[b][p]paletteuse=dither=bayer:bayer_scale=5"
    run(["-i", str(output), "-vf", palette, str(gif)])
    for path in (output, gif):
        print(f"{path} {path.stat().st_size / 1_000_000:.1f} MB")


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    parser.add_argument("frames", type=pathlib.Path, help="folder that testShowcaseWalkthrough wrote")
    parser.add_argument("--output", type=pathlib.Path, default=pathlib.Path("docs/user-guide/readme/walkthrough.mp4"))
    parser.add_argument("--gif-width", type=int, default=960)
    parser.add_argument("--gif-fps", type=int, default=10)
    arguments = parser.parse_args()
    build(arguments.frames, arguments.output, arguments.gif_width, arguments.gif_fps)


if __name__ == "__main__":
    main()
