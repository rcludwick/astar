//! The decoder and encoder stay numerically safe on any input: random and
//! patterned frames, extreme field values, and hard PCM. After every frame,
//! every float the codec carries to the next frame must be finite, and the
//! decoder must recover from a burst of garbage.
//!
//! Run in debug as well as release: the debug build also catches arithmetic
//! overflow. Each test builds its own `Codec2`, so they run in parallel.

mod common;

use std::f32::consts::PI;

use astar_codec2::bitpack::{QuantizedFrame, pack_3200, unpack_3200};
use astar_codec2::{CodebookProfile, Codec2, Codec2Mode, Codec2Voice};
use common::XorShift64;
use common::garbage::{C2DEC_GARBAGE_RMS, GARBAGE_SEED, clipped_share, garbage_frames, rms};
use common::metrics::{envelope_corr, level_diff_db, lsd_db};
use common::sweep_frames::base_frame;

fn new_codec() -> Codec2 {
    Codec2::new(Codec2Mode::Mode3200)
}

/// Packs a frame with the built-in code tables.
fn pack(q: &QuantizedFrame) -> [u8; 8] {
    let profile = CodebookProfile::analytical();
    pack_3200(q, &profile.lsp_bits, profile.use_gray)
}

/// Decodes `count` copies of `bits`, checking the state after each, and
/// returns the output.
fn decode_checked(dec: &mut Codec2, bits: [u8; 8], count: usize, what: &str) -> Vec<i16> {
    let mut out = Vec::with_capacity(count * common::FRAME_SAMPLES);
    for n in 0..count {
        out.extend_from_slice(&dec.decode(&bits));
        assert!(
            dec.state_is_finite(),
            "{what}: state not finite after frame {n} ({bits:02x?})"
        );
    }
    out
}

/// `garbage.rs` carries its own copy of the generator (it is also compiled
/// into `tools/`), so check it gives the same stream as `XorShift64`.
#[test]
fn garbage_frames_are_the_xorshift_stream() {
    let mut rng = XorShift64(GARBAGE_SEED);
    let frames = garbage_frames();
    assert_eq!(frames.len(), common::garbage::GARBAGE_FRAMES);
    for (n, frame) in frames.iter().enumerate() {
        assert_eq!(*frame, rng.next_u64().to_le_bytes(), "frame {n}");
    }
}

#[test]
fn random_frames_keep_state_finite() {
    let mut dec = new_codec();
    for (n, bits) in garbage_frames().iter().enumerate() {
        dec.decode(bits);
        assert!(
            dec.state_is_finite(),
            "state not finite after random frame {n} ({bits:02x?})"
        );
    }
}

#[test]
fn fixed_patterns_keep_state_finite() {
    let patterns = [[0x00u8; 8], [0xFF; 8], [0xAA; 8], [0x55; 8]];
    let mut dec = new_codec();
    for p in &patterns {
        decode_checked(&mut dec, *p, 500, "fixed pattern");
    }
    for n in 0..500 {
        let p = &patterns[n % patterns.len()];
        dec.decode(p);
        assert!(
            dec.state_is_finite(),
            "state not finite after interleaved frame {n} ({p:02x?})"
        );
    }
}

/// Decodes every frame of `bits` and returns the output.
fn decode_all(dec: &mut Codec2, bits: &[[u8; 8]]) -> Vec<i16> {
    bits.iter().flat_map(|b| dec.decode(b)).collect()
}

