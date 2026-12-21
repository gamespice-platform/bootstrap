"""Run: python3 -m unittest discover -s tools -p 'test_release_health.py'

Every case is a state seen in the 2026-12-10 incident (prod_incidents.json pack-release-red-2026-12)."""
import contextlib, io, os, sys, unittest
from unittest import mock
sys.path.insert(0, os.path.dirname(__file__))
import release_health as rh

H = 3600
NOW = 1_000_000_000.0


def run(tag, conclusion, age_h, status="completed", rid=48655596381):
    return {"id": rid, "tag": tag, "conclusion": conclusion, "status": status, "created": NOW - age_h * H, "url": "u"}


class Stale(unittest.TestCase):
    def test_server_deploy_smoke_red_cleared_by_fixes_red(self):
        r = run("v0.1.196", "failure", 5, rid=77)
        step = "prod-gate / Candidate smoke, CI and gs-cloud CI are green for this tag's commit"
        self.assertTrue(rh.judge_repo("gamespice-platform/server-deploy", r, step, None, False, None))
        self.assertEqual(rh.judge_repo("gamespice-platform/server-deploy", r, step, "77", False, None), [])
        self.assertTrue(rh.judge_repo("zees-games/game-x", r, step, "77", False, None))

    def test_red_for_six_days_is_stale(self):  # FC v0.1.112, 165 h
        red, _ = rh.judge_stale("game-fatal-contact", run("v0.1.112", "failure", 165), "v0.1.112", NOW - 165 * H, NOW, 6)
        self.assertEqual(len(red), 1)
        self.assertIn("STALE RED game-fatal-contact v0.1.112", red[0])
        self.assertIn("165 h", red[0])

    def test_fresh_red_is_a_note(self):
        red, notes = rh.judge_stale("fc-weapons", run("v1.4.88", "failure", 1), "v1.4.88", NOW - H, NOW, 6)
        self.assertEqual(red, [])
        self.assertIn("red (fresh)", notes[0])

    def test_green_and_pending_are_quiet(self):
        self.assertEqual(rh.judge_stale("r", run("v1", "success", 99), "v1", NOW - 99 * H, NOW, 6), ([], []))
        self.assertEqual(rh.judge_stale("r", run("v1", None, 99, "in_progress"), "v1", NOW - 99 * H, NOW, 6), ([], []))

    def test_tag_with_no_release_run(self):  # a tag nobody released
        red, _ = rh.judge_stale("r", run("v0.1.69", "success", 400), "v0.1.70", NOW - 383 * H, NOW, 6)
        self.assertIn("has no Release run", red[0])

    def test_only_tag_triggered_release_counts(self):  # gs-ci's release.yml is a reusable workflow
        self.assertTrue(rh.on_tag("name: Release\non:\n    push:\n        tags: ['v*']\njobs:\n  a: 1\n"))
        self.assertFalse(rh.on_tag("name: Release\non:\n    workflow_call:\n        inputs: {}\njobs:\n  tags: x\n"))

    def test_identity_ignores_age(self):
        a = "STALE RED fc-weapons v1.4.88 Release failure for 7 h (u)"
        b = "STALE RED fc-weapons v1.4.88 Release failure for 9 h (u)"
        self.assertEqual(rh.key_of(a), rh.key_of(b))


class Served(unittest.TestCase):
    def test_floor_above_served_pack_is_red(self):  # FC floor 61, CDN fc-weapons 1.4.85 = 54
        out = rh.judge_served("game-fatal-contact", "origin/main", {"fc_weapons": 61}, {"fc_weapons": 54}, "fc-weapons", "1.4.85")
        self.assertEqual(len(out), 1)
        self.assertIn("floor 61 > CDN-served fc-weapons 1.4.85 (level 54)", out[0])

    def test_floor_at_or_below_served_is_green(self):
        self.assertEqual(rh.judge_served("g", "v1", {"fc_weapons": 54, "gs_core": 99}, {"fc_weapons": 54}, "fc-weapons", "1.4.85"), [])

    def test_lock_pin_ahead_of_cdn_is_red(self):  # lock v1.4.88, CDN 1.4.85
        self.assertEqual(len(rh.judge_lock_pin({"fc-weapons": "v1.4.88"}, "fc-weapons", "1.4.85")), 1)
        self.assertEqual(rh.judge_lock_pin({"fc-weapons": "v1.4.85"}, "fc-weapons", "1.4.85"), [])


