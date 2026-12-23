#!/usr/bin/env bash
# gpu.sh, 2026-12-21 (nightly gpu-adaptive-admission-1): one waiter mark per job across retries, ph's own adaptive marks,
# and the shared "box is busy" answer that spares the other waiters an ssh. No boxes needed.
set -u
here=$(cd "$(dirname "$0")/.." && pwd)
home=$(mktemp -d); trap 'rm -rf "$home"' EXIT
fail=0
expect() { # <name> <want> <got>
	if [[ $3 == "$2" ]]; then echo "ok   $1"; else echo "FAIL $1: want [$2] got [$3]"; fail=$((fail + 1)); fi; }
fn() { sed -n "/^$1() *{.*}\$/p; /^$1() *{[^}]*\$/,/^}/p" "$here/tools/gpu.sh"; }
eval "$(fn fair_dir)"; eval "$(fn fair_name)"; eval "$(fn fair_mark)"; eval "$(fn fair_suites)"; eval "$(fn fair_clear)"
long='game-fatal-contact-occluders: ./game.sh --no-parse test headless'
export HOME=$home
fair_mark suite "gamedev@x since 17:04:19: ${long}_admin"
fair_mark suite "gamedev@x since 17:04:34: ${long}_admin"
expect "a retry refreshes the same mark" 1 "$(fair_suites "$home/gpu/.waiters")"
fair_mark suite "gamedev@x since 17:04:35: ${long}_bots"
expect "commands that differ past the cut keep their own marks" 2 "$(fair_suites "$home/gpu/.waiters")"
fair_clear suite "gamedev@x since 17:09:00: ${long}_admin"
expect "a start clears the job's mark whatever its stamp" 1 "$(fair_suites "$home/gpu/.waiters")"

eval "$(fn adapt_mode)"; eval "$(fn plan_on)"; eval "$(fn set_box)"
die() { echo "die $*"; exit 1; }
SSH_OPTS=() PROBE_T=5
marks() { ( set_box "$1"; echo "$ADAPT_ENV" | grep -o 'GPU_ADAPT_\(HI\|LO\|RAMP_S\)=[0-9]*' | cut -d= -f2 | paste -sd/ ); }
expect "ph admits to 75% measured CPU, reopens at 68%, 90 s ramp" 75/68/90 "$(marks ph)"
expect "staging02 admits to 85%, reopens at 80%, 90 s ramp" 85/80/90 "$(marks staging02)"
expect "env still wins on ph" 90/70/90 "$(GPU_ADAPT_HI=90 GPU_ADAPT_LO=70 marks ph)"

eval "$(fn busy_file)"; eval "$(fn busy_mark)"; eval "$(fn busy_fresh)"
export GPU_CACHE_DIR=$home/cache
state() { busy_fresh "$1" && echo fresh || echo ask; }
expect "no answer yet: ask" ask "$(state ph)"
busy_mark ph
expect "a busy answer is shared" fresh "$(state ph)"
expect "per box" ask "$(state staging02)"
expect "0 turns the cache off" ask "$(GPU_BUSY_CACHE_S=0 state ph)"
touch -d '1 minute ago' "$home/cache/busy.ph"
expect "an old answer expires" ask "$(state ph)"
[[ $fail == 0 ]] && echo "all passed" || { echo "$fail failed"; exit 1; }
