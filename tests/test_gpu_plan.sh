#!/usr/bin/env bash
# gpu.sh planned starts (2026-12-22, nightly gpu-adaptive-admission-1): a waiting exclusive job must not idle its box.
# plan_excl / plan_shared / plan_fits / plan_end, REMOTE_SUITE and REMOTE_SHOT beside them, and the local run_class and
# learned_est_s. Scratch $HOME, no boxes needed.
set -u
here=$(cd "$(dirname "$0")/.." && pwd)
home=$(mktemp -d); mkdir -p "$home/gpu"
trap 'kill $(jobs -p) 2>/dev/null; rm -rf "$home"' EXIT
fail=0
expect() { # <name> <want prefix> <got>
	if [[ $3 == "$2"* ]]; then echo "ok   $1 [$3]"; else echo "FAIL $1: want [$2...] got [$3]"; fail=$((fail + 1)); fi; }
guard=$home/guard.sh suite=$home/suite.sh shot=$home/shot.sh fns=$home/fns.sh
body() { sed -n "/^read -r -d '' $1 <<'EOF'/,/^EOF\$/p" "$here/tools/gpu.sh" | sed '1d;$d'; }
body GUARD_FN > "$guard"
{ cat "$guard"; body REMOTE_SUITE | sed '/^echo "OK \$wsid"$/,$d'; echo 'cat ~/gpu/.running/$$; echo ADMITTED'; } > "$suite"
{ cat "$guard"; body REMOTE_SHOT | sed '/^if \[ "\$mode" = probe \]/,$d'; echo 'echo ADMITTED'; } > "$shot"
export GPU_PLAN=1 GPU_FAKE_THREADS=12 GPU_FAKE_CPU=- GPU_FAKE_GPU=- GPU_FAKE_LOAD=1 GPU_MIN_DISK_GB=0 GPU_FAIR_POLL_S=0.2 GPU_BESIDE_MIN_GB=0
g() { HOME=$home bash -c ". '$guard'; $1"; }
offer() { HOME=$home GPU_EST_S=$1 GPU_ADAPT_MODE=1 GPU_ADAPT_CEIL=4 timeout 20 bash "$suite" proj 2 0 6 "offer" 0 60 suite 0 1 0 1 1 2>/dev/null | tail -1; }
frame() { HOME=$home timeout 20 bash "$shot" "$1" proj 0 1 60 2>/dev/null | tail -1; }
excl() { HOME=$home GPU_PLAN_WAIT_S=${1:-0} bash -c ". '$guard'; plan_excl \"\$@\"" _ bash -c "${2:-echo ran}" 2>/dev/null; }
shared() { HOME=$home GPU_PLAN_WAIT_S=${5:-0} bash -c ". '$guard'; plan_shared \"\$@\"" _ "$1" "$2" "$3" bash -c "$4" 2>/dev/null; }
reset() { rm -rf "$home/gpu"; mkdir -p "$home/gpu"; }
free() { flock -n "$home/gpu/.gate" echo free || echo shut; }
until_() { local n=0; until eval "$1"; do sleep 0.1; n=$((n + 1)); [ $n -lt 100 ] || return 1; done; }

expect "an idle box starts an exclusive job at once" ran "$(excl)"
expect "its exit code comes back" 7 "$(excl 0 'exit 7'; echo $?)"
expect "nothing is planned afterwards" gone "$([ -e "$home/gpu/plan" ] || echo gone)"

# The incident: an import holds the lock shared, a GPU job waits behind it.
reset
shared 120 import.a prep "sleep 6" & sh=$!
until_ '[ -n "$(ls "$home/gpu/.running" 2>/dev/null)" ]'
( excl 0 'echo gpu-ran' > "$home/out" ) & ex=$!
until_ '[ -e "$home/gpu/plan" ]'
expect "the gate stays open while the GPU job waits" free "$(free)"
expect "a suite that ends before it runs" ADMITTED "$(offer 60)"
expect "a longer suite does not" "BUSY a GPU job starts here before" "$(offer 900)"
expect "GPU_PLAN=0 falls back to the reservation rule" ADMITTED "$(GPU_PLAN=0 offer 900)"
expect "a frame is refused when it would not fit" "BUSY planned" "$(GPU_SHOT_EST_S=900 frame probe)"
expect "a frame that fits runs" ADMITTED "$(GPU_SHOT_EST_S=30 frame probe)"
expect "gpu.sh fair shows the plan" "planned: the next exclusive job starts in" "$(g fair_pos | grep planned)"
wait $sh; wait $ex
expect "the GPU job ran when the import ended" gpu-ran "$(cat "$home/out")"

