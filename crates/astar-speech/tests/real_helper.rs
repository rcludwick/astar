// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.
//! The keeper against the real speech helper.
//!
//! The tests that need models return early with a note unless
//! `ASTAR_SPEECH_MODELS` names the folder they are in.

use std::io::Read as _;
use std::path::{Path, PathBuf};

use astar_transcript::{Answer, Ask, Gate, Helper, HelperError, MODELS, RATE, models, time_limit};

/// The threshold and shortest speech of every test with a gate.
const GATE: Gate = Gate {
    threshold: 0.5,
    min_speech_ms: 250,
};
const MS: usize = RATE as usize / 1000;

fn start() -> Helper {
    Helper::start(Path::new(env!("CARGO_BIN_EXE_astar-speech"))).unwrap()
}

fn ask(model: &Path) -> Ask {
    Ask {
        model: model.to_owned(),
        language: "en".into(),
        vad_model: None,
        gate: None,
        want_probs: false,
        beam: None,
    }
}

fn transcribe(helper: &mut Helper, ask: &Ask, audio: Vec<i16>) -> Result<Answer, HelperError> {
    let limit = time_limit(audio.len());
    helper.transcribe(ask, audio.into(), limit)
}

fn silence(ms: usize) -> Vec<i16> {
    vec![0; ms * MS]
}

/// Why the helper refused; anything else fails the test.
fn refusal(result: Result<Answer, HelperError>) -> String {
    match result {
        Err(HelperError::Refused(why)) => why,
        other => panic!("not a refusal: {other:?}"),
    }
}

/// The helper is still up, and still answers.
fn assert_answers(helper: &mut Helper) {
    let answer = transcribe(helper, &ask(Path::new("/no/model.bin")), Vec::new()).unwrap();
    assert_eq!(answer, Answer::default());
}

#[test]
fn an_over_without_audio_has_no_text() {
    assert_answers(&mut start());
}

#[test]
fn a_missing_model_is_refused_by_name() {
    let dir = tempfile::tempdir().unwrap();
    let missing = dir.path().join("not-here.bin");
    let mut helper = start();
    let why = refusal(transcribe(&mut helper, &ask(&missing), silence(100)));
    assert!(why.contains(missing.to_str().unwrap()), "{why}");
    assert_answers(&mut helper);
}

#[test]
fn a_file_that_is_not_a_model_is_refused() {
    let dir = tempfile::tempdir().unwrap();
    let zeros = dir.path().join("zeros.bin");
    std::fs::write(&zeros, [0; 1000]).unwrap();
    let mut helper = start();

    let why = refusal(transcribe(&mut helper, &ask(&zeros), silence(100)));
    assert!(why.contains("zeros.bin"), "{why}");
    assert_answers(&mut helper);

    let with_check = Ask {
        vad_model: Some(zeros.clone()),
        gate: Some(GATE),
        ..ask(&zeros)
    };
    let why = refusal(transcribe(&mut helper, &with_check, silence(100)));
    assert!(why.contains("zeros.bin"), "{why}");
    assert_answers(&mut helper);
}

/// The four bytes every model file starts with. whisper.cpp checks these and
/// trusts what comes after them.
const MAGIC: [u8; 4] = 0x6767_6d6c_u32.to_le_bytes();

/// A new file in `dir` that starts with `start` and is `bytes` long. The rest
/// is a hole, which reads as zeros and takes no room on the disk.
fn file(dir: &Path, start: &[u8], bytes: u64) -> PathBuf {
    let path = dir.join("broken.bin");
    std::fs::write(&path, start).unwrap();
    let file = std::fs::File::options().write(true).open(&path).unwrap();
    file.set_len(bytes).unwrap();
    path
}

/// The first `bytes` bytes of the file at `path`.
fn head(path: &Path, bytes: usize) -> Vec<u8> {
    let mut start = vec![0; bytes];
    std::fs::File::open(path)
        .unwrap()
        .read_exact(&mut start)
        .unwrap();
    start
}

