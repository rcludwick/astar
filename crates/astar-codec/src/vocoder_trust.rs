// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.
//! Vocoder trust: which AMBE vocoder sticks this machine may open, and the
//! enrolment that adds one (on-air safety).
//!
//! Not behind `ambe-hw`: station config, the C ABI and every front-end carry
//! a [`VocoderTrust`] whether or not this build can open hardware. Without
//! `ambe-hw`, listing returns nothing and enrolment returns
//! [`VocoderEnrolment::NotCompiled`]. Re-exported from `crate::ambe`.

use std::collections::BTreeMap;

use crate::stick::{StickChip, StickChoice, StickFamily};

/// The environment variable CLI tools read their vocoder trust list from:
/// comma-separated USB serial numbers, e.g. `ASTAR_VOCODER_SERIALS=A1B2,C3D4`,
/// with `=AMBE3003` after a `DVstick` 33's (`A1B2,C3D4=AMBE3003`).
pub const VOCODER_SERIALS_ENV: &str = "ASTAR_VOCODER_SERIALS";

/// What a front-end shows when a hardware-vocoder connect is refused because
/// nothing is trusted.
pub const NO_TRUSTED_VOCODER: &str = "No trusted vocoder — add one in Settings → Hardware";

/// The USB serial numbers of the vocoder sticks this machine may open.
///
/// # ON-AIR SAFETY
///
/// FTDI's `0403:6015` covers `DVstick`s, `ThumbDV`s and a great many CAT/PTT
/// cables alike, and opening a tty raises DTR/RTS. So **the engine opens a
/// vocoder port only when its USB serial number is in this list.** An empty
/// list means no hardware vocoder at all: every opener returns `None` without
/// enumerating, let alone opening, anything. `IAX_THUMBDV_PORT` narrows within
/// the list and can never widen it.
///
/// There is no global or ambient trust: every opener takes one of these
/// explicitly. Serials get onto the list only through enrolment
/// ([`enrol_vocoder`]), which is always a user action.
///
/// # Entries and the AMBE-3003 tag
///
/// The text form of an entry is a bare serial (`TESTSER1`) for an
/// AMBE-3000 stick, or `SERIAL=AMBE3003` for a stick whose enrolment PRODID
/// was `AMBE3003*` (a `DVstick` 33). The tag lands in
/// [`VocoderTrust::chips`], as a chip recorded by [`VocoderTrust::with_chip`]
/// does. Only a serial whose chip is an AMBE-3003 is ever opened as
/// a three-channel AMBE-3003: at 921 600 baud, with RTS/CTS flow control
/// switched on after its handshake. The tag never widens the list — a tagged
/// serial is a trusted serial like any other — it only says how to drive it.
/// [`VocoderEnrolment::trust_entry`] produces the right entry, and
/// [`VocoderTrust::entries`] gives the list back in that form.
#[derive(Debug, Clone, Default, PartialEq, Eq, Hash)]
pub struct VocoderTrust {
    /// Trusted USB serial numbers, trimmed, non-empty, de-duplicated.
    pub serials: Vec<String>,
    /// The chip of each trusted serial, where known: from an entry's
    /// `=AMBE3003` tag, or recorded from an enrolment PRODID
    /// ([`VocoderTrust::with_chip`]). A serial with no entry is a 3000 (see
    /// [`VocoderTrust::chip_of`]).
    pub chips: BTreeMap<String, StickChip>,
    /// Which stick the user chose; Automatic by default.
    pub choice: StickChoice,
}

/// The tag an entry carries after `=` for an AMBE-3003 stick.
pub const AMBE3003_TAG: &str = "AMBE3003";

