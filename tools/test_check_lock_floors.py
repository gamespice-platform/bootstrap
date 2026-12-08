#!/usr/bin/env python3
"""Tests for check_lock_floors.py on throwaway git repos: a floor at the newest tag or at main above the lock is red,
a floor at the lock's level is green, an addon the lock lacks is red. Run: python3 tools/test_check_lock_floors.py"""
import os, subprocess, sys, tempfile, unittest, json
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import check_lock_floors as c


def sh(d, *a):
    subprocess.run(["git", "-C", d, "-c", "user.email=t@t", "-c", "user.name=t", *a], check=True, capture_output=True)


def repo(root, name, files, tag=None):
    d = os.path.join(root, name); os.makedirs(d)
    sh(d, "init", "-q", "-b", "main")
    for p, t in files.items():
        os.makedirs(os.path.dirname(os.path.join(d, p)) or d, exist_ok=True); open(os.path.join(d, p), "w").write(t)
    sh(d, "add", "-A"); sh(d, "commit", "-qm", "x")
    if tag: sh(d, "tag", tag)
    return d


def api(level): return {"addons/gs_bot/gs_bot_api.gd": "const LEVEL := %d\n" % level}


class T(unittest.TestCase):
    def run_check(self, tag_floor, main_floor, lock_level=61, lock_has=True):
        with tempfile.TemporaryDirectory() as root:
            repo(root, "gs-bot", api(lock_level), "v0.1.46")
            lock = os.path.join(root, "addons.lock")
            open(lock, "w").write("# c\n" + ("gs-bot\tv0.1.46\n" if lock_has else "gs-map\tv1\n"))
            g = repo(root, "game-x", {"requires.floor.json": json.dumps({"format": 1, "addons": {"gs_bot": tag_floor}})}, "v0.1.1")
            open(os.path.join(g, "requires.floor.json"), "w").write(json.dumps({"format": 1, "addons": {"gs_bot": main_floor}}))
            sh(g, "commit", "-qam", "raise", "--allow-empty"); sh(g, "update-ref", "refs/remotes/origin/main", "HEAD")
            import io, contextlib
            b = io.StringIO()
            with contextlib.redirect_stdout(b):
                rc = c.check(root, lock_file=lock, fetch=False)
            return rc, b.getvalue()

    def test_green(self):
        self.assertEqual(self.run_check(61, 61)[0], 0)

    def test_tag_above(self):
        rc, out = self.run_check(62, 61)
        self.assertEqual(rc, 1); self.assertIn("gs_bot floor 62 > lock gs-bot v0.1.46 (level 61)", out)

    def test_main_above(self):
        rc, out = self.run_check(61, 62)
        self.assertEqual(rc, 1); self.assertIn("origin/main", out)

    def test_addon_not_in_lock(self):
        rc, out = self.run_check(61, 61, lock_has=False)
        self.assertEqual(rc, 1); self.assertIn("no such addon", out)


if __name__ == "__main__":
    unittest.main()
