#!/usr/bin/env python3
# astar — Copyright (c) 2026 Rob Ludwick.
# SPDX-License-Identifier: AGPL-3.0-only
# Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.
#
# Tests for look-page.py, which writes the page that puts each picture from
# before a change beside the one from after it. Needs no Pillow: the page
# compares bytes, so any bytes will do for a picture.
#
# Run:  python3 -I apps/macos/Tools/test_look_page.py

import base64
import contextlib
import importlib.util
import io
import os
import re
import shutil
import struct
import subprocess
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
SCRIPT = os.path.join(HERE, "look-page.py")
SPEC = importlib.util.spec_from_file_location("look_page", SCRIPT)
page = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(page)


def put(root, side, name, data):
    path = os.path.join(root, side, name)
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "wb") as f:
        f.write(data)


def png(width, height, more=b""):
    """As much of a PNG as says how large it is."""
    return b"\x89PNG\r\n\x1a\n" + struct.pack(">I4sII", 13, b"IHDR", width, height) + more


def row_html(html, name, platform="mac"):
    match = re.search(
        r'<article class="state" data-state="%s" data-platform="%s">(.*?)</article>'
        % (re.escape(name), platform),
        html,
        re.S,
    )
    return match.group(1) if match else None


def section(html, anchor):
    match = re.search(r'<section id="%s">(.*?)</section>' % anchor, html, re.S)
    return match.group(1) if match else None


