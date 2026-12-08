#!/usr/bin/env python3
"""Fails when a repo's workflows call gs-ci (gamespice-platform/ci) at a tag older than the floor, a bare SHA, or a moving ref.

    tools/check_ci_pins.py [--root DIR] [--min vX.Y.Z] [--ref origin/main] [--repos a,b] [--quiet]

A caller pins an immutable gs-ci tag. A repo left on an old tag, a bare SHA, `@v1` (stale: it predates v1.4.x) or `@main`
runs an older validate.yml than the rest: 2026-12 zee-gs-weapons stayed on a SHA without the 'Pinned packs are still served'
step, so GitHub CI went green while Forgejo (which runs the current check) was red. Reads each checkout's workflow files at
--ref (default origin/main, else HEAD) via git, never the working tree. The floor is --min, env GS_CI_MIN_PIN, default
FLOOR below: raise it when gs-ci tags a release whose gate every caller must run.
  FAIL  a `uses: gamespice-platform/ci/.github/workflows/<w>.yml@<ref>` whose ref is below the floor, a SHA, v1 or a branch.
  SKIP  not a git checkout, or no workflows (noted, never red).
Exit 0 green, 1 stale pins, 2 usage. Wired into: prod_smoke.py release and run. Tests: tools/test_check_ci_pins.py.
"""
import argparse, os, re, subprocess, sys

HERE = os.path.dirname(os.path.abspath(__file__))
FLOOR = "v1.4.9"  # first gs-ci tag with 'Pinned packs are still served' (check-lock-served)
USES = re.compile(r"uses:\s*gamespice-platform/ci/\.github/workflows/([\w.-]+\.yml)@([^\s#]+)")
TAG = re.compile(r"^v(\d+)\.(\d+)\.(\d+)$")


def vkey(t):
    m = TAG.match(t)
    return tuple(int(x) for x in m.groups()) if m else None


def judge(ref, floor):
    """None when the ref is fine, else the reason."""
    k = vkey(ref)
    if k is None:
        return "a bare SHA" if re.fullmatch(r"[0-9a-f]{7,40}", ref) else f"a moving or unversioned ref ({ref})"
    return None if k >= vkey(floor) else f"older than {floor}"


def git(d, *args):
    r = subprocess.run(["git", "-C", d, *args], capture_output=True, text=True)
    return r.stdout if r.returncode == 0 else None


def scan_repo(d, ref, floor):
    """[(file, workflow, ref, reason)] for one checkout, or None when it has no git history here."""
    base = ref if git(d, "rev-parse", "-q", "--verify", ref) else "HEAD"
    names = git(d, "ls-tree", "--name-only", base, ".github/workflows/")
    if names is None:
        return None
    bad = []
    for f in names.split():
        if not f.endswith((".yml", ".yaml")):
            continue
        for m in USES.finditer(git(d, "show", f"{base}:{f}") or ""):
            why = judge(m.group(2), floor)
            if why:
                bad.append((os.path.basename(f), m.group(1), m.group(2), why))
    return bad


def check(root, floor=None, ref="origin/main", repos=None, quiet=False):
    floor = floor or os.environ.get("GS_CI_MIN_PIN", FLOOR)
    if vkey(floor) is None:
        print(f"check_ci_pins: --min must look like v1.4.9, got {floor}", file=sys.stderr)
        return 2
    names = repos or sorted(x for x in os.listdir(root) if os.path.isdir(f"{root}/{x}/.git") and not os.path.islink(f"{root}/{x}"))
    n = red = 0
    for r in names:
        bad = scan_repo(f"{root}/{r}", ref, floor)
        if bad is None:
            continue
        n += 1
        for f, w, p, why in bad:
            print(f"STALE {r}: .github/workflows/{f} calls {w}@{p}: {why}")
            red += 1
    if not quiet or red:
        print(f"check_ci_pins: {n} repo(s), floor {floor}, {red} stale pin(s)")
    return 1 if red else 0


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--root", default=os.environ.get("GS_ROOT", os.path.dirname(os.path.dirname(HERE))))
    p.add_argument("--min")
    p.add_argument("--ref", default="origin/main")
    p.add_argument("--repos")
    p.add_argument("--quiet", action="store_true")
    a = p.parse_args()
    return check(a.root, a.min, a.ref, a.repos.split(",") if a.repos else None, a.quiet)


if __name__ == "__main__":
    sys.exit(main())
