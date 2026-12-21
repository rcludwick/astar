#!/usr/bin/env python3
# astar — Copyright (c) 2026 Rob Ludwick.
# SPDX-License-Identifier: AGPL-3.0-only
# Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.
#
# phone-shots-page.py — write <dir>/index.html, one row per picture state,
# the Mac picture beside the iPhone picture, light and dark.
#
# <dir> holds mac/<name>-light.png ... and phone/<name>-light.png ... A state
# only one platform draws gets an empty cell on the other side; no state is
# dropped. Needs only the standard library.
#
# Usage: phone-shots-page.py <dir>

import html
import os
import sys

SCHEMES = ("light", "dark")


def pictures(folder):
    """{(state, scheme): file name} for the PNGs in `folder`."""
    found = {}
    if not os.path.isdir(folder):
        return found
    for name in os.listdir(folder):
        if not name.endswith(".png"):
            continue
        stem = name[: -len(".png")]
        for scheme in SCHEMES:
            if stem.endswith("-" + scheme):
                found[(stem[: -len(scheme) - 1], scheme)] = name
    return found


def cell(platform, scheme, state, files):
    name = files.get((state, scheme))
    if name is None:
        return f'<td class="cell {platform} empty" data-scheme="{scheme}"></td>'
    src = html.escape(f"{platform}/{name}")
    return (
        f'<td class="cell {platform}" data-scheme="{scheme}">'
        f'<img src="{src}" alt="{html.escape(state)} {scheme} on {platform}"></td>'
    )


def build(root):
    mac = pictures(os.path.join(root, "mac"))
    phone = pictures(os.path.join(root, "phone"))
    states = sorted({s for s, _ in mac} | {s for s, _ in phone})
    rows = []
    for state in states:
        cells = "".join(
            cell(platform, scheme, state, files)
            for scheme in SCHEMES
            for platform, files in (("mac", mac), ("phone", phone))
        )
        label = html.escape(state)
        rows.append(
            f'<tr class="state" data-state="{label}">'
            f'<th scope="row">{label}</th>{cells}</tr>'
        )
    head = (
        "<tr><th></th>"
        + "".join(
            f'<th>{platform} · {scheme}</th>'
            for scheme in SCHEMES
            for platform in ("Mac", "iPhone")
        )
        + "</tr>"
    )
    return (
        "<!doctype html>\n<html lang=\"en\"><head><meta charset=\"utf-8\">"
        "<title>astar pictures: Mac beside iPhone</title>"
        "<style>"
        "body{font:14px -apple-system,system-ui,sans-serif;margin:16px}"
        "table{border-collapse:collapse}"
        "th,td{border:1px solid #8884;padding:6px;vertical-align:top}"
        "th[scope=row]{text-align:left;position:sticky;left:0;background:#fff}"
        "img{max-height:640px;width:auto;display:block}"
        ".empty{background:repeating-linear-gradient(45deg,#8881,#8881 6px,transparent 6px,transparent 12px)}"
        "</style></head><body>"
        f"<h1>astar pictures: Mac beside iPhone</h1><p>{len(states)} states.</p>"
        f"<table><thead>{head}</thead><tbody>\n" + "\n".join(rows) + "\n</tbody></table>"
        "</body></html>\n"
    )


def write(root):
    path = os.path.join(root, "index.html")
    with open(path, "w", encoding="utf-8") as f:
        f.write(build(root))
    return path


def main(argv):
    if len(argv) != 1 or not os.path.isdir(argv[0]):
        print("usage: phone-shots-page.py <dir>", file=sys.stderr)
        return 2
    print(write(argv[0]))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
