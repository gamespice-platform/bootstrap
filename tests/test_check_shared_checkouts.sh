#!/usr/bin/env bash
# tools/check_shared_checkouts.sh: ok when level, behind-only or ahead-only; fails (exit 1, names the repo) when diverged.
set -u
chk="$(cd "$(dirname "$0")/.." && pwd)/tools/check_shared_checkouts.sh"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
q() { "$@" >/dev/null 2>&1; }
git init -q --bare -b main "$tmp/origin.git"
q git clone "$tmp/origin.git" "$tmp/addon"; q git clone "$tmp/origin.git" "$tmp/other"
A="git -C $tmp/addon"; O="git -C $tmp/other"
mkdir -p "$tmp/addon/addons/gs_x" "$tmp/game/addons"; : > "$tmp/addon/addons/gs_x/a"
q $A add -A; q $A commit -m base; q $A push origin HEAD:main; q $A branch -M main; q $A fetch origin
q $A branch -u origin/main; q $O pull origin main; q $O branch -M main
ln -s "$tmp/addon/addons/gs_x" "$tmp/game/addons/gs_x"
fail=0
expect() { local want=$1 name=$2; shift 2; "$@" >"$tmp/out" 2>&1; local rc=$?; [ $rc = "$want" ] && echo "ok   $name" || { echo "FAIL $name (rc $rc, wanted $want)"; cat "$tmp/out"; fail=1; }; }
expect 0 level "$chk" "$tmp/game"
echo 1 > "$tmp/other/up"; q $O add -A; q $O commit -m upstream; q $O push origin main; q $A fetch origin
expect 0 behind-only "$chk" "$tmp/game"
echo x > "$tmp/addon/local"; q $A add -A; q $A commit -m "local work"
expect 1 diverged "$chk" "$tmp/game"
grep -q "DIVERGED shared checkout" "$tmp/out" && grep -q "local work" "$tmp/out" && echo "ok   message names repo and commit" || { echo "FAIL message"; fail=1; }
GS_ALLOW_DIVERGED=1 expect 0 override "$chk" "$tmp/game"
q $A reset --hard origin/main; echo z > "$tmp/addon/l3"; q $A add -A; q $A commit -m l3; q $A fetch origin
expect 0 ahead-only "$chk" "$tmp/game"
exit $fail
