#!/usr/bin/env bash
# astar — Copyright (c) 2026 Rob Ludwick.
# SPDX-License-Identifier: AGPL-3.0-only
# Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.
#
# Says where SSTV picture sending may be built, and keeps astar-sstv a leaf.
#
# The `sstv` crate can encode (send) SSTV as well as decode it. astar carries
# a patched fork of it at vendor/sstv (MIT), and only astar-station's
# `sstv-tx` feature may use its encoder. Sending a picture keys a transmitter,
# so the feature is in no cargo default, and exactly one shipped build names
# it: the app's engine, in bindings/astar-station/build-xcframework.sh
# (ASTAR_SSTV_TX=0 leaves it out). In the app it stays off until a person
# turns it on in Settings. The bench (astar-nodebench) and the sender's own
# tests may build it too. astar-server, astar-netrec, astar-cli, the Python
# binding and the Iced client never do.
# Each rule prints a tag, so a failure says which rule it broke:
#
# [published]  The published `sstv` crate is named nowhere. Every dependency
#              on `sstv` (any table, renamed or not, dev-dependencies too) is
#              a path to vendor/sstv or `workspace = true`, the workspace
#              entry is that path, and Cargo.lock has no registry `sstv`.
# [licence]    vendor/sstv/Cargo.toml hard-codes `license = "MIT"`, and its
#              version, edition and repository: none `.workspace = true`.
# [encode]     The fork's `encode` feature is asked for only by
#              astar-station's optional dependency, reached only through its
#              `sstv-tx` feature, and by dev-dependencies. Every other
#              normal dependency on the fork (the workspace entry included,
#              and astar-sstv's, which uses the fork's de-jitter to decode)
#              turns default features off, since they include `encode`, and
#              no `[features]` table enables `sstv/encode` or `sstv/default`.
# [sstv-tx]    `sstv-tx` is in no default feature set, and astar-nodebench's
#              (the bench's) is the only manifest that may turn it on. The one
#              other mention is astar-sys declaring its own non-default
#              `sstv-tx = ["astar-station/sstv-tx"]` (the bodies of its
#              picture functions) and a `[[test]]` requiring it; anything
#              else there naming it, `default` included, fails. In
#              astar-station no other feature may list `sstv-tx`, so the
#              sender has no second name a build could ask for.
#              bindings/astar-station/build-xcframework.sh has exactly one
#              line of code naming it, `codec_features+=(--features sstv-tx)`,
#              alone inside `if [ "${ASTAR_SSTV_TX:-1}" = "1" ]; then`, and
#              mentions ASTAR_SSTV_TX in code nowhere else. The justfile's
#              xcframework recipe does not name `sstv-tx`.
# [recipes]    A feature can also be asked for on a cargo command line, which
#              no manifest shows. So `sstv-tx` appears, outside `#` comments,
#              in no build recipe anywhere in the tree: justfiles, makefiles,
#              container files, YAML, Python, shell and other scripts. The
#              folders not read hold build output or other people's code:
#              target, .build, build, node_modules and *.xcframework at any
#              depth, and .git, .worktrees, .claude/worktrees, .nodebench and
#              vendor at the top. This script is not read either.
#              Besides the xcframework script's line above, three shapes of
#              line are allowed, and only in recipes that ship nothing:
#              1. The bench: `cargo run|build|check|test|clippy|nextest run`
#                 where every package is astar-nodebench.
#              2. astar-station's own tests: `cargo test|clippy|nextest run`
#                 where every package is astar-station or astar-nodebench.
#              3. The picture C interface's tests: exactly `cargo test -p
#                 astar-sys --features sstv-tx --target-dir
#                 target/picture-ffi`, plus test-name filters. The
#                 `--target-dir` is required: without it the test build
#                 leaves a static library with working picture functions in
#                 target/debug, which the Swift package's fallback path links.
#              Each must be one plain cargo command alone on its line (after
#              `--` come the program's own arguments): nothing chained after
#              it, no substitution, no redirection, no line continuation and
#              no just `{{...}}` interpolation. A flag the guard does not know
#              fails. Lines are read one at a time.
# [shipped]    The next three rules read the recipes that feed a shipped
#              artifact by name, so a renamed or deleted one would go
#              unread. Each must exist and have something in it: every
#              recipe, job and script [workspace] lists, and at least one
#              recipe file under deploy/. Rename one, and its name here has
#              to change too.
# [workspace]  A recipe that feeds a shipped artifact never builds with
#              `--workspace` (or `--all`): a workspace build unifies features
#              across members, so the bench's `sstv-tx` would reach the
#              shipped crate. Those recipes are the justfile's xcframework,
#              server-release, app, dmg and dmg-intel, .gitlab-ci.yml's
#              `server` job, both build-xcframework.sh scripts,
#              apps/macos/Tools/build.sh and make-dmg.sh, and every recipe
#              file under deploy/. A workspace-wide test, clippy or check
#              (`just ci`) ships nothing and stays allowed. The flag is
#              matched as a token anywhere on a line outside a comment, so a
#              bash array (`flags=("--workspace")`) counts.
# [package]    At the top of this repository, cargo with no `-p` builds the
#              whole workspace, just as `--workspace` does. So every cargo
#              command in those same shipped recipes (other than ones that
#              build nothing, such as `cargo fmt`) names its packages, each
#              spelled out: no pattern (`astar-*`), no variable, and never
#              astar-nodebench, whose manifest turns `sstv-tx` on. In
#              bindings/astar-station/build-xcframework.sh the package is
#              astar-sys and no other, so the feature list that carries the
#              sender reaches nothing else.
# [all-features] Those same shipped recipes never pass `--all-features`
#              either: it names no feature, so [recipes] cannot see it, yet
#              on astar-sys it turns `sstv-tx` and the fork's encoder on.
#              It is matched as a token anywhere on a line outside a comment,
#              so a bash array (`codec_features=("--all-features")`) counts.
#              Every other recipe may use it on one package at a time,
#              never with two or more `-p` (or a package pattern): features
#              are unified across the packages of one build, so one would
#              switch the sender on for the others. On astar-sys, or on a
#              package held in a variable, which could be astar-sys, only
#              clippy and check may use it, as `ci/feature-matrix.sh` does:
#              they leave no library behind. Anything else must say
#              `--target-dir target/picture-ffi`, or a library that can send
#              would land in target/debug, where the Python binding and the
#              Swift package's fallback path look for one.
# [alias]      A cargo config file (.cargo/config.toml or .cargo/config) could
#              hide all of this behind a short name, so none has an `[alias]`
#              with `--all-features` or `--workspace` (or `--all`), and none
#              names `sstv-tx` at all.
# [no-sender]  The programs that must never send a picture do not mention the
#              functions that do: `iax_station_picture_*`, `send_picture`,
#              `prepare_picture` and `picture_sending_allowed` appear in no
#              file, comments included, under crates/astar-server,
#              crates/astar-netrec, crates/astar-cli, bindings/python or
#              apps/gui.
# [leaf]      crates/astar-sstv's normal dependencies name no astar-* crate
#              except astar-record, so the decoder never reaches anything
#              that could key a radio.
# [headerless] slowrx's headerless starts stay off: neither of its two
#              setters for them appears anywhere under crates/, so a picture
#              starts only on a VIS header.
# [tree]       The check that cannot be spelled around: in the normal
#              dependency tree of every workspace member (read from
#              `cargo metadata`, so a new crate is checked without anyone
#              adding it here), each resolved on its own with all features
#              on, the `sstv` crate (which astar-sstv's de-jitter brings in)
#              is built without its `encode` or `default` feature. Three
#              members differ: astar-station is checked with its default
#              features, since `sstv-tx` is its own feature and all
#              features would turn it on; astar-sys is checked with every
#              feature but its own `sstv-tx` (its defaults and everything
#              the xcframework script adds but the sender); astar-nodebench
#              is not checked, since it is the bench, turns `sstv-tx` on by
#              design and ships nothing. When the check cannot run (the
#              self-test trees under SSTV_ROOT, no cargo, no Cargo.lock) it
#              prints a SKIP line saying why.
# [manifest]   A Cargo.toml the guard cannot parse fails, so nothing hides
#              behind a syntax the guard does not read.
#
# SSTV_ROOT points the guard at another tree; `--self-test` builds temporary
# trees that each break exactly one rule and checks the guard catches every
# one with the right tag.
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"

