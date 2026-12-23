#!/usr/bin/env bash
# gpu.sh box reservation (2026-12-22, nightly gpu-adaptive-admission-1): reserve_state's cycle, REMOTE_SUITE and fair_excl
# on a reserved box, and the local side (reserve_start / reserve_stop) through a stub ssh. Scratch $HOME, no boxes needed.
set -u
here=$(cd "$(dirname "$0")/.." && pwd)
home=$(mktemp -d); mkdir -p "$home/gpu"
trap 'kill $(jobs -p) 2>/dev/null; rm -rf "$home"' EXIT
fail=0
expect() { # <name> <want prefix> <got>
	if [[ $3 == "$2"* ]]; then echo "ok   $1 [$3]"; else echo "FAIL $1: want [$2...] got [$3]"; fail=$((fail + 1)); fi; }
guard=$home/guard.sh suite=$home/suite.sh fns=$home/fns.sh
body() { sed -n "/^read -r -d '' $1 <<'EOF'/,/^EOF\$/p" "$here/tools/gpu.sh" | sed '1d;$d'; }
body GUARD_FN > "$guard"
{ cat "$guard"; body REMOTE_SUITE | sed '/^wsid=$/,$d'; echo 'echo "ADMITTED slot $slot"'; } > "$suite"
export GPU_FAKE_THREADS=12 GPU_FAKE_CPU=- GPU_FAKE_GPU=- GPU_FAKE_LOAD=1 GPU_MIN_DISK_GB=0 GPU_FAIR_POLL_S=0.2
g() { HOME=$home bash -c ". '$guard'; $1"; }
offer() { HOME=$home GPU_ADAPT_MODE=${1:-1} GPU_ADAPT_CEIL=4 timeout 20 bash "$suite" proj 2 0 6 "offer" 0 60 suite 0 1 0 1 1 2>/dev/null | tail -1; }
reset() { rm -rf "$home/gpu"; mkdir -p "$home/gpu"; }
ago() { echo $(($(date +%s) - $1)) > "$home/gpu/$2"; }

expect "no reservation" none "$(g reserve_state)"
expect "suite starts on a free box" ADMITTED "$(offer)"
g 'reserve_put a'
expect "reserved" hold "$(g reserve_state)"
expect "suite refused on a reserved box" "BUSY a GPU job has reserved" "$(offer)"
expect "mode 0 ignores it" ADMITTED "$(offer 0)"
expect "mode log ignores it" ADMITTED "$(offer log)"
expect "GPU_RESERVE=0 ignores it" ADMITTED "$(GPU_RESERVE=0 offer)"
expect "fair_pos shows it" "reserved by 1 exclusive job(s)" "$(g fair_pos | grep ^reserved)"

# The suites' turn: past the limit the first suite opens a window, after it the box is held again.
ago 7000 reserve.start
expect "past the limit: open" open "$(g reserve_state)"
expect "asking without a suite starts no window" 0 "$(g 'reserve_get reserve.open')"
expect "suite starts in its turn" ADMITTED "$(offer)"
g 'reserve_put b'
expect "a refresh does not restart the clock" open "$(g reserve_state)"
ago 1300 reserve.open
expect "window over: held again" "BUSY a GPU job has reserved" "$(offer)"
expect "new cycle" hold "$(g reserve_state)"

# Jobs in quick succession share one clock; a gap starts a new one; a dead owner's reservation expires.
ago 7000 reserve.start; g 'reserve_drop a; reserve_drop b'
expect "dropped" none "$(g reserve_state)"
g 'reserve_put c'; expect "next job straight after keeps the clock" open "$(g reserve_state)"
g 'reserve_drop c'; touch -d '10 minutes ago' "$home/gpu/reserve.seen"; g 'reserve_put d'
expect "after a gap the clock is new" hold "$(g reserve_state)"
touch -d '10 minutes ago' "$home/gpu/.waiters/want.d"
expect "dead reservation expires" none "$(g reserve_state)"
expect "suite starts again" ADMITTED "$(offer)"

# fair_excl with a suite offer waiting the whole time.
excl() { HOME=$home timeout "$1" bash -c ". '$guard'; fair_excl" 2>/dev/null && echo ran || echo deferred; }
reset; g 'fair_mark suite s'
expect "unreserved: deferred to the suite offer" deferred "$(excl 2)"
rm -rf "$home"/gpu/.waiters/excl.*; g 'reserve_put a'; expect "reserved: not deferred" ran "$(excl 5)"
ago 7000 reserve.start; rm -rf "$home"/gpu/.waiters/excl.*
expect "suites' turn: deferred, past the cap too" deferred "$(GPU_FAIR_T0=1 excl 2)"
rm -rf "$home"/gpu/.waiters/excl.* "$home"/gpu/.waiters/suite.*
expect "suites' turn, no suite waiting: runs" ran "$(excl 5)"

# Local side: a stub ssh runs the remote command in the scratch home.
reset
{ sed -n '/^adapt_mode() {/,/^}/p;/^RESERVE_PID=/p;/^reserve_start() {/,/^}/p;/^reserve_stop() {/,/^}/p' "$here/tools/gpu.sh"
  echo "GUARD_FN=\$(cat '$guard'); SSHQ=(env HOME=$home bash -c); BOX=x"; } > "$fns"
wants() { ls "$home/gpu/.waiters" 2>/dev/null | grep -c '^want\.'; }
expect "log mode (default) reserves nothing" 0 "$(HEAVY_DIR=$home/none bash -c ". '$fns'; reserve_start; sleep 1"; wants)"
export GPU_ADAPTIVE=1
bash -c ". '$fns'; exec 8>'$home/slot'; flock 8; reserve_start; sleep 1.5; ls '$home/gpu/.waiters' | grep -c want > '$home/during'; reserve_stop"
expect "reserved while the job runs" 1 "$(cat "$home/during")"
expect "the loop holds no inherited lock" free "$(flock -n "$home/slot" echo free)"
sleep 3.5; expect "dropped when it ends" 0 "$(wants)"
bash -c ". '$fns'; reserve_start; sleep 1.5; kill -9 \$\$" 2>/dev/null
expect "still there right after a kill -9" 1 "$(wants)"
sleep 4; expect "dropped after a kill -9" 0 "$(wants)"
expect "GPU_RESERVE=0 reserves nothing" 0 "$(GPU_RESERVE=0 bash -c ". '$fns'; reserve_start; sleep 1"; wants)"
expect "GPU_ADAPTIVE=0 reserves nothing" 0 "$(GPU_ADAPTIVE=0 bash -c ". '$fns'; reserve_start; sleep 1"; wants)"
[[ $fail == 0 ]] && echo "all ok" || { echo "$fail FAILED"; exit 1; }
