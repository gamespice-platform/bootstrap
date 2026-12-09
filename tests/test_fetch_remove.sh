#!/bin/bash
# fetch_lock "remove": retired paths are deleted inside the root, never outside it, and not on --list.
set -euo pipefail
H="$(cd "$(dirname "$0")/.." && pwd)"; T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mkdir -p "$T/r/m/addons/x" "$T/r/m/keep" "$T/out"; echo a >"$T/r/m/addons/x/a.gd"; echo k >"$T/r/m/keep/k"; echo o >"$T/out/o"
echo '{"format":1,"mirrors":[],"origin":"http://127.0.0.1:1/content","packs":[],"remove":["m/addons","../out/o","/etc","m/none"]}' >"$T/r/l.json"
bash "$H/tools/fetch_lock.sh" "$T/r/l.json" --root "$T/r" --cdn http://127.0.0.1:1 --list >/dev/null
[ -d "$T/r/m/addons" ] || { echo "FAIL: --list removed"; exit 1; }
bash "$H/tools/fetch_lock.sh" "$T/r/l.json" --root "$T/r" --cdn http://127.0.0.1:1 >/dev/null
[ ! -e "$T/r/m/addons" ] && [ -f "$T/r/m/keep/k" ] && [ -f "$T/out/o" ] || { echo "FAIL"; exit 1; }
echo "ok: retired paths removed, rest kept"