if [ "${1:-}" = "--self-test" ]; then
  tmp="$(mktemp -d)"
  trap 'rm -rf "$tmp"' EXIT
  cases=0
  failures=0

  # A clean tree that obeys every rule: the workspace entry for the fork,
  # the fork itself, astar-station's optional dependency behind `sstv-tx`,
  # the bench turning `sstv-tx` on, dev-dependencies asking for `encode`,
  # astar-sstv with its allowed dependencies, and the build scripts.
  clean() {
    # A fresh directory per tree: `clean` runs in a $(...) subshell, so a
    # counter kept here would never advance and every case would reuse (and
    # inherit files from) the same tree.
    local t
    t="$(mktemp -d "$tmp/t.XXXXXX")"
    mkdir -p "$t/vendor/sstv" "$t/crates/astar-sstv/src" "$t/crates/astar-station" \
      "$t/crates/astar-netrec" "$t/crates/astar-nodebench" "$t/crates/astar-server" \
      "$t/crates/astar-sys" "$t/bindings/astar-station"
    cat > "$t/Cargo.toml" <<'TOML'
[workspace]
members = ["crates/*"]

[workspace.dependencies]
sstv = { path = "vendor/sstv", version = "0.3.1", default-features = false }
TOML
    cat > "$t/vendor/sstv/Cargo.toml" <<'TOML'
[package]
name = "sstv"
version = "0.3.1"
edition = "2024"
repository = "https://github.com/unexcellent/sstv"
license = "MIT"

[features]
default = ["std", "encode"]
std = []
encode = []
TOML
    cat > "$t/crates/astar-sstv/Cargo.toml" <<'TOML'
[package]
name = "astar-sstv"

[dependencies]
slowrx = { workspace = true }
astar-record = { path = "../astar-record" }
sstv = { workspace = true, features = ["std", "dejitter"] }

[dev-dependencies]
sstv = { workspace = true, features = ["std", "encode"] }
astar-station = { path = "../astar-station" }
TOML
    cat > "$t/crates/astar-station/Cargo.toml" <<'TOML'
[package]
name = "astar-station"

[dependencies]
sstv = { workspace = true, optional = true, features = ["std", "encode"] }

[features]
default = ["m17"]
m17 = []
sstv = []
sstv-tx = ["dep:sstv"]
TOML
    cat > "$t/crates/astar-netrec/Cargo.toml" <<'TOML'
[package]
name = "astar-netrec"

[dependencies]
astar-sstv = { path = "../astar-sstv" }
astar-station = { path = "../astar-station", features = ["sstv"] }

[features]
release = ["astar-station/m17"]

[target.'cfg(unix)'.dev-dependencies]
sstv = { path = "../../vendor/sstv", version = "0.3.1", default-features = false, features = ["std", "encode"] }
TOML
    cat > "$t/crates/astar-nodebench/Cargo.toml" <<'TOML'
[package]
name = "astar-nodebench"

[dependencies]
astar-station = { path = "../astar-station", features = ["sstv-tx"] }

[dev-dependencies]
sstv = { workspace = true, features = ["std", "encode"] }
TOML
    cat > "$t/crates/astar-server/Cargo.toml" <<'TOML'
[package]
name = "astar-server"

[dependencies]
astar-station = { path = "../astar-station", default-features = false }

[features]
release = ["stream"]
stream = []
TOML
    cat > "$t/crates/astar-sys/Cargo.toml" <<'TOML'
[package]
name = "astar-sys"

[dependencies]
astar-station = { path = "../astar-station" }

[features]
default = ["dstar", "sstv"]
dstar = []
sstv = ["astar-station/sstv"]
codec2-static = []
sstv-tx = ["astar-station/sstv-tx"]

[[test]]
name = "picture_ffi"
required-features = ["sstv-tx"]
TOML
    cat > "$t/justfile" <<'JUST'
# The sstv-tx feature is the bench's alone (a comment may name it).
xcframework:
    ./bindings/astar-station/build-xcframework.sh
    ./bindings/swift-serial/build-xcframework.sh

bench:
    cargo test -p astar-nodebench
    cargo run -p astar-nodebench --features astar-station/sstv-tx -- run

ci:
    cargo clippy --workspace --all-targets -- -D warnings
    cargo test --workspace --all-targets
    cargo test -p astar-station --features sstv-tx

ffi-example:
    cargo build --release -p astar-sys

server-release target="x86_64-unknown-linux-musl":
    cargo zigbuild --release -p astar-server --no-default-features --features release --target {{target}}

app *args:
    apps/macos/Tools/build.sh {{args}}

dmg:
    apps/macos/Tools/make-dmg.sh

dmg-intel:
    ASTAR_DMG_ARCH=x86_64 apps/macos/Tools/make-dmg.sh
JUST
    cat > "$t/bindings/astar-station/build-xcframework.sh" <<'SH'
#!/usr/bin/env bash
codec_features=(--features codec2-static)
# Picture sending (sstv-tx), in a comment.
if [ "${ASTAR_SSTV_TX:-1}" = "1" ]; then
  codec_features+=(--features sstv-tx)
fi
( cd "$REPO" && env "${dep_env[@]}" cargo build -p astar-sys "${codec_features[@]}" )
SH
    mkdir -p "$t/bindings/swift-serial" "$t/deploy" "$t/.github/workflows" "$t/apps/macos/Tools"
    printf '#!/usr/bin/env bash\ncargo build -p astar-serial-sys\n' \
      > "$t/bindings/swift-serial/build-xcframework.sh"
    printf '#!/usr/bin/env bash\n# never sstv-tx here\njust server-release "$TARGET"\n' > "$t/deploy/build.sh"
    printf '#!/usr/bin/env bash\nxcodebuild -scheme astar\n' > "$t/apps/macos/Tools/make-dmg.sh"
    printf '#!/usr/bin/env bash\nxcodebuild -scheme astar\n' > "$t/apps/macos/Tools/build.sh"
    cat > "$t/.gitlab-ci.yml" <<'YML'
rust:
  script:
    - cargo test --workspace --all-targets --locked

server:
  script:
    - cargo build --release -p astar-server --locked
YML
    cat > "$t/.github/workflows/ci.yml" <<'YML'
jobs:
  rust:
    steps:
      # sstv-tx is the bench's alone (a comment may name it).
      - run: cargo clippy --workspace --all-targets -- -D warnings
YML
    printf '[[package]]\nname = "sstv"\nversion = "0.3.1"\n' > "$t/Cargo.lock"
    echo 'fn main() {}' > "$t/crates/astar-sstv/src/lib.rs"
    echo "$t"
  }

  # expect pass|fail NAME TREE [TAG]: a failing case must print TAG, so it
  # cannot pass by breaking some other rule (or the TOML) by accident.
  expect() {
    local want="$1" name="$2" tree="$3" tag="${4:-}" got=0
    cases=$((cases + 1))
    SSTV_ROOT="$tree" "$here/guard-sstv.sh" > "$tree.out" 2>&1 || got=1
    if [ -n "${SSTV_SELFTEST_VERBOSE:-}" ]; then echo "== $name"; cat "$tree.out"; fi
    if [ "$want" = pass ] && [ "$got" -ne 0 ]; then
      echo "self-test FAIL: $name should pass:"; cat "$tree.out"; failures=$((failures + 1))
    elif [ "$want" = fail ] && [ "$got" -eq 0 ]; then
      echo "self-test FAIL: $name should fail"; failures=$((failures + 1))
    elif [ "$want" = fail ] && ! grep -qF -- "$tag" "$tree.out"; then
      echo "self-test FAIL: $name failed without $tag:"; cat "$tree.out"; failures=$((failures + 1))
    elif [ "$want" = fail ] && [ "$tag" != "[manifest]" ] && grep -qF "[manifest]" "$tree.out"; then
      echo "self-test FAIL: $name broke a manifest:"; cat "$tree.out"; failures=$((failures + 1))
    fi
  }

  # Replace line $2 of file $1 (matched exactly) with $3.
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

  # [published]
  t=$(clean)
  swap "$t/crates/astar-nodebench/Cargo.toml" 'sstv = { workspace = true, features = ["std", "encode"] }' 'sstv = "=0.3.1"'
  expect fail "the published crate as a dev-dependency" "$t" "[published]"
  t=$(clean)
  swap "$t/crates/astar-netrec/Cargo.toml" 'astar-sstv = { path = "../astar-sstv" }' 'astar-sstv = { path = "../astar-sstv" }
enc = { package = "sstv", version = "0.3", default-features = false }'
  expect fail "the published crate renamed" "$t" "[published]"
  t=$(clean)
  swap "$t/Cargo.toml" 'sstv = { path = "vendor/sstv", version = "0.3.1", default-features = false }' 'sstv = { version = "0.3.1", default-features = false }'
  expect fail "the published crate in workspace.dependencies" "$t" "[published]"
  t=$(clean)
  swap "$t/crates/astar-netrec/Cargo.toml" 'sstv = { path = "../../vendor/sstv",' 'sstv = { path = "../../elsewhere/sstv",'
  expect fail "a path that is not vendor/sstv" "$t" "[published]"
  t=$(clean)
  printf 'source = "registry+https://github.com/rust-lang/crates.io-index"\n' >> "$t/Cargo.lock"
  expect fail "a registry sstv in Cargo.lock" "$t" "[published]"

  # [licence]
  t=$(clean)
  swap "$t/vendor/sstv/Cargo.toml" 'license = "MIT"' 'license.workspace = true'
  expect fail "the fork's licence inherited" "$t" "[licence]"
  t=$(clean)
  swap "$t/vendor/sstv/Cargo.toml" 'license = "MIT"' 'license = "AGPL-3.0-only"'
  expect fail "the fork relicensed" "$t" "[licence]"
  t=$(clean)
  swap "$t/vendor/sstv/Cargo.toml" 'edition = "2024"' 'edition.workspace = true'
  expect fail "the fork's edition inherited" "$t" "[licence]"

  # [encode]
  t=$(clean)
  swap "$t/Cargo.toml" ', default-features = false }' ' }'
  expect fail "the workspace entry keeps default features" "$t" "[encode]"
  t=$(clean)
  swap "$t/crates/astar-netrec/Cargo.toml" 'astar-sstv = { path = "../astar-sstv" }' 'astar-sstv = { path = "../astar-sstv" }
sstv = { workspace = true, features = ["encode"] }'
  expect fail "another crate asking for encode" "$t" "[encode]"
  t=$(clean)
  swap "$t/crates/astar-netrec/Cargo.toml" 'astar-sstv = { path = "../astar-sstv" }' 'astar-sstv = { path = "../astar-sstv" }
sstv = { path = "../../vendor/sstv", version = "0.3.1" }'
  expect fail "another crate with the fork's default features" "$t" "[encode]"
  t=$(clean)
  swap "$t/crates/astar-netrec/Cargo.toml" 'astar-sstv = { path = "../astar-sstv" }' 'astar-sstv = { path = "../astar-sstv" }
sstv = { workspace = true, optional = true }'
  swap "$t/crates/astar-netrec/Cargo.toml" 'release = ["astar-station/m17"]' 'release = ["astar-station/m17", "sstv/encode"]'
  expect fail "a feature turning sstv/encode on" "$t" "[encode]"
  t=$(clean)
  swap "$t/crates/astar-station/Cargo.toml" 'sstv = { workspace = true, optional = true, features' 'sstv = { workspace = true, features'
  expect fail "astar-station's encoder not optional" "$t" "[encode]"
  t=$(clean)
  swap "$t/crates/astar-station/Cargo.toml" 'sstv = []' 'sstv = ["dep:sstv"]'
  expect fail "astar-station reaching the encoder from another feature" "$t" "[encode]"
  t=$(clean)
  swap "$t/crates/astar-netrec/Cargo.toml" 'astar-sstv = { path = "../astar-sstv" }' 'astar-sstv = { path = "../astar-sstv" }
