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
fn=$(sed -n '/^rsync() {$/,/^}$/p' "$src")
[ -n "$fn" ] || { echo "FAIL rsync function not found"; exit 1; }
export LOG=$tmp/log GPU_RSYNC_DIR=$tmp/q GPU_RSYNC_SLOTS=2 GPU_RSYNC_NOTE_S=1 PATH=$tmp/bin:$PATH
: > "$LOG"
# A ticket of a dead pid, older than all others: must be pruned, not block.
q=$tmp/q/h.local.bulk; mkdir -p "$q"; ( exit 0 ) & dead=$!; wait $dead; echo "$dead" > "$q/0.$dead"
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
exit $((fail>0))
