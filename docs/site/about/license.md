---
icon: lucide/scale
---

# License

## The repository: AGPL-3.0-only

astar's own code is licensed under the **GNU Affero General Public License,
version 3.0 only**: the engine crates, `astar-server`, the macOS app, the Iced
client, the language bindings, and this documentation. Vendored components retain
their own licenses, listed under [Third-party components](#third-party-components).

Copyright © 2026 Rob Ludwick.

The full license text is in `LICENSE` at the repository root. Every first-party
`.rs`, `.swift`, `.sh`, and `.py` file carries an SPDX header, and
`ci/guard-spdx-headers.sh` fails the build if any header is missing:

```
SPDX-License-Identifier: AGPL-3.0-only
```

Prose files (documentation and READMEs) are covered by the root `LICENSE` rather
than per-file headers.

!!! info "What AGPL-3.0 means in practice"

    AGPL-3.0 is the GPL with a network interaction clause. If you modify astar
    and allow others to interact with it **over a network** (such as a hosted
    node, web frontend, or service), those users are entitled to the
    corresponding source of your modified version, not only recipients of a
    distributed binary.

    Running an unmodified copy of astar for yourself or on your own node carries
    no source-distribution obligation.

    This is a summary, not legal advice. Refer to the `LICENSE` file for the
    binding terms.

## Third-party components

The repository paths and upstream dependencies below (plus a system `libcodec2`
if the opt-in `codec2-runtime` feature loads one) are **not** AGPL-3.0. This
table matches `README.md`; if the two ever diverge, the license files shipped
alongside the code take precedence.

| Path or crate | Component | License |
|---|---|---|
| `vendor/ambe-thumbdv` | ThumbDV / DV3000 AMBE driver | MIT **OR** Apache-2.0 |
| `vendor/codec2` / system `libcodec2` | The optional Codec 2 reference vocoder for M17 (the `codec2` crate, vendored unmodified). astar's own M17 codec, `crates/astar-codec2`, is AGPL-3.0-only and needs none of this. Opt-in features only | `LGPL-2.1-only AND MIT` / LGPL-2.1 |
| `vendor/ham-digital-modes-ambe` | Bruce Perens' software D-Star vocoder (AMBE 3600×2400), without its AMBE+2 code. Linked into the macOS app and astar-server's static release | `LGPL-3.0-or-later` |
| `vendor/mp3lame-sys`, `vendor/mp3lame-encoder` | LAME, the MP3 encoder behind astar-server's `/stream.mp3`. Only in the opt-in `stream-mp3` feature | LAME itself LGPL-2.0-or-later; the two Rust crates LGPL-3.0 |
| `vendor/sstv` | A patched fork of the `sstv` crate, an SSTV encoder and decoder. Linked into the macOS app and the net recorder for its de-jitter. The macOS app also carries its encoder, which sends pictures | MIT |
| `apps/gui/assets/fonts` | The Inter typeface, bundled with the Iced client | SIL Open Font License 1.1 (`LICENSE-Inter.txt`) |
| `assets/fonts` | The Inter typeface, drawn into the net recorder's video frames | SIL Open Font License 1.1 (`OFL.txt`) |
| `harness/asterisk_parity/c_iaxclient/vendored/libiax2` | Historical C libiax2, used only as a parity reference by the test harness and never linked into a shipped binary | GPL v2 (`COPYING`) / LGPL v2 (`COPYING.LIB`) |
| `nnnoiseless` crate | RNNoise mic noise reduction, compiled into every build | BSD-3-Clause |
| `oxideav-gsm` crate | GSM 06.10, the EchoLink voice codec, also used for GSM-only AllStar nodes | MIT |
| `slowrx` crate | SSTV picture decoding, a Rust port of Oona Räisänen's slowrx | MIT, port of ISC-licensed slowrx |
| `tiny-skia`, `ab_glyph`, `rml_rtmp` crates | Drawing, text, and live streaming for the net recorder's video | BSD-3-Clause, Apache-2.0, MIT |
| `subtle` crate | Constant-time comparison of IAX2 authentication answers, in every build | BSD-3-Clause |

### `nnnoiseless` (RNNoise)

Microphone noise reduction uses `nnnoiseless`, a pure-Rust port of Xiph's
RNNoise. It is a standard crates.io dependency rather than vendored source, and
its ~87 KB model is compiled in as a `const` array with no external runtime
files to bundle or sign.

BSD-3-Clause is GPL-compatible, so shipped astar binaries are distributable
under the AGPL. Attribution requires five copyright notices together: the Rust
port, Mozilla-era RNNoise, Jean-Marc Valin's original work, the Xiph.Org
Foundation (named in the no-endorsement clause), and Mark Borgerding's KISS FFT.
All five notices and the full license text are included in
`LICENSE-EXCEPTIONS.md` §3.

### `vendor/ambe-thumbdv`

`vendor/ambe-thumbdv` is the ThumbDV / DV3000 AMBE vocoder driver for D-Star
hardware. It is **dual-licensed MIT OR Apache-2.0**.

It lives under `vendor/` rather than `crates/` to make the license boundary
explicit in the directory layout, and its `Cargo.toml` declares its license
directly instead of inheriting from the workspace. Its notices are:

* `vendor/ambe-thumbdv/LICENSE-MIT`
* `vendor/ambe-thumbdv/LICENSE-APACHE`
* `vendor/ambe-thumbdv/VENDORED.md` (upstream repository, exact vendored
  revision, and rationale)

This crate is also copyright Rob Ludwick and is permissively licensed so it can
be reused outside AGPL projects.

### `vendor/codec2`

`vendor/codec2` is the optional Codec 2 reference for M17 (astar's default M17
codec is its own AGPL `crates/astar-codec2`), packaged as the pure-Rust
`codec2` crate (version 0.3.1), licensed **LGPL-2.1-only AND MIT**. Its source
files are unmodified from upstream; any additions are documented in
`VENDORED.md`.

It is built only when the opt-in `codec2-static` feature is enabled (used by the
macOS app and `just server-release`, not by a default `cargo build`), and it is
used only when someone chooses the reference in the vocoder settings. Because
the shipped builds link it statically, the library source is included in this repository so
anyone can modify and rebuild it. Its notices are:

* `vendor/codec2/LICENSE-LGPL-2.1`
* `vendor/codec2/VENDORED.md` (upstream crate and repository, exact version,
  commit, checksum, and update procedure)
* `LICENSE-EXCEPTIONS.md` §2 (LGPL notices and relink offer)

### `vendor/ham-digital-modes-ambe`

`vendor/ham-digital-modes-ambe` is Bruce Perens' software vocoder for D-Star
AMBE 3600×2400, extracted from `BrucePerens/hams_open` at a pinned commit and
licensed **LGPL-3.0-or-later**. Upstream's AMBE+2 code (used by DMR, NXDN, and
System Fusion, which remains patented) was removed, and `lib.rs` and
`Cargo.toml` were replaced; all other files are unchanged from upstream.

