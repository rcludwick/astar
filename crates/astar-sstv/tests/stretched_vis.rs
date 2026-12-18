// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

//! Pictures whose VIS header came through a link that inserted a whole
//! 20 ms audio frame into the header's data bits.
//!
//! slowrx reads the header's bits on a fixed 30 ms grid, so a header whose
//! bits arrive 20 ms long fails its check and slowrx starts nothing. astar
//! reads the header itself, with timing slack, and when it hears a valid
//! header slowrx missed it decodes the picture in that header's mode.

#![allow(
    clippy::cast_possible_truncation,
    clippy::cast_precision_loss,
    clippy::cast_sign_loss
)]

mod common;

use astar_sstv::{Decoder, Event, Mode, Picture};
use common::{
    encode, expected_size, header_len, mean_abs_error, noise, repeat_frame, run, tone, vis_start,
};

/// `mode`'s whole transmission with one 20 ms frame inserted `ms` into the
/// header's data bits (after the 30 ms start bit).
fn stretched(mode: Mode, rate: u32, ms: usize) -> Vec<i16> {
    let at = vis_start(mode, rate) + (30 + ms) * rate as usize / 1000;
    repeat_frame(&encode(mode, rate), rate, at)
}

/// Feed `samples` and a second of zeros after them, and return every event.
fn events_of(samples: &[i16], rate: u32) -> Vec<Event> {
    let mut d = Decoder::new(rate).expect("decoder");
    let mut padded = samples.to_vec();
    padded.extend(std::iter::repeat_n(0, rate as usize));
    let mut events = run(&mut d, &padded);
    events.extend(d.finish());
    events
}

fn finished(events: &[Event]) -> Vec<&Picture> {
    events
        .iter()
        .filter_map(|e| match e {
            Event::Finished(p) => Some(p),
            _ => None,
        })
        .collect()
}

fn started(events: &[Event]) -> usize {
    events
        .iter()
        .filter(|e| matches!(e, Event::Started { .. }))
        .count()
}

/// Exactly one picture started and finished, in `mode`, and it looks like
/// the test picture.
fn assert_one_good(events: &[Event], mode: Mode, max_error: f64) {
    assert_eq!(started(events), 1, "{mode:?}: pictures started");
    let pics = finished(events);
    assert_eq!(pics.len(), 1, "{mode:?}: pictures finished");
    let pic = pics[0];
    assert_eq!(pic.mode, mode);
    assert_eq!((pic.width, pic.height), expected_size(mode));
    assert!(pic.quality >= 0.43, "{mode:?} quality {}", pic.quality);
    let err = mean_abs_error(pic, mode);
    eprintln!("{mode:?}: quality {:.2}, mean error {err:.2}", pic.quality);
    assert!(err <= max_error, "{mode:?} mean error {err}");
}

#[test]
fn robot36_with_a_frame_inside_its_first_zeros_decodes() {
    let rate = 8_000;
    assert_one_good(
        &events_of(&stretched(Mode::Robot36, rate, 20), rate),
        Mode::Robot36,
        25.0,
    );
}

#[test]
fn robot36_with_a_frame_inside_a_single_one_bit_decodes() {
    // Robot 36 is code 8: bits 0 0 0 1 0 0 0, parity 1. Bit 3 is the
    // lone 1 at 90-120 ms.
    let rate = 8_000;
    assert_one_good(
        &events_of(&stretched(Mode::Robot36, rate, 95), rate),
        Mode::Robot36,
        25.0,
    );
}

#[test]
fn robot36_with_a_stretched_header_decodes_at_16k() {
    let rate = 16_000;
    assert_one_good(
        &events_of(&stretched(Mode::Robot36, rate, 20), rate),
        Mode::Robot36,
        25.0,
    );
}

#[test]
fn scottie2_and_martin1_with_stretched_headers_decode() {
    let rate = 8_000;
    for mode in [Mode::Scottie2, Mode::Martin1] {
        assert_one_good(&events_of(&stretched(mode, rate, 20), rate), mode, 25.0);
    }
}

#[test]
fn a_stretched_header_and_stretched_lines_still_decode() {
    // Tonight's Robot 36: the header 20 ms long, and a few lines later in
    // the picture each 20 ms long too.
    let rate = 8_000;
    let mut audio = stretched(Mode::Robot36, rate, 20);
    let picture = header_len(Mode::Robot36, rate) + rate as usize / 50;
    for secs in [5.0, 13.0, 24.0] {
        let at = picture + (secs * f64::from(rate)) as usize;
        audio = repeat_frame(&audio, rate, at);
    }
    assert_one_good(&events_of(&audio, rate), Mode::Robot36, 30.0);
}

#[test]
fn a_clean_header_gives_exactly_one_picture() {
    let rate = 8_000;
    for mode in [Mode::Robot36, Mode::Scottie2] {
        assert_one_good(&events_of(&encode(mode, rate), rate), mode, 25.0);
    }
}

#[test]
fn a_header_with_a_broken_parity_bit_starts_nothing() {
    // Robot 36's parity bit (1100 Hz, a 1) replaced by a 0 (1300 Hz): the
    // code reads as 8 with odd parity, which no sender sends.
    let rate = 8_000;
    let mut audio = encode(Mode::Robot36, rate);
    let parity = vis_start(Mode::Robot36, rate) + 30 * 8 * rate as usize / 1000;
    let zero = tone(1300.0, 0.030, rate);
    audio[parity..parity + zero.len()].copy_from_slice(&zero);
    // And stretched, so slowrx's own check is not the only one in play.
    let audio = repeat_frame(
        &audio,
        rate,
        vis_start(Mode::Robot36, rate) + 50 * rate as usize / 1000,
    );
    let events = events_of(&audio, rate);
    assert_eq!(started(&events), 0, "{events:?}");
}

#[test]
fn leaders_with_garbage_bits_start_nothing() {
    let rate = 8_000;
    let mut audio = encode(Mode::Robot36, rate);
    let bits = vis_start(Mode::Robot36, rate) + 30 * rate as usize / 1000;
    let junk = noise(0.240, rate, 5);
    audio[bits..bits + junk.len()].copy_from_slice(&junk);
    let events = events_of(&audio, rate);
    assert_eq!(started(&events), 0, "{:?}", events.len());
}

#[test]
fn a_stretched_header_then_a_clean_one_gives_two_pictures() {
    // After the rescued picture, nothing is left over from the rescue: the next
    // picture decodes in its own header's mode.
    let rate = 8_000;
    let mut audio = stretched(Mode::Robot36, rate, 20);
    audio.extend(std::iter::repeat_n(0, rate as usize / 2));
    audio.extend(encode(Mode::Scottie2, rate));
    let events = events_of(&audio, rate);
    let modes: Vec<Mode> = finished(&events).iter().map(|p| p.mode).collect();
    assert_eq!(modes, [Mode::Robot36, Mode::Scottie2]);
    assert_eq!(started(&events), 2);
}
