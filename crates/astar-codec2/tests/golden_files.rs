//! The golden files are complete and consistent with their manifest.

mod common;

use std::collections::BTreeMap;
use std::fs;

use common::{FRAME_SAMPLES, XorShift64, clips, golden_dir};

/// `golden/MANIFEST.txt`: the codec2 version line, then `<set>/<clip> <frames>`.
fn manifest() -> (String, BTreeMap<String, usize>) {
    let path = golden_dir().join("MANIFEST.txt");
    let text = fs::read_to_string(&path).unwrap_or_else(|e| panic!("read {}: {e}", path.display()));
    let mut lines = text.lines();
    let version = lines.next().expect("manifest is empty").to_string();
    let counts = lines
        .map(|line| {
            let (clip, frames) = line.split_once(' ').expect("manifest line has two fields");
            (clip.to_string(), frames.parse().expect("frame count"))
        })
        .collect();
    (version, counts)
}

#[test]
fn golden_files_match_the_manifest() {
    let (version, counts) = manifest();
    assert_eq!(version, "codec2 1.3.0");

    let clips = clips();
    assert_eq!(clips.len(), 15);
    assert_eq!(clips.iter().filter(|c| c.set == "tune").count(), 10);
    assert_eq!(clips.iter().filter(|c| c.set == "heldout").count(), 5);
    assert_eq!(counts.len(), clips.len());

    for clip in &clips {
        let id = format!("{}/{}", clip.set, clip.name);
        assert!(!clip.pcm.is_empty(), "{id}: empty");
        assert_eq!(clip.pcm.len(), clip.ref_pcm.len(), "{id}: c2dec length");
        assert_eq!(
            clip.pcm.len(),
            clip.ref_bits.len() * FRAME_SAMPLES,
            "{id}: c2enc length"
        );
        assert_eq!(
            counts.get(&id),
            Some(&clip.ref_bits.len()),
            "{id}: manifest count"
        );
    }
}

#[test]
fn xorshift_is_reproducible() {
    let mut a = XorShift64(0x9E37_79B9_7F4A_7C15);
    let mut b = XorShift64(0x9E37_79B9_7F4A_7C15);
    let xs: Vec<u64> = (0..4).map(|_| a.next_u64()).collect();
    let ys: Vec<u64> = (0..4).map(|_| b.next_u64()).collect();
    assert_eq!(xs, ys);
    assert!(xs.windows(2).all(|w| w[0] != w[1]));
}
