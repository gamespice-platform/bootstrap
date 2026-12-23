#!/usr/bin/env bash
# gpu.sh shot stays queued while a box is only busy, says why, and is refused only for a reason that needs somebody or at
# GPU_SHOT_QUEUE_S (2026-12-23: renders refused after 90 s while both boxes' slots were held by importing captures). No box, no ssh.
set -u
root=$(cd "$(dirname "$0")/.." && pwd); src=$root/tools/gpu.sh
fail=0
ck() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; fail=$((fail+1)); fi; }
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
fns=$(sed -n '/^shot_refused() {$/,/^}$/p;/^shot_mark() {$/,/^}$/p;/^shot_on() {$/,/^}$/p;/^shot_waiting() {$/,/^}$/p;/^shot_cmd() {$/,/^}$/p;/^shot_cut_short() {$/,/^}$/p' "$src"; grep -E '^(shot_unmark|wait_note)\(\)' "$src")
# run <replies, |-separated; the last repeats; "-" = no answer> [VAR=value...]: a clock that only `sleep` moves. Prints rc and the
# seconds waited; the messages are in $tmp/err, the queue seen at each wait in $tmp/seen.
run() {
	local replies=$1; shift
	rm -rf "$tmp/w"; mkdir -p "$tmp/w" "$tmp/h" "$tmp/p"; : >"$tmp/p/project.godot"; : >"$tmp/seen"; echo 0 >"$tmp/n"; echo 1000000 >"$tmp/clock"
	env REPLIES="$replies" T="$tmp" Q="$root/tools/gpu_queue.sh" HEAVY_DIR="$tmp/h" SHOT_WAIT_DIR="$tmp/w" GPU_SHOT_GATE_AFTER_S=0 "$@" timeout 100 bash -c "$fns"'
		BOX=box BOX_DESC=box DESKTOP_GUARD=0 GUARD_FN= REMOTE_SHOT= HOST=h RSH=ssh SSHQ=(probe) SSH=(true) ROOT=$T SHOT_DIR=$T/p UW_ENV=() UW_REST=(godot)
		probe() { local n k r; n=$(( $(cat "$T/n") + 1 )); echo $n >"$T/n"; k=$(tr -dc "|" <<<"$REPLIES" | wc -c); (( n <= k + 1 )) || n=$((k + 1)); r=$(cut -d"|" -f$n <<<"$REPLIES"); [[ $r == - ]] || echo "$r"; }
		date() { if [[ $* == +%s ]]; then cat "$T/clock"; else command date "$@"; fi; }
		sleep() { [[ -z ${KILL_AT:-} ]] || { kill -TERM $$; command sleep 5; }; [[ -s $T/seen ]] || { ls "$SHOT_WAIT_DIR"; shot_waiting && echo gated; GPU_SHOT_WAIT_DIR=$SHOT_WAIT_DIR bash "$Q" summary | grep captures; } >"$T/seen"; echo $(( $(cat "$T/clock") + $1 )) >"$T/clock"; }
		proj_name() { echo p; }; unwrap() { :; }; set_box() { :; }; box_down() { return 1; }; down_file() { echo "$T/down"; }
		mark_down() { :; }; llvmpipe_ok() { return 1; }; die() { echo "$*" >&2; exit 1; }
		link_dirs() { :; }; sync_loopsafe() { ls "$SHOT_WAIT_DIR" >"$T/taken"; [[ -n ${BOX_SAYS:-} ]] || exit 0; }
		boxrun() { printf "%b" "$BOX_SAYS"; [[ -z ${KILL_BOX:-} ]] || { command sleep 1; kill -TERM $$; command sleep 3; }; }
		[[ -z ${BOX_SAYS:-} ]] || { SSH=(boxrun); PULL_RS=(); SSHQ=(askbox); askbox() { [[ $1 == cat* ]] || probe; }; rsync() { :; }; }
		GPU_SHOT_BOXES=box shot_cmd --route p godot' >/dev/null 2>"$tmp/err"
	echo "rc $? after $(( $(cat "$tmp/clock") - 1000000 )) s"
}
S="BUSY both shot slots: a (import, 200 s), b (render, 9 s)"
r=$(run "$S|$S|$S|$S|$S|$S|$S|$S|$S|$S|$S|$S|$S|$S|$S|OK")
ck "busy slots keep a capture queued past GPU_SHOT_WAIT until a box takes it ($r)" '[ "$r" = "rc 0 after 150 s" ]'
ck "it says that it is queued and who holds the slots" 'grep -q "p is queued for a GPU box .*box: both shot slots: a (import, 200 s), b (render" "$tmp/err"'
ck "it says so once, not every round" '[ "$(grep -c "is queued" "$tmp/err")" = 1 ]'
ck "gpu.sh queue counts it as waiting" 'grep -q "1 waiting for a GPU box" "$tmp/seen"'
ck "waiting for a slot does not hold suites off" '! grep -q gated "$tmp/seen"'
ck "once taken it no longer counts as queued" '! grep -q gpu-shot-queue "$tmp/taken"'
r=$(run "BUSY planned for a GPU job" GPU_SHOT_QUEUE_S=300)
ck "the queue ends at GPU_SHOT_QUEUE_S plus the grace ($r)" '[[ $r == "rc 79 after 3"[0-9]"0 s" ]]'
ck "the refusal names the box and its reason" 'grep -q "REFUSED p: .*(box: planned for a GPU job)" "$tmp/err"'
ck "no queue file is left behind" '[ -z "$(ls "$tmp/w" | grep -E "gpu-shot-(queue|why|wait)")" ]'
r=$(run "BUSY somebody is using it")
ck "a person at the box is still refused after GPU_SHOT_WAIT ($r)" '[ "$r" = "rc 79 after 90 s" ]'
r=$(run "BUSY only 3G disk free")
ck "so is a full disk ($r), with the reason" '[ "$r" = "rc 79 after 90 s" ] && grep -q "REFUSED p: .*only 3G disk free" "$tmp/err"'
r=$(run "-")
ck "a box that never answers is given up at once ($r)" '[ "$r" = "rc 79 after 0 s" ]'
r=$(run "$S|-|OK")
ck "one missed answer does not end the wait ($r)" '[ "$r" = "rc 0 after 20 s" ]'

