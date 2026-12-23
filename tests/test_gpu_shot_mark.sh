#!/usr/bin/env bash
# gpu.sh shot's waiter marker (2026-12-22): it keeps suites off the GPU boxes only while a GPU job keeps the capture out.
# A capture that is copying, rendering, or waiting for a shot slot leaves the boxes to the suites.
set -u
src=$(cd "$(dirname "$0")/.." && pwd)/tools/gpu.sh
fail=0
ck() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; fail=$((fail+1)); fi; }
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
fns=$(sed -n '/^shot_refused() {$/,/^}$/p;/^shot_mark() {$/,/^}$/p;/^shot_on() {$/,/^}$/p;/^shot_waiting() {$/,/^}$/p;/^shot_cut_short() {$/,/^}$/p;/^shot_cmd() {$/,/^}$/p' "$src"; grep '^shot_unmark()\|^wait_note()' "$src")
# run <reply the box gives each round, |-separated> <what to print at the first step after each probe>
run() {
	rm -rf "$tmp/w"; mkdir -p "$tmp/w" "$tmp/h" "$tmp/p"; : >"$tmp/p/project.godot"; : >"$tmp/seen"; echo 0 >"$tmp/n"
	REPLIES=$1 T=$tmp HEAVY_DIR=$tmp/h SHOT_WAIT_DIR=$tmp/w GPU_SHOT_WAIT=${2:-2} GPU_SHOT_GATE_AFTER_S=0 bash -c "$fns"'
		BOX=box BOX_DESC=box DESKTOP_GUARD=0 GUARD_FN= REMOTE_SHOT= HOST=h RSH=ssh SSHQ=(probe) SSH=(true) ROOT=$T SHOT_DIR=$T/p UW_ENV=() UW_REST=(godot)
		probe() { local n; n=$(( $(cat "$T/n") + 1 )); echo $n >"$T/n"; cut -d"|" -f$n <<<"$REPLIES"; }
		look() { if shot_waiting; then echo "$1 held" >>"$T/seen"; else echo "$1 open" >>"$T/seen"; fi; }
		proj_name() { echo p; }; unwrap() { :; }; set_box() { :; }; box_down() { return 1; }; down_file() { echo "$T/down"; }
		mark_down() { :; }; llvmpipe_ok() { return 1; }; die() { echo "$*" >&2; exit 1; }
		link_dirs() { :; }; sync_loopsafe() { look copy; exit 0; }; sleep() { look wait; }
		GPU_SHOT_BOXES=box shot_cmd p godot' >/dev/null 2>&1
	tr '\n' ' ' <"$tmp/seen"
}
r=$(run "OK")
ck "a capture that was taken does not hold suites off while it copies ($r)" '[ "$r" = "copy open " ]'
r=$(run "BUSY a GPU job is waiting|BUSY a GPU job is running|OK" 60)
ck "a GPU job in the way holds suites off until the box takes the capture ($r)" '[ "$r" = "wait held wait held copy open " ]'
r=$(run "BUSY both shot slots|OK" 60)
ck "waiting for a shot slot does not ($r)" '[ "$r" = "wait open copy open " ]'
ck "no marker is left behind" '[ -z "$(ls "$tmp/w" | grep gpu-shot-wait)" ]'
exit $((fail>0))
