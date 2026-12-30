#!/usr/bin/env python3
# astar — Copyright (c) 2026 Rob Ludwick.
# SPDX-License-Identifier: AGPL-3.0-only
# Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.
#
# look-page.py — write <out>/index.html, the page astar's own look is approved
# from: the pictures from before a change beside the ones from after it.
#
# <before> and <after> are folders of <state>-light.png and <state>-dark.png
# drawn for the Mac, such as build/shots/before and build/shots/current.
# <phone before> and <phone after> are the same for the iPhone, and may be
# left out. The page has four sections to approve:
#
#   Controls          the control gallery (gallery-*), stock beside astar's
#   Screens           every other state whose pictures' bytes differ; the ones
#                     SCREENS names come first, trimmed to what matters
#   Readable colours  gallery-words and one screen with both kinds of words
#   Icons             the Apple symbols cut out of gallery-icons-light.png,
#                     beside the Android files from apps/android/icons
#
# A section or picture whose files are missing is left out, and the page does
# not promise it. For the last two sections stderr says why. The Icons section
# is also left out when the gallery picture was not drawn from the table the
# names come from.
#
# The words below are about this one change, astar's first controls of its own.
# For another change the tool can stay, but its words need writing again.
#
# The pictures are copied into <out>, so the folder can be opened from the
# disk, moved or served as it is. Needs only the standard library.
#
# Exit status 2, with nothing written, when a folder has no such pictures, or
# when <out> has a folder of pictures with anything in it and no page of this
# tool's beside it.
#
# Usage: look-page.py <before> <after> <out> [<phone before> <phone after>]

import base64
import filecmp
import html
import os
import re
import shutil
import struct
import sys
from collections import namedtuple

SCHEMES = ("light", "dark")
# How a page this tool wrote is told from any other index.html.
TITLE = "<title>astar pictures: before and after</title>"

# One platform's pictures. `sides` are the folders in <out> they are copied
# to, and `scale` is how many pixels they have to a point.
Platform = namedtuple("Platform", "key name scale sides before after")
SIDES = ("before", "after", "phone-before", "phone-after")

# Whether the Mac's pictures draw stock controls as they look in the window
# being used. They do not: AppKit draws them grey in the renderer's window,
# which is never shown, even when the window's isKeyWindow and isMainWindow
# are overridden to say true (tried on macOS 27: not one pixel changed). So
# the page says why they are grey.
ACTIVE_LOOK = False

GREY_NOTE = (
    "In these Mac pictures, stock controls look grey because they are drawn in a window that is "
    "never in front. In the app they have their colour while its window is in front, and go grey "
    "like this when it is behind another. astar's own keep their colour in both."
)

# MARK: What the page says

INTRO = (
    "<p>astar is getting its own switches, buttons, sliders, menus and icons, so that it can look "
    "the same on the Mac, the iPhone and, later, Android. Every screen here is drawn by the app "
    "itself: Before is astar as it is now, and After is astar with this change merged.</p>"
    "<p><strong>What you would notice on the Mac</strong></p><ul>"
    "<li>Checkboxes become switches.</li>"
    "<li>Every switch that is on is green. Today only “TX enabled” is. The others take the "
    "Mac's accent colour, which is normally blue.</li>"
    "<li>Pop-up menus open as a list inside the page, not as a menu floating over it.</li>"
    "<li>Controls keep their colour when the window is behind another.</li>"
    "<li>The mic analyzer's slider no longer has a row of dots under it.</li>"
    "<li>Green, orange and red words are darker in light mode, so they are easier to read.</li>"
    "</ul>"
    "<p>{count} "
    "Click a picture to see all of it at full size.</p>"
)