class LookPageTests(unittest.TestCase):
    def setUp(self):
        # These pages have no gallery, and the tool says so each time.
        quiet = contextlib.redirect_stderr(io.StringIO())
        quiet.__enter__()
        self.addCleanup(quiet.__exit__, None, None, None)
        self.tmp = tempfile.TemporaryDirectory()
        root = self.tmp.name
        self.before = os.path.join(root, "before")
        self.after = os.path.join(root, "after")
        self.out = os.path.join(root, "out")
        put(root, "before", "a-light.png", b"old")
        put(root, "after", "a-light.png", b"new")
        put(root, "before", "b-light.png", b"gone")
        put(root, "after", "c-light.png", b"fresh")

    def tearDown(self):
        self.tmp.cleanup()

    def html(self):
        with open(page.write(self.before, self.after, self.out), encoding="utf-8") as f:
            return f.read()

    def test_changed_row_has_both_pictures(self):
        row = row_html(self.html(), "a")
        self.assertIsNotNone(row)
        self.assertIn('src="before/a-light.png"', row)
        self.assertIn('src="after/a-light.png"', row)
        self.assertIn(">changed</span>", row)

    def test_removed_row(self):
        row = row_html(self.html(), "b")
        self.assertIsNotNone(row)
        self.assertIn(">removed</span>", row)
        self.assertIn('src="before/b-light.png"', row)
        self.assertNotIn('src="after/', row)

    def test_new_row(self):
        row = row_html(self.html(), "c")
        self.assertIsNotNone(row)
        self.assertIn(">new</span>", row)
        self.assertIn('src="after/c-light.png"', row)
        self.assertNotIn('src="before/', row)

    def test_unchanged_screens_are_named_and_not_drawn(self):
        for name in ("0-first-light.png", "d-dark.png"):
            put(self.tmp.name, "before", name, b"same")
            put(self.tmp.name, "after", name, b"same")
        html = self.html()
        self.assertEqual(html.count("did not change"), 1)
        self.assertIn("0-first, d", html)
        self.assertIsNone(row_html(html, "d"))
        self.assertNotIn("d-dark.png", html)

    def test_no_word_of_unchanged_screens_without_any(self):
        self.assertNotIn("did not change", self.html())

    def test_one_changed_scheme_makes_the_state_changed(self):
        put(self.tmp.name, "before", "a-dark.png", b"same")
        put(self.tmp.name, "after", "a-dark.png", b"same")
        row = row_html(self.html(), "a")
        self.assertIn(">changed</span>", row)
        self.assertEqual(row.count("<img"), 4)

    def test_every_picture_says_what_it_is(self):
        html = self.html()
        images = re.findall(r"<img[^>]*>", html)
        self.assertEqual(len(images), 4)
        alts = [re.search(r'alt="([^"]*)"', image).group(1) for image in images]
        self.assertEqual(
            alts, ["a, light, before", "a, light, after", "b, light, before", "c, light, after"]
        )

    def test_the_page_holds_its_own_pictures(self):
        # The page can be moved or served from its own folder.
        html = self.html()
        for src in re.findall(r'src="([^"]*)"', html):
            self.assertTrue(os.path.isfile(os.path.join(self.out, src)), src)

    def test_writing_again_drops_a_picture_that_went(self):
        self.html()
        os.remove(os.path.join(self.before, "b-light.png"))
        self.assertIsNone(row_html(self.html(), "b"))
        self.assertFalse(os.path.exists(os.path.join(self.out, "before", "b-light.png")))

    def test_the_grey_controls_note(self):
        note = "stock controls look grey"
        self.addCleanup(setattr, page, "ACTIVE_LOOK", page.ACTIVE_LOOK)
        for active, shown in ((True, False), (False, True)):
            page.ACTIVE_LOOK = active
            self.assertEqual(note in self.html(), shown)

    def run_script(self, *args):
        return subprocess.run(
            [sys.executable, "-I", SCRIPT, *args], capture_output=True, text=True
        )

    def test_a_folder_without_pictures_is_a_usage_error(self):
        empty = os.path.join(self.tmp.name, "empty")
        # Pictures, but none named -light or -dark.
        put(self.tmp.name, "empty", "plain.png", b"x")
        missing = os.path.join(self.tmp.name, "none")
        for folder in (empty, missing):
            for args in ([folder, self.after, self.out], [self.before, folder, self.out]):
                result = self.run_script(*args)
                self.assertEqual(result.returncode, 2, args)
                self.assertIn(folder, result.stderr, args)
                self.assertFalse(os.path.exists(self.out), args)

    def test_pictures_this_tool_did_not_copy_are_never_touched(self):
        # <out> = build/shots, whose before folder holds the reference pictures.
        for side in ("before", "after"):
            with self.subTest(side=side):
                out = os.path.join(self.tmp.name, "shots-" + side)
                put(out, side, "a-light.png", b"reference")
                put(out, side, "only-light.png", b"reference")
                for index in (None, b"<html><title>some other page</title></html>"):
                    if index is not None:
                        with open(os.path.join(out, "index.html"), "wb") as f:
                            f.write(index)
                    result = self.run_script(self.before, self.after, out)
                    self.assertEqual(result.returncode, 2, result.stderr)
                    self.assertIn(out, result.stderr)
                    for name in ("a-light.png", "only-light.png"):
                        with open(os.path.join(out, side, name), "rb") as f:
                            self.assertEqual(f.read(), b"reference")

    def test_a_folder_holding_anything_is_not_written_into(self):
        # <out> = build/phone-shots, whose before folder holds only phone/.
        for side in ("before", "after"):
            with self.subTest(side=side):
                out = os.path.join(self.tmp.name, "phone-shots-" + side)
                put(os.path.join(out, side), "phone", "a-light.png", b"reference")
                result = self.run_script(self.before, self.after, out)
                self.assertEqual(result.returncode, 2, result.stderr)
                self.assertIn(out, result.stderr)
                self.assertFalse(os.path.exists(os.path.join(out, "index.html")))
                self.assertEqual(os.listdir(os.path.join(out, side)), ["phone"])

    def test_empty_side_folders_are_fine(self):
        for side in ("before", "after"):
            os.makedirs(os.path.join(self.out, side))
        result = self.run_script(self.before, self.after, self.out)
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_writing_over_its_own_page_is_allowed(self):
        for _ in range(2):
            result = self.run_script(self.before, self.after, self.out)
            self.assertEqual(result.returncode, 0, result.stderr)

    def test_letter_case_does_not_get_past_the_guard(self):
        upper = os.path.join(self.tmp.name, "BEFORE")
        if not os.path.isdir(upper):
            self.skipTest("this file system tells letter cases apart")
        # Even beside a page of its own, a source folder is not written into.
        self.html()
        shutil.copyfile(
            os.path.join(self.out, "index.html"), os.path.join(self.tmp.name, "index.html")
        )
        # An after folder of another name, so only the case can give it away.
        put(self.tmp.name, "newer", "a-light.png", b"new")
        newer = os.path.join(self.tmp.name, "newer")
        result = self.run_script(upper, newer, self.tmp.name)
        self.assertEqual(result.returncode, 2, result.stderr)
        with open(os.path.join(self.before, "b-light.png"), "rb") as f:
            self.assertEqual(f.read(), b"gone")

    def test_a_missing_or_shared_folder_is_a_usage_error(self):
        for args in (
            [self.before, self.after],
            [self.before, os.path.join(self.tmp.name, "none"), self.out],
            # Writing here would delete the reference pictures.
            [self.before, self.after, self.tmp.name],
        ):
            result = subprocess.run(
                [sys.executable, "-I", SCRIPT, *args], capture_output=True, text=True
            )
            self.assertEqual(result.returncode, 2, args)
        self.assertTrue(os.path.isfile(os.path.join(self.before, "a-light.png")))


