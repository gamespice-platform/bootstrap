#!/usr/bin/env bash
# Fair queue on the GPU boxes (gpu.sh fair_excl / fair_mark / fair_pos): fake jobs against a fake HOME, no boxes needed.
# Simulates a stream of exclusive jobs with a suite offer waiting behind them, FIFO order, stale and dead waiters.
set -u
here=$(cd "$(dirname "$0")/.." && pwd)
src=$here/tools/gpu.sh
H=$(mktemp -d); trap 'rm -rf "$H"; kill $(jobs -p) 2>/dev/null' EXIT
sed -n '/^fair_dir() {/,/^# fair_pos/p;/^fair_pos() {/,/^}/p' "$src" | grep -v '^# fair_pos' > "$H/fair.sh"
export HOME=$H GPU_FAIR_POLL_S=0.2 GPU_WAITER_FRESH_S=3
mkdir -p "$H/gpu"
fail=0
check() { if [[ $2 == "$3" ]]; then echo "ok   $1"; else echo "FAIL $1: want '$3' got '$2'"; fail=$((fail+1)); fi; }
# an exclusive job: queue, then hold the "gate" for $2 s; logs start/end order
excl_job() { # name hold t0
	( source "$H/fair.sh"; GPU_FAIR_T0=$3 fair_excl 2>/dev/null; echo "start $1 $(date +%s.%N)" >> "$H/log"; flock "$H/gate" sleep "$2"; echo "end $1" >> "$H/log" ) &
}
order() { awk '{print $1" "$2}' "$H/log" | tr '\n' ',' ; }

# 1. FIFO: x holds the line; b (requested at now-1) arrives before a (requested at now-5, a requeued job): a goes first.
: > "$H/log"; now=$(date +%s)
excl_job x 2 "$now"; sleep 0.5; excl_job b 0.3 $((now-1)); sleep 0.3; excl_job a 0.3 $((now-5)); wait
check "exclusive jobs run in request order, a requeued one keeps its place" "$(order)" "start x,end x,start a,end a,start b,end b,"

# 2. A suite offer waiting holds the next exclusive job back; clearing the marker lets it in.
rm -rf "$H/gpu/.waiters"; : > "$H/log"
( source "$H/fair.sh"; while :; do fair_mark suite jobX; sleep 0.5; done ) & mk=$!
excl_job d 0 "$(date +%s)"; sleep 2
check "exclusive job waits while a suite offer is waiting" "$(order)" ""
kill $mk; ( source "$H/fair.sh"; fair_clear suite jobX ); wait
check "exclusive job starts once the suite offer left" "$(order)" "start d,end d,"

# 3. A suite offer that stopped asking (dead agent) expires after GPU_WAITER_FRESH_S.
rm -rf "$H/gpu/.waiters"; : > "$H/log"
( source "$H/fair.sh"; fair_mark suite ghost )
excl_job e 0 "$(date +%s)"; wait
check "stale suite offer does not hold the line" "$(order)" "start e,end e,"

# 4. Max wait cap: a suite offer that never goes away only defers the job GPU_EXCL_DEFER_MAX_S.
rm -rf "$H/gpu/.waiters"; : > "$H/log"
( source "$H/fair.sh"; while :; do fair_mark suite pest; sleep 0.5; done ) & mk=$!
t=$(date +%s); GPU_EXCL_DEFER_MAX_S=2 excl_job f 0 "$t"; wait %2 2>/dev/null; sleep 4; kill $mk 2>/dev/null
check "cap lets the exclusive job in over a permanent suite waiter" "$(order)" "start f,end f,"

# 5. A dead job's ticket expires: a ticket file older than 2 min is not in line.
rm -rf "$H/gpu/.waiters"; mkdir -p "$H/gpu/.waiters"; : > "$H/log"
touch -d '10 minutes ago' "$H/gpu/.waiters/excl.1.999"
excl_job g 0 "$(date +%s)"; wait
check "dead ticket does not block the line" "$(order)" "start g,end g,"

# 6. Position report.
rm -rf "$H/gpu/.waiters"; mkdir -p "$H/gpu/.waiters"; touch "$H/gpu/.waiters/excl.$(( $(date +%s) - 30 )).5" "$H/gpu/.waiters/suite.x"
out=$( source "$H/fair.sh"; fair_pos )
check "fair_pos counts the line" "$(grep -c '^exclusive #1 ' <<<"$out")$(grep -o 'suite offers waiting: 1; exclusive jobs in line: 1' <<<"$out")" "1suite offers waiting: 1; exclusive jobs in line: 1"
[[ $fail == 0 ]] && echo "all ok" || { echo "$fail FAILED"; exit 1; }
