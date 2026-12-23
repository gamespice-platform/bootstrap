#!/usr/bin/env bash
# gpu_starve.sh (2026-12-22, nightly gpu-adaptive-admission-1): is work waiting while a suite box has room? One ssh per
# box, no agent; gamedev's crontab on dev02 runs it every 5 minutes. It judges by measured use, not by free slots.
#
#   gpu_starve.sh           check, write the state file, print it (exit 1 when there is a FLAG)
#   gpu_starve.sh --show    print the last state (exit 1 on a FLAG or a state older than 20 minutes)
#   gpu_starve.sh --hours N per-box averages over the last N hours of history
#
# Per box it reports CPU, RAM, GPU and VRAM % (mean of the last 10 one-minute rows of ~/gpu/util.tsv) and flags:
#   excl-wait      an exclusive job has waited over STARVE_EXCL_S (1200)
#   gpu-idle       one has waited over STARVE_GPU_S (600) while the GPU is under STARVE_GPU_PCT (10) % and CPU has room
#   gpu-blocked    the GPU is idle, a GPU job waits and suites are refused for it (gate closed, or its start is planned within
#                  STARVE_PLAN_S (300)) while CPU is under STARVE_CPU_PCT: the box does nothing for anybody
#   excl-idle      an exclusive job holds the box with GPU under STARVE_GPU_PCT and CPU under STARVE_EXCL_CPU (30) %
#   overload       CPU at or over STARVE_HOT_PCT (88) %, or tasks wait for a CPU over 25% of the time (suites time out)
#   oom            a suite was killed at its memory cap in the last 20 minutes
#   idle-capacity  STARVE_SUITES (3) or more suites wait while CPU is under STARVE_CPU_PCT (70), RAM under STARVE_RAM_PCT
#                  (75) and nothing (exclusive job running or planned soon, person, pressure) keeps the box closed
#                  (suites the box refuses for its copies-per-project or real-time rule do not count; the box line names them)
#   stale-lock     a suite slot held over STARVE_LOCK_S (10800), or held by a process whose job already ended
#   no-samples     util.tsv stopped; io = ~/gpu is not writable; down = no ssh (staging02 is usually off at weekends)
# A condition must hold in two runs in a row before it becomes a FLAG; the first time it is a "watch" line.
set -u
dir=${STARVE_DIR:-${HEAVY_DIR:-/var/tmp/heavy}}
state=$dir/starve.state hist=$dir/starve.tsv pend=$dir/starve.pending
key=${GPU_KEY:-$HOME/.ssh/gpu-laptop}
now=$(date +%s)
umask 022
case ${1:-} in
	--show)
		[ -s "$state" ] || { echo "FLAG detector: no state file ($state)"; exit 1; }
		cat "$state"; age=$((now - $(stat -c %Y "$state")))
		[ "$age" -le 1200 ] || { echo "FLAG detector: the state is $((age / 60)) minutes old; its cron is not running"; exit 1; }
		! grep -q '^FLAG' "$state"; exit ;;
	--hours)
		awk -F'\t' -v since=$((now - ${2:-24} * 3600)) '$1 >= since { b = $2; n[b]++; w[b] += $8; if ($9 > e[b]) e[b] = $9; f[b] += $10; s[b] += $7
				for (i = 3; i <= 6; i++) if ($i != "-") { v[b, i] += $i; c[b, i]++ } }
			function a(b, i) { return c[b, i] ? sprintf("%d%%", v[b, i] / c[b, i]) : "-" }
			END { for (b in n) printf "%-10s cpu %s ram %s gpu %s vram %s | suites %.1f run %.1f wait | longest exclusive wait %d s | flagged %d of %d runs\n", b, a(b, 3), a(b, 4), a(b, 5), a(b, 6), s[b] / n[b], w[b] / n[b], e[b], f[b], n[b] }' "$hist" | sort
		exit 0 ;;
esac
mkdir -p "$dir"
exec 9>>"$dir/starve.lock"; flock -n 9 || { echo "another run is active"; exit 0; }

read -r -d '' REMOTE <<'EOS'
cd ~/gpu || exit 1
now=$(date +%s)
: >> .lock 2>/dev/null || { echo "io"; exit 0; }
tail -n 10 util.tsv | awk -F'\t' -v now="$now" '$1 > now - 900 { n++; t = $1; if ($5 != "-") { c += $5; nc++ } r += ($6 - $7) / $6 * 100
		if ($8 != "-") { g += $8; ng++ } if ($10 > 0) { v += $9 / $10 * 100; nv++ } s = $11; x = $12 }
	END { printf "util %d %s %d %s %s %d %d\n", n ? now - t : 99999, nc ? int(c / nc) : "-", n ? r / n : 0, ng ? int(g / ng) : "-", nv ? int(v / nv) : "-", s, x }'
