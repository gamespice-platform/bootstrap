#!/usr/bin/env python3
"""Release health across EVERY repository with a Release workflow: games, maps, gs-* addons, weapon packs, server-deploy.

    tools/release_health.py stale  [--root DIR] [--hours 6] [--state FILE] [--nightly KEY] [--repos a,b] [--fetch]
    tools/release_health.py served [--root DIR] [--games a,b] [--no-fetch]
    tools/release_health.py repo OWNER/REPO [--root DIR] [--fixes-red RUN_ID] [--sha SHA]   (what tag-gate.sh asks before a tag)

Why (incident 2026-12-10, gs-bootstrap tools/prod_incidents.json "pack-release-red-2026-12"): fc-weapons v1.4.87 and
v1.4.88, gs-server-deploy v0.1.192/193, Fatal Contact v0.1.109-112, Playlot, mg-* Releases sat red for up to 13 days.
prod_smoke.py release covered games only, said "red" with no age, and nothing stopped the next tag; the CDN stayed on
fc-weapons 1.4.85 (API 54) while FC's floor rose to 61.

stale   per repo (a real checkout under --root with .github/workflows/release.yml, owner/repo from its origin URL):
          RED   the newest Release run (one gh call per repo) is completed and not a success, and the run was CREATED
                (its tag pushed) more than --hours ago (default 6): "STALE RED", with its age and failing step.
          RED   the newest v* tag is older than --hours and has no Release run at all (a tag nobody released).
          note  red but younger than --hours (fresh: somebody may be on it).
        --state FILE writes {"generated", "hours", "red": [...]} for session-start.sh. --nightly KEY files or notes a
        top-priority Nightly item through the `nightly` CLI when the stale set changed since the last --state.
served  what prod can actually load: the weapon/content packs ship from the CDN's latest.json, not from the lock.
          RED   a game's newest tag or origin/main floor (requires.floor.json) for a pack addon (fc_weapons, ...) is
                above the API level of the version the CDN serves (FC floor 61 vs fc-weapons 1.4.85 = 54).
          RED   gs-server-deploy's origin/main addons.lock pins a pack version newer than the CDN serves.
repo    before tagging OWNER/REPO (tag-gate.sh): exit 1 when
          RED   the repo's newest Release run is red. Names the failing step and prints the tail of its log, because a
                red Release is a prod incident and is never explained away as "stale server" unread. When the failing
                step is NOT a server-compat/prod gate, --fixes-red RUN_ID (that exact run) lets a tag that fixes it go
                ahead; a server-compat red is fixed in the server, never by another tag, with ONE exception: a red at
                "A released server can run this pack" is SUPERSEDED (printed with its evidence) when (a) that is the
                failing step, (b) --sha (default origin/main) is newer than the red tag's commit, and (c) gs-ci's
                server-compat.sh (the ref release.yml pins), run now with the addons the red run judged at their
                origin/main LEVEL, passes against the newest GREEN gs-server-deploy Release. A red at "The pack boots on a released
                server" is superseded the same way, with (c) = --boot-cmd (check-pack-boot.sh built for the sha, run against
                the newest GREEN server; tools/pack_boot_for_sha.sh) exiting 0; without --boot-cmd it stays red. Every other
                red stays red.
          RED   the repo's Release judges against the released server (pack: true / server-compat), and
                gs-server-deploy's newest tag's Release is not a success: the server those checks read is not live.
Exit 0 green, 1 red, 2 usage. gh via GH_CMD (default "sudo -u core gh"). Tests: tools/test_release_health.py.
"""
import argparse, concurrent.futures, datetime, glob, json, os, re, subprocess, sys, time, urllib.request

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import check_lock_floors as clf  # noqa: E402