# For each section: its heading, what to look for, what approving it means.
CONTROLS = (
    "Controls",
    "Look for astar's controls sitting as well on the page as the stock ones beside them. "
    "Each picture has the stock control on the left and astar's on the right. In the iPhone's "
    "large-text pictures stock is above and astar's below.",
    "every screen will use these controls, at these sizes and in these shapes.",
)
SCREENS_SECTION = (
    "Screens",
    "Look for rows that line up, even gaps and nothing cut off. The first few screens show "
    "the change best. The rest are folded away under them. A green “new” marks a screen that "
    "had no picture before, not a new screen in the app.",
    "the app will look like the After pictures.",
)
COLOURS = (
    "Readable colours",
    "Look for small green, orange and red words you can read at a glance in light mode. "
    "Dots, meters and filled buttons keep today's brighter colours. "
    "In dark mode only the red words change: they are a little lighter.",
    "words like “TX enabled”, warnings and errors take the New colours everywhere.",
)
ICONS_SECTION = (
    "Icons",
    "Look for pairs that say the same thing. Apple's icon is on the left and the one Android "
    "would use is on the right. Both are drawn at twice their size. Apple's look rough here "
    "because of how these pictures are made; in the app they are sharp.",
    "the Android app will use these icons. Apple's do not change.",
)

# The gallery's pages in the order they are shown: heading, what to say on the
# Mac and on the iPhone, and how many points of each one's picture have
# something in them.
GALLERIES = {
    "switch": (
        "Switches",
        "One switch does the job of today's switches and checkboxes. Switches that are on are "
        "green. Today only “TX enabled” is green, and the others take the Mac's accent colour, "
        "normally blue. <strong>This is yours to choose.</strong> Green matches the iPhone, "
        "where switches are green already. When any control cannot be used, its words now fade "
        "with it.",
        "A little smaller than the stock switch, but a finger has the same 44 points to hit. "
        "The words fade here too when a control cannot be used.",
        (455, 780),
    ),
    "buttons": (
        "Buttons",
        "“Prominent” is the main button on a screen, and is blue. “Destructive” is for what "
        "cannot be undone, such as deleting, and has red words. “Quiet” is a small action "
        "beside something else, with grey words and no face.",
        "Buttons are rounded rectangles where the stock ones have round ends, and a little "
        "bigger. "
        "Plain buttons have black or grey words where the stock ones are blue. An icon button "
        "takes the 44 points a finger needs, so by itself its icon sits a little to the right of "
        "the column's edge, as in the row “Icon, small”. The changed screens below pull it "
        "back to the edge.",
        (1265, 2030),
    ),
    "disclosure": (
        "Headers that fold",
        "The same as today, except that the arrow is a little darker in light mode and a little "
        "dimmer in dark mode.",
        "The arrow comes first, as on the Mac. The stock header is blue with its arrow at the "
        "far end.",
        (300, 480),
    ),
    "slider": (
        "Sliders",
        "There is one size of slider now. In Quick settings and the mic analyzer it is exactly "
        "today's. On the audio config card it is about 2 points bigger. The transmit time-out "
        "and the spectrum Decay sliders change shape: today's knob is a tall, thin one. "
        "Dots show only when there are 30 stops or fewer, so Hang Timeout keeps its dots, and "
        "Decay and the mic analyzer lose theirs.",
        "The slider keeps the Mac's look, dots included. The stock iPhone slider beside it has a "
        "wider knob, a thinner track and no dots. If you would rather have that one on the "
        "iPhone, say so.",
        (715, 1230),
    ),
    "stepper": (
        "Steppers",
        "A title and two buttons that move a number by one. Each button goes pale when it can go "
        "no further.",
        "A rounded rectangle where the stock one has round ends, and a little narrower.",
        (455, 850),
    ),
    "field": (
        "Text fields",
        "The prompt in an empty field (“Callsign”) looks nearly as dark as typed words, and "
        "typed words look a little bold. That is almost certainly down to how these pictures are "
        "drawn, but it still needs one look on a real screen.",
        "Every field has a border you can see. “Secure” looks empty in both columns only because "
        "iOS leaves passwords out of pictures of the screen. In the app both show dots.",
        (465, 720),
    ),
    "picker": (
        "Pop-up menus",
        "The list opens in the page, under the menu, and pushes what follows it down. A long "
        "name wraps where the stock one is cut short. If the saved choice is no longer in the "
        "list, the menu says “Choose…” where the stock one is blank. An audio device astar "
        "cannot tell from another keeps its orange name and red ring, as in “Two devices with "
        "one name”.</p>"
        "<p><strong>The Space bar.</strong> During a call Space stays push-to-talk. The one "
        "exception is while a choice in an open list has the keyboard's focus: then Space picks "
        "that choice. It has one side effect. If VOX (transmitting by voice) is what is "
        "transmitting at that moment, the first Space picks the choice and the next one stops "
        "the transmission. A text field you are typing in already behaves that way.",
        "The list opens in the page here too. The menu is a grey rounded rectangle where the "
        "stock one is only blue words. It also says “Choose…” for a saved choice that has gone.",
        (1225, 2030),
    ),
    "segmented": (
        "Side-by-side choices",
        "When the choices do not fit on one row they go on two or more. Stock cuts them off. "
        "The columns here are half as wide as a real screen, so they fold sooner.",
        "Choices fold onto more rows here as well. “Fit, Fill, Stretch” and “Nine short ones” "
        "fit on one row in stock, and take two and three rows in astar's. These columns are half "
        "as wide as a real screen. The row is a rounded rectangle where the stock one has round "
        "ends. In light mode the chosen one is grey where stock's is white.",
        (755, 1460),
    ),
}

