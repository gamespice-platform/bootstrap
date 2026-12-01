#!/usr/bin/env bash
# gpu_queue.sh and the capture-priority filter in gpu.sh (offer_boxes). No box, no ssh.
set -u
here=$(cd "$(dirname "$0")" && pwd)
q=$here/../tools/gpu_queue.sh
fail=0
ok() { echo "ok   $1"; }
bad() { echo "FAIL $1"; fail=1; }
bash -n "$q" && ok "gpu_queue.sh parses" || bad "gpu_queue.sh parses"

d=$(mktemp -d); trap 'rm -rf "$d"' EXIT
export GPU_SHOT_WAIT_DIR=$d GPU_QUEUE_USER=$(id -un)

out=$(bash "$q" summary) && [[ $out == "heavy jobs:"* ]] && ok "summary runs" || bad "summary runs: $out"
[[ $out == *"captures: "* ]] && ok "summary has captures line" || bad "captures line"

# a live waiter marker is counted, a dead pid's marker is not
sleep 30 & live=$!
echo "$(( $(date +%s) - 2000 )) projA" >"$d/gpu-shot-wait.$live"
echo "$(( $(date +%s) - 5000 )) projB" >"$d/gpu-shot-wait.999999"
out=$(bash "$q" summary)
[[ $out == *"1 waiting for a GPU box"* ]] && ok "live marker counted, dead one ignored" || bad "marker count: $out"
GPU_QUEUE_NIGHTLY=0 GPU_WAIT_ALERT_S=900 bash "$q" check >"$d/o" 2>&1; rc=$?
[[ $rc == 1 && $(grep -c 'FLAG gpu-queue: a capture (projA)' "$d/o") == 1 ]] && ok "check flags a capture over the threshold" || bad "check flag rc=$rc: $(cat "$d/o")"
GPU_QUEUE_NIGHTLY=0 GPU_WAIT_ALERT_S=0 bash "$q" check >"$d/o" 2>&1; rc=$?
[[ $rc == 0 ]] && ok "GPU_WAIT_ALERT_S=0 disables the alert" || bad "alert 0 rc=$rc"
GPU_QUEUE_NIGHTLY=0 GPU_WAIT_ALERT_S=9999 bash "$q" check >"$d/o" 2>&1; rc=$?
[[ $rc == 0 ]] && ok "a wait under the threshold is healthy" || bad "under threshold rc=$rc"
kill "$live" 2>/dev/null

# gpu.sh: shot_waiting + offer_boxes drop the GPU boxes while a capture waits
src=$here/../tools/gpu.sh
grep -q '^shot_waiting()' "$src" && grep -q 'GPU_SHOT_PRIORITY' "$src" && ok "gpu.sh has the capture priority" || bad "gpu.sh capture priority missing"
bash -n "$src" && ok "gpu.sh parses" || bad "gpu.sh parses"
exit $fail
