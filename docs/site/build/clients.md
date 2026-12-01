---
icon: lucide/monitor
---

# The Windows / Linux client

`apps/gui` is the [Iced](https://iced.rs) desktop client (crate name
**astar-gui**). It provides a native UI over the same Rust engine used by the
macOS app.

!!! warning "It is not finished"

    This client is a work in progress. It compiles, runs, and has
    screenshot-verified rendering on Linux, but it has not been tested end to
    end on real radio hardware, and Windows runtime behavior is unverified.
    Build it only for development, not as a daily-use radio client.

## Building and running

To build and run natively:

```bash
cargo run -p astar-gui
```

On Linux, install the two development packages from
[Prerequisites](prerequisites.md#linux) plus standard X11/Wayland runtime
libraries. On Windows, only the MSVC Rust toolchain is required.

`just xcframework` is not needed here; `astar-gui` links the engine crates
directly as Cargo dependencies.

## Platform support { #platform-state-honestly }

| Platform | State |
|---|---|
| **Linux** | Builds, passes tests, and runs headless in container checks with screenshot-verified rendering. Not yet tested on real hardware. |
| **Windows** | Cross-compiles and links. Runtime verification on an actual Windows machine is an open backlog item; treat runtime behavior as unproven. |

## Cross-platform checks from a Mac

Two recipes catch Linux and Windows build regressions from macOS. These are
development verification checks, not release packaging steps.

### Linux, in a container

```bash
just gui-linux           # → apps/gui/.shots/linux-idle.png
```

Builds, tests, and runs `astar-gui` headless inside podman using the same
package set as Linux CI, executes a `--shot` capture under Xvfb with the
software renderer, and outputs a proof PNG. Named volumes persist the Cargo
registry and target directory between runs.

Requires a running podman machine:

```bash
podman machine start
```

The repository is mounted at its host path inside the container so path
dependencies resolve identically.

### Windows, cross-compiled

```bash
just gui-windows         # links a real astar-gui.exe
```

Uses `cargo-xwin` to fetch the MSVC CRT and Windows SDK and links with
`clang`/`lld-link`. This catches Unix-only code and Windows link errors across
the dependency graph (`cpal`'s WASAPI backend, `serialport`, `ring`'s C sources)
without a Windows machine.

Requires:

```bash
cargo install cargo-xwin
brew install llvm          # llvm-lib and llvm-rc, the MSVC-flavored tools
```

!!! note "What the Windows check cannot prove"

    This check verifies compilation and linking only. It does **not** verify
    that the window opens, audio devices enumerate, or serial ports work at
    runtime on Windows.

## Screenshots

Demo screenshots are generated programmatically:

```bash
just gui-shots           # → apps/gui/.shots/
```

Use this to review UI changes visually against rendered output.

## Next steps

* [The engine](engine.md) — the underlying Rust crates.
* [Verifying a build](verifying.md) — verification gates.
