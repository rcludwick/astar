---
icon: lucide/circle-check
---

# Verifying a build

Two `just` recipes run the main verification gates, and every underlying check
can also be run directly to reproduce failures locally.

## The two gates

```bash
just ci          # the everyday Rust gate
just ci-full     # everything, including the Swift side (needs full Xcode)
```

| | `just ci` | `just ci-full` |
|---|:--:|:--:|
| `cargo fmt --check` | ✅ | ✅ |
| `cargo clippy -D warnings` | ✅ | ✅ |
| `cargo test --workspace` | ✅ | ✅ |
| C-header drift (`cbindgen`) | ✅ | ✅ |
| The C example builds and links | — | ✅ |
| Python binding smoke test | — | ✅ |
| `swift format lint --strict` | — | ✅ |
| AstarCore unit tests | — | ✅ |

`just ci` runs checks in parallel (one per CPU) and prints a status line as each
passes. On failure, it prints the full output of each failed check and lists all
failures at the end. It uses
[cargo-nextest](prerequisites.md#cargo-nextest-makes-just-ci-faster) when
installed. Pass `just --jobs 2 ci` to limit concurrency.

Run `just ci` routinely during Rust development. Run `just ci-full` before
pushing changes under `apps/macos/`, `bindings/astar-station/`, or
`bindings/swift-serial/`, as no remote CI runner currently checks the Swift
code.

!!! note "Neither gate builds the app itself"

    `ci-full` runs the `AstarCore` unit tests and Swift formatting checks, not
    `xcodebuild`. After changing the macOS app, run `just app` as well. The
    Swift serial binding tests are also outside both gates:

    ```bash
    cd bindings/swift-serial && swift test
    ```

## The guards

Four guard scripts enforce repository invariants:

```bash
just guards
```

| Guard | Fails when |
|---|---|
| `guard-safety-env.sh` | Any hardware or live-network test opt-in is set in the environment. |
| `guard-no-git-deps.sh` | A git dependency is introduced (`ambe-thumbdv` must remain vendored with its licenses). |
| `guard-distribution-claims.sh` | Documentation claims an install channel that does not exist. |
| `guard-spdx-headers.sh` | A first-party `.rs`, `.swift`, `.sh`, or `.py` file is missing its `AGPL-3.0-only` SPDX header. |

Each script prints one line on success. Run `just guards` before pushing.

`guard-safety-env.sh` is critical because `astar-sys` enables the `dstar`
feature by default, which compiles hardware-touching tests into
`cargo test --workspace`. Keeping `IAX_THUMBDV_TESTS=1` unset prevents them from
running, and this guard verifies that it is not armed.

## The documentation site

```bash
just docs          # serve at http://localhost:8000 with live reload
just docs-build    # build into docs/.site, exactly as CI does
./ci/build-docs.sh # the same build, the way CI invokes it
```

The build runs with `--strict`, so broken links or missing nav targets fail the
build. Configuration lives in `zensical.toml` at the repository root (TOML, not
MkDocs' `mkdocs.yml`).

Only `docs/site/` is published. Other files under `docs/` are internal
engineering documents and are excluded from the site.

## Reading a failure

| Failure | What it means | Fix |
|---|---|---|
| `cargo fmt --check` diffs | Formatting drifted | `just fmt` |
| Clippy errors with no code change | Warnings are denied and a toolchain update added new lints | Fix the warnings or scope the lint; do not weaken the recipe |
| `astar.h is out of date` | An `extern "C"` signature or `#[repr(C)]` doc comment changed | Run the command printed by the check and commit the updated header |
| `cbindgen: command not found` | Optional tool not installed | `cargo install cbindgen --version 0.29.4 --locked` |
| Link error: `-lasound` / `-ludev` | Missing Linux development packages | [Prerequisites](prerequisites.md#linux) |
| Tests skip with a ThumbDV message | No dongle attached | Expected behavior; no action needed |
| `swift format` not found | Command Line Tools selected instead of full Xcode | `sudo xcode-select -s /Applications/Xcode.app` |
| A guard fails on a doc change | Documentation mentions a non-existent install channel | State "build from source"; there is no tap, cask, or download |

## What CI does and does not cover

The pipeline is defined in `.gitlab-ci.yml`. Currently, the Linux jobs require a
runner that is not yet registered, and there is no macOS runner. See
`ci/README.md` for which jobs are active and which are placeholders.

Until remote runners are active, **`just ci-full` on a Mac is the Swift gate**
and must be run locally before pushing.

## Next steps

* [Building astar](index.md) — overview.
* [The engine](engine.md) · [The macOS app](macos-app.md) · [astar-server](server.md)
