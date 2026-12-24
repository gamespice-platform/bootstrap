#!/usr/bin/env bash
# gpu.sh adaptive admission (2026-12-10, nightly gpu-adaptive-admission-1): adapt_check's math on fake samples (headroom,
# CPU % over load1, the GPU stop, the ramp of recent starts, hysteresis, no sample = static), adapt_mode's switch,
# REMOTE_SUITE in modes 1 / log / 0 with held suite locks standing in for running jobs, and util_sample.sh's row.
# Runs in a scratch $HOME; no boxes needed.
set -u
here=$(cd "$(dirname "$0")/.." && pwd)
home=$(mktemp -d); mkdir -p "$home/gpu"
fail=0 holders=()
ok() { echo "ok   $1"; }
bad() { echo "FAIL $1"; fail=$((fail + 1)); }
expect() { # <name> <want prefix> <got>
	if [[ $3 == "$2"* ]]; then ok "$1 [$3]"; else bad "$1: want [$2...] got [$3]"; fi; }
guard=$home/guard.sh
sed -n "/^read -r -d '' GUARD_FN <<'EOF'/,/^EOF\$/p" "$here/tools/gpu.sh" | sed '1d;$d' > "$guard"
# adapt_check in the scratch home with fake samples: GPU_FAKE_* and GPU_FAKE_NOW=1000.
ac() { HOME=$home GPU_FAKE_NOW=1000 bash -c ". '$guard'; adapt_check \"\$@\"" _ "$@"; }

# 12 threads, hi 85% = 10.2, lo 70% = 8.4.
export GPU_FAKE_THREADS=12 GPU_FAKE_CPU=- GPU_FAKE_GPU=-
expect "headroom admits" "admit 2.0 10.2 12 headroom" "$(GPU_FAKE_LOAD=2 ac 1 1)"
expect "cost counts" "refuse 9.5 10.2" "$(GPU_FAKE_LOAD=9.5 ac 1 1)"
[ -e "$home/gpu/adapt.1.closed" ] && ok "a refusal closes the box" || bad "no adapt.1.closed after a refusal"
expect "closed: under hi but over lo refuses" "refuse 9.0 9.6 12 closed" "$(GPU_FAKE_LOAD=9 ac 1 1)"
expect "closed: under lo reopens" "admit 7.0 10.2 12 reopened" "$(GPU_FAKE_LOAD=7 ac 1 1)"
[ -e "$home/gpu/adapt.1.closed" ] && bad "still closed after reopening" || ok "reopened clears the state"
expect "log mode keeps its own state" "admit" "$(GPU_FAKE_LOAD=8 ac 1 log)"
[ -e "$home/gpu/adapt.1.closed" ] && bad "log mode moved the live state" || ok "log mode left the live state alone"
expect "cpu % over load1" "refuse 9.6 10.2" "$(GPU_FAKE_LOAD=1 GPU_FAKE_CPU=80 ac 1 1)"
rm -f "$home/gpu/adapt.1.closed"
# 2026-12-22: measured CPU decides; load1 (which counts disk waiters) does not, and pressure is its own limit.
expect "high load1, idle CPU admits" "admit 6.0 10.2" "$(GPU_FAKE_LOAD=14 GPU_FAKE_CPU=50 ac 1 1)"
expect "pressure under the limits admits" "admit 6.0" "$(GPU_FAKE_PSI="20 30 5" GPU_FAKE_LOAD=1 GPU_FAKE_CPU=50 ac 1 1)"
for p in "30 0 0:psi-cpu=30%" "0 50 0:psi-io=50%" "0 0 12:psi-mem=12%"; do
	expect "pressure ${p#*:} stops starts" "refuse 6.0 10.2 12 ${p#*:}" "$(GPU_FAKE_PSI="${p%:*}" GPU_FAKE_LOAD=1 GPU_FAKE_CPU=50 ac 1 1)"
	rm -f "$home/gpu/adapt.1.closed"
