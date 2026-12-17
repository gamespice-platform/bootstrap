#!/usr/bin/env python3
"""Tests for check_world_bins.py on a throwaway game dir: a bin matching its manifest passes, a bin that differs is stale,
a missing bin is skipped, a worlds link is followed. Run: python3 tools/test_check_world_bins.py"""
import hashlib, json, os, sys, tempfile, unittest
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import check_world_bins as c


def world(root, wid, data, sha=None, write=True):
    d = os.path.join(root, wid); os.makedirs(d)
    json.dump({"bin": {"file": wid + ".bin", "sha256": sha or hashlib.sha256(data).hexdigest()}}, open(os.path.join(d, wid + ".json"), "w"))
    if write:
        open(os.path.join(d, wid + ".bin"), "wb").write(data)


class T(unittest.TestCase):
    def test_all(self):
        with tempfile.TemporaryDirectory() as t:
            world(t, "ok", b"a"); world(t, "bad", b"b", sha="0" * 64); world(t, "gone", b"c", write=False)
            self.assertEqual([w for w, _ in c.stale_worlds(t)], ["bad"])

    def test_link_followed(self):
        with tempfile.TemporaryDirectory() as t:
            maps = os.path.join(t, "maps"); os.makedirs(maps); world(maps, "bad", b"b", sha="0" * 64)
            game = os.path.join(t, "game"); os.makedirs(game); os.symlink(maps, os.path.join(game, "worlds_dm"))
            sys.argv = ["x", game]
            self.assertEqual(c.main(), 1)


if __name__ == "__main__":
    unittest.main()
