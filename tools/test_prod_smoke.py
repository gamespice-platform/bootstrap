"""Run: python3 -m unittest discover -s tools -p 'test_prod_smoke.py'"""
import os, sys, unittest
sys.path.insert(0, os.path.dirname(__file__))
import prod_smoke as ps


class Release(unittest.TestCase):
    def test_red_run(self):
        self.assertEqual(len(ps.judge_release("g", ("v1.0.2", "failure", "completed"), "1.0.2", "1.0.2")), 1)

    def test_tag_ahead_of_pack(self):
        out = ps.judge_release("g", ("v1.0.2", "success", "completed"), "1.0.2", "1.0.1")
        self.assertEqual(len(out), 1)
        self.assertIn("newer than the published pack", out[0])

    def test_pending_and_green_are_quiet(self):
        self.assertEqual(ps.judge_release("g", ("v1.0.2", None, "in_progress"), "1.0.2", "1.0.2"), [])
        self.assertEqual(ps.judge_release("g", None, "1.0.2", "1.0.2"), [])

    def test_red_and_behind_both_reported(self):
        self.assertEqual(len(ps.judge_release("g", ("v1.0.2", "failure", "completed"), "1.0.2", "1.0.1")), 2)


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

    def test_tooling_commits_do_not_count(self):
        self.assertTrue(ps.TOOLING.search("perf_budget: tools/perf_budget.sh links the shared wrapper, stall fixed"))
        self.assertTrue(ps.TOOLING.search("ratchet: drop baseline entries now fixed"))
        self.assertFalse(ps.TOOLING.search("Solo maps download when picked; web map switch no longer stalls"))

    def test_state_is_repo_tracked(self):
        self.assertTrue(os.path.exists(os.path.join(os.path.dirname(__file__), "prod_known_good.json")))

    def test_gate_is_wired(self):
        import subprocess
        out = subprocess.run([sys.executable, os.path.join(os.path.dirname(__file__), "prod_smoke.py"), "gate", "--help"], capture_output=True, text=True)
        self.assertEqual(out.returncode, 0)
        self.assertIn("--expect", out.stdout)

    def test_gate_red_when_cdn_serves_another_version(self):
        orig = ps.served
        ps.served = lambda repo: "0.0.1"
        try:
            rc = ps.cmd_gate(ps.argparse.Namespace(id="game-playlot", expect="9.9.9", wait=0, no_browser=True, local=False,
                                                  root="/nonexistent", state="/nonexistent", fix_days=3, sweep="/nonexistent"))
        finally:
            ps.served = orig
        self.assertEqual(rc, 1)


if __name__ == "__main__":
    unittest.main()
