#!/usr/bin/env python3
"""Prod-path smoke: judges what the PUBLISHED web artifact did, not what a headless run did.

    tools/prod_smoke.py scan LOG...                  red on any registry pattern (tools/prod_incidents.json) or a stuck load
    tools/prod_smoke.py pins [--root DIR] [--state FILE] [--fix-days N] [--games a,b] [--update]
    tools/prod_smoke.py gate --id REPO [--expect VERSION] [--no-browser]      (what every publish script ends with)
    tools/prod_smoke.py run  [--sweep PATH] [--only repo,..] [--out DIR] [--local] [--no-browser]

scan  reads the console logs written by the shell's browser check (one per game and per --map run). A log is red when
      a line matches an incident pattern, or when "Loading the map" shows and no map-loaded line follows it (stuck,
      bounded by the browser run's own timeout; a run that never started is the browser check's verdict, not ours).
pins  monotonic + freshness check of what the CDN serves (content.gamespice.net, latest.json per game and map pack):
        FAIL  the served version is OLDER than the known-good one in --state (a publish went backwards).
        FAIL  a commit whose subject says fix / no longer / crash / stall / broken is on origin/main, newer than the served version's tag and older
              than --fix-days (default 3): a fix that was committed and never shipped (Playlot 0.1.38, 2026-11 to 12).
        SKIP  the CDN is unreachable (exit 0, said clearly), a checkout or tag is missing (noted).
      --update writes the served versions as the new known-good (run only after a green smoke).
run   scripts gs-server-deploy's tools/live_sweep.sh (the real shell + CDN + packs in a browser through gpu.sh, never
      this box), scans every log it wrote, then runs pins. --no-browser: pack audit + pins only.
The known-good state lives in tools/prod_known_good.json (tracked in gs-bootstrap, override: --state / PROD_SMOKE_STATE),
so it survives a box rebuild and is shared by every box; --update-state rewrites it and the nightly run commits it.
Exit 0 green, 1 red, 2 usage. Tests: tools/test_prod_smoke.py.
"""
import argparse, json, os, re, subprocess, sys, urllib.request, glob

HERE = os.path.dirname(os.path.abspath(__file__))
ORIGIN = os.environ.get("CONTENT_ORIGIN", "https://content.gamespice.net")
OWNER = os.environ.get("CONTENT_OWNER", "gamemann")
DEFAULT_GAMES = ("game-fatal-contact game-airdrift game-zombie-zone zombie-zone-maps game-playlot playlot-maps "
                 "game-prop-hunt mg-prop-hunt-maps game-murder-mystery murder-mystery-maps game-hide-n-seek "
                 "hide-n-seek-maps mg-look-at-me mg-dangerous-delivery mg-dangerous-delivery-maps game-hungario "
                 "mg-buses-from-hell mg-smash-copter mg-wipeout mg-wipeout-maps game-deathrun mg-deathrun-maps").split()


FIXISH = re.compile(r"\b(fix(es|ed)?|no longer|repair(ed)?|regression|crash(es)?|stall(s|ed)?|broken)\b", re.I)


# Subjects of commits that change no shipped file (tooling, docs, ratchets): never count as an unshipped fix.
TOOLING = re.compile(r"^(perf_budget|ratchet|ci|docs?|tests?|tools?|readme|nightly)\b\s*[:(]", re.I)


def registry(path=None):
    return json.load(open(path or os.path.join(HERE, "prod_incidents.json")))


def scan_text(text, reg):
    """List of (incident id, line) hits for one console log."""
    hits = []
    for inc in reg["incidents"]:
        rx = re.compile(inc["pattern"], re.I)
        for line in text.splitlines():
            if rx.search(line):
                hits.append((inc["id"], line.strip()[:200]))
                break
    ld = reg.get("loading") or {}
    if ld:
        stuck, done = re.compile(ld["stuck"], re.I), re.compile(ld["loaded"], re.I)
        last_stuck = last_done = -1
        for i, line in enumerate(text.splitlines()):
            if stuck.search(line): last_stuck = i
            if done.search(line): last_done = i
        if last_stuck >= 0 and last_done < last_stuck:
            hits.append(("stuck-loading", f"'{ld['stuck']}' at line {last_stuck + 1} with no map-loaded line after it"))
    return hits


