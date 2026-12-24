#!/usr/bin/env bash
# gpu.sh's stall_watch (2026-12-24): a job that uses no CPU and writes nothing for GPU_STALL_S is ended with the reason; one
# that uses CPU, prints, or writes its log goes on. systemctl and the cgroup's cpu.stat are stand-ins.
set -u
src=$(cd "$(dirname "$0")/.." && pwd)/tools/gpu.sh
t=$(mktemp -d); trap 'rm -rf "$t"' EXIT
fail=0
sed -n '/^job_flood() {/,/^}/p; /^stall_watch() {/,/^}/p' "$src" | sed "s#/sys/fs/cgroup#$t/cg#" > "$t/fn"
grep -q "$t/cg" "$t/fn" || { echo "FAIL could not cut stall_watch out of $src"; exit 1; }
# run <GPU_STALL_S> <what the job does each 0.5 s>: 7 s of it; prints "ended: <reason>" or "alive".
run() {
	rm -rf "$t/ws"; mkdir -p "$t/cg/job" "$t/ws/.godot/test-logs"; echo "usage_usec 5000000" > "$t/cg/job/cpu.stat"
	( cd "$t/ws" && unit=u flood=$t/flood oseen=$t/seen GPU_STALL_S=$1 GPU_STALL_POLL_S=1; rm -f "$flood"; : > "$oseen"; f= itl= us=5000000
	systemctl() { [ "$2" != show ] || echo /job; }
	. "$t/fn"; stall_watch
	for _ in $(seq 14); do sleep 0.5; eval "$2"; done
	kill "$sw" 2>/dev/null; [ -s "$flood" ] && echo "ended: $(cat "$flood")" || echo alive )
}
expect() { if [[ $3 == *"$2"* ]]; then echo "ok   $1"; else echo "FAIL $1: want [$2] got [$3]"; fail=1; fi; }
expect "a hung job is ended, with the reason" "ended: gpu.sh: this job hung" "$(run 3 :)"
expect "a job at 3% CPU goes on" alive "$(run 3 'us=$((us + 15000)); echo "usage_usec $us" > "$t/cg/job/cpu.stat.n"; mv "$t/cg/job/cpu.stat.n" "$t/cg/job/cpu.stat"')"
expect "a job that prints goes on" alive "$(run 3 ': > "$oseen"')"
expect "a job that writes its log goes on" alive "$(run 3 'echo x >> .godot/test-logs/a.log')"
expect "GPU_STALL_S=0 never ends one" alive "$(run 0 :)"
exit $fail
