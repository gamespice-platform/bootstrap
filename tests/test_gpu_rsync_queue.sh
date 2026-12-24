#!/usr/bin/env bash
# Regression (2026-11-11): gpu.sh's rsync wrapper must queue FIFO. ~40 jobs polled 2 flock slots in no order, so
# a job could wait 20+ minutes while others overtook it. Checks: start order == arrival order, never more than
# GPU_RSYNC_SLOTS at once, a dead waiter's ticket does not block the queue, the wait is announced on stderr.
# 2026-12-22: the queue is per destination host, and result pulls have their own slots beside full syncs.
set -u
src=$(cd "$(dirname "$0")/.." && pwd)/tools/gpu.sh
fail=0
ck() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; fail=$((fail+1)); fi; }
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/bin"
cat > "$tmp/bin/rsync" <<'F'
#!/usr/bin/env bash
echo "S ${@: -1}" >> "$LOG"; sleep 1.5; echo "E ${@: -1}" >> "$LOG"
F
chmod +x "$tmp/bin/rsync"
fn=$(for f in rsync_held rsync_may_push rsync; do sed -n "/^$f() {\$/,/^}\$/p" "$src"; done)
[ -n "$fn" ] || { echo "FAIL rsync function not found"; exit 1; }
export LOG=$tmp/log GPU_RSYNC_DIR=$tmp/q GPU_RSYNC_SLOTS=3 GPU_RSYNC_HOST_SLOTS=2 GPU_RSYNC_NOTE_S=1 PATH=$tmp/bin:$PATH
: > "$LOG"
# A ticket of a dead pid (empty, as a killed writer leaves it), older than all others: must be pruned, not block.
q=$tmp/q/h.local.bulk; mkdir -p "$q"; ( exit 0 ) & dead=$!; wait $dead; : > "$q/0.$dead"
for n in 1 2 3 4 5 6; do
	bash -c "$fn"$'\n'"rsync $n" 2>"$tmp/err.$n" & sleep 0.15
done
wait
order=$(grep '^S' "$LOG" | awk '{printf "%s", $2}')
ck "slots taken in arrival order ($order)" '[ "$order" = 123456 ]'
maxc=$(awk '/^S/{c++; if(c>m)m=c} /^E/{c--} END{print m}' "$LOG")
ck "never more than 2 at once (max $maxc)" '[ "$maxc" -le 2 ]'
ck "all six ran" '[ "$(grep -c "^E" "$LOG")" = 6 ]'
ck "dead ticket pruned" '[ ! -e "$q/0.$dead" ]'
ck "queue dir empty afterwards" '[ -z "$(ls "$q" | grep -v lock)" ]'
ck "late waiter announced its wait" 'grep -q "waiting for an rsync slot" "$tmp/err.6"'

# Per host and class. The stub logs its last argument and bwlimit; a source or destination named *slow* holds its slot.
cat > "$tmp/bin/rsync" <<'F'
#!/usr/bin/env bash
echo "S ${@: -1} $1" >> "$LOG"
[[ "$*" != *slow* ]] || while [[ ! -e $LOG.go ]]; do sleep 0.1; done
F
export GPU_RSYNC_DIR=$tmp/q3; : > "$LOG"
run() { timeout 30 bash -c "$fn"$'\n''rsync "$@"' _ "$@" 2>>"$tmp/err3" & }
started() { grep -q "^S $1 " "$LOG"; }
soon() { local i; for i in {1..50}; do started "$1" && return 0; sleep 0.1; done; return 1; }
rs=(-a -e "ssh -i /k -o A=1" --exclude .git/)
run "${rs[@]}" /slow/a/ u@boxa:gpu/a1/; soon u@boxa:gpu/a1/
run "${rs[@]}" /slow/a/ u@boxa:gpu/a2/; soon u@boxa:gpu/a2/
run "${rs[@]}" /src/ u@boxa:gpu/a3/; sleep 1.2
ck "third full sync to one host waits" '! started u@boxa:gpu/a3/'
ck "the wait names host and class" 'grep -q "slot for boxa (bulk)" "$tmp/err3"'
run "${rs[@]}" /src/ u@boxb:gpu/b1/
ck "another host is not queued behind it" 'soon u@boxb:gpu/b1/'
run "${rs[@]}" u@boxa:gpu/shot/ /out/same/
ck "a pull is not queued behind full syncs to its own host" 'soon /out/same/'
run "${rs[@]}" --files-from=:gpu/l u@boxb:gpu/shot/ /out/other/
ck "nor a pull from another host" 'soon /out/other/'
GPU_RSYNC_CLASS=bulk run "${rs[@]}" u@boxa:gpu/rel/ /out/big/; sleep 1.2
ck "GPU_RSYNC_CLASS=bulk pull queues with the full syncs" '! started /out/big/'
touch "$LOG.go"; wait
ck "waiters ran once the slots were free" 'started u@boxa:gpu/a3/ && started /out/big/'
ck "bulk bwlimit 7000" 'grep -q "^S u@boxb:gpu/b1/ --bwlimit=7000$" "$LOG"'
ck "small bwlimit 2000" 'grep -q "^S /out/same/ --bwlimit=2000$" "$LOG"'

