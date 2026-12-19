// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.
//! Which AMBE vocoder stick astar uses: the kinds of stick, the Automatic
//! order, and the user's stick choice. Pure data and decisions: nothing here
//! opens a port, so it is compiled in every build.

use crate::vocoder_trust::{MODEL_AMBE3000, MODEL_AMBE3003, MODEL_XOMBE_3000, MODEL_XOMBE_3003};

/// Shown when the chosen stick is not plugged in. `{serial}` is replaced.
pub const CHOSEN_STICK_MISSING: &str =
    "The chosen stick {serial} is not plugged in, so astar is using Automatic.";

/// Shown when the chosen stick is attached but its chip is not supported.
/// `{serial}` and `{label}` are replaced.
pub const CHOSEN_STICK_UNSUPPORTED: &str = "The chosen stick {serial} is a {label}, which astar does not support yet, so astar is using Automatic.";

/// Who made the stick.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, PartialOrd, Ord)]
pub enum StickFamily {
    /// A DVSI `DVstick` or `ThumbDV`.
    Dvsi,
    /// A xombe stick (Pico 2 running AMBE-3000R emulation firmware).
    Xombe,
}

impl StickFamily {
    /// A stable lower-case name: `"dvsi"` or `"xombe"`.
    #[must_use]
    pub const fn as_str(self) -> &'static str {
        match self {
            StickFamily::Dvsi => "dvsi",
            StickFamily::Xombe => "xombe",
        }
    }
}

#[cfg(feature = "ambe-hw")]
impl From<ambe_thumbdv::StickFamily> for StickFamily {
    fn from(f: ambe_thumbdv::StickFamily) -> Self {
        match f {
            ambe_thumbdv::StickFamily::Dvsi => StickFamily::Dvsi,
            ambe_thumbdv::StickFamily::Xombe => StickFamily::Xombe,
        }
    }
}

#[cfg(feature = "ambe-hw")]
impl From<StickFamily> for ambe_thumbdv::StickFamily {
    fn from(f: StickFamily) -> Self {
        match f {
            StickFamily::Dvsi => ambe_thumbdv::StickFamily::Dvsi,
            StickFamily::Xombe => ambe_thumbdv::StickFamily::Xombe,
        }
    }
}

/// Which AMBE chip (or emulation of it) the stick answers as.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, PartialOrd, Ord)]
pub enum StickChip {
    /// AMBE-3000 / 3000R.
    Ambe3000,
    /// AMBE-3003.
    Ambe3003,
}

impl StickChip {
    /// Classify a PRODID string: `AMBE3000*` or `AMBE3003*`, else `None`.
    #[must_use]
    pub fn from_prodid(prodid: &str) -> Option<StickChip> {
        let p = prodid.trim();
        if p.starts_with("AMBE3000") {
            Some(StickChip::Ambe3000)
        } else if p.starts_with("AMBE3003") {
            Some(StickChip::Ambe3003)
        } else {
            None
        }
    }
}

/// A family and a chip: the four kinds of stick astar knows.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub struct StickKind {
    /// Who made it.
    pub family: StickFamily,
    /// What chip it answers as.
    pub chip: StickChip,
}

impl StickKind {
    /// Position in the Automatic order: `dvsi-3000` 0, `xombe-3000` 1,
    /// `dvsi-3003` 2, `xombe-3003` 3.
    #[must_use]
    pub const fn rank(self) -> u8 {
        match (self.family, self.chip) {
            (StickFamily::Dvsi, StickChip::Ambe3000) => 0,
            (StickFamily::Xombe, StickChip::Ambe3000) => 1,
            (StickFamily::Dvsi, StickChip::Ambe3003) => 2,
            (StickFamily::Xombe, StickChip::Ambe3003) => 3,
        }
    }

    /// The stable ABI tag.
    #[must_use]
    pub const fn as_str(self) -> &'static str {
        match (self.family, self.chip) {
            (StickFamily::Dvsi, StickChip::Ambe3000) => "dvsi-3000",
            (StickFamily::Xombe, StickChip::Ambe3000) => "xombe-3000",
            (StickFamily::Dvsi, StickChip::Ambe3003) => "dvsi-3003",
            (StickFamily::Xombe, StickChip::Ambe3003) => "xombe-3003",
        }
    }

    /// The label shown to the user.
    #[must_use]
    pub const fn label(self) -> &'static str {
        match (self.family, self.chip) {
            (StickFamily::Dvsi, StickChip::Ambe3000) => MODEL_AMBE3000,
            (StickFamily::Xombe, StickChip::Ambe3000) => MODEL_XOMBE_3000,
            (StickFamily::Dvsi, StickChip::Ambe3003) => MODEL_AMBE3003,
            (StickFamily::Xombe, StickChip::Ambe3003) => MODEL_XOMBE_3003,
        }
    }

    /// `true` when astar can use this kind: every AMBE-3000 and the
    /// `DVstick` 33. A xombe stick answering as an AMBE-3003 is refused for
    /// now.
    #[must_use]
    pub const fn supported(self) -> bool {
        !matches!(
            (self.family, self.chip),
            (StickFamily::Xombe, StickChip::Ambe3003)
        )
    }
}

