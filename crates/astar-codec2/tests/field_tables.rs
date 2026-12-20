//! The vocoder's code tables against the tables measured from the reference
//! decoder in `docs/measurements/tables/` (written by `tools/`'s
//! `sweep-fields`; see `docs/measurements/field-sweeps.md`).
//!
//! These tests read only the committed TSVs and need nothing installed.

mod common;

use std::f64::consts::TAU;
use std::fs;

use astar_codec2::bitpack::{QuantizedFrame, pack_3200};
use astar_codec2::quant::{decode_energy, decode_wo};
use astar_codec2::{CodebookProfile, Codec2, Codec2Mode, Codec2Voice};
use common::metrics::{has_clear_period, measured_lsps_hz};
use common::sweep_frames::{STEADY_FRAMES, TAIL_FRAMES, base_frame, lsp_frame};

/// A table's rows after the header, split on tabs.
fn table(name: &str) -> Vec<Vec<String>> {
    let path = common::repo_root()
        .join("docs/measurements/tables")
        .join(name);
    let text = fs::read_to_string(&path).unwrap_or_else(|e| panic!("{}: {e}", path.display()));
    text.lines()
        .skip(1)
        .filter(|l| !l.trim().is_empty())
        .map(|l| l.split('\t').map(str::to_string).collect())
        .collect()
}

/// Our decoder's steady tail for 50 copies of one frame.
fn decode_steady(q: &QuantizedFrame) -> Vec<i16> {
    let profile = CodebookProfile::analytical();
    let bits = pack_3200(q, &profile.lsp_bits, profile.use_gray);
    let mut dec = Codec2::new(Codec2Mode::Mode3200);
    let pcm: Vec<i16> = (0..STEADY_FRAMES).flat_map(|_| dec.decode(&bits)).collect();
    pcm[(STEADY_FRAMES - TAIL_FRAMES) * 160..].to_vec()
}

#[test]
fn energy_table_matches_reference() {
    let rows = table("energy.tsv");
    assert_eq!(rows.len(), 32, "energy.tsv should have 32 rows");
    for row in rows {
        let index: u8 = row[0].parse().unwrap();
        let ref_energy: f64 = row[1].parse().unwrap();
        let ours = f64::from(decode_energy(index)).powi(2);
        let tol = 0.0006 + 0.002 * ref_energy;
        assert!(
            (ours - ref_energy).abs() <= tol,
            "energy index {index}: ours {ours}, reference {ref_energy}"
        );
    }
}

#[test]
fn voicing_flags_match_reference() {
    let rows = table("voicing.tsv");
    let ref_periodic = |v0: bool, v1: bool| -> bool {
        let row = rows
            .iter()
            .find(|r| r[0] == u8::from(v0).to_string() && r[1] == u8::from(v1).to_string())
            .unwrap_or_else(|| panic!("voicing.tsv has no row {v0} {v1}"));
        row[2] == "1"
    };
    // What the reference does, as measured.
    assert!(!ref_periodic(false, false));
    assert!(ref_periodic(true, true));

    let period = TAU / f64::from(decode_wo(base_frame().wo_idx));
    let unvoiced = decode_steady(&QuantizedFrame {
        voiced: [false, false],
        ..base_frame()
    });
    let voiced = decode_steady(&QuantizedFrame {
        voiced: [true, true],
        ..base_frame()
    });
    assert!(
        !has_clear_period(&unvoiced, period),
        "our decoder gives a clear period for voicing 0 0"
    );
    assert!(
        has_clear_period(&voiced, period),
        "our decoder gives no clear period of {period:.2} for voicing 1 1"
    );
}

