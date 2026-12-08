"""Run: python3 -m unittest discover -s tools -p 'test_prod_smoke.py'"""
import os, sys, unittest
sys.path.insert(0, os.path.dirname(__file__))
import prod_smoke as ps


class Smoke(unittest.TestCase):
    reg = ps.registry()

    def test_every_incident_matches_its_sample(self):
        for inc in self.reg["incidents"]:
            ids = [i for i, _ in ps.scan_text(inc["sample"], self.reg)]
            self.assertIn(inc["id"], ids, inc["id"])

    def test_playlot_packedscene_is_red(self):
        log = "1.0 [log] Loading the map\n2.0 [error] A map's scene path must point at a PackedScene.\n"
        ids = [i for i, _ in ps.scan_text(log, self.reg)]
        self.assertIn("playlot-packedscene-2026-11", ids)
        self.assertIn("stuck-loading", ids)

    def test_clean_run_is_green(self):
        log = "1.0 [log] solo game started\n2.0 [log] Loading the map\n9.0 [log] world built\n"
        self.assertEqual(ps.scan_text(log, self.reg), [])

    def test_stuck_without_load_line(self):
        self.assertEqual([i for i, _ in ps.scan_text("3.0 [log] Loading the map\n", self.reg)], ["stuck-loading"])

    def test_version_order(self):
        self.assertLess(ps.vkey("0.1.38"), ps.vkey("0.1.42"))
        self.assertLess(ps.vkey("1.0.3"), ps.vkey("1.0.3+r1"))
        self.assertLess(ps.vkey("0.9.0"), ps.vkey("0.10.0"))

    def test_fixish_subjects(self):
        self.assertTrue(ps.FIXISH.search("Solo maps download when picked; web map switch no longer stalls"))
        self.assertFalse(ps.FIXISH.search("Playlot NPC world: all_npcs"))


if __name__ == "__main__":
    unittest.main()
