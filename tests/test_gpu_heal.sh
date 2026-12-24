#!/usr/bin/env bash
# tools/gpu_heal.sh: what it may end (only on proof, on the second pass), what it removes, and what counts as a problem that
# stays. The box side runs here in a scratch HOME (a stub ssh); every process in it is started by this test.
set -u
here=$(cd "$(dirname "$0")/.." && pwd)
t=$(mktemp -d); mkdir -p "$t/gpu/.jobs" "$t/gpu/.running" "$t/gpu/.waiters" "$t/heavy" "$t/shot" "$t/logs"
fail=0 pids=()
trap '[ ${#pids[@]} = 0 ] || kill "${pids[@]}" 2>/dev/null; rm -rf "$t"' EXIT
has() { if grep -q -- "$2" <<< "$3"; then echo "ok   $1"; else echo "FAIL $1: no [$2] in: $3"; fail=$((fail + 1)); fi; }
hasnt() { if grep -q -- "$2" <<< "$3"; then echo "FAIL $1: [$2] in: $3"; fail=$((fail + 1)); else echo "ok   $1"; fi; }
lives() { if kill -0 "$2" 2>/dev/null; then echo "ok   $1"; else echo "FAIL $1: $2 is gone"; fail=$((fail + 1)); fi; }
dead() { wait "$2" 2>/dev/null & local i; for i in 1 2 3 4 5 6; do kill -0 "$2" 2>/dev/null || { echo "ok   $1"; return; }; read -rt 0.5 <> <(:); done; echo "FAIL $1: $2 is alive"; fail=$((fail + 1)); }
# The stub runs the last argument, as sshd would, with the scratch HOME. With client=1 the box side sees an sshd above every job.
cat > "$t/ssh" <<'STUB'
cmd=${!#}
[ "${STUB_DOWN:-0}" = 0 ] || exit 255
[ "${STUB_CLIENT:-1}" = 0 ] || cmd=${cmd/'client() {'/'client() { return 0;'}
[ "${STUB_CLIENT:-1}" = 0 ] || cmd=${cmd/'client()\ \{'/'client()\ \{\ return\ 0\;'}
cd "$HOME" && exec bash -c "$cmd"
STUB
export HOME=$t HEAL_SSH="bash $t/ssh" GPU_SUITE_BOXES=ph HEAVY_DIR=$t/heavy GPU_SHOT_WAIT_DIR=$t/shot HV_TMPDIR=$t/logs HEAL_TERM_S=1 GPU_QUEUE_USER=nobody
heal() { timeout 100 bash "$here/tools/gpu_heal.sh" "$@" 2>&1; }
now=$(date +%s)
start() { sleep 600 & pid=$!; pids+=("$pid"); }

start; over=$pid; echo "run $now 0 2 $((now - 400))" > "$t/gpu/.jobs/$over"
start; near=$pid; echo "run $now 0 2 $((now - 100))" > "$t/gpu/.jobs/$near"
start; free=$pid; echo "run $((now - 90000)) 0 2 0" > "$t/gpu/.jobs/$free"
echo "$now $((now - 9000))" > "$t/gpu/.running/$near"
out=$(heal -n); has "-n names the job past its limit" "watch $over over-limit" "$out"
out=$(heal); has "the first pass only watches" "watch $over over-limit" "$out"; lives "and ends nothing" "$over"
hasnt "a job within the grace time is left alone" "$near" "$out"; hasnt "a pid older than its record is not a reused one" "removed .running/$near" "$out"
has "a pid taken over by a younger process: only the record goes" "removed .jobs/$free " "$out"; lives "and the process stays" "$free"
out=$(heal); has "the second pass ends it, with the reason" "ended $over over-limit: 4[0-9]* s past its own time limit" "$out"; dead "it is gone" "$over"
lives "an estimate that ran out is no time limit" "$near"
has "the log keeps it" "ph ended $over over-limit" "$(cat "$t/heavy/heal.log")"

echo "wait $now 0 2 0" > "$t/gpu/.jobs/$free"
out=$(STUB_CLIENT=0 heal; STUB_CLIENT=0 heal)
if grep -q sshd <(ps -o comm= -p "$(ps -o sid= -p $$)" 2>/dev/null; p=$$; while [ "${p:-0}" -gt 1 ]; do cat "/proc/$p/comm"; p=$(ps -o ppid= -p "$p" | tr -d ' '); done); then
	hasnt "a job under an sshd is not an orphan" "no-client" "$out"
else
	has "a waiting job whose ssh is gone ends on the second pass" "ended $free no-client" "$out"; dead "it is gone" "$free"
fi

# A child that kept the slot of an ended job.
rm -f "$t/gpu/.jobs"/* "$t/gpu/.running"/*
( exec 8>>"$t/gpu/suite.3.lock"; flock 8; exec sleep 600 ) & leak=$!; pids+=($leak)
( exec 8>>"$t/gpu/suite.4.lock"; flock 8; exec sleep 600 ) & busy=$!; pids+=($busy)
( exec 8>>"$t/gpu/suite.3.lock"; exec sleep 600 ) & other=$!; pids+=($other)
until ! flock -n "$t/gpu/suite.3.lock" true && ! flock -n "$t/gpu/suite.4.lock" true; do :; done
: > "$t/gpu/suite.3.who"; echo "somebody" > "$t/gpu/suite.4.who"; touch -d '20 minutes ago' "$t/gpu/suite.3.who" "$t/gpu/suite.4.who"
out=$(heal); hasnt "a holder younger than the leak time is left alone" leaked-slot "$out"
export HEAL_LEAK_S=1; out=$(heal; heal)
has "a leaked seat is taken back" "ended $leak leaked-slot: holds suite.3.lock" "$out"; dead "its holder is gone" "$leak"
if flock -n "$t/gpu/suite.3.lock" true; then echo "ok   the seat is free"; else echo "FAIL the seat is still held"; fail=$((fail + 1)); fi
lives "a named holder stays" "$busy"; lives "a process that has the file open without the lock stays" "$other"

echo "$now 0" > "$t/gpu/.running/999999999"; : > "$t/gpu/.waiters/suite.old"; : > "$t/gpu/.waiters/suite.new"; : > "$t/gpu/adapt.1.closed"
touch -d '40 minutes ago' "$t/gpu/.waiters/suite.old" "$t/gpu/adapt.1.closed"; printf '%s\n' "$now" "$((now + 9000))" > "$t/gpu/adapt.starts"
: > "$t/shot/gpu-shot-wait.999999999"; : > "$t/shot/gpu-shot-wait.$$"
echo x > "$t/logs/hv-guard.old"; echo x > "$t/logs/hv-guard.open"; echo x > "$t/logs/hv-guard.new"; echo x > "$t/logs/keep.old"
touch -d '3 hours ago' "$t/logs"/hv-guard.o* "$t/logs/keep.old"; exec 6<"$t/logs/hv-guard.open"
heal -n > /dev/null; has "-n removes nothing" hv-guard.old "$(ls "$t/logs")"
out=$(heal)
has "stale files go, live ones stay" "^adapt.starts gpu-shot-wait.$$ hv-guard.new hv-guard.open keep.old suite.new \$" "$(cd "$t" && ls -d gpu/.running/9* gpu/.waiters/* gpu/adapt.* shot/* logs/* 2>/dev/null | sed 's/.*\///' | LC_ALL=C sort | tr '\n' ' ')"
has "starts in the future are dropped" "^$now\$" "$(cat "$t/gpu/adapt.starts")"; has "one start is left" '^1$' "$(wc -l < "$t/gpu/adapt.starts")"

echo "FLAG ph excl-wait: an exclusive job has waited 1300 s" > "$t/heavy/starve.state"
heal > /dev/null; heal > /dev/null; out=$(heal --problems); has "two passes are not yet a problem" '^0 $' "$? $out"
heal > /dev/null; out=$(heal --problems); has "the third is" '^1 FLAG ph excl-wait.*(3 passes)' "$? $out"
: > "$t/heavy/starve.state"; heal > /dev/null; out=$(heal --problems); has "a flag that clears is forgotten" '^0 $' "$? $out"
touch -d '1 hour ago' "$t/heavy/heal.count"; has "a healer that stopped is a problem" 'FLAG healer' "$(heal --problems)"
out=$(STUB_DOWN=1 heal); has "a box that is off does not fail the pass" '^0$' "$?"
# -n reaches gpu_queue.sh too: on 2026-12-24 a dry run ended two orphaned duplicates, because `echo -n` prints nothing.
mkdir "$t/tools"; cp "$here/tools/gpu_heal.sh" "$t/tools/"; printf '#!/bin/bash\necho "called 1 [$*]"\n' | install -m 755 /dev/stdin "$t/tools/gpu_queue.sh"
has "-n is a dry run for the reap" 'called 1 \[reap -n\]' "$(timeout 100 bash "$t/tools/gpu_heal.sh" -n 2>&1)"
has "a real pass reaps" 'called 1 \[reap\]' "$(timeout 100 bash "$t/tools/gpu_heal.sh" 2>&1)"
[ "$fail" = 0 ] && echo "all passed" || echo "$fail failed"
exit "$fail"
