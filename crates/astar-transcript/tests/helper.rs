// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.
//! The keeper against the fake speech helper.

use std::io::ErrorKind;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::sync::Arc;
use std::time::{Duration, Instant};

use astar_transcript::{Answer, Ask, Helper, HelperError, MAX_SAMPLES, RATE, time_limit};

const FAKE: &str = env!("CARGO_BIN_EXE_fake-speech");
/// Long enough for a busy machine to start a process and answer.
const PATIENT: Duration = Duration::from_secs(30);
const SHORT: Duration = Duration::from_millis(300);
const PROMPT: Duration = Duration::from_secs(5);

fn start() -> Helper {
    Helper::start(Path::new(FAKE)).unwrap()
}

/// The fake helper acts on the language.
fn ask(language: &str) -> Ask {
    Ask {
        model: PathBuf::from("/models/none.bin"),
        language: language.into(),
        vad_model: None,
        gate: None,
        want_probs: false,
        beam: None,
    }
}

fn second() -> Arc<[i16]> {
    vec![0; RATE as usize].into()
}

fn transcribe(helper: &mut Helper, language: &str) -> Result<Answer, HelperError> {
    helper.transcribe(&ask(language), second(), PATIENT)
}

fn exists(pid: u32) -> bool {
    let pid = libc::pid_t::try_from(pid).unwrap();
    // SAFETY: signal 0 sends nothing; it only asks whether the pid exists.
    unsafe { libc::kill(pid, 0) == 0 }
}

/// A helper that is gone says so at once, however long the caller would wait.
fn assert_gone_at_once(helper: &mut Helper) {
    let began = Instant::now();
    let result = transcribe(helper, "en");
    assert!(
        matches!(result, Err(HelperError::Gone { .. })),
        "{result:?}"
    );
    assert!(began.elapsed() < PROMPT);
}

#[test]
fn answers() {
    let mut helper = start();
    for _ in 0..2 {
        let answer = transcribe(&mut helper, "en").unwrap();
        assert_eq!(answer.segments.len(), 1);
        assert_eq!(answer.segments[0].text, "16000 samples");
        assert!(helper.is_up());
    }
}

#[test]
fn a_crash_is_gone() {
    let mut helper = start();
    let began = Instant::now();
    let result = transcribe(&mut helper, "crash");
    assert!(began.elapsed() < PROMPT);
    let Err(HelperError::Gone { status, stderr }) = result else {
        panic!("{result:?}");
    };
    assert!(status.contains("SIGABRT"), "{status}");
    // Only the last 20 lines it wrote are kept.
    let lines: Vec<&str> = stderr.lines().collect();
    assert_eq!(lines.len(), 20, "{stderr}");
    assert_eq!(lines[0], "line 11");
    assert_eq!(lines[19], "line 30");
    assert!(!helper.is_up());
    assert_gone_at_once(&mut helper);
}

#[test]
fn a_hang_times_out() {
    let mut helper = start();
    let pid = helper.pid();
    let began = Instant::now();
    let result = helper.transcribe(&ask("hang"), second(), SHORT);
    assert!(matches!(result, Err(HelperError::TimedOut)), "{result:?}");
    assert!(began.elapsed() < PROMPT);
    assert!(!exists(pid));
    assert!(!helper.is_up());
    assert_gone_at_once(&mut helper);
}

#[test]
fn a_deaf_helper_times_out() {
    let mut command = Command::new(FAKE);
    command.env("FAKE_SPEECH_DEAF", "1");
    let mut helper = Helper::start_command(command).unwrap();
    let audio: Arc<[i16]> = vec![0; RATE as usize * 600].into();
    let began = Instant::now();
    let result = helper.transcribe(&ask("en"), audio.clone(), SHORT);
    assert!(matches!(result, Err(HelperError::TimedOut)), "{result:?}");
    assert!(began.elapsed() < PROMPT);
    // The blocked write ends with the pipe, and the writer drops the audio.
    while Arc::strong_count(&audio) > 1 {
        assert!(began.elapsed() < PROMPT, "the writer is still blocked");
        std::thread::sleep(Duration::from_millis(10));
    }
}

