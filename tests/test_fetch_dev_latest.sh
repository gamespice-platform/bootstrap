#!/bin/bash
# Dev latest in fetch_lock.sh, and in fetch_lock.ps1 where pwsh exists: a non-prod CDN's "-dev.N" latest.json replaces a pack's pin,
# GS_CDN_PIN=1 keeps it, a non-dev latest keeps it, a store entry takes only a newer one, the lock is never written. No network.
set -u
SRC="$(cd "$(dirname "$0")/.." && pwd)"; T="$(mktemp -d)"; pid=""; pid2=""
trap '[ -n "$pid" ] && kill "$pid" 2>/dev/null; [ -n "$pid2" ] && kill "$pid2" 2>/dev/null; rm -rf "$T"' EXIT
unset GS_CDN_URL GS_PACKS_FROM GS_CDN_PIN
pass=0; fail=0
ok() { if [ "$2" = 0 ]; then pass=$((pass + 1)); else fail=$((fail + 1)); echo "FAIL: $1"; fi; }
mkdir -p "$T/boot" "$T/repo"; cp -r "$SRC/tools" "$T/boot/tools"   # a copy, so no real .env is read
python3 -I - "$T" <<'PY'
import base64, hashlib, json, os, sys
t = sys.argv[1]
def pack(pid, ver):
    data = ("%s %s\n" % (pid, ver)).encode(); sha = hashlib.sha256(data).hexdigest()
    d = os.path.join(t, "cdn/content", pid, ver); os.makedirs(os.path.join(d, "objects", sha[:2]))
    open(os.path.join(d, "objects", sha[:2], sha), "wb").write(data)
    pay = json.dumps({"files": [{"path": "a.txt", "sha256": sha, "size": len(data)}]}).encode()
    man = json.dumps({"payload": base64.urlsafe_b64encode(pay).decode().rstrip("=")}).encode()
    open(os.path.join(d, "manifest.json"), "wb").write(man)
    return hashlib.sha256(man).hexdigest()
lock = []
for name, latest, kind in (("zz-dev", "1.0.1-dev.2", "pack"), ("zz-rel", "1.0.1", "pack"), ("zz-art", "1.0.1-dev.2", "store"), ("zz-old", "0.9.0-dev.1", "store")):
    pid = "o/" + name
    sha = pack(pid, "1.0.0"); pack(pid, latest)
    json.dump({"version": latest}, open(os.path.join(t, "cdn/content", pid, "latest.json"), "w"))
    lock.append({"id": pid, "version": "1.0.0", "manifest_sha256": sha, "into": "." + name, "kind": kind})
json.dump({"format": 1, "packs": lock}, open(os.path.join(t, "repo/content.lock.json"), "w"))
PY
L="$T/repo/content.lock.json"; cp "$L" "$T/lock.orig"; CDN=http://127.0.0.1:18141
python3 -I -m http.server 18141 --bind 127.0.0.1 --directory "$T/cdn" >"$T/server.log" 2>&1 & pid=$!
for _ in $(seq 50); do curl -fsS "$CDN/" >/dev/null 2>&1 && break; sleep 0.1; done