impl VocoderTrust {
    /// Trust exactly `entries` (trimmed; empty entries and repeats dropped).
    /// Each entry is a serial, or `SERIAL=AMBE3003…` for a `DVstick` 33 (see
    /// the type's docs); any other `=` tag is ignored and the serial is
    /// trusted as a single-channel stick.
    pub fn new<I, S>(entries: I) -> Self
    where
        I: IntoIterator<Item = S>,
        S: AsRef<str>,
    {
        let mut out = VocoderTrust::default();
        for e in entries {
            let e = e.as_ref().trim();
            let (serial, tag) = match e.split_once('=') {
                Some((s, t)) => (s.trim(), Some(t.trim())),
                None => (e, None),
            };
            if serial.is_empty() {
                continue;
            }
            if !out.serials.iter().any(|o| o == serial) {
                out.serials.push(serial.to_string());
            }
            let is_3003 = tag.is_some_and(|t| t.to_ascii_uppercase().starts_with(AMBE3003_TAG));
            if is_3003 {
                out.chips.insert(serial.to_string(), StickChip::Ambe3003);
            }
        }
        out
    }

    /// Trust nothing: no hardware vocoder will be opened.
    #[must_use]
    pub fn none() -> Self {
        Self::default()
    }

    /// Parse a list separated by commas, whitespace or newlines.
    #[must_use]
    pub fn parse_list(list: &str) -> Self {
        Self::new(list.split(|c: char| c == ',' || c.is_whitespace()))
    }

    /// The trust list from [`VOCODER_SERIALS_ENV`]; empty when it is unset.
    /// For CLI tools only — the app and the node pass their configured list.
    #[must_use]
    pub fn from_env() -> Self {
        std::env::var(VOCODER_SERIALS_ENV)
            .map(|v| Self::parse_list(&v))
            .unwrap_or_default()
    }

    /// `true` when nothing is trusted.
    #[must_use]
    pub fn is_empty(&self) -> bool {
        self.serials.is_empty()
    }

    /// `true` when `serial` (trimmed) is trusted.
    #[must_use]
    pub fn contains(&self, serial: &str) -> bool {
        let serial = serial.trim();
        self.serials.iter().any(|s| s == serial)
    }

    /// Record the chip `prodid` names for a trusted `serial`. Ignored when
    /// the prodid is not an AMBE-3000/3003 or the serial is not trusted.
    #[must_use]
    pub fn with_chip(mut self, serial: &str, prodid: &str) -> Self {
        if let Some(chip) = StickChip::from_prodid(prodid)
            && self.contains(serial)
        {
            self.chips.insert(serial.trim().to_string(), chip);
        }
        self
    }

    /// Set the stick choice.
    #[must_use]
    pub fn with_choice(mut self, choice: StickChoice) -> Self {
        self.choice = choice;
        self
    }

    /// The recorded chip for `serial`, else an AMBE-3000: only 3000s could
    /// be trusted before chips were recorded.
    #[must_use]
    pub fn chip_of(&self, serial: &str) -> StickChip {
        self.chips
            .get(serial.trim())
            .copied()
            .unwrap_or(StickChip::Ambe3000)
    }

    /// `true` when `serial` is trusted **and** its chip is an AMBE-3003
    /// (tagged `=AMBE3003`, or recorded by [`VocoderTrust::with_chip`]).
    #[must_use]
    pub fn is_ambe3003(&self, serial: &str) -> bool {
        self.contains(serial) && self.chip_of(serial) == StickChip::Ambe3003
    }

    /// The list in its text form, one entry per serial: bare, or
    /// `SERIAL=AMBE3003` for a `DVstick` 33. [`VocoderTrust::new`] reads it
    /// back to an equal list (the choice is not part of it).
    #[must_use]
    pub fn entries(&self) -> Vec<String> {
        self.serials
            .iter()
            .map(|s| {
                if self.is_ambe3003(s) {
                    format!("{s}={AMBE3003_TAG}")
                } else {
                    s.clone()
                }
            })
            .collect()
    }
}

/// The trust-list entry for `serial` whose enrolment PRODID was `prodid`:
/// `SERIAL=AMBE3003` for an `AMBE3003*` chip, the bare serial otherwise.
#[must_use]
pub fn trust_entry(serial: &str, prodid: &str) -> String {
    if prodid.starts_with(AMBE3003_TAG) {
        format!("{}={AMBE3003_TAG}", serial.trim())
    } else {
        serial.trim().to_string()
    }
}