# The screens shown first: heading, what to say on the Mac and on the iPhone.
SCREENS = {
    "connected": (
        "On a call",
        "The switch, “TX enabled” and the green badge change.",
        "The fold-away headers change too, and the 42 ms delay now has room to show.",
    ),
    "transmitting": (
        "Transmitting",
        "The red ON AIR button and the meters stay as they are.",
        "The red ON AIR button and the meters stay as they are here too.",
    ),
    "quick-settings-open": (
        "Quick settings",
        "The rows stay where they are. The sliders, switches and menus take astar's look.",
        "Mic Profile no longer wraps into the row below it. The dots under Hang Timeout are close "
        "together: there are 29 of them on a short slider.",
    ),
    "config-card-open": (
        "An audio config",
        "VOX was a checkbox. The menus are a little larger than today, and all start at the same "
        "edge.",
        "The switches no longer touch, so the card is taller.",
    ),
    "settings-favorites": (
        "Favorites",
        "The stepper moves next to “2 min limit”, from the far end of the row. The talk-timer "
        "menu (“Default”) is a little larger. The Add button is pale because nothing has been "
        "typed yet.",
        "The stepper no longer covers the switch.",
    ),
    "settings-transmit": (
        "Transmit time-out",
        "The knob changes shape.",
        "The slider gains a dot for each minute.",
    ),
}

# What to say of the other screens that changed, on the Mac and on the iPhone.
OTHERS = {
    "mac": "The other screens hold the same parts as these. In some the change "
    "is too small to see.",
    "phone": "The other screens hold the same parts as these. In some the "
    "change is too small to see.",
}

# The part of a tall picture that matters, in points: from where, how much.
TRIMS = {
    "connected": {"mac": (0, 390), "phone": (50, 470)},
    "transmitting": {"mac": (0, 390), "phone": (50, 470)},
    "quick-settings-open": {"mac": (0, 1240), "phone": (50, 1600)},
    "config-card-open": {"mac": (0, 540), "phone": (50, 800)},
    "settings-favorites": {"mac": (595, 260), "phone": (830, 385)},
    "settings-transmit": {"mac": (145, 135), "phone": (255, 185)},
    "forced-stop": {"mac": (60, 260), "phone": (125, 270)},
    "gallery-words": {"mac": (0, 230), "phone": (65, 310)},
}
TRIMS.update(
    ("gallery-" + name, {"mac": (0, mac), "phone": (60, phone - 60)})
    for name, (_, _, _, (mac, phone)) in GALLERIES.items()
)

# What to call the icons whose own names are not words.
NAMES = {
    "nxdn": "NXDN",
    "ysf": "System Fusion",
    "dstar": "D-Star",
    "p25": "P25",
    "nxdnSettings": "NXDN settings",
    "dmrSettings": "DMR settings",
    "echoLink": "EchoLink",
    "idCard": "ID card",
    "cpu": "CPU",
}

