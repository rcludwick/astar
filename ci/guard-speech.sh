#!/usr/bin/env bash
# astar — Copyright (c) 2026 Rob Ludwick.
# SPDX-License-Identifier: AGPL-3.0-only
# Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.
#
# Keeps Whisper inside the speech helper, crates/astar-speech.
#
# Whisper is C++ and could crash, so it runs in a program of its own, and
# only a build that asks for it compiles it. The other programs start the
# helper through crates/astar-transcript, which contains no C++. Each rule
# prints a tag, so a failure says which rule it broke:
#
# [whisper-rs] No manifest except crates/astar-speech/Cargo.toml depends on
#              whisper-rs or whisper-rs-sys, in any table, renamed or not.
#              There, every such dependency is optional.
# [helper]     No manifest depends on astar-speech. It is a program to start,
#              not a library to link.
# [default]    astar-speech's default features do not turn Whisper on, by
#              name or through another feature.
# [tree]       cargo's own answer: with every feature on, astar-speech is the
#              only crate whose normal dependency tree has whisper-rs. So
#              astar-netrec, astar-server, astar-station, astar-sys and
#              astar-transcript never do, nor does a crate added later. A
#              plain workspace build does not have it at all.
# [network]    The helper opens no network connection, so its tree with
#              Whisper on has no ureq, astar's HTTP client. (ureq comes with
#              astar-transcript's `download` feature, which is not for the
#              helper.)
# [manifest]   A Cargo.toml the guard cannot parse fails, and so does a
#              missing crates/astar-speech/Cargo.toml.
#
# The tree of the helper needs whisper-rs's manifest, which a plain build
# never downloads, so cargo may fetch it here. ci/guard-sstv.sh reads every
# crate's tree offline and relies on that: run this guard before it.
#
# SPEECH_ROOT points the guard at another tree; `--self-test` builds small
# temporary workspaces that each break one rule and checks the guard catches
# every one with the right tag.
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"