sstv = { workspace = true }'
  expect pass "another crate decoding with the fork" "$t"
  t=$(clean)
  swap "$t/crates/astar-sstv/Cargo.toml" 'sstv = { workspace = true, features = ["std", "dejitter"] }' 'sstv = { workspace = true, features = ["std", "dejitter", "encode"] }'
  expect fail "astar-sstv's de-jitter dependency asking for encode" "$t" "[encode]"
  t=$(clean)
  swap "$t/crates/astar-sstv/Cargo.toml" 'sstv = { workspace = true, features = ["std", "dejitter"] }' 'sstv = { path = "../../vendor/sstv", version = "0.3.1", features = ["dejitter"] }'
  expect fail "astar-sstv's de-jitter dependency with default features" "$t" "[encode]"
  t=$(clean)
  swap "$t/crates/astar-sstv/Cargo.toml" 'sstv = { workspace = true, features = ["std", "dejitter"] }' 'sstv = { workspace = true, default-features = true, features = ["dejitter"] }'
  expect fail "astar-sstv's de-jitter dependency turning default features back on" "$t" "[encode]"

  # [sstv-tx]
  t=$(clean)
  swap "$t/crates/astar-station/Cargo.toml" 'default = ["m17"]' 'default = ["m17", "sstv-tx"]'
  expect fail "sstv-tx in astar-station's default" "$t" "[sstv-tx]"
  t=$(clean)
  swap "$t/crates/astar-station/Cargo.toml" 'm17 = []' 'm17 = ["sstv-tx"]'
  expect fail "sstv-tx reached from astar-station's default" "$t" "[sstv-tx]"
  t=$(clean)
  swap "$t/crates/astar-server/Cargo.toml" 'release = ["stream"]' 'release = ["stream", "astar-station/sstv-tx"]'
  expect fail "sstv-tx in astar-server's release" "$t" "[sstv-tx]"
  t=$(clean)
  swap "$t/crates/astar-netrec/Cargo.toml" 'features = ["sstv"] }' 'features = ["sstv", "sstv-tx"] }'
  expect fail "astar-netrec turning sstv-tx on" "$t" "[sstv-tx]"
  t=$(clean)
  swap "$t/justfile" '    ./bindings/astar-station/build-xcframework.sh' '    ASTAR_FEATURES=sstv-tx ./bindings/astar-station/build-xcframework.sh'
  expect fail "sstv-tx in the xcframework recipe" "$t" "[sstv-tx]"
  t=$(clean)
  swap "$t/bindings/astar-station/build-xcframework.sh" '--features codec2-static' '--features codec2-static,astar-station/sstv-tx'
  expect fail "sstv-tx in build-xcframework.sh" "$t" "[sstv-tx]"
  t=$(clean)
  swap "$t/crates/astar-sys/Cargo.toml" 'default = ["dstar", "sstv"]' 'default = ["dstar", "sstv", "sstv-tx"]'
  expect fail "sstv-tx in astar-sys's default" "$t" "[sstv-tx]"
  t=$(clean)
  swap "$t/crates/astar-sys/Cargo.toml" 'codec2-static = []' 'codec2-static = ["sstv-tx"]'
  expect fail "astar-sys reaching sstv-tx through another feature" "$t" "[sstv-tx]"
  t=$(clean)
  swap "$t/crates/astar-sys/Cargo.toml" '[[test]]' '[dev-dependencies]
astar-station = { path = "../astar-station", features = ["sstv-tx"] }

[[test]]'
  expect fail "astar-sys naming sstv-tx in a dev-dependency" "$t" "[sstv-tx]"
  t=$(clean)
  swap "$t/crates/astar-sys/Cargo.toml" 'required-features = ["sstv-tx"]' 'required-features = ["sstv-tx", "dstar"]'
  expect fail "an astar-sys test requiring more than sstv-tx" "$t" "[sstv-tx]"

  # [sstv-tx] in build-xcframework.sh: one line, inside the ASTAR_SSTV_TX check.
  xc=bindings/astar-station/build-xcframework.sh
  t=$(clean); cp "$here/../$xc" "$t/$xc"
  expect pass "the real build-xcframework.sh" "$t"
  t=$(clean)
  swap "$t/$xc" 'if [ "${ASTAR_SSTV_TX:-1}" = "1" ]; then
  codec_features+=(--features sstv-tx)
fi' 'codec_features+=(--features sstv-tx)'
  expect fail "build-xcframework.sh adding sstv-tx outside the ASTAR_SSTV_TX check" "$t" "[sstv-tx]"
  t=$(clean)
  swap "$t/$xc" '  codec_features+=(--features sstv-tx)
fi' '  :
fi
codec_features+=(--features sstv-tx)'
  expect fail "build-xcframework.sh adding sstv-tx after the ASTAR_SSTV_TX check" "$t" "[sstv-tx]"
  t=$(clean); swap "$t/$xc" 'ASTAR_SSTV_TX:-1' 'ASTAR_SSTV_TX:-0'
  expect fail "ASTAR_SSTV_TX defaulting to 0" "$t" "[sstv-tx]"
  t=$(clean); swap "$t/$xc" 'if [ "${ASTAR_SSTV_TX:-1}" = "1" ]' 'if [ "${ASTAR_SSTV_TX:-1}" != "2" ]'
  expect fail "ASTAR_SSTV_TX=0 not leaving the sender out" "$t" "[sstv-tx]"
  t=$(clean); swap "$t/$xc" 'codec_features=(--features codec2-static)' 'codec_features=(--features codec2-static)
ASTAR_SSTV_TX=1'
  expect fail "build-xcframework.sh setting ASTAR_SSTV_TX itself" "$t" "[sstv-tx]"
  t=$(clean); swap "$t/$xc" '  codec_features+=(--features sstv-tx)' '  codec_features+=(--features sstv-tx)
  codec_features+=(--features sstv-tx)'
  expect fail "build-xcframework.sh naming sstv-tx twice" "$t" "[sstv-tx]"
  t=$(clean); swap "$t/$xc" '  codec_features+=(--features sstv-tx)' '  :'
  expect fail "build-xcframework.sh without its sstv-tx line" "$t" "[sstv-tx]"

  # [sstv-tx]: astar-station may not offer the sender under another name.
  t=$(clean)
  swap "$t/crates/astar-station/Cargo.toml" 'sstv = []' 'sstv = []
pictures = ["sstv-tx"]'
  swap "$t/justfile" '--features release --target' '--features release,astar-station/pictures --target'
  expect fail "another astar-station feature turning sstv-tx on" "$t" "[sstv-tx]"

  # [shipped]: a recipe the guard reads by name cannot go missing.
  t=$(clean)
  swap "$t/justfile" 'server-release target=' 'server-dist target='
  swap "$t/justfile" 'cargo zigbuild --release -p astar-server' 'cargo zigbuild --release --workspace'
  expect fail "server-release renamed" "$t" "[shipped]"
  for name in xcframework app dmg dmg-intel; do
    t=$(clean)
    python3 -I -c 'import re, sys
