#!/usr/bin/env bash
#
# gpu_heal.sh -- repairs what stops ph, staging and staging02 from taking work. From cron, right after gpu_starve.sh
# (which only detects). Everything it ends or removes is logged with the reason in $HEAVY_DIR/heal.log.
#
#   bash gpu_heal.sh [-n]         one pass over the boxes and this VM; -n only prints what it would do
#   bash gpu_heal.sh --problems   what is still flagged after HEAL_PERSIST (3) passes; exit 1 when there is any (the
#                                 check-in agent's cue)
#
# A process is ended only on proof, seen in two passes in a row, by pid and start time, never by name:
#   over-limit    its own record (~/gpu/.jobs/<pid>) says it had to end HEAL_GRACE_S (300) ago: its `timeout` did not work
#   no-client     the ssh that started it is gone (no sshd above it): nobody gets its result, but it holds a seat
#   leaked-slot   its job ended over HEAL_LEAK_S (600) ago (empty suite.N.who), yet it still holds the suite.N.lock
# Long, quiet or slow is no proof: those stay a flag for the check-in agent.
# Files removed: records of dead pids, tickets nobody refreshed for 30 minutes (readers skip them after 3), an old closed
# mark; on this VM capture markers of dead pids and hv's guard logs that no process has open (HEAL_LOG_AGE_MIN, 60).
# Also: gpu_queue.sh reap (orphaned duplicates), and gpu.sh util-install on a box whose samples stopped.
# Env: GPU_SUITE_BOXES, HEAVY_DIR, GPU_SHOT_WAIT_DIR, HV_TMPDIR, GPU_KEY, HEAL_SSH (the ssh command; tests).
set -u
here=$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")
dir=${HEAVY_DIR:-/var/tmp/heavy}
log=$dir/heal.log count=$dir/heal.count state=$dir/starve.state
key=${GPU_KEY:-$HOME/.ssh/gpu-laptop}
dry=0
case ${1:-} in
	-n) dry=1 ;;
	--problems)
		[ -e "$count" ] || { echo "FLAG healer: it has never run ($count)"; exit 1; }
		age=$(($(date +%s) - $(stat -c %Y "$count")))
		[ "$age" -le 1800 ] || { echo "FLAG healer: its last pass was $((age / 60)) minutes ago; its cron is not running"; exit 1; }
		awk -F'\t' -v p="${HEAL_PERSIST:-3}" '$1 >= p {print $3 " (" $1 " passes)"; f = 1} END {exit f}' "$count"; exit ;;
	"") ;;
	*) sed -n '3,9p' "$0"; exit 2 ;;
esac
umask 022
mkdir -p "$dir"
{ exec 9>>"$dir/heal.lock"; } 2>/dev/null || { echo "cannot write $dir/heal.lock; run as gamedev" >&2; exit 2; }
flock -n 9 || { echo "another pass is active"; exit 0; }

