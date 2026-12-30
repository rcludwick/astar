#!/usr/bin/env python3
# astar — Copyright (c) 2026 Rob Ludwick.
# SPDX-License-Identifier: AGPL-3.0-only
# Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.
#
# Tests for compare-shots.py, the picture comparison behind
# `just app-shots-check`. Each test draws small pictures with Pillow in a
# temporary folder, runs the script on them, and reads its exit status and
# output lines.
#
# Run:  python3 -I apps/macos/Tools/test_compare_shots.py
# (needs a python3 with Pillow installed)

import json
import os
import subprocess
import sys
import tempfile
import unittest

from PIL import Image

HERE = os.path.dirname(os.path.abspath(__file__))
SCRIPT = os.path.join(HERE, "compare-shots.py")

GREY = (200, 200, 200, 255)


def picture(path, size=(620, 900), color=GREY):
    Image.new("RGBA", size, color).save(path)


class CompareShotsTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.baseline = os.path.join(self.tmp.name, "baseline")
        self.current = os.path.join(self.tmp.name, "current")
        os.makedirs(self.baseline)
        os.makedirs(self.current)

    def tearDown(self):
        self.tmp.cleanup()

    def run_script(self, *extra):
        result = subprocess.run(
            [sys.executable, "-I", SCRIPT, self.baseline, self.current, *extra],
            capture_output=True,
            text=True,
        )
        lines = [line for line in result.stdout.splitlines() if line.strip()]
        return result.returncode, lines

    def both(self, name, **kwargs):
        picture(os.path.join(self.baseline, name), **kwargs)
        picture(os.path.join(self.current, name), **kwargs)

    def test_identical_folders_pass(self):
        self.both("idle-light.png")
        self.both("idle-dark.png")
        status, lines = self.run_script()
        self.assertEqual(status, 0)
        self.assertEqual(lines, [])

    def test_one_changed_pixel_fails(self):
        self.both("idle-light.png")
        path = os.path.join(self.current, "idle-light.png")
        image = Image.open(path)
        image.putpixel((10, 20), (255, 0, 0, 255))
        image.save(path)
        status, lines = self.run_script()
        self.assertEqual(status, 1)
        self.assertIn("idle-light.png: 1 pixel differs", lines)
        # The difference picture lands beside the current pictures.
        self.assertTrue(os.path.exists(os.path.join(self.current, "diff", "idle-light.png")))

    def test_missing_file_fails(self):
        self.both("idle-light.png")
        picture(os.path.join(self.baseline, "idle-dark.png"))
        status, lines = self.run_script()
        self.assertEqual(status, 1)
        self.assertIn("idle-dark.png: missing from current", lines)

    def test_extra_file_fails(self):
        self.both("idle-light.png")
        picture(os.path.join(self.current, "new.png"))
        status, lines = self.run_script()
        self.assertEqual(status, 1)
        self.assertIn("new.png: not in baseline", lines)

    def test_size_change_fails(self):
        picture(os.path.join(self.baseline, "idle-light.png"), size=(620, 900))
        picture(os.path.join(self.current, "idle-light.png"), size=(620, 902))
        status, lines = self.run_script()
        self.assertEqual(status, 1)
        self.assertIn("idle-light.png: size 620x900 -> 620x902", lines)

    def test_tolerance_file_allows_listed_region(self):
        name = "levels-open-light.png"
        size = (100, 100)  # 10,000 pixels: 0.4% is 40 of them, 0.6% is 60
        tolerance = os.path.join(self.tmp.name, "tolerance.json")
        with open(tolerance, "w") as f:
            json.dump({name: {"max_fraction": 0.005, "max_delta": 8}}, f)

        def run_with(count, delta):
            picture(os.path.join(self.baseline, name), size=size)
            image = Image.new("RGBA", size, GREY)
            off = (GREY[0] + delta, GREY[1], GREY[2], 255)
            for i in range(count):
                image.putpixel((i % 100, i // 100), off)
            image.save(os.path.join(self.current, name))
            return self.run_script("--tolerance-file", tolerance)

        status, lines = run_with(40, 6)  # 0.4% of pixels, 6/255 off
        self.assertEqual(status, 0, lines)

        status, lines = run_with(60, 6)  # 0.6%: too many pixels
        self.assertEqual(status, 1)
        self.assertIn(f"{name}: 60 pixels differ", lines)

        status, lines = run_with(40, 9)  # few enough, but 9/255 is too far
        self.assertEqual(status, 1)
        self.assertIn(f"{name}: 40 pixels differ", lines)

    def test_malformed_tolerance_file_is_a_usage_error(self):
        self.both("idle-light.png")
        tolerance = os.path.join(self.tmp.name, "tolerance.json")
        bad = [
            "{not json",
            "[1, 2]",
            '{"idle-light.png": 0.5}',
            '{"idle-light.png": {"max_fraction": "lots"}}',
            '{"idle-light.png": {"max_pixels": 3}}',
        ]
        for text in bad:
            with open(tolerance, "w") as f:
                f.write(text)
            result = subprocess.run(
                [sys.executable, "-I", SCRIPT, self.baseline, self.current,
                 "--tolerance-file", tolerance],
                capture_output=True, text=True,
            )
            self.assertEqual(result.returncode, 2, text)
            self.assertIn("tolerance file", result.stderr, text)
            self.assertNotIn("Traceback", result.stderr, text)

    def test_tolerance_for_a_picture_not_in_the_baseline_is_a_usage_error(self):
        # A misspelt or stale name would otherwise loosen nothing and say so
        # nowhere.
        self.both("idle-light.png")
        tolerance = os.path.join(self.tmp.name, "tolerance.json")
        with open(tolerance, "w") as f:
            json.dump({"levels-opne-light.png": {"max_fraction": 0.005, "max_delta": 8}}, f)
        result = subprocess.run(
            [sys.executable, "-I", SCRIPT, self.baseline, self.current,
             "--tolerance-file", tolerance],
            capture_output=True, text=True,
        )
        self.assertEqual(result.returncode, 2, result.stderr)
        self.assertIn("levels-opne-light.png", result.stderr)
        self.assertIn("not in the baseline", result.stderr)

    # --expect: a file of patterns naming the pictures that may move.

    def run_expecting(self, text):
        path = os.path.join(self.tmp.name, "expect.txt")
        with open(path, "w") as f:
            f.write(text)
        return self.run_script("--expect", path)

    def changed(self, name):
        """A picture that is black in the current folder and grey before."""
        picture(os.path.join(self.baseline, name))
        picture(os.path.join(self.current, name), color=(0, 0, 0, 255))

    def test_expected_change_passes(self):
        self.changed("a-light.png")
        self.both("b-light.png")
        status, lines = self.run_expecting("# what moves\n\na-*\n")
        self.assertEqual(status, 0, lines)
        self.assertEqual(lines, [])
        # Still marked up, so the change can be looked at.
        self.assertTrue(os.path.exists(os.path.join(self.current, "diff", "a-light.png")))

    def test_unexpected_change_fails(self):
        self.changed("a-light.png")
        self.changed("b-light.png")
        status, lines = self.run_expecting("a-*\n")
        self.assertEqual(status, 1)
        self.assertEqual(lines, ["b-light.png: 558000 pixels differ"])

    def test_must_change_but_did_not_fails(self):
        self.both("a-light.png")
        status, lines = self.run_expecting("a-*\n")
        self.assertEqual(status, 1)
        self.assertEqual(lines, ["a-*: expected a change, none seen"])

    def test_optional_pattern_may_match_nothing(self):
        self.both("a-light.png")
        status, lines = self.run_expecting("?a-*\n")
        self.assertEqual(status, 0, lines)

    def test_optional_pattern_allows_a_change(self):
        self.changed("a-light.png")
        status, lines = self.run_expecting("?a-*\n")
        self.assertEqual(status, 0, lines)

    def test_expected_size_change_passes(self):
        picture(os.path.join(self.baseline, "a-light.png"), size=(620, 900))
        picture(os.path.join(self.current, "a-light.png"), size=(620, 902))
        status, lines = self.run_expecting("a-*\n")
        self.assertEqual(status, 0, lines)

    def test_new_picture_needs_a_line(self):
        self.both("a-light.png")
        picture(os.path.join(self.current, "c-light.png"))
        status, lines = self.run_expecting("# nothing\n")
        self.assertEqual(status, 1)
        self.assertEqual(lines, ["c-light.png: not in baseline"])
        status, lines = self.run_expecting("c-*\n")
        self.assertEqual(status, 0, lines)

    def test_missing_picture_always_fails(self):
        self.both("b-light.png")
        picture(os.path.join(self.baseline, "a-light.png"))
        status, lines = self.run_expecting("?a-*\n")
        self.assertEqual(status, 1)
        self.assertEqual(lines, ["a-light.png: missing from current"])

    def test_a_trailing_comment_is_not_part_of_the_pattern(self):
        self.changed("a-light.png")
        self.changed("b-light.png")
        status, lines = self.run_expecting("a-*    must change\n")
        self.assertEqual(status, 2, lines)
        status, lines = self.run_expecting("a-*    # must change\n?b-*# may change\n")
        self.assertEqual(status, 0, lines)

    def test_whitespace_inside_a_pattern_is_a_usage_error(self):
        self.both("a-light.png")
        path = os.path.join(self.tmp.name, "expect.txt")
        for text in ("a-*    must change\n", "?a-*\tmay change\n", "a light\n"):
            with open(path, "w") as f:
                f.write("# first line\n" + text)
            result = subprocess.run(
                [sys.executable, "-I", SCRIPT, self.baseline, self.current, "--expect", path],
                capture_output=True, text=True,
            )
            self.assertEqual(result.returncode, 2, text)
            self.assertIn("line 2", result.stderr, text)
            self.assertIn("whitespace", result.stderr, text)

    def test_unreadable_expect_file_is_a_usage_error(self):
        self.both("a-light.png")
        status, _ = self.run_script("--expect", os.path.join(self.tmp.name, "none.txt"))
        self.assertEqual(status, 2)
        status, _ = self.run_expecting("?\n")
        self.assertEqual(status, 2)


if __name__ == "__main__":
    unittest.main(verbosity=2)
