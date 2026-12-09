---
icon: lucide/hammer
---

# Building astar

The macOS app is published prebuilt on the
[releases page](https://github.com/rcludwick/astar/releases/latest), Developer
ID-signed and notarized, for macOS 14 or later: `astar.dmg` for Apple Silicon
Macs and `astar-intel.dmg` for Intel Macs. Everything else (the engine,
`astar-server` and the Iced client) must be built from source.

There is no Homebrew tap, no cask, and no App Store listing.

`just` is the task runner; run `just` with no arguments to list all recipes.

## Pick what you are building

This repository contains multiple deliverables with different prerequisites.
Build only what you need.

<div class="grid cards" markdown>

-   __[The engine](engine.md)__

    **astar-lib**: the Rust crates under `crates/` covering protocol, codecs,
    audio, PTT, and the C ABI. Requires only a Rust toolchain and builds on
    macOS, Linux, and Windows.

    `cargo build --workspace`

-   __[Building the macOS app](macos-app.md)__

    The SwiftUI menu-bar client. Requires full Xcode, XcodeGen, and building the
    Swift xcframeworks (`just xcframework`) before the first app build.

    `just xcframework && just run`

-   __[The Windows / Linux client](clients.md)__

    The Iced client (`apps/gui`). Builds and runs natively on Linux and Windows,
    but is **not finished**; treat it as a work in progress rather than a
    ready-to-install client.

    `cargo run -p astar-gui`

-   __[astar-server](server.md)__

    The headless node daemon. A standard Cargo binary with a configuration file,
    designed to run unattended.

    `just node`

</div>

## The 60-second version

To verify that the workspace builds and passes checks on your machine:

```bash
git clone https://github.com/rcludwick/astar
cd astar
cargo build --workspace
just ci                 # fmt + clippy + test + C-header drift
```

This requires a Rust toolchain (plus two development packages on Linux; see
[Prerequisites](prerequisites.md)). It does not require Xcode, Swift, or Python.

## Toolchain at a glance

| You want | Rust | Xcode | Other |
|---|:--:|:--:|---|
| The engine crates | ✅ | — | Linux: `libasound2-dev`, `libudev-dev` |
| `astar-server` | ✅ | — | same |
| The Iced client | ✅ | — | Linux: X11/Wayland runtime libraries |
| The macOS app | ✅ | ✅ full | XcodeGen, `just` |
| The Swift bindings | ✅ | ✅ full | — |
| The Python binding | ✅ | — | `python3` |
| These docs | — | — | `uv` (or any `pip`) |

**MSRV is 1.89**, edition 2024. That minimum comes from the Iced client's
dependency graph; the engine crates alone build on 1.86. The repository
configures the toolchain channel and components in `rust-toolchain.toml`, so
`rustup` installs them automatically.

## Where things end up

| Artifact | Path |
|---|---|
| Rust binaries and libraries | `target/debug/`, `target/release/` |
| The macOS app | `apps/macos/build/DD/Build/Products/Debug/astar.app` |
| A local disk image | `apps/macos/build/astar.dmg` |
| The Swift xcframeworks | `bindings/astar-station/astar.xcframework`, `bindings/swift-serial/astarserial.xcframework` |
| The documentation site | `docs/.site/` |

All of these outputs are gitignored and regenerable. Deleting `target/` or an
xcframework only requires a rebuild.

## Next steps

* [Prerequisites](prerequisites.md) — required toolchains by operating system.
* [Verifying a build](verifying.md) — CI gates and troubleshooting failures.