/// An FT-X-class port that could be enrolled: its USB serial number and the
/// path it enumerates as. Listing never opens it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct VocoderCandidate {
    /// USB serial number — what trust is recorded against.
    pub serial: String,
    /// OS port path, for display.
    pub port: String,
    /// The USB product string, when the device reports one.
    pub product: Option<String>,
    /// USB vendor id.
    pub vid: u16,
    /// USB product id.
    pub pid: u16,
    /// Who made the stick.
    pub family: StickFamily,
}

/// Every FT-X-class port with a USB serial number, for an "Add vocoder…"
/// picker. **Enumeration only: no port is opened.** Empty without the
/// `ambe-hw` feature.
#[must_use]
pub fn list_vocoder_candidates() -> Vec<VocoderCandidate> {
    #[cfg(feature = "ambe-hw")]
    {
        ambe_thumbdv::SerialTransport::list_candidates()
            .into_iter()
            .map(|c| VocoderCandidate {
                serial: c.serial,
                port: c.port,
                product: c.product,
                vid: c.vid,
                pid: c.pid,
                family: c.family.into(),
            })
            .collect()
    }
    #[cfg(not(feature = "ambe-hw"))]
    {
        Vec::new()
    }
}

/// Model label recorded for an enrolled `AMBE3000*` stick.
pub const MODEL_AMBE3000: &str = "DVstick 30 / ThumbDV-class";
/// Model label recorded for an enrolled `AMBE3003*` stick: three AMBE-3000
/// channels behind one port, each a vocoder slot of its own.
pub const MODEL_AMBE3003: &str = "DVstick 33 / AMBE-3003";
/// Model label for a xombe stick answering as an AMBE-3000R.
pub const MODEL_XOMBE_3000: &str = "xombe stick (AMBE-3000R emulation)";
/// Model label for a xombe stick answering as an AMBE-3003.
pub const MODEL_XOMBE_3003: &str = "xombe stick (AMBE-3003 emulation)";

/// The outcome of [`enrol_vocoder`].
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum VocoderEnrolment {
    /// An `AMBE3000*` or `AMBE3003*` chip answered: add
    /// [`trust_entry`](VocoderEnrolment::trust_entry) to the trust list, and
    /// record `prodid` and `model` alongside it.
    Trusted {
        /// USB serial number to trust.
        serial: String,
        /// The port it answered on.
        port: String,
        /// PRODID as reported (e.g. `AMBE3000R`).
        prodid: String,
        /// [`MODEL_AMBE3000`] or [`MODEL_AMBE3003`].
        model: String,
    },
    /// Some other DVSI part answered (an `AMBE*` PRODID that is neither an
    /// AMBE-3000 nor an AMBE-3003, e.g. `AMBE4020`). Recognised as a vocoder
    /// chip astar cannot drive, so it is **not** to be trusted.
    Unsupported {
        /// USB serial number.
        serial: String,
        /// The port it answered on.
        port: String,
        /// PRODID as reported.
        prodid: String,
        /// `DVSI <prodid>`, for display.
        model: String,
    },
    /// Something answered the AMBE protocol with a PRODID that is not a DVSI
    /// part at all.
    WrongDevice {
        /// USB serial number.
        serial: String,
        /// The port.
        port: String,
        /// PRODID as reported.
        prodid: String,
    },
    /// The port opened but nothing answered as an AMBE chip (timeout or
    /// garbage). It may be a CAT cable. Refused.
    NoAnswer {
        /// USB serial number.
        serial: String,
        /// The port.
        port: String,
    },
    /// The port would not open (busy, gone, permission), or its DTR/RTS
    /// could not be driven low. Refused; nothing was written.
    OpenFailed {
        /// USB serial number.
        serial: String,
        /// The port.
        port: String,
        /// The OS error, for display.
        reason: String,
    },
    /// No FT-X-class port with that serial number is attached.
    NotFound {
        /// The serial asked for.
        serial: String,
    },
    /// This build has no hardware vocoder support (`ambe-hw` off).
    NotCompiled,
}

