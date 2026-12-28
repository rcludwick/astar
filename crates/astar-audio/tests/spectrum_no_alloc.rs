// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.
//! The spectrum analyzer runs inside the audio callbacks, so once its first
//! window is full, feeding it must never touch the heap: not for the FFT, not
//! for the frames it keeps, and not for a chunk larger than its window.
//!
//! The counter is per thread, so only this test's own calls show up in it.

use std::alloc::{GlobalAlloc, Layout, System};
use std::cell::Cell;
use std::sync::{Arc, Mutex};

use astar_audio::OutputSource;
use astar_audio::mixer::Mixer;
use astar_audio::router::OutputBus;
use astar_audio::spectrum::{FFT_SIZE, SPECTRUM_BINS, SpectrumAnalyzer};

thread_local! {
    static ALLOCATIONS: Cell<u64> = const { Cell::new(0) };
}

/// Counts this thread's allocations, so the test harness's own don't show.
struct Counting;

// SAFETY: every call goes straight to `System`, which upholds the contract.
unsafe impl GlobalAlloc for Counting {
    unsafe fn alloc(&self, layout: Layout) -> *mut u8 {
        let _ = ALLOCATIONS.try_with(|n| n.set(n.get() + 1));
        // SAFETY: the caller's `layout` is passed through unchanged.
        unsafe { System.alloc(layout) }
    }

    unsafe fn dealloc(&self, ptr: *mut u8, layout: Layout) {
        // SAFETY: `ptr` came from `System.alloc` above, with this `layout`.
        unsafe { System.dealloc(ptr, layout) }
    }
}

#[global_allocator]
static COUNTING: Counting = Counting;

#[test]
fn pushing_allocates_nothing_after_the_first_window() {
    let mut sa = SpectrumAnalyzer::new(16_000);
    let sound = vec![0.25_f32; FFT_SIZE * 5];
    let mut out = vec![0.0_f32; 8 * SPECTRUM_BINS];
    sa.push(&sound[..FFT_SIZE]);

    let before = ALLOCATIONS.with(Cell::get);
    let mut cursor = 0;
    let mut frames = 0;
    // One device callback's worth, a voice frame, and one larger than two
    // windows.
    for chunk in [512, 320, 160, 1, FFT_SIZE * 5] {
        for _ in 0..40 {
            sa.push(&sound[..chunk]);
            sa.forget_sound();
            let (n, next) = sa.frames_since(cursor, &mut out);
            frames += n;
            cursor = next;
        }
    }
    let after = ALLOCATIONS.with(Cell::get);

    assert!(frames > 100, "the analyzer did run: {frames} frames");
    assert_eq!(after - before, 0);
}

/// An output bus is told of the silence its device played inside the device's
/// callback too.
#[test]
fn silence_on_an_output_bus_allocates_nothing() {
    let mut bus = OutputBus::new(Arc::new(Mutex::new(Mixer::new())), 16_000);
    let spectrum = bus.rx_spectrum();
    // macOS makes a mutex when it is first locked.
    assert_eq!(spectrum.lock().unwrap().fft_count(), 0);

    let before = ALLOCATIONS.with(Cell::get);
    for samples in [441, 512, 1, 0, 48_000] {
        for _ in 0..40 {
            bus.played_silence(samples, 44_100);
        }
    }
    let after = ALLOCATIONS.with(Cell::get);

    assert!(spectrum.lock().unwrap().fft_count() > 100);
    assert_eq!(after - before, 0);
}
