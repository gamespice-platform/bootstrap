#!/usr/bin/env bash
#
# gpu_queue.sh -- what is queued behind heavy / gpu.sh on this VM, who is stuck, and who is an orphan.
#
#   gpu_queue.sh [summary]    depth and wait: heavy jobs (running on a box vs waiting), captures running or waiting,
#                             the oldest wait, duplicate groups, orphans. Read-only.
#   gpu_queue.sh reap [-n]    SIGTERM orphaned duplicates (an identical job in the same directory exists and no agent
#                             is above this one). With GPU_ORPHAN_REAP_S=N (default 0 = off) also any orphan older
#                             than N seconds. -n only prints. Never touches a job that has a live agent above it.
#   gpu_queue.sh check        for health checks / cron: FLAG lines and exit 1 when the oldest waiting job or capture
#                             has waited more than GPU_WAIT_ALERT_S seconds (default 900; 0 = disabled) or orphaned
#                             duplicates exist. With GPU_QUEUE_NIGHTLY=1 (default) the flag is also noted on the
#                             nightly item gpu-queue-starvation, at most every GPU_QUEUE_NOTE_EVERY_S (1800).
#
# Why (2026-11-30): ~160 `gpu.sh offer ...` processes looked like 160 queued GPU jobs. They were ~49 heavy jobs:
# `gpu.sh offer` is heavy's offload hook (it runs a suite on ph's CPUs), each job shows 2-3 processes, and most
# were running on ph. What starved were the captures (`gpu.sh shot`), which need the real GPU boxes that overflow
# suites also filled, while orphans of dead agents and agent retries kept duplicates alive. gpu.sh now holds the
# GPU boxes back from suites while a capture waits (marker files in GPU_SHOT_WAIT_DIR) and runs `reap` from
# `offer` at most every GPU_REAP_EVERY_S.
#
# It reads /proc: run as gamedev (`sudo -u gamedev gpu_queue.sh`) to see every agent's jobs.
# Env: GPU_QUEUE_USER (default gamedev), GPU_SHOT_WAIT_DIR (default /var/tmp/gpu-shot-wait).
set -u

USER_Q=${GPU_QUEUE_USER:-gamedev}
SHOT_WAIT_DIR=${GPU_SHOT_WAIT_DIR:-/var/tmp/gpu-shot-wait}
ALERT=${GPU_WAIT_ALERT_S:-900}
now=$(date +%s)
SELF=$(readlink -f "${BASH_SOURCE[0]}")

# One line per heavy job: pid, age s, state (box|wait), orphan (0|1), key (cwd|command), command.
# One ps snapshot (all users: the agent above a job may run as another user) and one awk pass (a process-per-job version took 15 s with 40 jobs).
collect() {
	local pid et state orph cmd cwd
	ps -eo pid=,ppid=,etimes=,comm=,user:20=,args= 2>/dev/null | awk -v uq="$USER_Q" '
		{ pid=$1; us[pid]=$5; pp[pid]=$2; et[pid]=$3; comm[pid]=$4; a=$0; sub(/^ *[0-9]+ +[0-9]+ +[0-9]+ +[^ ]+ +[^ ]+ +/, "", a); args[pid]=a }
		END {
			for (p in pp) {
				if (us[p]!=uq || args[p] !~ /^bash \/usr\/local\/bin\/heavy / || args[p] !~ / -- /) continue
				cmd=args[p]; sub(/^.* -- /, "", cmd)
				o=1; x=p
				for (i=0; i<12; i++) { x=pp[x]; if (x=="" || x==1) break; if (comm[x] ~ /^(claude|screen|tmux|sshd|node|code-)/) { o=0; break } }
				st="wait"
				for (c in pp) {
					if (args[c] !~ /ssh.*gpu-laptop|godot|Godot/) continue
					x=c
					for (i=0; i<8 && x!="" && x!=1; i++) { x=pp[x]; if (x==p) { st="box"; break } }
					if (st=="box") break
				}
				printf "%s\t%s\t%s\t%s\t%s\n", p, et[p], st, o, cmd
			}
		}' | while IFS=$'\t' read -r pid et state orph cmd; do
		cwd=$(readlink "/proc/$pid/cwd" 2>/dev/null || echo '?')
		printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$pid" "$et" "$state" "$orph" "$cwd|$cmd" "$cmd"
	done
}

# Capture waiters: marker gpu-shot-queue.<pid> (queued for any reason) or gpu-shot-wait.<pid> (a GPU job keeps it out, which also
# holds suites back) with "<epoch> <project>", live only while the pid exists. One line per capture.
shot_waiters() {
	local f p t pj
	for f in "$SHOT_WAIT_DIR"/gpu-shot-queue.* "$SHOT_WAIT_DIR"/gpu-shot-wait.*; do
		[[ -e $f ]] || continue
		p=${f##*.}
		[[ $f != */gpu-shot-wait.* || ! -e $SHOT_WAIT_DIR/gpu-shot-queue.$p ]] || continue
		[[ -d /proc/$p ]] || continue
		read -r t pj <"$f" 2>/dev/null || continue
		[[ $t =~ ^[0-9]+$ ]] && printf '%s\t%s\t%s\n' "$p" "$((now - t))" "$pj"
	done
}

shots_running() {
	local p pp
	for p in $(pgrep -u "$USER_Q" -f 'gpu.sh shot ' 2>/dev/null); do
		pp=$(awk '{print $4}' "/proc/$p/stat" 2>/dev/null)
		case $(ps -o args= -p "$pp" 2>/dev/null) in *"gpu.sh shot "*) continue ;; esac
		[[ -e $SHOT_WAIT_DIR/gpu-shot-queue.$p || -e $SHOT_WAIT_DIR/gpu-shot-wait.$p ]] || echo "$p"
	done
}

