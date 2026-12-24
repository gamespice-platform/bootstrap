#!/usr/bin/env bash
# gpu.sh, one rule each (2026-12-24, gpu-adaptive-admission-1): in adaptive mode a staged job starts its import and its run
# when CPU and memory are measured free (gate_take), not when a counted slot is; seats have no limit at ceiling 0; a box
# with staged jobs short of room takes no more offers; adapt_cpu, the pressure floor, the learned time limit, the log cap.
set -u
here=$(cd "$(dirname "$0")/.." && pwd); src=$here/tools/gpu.sh
h=$(mktemp -d); mkdir -p "$h/gpu/.jobs" "$h/gpu/.running" "$h/gpu/suite" "$h/.fleet"
fail=0 pids=()
release() { [ ${#pids[@]} = 0 ] || { kill "${pids[@]}"; wait "${pids[@]}"; } 2>/dev/null; pids=(); rm -rf "$h/gpu/.jobs" "$h/gpu/.running"; mkdir -p "$h/gpu/.jobs" "$h/gpu/.running"; rm -f "$h"/gpu/adapt.*; }
trap 'release; rm -rf "$h"' EXIT
ok() { echo "ok   $1"; }
bad() { echo "FAIL $1"; fail=$((fail + 1)); }
expect() { if [[ $3 == *"$2"* ]]; then ok "$1 [${3:0:150}]"; else bad "$1: want [$2] got [$3]"; fi; }
sed -n "/^read -r -d '' GUARD_FN <<'EOF'/,/^EOF\$/p" "$src" | sed '1d;$d' > "$h/guard.sh"
cut_fn() { awk -v f="$1() {" 'index($0, f) == 1 { on = 1 } on { print } on && /^}$/ { exit }' "$src"; }
# job <state> <age s> <rt> <need GB>: a live job with that record.
job() { sleep 300 & pids+=($!); echo "$1 $(($(date +%s) - $2)) $3 $4 0" > "$h/gpu/.jobs/$!"; }
export GPU_FAKE_THREADS=40 GPU_FAKE_LOAD=10 GPU_FAKE_CPU=25 GPU_FAKE_GPU=- GPU_FAKE_AVAIL_GB=70
# gate <rt> <kind> <need> [env...]: "START" or the reason, "(room)" when it is CPU or memory.
gate() { local rt=$1 k=$2 n=$3; shift 3
	env HOME="$h" "$@" bash -c '. "$HOME/guard.sh"; rt=$1 rt_busy=3 reserve=4 slots=8 cost=1 project=p
	if gate_take "$2" "$3" 0; then echo START; else echo "$gate_why${gate_room:+ (room)}"; fi' _ "$rt" "$k" "$n" 2>&1; }

for i in {1..20}; do job run 500 0 2; done
expect "20 jobs run, CPU 25%, 70 GB free: an import starts (no count)" START "$(gate 0 import 2)"
expect "and a run" START "$(gate 0 run 2)"
expect "CPU at 90%: waits for room" "CPU room" "$(gate 0 run 2 GPU_FAKE_CPU=90)"
expect "a refusal for CPU is marked room" "(room)" "$(gate 0 run 2 GPU_FAKE_CPU=90)"
rm -f "$h"/gpu/adapt.*
expect "GPU memory at 95%: waits" "vram=95%" "$(gate 0 run 2 GPU_FAKE_GPU=20 GPU_FAKE_VRAM=95)"
expect "disk pressure: waits" "psi-io=60%" "$(gate 0 run 2 GPU_FAKE_PSI='0 60 0')"
rm -f "$h"/gpu/adapt.*
expect "memory: need + reserve is kept free" "memory (5 GB free" "$(gate 0 run 2 GPU_FAKE_AVAIL_GB=5)"
expect "the same memory is enough for a smaller job" START "$(gate 0 run 1 GPU_FAKE_AVAIL_GB=5)"
release; job run 0 0 10
expect "memory a job started just now has yet to take is counted" "memory (15 GB free" "$(gate 0 run 2 GPU_FAKE_AVAIL_GB=15)"
release; job run 600 0 10
expect "ten minutes later it is in the measurement already" START "$(gate 0 run 2 GPU_FAKE_AVAIL_GB=15)"
release; for i in 1 2 3; do job run 500 0 1; done
nosample() { gate 0 run 1 GPU_FAKE_LOAD=bad GPU_FAKE_CPU=-; }
expect "no load sample: below the static count it starts" START "$(nosample)"
for i in 1 2 3 4 5; do job run 500 0 1; done
expect "at the static count (8) it waits" "8 jobs to end (no load sample)" "$(nosample)"
release; for i in 1 2 3; do job run 500 0 1; done
expect "a real-time suite waits for fewer than 3 jobs" "beside a real-time suite" "$(gate 1 run 1)"
release; job run 500 0 1; job run 500 0 1
expect "and starts beside 2" START "$(gate 1 run 1)"
job wait 5 1 1
expect "while it waits, others stop one below" "a real-time suite" "$(gate 0 run 1)"
release; job room 40 0 2; job wait 40 0 2
expect "waiting jobs do not count as running" 0 "$(HOME=$h bash -c '. "$HOME/guard.sh"; jobs_active')"
sh_() { HOME=$h GPU_FAKE_CPU=${2:-90} bash -c '. "$HOME/guard.sh"; jobs_short "$1" && echo short || echo fine' _ "$1"; }
expect "a job 40 s short of room, CPU full: no more offers" short "$(sh_ 25)"
expect "not yet at 60 s" fine "$(sh_ 60)"
# 2026-12-24: a CPU-bound waiter holds the offers only while the measured CPU has no room (ph sawtoothed at 61%).
expect "CPU has room again: the waiter does not hold offers" fine "$(sh_ 25 40)"
# 2026-12-24: a job that waits for memory (needs 5 + reserve 4, 6 GB available) does not hold small offers for long; past 600 s it does.
release; job room 40 0 5
shm() { HOME=$h GPU_FAKE_AVAIL_GB=$1 bash -c '. "$HOME/guard.sh"; reserve=4; jobs_short 25 && echo short || echo fine'; }
expect "a memory waiter lets offers pass while RAM is short" fine "$(shm 6)"
expect "RAM enough for it: it is no memory waiter, offers hold while CPU is full" short "$(GPU_FAKE_CPU=90 shm 9)"
release; job room 700 0 5
expect "a memory waiter past 600 s holds the offers again" short "$(shm 6)"
release; job room 700 0 2
expect "a CPU waiter past 600 s holds offers even with CPU room" short "$(sh_ 25 40)"
release; echo "run 1 0 2 0" > "$h/gpu/.jobs/999999999"
expect "a dead job's record does not count" 0 "$(HOME=$h bash -c '. "$HOME/guard.sh"; jobs_active')"
[ -e "$h/gpu/.jobs/999999999" ] && bad "the dead record stayed" || ok "and is removed"

# Two at once: the second sees the first one's start (check and start are one step).
release; for i in 1 2 3 4 5 6; do ( gate 0 run 2 GPU_FAKE_CPU=81 GPU_ADAPT_START_MIN=1 >> "$h/six" ) & pids+=($!); done; wait "${pids[@]}"; pids=()
n=$(grep -c START "$h/six"); [ "$n" = 1 ] && ok "six at once with room for one: one starts" || bad "six at once: $n started"

# A staged job that never gets room goes back after GPU_RUN_WAIT_S.
release
out=$(HOME=$h GPU_ADAPT_MODE=1 GPU_FAKE_CPU=95 GPU_FAIR_POLL_S=1 GPU_RUN_WAIT_S=2 timeout 20 bash -c '. "$HOME/guard.sh"; rt=0 slots=8 cost=1; share_take 60 me run 2 100' 2>&1; echo "rc=$?")
expect "given back after its wait" "job given back" "$out"; expect "with 75" "rc=75" "$out"

# The offer: ceiling 0 is no limit, and staged jobs short of room refuse it.
{ cat "$h/guard.sh"; echo 'person_here() { return 1; }; fair_mark() { :; }; fair_clear() { :; }'
  sed -n "/^read -r -d '' REMOTE_SUITE <<'EOF'/,/^EOF\$/p" "$src" | sed '1d;$d' | sed '/> "suite.$slot.who"$/,$d'; echo 'echo "START slot=$slot"'; } > "$h/offer.sh"
offer() { env HOME="$h" GPU_MIN_DISK_GB=0 GPU_ADAPT_MODE=1 GPU_ADAPT_CEIL="$1" bash "$h/offer.sh" proj 2 1 6 me 0 600 game 0 4 0 2 30 true 2>&1; }
for i in {1..70}; do ( exec 3>>"$h/gpu/suite.$i.lock"; flock 3; exec sleep 300 ) & pids+=($!); done; sleep 1
expect "ceiling 70: a safety limit" "BUSY all 70 suite slots" "$(offer 70)"
expect "ceiling 0: seat 71" "START slot=71" "$(offer 0)"
job room 60 0 2
expect "staged jobs wait for room, CPU full: no more offers" "BUSY adaptive: staged jobs already wait" "$(GPU_FAKE_CPU=90 offer 0)"
release

# adapt_cpu: CPU % between two readings of /proc/stat.
cpu() { HOME=$h GPU_FAKE_NOW=$1 GPU_PROC_STAT=$h/stat bash -c '. "$HOME/guard.sh"; adapt_cpu || echo none'; }
echo "cpu 100 0 0 900 0 0 0 0" > "$h/stat"; expect "one reading is no measurement" none "$(cpu 1000)"
echo "cpu 200 0 0 1200 0 0 0 0" > "$h/stat"; expect "100 busy of 400 is 25%" 25 "$(cpu 1015)"
# 2026-12-24: with a live CPU reading a start is charged only for the part of its window it missed. Window 1000-1020,
# 50% of 40 threads = 20 used; hi 75% = 30; cost 1.5.
live() { echo "cpu 200 0 0 1200 0 0 0 0" > "$h/stat"; printf '0 0 0\n1000 100 1000\n' > "$h/gpu/adapt.cpu"; printf '%s\n' "$@" > "$h/gpu/adapt.${kind:-starts}"
	echo "cpu 300 0 0 1100 0 0 0 0" > "$h/stat"; rm -f "$h/gpu/adapt.1.closed"
	unset GPU_FAKE_CPU; HOME=$h GPU_FAKE_NOW=1020 GPU_FAKE_THREADS=40 GPU_FAKE_LOAD=1 GPU_PROC_STAT=$h/stat GPU_ADAPT_HI=75 GPU_ADAPT_RAMP_S=45 bash -c '. "$HOME/guard.sh"; adapt_check 1.5 1 "$1"' _ "${kind:-starts}"; }
expect "starts before the CPU window are in the reading" "admit 20.0 30.0 40" "$(live 980 985 990 995 995 995)"
expect "a start inside the window is charged the part it missed" "admit 20.8 30.0 40" "$(live 1005)"
expect "a burst just now is charged in full" "refuse 29.0 30.0 40 starts" "$(live 1018 1018 1018 1018 1018 1018)"
expect "seats keep the flat charge" "refuse 29.0 30.0 40 starts" "$(kind=seats live 990 990 990 990 990 990)"
rm -f "$h/gpu/adapt.starts" "$h/gpu/adapt.seats" "$h/gpu/adapt.cpu" "$h/gpu/adapt.1.closed"

psi() { HOME=$h GPU_FAKE_PSI="$2" bash -c '. "$HOME/guard.sh"; adapt_psi "$1"; echo .' _ "$1"; }
expect "CPU pressure at 20% CPU is a burst, not a full box" . "$(psi 20 '40 0 0')"
expect "at 70% it counts" "psi-cpu=40%" "$(psi 70 '40 0 0')"
expect "memory pressure counts at any CPU" "psi-mem=12%" "$(psi 5 '0 0 12')"

# learned_limit_s
cut_fn learned_limit_s > "$h/lim.sh"
row() { printf 'T\tph\tw\tpeak_mb=1 cpu_s=1 oom_kill=0 wall_s=%s\t%s\n' "$1" "$2" >> "$h/stats"; }
lim() { GPU_STATS_FILE=$h/stats bash -c '. "$1"; learned_limit_s "$2"' _ "$h/lim.sh" "$1"; }
for w in 400 500 600; do row $w a; row $((w / 20)) b; row $((w * 10)) c; done; row 9 d
expect "5 times the longest run" 3000 "$(lim a)"; expect "at least 1800" 1800 "$(lim b)"
expect "at most 5400" 5400 "$(lim c)"; expect "fewer than 3 runs: 5400" 5400 "$(lim d)"

# The log cap.
cut_fn cap_dir > "$h/cap.sh"; mkdir "$h/logs"; head -c 3M /dev/zero > "$h/logs/big"
cap() { GPU_LOG_POLL_S=0.2 timeout 2 bash -c '. "$1"; cap_dir "$2" "$3" echo ENDED' _ "$h/cap.sh" "$1" "$h/logs" 2>&1; echo "rc=$?"; }
expect "3 MB under a 5 MB cap: left alone" "rc=124" "$(cap 5)"
expect "0 = no cap" "rc=0" "$(cap 0)"; [ "$(stat -c %s "$h/logs/big")" = 3145728 ] && ok "and nothing cut" || bad "cap 0 cut the file"
expect "over 1 MB: ended with the reason" "ENDED this job wrote more than 1 MB to big (GPU_LOG_MAX_MB" "$(cap 1)"
[ "$(stat -c %s "$h/logs/big")" = 1048576 ] && ok "and the file cut to the cap" || bad "file is $(stat -c %s "$h/logs/big")"
eval "$(sed -n "/^IMPORT_ERR_RE=/,/^exit \"\$rc\"'\$/p" "$src")"
rc=0; out=$(timeout 40 bash -c "$RUN_WATCH" w 5:1 "$h/run.log" 'NEVER' bash -c 'while :; do echo "SCRIPT ERROR: again and again and again"; done' 2>&1 | tail -c 600; exit "${PIPESTATUS[0]}") || rc=$?
[ "$rc" = 67 ] && ok "a run that floods its log ends with 67" || bad "RUN_WATCH rc=$rc ${out:0:300}"

[ $fail = 0 ] && echo "all passed" || { echo "$fail failed"; exit 1; }
