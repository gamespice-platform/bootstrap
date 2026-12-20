#!/usr/bin/env python3
import os, sys, unittest
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import check_workbench_export as c

GOOD = 'include_filter="*.json, *.html"\nexclude_filter="examples/*, tools/*, docs/*"\nexport_filter="all_resources"\n'


class T(unittest.TestCase):
    def test_good(self):
        self.assertEqual(c.judge(GOOD, "x"), [])

    def test_no_html(self):
        self.assertTrue(any("*.html" in r for r in c.judge(GOOD.replace(", *.html", ""), "x")))

    def test_excluded_addon(self):
        r = c.judge(GOOD.replace("docs/*", "addons/gs_workbench/*"), "x")
        self.assertTrue(any("drops" in x for x in r))

    def test_bootstrap_is_green(self):
        here = os.path.dirname(os.path.abspath(__file__))
        self.assertEqual(c.main.__module__, "check_workbench_export")
        src = open(os.path.join(here, "..", "bootstrap.sh")).read()
        import re
        m = re.search(r"default_export_preset\(\) \{.*?\n\}\n", src, re.S)
        self.assertEqual(c.judge(m.group(0), "bootstrap"), [])


if __name__ == "__main__":
    unittest.main()
