"""Run: python3 -m unittest discover -s tools -p 'test_check_ci_pins.py'"""
import os, subprocess, sys, tempfile, unittest
sys.path.insert(0, os.path.dirname(__file__))
import check_ci_pins as c

WF = "jobs:\n  v:\n    uses: gamespice-platform/ci/.github/workflows/validate.yml@%s  # note\n"


class Judge(unittest.TestCase):
    def test_floor_and_newer_pass(self):
        self.assertIsNone(c.judge("v1.4.9", "v1.4.9"))
        self.assertIsNone(c.judge("v1.5.0", "v1.4.9"))
        self.assertIsNone(c.judge("v1.10.0", "v1.4.9"))

    def test_older_sha_and_moving_fail(self):
        self.assertIn("older", c.judge("v1.4.8", "v1.4.9"))
        self.assertIn("SHA", c.judge("ae5974bd12e6c7c6dba61177ca8462599ece6430", "v1.4.9"))
        self.assertIn("moving", c.judge("v1", "v1.4.9"))
        self.assertIn("moving", c.judge("main", "v1.4.9"))


class Scan(unittest.TestCase):
    def mk(self, root, name, ref):
        d = f"{root}/{name}"
        os.makedirs(f"{d}/.github/workflows")
        open(f"{d}/.github/workflows/ci.yml", "w").write(WF % ref)
        for cmd in (["init", "-q"], ["add", "."], ["-c", "user.name=t", "-c", "user.email=t@t", "commit", "-qm", "x"]):
            subprocess.run(["git", "-C", d, *cmd], check=True, capture_output=True)

    def test_reads_committed_workflows(self):
        with tempfile.TemporaryDirectory() as t:
            self.mk(t, "old", "v1.4.6")
            self.mk(t, "new", "v1.4.9")
            self.assertEqual(len(c.scan_repo(f"{t}/old", "origin/main", "v1.4.9")), 1)
            self.assertEqual(c.scan_repo(f"{t}/new", "origin/main", "v1.4.9"), [])
            self.assertEqual(c.check(t, quiet=True), 1)
            self.assertEqual(c.check(t, repos=["new"], quiet=True), 0)


if __name__ == "__main__":
    unittest.main()
