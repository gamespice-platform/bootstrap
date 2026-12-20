#!/usr/bin/env python3
"""Tests for check_urlopen_ua.py. Run: python3 tools/test_check_urlopen_ua.py"""
import os, unittest
import check_urlopen_ua as c

class T(unittest.TestCase):
    def test_bare_urlopen_string_is_bad(self):
        self.assertEqual(c.check_text('import urllib.request\nurllib.request.urlopen("https://x")\n'), [2])
    def test_request_without_ua_is_bad(self):
        self.assertEqual(c.check_text('r = urllib.request.Request(url)\n'), [1])
    def test_request_with_ua_ok(self):
        self.assertEqual(c.check_text('r = urllib.request.Request(u, headers={"User-Agent": "x/1"})\n'), [])
    def test_multiline_request_with_ua_ok(self):
        self.assertEqual(c.check_text('r = urllib.request.Request(\n  u,\n  headers={"User-Agent": "x/1"})\n'), [])
    def test_add_header_ua_ok(self):
        self.assertEqual(c.check_text('req = urllib.request.Request(url)\nreq.add_header("User-Agent", "x/1")\nurlopen(req)\n'), [])
    def test_lambda_urlopen_with_ua_ok(self):
        self.assertEqual(c.check_text('get = lambda u: urllib.request.urlopen(urllib.request.Request(u, headers={"User-Agent": "x"}))\n'), [])
    def test_urlopen_of_request_name_judged_at_request(self):
        self.assertEqual(c.check_text('r = urllib.request.Request(u, headers={"User-Agent": "x"})\nurllib.request.urlopen(r)\n'), [])
    def test_repo_tools_are_clean(self):
        here = os.path.dirname(os.path.abspath(__file__))
        self.assertEqual(c.scan([here]), [])

if __name__ == "__main__":
    unittest.main()
