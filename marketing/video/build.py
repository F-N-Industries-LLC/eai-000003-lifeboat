#!/usr/bin/env python3
"""Builds the Lifeboat short videos from scripts/*.json.

For each script: narration per beat (narrate.py), a timeline (beat lengths follow the speech),
frames rendered by tools/render.swift from the app's own captures, captions timed to the words
(or spread over each beat when the voice gives no timings), narration normalised to -14 LUFS, then
  out/<name>.mp4         1080x1920, H.264 High, yuv420p, 30 fps, AAC 48 kHz, faststart
  out/<name>-square.mp4  1080x1080 (unless --no-square)
  out/<name>-cover.png   1080x1920 cover frame
  out/<name>.srt         the narration as subtitles
The short clips (scripts/shorts/*.json) go to out/shorts/ with the same four files.

Usage: python3 marketing/video/build.py [--voice say|elevenlabs] [--only <name>] [--no-square]
"""

from __future__ import annotations

import argparse
import json
import math
import re
import subprocess
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import narrate  # noqa: E402

HERE = Path(__file__).resolve().parent
REPO = HERE.parent.parent
FRAMES = HERE / "frames"
CAPTURES = REPO / "marketing" / "captures"
OUT = HERE / "out"
WORK = HERE / ".cache" / "build"
RENDER = HERE / ".cache" / "render"
MARK = REPO / "shared" / "brand" / "mark-512.png"
THEME = "light"
REPOSITORY = "F-N-Industries-LLC/eai-000003-lifeboat"

FPS = 30
CROSSFADE = 0.4
LEAD = 0.25          # silence before each beat's speech
TAIL = 0.3           # silence after it
END_HOLD = 1.6       # the end card stays after the last word
MAX_PHRASE = 30      # characters per subtitle line

LAYOUTS = {
    # Phones: everything centred on x = 540 with equal margins; captions stay out of the bottom
    # 20% (y > 1536), where the platforms put their buttons and descriptions.
    "vertical": {"size": (1080, 1920), "layout": {
        "caption": {"x": 70, "y": 220, "w": 940, "size": 74},
        "box": {"x": 70, "y": 470, "w": 940, "h": 930},
        "subtitle": {"x": 70, "y": 1432, "w": 940, "size": 42}}},
    "square": {"size": (1080, 1080), "layout": {
        "caption": {"x": 70, "y": 56, "w": 940, "size": 58},
        "box": {"x": 110, "y": 200, "w": 860, "h": 700},
        "subtitle": {"x": 70, "y": 940, "w": 940, "size": 36}}},
}


def run(cmd, **kw):
    return subprocess.run(cmd, check=True, **kw)


def resolve(ref: str) -> list[Path]:
    """'motion/spaces' is every frame of that sequence in order; 'motion/spaces-02' one frame;
    'mac/sidebar-work' or 'extension/sidebar' a capture from marketing/captures."""
    kind, _, name = ref.partition("/")
    if kind == "motion":
        exact = FRAMES / f"motion-{name}-{THEME}.png"
        if exact.exists():
            return [exact]
        frames = sorted(FRAMES.glob(f"motion-{name}-[0-9][0-9]-{THEME}.png"))
        if frames:
            return frames
    elif kind in ("mac", "extension"):
        path = CAPTURES / kind / f"{name}-{THEME}.png"
        if path.exists():
            return [path]
    sys.exit(f"build: no frames for {ref!r} (run build.sh --capture to draw the motion frames)")


def expand(visual: dict) -> list[dict]:
    frames = []
    for item in visual["show"]:
        entry = item if isinstance(item, dict) else {"ref": item}
        for path in resolve(entry["ref"]):
            frame = {"path": str(path)}
            for key in ("width", "align"):
                if key in entry:
                    frame[key] = entry[key]
            if "anchor" in entry:
                frame["anchorFrom"] = entry["anchor"]
                frame["anchorTo"] = entry.get("anchorTo", entry["anchor"])
            frames.append(frame)
    return frames


def phrases(words: list[dict]) -> list[dict]:
    """Groups timed words into short subtitle lines: a clause per line where it fits, otherwise the
    clause split into lines of about equal length, so a line never ends on a dangling word."""
    clauses, current = [], []
    for word in words:
        current.append(word)
        if re.search(r"[.,:;?!]$", word["word"]):
            clauses.append(current)
            current = []
    if current:
        clauses.append(current)
    # Very short clauses ("Still on Arc?") join the next one when the two fit on a line.
    merged = []
    for clause in clauses:
        if merged and len(" ".join(w["word"] for w in merged[-1] + clause)) <= MAX_PHRASE and \
                len(" ".join(w["word"] for w in merged[-1])) < 12:
            merged[-1] = merged[-1] + clause
        else:
            merged.append(clause)
    lines = []
    for clause in merged:
        text = " ".join(w["word"] for w in clause)
        count = max(1, math.ceil(len(text) / MAX_PHRASE))
        target = len(text) / count
        line = []
        for word in clause:
            if line and len(" ".join(w["word"] for w in line)) >= target * 0.92:
                lines.append(line)
                line = []
            line.append(word)
        if line:
            # A lone last word joins the line before it rather than flashing up by itself.
            if len(line) == 1 and len(clause) > 1 and len(" ".join(w["word"] for w in lines[-1] + line)) <= MAX_PHRASE + 6:
                lines[-1] = lines[-1] + line
            else:
                lines.append(line)
    return [{"text": " ".join(w["word"] for w in p), "start": p[0]["start"], "end": p[-1]["end"]} for p in lines]


