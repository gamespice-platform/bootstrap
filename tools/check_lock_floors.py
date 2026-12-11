#!/usr/bin/env python3
"""Fails when any game's newest v* tag asks for an addon API level above what gs-server-deploy's addons.lock carries.

    tools/check_lock_floors.py [--root DIR] [--lock FILE | --deploy REPO] [--games a,b] [--no-fetch] [--quiet]

A game release runs gs-ci's server-compat step against the newest gs-server-deploy tag: a requires.floor.json level
above the lock's level of that addon fails the Release (2026-12: gs_bot 62 vs lock v0.1.46 = 61, gs_menu 26 vs 25,
gs_ui 31 vs 29). Nobody saw it until a Release went red, so this reads, per game, requires.floor.json and
requires.uses.json AT THE NEWEST TAG (git show, the checkout's files never count) and at origin/main (the next release), takes each addon's level, and
compares it with the LEVEL in <addon>_api.gd at the lock's tag of that addon. An addon the game uses or links (its
.gitignore `/addons/<name>` lines) with no floor is asked at the LEVEL of the addon's origin/main, as the Release does:
resolve-deps clones each addon's default branch and gs_requires lowers that only by a floor (before 2026-12-10 an
addon with no floor was never judged, so a game could go red at server-compat with this check green). The lock is origin/main:addons.lock of
the gs-server-deploy checkout (what pack_ready.sh judges against), or --lock FILE.
  FAIL  floor, or for an addon with no floor its origin/main LEVEL, above the lock's level (names game, addon, level,
        lock tag and level, and the newest addon tag's level).
  FAIL  floor/uses names an addon the lock does not carry.
  SKIP  no checkout, no tag, no readable level (noted, never red: the checkouts are the box's, not the game's).
Games: every game-* and mg-* checkout under --root (default: the parent of this repo), not the *-maps packs.
Exit 0 green, 1 a game is above the lock, 2 usage / no lock. Wired into: prod_smoke.py release, session-start.sh,
nightly. Tests: tools/test_check_lock_floors.py.
"""
import argparse, glob, json, os, re, subprocess, sys

HERE = os.path.dirname(os.path.abspath(__file__))
# repo -> addon folders where the folder is not the repo name with _ for - (as gs-server-deploy's lock_trees_check.py)
ADDON_DIRS = {"zee-gs-weapons": ["zee_weapons"], "fc-weapons": ["fc_weapons", "arena_weapons"]}  # gs-rename: keep (legacy id)


def git(d, *args):
    r = subprocess.run(["git", "-C", d, *args], capture_output=True, text=True, errors="replace")
    return r.stdout if r.returncode == 0 else None


def vkey(t):
    return tuple(int(x) for x in re.findall(r"\d+", t))


def newest_tag(d):
    tags = [t for t in (git(d, "tag", "--list", "v*") or "").split() if re.fullmatch(r"v\d+\.\d+\.\d+", t)]
    return max(tags, key=vkey) if tags else None


def level_at(d, ref, addon):
    """LEVEL of addons/<addon>/<addon>_api.gd at ref: int; 1 when the addon has no api file; None when the ref lacks the addon."""
    if not git(d, "ls-tree", ref, "addons/" + addon):
        return None
    m = re.search(r"^const\s+LEVEL\s*:?=\s*(\d+)", git(d, "show", "%s:addons/%s/%s_api.gd" % (ref, addon, addon)) or "", re.M)
    return int(m[1]) if m else 1


def repo_of(addon, lock):
    for repo, dirs in ADDON_DIRS.items():
        if addon in dirs and repo in lock:
            return repo
    return next((r for r in lock if r.replace("-", "_") == addon), None)


def parse_lock(text):
    lock = {}
    for l in text.splitlines():
        if "\t" in l and not l.startswith("#"):
            r, ref = l.split("\t")[:2]; lock[r] = ref.strip()
    return lock


def needs_at(game_dir, tag):
    """{addon: floor level, 0 for a 'uses' entry, None for an addon only the .gitignore links} at the ref.

    A Release links every `/addons/<name>` line of the game's .gitignore (gs-ci resolve-deps.sh) at that addon's
    default branch, and gs_requires asks for the LEVEL it was built against, lowered only by requires.floor.json."""
    need = {}
    for name in ("requires.floor.json", "requires.uses.json"):
        raw = git(game_dir, "show", "%s:%s" % (tag, name))
        if not raw:
            continue
        try:
            j = json.loads(raw)
        except ValueError:
            continue
        for a, lv in (j.get("addons") or {}).items():
            need[a] = max(need.get(a) or 0, int(lv))
        for a in j.get("uses") or []:
            need.setdefault(a, 0)
    for a in re.findall(r"^/addons/([a-z0-9_]+)$", git(game_dir, "show", "%s:.gitignore" % tag) or "", re.M):
        need.setdefault(a, None)
    return need