# Android icons that may say the wrong thing, the most misleading first.
DOUBTS = {
    "bluetoothButton": "A Bluetooth push-to-talk button became a tapping finger. It may read as "
    "“tap here to talk”.",
    "bluetoothButtonFill": "The same finger, filled.",
    "nxdn": "Became Android's sign for troubleshooting.",
    "ysf": "Became plain bars, like a level meter, and lost its plus.",
    "circleDashed": "A dashed circle became a plain one, like a choice not taken.",
    "callEnded": "“Call ended” has the same picture as the hang-up button.",
    "record": "Record looks like a choice already taken.",
    "dstar": "Became a rhythm sign.",
    "p25": "Became an earthquake trace.",
    "nxdnSettings": "A number in a square became Android's PIN code sign.",
    "echoLink": "Two people talking became one.",
    "inTesting": "A test tube became a flask.",
    "dragHandle": "Three lines became two.",
}
ICONS_NOTE = (
    "<p>Three Android pictures each stand for two icons: both microphones, both hang-up icons, "
    "and the plain and dashed circles. Nothing here has been tried on Android. There is no "
    "Android app yet.</p>"
)

NOT_TRIED = (
    "<p>The pictures are drawn without a window on the screen, so some things can only be "
    "checked by a person at a real one. Do it while not on a call.</p><ul>"
    "<li>Tab moving a visible focus ring from control to control.</li>"
    "<li>Space, Return, the arrow keys and Tab on the choices in an open list.</li>"
    "<li>Holding Space down while the focus moves onto a choice.</li>"
    "<li>Dragging a slider on a real Mac, cancelling a drag, and a slider that is turned off "
    "in the middle of one.</li>"
    "<li>Clicking the space around a field's words while already typing in it.</li>"
    "<li>VoiceOver.</li>"
    "<li>The system settings Increase Contrast and Reduce Motion.</li>"
    "<li>The colour of the prompt in an empty text field.</li>"
    "<li>A real iPhone, including filling in a saved password.</li></ul>"
)

ICONS = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "android", "icons")
ICON_SHEET = "gallery-icons-light.png"
# Where the gallery draws each icon, in the Mac picture's points. These are
# ControlGallery.IconSheet's numbers, and a test holds them to it.
SHEET = {"width": 470, "inset": 14, "columns": 2, "rowHeight": 32, "smallSlot": 28, "largeSlot": 42}
# How much larger than the app the page shows the icons.
ZOOM = 2
# The Material sizes that draw about as large as the gallery's two symbols.
MATERIAL_SIZES = (16, 20)

STYLE = (
    ":root{color-scheme:light}"
    "body{font:15px/1.5 -apple-system,system-ui,sans-serif;margin:0 auto;padding:24px;"
    "max-width:1960px;color:#1d1d1f;background:#fff}"
    "p,li{max-width:75ch}h1{line-height:1.2}"
    "h2{margin:0;font-size:26px}h3{margin:32px 0 8px;font-size:20px}h4{margin:0;font-size:16px}"
    "nav{position:sticky;top:0;z-index:1;background:#fff;padding:10px 0;border-bottom:1px solid #ccc}"
    "nav a{margin-right:20px}"
    "section{margin-top:56px;padding-top:20px;border-top:3px solid #1d1d1f;scroll-margin-top:40px}"
    ".approve{padding:8px 12px;background:#eef4ff;border-left:4px solid #0a66d8}"
    ".note{padding:8px 12px;background:#f3f3f5;border-left:4px solid #8a8a8f}"
    "article{margin:0 0 36px}article p{margin:4px 0 10px}"
    ".pictures,.pair{display:flex;flex-wrap:wrap;align-items:flex-start;gap:12px}"
    ".pictures{gap:20px 36px}"
    "figure{margin:0}figcaption{font-size:13px;color:#555}"
    "figure a{display:block;overflow:hidden;border:1px solid #bbb}"
    "figure img{display:block}"
    ".badge{display:inline-block;margin-left:8px;padding:0 8px;border-radius:9px;"
    "font-size:12px;font-weight:600;color:#fff}"
    ".changed{background:#8a4b00}.new{background:#1b6e2f}.removed{background:#a11}"
    "details{margin:16px 0}summary{cursor:pointer;font-weight:600}details article{margin-top:24px}"
    "table{border-collapse:collapse;margin:12px 0 28px}"
    "th,td{border:1px solid #ccc;padding:6px 12px;text-align:left}"
    "td small{color:#555}"
    ".crop{position:relative;overflow:hidden}.crop img{position:absolute}"
    ".material img{margin-right:16px;vertical-align:middle}"
)


