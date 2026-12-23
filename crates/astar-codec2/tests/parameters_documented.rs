// astar-codec2 — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE
// and LICENSE-EXCEPTIONS.md (Section 7 App Store distribution exception).

//! Every numeric constant in `src/` and `micro/src/` that the bitstream format
//! does not fix has a row in `docs/measurements/parameters.md` that names it and
//! its file. The test reads the committed files only, so it is parallel-safe.

use std::fs;
use std::path::{Path, PathBuf};

/// A folder of source files, and its constants fixed by the 3200 bit/s format
/// (frame and subframe sizes, the LPC order, field widths and the quantisers'
/// ranges) or by a unit of measure, or derived only from those. They need no
/// row.
struct Source {
    folder: &'static str,
    /// What stands before a file's name in the document.
    prefix: &'static str,
    format_constants: &'static [&'static str],
}

const SOURCES: [Source; 2] = [
    Source {
        folder: "src",
        prefix: "",
        format_constants: FORMAT_CONSTANTS,
    },
    Source {
        folder: "micro/src",
        prefix: "micro/src/",
        format_constants: MICRO_FORMAT_CONSTANTS,
    },
];

const FORMAT_CONSTANTS: &[&str] = &[
    "FRAME_SAMPLES",
    "FRAME_SAMPLES_1600",
    "SUBFRAME_SAMPLES",
    "LPC_ORDER",
    "SAMPLE_RATE",
    "P_MIN",
    "P_MAX",
    "WO_MIN",
    "WO_MAX",
    "WO_BITS",
    "WO_LEVELS",
    "E_BITS",
    "E_LEVELS",
    "E_MIN_DB",
    "E_MAX_DB",
];

const MICRO_FORMAT_CONSTANTS: &[&str] = &[
    "ORDER",
    "PITCH_LOWEST",
    "PITCH_STEP",
    "LSP_UNIT",
    "LSP_UNITS_IN_BAND",
    "BAND_TOP",
    "QUARTER_TURN",
    "HALF_TURN",
    "MAX_HARMONICS",
    "STEP_SAMPLES",
    "UNVOICED_PITCH",
    "FRAME_SAMPLES",
    "HOP_SAMPLES",
    "ONE",
];

/// The numeric types a constant counts for.
const NUMERIC_TYPES: &[&str] = &[
    "f32", "f64", "usize", "isize", "u8", "u16", "u32", "u64", "i8", "i16", "i32", "i64",
];

/// The folders to check. Someone may use a copy of this crate without `micro/`,
/// which is a package of its own, so its folder is left out if there is no
/// `micro/` at all. With any of it there, everything is checked.
fn sources() -> Vec<Source> {
    let has_micro = root()
        .join("micro")
        .try_exists()
        .expect("can look for micro/");
    if !has_micro {
        println!("note: there is no micro/ here, so its constants are not checked");
    }
    SOURCES
        .into_iter()
        .filter(|source| has_micro || source.folder != "micro/src")
        .collect()
}

fn root() -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR"))
}

/// `(file, name)` for every `const NAME: <numeric type> = ...` in the
/// folder's `.rs` files, at any indent and visibility.
fn numeric_constants(src: &Path) -> Vec<(String, String)> {
    let mut files: Vec<PathBuf> = fs::read_dir(src)
        .unwrap_or_else(|e| panic!("read {}: {e}", src.display()))
        .map(|e| e.expect("directory entry").path())
        .filter(|p| p.extension().is_some_and(|x| x == "rs"))
        .collect();
    files.sort();
    let mut out = Vec::new();
    for path in files {
        let text = fs::read_to_string(&path).expect("source file should be readable");
        let file = path.file_name().unwrap().to_string_lossy().into_owned();
        for line in text.lines() {
            let mut rest = line.trim_start();
            for vis in ["pub(crate) ", "pub(super) ", "pub "] {
                if let Some(r) = rest.strip_prefix(vis) {
                    rest = r;
                    break;
                }
            }
            let Some(decl) = rest.strip_prefix("const ") else {
                continue;
            };
            let Some((name, after)) = decl.split_once(':') else {
                continue; // `const fn`, among others
            };
            let name = name.trim();
            if name.is_empty() || !name.chars().all(|c| c.is_ascii_alphanumeric() || c == '_') {
                continue;
            }
            let ty = after.split('=').next().unwrap_or("").trim();
            if NUMERIC_TYPES.contains(&ty) {
                out.push((file.clone(), name.to_string()));
            }
        }
    }
    out
}

/// Whether a table row of `doc` has `name` in its first cell and `file` in
/// its second, both in backticks.
fn has_row(doc: &str, name: &str, file: &str) -> bool {
    doc.lines().any(|line| {
        let mut cells = line.split('|').skip(1);
        let mut next_has = |word: &str| {
            cells
                .next()
                .is_some_and(|cell| cell.contains(&format!("`{word}`")))
        };
        next_has(name) && next_has(file)
    })
}

/// Two files may have a constant of the same name with different values, so
/// one's row does not do for the other.
#[test]
fn a_row_counts_only_for_its_own_file() {
    let doc = "`GAP` in prose, `a.rs`\n| `GAP`, `STEP` | `a.rs` (in `f`) | 3 | see `b.rs` |";
    assert!(has_row(doc, "GAP", "a.rs"));
    assert!(has_row(doc, "STEP", "a.rs"));
    assert!(!has_row(doc, "GAP", "b.rs"));
    assert!(!has_row(doc, "GAP", "micro/src/a.rs"));
    assert!(!has_row(doc, "OTHER", "a.rs"));
}

#[test]
fn every_tuned_constant_has_a_row_in_parameters_md() {
    let root = root();
    let doc = fs::read_to_string(root.join("docs/measurements/parameters.md"))
        .expect("docs/measurements/parameters.md should exist");
    let mut missing = Vec::new();
    for Source {
        folder,
        prefix,
        format_constants,
    } in sources()
    {
        let constants = numeric_constants(&root.join(folder));
        assert!(
            constants.len() > format_constants.len(),
            "found only {} constants in {folder}/; is the scan broken?",
            constants.len()
        );
        missing.extend(
            constants
                .iter()
                .filter(|(_, name)| !format_constants.contains(&name.as_str()))
                .filter(|(file, name)| !has_row(&doc, name, &format!("{prefix}{file}")))
                .map(|(file, name)| format!("{folder}/{file}: {name}")),
        );
    }
    assert!(
        missing.is_empty(),
        "constants with no row naming them and their file in docs/measurements/parameters.md:\n{}",
        missing.join("\n")
    );
}

/// The allowlists name only constants that exist, so they cannot hide a
/// renamed constant.
#[test]
fn format_constants_allowlist_is_current() {
    for Source {
        folder,
        format_constants,
        ..
    } in sources()
    {
        let names: Vec<String> = numeric_constants(&root().join(folder))
            .into_iter()
            .map(|(_, name)| name)
            .collect();
        let stale: Vec<&str> = format_constants
            .iter()
            .copied()
            .filter(|n| !names.iter().any(|m| m == n))
            .collect();
        assert!(
            stale.is_empty(),
            "allowlisted but not in {folder}/: {stale:?}"
        );
    }
}
