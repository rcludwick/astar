// astar-codec2 — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE
// and LICENSE-EXCEPTIONS.md (Section 7 App Store distribution exception).

//! Every numeric constant in `src/` that the bitstream format does not fix
//! has a row in `docs/measurements/parameters.md`. The test reads the
//! committed files only, so it is parallel-safe.

use std::fs;
use std::path::{Path, PathBuf};

/// Constants fixed by the 3200 bit/s format (frame and subframe sizes,
/// the LPC order, field widths and the quantisers' ranges), or derived only
/// from those. They need no row.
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

/// The numeric types a constant counts for.
const NUMERIC_TYPES: &[&str] = &[
    "f32", "f64", "usize", "isize", "u8", "u16", "u32", "u64", "i8", "i16", "i32", "i64",
];

fn root() -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR"))
}

/// `(file, name)` for every `const NAME: <numeric type> = ...` in `src/*.rs`,
/// at any indent and visibility.
fn numeric_constants(src: &Path) -> Vec<(String, String)> {
    let mut files: Vec<PathBuf> = fs::read_dir(src)
        .expect("src/ should be readable")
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

#[test]
fn every_tuned_constant_has_a_row_in_parameters_md() {
    let root = root();
    let doc = fs::read_to_string(root.join("docs/measurements/parameters.md"))
        .expect("docs/measurements/parameters.md should exist");
    let constants = numeric_constants(&root.join("src"));
    assert!(
        constants.len() > FORMAT_CONSTANTS.len(),
        "found only {} constants in src/; is the scan broken?",
        constants.len()
    );
    let missing: Vec<String> = constants
        .iter()
        .filter(|(_, name)| !FORMAT_CONSTANTS.contains(&name.as_str()))
        .filter(|(_, name)| !doc.contains(&format!("`{name}`")))
        .map(|(file, name)| format!("src/{file}: {name}"))
        .collect();
    assert!(
        missing.is_empty(),
        "constants with no row in docs/measurements/parameters.md:\n{}",
        missing.join("\n")
    );
}

/// The allowlist names only constants that exist, so it cannot hide a
/// renamed constant.
#[test]
fn format_constants_allowlist_is_current() {
    let names: Vec<String> = numeric_constants(&root().join("src"))
        .into_iter()
        .map(|(_, name)| name)
        .collect();
    let stale: Vec<&str> = FORMAT_CONSTANTS
        .iter()
        .copied()
        .filter(|n| !names.iter().any(|m| m == n))
        .collect();
    assert!(stale.is_empty(), "allowlisted but not in src/: {stale:?}");
}