def estimated_words(text: str, duration: float) -> list[dict]:
    """With no timings from the voice, spreads the words over the speech by their length."""
    tokens = text.split()
    weights = [len(t) + 2 + (4 if re.search(r"[.,:;?!]$", t) else 0) for t in tokens]
    total = sum(weights)
    speech = max(duration - 0.15, 0.5)
    t, words = 0.05, []
    for token, weight in zip(tokens, weights):
        span = speech * weight / total
        words.append({"word": token, "start": t, "end": t + span})
        t += span
    return words


def plan(script: dict, narration: list[dict]) -> tuple[list[dict], list[dict], float]:
    beats, subtitles, t = [], [], 0.0
    for index, (beat, voice) in enumerate(zip(script["beats"], narration)):
        visual = beat["visual"]
        speech = LEAD + voice["duration"] + TAIL
        last = index == len(script["beats"]) - 1
        if visual.get("endcard"):
            length = speech + script.get("endHold", END_HOLD)
            resolved = {"kind": "endcard", "image": str(MARK),
                        "lines": ["Lifeboat.", "Free and open source.", "github.com/F-N-Industries-LLC/", "eai-000003-lifeboat"]}
        else:
            frames = expand(visual)
            step = visual.get("step", 1.0)
            delay = 0.35 if len(frames) > 1 else 0
            length = max(speech, delay + step * (len(frames) - 1) + 1.0)
            if last:
                length += script.get("endHold", END_HOLD)
            times = [t + delay + step * i for i in range(len(frames))]
            times[0] = t - CROSSFADE  # the first frame is there for the fade in
            for frame, start in zip(frames, times):
                frame["start"] = start
            for frame, following in zip(frames, times[1:] + [t + length + CROSSFADE]):
                frame["end"] = following
            resolved = {"kind": "frames", "frames": frames, # Keystrokes replace each other at once; bigger changes cross-fade.
                        "stepFade": visual.get("stepFade", 0.04 if step < 0.5 else 0.14)}
            for key in ("width", "align", "panWindow"):
                if key in visual:
                    resolved[key] = visual[key]
            if "anchor" in visual:
                resolved["anchorFrom"] = visual["anchor"]
                resolved["anchorTo"] = visual.get("anchorTo", visual["anchor"])
            if "zoom" in visual:
                resolved["zoomFrom"], resolved["zoomTo"] = visual["zoom"]
        beats.append({"start": t, "end": t + length, "caption": beat["caption"], "visual": resolved,
                      "speechAt": t + LEAD, "speech": voice})
        words = voice["words"] or estimated_words(beat["narration"], voice["duration"])
        for phrase in phrases(words):
            subtitles.append({"text": phrase["text"], "start": t + LEAD + phrase["start"], "end": t + LEAD + phrase["end"]})
        t += length
    # Each line stays until the next begins (within a beat), so the captions never flicker.
    for current, following in zip(subtitles, subtitles[1:]):
        if following["start"] - current["end"] < 0.6:
            current["end"] = following["start"]
        else:
            current["end"] += 0.3
    if subtitles:
        subtitles[-1]["end"] += 0.4
    return beats, subtitles, t


def timeline(script: dict, beats: list[dict], subtitles: list[dict], duration: float, layout: str) -> dict:
    spec = LAYOUTS[layout]
    return {
        "width": spec["size"][0], "height": spec["size"][1], "fps": FPS, "duration": duration, "crossfade": CROSSFADE,
        "layout": spec["layout"], "background": script["background"],
        "beats": [{k: b[k] for k in ("start", "end", "caption", "visual")} for b in beats],
        "subtitles": subtitles,
    }


def srt_time(seconds: float) -> str:
    ms = int(round(seconds * 1000))
    return f"{ms // 3600000:02d}:{ms // 60000 % 60:02d}:{ms // 1000 % 60:02d},{ms % 1000:03d}"


def write_srt(subtitles: list[dict], path: Path) -> None:
    lines = []
    for n, s in enumerate(subtitles, 1):
        lines += [str(n), f"{srt_time(s['start'])} --> {srt_time(s['end'])}", s["text"], ""]
    path.write_text("\n".join(lines))