done
rm -f "$home/gpu/adapt.1.closed"
expect "busy GPU stops starts" "refuse 1.0 10.2 12 gpu=96%" "$(GPU_FAKE_LOAD=1 GPU_FAKE_GPU=96 ac 1 1)"
rm -f "$home/gpu/adapt.1.closed"
printf '%s\n' 990 980 970 960 950 > "$home/gpu/adapt.starts"     # 5 starts in the last 90 s
expect "ramp: recent starts count" "admit 7.0 10.2" "$(GPU_FAKE_LOAD=2 ac 1 1)"
printf '%s\n' 995 994 993 992 900 > "$home/gpu/adapt.starts"     # 900 is older than 90 s: 4 count
expect "ramp: old starts do not" "admit 6.0 10.2" "$(GPU_FAKE_LOAD=2 ac 1 1)"
printf '%s\n' 999 999 999 999 999 999 999 999 999 > "$home/gpu/adapt.starts"
expect "ramp: a burst fills the box" "refuse 11.0" "$(GPU_FAKE_LOAD=2 ac 1 1)"
rm -f "$home/gpu/adapt.1.closed"
# 2026-12-22: with a CPU sample and 4+ suites a start counts as the measured cores per suite, between 0.5 and cost.
printf '%s\n' 999 999 999 999 999 > "$home/gpu/adapt.starts"
expect "ramp: a start counts what a suite uses" "admit 7.8 10.2" "$(GPU_FAKE_CPU=40 GPU_FAKE_SUITES=8 GPU_FAKE_LOAD=2 ac 1 1)"
expect "ramp: at least 0.5" "admit 3.7 10.2" "$(GPU_FAKE_CPU=10 GPU_FAKE_SUITES=8 GPU_FAKE_LOAD=2 ac 1 1)"
expect "ramp: under 4 suites the full cost" "admit 7.4 10.2" "$(GPU_FAKE_CPU=20 GPU_FAKE_SUITES=3 GPU_FAKE_LOAD=2 ac 1 1)"
expect "ramp: at most the cost" "refuse 12.2 10.2" "$(GPU_FAKE_CPU=60 GPU_FAKE_SUITES=4 GPU_FAKE_LOAD=2 ac 1 1)"
rm -f "$home/gpu/adapt.1.closed"
printf '950\tbox\t12\t1.0\t40\t31.0\t20.0\t10\t900\t8192\t8\t0\n' > "$home/gpu/util.tsv"
expect "ramp: suites from the util.tsv row" "admit 7.8 10.2" "$(unset GPU_FAKE_CPU GPU_FAKE_GPU; GPU_FAKE_LOAD=1 ac 1 1)"
rm -f "$home/gpu/util.tsv"
rm -f "$home/gpu/adapt.starts" "$home/gpu/adapt.1.closed"
expect "heavier cost" "refuse 8.0 10.2" "$(GPU_FAKE_LOAD=8 ac 3 1)"
rm -f "$home/gpu/adapt.1.closed"
got=$(GPU_FAKE_LOAD=oops ac 1 1); rc=$?
[[ $rc == 1 && $got == "static "* ]] && ok "no sample = static (rc 1) [$got]" || bad "no sample: rc=$rc [$got]"
# The util.tsv row stands in for CPU/GPU when no fake is given: fresh rows count, stale ones do not.
unset GPU_FAKE_CPU GPU_FAKE_GPU
printf '950\tbox\t12\t1.0\t90\t31.0\t20.0\t10\t900\t8192\t3\t0\n' > "$home/gpu/util.tsv"
expect "fresh util.tsv cpu %" "refuse 10.8 10.2" "$(GPU_FAKE_LOAD=1 ac 1 1)"
rm -f "$home/gpu/adapt.1.closed"
printf '700\tbox\t12\t1.0\t90\t31.0\t20.0\t10\t900\t8192\t3\t0\n' > "$home/gpu/util.tsv"
expect "stale util.tsv ignored" "admit 1.0 10.2" "$(GPU_FAKE_LOAD=1 ac 1 1)"
# VRAM (2026-12-11): a fresh row with vram used >= GPU_ADAPT_VRAM_MAX % (90) of total stops starts; below it does not.
printf '950\tbox\t12\t1.0\t5\t31.0\t20.0\t10\t7800\t8192\t3\t0\n' > "$home/gpu/util.tsv"
expect "full VRAM stops starts" "refuse 0.6 10.2 12 vram=95%" "$(GPU_FAKE_LOAD=1 ac 1 1)"
rm -f "$home/gpu/adapt.1.closed"
printf '950\tbox\t12\t1.0\t5\t31.0\t20.0\t10\t2200\t8192\t3\t0\n' > "$home/gpu/util.tsv"
expect "VRAM headroom admits" "admit 0.6 10.2" "$(GPU_FAKE_LOAD=1 ac 1 1)"
printf '950\tbox\t40\t1.0\t5\t110.0\t80.0\t-\t-\t-\t3\t0\n' > "$home/gpu/util.tsv"
expect "no GPU (ph) ignores VRAM" "admit" "$(GPU_FAKE_THREADS=40 GPU_FAKE_LOAD=1 ac 1 1)"
expect "fake VRAM" "refuse 1.0 10.2 12 vram=91%" "$(GPU_FAKE_CPU=- GPU_FAKE_VRAM=91 GPU_FAKE_LOAD=1 ac 1 1)"
rm -f "$home/gpu/adapt.1.closed"
rm -f "$home/gpu/util.tsv"
export GPU_FAKE_CPU=- GPU_FAKE_GPU=-
# 2026-12-22: ph's own settings, from set_box itself: at the 91% CPU / 46 suites that timed suites out it must refuse.
boxfn=$home/box.sh; sed -n '/^adapt_mode() {/,/^}/p;/^set_box() {/,/^}/p' "$here/tools/gpu.sh" > "$boxfn"
benv() { bash -c "SSH_OPTS=() PROBE_T=5; . '$boxfn'; set_box $1; echo \"\$ADAPT_ENV\"; echo \"\$SUITE_CEIL \$SUITE_MAX_GB \$ADAPT_COST\""; }
expect "ph limits" "200 12 1.5" "$(benv ph | tail -1)"
ph() { rm -f "$home/gpu/adapt.1.closed"; env $(benv ph | head -1) HOME="$home" GPU_FAKE_THREADS=40 GPU_FAKE_NOW=1000 GPU_FAKE_LOAD=40 "$@" bash -c ". '$guard'; adapt_check \$GPU_ADAPT_COST 1"; }
expect "ph refuses at 77% CPU" "refuse 30.8 30.0" "$(ph GPU_FAKE_CPU=77 GPU_FAKE_SUITES=46)"
expect "ph fills up to 70%" "admit 28.0 30.0" "$(ph GPU_FAKE_CPU=70 GPU_FAKE_SUITES=46)"
expect "ph stops at 15% CPU pressure" "refuse 20.0 30.0 40 psi-cpu=16%" "$(ph GPU_FAKE_CPU=50 GPU_FAKE_SUITES=40 GPU_FAKE_PSI="16 0 0")"
printf '%s\n' 990 980 970 960 950 940 930 920 > "$home/gpu/adapt.starts"
expect "ph: 8 starts count a core each" "refuse 28.8 30.0" "$(ph GPU_FAKE_CPU=52 GPU_FAKE_SUITES=46)"
# 2026-12-23: ph with 10 suites waiting and no start for 95 s at 58% CPU. The charge for recent starts may refuse, but only
# the measured CPU closes the box (and holds it to the low limit).
phs() { env $(benv ph | head -1) HOME="$home" GPU_FAKE_THREADS=40 GPU_FAKE_NOW=1000 GPU_FAKE_LOAD=40 GPU_FAKE_SUITES=46 "$@" bash -c ". '$guard'; adapt_check \$GPU_ADAPT_COST 1"; }
state() { [ -e "$home/gpu/adapt.1.closed" ] && echo closed || echo open; }
rm -f "$home/gpu/adapt.1.closed"
expect "ph: starts alone refuse" "refuse 28.8 30.0 40 starts" "$(phs GPU_FAKE_CPU=52)"
expect "but do not close it" open "$(state)"
printf '%s\n' 990 980 970 960 950 > "$home/gpu/adapt.starts"
: > "$home/gpu/adapt.1.closed"
expect "ph at 58% with 5 starts, closed before, admits" "admit 28.2 30.0 40 reopened" "$(phs GPU_FAKE_CPU=58)"
rm -f "$home/gpu/adapt.starts"
expect "ph at 77% closes" "refuse 30.8 30.0 40 cpu closed" "$(phs GPU_FAKE_CPU=77) $(state)"
expect "and stays closed at 66%" "refuse 26.4 27.2 40 closed closed" "$(phs GPU_FAKE_CPU=66) $(state)"
expect "pressure refuses without closing" "refuse 20.0 30.0 40 psi-cpu=16% open" "$(phs GPU_FAKE_CPU=50 GPU_FAKE_PSI="16 0 0") $(state)"
rm -f "$home/gpu/adapt.starts" "$home/gpu/adapt.1.closed"
expect "adapt_room" "8" "$(HOME=$home GPU_FAKE_LOAD=2 bash -c ". '$guard'; adapt_room 1")"
expect "adapt_room under pressure" "0" "$(HOME=$home GPU_FAKE_PSI="0 50 0" GPU_FAKE_LOAD=2 bash -c ". '$guard'; adapt_room 1")"

