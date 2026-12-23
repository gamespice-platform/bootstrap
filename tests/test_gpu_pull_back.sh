#!/usr/bin/env bash
# gpu.sh pull_back (nightly gpu-sh-copyback-partial-1): the suite-log, tool-file and py --pull copy-backs tell a partial
# rsync (23/24) whose files all arrived from one that lost files. rsync is a stub over real rsync that returns RC.
set -u
src=$(cd "$(dirname "$0")/.." && pwd)/tools/gpu.sh
fail=0
ck() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; fail=1; fi; }
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
fn=$(sed -n '/^pull_back() {$/,/^}$/p' "$src")
mkdir -p "$tmp/box"; echo one > "$tmp/box/a.log"; : > "$tmp/box/empty.log"; echo two > "$tmp/box/b.log"
# run <rc> <file the copy loses, or "">
run() {
	rm -rf "$tmp/here"; mkdir -p "$tmp/here"; echo stale-and-longer > "$tmp/here/b.log"; touch -d '2001-01-01' "$tmp/here/b.log"
	RC=$1 LOSE=$2 BOX=box bash -c 'set -euo pipefail
rsync() { case " $* " in *" --dry-run "*) command rsync "$@"; return ;; esac
	command rsync ${LOSE:+--exclude="$LOSE"} "$@"; return "$RC"; }
'"$fn"'
pull_back "the suite logs" -az "$1/box/" "$1/here/"; echo after' _ "$tmp" 2>&1
}
r=$(run 0 ""); ck "rc 0: silent" '[ "$r" = after ]'
for rc in 23 24; do
	r=$(run $rc ""); ck "rc $rc, all arrived, empty file included ($r)" '[[ $r == *"all files came back"*after ]]'
done
r=$(run 23 a.log); ck "rc 23, a file missing: named ($r)" '[[ $r == *"could not copy 1 file(s)"*a.log*after ]]'
r=$(run 23 b.log); ck "rc 23, a stale copy left: named ($r)" '[[ $r == *"could not copy 1 file(s)"*b.log*after ]]'
r=$(run 12 ""); ck "rc 12: a real failure ($r)" '[[ $r == *"could not copy the suite logs back from box (rsync rc 12)"*after ]]'
ck "the three copy-backs use pull_back" '[ "$(grep -cE "^\s*pull_back \"" "$src")" = 3 ]'
exit $fail