path, name = sys.argv[1:]
text, n = re.subn(rf"(?m)^{name}(?=[ :])", "renamed", open(path).read())
assert n == 1, name
open(path, "w").write(text)' "$t/justfile" "$name"
    expect fail "the $name recipe renamed" "$t" "[shipped]"
  done
  t=$(clean); swap "$t/justfile" '    ASTAR_DMG_ARCH=x86_64 apps/macos/Tools/make-dmg.sh' '    # nothing here'
  expect fail "a shipped recipe with no lines" "$t" "[shipped]"
  t=$(clean); swap "$t/.gitlab-ci.yml" 'server:' 'node:'
  expect fail "the gitlab server job renamed" "$t" "[shipped]"
  for gone in justfile .gitlab-ci.yml "$xc" bindings/swift-serial/build-xcframework.sh \
    apps/macos/Tools/build.sh apps/macos/Tools/make-dmg.sh deploy/build.sh; do
    t=$(clean); rm "$t/$gone"
    expect fail "$gone missing" "$t" "[shipped]"
  done
  t=$(clean); printf '#!/usr/bin/env bash\n' > "$t/apps/macos/Tools/make-dmg.sh"
  expect fail "make-dmg.sh with nothing in it" "$t" "[shipped]"

  # [recipes]
  t=$(clean)
  swap "$t/justfile" '    ./bindings/astar-station/build-xcframework.sh' '    ASTAR_FEATURES=sstv-tx ./bindings/astar-station/build-xcframework.sh'
  expect fail "sstv-tx in the xcframework recipe, as a recipe line" "$t" "[recipes]"
  for tool in build.sh make-dmg.sh; do
    t=$(clean)
    swap "$t/apps/macos/Tools/$tool" 'xcodebuild -scheme astar' 'cargo build -p astar-sys --features sstv-tx'
    expect fail "sstv-tx in $tool" "$t" "[recipes]"
    t=$(clean)
    swap "$t/apps/macos/Tools/$tool" 'xcodebuild -scheme astar' 'cargo test -p astar-station --features sstv-tx'
    expect fail "astar-station's sstv-tx tests in $tool" "$t" "[recipes]"
  done
  t=$(clean)
  printf 'FROM rust\nRUN cargo build -p astar-nodebench --features astar-station/sstv-tx\n' > "$t/deploy/Containerfile.app"
  expect fail "the bench's line in a deploy file" "$t" "[recipes]"
  t=$(clean)
  swap "$t/justfile" 'cargo zigbuild --release -p astar-server' 'cargo zigbuild --release -p astar-server -p astar-nodebench --features astar-station/sstv-tx'
  expect fail "a shipped recipe naming astar-server and the bench with sstv-tx" "$t" "[recipes]"
  t=$(clean)
  swap "$t/justfile" '    cargo zigbuild' '    cargo run -p astar-nodebench --features astar-station/sstv-tx -- run
    cargo zigbuild'
  expect fail "the bench's own line in a shipped recipe" "$t" "[recipes]"
  t=$(clean)
  swap "$t/justfile" '    cargo zigbuild' '    cargo test -p astar-sys --features sstv-tx --target-dir target/picture-ffi
    cargo zigbuild'
  expect fail "astar-sys's picture tests in a shipped recipe" "$t" "[recipes]"
  # One bad line each, in a recipe that ships nothing.
  bad_line() { # NAME LINE
    t=$(clean)
    swap "$t/justfile" '    cargo build --release -p astar-sys' "    $2"
    expect fail "$1" "$t" "[recipes]"
  }
  good_line() { # NAME LINE
    t=$(clean)
    swap "$t/justfile" '    cargo build --release -p astar-sys' "    $2"
    expect pass "$1" "$t"
  }
  bad_line "the bench and astar-server in one run" 'cargo run -p astar-nodebench -p astar-server --features astar-station/sstv-tx'
  bad_line "a build chained after astar-station's tests" 'cargo test -p astar-station --features sstv-tx && cargo build -p astar-sys --features sstv-tx'
  bad_line "a build chained after the bench" 'cargo run -p astar-nodebench --features astar-station/sstv-tx; cargo build -p astar-sys --features sstv-tx'
  bad_line "astar-station's tests with another package" 'cargo test -p astar-station --package=astar-server --features sstv-tx'
  bad_line "astar-station's tests with a glued package" 'cargo test -p astar-station -pastar-server --features sstv-tx'
  bad_line "a build of astar-station with sstv-tx" 'cargo build -p astar-station --features sstv-tx'
  bad_line "a build of the bench and astar-station with sstv-tx" 'cargo build -p astar-nodebench -p astar-station --features astar-station/sstv-tx'
  bad_line "astar-station's tests with the whole workspace" 'cargo test -p astar-station --workspace --features sstv-tx'
  bad_line "astar-station's tests with a substitution" 'cargo test -p astar-station --features sstv-tx $(extra)'
  bad_line "the bench with just interpolation" 'cargo run -p astar-nodebench --features astar-station/sstv-tx {{args}}'
  bad_line "the bench with a line continuation" 'cargo run -p astar-nodebench --features astar-station/sstv-tx \'
  bad_line "the bench only mentioned" 'cargo build -p astar-cli --features astar-station/sstv-tx --example astar-nodebench'
  bad_line "sstv-tx after a quoted hash" 'echo "build # 1" && cargo build -p astar-sys --features sstv-tx'
  good_line "the bench's own tests" 'cargo test -p astar-nodebench --features astar-station/sstv-tx --release sstv -- --nocapture'
  good_line "the bench's and astar-station's tests together" 'cargo clippy -p astar-nodebench -p astar-station --all-targets --features astar-station/sstv-tx -- -D warnings'
  good_line "one of astar-station's own tests" 'cargo nextest run -p astar-station --features sstv-tx,echolink --test sstv_tx_echolink'
  for where in tools/x.sh ci/x.sh harness/nodebench/x.sh apps/gui/x.sh crates/astar-cli/x.py x.just tools/vendor/x.sh; do
    t=$(clean)
    mkdir -p "$t/$(dirname "$where")"
    printf 'cargo build -p astar-sys --features sstv-tx\n' > "$t/$where"
    expect fail "sstv-tx in $where" "$t" "[recipes]"
  done
  t=$(clean)
  mkdir -p "$t/tools"
  printf '#!/usr/bin/env bash\ncargo build -p astar-sys --features sstv-tx\n' > "$t/tools/send"
  expect fail "sstv-tx in a script with no file extension" "$t" "[recipes]"
  for where in .worktrees/other/x.sh target/x.sh vendor/sstv/x.sh; do
    t=$(clean)
    mkdir -p "$t/$(dirname "$where")"
    printf 'cargo build -p astar-sys --features sstv-tx\n' > "$t/$where"
    expect pass "sstv-tx in $where, which is not this tree's own" "$t"
  done
  t=$(clean)
  swap "$t/justfile" '    cargo build --release -p astar-sys' '    cargo build --release -p astar-sys --features astar-station/sstv-tx'
  expect fail "sstv-tx on another justfile recipe's command line" "$t" "[recipes]"
  t=$(clean)
  swap "$t/.gitlab-ci.yml" '    - cargo build --release -p astar-server --locked' '    - cargo build --release -p astar-server --locked --features astar-station/sstv-tx'
  expect fail "sstv-tx in .gitlab-ci.yml" "$t" "[recipes]"
  t=$(clean)
  swap "$t/.github/workflows/ci.yml" '      - run: cargo clippy' '      - run: cargo build -p astar-netrec --features astar-station/sstv-tx
      - run: cargo clippy'
  expect fail "sstv-tx in a GitHub workflow" "$t" "[recipes]"
  t=$(clean)
  swap "$t/deploy/build.sh" 'just server-release' 'ASTAR_FEATURES=sstv-tx just server-release'
  expect fail "sstv-tx in a deploy script" "$t" "[recipes]"
  t=$(clean)
  swap "$t/bindings/swift-serial/build-xcframework.sh" '-p astar-serial-sys' '-p astar-serial-sys --features astar-station/sstv-tx'
  expect fail "sstv-tx in a bindings script" "$t" "[recipes]"
  t=$(clean)
  mkdir -p "$t/scripts"
  printf '#!/usr/bin/env bash\ncargo run -p astar-cli --features astar-station/sstv-tx\n' > "$t/scripts/send.sh"
  expect fail "sstv-tx in a script under scripts/" "$t" "[recipes]"
  t=$(clean)
  swap "$t/deploy/build.sh" 'just server-release "$TARGET"' 'just server-release "$TARGET"  # not sstv-tx'
  expect pass "sstv-tx in a trailing comment" "$t"
  t=$(clean)
  swap "$t/justfile" '    cargo build --release -p astar-sys' '    cargo test -p astar-sys --features sstv-tx --target-dir target/picture-ffi'
  expect pass "astar-sys's own picture tests" "$t"
  t=$(clean)
  swap "$t/justfile" '    cargo build --release -p astar-sys' '    cargo test -p astar-sys --features sstv-tx --target-dir=target/picture-ffi picture -- --nocapture'
  expect pass "astar-sys's own picture tests with a filter and arguments" "$t"
  t=$(clean)
  swap "$t/justfile" '    cargo build --release -p astar-sys' '    cargo test -p astar-sys --features sstv-tx'
  expect fail "astar-sys's picture tests into the default target directory" "$t" "[recipes]"
  t=$(clean)
  swap "$t/justfile" '    cargo build --release -p astar-sys' '    cargo test -p astar-sys --features sstv-tx --target-dir target'
  expect fail "astar-sys's picture tests into another target directory" "$t" "[recipes]"
  t=$(clean)
  swap "$t/justfile" '    cargo build --release -p astar-sys' '    cargo test -p astar-sys --features sstv-tx --target-dir target/picture-ffi \
    --release'
  expect fail "astar-sys's picture tests with a line continuation" "$t" "[recipes]"
  t=$(clean)
  swap "$t/justfile" '    cargo build --release -p astar-sys' '    cargo test -p astar-sys --features sstv-tx --target-dir target/picture-ffi {{flags}}'
  expect fail "astar-sys's picture tests with just interpolation" "$t" "[recipes]"
  t=$(clean)
  swap "$t/justfile" '    cargo build --release -p astar-sys' '    cargo build -p astar-sys --features sstv-tx'
  expect fail "a build of astar-sys with sstv-tx" "$t" "[recipes]"
  t=$(clean)
  swap "$t/justfile" '    cargo build --release -p astar-sys' '    cargo test -p astar-sys -p astar-server --features sstv-tx'
  expect fail "astar-sys's picture tests with another package" "$t" "[recipes]"
  t=$(clean)
  swap "$t/justfile" '    cargo build --release -p astar-sys' '    cargo test --release -p astar-sys --features sstv-tx'
  expect fail "astar-sys's picture tests with another flag" "$t" "[recipes]"
  t=$(clean)
  swap "$t/justfile" '    cargo build --release -p astar-sys' '    cargo test -p astar-sys --features sstv-tx && cargo build -p astar-sys'
  expect fail "astar-sys's picture tests with a command chained on" "$t" "[recipes]"

  # [workspace]
  t=$(clean)
  swap "$t/justfile" 'cargo zigbuild --release -p astar-server' 'cargo zigbuild --release --workspace'
  expect fail "server-release building the workspace" "$t" "[workspace]"
  t=$(clean)
  swap "$t/justfile" '    ./bindings/swift-serial/build-xcframework.sh' '    ./bindings/swift-serial/build-xcframework.sh
    cargo build --all --release'
  expect fail "the xcframework recipe building the workspace" "$t" "[workspace]"
  t=$(clean)
  swap "$t/.gitlab-ci.yml" '    - cargo build --release -p astar-server --locked' '    - cargo build --release --workspace --locked'
  expect fail "the gitlab server job building the workspace" "$t" "[workspace]"
  t=$(clean)
  swap "$t/bindings/astar-station/build-xcframework.sh" 'cargo build -p astar-sys' 'cargo build --workspace'
  expect fail "build-xcframework.sh building the workspace" "$t" "[workspace]"
  t=$(clean)
  swap "$t/bindings/astar-station/build-xcframework.sh" 'codec_features=(--features codec2-static)' 'codec_features=("--workspace" --features codec2-static)'
  expect fail "build-xcframework.sh's feature array with --workspace" "$t" "[workspace]"
  t=$(clean)
  swap "$t/bindings/astar-station/build-xcframework.sh" 'codec_features=(--features codec2-static)' 'codec_features=(--all --features codec2-static)'
  expect fail "build-xcframework.sh's feature array with --all" "$t" "[workspace]"
  t=$(clean)
  swap "$t/apps/macos/Tools/make-dmg.sh" 'xcodebuild -scheme astar' 'cargo build --workspace --release'
  expect fail "make-dmg.sh building the workspace" "$t" "[workspace]"
  t=$(clean)
  swap "$t/deploy/build.sh" 'just server-release "$TARGET"' 'cargo build --workspace --release'
  expect fail "a deploy script building the workspace" "$t" "[workspace]"
  t=$(clean)
  swap "$t/justfile" '    cargo build --release -p astar-sys' '    cargo build --release --workspace'
  expect pass "a recipe that ships nothing building the workspace" "$t"

  t=$(clean)
  swap "$t/bindings/astar-station/build-xcframework.sh" 'codec_features=(--features codec2-static)' 'codec_features=(--features codec2-static)
