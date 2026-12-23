#!/usr/bin/env bash
# rank_boxes / box_room / box_warm: the order suites are offered in, the real functions cut out of tools/gpu.sh. No box, no ssh.
set -uo pipefail
src=$(dirname "$(readlink -f "$0")")/../tools/gpu.sh
h=$(mktemp -d); trap 'rm -rf "$h"' EXIT
fail=0; fns=
for f in rank_boxes box_room box_warm; do
	c=$(awk -v f="$f() {" 'index($0, f) == 1 { on = 1 } on { print } on && /^}$/ { exit }' "$src")
	[[ -n $c ]] || { echo "FAIL could not cut $f"; exit 1; }
	fns+=$c$'\n'
done
now=$(date +%FT%T); old=$(date -d '-3 days' +%FT%T)
printf '%s\t%s\t%s\tx\ty\n' "$now" staging02 'proj~3' "$now" staging proj "$old" staging stale "$now" ph cold > "$h/stats"
# t <name> <want> <project> <ph line> <staging02 line> <staging line> [ENV=V...]
t() {
	local n=$1 want=$2 p=$3 a=$4 b=$5 c=$6 got; shift 6
	rm -rf "$h/cache"; : >"$h/calls"
	got=$(env GPU_CACHE_DIR="$h/cache" GPU_STATS_FILE="$h/stats" project="$p" A="$a" B="$b" C="$c" CALLS="$h/calls" "$@" bash -c 'set -euo pipefail
'"$fns"'
set_box() { BOX=$1; }
realtime_job() { [[ ${RT:-0} == 1 ]]; }
box_capacity() { echo x >>"$CALLS"; case $BOX in ph) echo "$A" ;; staging02) echo "$B" ;; *) echo "$C" ;; esac; }
rank_boxes ph staging02 staging; [[ ${TWICE:-0} == 0 ]] || rank_boxes ph staging02 staging >/dev/null' 2>&1 | paste -sd' ')
	if [[ $got == "$want" ]]; then echo "ok   $n"; else echo "FAIL $n: got '$got', want '$want'"; fail=1; fi
}
quiet='30 64 60 ok cpu=20%,load=5/40'; busy='5 64 60 ok cpu=64%,load=30/40'; full='0 64 60 cpu cpu=80%,load=60/40'
s2='8 16 27 ok cpu=10%,load=1/12'; s1='10 12 6 ok cpu=5%,load=1/16'
t 'warm GPU boxes first, most room first' 'staging staging02 ph' proj "$quiet" "$s2" "$s1"
t 'cold project, quiet ph: ph first' 'ph staging staging02' cold "$quiet" "$s2" "$s1"
t 'cold project, busy ph: GPU boxes first' 'staging staging02 ph' cold "$busy" "$s2" "$s1"
t 'a run 3 days old is not warm' 'ph staging staging02' stale "$quiet" "$s2" "$s1"
t 'full ph goes last' 'staging staging02 ph' cold "$full" "$s2" "$s1"
t 'a held GPU box goes last' 'staging02 ph staging' proj "$busy" "$s2" '0 12 6 gpu cpu=5%'
t 'a box that does not answer goes last' 'staging ph staging02' proj "$quiet" '0 0 0 down' "$s1"
t 'nothing answers: the given order' 'ph staging02 staging' proj '0 0 0 down' '0 0 0 down' '0 0 0 down'
t 'no CPU sample on ph: GPU boxes first' 'staging staging02 ph' cold '30 64 60 ok cpu=-,load=1/40' "$s2" "$s1"
for e in GPU_RANK=0 ADAPT=0 GPU_BOX=ph GPU_SUITE_BOXES=ph UW_KIND=tool RT=1; do
	t "$e keeps the order" 'ph staging02 staging' proj "$busy" "$s2" "$s1" "$e"
	[[ ! -s $h/calls ]] || { echo "FAIL $e still asked a box"; fail=1; }
done
t 'two rankings' 'staging staging02 ph' proj "$busy" "$s2" "$s1" TWICE=1
[[ $(wc -l <"$h/calls") == 3 ]] && echo "ok   second ranking uses the cache" || { echo "FAIL cache: $(wc -l <"$h/calls") calls"; fail=1; }
[[ $fail == 0 ]] && echo "all passed" || { echo FAILED; exit 1; }
