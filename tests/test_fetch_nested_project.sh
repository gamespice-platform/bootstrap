#!/bin/bash
# fetch_lock.sh: a pack mounted into a subfolder never leaves a project.godot there (Godot ignores a folder that holds one, so
# every model in it vanished from the export), whether it is new or an earlier fetch already wrote it. A pack into "" keeps its own.
# No network: python http.server fixture. Run: tests/test_fetch_nested_project.sh
set -uo pipefail
SRC="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
T="$(mktemp -d)"; PID=""; fail=0
trap 'kill $PID 2>/dev/null; rm -rf "$T"' EXIT
python3 -I - "$T" <<'PY'
import base64, hashlib, json, os, sys
t = sys.argv[1]; lock = []
for pid, into in (("o/zz-sub", "sub"), ("o/zz-root", "")):
    files = []; d = os.path.join(t, "cdn", "content", pid, "1.0.0")
    for rel, data in (("project.godot", b"cfg"), ("s/x.gd", b"extends Node"), ("a.glb", b"model " + pid.encode())):
        sha = hashlib.sha256(data).hexdigest(); os.makedirs(os.path.join(d, "objects", sha[:2]), exist_ok=True)
        open(os.path.join(d, "objects", sha[:2], sha), "wb").write(data); files.append({"path": rel, "sha256": sha, "size": len(data)})
    payload = base64.urlsafe_b64encode(json.dumps({"files": files}).encode()).decode().rstrip("=")
    m = json.dumps({"payload": payload}).encode(); open(os.path.join(d, "manifest.json"), "wb").write(m)
    lock.append({"id": pid, "version": "1.0.0", "manifest_sha256": hashlib.sha256(m).hexdigest(), "into": into, "kind": "store"})
os.makedirs(os.path.join(t, "repo")); json.dump({"format": 1, "origin": "http://127.0.0.1:18111/content", "packs": lock}, open(os.path.join(t, "repo", "content.lock.json"), "w"))
PY
(cd "$T/cdn" && exec python3 -m http.server 18111 --bind 127.0.0.1 >/dev/null 2>&1) & PID=$!
sleep 1
unset GS_CDN_URL GS_PACKS_FROM; F="$SRC/tools/fetch_lock.sh"; L="$T/repo/content.lock.json"
chk() { if [ "$2" = 0 ]; then echo "ok   $1"; else echo "FAIL $1"; fail=1; fi; }
"$F" "$L" --root "$T/repo" --cdn http://127.0.0.1:18111 >/dev/null 2>&1
[ -f "$T/repo/sub/a.glb" ] && [ ! -e "$T/repo/sub/project.godot" ]; chk "subfolder pack: models in, no project.godot" $?
[ -f "$T/repo/project.godot" ]; chk "root pack keeps its project.godot" $?
echo cfg > "$T/repo/sub/project.godot"; mkdir -p "$T/repo/sub/deep"; echo cfg > "$T/repo/sub/deep/project.godot"
"$F" "$L" --root "$T/repo" --cdn http://127.0.0.1:18111 2>&1 | grep -q "removed nested"
[ ! -e "$T/repo/sub/project.godot" ] && [ ! -e "$T/repo/sub/deep/project.godot" ]; chk "already-fetched copy (stamp present) is removed" $?
[ ! -e "$T/repo/sub/s/x.gd" ] && [ -f "$T/repo/s/x.gd" ]; chk "subfolder pack: no .gd (root pack keeps its own)" $?
mkdir -p "$T/repo/sub/s"; echo "extends Node" > "$T/repo/sub/s/x.gd"; rm -f "$T/repo/sub/.gs-pack"
"$F" "$L" --root "$T/repo" --cdn http://127.0.0.1:18111 >/dev/null 2>&1
[ ! -e "$T/repo/sub/s/x.gd" ]; chk "an earlier-fetched .gd is removed" $?
exit $fail
