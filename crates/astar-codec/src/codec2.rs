// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.
//! Codec 2 speech vocoder — the payload codec M17 rides over (iax-f2b8).
//!
//! Three backends, chosen by [`M17Vocoder`]:
//!
//! - **Native** ([`M17Vocoder::Native`], the default): astar's own pure-Rust
//!   Codec 2 3200 (`astar-codec2`, AGPL-3.0-only, zero dependencies). It is
//!   a plain dependency, so every build — a bare `cargo build` included —
//!   has a working M17 voice codec and links no LGPL code.
//! - **Reference** ([`M17Vocoder::Reference`]): the LGPL implementations,
//!   both opt-in via Cargo features, tried in this order:
//!   - `codec2-runtime`: `dlopen`/`dlsym`s a system `libcodec2` (the C
//!     reference implementation, LGPL-2.1) at runtime via `libloading`. No
//!     licensed code is linked into the binary; if the library isn't present
//!     at any of the candidate paths, this backend is skipped.
//!   - `codec2-static`: links the `codec2` crate directly (a pure-Rust
//!     reimplementation, dual `LGPL-2.1-only AND MIT` licensed).
//!
//! All three speak the same 64-bit frame, so a station on one interoperates
//! on the air with a station on another.
//!
//! # Licensing (read before touching `Cargo.toml`)
//!
//! The `codec2` crate carries LGPL terms. It may **only** ever be pulled in
//! behind the `codec2-static` feature, and that feature must **never** be
//! part of any crate's default feature set — that's what keeps a plain
//! `cargo build` (here or in anything depending on this crate) free of LGPL
//! code. Verify with:
//!
//! ```sh
//! cargo tree -p astar-codec                                      # astar-codec2; no codec2, no libloading
//! cargo tree -p astar-codec --features codec2-static,codec2-runtime
//! ```
//!
//! Mode is fixed at `CODEC2_MODE_3200` (64 bits / 20 ms frame, 160 samples
//! @ 8 kHz) — the rate M17 payloads use.

use std::path::PathBuf;

pub use crate::vocoder_choice::M17Vocoder;

/// A live Codec 2 encoder/decoder instance, mode 3200: 160 PCM samples
/// (20 ms @ 8 kHz) encode to / decode from 8 bytes (64 bits).
pub trait Codec2Voice: Send {
    /// Encode one 20 ms frame of 16-bit linear PCM into 64 compressed bits.
    fn encode(&mut self, pcm: &[i16; 160]) -> [u8; 8];
    /// Decode 64 compressed bits back into one 20 ms frame of PCM.
    fn decode(&mut self, bits: &[u8; 8]) -> [i16; 160];
}

/// Which concrete implementation backed a [`Codec2Voice`] returned by
/// [`open_codec2`] / [`open_codec2_with`].
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Codec2Backend {
    /// astar's own pure-Rust Codec 2 3200 (`astar-codec2`, AGPL). Always
    /// compiled in.
    Native,
    /// Statically linked pure-Rust `codec2` crate (`codec2-static` feature).
    Static,
    /// `dlopen`ed system `libcodec2` (`codec2-runtime` feature).
    Runtime,
}

/// `true` when the Codec 2 reference ([`M17Vocoder::Reference`]) can be
/// opened right now under `search_dirs`: the linked `codec2-static` backend,
/// or a system `libcodec2` the `codec2-runtime` loader finds and accepts.
///
/// A real probe, not a build flag: every `m17` build has `codec2-runtime`
/// compiled, so "compiled" says nothing about whether a library is there.
/// The runtime half `dlopen`s candidates (running their initialisers), so
/// call it only with operator-controlled directories, as [`open_reference`]
/// requires.
#[must_use]
pub fn reference_codec2_available(search_dirs: &[PathBuf]) -> bool {
    open_reference(search_dirs).is_some()
}

/// Open the default M17 voice codec: astar's own ([`M17Vocoder::Native`]).
/// Always `Some`; `search_dirs` matters only to [`open_codec2_with`]'s
/// reference backends and is kept so existing callers need not change.
#[must_use]
pub fn open_codec2(search_dirs: &[PathBuf]) -> Option<(Box<dyn Codec2Voice>, Codec2Backend)> {
    open_codec2_with(M17Vocoder::Native, search_dirs)
}

/// Open a Codec 2 voice instance for `choice`.
///
/// [`M17Vocoder::Native`] always succeeds. [`M17Vocoder::Reference`] never
/// falls back to Native: it returns `None` when neither LGPL backend is
/// compiled in or found, so the caller can say so rather than quietly use
/// a codec the operator did not pick. See [`open_reference`] for its search.
#[must_use]
pub fn open_codec2_with(
    choice: M17Vocoder,
    search_dirs: &[PathBuf],
) -> Option<(Box<dyn Codec2Voice>, Codec2Backend)> {
    match choice {
        M17Vocoder::Native => Some((Box::new(NativeCodec2::new()), Codec2Backend::Native)),
        M17Vocoder::Reference => open_reference(search_dirs),
    }
}

