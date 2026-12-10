#!/usr/bin/env bash
# util_sample.sh (2026-12-10, nightly gpu-adaptive-admission-1): one utilisation row per minute on a suite box (cron,
# installed by `gpu.sh util-install`). gpu.sh's adaptive admission reads the newest row for the CPU % (load1 lags a
# burst of starts; the CPU % over the last minute does not), and `gpu.sh util-summary` turns a day of rows into the
# per-box averages and p95 that go on Nightly.
#
# ~/gpu/util.tsv, tab separated, no header:
#   epoch host threads load1 cpu_pct mem_total_gb mem_avail_gb gpu_pct vram_used_mb vram_total_mb suites excl
# cpu_pct is the busy share of all CPUs since the previous run (state in ~/gpu/util.stat); gpu_pct/vram are "-" without
# nvidia-smi (ph); suites = suite slot locks held now; excl = 1 while an exclusive GPU job holds ~/gpu/.lock.
# The file rolls to util.tsv.1 past UTIL_MAX_ROWS (default 20160 = 14 days of minutes). UTIL_DIR overrides ~/gpu (tests).
set -u
d=${UTIL_DIR:-$HOME/gpu}
mkdir -p "$d" || exit 1
out=$d/util.tsv
now=$(date +%s)
thr=$(nproc 2>/dev/null || echo 0)
read -r load1 _ < /proc/loadavg
# /proc/stat cpu line: user nice system idle iowait irq softirq steal ...; busy = total - idle - iowait.
read -r _ u n s i w q sq st _ < <(grep '^cpu ' /proc/stat)
tot=$((u + n + s + i + w + q + sq + st)) idle=$((i + w))
cpu=-
if read -r ptot pidle 2>/dev/null < "$d/util.stat" && (( tot > ptot )); then
	cpu=$(( (100 * ((tot - ptot) - (idle - pidle))) / (tot - ptot) ))
fi
echo "$tot $idle" > "$d/util.stat"
read -r mt ma < <(awk '/^MemTotal/ {t = $2} /^MemAvailable/ {a = $2} END {printf "%.1f %.1f\n", t / 1048576, a / 1048576}' /proc/meminfo)
gpu=- vu=- vt=-
if command -v nvidia-smi >/dev/null 2>&1; then
	IFS=', ' read -r g1 v1 v2 < <(timeout 10 nvidia-smi --query-gpu=utilization.gpu,memory.used,memory.total --format=csv,noheader,nounits 2>/dev/null | head -1)
	[[ ${g1:-} =~ ^[0-9]+$ ]] && gpu=$g1 vu=$v1 vt=$v2
fi
suites=0
for f in "$d"/suite.*.lock; do [ -e "$f" ] || continue; flock -n "$f" true 2>/dev/null || suites=$((suites + 1)); done
excl=0
[ -e "$d/.lock" ] && ! flock -n -s "$d/.lock" true 2>/dev/null && excl=1
printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$now" "$(hostname -s)" "$thr" "$load1" "$cpu" "$mt" "$ma" "$gpu" "$vu" "$vt" "$suites" "$excl" >> "$out"
if [ "$(wc -l < "$out")" -gt "${UTIL_MAX_ROWS:-20160}" ]; then mv -f "$out" "$out.1"; fi
exit 0
