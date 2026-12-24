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

# The scan cache is fitted to this tree (import_fit) and the sibling linked from is one that has outputs (2026-12-24).
rm -rf "$h/gpu/ws"; rm -f "$h/godot.calls"
imp() { printf 'source="res://assets/%s"\ndest_files=["res://.godot/imported/%s.ctex"]\n' "$1" "$1"; }
# cache <dir>: Godot's scan cache of its assets a..d, as an import there leaves it.
cache() {
	local n
	mkdir -p "$1/.godot/editor"
	{ echo "0123"; echo "::res://::1"; echo "::res://assets/::1"
	for n in a b c d; do
		echo "$n.png::Texture2D::1::$(stat -c %Y "$1/assets/$n.png")::$(stat -c %Y "$1/assets/$n.png.import")::1::::<><><>0<>0<>$(md5sum < "$1/assets/$n.png.import" | cut -d' ' -f1)<>res://.godot/imported/$n.png.ctex::"
	done; echo "s.gd::GDScript::2::5::0::1::::GSX<><><>0<>0<><>::"; } > "$1/.godot/editor/filesystem_cache10"
}
four() { local n; mkws "$1" "$2" x; for n in a b c d; do printf 'v%s' $n > "$h/gpu/ws/$1/$2/assets/$n.png"; imp $n.png > "$h/gpu/ws/$1/$2/assets/$n.png.import"; touch -d '2026-12-01 00:00' "$h/gpu/ws/$1/$2/assets/$n.png"; touch -d "$3" "$h/gpu/ws/$1/$2/assets/$n.png.import"; done; }
four full full '2026-12-02 00:00'
mkdir -p "$h/gpu/ws/full/full/.godot/imported"; for n in a b c d; do echo "out v$n" > "$h/gpu/ws/full/full/.godot/imported/$n.png.ctex"; done
echo '"class": &"GSX"' > "$h/gpu/ws/full/full/.godot/global_script_class_cache.cfg"; echo old-tree > "$h/gpu/ws/full/full/.godot/.gpu-imported"
cache "$h/gpu/ws/full/full"
# A newer one that only waited for its import, and one with a single output: neither is linked from.
mkws aaa aaa y; mkdir -p "$h/gpu/ws/aaa/aaa/.godot/imported"; cp "$h/gpu/ws/full/full/.godot/global_script_class_cache.cfg" "$h/gpu/ws/aaa/aaa/.godot/"
mkws bbb bbb y; mkdir -p "$h/gpu/ws/bbb/bbb/.godot/imported"; echo 1 > "$h/gpu/ws/bbb/bbb/.godot/imported/z.ctex"; cp "$h/gpu/ws/full/full/.godot/global_script_class_cache.cfg" "$h/gpu/ws/bbb/bbb/.godot/"
four new new '2026-12-20 00:00'
w=$h/gpu/ws/new/new; printf 'vB' > "$w/assets/b.png"; printf 'uid="other"\n' >> "$w/assets/c.png.import"; touch -d '2026-12-03 00:00' "$w/assets/b.png"
before=$(stat -c %Y "$w/assets/a.png.import")
out=$(step new new GPU_ADAPT_MODE=1 GPU_IMPORT_SLOTS=)
[[ $out == *"warm, linking full/full"* && $out == *"linked 4 import outputs"* ]] && ok "links from the stamped workspace, not from an empty or partial one" || bad "sibling: $out"
[[ $out == *"2 assets to test"* ]] && ok "unchanged assets are trusted; a changed asset and a changed .import are tested" || bad "todo: $out"
c=$w/.godot/editor/filesystem_cache10
[[ $(awk -F:: '$1=="a.png"{print $5}' "$c") == "$before" && $(awk -F:: '$1=="b.png"{print $5}' "$c") == 0 && $(awk -F:: '$1=="c.png"{print $5}' "$c") == 0 ]] &&
	ok "the cache carries this tree's .import mtimes, 0 for what must be tested" || bad "fit: $(cat "$c")"
! grep -q GDScript "$c" && ok "a sibling's scripts are left out of the cache" || bad "scripts kept"
grep -q GDScript "$h/gpu/ws/full/full/.godot/editor/filesystem_cache10" && ok "the sibling's own cache is untouched" || bad "sibling cache changed"
rm "$w/.godot/imported/d.png.ctex"
n=$(cd "$w" && eval "$(sed -n '/^import_fit() {/,/^}/p' "$src")" && cache "$w" && import_fit .godot/editor/filesystem_cache10)
[[ $n == 1 && $(awk -F:: '$1=="d.png"{print $5}' "$c") == 0 ]] && ok "an asset whose output is missing is tested" || bad "missing output: $n"

# Mode 1: only an import with much to test takes a heavy slot.
rm -rf "$h/gpu/ws/new"
( exec 9>>"$h/gpu/suite/importslot.1.lock"; flock 9; exec sleep 30 ) & pids+=($!); sleep 0.3
four light light '2026-12-21 00:00'
out=$(step light light GPU_ADAPT_MODE=1 GPU_IMPORT_SLOTS= GPU_IMPORT_HEAVY_SLOTS=1 GPU_IMPORT_HEAVY_N=2 GPU_IMPORT_LOCK_WAIT=2)
[[ $out == *", 0 assets to test"* && $out == *rc=0* ]] && ok "a light import needs no slot" || bad "light: $out"
four heavy heavy '2026-12-21 00:00'; touch "$h/gpu/ws/heavy/heavy/assets/"*.png
out=$(step heavy heavy GPU_ADAPT_MODE=1 GPU_IMPORT_SLOTS= GPU_IMPORT_HEAVY_SLOTS=1 GPU_IMPORT_HEAVY_N=2 GPU_IMPORT_LOCK_WAIT=2)
[[ $out == *"BUSY no import slot"* && $out == *rc=75* ]] && ok "a heavy import waits for a heavy slot" || bad "heavy: $out"
exit $fail
