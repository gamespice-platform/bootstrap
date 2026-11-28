#!/bin/bash
# Offline test of `bootstrap.sh --map-get`: single maps from the pack repos' locks into <game>/maps/dev, maps.dev.lock,
# versions, errors, the .git/info/exclude lines, the export filter and the export hide. A python http.server serves the
# fixture CDN; nothing leaves the machine. Run: tests/test_map_get.sh
set -uo pipefail
SRC="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
T="$(mktemp -d)"; pass=0; fail=0; PORT=18131
trap 'kill "$PID" 2>/dev/null; rm -rf "$T"' EXIT
ok() { if [ "$2" = 0 ]; then pass=$((pass + 1)); else fail=$((fail + 1)); echo "FAIL: $1"; fi; }

# Fixture: maps 1.0.1 and 1.0.2 of gamemann/cp-orange-x3 (lock pins 1.0.2), dm-lava, surf-ice (surf repo), each a store pack.
python3 -I - "$T" "$PORT" <<'PY'
import base64, hashlib, json, os, sys
T, port = sys.argv[1], sys.argv[2]
cdn = os.path.join(T, "cdn", "content")
def pack(mid, ver, files):
    d = os.path.join(cdn, mid, ver); fl = []
    for path, data in files.items():
        sha = hashlib.sha256(data).hexdigest(); os.makedirs(os.path.join(d, "objects", sha[:2]), exist_ok=True)
        open(os.path.join(d, "objects", sha[:2], sha), "wb").write(data)
        fl.append({"path": path, "sha256": sha, "size": len(data)})
    pl = base64.urlsafe_b64encode(json.dumps({"files": fl}).encode()).decode().rstrip("=")
    m = json.dumps({"payload": pl}).encode(); open(os.path.join(d, "manifest.json"), "wb").write(m)
    return hashlib.sha256(m).hexdigest()
def entry(name, ver, files):
    return {"id": "gamemann/" + name, "into": "maps/" + name, "kind": "store", "version": ver, "optional": True,
            "manifest_sha256": pack("gamemann/" + name, ver, files)}
origin = "http://127.0.0.1:%s/content" % port
pack("gamemann/cp-orange-x3", "1.0.1", {"worlds/a.txt": b"old map"})
dm = [entry("cp-orange-x3", "1.0.2", {"worlds/a.txt": b"new map"}), entry("dm-lava", "1.0.2", {"worlds/l.txt": b"lava"})]
surf = [entry("surf-ice", "1.2.5", {"worlds/s.txt": b"ice"})]
for repo, packs in (("fc-dm-maps", dm), ("fc-surf-dm-maps", surf)):
    os.makedirs(os.path.join(T, "proj", repo))
    json.dump({"format": 1, "origin": origin, "mirrors": [], "packs": packs}, open(os.path.join(T, "proj", repo, "content.lock.json"), "w"))
PY
(cd "$T/cdn" && exec python3 -m http.server "$PORT" --bind 127.0.0.1 >/dev/null 2>&1) & PID=$!
sleep 1
G="$T/proj/game-fatal-contact"; mkdir -p "$G"; git -C "$G" init -q
export GS_PROJECTS="$T/proj" GS_CDN_URL="http://127.0.0.1:$PORT" GS_FETCH_JOBS=2
unset GS_PACKS_FROM GS_CDN_PIN
B() { "$SRC/bootstrap.sh" "$@" 2>"$T/err" >"$T/out"; local r=$?; [ -n "${DBG:-}" ] && { cat "$T/err" "$T/out" >&2; }; return $r; }
has() { grep -q -- "$1" "$T/err" "$T/out"; }

B --map-get fc-dm-maps/orange_x3; rc=$?
[ $rc = 0 ] && [ "$(cat "$G/maps/dev/cp-orange-x3/worlds/a.txt")" = "new map" ]; ok "pack/map, underscore and no mode prefix, latest" $?
[ ! -e "$G/maps/dev/dm-lava" ] && [ ! -e "$G/maps/dev/surf-ice" ]; ok "only the named map is fetched" $?
grep -qxF /maps/dev "$G/.git/info/exclude" && grep -qxF /maps.dev.lock "$G/.git/info/exclude"; ok "maps/dev and maps.dev.lock are git-excluded" $?
[ -z "$(git -C "$G" status --porcelain)" ]; ok "git sees nothing new in the game" $?
python3 -I -c 'import json,sys;d=json.load(open(sys.argv[1]));p=d["packs"];sys.exit(0 if len(p)==1 and p[0]["version"]=="1.0.2" and p[0]["manifest_sha256"] else 1)' "$G/maps.dev.lock"; ok "maps.dev.lock records version and manifest hash" $?

