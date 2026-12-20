<p align="center">
  <img src="apps/gui/assets/icon/astar-256.png" alt="astar" width="128" height="128">
</p>

<h1 align="center">astar</h1>

<p align="center">
  A native amateur-radio digital-voice client and node for
  <strong>AllStarLink (IAX2)</strong>, <strong>EchoLink</strong>,
  <strong>M17</strong>, <strong>D-Star</strong>, and
  <strong>System Fusion</strong>, built on a shared Rust engine with native front-ends.
</p>

<p align="center">
  <a href="https://github.com/rcludwick/astar/releases/latest"><strong>Latest release</strong></a> ·
  <a href="https://discord.gg/zDz5R8rVAM"><strong>Discord</strong></a> ·
  <a href="CHANGELOG.md">changelog</a> · AGPL-3.0-only ·
  macOS (Windows and Linux client paused)
</p>

<p align="center">
  <a href="https://rcludwick.github.io/astar/"><strong>Documentation</strong></a> ·
  <a href="https://rcludwick.github.io/astar/build/">Build from source</a> ·
  <a href="https://rcludwick.github.io/astar/macos/hardware/">Hardware</a> ·
  <a href="https://rcludwick.github.io/astar/server/">astar-server</a> ·
  <a href="https://rcludwick.github.io/astar/netrec/">Net recorder</a>
</p>

---

astar connects to amateur radio nodes and reflectors as a softclient. It
provides audio I/O, push-to-talk, DTMF, live level meters and spectrum display,
last-heard history, VOX, a receive jitter buffer, and a microphone analyzer
that measures input noise and writes a per-device profile (notch filters for
hum/whine, RNNoise for broadband noise, or pass-through when none is needed).
It drives generic USB radio interfaces (serial PTT + USB audio; the AllScan
UCI150 is the reference device) and also runs as an always-on node daemon.

The macOS app supports one-button call recording and **SSTV** pictures on
AllStarLink and EchoLink calls. It displays incoming images live and saves them
to a gallery, and it can send an image of yours once you turn on Show Send
Picture in Settings → SSTV → Advanced.
**`astar-netrec`** joins scheduled M17 and D-Star nets receive-only, saving
audio, a talker log, decoded SSTV images, and a 1080p **video** of the session;
it can also **live-stream public nets** to YouTube and Twitch. `astar-server`
serves those recordings in a browser as a conversation timeline.

