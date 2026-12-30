#!/usr/bin/env python3
# astar — Copyright (c) 2026 Rob Ludwick.
# SPDX-License-Identifier: AGPL-3.0-only
# Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.
#
# compare-shots.py — compare two folders of app pictures pixel by pixel.
#
# Usage:
#   compare-shots.py <baseline> <current> [--tolerance-file <json>]
#       [--expect <file>]
#
# Every PNG in either folder is compared with the one of the same name in the
# other. A picture passes only when every pixel is identical, unless the
# tolerance file names it:
#
#   {"levels-open-light.png": {"max_fraction": 0.005, "max_delta": 8}}
#
# lets up to 0.5% of that picture's pixels differ, by at most 8/255 in any
# channel. A name the baseline does not have is a usage error. The tolerance
# file is for drawing that is genuinely not repeatable; a picture that
# changes between two runs of the same code is fixed in the fake data
# instead.
#
# With --expect, the file names the pictures a piece of work may move, one
# pattern per line, matched against the picture's name without ".png". A line
# is a pattern, with "?" in front when it is optional, and nothing else but a
# comment after "#". A pattern holds no spaces or tabs:
#
#   # comments and blank lines are skipped
#   connected-*          # must change (or be new)
#   ?settings-*          # may change
#
# A changed or new picture that matches a line then passes. One that matches
# none still fails, a line without "?" that matched no change fails, and a
# picture that went missing always fails. The changed pictures the file
# allowed are listed on stderr, so whoever ran it can open each one.
#
# Prints one line per picture that fails, for example
#   idle-light.png: 3 pixels differ
#   idle-dark.png: missing from current
#   new.png: not in baseline
#   idle-light.png: size 620x900 -> 620x902
#   connected-*: expected a change, none seen
# and, for every picture whose pixels differ, writes <current>/diff/<name>
# with the differing pixels marked red over a faded copy of the current
# picture. The summary ("N pictures differ") goes to stderr so stdout stays one
# line per failure. Exit status 0 when everything matches, 1 otherwise, 2 on a
# usage error.

import argparse
import fnmatch
import json
import os
import sys

from PIL import Image, ImageChops


def pngs(folder):
    return {name for name in os.listdir(folder) if name.lower().endswith(".png")}


def channel_max(diff):
    """Largest per-channel difference at each pixel, as one 'L' band."""
    bands = diff.split()
    out = bands[0]
    for band in bands[1:]:
        out = ImageChops.lighter(out, band)
    return out


def write_diff(current, mask, path):
    faded = Image.blend(current.convert("RGB"), Image.new("RGB", current.size, "white"), 0.7)
    faded.paste(Image.new("RGB", current.size, (255, 0, 0)), mask=mask)
    os.makedirs(os.path.dirname(path), exist_ok=True)
    faded.save(path)


def compare(name, baseline_dir, current_dir, tolerance):
    """The failure line for one picture, or None when it passes."""
    with Image.open(os.path.join(baseline_dir, name)) as b, Image.open(
        os.path.join(current_dir, name)
    ) as c:
        base = b.convert("RGBA")
        cur = c.convert("RGBA")
    if base.size != cur.size:
        return f"{name}: size {base.size[0]}x{base.size[1]} -> {cur.size[0]}x{cur.size[1]}"
    delta = channel_max(ImageChops.difference(base, cur))
    histogram = delta.histogram()
    differing = sum(histogram[1:])
    if differing == 0:
        return None
    biggest = max(i for i, count in enumerate(histogram) if count)
    allowed = tolerance.get(name)
    if allowed is not None:
        fraction = differing / (base.size[0] * base.size[1])
        if fraction <= allowed.get("max_fraction", 0) and biggest <= allowed.get("max_delta", 0):
            return None
    mask = delta.point(lambda v: 255 if v else 0)
    write_diff(cur, mask, os.path.join(current_dir, "diff", name))
    noun = "pixel differs" if differing == 1 else "pixels differ"
    return f"{name}: {differing} {noun}"


ALLOWED_KEYS = {"max_fraction", "max_delta"}