# adapt_mode: GPU_ADAPTIVE wins, then $HEAVY_DIR/gpu-adaptive, default log.
modefn=$home/mode.sh
sed -n '/^adapt_mode() {/,/^}/p' "$here/tools/gpu.sh" > "$modefn"
am() { bash -c ". '$modefn'; adapt_mode"; }
hd=$home/heavy; mkdir -p "$hd"
expect "mode default" "log" "$(HEAVY_DIR=$hd am)"
echo 1 > "$hd/gpu-adaptive"; expect "mode file 1" "1" "$(HEAVY_DIR=$hd am)"
expect "env kill switch beats the file" "0" "$(HEAVY_DIR=$hd GPU_ADAPTIVE=0 am)"
echo off > "$hd/gpu-adaptive"; expect "mode file off" "0" "$(HEAVY_DIR=$hd am)"

# REMOTE_SUITE up to the start it records, with the real GUARD_FN and stubs for the person/fair parts.
snip=$home/snip.sh; mkdir -p "$home/gpu/suite"
{ cat "$guard"; echo 'person_here() { return 1; }; fair_mark() { :; }; fair_clear() { :; }'
  sed -n "/^read -r -d '' REMOTE_SUITE <<'EOF'/,/^EOF\$/p" "$here/tools/gpu.sh" | sed '1d;$d' | sed '/> "suite.$slot.who"$/,$d'
  echo 'echo "START slot=$slot"'; } > "$snip"