class Repo(unittest.TestCase):
    GREEN_SERVER = run("v0.1.191", "success", 200, rid=1)
    RED_SERVER = run("v0.1.193", "failure", 163, rid=47258246333)

    def test_server_compat_red_blocks_even_with_fixes_red(self):  # fc-weapons v1.4.88 after v1.4.87
        out = rh.judge_repo("zees-games/fc-weapons", run("v1.4.87", "failure", 30, rid=48399018718),
                            "release / release / A released server can run this pack", "48399018718", True, self.GREEN_SERVER)
        self.assertEqual(len(out), 1)
        self.assertIn("another tag fails the same way", out[0])

    def test_other_red_needs_explicit_fixes_red(self):
        r = run("v1.4.87", "failure", 30, rid=5)
        out = rh.judge_repo("o/r", r, "validate / validate / Import, parse, and run every suite", None, False, None)
        self.assertIn("--fixes-red 5", out[0])
        self.assertEqual(rh.judge_repo("o/r", r, "validate / validate / Import, parse, and run every suite", "5", False, None), [])

    def test_red_server_release_blocks_server_judged_repos(self):  # server v0.1.193 red 6.5 days
        out = rh.judge_repo("zees-games/fc-weapons", run("v1.4.85", "success", 200), "", None, True, self.RED_SERVER)
        self.assertEqual(len(out), 1)
        self.assertIn("never went live", out[0])
        self.assertEqual(rh.judge_repo("gamespice-platform/sim", run("v0.2.45", "success", 2), "", None, False, self.RED_SERVER), [])

    def test_server_compat_false_in_release_yml_ignores_server_and_compat_red(self):
        yml = "with:\n  pack: true\n  server-compat: false\n"
        self.assertFalse(rh.judges_server(yml))
        self.assertTrue(rh.judges_server("with:\n  pack: true\n"))
        self.assertTrue(rh.compat_off(yml))
        self.assertFalse(rh.compat_off("with:\n  server-compat: true\n"))
        step = "release / release / A released server can run this pack"
        r = run("v0.1.19", "failure", 30, rid=7)
        self.assertEqual(rh.judge_repo("o/r", r, step, None, False, self.RED_SERVER, False, True), [])
        self.assertTrue(rh.judge_repo("o/r", r, step, None, False, self.RED_SERVER, False, False))
        # every other red step still blocks
        self.assertTrue(rh.judge_repo("o/r", r, "validate / validate / Import, parse, and run every suite", None, False, None, False, True))

    def test_green_is_green(self):
        self.assertEqual(rh.judge_repo("o/r", run("v1", "success", 2), "", None, True, self.GREEN_SERVER), [])

    COMPAT = "release / release / A released server can run this pack"

    def test_compat_red_superseded_only_when_a_b_c_hold(self):  # fc-weapons v1.4.88 vs server v0.1.193, main 4ab8cec
        r = run("v1.4.88", "failure", 12, rid=48655596381)
        ok, ev = rh.judge_superseded(self.COMPAT, "aaa", "bbb", True, "v0.1.194", 0)
        self.assertTrue(ok)
        self.assertEqual(len(ev), 3)
        self.assertEqual(rh.judge_repo("zees-games/fc-weapons", r, self.COMPAT, None, True, self.GREEN_SERVER, ok), [])
        for args in [("release / release / Build the artifact", "aaa", "bbb", True, "v0.1.194", 0),  # (a) another step
                     (self.COMPAT, "aaa", "aaa", True, "v0.1.194", 0),       # (b) the red tag's own commit
                     (self.COMPAT, "aaa", "bbb", False, "v0.1.194", 0),      # (b) not a descendant
                     (self.COMPAT, None, "bbb", True, "v0.1.194", 0),        # (b) red tag unreadable
                     (self.COMPAT, "aaa", "bbb", True, None, 0),             # (c) no green server Release
                     (self.COMPAT, "aaa", "bbb", True, "v0.1.194", 1),       # (c) compat fails now
                     (self.COMPAT, "aaa", "bbb", True, "v0.1.194", None)]:   # (c) compat never ran
            self.assertFalse(rh.judge_superseded(*args)[0], args)

    BOOT = "release / release / The pack boots on a released server"

    def test_boot_red_superseded_only_when_a_b_c_hold(self):  # game-fatal-contact v0.1.115, gs-ci v1.4.13 wrong-owner clone
        r = run("v0.1.115", "failure", 12, rid=48884090992)
        ok, ev = rh.judge_superseded(self.BOOT, "aaa", "bbb", True, "v0.1.195", 0)
        self.assertTrue(ok)
        self.assertIn("boots", ev[2])
        self.assertEqual(rh.judge_repo("zees-games/game-fatal-contact", r, self.BOOT, None, True, self.GREEN_SERVER, ok), [])
        for args in [(self.BOOT, "aaa", "aaa", True, "v0.1.195", 0),       # (b) the red tag's own commit
                     (self.BOOT, "aaa", "bbb", False, "v0.1.195", 0),      # (b) not a descendant
                     (self.BOOT, "aaa", "bbb", True, None, 0),             # (c) no green server Release
                     (self.BOOT, "aaa", "bbb", True, "v0.1.195", 1),       # (c) the pack does not boot now
                     (self.BOOT, "aaa", "bbb", True, "v0.1.195", None)]:   # (c) boot check never ran
            self.assertFalse(rh.judge_superseded(*args)[0], args)
        out = rh.judge_repo("zees-games/game-fatal-contact", r, self.BOOT, None, True, self.GREEN_SERVER, False)
        self.assertEqual(len(out), 1)
        self.assertIn("another tag fails the same way", out[0])

    def test_run_boot_cmd(self):
        self.assertIsNone(rh.run_boot_cmd(None, "o/r", "abc", "v1")[0])
        rc, ev = rh.run_boot_cmd('test "$GS_BOOT_SHA $GS_BOOT_SERVER $GS_BOOT_SLUG" = "abc v1 o/r"; echo hi', "o/r", "abc", "v1")
        self.assertEqual(rc, 0)
        self.assertEqual(rh.run_boot_cmd("exit 3", "o/r", "abc", "v1")[0], 3)

    def test_superseded_never_waives_another_red(self):
        for step in ("release / release / Build the artifact", "release / prod-gate / prod smoke",
                     "release / release / server-compat floors"):
            out = rh.judge_repo("o/r", run("v1", "failure", 30, rid=7), step, None, False, None, True)
            self.assertEqual(len(out), 1, step)
        out = rh.judge_repo("o/r", run("v1", "failure", 30, rid=7), self.COMPAT, None, False, None, False)
        self.assertIn("another tag fails the same way", out[0])

    def test_superseded_still_needs_a_green_server(self):
        r = run("v1.4.88", "failure", 12, rid=48655596381)
        out = rh.judge_repo("zees-games/fc-weapons", r, self.COMPAT, None, True, self.RED_SERVER, True)
        self.assertEqual(len(out), 1)
        self.assertIn("never went live", out[0])

    def test_compat_addons_from_log(self):
        log = ("2026-12-10T21:54:35.3967545Z checking 2 addon requirement(s) against x@v0.1.193\n"
               "2026-12-10T21:54:35.3967545Z   ok    gs_combat 7 (server has 7, gs-combat v0.1.28)\n"
               "2026-12-10T21:54:35.3967545Z   FAIL  needs gs_weapon API level 77; the server at v0.1.193 locks ...\n")
        self.assertEqual(rh.compat_addons(log), ["gs_combat", "gs_weapon"])

    def test_compat_addons_ignores_other_ok_lines(self):
        log = ("2026-12-12T20:01:36Z   ok   the publisher accepts game-x-0.1.47-pack.zip (dry run)\n"
               "2026-12-12T20:01:40Z   ok    gs_core 58 (server has 62, gs-core v0.1.70)\n"
               "2026-12-12T20:01:40Z   FAIL  needs gs_ui API level 32; the server at v0.1.195 locks ...\n")
        self.assertEqual(rh.compat_addons(log), ["gs_core", "gs_ui"])

    def test_server_run_skips_tags_without_release_run(self):
        runs = {"v0.1.206": run("v0.1.206", "success", 5)}
        got = rh.newest_released_server_run(["v0.1.212", "v0.1.211", "v0.1.206"], runs.get)
        self.assertEqual(got["tag"], "v0.1.206")
        self.assertIsNone(rh.newest_released_server_run(["v0.1.212"], runs.get))
        runs["v0.1.211"] = run("v0.1.211", "failure", 1)
        self.assertEqual(rh.newest_released_server_run(["v0.1.212", "v0.1.211", "v0.1.206"], runs.get)["conclusion"], "failure")

    def test_judges_server(self):
        self.assertTrue(rh.judges_server("    with:\n      pack: true\n"))
        self.assertTrue(rh.judges_server("      server-compat: true\n"))
        self.assertFalse(rh.judges_server("      godot: true\n"))


class FileNightly(unittest.TestCase):
    """The nightly CLI's statuses are inbox, queue, active, review, done, wontfix: 'open' was refused silently."""

    def file(self, show_rc, fail=()):
        calls = []

        def fake(cmd, **_):
            calls.append(cmd[1:])
            rc = show_rc if cmd[1] == "show" else int(cmd[1] in fail)
            return rh.subprocess.CompletedProcess(cmd, rc, "", "bad status" if rc else "")
        err = io.StringIO()
        with mock.patch.object(rh.subprocess, "run", fake), contextlib.redirect_stderr(err):
            rh.file_nightly("k", ["STALE RED a v1 x"], 6)
        return calls, err.getvalue()

    def test_known_item_is_requeued(self):
        calls, err = self.file(0)
        self.assertEqual(calls[-1], ["set", "k", "--status", "queue", "--top"])
        self.assertEqual(err, "")

    def test_new_item_has_done_when(self):
        calls, _ = self.file(1)
        self.assertEqual(calls[-1][0], "add")
        self.assertIn("--done-when", calls[-1])

    def test_a_refused_write_is_reported(self):
        self.assertIn("nightly set failed: bad status", self.file(0, fail=("set",))[1])


if __name__ == "__main__":
    unittest.main()