/// Which stick the user wants.
#[derive(Debug, Clone, Default, PartialEq, Eq, Hash)]
pub enum StickChoice {
    /// Use the Automatic order.
    #[default]
    Automatic,
    /// Use only the stick with this USB serial number.
    Serial(String),
}

impl StickChoice {
    /// `""` and `"auto"` (any case) are Automatic; anything else is a serial,
    /// trimmed.
    #[must_use]
    pub fn parse(s: &str) -> StickChoice {
        let s = s.trim();
        if s.is_empty() || s.eq_ignore_ascii_case("auto") {
            StickChoice::Automatic
        } else {
            StickChoice::Serial(s.to_string())
        }
    }

    /// The config value: `"auto"` or the serial.
    #[must_use]
    pub fn as_config_str(&self) -> &str {
        match self {
            StickChoice::Automatic => "auto",
            StickChoice::Serial(s) => s,
        }
    }
}

/// A trusted stick that is plugged in right now.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct AttachedStick {
    /// USB serial number.
    pub serial: String,
    /// The OS path it enumerates as.
    pub port: String,
    /// Its kind.
    pub kind: StickKind,
}

/// The sticks to try, in order, and a sentence to show when the choice could
/// not be honoured.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct StickPlan {
    /// Sticks to try, first to last.
    pub sticks: Vec<AttachedStick>,
    /// Why the choice was set aside, if it was.
    pub notice: Option<String>,
}

fn automatic(attached: &[AttachedStick]) -> Vec<AttachedStick> {
    let mut v: Vec<AttachedStick> = attached
        .iter()
        .filter(|s| s.kind.supported())
        .cloned()
        .collect();
    v.sort_by(|a, b| (a.kind.rank(), &a.serial).cmp(&(b.kind.rank(), &b.serial)));
    v
}

/// Decide which sticks to try. A chosen stick that is attached and supported
/// is the only one tried; otherwise the Automatic order, with a notice when a
/// choice was set aside.
#[must_use]
pub fn plan_sticks(attached: &[AttachedStick], choice: &StickChoice) -> StickPlan {
    let mut notice = None;
    if let StickChoice::Serial(serial) = choice {
        match attached.iter().find(|s| &s.serial == serial) {
            Some(s) if s.kind.supported() => {
                return StickPlan {
                    sticks: vec![s.clone()],
                    notice: None,
                };
            }
            Some(s) => {
                notice = Some(
                    CHOSEN_STICK_UNSUPPORTED
                        .replace("{serial}", serial)
                        .replace("{label}", s.kind.label()),
                );
            }
            None => {
                notice = Some(CHOSEN_STICK_MISSING.replace("{serial}", serial));
            }
        }
    }
    StickPlan {
        sticks: automatic(attached),
        notice,
    }
}

/// One line of the stick list: a trusted stick, plugged in or not.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct StickRow {
    /// USB serial number.
    pub serial: String,
    /// The OS path, when plugged in.
    pub port: Option<String>,
    /// Its kind, when plugged in.
    pub kind: Option<StickKind>,
    /// `true` when plugged in.
    pub attached: bool,
    /// `true` for the stick astar will try first.
    pub active: bool,
}

/// What the settings page shows about sticks.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct StickReport {
    /// The saved choice.
    pub choice: StickChoice,
    /// Why the choice was set aside, if it was.
    pub notice: Option<String>,
    /// One row per trusted serial, in trust order.
    pub rows: Vec<StickRow>,
}

/// Build the report for `trusted` serials given what is attached.
#[must_use]
pub fn stick_report(
    trusted: &[String],
    attached: &[AttachedStick],
    choice: &StickChoice,
) -> StickReport {
    let plan = plan_sticks(attached, choice);
    let first = plan.sticks.first().map(|s| s.serial.clone());
    let rows = trusted
        .iter()
        .map(|serial| {
            let found = attached.iter().find(|s| &s.serial == serial);
            StickRow {
                serial: serial.clone(),
                port: found.map(|s| s.port.clone()),
                kind: found.map(|s| s.kind),
                attached: found.is_some(),
                active: first.as_deref() == Some(serial.as_str()),
            }
        })
        .collect();
    StickReport {
        choice: choice.clone(),
        notice: plan.notice,
        rows,
    }
}