class SignOffPageTests(unittest.TestCase):
    """The page as Rob reads it: both platforms, in four sections."""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        root = self.tmp.name
        self.dirs = [
            os.path.join(root, name) for name in ("before", "after", "ph-before", "ph-after")
        ]
        self.out = os.path.join(root, "out")
        for side, scale, width, height in (("", 2, 470, 760), ("ph-", 3, 393, 852)):
            size = (width * scale, height * scale)
            for state in ("connected-light", "connected-dark", "idle-light"):
                put(root, side + "before", state + ".png", png(*size, b"old"))
                put(root, side + "after", state + ".png", png(*size, b"new"))
            for state in (
                "switch-light", "switch-dark", "switch-contrast-light", "words-light", "odd-light",
            ):
                put(root, side + "after", f"gallery-{state}.png", png(*size))
        rows = (len(page.icon_table(page.ICONS)) + 1) // 2
        put(root, "after", "gallery-icons-light.png", png(940, (rows * 32 + 28) * 2))

    def html(self, phone=True):
        before, after, *phones = self.dirs
        with open(
            page.write(before, after, self.out, *(phones if phone else [])), encoding="utf-8"
        ) as f:
            return f.read()

    def test_each_platform_says_only_what_is_true_of_it(self):
        for folder in (self.dirs[1], self.dirs[3]):
            put(folder, "", "gallery-slider-light.png", png(940, 1520))
        html = self.html()
        for anchor, (_, on_mac, on_phone) in (
            ("controls", page.GALLERIES["slider"][:3]),
            ("screens", page.SCREENS["connected"]),
        ):
            mac, phone = section(html, anchor).split("<h3>On the iPhone</h3>")
            self.assertNotEqual(on_mac, on_phone)
            self.assertIn(on_mac, mac)
            self.assertNotIn(on_mac, phone)
            self.assertIn(on_phone, phone)
            self.assertNotIn(on_phone, mac)

    def test_a_missing_words_page_is_said_and_not_promised(self):
        def built():
            said = io.StringIO()
            with contextlib.redirect_stderr(said):
                return self.html(), said.getvalue()

        html, said = built()
        self.assertEqual(said, "")
        self.assertIn("There are four sections", html)
        os.remove(os.path.join(self.dirs[3], "gallery-words-light.png"))
        html, said = built()
        self.assertIn('id="colours"', html)
        self.assertIn(self.dirs[3], said)
        os.remove(os.path.join(self.dirs[1], "gallery-words-light.png"))
        html, said = built()
        self.assertNotIn('id="colours"', html)
        self.assertNotIn('href="#colours"', html)
        self.assertIn("no Readable colours section", said)
        self.assertIn("gallery-words", said)
        self.assertIn("There are three sections", html)

    def test_the_fold_counts_screens(self):
        # One screen, in light and in dark.
        for folder, data in ((self.dirs[0], b"old"), (self.dirs[1], b"new")):
            put(folder, "", "idle-dark.png", png(940, 1520, data))
        self.assertIn("<summary>1 other screen that changed</summary>", self.html(phone=False))
        for folder, data in ((self.dirs[0], b"old"), (self.dirs[1], b"new")):
            put(folder, "", "zebra-dark.png", png(940, 1520, data))
        self.assertIn("<summary>2 other screens that changed</summary>", self.html(phone=False))

    def test_the_sections_in_order(self):
        html = self.html()
        anchors = re.findall(r'<section id="([^"]+)">', html)
        self.assertEqual(anchors, ["controls", "screens", "colours", "icons", "not-tried"])
        for anchor in anchors[:4]:
            self.assertEqual(section(html, anchor).count("Approving this section means"), 1, anchor)
        self.assertNotIn("Approving", section(html, "not-tried"))
        for anchor in anchors:
            self.assertIn(f'href="#{anchor}"', html[: html.index("<section")])

    def test_mac_comes_before_iphone_and_only_it_has_the_grey_note(self):
        html = self.html()
        for anchor in ("controls", "screens"):
            part = section(html, anchor)
            phone = part.index("<h3>On the iPhone</h3>")
            self.assertLess(part.index("<h3>On the Mac</h3>"), phone)
            self.assertIn("stock controls look grey", part[:phone])
            self.assertNotIn("stock controls look grey", part[phone:])

    def test_the_iphone_is_optional(self):
        html = self.html(phone=False)
        self.assertNotIn("<h3>On the iPhone</h3>", html)
        self.assertIsNone(row_html(html, "connected", "phone"))
        self.assertIsNotNone(row_html(html, "connected"))

    def test_each_platform_has_its_own_pictures(self):
        html = self.html()
        self.assertIn('src="before/connected-light.png"', row_html(html, "connected"))
        phone = row_html(html, "connected", "phone")
        self.assertIn('src="phone-before/connected-light.png"', phone)
        self.assertIn('src="phone-after/connected-dark.png"', phone)
        for src in re.findall(r'(?:src|href)="([^"#:]*)"', html):
            self.assertTrue(os.path.isfile(os.path.join(self.out, src)), src)

    def test_pictures_are_shown_at_their_size_in_points(self):
        html = self.html()
        self.assertIn('width="470"', row_html(html, "idle"))
        self.assertIn('width="393"', row_html(html, "idle", "phone"))

    def test_a_trimmed_picture_links_to_the_whole_one(self):
        top, height = page.TRIMS["connected"]["mac"]
        row = row_html(self.html(), "connected")
        self.assertIn(f'<a class="trim" href="after/connected-light.png" style="height:{height}px', row)
        self.assertIn(f"margin-top:-{top}px", row)

    def test_a_trim_never_reaches_past_the_picture(self):
        for name in ("connected-light", "connected-dark"):
            put(self.tmp.name, "after", name + ".png", png(940, 200, b"new"))
        row = row_html(self.html(), "connected")
        self.assertIn('<a href="after/connected-light.png">', row)

    def test_a_named_screen_comes_before_the_rest(self):
        html = section(self.html(), "screens")
        self.assertLess(html.index('data-state="connected"'), html.index("<details"))
        self.assertGreater(html.index('data-state="idle"'), html.index("<details"))

    def test_galleries_are_controls_and_not_screens(self):
        html = self.html()
        controls = section(html, "controls")
        for name in ("switch", "switch-contrast", "odd"):
            self.assertIn(f"after/gallery-{name}-light.png", controls)
            self.assertIn(f"phone-after/gallery-{name}-light.png", controls)
        self.assertNotIn("gallery-words", controls)
        self.assertIn("after/gallery-words-light.png", section(html, "colours"))
        self.assertNotIn("gallery-", section(html, "screens"))

    def test_it_asks_for_nothing_from_elsewhere(self):
        html = self.html()
        self.assertNotRegex(html, r"https?://|<script|<form|<button|<input")

    def test_phone_folders_are_guarded_too(self):
        for name in ("phone-before", "phone-after"):
            out = os.path.join(self.tmp.name, "guard-" + name)
            put(os.path.join(out, name), "phone", "a-light.png", b"reference")
            result = subprocess.run(
                [sys.executable, "-I", SCRIPT, *self.dirs[:2], out, *self.dirs[2:]],
                capture_output=True, text=True,
            )
            self.assertEqual(result.returncode, 2, result.stderr)
            self.assertFalse(os.path.exists(os.path.join(out, "index.html")))

    def test_the_command_takes_both_platforms_or_one(self):
        before, after, *phones = self.dirs
        for args, code in (
            ([before, after, self.out, *phones], 0),
            ([before, after, self.out], 0),
            ([before, after, self.out, phones[0]], 2),
            ([before, after, self.out, phones[0], self.out + "-none"], 2),
        ):
            result = subprocess.run(
                [sys.executable, "-I", SCRIPT, *args], capture_output=True, text=True
            )
            self.assertEqual(result.returncode, code, result.stderr)

    def test_going_back_to_one_platform_drops_the_iphones_pictures(self):
        self.html()
        self.html(phone=False)
        self.assertEqual(os.listdir(os.path.join(self.out, "phone-after")), [])


