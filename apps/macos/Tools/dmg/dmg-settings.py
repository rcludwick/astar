# astar — Copyright (c) 2026 Rob Ludwick.
# SPDX-License-Identifier: AGPL-3.0-only
# Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.
# dmgbuild settings for the installer window: what people see when they open
# astar.dmg. dmgbuild writes the window's .DS_Store itself, so no Finder window
# ever opens. package.sh runs it with the pinned version:
#
#   Tools/dmg/package.sh <path/to/astar.app> build/astar.dmg
#
# Layout: astar on the left, the Applications folder on the right, and a soft
# arrow between them. All sizes are in points, and positions are the centre of
# each icon, measured from the top left.
#
# The icons are 160 points because astar's artwork fills about 80% of its
# square, as Apple's template has it: at 160 the part you see is about 128
# points wide.
#
# The window's size and the icon centres are repeated in make-background.swift;
# change them together. check-layout.py checks the built image.
import os

app = defines["app"]
appname = os.path.basename(app)

# What is in the image.
format = "UDZO"
files = [app]
symlinks = {"Applications": "/Applications"}

# The window. dmgbuild finds background@2x.png beside background.png by itself
# and joins the two into one picture that is sharp on Retina screens.
background = defines["background"]
window_rect = ((200, 200), (660, 400))  # (x, y), (width, height)
default_view = "icon-view"
icon_size = 160
text_size = 16
icon_locations = {
    appname: (180, 170),
    "Applications": (480, 170),
}