def load_tolerance(path):
    """The tolerance file as {name: {"max_fraction": x, "max_delta": n}}.

    Raises ValueError naming what is wrong, so a typo is a usage error rather
    than a traceback or a tolerance silently read as zero.
    """
    try:
        with open(path) as f:
            data = json.load(f)
    except OSError as error:
        raise ValueError(f"cannot read it: {error}")
    except json.JSONDecodeError as error:
        raise ValueError(f"not valid JSON: {error}")
    if not isinstance(data, dict):
        raise ValueError("must be a JSON object of picture name -> limits")
    for name, limits in data.items():
        if not isinstance(limits, dict):
            raise ValueError(f"{name}: limits must be an object")
        unknown = set(limits) - ALLOWED_KEYS
        if unknown:
            raise ValueError(f"{name}: unknown key(s) {', '.join(sorted(unknown))}")
        for key, value in limits.items():
            if isinstance(value, bool) or not isinstance(value, (int, float)):
                raise ValueError(f"{name}: {key} must be a number")
    return data


def load_expect(path):
    """The expect file as [(pattern, required)], in the order written."""
    try:
        with open(path, encoding="utf-8") as f:
            lines = f.read().splitlines()
    except (OSError, UnicodeDecodeError) as error:
        raise ValueError(f"cannot read it: {error}")
    patterns = []
    for number, line in enumerate(lines, 1):
        line = line.split("#", 1)[0].strip()
        if not line:
            continue
        required = not line.startswith("?")
        pattern = line if required else line[1:].strip()
        if not pattern:
            raise ValueError(f"line {number}: no pattern after the ?")
        if any(c.isspace() for c in pattern):
            raise ValueError(
                f"line {number}: whitespace inside the pattern {pattern!r}; "
                "write one pattern per line, with any comment after #"
            )
        patterns.append((pattern, required))
    return patterns


def apply_expect(moved, patterns):
    """Split `moved`, {picture name: failure line} for the changed and new
    pictures, by the expect file: (names it allows, lines that still fail)."""
    allowed, failures, seen = [], [], set()
    for name, line in moved.items():
        stem = name[: -len(".png")]
        hits = {p for p, _ in patterns if fnmatch.fnmatchcase(stem, p)}
        seen |= hits
        if hits:
            allowed.append(name)
        else:
            failures.append(line)
    for pattern, required in patterns:
        if required and pattern not in seen:
            failures.append(f"{pattern}: expected a change, none seen")
    return allowed, failures


def main(argv):
    parser = argparse.ArgumentParser(description="Compare two folders of app pictures.")
    parser.add_argument("baseline")
    parser.add_argument("current")
    parser.add_argument("--tolerance-file")
    parser.add_argument("--expect")
    args = parser.parse_args(argv)

    for folder in (args.baseline, args.current):
        if not os.path.isdir(folder):
            print(f"compare-shots: no such folder: {folder}", file=sys.stderr)
            return 2

    tolerance = {}
    if args.tolerance_file:
        try:
            tolerance = load_tolerance(args.tolerance_file)
        except ValueError as error:
            print(f"compare-shots: tolerance file {args.tolerance_file}: {error}", file=sys.stderr)
            return 2

    patterns = []
    if args.expect:
        try:
            patterns = load_expect(args.expect)
        except ValueError as error:
            print(f"compare-shots: expect file {args.expect}: {error}", file=sys.stderr)
            return 2

    baseline = pngs(args.baseline)
    current = pngs(args.current)
    # A limit for a picture the baseline does not have loosens nothing; it
    # is a misspelt or stale name, so say so rather than ignore it.
    unknown = sorted(set(tolerance) - baseline)
    if unknown:
        print(
            f"compare-shots: tolerance file {args.tolerance_file}: "
            f"{', '.join(unknown)} not in the baseline",
            file=sys.stderr,
        )
        return 2
    missing = []
    moved = {}
    for name in sorted(baseline | current):
        if name not in current:
            missing.append(f"{name}: missing from current")
        elif name not in baseline:
            moved[name] = f"{name}: not in baseline"
        else:
            line = compare(name, args.baseline, args.current, tolerance)
            if line:
                moved[name] = line
    allowed, unexpected = apply_expect(moved, patterns)
    failures = sorted(missing + unexpected)

    for name in allowed:
        print(f"expected: {moved[name]}", file=sys.stderr)
    for line in failures:
        print(line)
    if args.expect:
        print(
            f"{len(allowed)} expected changes, {len(failures)} problems "
            f"({len(baseline | current)} compared)",
            file=sys.stderr,
        )
    else:
        noun = "picture differs" if len(failures) == 1 else "pictures differ"
        print(f"{len(failures)} {noun} ({len(baseline | current)} compared)", file=sys.stderr)
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