/// The stick list for `trust`, in every build: with `ambe-hw` it enumerates
/// what is plugged in (never opening anything), without it every trusted
/// serial shows as not attached. Same as `ambe::vocoder_sticks`, which only
/// exists with `ambe-hw`.
#[must_use]
pub fn vocoder_sticks(trust: &crate::vocoder_trust::VocoderTrust) -> StickReport {
    #[cfg(feature = "ambe-hw")]
    {
        crate::ambe::vocoder_sticks(trust)
    }
    #[cfg(not(feature = "ambe-hw"))]
    {
        stick_report(&trust.serials, &[], &trust.choice)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const D3000: StickKind = StickKind {
        family: StickFamily::Dvsi,
        chip: StickChip::Ambe3000,
    };
    const X3000: StickKind = StickKind {
        family: StickFamily::Xombe,
        chip: StickChip::Ambe3000,
    };
    const D3003: StickKind = StickKind {
        family: StickFamily::Dvsi,
        chip: StickChip::Ambe3003,
    };
    const X3003: StickKind = StickKind {
        family: StickFamily::Xombe,
        chip: StickChip::Ambe3003,
    };

    fn stick(serial: &str, family: StickFamily, chip: StickChip) -> AttachedStick {
        AttachedStick {
            serial: serial.to_string(),
            port: format!("/dev/test-{serial}"),
            kind: StickKind { family, chip },
        }
    }

    fn serials(p: &StickPlan) -> Vec<&str> {
        p.sticks.iter().map(|s| s.serial.as_str()).collect()
    }

    #[test]
    fn automatic_prefers_dvstick30_then_xombe_then_the_3003s() {
        let attached = vec![
            stick("X33", StickFamily::Xombe, StickChip::Ambe3003),
            stick("D33", StickFamily::Dvsi, StickChip::Ambe3003),
            stick("X30", StickFamily::Xombe, StickChip::Ambe3000),
            stick("D30", StickFamily::Dvsi, StickChip::Ambe3000),
        ];
        let plan = plan_sticks(&attached, &StickChoice::Automatic);
        assert_eq!(serials(&plan), vec!["D30", "X30", "D33"]);
        assert_eq!(plan.notice, None);
        assert_eq!(
            [D3000.rank(), X3000.rank(), D3003.rank(), X3003.rank()],
            [0, 1, 2, 3]
        );
    }

    #[test]
    fn ties_are_broken_by_serial() {
        let attached = vec![
            stick("B", StickFamily::Dvsi, StickChip::Ambe3000),
            stick("A", StickFamily::Dvsi, StickChip::Ambe3000),
            stick("C", StickFamily::Dvsi, StickChip::Ambe3000),
        ];
        let plan = plan_sticks(&attached, &StickChoice::Automatic);
        assert_eq!(serials(&plan), vec!["A", "B", "C"]);
    }

    #[test]
    fn a_dvstick_33_is_picked_when_no_3000_is_attached_and_a_xombe_3003_never_is() {
        let attached = vec![
            stick("X33", StickFamily::Xombe, StickChip::Ambe3003),
            stick("D33", StickFamily::Dvsi, StickChip::Ambe3003),
        ];
        let plan = plan_sticks(&attached, &StickChoice::Automatic);
        assert_eq!(serials(&plan), vec!["D33"]);
        assert_eq!(plan.notice, None);
        let only_xombe = vec![stick("X33", StickFamily::Xombe, StickChip::Ambe3003)];
        assert_eq!(
            plan_sticks(&only_xombe, &StickChoice::Automatic)
                .sticks
                .len(),
            0
        );
    }

    #[test]
    fn a_chosen_dvstick_33_is_the_only_one_tried() {
        let attached = vec![
            stick("D30", StickFamily::Dvsi, StickChip::Ambe3000),
            stick("D33", StickFamily::Dvsi, StickChip::Ambe3003),
        ];
        let plan = plan_sticks(&attached, &StickChoice::Serial("D33".into()));
        assert_eq!(serials(&plan), vec!["D33"]);
        assert_eq!(plan.notice, None);
    }

    #[test]
    fn a_chosen_stick_that_is_attached_is_the_only_one_tried() {
        let attached = vec![
            stick("D30", StickFamily::Dvsi, StickChip::Ambe3000),
            stick("X30", StickFamily::Xombe, StickChip::Ambe3000),
        ];
        let plan = plan_sticks(&attached, &StickChoice::Serial("X30".into()));
        assert_eq!(serials(&plan), vec!["X30"]);
        assert_eq!(plan.notice, None);
    }

    #[test]
    fn a_chosen_stick_that_is_unplugged_falls_back_and_says_so() {
        let attached = vec![
            stick("X30", StickFamily::Xombe, StickChip::Ambe3000),
            stick("D30", StickFamily::Dvsi, StickChip::Ambe3000),
        ];
        let plan = plan_sticks(&attached, &StickChoice::Serial("ABC123".into()));
        assert_eq!(serials(&plan), vec!["D30", "X30"]);
        assert_eq!(
            plan.notice.as_deref(),
            Some("The chosen stick ABC123 is not plugged in, so astar is using Automatic.")
        );
    }

    #[test]
    fn a_chosen_xombe_3003_falls_back_and_says_why() {
        let attached = vec![
            stick("X33", StickFamily::Xombe, StickChip::Ambe3003),
            stick("X30", StickFamily::Xombe, StickChip::Ambe3000),
        ];
        let plan = plan_sticks(&attached, &StickChoice::Serial("X33".into()));
        assert_eq!(serials(&plan), vec!["X30"]);
        assert_eq!(
            plan.notice.as_deref(),
            Some(
                "The chosen stick X33 is a xombe stick (AMBE-3003 emulation), which astar does not support yet, so astar is using Automatic."
            )
        );
    }

    #[test]
    fn choice_parses_auto_and_serials() {
        assert_eq!(StickChoice::parse("Auto"), StickChoice::Automatic);
        assert_eq!(StickChoice::parse(""), StickChoice::Automatic);
        assert_eq!(StickChoice::parse("  "), StickChoice::Automatic);
        let c = StickChoice::parse(" XS1A2B3C ");
        assert_eq!(c, StickChoice::Serial("XS1A2B3C".into()));
        assert_eq!(c.as_config_str(), "XS1A2B3C");
        assert_eq!(StickChoice::Automatic.as_config_str(), "auto");
        assert_eq!(StickChoice::parse(c.as_config_str()), c);
        assert_eq!(StickChoice::default(), StickChoice::Automatic);
    }

    #[test]
    fn labels_and_tags_are_the_abi_strings() {
        assert_eq!(D3000.as_str(), "dvsi-3000");
        assert_eq!(X3000.as_str(), "xombe-3000");
        assert_eq!(D3003.as_str(), "dvsi-3003");
        assert_eq!(X3003.as_str(), "xombe-3003");
        assert_eq!(D3000.label(), "DVstick 30 / ThumbDV-class");
        assert_eq!(D3003.label(), "DVstick 33 / AMBE-3003");
        assert_eq!(X3000.label(), "xombe stick (AMBE-3000R emulation)");
        assert_eq!(X3003.label(), "xombe stick (AMBE-3003 emulation)");
        assert_eq!(StickFamily::Dvsi.as_str(), "dvsi");
        assert_eq!(StickFamily::Xombe.as_str(), "xombe");
        assert!(D3000.supported() && X3000.supported());
        assert!(D3003.supported() && !X3003.supported());
    }

    #[test]
    fn prodids_classify_to_chips() {
        assert_eq!(
            StickChip::from_prodid("AMBE3000R"),
            Some(StickChip::Ambe3000)
        );
        assert_eq!(
            StickChip::from_prodid("AMBE3003"),
            Some(StickChip::Ambe3003)
        );
        assert_eq!(StickChip::from_prodid("AMBE2020"), None);
    }

    #[test]
    fn the_report_lists_every_trusted_stick_and_marks_the_active_one() {
        let attached = vec![stick("X30", StickFamily::Xombe, StickChip::Ambe3000)];
        let trusted = vec!["GONE".to_string(), "X30".to_string()];
        let r = stick_report(&trusted, &attached, &StickChoice::Automatic);
        assert_eq!(r.rows.len(), 2);
        assert_eq!(r.rows[0].serial, "GONE");
        assert!(!r.rows[0].attached && !r.rows[0].active);
        assert_eq!(r.rows[0].kind, None);
        assert_eq!(r.rows[0].port, None);
        assert!(r.rows[1].attached && r.rows[1].active);
        assert_eq!(r.rows[1].kind, Some(X3000));
        assert_eq!(r.notice, None);
    }

    #[cfg(feature = "ambe-hw")]
    #[test]
    fn families_convert_both_ways() {
        for f in [StickFamily::Dvsi, StickFamily::Xombe] {
            let v: ambe_thumbdv::StickFamily = f.into();
            assert_eq!(StickFamily::from(v), f);
            assert_eq!(v.as_str(), f.as_str());
        }
    }
}