# While it runs, nothing else does.
( excl 0 'sleep 3' ) & ex=$!
until_ 'grep -qs running "$home"/gpu/.waiters/excl.*'
expect "the gate is shut while it runs" shut "$(free)"
expect "no suite starts beside it" "BUSY a GPU job is running" "$(offer 10)"
expect "a beside run gives up after its wait" 197 "$(shared 10 k cpu 'echo no' 1; echo $?)"
wait $ex
expect "suites start again after it" ADMITTED "$(offer 900)"

# A capture says how long it really takes, and lets a GPU job in between import and render (2026-12-23: a first import of 9+ min,
# planned as 180 s, started in the turn after a benchmark and kept the next one waiting 30 min).
reset; date +%s > "$home/gpu/quiet.end"; mkdir -p "$home/gpu/shot/proj/.godot/imported"
( HOME=$home GPU_FAIR_T0=$(($(date +%s) - 1500)) bash -c ". '$guard'; plan_excl true" >/dev/null 2>&1 5>&- ) & ex=$!
exec 5>>"$home/gpu/.lock"; flock -s 5; until_ '[ -n "$(ls "$home/gpu/.waiters" 2>/dev/null)" ]'
date +%s > "$home/gpu/quiet.end"
expect "past the deadline a first import is not a five-minute job" "BUSY planned" "$(frame probe)"
touch "$home/gpu/shot/proj/.godot/imported/x"
expect "an imported copy with a short render is" ADMITTED "$(frame probe)"
echo 500 > "$home/gpu/shot/proj.took"
expect "one that last rendered 500 s is not" "BUSY planned" "$(frame probe)"
exec 5>&-; wait $ex
reset; mkdir -p "$home/gpu/bin" "$home/gpu/shot/proj"
body REMOTE_SHOT | cat "$guard" - > "$home/full.sh"
printf '#!/bin/sh\necho import >> "$HOME/order"; sleep 4\n' > "$home/gpu/bin/godot"; chmod +x "$home/gpu/bin/godot"
HOME=$home timeout 60 bash "$home/full.sh" run proj 0 5 60 sh -c "echo render >> '$home/order'; sleep 2" > "$home/shot.out" 2>&1 & sh=$!
until_ 'grep -qs import "$home/order"'
( HOME=$home GPU_FAIR_T0=$(($(date +%s) - 1500)) timeout 40 bash -c ". '$guard'; plan_excl sh -c 'echo gpu >> $home/order'" >/dev/null 2>&1 ) & ex=$!
wait $sh; wait $ex
expect "the GPU job goes between import and render" "import gpu render" "$(tr '\n' ' ' < "$home/order")"
expect "the capture still ends well" "__GPU_SHOT_RC=0" "$(tail -1 "$home/shot.out")"
expect "its render time is kept" yes "$([ "$(cat "$home/gpu/shot/proj.took")" -ge 2 ] && echo yes)"
expect "and no record or waiter stays behind" "0" "$(ls "$home/gpu/.running" "$home/gpu/.waiters" | grep -c '[0-9]$')"

# One tool, several renders: a GPU job past its deadline goes in between two of them (2026-12-23: scope shots held staging02 for
# all their renders together, up to an hour, with a benchmark waiting and no suite running).
renders() { # <limit> <tool script>: the capture in the background; the order of things is in $home/order
	reset; mkdir -p "$home/gpu/bin" "$home/gpu/shot/proj"; rm -f "$home/order"
	printf '#!/bin/sh\ncase "$*" in *--import*) exit 0 ;; esac\necho render >> "$HOME/order"; sleep 2; echo end >> "$HOME/order"\n' > "$home/gpu/bin/godot"; chmod +x "$home/gpu/bin/godot"
	HOME=$home timeout 60 bash "$home/full.sh" run proj 0 5 "$1" sh -c "$2" > "$home/shot.out" 2>&1 & sh=$!
	until_ 'grep -qs render "$home/order"'; }