# A ticket that says "running" still waits while a suite holds .lock; once .lock is taken exclusively it is the job that runs.
held=0; flock -n -s .lock true 2>/dev/null || held=1
find .waiters -maxdepth 1 -name 'excl.*' -mmin -2 -printf '%f\n' 2>/dev/null | while read -r f; do
	[ $held = 1 ] && grep -q '^running' ".waiters/$f" 2>/dev/null || echo "$f"
done | awk -F. -v now="$now" '{ a = now - $2; if (a > m) m = a; n++ } END { print "excl", n + 0, m + 0 }'
echo "want $(find .waiters -maxdepth 1 -name 'want.*' -mmin -3 2>/dev/null | wc -l)"
find .waiters -maxdepth 1 -name 'suite.*' -mmin -3 -printf '%f\n' 2>/dev/null | while read -r f; do echo "wait $f $(head -c 20 ".waiters/$f" 2>/dev/null)"; done
for f in suite.*.lock; do
	[ -e "$f" ] || continue
	flock -n "$f" true 2>/dev/null && continue
	w=${f%.lock}.who
	if [ -s "$w" ]; then echo "slot ${f%.lock} $((now - $(stat -c %Y "$w"))) $(head -c 150 "$w" | tr '\n' ' ')"; else echo "slot ${f%.lock} dead"; fi
done
flock -n .gate true 2>/dev/null || echo closed gate
flock -n -s .lock true 2>/dev/null || echo closed exclusive
[ "$1" = 1 ] && person_here && echo person
[ -n "$(find plan -newermt '60 seconds ago' 2>/dev/null)" ] && echo "plan $(($(cut -d' ' -f1 plan) - now))"
awk -F'\t' -v s="$(date -d '20 minutes ago' +%FT%T)" '$1 >= s && $3 ~ /oom_kill=[1-9]/ { n++; l = $2 " (" $3 ") " $4 } END { if (n) print "oom", n, substr(l, 1, 200) }' suite/stats.tsv 2>/dev/null
awk '$1 == "some" { sub("avg60=", "", $3); print "psi", FILENAME, $3 }' /proc/pressure/cpu /proc/pressure/io /proc/pressure/memory 2>/dev/null
awk -F'\t' -v s=$((now - 300)) '$1 >= s && $4 ~ /^refuse/ { n++; l = $4 } END { if (n) print "refused", n, l }' admit.tsv 2>/dev/null
EOS

# The scheduler's own rule for a person at the desktop, and the boxes it applies it to (DESKTOP_GUARD in gpu.sh set_box).
person=$(sed -n '/^person_here() {/,/^}/p' "$(dirname "$(readlink -f "$0")")/gpu.sh")
guarded=" ${STARVE_DESKTOPS:-staging02} "
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
boxes=${GPU_SUITE_BOXES:-ph staging02 staging}
for b in $boxes; do
	h=$b; [ "$b" = ph ] && h=ph-tmc-dev; g=0; [[ $guarded == *" $b "* ]] && g=1
	timeout 45 ssh -i "$key" -o BatchMode=yes -o ConnectTimeout=10 "gamedev@$h.deacon.internal" "bash -c $(printf '%q' "$person"$'\n'"$REMOTE") _ $g" > "$tmp/$b" 2>/dev/null </dev/null || echo down >> "$tmp/$b" &
