#!/usr/bin/env python3
# astar — Copyright (c) 2026 Rob Ludwick.
# SPDX-License-Identifier: AGPL-3.0-only
# Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.
#
# Tests for phone-shots-page.py, which writes the page that puts each iPhone
# picture beside its Mac picture. Needs no Pillow: the pictures are empty files.
#
# Run:  python3 -I apps/macos/Tools/test_phone_shots_page.py

import importlib.util
import os
import re
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
SPEC = importlib.util.spec_from_file_location(
    "phone_shots_page", os.path.join(HERE, "phone-shots-page.py")
)
page = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(page)


def touch(root, *parts):
    path = os.path.join(root, *parts)
    os.makedirs(os.path.dirname(path), exist_ok=True)
    open(path, "wb").close()


def row_html(html, name):
    match = re.search(
        r'<tr class="state" data-state="%s">(.*?)</tr>' % re.escape(name), html, re.S
    )
    return match.group(1) if match else None


class PhoneShotsPageTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        root = self.tmp.name
        touch(root, "mac", "a-light.png")
        touch(root, "phone", "a-light.png")
        touch(root, "phone", "phone-landscape-light.png")
        self.html = page.build(root)

    def tearDown(self):
        self.tmp.cleanup()

    def test_row_with_both_pictures(self):
        row = row_html(self.html, "a")
        self.assertIsNotNone(row)
        self.assertIn('src="mac/a-light.png"', row)
        self.assertIn('src="phone/a-light.png"', row)

    def test_phone_only_row_has_an_empty_mac_cell(self):
        row = row_html(self.html, "phone-landscape")
        self.assertIsNotNone(row)
        self.assertIn('src="phone/phone-landscape-light.png"', row)
        self.assertNotIn('src="mac/', row)
        self.assertIn('class="cell mac empty"', row)

    def test_no_row_is_dropped(self):
        self.assertEqual(self.html.count('<tr class="state"'), 2)

    def test_mac_only_row_is_kept(self):
        touch(self.tmp.name, "mac", "sstv-sheet-ready-dark.png")
        html = page.build(self.tmp.name)
        row = row_html(html, "sstv-sheet-ready")
        self.assertIsNotNone(row)
        self.assertIn('src="mac/sstv-sheet-ready-dark.png"', row)
        self.assertNotIn('src="phone/', row)

    def test_write_makes_index_html(self):
        path = page.write(self.tmp.name)
        self.assertEqual(os.path.basename(path), "index.html")
        self.assertTrue(os.path.isfile(path))


if __name__ == "__main__":
    unittest.main()