/// The reference voices a frame only when both voicing bits are set
/// (`voicing.tsv`: `1 0` and `0 1` both decode like `0 0`), so ours gives
/// no clear period for either mixed pattern.
#[test]
fn mixed_voicing_decodes_like_unvoiced() {
    let rows = table("voicing.tsv");
    let period = TAU / f64::from(decode_wo(base_frame().wo_idx));
    for voiced in [[true, false], [false, true]] {
        let row = rows
            .iter()
            .find(|r| {
                r[0] == u8::from(voiced[0]).to_string() && r[1] == u8::from(voiced[1]).to_string()
            })
            .unwrap_or_else(|| panic!("voicing.tsv has no row {voiced:?}"));
        assert_eq!(
            row[2], "0",
            "voicing.tsv: the reference is periodic for {voiced:?}"
        );
        let out = decode_steady(&QuantizedFrame {
            voiced,
            ..base_frame()
        });
        assert!(
            !has_clear_period(&out, period),
            "our decoder gives a clear period for voicing {voiced:?}"
        );
    }
}

/// The reference periods from `pitch.tsv` that have a value: (index, period).
fn ref_periods() -> Vec<(u8, f64)> {
    let rows = table("pitch.tsv");
    assert_eq!(rows.len(), 128, "pitch.tsv should have 128 rows");
    rows.iter()
        .filter(|r| r[1] != "nan")
        .map(|r| (r[0].parse().unwrap(), r[1].parse().unwrap()))
        .collect()
}

#[test]
fn pitch_table_matches_reference() {
    let known = ref_periods();
    // The smallest relative step between neighbouring indices. The 0.5%
    // tolerance is tightened to a quarter of it when it is under 1%, so a
    // table off by one index cannot pass.
    let smallest_step = known
        .windows(2)
        .filter(|w| w[1].0 == w[0].0 + 1)
        .map(|w| (w[1].1 - w[0].1).abs() / w[0].1.min(w[1].1))
        .fold(f64::INFINITY, f64::min);
    let tol = if smallest_step < 0.01 {
        smallest_step / 4.0
    } else {
        0.005
    };
    for (index, ref_period) in known {
        let ours = TAU / f64::from(decode_wo(index));
        let err = (ours - ref_period).abs() / ref_period;
        assert!(
            err <= tol,
            "pitch index {index}: ours {ours:.3}, reference {ref_period:.3}, \
             off by {:.3}% (tolerance {:.3}%)",
            100.0 * err,
            100.0 * tol
        );
    }
}

/// One row of `lsp.tsv` that has values.
struct LspRow {
    field: usize,
    index: u8,
    ref_hz: f64,
    baseline: [u8; 10],
}

/// The rows of `lsp.tsv` that have a reference value.
fn lsp_rows() -> Vec<LspRow> {
    let rows = table("lsp.tsv");
    assert_eq!(rows.len(), 320, "lsp.tsv should have 10 x 32 rows");
    rows.iter()
        .filter(|r| r[2] != "nan")
        .map(|r| {
            let baseline: Vec<u8> = r[6].split(',').map(|v| v.parse().unwrap()).collect();
            LspRow {
                field: r[0].parse().unwrap(),
                index: r[1].parse().unwrap(),
                ref_hz: r[2].parse().unwrap(),
                baseline: baseline.try_into().expect("baseline has 10 indices"),
            }
        })
        .collect()
}

/// The frame a row of `lsp.tsv` was measured on, rebuilt with the sweep's
/// own rule from the row's baseline.
fn row_frame(row: &LspRow) -> QuantizedFrame {
    lsp_frame(row.baseline, row.field, row.index)
}

/// Half of the smallest step the code's spectrum tables use (25 Hz).
const LSP_VALUE_TOL_HZ: f64 = 12.5;

/// Decodes each row's frame with this crate's decoder, measures it the same
/// way the reference was measured, and returns the rows of `fields` whose
/// value is more than [`LSP_VALUE_TOL_HZ`] from the reference's.
fn lsp_value_misses(fields: &[usize]) -> Vec<String> {
    lsp_rows()
        .iter()
        .filter(|r| fields.contains(&r.field))
        .filter_map(|r| {
            let ours = measured_lsps_hz(&decode_steady(&row_frame(r)))[r.field];
            ((ours - r.ref_hz).abs() > LSP_VALUE_TOL_HZ).then(|| {
                format!(
                    "field {} index {}: ours {ours:.2}, reference {:.2}",
                    r.field, r.index, r.ref_hz
                )
            })
        })
        .collect()
}

