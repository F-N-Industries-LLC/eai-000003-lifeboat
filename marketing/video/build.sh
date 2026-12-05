#!/bin/zsh
# Builds the Lifeboat short videos. See README.md.
#
#   marketing/video/build.sh                      placeholder voice (macOS say), all three videos
#   marketing/video/build.sh --voice elevenlabs   the real voice (needs the ElevenLabs key; spends credits)
#   marketing/video/build.sh --capture            first redraw the motion frames with the app's demo mode
#   marketing/video/build.sh --only command-bar --no-square
set -euo pipefail
cd "${0:A:h}/../.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"

voice=say
capture=0
pass=()
while (( $# )); do
  case "$1" in
    --voice) voice="$2"; shift 2 ;;
    --capture) capture=1; shift ;;
    *) pass+=("$1"); shift ;;
  esac
done

if (( capture )); then
  app="${LIFEBOAT_APP:-apple/build/Build/Products/Debug/Lifeboat.app}"
  [[ -x "$app/Contents/MacOS/Lifeboat" ]] || apple/scripts/build.sh
  tmp="$(mktemp -d)"
  # Demo mode only: pretend browsers and invented data. Never run the app here without --demo.
  "$app/Contents/MacOS/Lifeboat" --demo --snapshot "$tmp" --only motion-
  rm -f marketing/video/frames/motion-*.png
  mkdir -p marketing/video/frames
  cp "$tmp"/motion-*-light.png marketing/video/frames/
  rm -rf "$tmp"
fi

if [[ "$voice" == elevenlabs ]]; then
  # The SDK goes into uv's own isolated environment, not into the repository or the system Python.
  uv run --no-project --with-requirements marketing/video/requirements.txt \
    python marketing/video/build.py --voice elevenlabs "${pass[@]}"
else
  python3 marketing/video/build.py --voice say "${pass[@]}"
fi
