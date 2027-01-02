#!/usr/bin/env python3
# astar — Copyright (c) 2026 Rob Ludwick.
# SPDX-License-Identifier: AGPL-3.0-only
# Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.
#
# check-layout.py — open a built disk image and check its window is laid out:
# large icons, astar on the left, an Applications link that works on the right,
# and the background picture in place at both normal and Retina sizes.
#
#   check-layout.py <image.dmg>          # exit 1 and say what is wrong
#   check-layout.py --json <image.dmg>   # also print what was read
#
# It mounts the image read-only in a temporary folder, out of Finder's sight,
# and always unmounts it. Reading the layout needs the packages pinned in
# requirements.txt, so run it through package.sh, or as package.sh does. The
# rules themselves (problems()) need only Python: test_check_layout.py.

import argparse
import contextlib
import json
import os
import re
import subprocess
import sys
import tempfile
import time

APP = "astar.app"
LINK = "Applications"
SMALLEST_ICON = 128


def problems(layout):
    """Every way `layout` (see read_layout) falls short, as plain sentences."""
    found = []
    entries = layout["entries"]
    if entries.get(APP) != "folder":
        found.append(f"{APP} is not in the image")
    if entries.get(LINK) != "link to /Applications":
        found.append(f"{LINK} is not a link to /Applications ({entries.get(LINK)})")

    if not layout["has_layout"]:
        found.append("the image has no window layout (no .DS_Store)")
        return found

    if layout["view"] != "icnv":
        found.append(f"the window does not open as icons (view {layout['view']})")
    if layout["arrange_by"] != "none":
        found.append(f"Finder would move the icons (arranged by {layout['arrange_by']})")
    size = layout["icon_size"] or 0
    if size < SMALLEST_ICON:
        found.append(f"the icons are {size:g} points, under {SMALLEST_ICON}")

    window = layout["window"]
    if not window:
        found.append("the window has no size")
    places = layout["icons"]
    for name in (APP, LINK):
        if name not in places:
            found.append(f"{name} has no position")
        elif window:
            x, y = places[name]
            half = size / 2
            if not (half <= x <= window[0] - half and half <= y <= window[1] - half):
                found.append(f"{name} is partly outside the window")
    if APP in places and LINK in places:
        app, link = places[APP], places[LINK]
        if app[0] >= link[0]:
            found.append(f"{APP} is not on the left of {LINK}")
        elif link[0] - app[0] < size:
            found.append(f"{APP} and {LINK} overlap")
        if app[1] != link[1]:
            found.append(f"{APP} and {LINK} are not level")

    background = layout["background"]
    if not background:
        found.append("the background picture is missing")
    elif window:
        width, height = window
        for scale, kind in ((1, "normal"), (2, "Retina")):
            if [width * scale, height * scale] not in background:
                found.append(
                    f"the background has no {kind} picture of"
                    f" {width * scale}x{height * scale} pixels (it has {background})"
                )
    return found


def read_layout(root):
    """What the mounted image at `root` holds, as plain values."""
    entries = {}
    for name in os.listdir(root):
        path = os.path.join(root, name)
        if os.path.islink(path):
            entries[name] = f"link to {os.readlink(path)}"
        else:
            entries[name] = "folder" if os.path.isdir(path) else "file"
    layout = {"entries": entries, "has_layout": ".DS_Store" in entries}
    if not layout["has_layout"]:
        return layout

    from ds_store import DSStore

    stored = {}
    with DSStore.open(os.path.join(root, ".DS_Store"), "r") as store:
        for entry in store:
            stored[entry.filename, entry.code] = entry.value
    window = stored.get((".", b"bwsp"), {})
    icons = stored.get((".", b"icvp"), {})
    bounds = re.findall(r"-?\d+", window.get("WindowBounds", ""))
    view = stored.get((".", b"icvl"), b"")
    layout.update(
        view=view.decode() if isinstance(view, bytes) else str(view),
        window=[int(n) for n in bounds[2:]] if len(bounds) == 4 else None,
        icon_size=icons.get("iconSize"),
        text_size=icons.get("textSize"),
        arrange_by=icons.get("arrangeBy"),
        icons={name: list(at) for (name, code), at in stored.items() if code == b"Iloc"},
        background=background_sizes(root, icons),
    )
    return layout


def background_sizes(root, icons):
    """The [width, height] in pixels of each picture in the background file, or
    None unless the window uses a picture and points at a file in the image."""
    if icons.get("backgroundType") != 2 or "backgroundImageAlias" not in icons:
        return None
    from mac_alias import Alias

    target = Alias.from_bytes(icons["backgroundImageAlias"]).target
    name = target.filename
    name = name.decode() if isinstance(name, bytes) else name
    # Finder finds the file by its number, so the name alone proves little.
    path = os.path.join(root, name)
    if not os.path.isfile(path) or os.stat(path).st_ino != target.cnid:
        return None
    info = run("/usr/bin/tiffutil", "-info", path).stdout.decode(errors="replace")
    sizes = re.findall(r"Image Width: (\d+) Image Length: (\d+)", info)
    return [[int(w), int(h)] for w, h in sizes]


def run(*command):
    return subprocess.run(command, check=True, capture_output=True)


@contextlib.contextmanager
def mounted(image):
    with tempfile.TemporaryDirectory(prefix="astar-dmg-check.") as folder:
        root = os.path.join(folder, "image")
        os.mkdir(root)
        run("/usr/bin/hdiutil", "attach", "-readonly", "-nobrowse", "-noautoopen",
            "-mountpoint", root, image)  # fmt: skip
        try:
            yield root
        finally:
            # Spotlight can hold a new volume for a moment.
            for attempt in range(5):
                force = ["-force"] if attempt == 4 else []
                done = subprocess.run(
                    ["/usr/bin/hdiutil", "detach", root, *force], capture_output=True
                )
                if done.returncode == 0:
                    break
                time.sleep(1)


def main():
    parser = argparse.ArgumentParser(description="Check a disk image's window layout.")
    parser.add_argument("image")
    parser.add_argument("--json", action="store_true", help="print what was read")
    args = parser.parse_args()
    try:
        with mounted(args.image) as root:
            layout = read_layout(root)
    except subprocess.CalledProcessError as error:
        sys.exit(f"!! could not open {args.image}: {error.stderr.decode().strip()}")
    if args.json:
        print(json.dumps(layout, indent=2))
    found = problems(layout)
    if found:
        print(f"!! the installer window in {args.image} is wrong:", file=sys.stderr)
        for problem in found:
            print(f"   - {problem}", file=sys.stderr)
        sys.exit(1)
    if not args.json:
        print(f">> installer window ok: {layout['icon_size']:g}-point icons, astar on the left")


if __name__ == "__main__":
    main()