late_gpu() { ( HOME=$home GPU_FAIR_T0=$(($(date +%s) - 1500)) timeout 40 bash -c ". '$guard'; plan_excl sh -c 'echo gpu >> $home/order; sleep ${1:-1}; echo gpu-end >> $home/order'" >/dev/null 2>&1 ) & ex=$!; }
order() { tr '\n' ' ' < "$home/order"; }
renders 60 'godot a; godot b; godot c; exit 4'; late_gpu; wait $sh; wait $ex
expect "a late GPU job goes between two renders of one tool" "render end gpu gpu-end render end render end " "$(order)"
expect "the tool's exit code comes back" "__GPU_SHOT_RC=4" "$(tail -1 "$home/shot.out")"
expect "and nothing stays behind" "0" "$(ls "$home/gpu/.running" "$home/gpu/.waiters" "$home/gpu/.yield" | grep -c '[0-9]$')"
renders 60 'godot a & godot b & wait; godot c'; late_gpu; wait $sh; wait $ex
expect "renders side by side end first" "render render end end gpu gpu-end render end " "$(order)"
tool='for i in 1 2 3 4 5 6; do godot $i; done'
renders 60 "$tool"; mkdir -p "$home/gpu/shot/proj2"
HOME=$home timeout 60 bash "$home/full.sh" run proj2 0 5 60 sh -c "$tool" > "$home/shot2.out" 2>&1 & s2=$!
until_ '[ "$(ls "$home/gpu/.yield" | wc -l)" = 2 ]'; late_gpu; wait $sh $s2; wait $ex
expect "two captures make room together, not one for the other" yes "$([ "$(sed -n '/^gpu$/=' "$home/order")" -le 16 ] && [ "$(grep -A1 '^gpu$' "$home/order" | tail -1)" = gpu-end ] && echo yes || order)"
expect "and both finish" "__GPU_SHOT_RC=0 __GPU_SHOT_RC=0" "$(tail -1 "$home/shot.out") $(tail -1 "$home/shot2.out")"
renders 7 'godot a; godot b'; late_gpu 5; wait $sh; wait $ex
expect "the time it waited does not count towards its limit" "__GPU_SHOT_RC=0" "$(tail -1 "$home/shot.out")"
renders 3 'godot a; godot b; godot c'; wait $sh
expect "the limit still ends it" "__GPU_SHOT_RC=124" "$(tail -1 "$home/shot.out")"
export GPU_PLAN=0; renders 60 'godot a; godot b'; wait $sh; export GPU_PLAN=1
expect "GPU_PLAN=0 renders as before" "render end render end  __GPU_SHOT_RC=0" "$(order) $(tail -1 "$home/shot.out")"

# Giving up, dead ssh, overruns.
reset
shared 5000 import.a prep "sleep 5" & sh=$!
until_ '[ -n "$(ls "$home/gpu/.running" 2>/dev/null)" ]'
expect "gives up when the start is far off" 197 "$(excl 1; echo $?)"
expect "and leaves no plan behind" gone "$([ -e "$home/gpu/plan" ] || echo gone)"
bash -c "HOME=$home bash -c \". '$guard'; plan_excl touch $home/orphan\" 2>/dev/null & sleep 1; kill -9 \$\$" 2>/dev/null
wait $sh; sleep 1
expect "a waiter whose ssh died never runs" none "$([ -e "$home/orphan" ] || echo none)"
reset; now=$(date +%s); mkdir -p "$home/gpu/.running"
echo "$((now - 1000)) $((now - 10))" > "$home/gpu/.running/$$"
t=$(($(g plan_end) - now)); expect "a job past its estimate gets half its age" yes "$([ $t -ge 495 ] && [ $t -le 510 ] && echo yes || echo $t)"
rm "$home/gpu/.running/$$"; echo "$now $((now + 9000))" > "$home/gpu/.running/999999999"
t=$(($(g plan_end) - now)); expect "a dead job's record is dropped" yes "$([ $t -ge 299 ] && [ $t -le 310 ] && echo yes || echo $t)"

# Suites get a turn between two GPU jobs.
reset; date +%s > "$home/gpu/quiet.end"; g "reserve_set plan $(date +%s)"
expect "right after a GPU job a long suite may start" ADMITTED "$(offer 1200)"
g 'fair_mark suite x'
expect "a waiting suite holds the next GPU job back" "" "$(timeout 2 bash -c "HOME=$home; . '$guard'; plan_excl echo early" 2>/dev/null)"
echo $(($(date +%s) - 100)) > "$home/gpu/quiet.end"
expect "but not for good" late "$(excl 0 'echo late')"

