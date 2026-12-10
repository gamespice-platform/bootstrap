#!/bin/bash
# Fetch every repository's content.lock.json in the tree (games, addons, map repos, packs): the all-in-one run.
#   tools/fetch_all.sh [--projects DIR] [--only ITEM[,ITEM]] [--except ITEM[,ITEM]] [--cdn URL] [--list] [--strict] [--include-stale]
# ITEM matches a repository name, a pack id, its name half, its `into` folder or its kind; globs allowed
# (`--only 'zombie-*'`, `--except zombie-zone-maps,zz-stores`). Everything else (cfg/content lists, .env URL, hashes) is fetch_lock.sh's.
# Each lock is announced with its folder and origin. A lock whose origin host is listed in tools/retired_origins.txt is a stale
# pre-rename clone: it is SKIPPED with a STALE line (counted as skipped, not failed; --strict makes it a failure; --include-stale
# fetches it anyway). Only when the lock's origin would really be used: with --cdn, GS_CDN_URL or GS_PACKS_FROM (environment or
# gs-bootstrap/.env) the origin is never contacted, and nothing is skipped. Nothing is ever deleted; the summary lists the stale folders so the owner can pull or remove them.
# Packs are mirrored into gs-server-deploy/content/packs when that folder's repository is present.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECTS="$(cd "$HERE/../.." && pwd)"; ARGS=(); STRICT=0; INCL=0
while [ $# -gt 0 ]; do
    case $1 in
        --projects) PROJECTS="$(cd "${2:?}" && pwd)"; shift 2 ;;
        --only|--except|--skip|--cdn) ARGS+=("$1" "${2:?}"); shift 2 ;;
        --list) ARGS+=(--list); shift ;;
        --strict) STRICT=1; shift ;;
        --include-stale) INCL=1; shift ;;
        *) echo "fetch_all: unknown argument $1" >&2; exit 2 ;;
    esac
done
bad=0; n=0; skipped=0; stale=()
RETIRED="$HERE/retired_origins.txt"; OVERRIDE=0
case " ${ARGS[*]-} " in *" --cdn "*) OVERRIDE=1 ;; esac
[ -n "${GS_CDN_URL:-}${GS_PACKS_FROM:-}" ] && OVERRIDE=1
grep -qE '^[[:space:]]*(GS_CDN_URL|GS_PACKS_FROM)=[^[:space:]"'"'"']' "$HERE/../.env" 2>/dev/null && OVERRIDE=1
for lock in "$PROJECTS"/*/content.lock.json; do
    [ -f "$lock" ] || continue
    dir="$(dirname "$lock")"; extra=()
    origin="$(python3 -I -c 'import json,sys;print(json.load(open(sys.argv[1])).get("origin",""))' "$lock" 2>/dev/null || true)"
    host="$(printf '%s' "$origin" | sed -E 's#^[a-z]+://##; s#[/:].*$##')"
    echo "== $(basename "$dir")  (origin ${origin:-none}; $lock)"; n=$((n + 1))
    if [ "$INCL" = 0 ] && [ "$OVERRIDE" = 0 ] && [ -n "$host" ] && [ -f "$RETIRED" ] && sed -e 's/#.*//' -e 's/[[:space:]]*$//' "$RETIRED" | grep -qxF "$host"; then
        echo "STALE lock in $dir (origin $host is retired): git pull / checkout main, or delete this duplicate clone" >&2
        stale+=("$dir"); skipped=$((skipped + 1)); [ "$STRICT" = 1 ] && bad=$((bad + 1)); continue
    fi
    [ -d "$PROJECTS/gs-server-deploy" ] && extra+=(--packs "$PROJECTS/gs-server-deploy/content/packs")
    [ -d "$PROJECTS/gs-server-deploy/cfg" ] && [ ! -d "$dir/cfg" ] && extra+=(--cfg "$PROJECTS/gs-server-deploy/cfg")
    "$HERE/fetch_lock.sh" "$lock" ${extra[@]+"${extra[@]}"} ${ARGS[@]+"${ARGS[@]}"} || { echo "fetch_all: FAILED lock $lock" >&2; bad=$((bad + 1)); }
done
[ "$n" -gt 0 ] || echo "fetch_all: no content.lock.json under $PROJECTS"
echo "fetch_all: $n lock files, $bad failed, $skipped skipped as stale"
if [ "${#stale[@]}" -gt 0 ]; then
    echo "fetch_all: stale folders (retired origin; nothing was deleted):"; printf '  %s\n' "${stale[@]}"
fi
exit $((bad > 0))
