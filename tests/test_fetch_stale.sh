#!/bin/bash
# fetch_all.sh / fetch_lock.sh: stale (retired-origin) locks are skipped with a STALE line and never deleted, each lock is announced
# with its folder and origin, a 404 pin fails at once (no retries, lock path in the FAILED line), 5xx is still retried, --strict
# fails on stale, an override (--cdn) fetches regardless. The .ps1 twins get a static check, and a pwsh run when pwsh exists.
# Python fixture server, no network. Run: tests/test_fetch_stale.sh
set -uo pipefail
SRC="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
T="$(mktemp -d)"; PID=
trap '[ -n "$PID" ] && kill "$PID" 2>/dev/null; rm -rf "$T"' EXIT
pass=0; fail=0
ok() { if [ "$2" = 0 ]; then pass=$((pass + 1)); else fail=$((fail + 1)); echo "FAIL: $1"; fi; }
unset GS_CDN_URL GS_PACKS_FROM GS_FETCH_JOBS GS_ORIGIN_ALIASES
PORT=18137; ORIGIN="http://127.0.0.1:$PORT/content"

# Tree: projects/gs-bootstrap (a copy of tools, no .env), projects/good (one pack), projects/old-clone (retired origin),
# projects/gone (pin whose manifest is 404), projects/flaky (manifest answers 503 twice, then fine).
mkdir -p "$T/projects/gs-bootstrap"; cp -r "$SRC/tools" "$T/projects/gs-bootstrap/tools"
python3 -I - "$T" "$ORIGIN" <<'PY'
import base64, hashlib, json, os, sys
T, origin = sys.argv[1:3]
def pack(pid, into):
    d = os.path.join(T, "cdn", "content", "o", pid, "1.0.0"); data = (pid * 500).encode(); sha = hashlib.sha256(data).hexdigest()
    os.makedirs(os.path.join(d, "objects", sha[:2]), exist_ok=True); open(os.path.join(d, "objects", sha[:2], sha), "wb").write(data)
    pay = base64.urlsafe_b64encode(json.dumps({"files": [{"path": "f.bin", "sha256": sha, "size": len(data)}]}).encode()).decode().rstrip("=")
    m = json.dumps({"payload": pay}).encode(); open(os.path.join(d, "manifest.json"), "wb").write(m)
    return {"id": "o/" + pid, "version": "1.0.0", "manifest_sha256": hashlib.sha256(m).hexdigest(), "into": into, "kind": "store"}
def lock(name, org, packs):
    os.makedirs(os.path.join(T, "projects", name), exist_ok=True)
    json.dump({"format": 1, "origin": org, "packs": packs}, open(os.path.join(T, "projects", name, "content.lock.json"), "w"))
lock("good", origin, [pack("zz-good", ".zz-good")])
lock("old-clone", "https://x-tmc-storez/content", [pack("zz-old", ".zz-old")])
lock("gone", origin, [{"id": "o/zz-missing", "version": "9.9.9", "manifest_sha256": "0" * 64, "into": ".zz-missing", "kind": "store"}])
lock("flaky", origin, [pack("zz-flaky", ".zz-flaky")])
PY
cat > "$T/serve.py" <<'PY'
import http.server, sys, collections
root, log = sys.argv[1], sys.argv[2]; n = collections.Counter()
class H(http.server.SimpleHTTPRequestHandler):
    def __init__(self, *a, **k): super().__init__(*a, directory=root, **k)
    def log_message(self, *a): pass
    def do_GET(self):
        open(log, "a").write(self.path + "\n")
        if "zz-flaky" in self.path and self.path.endswith("manifest.json"):
            n[self.path] += 1
            if n[self.path] <= 2: self.send_error(503); return
        super().do_GET()
http.server.ThreadingHTTPServer(("127.0.0.1", int(sys.argv[3])), H).serve_forever()
PY
: > "$T/req.log"; python3 -I "$T/serve.py" "$T/cdn" "$T/req.log" $PORT & PID=$!
sleep 1
FA="$T/projects/gs-bootstrap/tools/fetch_all.sh"; P="$T/projects"

# 1. stale + good + gone + flaky (--only zz-* keeps it simple; sleep backoff is 1s + 2s for flaky)
"$FA" --projects "$P" >"$T/o1" 2>"$T/e1"; rc=$?
[ $rc = 1 ]; ok "gone pin fails the run (exit 1, got $rc)" $?
grep -q "^== old-clone  (origin https://x-tmc-storez/content; $P/old-clone/content.lock.json)" "$T/o1"; ok "each lock announced with folder, origin and path" $?
grep -q "^STALE lock in $P/old-clone (origin x-tmc-storez is retired): git pull / checkout main, or delete this duplicate clone" "$T/e1"; ok "stale lock: STALE line with the dir and host" $?
[ -d "$P/old-clone" ] && [ -f "$P/old-clone/content.lock.json" ]; ok "stale folder is never deleted" $?
[ ! -e "$P/old-clone/.zz-old" ] && ! grep -q "zz-old" "$T/req.log"; ok "stale lock fetches nothing" $?
[ -f "$P/good/.zz-good/f.bin" ]; ok "good lock fetched" $?
grep -q "^FAILED o/zz-missing 9.9.9 .*(lock $P/gone/content.lock.json)" "$T/e1"; ok "FAILED line names the lock path" $?
[ "$(grep -c 'zz-missing' "$T/req.log")" = 1 ]; ok "404 pin: asked once, no retries ($(grep -c zz-missing "$T/req.log"))" $?
! grep -q '^retry .*zz-missing' "$T/o1"; ok "404 pin: no retry line" $?
[ -f "$P/flaky/.zz-flaky/f.bin" ] && grep -q '^retry .*zz-flaky' "$T/o1"; ok "503 is still retried and then succeeds" $?
grep -q "fetch_all: 4 lock files, 1 failed, 1 skipped as stale" "$T/o1" && grep -q "^  $P/old-clone$" "$T/o1"; ok "summary counts skipped and lists the stale dir" $?