# 2026-12-23: a benchmark first in line for 7205 s on staging02. A job far past its estimate moved the plan on and on, and
# suites that fitted the new plan kept starting. Past GPU_PLAN_MAX_S nothing that can delay the job may start.
old_job() { sleep "$1" 5>&- & op=$!; echo "$(($(date +%s) - $2)) $(($(date +%s) - $3))" > "$home/gpu/.running/$op"; }
line() { HOME=$home GPU_FAIR_T0=$(($(date +%s) - $1)) bash -c ". '$guard'; plan_excl echo gpu-ran" > "$home/out" 2>/dev/null 5>&- & ex=$!; until_ '[ -s "$home/gpu/plan" ]'; }
reset; mkdir -p "$home/gpu/.running"
exec 5>>"$home/gpu/.lock"; flock -s 5; old_job 60 1047 867
line 7205
expect "the plan still slides (half the age of the late job)" yes "$([ $(($(cat "$home/gpu/plan") - $(date +%s))) -gt 400 ] && echo yes)"
expect "after 2 h in line no suite is let past" "BUSY a GPU job starts here before" "$(offer 300)"
expect "nor a frame" "BUSY planned" "$(GPU_SHOT_EST_S=180 frame probe)"
expect "nor a frame whose copy is made" "BUSY planned" "$(GPU_SHOT_EST_S=180 frame run)"
expect "nor an import that has waited its 3 min" 197 "$(GPU_PLAN_PREP_S=0 shared 300 k prep 'echo no' 3; echo $?)"
kill $op; old_job 60 8000 5000
expect "2 min of work still fills the box while the old job overruns" ADMITTED "$(offer 100)"
expect "GPU_PLAN_MAX_S=0 is the old rule" ADMITTED "$(GPU_PLAN_MAX_S=0 offer 300)"
kill $op; old_job 60 10 5
echo "$(($(date +%s) - 10)) $(($(date +%s) + 900))" > "$home/gpu/.running/$op"
expect "work started after the deadline makes no room" "BUSY a GPU job starts here before" "$(offer 100)"
echo "$(($(date +%s) - 7000)) $(($(date +%s) + 900))" > "$home/gpu/.running/$op"
expect "work from before it does" ADMITTED "$(offer 300)"
date +%s > "$home/gpu/quiet.end"
kill $op
expect "the suites' turn is short then" "BUSY a GPU job starts here before ADMITTED" "$(offer 1200 | cut -c1-33) $(offer 300)"
exec 5>&-; wait $ex
expect "it runs when the last old job lets go" gpu-ran "$(cat "$home/out")"
# A job that has not waited long keeps its 15 minutes of backfill, never past the deadline.
reset; mkdir -p "$home/gpu/.running"; exec 5>>"$home/gpu/.lock"; flock -s 5; old_job 60 1800 900
line 600
expect "before the deadline what ends by then starts" ADMITTED "$(offer 200)"
expect "and nothing that would end after it" "BUSY a GPU job starts here before" "$(offer 400)"
kill $op; exec 5>&-; wait $ex
# The whole thing with short times: a stream of suites (est 1 s, 2 s real) must not hold a job past its deadline.
stream() { while [ ! -e "$home/stop" ]; do HOME=$home GPU_PLAN_MAX_S=5 bash -c ". '$guard'; plan_fits 1 || exit 0; exec 9>>~/gpu/.lock; flock -n -s 9 || exit 0; plan_note 1; sleep 2; plan_unnote" 2>/dev/null & sleep 0.3; done; wait; }
reset; rm -f "$home/stop"; stream & st=$!
sleep 1; t0=$(date +%s); GPU_PLAN_MAX_S=5 excl 0 'echo in' > "$home/out" & ex=$!
while ! grep -qs in "$home/out" && [ $(($(date +%s) - t0)) -lt 20 ]; do sleep 0.2; done; t1=$(($(date +%s) - t0)); : > "$home/stop"
expect "a stream of suites holds it for the deadline, one old suite and one short one (5+2+2 s) at most" yes "$([ $t1 -le 12 ] && echo "yes, $t1 s" || echo "$t1 s")"
wait $ex $st

