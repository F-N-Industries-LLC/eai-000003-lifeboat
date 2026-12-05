#!/usr/bin/env bash
# Cross-product integration run: the Mac core, the extension and the Windows core, run together on
# this Mac. See README.md in this folder.
#
#   shared/integration/run.sh [--only routing,fuzzy,backups,pairing] [--seed N] [--keep] [--no-build]
#
# Exit status 0 when every part passed (known findings, listed in known-findings.json, do not fail it).
set -u -o pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
ONLY="routing,fuzzy,backups,pairing"
SEED=20261205
KEEP=0
BUILD=1
while [ $# -gt 0 ]; do
  case "$1" in
    --only) ONLY="$2"; shift 2 ;;
    --seed) SEED="$2"; shift 2 ;;
    --keep) KEEP=1; shift ;;
    --no-build) BUILD=0; shift ;;
    -h|--help) sed -n '2,8p' "$0"; exit 0 ;;
    *) echo "unknown option $1" >&2; exit 64 ;;
  esac
done
wants() { [[ ",$ONLY," == *",$1,"* ]]; }

export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
if [ -z "${DOTNET_ROOT:-}" ] && [ -d /opt/homebrew/opt/dotnet/libexec ]; then export DOTNET_ROOT=/opt/homebrew/opt/dotnet/libexec; fi
export DOTNET_CLI_TELEMETRY_OPTOUT=1 DOTNET_NOLOGO=1
DOTNET="${DOTNET:-dotnet}"

# Short paths on purpose: a Unix socket path must stay under 104 bytes.
WORK="${LIFEBOAT_INTEGRATION_WORK:-$(mktemp -d "${TMPDIR:-/tmp}/lbi.XXXXXX")}"
mkdir -p "$WORK"
OUT="$WORK/reports"
mkdir -p "$OUT"
export LIFEBOAT_INTEGRATION_TMP="$WORK/tmp"
mkdir -p "$LIFEBOAT_INTEGRATION_TMP"
cleanup() {
  if [ "$KEEP" = 0 ]; then
    find "$WORK" -mindepth 1 -maxdepth 1 ! -name reports -exec rm -rf {} +
  fi
}
trap cleanup EXIT

declare -a RESULTS=()
FAILED=0
record() { # part status line
  RESULTS+=("$(printf '%-8s %-4s %s' "$1" "$2" "$3")")
  [ "$2" = "PASS" ] || FAILED=1
}
step() { printf '\n== %s\n' "$*"; }

MAC_ADAPTER="$HERE/mac/.build/debug/LifeboatIntegrationMac"
MAC_HOST="$HERE/mac/.build/debug/lifeboat-host"
WIN_BIN="$WORK/win-bin"
WIN_ADAPTER="$WIN_BIN/LifeboatIntegrationWin.dll"
WIN_HOST="$WORK/win-host"

step "Building the three adapters and the products they use"
if [ "$BUILD" = 1 ]; then
  ( cd "$HERE/mac" && swift build 2>&1 | tail -3 ) || { echo "Mac adapter did not build" >&2; exit 2; }
  "$DOTNET" build "$HERE/win/LifeboatIntegrationWin.csproj" -c Debug -o "$WIN_BIN" 2>&1 | grep -E "error|Build succeeded" | sort -u
  [ -f "$WIN_ADAPTER" ] || { echo "Windows adapter did not build" >&2; exit 2; }
  if wants pairing; then
    "$DOTNET" publish "$ROOT/windows/src/Lifeboat.Host/Lifeboat.Host.csproj" -c Release -r osx-arm64 --self-contained false -o "$WIN_HOST" 2>&1 | tail -1
    ( cd "$ROOT/extension" && node scripts/build.mjs chrome >/dev/null 2>&1 && node scripts/build.mjs chrome --e2e >/dev/null 2>&1 ) || { echo "extension did not build" >&2; exit 2; }
    echo "extension: dist/chrome and dist/chrome-e2e built"
  fi