/// Whisper's model may not be this file: the helper says so by name, and
/// stays up.
fn assert_not_whisper(path: &Path) -> String {
    let mut helper = start();
    let why = refusal(transcribe(&mut helper, &ask(path), silence(100)));
    assert!(why.contains(path.to_str().unwrap()), "{why}");
    assert_answers(&mut helper);
    why
}

/// The same for Silero's model. The Whisper model is one that isn't there, so
/// a helper that let `path` through would name that one instead.
fn assert_not_silero(path: &Path) -> String {
    let mut helper = start();
    let ask = Ask {
        vad_model: Some(path.to_owned()),
        want_probs: true,
        ..ask(Path::new("/no/model.bin"))
    };
    let why = refusal(transcribe(&mut helper, &ask, silence(100)));
    assert!(why.contains(path.to_str().unwrap()), "{why}");
    assert_answers(&mut helper);
    why
}

#[test]
fn a_whisper_file_with_only_the_right_start_is_refused() {
    for bytes in [4, 2000] {
        let dir = tempfile::tempdir().unwrap();
        let why = assert_not_whisper(&file(dir.path(), &MAGIC, bytes));
        assert!(why.contains("not one of the Whisper models"), "{why}");
        assert!(why.contains("cut short"), "{why}");
    }
}

#[test]
fn a_silero_file_with_only_the_right_start_is_refused() {
    for bytes in [4, 20] {
        let dir = tempfile::tempdir().unwrap();
        let why = assert_not_silero(&file(dir.path(), &MAGIC, bytes));
        assert!(why.contains("not one of the Silero models"), "{why}");
        assert!(why.contains("cut short"), "{why}");
    }
}

#[test]
fn a_file_one_byte_short_of_a_model_is_refused() {
    let dir = tempfile::tempdir().unwrap();
    for model in MODELS {
        let short = file(dir.path(), &MAGIC, model.bytes - 1);
        let why = if model.name == "silero" {
            assert_not_silero(&short)
        } else {
            assert_not_whisper(&short)
        };
        assert!(why.contains("cut short"), "{why}");
    }
}

/// The right size is not enough: whisper.cpp still looks at the start.
#[test]
fn zeros_of_a_models_size_are_refused() {
    let dir = tempfile::tempdir().unwrap();
    for model in MODELS {
        let zeros = file(dir.path(), &[], model.bytes);
        let why = if model.name == "silero" {
            assert_not_silero(&zeros)
        } else {
            assert_not_whisper(&zeros)
        };
        assert!(why.contains("cannot load"), "{why}");
    }
}

#[test]
fn a_real_whisper_model_cut_short_is_refused() {
    let Some((whisper, _)) = models_folder() else {
        return;
    };
    let dir = tempfile::tempdir().unwrap();
    for bytes in [2000, 1_000_000] {
        assert_not_whisper(&file(dir.path(), &head(&whisper, bytes), bytes as u64));
    }
}

#[test]
fn a_real_silero_model_cut_short_is_refused() {
    let Some((_, silero)) = models_folder() else {
        return;
    };
    let dir = tempfile::tempdir().unwrap();
    for bytes in [20, 100_000] {
        assert_not_silero(&file(dir.path(), &head(&silero, bytes), bytes as u64));
    }
}

#[test]
fn sileros_model_is_refused_as_whispers() {
    if let Some((_, silero)) = models_folder() {
        assert_not_whisper(&silero);
    }
}

#[test]
fn whispers_model_is_refused_as_sileros() {
    if let Some((whisper, _)) = models_folder() {
        assert_not_silero(&whisper);
    }
}

