#!/usr/bin/env bash
# heavy's build slots by utilisation: extra slots open while memory, load and pressure allow it and only then; a long
# job never takes build.1; a job the offload boxes can run stands behind the local-only ones; perf_budget.sh runs in the
# perf lane; the release lane exists. Fake jobs (sleep, touch), a temp HEAVY_DIR, a fake cgroup (HEAVY_CGROUP) and a fake
# /proc (HEAVY_PROC) fix the measurements. HEAVY_JOB_MAX_GB=0 skips the systemd scope. Nothing real is queued.
# HEAVY_BIN runs the same cases against another copy.
set -u
bin_override=${HEAVY_BIN:-}
for v in $(compgen -e | grep -E '^(HEAVY_|GPU_)'); do unset "$v"; done
here=$(cd "$(dirname "$0")/.." && pwd)
src=${bin_override:-$here/tools/heavy}
tmp=$(mktemp -d); pids=()
trap 'for p in "${pids[@]}"; do kill "$p" 2>/dev/null; done; wait 2>/dev/null; rm -rf "$tmp"' EXIT
mkdir -p "$tmp/cg" "$tmp/bin" "$tmp/proc/pressure" "$tmp/tools"
printf '#!/bin/sh\nexit 1\n' > "$tmp/bin/sudo"
printf '#!/bin/sh\nexec sleep "$1"\n' > "$tmp/tools/perf_budget.sh"
# Fake offload: never takes a job; can run (eligible) only `sh -c ...` jobs.
printf '#!/bin/sh\n[ "$1" = eligible ] && [ "$2" = sh ] && exit 0\nexit 75\n' > "$tmp/off"
chmod +x "$tmp/bin/sudo" "$tmp/tools/perf_budget.sh" "$tmp/off"
echo 0 > "$tmp/cg/memory.swap.current"; printf 'inactive_file 0\nactive_file 0\nslab_reclaimable 0\n' > "$tmp/cg/memory.stat"
echo 1048576 > "$tmp/cg/memory.current"
hw() { # free GB, load, CPU pressure, memory pressure
	echo $(( $1 * 1073741824 + 1048576 )) > "$tmp/cg/memory.max"; echo "$2 1.00 1.00 1/100 1" > "$tmp/proc/loadavg"
	echo "some avg10=$3 avg60=0 avg300=0 total=0" > "$tmp/proc/pressure/cpu"
	echo "some avg10=$4 avg60=0 avg300=0 total=0" > "$tmp/proc/pressure/memory"
}
case_dir() { for p in "${pids[@]}"; do kill "$p" 2>/dev/null; done; pids=(); D=$(mktemp -d "$tmp/d.XXXXXX")/dir; mkdir "$D"; }
heavy() { # "ENV=.. ENV=.." maxwait heavy-args...
	local e=$1 w=$2; shift 2
	( cd "$tmp" && exec env HEAVY_DIR=$D HEAVY_CGROUP=$tmp/cg HEAVY_PROC=$tmp/proc HEAVY_JOB_MAX_GB=0 HEAVY_JOB_CPUS=1 HEAVY_NEED_CHECK=0 \
	  HEAVY_OFFLOAD= HEAVY_SLOTS_BUILD=1 HEAVY_MIN_AVAIL_GB=1 HEAVY_JOB_HEADROOM_GB=1 HEAVY_EXTRA_EVERY=0 HEAVY_GPU_LOCK=none HEAVY_OFFLOAD_EVERY=1 \
	  HEAVY_MAX_WAIT=$w PATH="$tmp/bin:$PATH" $e timeout 120 "$src" "$@" >>"$D/out" 2>&1 )
}
bg() { heavy "$@" & pids+=($!); }
held() { # slot: wait up to 15 s until it is held
	for _ in $(seq 75); do [ -s "$D/$1.who" ] && return 0; sleep 0.2; done; return 1; }
