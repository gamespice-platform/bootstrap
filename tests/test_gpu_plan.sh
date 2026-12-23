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
