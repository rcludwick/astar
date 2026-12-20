// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.
//! Audio codecs used over IAX2.

pub mod dtmf;

#[cfg(feature = "g711")]
pub mod g711;

/// GSM 06.10 full-rate — EchoLink's voice codec and IAX2's GSM format. A
/// thin wrapper over the pure-Rust, MIT `oxideav-gsm`; see
/// `LICENSE-EXCEPTIONS.md` §8.
#[cfg(feature = "gsm")]
pub mod gsm;

/// Codec 2 speech vocoder (iax-f2b8): astar's own pure-Rust Codec 2 3200
/// (`astar-codec2`, always compiled in, M17's default), plus the LGPL
/// reference backends — runtime `dlopen` loader and static linked crate —
/// neither of which is in this crate's default features; see the licensing
/// note at the top of the module for why.
pub mod codec2;

/// AMBE vocoder backend for D-Star (iax-a9d4): a ThumbDV hardware dongle
/// (`ambe-hw`). It is not in this crate's default features; see the
/// licensing/feature note at the top of the module for why.
#[cfg(feature = "ambe-hw")]
pub mod ambe;

/// The AMBE-3003 (`DVstick` 33): three AMBE-3000 channels behind one port,
/// each a vocoder of its own. Ported from unamblify; see the module doc.
#[cfg(feature = "ambe-hw")]
pub mod ambe3003;

/// The vocoder pool: every trusted stick as slots (one per AMBE-3000, three
/// per AMBE-3003), handed out one stream at a time.
#[cfg(feature = "ambe-hw")]
pub mod vocoder_pool;

/// Simulated AMBE-3000 and AMBE-3003 chips for the hardware-free tests.
#[cfg(all(test, feature = "ambe-hw"))]
pub(crate) mod ambe_sim;
/// Which vocoder D-Star uses: the dongle (the default) or, in a build with
/// the opt-in `dstar-soft-ambe` feature, the software one. Always compiled, so
/// configuration can name the choice in every build. D-Star only: there is no
/// such choice for DMR, NXDN or System Fusion.
pub mod vocoder_choice;

/// The software D-Star vocoder (`dstar-soft-ambe`, off by default): Bruce
/// Perens' AMBE 3600x2400 behind [`ambe::AmbeStream`]. D-Star only.
#[cfg(feature = "dstar-soft-ambe")]
pub(crate) mod ambe_soft;

/// P25 Phase 1 voice: the software IMBE vocoder (`p25-soft-imbe`, off by
/// default; GPL-3.0-or-later, `LICENSE-EXCEPTIONS.md` §15). P25 Phase 1
/// only: there is no dongle path and no AMBE+2.
#[cfg(feature = "p25-soft-imbe")]
pub mod p25;

/// EXPERIMENTAL, NOT SHIPPED: Gregg Wonderly's vocals vocoder (`vocals`, off
/// by default). The only file that names the `vocals` crate. Real only in
/// `ASTAR_VOCALS=1` builds (`ci/vocals-overlay.sh`); otherwise the feature
/// links an empty stub and [`vocals_backend`] reports nothing linked.
#[cfg(feature = "vocals")]
pub mod vocals_backend;

/// Vocoder trust and enrolment: which AMBE sticks may be opened. Always
/// compiled, so configuration can carry it in every build.
pub mod vocoder_trust;

/// Stick kinds, the Automatic order and the stick choice. Pure: no port is
/// opened, so it is compiled in every build.
pub mod stick;

/// System Fusion DN voice: the AMBE+2 half-rate frames inside a YSF
/// payload, and the AMBE-3000 words that decode them (`iax-e8a4` §1). Pure
/// bytes in and bytes out — no hardware, so it is not `ambe-hw`-gated.
pub mod ysf;

/// NXDN voice: the four AMBE+2 half-rate frames inside a 33-byte network
/// frame. `astar-nxdn` carries the two 14-byte blocks; this is the layer
/// that reads them. Same 49-bit frame as YSF DN, so it reuses
/// [`ysf::DnFrame`] and [`ysf::ratep_dn`] rather than duplicating them.
pub mod nxdn;

/// DMR voice: the AMBE+2 full-rate frames inside an MMDVM/homebrew burst,
/// and the AMBE-3000 rate word that configures a dongle to produce them.
/// Same 72-bit channel width as D-Star and a DIFFERENT rate word — see the
/// module doc. Pure bytes in and bytes out, so it is not `ambe-hw`-gated.
pub mod dmr;

/// slin (16-bit signed linear PCM) wire framing (iax-31f7).
pub mod slin;

pub mod jitter;