queued() { for _ in $(seq 75); do [ "$(ls "$D"/queue.* 2>/dev/null | wc -l)" -ge "$1" ] && return 0; sleep 0.2; done; return 1; }
fail=0 n=0
ck() { n=$((n+1)); if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: got '$2', want '$3'"; sed 's/^/    /' "$D/out" 2>/dev/null | tail -8; fail=$((fail+1)); fi; }
# blocked/runs: with build.1 held, what does a 1 GB job with 5 s of patience do?
second() { local rc; heavy "${1:-A=1}" 5 -- touch "$D/ran"; rc=$?; [ -e "$D/ran" ] && echo ran || echo "waited $rc"; }

hw 16 0.50 0 0
case_dir; bg A=1 30 -- sleep 100; held build.1
ck "idle hardware: a second job starts in an extra slot" "$(second)" ran
rm -f "$D/ran"; ck "HEAVY_SLOTS_BUILD_MAX=1: the fixed count, as before" "$(second HEAVY_SLOTS_BUILD_MAX=1)" "waited 124"
hw 16 9999.00 0 0;  ck "load above the CPUs: no extra slot" "$(second)" "waited 124"
hw 16 0.50 80 0;    ck "CPU pressure: no extra slot" "$(second)" "waited 124"
hw 16 0.50 0 40;    ck "memory pressure: no extra slot" "$(second)" "waited 124"
rm -f "$tmp/proc/loadavg"; ck "load unreadable: no extra slot" "$(second)" "waited 124"
# Slot 1's job may still grow by 1 GB; the new one counts as 2.5 GB, plus 1 GB headroom: 4.5 GB.
hw 4 0.50 0 0;      ck "4 GB free: no extra slot (needs 4.5 GB with the running job's growth)" "$(second)" "waited 124"
hw 5 0.50 0 0;      ck "5 GB free: extra slot" "$(second)" ran
rm -f "$D/ran"; touch "$D/extra.stamp"
ck "one extra start per HEAVY_EXTRA_EVERY" "$(second HEAVY_EXTRA_EVERY=60)" "waited 124"

# A burst at 9 GB: build.1 (1 GB need) + extras of 1 GB while free less all growth stays >= 3.5 GB: at most 5 extras.
hw 9 0.50 0 0; case_dir
for _ in 1 2 3 4 5 6 7 8 9 10; do bg HEAVY_SLOTS_BUILD_MAX=10 40 -- sleep 40; done
for _ in $(seq 100); do [ "$(cat "$D"/build.*.who 2>/dev/null | wc -l)" -ge 6 ] && break; sleep 0.3; done; sleep 7
ck "burst of 10 with 9 GB free: 6 run, the rest wait" "$(cat "$D"/build.*.who | wc -l)" 6

# The memory an extra job still grows by is not given to a job in the first slot.
hw 16 0.50 0 0; case_dir; bg A=1 30 -- sleep 40; held build.1; bg HEAVY_MIN_AVAIL_GB=6 30 -- sleep 40; held build.2
hw 8 0.50 0 0
heavy HEAVY_MIN_AVAIL_GB=3 5 --lane check -- touch "$D/chk"; ck "8 GB free, extra job may take 6: a 3 GB check job waits" "$([ -e "$D/chk" ] && echo ran || echo waited)" waited
heavy HEAVY_MIN_AVAIL_GB=1 5 --lane check -- touch "$D/chk"; ck "and a 1 GB check job runs" "$([ -e "$D/chk" ] && echo ran || echo waited)" ran

# Long jobs.
hw 16 0.50 0 0; case_dir; bg HEAVY_JOB_MAX_MIN=150 30 -- sleep 40; held build.2
ck "a 150 min job takes an extra slot, not build.1" "$([ -s "$D/build.1.who" ] && echo 1)$([ -s "$D/build.2.who" ] && echo 2)" 2
hw 2 9999.00 0 0;  ck "a short job starts in build.1 beside it on a busy VM" "$(second)" ran
case_dir; bg HEAVY_JOB_MAX_MIN=0 30 -- sleep 40; queued 1; sleep 4
ck "busy VM: an uncapped job waits and leaves build.1 free" "$(second)" ran
case_dir; heavy "HEAVY_JOB_MAX_MIN=150 HEAVY_SLOTS_BUILD_MAX=1" 5 -- touch "$D/ran"
ck "only one slot at all: the long job uses it" "$([ -e "$D/ran" ] && echo ran)" ran

# Jobs the boxes can run (fake: sh) stand behind local-only ones, for HEAVY_BOX_PREFER_S.
order() { # env: build.1 busy for 12 s, then a box job queues, then a local-only one; print the order they ran in
	case_dir; bg HEAVY_SLOTS_BUILD_MAX=1 30 -- sleep 12; held build.1
	bg "HEAVY_SLOTS_BUILD_MAX=1 HEAVY_OFFLOAD=$tmp/off $1" 50 -- sh -c "echo box >> $D/log; sleep 1"; queued 1; sleep 1
	bg "HEAVY_SLOTS_BUILD_MAX=1 HEAVY_OFFLOAD=$tmp/off $1" 50 -- cp /dev/null "$D/local"
	for _ in $(seq 200); do [ -e "$D/local" ] && [ -e "$D/log" ] && break; sleep 0.2; done
	[ "$D/local" -ot "$D/log" ] && echo local-first || echo box-first; }
ck "a local-only job goes before an older box job" "$(order A=1)" local-first
ck "HEAVY_BOX_PREFER_S over: plain FIFO again" "$(order HEAVY_BOX_PREFER_S=0)" box-first
case_dir; bg A=1 30 -- sleep 100; held build.1
heavy "HEAVY_OFFLOAD=$tmp/off" 5 -- sh -c "touch $D/ran"; ck "a young box job stays out of the extra slots" "$([ -e "$D/ran" ] && echo ran || echo waited)" waited

# Lanes.
case_dir; bg A=1 30 -- tools/perf_budget.sh 40; held perf.1
ck "tools/perf_budget.sh runs in the perf lane" "$([ -s "$D/perf.1.who" ] && echo perf)" perf
heavy A=1 5 --lane release -- touch "$D/rel"; ck "--lane release" "$([ -e "$D/rel" ] && echo ran)" ran
# Another user's queue on the VM (heavy-other beside HEAVY_DIR) counts too.
case_dir; mv "$D" "${D%/dir}/heavy-a"; D=${D%/dir}/heavy-a; bg HEAVY_MIN_AVAIL_GB=6 30 -- sleep 40; held build.1
A=$D; D=${D%/heavy-a}/heavy-b; mkdir "$D"; hw 16 0.50 0 0; bg A=1 30 -- sleep 40; held build.1
hw 9 0.50 0 0; ck "another user's job may still take 6 of 9 GB: no extra slot" "$(second)" "waited 124"
out=$(heavy A=1 5 --status; tail -3 "$D/out"); ck "--status says why" "$(grep -c 'Extra build slots by utilisation, 2-.*: .*MB free after' <<<"$out")" 1

if [ "$fail" = 0 ]; then echo "PASS heavy utilisation: $n of $n checks"; exit 0; fi
echo "FAIL heavy utilisation: $fail of $n checks failed"; exit 1