codec_features+=(--features sstv-tx)'
  expect fail "build-xcframework.sh adding sstv-tx to its feature array" "$t" "[sstv-tx]"
  t=$(clean)
  swap "$t/bindings/astar-station/build-xcframework.sh" 'codec_features=(--features codec2-static)' 'codec_features=(--features astar-station/sstv-tx)'
  expect fail "build-xcframework.sh's feature array naming astar-station/sstv-tx" "$t" "[recipes]"

  # [all-features]
  t=$(clean)
  swap "$t/bindings/astar-station/build-xcframework.sh" 'codec_features=(--features codec2-static)' 'codec_features=(--all-features)'
  expect fail "build-xcframework.sh's feature array with --all-features" "$t" "[all-features]"
  t=$(clean)
  swap "$t/bindings/astar-station/build-xcframework.sh" 'codec_features=(--features codec2-static)' 'codec_features=("--all-features")'
  expect fail "build-xcframework.sh's feature array with a quoted --all-features" "$t" "[all-features]"
  t=$(clean)
  swap "$t/bindings/astar-station/build-xcframework.sh" 'codec_features=(--features codec2-static)' 'codec_features=(--features codec2-static)  # never --all-features'
  expect pass "--all-features in a comment" "$t"
  t=$(clean)
  swap "$t/justfile" 'cargo zigbuild --release -p astar-server --no-default-features --features release' 'cargo zigbuild --release -p astar-server --all-features'
  expect fail "server-release with --all-features" "$t" "[all-features]"
  t=$(clean)
  swap "$t/justfile" '    cargo clippy --workspace --all-targets -- -D warnings' '    cargo clippy -p astar-sys --all-targets --all-features -- -D warnings'
  expect pass "a lint run with --all-features" "$t"

  t=$(clean)
  swap "$t/justfile" '    cargo build --release -p astar-sys' '    cargo build --release -p astar-sys -p astar-nodebench --all-features'
  expect fail "--all-features with two packages in a recipe that ships nothing" "$t" "[all-features]"
  t=$(clean)
  swap "$t/justfile" '    cargo build --release -p astar-sys' '    cargo build --release --all-features -p astar-sys \
        --package=astar-nodebench'
  expect fail "--all-features with two packages over two lines" "$t" "[all-features]"
  t=$(clean)
  mkdir -p "$t/ci"
  printf 'cargo clippy -p a --all-features; cargo clippy -p b --all-features\n' > "$t/ci/lint.sh"
  expect pass "two commands with --all-features and one package each" "$t"

  sys_all() { # pass|fail NAME LINE, in a recipe that ships nothing
    t=$(clean)
    swap "$t/justfile" '    cargo build --release -p astar-sys' "    $3"
    expect "$1" "$2" "$t" "[all-features]"
  }
  sys_all fail "a build of astar-sys with --all-features" 'cargo build -p astar-sys --all-features'
  sys_all fail "astar-sys's tests with --all-features" 'cargo test -p astar-sys --all-features'
  sys_all fail "a build of astar-sys by its manifest with --all-features" 'cargo build --manifest-path crates/astar-sys/Cargo.toml --all-features'
  sys_all fail "a build of a package held in a variable with --all-features" 'cargo build -p "$crate" --all-features'
  sys_all fail "a build of astar-sys that mentions clippy" 'cargo build -p astar-sys --all-features --example clippy'
  sys_all fail "astar-sys with --all-features into another target directory" 'cargo test -p astar-sys --all-features --target-dir target'
  sys_all fail "astar-sys with the target directory given to the program" 'cargo test -p astar-sys --all-features -- --target-dir target/picture-ffi'
  sys_all pass "clippy on astar-sys with --all-features" 'cargo clippy -p astar-sys --all-targets --all-features -- -D warnings'
  sys_all pass "cargo check on astar-sys with --all-features" 'cargo +stable check -p astar-sys --all-features'
  sys_all pass "the feature matrix's clippy helper" 'add "all-features $crate" "$(clippy -p "$crate" --all-features)"'
  sys_all pass "astar-sys's tests with --all-features in their own target directory" 'cargo test -p astar-sys --all-features --target-dir target/picture-ffi'
  sys_all pass "another crate's tests with --all-features" 'cargo test -p astar-http --all-features'

  # [package]
  package_line() { # NAME COMMAND, in place of server-release's cargo line
    t=$(clean)
    swap "$t/justfile" 'cargo zigbuild --release -p astar-server --no-default-features --features release --target {{target}}' "$2"
    expect fail "$1" "$t" "[package]"
  }
  package_line "server-release naming no package" 'cargo build --release'
  package_line "server-release building two things, one with no package" 'cargo build -p astar-server && cargo build --release'
  package_line "server-release with a -p that is the program's" 'cargo run --release -- -p astar-server'
  package_line "server-release building the bench alongside" 'cargo zigbuild --release -p astar-server -p astar-nodebench'
  package_line "server-release with a package pattern" "cargo zigbuild --release -p 'astar-*'"
  t=$(clean)
  swap "$t/apps/macos/Tools/make-dmg.sh" 'xcodebuild -scheme astar' 'cargo build --release'
  expect fail "make-dmg.sh naming no package" "$t" "[package]"
  t=$(clean)
  swap "$t/.gitlab-ci.yml" 'cargo build --release -p astar-server --locked' 'cargo build --release --locked'
  expect fail "the gitlab server job naming no package" "$t" "[package]"
  t=$(clean)
  swap "$t/justfile" 'dmg-intel:
' 'dmg-intel:
    cargo build --release
'
  expect fail "dmg-intel naming no package" "$t" "[package]"
  t=$(clean)
  swap "$t/$xc" 'cargo build -p astar-sys' 'cargo build -p astar-sys -p astar-server'
  expect fail "build-xcframework.sh building another package with the sender's features" "$t" "[package]"
  t=$(clean)
  swap "$t/$xc" 'cargo build -p astar-sys' 'cargo build -p astar-cli'
  expect fail "build-xcframework.sh handing its features to another package" "$t" "[package]"
  t=$(clean)
  swap "$t/justfile" 'cargo zigbuild --release -p astar-server' 'cargo zigbuild --release \
        --package=astar-server'
  expect pass "a shipped package named on the next line" "$t"
  good_line "a recipe that ships nothing naming no package" 'cargo build --release'

  # [alias]
  alias_case() { # pass|fail NAME FILE TEXT
    t=$(clean)
    mkdir -p "$t/$(dirname "$3")"
    printf '%s\n' "$4" > "$t/$3"
    expect "$1" "$2" "$t" "[alias]"
  }
  alias_case fail "a cargo alias naming sstv-tx" .cargo/config.toml '[alias]
send = "build -p astar-sys --features sstv-tx"'
  alias_case fail "a cargo alias with --all-features, as a list" .cargo/config '[alias]
every = ["build", "-p", "astar-sys", "--all-features"]'
  alias_case fail "a cargo alias with --workspace, in a crate's folder" crates/astar-server/.cargo/config.toml '[alias]
b = "build --workspace"'
  alias_case fail "compiler flags naming sstv-tx" .cargo/config.toml '[build]
rustflags = ["--cfg", "feature=\"sstv-tx\""]'
  alias_case pass "a harmless cargo alias" .cargo/config.toml '[alias]
t = "test -p astar-station --all-targets"'

  # [no-sender]
  for pair in \
    "bindings/python/astarstation.py:lib.iax_station_picture_send" \
    "crates/astar-server/src/main.rs:station.send_picture(p)" \
    "crates/astar-netrec/src/main.rs:station.prepare_picture(p)" \
    "crates/astar-cli/src/main.rs:station.set_picture_sending_allowed(true)" \
    "crates/astar-cli/README.txt:send_picture" \
    "apps/gui/src/main.rs:station.send_picture(p)"; do
    t=$(clean)
    mkdir -p "$t/$(dirname "${pair%%:*}")"
    printf '%s\n' "${pair#*:}" > "$t/${pair%%:*}"
    expect fail "${pair#*:} in ${pair%%:*}" "$t" "[no-sender]"
  done
  t=$(clean)
  mkdir -p "$t/crates/astar-sys/src"
  echo 'fn f() { station.send_picture(p); }' > "$t/crates/astar-sys/src/ffi.rs"
  expect pass "astar-sys calling send_picture" "$t"

  # [leaf]
  t=$(clean)
  swap "$t/crates/astar-sstv/Cargo.toml" 'slowrx = { workspace = true }' 'slowrx = { workspace = true }
astar-station = { path = "../astar-station" }'
  expect fail "astar-sstv depending on astar-station" "$t" "[leaf]"
  t=$(clean)
  printf '\n[target.'"'"'cfg(unix)'"'"'.dependencies]\nastar-ptt = { path = "../astar-ptt" }\n' >> "$t/crates/astar-sstv/Cargo.toml"
  expect fail "astar-sstv depending on astar-ptt for one target" "$t" "[leaf]"
  t=$(clean)
  swap "$t/crates/astar-sstv/Cargo.toml" 'slowrx = { workspace = true }' 'slowrx = { workspace = true }