/// Checks one field's rows of `lsp.tsv` against this crate's decoder,
/// decoded live (about 2.5 s in a debug build).
fn check_lsp_values(field: usize) {
    let misses = lsp_value_misses(&[field]);
    assert!(
        misses.is_empty(),
        "{} rows off by more than {LSP_VALUE_TOL_HZ} Hz:\n{}",
        misses.len(),
        misses.join("\n")
    );
}

/// `lsp_tables_match_reference` for one field. Every field is still
/// ignored, for a cause measured in phase 2 Task 6: the 10th-order fit
/// cannot resolve 12.5 Hz on decoded frames, so the misses do not show the
/// tables to be at fault (nor clear them). On the same frames the two decoders'
/// harmonics agree within 2 dB on 312 of 320 rows (median 0.57 dB), and the
/// best-matching index is the true one on 293 rows, the others winning by
/// at most 0.13 dB; yet the fit puts our own decoder's frequencies up to
/// 192 Hz from its own table values. See the spectrum section of
/// `docs/measurements/field-sweeps.md`. That harmonic comparison is an
/// active test in `tools/tests/spectrum_tables.rs` (it needs `c2dec`), which
/// guards fields 0 to 8 while these stay ignored.
macro_rules! lsp_value_test {
    ($name:ident, $field:literal, $reason:literal) => {
        #[test]
        #[ignore = $reason]
        fn $name() {
            check_lsp_values($field);
        }
    };
}

lsp_value_test!(
    lsp_tables_match_reference_field_0,
    0,
    "fit differs, harmonics agree at the true index: 11 of 32 rows off, up to 51 Hz; see field-sweeps.md, Spectrum"
);
lsp_value_test!(
    lsp_tables_match_reference_field_1,
    1,
    "fit differs, harmonics agree at the true index: 2 of 32 rows off, up to 19 Hz; see field-sweeps.md, Spectrum"
);
lsp_value_test!(
    lsp_tables_match_reference_field_2,
    2,
    "fit differs, harmonics agree at the true index: 3 of 32 rows off, up to 25 Hz; see field-sweeps.md, Spectrum"
);
lsp_value_test!(
    lsp_tables_match_reference_field_3,
    3,
    "fit differs, harmonics agree at the true index: 20 of 32 rows off, up to 130 Hz; see field-sweeps.md, Spectrum"
);
lsp_value_test!(
    lsp_tables_match_reference_field_4,
    4,
    "fit differs, harmonics agree at the true index: 15 of 32 rows off, up to 119 Hz; see field-sweeps.md, Spectrum"
);
lsp_value_test!(
    lsp_tables_match_reference_field_5,
    5,
    "fit differs, harmonics agree at the true index: 23 of 32 rows off, up to 101 Hz; see field-sweeps.md, Spectrum"
);
lsp_value_test!(
    lsp_tables_match_reference_field_6,
    6,
    "fit differs, harmonics agree at the true index: 1 of 32 rows off, by 12.7 Hz; see field-sweeps.md, Spectrum"
);
lsp_value_test!(
    lsp_tables_match_reference_field_7,
    7,
    "fit differs, harmonics agree at the true index: 25 of 32 rows off, up to 51 Hz; see field-sweeps.md, Spectrum"
);
lsp_value_test!(
    lsp_tables_match_reference_field_8,
    8,
    "fit differs, harmonics agree at the true index: 16 of 32 rows off, up to 50 Hz; see field-sweeps.md, Spectrum"
);
lsp_value_test!(
    lsp_tables_match_reference_field_9,
    9,
    "fit differs, and the harmonic check cannot decide field 9 (0.04 dB median margin): 29 of 32 rows off, up to 79 Hz; see field-sweeps.md, Spectrum"
);

/// Hz per radian at 8 kHz.
const HZ_PER_RAD: f64 = 8000.0 / TAU;