ORIGIN = os.environ.get("CONTENT_ORIGIN", "https://content.gamespice.net")
OWNER = os.environ.get("CONTENT_OWNER", "gamemann")
SERVER = "gs-server-deploy"
# Packs prod loads from the CDN's latest.json (the shell carries no external addons): repo -> addon folders.
CDN_PACKS = {"fc-weapons": ["fc_weapons", "arena_weapons"], "zee-gs-weapons": ["zee_weapons"]}  # gs-rename: keep
SERVER_STEPS = re.compile(r"server.compat|released server|prod.gate|candidate smoke", re.I)
# gs-server-deploy's own Release refuses a tag whose sha has no recorded candidate smoke. That is cured by tagging a sha
# that has one (the tag's publish_gate re-checks it), so --fixes-red may clear it there and only there.
SMOKE_STEP = re.compile(r"prod-gate / Candidate smoke")
# The one red a later tag may supersede: gs-ci release.yml's "A released server can run this pack" (server-compat.sh).
COMPAT_STEP = re.compile(r"/ A released server can run this pack$")
# The other: "The pack boots on a released server" (check-pack-boot.sh). It ran the same released server's addons, so a
# red there caused by the gate's own clone/tooling (gs-ci v1.4.13, gs-radio/gs-trail cloned from the wrong owner) is
# superseded the same way, but (c) is that script run now for the sha (--boot-cmd), never server-compat alone.
BOOT_STEP = re.compile(r"/ The pack boots on a released server$")


def gh_cmd():
    return os.environ.get("GH_CMD", "sudo -u core gh").split()


def gh_json(path):
    r = subprocess.run(gh_cmd() + ["api", path], capture_output=True, text=True)
    if r.returncode != 0:
        raise RuntimeError((r.stdout.strip() or r.stderr.strip())[:200])
    return json.loads(r.stdout)


def ts(s):
    return datetime.datetime.fromisoformat(s.replace("Z", "+00:00")).timestamp()


def slug_of(url):
    m = re.search(r"github\.com[:/]([^/]+)/([^/]+?)(\.git)?$", url or "")
    return "%s/%s" % (m[1], m[2]) if m else None


# Repos whose tags are never released on purpose (source packs are never published, feedback-no-source-pack-assets).
SKIP = set(os.environ.get("RELEASE_HEALTH_SKIP", "zed-gs-weapons").split(","))


def on_tag(yml):
    """True when a release.yml runs on a pushed tag (gs-ci's release.yml is a reusable workflow_call, not a Release)."""
    head = (yml or "").split("\njobs:", 1)[0]
    return bool(re.search(r"^\s*tags\s*:", head, re.M))


def repos_under(root, only=None):
    """{checkout dir name: owner/repo} for real checkouts (not symlinks, not wt-*) whose origin/main has a release.yml."""
    out, seen = {}, set()
    names = only.split(",") if only else sorted(os.listdir(root))
    for n in names:
        d = os.path.join(root, n)
        if os.path.islink(d) or n.startswith("wt-") or not os.path.isdir(os.path.join(d, ".git")):
            continue
        if n in SKIP or not on_tag(clf.git(d, "show", "origin/main:.github/workflows/release.yml")):
            continue
        s = slug_of((clf.git(d, "remote", "get-url", "origin") or "").strip())
        if s and s not in seen:
            seen.add(s); out[n] = s
    return out


def newest_run(slug, tag=None):
    """Newest Release run as a dict (id, tag, conclusion, status, created), or None. tag= limits it to that tag."""
    q = "repos/%s/actions/workflows/release.yml/runs?per_page=1%s" % (slug, "&branch=" + tag if tag else "")
    try:
        runs = gh_json(q).get("workflow_runs") or []
    except RuntimeError as e:
        if '"Not Found"' in str(e):  # no release.yml in that repository: nothing released, nothing red
            return None
        raise
    if not runs:
        return None
    r = runs[0]
    return {"id": r["id"], "tag": r["head_branch"], "conclusion": r["conclusion"], "status": r["status"],
            "created": ts(r["created_at"]), "url": r["html_url"]}


def failing_step(slug, run_id):
    """(job id, 'job / step') of the first failed step of a run, or (None, '')."""
    try:
        for j in gh_json("repos/%s/actions/runs/%d/jobs?per_page=100" % (slug, run_id)).get("jobs") or []:
            if j.get("conclusion") == "failure":
                st = next((s["name"] for s in j.get("steps") or [] if s.get("conclusion") == "failure"), "?")
                return j["id"], "%s / %s" % (j["name"], st)
    except Exception:
        pass
    return None, ""


def judge_stale(repo, run, tag, tag_time, now, hours):
    """(red lines, notes) for one repo; pure. run: newest_run() dict or None; tag/tag_time: newest local v* tag."""
    red, notes, lim = [], [], hours * 3600
    if run and run["status"] == "completed" and run["conclusion"] not in ("success", "skipped"):
        age = now - run["created"]
        line = "%s %s Release %s for %.0f h (%s)" % (repo, run["tag"], run["conclusion"], age / 3600, run["url"])
        (red if age > lim else notes).append(("STALE RED " if age > lim else "red (fresh) ") + line)
    if tag and tag_time and now - tag_time > lim and (not run or clf.vkey(tag) > clf.vkey(run["tag"] or "v0")):
        red.append("STALE RED %s %s: tagged %.0f h ago and has no Release run" % (repo, tag, (now - tag_time) / 3600))
    return red, notes