/// Open a Codec 2 reference instance, preferring the runtime-loaded system
/// library over the statically-linked backend.
///
/// Search order:
/// 1. `IAX_CODEC2_PATH` env var, if set — a single file path override.
/// 2. Each of `search_dirs`, joined with each platform library name in turn
///    (`libcodec2.dylib` on macOS; elsewhere `libcodec2.so`, then the
///    versioned `libcodec2.so.1.2`, `.1.1` and `.1.0` a distribution's
///    runtime package installs without the unversioned symlink).
/// 3. Hard-coded system directories (`/opt/homebrew/lib`, `/usr/local/lib`,
///    `/usr/lib`, and on Linux the Debian multiarch
///    `/usr/lib/x86_64-linux-gnu` and `/usr/lib/aarch64-linux-gnu`), with
///    the same names.
///
/// Each candidate is `dlopen`ed and sanity-checked (`codec2_samples_per_frame
/// == 160 && codec2_bits_per_frame == 64` for mode 3200); a candidate that
/// fails to load or fails the sanity check is rejected (destroyed/unloaded)
/// and the search continues. Only available when `codec2-runtime` is
/// enabled; otherwise this step is skipped entirely.
///
/// If no runtime library was found (or `codec2-runtime` isn't enabled),
/// falls back to the statically-linked backend when `codec2-static` is
/// enabled. Returns `None` if neither backend is available/enabled or no
/// library could be found.
#[must_use]
pub fn open_reference(search_dirs: &[PathBuf]) -> Option<(Box<dyn Codec2Voice>, Codec2Backend)> {
    // Always "use" the parameter: some feature combos below never reference
    // it (e.g. `codec2-static` only), and `&[PathBuf]` is a reference so this
    // costs nothing and moves nothing.
    let _ = search_dirs;

    #[cfg(feature = "codec2-runtime")]
    {
        if let Some(voice) = runtime::try_open(search_dirs) {
            return Some((Box::new(voice), Codec2Backend::Runtime));
        }
    }

    #[cfg(feature = "codec2-static")]
    {
        Some((
            Box::new(static_backend::StaticCodec2::new()),
            Codec2Backend::Static,
        ))
    }

    #[cfg(not(feature = "codec2-static"))]
    {
        None
    }
}

/// Cheap probe for whether the default codec ([`M17Vocoder::Native`]) is
/// available. Always `true`; kept for existing callers. See
/// [`codec2_available_with`].
#[must_use]
pub fn codec2_available(search_dirs: &[PathBuf]) -> bool {
    codec2_available_with(M17Vocoder::Native, search_dirs)
}

/// Cheap probe for whether `choice` can be opened under the given search
/// dirs, without keeping the instance around.
///
/// Not cached: `search_dirs` legitimately varies between calls (tests point
/// it at different fixture directories), and a cache would need to be keyed
/// on that argument to stay correct — the probe itself (a handful of
/// `dlopen`/function calls, or none at all for the static backend) is cheap
/// enough that a plain re-probe is simpler and safer than stale state.
#[must_use]
pub fn codec2_available_with(choice: M17Vocoder, search_dirs: &[PathBuf]) -> bool {
    match choice {
        M17Vocoder::Native => true,
        M17Vocoder::Reference => reference_codec2_available(search_dirs),
    }
}

// ---------------------------------------------------------------------
// Native backend: astar's own pure-Rust Codec 2 3200.
// ---------------------------------------------------------------------

/// Wraps `astar_codec2::Codec2` in mode 3200. No FFI, no unsafe, no LGPL.
struct NativeCodec2 {
    inner: astar_codec2::Codec2,
}

impl NativeCodec2 {
    fn new() -> Self {
        let inner = astar_codec2::Codec2::new(astar_codec2::Codec2Mode::Mode3200);
        debug_assert_eq!(inner.samples_per_frame(), 160);
        debug_assert_eq!(inner.bits_per_frame(), 64);
        Self { inner }
    }
}

impl Codec2Voice for NativeCodec2 {
    fn encode(&mut self, pcm: &[i16; 160]) -> [u8; 8] {
        astar_codec2::Codec2Voice::encode(&mut self.inner, pcm)
    }

    fn decode(&mut self, bits: &[u8; 8]) -> [i16; 160] {
        astar_codec2::Codec2Voice::decode(&mut self.inner, bits)
    }
}

// ---------------------------------------------------------------------
// Static backend: links the pure-Rust `codec2` crate directly.
// ---------------------------------------------------------------------