#[test]
fn a_helper_that_exits_mid_audio_is_gone() {
    let mut helper = start();
    let pid = helper.pid();
    let audio: Arc<[i16]> = vec![0; RATE as usize * 600].into();
    let began = Instant::now();
    let result = helper.transcribe(&ask("quit"), audio.clone(), PATIENT);
    assert!(began.elapsed() < PROMPT);
    let Err(HelperError::Gone { status, .. }) = result else {
        panic!("{result:?}");
    };
    assert_eq!(status, "exit status: 3");
    assert!(!exists(pid));
    assert!(!helper.is_up());
    // The broken pipe ends the write, and the writer drops the audio.
    while Arc::strong_count(&audio) > 1 {
        assert!(began.elapsed() < PROMPT, "the writer still holds the audio");
        std::thread::sleep(Duration::from_millis(10));
    }
}

#[test]
fn a_refusal_keeps_it_up() {
    let mut helper = start();
    let result = transcribe(&mut helper, "refuse");
    let Err(HelperError::Refused(why)) = result else {
        panic!("{result:?}");
    };
    assert_eq!(why, "no such model: /models/none.bin");
    assert!(helper.is_up());
    let answer = transcribe(&mut helper, "en").unwrap();
    assert_eq!(answer.segments[0].text, "16000 samples");
}

#[test]
fn too_much_audio_is_refused_and_keeps_it_up() {
    let mut helper = start();
    let audio: Arc<[i16]> = vec![0; MAX_SAMPLES + 1].into();
    let result = helper.transcribe(&ask("en"), audio, PATIENT);
    assert!(matches!(result, Err(HelperError::Refused(_))), "{result:?}");
    assert!(helper.is_up());
    transcribe(&mut helper, "en").unwrap();
}

#[test]
fn garbage_is_garbled() {
    let mut helper = start();
    let pid = helper.pid();
    let result = transcribe(&mut helper, "garbage");
    assert!(matches!(result, Err(HelperError::Garbled(_))), "{result:?}");
    assert!(!helper.is_up());
    assert!(!exists(pid));
    assert_gone_at_once(&mut helper);
}

#[test]
fn an_answer_to_another_question_is_garbled() {
    let mut helper = start();
    let result = transcribe(&mut helper, "stale");
    assert!(matches!(result, Err(HelperError::Garbled(_))), "{result:?}");
    assert!(!helper.is_up());
}

#[test]
fn an_endless_line_is_garbled() {
    let mut helper = start();
    let result = transcribe(&mut helper, "endless");
    assert!(matches!(result, Err(HelperError::Garbled(_))), "{result:?}");
    assert!(!helper.is_up());
}

#[test]
fn a_helper_that_died_between_questions_is_not_asked() {
    let mut helper = start();
    transcribe(&mut helper, "en").unwrap();
    let pid = libc::pid_t::try_from(helper.pid()).unwrap();
    // SAFETY: our own child, which nothing has waited for yet.
    assert_eq!(unsafe { libc::kill(pid, libc::SIGKILL) }, 0);
    let began = Instant::now();
    while helper.is_up() {
        assert!(began.elapsed() < PROMPT);
        std::thread::sleep(Duration::from_millis(10));
    }
    assert_gone_at_once(&mut helper);
}

#[test]
fn drop_leaves_no_process() {
    let mut helper = start();
    let pid = helper.pid();
    transcribe(&mut helper, "en").unwrap();
    assert!(exists(pid));
    drop(helper);
    assert!(!exists(pid));
}

#[test]
fn a_missing_program_is_an_io_error() {
    let dir = std::env::temp_dir().join("astar-no-such-folder");
    let Err(error) = Helper::start(&dir.join("astar-speech")) else {
        panic!("it started");
    };
    assert_eq!(error.kind(), ErrorKind::NotFound);
}

#[test]
fn it_exits_when_its_parent_goes() {
    let mut child = Command::new(FAKE)
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .spawn()
        .unwrap();
    drop(child.stdin.take());
    let began = Instant::now();
    let status = loop {
        if let Some(status) = child.try_wait().unwrap() {
            break status;
        }
        if began.elapsed() >= PROMPT {
            child.kill().unwrap();
            child.wait().unwrap();
            panic!("still running without a parent");
        }
        std::thread::sleep(Duration::from_millis(10));
    };
    assert!(status.success(), "{status}");
}

#[test]
fn the_time_limit_grows_with_the_audio() {
    assert_eq!(time_limit(0), Duration::from_secs(120));
    assert_eq!(time_limit(RATE as usize), Duration::from_secs(124));
    assert_eq!(time_limit(MAX_SAMPLES), Duration::from_secs(7320));
}
