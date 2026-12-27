#!/bin/bash
# Local test of bootstrap.sh's fetch_addon_locks: an addon repo whose binaries are out of git (source.lock.json, content.lock.json
# entries "into" addons/...) gets them restored when a game links it; a pack-shaped entry is left alone; a dead CDN warns and returns 1.
# Fixture CDN is python http.server on loopback; nothing published. Run: tests/test_addon_lock.sh
set -uo pipefail
SRC="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
T="$(mktemp -d)"; PIDS=(); pass=0; fail=0
trap 'kill "${PIDS[@]}" 2>/dev/null; rm -rf "$T"' EXIT
ok() { if [ "$2" = 0 ]; then pass=$((pass + 1)); else fail=$((fail + 1)); echo "FAIL: $1"; fi; }

python3 -I - "$T" <<'PY'
import base64, hashlib, json, os, sys
t = sys.argv[1]; root = os.path.join(t, "cdn")
def pack(pid, files):
    d = os.path.join(root, "content", pid, "1.0.0"); os.makedirs(d)
    ents = []
    for path, data in files.items():
        sha = hashlib.sha256(data).hexdigest(); os.makedirs(os.path.join(d, "objects", sha[:2]), exist_ok=True)
        open(os.path.join(d, "objects", sha[:2], sha), "wb").write(data)
        ents.append({"path": path, "sha256": sha, "size": len(data)})
    payload = base64.urlsafe_b64encode(json.dumps({"files": ents}).encode()).decode().rstrip("=")
    m = json.dumps({"payload": payload}).encode(); open(os.path.join(d, "manifest.json"), "wb").write(m)
    return hashlib.sha256(m).hexdigest()
def lock(repo, name, entries):
    os.makedirs(os.path.join(t, "proj", repo, "addons", "zz_demo"), exist_ok=True)
    json.dump({"format": 1, "origin": "http://127.0.0.1:18201/content", "packs": entries}, open(os.path.join(t, "proj", repo, name), "w"))
h = pack("o/demo-source", {"addons/zz_demo/assets/zz_m4.glb": b"glb-bytes"})
lock("demo-weapons", "source.lock.json", [{"id": "o/demo-source", "version": "1.0.0", "manifest_sha256": h, "into": "", "kind": "store"}])
h2 = pack("o/demo-models", {"m.glb": b"model"})
h3 = pack("o/demo-runtime", {"x.glb": b"runtime"})
lock("demo-fc", "content.lock.json", [{"id": "o/demo-models", "version": "1.0.0", "manifest_sha256": h2, "into": "addons/zz_demo/models", "kind": "store"},
                                       {"id": "o/demo-runtime", "version": "1.0.0", "manifest_sha256": h3, "into": "assets", "kind": "store"}])
PY
(cd "$T/cdn" && exec python3 -m http.server 18201 --bind 127.0.0.1 >/dev/null 2>&1) & PIDS+=($!)
sleep 1
unset GS_CDN_URL GS_PACKS_FROM
RED=''; YLW=''; OFF=''
warn() { printf '%-22s %s\n' "$1" "$2"; }
REPO_DIR="$T/gs-bootstrap"; mkdir -p "$REPO_DIR" && cp -r "$SRC/tools" "$REPO_DIR/"
PROJECTS_DIR="$T/proj"
eval "$(sed -n '/^restore_pinned_imports()/,/^}/p; /^ADDON_LOCKS_DONE=/,/^}/p' "$SRC/bootstrap.sh")"
declare -F fetch_addon_locks >/dev/null; ok "fetch_addon_locks is in bootstrap.sh" $?

fetch_addon_locks zz demo-weapons >/dev/null 2>&1; ok "source.lock.json restores the file" $?
[ "$(cat "$PROJECTS_DIR/demo-weapons/addons/zz_demo/assets/zz_m4.glb" 2>/dev/null)" = glb-bytes ]; ok "zz_m4.glb has the pinned bytes" $?
fetch_addon_locks zz demo-fc >/dev/null 2>&1; ok "content.lock.json addons/ entry fetched" $?
[ "$(cat "$PROJECTS_DIR/demo-fc/addons/zz_demo/models/m.glb" 2>/dev/null)" = model ]; ok "addons/ entry has its file" $?
[ ! -e "$PROJECTS_DIR/demo-fc/assets" ]; ok "pack-shaped entry (into assets) is not fetched" $?