/// After a burst of garbage, the decoder plays a real clip back at the right
/// level and with the right envelope, and its spectrum is no further from a
/// fresh decoder's than it is after a real clip.
///
/// The spectrum comparison is relative because no history, garbage or real
/// speech, lets the outputs match a fresh decoder's exactly. The decoder's
/// running voiced phase and its unvoiced noise generator carry on from frame
/// to frame and never line up again with a fresh decoder's. So the two
/// outputs are equally valid sounds with different phases and different noise,
/// and `lsd_db` reads that as a gap of a few dB even after a single extra
/// frame. The control is the same clip decoded after a different real clip;
/// garbage must leave the spectrum no more than 2 dB further off than that.
#[test]
fn decoder_recovers_after_garbage() {
    let clips = common::clips();
    // The first held-out clip and the first tune clip. Each one's control is
    // the next clip in `clips()` order, wrapping round.
    let chosen = ["heldout", "tune"].map(|set| {
        clips
            .iter()
            .position(|c| c.set == set)
            .unwrap_or_else(|| panic!("golden/{set} has a clip"))
    });
    let skip = 25 * common::FRAME_SAMPLES;
    let garbage = garbage_frames();
    for i in chosen {
        let clip = &clips[i];
        let control_clip = &clips[(i + 1) % clips.len()];

        let clean = decode_all(&mut new_codec(), &clip.ref_bits);

        let mut dec = new_codec();
        for bits in &garbage[..2_000] {
            dec.decode(bits);
        }
        let after_garbage = decode_all(&mut dec, &clip.ref_bits);
        assert!(dec.state_is_finite(), "{}: state not finite", clip.name);

        let mut dec = new_codec();
        decode_all(&mut dec, &control_clip.ref_bits);
        let after_speech = decode_all(&mut dec, &clip.ref_bits);

        let level = level_diff_db(&clean[skip..], &after_garbage[skip..]);
        let env = envelope_corr(&clean[skip..], &after_garbage[skip..]);
        let lsd = lsd_db(&clean[skip..], &after_garbage[skip..]);
        let control_lsd = lsd_db(&clean[skip..], &after_speech[skip..]);
        eprintln!(
            "{}: garbage LSD {lsd:.3} dB, control LSD {control_lsd:.3} dB (after {}), \
             level {level:+.3} dB, envelope corr {env:.4}",
            clip.name, control_clip.name
        );

        assert!(
            level.abs() < 0.5,
            "{}: level differs by {level:.3} dB after garbage (limit 0.5)",
            clip.name
        );
        assert!(
            env > 0.98,
            "{}: envelope correlation {env:.4} after garbage (limit 0.98)",
            clip.name
        );
        assert!(
            lsd.is_finite() && control_lsd.is_finite(),
            "{}: LSD not finite (garbage {lsd}, control {control_lsd})",
            clip.name
        );
        assert!(
            lsd <= control_lsd + 2.0,
            "{}: LSD {lsd:.3} dB after garbage, more than 2 dB over the \
             control's {control_lsd:.3} dB",
            clip.name
        );
    }
}

#[test]
fn extreme_pitch_with_voicing() {
    for wo_idx in [0u8, 127] {
        for energy_idx in 0u8..32 {
            let bits = pack(&QuantizedFrame {
                wo_idx,
                energy_idx,
                ..base_frame()
            });
            let mut dec = new_codec();
            let what = format!("wo_idx {wo_idx} energy_idx {energy_idx}");
            let out = decode_checked(&mut dec, bits, 50, &what);
            if energy_idx >= 16 {
                assert!(out.iter().any(|&s| s != 0), "{what}: output is all zero");
            }
        }
    }
}

#[test]
fn out_of_order_spectrum_indices() {
    let frame = |lsp_idx: [u8; 10]| {
        pack(&QuantizedFrame {
            lsp_idx,
            ..base_frame()
        })
    };
    let all_high = frame([31; 10]);
    let all_low = frame([0; 10]);
    let alternating = frame([31, 0, 31, 0, 31, 0, 31, 0, 31, 0]);
    let mut dec = new_codec();
    decode_checked(&mut dec, all_high, 200, "all indices 31");
    decode_checked(&mut dec, all_low, 200, "all indices 0");
    decode_checked(&mut dec, alternating, 200, "alternating 31/0");
}

