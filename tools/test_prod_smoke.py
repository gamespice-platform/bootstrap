"""Run: python3 -m unittest discover -s tools -p 'test_prod_smoke.py'"""
import os, subprocess, sys, tempfile, unittest
sys.path.insert(0, os.path.dirname(__file__))
import prod_smoke as ps


class Release(unittest.TestCase):
    def test_red_run(self):
        self.assertEqual(len(ps.judge_release("g", ("v1.0.2", "failure", "completed"), "1.0.2", "1.0.2")), 1)

    def test_tag_ahead_of_pack(self):
        out = ps.judge_release("g", ("v1.0.2", "success", "completed"), "1.0.2", "1.0.1")
        self.assertEqual(len(out), 1)
        self.assertIn("is not the published pack", out[0])

    def test_old_higher_series_does_not_hide_the_newest_tag(self):
        self.assertEqual(len(ps.judge_release("g", None, "0.1.89", "1.0.40")), 1)
        self.assertEqual(ps.judge_release("g", None, "0.1.89", "0.1.89+r2"), [])
        self.assertEqual(len(ps.judge_release("g", None, "0.1.89+r2", "0.1.89")), 1)

    def test_latest_tag_is_the_newest_by_date(self):
        with tempfile.TemporaryDirectory() as root:
            repo = os.path.join(root, "g")
            env = dict(os.environ, GIT_AUTHOR_NAME="t", GIT_AUTHOR_EMAIL="t@t", GIT_COMMITTER_NAME="t", GIT_COMMITTER_EMAIL="t@t")
            run = lambda when, *a: subprocess.run(["git", "-C", repo, "-c", "core.hooksPath=/dev/null", *a], check=True, capture_output=True,
                                                  env=dict(env, GIT_COMMITTER_DATE=when))
            os.mkdir(repo)
            run("2026-01-01T00:00:00Z", "init", "-q")
            run("2026-01-01T00:00:00Z", "commit", "-q", "--allow-empty", "-m", "a")
            run("2026-01-01T00:00:00Z", "tag", "-a", "v1.0.40", "-m", "old")
            run("2026-02-01T00:00:00Z", "tag", "-a", "v0.1.89", "-m", "new")
            self.assertEqual(ps.latest_tag(root, "g"), "0.1.89")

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

    def test_pointer_lock_refusal_is_not_red(self):
        log = "87.2 [pageerror] A user gesture is required to request Pointer Lock.\n"
        self.assertEqual(ps.scan_text(log, self.reg), [])

    def test_real_pageerror_still_red(self):
        for line in ("2.2 [pageerror] RuntimeError: unreachable", "2.2 [pageerror] A user gesture is required to play audio",
                     "2.2 [pageerror] Pointer Lock failed: RuntimeError: unreachable"):
            self.assertIn("script-broken", [i for i, _ in ps.scan_text(line + "\n", self.reg)], line)
        # an ignored line does not hide a real one next to it
        both = "1.0 [pageerror] A user gesture is required to request Pointer Lock.\n2.0 [error] Parse Error: x\n"
        self.assertIn("script-broken", [i for i, _ in ps.scan_text(both, self.reg)])

    def test_mount_info_line_is_not_a_404(self):
        ok = "25.3 [log] inf cloud.mount mounted build_ms=76 files=404 uids_ms=410 content=gamemann/mg-prop-hunt@1.0.4\n"
        self.assertEqual(ps.scan_text(ok, self.reg), [])

    def test_log_timestamp_404_is_not_a_404(self):
        # a log line stamped 404.2 s (404 seconds into the run) that mentions a manifest is not an HTTP 404
        ok = "404.2 [log] WRN gs_map.bsp_mesh deprecated legacy manifest format, republish the pack expected=gs-bsp-mesh\n"
        self.assertEqual(ps.scan_text(ok, self.reg), [])
        ok = "410.7 [log] inf cloud.mount content=gamemann/x@1.0.4 ok\n"
        self.assertEqual(ps.scan_text(ok, self.reg), [])

    def test_real_404_still_red(self):
        for line in ("3.1 [error] GET https://content.gamespice.net/content/gamemann/x/1.0.4/manifest.json 404",
                     "3.1 [error] cloud.mount failed: content=gamemann/x@1.0.4 http 404",
                     "3.1 [error] cloud.mount mounted nothing; pack manifest 410"):
            self.assertIn("pack-404", [i for i, _ in ps.scan_text(line + "\n", self.reg)], line)

    def test_late_fixes_ignore_pins_and_unshipped_files_only(self):
        old = 1000.0
        log = ("@@%d\tPin gs-sim v0.2.44 (contacts table fix)\n\ncontent.lock.json\n"
               "@@%d\tFix CI: regenerate the workflow\n\n.github/workflows/ci.yml\ntools/x.sh\n"
               "@@%d\theadless_net: fixed wait\n\nexamples/headless_net.gd\n"
               "@@%d\tFix the stall on map switch\n\ngame/zz_map.gd\nREADME.md\n") % (old, old, old, old)
        self.assertEqual(ps.late_fixes(log, old + 10 * 86400, 3), ["Fix the stall on map switch"])
        self.assertEqual(ps.late_fixes(log, old + 86400, 3), [])  # younger than fix_days

    def test_shipped_fix_in_game_code_is_red(self):
        log = "@@1000\tcrash on respawn fixed\n\ngame/player.gd\n"
        self.assertEqual(len(ps.late_fixes(log, 1000 + 9 * 86400, 3)), 1)

    def test_state_is_repo_tracked(self):
        self.assertTrue(os.path.exists(os.path.join(os.path.dirname(__file__), "prod_known_good.json")))

    def test_gate_is_wired(self):
        import subprocess
        out = subprocess.run([sys.executable, os.path.join(os.path.dirname(__file__), "prod_smoke.py"), "gate", "--help"], capture_output=True, text=True)
        self.assertEqual(out.returncode, 0)
        self.assertIn("--expect", out.stdout)

    def test_reached_through_a_linked_sibling(self):
        # publish_pack's form: <link to gs-cloud>/../gs-bootstrap/tools/prod_smoke.py, the link living elsewhere
        import subprocess, tempfile
        me = os.path.dirname(os.path.realpath(__file__))
        with tempfile.TemporaryDirectory() as d:
            real, wt = os.path.join(d, "real"), os.path.join(d, "wt")
            os.makedirs(os.path.join(real, "gs-cloud", "tools")); os.makedirs(wt)
            os.symlink(os.path.dirname(me), os.path.join(real, "gs-bootstrap"))
            os.symlink(os.path.join(real, "gs-cloud"), os.path.join(wt, "gs-cloud"))
            log = os.path.join(d, "empty.log"); open(log, "w").close()
            path = os.path.join(wt, "gs-cloud", "..", "gs-bootstrap", "tools", "prod_smoke.py")
            out = subprocess.run([sys.executable, path, "scan", log], capture_output=True, text=True)
        self.assertNotIn("FileNotFoundError", out.stderr)
        self.assertEqual(out.returncode, 0, out.stderr[-400:])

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