def cmd_stale(a):
    now = time.time()
    repos = repos_under(a.root, a.repos)

    def one(item):
        n, slug = item
        d = os.path.join(a.root, n)
        if a.fetch:
            clf.git(d, "fetch", "-q", "--tags", "origin")
        tag = clf.newest_tag(d)
        tt = clf.git(d, "log", "-1", "--format=%ct", tag) if tag else None
        try:
            run = newest_run(slug)
        except Exception as e:
            return n, None, ["note %s: gh failed (%s)" % (n, str(e)[:80])]
        red, notes = judge_stale(n, run, tag, float(tt) if tt and tt.strip() else None, now, a.hours)
        if red and run and run["status"] == "completed" and run["conclusion"] != "success":
            _, step = failing_step(slug, run["id"])
            red = [l + (" at '%s'" % step if step and "has no Release run" not in l else "") for l in red]
        return n, red, notes

    reds, gh_fail = [], 0
    with concurrent.futures.ThreadPoolExecutor(8) as ex:
        for n, red, notes in ex.map(one, sorted(repos.items())):
            gh_fail += red is None
            reds += red or []
            if not a.quiet:
                for l in notes:
                    print(l)
    for l in reds:
        print(l)
    print("release_health stale: %d repo(s), %d stale red (> %g h)%s" % (len(repos), len(reds), a.hours,
          ", %d gh failure(s)" % gh_fail if gh_fail else ""))
    if gh_fail == len(repos) and repos:
        print("SKIP release_health stale: gh unreachable"); return 0
    prev = []
    if a.state:
        try:
            prev = json.load(open(a.state)).get("red", [])
        except Exception:
            prev = []
        os.makedirs(os.path.dirname(os.path.abspath(a.state)), exist_ok=True)
        tmp = a.state + ".tmp"
        with open(tmp, "w") as f:
            json.dump({"generated": int(now), "hours": a.hours, "red": reds}, f, indent=1); f.write("\n")
        os.replace(tmp, a.state)
    if a.nightly and reds and sorted(key_of(l) for l in reds) != sorted(key_of(l) for l in prev):
        file_nightly(a.nightly, reds, a.hours)
    return 1 if reds else 0


def key_of(line):
    """'STALE RED repo vX ...' -> 'repo vX' (the identity of a stale red, its age changes every run)."""
    return " ".join(line.split()[2:4])


def file_nightly(key, reds, hours):
    body = ("Releases red for more than %g h (tools/release_health.py stale). A red Release on a tag is a prod incident: "
            "read the failing step's log, fix the cause, re-run or re-tag. Never explain it away as 'stale server'.\n\n%s"
            % (hours, "\n".join(reds)))
    def nightly(*args):
        r = subprocess.run(["nightly", *args], capture_output=True, text=True)
        if r.returncode:
            print("release_health: nightly %s failed: %s" % (args[0], (r.stderr or r.stdout).strip()[:200]), file=sys.stderr)
        return r.returncode == 0

    if subprocess.run(["nightly", "show", key], capture_output=True, text=True).returncode == 0:
        nightly("note", key, body)
        nightly("set", key, "--status", "queue", "--top")  # back in the queue: a closed item with a new red set is work again
    else:
        nightly("add", "--key", key, "--kind", "issue", "--top", "--title",
                "Stale red Releases: %d repo(s) red > %g h" % (len(reds), hours), "--body", body,
                "--done-when", "tools/release_health.py stale exits 0")


def pack_levels(root, pack, version):
    """{addon: LEVEL} of a pack at tag v<version>; {} when unreadable."""
    d = os.path.join(root, pack)
    out = {}
    for addon in CDN_PACKS.get(pack, [pack.replace("-", "_")]):
        lv = clf.level_at(d, "v" + version, addon) if os.path.isdir(d) else None
        if lv is not None:
            out[addon] = lv
    return out