keyer = { package = "astar-ptt", path = "../astar-ptt" }'
  expect fail "astar-sstv depending on a renamed astar-ptt" "$t" "[leaf]"

  # [headerless]
  t=$(clean)
  echo "fn f(d: &mut D) { d.set_forced_mode(None); }" >> "$t/crates/astar-sstv/src/lib.rs"
  expect fail "set_forced_mode called" "$t" "[headerless]"
  t=$(clean)
  mkdir -p "$t/crates/astar-station/src"
  echo "// d.set_fallback_mode(Some(m))" > "$t/crates/astar-station/src/sstv.rs"
  expect fail "set_fallback_mode under another crate" "$t" "[headerless]"

  # [manifest]
  t=$(clean)
  printf '\n[dependencies]\nsstv = "=0.3.1"\n' >> "$t/crates/astar-netrec/Cargo.toml"
  expect fail "a manifest that does not parse" "$t" "[manifest]"

  if [ "$failures" -ne 0 ]; then
    echo "FAIL: sstv guard self-test ($failures)"
    exit 1
  fi
  echo "sstv guard self-test: ok ($cases cases)"
  exit 0
fi

root="${SSTV_ROOT:-$(cd "$here/.." && pwd)}"
cd "$root"
fail=0

# The manifest rules, read with a real TOML parser.
if ! python3 -I - "$root" <<'PY'
import os
import re
import sys
import tomllib

root = os.path.realpath(sys.argv[1])
fork = os.path.join(root, "vendor", "sstv")
problems = []


def bad(tag, where, what):
    problems.append(f"FAIL {tag} {os.path.relpath(where, root)}: {what}")


manifests = []
for dirpath, dirnames, filenames in os.walk(root):
    dirnames[:] = sorted(
        d for d in dirnames if d not in {"target", ".worktrees", ".git", "node_modules", ".build"}
    )
    if "Cargo.toml" in filenames:
        manifests.append(os.path.join(dirpath, "Cargo.toml"))

parsed = {}
for m in manifests:
    try:
        with open(m, "rb") as f:
            parsed[m] = tomllib.load(f)
    except (tomllib.TOMLDecodeError, UnicodeDecodeError) as e:
        bad("[manifest]", m, f"cannot be parsed, so it cannot be checked: {e}")


def dep_tables(doc):
    """(kind, table) for every dependency table: kind is normal, build or dev."""
    out = []
    for kind, key in (("normal", "dependencies"), ("build", "build-dependencies"),
                      ("dev", "dev-dependencies"), ("dev", "dev_dependencies"),
                      ("build", "build_dependencies")):
        if isinstance(doc.get(key), dict):
            out.append((kind, doc[key]))
    for target in (doc.get("target") or {}).values():
        if isinstance(target, dict):
            out.extend(dep_tables(target))
    return out


def is_sstv(name, spec):
    return name == "sstv" or (isinstance(spec, dict) and spec.get("package") == "sstv")


def flag(spec, key, default):
    if not isinstance(spec, dict):
        return default
    return spec.get(key, spec.get(key.replace("-", "_"), default))


root_manifest = os.path.join(root, "Cargo.toml")
ws_deps = ((parsed.get(root_manifest) or {}).get("workspace") or {}).get("dependencies") or {}
ws_entry = next((spec for name, spec in ws_deps.items() if is_sstv(name, spec)), None)


def points_at_fork(manifest, spec):
    if not isinstance(spec, dict) or "path" not in spec:
        return False
    target = os.path.realpath(os.path.join(os.path.dirname(manifest), spec["path"]))
    return target == fork and not any(k in spec for k in ("git", "registry"))


# [published] and [encode] on the workspace entry.
for name, spec in ws_deps.items():
    if is_sstv(name, spec):
        if not points_at_fork(root_manifest, spec):
            bad("[published]", root_manifest,
                f"workspace dependency {name!r} must be a path to vendor/sstv")
        if flag(spec, "default-features", True):
            bad("[encode]", root_manifest,
                "the workspace entry for the fork must set default-features = false")
        if {"encode", "default"} & set(flag(spec, "features", [])):
            bad("[encode]", root_manifest, "the workspace entry may not ask for encode")

station = os.path.join(root, "crates", "astar-station", "Cargo.toml")
bench = os.path.join(root, "crates", "astar-nodebench", "Cargo.toml")

for m, doc in parsed.items():
    sstv_keys = set()
    for kind, table in dep_tables(doc):
        for name, spec in table.items():
            if not is_sstv(name, spec):
                continue
            sstv_keys.add(name)
            inherited = flag(spec, "workspace", False) is True
            # [published]
            if inherited:
                if ws_entry is None:
                    bad("[published]", m, f"{name!r} inherits a workspace entry that does not exist")
            elif not points_at_fork(m, spec):
                bad("[published]", m, f"{name!r} must be a path to vendor/sstv or workspace = true")
            if kind == "dev":
                continue
            # [encode]
            features = set(flag(spec, "features", []))
            if inherited and isinstance(ws_entry, dict):
                features |= set(flag(ws_entry, "features", []))
                defaults = flag(ws_entry, "default-features", True) or flag(spec, "default-features", False) is True
            else:
                defaults = flag(spec, "default-features", True)
            if m == station and kind == "normal":
                if flag(spec, "optional", False) is not True:
                    bad("[encode]", m, "astar-station's encoder dependency must be optional")
                continue
            if defaults or {"encode", "default"} & features:
                bad("[encode]", m,
                    f"{name!r} may not ask for the encoder: set default-features = false "
                    "and leave out encode (only astar-station's sstv-tx and dev-dependencies may)")
    features = doc.get("features") or {}
    for fname, values in features.items():
        for v in values if isinstance(values, list) else []:
            # [encode]: no feature turns the fork's encoder on.
            for key in sstv_keys:
                if re.fullmatch(rf"{re.escape(key)}\??/(encode|default)", v):
                    bad("[encode]", m, f"feature {fname!r} turns {v!r} on")
            # [encode]: in astar-station only `sstv-tx` reaches the dependency.
            if m == station and fname != "sstv-tx" and any(
                v == f"dep:{k}" or v.startswith((f"{k}/", f"{k}?/")) for k in sstv_keys
            ):
                bad("[encode]", m, f"only sstv-tx may reach the encoder, not {fname!r}")

# [licence]
fork_manifest = os.path.join(fork, "Cargo.toml")
pkg = (parsed.get(fork_manifest) or {}).get("package")
if pkg is None:
    if fork_manifest not in [p.split(": ")[0] for p in problems]:
        bad("[licence]", fork_manifest, "missing, so its licence cannot be checked")
else:
    if pkg.get("license") != "MIT":
        bad("[licence]", fork_manifest, 'must hard-code license = "MIT"')
    for key in ("version", "edition", "repository"):
        if not isinstance(pkg.get(key), str):
            bad("[licence]", fork_manifest, f"must hard-code {key}, never .workspace = true")

# [published]: Cargo.lock has the fork only, never a registry copy.
lock = os.path.join(root, "Cargo.lock")
if os.path.exists(lock):
    with open(lock, "rb") as f:
        try:
            packages = tomllib.load(f).get("package", [])
        except tomllib.TOMLDecodeError as e:
            packages = []
            bad("[manifest]", lock, f"cannot be parsed: {e}")
    for p in packages:
        if p.get("name") == "sstv" and "source" in p:
            bad("[published]", lock, f"locks a published sstv ({p['source']})")

# [sstv-tx]: never a default, and named only by astar-station and the bench.
if station in parsed:
    feats = parsed[station].get("features") or {}
    seen, todo = set(), list(feats.get("default", []))
    while todo:
        f = todo.pop()
        if f in seen:
            continue
        seen.add(f)
        if f == "sstv-tx":
            bad("[sstv-tx]", station, "sstv-tx is reachable from the default features")
            break
        todo.extend(feats.get(f, []))


def names_sstv_tx(node):
    if isinstance(node, str):
        return "sstv-tx" in node
    if isinstance(node, list):
        return any(names_sstv_tx(x) for x in node)
    if isinstance(node, dict):
        return any(names_sstv_tx(k) or names_sstv_tx(v) for k, v in node.items())
    return False


# No second name for it inside astar-station, whose manifest is not read below.
for name, values in ((parsed.get(station) or {}).get("features") or {}).items():
    if name != "sstv-tx" and names_sstv_tx(values):
        bad("[sstv-tx]", station, f"feature {name!r} turns sstv-tx on; only its own name may")

sys_manifest = os.path.join(root, "crates", "astar-sys", "Cargo.toml")


def without_sys_declaration(doc):
    """astar-sys's manifest less the two mentions it may make: its own
    non-default `sstv-tx = ["astar-station/sstv-tx"]`, and a `[[test]]`
    requiring exactly that feature."""
    doc = dict(doc)
    feats = dict(doc.get("features") or {})
    if feats.get("sstv-tx") == ["astar-station/sstv-tx"]:
        del feats["sstv-tx"]
    doc["features"] = feats
    tests = doc.get("test")
    if isinstance(tests, list):
        doc["test"] = [
            {k: v for k, v in t.items() if not (k == "required-features" and v == ["sstv-tx"])}
            if isinstance(t, dict) else t
            for t in tests
        ]
    return doc


for m, doc in parsed.items():
    if m in (station, bench):
        continue
    rest = {k: v for k, v in doc.items() if k != "package"}
    if m == sys_manifest:
        rest = without_sys_declaration(rest)
    if names_sstv_tx(rest):
        bad("[sstv-tx]", m, "names sstv-tx; astar-nodebench's is the only manifest that may turn it on "
            "(astar-sys may only declare its own non-default sstv-tx)")

justfile = os.path.join(root, "justfile")
if os.path.exists(justfile):
    recipe, inside = [], False
    for line in open(justfile, encoding="utf-8"):
        if re.match(r"^xcframework\s*:", line):
            inside = True
            continue
        if inside:
            if line.strip() and not line[0].isspace():
                break
            recipe.append(line)
    if any("sstv-tx" in l for l in recipe):
        bad("[sstv-tx]", justfile, "the xcframework recipe names sstv-tx")


