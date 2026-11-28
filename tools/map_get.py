#!/usr/bin/env python3
"""Resolve `bootstrap.sh --map-get` requests against the map packs' content.lock.json files.

  python3 -I tools/map_get.py --game DIR --out DIR [--version V] [--repo NAME=LOCK[=OWNER,OWNER]]... [SPEC...]

A map pack repository (fc-dm-maps, fc-surf-dm-maps) pins every map as its own `store` entry of its content.lock.json
(`id` gamemann/<map>, `version`, `manifest_sha256`, `into` maps/<map>), so one map is one entry and no manifest change is
needed to fetch a single map. This tool turns the requests into one synthetic lock per repository (written to --out as
<repo>.lock.json, every entry's `into` moved to maps/dev/<map>) that tools/fetch_lock.sh fetches unchanged, and writes the
new maps.dev.lock beside them as maps.dev.lock.new (the caller installs it once the fetch worked). Stdout: one
`LOCK<TAB>path<TAB>repo` line per lock. Every error is one `map-get: ...` line on stderr and exit 2.

SPEC = [owner/]pack/map[@version] | owner/map[@version] | map[@version] | owner/pack (the whole pack). A map name matches
with `_` for `-` and without its mode prefix (cp-, dm-, gg-, ctf-, dod-): orange_x3 finds cp-orange-x3 when that is the only
one. `latest` (the default) is the lock's entry; another version pins it. No SPEC: replay maps.dev.lock exactly.
"""
import argparse, difflib, json, os, sys

DEV = "maps/dev"
PREFIXES = ("cp-", "dm-", "gg-", "ctf-", "dod-")


def die(msg):
    sys.stderr.write("map-get: %s\n" % msg)
    sys.exit(2)


def norm(name):
    return name.lower().replace("_", "-")


def load(path):
    try:
        with open(path) as f:
            doc = json.load(f)
    except (OSError, ValueError) as e:
        die("cannot read %s: %s" % (path, e))
    if doc.get("format") != 1:
        die("%s: unsupported lock format" % path)
    return doc


def per_map(doc):
    """The lock's per-map entries: kind store, into maps/<name>."""
    return [p for p in doc.get("packs", []) if p.get("kind") == "store" and p.get("into", "").startswith("maps/")
            and p.get("into", "").count("/") == 1]


def name_of(p):
    return p["id"].split("/", 1)[-1]