r=$(run "$S" KILL_AT=1)
ck "a caller's timeout under the queue wait is not silent ($r)" '[[ $r == "rc 143 "* ]] && grep -q "STOPPED p after 0 s in the GPU queue: nothing was rendered" "$tmp/err"'
r=$(run OK BOX_SAYS='importing\n' KILL_BOX=1)
ck "nor is one while the box still imports or waits for a slot ($r)" '[[ $r == "rc 143 "* ]] && grep -q "STOPPED p after 0 s on the GPU box, before its render started" "$tmp/err"'
r=$(run OK BOX_SAYS='__GPU_SHOT_START\n' KILL_BOX=1)
ck "a kill during the render itself is not called a wait ($r)" '[[ $r == "rc 143 "* ]] && ! grep -q STOPPED "$tmp/err"'
r=$(run OK BOX_SAYS='importing\n__GPU_SHOT_RC=3\n')
ck "a tool's own failure is not called a kill ($r)" '[[ $r == "rc 3 "* ]] && ! grep -q STOPPED "$tmp/err"'
ck "nor does it leave a queue file" '[ -z "$(ls "$tmp/w" | grep -E "gpu-shot-(queue|taken)")" ]'
: >"$tmp/waits"; r=$(run "$S|$S|$S|OK" HEAVY_WAIT_FILE="$tmp/waits")
w=$(awk '$1=="B"{ if (d++==0) t=$2 } $1=="E"{ if (d>0 && --d==0) w+=$2-t } END{ print w+0, d+0 }' "$tmp/waits")
ck "the queue does not count against a heavy job's cap, and the wait is closed when taken ($r: $w)" '[ "$w" = "30 0" ]'
: >"$tmp/waits"; r=$(run "BUSY somebody is using it" HEAVY_WAIT_FILE="$tmp/waits")
ck "a refusal closes the wait too" '[ "$(tail -1 "$tmp/waits" | cut -c1)" = E ]'

# The box's side: the refusal names live slot holders and skips a record whose process is gone.
rem=$(sed -n "/^read -r -d '' REMOTE_SHOT/,/^EOF\$/p" "$src" | sed '1d;$d')
mkdir -p "$tmp/home/gpu"; ( cd "$tmp/home/gpu" && : >.gate && mkdir shot.ahead && : >shot.ahead/$$ && : >shot.ahead/$PPID && echo "$$ $(date +%s) fc render" >shot.1.who && echo "999999999 1 old render" >shot.2.who )
r=$(cd "$tmp/home/gpu" && flock shot.1.lock flock shot.2.lock env HOME="$tmp/home" bash -c 'person_here() { return 1; }; plan_fits() { :; }; plan_late() { return 1; }
'"$rem" _ probe p 0 1 60 godot 2>&1)
ck "the box names the live slot holder and its phase ($r)" '[[ $r == "BUSY both shot slots: fc (render, "*" s)" ]]'
exit $((fail>0))