def judge_served(game, ref, need, levels, pack, served_v):
    """RED lines for a game whose floor for a pack addon is above the served pack's level; pure."""
    return ["RED %s %s: %s floor %d > CDN-served %s %s (level %d): prod cannot load it -> publish the pack" %
            (game, ref, addon, need[addon], pack, served_v, lv)
            for addon, lv in sorted(levels.items()) if (need.get(addon) or 0) > lv]


def judge_lock_pin(lock, pack, served_v):
    pin = lock.get(pack)
    if pin and served_v and clf.vkey(pin) > clf.vkey(served_v):
        return ["RED %s addons.lock pins %s %s but the CDN serves %s: the server is judged against a pack prod does not load"
                % (SERVER, pack, pin, served_v)]
    return []


def served_version(pack):
    u = "%s/content/%s/%s/latest.json" % (ORIGIN, OWNER, pack)
    return json.loads(urllib.request.urlopen(urllib.request.Request(u, headers={"User-Agent": "release_health/1"}),
                                             timeout=30).read())["version"]


def cmd_served(a):
    fetch = not a.no_fetch
    sd = os.path.join(a.root, SERVER)
    if fetch:
        clf.git(sd, "fetch", "-q", "origin", "main")
    lock = clf.parse_lock(clf.git(sd, "show", "origin/main:addons.lock") or "")
    games = a.games.split(",") if a.games else sorted(
        os.path.basename(x) for x in glob.glob(os.path.join(a.root, "*"))
        if re.match(r"(game|mg)-", os.path.basename(x)) and not x.endswith("-maps") and not os.path.islink(x))
    red = []
    for pack in CDN_PACKS:
        try:
            v = served_version(pack)
        except Exception as e:
            if getattr(e, "code", None) == 404:
                print("note %s: not published" % pack); continue
            print("SKIP release_health served: CDN unreachable (%s)" % e); return 0
        if fetch and os.path.isdir(os.path.join(a.root, pack)):
            clf.git(os.path.join(a.root, pack), "fetch", "-q", "--tags", "origin")
        levels = pack_levels(a.root, pack, v)
        if not levels:
            print("note %s: served %s, no readable level (no checkout or tag v%s)" % (pack, v, v)); continue
        red += judge_lock_pin(lock, pack, v)
        for g in games:
            d = os.path.join(a.root, g)
            if fetch:
                clf.git(d, "fetch", "-q", "--tags", "origin")
            for ref in [r for r in (clf.newest_tag(d), "origin/main") if r]:
                red += [l for l in judge_served(g, ref, clf.needs_at(d, ref), levels, pack, v)
                        if l.split(": ", 1)[1] not in [x.split(": ", 1)[1] for x in red]]
    for l in red:
        print(l)
    print("release_health served: %d red" % len(red))
    return 1 if red else 0


def judges_server(release_yml):
    """True when a Release workflow runs the server-compat / pack gates against the released server."""
    if compat_off(release_yml):
        return False
    return bool(re.search(r"^\s*(pack|server-compat)\s*:\s*true\b", release_yml or "", re.M))


def compat_off(release_yml):
    """True when this release.yml (read at the sha being tagged) sets server-compat: false: its Release does not judge
    against the released server, so a red server Release or an earlier red compat/boot step is not this sha's problem."""
    return bool(re.search(r"^\s*server-compat\s*:\s*false\b", release_yml or "", re.M))


def supersedable(step):
    return bool(COMPAT_STEP.search(step or "") or BOOT_STEP.search(step or ""))


def judge_superseded(step, red_sha, sha, newer, server_tag, compat_rc):
    """(superseded?, evidence lines); pure. A red newest Release is superseded ONLY when (a) its failing step is the
    released-server compat check, (b) the commit being tagged (sha) is a descendant of the red tag's commit and not it
    (newer is git merge-base --is-ancestor red_sha sha), and (c) that compat check, run now for sha against the
    currently released server (server_tag, the newest green gs-server-deploy Release), exited 0 (compat_rc)."""
    boot = bool(BOOT_STEP.search(step or ""))
    a = bool(COMPAT_STEP.search(step or "")) or boot
    what = "check-pack-boot.sh (the pack boots)" if boot else "compat"
    b = bool(red_sha and sha and red_sha != sha and newer)
    c = bool(server_tag) and compat_rc == 0
    ev = ["  (a) failing step is the released-server compat/boot check: %s ('%s')" % ("yes" if a else "no", step or "?"),
          "  (b) %s is newer than the red tag's commit %s: %s" % ((sha or "?")[:12], (red_sha or "?")[:12], "yes" if b else "no"),
          "  (c) %s for %s against the released server %s: %s" % (what, (sha or "?")[:12], server_tag or "(no green server Release)",
                                                                  "pass" if c else "FAIL (rc %s)" % compat_rc)]
    return a and b and c, ev


