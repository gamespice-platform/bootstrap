#!/usr/bin/env bash
# heavy's wall-clock cap does not count waits that gpu.sh reports through HEAVY_WAIT_FILE (2026-12-01): a job that waited longer
# than the cap for a lock still finishes; one that works past the cap is still stopped (rc 124); an open wait is bounded by
# HEAVY_WAIT_MAX_MIN. HEAVY_CAP_UNIT_S=1 makes a "minute" one second. Also gpu.sh's ssh_waiting bracket (fake ssh).
set -u
for v in $(compgen -e | grep -E '^(HEAVY_|GPU_)'); do unset "$v"; done
here=$(cd "$(dirname "$0")/.." && pwd)
src=$here/tools/heavy
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/dir" "$tmp/cg" "$tmp/bin" "$tmp/proj"
printf '#!/bin/sh\nexit 1\n' > "$tmp/bin/sudo"; chmod +x "$tmp/bin/sudo"
echo 0 > "$tmp/cg/memory.swap.current"; printf 'inactive_file 0\nactive_file 0\nslab_reclaimable 0\n' > "$tmp/cg/memory.stat"
echo $(( (1024 + 1024) * 1048576 )) > "$tmp/cg/memory.max"; echo 1073741824 > "$tmp/cg/memory.current"
fail=0 n=0
# run CAP WAITMAX script...: prints heavy's exit code; stderr in $tmp/out
run() {
	local cap=$1 wm=$2; shift 2
	( cd "$tmp/proj" && PATH="$tmp/bin:$PATH" HEAVY_DIR=$tmp/dir HEAVY_CGROUP=$tmp/cg HEAVY_JOB_MAX_GB=0 HEAVY_JOB_CPUS=1 \
	  HEAVY_OFFLOAD= GPU_OFFLOAD=0 HEAVY_SLOTS_BUILD=4 HEAVY_SLOTS_CHECK=4 HEAVY_MIN_AVAIL_GB=1 HEAVY_MAX_WAIT=20 \
	  HEAVY_CAP_UNIT_S=1 HEAVY_JOB_MAX_MIN=$cap HEAVY_WAIT_MAX_MIN=$wm HEAVY_GPU_LOCK=none \
	  timeout 60 "$src" -- "$@" >"$tmp/out" 2>&1 ); echo $?
}
check() { n=$((n+1)); if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: got $3 want $2"; sed 's/^/    /' "$tmp/out" | head -5; fail=1; fi; }
W='n() { date +%s; }'
# 1. waits 5 s inside a 3 s cap, works 1 s: finishes.
check "a 5 s wait does not count against a 3 s cap" 0 "$(run 3 30 bash -c "$W; echo B \$(n) >> \$HEAVY_WAIT_FILE; sleep 5; echo E \$(n) >> \$HEAVY_WAIT_FILE; sleep 1")"
# 2. no waits, 8 s of work, 3 s cap: stopped with the old message.
check "8 s of work past a 3 s cap is stopped (124)" 124 "$(run 3 30 sleep 8)"
grep -q 'stopped after 3 min' "$tmp/out"; check "the stop message is still printed" 0 $?
# 3. 2 s wait then 6 s of work: 6 > 3, stopped.
check "work past the cap after a wait is stopped (124)" 124 "$(run 3 30 bash -c "$W; echo B \$(n) >> \$HEAVY_WAIT_FILE; sleep 2; echo E \$(n) >> \$HEAVY_WAIT_FILE; sleep 8")"
# 4. a wait that never ends: bounded by cap + wait max (3 + 2 = 5 s), well before the 12 s the job sleeps.
t0=$(date +%s); rc=$(run 3 2 bash -c "$W; echo B \$(n) >> \$HEAVY_WAIT_FILE; sleep 12"); took=$(( $(date +%s) - t0 ))
check "an open wait is cut off by the backstop (124)" 124 "$rc"
check "the backstop fired before the job's 12 s" 0 "$([ "$took" -lt 11 ]; echo $?)"
# 5. an open wait inside the cap + wait max is not counted either.
check "a 4 s open wait that ends is not counted" 0 "$(run 3 30 bash -c "$W; echo B \$(n) >> \$HEAVY_WAIT_FILE; sleep 4; echo E \$(n) >> \$HEAVY_WAIT_FILE")"
# 6. cap 0 disables everything.
check "cap 0: no limit" 0 "$(run 0 30 sleep 4)"
# 7. the wait file is gone afterwards.
check "no wait file left behind" 0 "$(ls "$tmp/dir" | grep -c '^wait\.' | sed 's/^[1-9].*/1/')"

# gpu.sh's ssh_waiting with a fake ssh: held marker after 2 s, then output and exit 7.
{ sed -n '/^wait_note()/p' "$here/tools/gpu.sh"; sed -n '/^LOCK_HELD_MARK=/,/^}/p' "$here/tools/gpu.sh"; } > "$tmp/fn.sh"
cat > "$tmp/fakessh" <<'EOS'
#!/bin/sh
case "$1" in *gpu-lock-held*) sleep 2; echo "@@gpu-lock-held@@" >&2; sleep 1;; esac
echo out; echo err >&2; exit 7
EOS
chmod +x "$tmp/fakessh"
sw() { ( . "$tmp/fn.sh"; SSH=("$tmp/fakessh"); ssh_waiting "flock x bash -lc " "echo hi" ) >"$tmp/so" 2>"$tmp/se"; echo $?; }
: > "$tmp/wf"
rc=$(HEAVY_WAIT_FILE=$tmp/wf sw)
check "ssh_waiting keeps ssh's exit status" 7 "$rc"
check "ssh_waiting passes stdout" out "$(cat "$tmp/so")"
check "ssh_waiting drops the marker, keeps other stderr" err "$(cat "$tmp/se")"
sleep 0.3
d=$(awk '$1=="B"{b=$2} $1=="E"{e=$2} END{print e-b}' "$tmp/wf")
check "the recorded wait is the 2 s before the lock was held" 1 "$([ "$d" -ge 1 ] && [ "$d" -le 3 ]; echo $((1 - $?)))"
check "one B and one E line" "B E" "$(cut -d' ' -f1 "$tmp/wf" | tr '\n' ' ' | sed 's/ $//')"
rc=$(unset HEAVY_WAIT_FILE; sw)
check "without HEAVY_WAIT_FILE it is a plain ssh" 7 "$rc"
check "and sends no marker command" out "$(cat "$tmp/so")"
if [ "$fail" = 0 ]; then echo "PASS heavy cap wait: $n of $n checks"; exit 0; fi
echo "FAIL heavy cap wait"; exit 1