B --map-get gamemann/fc-surf-dm-maps/surf-ice dm-lava; rc=$?
[ $rc = 0 ] && [ -f "$G/maps/dev/surf-ice/worlds/s.txt" ] && [ -f "$G/maps/dev/dm-lava/worlds/l.txt" ] && [ -f "$G/maps/dev/cp-orange-x3/worlds/a.txt" ]; ok "owner/pack/map and a bare name, earlier maps kept" $?
[ "$(python3 -I -c 'import json,sys;print(len(json.load(open(sys.argv[1]))["packs"]))' "$G/maps.dev.lock")" = 3 ]; ok "maps.dev.lock accumulates" $?

B --map-get fc-dm-maps/cp-orange-x3@1.0.1; rc=$?
[ $rc = 0 ] && [ "$(cat "$G/maps/dev/cp-orange-x3/worlds/a.txt")" = "old map" ]; ok "@version pins an older version over the existing files" $?
B --map-get fc-dm-maps/cp-orange-x3 --map-version 1.0.1; [ $? = 0 ] && [ "$(cat "$G/maps/dev/cp-orange-x3/worlds/a.txt")" = "old map" ]; ok "--map-version" $?
rm -rf "$G/maps/dev"; B --map-get; rc=$?
[ $rc = 0 ] && [ "$(cat "$G/maps/dev/cp-orange-x3/worlds/a.txt")" = "old map" ] && [ -f "$G/maps/dev/surf-ice/worlds/s.txt" ]; ok "bare --map-get replays maps.dev.lock exactly" $?
B --map-get fc-dm-maps/cp-orange-x3@latest; [ $? = 0 ] && [ "$(cat "$G/maps/dev/cp-orange-x3/worlds/a.txt")" = "new map" ]; ok "@latest moves a pinned map back to the lock's entry" $?

cp "$G/maps.dev.lock" "$T/before.lock"
B --map-get fc-dm-maps/cp-orange-x3@9.9.9; rc=$?
[ $rc != 0 ] && has "not on the CDN"; ok "unknown version: one clear error" $?
B --map-get fc-dm-maps/no-such-map; rc=$?
[ $rc != 0 ] && has "unknown map 'no-such-map'"; ok "unknown map: one clear error" $?
B --map-get fc-nope-maps/dm-lava; rc=$?
[ $rc != 0 ] && has "unknown pack 'fc-nope-maps'"; ok "unknown pack: one clear error" $?
B --map-get fc-dm-maps/surf-ice; [ $? != 0 ] && has "unknown map 'surf-ice'"; ok "a map of the other pack is unknown in this one" $?
B --map-get fc-dm-maps@1.0.1; [ $? != 0 ] && has "whole pack"; ok "a version on a whole pack is refused" $?
cmp -s "$G/maps.dev.lock" "$T/before.lock"; ok "failed requests leave maps.dev.lock alone" $?

# Whole pack
rm -rf "$G/maps/dev" "$G/maps.dev.lock"; B --map-get zees-games/fc-dm-maps
[ -f "$G/maps/dev/dm-lava/worlds/l.txt" ] && [ -f "$G/maps/dev/cp-orange-x3/worlds/a.txt" ] && [ ! -e "$G/maps/dev/surf-ice" ]; ok "owner/pack fetches the whole pack" $?

# Export filter and hide
cat > "$G/export_presets.cfg" <<'EOF'
[preset.0]
name="Linux x86_64"
exclude_filter="docs/*"
[preset.0.options]
custom_template/release=""
EOF
B --map-get dm-lava
grep -qxF 'exclude_filter="docs/*, maps/imported/*, maps/imported_dm/*, maps/dev/*"' "$G/export_presets.cfg"; ok "maps/dev/* is added to the export filter" $?
sed -n '/^# --- Release export /,/^# --- Modes /p' "$SRC/bootstrap.sh" > "$T/exp.sh"
( RED=; YLW=; DIM=; OFF=; . "$T/exp.sh" 2>/dev/null
  hide_map_folders "$G" 2>/dev/null; [ ! -e "$G/maps/dev" ] && [ -d "$G/maps/.dev.gs-export-hidden" ] || exit 1
  restore_map_folders "$G"; [ -d "$G/maps/dev/dm-lava" ] || exit 2
  GS_IMPORT_MAPS=1 hide_map_folders "$G" 2>/dev/null; [ -d "$G/maps/dev" ] ); ok "export hides maps/dev, restores it, GS_IMPORT_MAPS=1 keeps it" $?

echo "map-get: $pass passed, $fail failed"
[ "$fail" = 0 ]