hold() { ( exec 3>>"$home/gpu/$1"; flock 3; exec sleep 300 ) & holders+=($!); sleep 0.2; }
release() { kill "${holders[@]}" 2>/dev/null; wait "${holders[@]}" 2>/dev/null; holders=(); }
trap 'release; rm -rf "$home"' EXIT
run() { # <mode> <load> : 2 static slots, ceiling 4, rt_busy 30
	HOME=$home GPU_MIN_DISK_GB=0 GPU_FAKE_NOW=2000 GPU_ADAPT_MODE=$1 GPU_ADAPT_CEIL=4 GPU_FAKE_LOAD=$2 \
		bash "$snip" proj 2 1 6 me 0 600 game 0 4 0 2 30 true 2>&1; }
hold suite.1.lock; hold suite.2.lock
expect "mode 1: past the static count on headroom" "START slot=3" "$(run 1 1)"
[ "$(wc -l < "$home/gpu/adapt.seats" 2>/dev/null)" = 1 ] && ok "mode 1 counts the start" || bad "mode 1 did not record the start"
cp "$home/gpu/adapt.seats" "$home/starts.before"
got=$(HOME=$home GPU_MIN_DISK_GB=0 GPU_FAKE_NOW=2000 GPU_ADAPT_MODE=1 GPU_ADAPT_CEIL=4 GPU_FAKE_LOAD=0 bash "$snip" memproj 2 1 6 me 0 600 game 99999 4 0 1 30 true 2>&1 < /dev/null)
[[ $got == "BUSY only"* ]] && cmp -s "$home/gpu/adapt.seats" "$home/starts.before" && ok "an offer refused for memory is no start" || bad "refused offer counted as a start: $got"
rm -f "$home/gpu/adapt.seats"
for p in "${holders[@]}"; do mkdir -p "$home/gpu/.jobs"; echo "run 1000 0 2 0" > "$home/gpu/.jobs/$p"; done
expect "mode 1: no headroom" "BUSY adaptive: 2 jobs run here, load refuse" "$(run 1 11)"
rm -f "$home/gpu/adapt.1.closed"
expect "mode 1: no sample keeps the static count" "BUSY all 2 suite slots (no load sample" "$(run 1 bad)"
hold suite.3.lock; hold suite.4.lock
expect "mode 1: the ceiling holds" "BUSY all 4 suite slots" "$(run 1 0)"
release; hold suite.1.lock; hold suite.2.lock
rm -f "$home/gpu/admit.tsv"
expect "log mode: the static count decides" "BUSY all 2 suite slots" "$(run log 1)"
row=$(cut -f2- "$home/gpu/admit.tsv" 2>/dev/null)
[[ $row == $'log\tfull\tadmit '*$'\t2\tproj' ]] && ok "log mode records what adaptive would do [${row//$'\t'/|}]" || bad "log row [${row//$'\t'/|}]"
rm -f "$home/gpu/admit.tsv"
expect "mode 0: static" "BUSY all 2 suite slots" "$(run 0 1)"
[ -e "$home/gpu/admit.tsv" ] && bad "mode 0 wrote admit.tsv" || ok "mode 0 writes nothing"
release
hold rt.1.lock
expect "mode 1: the real-time cap still holds" "BUSY 1 real-time" "$(HOME=$home GPU_MIN_DISK_GB=0 GPU_ADAPT_MODE=1 GPU_ADAPT_CEIL=4 GPU_FAKE_LOAD=0 bash "$snip" proj 2 1 6 me 0 600 game 0 4 1 1 30 true 2>&1)"
release