def judge(game, tag, need, lock, root):
    """(red lines, skip notes) for one game; pure given the checkouts."""
    red, notes = [], []
    for a, want in sorted(need.items()):
        repo = repo_of(a, lock)
        if repo is None and want is None:
            notes.append("note %s %s: links addons/%s, which addons.lock does not carry" % (game, tag, a)); continue
        if repo is None:
            red.append("RED %s %s: asks %s%s, but addons.lock carries no such addon" % (game, tag, a, " level %d" % want if want else ""))
            continue
        d = os.path.join(root, repo)
        if not os.path.isdir(d):
            if want:
                notes.append("note %s: no checkout of %s to read its level" % (game, repo))
            continue
        what = "floor %d" % (want or 0)
        if not want:
            # No floor: the Release asks for the LEVEL at the addon's default branch (resolve-deps clones main).
            if not git(d, "rev-parse", "-q", "--verify", "origin/main"):
                notes.append("note %s: %s has no origin/main to read %s's level" % (game, repo, a)); continue
            if not git(d, "ls-tree", "origin/main", "addons/%s/%s_api.gd" % (a, a)):
                continue  # no API file: gs_requires derives nothing for it
            want = level_at(d, "origin/main", a)
            if want is None:
                continue
            what = "level %d (%s origin/main, no floor)" % (want, repo)
        have = level_at(d, lock[repo], a)
        if have is None:
            notes.append("note %s: %s %s holds no addons/%s" % (game, repo, lock[repo], a)); continue
        if want > have:
            nt = newest_tag(d)
            nl = level_at(d, nt, a) if nt else None
            red.append("RED %s %s: %s %s > lock %s %s (level %d); newest tag %s has %s -> bump the lock" %
                       (game, tag, a, what, repo, lock[repo], have, nt, nl))
    return red, notes


def check(root, deploy="gs-server-deploy", lock_file=None, games=None, fetch=True, quiet=False):
    if lock_file:
        text = open(lock_file).read() if os.path.isfile(lock_file) else None
    else:
        dd = os.path.join(root, deploy)
        if fetch:
            git(dd, "fetch", "-q", "origin", "main")
        text = git(dd, "show", "origin/main:addons.lock")
    if not text:
        print("check_lock_floors: no addons.lock (use --lock FILE or a %s checkout under %s)" % (deploy, root), file=sys.stderr)
        return 2
    lock = parse_lock(text)
    games = games.split(",") if games else sorted(os.path.basename(x) for x in glob.glob(os.path.join(root, "*"))
                                                  if re.match(r"(game|mg)-", os.path.basename(x)) and not x.endswith("-maps"))
    if fetch:
        for repo in lock:
            if os.path.isdir(os.path.join(root, repo)):
                git(os.path.join(root, repo), "fetch", "-q", "--tags", "origin")
    red = n = 0
    for g in games:
        d = os.path.join(root, g)
        if not os.path.isdir(d):
            continue
        if fetch:
            git(d, "fetch", "-q", "--tags", "origin")
        tag = newest_tag(d)
        if not tag:
            continue
        lines, notes = judge(g, tag, needs_at(d, tag), lock, root)
        n += 1
        # The next release is cut from origin/main: a floor raised there and not yet tagged fails that Release too.
        if git(d, "rev-parse", "-q", "--verify", "origin/main"):
            ml, mn = judge(g, "origin/main", needs_at(d, "origin/main"), lock, root)
            lines += [l for l in ml if not any(l.split(": ", 1)[1] == x.split(": ", 1)[1] for x in lines)]
            notes += mn
        for l in lines:
            print(l)
        red += len(lines)
        if not quiet:
            for l in notes:
                print(l)
    print("check_lock_floors: %d game(s), %d above the lock" % (n, red))
    return 1 if red else 0


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--root", default=os.environ.get("GS_ROOT", os.path.dirname(os.path.dirname(HERE))))
    p.add_argument("--lock")
    p.add_argument("--deploy", default="gs-server-deploy")
    p.add_argument("--games")
    p.add_argument("--no-fetch", action="store_true")
    p.add_argument("--quiet", action="store_true")
    a = p.parse_args()
    return check(a.root, a.deploy, a.lock, a.games, not a.no_fetch, a.quiet)


if __name__ == "__main__":
    sys.exit(main())