class IconSectionTests(unittest.TestCase):
    """The Android icons beside the Apple ones, cut from the icon gallery."""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        root = self.tmp.name
        self.before = os.path.join(root, "before")
        self.after = os.path.join(root, "after")
        self.icons = os.path.join(root, "icons")
        put(root, "before", "a-light.png", b"old")
        # Three icons, so two rows: (2 * 32 + 28) points, at two pixels each.
        put(root, "after", "gallery-icons-light.png", png(940, 184))
        rows = "".join(
            f"| `{n}` | `{n}.sf` | `ms_{n}.svg` |\n" for n in ("one", "two", "three")
        )
        put(root, "icons", "SOURCE.md", ("| Icon | SF Symbol | File |\n" + rows).encode())
        for n in ("one", "two", "three"):
            put(root, "icons", f"ms_{n}.svg", f"<svg>{n}</svg>".encode())

    def tearDown(self):
        self.tmp.cleanup()

    def build(self):
        said = io.StringIO()
        with contextlib.redirect_stderr(said):
            html = page.build(self.before, self.after, icons_dir=self.icons)
        self.said = said.getvalue()
        return html

    def icon_row(self, html, name):
        match = re.search(r'<tr class="icon" data-icon="%s">(.*?)</tr>' % name, html, re.S)
        self.assertIsNotNone(match, name)
        return match.group(1)

    def test_each_icon_has_its_apple_cut_and_its_own_material_file(self):
        html = self.build()
        for name in ("one", "two", "three"):
            row = self.icon_row(html, name)
            self.assertIn('src="after/gallery-icons-light.png"', row)
            data = base64.b64encode(f"<svg>{name}</svg>".encode()).decode()
            self.assertIn(f"data:image/svg+xml;base64,{data}", row)
            self.assertIn(f"{name}.sf", row)
        # The third is under the first, the second beside it.
        self.assertIn("left:-28px;top:-28px", self.icon_row(html, "one"))
        self.assertIn("left:-470px;top:-28px", self.icon_row(html, "two"))
        self.assertIn("left:-28px;top:-92px", self.icon_row(html, "three"))

    def test_no_section_without_the_gallery_picture(self):
        os.remove(os.path.join(self.after, "gallery-icons-light.png"))
        put(self.tmp.name, "after", "a-light.png", b"new")
        self.assertNotIn('class="icon"', self.build())
        self.assertIn("gallery-icons-light.png", self.said)

    def test_no_section_when_the_picture_is_of_another_table(self):
        # One row of icons fewer, and one more.
        for height in (120, 248):
            put(self.tmp.name, "after", "gallery-icons-light.png", png(940, height))
            html = self.build()
            self.assertNotIn('class="icon"', html)
            self.assertNotIn('id="icons"', html)
            self.assertIn("184", self.said)
        put(self.tmp.name, "after", "gallery-icons-light.png", png(940, 184))
        self.assertIn('class="icon"', self.build())
        self.assertNotIn("Icons", self.said)

    def test_a_doubtful_match_comes_first_with_its_reason(self):
        self.addCleanup(setattr, page, "DOUBTS", page.DOUBTS)
        page.DOUBTS = {"three": "Looks like a four."}
        html = self.build()
        self.assertEqual(re.findall(r'data-icon="(\w+)"', html), ["three", "one", "two"])
        self.assertIn("Looks like a four.", self.icon_row(html, "three"))
        # Still cut from its own place in the picture.
        self.assertIn("left:-28px;top:-92px", self.icon_row(html, "three"))

    def test_every_doubt_is_about_an_icon_in_the_table(self):
        names = {icon for icon, _, _ in page.icon_table(page.ICONS)}
        self.assertEqual(set(page.DOUBTS) - names, set())

    def test_the_numbers_are_the_gallerys(self):
        swift = os.path.join(
            HERE, "..", "Packages", "AstarUI", "Sources", "AstarUI", "Shots",
            "ControlGallery.swift",
        )
        with open(swift, encoding="utf-8") as f:
            found = dict(re.findall(r"static let (\w+)(?:: CGFloat)? = (\d+)", f.read()))
        for name, value in page.SHEET.items():
            self.assertEqual(found.get(name), str(value), name)

    def test_the_repository_folder_is_read(self):
        rows = page.icon_table(page.ICONS)
        self.assertGreater(len(rows), 50)
        for _, _, name in rows:
            self.assertTrue(os.path.isfile(os.path.join(page.ICONS, name)), name)


if __name__ == "__main__":
    unittest.main()
