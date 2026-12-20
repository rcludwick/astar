//! The decoder's behaviour at a change of voicing: going from voiced to
//! unvoiced and back must not click.
//!
//! Each test builds its own `Codec2` and writes no files, so they run in
//! parallel.

mod common;

use astar_codec2::bitpack::{QuantizedFrame, pack_3200};
use astar_codec2::{CodebookProfile, Codec2, Codec2Mode, Codec2Voice};
use common::FRAME_SAMPLES;
use common::sweep_frames::base_frame;

/// Frames in each of the three runs: voiced, unvoiced, voiced.
const RUN_FRAMES: usize = 20;

/// Samples either side of a voicing change searched for a click.
const CHANGE_RADIUS: usize = 80;

/// Frames at the start of the first voiced run left out of the steady
/// measurement, so the decoder's start-up isn't counted as steady.
const SETTLE_FRAMES: usize = 5;

/// Packs a frame with the built-in code tables.
fn pack(q: &QuantizedFrame) -> [u8; 8] {
    let profile = CodebookProfile::analytical();
    pack_3200(q, &profile.lsp_bits, profile.use_gray)
}

/// The largest absolute sample-to-sample step in `pcm[range]`.
fn largest_step(pcm: &[i16], range: std::ops::Range<usize>) -> i32 {
    pcm[range]
        .windows(2)
        .map(|w| (i32::from(w[1]) - i32::from(w[0])).abs())
        .max()
        .unwrap_or(0)
}

/// Review Focus 4: 20 voiced base frames, 20 unvoiced, 20 voiced. Within
/// ±80 samples of each change, no sample-to-sample step may be more than
/// twice the largest step inside the steady voiced run.
#[test]
fn voicing_change_has_no_click() {
    let voiced = pack(&base_frame());
    let unvoiced = pack(&QuantizedFrame {
        voiced: [false, false],
        ..base_frame()
    });
    let mut dec = Codec2::new(Codec2Mode::Mode3200);
    let mut pcm = Vec::with_capacity(3 * RUN_FRAMES * FRAME_SAMPLES);
    for bits in [voiced, unvoiced, voiced] {
        for _ in 0..RUN_FRAMES {
            pcm.extend_from_slice(&dec.decode(&bits));
        }
    }

    let steady = largest_step(
        &pcm,
        SETTLE_FRAMES * FRAME_SAMPLES..RUN_FRAMES * FRAME_SAMPLES,
    );
    assert!(steady > 0, "the steady voiced run is silent");
    for change in [RUN_FRAMES, 2 * RUN_FRAMES] {
        let at = change * FRAME_SAMPLES;
        let step = largest_step(&pcm, at - CHANGE_RADIUS..at + CHANGE_RADIUS);
        eprintln!("voicing change at sample {at}: largest step {step}, steady {steady}");
        assert!(
            step <= 2 * steady,
            "voicing change at sample {at}: largest step {step}, more than 2 × the steady \
             voiced run's {steady}"
        );
    }
}