def pictures(folder):
    """{(state, scheme): file name} for the PNGs in `folder`."""
    found = {}
    for name in os.listdir(folder):
        if not name.endswith(".png"):
            continue
        stem = name[: -len(".png")]
        for scheme in SCHEMES:
            if stem.endswith("-" + scheme):
                found[(stem[: -len(scheme) - 1], scheme)] = name
    return found


def status(state, before, after, before_dir, after_dir):
    """"new", "removed", "changed" or None for one state, both schemes together."""
    old = {scheme for scheme in SCHEMES if (state, scheme) in before}
    new = {scheme for scheme in SCHEMES if (state, scheme) in after}
    if not old:
        return "new"
    if not new:
        return "removed"
    if old != new:
        return "changed"
    for scheme in old:
        name = before[(state, scheme)]
        if not filecmp.cmp(
            os.path.join(before_dir, name), os.path.join(after_dir, name), shallow=False
        ):
            return "changed"
    return None


def png_size(path):
    """(width, height) in pixels, or None for a file that is not a PNG."""
    with open(path, "rb") as f:
        head = f.read(24)
    if len(head) < 24 or head[:8] != b"\x89PNG\r\n\x1a\n" or head[12:16] != b"IHDR":
        return None
    return struct.unpack(">II", head[16:24])


def figure(platform, side, state, scheme, caption):
    """One picture at its size in points, trimmed if TRIMS says so. `side` is
    0 for before and 1 for after."""
    folder = (platform.before, platform.after)[side]
    name = f"{state}-{scheme}.png"
    src = html.escape(f"{platform.sides[side]}/{name}")
    alt = html.escape(f"{state}, {scheme}, {('before', 'after')[side]}")
    size = png_size(os.path.join(folder, name))
    link, shown = f'<a href="{src}">', ""
    if size:
        width, height = (round(length / platform.scale) for length in size)
        shown = f' width="{width}" height="{height}"'
        top, part = TRIMS.get(state, {}).get(platform.key, (0, height))
        if (top, part) != (0, height) and top + part <= height:
            link = f'<a class="trim" href="{src}" style="height:{part}px;width:{width}px">'
            shown += f' style="margin-top:-{top}px"'
    return (
        f"<figure><figcaption>{html.escape(caption)}</figcaption>{link}"
        f'<img src="{src}" alt="{alt}"{shown} loading="lazy"></a></figure>'
    )


def pairs(platform, state, schemes=SCHEMES):
    """The before picture beside the after one, for each scheme there is."""
    parts = []
    for scheme in schemes:
        figures = "".join(
            figure(platform, side, state, scheme, f"{('Before', 'After')[side]}, {scheme}")
            for side, folder in enumerate((platform.before, platform.after))
            if os.path.isfile(os.path.join(folder, f"{state}-{scheme}.png"))
        )
        if figures:
            parts.append(f'<div class="pair">{figures}</div>')
    return f'<div class="pictures">{"".join(parts)}</div>'


def opening(anchor, words):
    title, look, approve = words
    return (
        f'<section id="{anchor}"><h2>{title}</h2><p>{look}</p>'
        f'<p class="approve">Approving this section means {approve}</p>'
    )


def platform_opening(platform):
    note = platform.key == "mac" and not ACTIVE_LOOK
    return f"<h3>On the {platform.name}</h3>" + (
        f'<p class="note">{GREY_NOTE}</p>' if note else ""
    )


# MARK: Controls


def control(platform, name, found):
    """One page of the gallery, which has stock and astar's in each picture."""
    title, on_mac, on_phone, _ = GALLERIES.get(name, (name.capitalize(), "", "", None))
    text = on_phone if platform.key == "phone" else on_mac
    state = "gallery-" + name

    def drawn(kinds):
        return "".join(
            figure(platform, 1, state + kind, scheme, caption)
            for kind, scheme, caption in kinds
            if (state + kind, scheme) in found
        )

    normal = drawn((("", "light", "Light"), ("", "dark", "Dark")))
    special = drawn(
        (
            ("-contrast", "light", "With the system's Increase Contrast"),
            ("-large", "light", "With large text"),
        )
    )
    more = (
        f'<details><summary>High contrast{" and large text" if platform.key == "phone" else ""}'
        f'</summary><div class="pictures">{special}</div></details>'
        if special
        else ""
    )
    return (
        f"<article><h4>{html.escape(title)}</h4><p>{text}</p>"
        f'<div class="pictures">{normal}</div>{more}</article>'
    )


