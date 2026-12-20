#!/usr/bin/env python3
"""Fails when a urllib fetch sends Python's default User-Agent.

Cloudflare in front of content.gamespice.net refuses `Python-urllib/x` (and an empty agent) with 403 / error 1010, so every
urlopen/Request in a tool must carry a User-Agent header. Scans *.py and the python heredocs of *.sh under the given paths
(default: tools/ and scripts/) and reports each `urlopen(` / `Request(` statement that has no "User-Agent" in it or, for a
Request bound to a name, in an add_header("User-Agent", ...) of the same file.

    tools/check_urlopen_ua.py [PATH ...]      exit 1 listing file:line of each offender

Note: a runner IP can also be refused whatever the agent (Cloudflare ASN rule, 2026-12-20: GitHub-hosted runners got 403 for
every agent, curl included). That is a Cloudflare rule, not something a header fixes.
"""
import os, re, sys

CALL = re.compile(r"\b(?:urlopen|(?:urllib\.)?request\.Request|\bRequest)\(")

def statement(lines, i):
    """The call starting at lines[i], to its closing paren (balanced, at most 8 lines)."""
    text, depth, started = "", 0, False
    for ln in lines[i:i + 8]:
        text += ln + "\n"
        for ch in ln:
            if ch == "(": depth += 1; started = True
            elif ch == ")": depth -= 1
        if started and depth <= 0: break
    return text

def check_text(text):
    """Offending 1-based line numbers in one file's text."""
    lines = text.splitlines()
    file_adds_ua = bool(re.search(r"add_header\(\s*[\"']User-Agent", text, re.I))
    bad = []
    for i, ln in enumerate(lines):
        if ln.lstrip().startswith("#"): continue
        m = CALL.search(ln)
        if not m: continue
        stmt = statement(lines, i)
        near = "\n".join(lines[max(0, i - 6):i]) + "\n" + stmt  # a headers dict built a few lines above counts
        if re.search(r"User-Agent", near, re.I) or file_adds_ua: continue
        # urlopen(name) of a Request built elsewhere is judged at that Request.
        if m.group(0).startswith("urlopen") and re.match(r"urlopen\(\s*[A-Za-z_]\w*\s*[,)]", stmt[m.start():]) and \
           not re.match(r"urlopen\(\s*(?:f?[\"']|url\b)", stmt[m.start():]):
            continue
        bad.append(i + 1)
    return bad

def scan(paths):
    out = []
    for root in paths:
        files = [root] if os.path.isfile(root) else [os.path.join(d, f) for d, _, fs in os.walk(root) for f in fs]
        for p in files:
            if not p.endswith((".py", ".sh")) or os.path.basename(p) == os.path.basename(__file__): continue
            try: text = open(p, encoding="utf-8", errors="replace").read()
            except OSError: continue
            out += [(p, n) for n in check_text(text)]
    return out

def main(argv):
    here = os.path.dirname(os.path.abspath(__file__))
    paths = argv or [d for d in (os.path.join(here), os.path.join(here, "..", "scripts")) if os.path.isdir(d)]
    bad = scan(paths)
    for p, n in bad: print(f"{p}:{n}: urlopen/Request without a User-Agent header (Cloudflare refuses Python-urllib)")
    if bad: return 1
    print("check_urlopen_ua: ok")
    return 0

if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