#[cfg(feature = "codec2-static")]
mod static_backend {
    use super::Codec2Voice;

    /// Wraps `codec2::Codec2` (pinned `codec2 = "0.3.1"`, a pure-Rust
    /// reimplementation — no FFI, no unsafe). Its API: `Codec2::new(mode)`,
    /// `.samples_per_frame()`, `.bits_per_frame()`,
    /// `.encode(&mut [u8], &[i16])`, `.decode(&mut [i16], &[u8])`.
    pub(super) struct StaticCodec2 {
        inner: codec2::Codec2,
    }

    impl StaticCodec2 {
        pub(super) fn new() -> Self {
            let inner = codec2::Codec2::new(codec2::Codec2Mode::MODE_3200);
            debug_assert_eq!(inner.samples_per_frame(), 160);
            debug_assert_eq!(inner.bits_per_frame(), 64);
            Self { inner }
        }
    }

    impl Codec2Voice for StaticCodec2 {
        fn encode(&mut self, pcm: &[i16; 160]) -> [u8; 8] {
            let mut bits = [0u8; 8];
            self.inner.encode(&mut bits, pcm);
            bits
        }

        fn decode(&mut self, bits: &[u8; 8]) -> [i16; 160] {
            let mut out = [0i16; 160];
            self.inner.decode(&mut out, bits);
            out
        }
    }
}

// ---------------------------------------------------------------------
// Runtime backend: dlopen's a system libcodec2 via `libloading`.
// ---------------------------------------------------------------------

#[cfg(feature = "codec2-runtime")]
mod runtime {
    use super::Codec2Voice;
    use libloading::{Library, Symbol};
    use std::ffi::c_void;
    use std::os::raw::c_int;
    use std::path::{Path, PathBuf};

    /// `CODEC2_MODE_3200` from `codec2.h`.
    const CODEC2_MODE_3200: c_int = 0;

    type CreateFn = unsafe extern "C" fn(c_int) -> *mut c_void;
    type DestroyFn = unsafe extern "C" fn(*mut c_void);
    // codec2.h: `void codec2_encode(struct CODEC2*, unsigned char *bits, short *speech_in)`
    // (speech_in is non-const on the C side, even though it isn't mutated).
    type EncodeFn = unsafe extern "C" fn(*mut c_void, *mut u8, *mut i16);
    // codec2.h: `void codec2_decode(struct CODEC2*, short *speech_out, const unsigned char *bits)`
    type DecodeFn = unsafe extern "C" fn(*mut c_void, *mut i16, *const u8);
    type QueryFn = unsafe extern "C" fn(*mut c_void) -> c_int;