# Once per repo per run: a second call does nothing, even with the file gone.
rm -f "$PROJECTS_DIR/demo-weapons/addons/zz_demo/assets/zz_m4.glb"
fetch_addon_locks zz demo-weapons >/dev/null 2>&1; [ ! -e "$PROJECTS_DIR/demo-weapons/addons/zz_demo/assets/zz_m4.glb" ]; ok "second call in one run is skipped" $?
ADDON_LOCKS_DONE=" "; rm -f "$PROJECTS_DIR/demo-weapons/.gs-pack"
fetch_addon_locks zz demo-weapons >/dev/null 2>&1; [ -f "$PROJECTS_DIR/demo-weapons/addons/zz_demo/assets/zz_m4.glb" ]; ok "a new run restores a deleted file" $?

# A file edited since the lock was written (stale pin) is never overwritten.
ADDON_LOCKS_DONE=" "; echo edited > "$PROJECTS_DIR/demo-weapons/addons/zz_demo/assets/zz_m4.glb"; rm -f "$PROJECTS_DIR/demo-weapons/.gs-pack"
fetch_addon_locks zz demo-weapons >/dev/null 2>&1
[ "$(cat "$PROJECTS_DIR/demo-weapons/addons/zz_demo/assets/zz_m4.glb")" = edited ]; ok "existing (edited) file is kept" $?

# A dead CDN: warns, returns 1.
rm -rf "$PROJECTS_DIR/demo-weapons/addons/zz_demo/assets" "$PROJECTS_DIR/demo-weapons/.gs-pack"; ADDON_LOCKS_DONE=" "
out="$(GS_CDN_URL=http://127.0.0.1:1 fetch_addon_locks zzgame demo-weapons 2>&1)"; rc=$?
[ "$rc" = 1 ]; ok "dead CDN returns 1" $?
echo "$out" | grep -q "fetching demo-weapons/source.lock.json failed"; ok "dead CDN warns by name" $?

# A tracked .import the source lock lists and an old pack overwrote comes back from git; one it does not list stays.
W="$PROJECTS_DIR/demo-weapons"; A="$W/addons/zz_demo/assets"; mkdir -p "$A"
echo handling=2 > "$A/zz_m4.glb.import"; echo mine=1 > "$A/other.glb.import"
git -C "$W" init -q && git -C "$W" add -f "$A" && git -C "$W" -c user.name=t -c user.email=t@example.invalid -c core.hooksPath=/dev/null commit -qm t
sed -i 's|"packs"|"source_files": {"o/demo-source": {"addons/zz_demo/assets/zz_m4.glb.import": "x"}}, "packs"|' "$W/source.lock.json"
echo handling=1 > "$A/zz_m4.glb.import"; echo mine=2 > "$A/other.glb.import"; ADDON_LOCKS_DONE=" "
out="$(fetch_addon_locks zzgame demo-weapons 2>&1)"
[ "$(cat "$A/zz_m4.glb.import")" = handling=2 ]; ok "stale pinned .import is restored from git" $?
[ "$(cat "$W/.godot/replaced-imports/addons/zz_demo/assets/zz_m4.glb.import" 2>/dev/null)" = handling=1 ]; ok "the replaced copy is kept" $?
[ "$(cat "$A/other.glb.import")" = mine=2 ]; ok "an unlisted .import is left alone" $?
echo "$out" | grep -q "restored 1 stale .import"; ok "the restore is reported" $?
grep -q 'Restore-PinnedImports \$proj \$d' "$SRC/bootstrap.ps1"; ok "ps1 restores pinned imports" $?

# Wiring: link_addons fetches before linking, export refuses on a failed fetch.
grep -q 'fetch_addon_locks "$proj" "$src"' "$SRC/bootstrap.sh"; ok "link_addons calls it" $?
grep -q 'fetch_addon_locks "$proj" "$asrc"' "$SRC/bootstrap.sh" && grep -q GS_EXPORT_ALLOW_MISSING "$SRC/bootstrap.sh"; ok "export gate present" $?
grep -q 'Get-AddonLocks \$proj \$src' "$SRC/bootstrap.ps1" && grep -q 'Get-AddonLocks \$proj (Get-AddonSource' "$SRC/bootstrap.ps1"; ok "ps1 link and export gate present" $?
echo "addon lock: $pass passed, $fail failed"; [ "$fail" = 0 ]
