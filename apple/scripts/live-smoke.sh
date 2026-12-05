#!/bin/bash
# The live smoke run: the real Lifeboat.app against the real Google Chrome and Safari, driven only
# through lifeboat:// links, with someone at the Mac. It is never part of test.sh.
#
#   LIFEBOAT_LIVE=1 apple/scripts/live-smoke.sh [--app <path to Lifeboat.app>] [--keep]
#
# What it does, and what it never does:
# - Lifeboat runs with a data folder of its own (--data-directory, a new temporary folder), so the
#   user's own Lifeboat data is never read or changed, and nothing is written outside that folder.
# - The first start shows setup. The person at the Mac ticks Chrome and Safari and allows access
#   when macOS asks; the script waits for that, up to 5 minutes.
# - Every page it opens is at example.com, example.org or example.net, carries this run's marker in
#   its address, and opens in a NEW mini window (lifeboat://open?…&mini=1). No existing window is
#   closed, moved, resized or navigated, and no Space is switched (switching brings a window forward).
# - It reads from the browsers only how many windows show this run's marker, and closes exactly
#   those windows at the end, whatever happened. It never reads or prints a title or an address of
#   any other tab. Every Apple Event has a 5-second limit inside a 10-second process limit; a
#   timeout or error -1743/-1712 counts as "no consent", not as a failure of Lifeboat.
# - What it saw is printed, and written to a report file (counts and Lifeboat's own diagnostics
#   log, which holds no addresses or titles).
set -uo pipefail

apple="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
app="$apple/build/Build/Products/Debug/Lifeboat.app"
keep=0
while [ $# -gt 0 ]; do
  case "$1" in
    --app) app="$2"; shift 2 ;;
    --keep) keep=1; shift ;;
    *) echo "usage: LIFEBOAT_LIVE=1 $0 [--app <Lifeboat.app>] [--keep]" >&2; exit 64 ;;
  esac
done

if [ "${LIFEBOAT_LIVE:-}" != "1" ]; then
  echo "The live smoke run drives the real Chrome and Safari and needs someone at the Mac to allow access."
  echo "Run it with LIFEBOAT_LIVE=1."
  exit 64
fi
[ -x "$app/Contents/MacOS/Lifeboat" ] || { echo "error: no Lifeboat.app at $app (run apple/scripts/build.sh)" >&2; exit 1; }

marker="lifeboat-smoke-$(date +%s)-$$"
work="$(mktemp -d "${TMPDIR:-/tmp}/lifeboat-smoke.XXXXXX")"
data="$work/data"
report="$work/report.txt"
log="$data/Logs/lifeboat.log"
pid=""
results=()
failures=0

say() { echo "$*" | tee -a "$report"; }
check() { # check <name> <ok:0/1> <what was seen>
  if [ "$2" = 1 ]; then results+=("PASS  $1: $3"); else results+=("FAIL  $1: $3"); failures=$((failures + 1)); fi
  say "  $([ "$2" = 1 ] && echo PASS || echo FAIL)  $1: $3"
}

# One AppleScript, at most 5 s inside, at most 10 s in all. Prints the result, or "no-consent" or "timeout".
ask() {
  local script="with timeout of 5 seconds
$1
end timeout"
  local out
  out="$(perl -e 'alarm 10; exec @ARGV' osascript -e "$script" 2>&1)"
  local status=$?
  if [ $status -eq 142 ] || [ $status -eq 14 ]; then echo "timeout"; return; fi
  case "$out" in
    *-1743*|*-1712*|*"Not authorized"*) echo "no-consent" ;;
    *) echo "$out" ;;
  esac
}

# How many windows of a browser show this run's marker. Reads nothing else.
marked_windows() {
  case "$1" in
    chrome) ask "if application \"Google Chrome\" is running then
  tell application \"Google Chrome\" to count (every window whose URL of active tab contains \"$marker\")
else
  0
end if" ;;
    safari) ask "if application \"Safari\" is running then
  tell application \"Safari\" to count (every window whose URL of current tab contains \"$marker\")
else
  0
end if" ;;
  esac
}

close_marked() {
  ask "if application \"Google Chrome\" is running then
  tell application \"Google Chrome\" to close (every window whose URL of active tab contains \"$marker\")
end if" >/dev/null
  ask "if application \"Safari\" is running then
  tell application \"Safari\" to close (every window whose URL of current tab contains \"$marker\")
end if" >/dev/null
}

cleanup() {
  say ""
  say "Cleaning up: closing this run's windows and quitting this copy of Lifeboat."
  close_marked
  if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; then
    kill -TERM "$pid" 2>/dev/null
    for _ in $(seq 1 50); do kill -0 "$pid" 2>/dev/null || break; sleep 0.2; done
    kill -0 "$pid" 2>/dev/null && kill -KILL "$pid" 2>/dev/null
  fi
  if [ "$keep" = 0 ]; then
    cp "$report" "${TMPDIR:-/tmp}/lifeboat-smoke-report.txt" 2>/dev/null
    rm -rf "$data"
    echo "Report: ${TMPDIR:-/tmp}/lifeboat-smoke-report.txt"
  else
    echo "Kept: $work (report.txt, data/)"
  fi
}
trap cleanup EXIT

# Sends a lifeboat:// link to this copy of Lifeboat, in the background (-g: nothing comes forward).
send() { open -g -a "$app" "$1"; }

# How many lines of Lifeboat's diagnostics log contain a text.
count_lines() { if [ -f "$log" ]; then grep -c -- "$1" "$log" || true; else echo 0; fi; }
count_log() { count_lines " $1"; }

say "Lifeboat live smoke run $marker"
say "App: $app"
say "Data folder (temporary, the user's own Lifeboat data is not touched): $data"
say ""

