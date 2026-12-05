#!/usr/bin/env python3
"""Narration for the Lifeboat short videos, one audio file per beat, cached.

Two voices:

  say         (default) macOS `say`, a placeholder voice so the whole pipeline runs with no account.
  elevenlabs  ElevenLabs text to speech through the official Python SDK (`pip install elevenlabs`).
              Only the narration text of each beat is sent. Word timings come back with the audio
              when the SDK offers `convert_with_timestamps`, and the captions follow them.

The ElevenLabs key is looked up in this order and never printed, logged or written anywhere:
  1. ELEVENLABS_API_KEY already in the environment
  2. the repository's .env (git-ignored)
  3. ~/.config/lifeboat/elevenlabs.env
Each file holds KEY=VALUE lines, e.g. ELEVENLABS_API_KEY=... and optionally ELEVENLABS_VOICE_ID=...

With no key, `--voice elevenlabs` falls back to `say` and says so loudly.

Usage (standalone; build.py calls `narrate_script`):
  python3 marketing/video/narrate.py marketing/video/scripts/keep-your-arc.json [--voice say|elevenlabs]
"""

from __future__ import annotations

import argparse
import base64
import hashlib
import json
import os
import subprocess
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
REPO = HERE.parent.parent
CACHE = HERE / ".cache" / "audio"

SAY_VOICE = os.environ.get("LIFEBOAT_SAY_VOICE", "Samantha")
SAY_RATE = os.environ.get("LIFEBOAT_SAY_RATE", "178")

ELEVEN_MODEL = os.environ.get("ELEVENLABS_MODEL_ID", "eleven_v4")
ELEVEN_DEFAULT_VOICE = "JBFqnCBsd6RMkjVDRZzb"  # George, a premade voice
ELEVEN_FORMAT = "mp3_44100_128"
ELEVEN_SETTINGS = {"stability": 0.5, "similarity_boost": 0.75}

KEY_FILES = [REPO / ".env", Path.home() / ".config" / "lifeboat" / "elevenlabs.env"]


def _load_key_files() -> None:
    """Reads ELEVENLABS_* lines from the key files into this process's environment, without
    overriding what is already set and without printing anything."""
    for path in KEY_FILES:
        if os.environ.get("ELEVENLABS_API_KEY"):
            break
        try:
            lines = path.read_text().splitlines()
        except OSError:
            continue
        for line in lines:
            line = line.strip()
            if not line or line.startswith("#") or "=" not in line:
                continue
            name, _, value = line.partition("=")
            name = name.strip().removeprefix("export ").strip()
            value = value.strip().strip('"').strip("'")
            if name.startswith("ELEVENLABS_") and value and name not in os.environ:
                os.environ[name] = value


def has_key() -> bool:
    _load_key_files()
    return bool(os.environ.get("ELEVENLABS_API_KEY"))


def _duration(path: Path) -> float:
    out = subprocess.run(["ffprobe", "-v", "error", "-show_entries", "format=duration", "-of", "csv=p=0", str(path)],
                         check=True, capture_output=True, text=True).stdout.strip()
    return float(out)


def _words_from_characters(chars, starts, ends):
    """Groups ElevenLabs' per-character alignment into words with start and end times."""
    words, current, w_start, w_end = [], "", None, None
    for ch, s, e in zip(chars, starts, ends):
        if ch.isspace():
            if current:
                words.append({"word": current, "start": w_start, "end": w_end})
            current, w_start, w_end = "", None, None
            continue
        if not current:
            w_start = s
        current += ch
        w_end = e
    if current:
        words.append({"word": current, "start": w_start, "end": w_end})
    return words


def _get(obj, *names):
    for name in names:
        if isinstance(obj, dict) and name in obj:
            return obj[name]
        if hasattr(obj, name):
            return getattr(obj, name)
    return None


# MARK: say

def _say(text: str, key: str) -> dict:
    audio = CACHE / f"{key}.aiff"
    if not audio.exists():
        tmp = audio.with_suffix(".tmp.aiff")
        subprocess.run(["say", "-v", SAY_VOICE, "-r", SAY_RATE, "-o", str(tmp), text], check=True)
        tmp.rename(audio)
    return {"audio": str(audio), "duration": _duration(audio), "words": None}


# MARK: ElevenLabs

def _client():
    try:
        from elevenlabs import ElevenLabs  # type: ignore
    except ImportError:
        sys.exit("narrate: the ElevenLabs SDK is not installed. Run through uv, which installs it in an isolated\n"
                 "environment: uv run --with-requirements marketing/video/requirements.txt marketing/video/build.py --voice elevenlabs")
    return ElevenLabs()  # reads ELEVENLABS_API_KEY from the environment