def controls_section(platforms):
    parts = []
    for platform in platforms:
        found = pictures(platform.after)
        # Without the suffixes that make a page's other pictures, and without
        # the two pages that have sections of their own.
        names = {
            re.sub(r"-(contrast|large)$", "", state[len("gallery-") :])
            for state, _ in found
            if state.startswith("gallery-")
        } - {"icons", "words"}
        if names:
            order = [n for n in GALLERIES if n in names] + sorted(names - set(GALLERIES))
            parts.append(platform_opening(platform))
            parts.extend(control(platform, name, found) for name in order)
    return [opening("controls", CONTROLS), *parts, "</section>"] if parts else []


# MARK: Screens


def screen(platform, state, badge):
    label = html.escape(state)
    title, on_mac, on_phone = SCREENS.get(state, (label, "", ""))
    text = on_phone if platform.key == "phone" else on_mac
    mark = "" if state in SCREENS else f'<span class="badge {badge}">{badge}</span>'
    return (
        f'<article class="state" data-state="{label}" data-platform="{platform.key}">'
        f"<h4>{title}{mark}</h4>{f'<p>{text}</p>' if text else ''}"
        f"{pairs(platform, state)}</article>"
    )


def platform_screens(platform):
    before, after = pictures(platform.before), pictures(platform.after)
    states = sorted({s for s, _ in [*before, *after] if not s.startswith("gallery-")})
    badges = {s: status(s, before, after, platform.before, platform.after) for s in states}
    named = [s for s in SCREENS if badges.get(s)]
    rest = [s for s in states if badges[s] and s not in SCREENS]
    still = [s for s in states if not badges[s]]
    parts = [platform_opening(platform)]
    parts.extend(screen(platform, s, badges[s]) for s in named)
    if rest:
        parts.append(
            f"<p>{OTHERS[platform.key]}</p><details><summary>{len(rest)} other "
            f"screen{'' if len(rest) == 1 else 's'} that changed</summary>"
        )
        parts.extend(screen(platform, s, badges[s]) for s in rest)
        parts.append("</details>")
    if still:
        parts.append(
            f"<details><summary>{len(still)} did not change</summary>"
            f"<p>{html.escape(', '.join(still))}</p></details>"
        )
    return parts


# MARK: Colours


def colours_section(platforms):
    parts = []
    for platform in platforms:
        found = pictures(platform.after)
        words = "".join(
            figure(platform, 1, "gallery-words", scheme, scheme.capitalize())
            for scheme in SCHEMES
            if ("gallery-words", scheme) in found
        )
        if not words:
            print(f"look-page: no gallery-words picture in {platform.after}", file=sys.stderr)
            continue
        parts.append(
            f"<h3>On the {platform.name}</h3><article><h4>Today's words beside the new</h4>"
            "<p>First on the window, then on a card.</p>"
            f'<div class="pictures">{words}</div></article>'
        )
        if ("forced-stop", "light") in found:
            parts.append(
                "<article><h4>On a screen</h4>"
                "<p>“TX enabled” at the top right, and the warning under the buttons.</p>"
                f"{pairs(platform, 'forced-stop', ('light',))}</article>"
            )
    if not parts:
        print("look-page: no Readable colours section", file=sys.stderr)
        return []
    return [opening("colours", COLOURS), *parts, "</section>"]


# MARK: Icons


def icon_table(icons_dir):
    """(icon, SF Symbol, file name) for each row of SOURCE.md, in its order,
    or none when there is no such file."""
    try:
        with open(os.path.join(icons_dir, "SOURCE.md"), encoding="utf-8") as f:
            text = f.read()
    except OSError:
        return []
    return re.findall(r"^\| `([^`]+)` \| `([^`]+)` \| `(ms_[a-z0-9_]+\.svg)` \|$", text, re.M)