def cmd_scan(a):
    reg, red = registry(a.registry), 0
    files = [f for p in a.logs for f in (sorted(glob.glob(os.path.join(p, "*.log"))) if os.path.isdir(p) else [p])]
    if not files:
        print("prod_smoke scan: no logs to read", file=sys.stderr); return 2
    for f in files:
        hits = scan_text(open(f, errors="replace").read(), reg)
        for iid, line in hits:
            print(f"RED {os.path.basename(f)}: {iid}: {line}"); red += 1
    print(f"prod_smoke scan: {len(files)} log(s), {red} red")
    return 1 if red else 0


def vkey(v):
    return tuple(int(x) for x in re.findall(r"\d+", v.split("+")[0])[:4]) + (int((re.findall(r"\+r(\d+)", v) or ["0"])[0]),)


def served_info(repo):
    u = f"{ORIGIN}/content/{OWNER}/{repo}/latest.json"
    return json.loads(urllib.request.urlopen(urllib.request.Request(u, headers={"User-Agent": "prod_smoke/1"}), timeout=30).read())


def served(repo):
    return served_info(repo)["version"]


def published_ts(info):
    """Epoch seconds of latest.json's "published" (None when absent or unparsable)."""
    import datetime
    try:
        return datetime.datetime.fromisoformat(info["published"].replace("Z", "+00:00")).timestamp()
    except Exception:
        return None


def git(root, repo, *args):
    return subprocess.run(["git", "-C", os.path.join(root, repo), *args], capture_output=True, text=True)


def cmd_pins(a):
    state = json.load(open(a.state)) if os.path.exists(a.state) else {}
    games = a.games.split(",") if a.games else DEFAULT_GAMES
    red, cur = 0, {}
    for g in games:
        if not getattr(a, "no_fetch", False):
            git(a.root, g, "fetch", "-q", "origin")  # a stale origin/main hides a fix; failure (no network, no checkout) is ignored
        try:
            info = served_info(g)
            v = info["version"]
        except Exception as e:
            code = getattr(e, "code", None)
            if code == 404:
                print(f"note {g}: not published"); continue
            print(f"SKIP pins: CDN unreachable ({e})"); return 0
        cur[g] = v
        if g in state and vkey(v) < vkey(state[g]):
            print(f"RED {g}: served {v} is OLDER than known-good {state[g]}"); red += 1
        # The publish time is the truth: a git tag of the same number can be cut LATER and hold newer commits
        # (Playlot: CDN 0.1.38 went out 2026-11-23, tag v0.1.38 contains the 11-25 fix). Tag only when no time.
        ts = published_ts(info)
        r = git(a.root, g, "log", f"--since=@{int(ts)}", "origin/main", "--format=%ct%x09%s") if ts else git(a.root, g, "log", f"v{v}..origin/main", "--format=%ct%x09%s")
        if r.returncode != 0:
            print(f"note {g}: no publish time, no tag v{v} or no checkout in {a.root}, fix freshness not checked"); continue
        now = float(subprocess.run(["date", "+%s"], capture_output=True, text=True).stdout)
        late = [s for t, s in (l.split("\t", 1) for l in r.stdout.splitlines() if "\t" in l)
                if FIXISH.search(s) and not TOOLING.search(s) and now - float(t) > a.fix_days * 86400]
        if late:
            print(f"RED {g}: served {v}, but main holds {len(late)} fix commit(s) older than {a.fix_days} d that never shipped, e.g. '{late[0][:80]}'"); red += 1
    if a.update and not red:
        state.update(cur); os.makedirs(os.path.dirname(a.state), exist_ok=True)
        with open(a.state, "w") as f:
            json.dump(state, f, indent=1, sort_keys=True); f.write("\n")
    print(f"prod_smoke pins: {len(cur)} game(s), {red} red")
    return 1 if red else 0