def _eleven(client, text: str, voice: str, previous: str | None, following: str | None, key: str) -> dict:
    audio = CACHE / f"{key}.mp3"
    timing = CACHE / f"{key}.words.json"
    if audio.exists():
        words = json.loads(timing.read_text()) if timing.exists() else None
        return {"audio": str(audio), "duration": _duration(audio), "words": words}

    from elevenlabs import VoiceSettings  # type: ignore
    common = dict(text=text, voice_id=voice, model_id=ELEVEN_MODEL, output_format=ELEVEN_FORMAT,
                  voice_settings=VoiceSettings(**ELEVEN_SETTINGS))
    if previous:
        common["previous_text"] = previous
    if following:
        common["next_text"] = following

    words = None
    tts = client.text_to_speech
    if hasattr(tts, "convert_with_timestamps"):
        try:
            result = tts.convert_with_timestamps(**common)
            data = base64.b64decode(_get(result, "audio_base_64", "audio_base64"))
            alignment = _get(result, "alignment") or _get(result, "normalized_alignment")
            if alignment is not None:
                words = _words_from_characters(_get(alignment, "characters"),
                                               _get(alignment, "character_start_times_seconds"),
                                               _get(alignment, "character_end_times_seconds"))
        except Exception as error:  # noqa: BLE001 - fall back to the plain endpoint, never print the key
            print(f"narrate: with-timestamps failed ({type(error).__name__}); using plain text to speech, "
                  f"captions timed per beat", file=sys.stderr)
            data = b"".join(tts.convert(**common))
    else:
        data = b"".join(tts.convert(**common))

    tmp = audio.with_suffix(".tmp.mp3")
    tmp.write_bytes(data)
    tmp.rename(audio)
    if words:
        timing.write_text(json.dumps(words))
    return {"audio": str(audio), "duration": _duration(audio), "words": words}


# MARK: Script

def narrate_script(script: dict, voice: str = "say") -> tuple[list[dict], str]:
    """Returns one {audio, duration, words} per beat, and a label for the voice actually used."""
    CACHE.mkdir(parents=True, exist_ok=True)
    texts = [beat["narration"] for beat in script["beats"]]

    if voice == "elevenlabs" and not has_key():
        print("\n" + "!" * 78 + "\nnarrate: no ELEVENLABS_API_KEY found (environment, .env, ~/.config/lifeboat/elevenlabs.env).\n"
              "narrate: falling back to macOS `say`. THE RESULT IS A PLACEHOLDER VOICE.\n" + "!" * 78 + "\n", file=sys.stderr)
        voice = "say"

    results = []
    if voice == "elevenlabs":
        voice_id = os.environ.get("ELEVENLABS_VOICE_ID", ELEVEN_DEFAULT_VOICE)
        client = _client()
        for i, text in enumerate(texts):
            previous = texts[i - 1] if i > 0 else None
            following = texts[i + 1] if i + 1 < len(texts) else None
            key = hashlib.sha256(json.dumps(["elevenlabs", text, voice_id, ELEVEN_MODEL, ELEVEN_FORMAT, ELEVEN_SETTINGS,
                                             previous, following], sort_keys=True).encode()).hexdigest()[:24]
            results.append(_eleven(client, text, voice_id, previous, following, key))
        return results, f"ElevenLabs {ELEVEN_MODEL}, voice {voice_id}"

    print(f"narrate: using macOS `say` ({SAY_VOICE}). This is a PLACEHOLDER voice; "
          f"run with --voice elevenlabs for the real one.", file=sys.stderr)
    for text in texts:
        key = hashlib.sha256(json.dumps(["say", text, SAY_VOICE, SAY_RATE]).encode()).hexdigest()[:24]
        results.append(_say(text, key))
    return results, f"macOS say ({SAY_VOICE}), placeholder"


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("script", type=Path)
    parser.add_argument("--voice", choices=["say", "elevenlabs"], default="say")
    args = parser.parse_args()
    script = json.loads(args.script.read_text())
    results, label = narrate_script(script, args.voice)
    total = 0.0
    for beat, result in zip(script["beats"], results):
        total += result["duration"]
        timed = "word-timed" if result["words"] else "beat-timed"
        print(f"{result['duration']:5.2f}s  {timed}  {beat['narration']}")
    print(f"total speech {total:.1f}s, {label}")


if __name__ == "__main__":
    main()
