#!/usr/bin/env python3 -P
"""Fails when a world's .bin is not the one its manifest names.

    tools/check_world_bins.py [GAME_DIR]      (default: the current directory)

Why: a converted-maps repository keeps its manifests in git and its heavy `worlds/<id>/<id>.bin` outside it (CDN only). A
`git pull` moves the manifests while the bins stay as they were, so `bin.sha256` no longer matches; the game's integrity
check then logs "a map's world would not read; its legacy meshes are drawn" and draws the wrong meshes, and every bench or
suite on that checkout measures that fallback, not the real world path (2026-12-16: 100 of 133 fc-dm-maps worlds).
Run by game.sh before a suite and by tools/perf.sh before a bench. Reads the game's `worlds*` content links
(fc-dm-maps' `worlds_dm`, fc-surf-dm-maps' `worlds`); a world with no bin at all is skipped (the fetch path fails loud on it).

Exit 0 ok, 1 stale. GS_ALLOW_STALE_WORLDS=1 downgrades the failure to a warning. A missing manifest is skipped.
Fix: `tools/fetch_worlds.sh <id>` after removing the stale bin (cp -n keeps it) when the CDN holds the new one, else
`tools/regen_worlds.sh <id>` in the maps repository.
"""
import hashlib
import json
import os
import sys


def sha256_of(path: str) -> str:
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def stale_worlds(root: str) -> list:
    """(id, why) for every world under root whose present bin differs from its manifest's bin.sha256."""
    out = []
    for wid in sorted(os.listdir(root)):
        man = os.path.join(root, wid, wid + ".json")
        if not os.path.isfile(man):
            continue
        try:
            want = json.load(open(man)).get("bin", {})
        except (OSError, ValueError):
            out.append((wid, "manifest unreadable"))
            continue
        if not want.get("sha256"):
            continue
        binp = os.path.join(root, wid, want.get("file", wid + ".bin"))
        if not os.path.isfile(binp):
            continue  # absent is the fetch path's loud failure; this gate is for a bin that is present but wrong
        if sha256_of(binp) != want["sha256"]:
            out.append((wid, "bin %s, manifest %s" % (sha256_of(binp)[:8], want["sha256"][:8])))
    return out


def main() -> int:
    game = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else ".")
    roots = [os.path.join(game, d) for d in sorted(os.listdir(game)) if d.startswith("worlds") and os.path.isdir(os.path.join(game, d))]
    bad = []
    for r in roots:
        real = os.path.realpath(r)
        bad += [(real, wid, why) for wid, why in stale_worlds(real)]
    if not bad:
        return 0
    print("STALE worlds: %d world .bin file(s) do not match their manifest sha256; the game would log 'its legacy meshes are drawn'" % len(bad), file=sys.stderr)
    for real, wid, why in bad[:8]:
        print("  %s/%s: %s" % (real, wid, why), file=sys.stderr)
    if len(bad) > 8:
        print("  ... and %d more" % (len(bad) - 8), file=sys.stderr)
    print("  Fix in the maps repository: remove the stale bin and tools/fetch_worlds.sh <id>, or tools/regen_worlds.sh <id>.", file=sys.stderr)
    if os.environ.get("GS_ALLOW_STALE_WORLDS") == "1":
        print("GS_ALLOW_STALE_WORLDS=1: continuing", file=sys.stderr)
        return 0
    return 1


if __name__ == "__main__":
    sys.exit(main())