# What the recipes ask cargo for: [sstv-tx] in the xcframework script,
# [recipes], [workspace], [package] and [all-features].
def is_recipe(path):
    base = os.path.basename(path).lower()
    if base in ("justfile", ".justfile") or re.match(r"(gnu)?makefile|containerfile|dockerfile", base):
        return True
    if os.path.splitext(base)[1] in (".sh", ".bash", ".zsh", ".fish", ".yml", ".yaml", ".py", ".just",
                                     ".mk", ".ps1", ".bat", ".cmd", ".containerfile", ".dockerfile"):
        return True
    try:
        with open(path, "rb") as f:
            return f.read(2) == b"#!"
    except OSError:
        return False


def without_comment(text):
    """`text` up to its `#` comment. A `#` inside quotes starts no comment."""
    quote, i = None, 0
    while i < len(text):
        c = text[i]
        if c == "\\" and quote != "'":
            i += 2
            continue
        if quote:
            if c == quote:
                quote = None
        elif c in "'\"":
            quote = c
        elif c == "#" and (i == 0 or text[i - 1].isspace()):
            return text[:i].rstrip()
        i += 1
    return text


def code_lines(path):
    """(number, text) for each line of a recipe with its `#` comment removed."""
    out = []
    with open(path, encoding="utf-8", errors="replace") as f:
        for i, line in enumerate(f, 1):
            text = line.rstrip("\n")
            if text.lstrip().startswith("#"):
                continue
            out.append((i, without_comment(text)))
    return out


def joined(lines):
    """The same lines with each `\\` continuation joined onto its first line."""
    out, open_ = [], False
    for i, text in lines:
        if open_:
            out[-1] = (out[-1][0], out[-1][1] + " " + text.strip())
        else:
            out.append((i, text))
        open_ = out[-1][1].endswith("\\")
        if open_:
            out[-1] = (out[-1][0], out[-1][1][:-1])
    return out


def block(path, header):
    """The (number, text) lines of a justfile recipe or a top-level YAML job,
    its header included (a just recipe's dependencies are on it)."""
    lines, inside = [], False
    if not os.path.exists(path):
        return lines
    for i, text in code_lines(path):
        if re.match(rf"^@?{re.escape(header)}(\s[^:]*)?:", text):
            inside = True
            lines.append((i, text))
            continue
        if inside:
            if text.strip() and not text[0].isspace():
                break
            lines.append((i, text))
    return lines


# Every recipe and cargo config file in the tree. The folders skipped by name
# at any depth hold build output; the ones skipped only at the top hold git's
# own files, other checkouts, the bench's run output and vendored code.
SKIP_ANYWHERE = {"target", ".build", "build", "node_modules"}
SKIP_AT_TOP = {os.path.join(root, *p) for p in (
    (".git",), (".worktrees",), (".claude", "worktrees"), (".nodebench",), ("vendor",))}
this_guard = os.path.join(root, "ci", "guard-sstv.sh")
recipes, cargo_configs = [], []
for dirpath, dirnames, filenames in os.walk(root):
    dirnames[:] = sorted(
        d for d in dirnames
        if d not in SKIP_ANYWHERE and not d.endswith(".xcframework")
        and os.path.join(dirpath, d) not in SKIP_AT_TOP
    )
    for name in sorted(filenames):
        path = os.path.join(dirpath, name)
        if os.path.basename(dirpath) == ".cargo" and name in ("config", "config.toml"):
            cargo_configs.append(path)
        if path != this_guard and is_recipe(path):
            recipes.append(path)

# The recipes that feed a shipped artifact: (path, what it is, its lines).
app_script = os.path.join(root, "bindings", "astar-station", "build-xcframework.sh")
shipped = [(justfile, name, block(justfile, name))
           for name in ("xcframework", "server-release", "app", "dmg", "dmg-intel")]
gitlab = os.path.join(root, ".gitlab-ci.yml")
shipped.append((gitlab, "server", block(gitlab, "server")))
shipped_files = [app_script] + [os.path.join(root, *p) for p in (
    ("bindings", "swift-serial", "build-xcframework.sh"),
    ("apps", "macos", "Tools", "build.sh"),
    ("apps", "macos", "Tools", "make-dmg.sh"),
)]
deploy = os.path.join(root, "deploy")
deploy_files = [p for p in recipes if p.startswith(deploy + os.sep)]

# [shipped]: one that is missing or empty fails here, since the rules below
# would find nothing wrong with it. A block's first line is its header.
for path, name, lines in shipped:
    if not any(text.strip() for _, text in lines[1:]):
        bad("[shipped]", path, f"{name!r} is missing or empty, so what it ships cannot be checked")
for path in shipped_files:
    if not os.path.exists(path) or not any(text.strip() for _, text in code_lines(path)):
        bad("[shipped]", path, "is missing or empty, so what it ships cannot be checked")
if not deploy_files:
    bad("[shipped]", deploy, "has no recipe files, so what it ships cannot be checked")

shipped += [(p, os.path.basename(p), code_lines(p))
            for p in shipped_files + deploy_files if os.path.exists(p)]
shipped_lines = {(path, i) for path, _, lines in shipped for i, _ in lines}

# [sstv-tx]: the app's engine carries the sender through one line, inside the
# check that lets ASTAR_SSTV_TX=0 leave it out.
APP_CHECK = 'if [ "${ASTAR_SSTV_TX:-1}" = "1" ]; then'
APP_LINE = "codec_features+=(--features sstv-tx)"
app_allowed = None
if os.path.exists(app_script):
    code = [(i, t.strip()) for i, t in code_lines(app_script) if t.strip()]
    naming = [n for n, (_, t) in enumerate(code) if "sstv-tx" in t]
    checks = [n for n, (_, t) in enumerate(code) if "ASTAR_SSTV_TX" in t]
    if (len(naming) == 1 and checks == [naming[0] - 1]
            and [t for _, t in code[checks[0]:checks[0] + 3]] == [APP_CHECK, APP_LINE, "fi"]):
        app_allowed = (app_script, code[naming[0]][0])
    else:
        bad("[sstv-tx]", app_script,
            f"must name sstv-tx in exactly one line of code, `{APP_LINE}`, alone inside "
            f"`{APP_CHECK}`, and mention ASTAR_SSTV_TX in no other")


def lone_cargo_command(text):
    """The words of a line that is one plain cargo command, without `cargo`,
    a `+toolchain` and everything from `--` on; None for any other line."""
    t = re.sub(r"^\s*(?:-\s+)?(?:run:\s*)?@?", "", text).strip()
    # No chaining or substitution, no line continuation (the next line would
    # go unchecked), and no just `{{...}}` interpolation.
    if re.search(r"[;&|`$()<>\\{}]", t):
        return None
    toks = t.split()
    if toks[:1] != ["cargo"]:
        return None
    toks = toks[1:]
    if toks and toks[0].startswith("+"):
        toks = toks[1:]
    if "--" in toks:
        toks = toks[: toks.index("--")]
    return toks


def read_flags(toks, with_value, plain=()):
    """{flag: [values]} for a cargo command's words, or None when one is a
    flag the caller does not list. `with_value` maps each spelling of a flag
    that takes a value to the name to file it under."""
    values = {name: [] for name in with_value.values()}
    i = 0
    while i < len(toks):
        tok = toks[i]
        if tok in with_value:
            if i + 1 >= len(toks):
                return None
            values[with_value[tok]].append(toks[i + 1])
            i += 2
            continue
        key, eq, value = tok.partition("=")
        if eq and key in with_value:
            values[with_value[key]].append(value)
        elif tok.startswith("-") and tok not in plain:
            return None
        i += 1
    return values


PACKAGE_FLAGS = {"-p": "-p", "--package": "-p", "-F": "--features", "--features": "--features",
                 "--target-dir": "--target-dir"}


def sys_picture_tests(text):
    """True only for `cargo test -p astar-sys --features sstv-tx --target-dir
    target/picture-ffi`, with optional test-name filters and `--` arguments,
    alone on its line."""
    toks = lone_cargo_command(text)
    if not toks or toks[0] != "test":
        return False
    return read_flags(toks[1:], PACKAGE_FLAGS) == {
        "-p": ["astar-sys"], "--features": ["sstv-tx"], "--target-dir": ["target/picture-ffi"]}


def bench_or_station_tests(text):
    """True for a lone cargo command whose every package is the bench, or a
    test or lint run whose every package is astar-station or the bench."""
    toks = lone_cargo_command(text)
    if not toks or any(c in t for t in toks for c in "'\""):
        return False
    verb, rest = toks[0], toks[1:]
    if toks[:2] == ["nextest", "run"]:
        verb, rest = "nextest run", toks[2:]
    flags = read_flags(
        rest,
        {**PACKAGE_FLAGS, "--target": "--target", "--test": "--test", "--bin": "--bin",
         "--example": "--example", "--profile": "--profile", "-j": "-j", "--jobs": "-j"},
        {"--release", "-r", "-q", "--quiet", "-v", "--verbose", "--locked", "--offline", "--frozen",
         "--all-targets", "--lib", "--bins", "--tests", "--no-run", "--no-default-features"},
    )
    if flags is None or not flags["-p"]:
        return False
    tests = {"test", "clippy", "nextest run"}
    if set(flags["-p"]) == {"astar-nodebench"}:
        return verb in tests | {"run", "build", "check"}
    return set(flags["-p"]) <= {"astar-nodebench", "astar-station"} and verb in tests


# [recipes]
for path in recipes:
    for i, text in code_lines(path):
        if "sstv-tx" not in text or (path, i) == app_allowed:
            continue
        if (path, i) in shipped_lines:
            bad("[recipes]", path,
                f"line {i} names sstv-tx in a recipe that feeds a shipped artifact: {text.strip()}")
        elif not bench_or_station_tests(text) and not sys_picture_tests(text):
            bad("[recipes]", path,
                f"line {i} names sstv-tx; only the bench, astar-station's own tests and the picture "
                f"C interface's tests may, each alone on its line: {text.strip()}")