impl VocoderEnrolment {
    /// `true` only for [`VocoderEnrolment::Trusted`].
    #[must_use]
    pub fn is_trusted(&self) -> bool {
        matches!(self, VocoderEnrolment::Trusted { .. })
    }

    /// The entry to add to the trust list, for [`VocoderEnrolment::Trusted`]
    /// only: the bare serial for an AMBE-3000, `SERIAL=AMBE3003` for a
    /// `DVstick` 33 (see [`trust_entry`]).
    #[must_use]
    pub fn trust_entry(&self) -> Option<String> {
        match self {
            VocoderEnrolment::Trusted { serial, prodid, .. } => Some(trust_entry(serial, prodid)),
            _ => None,
        }
    }

    /// The serial this outcome is about (`None` only for `NotCompiled`).
    #[must_use]
    pub fn serial(&self) -> Option<&str> {
        match self {
            VocoderEnrolment::Trusted { serial, .. }
            | VocoderEnrolment::Unsupported { serial, .. }
            | VocoderEnrolment::WrongDevice { serial, .. }
            | VocoderEnrolment::NoAnswer { serial, .. }
            | VocoderEnrolment::OpenFailed { serial, .. }
            | VocoderEnrolment::NotFound { serial } => Some(serial),
            VocoderEnrolment::NotCompiled => None,
        }
    }

    /// The port that was probed, when one was.
    #[must_use]
    pub fn port(&self) -> Option<&str> {
        match self {
            VocoderEnrolment::Trusted { port, .. }
            | VocoderEnrolment::Unsupported { port, .. }
            | VocoderEnrolment::WrongDevice { port, .. }
            | VocoderEnrolment::NoAnswer { port, .. }
            | VocoderEnrolment::OpenFailed { port, .. } => Some(port),
            VocoderEnrolment::NotFound { .. } | VocoderEnrolment::NotCompiled => None,
        }
    }

    /// The PRODID the chip reported, when it answered.
    #[must_use]
    pub fn prodid(&self) -> Option<&str> {
        match self {
            VocoderEnrolment::Trusted { prodid, .. }
            | VocoderEnrolment::Unsupported { prodid, .. }
            | VocoderEnrolment::WrongDevice { prodid, .. } => Some(prodid),
            _ => None,
        }
    }

    /// The model label, for `Trusted` and `Unsupported`.
    #[must_use]
    pub fn model(&self) -> Option<&str> {
        match self {
            VocoderEnrolment::Trusted { model, .. }
            | VocoderEnrolment::Unsupported { model, .. } => Some(model),
            _ => None,
        }
    }

    /// A stable lowercase tag for this outcome, for JSON across the C ABI.
    #[must_use]
    pub const fn as_str(&self) -> &'static str {
        match self {
            VocoderEnrolment::Trusted { .. } => "trusted",
            VocoderEnrolment::Unsupported { .. } => "unsupported",
            VocoderEnrolment::WrongDevice { .. } => "wrong_device",
            VocoderEnrolment::NoAnswer { .. } => "no_answer",
            VocoderEnrolment::OpenFailed { .. } => "open_failed",
            VocoderEnrolment::NotFound { .. } => "not_found",
            VocoderEnrolment::NotCompiled => "not_compiled",
        }
    }

    /// One operator-facing sentence saying what happened and why.
    #[must_use]
    pub fn message(&self) -> String {
        match self {
            VocoderEnrolment::Trusted { prodid, model, .. } if prodid.starts_with(AMBE3003_TAG) => {
                format!("Added: {model} ({prodid}), three vocoder channels.")
            }
            VocoderEnrolment::Trusted { prodid, model, .. } => {
                format!("Added: {model} ({prodid}).")
            }
            VocoderEnrolment::Unsupported { prodid, model, .. } if model == MODEL_XOMBE_3003 => {
                format!(
                    "This is a {model} ({prodid}), which astar does not support yet. It was \
                     not added."
                )
            }
            VocoderEnrolment::Unsupported { prodid, .. } => format!(
                "This is a DVSI {prodid}, a vocoder chip astar cannot drive (it supports the \
                 AMBE-3000 and the AMBE-3003). It was not added."
            ),
            VocoderEnrolment::WrongDevice { prodid, .. } => format!(
                "This device answered as {prodid}, which is not an AMBE vocoder. It was not \
                 added."
            ),
            VocoderEnrolment::NoAnswer { port, .. } => format!(
                "Nothing at {port} answered as a vocoder. It may be a radio's CAT/PTT cable; it \
                 was not added."
            ),
            VocoderEnrolment::OpenFailed { port, reason, .. } => {
                format!("Could not open {port} ({reason}). It was not added.")
            }
            VocoderEnrolment::NotFound { serial } => {
                format!("No vocoder-class USB device with serial {serial} is attached.")
            }
            VocoderEnrolment::NotCompiled => {
                "This build has no hardware vocoder support.".to_string()
            }
        }
    }
}