if [ "${1:-}" = "--self-test" ]; then
  tmp="$(mktemp -d)"
  trap 'rm -rf "$tmp"' EXIT
  cases=0
  failures=0

  # crate TREE PATH NAME [LINES]: a crate with an empty library.
  crate() {
    mkdir -p "$1/$2/src"
    : > "$1/$2/src/lib.rs"
    printf '[package]\nname = "%s"\nversion = "0.1.0"\nedition = "2021"\n\n%s\n' "$3" "${4:-}" \
      > "$1/$2/Cargo.toml"
  }

  # A workspace that obeys every rule. whisper-rs and ureq are empty crates
  # inside it, so cargo resolves it without a network.
  clean() {
    local t
    t="$(mktemp -d "$tmp/t.XXXXXX")"
    printf '[workspace]\nresolver = "2"\nmembers = ["crates/*"]\nexclude = ["outside"]\n' > "$t/Cargo.toml"
    crate "$t" outside/whisper-rs whisper-rs
    crate "$t" outside/ureq ureq
    # Something harmless-looking that brings in what it is told to.
    crate "$t" outside/middle middle
    crate "$t" crates/astar-netrec astar-netrec
    crate "$t" crates/astar-server astar-server
    crate "$t" crates/astar-station astar-station
    crate "$t" crates/astar-sys astar-sys
    crate "$t" crates/astar-transcript astar-transcript '[features]
download = ["dep:ureq"]

[dependencies]
ureq = { path = "../../outside/ureq", optional = true }'
    crate "$t" crates/astar-speech astar-speech '[features]
whisper = ["dep:whisper-rs"]

[dependencies]
astar-transcript = { path = "../astar-transcript" }
whisper-rs = { path = "../../outside/whisper-rs", optional = true }

[target.'"'cfg(target_os = \"macos\")'"'.dependencies]
whisper-rs = { path = "../../outside/whisper-rs", optional = true }'
    echo "$t"
  }

  # expect pass|fail NAME TREE [TAG]: a failing case must print TAG, so it
  # cannot pass by breaking some other rule by accident.
  expect() {
    local want="$1" name="$2" tree="$3" tag="${4:-}" got=0
    cases=$((cases + 1))
    SPEECH_ROOT="$tree" "$here/guard-speech.sh" > "$tree.out" 2>&1 || got=1
    if [ "$want" = pass ] && [ "$got" -ne 0 ]; then
      echo "self-test FAIL: $name should pass:"; cat "$tree.out"; failures=$((failures + 1))
    elif [ "$want" = fail ] && [ "$got" -eq 0 ]; then
      echo "self-test FAIL: $name should fail"; failures=$((failures + 1))
    elif [ "$want" = fail ] && ! grep -qF -- "FAIL $tag" "$tree.out"; then
      echo "self-test FAIL: $name failed without $tag:"; cat "$tree.out"; failures=$((failures + 1))
    elif [ "$want" = fail ] && [ "$tag" != "[manifest]" ] && grep -qE 'FAIL \[manifest\]|could not run' "$tree.out"; then
      echo "self-test FAIL: $name broke the workspace itself:"; cat "$tree.out"; failures=$((failures + 1))
    fi
  }

  # Replace the first OLD in FILE with NEW.
  swap() {
    python3 -I -c '
import sys
path, old, new = sys.argv[1:4]
text = open(path).read()
assert old in text, (path, old)
open(path, "w").write(text.replace(old, new, 1))
' "$1" "$2" "$3"
  }

  t=$(clean); expect pass "a clean tree" "$t"

  # cargo says so when another cargo holds its lock, as in a parallel `just ci`.
  mkdir "$tmp/bin"
  printf '#!/bin/sh\necho "    Blocking waiting for file lock on package cache" >&2\nexec "%s" "$@"\n' \
    "$(command -v cargo)" > "$tmp/bin/cargo"
  chmod +x "$tmp/bin/cargo"
  t=$(clean); PATH="$tmp/bin:$PATH" expect pass "a clean tree while another cargo runs" "$t"

  # [whisper-rs]
  t=$(clean)
  crate "$t" crates/other other '[dependencies]
whisper-rs = { path = "../../outside/whisper-rs" }'
  expect fail "another crate with whisper-rs" "$t" "[whisper-rs]"
  t=$(clean)
  crate "$t" crates/other other '[target."cfg(unix)".dev-dependencies]
ears = { package = "whisper-rs", path = "../../outside/whisper-rs" }'
  expect fail "whisper-rs renamed in a dev-dependency" "$t" "[whisper-rs]"
  t=$(clean)
  printf '\n[workspace.dependencies]\nwhisper-rs = { path = "outside/whisper-rs" }\n' >> "$t/Cargo.toml"
  expect fail "whisper-rs in workspace.dependencies" "$t" "[whisper-rs]"
  t=$(clean)
  swap "$t/crates/astar-speech/Cargo.toml" 'whisper-rs", optional = true }' 'whisper-rs" }'
  expect fail "whisper-rs not optional in the helper" "$t" "[whisper-rs]"

  # [helper]
  t=$(clean)
  crate "$t" crates/other other '[dependencies]
astar-speech = { path = "../astar-speech" }'
  expect fail "a crate that links the helper" "$t" "[helper]"
  t=$(clean)
  crate "$t" crates/other other '[build-dependencies]
ears = { package = "astar-speech", path = "../astar-speech" }'
  expect fail "the helper renamed in a build-dependency" "$t" "[helper]"

  # [default]
  t=$(clean)
  swap "$t/crates/astar-speech/Cargo.toml" '[features]' '[features]
default = ["whisper"]'
  expect fail "whisper as a default feature" "$t" "[default]"
  t=$(clean)
  swap "$t/crates/astar-speech/Cargo.toml" '[features]' '[features]
default = ["ears"]
ears = ["whisper"]'
  expect fail "whisper behind another default feature" "$t" "[default]"
  t=$(clean)
  swap "$t/crates/astar-speech/Cargo.toml" '[features]' '[features]
default = ["dep:whisper-rs"]'
  expect fail "the dependency itself as a default" "$t" "[default]"

  # [tree]: whisper-rs comes through `middle`, and only with a feature on.
  for name in astar-netrec astar-server astar-station astar-sys astar-transcript; do
    t=$(clean)
    crate "$t" outside/middle middle '[dependencies]
whisper-rs = { path = "../whisper-rs" }'
    crate "$t" "crates/$name" "$name" '[features]
ears = ["dep:middle"]

[dependencies]
middle = { path = "../../outside/middle", optional = true }'
    expect fail "$name reaching whisper-rs" "$t" "[tree] $name"
  done
  t=$(clean)
  crate "$t" outside/middle middle '[dependencies]
whisper-rs = { path = "../whisper-rs" }'
  crate "$t" crates/other other '[dependencies]
middle = { path = "../../outside/middle" }'
  expect fail "a plain workspace build reaching whisper-rs" "$t" "[tree] a plain workspace build"

  # [network]
  t=$(clean)
  swap "$t/crates/astar-speech/Cargo.toml" '"../astar-transcript" }' '"../astar-transcript", features = ["download"] }'
  expect fail "the helper with downloads" "$t" "[network]"

  # [manifest]
  t=$(clean)
  printf 'not toml [\n' > "$t/outside/ureq/Cargo.toml"
  expect fail "a manifest that cannot be parsed" "$t" "[manifest]"
  t=$(clean)
  rm -r "$t/crates/astar-speech"
  expect fail "no helper at all" "$t" "[manifest]"

  if [ "$failures" -ne 0 ]; then
    echo "guard-speech self-test: $failures of $cases cases FAILED"
    exit 1
  fi
  echo "guard-speech self-test: ok ($cases cases)"
  exit 0
fi

cd "${SPEECH_ROOT:-$here/..}"
fail=0

# [whisper-rs], [helper], [default], [manifest]: the manifests as written.
python3 -I - <<'PY' || fail=1
import os
import sys
import tomllib

HELPER = os.path.join(".", "crates", "astar-speech", "Cargo.toml")
WHISPER = {"whisper-rs", "whisper-rs-sys"}
# Build output, and other checkouts of this repository.
SKIP = {"target", "build", ".build", "node_modules", ".git", ".worktrees", ".claude"}

problems = []


def bad(tag, path, why):
    problems.append(f"FAIL {tag} {os.path.relpath(path)}: {why}")


def dependencies(manifest):
    """Every dependency as (crate name, its entry), from every table."""
    places = [manifest, manifest.get("workspace", {}), *manifest.get("target", {}).values()]
    for place in places:
        for kind in ("dependencies", "dev-dependencies", "build-dependencies",
                     "dev_dependencies", "build_dependencies"):
            for key, entry in place.get(kind, {}).items():
                entry = entry if isinstance(entry, dict) else {}
                yield entry.get("package", key), entry


manifests = {}
for folder, subfolders, files in os.walk("."):
    subfolders[:] = sorted(d for d in subfolders if d not in SKIP)
    if "Cargo.toml" in files:
        path = os.path.join(folder, "Cargo.toml")
        try:
            with open(path, "rb") as f:
                manifests[path] = tomllib.load(f)
        except (tomllib.TOMLDecodeError, UnicodeDecodeError) as e:
            bad("[manifest]", path, f"cannot be parsed, so it cannot be checked: {e}")

for path, manifest in manifests.items():
    for name, entry in dependencies(manifest):
        if name in WHISPER and path != HELPER:
            bad("[whisper-rs]", path, f"depends on {name}; only crates/astar-speech may")
        elif name in WHISPER and entry.get("optional") is not True:
            bad("[whisper-rs]", path, f"{name} must be optional, or every build compiles Whisper")
        elif name == "astar-speech":
            bad("[helper]", path, "depends on astar-speech, which is a program to start, not a library")

if HELPER in manifests:
    features = manifests[HELPER].get("features", {})
    reached, waiting = set(), ["default"]
    while waiting:
        feature = waiting.pop()
        if feature not in reached:
            reached.add(feature)
            waiting += features.get(feature, [])
    for feature in sorted(reached):
        crate = feature.removeprefix("dep:").split("/")[0].rstrip("?")
        if feature == "whisper" or crate in WHISPER:
            bad("[default]", HELPER, f"the default features turn on {feature!r}")
elif not any(p.startswith("FAIL [manifest]") for p in problems):
    bad("[manifest]", HELPER, "missing, so the guard cannot run")

print("\n".join(problems), end="\n" if problems else "")
sys.exit(1 if problems else 0)
PY

# [tree], [network]: what cargo resolves. The self-test's workspaces have no
# lock file, and need no network to make one.
if [ -n "${SPEECH_ROOT:-}" ]; then lock=--offline; else lock=--locked; fi

# absent TAG WHAT CRATES ARGS...: no crate matching CRATES in this tree.
absent() {
  local tag="$1" what="$2" crates="$3" tree hits
  shift 3
  if ! tree=$(cargo tree "$lock" --edges normal --prefix none "$@" 2>&1); then
    echo "FAIL $tag cargo tree could not run for $what:"
    echo "$tree"
    fail=1
    return
  fi
  hits=$(printf '%s\n' "$tree" | grep -E "^($crates) v" | sort -u || true)
  if [ -n "$hits" ]; then
    echo "FAIL $tag $what has" $hits
    fail=1
  fi
}

if ! command -v cargo >/dev/null 2>&1; then
  echo "SKIP [tree] [network] cargo is not on PATH, so no dependency tree can be read; the rules above still ran"
else
  absent "[network]" "astar-speech with Whisper" ureq -p astar-speech --features whisper
  absent "[tree]" "a plain workspace build" "whisper-rs|whisper-rs-sys" --workspace
  # Turned round, the tree lists every crate that reaches whisper-rs.
  if ! tree=$(cargo tree "$lock" --edges normal --prefix none --workspace --all-features --invert whisper-rs 2>&1); then
    echo "FAIL [tree] cargo tree could not run for the crates that reach whisper-rs:"
    echo "$tree"
    fail=1
  elif ! grep -q '^astar-speech v' <<<"$tree"; then
    echo "FAIL [tree] astar-speech does not reach whisper-rs, so this check reads nothing:"
    echo "$tree"
    fail=1
  else
    while read -r crate version _; do
      # A crate's line is "name v1.2.3 ..."; the rest is cargo's own messages.
      case "$version" in v[0-9]*) ;; *) continue ;; esac
      case "$crate" in
        whisper-rs | astar-speech | "") ;;
        *) echo "FAIL [tree] $crate reaches whisper-rs"; fail=1 ;;
      esac
    done <<<"$tree"
  fi
fi

if [ "$fail" -ne 0 ]; then
  echo "guard-speech: FAILED"
  exit 1
fi
echo "guard-speech: ok (Whisper only in crates/astar-speech, never by default; no ureq in the helper's tree)"