    /// File names tried in every directory, in order. macOS has one
    /// install name.
    #[cfg(target_os = "macos")]
    pub(super) fn platform_lib_names() -> &'static [&'static str] {
        &["libcodec2.dylib"]
    }
    /// File names tried in every directory, in order. The unversioned name
    /// exists only when a `-dev` package (or a source build) is installed;
    /// a distribution's runtime package ships just the versioned soname, so
    /// the known Codec 2 sonames follow, newest first.
    #[cfg(not(target_os = "macos"))]
    pub(super) fn platform_lib_names() -> &'static [&'static str] {
        &[
            "libcodec2.so",
            "libcodec2.so.1.2",
            "libcodec2.so.1.1",
            "libcodec2.so.1.0",
        ]
    }

    /// Directories always searched after the caller's own.
    #[cfg(target_os = "macos")]
    pub(super) fn default_lib_dirs() -> &'static [&'static str] {
        &["/opt/homebrew/lib", "/usr/local/lib", "/usr/lib"]
    }
    /// Directories always searched after the caller's own. Debian and
    /// Ubuntu install shared libraries under the multiarch directory, not
    /// `/usr/lib`, so a stock node's `libcodec2` lives in one of the last
    /// two.
    #[cfg(not(target_os = "macos"))]
    pub(super) fn default_lib_dirs() -> &'static [&'static str] {
        &[
            "/opt/homebrew/lib",
            "/usr/local/lib",
            "/usr/lib",
            "/usr/lib/x86_64-linux-gnu",
            "/usr/lib/aarch64-linux-gnu",
        ]
    }

    /// Build the ordered candidate list from explicit inputs: the override
    /// first, then every `search_dirs` entry joined with every name
    /// (directory-major), then every `default_dirs` entry the same way.
    ///
    /// Pure, so the order is testable on any target without touching the
    /// process environment. Every input is operator-controlled (env var,
    /// configured directories, the fixed lists above); nothing derived from
    /// network input may ever reach it, because `try_load` runs the chosen
    /// file's initialisers.
    pub(super) fn candidate_paths_from(
        env_override: Option<PathBuf>,
        search_dirs: &[PathBuf],
        default_dirs: &[&str],
        names: &[&str],
    ) -> Vec<PathBuf> {
        let mut candidates =
            Vec::with_capacity(1 + (search_dirs.len() + default_dirs.len()) * names.len());
        candidates.extend(env_override);
        for dir in search_dirs {
            candidates.extend(names.iter().map(|name| dir.join(name)));
        }
        for dir in default_dirs {
            let dir = Path::new(dir);
            candidates.extend(names.iter().map(|name| dir.join(name)));
        }
        candidates
    }

    /// The real candidate list: `IAX_CODEC2_PATH` wins, then `search_dirs`,
    /// then this platform's default directories, each with this platform's
    /// names.
    pub(super) fn candidate_paths(search_dirs: &[PathBuf]) -> Vec<PathBuf> {
        candidate_paths_from(
            std::env::var_os("IAX_CODEC2_PATH").map(PathBuf::from),
            search_dirs,
            default_lib_dirs(),
            platform_lib_names(),
        )
    }

    /// Runtime-loaded Codec 2 instance. Holds the `libloading::Library`
    /// alongside the raw fn pointers resolved from it: once a `Symbol` is
    /// dereferenced to a bare fn pointer (required to store it in a struct
    /// independent of the `Symbol`'s borrow), the compiler no longer tracks
    /// the lifetime relationship to the library — it is on us to keep
    /// `_lib` alive for as long as `encode_fn`/`decode_fn`/`destroy_fn` might
    /// be called, which owning it here (dropped only when `RuntimeCodec2`
    /// itself is dropped) guarantees.
    pub(super) struct RuntimeCodec2 {
        state: *mut c_void,
        encode_fn: EncodeFn,
        decode_fn: DecodeFn,
        destroy_fn: DestroyFn,
        _lib: Library,
    }

    impl Drop for RuntimeCodec2 {
        fn drop(&mut self) {
            // SAFETY: `state` was produced by `codec2_create` (from this same
            // `_lib`) and has not been freed anywhere else. `destroy_fn` is a
            // valid function pointer resolved from `_lib`, which is still
            // mapped at this point: Rust runs an explicit `Drop::drop` body
            // before recursively dropping the struct's fields, so `_lib` has
            // not been unloaded yet when this call happens.
            unsafe { (self.destroy_fn)(self.state) };
        }
    }

    // SAFETY: `RuntimeCodec2` owns its `CODEC2*` state exclusively (it is
    // never aliased outside this struct, never shared), and every method
    // takes `&mut self`, so calls into the C library are never concurrent
    // with each other for a given instance. `codec2_encode`/`codec2_decode`/
    // `codec2_destroy` operate purely on the passed-in state pointer per
    // `codec2.h` (no hidden global/thread-local state), so moving the whole
    // bundle — pointer, fn pointers, and the `Library` that keeps them valid
    // — to another thread is sound. We deliberately do not implement `Sync`.
    unsafe impl Send for RuntimeCodec2 {}

    impl Codec2Voice for RuntimeCodec2 {
        fn encode(&mut self, pcm: &[i16; 160]) -> [u8; 8] {
            let mut bits = [0u8; 8];
            let mut pcm_buf = *pcm; // C signature wants a non-const short*
            // SAFETY: `state` is a live `CODEC2*` created for this instance
            // by `codec2_create`; `bits` (8 bytes) and `pcm_buf` (160
            // samples) match the sizes the load-time sanity check confirmed
            // (`bits_per_frame == 64`, `samples_per_frame == 160`) for mode
            // 3200. `encode_fn` was resolved from `_lib`, which outlives
            // this call.
            unsafe {
                (self.encode_fn)(self.state, bits.as_mut_ptr(), pcm_buf.as_mut_ptr());
            }
            bits
        }

        fn decode(&mut self, bits: &[u8; 8]) -> [i16; 160] {
            let mut out = [0i16; 160];
            // SAFETY: as above; `bits` is `const` on the C side so passing
            // an immutable pointer is correct.
            unsafe {
                (self.decode_fn)(self.state, out.as_mut_ptr(), bits.as_ptr());
            }
            out
        }
    }

    /// Try every candidate path in order, returning the first one that
    /// loads and passes the mode-3200 sanity check.
    pub(super) fn try_open(search_dirs: &[PathBuf]) -> Option<RuntimeCodec2> {
        for path in candidate_paths(search_dirs) {
            if !path.is_file() {
                continue;
            }
            if let Some(voice) = try_load(&path) {
                return Some(voice);
            }
        }
        None
    }

    fn try_load(path: &Path) -> Option<RuntimeCodec2> {
        // SAFETY: `Library::new` runs the target's static
        // initializers/constructors — arbitrary code from disk. Every path
        // reaching this call comes from a fixed, non-attacker-controlled
        // allow-list: the `IAX_CODEC2_PATH` env var (operator-controlled,
        // same trust level as any other env-based config), caller-supplied
        // `search_dirs`, or the hard-coded system library paths above —
        // never data derived from network input or IAX2 wire content.
        let lib = unsafe { Library::new(path) }.ok()?;

        // SAFETY: `Library::get::<T>` looks up a named symbol and reinterprets
        // it as `T`; this is sound only if the symbol really has that
        // signature. We assume the loaded library is genuinely `libcodec2`
        // per the documented `codec2.h` prototypes, and back that assumption
        // with the samples/bits-per-frame sanity check below — a
        // same-named symbol in some unrelated library with an incompatible
        // ABI would be UB, which is exactly what restricting candidate paths
        // to the curated list above (never attacker-controlled) and this
        // sanity check together guard against.
        let create: Symbol<CreateFn> = unsafe { lib.get(b"codec2_create\0") }.ok()?;
        let destroy: Symbol<DestroyFn> = unsafe { lib.get(b"codec2_destroy\0") }.ok()?;
        let encode: Symbol<EncodeFn> = unsafe { lib.get(b"codec2_encode\0") }.ok()?;
        let decode: Symbol<DecodeFn> = unsafe { lib.get(b"codec2_decode\0") }.ok()?;
        let samples_per_frame: Symbol<QueryFn> =
            unsafe { lib.get(b"codec2_samples_per_frame\0") }.ok()?;
        let bits_per_frame: Symbol<QueryFn> =
            unsafe { lib.get(b"codec2_bits_per_frame\0") }.ok()?;

        // Copy each symbol out to a bare fn pointer now, while the `Symbol`
        // borrow still proves `lib` is alive; only the encode/decode/destroy
        // pointers are kept (in `RuntimeCodec2`, alongside `lib` itself).
        let create_fn: CreateFn = *create;
        let destroy_fn: DestroyFn = *destroy;
        let encode_fn: EncodeFn = *encode;
        let decode_fn: DecodeFn = *decode;
        let samples_per_frame_fn: QueryFn = *samples_per_frame;
        let bits_per_frame_fn: QueryFn = *bits_per_frame;

        // SAFETY: `create_fn` is `codec2_create` resolved above from a still
        // -live `lib`; `CODEC2_MODE_3200` (0) is a valid mode per codec2.h.
        let state = unsafe { create_fn(CODEC2_MODE_3200) };
        if state.is_null() {
            return None;
        }

        // SAFETY: `state` was just returned by `codec2_create` and has not
        // been freed; these query functions take only the state pointer.
        let samples = unsafe { samples_per_frame_fn(state) };
        let bits = unsafe { bits_per_frame_fn(state) };
        if samples != 160 || bits != 64 {
            // Wrong sanity values: not the library/mode we expect. Destroy
            // the state and reject this candidate; `lib` unloads when it's
            // dropped at the end of this function.
            // SAFETY: `state` is still valid (just created, not yet freed)
            // and `destroy_fn` comes from the same still-live `lib`.
            unsafe { destroy_fn(state) };
            return None;
        }

        Some(RuntimeCodec2 {
            state,
            encode_fn,
            decode_fn,
            destroy_fn,
            _lib: lib,
        })
    }
}