/// Enrol the stick with USB serial `serial`: find its port among
/// [`list_vocoder_candidates`], open it, drive DTR/RTS low before writing
/// anything, ask the chip what it is, close it, and classify the reply.
///
/// The probe runs in steps, each opening and closing the port:
///
/// 1. a PRODID question at the AMBE-3003's 921 600 baud, with no flow
///    control, no zero flush and no reset
///    ([`crate::ambe3003::query_at_3003_baud_with`]);
/// 2. if an `AMBE3003*` answered that, the full AMBE-3003 probe at the same
///    rate: 350 zero bytes, RESET and `PARITYMODE 0` framed with parity (a 33
///    drops anything else until told), PRODID, then a parity RESET so the
///    chip is left as it powered up ([`crate::ambe3003::probe_3003`]). The
///    result is final: a stick that answered as a 33 is never tried at
///    another rate;
/// 3. otherwise the AMBE-3000 probe — RESET + PRODID, each bounded at
///    300 ms, at 460 800 then 230 400 baud.
///
/// The order is the iax-dv33deaf fix: anything sent to a `DVstick` 33 at
/// 460 800 or 230 400 can read as a serial break and leave it deaf until it
/// is unplugged, so a 33 must be found at its own rate before a slower one is
/// tried, and no reset is sent at 921 600 before a stick has answered there.
///
/// `AMBE3000*` and `AMBE3003*` are trusted; any other DVSI part is
/// [`VocoderEnrolment::Unsupported`].
///
/// **This is the only operation that opens a port that is not yet trusted.**
/// Call it only from an explicit user action, after the user has confirmed
/// the device is not a radio's CAT/PTT cable. It blocks for up to about four
/// seconds; call it off any UI thread. It never modifies a trust list: on
/// [`VocoderEnrolment::Trusted`] the caller records
/// [`VocoderEnrolment::trust_entry`].
#[must_use]
pub fn enrol_vocoder(serial: &str) -> VocoderEnrolment {
    #[cfg(feature = "ambe-hw")]
    {
        enrol_vocoder_with(
            serial,
            &list_vocoder_candidates(),
            ambe_thumbdv::SerialTransport::open,
        )
    }
    #[cfg(not(feature = "ambe-hw"))]
    {
        let _ = serial;
        VocoderEnrolment::NotCompiled
    }
}