def judge_repo(slug, run, step, fixes_red, uses_server, server_run, superseded=False, no_compat=False):
    """RED lines before tagging slug; pure. run/server_run: newest_run() dicts or None; step: failing step text.
    superseded: judge_superseded() held for this red (only ever waives a released-server compat red)."""
    red = []
    if run and run["status"] == "completed" and run["conclusion"] not in ("success", "skipped"):
        why = "RED %s: its newest Release (%s, run %d) is %s at '%s'. Read that log; a red Release on a tag is a prod incident" % (
            slug, run["tag"], run["id"], run["conclusion"], step or "?")
        if superseded and supersedable(step):
            pass
        elif no_compat and supersedable(step):
            pass  # the sha's release.yml has server-compat: false: it no longer runs the released-server check that went red
        elif slug.endswith("server-deploy") and SMOKE_STEP.search(step or "") and str(fixes_red) == str(run["id"]):
            pass  # the server's own Release refused for want of a recorded smoke; a tag on a smoked sha fixes it
        elif SERVER_STEPS.search(step or ""):
            red.append(why + ". It failed against the released server: fix the server/lock and re-run it, another tag fails the same way")
        elif str(fixes_red) != str(run["id"]):
            red.append(why + ". If this tag fixes it, pass --fixes-red %d" % run["id"])
    if uses_server:
        if not server_run:
            red.append("RED %s: gs-server-deploy has no Release run; its server-compat has no live server to judge" % slug)
        elif server_run["conclusion"] != "success" or server_run["status"] != "completed":
            red.append("RED %s: gs-server-deploy %s Release is %s (%s): this repo's Release judges against a server that never went live. "
                       "Fix the server release first" % (slug, server_run["tag"], server_run["conclusion"] or server_run["status"], server_run["url"]))
    return red


def compat_addons(log):
    """Addon dirs the red run's server-compat judged ('  ok    gs_combat 7 ...', '  FAIL  needs gs_weapon API level 77')."""
    out = []
    for l in (log or "").splitlines():
        m = re.search(r"^(?:\S+Z )?\s*(?:ok\s+([a-z][a-z0-9_]*) \d+ \(|FAIL\s+needs\s+([a-z][a-z0-9_]*) )", l)
        name = m and (m[1] or m[2])
        if name and name not in out:
            out.append(name)
    return out


def newest_released_server_run(tags_desc, fetch, limit=15):
    """First Release run of the newest server tag (tags newest first) that has one; a tag with no run was never released."""
    for t in tags_desc[:limit]:
        r = fetch(t)
        if r:
            return r
    return None


def newest_green_server(sslug):
    """Newest gs-server-deploy v* tag whose Release run succeeded: the server players are on now."""
    runs = gh_json("repos/%s/actions/workflows/release.yml/runs?status=success&per_page=50" % sslug).get("workflow_runs") or []
    tags = [r["head_branch"] for r in runs if re.fullmatch(r"v\d+\.\d+\.\d+", r.get("head_branch") or "")]
    return max(tags, key=clf.vkey) if tags else None


def run_boot_cmd(cmd, slug, sha, stag):
    """(rc, evidence lines): the caller's boot check for sha against the released server stag. cmd runs through the shell
    with GS_BOOT_SLUG / GS_BOOT_SHA / GS_BOOT_SERVER set; exit 0 = check-pack-boot.sh passed. No cmd = never ran (None)."""
    if not cmd:
        return None, ["  no --boot-cmd / RELEASE_HEALTH_BOOT_CMD: the boot check was not run for %s (see tools/pack_boot_for_sha.sh)" % (sha or "?")[:12]]
    env = dict(os.environ, GS_BOOT_SLUG=slug, GS_BOOT_SHA=sha, GS_BOOT_SERVER=stag)
    try:
        c = subprocess.run(cmd, shell=True, capture_output=True, text=True, timeout=3000, env=env)
    except subprocess.TimeoutExpired:
        return None, ["  boot command timed out"]
    out = (c.stdout + c.stderr).strip().splitlines()
    return c.returncode, ["  boot command rc %d, last lines:" % c.returncode] + ["  | " + l[:200] for l in out[-12:]]