mkdir -p "$data"
"$app/Contents/MacOS/Lifeboat" --data-directory "$data" >"$work/app-output.txt" 2>&1 &
pid=$!
sleep 2
kill -0 "$pid" 2>/dev/null || { check "start" 0 "Lifeboat did not start: $(tail -3 "$work/app-output.txt")"; exit 1; }
check "start" 1 "Lifeboat is running with its own data folder (process $pid)"

say ""
say "Setup is on the screen. Please tick Google Chrome and Safari, choose Continue, allow access"
say "when macOS asks, and finish setup. The run continues by itself once both are connected."
for _ in $(seq 1 150); do
  [ -f "$log" ] && grep -q "browserConnected browser=chrome" "$log" && grep -q "browserConnected browser=safari" "$log" && break
  sleep 2
done
connected_chrome=$(count_lines "browserConnected browser=chrome")
connected_safari=$(count_lines "browserConnected browser=safari")
check "connect Chrome" "$([ "$connected_chrome" -gt 0 ] && echo 1 || echo 0)" "log lines browserConnected chrome: $connected_chrome"
check "connect Safari" "$([ "$connected_safari" -gt 0 ] && echo 1 || echo 0)" "log lines browserConnected safari: $connected_safari"
sleep 3

say ""
say "Links that must be refused, with nothing changed:"
before_chrome=$(marked_windows chrome); before_safari=$(marked_windows safari)
refused_before=$(count_log appLinkRefused)
send "lifeboat://command/space.delete"
send "lifeboat://command/sidebar.clear"
send "lifeboat://open?url=javascript%3Aalert(1)"
send "lifeboat://space/No%20Such%20Space%20$marker"
sleep 4
refused_after=$(count_log appLinkRefused)
check "refusals" "$([ $((refused_after - refused_before)) -ge 4 ] && echo 1 || echo 0)" \
  "$((refused_after - refused_before)) of 4 refused (appLinkRefused in the log may appear only once Lifeboat writes it; checked again at the end)"
check "refusals open nothing" "$([ "$(marked_windows chrome)" = "$before_chrome" ] && [ "$(marked_windows safari)" = "$before_safari" ] && echo 1 || echo 0)" \
  "marked windows Chrome $before_chrome -> $(marked_windows chrome), Safari $before_safari -> $(marked_windows safari)"

say ""
say "Commands that destroy nothing and bring no browser window forward:"
send "lifeboat://command/sidebar.toggle"; sleep 1
send "lifeboat://command/sidebar.toggle"; sleep 1
send "lifeboat://command/help.guide"; sleep 2
accepted_commands=$(count_lines "appLinkAccepted kind=command")
check "allowed commands" "$([ "$accepted_commands" -ge 3 ] && echo 1 || echo 0)" "appLinkAccepted kind=command lines: $accepted_commands of 3"

say ""
say "A page in a new mini window, in the browser chosen for mini windows (Chrome unless changed):"
send "lifeboat://open?url=$(printf 'https%%3A%%2F%%2Fexample.com%%2F%%3F%s%%3D1' "$marker")&mini=1"
seen=0
for _ in $(seq 1 10); do
  c=$(marked_windows chrome); s=$(marked_windows safari)
  if [ "$c" != "0" ] || [ "$s" != "0" ]; then seen=1; break; fi
  sleep 1
done
check "mini window" "$seen" "windows with this run's marker: Chrome $(marked_windows chrome), Safari $(marked_windows safari)"

say ""
say "The same in Safari: in Lifeboat's Settings, Mini Window, choose Safari, then press Return here."
say "(Press Return without changing it to skip this step.)"
read -r -t 120 _ || true
send "lifeboat://open?url=$(printf 'https%%3A%%2F%%2Fexample.org%%2F%%3F%s%%3D2' "$marker")&mini=1"
sleep 5
check "second mini window" "$([ "$(marked_windows safari)" != "0" ] || [ "$(marked_windows chrome)" != "0" ] && echo 1 || echo 0)" \
  "windows with this run's marker: Chrome $(marked_windows chrome), Safari $(marked_windows safari)"

say ""
say "Quitting Lifeboat so that it writes its log, then reading what it recorded:"
close_marked
sleep 2
kill -TERM "$pid" 2>/dev/null
for _ in $(seq 1 50); do kill -0 "$pid" 2>/dev/null || break; sleep 0.2; done
pid=""
check "quit" "$(grep -q appStopped "$log" 2>/dev/null && echo 1 || echo 0)" "appStopped in the log"
refused_total=$(count_log appLinkRefused)
check "refusals recorded" "$([ "$refused_total" -ge 4 ] && echo 1 || echo 0)" "appLinkRefused lines: $refused_total (4 sent)"
opened=$(count_lines "appLinkAccepted kind=open place=miniWindow")
check "opens recorded" "$([ "$opened" -ge 1 ] && echo 1 || echo 0)" "appLinkAccepted kind=open place=miniWindow lines: $opened"
if grep -Eq "https?:|example\.|$marker" "$log" 2>/dev/null; then
  check "log holds no addresses" 0 "an address or the marker was found in the diagnostics log"
else
  check "log holds no addresses" 1 "no address, no example domain and no marker in the diagnostics log"
fi

say ""
say "Lifeboat's diagnostics log (no addresses or titles in it):"
sed 's/^/  /' "$log" 2>/dev/null | tee -a "$report" >/dev/null
say ""
say "Summary:"
for line in "${results[@]}"; do say "  $line"; done
say ""
if [ "$failures" -gt 0 ]; then
  say "$failures check(s) failed."
  exit 1
fi
say "Every check passed."
