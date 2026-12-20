#!/usr/bin/env python3
"""A release export carries the workbench: its scripts and its HTTP page.

    tools/check_workbench_export.py [--bootstrap bootstrap.sh] [--cfg export_presets.cfg ...] [--root DIR]

Why (2026-12 workbench rollout): the HTTP page is addons/gs_workbench/web/index.html. An export that leaves out
`*.html` or excludes the addon opens no panel and answers 404, and nothing says so until a player presses `;`.

Judged for the preset bootstrap.sh writes (default_export_preset), for each --cfg, and for every
`<root>/*/export_presets.cfg`: each preset must
  - not exclude (exclude_filter, Godot's whole-path glob) any workbench script or the page, and
  - include the page by an include_filter pattern (export_filter all_resources ships scripts and scenes itself).
Exit 0 green, 1 red, 2 usage. Tests: tools/test_check_workbench_export.py.
"""
import argparse, fnmatch, glob, os, re, sys

PAGE = "addons/gs_workbench/web/index.html"
SCRIPTS = ["addons/gs_workbench/gs_workbench_http.gd", "addons/gs_workbench/gs_workbench_spawn_editor.gd",
           "addons/gs_game/runtime/gs_game_workbench.gd", "addons/gs_game/runtime/gs_game_map_edit_mode.gd"]


def filters(text, key):
    out = []
    for m in re.finditer(r'^\s*%s\s*=\s*"(.*)"\s*$' % key, text, re.M):
        out.append([p.strip() for p in m.group(1).split(",") if p.strip()])
    return out


def matches(path, pats):
    return [p for p in pats if fnmatch.fnmatchcase(path, p) or fnmatch.fnmatchcase("res://" + path, p)]


def judge(text, label):
    """The red lines for one cfg text (a bootstrap heredoc or an export_presets.cfg)."""
    reds = []
    inc, exc, flt = filters(text, "include_filter"), filters(text, "exclude_filter"), filters(text, "export_filter")
    if not inc:
        return ["%s: no preset found" % label]
    for i, (ip, ep) in enumerate(zip(inc, exc)):
        for f in [PAGE] + SCRIPTS:
            hit = matches(f, ep)
            if hit:
                reds.append("%s preset %d: exclude_filter %s drops %s" % (label, i, hit[0], f))
        if not matches(PAGE, ip):
            reds.append("%s preset %d: include_filter has no pattern for %s (add *.html)" % (label, i, PAGE))
    return reds


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--bootstrap", default=os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "bootstrap.sh"))
    ap.add_argument("--cfg", action="append", default=[])
    ap.add_argument("--root")
    a = ap.parse_args()
    reds, n = [], 0
    if a.bootstrap and os.path.isfile(a.bootstrap):
        src = open(a.bootstrap).read()
        m = re.search(r"default_export_preset\(\) \{.*?\n\}\n", src, re.S)
        if m is None:
            reds.append("bootstrap.sh: default_export_preset not found")
        else:
            reds += judge(m.group(0), "bootstrap.sh default preset")
            n += 1
    cfgs = list(a.cfg) + (glob.glob(os.path.join(a.root, "*", "export_presets.cfg")) if a.root else [])
    for c in cfgs:
        reds += judge(open(c).read(), c)
        n += 1
    for r in reds:
        print("RED " + r)
    print("check_workbench_export: %d source(s), %d red" % (n, len(reds)))
    return 1 if reds else 0


if __name__ == "__main__":
    sys.exit(main())