# The box side. Prints "<action> <what> <reason>" lines. A candidate is remembered in heal.seen and ended by the next pass.
read -r -d '' REMOTE <<'EOS'
cd ~/gpu 2>/dev/null || exit 0
dry=$1 grace=$2 leak=$3 now=$(date +%s) boot=$(awk '/^btime/ {print $2}' /proc/stat) hz=$(getconf CLK_TCK)
born() { local s; s=$(sed 's/.*) //' "/proc/$1/stat" 2>/dev/null | cut -d' ' -f20); [ -n "$s" ] && echo $((boot + s / hz)); }
ppid() { sed 's/.*) //' "/proc/$1/stat" 2>/dev/null | cut -d' ' -f2; }
client() { local p=$1; while [ "${p:-0}" -gt 1 ]; do case $(cat "/proc/$p/comm" 2>/dev/null) in sshd*) return 0 ;; esac; p=$(ppid "$p"); done; return 1; }
tree() { local c; for c in $(pgrep -P "$1"); do tree "$c"; done; echo "$1"; }
: > heal.new
# doom <pid> <rule> <reason>: ends its process tree when the last pass saw the same process under the same rule.
doom() {
	local b pids p id=" "; b=$(born "$1") || return 0
	echo "$1 $b $2" >> heal.new
	if [ "$dry" = 1 ] || ! grep -qxF "$1 $b $2" heal.seen 2>/dev/null; then echo "watch $1 $2: $3"; return; fi
	pids=$(tree "$1"); for p in $pids; do id+="$p:$(born "$p") "; done
	echo "ended $1 $2: $3 [$(tr '\0\n\t' '   ' < "/proc/$1/cmdline" | tr -s ' ' | head -c 120)]"
	kill -TERM $pids 2>/dev/null; sleep "${HEAL_TERM_S:-5}"
	for p in $pids; do [[ $id != *" $p:$(born "$p") "* ]] || kill -KILL "$p" 2>/dev/null; done
}
gone() { [ "$dry" = 1 ] || rm -f "$1"; echo "removed $1 $2"; }
for d in .jobs .running; do
	for f in "$d"/[0-9]*; do
		[ -e "$f" ] || continue
		p=${f##*/}; b=$(born "$p")
		a= s= rt= need= end=; read -r a s rt need end 2>/dev/null < "$f"
		[ "$d" = .jobs ] || { s=$a end=0 a=running; }
		[[ ${s:-x} =~ ^[0-9]+$ && ${end:-0} =~ ^[0-9]+$ ]] || continue
		# A process younger than its record took the pid over.
		if [ -z "$b" ] || [ "$b" -gt $((s + 60)) ]; then gone "$f" "its process is gone"; continue; fi
		if [ "${end:-0}" -gt 0 ] && [ "$now" -gt $((end + grace)) ]; then doom "$p" over-limit "$((now - end)) s past its own time limit"
		elif ! client "$p"; then doom "$p" no-client "the ssh that started it is gone; $a since $((now - s)) s"; fi
	done
done
for f in suite.*.lock; do
	w=${f%.lock}.who
	[ -e "$w" ] && [ ! -s "$w" ] && [ $((now - $(stat -c %Y "$w"))) -ge "$leak" ] || continue
	flock -n "$f" true && continue
	i=$(stat -c %i "$f")
	for fd in $(find /proc/[0-9]*/fd -lname "$(pwd -P)/$f" 2>/dev/null); do
		p=${fd#/proc/}; p=${p%%/*}
		# The holder is the one whose descriptor has the lock, not one that only has the file open.
		grep -q "^lock:.*FLOCK.*:$i " "/proc/$p/fdinfo/${fd##*/}" 2>/dev/null || continue
		b=$(born "$p") && [ $((now - b)) -ge "$leak" ] || continue
		doom "$p" leaked-slot "holds $f, whose job ended $((now - $(stat -c %Y "$w"))) s ago"
	done
done
if [ "$dry" = 1 ]; then rm -f heal.new; else mv -f heal.new heal.seen; fi
n=$(find .waiters -type f -mmin +30 2>/dev/null | wc -l)
[ "$n" = 0 ] || { [ "$dry" = 1 ] || find .waiters -type f -mmin +30 -delete 2>/dev/null; echo "removed $n tickets not refreshed for 30 minutes"; }
find . -maxdepth 1 -name 'adapt.*.closed' -mmin +15 2>/dev/null | while read -r f; do gone "$f" "no refusal for 15 minutes"; done
# A clock that jumped back leaves starts in the future, and each one is charged until then.
for f in adapt.starts adapt.seats; do
	awk -v n="$now" '$1 > n + 5 {f = 1} END {exit !f}' "$f" 2>/dev/null || continue
	[ "$dry" = 1 ] || { awk -v n="$now" '$1 <= n + 5' "$f" > "$f.heal" && mv -f "$f.heal" "$f"; }
	echo "removed future-starts from $f"
done
exit 0
EOS

out=$(mktemp -d); trap 'rm -rf "$out"' EXIT
for b in ${GPU_SUITE_BOXES:-ph staging02 staging}; do
	h=$b; [ "$b" = ph ] && h=ph-tmc-dev
	timeout 120 ${HEAL_SSH:-ssh} -i "$key" -o BatchMode=yes -o ConnectTimeout=10 "gamedev@$h.deacon.internal" "bash -c $(printf '%q' "$REMOTE") _ $dry ${HEAL_GRACE_S:-300} ${HEAL_LEAK_S:-600}" > "$out/$b" 2>/dev/null </dev/null &
done
wait
{
	# This VM: capture markers of dead pids keep suites off the GPU boxes.
	for f in "${GPU_SHOT_WAIT_DIR:-/var/tmp/gpu-shot-wait}"/gpu-shot-*.[0-9]*; do
		[ -e "$f" ] && ! [ -e "/proc/${f##*.}" ] || continue
		[ "$dry" = 1 ] || rm -f "$f"
		echo "removed $f its process is gone"
	done
	# hv's captured logs: hv removes its own; what a killed hv left has no reader.
	open=$(find /proc/[0-9]*/fd -lname '*/hv-*' -printf '%l\n' 2>/dev/null | sort -u)
	n=0 mb=0
	while IFS=$'\t' read -r size f; do
		grep -qxF "$f" <<< "$open" && continue
		[ "$dry" = 1 ] || rm -f "$f"
		n=$((n + 1)) mb=$((mb + size / 1048576))
	done < <(find "${HV_TMPDIR:-$HOME/.fleet/tmp}" -maxdepth 1 -type f \( -name 'hv-guard.*' -o -name 'hv-infra.*' \) -mmin "+${HEAL_LOG_AGE_MIN:-60}" -printf '%s\t%p\n' 2>/dev/null)
	[ "$n" = 0 ] || echo "removed $n hv logs no process has open ($mb MB)"
	timeout 60 "$here/gpu_queue.sh" reap $([ "$dry" = 0 ] || printf %s -n) 2>&1 | grep '[0-9]' | grep -v ' reaped 0$' | sed 's/^/reap /'
} > "$out/vm"
if [ "$dry" = 0 ]; then
	for b in $(sed -n 's/^FLAG \([a-z0-9-]*\) no-samples:.*/\1/p' "$state" 2>/dev/null); do
		timeout 60 "$here/gpu.sh" util-install "$b" > /dev/null 2>&1 </dev/null && echo "installed util_sample.sh again: its samples had stopped" >> "$out/$b"
	done
fi
t=$(date '+%F %T')
for f in "$out"/*; do sed "s/^/$t ${f##*/} /" "$f"; done | tee -a "$([ "$dry" = 1 ] && echo /dev/null || echo "$log")"
[ "$dry" = 0 ] || exit 0
[ "$(wc -l < "$log")" -le 20000 ] || { tail -n 10000 "$log" > "$log.tmp" && mv -f "$log.tmp" "$log"; }
# How many passes each flag has survived: "<passes>\t<box> <kind>\t<line>".
touch "$count"
sed -n 's/^FLAG \([^ ]* [^: ]*\):.*/\1\t&/p' "$state" 2>/dev/null | sort -u -t$'\t' -k1,1 |
	awk -F'\t' -v OFS='\t' -v c="$count" 'BEGIN {while ((getline l < c) > 0) {split(l, a, "\t"); n[a[2]] = a[1]}} {print n[$1] + 1, $1, $2}' > "$count.tmp"
mv -f "$count.tmp" "$count"
