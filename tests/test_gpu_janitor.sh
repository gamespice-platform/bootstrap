#!/usr/bin/env bash
# tools/janitor.sh against a fake ~/gpu (GPU_DIR, FAKE_USED): idle old workspaces go oldest first; a workspace whose lock is
# held, that was touched recently, or that a process references survives even a HARD prune; sib versions in use survive.
set -u
here=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d); trap 'kill $(jobs -p) 2>/dev/null; rm -rf "$tmp"' EXIT
g=$tmp/gpu; mkdir -p "$g/suite" "$g/ws"/{idle-old,idle-older,locked,fresh,proc} "$g/sib/lib"/{aaa1,bbb2,ccc3}
for w in idle-old idle-older locked fresh proc; do mkdir -p "$g/ws/$w/$w"; echo x > "$g/ws/$w/$w/f"; done
old() { find "$1" -exec touch -d "$2" {} +; }
old "$g/ws/idle-old" "3 days ago"; old "$g/ws/idle-older" "5 days ago"; old "$g/ws/locked" "4 days ago"; old "$g/ws/proc" "4 days ago"
touch -d "4 days ago" "$g/ws/fresh" "$g/ws/fresh/fresh"   # recent file deep inside, dir mtimes old
old "$g/sib/lib/aaa1" "9 days ago"; old "$g/sib/lib/bbb2" "8 days ago"; old "$g/sib/lib/ccc3" "7 days ago"
ln -s "$g/sib/lib/aaa1" "$g/ws/locked/lib"; ln -s ccc3 "$g/sib/lib/latest"
touch -h -d "4 days ago" "$g/ws/locked" "$g/ws/locked/lib"
mkdir -p "$g/godot"/{stale,live} "$g/py/root/home/u/wt"/{stale,fresh}
for s in godot/stale godot/live py/root/home/u/wt/stale py/root/home/u/wt/fresh; do echo x > "$g/$s/f"; done
old "$g/godot/stale" "6 days ago"; old "$g/godot/live" "6 days ago"; old "$g/py/root/home/u/wt/stale" "6 days ago"
: > "$g/suite/locked.lock"
echo 90 > "$tmp/used"
( exec 9>>"$g/suite/locked.lock"; flock -n 9; sleep 30 ) & sleep 1
( cd "$g/ws/proc/proc" && exec sleep 30 ) & sleep 0.5
( cd "$g/godot/live" && exec sleep 30 ) & sleep 0.5
env GPU_DIR=$g FAKE_USED=$tmp/used HOME=$tmp "$here/tools/janitor.sh"
fail=0
ck() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; fail=$((fail+1)); fi; }
cat "$g/janitor.log"
# newest per name (second run at 50% used: only the always-on rules act, no pressure): dupa (newest, 2 h old), dupa~2 and dupa~3 (older, idle, 3 h and 4 h), dupa~4 (older but locked), dupa~src
mkdir -p "$g/ws"/{dupa,dupa~2,dupa~3,dupa~4,dupa~src,solo~2}
for w in dupa dupa~2 dupa~3 dupa~4 dupa~src solo~2; do mkdir -p "$g/ws/$w/x"; echo x > "$g/ws/$w/x/f"; done
old "$g/ws/dupa" "2 hours ago"; old "$g/ws/dupa~2" "3 hours ago"; old "$g/ws/dupa~3" "4 hours ago"; old "$g/ws/dupa~4" "5 hours ago"
old "$g/ws/dupa~src" "6 hours ago"; touch "$g/suite/dupa~4.lock"; old "$g/ws/solo~2" "3 hours ago"
mkdir -p "$g/rel"/{p-work,p-abc123,p-def456,q-work} "$g/shot"/{oldshot,newshot,lockedshot,procshot}
for w in rel/p-work rel/p-abc123 rel/p-def456 rel/q-work shot/oldshot shot/newshot shot/lockedshot shot/procshot; do echo x > "$g/$w/f"; done
old "$g/rel/p-work" "9 days ago"; old "$g/rel/p-abc123" "8 days ago"; old "$g/rel/p-def456" "2 days ago"; old "$g/rel/q-work" "9 days ago"
old "$g/shot/oldshot" "15 days ago"; old "$g/shot/lockedshot" "15 days ago"; old "$g/shot/procshot" "15 days ago"; old "$g/shot/newshot" "10 days ago"
touch "$g/shot/lockedshot.lock"
( exec 7>>"$g/shot/lockedshot.lock"; flock -n 7; exec sleep 30 ) &
( cd "$g/rel/q-work" && exec sleep 30 ) & ( cd "$g/shot/procshot" && exec sleep 30 ) &
echo 50 > "$tmp/used"
( exec 8>>"$g/suite/dupa~4.lock"; flock -n 8; sleep 30 ) & sleep 1
env GPU_DIR=$g FAKE_USED=$tmp/used HOME=$tmp "$here/tools/janitor.sh" dups
env GPU_DIR=$g FAKE_USED=$tmp/used HOME=$tmp "$here/tools/janitor.sh"
ck "idle old workspaces removed" '[ ! -d "$g/ws/idle-old" ] && [ ! -d "$g/ws/idle-older" ]'
ck "locked workspace kept" '[ -d "$g/ws/locked" ] && grep -q "keep ws/locked (job holds" "$g/janitor.log"'
ck "recently touched workspace kept" '[ -d "$g/ws/fresh" ]'
ck "workspace with a process cwd kept" '[ -d "$g/ws/proc" ]'
ck "sib version linked from a workspace kept" '[ -d "$g/sib/lib/aaa1" ]'
ck "sib latest kept" '[ -d "$g/sib/lib/ccc3" ]'
ck "unused sib version removed" '[ ! -d "$g/sib/lib/bbb2" ]'
ck "older copies of a name removed, newest kept" '[ -d "$g/ws/dupa" ] && [ ! -d "$g/ws/dupa~2" ] && [ ! -d "$g/ws/dupa~3" ]'
ck "older copy whose lock is held kept" '[ -d "$g/ws/dupa~4" ] && grep -q "keep ws/dupa~4 (older copy" "$g/janitor.log"'
ck "~src upload cache exempt" '[ -d "$g/ws/dupa~src" ]'
ck "sole copy of a name kept" '[ -d "$g/ws/solo~2" ]'
ck "idle rel/shot dirs removed" '[ ! -d "$g/rel/p-work" ] && [ ! -d "$g/rel/p-abc123" ] && [ ! -d "$g/shot/oldshot" ]'
ck "fresh and referenced rel/shot kept" '[ -d "$g/rel/p-def456" ] && [ -d "$g/rel/q-work" ] && [ -d "$g/shot/newshot" ] && [ -d "$g/shot/lockedshot" ] && [ -d "$g/shot/procshot" ]'
ck "ACTIVE_MIN defaults to 10" 'grep -q "ACTIVE_MIN:-10" "$here/tools/janitor.sh"'
ck "removals logged" 'grep -q "rm ws/idle-older" "$g/janitor.log" && grep -q "rm sib/lib/bbb2" "$g/janitor.log"'
ck "stale staged godot/py copies removed" '[ ! -d "$g/godot/stale" ] && [ ! -d "$g/py/root/home/u/wt/stale" ]'
ck "staged copy with a process cwd kept" '[ -d "$g/godot/live" ]'
ck "fresh staged py copy kept" '[ -d "$g/py/root/home/u/wt/fresh" ]'
ck "keeps logged" 'grep -q "keep ws/proc" "$g/janitor.log"'
# Disk pressure: shot copies not run lately go, least recently run first, although none is SHOT_DAYS old (their mtime is
# the checkout's); a recently run, locked or referenced one stays.
mkdir -p "$g/shot"/{p-idle,p-recent,p-locked,p-proc} "$g/rel"/{idle-work,new-work}
for w in p-idle p-recent p-locked p-proc; do echo x > "$g/shot/$w/f"; old "$g/shot/$w" "3 days ago"; touch -d "5 hours ago" "$g/shot/$w.stamp"; done
touch -d "20 minutes ago" "$g/shot/p-recent.stamp"
for w in idle-work new-work; do echo x > "$g/rel/$w/f"; done; old "$g/rel/idle-work" "2 days ago"
( exec 7>>"$g/shot/p-locked.lock"; flock -n 7; exec sleep 30 ) &
( cd "$g/shot/p-proc" && exec sleep 30 ) & sleep 1
echo 90 > "$tmp/used"
env GPU_DIR=$g FAKE_USED=$tmp/used HOME=$tmp "$here/tools/janitor.sh"
ck "under pressure an idle shot copy goes" '[ ! -d "$g/shot/p-idle" ] && [ ! -e "$g/shot/p-idle.stamp" ]'
ck "recently run, locked and referenced shot copies stay" '[ -d "$g/shot/p-recent" ] && [ -d "$g/shot/p-locked" ] && [ -d "$g/shot/p-proc" ]'
ck "under pressure an idle export cache goes, a new one stays" '[ ! -d "$g/rel/idle-work" ] && [ -d "$g/rel/new-work" ]'
exit $((fail>0))