/// The model is asked for through a link that is then removed, so the last
/// question can be answered only from the copy already in memory.
#[test]
fn a_refused_model_leaves_the_one_in_memory() {
    let Some((whisper, _)) = models_folder() else {
        return;
    };
    let dir = tempfile::tempdir().unwrap();
    let link = dir.path().join("whisper.bin");
    std::os::unix::fs::symlink(std::path::absolute(&whisper).unwrap(), &link).unwrap();
    let mut helper = start();
    transcribe(&mut helper, &ask(&link), silence(100)).unwrap();

    for bad in [
        dir.path().join("not-here.bin"),
        file(dir.path(), &MAGIC, 2000),
    ] {
        refusal(transcribe(&mut helper, &ask(&bad), silence(100)));
    }

    std::fs::remove_file(&link).unwrap();
    transcribe(&mut helper, &ask(&link), silence(100)).unwrap();
}

#[test]
fn a_speech_check_without_its_model_is_refused() {
    let mut helper = start();
    let none = Path::new("/no/model.bin");
    let gated = Ask {
        gate: Some(GATE),
        ..ask(none)
    };
    let probs = Ask {
        want_probs: true,
        ..ask(none)
    };
    for ask in [gated, probs] {
        let why = refusal(transcribe(&mut helper, &ask, silence(100)));
        assert!(why.contains("speech check"), "{why}");
    }
    assert_answers(&mut helper);
}

#[test]
fn a_language_whisper_does_not_have_is_refused() {
    let mut helper = start();
    let klingon = Ask {
        language: "tlh".into(),
        ..ask(Path::new("/no/model.bin"))
    };
    let why = refusal(transcribe(&mut helper, &klingon, silence(100)));
    assert!(why.contains("tlh"), "{why}");
    assert_answers(&mut helper);
}

/// The smallest Whisper model in the models folder, and Silero's. `None`,
/// with a note, when no folder is named; a named folder must have both.
fn models_folder() -> Option<(PathBuf, PathBuf)> {
    let Some(dir) = std::env::var_os("ASTAR_SPEECH_MODELS").map(PathBuf::from) else {
        eprintln!("skipped: ASTAR_SPEECH_MODELS does not name a models folder");
        return None;
    };
    let silero = models::find("silero").unwrap();
    let whisper = MODELS
        .iter()
        .filter(|m| m.name != silero.name && dir.join(m.file).exists())
        .min_by_key(|m| m.bytes)
        .expect("a Whisper model in ASTAR_SPEECH_MODELS");
    let silero = dir.join(silero.file);
    assert!(silero.exists(), "{} is missing", silero.display());
    Some((dir.join(whisper.file), silero))
}

/// The answer to `audio` with the gate on, or `None` without models.
fn with_gate(audio: Vec<i16>) -> Option<Answer> {
    let (whisper, silero) = models_folder()?;
    let ask = Ask {
        vad_model: Some(silero),
        gate: Some(GATE),
        ..ask(&whisper)
    };
    Some(transcribe(&mut start(), &ask, audio).unwrap())
}

fn assert_gated(audio: Vec<i16>) {
    if let Some(answer) = with_gate(audio) {
        assert!(answer.gated);
        assert_eq!(answer.segments, Vec::new());
    }
}

#[test]
fn silence_of_50_ms_is_gated() {
    assert_gated(silence(50));
}

#[test]
fn silence_of_900_ms_is_gated() {
    assert_gated(silence(900));
}

#[test]
fn silence_of_5_s_is_gated() {
    assert_gated(silence(5000));
}

#[test]
fn a_full_scale_square_wave_is_answered() {
    // 500 Hz: 16 samples up, 16 down.
    let wave = (0..5000 * MS).map(|i| if i / 16 % 2 == 0 { i16::MAX } else { i16::MIN });
    // Whether it counts as speech is the model's affair.
    let _ = with_gate(wave.collect());
}

/// The gate keeps silence away from Whisper, so this is the test in which it
/// always runs, and on an over it would not look at without the padding. That
/// the padding is there is for the unit tests to say: without it the answer is
/// only empty.
#[test]
fn whisper_itself_answers_a_very_short_over() {
    let Some((whisper, _)) = models_folder() else {
        return;
    };
    let answer = transcribe(&mut start(), &ask(&whisper), silence(50)).unwrap();
    assert!(!answer.gated);
    assert!(answer.segments.iter().all(|s| s.end_ms <= 50));
}