def check_superseded(a, slug, d, run, job, step, yml, sslug):
    """Runs (b) and (c) for judge_superseded and prints the evidence; (superseded?, evidence lines)."""
    ev, compat_rc, stag, red_sha, sha, newer = [], None, None, None, None, False
    if d:
        clf.git(d, "fetch", "-q", "--tags", "origin")
        sha = (clf.git(d, "rev-parse", "--verify", (a.sha or "origin/main") + "^{commit}") or "").strip() or None
        red_sha = (clf.git(d, "rev-list", "-n1", run["tag"]) or "").strip() or None
        newer = bool(sha and red_sha) and subprocess.run(["git", "-C", d, "merge-base", "--is-ancestor", red_sha, sha]).returncode == 0
    else:
        ev.append("  no checkout of %s under %s: (b) and (c) cannot be read" % (slug, a.root))
    try:
        stag = newest_green_server(sslug)
    except Exception as e:
        ev.append("  cannot list %s Releases (%s)" % (sslug, str(e)[:80]))
    if sha and newer and stag and BOOT_STEP.search(step or ""):
        compat_rc, bev = run_boot_cmd(getattr(a, "boot_cmd", None) or os.environ.get("RELEASE_HEALTH_BOOT_CMD"), slug, sha, stag)
        ev += bev
    elif sha and newer and stag and job:
        r = subprocess.run(gh_cmd() + ["api", "repos/%s/actions/jobs/%d/logs" % (slug, job)], capture_output=True, text=True)
        addons = compat_addons(r.stdout)
        lock = clf.parse_lock(clf.git(os.path.join(a.root, SERVER), "show", "%s:addons.lock" % stag) or "")
        needs = {}
        # gs_requires lowers a derived level to the candidate's requires.floor.json (FC asked gs_map 41, not main's 51)
        floors = {k: v for k, v in clf.needs_at(d, sha).items() if v}
        for ad in addons:  # what a Release cut now would ask: resolve-deps clones each addon's main, gs_requires reads its LEVEL
            repo = clf.repo_of(ad, lock)
            rd = os.path.join(a.root, repo) if repo else None
            if rd and os.path.isdir(rd):
                clf.git(rd, "fetch", "-q", "origin", "main")
            lv = clf.level_at(rd, "origin/main", ad) if rd and os.path.isdir(rd) else None
            if lv is None:
                ev.append("  cannot read %s's LEVEL at its origin/main (repo %s)" % (ad, repo)); needs = {}; break
            needs[ad] = min(lv, floors[ad]) if ad in floors else lv
        m = re.search(r"gamespice-platform/ci/\.github/workflows/release\.yml@(v[\d.]+)", yml or "")
        if needs and m:
            import tempfile
            with tempfile.TemporaryDirectory() as t:
                arch = subprocess.run(["git", "-C", os.path.join(a.root, "gs-ci"), "archive", m[1], "scripts/server-compat.sh"],
                                      capture_output=True)
                subprocess.run(["tar", "-x", "-C", t], input=arch.stdout)
                sc = os.path.join(t, "scripts", "server-compat.sh")
                req = os.path.join(t, "requires.json")
                json.dump({"addons": needs}, open(req, "w"))
                ev.append("  requires (addons the red run judged, LEVEL at their origin/main now, lowered by the floor): %s" % json.dumps(needs, sort_keys=True))
                if os.path.isfile(sc):
                    c = subprocess.run(["bash", sc, req, "--server-ref", stag], capture_output=True, text=True, timeout=300)
                    compat_rc = c.returncode
                    ev += ["  | " + l for l in (c.stdout + c.stderr).strip().splitlines()]
                else:
                    ev.append("  gs-ci %s has no scripts/server-compat.sh under %s" % (m[1], a.root))
        elif needs:
            ev.append("  release.yml pins no gamespice-platform/ci release.yml@vX: which compat check is unknown")
        elif not addons:
            ev.append("  the red run's log names no addon the compat check judged")
    ok, lines = judge_superseded(step, red_sha, sha, newer, stag, compat_rc)
    return ok, lines + ev