# Orphans whose key is shared with another job: "pid age".
orphan_dups() {
	awk -F'\t' '{ n[$5]++; l[NR]=$0 } END { for (i=1;i<=NR;i++) { split(l[i], f, "\t"); if (f[4]==1 && n[f[5]]>1 && f[5] !~ /^\?\|/) print f[1], f[2] } }' "$1"
}

jobs_file=$(mktemp); trap 'rm -f "$jobs_file"' EXIT
collect >"$jobs_file"

case ${1:-summary} in
	summary)
		total=$(wc -l <"$jobs_file")
		onbox=$(awk -F'\t' '$3=="box"' "$jobs_file" | wc -l)
		waiting=$(awk -F'\t' '$3=="wait"' "$jobs_file" | wc -l)
		orph=$(awk -F'\t' '$4==1' "$jobs_file" | wc -l)
		oldest=$(awk -F'\t' '$3=="wait" && $2>m {m=$2} END {print m+0}' "$jobs_file")
		dupgroups=$(awk -F'\t' '$5 !~ /^\?\|/ {n[$5]++} END {c=0; for (k in n) if (n[k]>1) c++; print c}' "$jobs_file")
		echo "heavy jobs: $total ($onbox running on a box or here, $waiting waiting; oldest wait ${oldest}s)"
		echo "no agent process above them (agent gone, or a background job of a live one): $orph; identical-job groups: $dupgroups"
		sw=$(shot_waiters)
		echo "captures: $(shots_running | grep -c .) running, $(printf '%s' "$sw" | grep -c .) waiting for a GPU box (oldest $(printf '%s\n' "$sw" | awk -F'\t' '$2>m {m=$2} END {print m+0}')s)"
		if [[ $dupgroups -gt 0 ]]; then
			echo "duplicates:"
			awk -F'\t' '$5 !~ /^\?\|/ {n[$5]++; a[$5]=a[$5] " " $1 "(" $2 "s" ($4==1?",orphan":"") ")"; c[$5]=$6}
				END {for (k in n) if (n[k]>1) printf "  %dx %s ->%s\n", n[k], substr(c[k],1,90), a[k]}' "$jobs_file" | sort -rn | head -15
		fi
		;;
	reap)
		dry=0; [[ ${2:-} == -n ]] && dry=1
		limit=${GPU_ORPHAN_REAP_S:-0}
		killed=0
		while read -r p age; do
			[[ -n $p ]] || continue
			echo "gpu_queue: orphaned duplicate pid $p (${age}s old)"
			[[ $dry == 1 ]] || { kill -TERM "$p" 2>/dev/null && killed=$((killed + 1)); }
		done < <(orphan_dups "$jobs_file")
		if (( limit > 0 )); then
			while IFS=$'\t' read -r p et _ o _; do
				[[ $o == 1 && $et -gt $limit ]] || continue
				echo "gpu_queue: orphan pid $p (${et}s old, over GPU_ORPHAN_REAP_S=$limit)"
				[[ $dry == 1 ]] || { kill -TERM "$p" 2>/dev/null && killed=$((killed + 1)); }
			done <"$jobs_file"
		fi
		echo "gpu_queue: reaped $killed"
		;;
	check)
		flags=()
		if (( ALERT > 0 )); then
			oldest=$(awk -F'\t' '$3=="wait" && $2>m {m=$2} END {print m+0}' "$jobs_file")
			(( oldest > ALERT )) && flags+=("FLAG gpu-queue: a heavy job has waited ${oldest}s for a slot (alert at ${ALERT}s)")
			so=$(shot_waiters | awk -F'\t' '$2>m {m=$2; p=$3} END {print m+0, p}')
			(( ${so%% *} > ALERT )) && flags+=("FLAG gpu-queue: a capture (${so#* }) has waited ${so%% *}s for a GPU box (alert at ${ALERT}s)")
		fi
		od=$(orphan_dups "$jobs_file" | wc -l)
		(( od > 0 )) && flags+=("FLAG gpu-queue: $od orphaned duplicate job(s) running (gpu_queue.sh reap)")
		if [[ ${#flags[@]} == 0 ]]; then echo "ok: gpu queue healthy ($(bash "$SELF" summary | head -1))"; exit 0; fi
		printf '%s\n' "${flags[@]}"
		bash "$SELF" summary
		if [[ ${GPU_QUEUE_NIGHTLY:-1} == 1 ]] && command -v nightly >/dev/null; then
			stamp=${GPU_QUEUE_NOTE_STAMP:-/var/tmp/gpu-queue-note.stamp}
			if [[ ! -e $stamp ]] || (( now - $(stat -c %Y "$stamp") >= ${GPU_QUEUE_NOTE_EVERY_S:-1800} )); then
				{ printf '%s\n' "${flags[@]}"; bash "$SELF" summary; } | nightly note gpu-queue-starvation >/dev/null 2>&1 && touch "$stamp" 2>/dev/null
			fi
		fi
		exit 1
		;;
	*) sed -n '3,/^set -u/p' "$SELF" | sed '$d;s/^# \{0,1\}//'; exit 2 ;;
esac