/// What a PRODID string makes of an enrolment.
#[cfg(feature = "ambe-hw")]
fn classify_enrolment(
    serial: String,
    port: String,
    prodid: String,
    family: StickFamily,
) -> VocoderEnrolment {
    use ambe_thumbdv::ChipClass;
    match (ChipClass::of(&prodid), family) {
        (ChipClass::Ambe3000, _) => VocoderEnrolment::Trusted {
            serial,
            port,
            prodid,
            model: match family {
                StickFamily::Dvsi => MODEL_AMBE3000,
                StickFamily::Xombe => MODEL_XOMBE_3000,
            }
            .to_string(),
        },
        // A DVstick 33 is trusted; a xombe stick answering as an AMBE-3003
        // is recognised and refused, as before.
        (ChipClass::Ambe3003, StickFamily::Dvsi) => VocoderEnrolment::Trusted {
            serial,
            port,
            prodid,
            model: MODEL_AMBE3003.to_string(),
        },
        (ChipClass::Ambe3003, StickFamily::Xombe) => VocoderEnrolment::Unsupported {
            serial,
            port,
            prodid,
            model: MODEL_XOMBE_3003.to_string(),
        },
        (ChipClass::Other, _) if prodid.starts_with("AMBE") => VocoderEnrolment::Unsupported {
            serial,
            port,
            model: format!("DVSI {prodid}"),
            prodid,
        },
        (ChipClass::Other, _) => VocoderEnrolment::WrongDevice {
            serial,
            port,
            prodid,
        },
    }
}

/// [`enrol_vocoder`] with the candidate listing and the transport factory
/// injected — the hardware-free test seam. The factory takes `(port, baud)`
/// and must open with no flow control, as `SerialTransport::open` does.
#[cfg(feature = "ambe-hw")]
pub(crate) fn enrol_vocoder_with<T, F>(
    serial: &str,
    candidates: &[VocoderCandidate],
    mut open: F,
) -> VocoderEnrolment
where
    T: ambe_thumbdv::Transport,
    F: FnMut(&str, u32) -> std::io::Result<T>,
{
    use ambe_thumbdv::ProbeOutcome;
    let serial = serial.trim().to_string();
    let Some(cand) = candidates.iter().find(|c| c.serial == serial) else {
        return VocoderEnrolment::NotFound { serial };
    };
    let port = cand.port.clone();
    // A DVstick 33 first, at its own rate, so it never hears a slower one
    // (iax-dv33deaf). Only a stick that answered there as an AMBE-3003 gets
    // the 3003's reset handshake, and its outcome is final.
    let outcome = match crate::ambe3003::query_at_3003_baud_with(&port, &mut open) {
        ProbeOutcome::OpenFailed(e) => ProbeOutcome::OpenFailed(e),
        // A xombe stick answering as an AMBE-3003 is refused anyway, so it
        // is classified from that answer and never given the 3003 handshake.
        answered @ ProbeOutcome::Answered {
            class: ambe_thumbdv::ChipClass::Ambe3003,
            ..
        } if cand.family == StickFamily::Xombe => answered,
        ProbeOutcome::Answered {
            class: ambe_thumbdv::ChipClass::Ambe3003,
            ..
        } => crate::ambe3003::probe_3003_with(&port, &mut open),
        // Nothing at 921 600 (a DVstick 30 or ThumbDV is silent there), or
        // something that is not a 33: the AMBE-3000's rates.
        ProbeOutcome::Answered { .. } | ProbeOutcome::NoAnswer => {
            ambe_thumbdv::probe_with(&port, &mut open)
        }
    };
    match outcome {
        ProbeOutcome::Answered { prodid, .. } => {
            classify_enrolment(serial, port, prodid, cand.family)
        }
        ProbeOutcome::OpenFailed(e) => VocoderEnrolment::OpenFailed {
            serial,
            port,
            reason: e.to_string(),
        },
        ProbeOutcome::NoAnswer => VocoderEnrolment::NoAnswer { serial, port },
    }
}

#[cfg(test)]
mod vocoder_trust_tests {
    use super::{VOCODER_SERIALS_ENV, VocoderTrust};
    use crate::stick::{StickChip, StickChoice};

    #[test]
    fn trust_list_is_trimmed_and_deduplicated() {
        let t = VocoderTrust::new([" TESTSER1 ", "", "TESTSER2", "TESTSER1"]);
        assert_eq!(t.serials, vec!["TESTSER1", "TESTSER2"]);
        assert!(t.contains("TESTSER2"));
        assert!(t.contains(" TESTSER1"));
        assert!(!t.contains("CATCABLE"));
    }