def mix_narration(beats: list[dict], duration: float, path: Path) -> None:
    """Places each beat's speech at its time, then normalises the whole to -14 LUFS (two passes)."""
    inputs, filters = [], []
    for i, beat in enumerate(beats):
        inputs += ["-i", beat["speech"]["audio"]]
        delay = int(round(beat["speechAt"] * 1000))
        filters.append(f"[{i}:a]aresample=48000,aformat=channel_layouts=mono,adelay={delay}:all=1[a{i}]")
    mix = "".join(f"[a{i}]" for i in range(len(beats)))
    graph = ";".join(filters) + f";{mix}amix=inputs={len(beats)}:normalize=0:dropout_transition=0,apad,atrim=0:{duration:.3f}[m]"
    raw = path.with_suffix(".raw.wav")
    run(["ffmpeg", "-loglevel", "error", "-y", *inputs, "-filter_complex", graph, "-map", "[m]", "-ar", "48000", str(raw)])
    probe = subprocess.run(["ffmpeg", "-hide_banner", "-i", str(raw), "-af",
                            "loudnorm=I=-14:TP=-1.5:LRA=11:print_format=json", "-f", "null", "-"],
                           check=True, capture_output=True, text=True).stderr
    m = json.loads(probe[probe.rindex("{"):probe.rindex("}") + 1])
    measured = (f"measured_I={m['input_i']}:measured_TP={m['input_tp']}:measured_LRA={m['input_lra']}:"
                f"measured_thresh={m['input_thresh']}:offset={m['target_offset']}:linear=true")
    run(["ffmpeg", "-loglevel", "error", "-y", "-i", str(raw), "-af", f"loudnorm=I=-14:TP=-1.5:LRA=11:{measured}",
         "-ar", "48000", "-ac", "2", str(path)])
    raw.unlink()


def encode(timeline_path: Path, size: tuple[int, int], audio: Path, out: Path) -> None:
    render = subprocess.Popen([str(RENDER), str(timeline_path)], stdout=subprocess.PIPE)
    ffmpeg = subprocess.run(["ffmpeg", "-loglevel", "error", "-y",
                             "-f", "rawvideo", "-pix_fmt", "bgra", "-s", f"{size[0]}x{size[1]}", "-r", str(FPS), "-i", "-",
                             "-i", str(audio),
                             "-map", "0:v", "-map", "1:a",
                             "-c:v", "libx264", "-profile:v", "high", "-pix_fmt", "yuv420p", "-preset", "slow", "-crf", "20",
                             "-r", str(FPS), "-g", str(FPS * 2),
                             "-c:a", "aac", "-b:a", "160k", "-ar", "48000",
                             "-movflags", "+faststart", "-shortest", str(out)], stdin=render.stdout)
    render.stdout.close()
    if render.wait() != 0 or ffmpeg.returncode != 0:
        sys.exit(f"build: encoding {out.name} failed")


def build(script_path: Path, voice: str, square: bool) -> None:
    script = json.loads(script_path.read_text())
    name = script["name"]
    # scripts/shorts/<name>.json -> out/shorts/<name>.mp4
    out_dir = OUT / script_path.parent.relative_to(HERE / "scripts")
    narration, label = narrate.narrate_script(script, voice)
    beats, subtitles, duration = plan(script, narration)
    out_dir.mkdir(parents=True, exist_ok=True)
    WORK.mkdir(parents=True, exist_ok=True)

    audio = WORK / f"{name}.wav"
    mix_narration(beats, duration, audio)
    write_srt(subtitles, out_dir / f"{name}.srt")

    layouts = ["vertical"] + (["square"] if square else [])
    for layout in layouts:
        spec = timeline(script, beats, subtitles, duration, layout)
        path = WORK / f"{name}-{layout}.timeline.json"
        path.write_text(json.dumps(spec, indent=1))
        suffix = "" if layout == "vertical" else "-square"
        encode(path, LAYOUTS[layout]["size"], audio, out_dir / f"{name}{suffix}.mp4")
        if layout == "vertical":
            # The cover: the hook beat, once its frame and caption have settled.
            cover_at = min(beats[0]["end"] - 0.5, 1.2)
            run([str(RENDER), str(path), "--png", str(out_dir / f"{name}-cover.png"), "--at", f"{cover_at:.2f}", "--no-subtitles"])
    print(f"build: {out_dir.relative_to(HERE)}/{name}: {duration:.1f}s, {len(beats)} beats, voice: {label}")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--voice", choices=["say", "elevenlabs"], default="say")
    parser.add_argument("--only", help="build only the script with this name")
    parser.add_argument("--no-square", action="store_true")
    parser.add_argument("--shorts", action="store_true", help="build only the short clips in scripts/shorts")
    args = parser.parse_args()
    if not RENDER.exists() or RENDER.stat().st_mtime < (HERE / "tools" / "render.swift").stat().st_mtime:
        RENDER.parent.mkdir(parents=True, exist_ok=True)
        run(["swiftc", "-O", str(HERE / "tools" / "render.swift"), "-o", str(RENDER)])
    scripts = sorted((HERE / "scripts").glob("*.json")) + sorted((HERE / "scripts" / "shorts").glob("*.json"))
    if args.shorts:
        scripts = [s for s in scripts if s.parent.name == "shorts"]
    if args.only:
        scripts = [s for s in scripts if s.stem in args.only.split(",")]
    for script in scripts:
        build(script, args.voice, not args.no_square)


if __name__ == "__main__":
    main()