// ---------------------------------------------------------------------
// Tests
// ---------------------------------------------------------------------

/// Shared by the native and interop tests: a voiced, vowel-like test signal
/// and the measures that tell speech-like output from silence or noise.
#[cfg(test)]
#[allow(
    clippy::cast_possible_truncation,
    clippy::cast_precision_loss,
    clippy::cast_lossless
)]
mod test_signal {
    /// Frames fed through the codec: two seconds.
    pub(super) const FRAMES: usize = 100;
    /// Frames skipped before measuring, while the codec's state settles.
    pub(super) const SETTLE: usize = 10;

    /// A 125 Hz voiced sound: twelve harmonics with a falling, vowel-like
    /// spectrum, about -12 dBFS. 125 Hz is a period of exactly 64 samples.
    pub(super) fn vowel(frames: usize) -> Vec<[i16; 160]> {
        let f0 = 125.0_f64;
        (0..frames)
            .map(|f| {
                core::array::from_fn(|i| {
                    let t = (f * 160 + i) as f64 / 8000.0;
                    let v: f64 = (1..=12)
                        .map(|h| {
                            let h = f64::from(h);
                            (core::f64::consts::TAU * f0 * h * t).sin() / h
                        })
                        .sum();
                    (v * 3000.0) as i16
                })
            })
            .collect()
    }

    /// RMS of a run of frames.
    pub(super) fn rms(frames: &[[i16; 160]]) -> f64 {
        let (sum, n) = frames
            .iter()
            .flatten()
            .fold((0.0_f64, 0usize), |(s, n), &x| {
                (s + f64::from(x).powi(2), n + 1)
            });
        (sum / n as f64).sqrt()
    }