# Light exclusive jobs (cdp Chrome): in mode 1 the lock chain shares the box with suites; modes 0 / log keep the old chain.
chainfn=$home/chain.sh
sed -n '/^adapt_mode() {/,/^}/p;/^cdp_lock_chain() {/,/^}/p' "$here/tools/gpu.sh" > "$chainfn"
cc() { bash -c ". '$chainfn'; cdp_lock_chain"; }
expect "chain mode 0: the old exclusive chain" "flock -n -o ~/gpu/.gate flock -n -o ~/gpu/.lock" "$(GPU_ADAPTIVE=0 cc)"
expect "chain mode log: the old exclusive chain" "flock -n -o ~/gpu/.gate flock -n -o ~/gpu/.lock" "$(GPU_ADAPTIVE=log cc)"
expect "chain mode 1: light chain" "flock -n ~/gpu/.gate true && flock -n -o ~/gpu/.gpu flock -n -s -o ~/gpu/.lock" "$(GPU_ADAPTIVE=1 cc)"
# The real locks, in the scratch home: does the chain start while a suite / another light job / an exclusive job runs?
lt() { # <mode> -> "started" or "refused"
	chain=$(GPU_ADAPTIVE=$1 cc); HOME=$home bash -c "$(sed 's#~/#$HOME/#g' <<<"$chain") true" 2>/dev/null && echo started || echo refused; }
