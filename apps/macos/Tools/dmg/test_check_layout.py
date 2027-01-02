#!/usr/bin/env python3
# astar — Copyright (c) 2026 Rob Ludwick.
# SPDX-License-Identifier: AGPL-3.0-only
# Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.
#
# Tests the installer window's checks: check-layout.py's rules, against layouts
# written out by hand, and make-dmg.sh's pre-flight, with stand-ins for uvx and
# the keychain. Builds, mounts, fetches and signs nothing, so it is quick and
# part of `just ci`. `just dmg-layout-test` does the same with real images.
#
# Run:  /usr/bin/python3 -I apps/macos/Tools/dmg/test_check_layout.py

import copy
import importlib.util
import os
import subprocess
import sys
import tempfile
import unittest

sys.dont_write_bytecode = True
HERE = os.path.dirname(os.path.abspath(__file__))
MAKE_DMG = os.path.join(HERE, "..", "make-dmg.sh")

spec = importlib.util.spec_from_file_location(
    "check_layout", os.path.join(HERE, "check-layout.py")
)
check_layout = importlib.util.module_from_spec(spec)
spec.loader.exec_module(check_layout)

GOOD = {
    "entries": {
        ".DS_Store": "file",
        ".background.tiff": "file",
        "Applications": "link to /Applications",
        "astar.app": "folder",
    },
    "has_layout": True,
    "view": "icnv",
    "window": [660, 400],
    "icon_size": 160.0,
    "text_size": 16.0,
    "arrange_by": "none",
    "icons": {"astar.app": [180, 170], "Applications": [480, 170]},
    "background": [[660, 400], [1320, 800]],
}


class Rules(unittest.TestCase):
    def expect(self, words, **changes):
        layout = copy.deepcopy(GOOD)
        layout.update(changes)
        found = check_layout.problems(layout)
        self.assertEqual(len(found), 1, found)
        self.assertIn(words, found[0])

    def test_good_layout_passes(self):
        self.assertEqual(check_layout.problems(GOOD), [])

    def test_plain_image_fails(self):
        entries = {"astar.app": "folder", "Applications": "link to /Applications"}
        found = check_layout.problems({"entries": entries, "has_layout": False})
        self.assertEqual(found, ["the image has no window layout (no .DS_Store)"])

    def test_small_icons(self):
        self.expect("under 128", icon_size=64.0)

    def test_astar_on_the_right(self):
        icons = {"astar.app": [480, 170], "Applications": [180, 170]}
        self.expect("not on the left", icons=icons)

    def test_overlapping_icons(self):
        icons = {"astar.app": [180, 170], "Applications": [300, 170]}
        self.expect("overlap", icons=icons)

    def test_icons_not_level(self):
        icons = {"astar.app": [180, 170], "Applications": [480, 200]}
        self.expect("not level", icons=icons)

    def test_icon_without_a_position(self):
        self.expect("astar.app has no position", icons={"Applications": [480, 170]})

    def test_icon_outside_the_window(self):
        icons = {"astar.app": [180, 170], "Applications": [640, 170]}
        self.expect("outside the window", icons=icons)

    def test_missing_background(self):
        self.expect("background picture is missing", background=None)

    def test_background_without_retina(self):
        self.expect("no Retina picture", background=[[660, 400]])

    def test_sorted_icons(self):
        self.expect("arranged by name", arrange_by="name")

    def test_list_view(self):
        self.expect("does not open as icons", view="Nlsv")

    def test_applications_link(self):
        for wrong in ("folder", "link to /Volumes/astar/Applications"):
            entries = dict(GOOD["entries"], Applications=wrong)
            self.expect("not a link to /Applications", entries=entries)

    def test_missing_app(self):
        entries = dict(GOOD["entries"])
        del entries["astar.app"]
        self.expect("astar.app is not in the image", entries=entries)


