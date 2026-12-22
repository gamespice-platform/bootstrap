#!/usr/bin/env bash
# gpu.sh shot (2026-12-06, fc-footage-2026-12-06): (1) link_dirs names the linked map folders shot_on stages once per box
# instead of copying them with every worktree (FC: maps/imported_dm, worlds_dm), never addons/ or links inside the project;
# (2) copy-backs use -rlt without -a (chgrp of another user's checkout ended rc 23), and pull_report tells a partial
# rsync whose files all arrived from one that lost files.
set -u
src=$(cd "$(dirname "$0")/.." && pwd)/tools/gpu.sh
fail=0
ck() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; fail=$((fail+1)); fi; }
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT

fns=$(sed -n '/^link_dirs() {$/,/^}$/p;/^pull_report() {$/,/^}$/p' "$src")$'\n'"$(grep '^PULL_RS=' "$src")"
mkdir -p "$tmp/maps-repo/maps/dm_box" "$tmp/maps-repo/worlds" "$tmp/addon/x" "$tmp/proj/maps" "$tmp/proj/addons" "$tmp/proj/inner"
: > "$tmp/maps-repo/maps/dm_box/a.glb"
ln -s "$tmp/maps-repo/maps" "$tmp/proj/maps/imported_dm"
ln -s "$tmp/maps-repo/worlds" "$tmp/proj/worlds_dm"
ln -s "$tmp/addon/x" "$tmp/proj/addons/x"
ln -s ../inner "$tmp/proj/maps/inner_link"          # points inside the project: copied as before
ln -s "$tmp/maps-repo/maps/dm_box/a.glb" "$tmp/proj/maps/file_link"   # a file, not a folder
out=$(bash -c "$fns"$'\n''link_dirs "$1/"' _ "$tmp/proj" | sort)
ck "link_dirs: the two map folder links, with their real targets" \
	'[ "$out" = "$(printf "maps/imported_dm\t%s\nworlds_dm\t%s" "$(readlink -f "$tmp/maps-repo/maps")" "$(readlink -f "$tmp/maps-repo/worlds")")" ]'

opts=$(bash -c "$fns"$'\n''echo "${PULL_RS[*]}"')
ck "copy-back options are -rlt without -a/-g/-o/-p, dir times omitted ($opts)" \
	'[[ $opts == *-rltz* && $opts == *--omit-dir-times* && $opts != *-a* ]]'
ck "no -az copy-back is left in shot_on" \
	'! sed -n "/^shot_on() {$/,/^}$/p" "$src" | grep -qE "rsync -az [^|]*\"\\\$HOST:[^\"]*\" \"\\\$(SHOT_DIR|d)/\""'
ck "shot_on stages link_dirs and excludes them from the copy" \
	'sed -n "/^shot_on() {$/,/^}$/p" "$src" | grep -q "done < <(link_dirs \"\$SHOT_DIR\")"'

mkdir -p "$tmp/pull/a"; echo x > "$tmp/pull/a/one.png"; echo x > "$tmp/pull/two.png"
rep() { BOX=box bash -c "$fns"$'\n''pull_report "$@"' _ "$@" 2>&1; }
r=$(rep 23 "the frames" "$tmp/pull" $'a/one.png\ntwo.png')
ck "rc 23 with every listed file present: attributes only ($r)" '[[ $r == *"all 2 file(s) came back"* ]]'
r=$(rep 23 "the frames" "$tmp/pull" $'a/one.png\nmissing.png\ntwo.png')
ck "rc 23 with a file missing: names it ($r)" '[[ $r == *"could not copy 1 of 3"*missing.png* ]]'
r=$(rep 12 "the frames" "$tmp/pull" "a/one.png")
ck "other rc: a real failure ($r)" '[[ $r == *"could not copy the frames back from box (rsync rc 12)"* ]]'
# A shot refusal nobody can wait out (disk full) is said without GPU_OFFER_VERBOSE, once; a busy box is not.
ref=$(sed -n '/^shot_refused() {$/,/^}$/p' "$src")
r=$(BOX=box SHOT_WAIT_DIR=$tmp bash -c "$ref"$'\n''shot_refused "BUSY only 8G disk free"; shot_refused "BUSY only 8G disk free"; shot_refused "BUSY both shot slots"' 2>&1)
ck "disk refusal said once, busy slots quiet ($r)" '[ "$r" = "gpu.sh: box refuses the frame: BUSY only 8G disk free" ]'
exit $((fail>0))
