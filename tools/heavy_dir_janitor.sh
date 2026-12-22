#!/usr/bin/env bash
#
# heavy_dir_janitor.sh -- delete stale per-box marker files from the heavy state dir (/var/tmp/heavy by default).
#
#   heavy_dir_janitor.sh [-n]   delete the files below that were last modified more than HEAVY_JANITOR_AGE_DAYS ago.
#                               -n lists what would go and the counts, deletes nothing.
#   Files it touches (and nothing else in the dir):
#     gpu-copyfail.<box>.<hash>.<submission>   copy-failure counter gpu.sh bumps on each failed copy to a box (a job skips a box at GPU_COPY_FAIL_MAX)
#     gpu-infra.<box>.<hash>      infra-failure marker, same keying
#     gpu-shot.<project>[.<box>].lock   per-project lock file a capture holds with flock; recreated by the next capture
#   Never deleted: a file newer than the age; a file any process has open (a live job holds its lock or counter open);
#   anything outside the three patterns (heavy's own slot locks, stamps, the state dir itself).
#   A live job rewrites its counter on every failed copy, so an age past a week means that job has not failed since.
#
# Env:
#   HEAVY_DIR                default /var/tmp/heavy
#   HEAVY_JANITOR_AGE_DAYS   default 7. 0 = never delete (report only). Whole days.
# Exit 0 ok (also when nothing is stale), 2 bad config or directory missing.
set -u

dir=${HEAVY_DIR:-/var/tmp/heavy}
age=${HEAVY_JANITOR_AGE_DAYS:-7}
dry=0
case ${1:-} in
	-n) dry=1 ;;
	"") ;;
	*) echo "usage: heavy_dir_janitor.sh [-n]" >&2; exit 2 ;;
esac
[[ $age =~ ^[0-9]+$ ]] || { echo "heavy-janitor: HEAVY_JANITOR_AGE_DAYS must be a whole number of days (got '$age')" >&2; exit 2; }
[[ -d $dir ]] || { echo "heavy-janitor: no directory $dir" >&2; exit 2; }

pat=( -name 'gpu-copyfail.*' -o -name 'gpu-infra.*' -o -name 'gpu-shot.*.lock' )
total=$(find "$dir" -maxdepth 1 -type f \( "${pat[@]}" \) | wc -l)

if (( age == 0 )); then
	echo "heavy-janitor: $dir: HEAVY_JANITOR_AGE_DAYS=0 (never delete); $total marker file(s) present, none removed"
	exit 0
fi

# Paths some process holds open (own processes only: run as the heavy user to see all of them).
open=$(find /proc/[0-9]*/fd -maxdepth 1 -lname "$dir/*" -printf '%l\n' 2>/dev/null | sort -u)

mapfile -d '' -t stale < <(find "$dir" -maxdepth 1 -type f -mmin "+$((age * 1440))" \( "${pat[@]}" \) -print0 2>/dev/null)

removed=0; held=0
for f in "${stale[@]}"; do
	if [[ -n $open ]] && grep -qxF -- "$f" <<<"$open"; then held=$((held + 1)); continue; fi
	if (( dry )); then echo "would remove $f"; else rm -f -- "$f" && removed=$((removed + 1)); fi
done
cand=$(( ${#stale[@]} - held ))

if (( dry )); then
	echo "heavy-janitor: $dir (dry run): $cand of $total marker file(s) older than ${age} day(s) would be removed; $held open, kept"
else
	echo "heavy-janitor: $dir: removed $removed of $total marker file(s) older than ${age} day(s); $held open, kept"
fi
exit 0
