//! The codec runs at least ten times faster than real time in release
//! builds. Real time is 20 ms of audio per 160-sample frame.
//!
//! The test takes the longest `tune` clip (most frames in
//! `golden/MANIFEST.txt`, first in manifest order on a tie), then times
//! encoding its PCM and decoding its reference bits separately. Each uses a
//! fresh `Codec2` per run, and the best of 5 runs counts. It writes no
//! files, so it runs in parallel with the other tests.

mod common;

use std::fs;
use std::hint::black_box;
use std::time::{Duration, Instant};

use astar_codec2::{Codec2, Codec2Mode, Codec2Voice};
use common::{FRAME_SAMPLES, golden_dir};

/// Runs timed per measurement; the fastest counts.
const RUNS: usize = 5;

/// Audio per frame, in seconds.
const FRAME_SECONDS: f64 = 0.020;

/// The slowest acceptable speed, as a multiple of real time.
const MIN_REAL_TIME: f64 = 10.0;

/// The name of the `tune` clip with the most frames in `MANIFEST.txt`.
fn longest_tune_clip() -> String {
    let path = golden_dir().join("MANIFEST.txt");
    let text = fs::read_to_string(&path).unwrap_or_else(|e| panic!("read {}: {e}", path.display()));
    let mut best: Option<(String, usize)> = None;
    for line in text.lines() {
        let Some((clip, frames)) = line.split_once(' ') else {
            continue;
        };
        let Some(name) = clip.strip_prefix("tune/") else {
            continue;
        };
        let frames: usize = frames
            .trim()
            .parse()
            .unwrap_or_else(|e| panic!("MANIFEST.txt line {line:?}: {e}"));
        // Strictly greater, so the first in manifest order wins a tie.
        if best.as_ref().is_none_or(|(_, n)| frames > *n) {
            best = Some((name.to_string(), frames));
        }
    }
    best.expect("MANIFEST.txt lists no tune clips").0
}

/// The fastest of `RUNS` calls to `f`.
fn best_of(mut f: impl FnMut()) -> Duration {
    (0..RUNS)
        .map(|_| {
            let start = Instant::now();
            f();
            start.elapsed()
        })
        .min()
        .unwrap()
}

#[test]
fn runs_ten_times_faster_than_real_time() {
    // A debug build is too slow for its figures to mean anything, so it
    // skips the timing altogether.
    if cfg!(debug_assertions) {
        println!("speed is only checked in release builds");
        return;
    }
    let name = longest_tune_clip();
    let clip = common::clips()
        .into_iter()
        .find(|c| c.set == "tune" && c.name == name)
        .unwrap_or_else(|| panic!("tune clip {name} not found in golden/"));
    let (frames, rest) = clip.pcm.as_chunks::<FRAME_SAMPLES>();
    assert!(rest.is_empty(), "{name}: PCM is not whole frames");
    let audio_seconds = frames.len() as f64 * FRAME_SECONDS;
    let bits_seconds = clip.ref_bits.len() as f64 * FRAME_SECONDS;

    let encode = best_of(|| {
        let mut enc = Codec2::new(Codec2Mode::Mode3200);
        for frame in frames {
            black_box(enc.encode(black_box(frame)));
        }
    });
    let decode = best_of(|| {
        let mut dec = Codec2::new(Codec2Mode::Mode3200);
        for bits in &clip.ref_bits {
            black_box(dec.decode(black_box(bits)));
        }
    });

    let encode_x = audio_seconds / encode.as_secs_f64();
    let decode_x = bits_seconds / decode.as_secs_f64();
    println!(
        "{name}: {} frames encoded, {} frames decoded",
        frames.len(),
        clip.ref_bits.len()
    );
    println!("encode: {encode_x:.1}× real time (best of {RUNS}: {encode:?})");
    println!("decode: {decode_x:.1}× real time (best of {RUNS}: {decode:?})");

    assert!(
        encode_x >= MIN_REAL_TIME,
        "encode runs at only {encode_x:.1}× real time; needs {MIN_REAL_TIME}×"
    );
    assert!(
        decode_x >= MIN_REAL_TIME,
        "decode runs at only {decode_x:.1}× real time; needs {MIN_REAL_TIME}×"
    );
}