def cmd_run(a):
    sweep = a.sweep
    if not os.path.exists(sweep):
        print(f"prod_smoke run: {sweep} not found (gs-server-deploy tools/live_sweep.sh)", file=sys.stderr); return 2
    out = a.out or subprocess.run(["mktemp", "-d"], capture_output=True, text=True).stdout.strip()
    cmd = [sweep, "--out", out] + (["--only", a.only] if a.only else []) + (["--local"] if a.local else []) + (["--audit-only"] if a.no_browser else [])
    rc = subprocess.call(cmd)
    red = 1 if rc else 0
    if not a.no_browser:
        red |= cmd_scan(argparse.Namespace(logs=[out], registry=None)) == 1
    pa = argparse.Namespace(root=a.root, state=a.state, fix_days=a.fix_days, games=a.games, update=False)
    red |= cmd_pins(pa) == 1
    if not red and a.update_state:
        pa.update = True; cmd_pins(pa)
    print("prod_smoke run:", "RED" if red else "green", f"(logs {out})")
    return 1 if red else 0


def cmd_gate(a):
    """The check a publish ends with: the version just uploaded is the one served, then run (sweep, scan, pins) for that game.
    Ids with no row in the live sweep (weapon packs, class packs) get the pins only. Loud on red: a publish is not done until green."""
    import time
    if a.expect:
        end, got = time.time() + a.wait, None
        while True:
            try:
                got = served(a.id)
            except Exception as e:
                got = f"unreadable ({e})"
            if got == a.expect or time.time() >= end:
                break
            time.sleep(15)
        if got != a.expect:
            print(f"prod_smoke gate: RED: {a.id} was uploaded as {a.expect} but the CDN serves {got} after {a.wait:.0f} s", file=sys.stderr)
            return 1
    ns = argparse.Namespace(**{**vars(a), "games": a.id, "only": a.id, "out": None, "sweep": a.sweep, "update_state": False, "update": False})
    rc = cmd_run(ns) if a.id in DEFAULT_GAMES else cmd_pins(ns)
    if rc:
        bar = "!" * 70
        print(f"{bar}\nPUBLISH NOT DONE: {a.id} is red in prod_smoke (above). Fix and republish, or roll the pointer back.\n{bar}", file=sys.stderr)
    return rc


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = p.add_subparsers(dest="cmd", required=True)
    s = sub.add_parser("scan"); s.add_argument("logs", nargs="+"); s.add_argument("--registry")
    for name in ("pins", "run"):
        q = sub.add_parser(name)
        q.add_argument("--root", default=os.environ.get("GS_ROOT", os.path.dirname(os.path.dirname(HERE))))
        q.add_argument("--state", default=os.environ.get("PROD_SMOKE_STATE", os.path.join(HERE, "prod_known_good.json")))
        q.add_argument("--fix-days", type=float, default=3)
        q.add_argument("--games", help="comma list of CDN repos to judge in pins (default: all games)")
        if name == "pins":
            q.add_argument("--update", action="store_true")
        else:
            q.add_argument("--sweep", default=os.path.join(os.path.dirname(os.path.dirname(HERE)), "gs-server-deploy", "tools", "live_sweep.sh"))
            q.add_argument("--only"); q.add_argument("--out"); q.add_argument("--local", action="store_true")
            q.add_argument("--no-browser", action="store_true"); q.add_argument("--update-state", action="store_true")
    g = sub.add_parser("gate", help="end-of-publish check for one content id (see cmd_gate)")
    g.add_argument("--id", required=True); g.add_argument("--expect", help="version just uploaded; wait until the CDN serves it")
    g.add_argument("--wait", type=float, default=300)
    g.add_argument("--no-browser", action="store_true"); g.add_argument("--local", action="store_true")
    g.add_argument("--root", default=os.environ.get("GS_ROOT", os.path.dirname(os.path.dirname(HERE))))
    g.add_argument("--state", default=os.environ.get("PROD_SMOKE_STATE", os.path.join(HERE, "prod_known_good.json")))
    g.add_argument("--fix-days", type=float, default=3)
    g.add_argument("--sweep", default=os.path.join(os.path.dirname(os.path.dirname(HERE)), "gs-server-deploy", "tools", "live_sweep.sh"))
    a = p.parse_args()
    return {"scan": cmd_scan, "pins": cmd_pins, "run": cmd_run, "gate": cmd_gate}[a.cmd](a)


if __name__ == "__main__":
    sys.exit(main())