# The budget shared across hosts (2026-12-23), with the default limits (6 in all, 4 per host). Each push holds its slot
# until its own go file appears.
unset GPU_RSYNC_HOST_SLOTS
cat > "$tmp/bin/rsync" <<'F'
#!/usr/bin/env bash
d=${@: -1}; d=${d//\//_}
echo "S ${@: -1} $1" >> "$LOG"
while [[ ! -e $LOG.go && ! -e $LOG.go.$d ]]; do sleep 0.1; done
echo "E ${@: -1}" >> "$LOG"
F
export GPU_RSYNC_DIR=$tmp/q6; : > "$LOG"; rm -f "$LOG".go*
mkdir -p "$tmp/q6/h.boxa.bulk" "$tmp/q6/h.boxb.bulk" "$tmp/q6/h.boxc.bulk"
running() { awk '/^S/{c++} /^E/{c--} END{print c+0}' "$LOG"; }
on() { grep -c "^S u@$1:" "$LOG"; }
go() { local d=$1; : > "$LOG.go.${d//\//_}"; sleep 1.5; }
for n in 1 2 3 4 5; do run /src/ "u@boxa:a$n"; sleep 0.3; done; sleep 1
ck "a lone busy host takes 4, not 2 and not 5" '[ "$(on boxa)" = 4 ]'
GPU_RSYNC_BUDGET=99 GPU_RSYNC_HOST_SLOTS=99 GPU_RSYNC_SLOTS=99 GPU_RSYNC_BWLIMIT=99999 run /src/ u@boxa:a6; sleep 1.2
ck "the environment cannot raise the limits" '! started u@boxa:a6'
for n in 1 2 3; do run /src/ "u@boxb:b$n"; sleep 0.3; done; sleep 1
ck "a slot stays free for the idle third host" '[ "$(on boxb)" = 1 ]'
run /src/ u@boxc:c1
ck "the third host is not starved" 'soon u@boxc:c1'
run /src/ u@boxc:c2; sleep 1.2
ck "never more than 6 pushes in all (running $(running))" '[ "$(running)" = 6 ] && ! started u@boxc:c2'
go u@boxa:a1
ck "a freed slot goes to a host below its share, not back to the borrower" '[ "$(on boxa)" = 4 ] && [ "$(( $(on boxb) + $(on boxc) ))" = 3 ]'
run u@boxa:gpu/shot/ /out/budget/; : > "$LOG.go._out_budget_"
ck "a pull is outside the budget" 'soon /out/budget/'
ck "bulk bwlimit cannot exceed 7000" '! grep -q "bwlimit=99999" "$LOG"'
touch "$LOG.go"; wait
ck "every push ran" '[ "$(grep -c "^S u@" "$LOG")" = 11 ]'

# A job still running the per-host code holds a slot lock and nothing else: it counts against the budget.
: > "$LOG"; rm -f "$LOG".go*
for n in 1 2 3; do ( umask 0; : > "$tmp/q6/h.boxb.bulk/slot.$n.lock" ); flock "$tmp/q6/h.boxb.bulk/slot.$n.lock" sleep 5 & done; sleep 0.5
for n in 1 2 3 4; do run /src/ "u@boxa:o$n"; sleep 0.3; done; sleep 0.8
ck "old jobs' slots count (3 of theirs, $(on boxa) of ours, one kept for the third host)" '[ "$(on boxa)" = 2 ]'
touch "$LOG.go"; wait

# tree_hash: an --import rewriting *.import / *.uid unchanged is not a new tree.
eval "$(sed -n '/^tree_id() /p;/^tree_hash() {$/,/^}$/p' "$src")"
mkdir -p "$tmp/t/sub"; echo a > "$tmp/t/sub/x.import"; echo u > "$tmp/t/y.uid"; echo g > "$tmp/t/z.gd"
h=$(tree_hash "$tmp/t")
echo a > "$tmp/t/sub/.n"; mv "$tmp/t/sub/.n" "$tmp/t/sub/x.import"; touch -d '2001-01-01' "$tmp/t/y.uid" "$tmp/t/sub"
ck "rewritten .import/.uid with the same content keeps the hash" '[ "$(tree_hash "$tmp/t")" = "$h" ]'
echo b > "$tmp/t/sub/x.import"
ck "changed .import content changes it" '[ "$(tree_hash "$tmp/t")" != "$h" ]'
h=$(tree_hash "$tmp/t"); touch -d '2001-01-01' "$tmp/t/z.gd"
ck "a touched script still changes it" '[ "$(tree_hash "$tmp/t")" != "$h" ]'
exit $((fail>0))