# 2026-12-23, the other half: a suite held the box's lock from the offer on, 18 min of it while its tree was uploaded.
staged=$home/staged.sh
{ cat "$guard"; body REMOTE_SUITE | sed '/^\[ "\$go" = go \] || exit 0$/q'; echo 'share_take "$GPU_EST_S" "$who"; echo STARTED; sleep "${RUN_S:-0}"'; } > "$staged"
# stage <upload s> <est> <run s>: an offer whose "go" comes that late, in the background; its output is in $home/staged.out
stage() { ( sleep "$1"; echo "go none ," ) | HOME=$home GPU_EST_S=$2 RUN_S=$3 GPU_ADAPT_MODE=1 GPU_ADAPT_CEIL=4 timeout 40 bash "$staged" proj 2 0 6 staged 0 60 suite 0 1 0 1 1 > "$home/staged.out" 2>/dev/null & sg=$!; until_ 'grep -qs OK "$home/staged.out"'; }
reset; stage 6 300 0
expect "a GPU job starts while a suite's tree is uploaded" ran "$(timeout 4 bash -c "HOME=$home; . '$guard'; plan_excl echo ran" 2>/dev/null)"
expect "the staged suite keeps its workspace" "BUSY 1 copies of proj" "$(offer 10)"
wait $sg; expect "and starts once it is staged" STARTED "$(tail -1 "$home/staged.out")"
reset; stage 1 300 0
( excl 0 'sleep 4; echo gpu-end' > "$home/out" ) & ex=$!
until_ 'grep -qs running "$home"/gpu/.waiters/excl.*'; sleep 2
expect "staged while a GPU job runs, it waits" "OK proj" "$(tail -1 "$home/staged.out")"
expect "as a waiting suite" 1 "$(g 'fair_suites "$(fair_dir)"')"
wait $ex $sg; expect "and goes on after it" STARTED "$(tail -1 "$home/staged.out")"
expect "leaving no mark or record" "0 0" "$(g 'fair_suites "$(fair_dir)"') $(ls "$home/gpu/.running" | wc -l)"
# Parked longer than GPU_PLAN_MAX_S, a suite too long for the plan takes the turn after the next GPU job.
reset; export GPU_PLAN_MAX_S=3; stage 0 5000 0; wait $sg
stage 1 5000 0; mkdir -p "$home/gpu/.running"; exec 5>>"$home/gpu/.lock"; flock -s 5; old_job 60 100 50; line 60; sleep 5
expect "a long suite does not pass a late GPU job" "OK proj" "$(tail -1 "$home/staged.out")"
kill $op; exec 5>&-; wait $ex $sg
expect "but is not shut out either" "gpu-ran STARTED" "$(cat "$home/out") $(tail -1 "$home/staged.out")"
unset GPU_PLAN_MAX_S
reset; export GPU_PLAN=0; stage 3 300 0
expect "GPU_PLAN=0 holds the lock throughout, as before" held "$(flock -n -x "$home/gpu/.lock" echo free || echo held)"
wait $sg; export GPU_PLAN=1

# Beside runs: one per key, two frames at once.
reset
shared 60 import.a cpu "sleep 3" & until_ '[ -n "$(ls "$home/gpu/.running" 2>/dev/null)" ]'
expect "the same project waits" 197 "$(shared 60 import.a light 'echo x' 1; echo $?)"
expect "another one does not" both "$(shared 60 import.b light 'echo both' 1)"
expect "a finished run leaves no record" 1 "$(ls "$home/gpu/.running" | wc -l)"
wait

# Local side.
{ sed -n '/^adapt_mode() {/,/^}/p;/^plan_on() {/p;/^run_class() {/,/^}/p;/^learned_est_s() {/,/^}/p' "$here/tools/gpu.sh"; } > "$fns"
l() { bash -c ". '$fns'; $1"; }
expect "plan needs adaptive mode 1" off "$(HEAVY_DIR=$home/none l 'plan_on || echo off')"
expect "on" on "$(GPU_ADAPTIVE=1 l 'plan_on && echo on')"
expect "GPU_PLAN=0" off "$(GPU_PLAN=0 GPU_ADAPTIVE=1 l 'plan_on || echo off')"
expect "GPU_RESERVE=0" off "$(GPU_RESERVE=0 GPU_ADAPTIVE=1 l 'plan_on || echo off')"
c() { l "run_class $1"; }
expect "--import" cpu "$(c '--import')"
expect "a headless script" cpu "$(c '--headless res://tools/make_nav.tscn')"
expect "a headless bench still wants a quiet box" quiet "$(c '--headless res://examples/server_tick.tscn')"
expect "a sheet" light "$(c '-s res://tools/weapon_sheet.gd')"
expect "a perf shot run" quiet "$(c 'res://examples/perf_shots.tscn')"
expect "an unknown scene" quiet "$(c 'res://examples/arena.tscn')"
expect "a release build" quiet "$(GPU_RELEASE=1 c '-s res://tools/weapon_sheet.gd')"
expect "GPU_RUN_CLASS wins" light "$(GPU_RUN_CLASS=light c 'res://examples/arena.tscn')"
printf 'd\tph\tw\tpeak_mb=1 cpu_s=1 oom_kill=0 wall_s=%s\t./game.sh test a\n' 100 200 50 > "$home/stats"
expect "estimate from the last runs" 280 "$(GPU_STATS_FILE=$home/stats l 'learned_est_s "./game.sh test a"')"
expect "never run before" 300 "$(GPU_STATS_FILE=$home/stats l 'learned_est_s other')"
(( fail == 0 )) && echo "all passed" || { echo "$fail failed"; exit 1; }