WORKSPACE = re.compile(r"(?<![\w-])--(workspace|all)(?![\w-])")
ALL_FEATURES = re.compile(r"(?<![\w-])--all-features(?![\w-])")
PACKAGE = re.compile(r"(?<![\w-])(?:--package(?![\w-])|-p)[=\s\"']*([^\s\"')]*)")
PLAIN_PACKAGE = re.compile(r"[A-Za-z0-9_-]+")
# A cargo command, or ci/vocals-overlay.sh, which passes its words to cargo.
CARGO = re.compile(r"""(?:^|[\s"'/@=])(?:cargo|\$\{?CARGO\}?|vocals-overlay\.sh)["']?(\s.*|$)""")
BUILDS_NOTHING = {"fmt", "tree", "metadata", "fetch", "clean", "version", "help", "install"}


def commands(text):
    """The commands chained on one line."""
    return re.split(r"&&|\|\||[;|&()`]", text)


def packages(command):
    """The packages a command names, without the program's own arguments."""
    return PACKAGE.findall(re.split(r"\s--(?=\s|$)", command, maxsplit=1)[0])


def builds(command):
    """True when the command runs cargo on something it would compile."""
    m = CARGO.search(command)
    if not m:
        return False
    words = [w for w in m.group(1).split() if not w.startswith(("-", "+", ">", "<", "2>"))]
    return bool(words) and words[0] not in BUILDS_NOTHING


# [workspace], [all-features] and [package] in the shipped recipes.
for path, name, lines in shipped:
    for i, text in lines:
        if WORKSPACE.search(text):
            bad("[workspace]", path,
                f"line {i}: {name!r} feeds a shipped artifact and may not build the whole workspace")
        if ALL_FEATURES.search(text):
            bad("[all-features]", path,
                f"line {i}: {name!r} feeds a shipped artifact and may not use --all-features, "
                "which turns sstv-tx on")
    for i, text in joined(lines):
        for command in commands(text):
            named = packages(command)
            if path == app_script and (builds(command) or "{codec_features" in command):
                if named != ["astar-sys"]:
                    bad("[package]", path,
                        f"line {i}: this script's feature list carries the picture sender, so it "
                        f"builds astar-sys and nothing else: {command.strip()}")
            elif builds(command) and (
                not named or any(not PLAIN_PACKAGE.fullmatch(p) or p == "astar-nodebench" for p in named)
            ):
                bad("[package]", path,
                    f"line {i}: {name!r} feeds a shipped artifact, so cargo must be given each package "
                    f"by name (-p), and never the bench: {command.strip()}")

def leaves_no_sender(command):
    """True for a command that puts no astar-sys library where anything looks
    for one: a clippy or check run (ci/feature-matrix.sh has a shell function
    named clippy), or a build in the picture tests' own target directory."""
    own = re.split(r"\s--(?=\s|$)", command, maxsplit=1)[0]
    cargo = CARGO.search(own)
    if cargo:
        lint = re.match(r"\s+(?:\+\S+\s+)?(?:clippy|check)\s", cargo.group(1))
    else:
        lint = re.match(r"\s*clippy\s", own)
    return bool(lint) or re.findall(r"\s--target-dir[=\s]+(\S+)", own) == ["target/picture-ffi"]


# [all-features] everywhere else: one package at a time, and no astar-sys
# library that can send.
for path in recipes:
    for i, text in joined(code_lines(path)):
        for command in commands(text):
            named = packages(command)
            if ALL_FEATURES.search(command) and (len(named) > 1 or any(re.search(r"[*?\[]", p) for p in named)):
                bad("[all-features]", path,
                    f"line {i} uses --all-features on several packages at once, which can turn "
                    f"sstv-tx on for all of them: {command.strip()}")
            elif (ALL_FEATURES.search(command) and not leaves_no_sender(command)
                  and ("astar-sys" in command or any(not PLAIN_PACKAGE.fullmatch(p) for p in named))):
                bad("[all-features]", path,
                    f"line {i} builds astar-sys (or a package that could be it) with --all-features, "
                    "which turns sstv-tx on; only clippy, check or --target-dir target/picture-ffi "
                    f"may: {command.strip()}")

# [alias]
for path in cargo_configs:
    try:
        with open(path, "rb") as f:
            config = tomllib.load(f)
    except (tomllib.TOMLDecodeError, UnicodeDecodeError) as e:
        bad("[manifest]", path, f"cannot be parsed, so it cannot be checked: {e}")
        continue
    if names_sstv_tx(config):
        bad("[alias]", path, "names sstv-tx; no cargo config file may")
    for name, value in (config.get("alias") or {}).items():
        words = " ".join(value) if isinstance(value, list) else str(value)
        if ALL_FEATURES.search(words) or WORKSPACE.search(words):
            bad("[alias]", path, f"alias {name!r} hides --all-features or --workspace: {words}")

# [no-sender]
SENDER = re.compile(rb"iax_station_picture_|send_picture|prepare_picture|picture_sending_allowed")
for sub in (("crates", "astar-server"), ("crates", "astar-netrec"), ("crates", "astar-cli"),
            ("bindings", "python"), ("apps", "gui")):
    for dirpath, dirnames, filenames in os.walk(os.path.join(root, *sub)):
        dirnames[:] = sorted(d for d in dirnames if d not in {"target", "node_modules", "__pycache__"})
        for name in sorted(filenames):
            path = os.path.join(dirpath, name)
            if not os.path.isfile(path):
                continue
            with open(path, "rb") as f:
                for i, line in enumerate(f, 1):
                    if m := SENDER.search(line):
                        bad("[no-sender]", path,
                            f"line {i} mentions {m.group().decode()}; this program never sends pictures")

# [leaf]
leaf = os.path.join(root, "crates", "astar-sstv", "Cargo.toml")
if leaf not in parsed:
    if not any(p.startswith("FAIL [manifest]") for p in problems):
        bad("[leaf]", leaf, "missing, so the guard cannot run")
else:
    for kind, table in dep_tables(parsed[leaf]):
        if kind == "dev":
            continue
        for name, spec in table.items():
            crate = flag(spec, "package", name) if isinstance(spec, dict) else name
            if crate.startswith("astar-") and crate != "astar-record":
                bad("[leaf]", leaf, f"astar-sstv may depend on no astar crate but astar-record, not {crate}")

for p in problems:
    print(p)
sys.exit(1 if problems else 0)
PY
then
  fail=1
fi

# [headerless]. The names are split so this script does not match itself if
# it is ever scanned.
fallback="set_fallback""_mode"
forced="set_forced""_mode"
if [ -d crates ]; then
  status=0
  hits=$(grep -rnE --include='*.rs' -e "($fallback|$forced)" crates) || status=$?
  if [ "$status" -ge 2 ]; then
    echo "FAIL [headerless] the scan of crates/ could not run"
    exit 1
  fi
  if [ -n "$hits" ]; then
    echo "FAIL [headerless] slowrx's headerless starts must stay off; a picture starts only on a VIS header:"
    echo "$hits"
    fail=1
  fi
fi

# [tree]
if [ -n "${SSTV_ROOT:-}" ]; then
  echo "SKIP [tree] SSTV_ROOT names another tree (the self-test's), which cargo cannot resolve; the rules above still ran"
elif ! command -v cargo >/dev/null 2>&1; then
  echo "SKIP [tree] cargo is not on PATH, so no dependency tree can be read; the rules above still ran"
elif [ ! -f Cargo.lock ]; then
  echo "SKIP [tree] there is no Cargo.lock, so the trees cannot be resolved offline; the rules above still ran"
else
  check_tree() { # crate, then cargo tree feature flags
    local crate="$1" tree
    shift
    if tree=$(cargo tree -e normal,features --offline --locked "$@" -p "$crate" 2>&1); then
      if printf '%s\n' "$tree" | grep -Eq '(^|[^A-Za-z0-9_-])sstv feature "(encode|default)"'; then
        echo "FAIL [tree] $crate ($*) builds the sstv crate with its encoder"
        fail=1
      fi
    else
      echo "FAIL [tree] cargo tree could not run for $crate:"
      echo "$tree"
      fail=1
    fi
  }
  # Every workspace member, so a new crate is covered without being listed.
  if members=$(cargo metadata --no-deps --format-version 1 --offline --locked 2>&1 |
    python3 -I -c 'import json, sys
d = json.load(sys.stdin)
ids = set(d["workspace_members"])
print("\n".join(sorted(p["name"] for p in d["packages"] if p["id"] in ids)))'); then
    for crate in $members; do
      case "$crate" in
        # The bench: it turns sstv-tx on by design and ships nothing.
        astar-nodebench) ;;
        # sstv-tx is astar-station's own feature, so --all-features would
        # turn it on; its default features are what everything else gets.
        astar-station) check_tree "$crate" ;;
        # astar-sys declares its own non-default sstv-tx: check it with
        # every other feature, which covers its defaults and the
        # xcframework script's other additions.
        astar-sys)
          if sys_features=$(python3 -I -c 'import sys, tomllib
f = tomllib.load(open(sys.argv[1], "rb")).get("features", {})
print(",".join(sorted(k for k in f if k not in ("default", "sstv-tx"))))' crates/astar-sys/Cargo.toml); then
            check_tree "$crate" --features "$sys_features"
          else
            echo "FAIL [tree] could not read astar-sys's features"
            fail=1
          fi
          ;;
        *) check_tree "$crate" --all-features ;;
      esac
    done
  else
    echo "FAIL [tree] cargo metadata could not list the workspace members:"
    echo "$members"
    fail=1
  fi
fi

if [ "$fail" -ne 0 ]; then
  echo "FAIL: sstv guard"
  exit 1
fi
echo "sstv guard: ok"
