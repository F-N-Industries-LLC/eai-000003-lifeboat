#!/bin/bash
# Builds Lifeboat.app.
#
#   apple/scripts/build.sh                       a debug build, signed to run on this Mac
#   CONFIGURATION=Release apple/scripts/build.sh a release build
#   CODE_SIGN_IDENTITY="Developer ID Application: ..." DEVELOPMENT_TEAM=ABCDE12345 apple/scripts/build.sh
#
# The Xcode project is generated from apple/project.yml each time; it is never edited by hand.
# Everything built goes under apple/build.
set -euo pipefail

apple="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$apple"

# xcode-select may point at the Command Line Tools, which cannot build an app.
if [ -z "${DEVELOPER_DIR:-}" ] && [ -d /Applications/Xcode.app/Contents/Developer ]; then
  export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi

if ! command -v xcodegen >/dev/null 2>&1; then
  echo "error: xcodegen is not installed. Install it with: brew install xcodegen" >&2
  exit 1
fi
if [ ! -f "$apple/../extension/dist/safari/manifest.json" ]; then
  echo "error: the Safari web extension is not built. Run: (cd extension && npm ci && npm run build:safari)" >&2
  exit 1
fi

configuration="${CONFIGURATION:-Debug}"

xcodegen generate --quiet --spec project.yml

xcodebuild \
  -project Lifeboat.xcodeproj \
  -scheme Lifeboat \
  -configuration "$configuration" \
  -derivedDataPath build \
  -skipPackagePluginValidation \
  CODE_SIGN_IDENTITY="${CODE_SIGN_IDENTITY:--}" \
  DEVELOPMENT_TEAM="${DEVELOPMENT_TEAM:-}" \
  build "$@"

echo
echo "Built: $apple/build/Build/Products/$configuration/Lifeboat.app"