@unittest.skipUnless(sys.platform == "darwin", "make-dmg.sh runs on a Mac")
class PreFlight(unittest.TestCase):
    """make-dmg.sh --check-only with and without the layout tools."""

    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.tmp = folder.name
        os.makedirs(os.path.join(self.tmp, "station", "astar.xcframework"))
        os.makedirs(os.path.join(self.tmp, "serial", "astarserial.xcframework"))
        os.mkdir(os.path.join(self.tmp, "bin"))
        self.stand_in("security", "exit 0")  # a keychain with no identities

    def stand_in(self, name, body):
        path = os.path.join(self.tmp, "bin", name)
        with open(path, "w") as file:
            file.write(f"#!/bin/sh\n{body}\n")
        os.chmod(path, 0o755)

    def check(self, identity=None):
        env = {
            "HOME": self.tmp,
            "PATH": os.path.join(self.tmp, "bin") + ":/usr/bin:/bin:/usr/sbin:/sbin",
            "ASTAR_SWIFT_DIR": os.path.join(self.tmp, "station"),
            "ASTAR_SWIFT_SERIAL_DIR": os.path.join(self.tmp, "serial"),
        }
        if identity:
            env["ASTAR_SIGN_IDENTITY"] = identity
        done = subprocess.run(
            ["/bin/bash", MAKE_DMG, "--check-only"],
            env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
        )  # fmt: skip
        return done.returncode, done.stdout.decode()

    def test_signed_build_stops_without_uvx(self):
        status, said = self.check(identity="Example Identity")
        self.assertNotEqual(status, 0, said)
        self.assertIn("brew install uv", said)
        self.assertNotIn("pre-flight ok", said)

    def test_signed_build_stops_when_the_tool_cannot_be_fetched(self):
        self.stand_in("uvx", "exit 1")
        status, said = self.check(identity="Example Identity")
        self.assertNotEqual(status, 0, said)
        self.assertIn("connect to the network", said)

    def test_unsigned_build_warns_and_goes_on(self):
        status, said = self.check()
        self.assertEqual(status, 0, said)
        self.assertIn("WARNING: going on with a PLAIN image", said)

    def test_tools_present(self):
        self.stand_in("uvx", "exit 0")
        status, said = self.check(identity="Example Identity")
        self.assertEqual(status, 0, said)
        self.assertIn(">> pre-flight ok", said)
        self.assertNotIn("WARNING", said)


@unittest.skipUnless(sys.platform == "darwin", "package.sh runs on a Mac")
class CacheOrNetwork(unittest.TestCase):
    """How package.sh calls uvx, seen through a stand-in that logs each call."""

    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.tmp = folder.name
        self.log = os.path.join(self.tmp, "calls")
        self.app = os.path.join(self.tmp, "astar.app")
        os.mkdir(self.app)

    def package(self, uvx, *args):
        """Run package.sh with `uvx` as the stand-in's body; return its status,
        its output and one line per call: cache or network, and the command."""
        path = os.path.join(self.tmp, "uvx")
        with open(path, "w") as file:
            file.write(
                "#!/bin/sh\n"
                'case " $* " in *" --offline "*) mode=cache ;; *) mode=network ;; esac\n'
                'case "$*" in *--version) what=probe ;; *" -s "*) what=build ;;'
                " *) what=check ;; esac\n"
                f'echo "$mode $what" >>"{self.log}"\n{uvx}\n'
            )
        os.chmod(path, 0o755)
        done = subprocess.run(
            ["/bin/bash", os.path.join(HERE, "package.sh"), *args],
            env={"HOME": self.tmp, "PATH": self.tmp + ":/usr/bin:/bin"},
            stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
        )  # fmt: skip
        with open(self.log) as file:
            return done.returncode, done.stdout.decode(), file.read().splitlines()

    def test_cached_tools_never_touch_the_network(self):
        status, said, calls = self.package("exit 0", self.app, "out.dmg")
        self.assertEqual(status, 0, said)
        self.assertEqual(calls, ["cache probe", "cache build", "cache check"])

    def test_missing_tools_are_fetched(self):
        status, said, calls = self.package(
            "[ $mode = network ]", self.app, "out.dmg"
        )
        self.assertEqual(status, 0, said)
        self.assertEqual(
            calls, ["cache probe", "network probe", "network build", "network check"]
        )

    def test_a_dmgbuild_error_is_not_retried(self):
        status, said, calls = self.package(
            "[ $what != build ]", self.app, "out.dmg"
        )
        self.assertNotEqual(status, 0, said)
        self.assertEqual(calls, ["cache probe", "cache build"])

    def test_neither_cached_nor_reachable(self):
        status, said, calls = self.package("exit 1", "--check-tools")
        self.assertNotEqual(status, 0, said)
        self.assertIn("connect to the network", said)
        self.assertEqual(calls, ["cache probe", "network probe"])


if __name__ == "__main__":
    unittest.main()
