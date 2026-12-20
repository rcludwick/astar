---
icon: lucide/package-check
---

# Prerequisites

Install only the tools required for the component you are building (see the
matrix in [Building astar](index.md#toolchain-at-a-glance)). Everything on this
page is a one-time setup.

## Rust — everyone needs this

```bash
curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh
```

**MSRV 1.89**, edition 2024. `rust-toolchain.toml` selects the `stable` channel
with the `rustfmt` and `clippy` components, so `rustup` installs them on the
first `cargo` invocation in the repository. It does **not** pin a specific
version; a `stable` toolchain older than 1.89 will fail the build instead of
upgrading automatically. If `rustup` is already installed, update first:

```bash
rustup update stable
rustc --version          # want 1.89 or newer
```

!!! note "Why 1.89 and not 1.86"

    The engine crates alone build on 1.86. The higher minimum comes from the
    Iced client's dependency graph (`font-types` 1.89, `iced`/`wgpu`/`image`
    1.88). The workspace sets the MSRV to 1.89 so `cargo build --workspace`
    does not fail partway through on the minimum supported toolchain.

## macOS

=== "Engine and astar-server only"

    Only Rust is required. Xcode is not needed.

    ```bash
    cargo build --workspace
    ```

=== "The macOS app"

    | Requirement | Why | Install |
    |---|---|---|
    | **macOS 14+** | Declared deployment target; the app's models use the Observation framework, which needs it. | — |
    | **Full Xcode** | Provides `xcodebuild` and the SwiftUI/AppKit SDKs. Command Line Tools alone are **not** sufficient. | App Store, then `sudo xcode-select -s /Applications/Xcode.app` |
    | **XcodeGen** | Generates the gitignored `astar.xcodeproj` from `apps/macos/project.yml`. | `brew install xcodegen` |
    | **just** | Task runner for build and test recipes. | `brew install just` |

    Verify that full Xcode is selected before building:

    ```bash
    xcode-select -p          # want /Applications/Xcode.app/Contents/Developer
    xcodebuild -version      # want a version, not an error
    ```

## Linux

Install two development packages for audio and serial device support:

=== "Debian / Ubuntu"

    ```bash
    sudo apt install build-essential pkg-config libasound2-dev libudev-dev
    ```

=== "Fedora"

    ```bash
    sudo dnf install gcc pkgconf-pkg-config alsa-lib-devel systemd-devel
    ```

=== "Arch"

    ```bash
    sudo pacman -S base-devel alsa-lib systemd-libs
    ```

`libasound2-dev` provides ALSA headers and libraries for `cpal`. `libudev-dev`
is used by `serialport` for device enumeration. Without them, linking fails with
missing `-lasound` or `-ludev`.

The Iced client also requires standard X11/Wayland runtime libraries.
`apps/gui/check-linux.sh` runs the client headless in a container and contains
the authoritative package list; see [The Windows / Linux client](clients.md).

## Windows

Install a stable Rust toolchain with the **MSVC** target and the Visual Studio
Build Tools (`rustup` prompts for these during setup). No additional system
packages are needed; `cpal` uses WASAPI and `serialport` uses the Win32 API.

Cross-compiling a Windows binary from macOS is documented in
[The Windows / Linux client](clients.md).

## Optional extras

These tools enable specific features or checks. The default build succeeds
without them.

### `cbindgen` — only if you touch the C ABI

```bash
cargo install cbindgen --version 0.29.4 --locked
```

`just cbindgen` compares the committed `astar.h` and `astarserial.h` headers
against what the current Rust source generates and fails on drift. It is part of
`just ci`, so it is required to run the full Rust gate. Keep the pinned version:
other `cbindgen` releases format headers differently and cause spurious diffs.

### `cargo-nextest` — makes `just ci` faster

```bash
brew install cargo-nextest        # or: cargo install cargo-nextest --locked
```

When installed, `just ci` uses [cargo-nextest](https://nexte.st) to run the test
suite in parallel across test binaries instead of sequentially. On a 14-core
Mac, this reduces test runtime from about nine minutes to about three. If
`cargo-nextest` is not installed, `just ci` falls back to `cargo test` and notes
that in its output.

### Codec 2 reference — optional { #codec-2-reference-optional }

M17 needs nothing installed. Its voice codec, Codec 2 (a program that squeezes
speech into a few thousand bits per second and turns it back into sound), is
astar's own `crates/astar-codec2`, and every build has it. You only need the
steps below if you choose the original Codec 2 library, the **Codec 2 reference
(LGPL)**, in Settings → Vocoders (macOS app), `[vocoder] m17 = "codec2"`
(`astar-server`, net recorder).

**When you choose the reference, astar looks for it in two places, in order.**
First it tries a system `libcodec2`, loaded at runtime with `dlopen` rather than
linked. Search order: `IAX_CODEC2_PATH`, configured search directories,
`/opt/homebrew/lib`, `/usr/local/lib`, and `/usr/lib`. On Linux, it also
searches `/usr/lib/x86_64-linux-gnu` and `/usr/lib/aarch64-linux-gnu`. In each
directory it checks `libcodec2.so` followed by `libcodec2.so.1.2`, `.1.1`, and
`.1.0` (on macOS, `libcodec2.dylib`), so a runtime package is sufficient without
a `-dev` package. Each candidate library is validated before use so broken or
incompatible libraries are rejected. If none loads, it uses the copy linked into
the build by the `codec2-static` feature.

**Which builds link a copy.** The macOS app (`just xcframework` builds
`astar-sys` with `--features codec2-static`; pass `ASTAR_CODEC2=runtime` to leave
it out), and the `astar-server` and net-recorder releases. A plain
`cargo build` links none, so there the reference needs a system library.

=== "macOS"

    ```bash
    brew install codec2
    ```

=== "Debian / Ubuntu"

    ```bash
    sudo apt install libcodec2-1.2   # Debian 13: the runtime library is enough to run
    ```

    `libcodec2-dev` is only needed when building against the library.

To point directly to a library in a non-standard path:

```bash
export IAX_CODEC2_PATH=/path/to/libcodec2.dylib
```

!!! note "If the reference can't be found"

    Nothing falls back to astar's own Codec 2 behind your back. The macOS app
    hides M17 from the network list until you choose **astar Codec 2** again,
    and `astar-server` refuses to start a node that runs M17. AllStarLink never
    needs Codec 2.

    The reference is excluded from default Cargo builds because it is licensed
    LGPL-2.1 and MIT. Both `codec2-static` and `codec2-runtime` are opt-in so a
    plain `cargo build` contains no LGPL code; `ci/guard-codec2-licensing.sh`
    enforces this. Linking the reference and the software D-Star vocoder
    (LGPL-3.0) into the macOS app is covered by the notices and relinking terms
    in `LICENSE-EXCEPTIONS.md`.

### Leaving out SSTV sending { #sstv-sending }

There is nothing to install for this one. `just xcframework` builds the SSTV
picture sender into the app's engine, where it stays off until someone turns on
**Show Send Picture** ([Sending a picture](../macos/sstv.md#sending-a-picture)).
To build an app that cannot send pictures at all:

```bash
ASTAR_SSTV_TX=0 just xcframework
just app
```

Settings → SSTV then has no **Advanced** row. Receiving pictures is unaffected.

### A vocoder dongle — only for D-Star

D-Star voice uses DVSI's **AMBE** codec. It can run on a **ThumbDV or DV3000**
USB hardware dongle, or in software on macOS using the software vocoder built
into the app by `just xcframework` (via the `dstar-soft-ambe` feature; set
`ASTAR_DSTAR_SOFT_AMBE=0` to exclude it), since D-Star's AMBE 3600×2400 is out
of patent. Select between hardware and software in Settings → Vocoders (the
dongle is the default). Like Codec 2, the linked software vocoder is LGPL code
covered by `LICENSE-EXCEPTIONS.md`.

System Fusion, NXDN, and DMR use AMBE+2, which remains patented and always
requires a hardware dongle. See [Digital voice](../macos/hardware.md#digital-voice)
for purchasing information.

No driver installation is needed on macOS. The dongle uses an FTDI chip
(`0x0403:0x6015`) and appears automatically as `/dev/cu.usbserial-*`.

D-Star inclusion by build target:

| Building | D-Star | Why |
|---|---|---|
| **The macOS app** | linked in | `astar-sys` enables `dstar` by default, so `just xcframework` includes it. The client shows D-Star in the network picker when a dongle is attached. |
| **Engine crates** | off | `astar-codec`'s `ambe-hw` feature is off by default. Enable it per crate, e.g. `cargo test -p astar-codec --features ambe-hw`. |
| **`astar-server`** | off in its own manifest | Uses default features only (see the warning below). |

When no trusted dongle is attached, the engine silently reports D-Star as
unavailable. Dongles are trusted by USB serial number: in the macOS app via
[Settings → Vocoders](../macos/vocoders.md), in `astar-server` via
`[vocoder] trusted_serials`, and in `*-listen` CLI tools via
`ASTAR_VOCODER_SERIALS=serial1,serial2`. Detection uses hotplug rather than a
one-time check at startup.

!!! danger "Only trusted serials are opened; `IAX_THUMBDV_PORT` only narrows"

    The engine opens a dongle only when its FTDI VID/PID matches **and** its USB
    serial number is on the trust list; an empty trust list opens nothing.
    `IAX_THUMBDV_PORT` only selects among already trusted ports when multiple
    dongles are attached, and rejects any untrusted port. This prevents opening
    arbitrary serial ports, which is a safety requirement: many USB radio
    CAT/PTT cables use the same FTDI chip, and opening their tty asserts RTS,
    which keys the transmitter. See [On-air safety](../about/safety.md).

    `astar-server` uses default features only, so its own manifest does not
    enable `dstar` (which would turn remote `POST /key` into a remote D-Star
    transmit trigger). Because Cargo unifies features across a workspace build,
    `cargo build --workspace` still compiles D-Star into the daemon via
    `astar-sys`. The daemon refuses to key while a D-Star session is active;
    see [The engine](engine.md#feature-flags).

Hardware-touching test suites are skipped unless `IAX_THUMBDV_TESTS=1` is set
explicitly. `just dstar-test` runs the hardware-free tests and passes without a
dongle.

### `uv` — only for the documentation site

```bash
brew install uv          # or: pipx install uv
```

`just docs` and `just docs-build` run Zensical via `uvx` without requiring a
manually managed virtualenv. When `uv` is absent, `ci/build-docs.sh` falls back
to a temporary virtualenv and `pip install zensical`. Both paths require network
access on first run.

### `podman` / `cargo-xwin` — only for the cross-platform checks

`just gui-linux` requires a running podman machine. `just gui-windows` requires
`cargo install cargo-xwin` and `brew install llvm`. See
[The Windows / Linux client](clients.md) for details.

## Next steps

* [The engine](engine.md) — the Rust workspace.
* [The macOS app](macos-app.md) — the SwiftUI client.
