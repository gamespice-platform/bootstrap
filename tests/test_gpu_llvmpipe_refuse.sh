#!/usr/bin/env bash
# A shot no GPU box takes exits 75 instead of rendering on the VM's llvmpipe; GPU_LLVMPIPE_OK=1, GPU_OFFLOAD=0
# and tools/visual_check.sh still render here. heavy turns the hook's 79 into 75 without queueing the job.
set -u
here=$(cd "$(dirname "$0")/.." && pwd)
src=$here/tools/gpu.sh
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/game-x/tools"; : >"$tmp/game-x/project.godot"
for t in screenshot visual_check; do printf '#!/bin/sh\necho rendered\n' >"$tmp/game-x/tools/$t.sh"; chmod +x "$tmp/game-x/tools/$t.sh"; done
fail=0
shot() { # want_rc want_rendered(0|1) label, then [K=V...] -- shot_cmd args
	local wrc=$1 wr=$2 label=$3; shift 3
	local envs=() out rc r=0
	while [[ $1 != -- ]]; do envs+=("$1"); shift; done; shift
	out=$(env -u GPU_OFFLOAD -u GPU_LLVMPIPE_OK "${envs[@]}" ROOT="$tmp" HEAVY_DIR="$tmp/h" SHOT_WAIT_DIR="$tmp/w" HEAVY_HELD=1 bash -c '
		set -u
		eval "$(sed -n "/^unwrap() {/,/^}/p;/^llvmpipe_ok() {/,/^}/p;/^shot_cmd() {/,/^}/p" "$0")"
		die() { echo "$*" >&2; exit 2; }
		proj_name() { echo "$1"; }; project_dir() { :; }; proj_src() { echo "$ROOT/$1"; }
		down_file() { echo x; }; box_down() { return 0; }
		shot_cmd "$@"' "$src" "$@" 2>&1); rc=$?
	grep -qx rendered <<<"$out" && r=1
	if [[ $rc == "$wrc" && $r == "$wr" ]]; then echo "ok   $label"; else echo "FAIL $label: rc $rc rendered $r: $out"; fail=$((fail+1)); fi
}
s=tools/screenshot.sh
shot 75 0 "no box: refused" -- game-x $s
shot 79 0 "no box, heavy hook: refused" -- --route game-x $s
shot 0 1 "GPU_LLVMPIPE_OK=1 renders here" GPU_LLVMPIPE_OK=1 -- game-x $s
shot 0 1 "env GPU_LLVMPIPE_OK=1 in the command" -- game-x env GPU_LLVMPIPE_OK=1 $s
shot 75 0 "heavy hook, opted in: queue here" GPU_LLVMPIPE_OK=1 -- --route game-x $s
shot 0 1 "GPU_OFFLOAD=0 renders here" GPU_OFFLOAD=0 -- game-x $s
shot 0 1 "env GPU_OFFLOAD=0 in the command" -- game-x env GPU_OFFLOAD=0 $s
shot 0 1 "visual_check goldens stay local" -- game-x tools/visual_check.sh
printf '#!/bin/sh\nexit 79\n' >"$tmp/hook"; chmod +x "$tmp/hook"
( cd "$tmp/game-x" && env -u HEAVY_HELD -u GPU_OFFLOAD HEAVY_OFFLOAD="$tmp/hook" HEAVY_DIR="$tmp/h" timeout 30 "$here/tools/heavy" -- $s >"$tmp/out" 2>&1 ); rc=$?
if [[ $rc == 75 ]] && ! grep -qx rendered "$tmp/out"; then echo "ok   heavy: 79 becomes 75, nothing queued"; else echo "FAIL heavy rc $rc: $(cat "$tmp/out")"; fail=$((fail+1)); fi
[[ $fail == 0 ]] && echo "all passed" || { echo "$fail failed"; exit 1; }
