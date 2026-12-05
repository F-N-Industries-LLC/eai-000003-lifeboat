#!/bin/bash
# Builds Lifeboat for release and packs it into Lifeboat.dmg, with only the tools macOS and Xcode
# ship (xcodebuild, codesign, hdiutil, and notarytool when notarizing).
#
#   apple/scripts/package.sh                 Release build, signed ad hoc, then apple/build/dist/Lifeboat.dmg
#   apple/scripts/package.sh --no-verify     skip mounting the image and starting the app inside it
#
# Signing. Without settings the app is signed ad hoc ("-"): it runs on this Mac and on any Mac
# where the user allows it in Privacy & Security. To sign for distribution, give the identity:
#
#   CODE_SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID1234)" DEVELOPMENT_TEAM=TEAMID1234 apple/scripts/package.sh
#
# Notarizing runs only when the identity is a Developer ID one and credentials are given, either
#   NOTARY_KEYCHAIN_PROFILE=<profile made with `xcrun notarytool store-credentials`>
# or all three of
#   NOTARY_APPLE_ID=<Apple ID e-mail>  NOTARY_TEAM_ID=<team id>  NOTARY_PASSWORD=<app-specific password>
# Otherwise the script says what to supply and leaves the image un-notarized.
#
# LIFEBOAT_UPDATE_FEED_URL is passed to the build as in build.sh.
set -euo pipefail

apple="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$apple"

verify=1
case "${1:-}" in
  --no-verify) verify=0 ;;
  "") ;;
  *) echo "usage: $0 [--no-verify]" >&2; exit 64 ;;
esac

if [ -z "${DEVELOPER_DIR:-}" ] && [ -d /Applications/Xcode.app/Contents/Developer ]; then
  export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi

identity="${CODE_SIGN_IDENTITY:--}"
dist="$apple/build/dist"
app="$apple/build/Build/Products/Release/Lifeboat.app"
dmg="$dist/Lifeboat.dmg"

echo "==> Release build (signing identity: $identity)"
CONFIGURATION=Release CODE_SIGN_IDENTITY="$identity" "$apple/scripts/build.sh" >"$apple/build/package-build.log" 2>&1 || {
  tail -40 "$apple/build/package-build.log" >&2
  echo "error: the release build failed; the whole log is $apple/build/package-build.log" >&2
  exit 1
}
[ -d "$app" ] || { echo "error: $app was not built" >&2; exit 1; }

echo "==> Checking the signature"
codesign --verify --deep --strict --verbose=1 "$app"
codesign --display --verbose=2 "$app" 2>&1 | grep -E "^(Identifier|Authority|Signature|Runtime|TeamIdentifier)" || true

echo "==> Making the disk image"
mkdir -p "$dist"
staging="$(mktemp -d "${TMPDIR:-/tmp}/lifeboat-dmg.XXXXXX")"
trap 'rm -rf "$staging"' EXIT
ditto "$app" "$staging/Lifeboat.app"
ln -s /Applications "$staging/Applications"
rm -f "$dmg"
hdiutil create -quiet -volname "Lifeboat" -srcfolder "$staging" -fs HFS+ -format UDZO -imagekey zlib-level=9 -ov "$dmg"
if [ "$identity" != "-" ]; then
  codesign --sign "$identity" --timestamp "$dmg"
fi

# Notarization, only with a Developer ID identity and credentials.
notarized=0
if [[ "$identity" == Developer\ ID\ Application* ]]; then
  submit=()
  if [ -n "${NOTARY_KEYCHAIN_PROFILE:-}" ]; then
    submit=(--keychain-profile "$NOTARY_KEYCHAIN_PROFILE")
  elif [ -n "${NOTARY_APPLE_ID:-}" ] && [ -n "${NOTARY_TEAM_ID:-}" ] && [ -n "${NOTARY_PASSWORD:-}" ]; then
    submit=(--apple-id "$NOTARY_APPLE_ID" --team-id "$NOTARY_TEAM_ID" --password "$NOTARY_PASSWORD")
  fi
  if [ "${#submit[@]}" -gt 0 ]; then
    echo "==> Notarizing (this waits for Apple's answer)"
    xcrun notarytool submit "$dmg" "${submit[@]}" --wait
    xcrun stapler staple "$dmg"
    xcrun stapler validate "$dmg"
    notarized=1
  fi
fi
if [ "$notarized" = 0 ]; then
  echo
  echo "Not notarized. To notarize, sign with a Developer ID and give credentials:"
  echo "  CODE_SIGN_IDENTITY=\"Developer ID Application: <name> (<team id>)\" DEVELOPMENT_TEAM=<team id> \\"
  echo "  NOTARY_KEYCHAIN_PROFILE=<profile from: xcrun notarytool store-credentials> $0"
  echo "or NOTARY_APPLE_ID, NOTARY_TEAM_ID and NOTARY_PASSWORD (an app-specific password) instead of the profile."
  echo
fi

if [ "$verify" = 1 ]; then
  echo "==> Verifying the image: it mounts, holds the app and the Applications link, and the app starts"
  mount="$(mktemp -d "${TMPDIR:-/tmp}/lifeboat-mount.XXXXXX")"
  pictures="$(mktemp -d "${TMPDIR:-/tmp}/lifeboat-verify.XXXXXX")"
  hdiutil attach -quiet -nobrowse -readonly -mountpoint "$mount" "$dmg"
  detach() { hdiutil detach -quiet "$mount" || hdiutil detach -quiet -force "$mount"; rm -rf "$mount" "$pictures"; }
  trap 'detach; rm -rf "$staging"' EXIT
  [ -d "$mount/Lifeboat.app" ] || { echo "error: no Lifeboat.app in the image" >&2; exit 1; }
  [ "$(readlink "$mount/Applications")" = "/Applications" ] || { echo "error: no Applications link in the image" >&2; exit 1; }
  codesign --verify --deep --strict "$mount/Lifeboat.app"
  # The app inside the image starts in demo mode and draws one scene: pretend browsers, a
  # temporary folder, no window shown on the screen and nothing asked of macOS.
  "$mount/Lifeboat.app/Contents/MacOS/Lifeboat" --demo --snapshot "$pictures" --only sidebar-work
  [ -s "$pictures/sidebar-work-light.png" ] || { echo "error: the app in the image did not start in demo mode" >&2; exit 1; }
  echo "The app in the image started in demo mode and drew its sidebar."
fi

size="$(stat -f %z "$dmg")"
echo
echo "Packaged: $dmg ($size bytes, $(du -h "$dmg" | cut -f1))"