It is enabled by the `dstar-soft-ambe` feature, which is on in the macOS app and
`astar-server` static releases and off in a default `cargo build`. Because both
link it statically, the source is included in this repository for modification
and rebuilding. D-Star uses it only when explicitly selected by the operator;
hardware dongles remain the default. Its notices are:

* `vendor/ham-digital-modes-ambe/LICENSE`, `LICENSE-LGPL-3.0.txt`,
  `LICENSE-GPL-3.0.txt`
* `vendor/ham-digital-modes-ambe/VENDORED.md` (provenance, pinned commit,
  changes, and the ISC notices for mbelib and DSD whose tables it uses)
* `LICENSE-EXCEPTIONS.md` §9 (LGPL notices, relinking terms, and patent
  rationale)

### `vendor/sstv`

`vendor/sstv` is a fork of the `sstv` crate (version 0.3.1) by Tobias Klockau,
which implements SSTV (slow-scan television) encoding and decoding. It is
licensed **MIT**, including astar's changes.

astar forked it primarily for its **de-jitter** step, which realigns scan lines
affected by network gaps and timing drift before `slowrx` decodes the image.
`astar-sstv` links the fork for this purpose, so the macOS app and
`astar-netrec` include it. The crate's own decoder is compiled in but unused by
shipped builds.

The macOS app also carries the fork's **encoder**, which turns an image into the
tones that [Send Picture](../macos/sstv.md#sending-a-picture) transmits. The
encoder is behind the fork's `encode` feature, which only `astar-station`'s
`sstv-tx` feature turns on, and `just xcframework` is the one shipped build that
asks for `sstv-tx` (`ASTAR_SSTV_TX=0` leaves it out). `astar-netrec` and
`astar-server` do not carry the encoder, and `ci/guard-sstv.sh` fails if a build
recipe would put it there. Its notices are:

* `vendor/sstv/LICENSE`
* `vendor/sstv/VENDORED.md` (upstream repository, forked revision, and all
  patches)
* `LICENSE-EXCEPTIONS.md` §14 (notice and component usage)

### `apps/gui/assets/fonts`

The Iced client bundles the **Inter** typeface under the SIL Open Font License
1.1. The license text is shipped in `apps/gui/assets/fonts/LICENSE-Inter.txt`.

### `harness/asterisk_parity/c_iaxclient/vendored/libiax2`

A snapshot of the historical C `libiax2` library kept for parity testing against
astar's framing. It is **GPL v2 / LGPL v2** (`COPYING` and `COPYING.LIB` in that
directory) and is never linked into any shipped astar binary.

## Third-party dependencies

astar depends on Rust crates licensed under their own (mostly MIT and
Apache-2.0) terms. Run `cargo metadata` for the complete list in any checkout.

## No warranty

As stated in the license, this software comes with **absolutely no warranty**.
It keys radio transmitters; you are the licensed operator and are responsible
for all emissions from your station.
