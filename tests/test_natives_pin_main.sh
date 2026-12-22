#!/usr/bin/env bash
# tools/natives_pin.sh with the tag "main": the newest natives published at refs/natives/main, beside the pinned tag.
set -u
H="$(cd "$(dirname "$0")/.." && pwd)"; T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
export PROJECTS_DIR="$T/projects" GS_NATIVES_CACHE="$T/cache" GS_NATIVES_BASE="file://$T/rel"
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
plat=linux-x86_64; fails=0; n=0
ok_() { n=$((n+1)); if [ "$2" = 0 ]; then echo "ok   $1"; else echo "FAIL $1"; fails=$((fails+1)); fi; }
pinned() { "$H/tools/natives_pin.sh" gs-sim "$1" gs_sim 2>"$T/err"; }

O="$T/origin"; S="$PROJECTS_DIR/gs-sim"; G="$T/rel/gs-sim"
git init -q -b main "$O"; mkdir -p "$O/addons/gs_sim" "$O/rust" "$PROJECTS_DIR"
change() { echo "$1" > "$O/addons/gs_sim/gs_sim.gdextension"; echo "$1" > "$O/rust/lib.rs"; git -C "$O" add -A; git -C "$O" commit -qm "$1"; git -C "$O" rev-parse HEAD; }
A="$(change one)"; git clone -q "$O" "$S"
git init -q --bare "$G"; tree="$(git -C "$G" mktree </dev/null)"
publish() { # <source commit> <library contents>
    local c d z="$T/z"; c="$(echo "$1" | git -C "$G" commit-tree "$tree")"; git -C "$G" update-ref refs/natives/main "$c"
    d="$G/raw/$c"; mkdir -p "$d"; echo "$1" > "$d/COMMIT"
    rm -rf "$z"; mkdir -p "$z/addons/gs_sim/bin/$plat"; echo "$2" > "$z/addons/gs_sim/bin/$plat/libgs_sim.so"
    RAW="$d"; ZIP="$d/gs_sim-0.0.0-main.g${1:0:12}-$plat.zip"
    (cd "$z" && python3 -m zipfile -c "$ZIP" addons); (cd "$d" && sha256sum ./*.zip | sed 's| \./| |' > SHA256SUMS.natives)
}

pinned main >/dev/null; [ $? != 0 ] && grep -q "refs/natives/main" "$T/err"; ok_ "no published main build is an error" $?
publish "$A" libone; a="$(pinned main)"
[ "$(cat "$a/bin/$plat/libgs_sim.so")" = libone ] && [ "$(cat "$a/gs_sim.gdextension")" = one ]; ok_ "main gives the published library and that commit's files" $?
id="$(cut -d' ' -f1 "$a/bin/.natives-$plat")"
[[ "$id" == "main-${A:0:12}."* ]] && [ "$a" = "$GS_NATIVES_CACHE/gs-sim/$id/addons/gs_sim" ] && [ ! -s "$T/err" ]; ok_ "its stamp and directory name the build, with no warning" $?
mv "$ZIP" "$ZIP.gone"; [ "$(pinned main)" = "$a" ]; ok_ "an unchanged build is not downloaded again" $?; mv "$ZIP.gone" "$ZIP"
B="$(change two)"
[ "$(pinned main)" = "$a" ] && grep -q "WARNING gs-sim main is ahead" "$T/err"; ok_ "main ahead of its natives warns" $?
publish "$B" libtwo; b="$(pinned main)"
[ "$b" != "$a" ] && [ "$(cat "$b/bin/$plat/libgs_sim.so")" = libtwo ] && [ "$(cat "$b/gs_sim.gdextension")" = two ]; ok_ "a new build gets its own directory" $?
[ "$(pinned "$id")" = "$a" ] && [ "$(cat "$a/bin/$plat/libgs_sim.so")" = libone ]; ok_ "a build's id holds the older build" $?
C="$(change three)"; publish "$C" libthree; echo corrupt > "$ZIP"
c="$(pinned main)"; [ $? != 0 ] && [ -z "$c" ] && grep -q "checksum mismatch" "$T/err"; ok_ "a corrupt download is refused" $?
[ "$(ls -A "$GS_NATIVES_CACHE" | grep -c '^\.build')" = 0 ]; ok_ "nothing half built is left behind" $?
[ -z "$(git -C "$S" tag)" ]; ok_ "no tag is made" $?
echo "$((n-fails)) of $n passed"; [ "$fails" = 0 ]
