#!/usr/bin/env bash
# gpu.sh REMOTE_SUITE's import step (2026-12-15, weapon-polish-loop-1): a workspace already stamped with the import of its
# tree skips the import, a second workspace of the same tree clones that .godot instead of importing, a warm import (a
# complete workspace of the game exists) never waits on the per-game lock, and a cold one still does (given back after
# GPU_IMPORT_LOCK_WAIT). Runs the step cut out of gpu.sh with a fake godot that counts its calls.
set -u
here=$(cd "$(dirname "$0")/.." && pwd)
src=$here/tools/gpu.sh
snip=$(awk '/^read -r -d .. REMOTE_SUITE <</ {rs=1} rs && /^if \[ "\$kind" != tool \]; then$/ {p=1} p && /^\[ "\$kind" = tool \] && export PATH/ {exit} p {print}' "$src")
[[ $snip == *import_clone*tkey* ]] || { echo "FAIL could not cut the import step out of $src"; exit 1; }
h=$(mktemp -d); pids=()
cleanup() { local p; for p in "${pids[@]}"; do kill "$p" 2>/dev/null; done; wait 2>/dev/null; rm -rf "$h"; }
trap cleanup EXIT
fail=0
ok() { echo "ok   $1"; }
bad() { echo "FAIL $1"; fail=1; }
mkdir -p "$h/gpu/suite" "$h/gpu/bin"
cat > "$h/gpu/bin/godot" <<'G'
#!/usr/bin/env bash
echo "$PWD" >> "$HOME/godot.calls"
mkdir -p .godot/imported
for f in assets/*.png; do [ -e "$f" ] && echo "out $(cat "$f")" > ".godot/imported/${f##*/}.ctex"; done
echo '"class": &"GSX"' > .godot/global_script_class_cache.cfg
echo uid > .godot/uid_cache.bin
# Like godot, the import rewrites each .import file for this project (path= carries the md5 of its res:// path).
for f in assets/*.import; do [ -e "$f" ] && { sed -i '/^dest=/d' "$f"; echo "dest=${PWD##*/}" >> "$f"; }; done
exit 0
G
chmod +x "$h/gpu/bin/godot"
printf '%s\n' "$snip" > "$h/step.sh"
# mkws <wsid> <project> <content>: a workspace of game "G" whose one asset holds <content>.
mkws() {
	local d=$h/gpu/ws/$1/$2
	mkdir -p "$d/assets"; printf 'config/name="G"\n' > "$d/project.godot"
	printf '%s' "$3" > "$d/assets/a.png"; touch -d '2026-12-01 00:00' "$d/assets/a.png" "$d/project.godot" "$d/assets" "$d"
}
# step <wsid> <project> [env...]: the import step as REMOTE_SUITE runs it there; prints its output and "rc=N".
step() {
	local wsid=$1 project=$2; shift 2
	( cd "$h/gpu/ws/$wsid/$project" && env HOME="$h" kind=game wsid="$wsid" project="$project" ws="$h/gpu/ws/$wsid" sibs=, \
		GODOT="$h/gpu/bin/godot" GPU_IMPORT_SLOTS=2 "$@" timeout 30 bash -c '
		who=me; share_take() { echo take >> "$HOME/godot.locks"; }; share_park() { echo park >> "$HOME/godot.locks"; }; in_slice() { echo godot >> "$HOME/godot.locks"; "$@"; }; import_heal() { echo 0; }; import_missing() { echo 0; }; f=200
		. "$HOME/step.sh"; echo "rc=0"' 2>&1 ) || echo "rc=$?"
}
calls() { [ -f "$h/godot.calls" ] && wc -l < "$h/godot.calls" || echo 0; }

mkws p p one
out=$(step p p)
[[ $(calls) == 1 && -f $h/gpu/ws/p/p/.godot/.gpu-imported && ! -e $h/gpu/ws/p/p/.godot/.gpu-import-incomplete ]] &&
	ok "first import runs, stamps the tree, clears the marker" || bad "first import: calls=$(calls) $out"

out=$(step p p)
[[ $(calls) == 1 && $out == *"already the import of this tree"* && $out == *rc=0* ]] && ok "same workspace, same tree: import skipped" || bad "skip: calls=$(calls) $out"

[[ $(paste -sd' ' "$h/godot.locks") == "take godot park" ]] &&
	ok "the box's lock is held for the godot import alone, and not for a skipped one" || bad "lock order: $(paste -sd' ' "$h/godot.locks")"

mkws 'p~2' p one
out=$(step 'p~2' p)
a=$h/gpu/ws/p/p/.godot/imported/a.png.ctex b=$h/gpu/ws/p~2/p/.godot/imported/a.png.ctex
[[ $(calls) == 1 && $out == *"cloned .godot of the same tree"* && -f $b && $(stat -c %i "$a") == $(stat -c %i "$b") ]] &&
	ok "second workspace of the same tree: clones (outputs hard-linked), no import" || bad "clone: calls=$(calls) $out"
[[ -f $h/gpu/ws/p~2/p/.godot/global_script_class_cache.cfg && ! -e $h/gpu/ws/p~2/p/.godot/.gpu-import-incomplete ]] &&
	ok "the clone is complete (class cache, no marker)" || bad "clone incomplete"

# A different godot binary or sibling set is another import.
out=$(step 'p~2' p sibs=gs_x=abc)
[[ $(calls) == 2 ]] && ok "other sibling versions: imports again" || bad "sibs key: calls=$(calls) $out"

# Warm: another tree of the game while someone holds the per-game lock: imports at once.
(exec 9>>"$h/gpu/suite/import.G.lock"; flock 9; exec sleep 30) & pids+=($!); sleep 0.3
mkws q q second-tree
t0=$SECONDS; out=$(step q q GPU_IMPORT_LOCK_WAIT=20)
[[ $(calls) == 3 && $((SECONDS - t0)) -lt 10 && $out == *warm* ]] && ok "warm import does not wait on the per-game lock" || bad "warm: calls=$(calls) $((SECONDS - t0))s $out"

# Cold: no complete workspace of the game, per-game lock held: waits, given back (75) after GPU_IMPORT_LOCK_WAIT.
for d in "$h"/gpu/ws/*/*/.godot; do : > "$d/.gpu-import-incomplete"; done
mkws r r three
out=$(step r r GPU_IMPORT_LOCK_WAIT=2)
[[ $(calls) == 3 && $out == *"BUSY another import of r"* && $out == *rc=75* ]] && ok "cold import waits on the per-game lock (75 after the wait)" || bad "cold: calls=$(calls) $out"

# Cold waiter turns warm once a complete workspace appears.
( sleep 2; rm -f "$h/gpu/ws/q/q/.godot/.gpu-import-incomplete" ) & pids+=($!)
out=$(step r r GPU_IMPORT_LOCK_WAIT=20)
[[ $(calls) == 4 && $out == *"warm, linking q/q"* ]] && ok "a cold waiter goes on warm when a sibling completes" || bad "cold->warm: calls=$(calls) $out"

# A changed tree in a stamped workspace imports again.
rm -f "$h"/gpu/ws/*/*/.godot/.gpu-import-incomplete
printf 'four' > "$h/gpu/ws/p/p/assets/a.png"
out=$(step p p)
[[ $(calls) == 5 && $(cat "$h/gpu/ws/p/p/.godot/imported/a.png.ctex") == "out four" ]] && ok "changed tree: imports again" || bad "changed: calls=$(calls) $out"

# *.import files count by content: an agent re-importing a linked shared checkout rewrites them unchanged (new mtime).
printf 'uid="a"\n' > "$h/gpu/ws/p/p/assets/a.png.import"
out=$(step p p)
touch -d '2026-12-14 00:00' "$h/gpu/ws/p/p/assets/a.png.import"
out=$(step p p)
[[ $(calls) == 6 && $out == *"already the import of this tree"* ]] && ok "a .import file rewritten unchanged: still skipped" || bad "import mtime: calls=$(calls) $out"
printf 'uid="b"\n' > "$h/gpu/ws/p/p/assets/a.png.import"
out=$(step p p)
[[ $(calls) == 7 ]] && ok "a .import file with new content (same size): imports again" || bad "import content: calls=$(calls) $out"

# Another workspace with the tree p started from (the .import files as uploaded): clones, takes p's rewritten .import files.
mkdir -p "$h/gpu/ws/p~3/p/assets"; cp -a "$h/gpu/ws/p/p/project.godot" "$h/gpu/ws/p~3/p/"; cp -a "$h/gpu/ws/p/p/assets/a.png" "$h/gpu/ws/p~3/p/assets/"
printf 'uid="b"\n' > "$h/gpu/ws/p~3/p/assets/a.png.import"
out=$(step 'p~3' p)
[[ $(calls) == 7 && $out == *"cloned .godot of the same tree from p/p"* && $(cat "$h/gpu/ws/p~3/p/assets/a.png.import") == *dest=p* ]] &&
	ok "the tree an import started from: clones, with the import's .import files" || bad "pre-key clone: calls=$(calls) $out"
out=$(step 'p~3' p)
[[ $(calls) == 7 && $out == *"already the import of this tree"* ]] && ok "the clone is stamped with the tree after the import" || bad "clone stamp: calls=$(calls) $out"

# GPU_IMPORT_REUSE=0: always imports.
out=$(step p p GPU_IMPORT_REUSE=0)
[[ $(calls) == 8 ]] && ok "GPU_IMPORT_REUSE=0 always imports" || bad "reuse off: calls=$(calls) $out"

# SEED_WS never hands the stamp on.
grep -q 'rm -rf "$tmp/test-logs".*"$tmp/.gpu-imported"' "$src" && ok "SEED_WS drops the stamp" || bad "SEED_WS keeps the stamp"
exit $fail