    /// The highest normalised autocorrelation over lags 40..=100 samples
    /// (80–200 Hz pitch): near 1 for a steady voiced sound, near 0 for
    /// noise.
    pub(super) fn periodicity(frames: &[[i16; 160]]) -> f64 {
        let x: Vec<f64> = frames.iter().flatten().map(|&v| f64::from(v)).collect();
        let energy: f64 = x.iter().map(|v| v * v).sum();
        (40..=100)
            .map(|lag| {
                let c: f64 = x.iter().zip(&x[lag..]).map(|(a, b)| a * b).sum();
                c / energy
            })
            .fold(f64::MIN, f64::max)
    }

    /// Asserts that `out` is speech-like: neither silence nor a blast of
    /// noise, at roughly the input's level, and voiced.
    pub(super) fn assert_speech_like(what: &str, input: &[[i16; 160]], out: &[[i16; 160]]) {
        let (rin, rout) = (rms(&input[SETTLE..]), rms(&out[SETTLE..]));
        assert!(
            rout > rin / 10.0 && rout < rin * 10.0,
            "{what}: output RMS {rout:.0} is not near the input's {rin:.0}"
        );
        let p = periodicity(&out[SETTLE..]);
        assert!(p > 0.5, "{what}: output is not voiced (periodicity {p:.2})");
    }
}

#[cfg(test)]
mod native_tests {
    use super::test_signal::{FRAMES, assert_speech_like, vowel};
    use super::{Codec2Backend, M17Vocoder, codec2_available, open_codec2, open_codec2_with};

    #[test]
    fn the_default_opener_is_the_native_codec_and_always_opens() {
        let (_, backend) = open_codec2(&[]).expect("the native codec is always compiled in");
        assert_eq!(backend, Codec2Backend::Native);
        let (_, backend) = open_codec2_with(M17Vocoder::Native, &[]).expect("native");
        assert_eq!(backend, Codec2Backend::Native);
        assert!(codec2_available(&[]));
    }

    #[test]
    fn native_round_trip_of_a_vowel_is_speech_like() {
        let (mut enc, _) = open_codec2(&[]).unwrap();
        let (mut dec, _) = open_codec2(&[]).unwrap();
        let input = vowel(FRAMES);
        let out: Vec<[i16; 160]> = input.iter().map(|f| dec.decode(&enc.encode(f))).collect();
        assert_speech_like("native → native", &input, &out);
    }

    #[test]
    fn native_silence_stays_quiet() {
        let (mut c2, _) = open_codec2(&[]).unwrap();
        let out: Vec<[i16; 160]> = (0..20)
            .map(|_| {
                let bits = c2.encode(&[0; 160]);
                c2.decode(&bits)
            })
            .collect();
        let peak = out
            .iter()
            .flatten()
            .map(|v| v.unsigned_abs())
            .max()
            .unwrap();
        assert!(peak < 1000, "silence decoded to a peak of {peak}");
    }

    /// The reference is never stood in for by the native codec: in a build
    /// with no reference backend the reference open is `None`.
    ///
    /// `just ci`'s workspace test step never compiles this (other members'
    /// dev-dependencies turn `codec2-static` on for the whole workspace
    /// build); it runs in `just ci`'s per-package `gsm-check` and
    /// `soft-ambe-check` steps, which test `-p astar-codec` alone.
    #[cfg(not(any(feature = "codec2-static", feature = "codec2-runtime")))]
    #[test]
    fn reference_is_none_without_a_reference_backend() {
        assert!(open_codec2_with(M17Vocoder::Reference, &[]).is_none());
        assert!(!super::codec2_available_with(M17Vocoder::Reference, &[]));
        assert!(!super::reference_codec2_available(&[]));
    }
}

/// The M17 wire format: astar's own codec and the reference must
/// understand each other's frames, or an astar station would be heard as
/// noise by every other M17 radio.
#[cfg(all(test, feature = "codec2-static"))]
mod interop_tests {
    use super::test_signal::{FRAMES, assert_speech_like, vowel};
    use super::{Codec2Backend, M17Vocoder, open_codec2_with};

    fn pair(enc: M17Vocoder, dec: M17Vocoder) -> Vec<[i16; 160]> {
        let (mut e, _) = open_codec2_with(enc, &[]).unwrap();
        let (mut d, _) = open_codec2_with(dec, &[]).unwrap();
        vowel(FRAMES)
            .iter()
            .map(|f| d.decode(&e.encode(f)))
            .collect()
    }

    #[test]
    fn the_reference_opens_and_is_not_the_native_codec() {
        let (_, backend) = open_codec2_with(M17Vocoder::Reference, &[]).unwrap();
        assert_ne!(backend, Codec2Backend::Native);
        assert!(super::reference_codec2_available(&[]));
    }