/// For each `(field, group)` in `checks`, groups the reference's neighbour
/// steps by the code table's step over the same pair of indices, and
/// returns the groups whose median reference step is more than 5 Hz from
/// the code's step. `group` is `None` for every group of the field, or
/// `Some(code step in Hz)` for just that one.
fn lsp_step_misses(checks: &[(usize, Option<f64>)]) -> Vec<String> {
    let profile = CodebookProfile::analytical();
    let rows = lsp_rows();
    let mut misses = Vec::new();
    for &(field, only) in checks {
        let table = &profile.lsp_tables[field];
        let of_field: Vec<&LspRow> = rows.iter().filter(|r| r.field == field).collect();
        // (code step in Hz, reference steps measured over it)
        let mut groups: Vec<(f64, Vec<f64>)> = Vec::new();
        for w in of_field.windows(2).filter(|w| w[1].index == w[0].index + 1) {
            let k = usize::from(w[0].index);
            let code_step = f64::from(table[k + 1] - table[k]) * HZ_PER_RAD;
            let ref_step = w[1].ref_hz - w[0].ref_hz;
            match groups.iter_mut().find(|(c, _)| (c - code_step).abs() < 0.5) {
                Some((_, steps)) => steps.push(ref_step),
                None => groups.push((code_step, vec![ref_step])),
            }
        }
        for (code_step, mut steps) in groups {
            if only.is_some_and(|c| (c - code_step).abs() >= 0.5) {
                continue;
            }
            steps.sort_by(f64::total_cmp);
            let n = steps.len();
            let median = if n % 2 == 1 {
                steps[n / 2]
            } else {
                f64::midpoint(steps[n / 2 - 1], steps[n / 2])
            };
            if (median - code_step).abs() > 5.0 {
                misses.push(format!(
                    "field {field}: code step {code_step:.1} Hz, median reference step \
                     {median:.2} Hz over {n} pairs"
                ));
            }
        }
    }
    misses
}

/// The reference's measurement is distorted for every field (see the
/// spectrum section of `docs/measurements/field-sweeps.md`), so passing
/// here means the steps are consistent with the code's, not confirmed.
/// Covered: fields 0, 1, 2, 6 and 8, and field 5's 25 Hz group.
#[test]
fn lsp_steps_consistent_with_reference() {
    let misses = lsp_step_misses(&[
        (0, None),
        (1, None),
        (2, None),
        (5, Some(25.0)),
        (6, None),
        (8, None),
    ]);
    assert!(misses.is_empty(), "{}", misses.join("\n"));
}

/// The groups the measurement cannot decide: fields 3, 4 and 9 miss by
/// more than 5 Hz, and field 5's 50 Hz group and field 7 pass only on a
/// median taken over clusters of very different steps. This compares the
/// reference's measured steps with the table alone, so our decoder does not
/// enter it. Phase 2 Task 6's harmonic comparison found no index drift in
/// fields 3 to 5 (two isolated one-index wins of 0.01 dB in field 3). In
/// field 7 it found one-index wins of at most 0.04 dB at indices 29 and 30,
/// unexplained, like the one-index wins at indices 26 to 30 in fields 0, 1,
/// 2 and 6. Field 9 barely moves the harmonics (0.04 dB median margin), so
/// it stays undecided. See the spectrum section of
/// `docs/measurements/field-sweeps.md`.
#[test]
#[ignore = "fields 3, 4, 7, 9 and field 5's 50 Hz group: the fit reads the reference's \
            steps distorted; harmonics show no drift in fields 3 to 5, unexplained \
            one-index wins in field 7 (as in fields 0, 1, 2 and 6), and cannot decide \
            field 9; see field-sweeps.md, Spectrum"]
fn lsp_steps_undecided_fields() {
    let misses = lsp_step_misses(&[(3, None), (4, None), (5, Some(50.0)), (7, None), (9, None)]);
    assert!(misses.is_empty(), "{}", misses.join("\n"));
}