def icon_row(index, icon, symbol, name, icons_dir):
    row, column = divmod(index, SHEET["columns"])
    column_width = (SHEET["width"] - 2 * SHEET["inset"]) / SHEET["columns"]
    left = round((SHEET["inset"] + column * column_width) * ZOOM)
    top = (SHEET["inset"] + row * SHEET["rowHeight"]) * ZOOM
    width = (SHEET["smallSlot"] + SHEET["largeSlot"]) * ZOOM
    height = SHEET["rowHeight"] * ZOOM
    with open(os.path.join(icons_dir, name), "rb") as f:
        data = base64.b64encode(f.read()).decode("ascii")
    android = "".join(
        f'<img src="data:image/svg+xml;base64,{data}" alt="{html.escape(icon)}, Android" '
        f'width="{size * ZOOM}" height="{size * ZOOM}">'
        for size in MATERIAL_SIZES
    )
    # "hangUp" reads "Hang up".
    words = NAMES.get(icon) or re.sub(r"(?<=[a-z0-9])(?=[A-Z])", " ", icon).capitalize()
    doubt = f"<br>{DOUBTS[icon]}" if icon in DOUBTS else ""
    return (
        f'<tr class="icon" data-icon="{html.escape(icon)}">'
        f'<td><div class="crop" style="width:{width}px;height:{height}px">'
        f'<img src="after/{ICON_SHEET}" alt="{html.escape(icon)}, Apple" '
        f'width="{SHEET["width"] * ZOOM}" style="left:-{left}px;top:-{top}px"></div></td>'
        f'<td class="material">{android}</td>'
        f"<td><strong>{html.escape(words)}</strong>{doubt}"
        f"<br><small>{html.escape(symbol)}, {html.escape(name)}</small></td></tr>"
    )