hold suite.1.lock; : > "$home/gpu/.lock"; : > "$home/gpu/.gate"
( exec 3>>"$home/gpu/.lock"; flock -s 3; exec sleep 300 ) & holders+=($!); sleep 0.2   # a running suite holds .lock shared
expect "mode 1: a light job starts beside a running suite" "started" "$(lt 1)"
expect "mode 0: the exclusive chain refuses beside a running suite" "refused" "$(lt 0)"
hold .gpu
expect "mode 1: a second light job refuses" "refused" "$(lt 1)"
release; rm -f "$home/gpu/.gpu"
( exec 3>>"$home/gpu/.lock"; flock 3; exec sleep 300 ) & holders+=($!); sleep 0.2       # an exclusive job runs
expect "mode 1: refuses while an exclusive job runs" "refused" "$(lt 1)"
release
hold .gate
expect "mode 1: refuses while an exclusive job waits at the gate" "refused" "$(lt 1)"
release
expect "mode 1: idle box" "started" "$(lt 1)"
hold .gpu
expect "real-time suite does not start beside a light job" "BUSY a light GPU job" "$(HOME=$home GPU_MIN_DISK_GB=0 GPU_ADAPT_MODE=1 GPU_ADAPT_CEIL=4 GPU_FAKE_LOAD=0 bash "$snip" proj 2 1 6 me 0 600 game 0 4 1 1 30 true 2>&1)"
expect "a normal suite starts beside a light job" "START slot=" "$(run 1 1)"
release

# util_sample.sh: two runs, the second has a CPU %; 12 tab-separated fields.
UTIL_DIR=$home/u bash "$here/tools/util_sample.sh"; UTIL_DIR=$home/u bash "$here/tools/util_sample.sh"
last=$(tail -n 1 "$home/u/util.tsv")
nf=$(awk -F'\t' '{print NF}' <<<"$last"); cpu=$(cut -f5 <<<"$last")
[[ $nf == 12 && $cpu =~ ^[0-9]+$ && $(wc -l < "$home/u/util.tsv") == 2 ]] && ok "util_sample row [${last//$'\t'/|}]" || bad "util_sample row nf=$nf cpu=$cpu [$last]"
UTIL_DIR=$home/u UTIL_MAX_ROWS=2 bash "$here/tools/util_sample.sh"
[[ -s $home/u/util.tsv.1 && ! -e $home/u/util.tsv ]] && ok "util.tsv rolls over" || bad "util.tsv did not roll"

# util-summary through a fake ssh: a box with samples but no admit.tsv yet is summarised, not "(unreachable)".
mkdir -p "$home/fb" "$home/sh/gpu"
printf '#!/bin/bash\nHOME=%q exec bash -c "${@: -1}"\n' "$home/sh" > "$home/fb/ssh"; chmod +x "$home/fb/ssh"
printf '%s\tstaging02\t12\t1.2\t40\t31\t22\t25\t900\t8192\t2\t0\n' "$(date +%s)" > "$home/sh/gpu/util.tsv"
out=$(PATH=$home/fb:$PATH GPU_SUITE_BOXES=staging02 HEAVY_DIR=$home/hd bash "$here/tools/gpu.sh" util-summary 1 2>&1)
[[ $out == *"staging02  cpu 40% avg"* && $out != *unreachable* ]] && ok "util-summary without admit.tsv" || bad "util-summary: $out"

[[ $fail == 0 ]] && echo "all passed" || { echo "$fail failed"; exit 1; }