    #[test]
    fn parse_list_accepts_commas_and_whitespace() {
        let t = VocoderTrust::parse_list("TESTSER1, TESTSER2\nTESTSER3,,");
        assert_eq!(t.serials, vec!["TESTSER1", "TESTSER2", "TESTSER3"]);
        assert!(VocoderTrust::parse_list(" , ").is_empty());
    }

    #[test]
    fn an_ambe3003_tag_marks_the_serial_and_round_trips() {
        let t = VocoderTrust::parse_list("TESTSER1,TESTSER3=AMBE3003, TESTSER4=ambe3003f");
        assert_eq!(t.serials, vec!["TESTSER1", "TESTSER3", "TESTSER4"]);
        assert_eq!(t.chip_of("TESTSER3"), StickChip::Ambe3003);
        assert_eq!(t.chip_of("TESTSER4"), StickChip::Ambe3003);
        assert_eq!(t.chips.len(), 2);
        assert!(t.is_ambe3003("TESTSER3"));
        assert!(!t.is_ambe3003("TESTSER1"));
        assert!(
            !t.is_ambe3003("TESTSER9"),
            "an untrusted serial is never a 3003"
        );
        assert_eq!(
            t.entries(),
            vec!["TESTSER1", "TESTSER3=AMBE3003", "TESTSER4=AMBE3003"]
        );
        assert_eq!(VocoderTrust::new(t.entries()), t);
    }

    #[test]
    fn a_tag_never_widens_the_list_and_others_are_ignored() {
        // "=AMBE3003" alone names no serial.
        assert!(VocoderTrust::parse_list("=AMBE3003").is_empty());
        let t = VocoderTrust::parse_list("TESTSER1=AMBE3000R,TESTSER1");
        assert_eq!(t.serials, vec!["TESTSER1"]);
        assert!(t.chips.is_empty());
        // A bare and a tagged spelling of one serial are one entry, a 3003.
        let t = VocoderTrust::parse_list("TESTSER3 TESTSER3=AMBE3003");
        assert_eq!(t.serials, vec!["TESTSER3"]);
        assert!(t.is_ambe3003("TESTSER3"));
    }

    #[test]
    fn trust_entries_follow_the_enrolment_prodid() {
        assert_eq!(super::trust_entry("TESTSER1", "AMBE3000R"), "TESTSER1");
        assert_eq!(
            super::trust_entry("TESTSER3", "AMBE3003F"),
            "TESTSER3=AMBE3003"
        );
    }

    #[test]
    fn the_default_trusts_nothing() {
        assert!(VocoderTrust::default().is_empty());
        assert!(VocoderTrust::none().is_empty());
        assert_eq!(VOCODER_SERIALS_ENV, "ASTAR_VOCODER_SERIALS");
    }

    #[test]
    fn a_trusted_dvstick_33_says_it_has_three_channels() {
        use super::{MODEL_AMBE3000, MODEL_AMBE3003, VocoderEnrolment};
        let thirty_three = VocoderEnrolment::Trusted {
            serial: "TESTSER3".into(),
            port: "p".into(),
            prodid: "AMBE3003F".into(),
            model: MODEL_AMBE3003.into(),
        };
        assert_eq!(
            thirty_three.message(),
            "Added: DVstick 33 / AMBE-3003 (AMBE3003F), three vocoder channels."
        );
        let thirty = VocoderEnrolment::Trusted {
            serial: "TESTSER1".into(),
            port: "p".into(),
            prodid: "AMBE3000R".into(),
            model: MODEL_AMBE3000.into(),
        };
        assert_eq!(
            thirty.message(),
            "Added: DVstick 30 / ThumbDV-class (AMBE3000R)."
        );
    }

    #[test]
    fn an_unrecorded_chip_is_a_3000() {
        let t = VocoderTrust::new(["TESTSER1", "TESTSER2"]).with_chip("TESTSER2", "AMBE3003");
        assert_eq!(t.chip_of("TESTSER1"), StickChip::Ambe3000);
        assert_eq!(t.chip_of("TESTSER2"), StickChip::Ambe3003);
        assert_eq!(t.chip_of("NOTTRUSTED"), StickChip::Ambe3000);
        assert_eq!(t.choice, StickChoice::Automatic);
    }