def icon_section(after_dir, icons_dir):
    """The Apple and Android icons side by side, as parts of the page."""
    icons = icon_table(icons_dir)
    sheet = os.path.join(after_dir, ICON_SHEET)
    rows = -(-len(icons) // SHEET["columns"])
    # The Mac's pictures have two pixels to a point.
    expected = (rows * SHEET["rowHeight"] + 2 * SHEET["inset"]) * 2
    size = png_size(sheet) if os.path.isfile(sheet) else None
    if not icons:
        problem = f"no table of icons in {icons_dir}"
    elif size is None:
        problem = f"no {ICON_SHEET} in {after_dir}"
    elif size[1] != expected:
        # Its cuts would show one icon under another's name.
        problem = (
            f"{sheet} is {size[1]} pixels tall and a picture of the {len(icons)} icons in "
            f"SOURCE.md is {expected}; draw it again"
        )
    else:
        problem = None
    if problem:
        print(f"look-page: no Icons section: {problem}", file=sys.stderr)
        return []

    def table(names):
        head = "".join(f'<th scope="col">{name}</th>' for name in ("Apple", "Android", "What it is"))
        body = "\n".join(
            icon_row(i, *icons[i], icons_dir)
            for i in sorted(range(len(icons)), key=lambda i: names.get(icons[i][0], i))
            if icons[i][0] in names
        )
        return f"<table><thead><tr>{head}</tr></thead><tbody>\n{body}\n</tbody></table>"

    doubts = {name: i for i, name in enumerate(DOUBTS)}
    sure = {icon: i for i, (icon, _, _) in enumerate(icons) if icon not in doubts}
    parts = [opening("icons", ICONS_SECTION), ICONS_NOTE]
    if any(icon in doubts for icon, _, _ in icons):
        parts += ["<h3>Look hard at these</h3><p>The most misleading come first.</p>", table(doubts)]
    return [*parts, f"<h3>The other {len(sure)}</h3>", table(sure), "</section>"]


# MARK: The page


def make_platforms(before_dir, after_dir, phone_before=None, phone_after=None):
    found = [Platform("mac", "Mac", 2, SIDES[:2], before_dir, after_dir)]
    if phone_before:
        found.append(Platform("phone", "iPhone", 3, SIDES[2:], phone_before, phone_after))
    return found


def build(before_dir, after_dir, phone_before=None, phone_after=None, icons_dir=ICONS):
    platforms = make_platforms(before_dir, after_dir, phone_before, phone_after)
    screens = [opening("screens", SCREENS_SECTION)]
    for platform in platforms:
        screens.extend(platform_screens(platform))
    screens.append("</section>")
    sections = [
        ("controls", CONTROLS[0], controls_section(platforms)),
        ("screens", SCREENS_SECTION[0], screens),
        ("colours", COLOURS[0], colours_section(platforms)),
        ("icons", ICONS_SECTION[0], icon_section(after_dir, icons_dir)),
        (
            "not-tried",
            "Not tried yet",
            ['<section id="not-tried"><h2>Not tried yet</h2>', NOT_TRIED, "</section>"],
        ),
    ]
    sections = [s for s in sections if s[2]]
    number = {1: "one", 2: "two", 3: "three", 4: "four"}[len(sections) - 1]
    count = (
        "There is one section to approve or send back."
        if number == "one"
        else f"There are {number} sections to approve or send back, each on its own."
    )
    links = "".join(f'<a href="#{anchor}">{title}</a>' for anchor, title, _ in sections)
    parts = [
        '<!doctype html>\n<html lang="en"><head><meta charset="utf-8">'
        '<meta name="viewport" content="width=device-width">'
        f"{TITLE}<style>{STYLE}</style></head><body>"
        f"<h1>astar's own look, before and after</h1>{INTRO.format(count=count)}<nav>{links}</nav>"
    ]
    for _, _, section in sections:
        parts.extend(section)
    parts.append("</body></html>\n")
    return "\n".join(parts)


def copy_pictures(source, target):
    """Make `target` hold exactly the pictures `source` does."""
    os.makedirs(target, exist_ok=True)
    wanted = set(pictures(source).values()) if source else set()
    for name in os.listdir(target):
        if name.endswith(".png") and name not in wanted:
            os.remove(os.path.join(target, name))
    for name in wanted:
        shutil.copyfile(os.path.join(source, name), os.path.join(target, name))


def write(before_dir, after_dir, out, phone_before=None, phone_after=None):
    page = build(before_dir, after_dir, phone_before, phone_after)
    os.makedirs(out, exist_ok=True)
    path = os.path.join(out, "index.html")
    # The page goes first, so a run that stops half way through copying leaves
    # a folder the next run still knows as its own.
    with open(path, "w", encoding="utf-8") as f:
        f.write(page)
    for side, source in zip(SIDES, (before_dir, after_dir, phone_before, phone_after)):
        target = os.path.join(out, side)
        # A page of the Mac alone clears what an earlier one had of the iPhone.
        if source or os.path.isdir(target):
            copy_pictures(source, target)
    return path


def wrote_page(out):
    """Whether <out>/index.html is a page this tool wrote."""
    try:
        with open(os.path.join(out, "index.html"), encoding="utf-8", errors="replace") as f:
            return TITLE in f.read()
    except OSError:
        return False


def refusal(sources, out):
    """Why nothing may be written, or None."""
    for folder in sources:
        if not os.path.isdir(folder):
            return f"no such folder: {folder}"
        if not pictures(folder):
            return f"no -light or -dark pictures in {folder}"
    ours = wrote_page(out)
    for side in SIDES:
        target = os.path.join(out, side)
        if not os.path.isdir(target):
            continue
        # The copies would land on top of the pictures they are made from.
        # samefile, because two spellings can name one folder.
        if any(os.path.samefile(target, source) for source in sources):
            return f"{out} holds the pictures themselves; name another folder"
        # Copying deletes and overwrites, so only in a folder of our own.
        if not ours and os.listdir(target):
            return f"{out} has a {side}/ folder this tool did not make; name another folder"
    return None


def main(argv):
    if len(argv) not in (3, 5):
        print(
            "usage: look-page.py <before> <after> <out> [<phone before> <phone after>]",
            file=sys.stderr,
        )
        return 2
    before, after, out, *phone = argv
    reason = refusal([before, after, *phone], out)
    if reason:
        print(f"look-page: {reason}", file=sys.stderr)
        return 2
    print(write(before, after, out, *phone))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