else
  # Reuse what an earlier --keep run built, if it was told where.
  WIN_ADAPTER="${LIFEBOAT_WIN_ADAPTER:-$WIN_ADAPTER}"
  WIN_HOST="${LIFEBOAT_WIN_HOST_DIR:-$WIN_HOST}"
fi

ext_run() { # tasks file
  ( cd "$ROOT/extension" && LIFEBOAT_EXT_TASKS="$1" npx vitest run --config ../shared/integration/ext/vitest.config.mjs >"$WORK/ext-$(basename "$1").log" 2>&1 ) \
    || { echo "extension adapter failed, see $WORK/ext-$(basename "$1").log" >&2; return 1; }
}

parity() { # name script
  local name="$1" script="$2" in="$WORK/$1-in.json"
  node "$HERE/lib/$script" generate "$in" "$SEED" \
    && "$MAC_ADAPTER" "$name" "$in" "$WORK/$name-mac.json" \
    && "$DOTNET" "$WIN_ADAPTER" "$name" "$in" "$WORK/$name-win.json" \
    && printf '[{"cmd":"%s","in":"%s","out":"%s"}]' "$name" "$in" "$WORK/$name-ext.json" >"$WORK/$name-tasks.json" \
    && ext_run "$WORK/$name-tasks.json" || return 2
  node "$HERE/lib/$script" compare "$in" "$WORK/$name-mac.json" "$WORK/$name-ext.json" "$WORK/$name-win.json" "$OUT/$name.json" | tee "$WORK/$name.line"
}

if wants routing; then
  step "Routing parity: shared/fixtures/routing/routing-table.json and 200 generated cases (seed $SEED)"
  if parity route routing.mjs; then record routing PASS "$(cat "$WORK/route.line")"; else record routing FAIL "$(cat "$WORK/route.line" 2>/dev/null || echo 'did not run')"; fi
fi

if wants fuzzy; then
  step "Fuzzy-search parity: the README's required properties (seed $SEED)"
  if parity fuzzy fuzzy.mjs; then record fuzzy PASS "$(cat "$WORK/fuzzy.line")"; else record fuzzy FAIL "$(cat "$WORK/fuzzy.line" 2>/dev/null || echo 'did not run')"; fi
fi

if wants backups; then
  step "Backup round trip across the three products"
  if LIFEBOAT_MAC_ADAPTER="$MAC_ADAPTER" LIFEBOAT_WIN_ADAPTER="$WIN_ADAPTER" DOTNET="$DOTNET" node "$HERE/lib/backups.mjs" "$WORK/backups" "$OUT/backups.json" | tee "$WORK/backups.log"; then
    record backups PASS "$(tail -1 "$WORK/backups.log")"
  else
    record backups FAIL "$(tail -1 "$WORK/backups.log")"
  fi
fi

if wants pairing; then
  for product in mac windows; do
    step "Pairing, for real: Chrome for Testing + dist/chrome-e2e + lifeboat-host + the $product core"
    if LIFEBOAT_MAC_ADAPTER="$MAC_ADAPTER" LIFEBOAT_MAC_HOST="$MAC_HOST" LIFEBOAT_WIN_ADAPTER="$WIN_ADAPTER" LIFEBOAT_WIN_HOST_DIR="$WIN_HOST" DOTNET="$DOTNET" \
      node "$HERE/pairing/pairing.mjs" "$product" "$WORK/p-$product" "$OUT/pairing-$product.json" | tee "$WORK/pairing-$product.log"; then
      record pairing PASS "$product: $(grep -c '^PASS' "$WORK/pairing-$product.log") scenarios passed"
    else
      record pairing FAIL "$product: $(grep -c '^FAIL' "$WORK/pairing-$product.log") scenarios failed"
    fi
  done
fi

step "Summary (reports in $OUT)"
printf '%s\n' "${RESULTS[@]}" | tee "$OUT/summary.txt"
exit "$FAILED"