    #[test]
    fn with_chip_ignores_untrusted_serials() {
        let t = VocoderTrust::new(["TESTSER1"])
            .with_chip("OTHER", "AMBE3003")
            .with_chip("TESTSER1", "AMBE9999");
        assert!(t.chips.is_empty());
        let t = t.with_chip("TESTSER1", "AMBE3000R");
        assert_eq!(t.chips.get("TESTSER1"), Some(&StickChip::Ambe3000));
    }

    #[test]
    fn the_no_trust_message_points_at_hardware() {
        assert_eq!(
            super::NO_TRUSTED_VOCODER,
            "No trusted vocoder — add one in Settings → Hardware"
        );
    }

    #[test]
    fn with_choice_sets_the_choice() {
        let t = VocoderTrust::new(["TESTSER1"]).with_choice(StickChoice::Serial("TESTSER1".into()));
        assert_eq!(t.choice, StickChoice::Serial("TESTSER1".into()));
    }
}

#[cfg(all(test, feature = "ambe-hw"))]
mod enrol_family_tests {
    use super::*;
    use ambe_thumbdv::Transport;
    use std::time::Duration;

    /// Answers each write with the next canned reply. Opens nothing.
    struct Fake {
        replies: Vec<Vec<u8>>,
        pending: Option<Vec<u8>>,
    }

    impl Transport for Fake {
        fn send(&mut self, _b: &[u8]) -> std::io::Result<()> {
            self.pending = (!self.replies.is_empty()).then(|| self.replies.remove(0));
            Ok(())
        }
        fn recv_some(&mut self, buf: &mut [u8], _t: Duration) -> std::io::Result<usize> {
            Ok(self.pending.take().map_or(0, |r| {
                buf[..r.len()].copy_from_slice(&r);
                r.len()
            }))
        }
        fn deassert_control_lines(&mut self) -> std::io::Result<()> {
            Ok(())
        }
    }

    fn candidate(family: StickFamily) -> Vec<VocoderCandidate> {
        vec![VocoderCandidate {
            serial: "TESTSER1".into(),
            port: "/dev/test-TESTSER1".into(),
            product: None,
            vid: if family == crate::stick::StickFamily::Xombe {
                0x2E8A
            } else {
                0x0403
            },
            pid: if family == crate::stick::StickFamily::Xombe {
                0x0009
            } else {
                0x6015
            },
            family,
        }]
    }

    fn prodid(s: &[u8]) -> Vec<u8> {
        let len = u16::try_from(1 + s.len()).unwrap();
        let mut v = vec![0x61];
        v.extend_from_slice(&len.to_be_bytes());
        v.extend_from_slice(&[0x00, 0x30]);
        v.extend_from_slice(s);
        v
    }

    fn enrol(family: StickFamily, id: &[u8]) -> VocoderEnrolment {
        let ready = vec![0x61, 0x00, 0x01, 0x00, 0x39];
        let replies = vec![ready, prodid(id)];
        enrol_vocoder_with("TESTSER1", &candidate(family), |_p, _b| {
            Ok::<_, std::io::Error>(Fake {
                replies: replies.clone(),
                pending: None,
            })
        })
    }

    #[test]
    fn a_xombe_enrols_as_a_xombe() {
        match enrol(StickFamily::Xombe, b"AMBE3000R\0") {
            VocoderEnrolment::Trusted { model, .. } => assert_eq!(model, MODEL_XOMBE_3000),
            other => panic!("expected Trusted, got {other:?}"),
        }
    }

    #[test]
    fn a_xombe_3003_is_recognised_and_refused() {
        let out = enrol(StickFamily::Xombe, b"AMBE3003\0");
        match &out {
            VocoderEnrolment::Unsupported { model, .. } => assert_eq!(model, MODEL_XOMBE_3003),
            other => panic!("expected Unsupported, got {other:?}"),
        }
        assert!(
            out.message().contains("does not support yet"),
            "{}",
            out.message()
        );
    }
}