def dev_entry(p, repo, origin, version, hashes):
    out = {"id": p["id"], "into": "%s/%s" % (DEV, name_of(p)), "kind": "store", "optional": True, "repo": repo,
           "origin": origin, "version": version, "manifest_sha256": hashes[0]}
    if hashes[1]:
        out["manifest_sha256_by_origin"] = hashes[1]
    return out


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--game", required=True)
    ap.add_argument("--out", required=True)
    ap.add_argument("--version", default="")
    ap.add_argument("--repo", action="append", default=[])
    ap.add_argument("specs", nargs="*")
    a = ap.parse_args()

    devlock_path = os.path.join(a.game, "maps.dev.lock")
    recorded = {}
    if os.path.isfile(devlock_path):
        for e in load(devlock_path).get("packs", []):
            recorded[e["id"]] = e

    chosen = []   # (entry, repo)
    if not a.specs:
        if a.version:
            die("--map-version needs a map to apply to")
        if not recorded:
            die("no maps.dev.lock in %s: name the maps to fetch, e.g. --map-get fc-dm-maps/cp-orange-x3" % a.game)
        for e in recorded.values():
            chosen.append((dict(e), e.get("repo", "")))
    else:
        repos = {}
        for r in a.repo:
            name, _, rest = r.partition("=")
            path, _, owners = rest.partition("=")
            repos[name] = {"lock": path, "owners": set(o for o in owners.split(",") if o), "doc": None}

        def doc_of(name):
            r = repos[name]
            if r["doc"] is None:
                if not r["lock"] or not os.path.isfile(r["lock"]):
                    die("pack %s: no content.lock.json available (clone it with --with-maps, or check the network)" % name)
                r["doc"] = load(r["lock"])
                r["maps"] = per_map(r["doc"])
                if not r["maps"]:
                    die("pack %s lists no per-map entries in its content.lock.json, so a single map cannot be fetched from it; "
                        "fetch the whole pack with ./bootstrap.sh --with-maps" % name)
                r["owners"] |= set(p["id"].split("/")[0] for p in r["maps"])
            return r

        for spec in a.specs:
            ver, base = "", spec
            if "@" in spec:
                base, ver = spec.rsplit("@", 1)
                if not ver:
                    die("'%s': empty version after @" % spec)
            ver = ver or a.version
            segs = base.split("/")
            if not base or any(not s for s in segs) or len(segs) > 3:
                die("'%s' is not owner/pack/map[@version]" % spec)
            owner = repo = mapn = None
            whole = False
            if len(segs) == 3:
                owner, repo, mapn = segs
            elif len(segs) == 2:
                if segs[1] in repos:
                    owner, repo, whole = segs[0], segs[1], True
                elif segs[0] in repos:
                    repo, mapn = segs
                else:
                    owner, mapn = segs
                    known = set()
                    for rn in repos:
                        known |= doc_of(rn)["owners"]
                    if owner not in known:
                        die("unknown pack '%s' in '%s' (map packs: %s; owners: %s)" % (owner, spec, ", ".join(sorted(repos)),
                                                                                       ", ".join(sorted(known))))
            elif segs[0] in repos:
                repo, whole = segs[0], True
            else:
                mapn = segs[0]
            if repo is not None and repo not in repos:
                die("unknown pack '%s' in '%s' (map packs: %s)" % (repo, spec, ", ".join(sorted(repos)) or "none"))
            pool = [repo] if repo else sorted(repos)
            if owner is not None and repo is not None and owner not in doc_of(repo)["owners"]:
                die("unknown owner '%s' for pack %s in '%s' (its owners: %s)" % (owner, repo, spec, ", ".join(sorted(repos[repo]["owners"]))))
            if whole:
                if ver and ver != "latest":
                    die("'%s': a version applies to one map, not a whole pack" % spec)
                for p in doc_of(repo)["maps"]:
                    chosen.append((p, repo))
                continue
            cands = []   # (entry, repo)
            for rn in pool:
                maps = doc_of(rn)["maps"]
                want = norm(mapn)
                hit = [p for p in maps if norm(name_of(p)) == want and (owner is None or p["id"].split("/")[0] == owner)]
                if not hit:
                    hit = [p for p in maps if (owner is None or p["id"].split("/")[0] == owner)
                           and any(norm(name_of(p)) == pre + want for pre in PREFIXES)]
                cands += [(p, rn) for p in hit]
            if not cands:
                names = sorted(set(norm(name_of(p)) for rn in pool for p in doc_of(rn)["maps"]))
                near = difflib.get_close_matches(norm(mapn), names, n=5, cutoff=0.5)
                die("unknown map '%s' in %s%s" % (mapn, ", ".join(pool), " (did you mean %s?)" % ", ".join(near) if near else
                    " (%d maps; none look like it)" % len(names)))
            if len(cands) > 1:
                die("'%s' matches several maps: %s; name one in full" % (spec, ", ".join("%s/%s" % (rn, name_of(p)) for p, rn in cands)))
            p, rn = cands[0]
            if ver and ver != "latest" and ver != p["version"]:
                p = dict(p)
                p["_want"] = ver
            chosen.append((p, rn))

    # One synthetic lock per repository, entries moved to maps/dev/<map>.
    by_repo = {}
    newdev = dict(recorded)
    for p, rn in chosen:
        if not a.specs:
            origin = p.get("origin", "")
            entry = dict(p)
        else:
            doc = load(next(r.partition("=")[2].partition("=")[0] for r in a.repo if r.partition("=")[0] == rn))
            origin = doc.get("origin", "")
            want = p.get("_want")
            if want is None:
                entry = dev_entry(p, rn, origin, p["version"], (p["manifest_sha256"], p.get("manifest_sha256_by_origin")))
            else:
                old = recorded.get(p["id"])
                if old and old.get("version") == want:
                    hashes = (old.get("manifest_sha256", ""), old.get("manifest_sha256_by_origin"))
                else:
                    hashes = ("", None)   # not in the lock: the manifest is unpinned, every file in it is still hash-checked
                entry = dev_entry(p, rn, origin, want, hashes)
        # A map fetched at another version is removed first: files of equal size would otherwise be kept.
        name = name_of(entry)
        dest = os.path.join(a.game, DEV, name)
        stamp = os.path.join(dest, ".gs-pack")
        if os.path.isfile(stamp):
            have = open(stamp).read().split()
            if len(have) >= 2 and have[0] == entry["id"] and have[1] != entry["version"]:
                import shutil
                shutil.rmtree(dest)
        by_repo.setdefault((rn or "maps", entry.get("origin", "")), []).append(entry)
        newdev[entry["id"]] = entry

    os.makedirs(a.out, exist_ok=True)
    seen = {}
    for (rn, origin), entries in sorted(by_repo.items()):
        n = seen.get(rn, 0); seen[rn] = n + 1
        path = os.path.join(a.out, "%s.lock.json" % rn if n == 0 else "%s.%d.lock.json" % (rn, n))
        with open(path, "w") as f:
            json.dump({"format": 1, "origin": origin, "mirrors": [], "packs": entries}, f, indent=1)
        sys.stdout.write("LOCK\t%s\t%s\n" % (path, rn))
        for e in entries:
            sys.stderr.write("map-get: %s %s from %s%s\n" % (name_of(e), e["version"], rn,
                             "" if e["manifest_sha256"] else " (version not pinned by the lock: manifest hash unchecked)"))
    first = next(iter(by_repo), ("", ""))
    with open(os.path.join(a.out, "maps.dev.lock.new"), "w") as f:
        json.dump({"format": 1, "origin": first[1], "mirrors": [], "packs": [newdev[k] for k in sorted(newdev)]}, f, indent=1)
        f.write("\n")


main()