> ### Latest release
>
> A Developer ID-signed and notarized **`astar.dmg`** is available on the
> [releases page](https://github.com/rcludwick/astar/releases/latest). It opens
> without a Gatekeeper warning or manual `xattr` override.
>
> **macOS 14 (Sonoma) or later.** Apple Silicon Macs download `astar.dmg`;
> Intel Macs download `astar-intel.dmg`. The last release for macOS 13 is
> 0.1.27-beta. There is no Homebrew tap, cask, or App Store listing.
>
> **M17 requires no extra install.** astar carries its own Codec 2 (the speech
> codec M17 uses) in every build. A system `libcodec2` is needed only if you
> choose the optional Codec 2 reference vocoder.
>
> **System Fusion, NXDN, and DMR require an AMBE-3000 USB dongle; D-Star can
> use one.** System Fusion, NXDN, and DMR use AMBE+2, which remains under
> patent and has no software vocoder in astar. They require a **DVMEGA DVstick
> 30** or NW Digital Radio **ThumbDV / DV3000**; those networks appear in the
> picker when a dongle is attached. D-Star uses the older AMBE codec (expired
> patent) and runs on the dongle by default or on Bruce Perens' built-in
> software vocoder (configured in Settings → Vocoders). D-Star and System
> Fusion support transmit and receive in the macOS app; NXDN and DMR are
> receive-only with no transmit path yet. AllStarLink, EchoLink, and M17
> require no dongle.
>
> astar is in beta and under active development.

---

## What works today

Engine support and UI support do not always match. Current status:

| | AllStar (IAX2) | M17 | D-Star | System Fusion (YSF) | NXDN | DMR |
|---|---|---|---|---|---|---|
| **Engine** (`crates/`) | yes | yes | yes — `dstar` feature | yes — `ysf` feature | yes — `nxdn` feature | yes — `dmr` feature |
| **macOS app** (`apps/macos`) | yes | yes¹ | yes² | yes² | receive only² | receive only² |
| **Iced client** (`apps/gui`) | yes | yes¹ | **no** — not implemented | **no** — not implemented | **no** — not implemented | **no** — not implemented |
| **CLI** (`astar-cli`) | yes | **no** — IAX2 only | `dstar-listen` (receive) | `ysf-listen` (receive) | `nxdn-listen` (receive) | `dmr-listen` (receive) |

¹ M17 is capability-gated and shown only when the build can place M17 calls. A plain build can; the only exception is a Codec 2 reference choice that cannot load (see [M17 and Codec 2](#m17-and-codec-2)).
M17 works out of the box in every build, because astar carries its own Codec 2;
see [M17 and Codec 2](#m17-and-codec-2).

² D-Star, System Fusion, NXDN, and DMR are capability-gated on hardware: they
use an AMBE-3000 USB dongle (DVMEGA DVstick 30 or ThumbDV / DV3000), so each
network appears in the picker when a dongle is connected and disappears when it
is unplugged. One dongle serves all four networks, one at a time. When D-Star
is set to its built-in software vocoder in Settings → Vocoders, it requires no
dongle and is always available. NXDN and DMR are receive-only with no transmit
path yet. `astar-server` does not enable `dstar`, `ysf`, `nxdn`, or `dmr` in
its own manifest, though Cargo workspace feature unification compiles them in;
the daemon refuses to key while any of those sessions is active. See
[On-air safety](https://rcludwick.github.io/astar/about/safety/).

M17 is **compiled in by default** in the engine, the C ABI linked by the macOS
app, the Iced client, and `astar-server` (verified by a test). `astar-cli` is
the exception: it depends directly on `astar-iax` and has no M17 subcommand.

Other protocols exist in the repository at various stages of development and
are not supported yet.

### Platform state

* **macOS** — primary front-end. Menu-bar app with a main window and an
  optional Dock icon (enabled by default).
* **Windows and Linux** — **paused.** The Iced client still builds and
  cross-compiles (`just gui-linux`, `just gui-windows`), but it is not tested
  or published, and newer features (EchoLink in the client, recording, SSTV)
  are macOS-only. A replacement client matching the macOS app is planned.
  `astar-server` and `astar-netrec` both run on Linux.
* **iOS** — the Xcode project includes a multiplatform target that builds, but
  no iOS UI work has been done.

---

## Repository layout

One Cargo workspace, one git history, three main deliverables:

| Path | Description |
|---|---|
| `crates/` | **astar-lib** — core engine: protocols, codecs, audio, PTT, multi-network station facade, and C ABI. Pure Rust, no UI. |
| `crates/astar-server` | **astar-server** — always-on node daemon (inbound IAX2 + local handset bridge) with an HTTP control plane and TUI. |
| `crates/astar-netrec` | **astar-netrec** — net recorder daemon: records scheduled nets receive-only, saves SSTV images, renders session video, and streams live. |
| `apps/macos` | **astar** — SwiftUI app (macOS menu-bar today; iOS targeted). |
| `apps/gui` | **astar** — Iced client for Windows and Linux (paused; replacement planned). |
| `bindings/` | Engine bindings: Swift (`AstarStation`, `AstarSerial`) and Python. |
| `vendor/ambe-thumbdv` | ThumbDV / DV3000 AMBE vocoder driver (MIT/Apache-2.0; see [License](#license)). |
| `crates/astar-codec2` | astar's own Codec 2 3200 for M17: the default M17 voice codec, pure Rust, AGPL-3.0-only. |
| `vendor/codec2` | The optional Codec 2 reference for M17 (unmodified pure-Rust `codec2` crate; LGPL-2.1-only AND MIT; see [License](#license)). |
| `vendor/ham-digital-modes-ambe` | Bruce Perens' software D-Star vocoder (AMBE 3600×2400, without AMBE+2; LGPL-3.0-or-later; see [License](#license)). |
| `vendor/mp3lame-sys`, `vendor/mp3lame-encoder` | LAME MP3 encoder for `astar-server`'s opt-in `/stream.mp3` (LGPL; see [License](#license)). |
| `vendor/sstv` | Patched fork of the `sstv` crate. Its de-jitter repairs received SSTV timing in shipped builds; its encoder sends pictures from the macOS app and is in no other shipped build (MIT; see [License](#license)). |

**Architecture rule: fat core, thin views.** All protocol, audio, and PTT logic
lives in `crates/`. The macOS and Iced clients are views over the same engine
so features are implemented once and exposed through per-platform native UIs.

### Crate map

| Crate | Role |
|---|---|
| `astar-iax-core` | IAX2 wire framing and session state machine (no I/O). |
| `astar-iax` | High-level IAX2 client stack over `astar-iax-core`. |
| `astar-codec` | G.711 µ-law/A-law, signed-linear (8/16 kHz), Codec 2 (astar's own, plus the optional reference), and the AMBE dongle backend (DVstick 30 / ThumbDV). |
| `astar-audio` | Network-agnostic `cpal` device I/O. |
| `astar-sstv` | Receive-only SSTV decoding over `slowrx` with `sstv` de-jitter and PNG output. Sending is separate: `astar-station`'s off-by-default `sstv-tx` feature, which only the macOS app's engine build turns on. |
| `astar-station` | Multi-network station facade driven by the clients. |
| `astar-console` | Front-end-agnostic operator-console core. |
| `astar-asl3` / `astar-m17` / `astar-dstar` / `astar-ysf` / `astar-nxdn` / `astar-dmr` | Per-network service layers. |
| `astar-ptt` | Pluggable PTT backends (serial, HID, VOX, UI). |
| `astar-wireguard` | Userspace WireGuard link transport. |
| `astar-sys` / `astar-serial-sys` | C ABI (`astar.h`, `astarserial.h`) consumed by the Swift and Python bindings. |
| `astar-cli` | Command-line client. |
| `astar-inspect` | Web console harness. |
| `astar-conformance` | Asterisk-parity and pcap conformance harness. |
| `astar-server` | Node daemon. |
| `astar-netrec` | Net recorder daemon. |
| `astar-netarchive` | Reads `astar-netrec` archives and serves their web pages (used by `astar-netrec` and `astar-server`). |
| `astar-netvideo` | Renders recorded nets as video frames, encodes `video.mp4` via `ffmpeg`, and publishes live RTMP(S) streams. |
| `astar-echolink` | EchoLink protocol: directory, station list, GSM audio, and per-station connection state machine. |
| `astar-record` | Call recording: streaming FLAC writer and track layouts. |
| `astar-gui` (`apps/gui`) | Iced client. |

---

## Building

Everything builds from source. Run `just` with no arguments to list all recipes.

> **Full build documentation:**
> [rcludwick.github.io/astar/build/](https://rcludwick.github.io/astar/build/)
> covers OS prerequisites, all deliverables, verification gates, and
> troubleshooting.

### Rust engine (all platforms)

```bash
cargo build --workspace
cargo test  --workspace
just ci                 # fmt + clippy + test + C-header drift
```

Requires a stable Rust toolchain (`rustup`; MSRV **1.89**, edition 2024) and,
on Linux, `libasound2-dev` and `libudev-dev`. The 1.89 floor comes from the
Iced client's dependency graph; the engine crates build on 1.86.

### macOS app

Requires macOS 14+ (deployment target; the app's models use the Observation
framework, which macOS 14 introduced) and:

| Requirement | Purpose | Install |
|---|---|---|
| Full **Xcode** | `xcodebuild` and SwiftUI/AppKit SDKs (Command Line Tools alone are not sufficient). | App Store, then `sudo xcode-select -s /Applications/Xcode.app` |
| **XcodeGen** | Generates the gitignored `astar.xcodeproj` from `apps/macos/project.yml`. | `brew install xcodegen` |
| **just** | Task runner. | `brew install just` |
| **Rust toolchain** | Links the engine through the Swift bindings. | `curl https://sh.rustup.rs -sSf \| sh` |

```bash
git clone <this repo> astar && cd astar

just xcframework    # builds both Swift xcframeworks (required on a fresh checkout)
just run            # xcodegen → build → launch (ad-hoc signed)
just run-signed     # same, signed with your Developer ID
```

Both xcframeworks are gitignored and must be built before running `just app` or
`just run`, which fail with instructions if they are missing.

After launch, a six-spoke rainbow asterisk appears in the menu bar (along with
a Dock icon unless disabled). Left-click the menu-bar icon to open the dial
popover; right-click and uncheck **Show in Dock** for menu-bar-only mode. The
running version is shown in the popover footer.

### Local .dmg

```bash
just dmg            # → apps/macos/build/astar.dmg
```

Signing depends on your keychain, and the script prints which level it
produced: **ad-hoc** (no Developer ID identity), **signed** (Developer ID
present), or **signed + notarized + stapled** (Developer ID plus a `notarytool`
keychain profile, matching the
[published release](https://github.com/rcludwick/astar/releases/latest)). See
[the macOS build guide](https://rcludwick.github.io/astar/build/macos-app/).

### Cutting a release (maintainers)

```bash
just release <version>    # bump, gates, signed + notarized dmg, tag, push origin
just publish <version>    # push public, create GitHub release
```

`just release` updates all five version locations, refreshes the bundled
reflector snapshot, runs all gates, and builds the DMG. `just publish` is a
separate step that pushes to the public repo and creates the GitHub release.
Both require a hand-written entry for `<version>` at the top of `CHANGELOG.md`.
See [`docs/RELEASING.md`](docs/RELEASING.md).

### Windows / Linux client

```bash
cargo run -p astar-gui          # native, on the host
just gui-linux                  # Linux build+test+headless run in podman
just gui-windows                # cross-compile a Windows .exe (cargo-xwin)
```

### Node daemon

```bash
cp deploy/node.toml.example node.toml   # then edit
just node                               # astar-server serve --config node.toml
```

`node.toml` is **secret-free by design**: credentials belong in
`credentials.toml` next to it (mode `0600`, written by the settings page at
`http://127.0.0.1:8730/settings`), in environment variables, or via the
loopback control port. Never put passwords in `node.toml`.

---

## Hardware and codecs

### USB radio interfaces

astar supports generic USB radio interfaces (serial PTT + USB audio), with the
AllScan UCI150 (WCH CH343) as the reference device. Two serial transports are
supported:

* **Raw USB backend (default).** Requires no driver or system extension.
* **tty backend (opt-in).** Uses a `/dev/cu.*` port configured in serial
  settings. On macOS, CH34x-based adapters require WCH's third-party driver:

  ```bash
  brew install --cask wch-ch34x-usb-serial-driver
  ```

On the UCI150, set the PTT DEST switch to CTS.

All serial I/O runs on a Rust worker thread so a stalled USB transfer reports a
serial device error instead of hanging the UI.

### M17 and Codec 2

M17 needs nothing installed. Its voice codec, Codec 2 at 3200 bit/s (a program
that squeezes speech into a few thousand bits per second and turns it back into
sound), is astar's own: `crates/astar-codec2`, pure Rust, AGPL-3.0-only, part of
every build. It is the default everywhere.

The original Codec 2 library stays available as an optional choice, "Codec 2
reference (LGPL)". You pick it per machine:

* **macOS app:** Settings → Vocoders → M17.
* **`astar-server`:** `[vocoder] m17 = "codec2"` in `node.toml`.
* **Net recorder:** `[vocoder] m17 = "codec2"`.

Only when you choose the reference does astar look for it. It first tries a
system `libcodec2`, loaded at runtime with `dlopen`, in this order:
`IAX_CODEC2_PATH`, configured search directories, `/opt/homebrew/lib`,
`/usr/local/lib`, `/usr/lib`, and on Linux `/usr/lib/x86_64-linux-gnu` and
`/usr/lib/aarch64-linux-gnu`. In each directory it looks for `libcodec2.so`,
then `libcodec2.so.1.2`, `.1.1`, and `.1.0` (so a distro runtime package works
without `-dev`; on macOS, `libcodec2.dylib`). If none loads, it uses the copy
linked into the build by `codec2-static`, which the macOS DMGs and the
`astar-server` and net-recorder releases include. If neither exists, the
reference can't be used: the macOS app hides M17 from the network list until
you choose astar Codec 2 again, and `astar-server` refuses to start a node that
runs M17.

The reference is LGPL-2.1 and MIT, so it is left out of default Cargo builds:
both `codec2-static` and `codec2-runtime` are opt-in, and
`ci/guard-codec2-licensing.sh` fails CI if a plain `cargo build` pulls LGPL
code in.

---

## Transmitting

**Never transmit on the air autonomously.**

Connecting to live nodes and keying PTT are manual operator actions. No
automated test, script, or CI job in this repository may key a transmitter,
connect to a live reflector or node, or send traffic outside `127.0.0.1`.
Hardware tests are skipped unless `IAX_THUMBDV_TESTS=1` is explicitly set.

`IAX_THUMBDV_PORT` only **narrows** the USB VID/PID scan for vocoder dongles
and cannot open an arbitrary serial port. Opening a USB radio interface's tty
asserts RTS, which keys a transmitter.

Operating astar on the air requires an appropriate amateur radio license for
your jurisdiction; you are responsible for your station's transmissions.

---

## Secrets

Node secrets and portal passwords are **connect/init arguments only**. They are
never stored on a station, never included in snapshots, events, or errors, and
never logged. `just cbindgen` fails the build if a secret-shaped field appears
in an out-struct.

---

## License

**AGPL-3.0-only.** Copyright (c) 2026 Rob Ludwick. Full text in
[`LICENSE`](LICENSE).

Both the engine and applications are licensed under AGPL-3.0-only. Because this
is the *Affero* GPL, if you modify astar and let others interact with it over a
network (such as a hosted node, bridge, or web front-end), you must make the
source of your modified version available to those users.

An additional permission under AGPL section 7 is documented in
[`LICENSE-EXCEPTIONS.md`](LICENSE-EXCEPTIONS.md) to allow distribution through
Apple's App Store or comparable platforms. It applies to astar's own code only.
That file also contains the Codec 2 (LGPL) notices and static-linking written
offer.

### Third-party components

The following components retain their own licenses and are **not** covered by
the AGPL. The first eight rows are in this repository; the rest are upstream
dependencies:

| Path or crate | Component | License |
|---|---|---|
| `vendor/ambe-thumbdv` | ThumbDV / DV3000 AMBE driver (vendored) | MIT **OR** Apache-2.0 — see `LICENSE-MIT`, `LICENSE-APACHE`, and `VENDORED.md` |
| `vendor/codec2` (unmodified `codec2` crate) / system `libcodec2` | The optional Codec 2 reference vocoder for M17 (astar's own M17 codec, `crates/astar-codec2`, is AGPL-3.0-only and needs none of this). Opt-in features only, never in a default feature set | `LGPL-2.1-only AND MIT` / LGPL-2.1 — see `LICENSE-LGPL-2.1` and `VENDORED.md`; notices and relink offer in [`LICENSE-EXCEPTIONS.md`](LICENSE-EXCEPTIONS.md) |
| `vendor/ham-digital-modes-ambe` | Bruce Perens' software D-Star vocoder (`dstar-soft-ambe`: not a Cargo default, statically linked into the macOS app and `astar-server` static release; D-Star only, dongle remains default) | `LGPL-3.0-or-later` — see `LICENSE` and `VENDORED.md`; notices and patent reasoning in [`LICENSE-EXCEPTIONS.md`](LICENSE-EXCEPTIONS.md) §9 |
| `vendor/mp3lame-sys`, `vendor/mp3lame-encoder` | LAME MP3 encoder for `astar-server`'s `/stream.mp3` (opt-in `stream-mp3` feature only, never a default) | LAME: LGPL-2.0-or-later; Rust crates: LGPL-3.0 — see [`LICENSE-EXCEPTIONS.md`](LICENSE-EXCEPTIONS.md) §5 |
| `vendor/sstv` | Patched fork of Tobias Klockau's `sstv` crate 0.3.1. Linked by `astar-sstv` for receive de-jitter before `slowrx` decoding. Its encoder, behind `astar-station`'s `sstv-tx`, is linked into the macOS app to send pictures | MIT — see `LICENSE` and `VENDORED.md`; notice in [`LICENSE-EXCEPTIONS.md`](LICENSE-EXCEPTIONS.md) §14 |
| `apps/gui/assets/fonts` | Inter typeface, for the Iced client | SIL Open Font License 1.1 |
| `assets/fonts` | Inter typeface, for net recorder video frames | SIL Open Font License 1.1 — see [`LICENSE-EXCEPTIONS.md`](LICENSE-EXCEPTIONS.md) §11 |
| `harness/asterisk_parity/c_iaxclient/vendored/libiax2` | Historical C `libiax2`, used only as a parity test reference (never linked into a shipped binary) | GPL / LGPL — see `COPYING` and `COPYING.LIB` |
| `nnnoiseless` crate (dependency) | RNNoise mic noise reduction, compiled into every build (model is a const array in the crate) | BSD-3-Clause — notices in [`LICENSE-EXCEPTIONS.md`](LICENSE-EXCEPTIONS.md) |
| `oxideav-gsm` crate (dependency) | GSM 06.10 codec for EchoLink and GSM-only AllStar nodes (`astar-codec` feature `gsm`) | MIT — notice and patent reasoning in [`LICENSE-EXCEPTIONS.md`](LICENSE-EXCEPTIONS.md) §8 |
| `slowrx` crate (dependency) | SSTV decoder (Rust port of Oona Räisänen's `slowrx`), used by `astar-sstv` | MIT (port of ISC-licensed `slowrx`) — notices in [`LICENSE-EXCEPTIONS.md`](LICENSE-EXCEPTIONS.md) §10 |
| `tiny-skia`, `ab_glyph`, `rml_rtmp` crates (dependencies) | Video rendering, text, and RTMP streaming in `astar-netvideo` | BSD-3-Clause, Apache-2.0, MIT — notices in [`LICENSE-EXCEPTIONS.md`](LICENSE-EXCEPTIONS.md) §12 |
| `subtle` crate (dependency) | Constant-time comparison for IAX2 auth answers and call tokens | BSD-3-Clause — notice in [`LICENSE-EXCEPTIONS.md`](LICENSE-EXCEPTIONS.md) §13 |

All other files — every `astar-*` crate, both applications, bindings, scripts,
and docs — are AGPL-3.0-only. Every first-party `.rs`, `.swift`, `.sh`, and
`.py` file carries this header, enforced by `ci/guard-spdx-headers.sh`:

```
SPDX-License-Identifier: AGPL-3.0-only
```

Documentation and prose are covered by the root `LICENSE` file.

---

## Contributing

See [`CONTRIBUTING.md`](CONTRIBUTING.md). Requirements: AGPL-3.0-only,
`just ci` passing before merge, and no autonomous transmitting.

## Community

[**astar on Discord**](https://discord.gg/zDz5R8rVAM) — questions, bug reports,
and on-air beta testing.