#[test]
fn encoder_on_hard_inputs() {
    const FRAMES: usize = 200;
    let mut rng = XorShift64(GARBAGE_SEED);
    let random: Vec<i16> = (0..FRAMES * common::FRAME_SAMPLES)
        .map(|_| {
            let b = rng.next_u64().to_le_bytes();
            i16::from_le_bytes([b[6], b[7]])
        })
        .collect();
    let square = |period: usize| -> Vec<i16> {
        (0..FRAMES * common::FRAME_SAMPLES)
            .map(|n| {
                if n % period < period / 2 {
                    32_767
                } else {
                    -32_767
                }
            })
            .collect()
    };
    let inputs: [(&str, Vec<i16>); 5] = [
        ("silence", vec![0; FRAMES * common::FRAME_SAMPLES]),
        (
            "constant 12000",
            vec![12_000; FRAMES * common::FRAME_SAMPLES],
        ),
        ("square period 2", square(2)),
        ("square period 100", square(100)),
        ("full-scale random", random),
    ];
    for (what, pcm) in &inputs {
        let mut enc = new_codec();
        let mut dec = new_codec();
        let (frames, rest) = pcm.as_chunks::<{ common::FRAME_SAMPLES }>();
        assert_eq!(rest.len(), 0);
        for (n, frame) in frames.iter().enumerate() {
            let (bits, params) = enc.encode_with_params(frame);
            assert!(
                enc.state_is_finite(),
                "{what}: encoder state not finite after frame {n}"
            );
            assert!(
                params.wo.is_finite() && params.energy.is_finite(),
                "{what}: frame {n} has wo {} and energy {}",
                params.wo,
                params.energy
            );
            let lsps = params.lsps;
            assert!(
                lsps.iter().all(|l| l.is_finite() && *l > 0.0 && *l < PI)
                    && lsps.windows(2).all(|w| w[0] < w[1]),
                "{what}: frame {n} LSPs are not finite and strictly increasing \
                 in (0, π): {lsps:?}"
            );
            dec.decode(&bits);
            assert!(
                dec.state_is_finite(),
                "{what}: decoder state not finite after frame {n} ({bits:02x?})"
            );
        }
    }
}

/// 3 dB as an amplitude ratio.
fn plus_3_db() -> f64 {
    10f64.powf(3.0 / 20.0)
}

/// On a long run of random frames the decoder is no more than 3 dB louder
/// than `c2dec` on the same frames, and clips at most 1% of its samples.
#[test]
fn garbage_output_is_bounded() {
    let out = decode_all(&mut new_codec(), &garbage_frames());
    let (level, clipped) = (rms(&out), clipped_share(&out));
    let limit = C2DEC_GARBAGE_RMS * plus_3_db();
    eprintln!("garbage: RMS {level:.0} (limit {limit:.0}), clipped {clipped:.4}");
    assert!(level <= limit, "garbage RMS {level:.0} over {limit:.0}");
    assert!(
        clipped <= 0.01,
        "garbage clipped share {clipped:.4} over 0.01"
    );
}

/// Real speech with every 10th frame replaced by a garbage frame, the
/// common case on air: no more than 3 dB louder than the clean decode, and
/// at most 1% of samples clipped.
#[test]
fn scattered_bit_errors_stay_bounded() {
    let garbage = garbage_frames();
    let mut next = garbage.iter().cycle();
    for clip in common::clips().iter().filter(|c| c.set == "heldout") {
        let clean = decode_all(&mut new_codec(), &clip.ref_bits);
        let corrupted_bits: Vec<[u8; 8]> = clip
            .ref_bits
            .iter()
            .enumerate()
            .map(|(n, b)| {
                if n % 10 == 9 {
                    *next.next().unwrap()
                } else {
                    *b
                }
            })
            .collect();
        let corrupted = decode_all(&mut new_codec(), &corrupted_bits);
        let (clean_rms, bad_rms) = (rms(&clean), rms(&corrupted));
        let clipped = clipped_share(&corrupted);
        eprintln!(
            "{}: clean RMS {clean_rms:.0}, corrupted RMS {bad_rms:.0}, clipped {clipped:.4}",
            clip.name
        );
        assert!(
            bad_rms <= clean_rms * plus_3_db(),
            "{}: corrupted RMS {bad_rms:.0} more than 3 dB over clean {clean_rms:.0}",
            clip.name
        );
        assert!(
            clipped <= 0.01,
            "{}: corrupted clipped share {clipped:.4} over 0.01",
            clip.name
        );
    }
}

