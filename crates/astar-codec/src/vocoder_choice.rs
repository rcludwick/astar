// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.
//! The D-Star vocoder choice (astar-dstar-perens): the AMBE dongle, or the
//! software vocoder.
//!
//! **D-Star only, by construction.** D-Star's AMBE 3600x2400 is out of patent,
//! so a software implementation may ship. DMR, NXDN and System Fusion use
//! AMBE+2, which still reads on US 8,359,197 until 2028-05-20, so they are
//! hardware-only and there is deliberately no type here that could carry a
//! choice for them. The opener enforces the same rule a second time
//! ([`crate::ambe::software_backend_permitted`]).
//!
//! Compiled into every build — the enum is how configuration names the
//! choice — whether or not the software vocoder itself
//! (`dstar-soft-ambe`) is.
//!
//! Also here: [`M17Vocoder`], M17's Codec 2 choice (astar's own, the
//! default, or the LGPL reference), and [`P25Vocoder`].

/// Which vocoder a D-Star session runs its voice through.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Hash)]
pub enum DstarVocoder {
    /// The `ThumbDV` / `DVstick` dongle. The default, everywhere.
    #[default]
    Dongle,
    /// The software vocoder (Bruce Perens' AMBE 3600x2400). Usable only in a
    /// build with the `dstar-soft-ambe` feature; see
    /// [`software_dstar_vocoder_compiled`].
    Software,
    /// Gregg Wonderly's vocals vocoder. EXPERIMENTAL and not shipped: usable
    /// only in a build that links the real crate; see [`vocals_compiled`].
    Vocals,
}

impl DstarVocoder {
    /// A stable lowercase name: the `node.toml` value, the C-ABI string and
    /// the macOS preference value. Treat these as fixed.
    #[must_use]
    pub const fn as_str(self) -> &'static str {
        match self {
            Self::Dongle => "dongle",
            Self::Software => "software",
            Self::Vocals => "vocals",
        }
    }

    /// Parse [`Self::as_str`]'s spelling, exactly. Anything else is `None`:
    /// a misspelt choice must be an error, not a silent dongle.
    #[must_use]
    pub fn parse(s: &str) -> Option<Self> {
        match s {
            "dongle" => Some(Self::Dongle),
            "software" => Some(Self::Software),
            "vocals" => Some(Self::Vocals),
            _ => None,
        }
    }
}

/// `true` when this build contains the software D-Star vocoder (the
/// `dstar-soft-ambe` feature of `astar-codec`). On in every shipped build —
/// the macOS app and astar-server's release — and off in a plain
/// `cargo build`.
#[must_use]
pub const fn software_dstar_vocoder_compiled() -> bool {
    cfg!(feature = "dstar-soft-ambe")
}

/// `true` when this build links the real vocals crate: the `vocals` feature
/// AND the overlay (`cfg(astar_vocals)`, set by build.rs). The bare feature
/// links only an empty stub, so it does not count.
#[must_use]
pub const fn vocals_compiled() -> bool {
    cfg!(astar_vocals)
}

/// Which vocoder a P25 Phase 1 session decodes its voice with. P25 is
/// receive only and has no dongle path, so the choice is the OP25 software
/// IMBE vocoder or, in a build that links it, vocals.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Hash)]
pub enum P25Vocoder {
    /// Pavel Yazev's OP25 IMBE vocoder. The default.
    #[default]
    Op25,
    /// Gregg Wonderly's vocals vocoder. EXPERIMENTAL and not shipped; see
    /// [`vocals_compiled`].
    Vocals,
}

impl P25Vocoder {
    /// A stable lowercase name. Treat these as fixed.
    #[must_use]
    pub const fn as_str(self) -> &'static str {
        match self {
            Self::Op25 => "op25",
            Self::Vocals => "vocals",
        }
    }

    /// Parse [`Self::as_str`]'s spelling, exactly; anything else is `None`.
    #[must_use]
    pub fn parse(s: &str) -> Option<Self> {
        match s {
            "op25" => Some(Self::Op25),
            "vocals" => Some(Self::Vocals),
            _ => None,
        }
    }
}

/// What a P25 session says when vocals was chosen but this build does not
/// contain it: it decodes with OP25 IMBE instead.
pub const VOCALS_NOT_COMPILED_P25: &str = "vocals isn't in this build; using OP25 IMBE.";

/// What a D-Star connect says when vocals was chosen but this build does not
/// contain it. Never a silent fallback to another vocoder.
pub const VOCALS_NOT_COMPILED_DSTAR: &str = "Gregg Wonderly's vocals vocoder isn't in this build of astar (the vocals feature is off). Choose another D-Star vocoder in Settings → Vocoders.";

/// What a D-Star connect says when the software vocoder was chosen but this
/// build does not contain it. Never a silent fallback to the dongle.
pub const SOFTWARE_DSTAR_VOCODER_NOT_COMPILED: &str = "The software D-Star vocoder isn't in this build of astar (the dstar-soft-ambe feature is off). Choose the dongle in Settings → Vocoders.";