    #[test]
    fn native_encode_reference_decode_is_speech_like() {
        let out = pair(M17Vocoder::Native, M17Vocoder::Reference);
        assert_speech_like("native → reference", &vowel(FRAMES), &out);
    }

    #[test]
    fn reference_encode_native_decode_is_speech_like() {
        let out = pair(M17Vocoder::Reference, M17Vocoder::Native);
        assert_speech_like("reference → native", &vowel(FRAMES), &out);
    }

    #[test]
    fn reference_round_trip_is_speech_like_too() {
        // The yardstick the two cross tests are held to.
        let out = pair(M17Vocoder::Reference, M17Vocoder::Reference);
        assert_speech_like("reference → reference", &vowel(FRAMES), &out);
    }
}

#[cfg(all(test, feature = "codec2-static"))]
mod static_tests {
    use super::{M17Vocoder, open_codec2_with};

    #[test]
    #[allow(
        clippy::cast_possible_truncation,
        clippy::cast_precision_loss,
        clippy::cast_sign_loss,
        clippy::cast_lossless,
        clippy::cast_possible_wrap
    )]
    fn static_backend_round_trips_energy() {
        let (mut c2, _) = open_codec2_with(M17Vocoder::Reference, &[])
            .expect("static backend available under feature");
        // 160 samples of a 400 Hz tone at moderate level — codec2 must
        // preserve rough energy (it's a vocoder, not a waveform codec;
        // assert loosely).
        let pcm: [i16; 160] = core::array::from_fn(|i| {
            ((i as f32 * 400.0 * core::f32::consts::TAU / 8000.0).sin() * 8000.0) as i16
        });
        let bits = c2.encode(&pcm);
        let out = c2.decode(&bits);
        let energy = |s: &[i16]| s.iter().map(|&x| (x as i64).pow(2)).sum::<i64>() / s.len() as i64;
        assert!(
            energy(&out) > energy(&pcm) / 100,
            "decoded audio must not be silence"
        );
    }
}

#[cfg(all(test, feature = "codec2-runtime"))]
mod runtime_tests {
    use super::{Codec2Backend, open_reference, runtime};
    use std::path::PathBuf;
    use std::sync::Mutex;

    /// `IAX_CODEC2_PATH` is process-global mutable state; serialize every
    /// test that touches it so parallel test threads don't race the
    /// set/probe/remove sequence against each other.
    static ENV_LOCK: Mutex<()> = Mutex::new(());

    #[test]
    fn runtime_loader_fails_gracefully_when_absent() {
        let _guard = ENV_LOCK.lock().unwrap();

        let nonexistent = std::env::temp_dir().join("astar-codec2-does-not-exist.dylib");
        assert!(
            !nonexistent.exists(),
            "fixture must not exist for this test to mean anything"
        );

        // SAFETY: serialized by `ENV_LOCK` above; no other thread reads or
        // writes `IAX_CODEC2_PATH` while the guard is held.
        unsafe {
            std::env::set_var("IAX_CODEC2_PATH", &nonexistent);
        }
        let result = open_reference(&[]);
        // SAFETY: same serialization as the `set_var` above.
        unsafe {
            std::env::remove_var("IAX_CODEC2_PATH");
        }

        // The env override is bad on purpose. Branch on whether this
        // machine happens to have a real system libcodec2 at one of the
        // fallback search paths: either no system lib exists either
        // (graceful `None`, never a panic) or a real libcodec2 was found via
        // a fallback path (the bad override correctly failed and the search
        // continued) — both are a pass. A `Static` backend is only a pass
        // when `codec2-static` is *also* enabled in this build (open_codec2
        // falls through to it once the runtime search comes up empty); if
        // this is a `codec2-runtime`-only build, seeing `Static` would mean
        // it materialized out of nowhere, which would be a bug.
        #[cfg(feature = "codec2-static")]
        match result {
            // `codec2-static` is also on in this build: a real system lib
            // absent/rejected, a real one found, or the static fallback
            // kicking in are all correct outcomes here.
            None | Some((_, Codec2Backend::Runtime | Codec2Backend::Static)) => {}
            Some((_, Codec2Backend::Native)) => {
                panic!("the reference opener must never hand back the native codec");
            }
        }
        #[cfg(not(feature = "codec2-static"))]
        match result {
            None | Some((_, Codec2Backend::Runtime)) => {}
            Some((_, Codec2Backend::Static)) => {
                panic!("codec2-runtime-only build must never produce a Static backend");
            }
            Some((_, Codec2Backend::Native)) => {
                panic!("the reference opener must never hand back the native codec");
            }
        }
    }