# 2. --strict makes stale a failure; only the stale + good locks to see it alone
rm -rf "$T/p2"; mkdir -p "$T/p2"; cp -r "$P/gs-bootstrap" "$T/p2/"; cp -r "$P/old-clone" "$T/p2/"
"$T/p2/gs-bootstrap/tools/fetch_all.sh" --projects "$T/p2" >"$T/o2" 2>&1; rc=$?
[ $rc = 0 ] && grep -q "1 skipped as stale" "$T/o2"; ok "stale alone: exit 0, counted as skipped" $?
"$T/p2/gs-bootstrap/tools/fetch_all.sh" --projects "$T/p2" --strict >"$T/o2s" 2>&1; rc=$?
[ $rc = 1 ]; ok "--strict: stale fails (exit $rc)" $?

# 3. an override means the origin is never used, so nothing is stale
: > "$T/req.log"
"$T/p2/gs-bootstrap/tools/fetch_all.sh" --projects "$T/p2" --cdn "http://127.0.0.1:$PORT" >"$T/o3" 2>&1; rc=$?
[ $rc = 0 ] && [ -f "$T/p2/old-clone/.zz-old/f.bin" ] && ! grep -q STALE "$T/o3"; ok "--cdn: the retired origin is not contacted, lock fetched" $?
rm -rf "$T/p2/old-clone/.zz-old"
"$T/p2/gs-bootstrap/tools/fetch_all.sh" --projects "$T/p2" --include-stale --cdn "http://127.0.0.1:$PORT" >/dev/null 2>&1; [ -f "$T/p2/old-clone/.zz-old/f.bin" ]; ok "--include-stale accepted" $?

# 4. the retired list is one file
[ -f "$SRC/tools/retired_origins.txt" ] && grep -qx 'x-tmc-storez' "$SRC/tools/retired_origins.txt" && grep -qx 'dev.dotgames.org' "$SRC/tools/retired_origins.txt"; ok "tools/retired_origins.txt lists both hosts" $?
! grep -q 'x-tmc-storez' "$SRC/tools/fetch_all.sh" "$SRC/tools/fetch_all.ps1"; ok "no host list duplicated in the scripts" $?

# 5. .ps1 twins: static checks, then a run when pwsh exists
grep -q 'retired_origins.txt' "$SRC/tools/fetch_all.ps1" && grep -q 'STALE lock in' "$SRC/tools/fetch_all.ps1" && grep -q '\$Strict' "$SRC/tools/fetch_all.ps1"; ok "ps1 fetch_all: reads the list, STALE line, -Strict" $?
grep -q "HTTP 404" "$SRC/tools/fetch_object.ps1" && grep -q '(lock \$Lock)' "$SRC/tools/fetch_lock.ps1"; ok "ps1: 404 fail-fast and lock path in FAILED" $?
if command -v pwsh >/dev/null; then
    pwsh -NoProfile -File "$T/p2/gs-bootstrap/tools/fetch_all.ps1" -Projects "$T/p2" >"$T/pw" 2>&1; rc=$?
    [ $rc = 0 ] && grep -q "STALE lock in $T/p2/old-clone (origin x-tmc-storez is retired)" "$T/pw" && grep -q "1 skipped as stale" "$T/pw"; ok "pwsh fetch_all: STALE skip, exit 0" $?
    pwsh -NoProfile -File "$T/p2/gs-bootstrap/tools/fetch_all.ps1" -Projects "$T/p2" -Strict >/dev/null 2>&1; [ $? = 1 ]; ok "pwsh -Strict fails on stale" $?
    : > "$T/req.log"; pwsh -NoProfile -File "$T/p2/gs-bootstrap/tools/fetch_all.ps1" -Projects "$P" -Only zz-missing -Cdn "http://127.0.0.1:$PORT" >"$T/pwg" 2>&1
    [ "$(grep -c 'zz-missing' "$T/req.log")" = 1 ] && grep -q "FAILED o/zz-missing 9.9.9.*(lock" "$T/pwg"; ok "pwsh: 404 asked once, FAILED names lock" $?
else
    echo "pwsh not found: ps1 run skipped (static checks done)"
fi
echo "fetch stale: $pass passed, $fail failed"
[ "$fail" = 0 ]