run() {   # <label> <command...>
    local n="$1" rc; shift
    rm -rf "$T/packs" "$T/repo/.zz-art" "$T/repo/.zz-old"
    "$@" >"$T/out" 2>&1; rc=$?
    ok "$n: exit 0 ($rc)" "$rc"
    grep -qx 'dev-latest o/zz-dev 1.0.0 -> 1.0.1-dev.2 (unpinned, lock untouched)' "$T/out"; ok "$n: dev-latest line" $?
    [ "$(grep -c '^dev-latest ' "$T/out")" = 2 ]; ok "$n: only the -dev pack and the newer -dev store are replaced" $?
    grep -q ' dev-latest$' "$T/packs/o/zz-dev/1.0.1-dev.2/.gs-pack"; ok "$n: dev version mirrored and stamped" $?
    [ -d "$T/packs/o/zz-rel/1.0.0" ] && [ ! -e "$T/packs/o/zz-rel/1.0.1" ]; ok "$n: a non-dev latest keeps the pin" $?
    grep -q ' 1\.0\.1-dev\.2 ' "$T/repo/.zz-art/.gs-pack"; ok "$n: a store takes a newer -dev" $?
    grep -q ' 1\.0\.0 ' "$T/repo/.zz-old/.gs-pack"; ok "$n: a store never steps back" $?
    cmp -s "$L" "$T/lock.orig"; ok "$n: lock not written" $?
    rm -rf "$T/packs"
    GS_CDN_PIN=1 "$@" >"$T/out" 2>&1; rc=$?
    ok "$n GS_CDN_PIN=1: exit 0 ($rc)" "$rc"
    [ -d "$T/packs/o/zz-dev/1.0.0" ] && [ ! -e "$T/packs/o/zz-dev/1.0.1-dev.2" ] && ! grep -q '^dev-latest ' "$T/out"; ok "$n GS_CDN_PIN=1: pins kept" $?
}
run sh timeout 60 "$T/boot/tools/fetch_lock.sh" "$L" --cdn "$CDN" --packs "$T/packs"
if command -v pwsh >/dev/null; then
    run ps1 timeout 120 pwsh -NoProfile -NonInteractive -File "$T/boot/tools/fetch_lock.ps1" "$L" -Cdn "$CDN" -Packs "$T/packs"
else
    echo "test_fetch_dev_latest (ps1): no pwsh, skipped"
fi
# A latest.json that answers 429 (or 5xx) must fail the pack, never install the lock's old pin; 404 keeps the pin.
cat >"$T/limited.py" <<'PY'
import functools, http.server, sys
class H(http.server.SimpleHTTPRequestHandler):
    def do_GET(self):
        code = 429 if self.path.endswith("/zz-art/latest.json") else 404 if self.path.endswith("/zz-rel/latest.json") else 0
        if not code: return super().do_GET()
        self.send_response(code); self.send_header("Retry-After", "1"); self.end_headers()
http.server.ThreadingHTTPServer(("127.0.0.1", 18142), functools.partial(H, directory=sys.argv[1])).serve_forever()
PY
python3 -I "$T/limited.py" "$T/cdn" >"$T/limited.log" 2>&1 & pid2=$!
for _ in $(seq 50); do curl -fsS http://127.0.0.1:18142/ >/dev/null 2>&1 && break; sleep 0.1; done
limited() {   # <label> <command...>
    local n="$1" rc; shift
    rm -rf "$T/packs" "$T/repo/.zz-art" "$T/repo/.zz-old"
    "$@" >"$T/out" 2>&1; rc=$?
    [ "$rc" = 1 ]; ok "$n 429: exit 1 ($rc)" $?
    grep -q 'FAILED.*o/zz-art' "$T/out"; ok "$n 429: reported" $?
    [ ! -e "$T/repo/.zz-art/a.txt" ]; ok "$n 429: old pin not installed" $?
    [ -d "$T/packs/o/zz-rel/1.0.0" ]; ok "$n 404: keeps the pin" $?
}
limited sh timeout 90 "$T/boot/tools/fetch_lock.sh" "$L" --cdn http://127.0.0.1:18142 --packs "$T/packs"
if command -v pwsh >/dev/null; then limited ps1 timeout 120 pwsh -NoProfile -NonInteractive -File "$T/boot/tools/fetch_lock.ps1" "$L" -Cdn http://127.0.0.1:18142 -Packs "$T/packs"; fi

# A changed file of the same size is refetched, also under the stamp an older fetcher wrote.
rm -rf "$T/packs" "$T/repo/.zz-art"
S="$T/boot/tools/fetch_lock.sh"; A="$T/repo/.zz-art"
timeout 60 "$S" "$L" --cdn "$CDN" --only o/zz-art >"$T/out" 2>&1
good="$(cat "$A/a.txt")"
tr 'o' 'x' <"$A/a.txt" >"$T/stale"; cp "$T/stale" "$A/a.txt"
sed -i 's/ sha256$//' "$A/.gs-pack"
timeout 60 "$S" "$L" --cdn "$CDN" --only o/zz-art >"$T/out" 2>&1
[ -n "$good" ] && [ "$(cat "$A/a.txt")" = "$good" ]; ok "equal size, changed bytes: refetched" $?

[ "$fail" = 0 ] || cat "$T/out"
echo "test_fetch_dev_latest: $pass passed, $fail failed"
[ "$fail" = 0 ]