    /// The whole search order, pinned on synthetic inputs so it means the
    /// same thing on every target: the operator's override first, then every
    /// configured directory with every name (directory-major, so one
    /// directory is exhausted before the next is tried), then the defaults
    /// the same way.
    #[test]
    fn candidate_paths_from_orders_override_then_search_dirs_then_defaults() {
        let got = runtime::candidate_paths_from(
            Some(PathBuf::from("/env/libcodec2.so.9")),
            &[PathBuf::from("/s1"), PathBuf::from("/s2")],
            &["/d1", "/d2"],
            &["libcodec2.so", "libcodec2.so.1.2"],
        );
        let want: Vec<PathBuf> = [
            "/env/libcodec2.so.9",
            "/s1/libcodec2.so",
            "/s1/libcodec2.so.1.2",
            "/s2/libcodec2.so",
            "/s2/libcodec2.so.1.2",
            "/d1/libcodec2.so",
            "/d1/libcodec2.so.1.2",
            "/d2/libcodec2.so",
            "/d2/libcodec2.so.1.2",
        ]
        .iter()
        .map(PathBuf::from)
        .collect();
        assert_eq!(got, want);
    }

    /// With no override the list starts at the first configured directory;
    /// nothing is invented in its place.
    #[test]
    fn candidate_paths_from_without_override_starts_at_search_dirs() {
        let got = runtime::candidate_paths_from(
            None,
            &[PathBuf::from("/s1")],
            &["/d1"],
            &["libcodec2.dylib"],
        );
        let want = vec![
            PathBuf::from("/s1/libcodec2.dylib"),
            PathBuf::from("/d1/libcodec2.dylib"),
        ];
        assert_eq!(got, want);
    }

    /// `candidate_paths` reads `IAX_CODEC2_PATH` and puts it ahead of
    /// everything else, and adds nothing else when it is unset.
    #[test]
    fn candidate_paths_honours_iax_codec2_path_first() {
        let _guard = ENV_LOCK.lock().unwrap();

        let over = PathBuf::from("/nonexistent/astar-codec2-test/override-libcodec2.so");
        let dir = PathBuf::from("/nonexistent/astar-codec2-test/search-dir");

        // SAFETY: serialized by `ENV_LOCK` above; no other thread reads or
        // writes `IAX_CODEC2_PATH` while the guard is held.
        unsafe {
            std::env::set_var("IAX_CODEC2_PATH", &over);
        }
        let with_env = runtime::candidate_paths(std::slice::from_ref(&dir));
        // SAFETY: same serialization as the `set_var` above.
        unsafe {
            std::env::remove_var("IAX_CODEC2_PATH");
        }
        let without_env = runtime::candidate_paths(std::slice::from_ref(&dir));

        let first_name = runtime::platform_lib_names()[0];
        assert_eq!(with_env[0], over);
        assert_eq!(with_env[1], dir.join(first_name));
        assert_eq!(without_env[0], dir.join(first_name));
        assert_eq!(with_env[1..], without_env[..]);
        // The real loader must hand the platform's default directories to
        // `candidate_paths_from`: one search dir plus every default dir,
        // each with every name, ending on the last default dir's last name.
        let dirs = runtime::default_lib_dirs();
        let names = runtime::platform_lib_names();
        assert_eq!(without_env.len(), (1 + dirs.len()) * names.len());
        assert_eq!(
            without_env.last(),
            Some(&std::path::Path::new(dirs[dirs.len() - 1]).join(names[names.len() - 1]))
        );
    }

    /// Debian and Ubuntu put the runtime library under the multiarch
    /// directory and ship only the versioned soname without the `-dev`
    /// package; both must be on the list or a stock node never finds it.
    #[cfg(not(target_os = "macos"))]
    #[test]
    fn linux_search_covers_multiarch_dirs_and_versioned_sonames() {
        assert_eq!(
            runtime::platform_lib_names(),
            &[
                "libcodec2.so",
                "libcodec2.so.1.2",
                "libcodec2.so.1.1",
                "libcodec2.so.1.0",
            ]
        );
        assert_eq!(
            runtime::default_lib_dirs(),
            &[
                "/opt/homebrew/lib",
                "/usr/local/lib",
                "/usr/lib",
                "/usr/lib/x86_64-linux-gnu",
                "/usr/lib/aarch64-linux-gnu",
            ]
        );
    }

    /// macOS keeps exactly the one `.dylib` name and the three directories
    /// it always searched; the Linux additions do not leak here.
    #[cfg(target_os = "macos")]
    #[test]
    fn macos_search_keeps_the_dylib_and_three_dirs() {
        assert_eq!(runtime::platform_lib_names(), &["libcodec2.dylib"]);
        assert_eq!(
            runtime::default_lib_dirs(),
            &["/opt/homebrew/lib", "/usr/local/lib", "/usr/lib"]
        );
    }
}
