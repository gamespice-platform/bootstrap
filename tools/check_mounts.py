#!/usr/bin/env python3 -I
"""Fails when a content pack mounted into a subfolder carries code or a project.godot, or a repo tracks a nested project.godot under addons/.

    tools/check_mounts.py [--root DIR] [--repos a,b] [--no-fetch] [--origin URL] [--quiet]

Why (2026-12-09): fc-weapons pack 1.4.85 is the whole repo. The addon's content.lock.json mounted it into
addons/fc_weapons/assets/models, so its project.godot made Godot skip the folder (the models vanished, the launcher
stood in), and once that file was dropped its .gd files declared every class_name a second time and the native game crashed.
Per repo checkout under --root (the lock and tracked files are read at origin/main, never the working tree):
  RED  a lock pack of kind "store" with an "into" whose manifest lists a project.godot, a .gd / .gdextension / .cs file
       (a store pack mounted into a subfolder is assets only; kind "pack" overlays and root mounts are not judged)
  RED  a tracked path under addons/ named project.godot (Godot ignores that folder and its export drops it)
  allow tools/check_mounts.allow lists packs awaiting an assets-only republish; they print "allow" and stay green
  SKIP the CDN is unreachable, a checkout has no lock (noted, never red).
Exit 0 green, 1 red. Wired into: prod_smoke.py release and run. Tests: tests/test_check_mounts.sh."""
import argparse, base64, glob, json, os, subprocess, sys, urllib.request

HERE = os.path.dirname(os.path.abspath(__file__))
ALLOW = os.path.join(HERE, "check_mounts.allow")   # "<repo> <pack id> <why>" lines: known packs awaiting an assets-only republish (fetch_lock already skips their code)
CODE = (".gd", ".gdextension", ".cs")


def git(d, *a):
    r = subprocess.run(["git", "-C", d, *a], capture_output=True, text=True, errors="replace")
    return r.stdout if r.returncode == 0 else None


def judge_files(label, into, files):
    """Pure: RED lines for the file list of a store pack mounted into `into`."""
    if not into:
        return []
    bad = [f for f in files if os.path.basename(f) == "project.godot" or f.endswith(CODE)]
    if not bad:
        return []
    return [f"RED {label}: store pack mounted into {into} ships {len(bad)} code/project file(s), e.g. {bad[0]} (Godot skips a folder with a project.godot and parses every .gd: duplicate class_names)"]


def judge_tracked(label, paths):
    return [f"RED {label}: tracked {p} (Godot ignores a folder holding a project.godot)" for p in paths
            if p.startswith("addons/") and os.path.basename(p) == "project.godot"]


def manifest_files(origin, pid, ver):
    u = f"{origin.rstrip('/')}/{pid}/{ver}/manifest.json"
    env = json.loads(urllib.request.urlopen(urllib.request.Request(u, headers={"User-Agent": "check_mounts/1"}), timeout=30).read())
    p = env["payload"].replace("-", "+").replace("_", "/"); p += "=" * (-len(p) % 4)
    return [f["path"] if isinstance(f, dict) else f for f in json.loads(base64.b64decode(p))["files"]]


def check(root, repos=None, fetch=True, origin=None, quiet=False):
    red, n = [], 0
    for d in sorted(glob.glob(os.path.join(root, "*"))):
        name = os.path.basename(d)
        if repos and name not in repos or not os.path.isdir(os.path.join(d, ".git")) and not os.path.isfile(os.path.join(d, ".git")):
            continue
        if fetch:
            git(d, "fetch", "-q", "origin", "main")
        ref = "origin/main" if git(d, "rev-parse", "--verify", "-q", "origin/main") else "HEAD"
        tracked = git(d, "ls-tree", "-r", "--name-only", ref)
        if tracked is None:
            continue
        n += 1
        red += judge_tracked(name, tracked.split("\n"))
        lock = git(d, "show", f"{ref}:content.lock.json")
        if not lock:
            continue
        doc = json.loads(lock)
        for p in doc.get("packs", []):
            if p.get("kind") != "store" or not p.get("into"):
                continue
            try:
                files = manifest_files(origin or doc.get("origin", "https://content.gamespice.net/content"), p["id"], p["version"])
            except Exception as e:
                print(f"SKIP {name}: manifest {p['id']} {p['version']} unreadable ({str(e)[:60]})"); continue
            allowed = os.path.exists(ALLOW) and any(l.split()[:2] == [name, p["id"]] for l in open(ALLOW) if l.strip() and not l.startswith("#"))
            for r in judge_files(f"{name} {p['id']} {p['version']}", p["into"], files):
                if allowed: print("allow", r[4:])
                else: red.append(r)
    for r in red:
        print(r)
    if not quiet or red:
        print(f"check_mounts: {n} repo(s), {len(red)} red")
    return 1 if red else 0


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--root", default=os.path.dirname(os.path.dirname(HERE)))
    ap.add_argument("--repos"); ap.add_argument("--no-fetch", action="store_true"); ap.add_argument("--origin"); ap.add_argument("--quiet", action="store_true")
    a = ap.parse_args()
    return check(a.root, a.repos.split(",") if a.repos else None, not a.no_fetch, a.origin, a.quiet)


if __name__ == "__main__":
    sys.exit(main())
