//! Shared helpers for the vocoder's integration tests: golden-file readers and
//! a small deterministic random number generator. `std` only.
//!
//! The golden files under `golden/` are written by `tools/`'s `regen-golden`
//! from the Homebrew `codec2` 1.3.0 programs; these tests only read them.

#![allow(dead_code)] // each test binary uses a different part of this module

pub mod garbage;
pub mod metrics;
pub mod sweep_frames;

use std::fs;
use std::path::{Path, PathBuf};

/// Samples in one 20 ms frame at 8 kHz.
pub const FRAME_SAMPLES: usize = 160;

/// One corpus clip with the reference's output for it.
pub struct Clip {
    /// File stem, such as `LJ007-0169.8k`.
    pub name: String,
    /// `"tune"` or `"heldout"`.
    pub set: &'static str,
    /// The clip, cut to whole 160-sample frames.
    pub pcm: Vec<i16>,
    /// `c2enc 3200`'s frames for `pcm`.
    pub ref_bits: Vec<[u8; 8]>,
    /// `c2dec 3200`'s output (post filter on) for `ref_bits`.
    pub ref_pcm: Vec<i16>,
}

/// The repository root.
pub fn repo_root() -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR"))
}

/// The `golden/` folder.
pub fn golden_dir() -> PathBuf {
    repo_root().join("golden")
}

/// Every clip in `golden/`, sorted by set, then by name.
pub fn clips() -> Vec<Clip> {
    let mut out = Vec::new();
    for set in ["heldout", "tune"] {
        let dir = golden_dir().join(set);
        let mut names: Vec<String> = fs::read_dir(&dir)
            .unwrap_or_else(|e| panic!("read {}: {e}", dir.display()))
            .map(|e| e.unwrap().file_name().into_string().unwrap())
            // Each clip has exactly one `.c2enc.bit` file; its `.raw` and
            // `.c2dec.raw` siblings are read by name below.
            .filter_map(|f| f.strip_suffix(".c2enc.bit").map(str::to_string))
            .collect();
        names.sort();
        for name in names {
            let pcm = read_s16le(&dir.join(format!("{name}.raw")));
            let ref_bits = read_bits(&dir.join(format!("{name}.c2enc.bit")));
            let ref_pcm = read_s16le(&dir.join(format!("{name}.c2dec.raw")));
            out.push(Clip {
                name,
                set,
                pcm,
                ref_bits,
                ref_pcm,
            });
        }
    }
    out
}

/// Reads headerless signed 16-bit little-endian samples.
pub fn read_s16le(path: &Path) -> Vec<i16> {
    let bytes = fs::read(path).unwrap_or_else(|e| panic!("read {}: {e}", path.display()));
    let (samples, rest) = bytes.as_chunks::<2>();
    assert!(rest.is_empty(), "{}: odd byte count", path.display());
    samples.iter().map(|&c| i16::from_le_bytes(c)).collect()
}

/// Reads 3200 bit/s frames, 8 bytes each.
pub fn read_bits(path: &Path) -> Vec<[u8; 8]> {
    let bytes = fs::read(path).unwrap_or_else(|e| panic!("read {}: {e}", path.display()));
    let (frames, rest) = bytes.as_chunks::<8>();
    assert!(
        rest.is_empty(),
        "{}: not whole 8-byte frames",
        path.display()
    );
    frames.to_vec()
}

/// A xorshift64 generator (Marsaglia's 13, 7, 17 shifts) for reproducible
/// test inputs. The seed must not be zero.
pub struct XorShift64(pub u64);

impl XorShift64 {
    pub fn next_u64(&mut self) -> u64 {
        let mut x = self.0;
        x ^= x << 13;
        x ^= x >> 7;
        x ^= x << 17;
        self.0 = x;
        x
    }
}