/// What a D-Star connect with the dongle chosen and NOTHING trusted says, in
/// a build that has the software vocoder: the generic
/// [`NO_TRUSTED_VOCODER`](crate::vocoder_trust::NO_TRUSTED_VOCODER) sentence,
/// plus the other way to get D-Star going. It starts with the same words, so
/// a front-end that offers "Open Vocoder Settings…" on that sentence still
/// does. Never an automatic switch: the operator chooses.
pub const NO_TRUSTED_VOCODER_DSTAR: &str = "No trusted vocoder — add one in Settings → Hardware, or switch D-Star to the software vocoder in Settings → Vocoders";

/// Which Codec 2 implementation an M17 session runs its voice through.
///
/// Both speak the same 3200 bit/s frame, so the choice never changes what
/// goes on the air or who can hear it; it changes only whose code does the
/// work, and under which licence.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Hash)]
pub enum M17Vocoder {
    /// astar's own pure-Rust Codec 2 3200 (`astar-codec2`, AGPL, no LGPL
    /// code). The default, and compiled into every build.
    #[default]
    Native,
    /// The Codec 2 reference (LGPL): a system `libcodec2` loaded at run time
    /// (`codec2-runtime`), else the linked `codec2` crate (`codec2-static`).
    /// Usable only where one of those is compiled in and, for the runtime
    /// one, installed; never a silent fallback to [`Self::Native`].
    Reference,
}

impl M17Vocoder {
    /// A stable lowercase name: the `node.toml` value, the C-ABI string and
    /// the macOS preference value. Treat these as fixed.
    #[must_use]
    pub const fn as_str(self) -> &'static str {
        match self {
            Self::Native => "astar",
            Self::Reference => "codec2",
        }
    }

    /// Parse [`Self::as_str`]'s spelling, exactly. Anything else is `None`:
    /// a misspelt choice must be an error, not a silent default.
    #[must_use]
    pub fn parse(s: &str) -> Option<Self> {
        match s {
            "astar" => Some(Self::Native),
            "codec2" => Some(Self::Reference),
            _ => None,
        }
    }
}

/// What an M17 connect says when the Codec 2 reference was chosen but no
/// reference backend could be opened: neither is compiled in, or only the
/// run-time loader is and no system `libcodec2` was found. Never a silent
/// fallback to astar's own codec.
pub const REFERENCE_CODEC2_UNAVAILABLE: &str = "The Codec 2 reference library (LGPL) isn't available: this build of astar doesn't link it and no system libcodec2 was found. Choose astar's own Codec 2 for M17 in Settings → Vocoders (node.toml: [vocoder] m17 = \"astar\").";

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_dongle_is_the_default() {
        assert_eq!(DstarVocoder::default(), DstarVocoder::Dongle);
    }

    #[test]
    fn names_round_trip_and_nothing_else_parses() {
        for v in [
            DstarVocoder::Dongle,
            DstarVocoder::Software,
            DstarVocoder::Vocals,
        ] {
            assert_eq!(DstarVocoder::parse(v.as_str()), Some(v));
        }
        for bad in [
            "", "Dongle", "SOFTWARE", "hardware", "auto", "thumbdv", " dongle", "Vocals", "vocal",
        ] {
            assert_eq!(DstarVocoder::parse(bad), None, "{bad:?}");
        }
    }

    #[test]
    fn the_dstar_refusal_extends_the_generic_one() {
        assert!(NO_TRUSTED_VOCODER_DSTAR.starts_with(crate::vocoder_trust::NO_TRUSTED_VOCODER));
        assert!(NO_TRUSTED_VOCODER_DSTAR.contains("software vocoder"));
    }

    #[test]
    fn vocals_compiled_follows_the_real_crate() {
        // The real crate is linked only when build.rs sets `astar_vocals`
        // (feature on AND the overlay active), not on the bare feature.
        assert_eq!(vocals_compiled(), cfg!(astar_vocals));
    }

    #[test]
    fn compiled_flag_follows_the_feature() {
        assert_eq!(
            software_dstar_vocoder_compiled(),
            cfg!(feature = "dstar-soft-ambe")
        );
    }

    #[test]
    fn p25_names_round_trip_and_nothing_else_parses() {
        for v in [P25Vocoder::Op25, P25Vocoder::Vocals] {
            assert_eq!(P25Vocoder::parse(v.as_str()), Some(v));
        }
        for bad in ["", "OP25", "yazev", "software", " vocals"] {
            assert_eq!(P25Vocoder::parse(bad), None, "{bad:?}");
        }
    }

    #[test]
    fn m17_default_is_astars_own_codec() {
        assert_eq!(M17Vocoder::default(), M17Vocoder::Native);
        assert_eq!(M17Vocoder::default().as_str(), "astar");
    }

    #[test]
    fn m17_names_round_trip_and_nothing_else_parses() {
        assert_eq!(M17Vocoder::Native.as_str(), "astar");
        assert_eq!(M17Vocoder::Reference.as_str(), "codec2");
        for v in [M17Vocoder::Native, M17Vocoder::Reference] {
            assert_eq!(M17Vocoder::parse(v.as_str()), Some(v));
        }
        for bad in [
            "",
            "Astar",
            "CODEC2",
            "native",
            "reference",
            "lgpl",
            " astar",
            "codec2 ",
            "codec",
        ] {
            assert_eq!(M17Vocoder::parse(bad), None, "{bad:?}");
        }
    }

    #[test]
    fn p25_default_is_op25() {
        assert_eq!(P25Vocoder::default(), P25Vocoder::Op25);
    }
}