done
wait
# A suite is offered to several boxes and leaves a ticket on each: count each once.
waiting=$(cat "$tmp"/* | awk '$1 == "wait" { print $2 }' | sort -u | wc -l)
: > "$tmp/new"; : > "$tmp/lines"
hit() { # <box> <condition> <text>: FLAG when the last run saw it too
	echo "$1 $2" >> "$tmp/new"
	if grep -qxF "$1 $2" "$pend" 2>/dev/null; then echo "FLAG $1 ${2%%:*}: $3" >> "$tmp/lines"; nflag=$((nflag + 1)); else echo "watch $1 ${2%%:*}: $3" >> "$tmp/lines"; fi
}
get() { awk -v k="$1" -v f="$2" '$1 == k { print $f; exit }' "$tmp/$b"; }
for b in $boxes; do
	nflag=0
	if grep -qx io "$tmp/$b"; then hit "$b" io "its gpu directory is not writable (disk error)"; continue; fi
	if grep -qx down "$tmp/$b"; then
		if [ "$b" = staging02 ] && [ "$(date +%u)" -ge 6 ]; then echo "note $b is off (weekend)" >> "$tmp/lines"; else hit "$b" down "no ssh"; fi
		continue
	fi
	read -r _ age cpu ram gpu vram suites _ < <(grep '^util ' "$tmp/$b")
	en=$(get excl 2) ew=$(get excl 3) want=$(get want 2)
	p() { [ "$1" = - ] && echo - || echo "$1%"; }
	shut=$(awk '$1 == "closed" { print $2 } $1 == "person" { print "somebody is at it" }' "$tmp/$b" | paste -sd, )
	# suites this box refuses for a rule, not for load: no sign of idle capacity
	ruled=$(awk '$1 == "wait" && $3 != "" { print $3 }' "$tmp/$b" | sort | uniq -c | awk '{ printf "%s%d %s", (NR > 1 ? ", " : ""), $1, $2 }')
	nruled=$(awk '$1 == "wait" && $3 != "" { n++ } END { print n + 0 }' "$tmp/$b")
	plan=$(get plan 2)
	use="cpu $(p "$cpu") ram $(p "$ram") gpu $(p "$gpu") vram $(p "$vram")"
	echo "box $b: $use | $suites suites run | $en exclusive waiting (oldest $ew s), $want reserved${plan:+, next starts in ~$plan s}${shut:+ | closed to suites: $shut}${ruled:+ | refused by rule: $ruled}" >> "$tmp/lines"
	[ "$age" -gt 300 ] && hit "$b" no-samples "the newest util.tsv row is $age s old"
	[ "$ew" -gt "${STARVE_EXCL_S:-1200}" ] && hit "$b" excl-wait "an exclusive job has waited $ew s ($use, $suites suites run)"
	[ "$ew" -gt "${STARVE_GPU_S:-600}" ] && [ "$gpu" != - ] && [ "$gpu" -lt "${STARVE_GPU_PCT:-10}" ] && [ "${cpu/-/0}" -lt "${STARVE_CPU_PCT:-70}" ] && hit "$b" gpu-idle "GPU at $gpu% while an exclusive job has waited $ew s ($use)"
	if [ "$gpu" != - ] && [ "$gpu" -lt "${STARVE_GPU_PCT:-10}" ] && [ "$cpu" != - ]; then
		why=
		[[ $shut == *gate* && $shut != *exclusive* ]] && why="the gate is closed"
		[ -n "$plan" ] && [ "$plan" -lt "${STARVE_PLAN_S:-300}" ] && why="a start is planned in $plan s"
		[ -n "$why" ] && [ "$en" -gt 0 ] && [ "$waiting" -gt 0 ] && [ "$cpu" -lt "${STARVE_CPU_PCT:-70}" ] &&
			hit "$b" gpu-blocked "GPU idle, a GPU job has waited $ew s and suites are refused ($why); $use, $suites suites run"
		[[ $shut == *exclusive* ]] && [ "$cpu" -lt "${STARVE_EXCL_CPU:-30}" ] && hit "$b" excl-idle "an exclusive job holds the box but $use"
	fi
	stall=$(awk '$1 == "psi" && $2 ~ /cpu/ { print int($3) }' "$tmp/$b")
	if [ "${cpu/-/0}" -ge "${STARVE_HOT_PCT:-88}" ] || [ "${stall:-0}" -ge 25 ]; then hit "$b" overload "$use, tasks wait for a CPU ${stall:-?}% of the time, $suites suites run"; fi
	oom=$(awk '$1 == "oom" { $1 = ""; print; exit }' "$tmp/$b")
	[ -n "$oom" ] && hit "$b" oom "suites killed at their memory cap in 20 min:$oom"
	psi=$(awk '$1 == "psi" { l = $2 ~ /cpu/ ? 25 : $2 ~ /io$/ ? 40 : 10; if ($3 >= l) print $2 "=" $3 }' "$tmp/$b" | head -1)
	if [ $((waiting - nruled)) -ge "${STARVE_SUITES:-3}" ] && [ "${plan:-9999}" -ge 600 ] && [ -z "$psi$shut" ] && [ "$cpu" != - ] &&
		[ "$cpu" -lt "${STARVE_CPU_PCT:-70}" ] && [ "$ram" -lt "${STARVE_RAM_PCT:-75}" ]; then
		hit "$b" idle-capacity "$waiting suites wait but $use; refusals in 5 min: $(awk '$1 == "refused" { $1 = ""; print; f = 1 } END { if (!f) print " none" }' "$tmp/$b")"
	fi
	while read -r _ slot sec who; do
		if [ "$sec" = dead ]; then hit "$b" "stale-lock:$slot" "$slot is held but its job has ended"
		elif [ "$sec" -gt "${STARVE_LOCK_S:-10800}" ]; then hit "$b" "stale-lock:$slot" "$slot held for $((sec / 60)) min by $who"; fi
	done < <(grep '^slot ' "$tmp/$b")
	printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$now" "$b" "$cpu" "$ram" "$gpu" "$vram" "$suites" "$waiting" "$ew" "$([ "$nflag" -gt 0 ] && echo 1 || echo 0)" >> "$hist"
done
[ "$(wc -l < "$hist" 2>/dev/null || echo 0)" -le 30000 ] || { tail -n 20000 "$hist" > "$hist.tmp" && mv -f "$hist.tmp" "$hist"; }
mv -f "$tmp/new" "$pend"
{ echo "checked $(date '+%F %T'), $waiting suites waiting for a box"; grep '^box' "$tmp/lines"; grep -v '^box' "$tmp/lines"; } > "$state.tmp"; mv -f "$state.tmp" "$state"
cat "$state"
! grep -q '^FLAG' "$state"