def cmd_repo(a):
    slug = a.slug
    d = next((os.path.join(a.root, n) for n, s in repos_under(a.root).items() if s == slug), None)
    ref = getattr(a, "sha", None) or "origin/main"  # the sha's own release.yml decides whether it judges against the server
    yml = clf.git(d, "show", "%s:.github/workflows/release.yml" % ref) if d else None
    if yml is None:
        try:
            r = subprocess.run(gh_cmd() + ["api", "repos/%s/contents/.github/workflows/release.yml?ref=%s" % (slug, ref),
                                           "-H", "Accept: application/vnd.github.raw"], capture_output=True, text=True)
            yml = r.stdout if r.returncode == 0 else ""
        except Exception:
            yml = ""
    try:
        run = newest_run(slug)
        job, step = failing_step(slug, run["id"]) if run and run["conclusion"] not in (None, "success", "skipped") else (None, "")
        sslug = slug_of((clf.git(os.path.join(a.root, SERVER), "remote", "get-url", "origin") or "").strip()) \
            or "gamespice-platform/server-deploy"
        uses = judges_server(yml) and slug != sslug
        srun = None
        if uses:
            sd = os.path.join(a.root, SERVER)
            clf.git(sd, "fetch", "-q", "--tags", "origin")
            ltags = sorted((t for t in (clf.git(sd, "tag", "--list", "v*") or "").split()
                            if re.fullmatch(r"v\d+\.\d+\.\d+", t)), key=clf.vkey, reverse=True)
            # a local tag with no Release run was pinned but never released (failed Web shell runs): skip it and judge
            # the newest tag that has a Release run (a red or running one stays red)
            srun = newest_released_server_run(ltags, lambda t: newest_run(sslug, t))
    except Exception as e:
        print("RED %s: cannot read Release state (%s); not tagging blind" % (slug, str(e)[:120])); return 1
    sup = False
    if run and run["conclusion"] not in (None, "success", "skipped") and supersedable(step):
        sup, ev = check_superseded(a, slug, d, run, job, step, yml,
                                   slug_of((clf.git(os.path.join(a.root, SERVER), "remote", "get-url", "origin") or "").strip())
                                   or "gamespice-platform/server-deploy")
        print("%s %s Release red at the released-server compat check; superseded by %s? %s" % (
            slug, run["tag"], a.sha or "origin/main", "YES, all of (a)(b)(c) hold" if sup else "no"))
        print("\n".join(ev))
    red = judge_repo(slug, run, step, a.fixes_red, uses, srun, sup, compat_off(yml))
    if red and job:
        r = subprocess.run(gh_cmd() + ["api", "repos/%s/actions/jobs/%d/logs" % (slug, job)], capture_output=True, text=True)
        tail = [l for l in r.stdout.splitlines() if re.search(r"error|fail|refus|needs|RED", l, re.I)][-8:]
        if tail:
            print("--- failing step log (last error lines) ---\n" + "\n".join(l[:240] for l in tail) + "\n---")
    for l in red:
        print(l)
    print("release_health repo %s: %s" % (slug, "RED, do NOT tag" if red else "green"))
    return 1 if red else 0


def main():
    root = os.environ.get("GS_ROOT", os.path.dirname(os.path.dirname(HERE)))
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = p.add_subparsers(dest="cmd", required=True)
    s = sub.add_parser("stale"); s.add_argument("--root", default=root); s.add_argument("--hours", type=float, default=6)
    s.add_argument("--state"); s.add_argument("--nightly"); s.add_argument("--repos"); s.add_argument("--fetch", action="store_true")
    s.add_argument("--quiet", action="store_true")
    v = sub.add_parser("served"); v.add_argument("--root", default=root); v.add_argument("--games"); v.add_argument("--no-fetch", action="store_true")
    r = sub.add_parser("repo"); r.add_argument("slug"); r.add_argument("--root", default=root); r.add_argument("--fixes-red")
    r.add_argument("--boot-cmd", help="shell command for a red at 'The pack boots on a released server': run with GS_BOOT_SLUG/GS_BOOT_SHA/GS_BOOT_SERVER, exit 0 = check-pack-boot.sh passes for the sha (env RELEASE_HEALTH_BOOT_CMD)")
    r.add_argument("--sha", help="the commit being tagged (default origin/main); a released-server compat red is superseded only by a newer one")
    a = p.parse_args()
    return {"stale": cmd_stale, "served": cmd_served, "repo": cmd_repo}[a.cmd](a)


if __name__ == "__main__":
    sys.exit(main())
