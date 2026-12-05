#!/bin/bash
# Runs every test on the Mac side: `swift test` in each package, then the app's own tests (which
# need the built app around them) through xcodebuild.
#
#   apple/scripts/test.sh              everything
#   apple/scripts/test.sh --packages   the packages only
#   apple/scripts/test.sh --app        the app's tests only
#
# Nothing here touches a real browser: tests that do are opt-in behind LIFEBOAT_LIVE=1.
set -uo pipefail

apple="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$apple"

if [ -z "${DEVELOPER_DIR:-}" ] && [ -d /Applications/Xcode.app/Contents/Developer ]; then
  export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi

run_packages=1
run_app=1
case "${1:-}" in
  --packages) run_app=0 ;;
  --app) run_packages=0 ;;
  "") ;;
  *) echo "usage: $0 [--packages | --app]" >&2; exit 64 ;;
esac

failed=()

if [ "$run_packages" = 1 ]; then
  for package in Packages/BrowserDrivers Packages/LifeboatCore Packages/LifeboatUI SafariExtension; do
    [ -f "$package/Package.swift" ] || continue
    echo "==> swift test: $package"
    if ! swift test --package-path "$package"; then
      failed+=("$package")
    fi
  done
  # Idle CPU is measured on its own, because the process's CPU time counts every test running
  # beside it (constitution principle 11: under 1 % with the sidebar open).
  echo "==> idle CPU, measured alone: Packages/LifeboatUI"
  if ! LIFEBOAT_MEASURE_IDLE=1 swift test --package-path Packages/LifeboatUI --filter "PerformanceTests/idleCPU"; then
    failed+=("idle CPU")
  fi
  # The command bar's 50 ms per keystroke (F7 requirement 6) is a wall-clock budget, so it is
  # checked with these three tests running alone; beside the others they check a looser bound.
  echo "==> keystroke budget, measured alone: Packages/LifeboatCore"
  if ! LIFEBOAT_MEASURE_KEYSTROKE=1 swift test --no-parallel --package-path Packages/LifeboatCore \
      --filter "keystrokePerformance|keystrokeWith500TabsAnd10000Entries|performanceWithTypos"; then
    failed+=("keystroke budget")
  fi
fi

if [ "$run_app" = 1 ]; then
  echo "==> app tests: Lifeboat"
  if ! command -v xcodegen >/dev/null 2>&1; then
    echo "error: xcodegen is not installed. Install it with: brew install xcodegen" >&2
    failed+=("Lifeboat app (xcodegen missing)")
  else
    xcodegen generate --quiet --spec project.yml
    # The app's tests read the built Lifeboat.app; they are not hosted in it. They are built by
    # xcodebuild and run by xctest directly, which needs neither Developer Mode nor the test
    # runner attaching to a process (`xcodebuild test` needs both, and on a Mac without Developer
    # Mode it waits for an approval nobody can give).
    if ! xcodebuild \
        -project Lifeboat.xcodeproj \
        -scheme Lifeboat \
        -configuration Debug \
        -derivedDataPath build \
        -skipPackagePluginValidation \
        CODE_SIGN_IDENTITY="${CODE_SIGN_IDENTITY:--}" \
        DEVELOPMENT_TEAM="${DEVELOPMENT_TEAM:-}" \
        build-for-testing; then
      failed+=("Lifeboat app (build)")
    elif ! xcrun xctest build/Build/Products/Debug/LifeboatAppTests.xctest; then
      failed+=("Lifeboat app")
    fi
  fi
fi

echo
if [ "${#failed[@]}" -gt 0 ]; then
  echo "FAILED: ${failed[*]}"
  exit 1
fi
echo "All tests passed."