/// The garbage frames with the energy field forced to index 0.
fn quiet_garbage() -> Vec<[u8; 8]> {
    let profile = CodebookProfile::analytical();
    garbage_frames()
        .iter()
        .map(|b| {
            let q = unpack_3200(b, &profile.lsp_bits, profile.use_gray);
            pack(&QuantizedFrame { energy_idx: 0, ..q })
        })
        .collect()
}

/// RMS of a fresh decoder playing `count` copies of the energy-0 base frame:
/// the level the quiet-garbage bounds are twice of.
fn energy_0_base_rms(count: usize) -> f64 {
    let steady = pack(&QuantizedFrame {
        energy_idx: 0,
        ..base_frame()
    });
    rms(&decode_all(&mut new_codec(), &vec![steady; count]))
}

/// Garbage frames whose energy field is the lowest index stay quiet: no
/// more than twice the RMS of the energy-0 steady frame.
#[test]
fn quiet_garbage_stays_quiet() {
    let quiet = quiet_garbage();
    let out = decode_all(&mut new_codec(), &quiet);
    let (level, ref_level) = (rms(&out), energy_0_base_rms(quiet.len()));
    eprintln!("quiet garbage RMS {level:.1}, energy-0 base frame RMS {ref_level:.1}");
    assert!(
        level <= 2.0 * ref_level,
        "quiet garbage RMS {level:.1} over twice the energy-0 frame's {ref_level:.1}"
    );
}

/// Frames a run of energy-0 garbage may take to settle after loud frames.
const QUIET_SETTLE_FRAMES: usize = 50;

/// Frames of quiet garbage decoded after each loud lead-in.
const QUIET_RUN_FRAMES: usize = 2_000;

/// Frames in the first window checked after settling.
const QUIET_WINDOW_FRAMES: usize = 25;

/// After loud frames, a run of energy-0 garbage settles within
/// [`QUIET_SETTLE_FRAMES`] frames to the bound `quiet_garbage_stays_quiet`
/// uses: from then on, both the next [`QUIET_WINDOW_FRAMES`] frames and the
/// whole rest of the run are within twice the energy-0 base frame's RMS.
///
/// The lead-ins: a held-out speech clip, 50 copies of the base frame at the
/// top energy index, and 50 raw garbage frames (which mostly sit at the
/// decoder's level ceiling).
#[test]
fn quiet_garbage_settles_after_loud_frames() {
    let speech = common::clips()
        .into_iter()
        .find(|c| c.set == "heldout")
        .expect("golden/heldout has a clip")
        .ref_bits;
    let loud_base = vec![
        pack(&QuantizedFrame {
            energy_idx: 31,
            ..base_frame()
        });
        50
    ];
    let loud_garbage = garbage_frames()[QUIET_RUN_FRAMES..QUIET_RUN_FRAMES + 50].to_vec();
    let quiet = &quiet_garbage()[..QUIET_RUN_FRAMES];
    let bound = 2.0 * energy_0_base_rms(QUIET_RUN_FRAMES);
    let f = common::FRAME_SAMPLES;
    for (what, lead_in) in [
        ("speech", speech),
        ("energy-31 base frame", loud_base),
        ("raw garbage", loud_garbage),
    ] {
        let mut dec = new_codec();
        decode_all(&mut dec, &lead_in);
        let out = decode_all(&mut dec, quiet);
        let settling = rms(&out[..QUIET_SETTLE_FRAMES * f]);
        let window =
            rms(&out[QUIET_SETTLE_FRAMES * f..(QUIET_SETTLE_FRAMES + QUIET_WINDOW_FRAMES) * f]);
        let rest = rms(&out[QUIET_SETTLE_FRAMES * f..]);
        eprintln!(
            "after {what}: first {QUIET_SETTLE_FRAMES} frames RMS {settling:.1}, next \
             {QUIET_WINDOW_FRAMES} {window:.1}, rest {rest:.1} (bound {bound:.1})"
        );
        assert!(
            window <= bound && rest <= bound,
            "after {what}: quiet garbage not settled after {QUIET_SETTLE_FRAMES} frames: \
             next {QUIET_WINDOW_FRAMES} frames RMS {window:.1}, rest {rest:.1}, bound {bound:.1}"
        );
    }
}
