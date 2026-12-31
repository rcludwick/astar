// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.
//! What a program and its speech helper say to each other.
//!
//! A question is one JSON line, `{"id":N,"samples":N,…}` with the fields of
//! [`Ask`], then `samples * 2` bytes of audio: mono, [`RATE`] samples a
//! second, i16 little-endian. The answer is one JSON line, `{"id":N,"ok":…}`
//! with an [`Answer`], or `{"id":N,"error":"…"}`.

use std::io::{self, BufRead, Read, Write};
use std::path::PathBuf;

use serde::{Deserialize, Serialize};

/// Samples a second in the audio of a question.
pub const RATE: u32 = 16_000;
/// The most samples one question may carry: 30 minutes.
pub const MAX_SAMPLES: usize = 28_800_000;
/// The longest JSON line either side accepts, not counting the newline.
pub const MAX_LINE: usize = 1 << 20;

/// The speech check that runs before Whisper.
#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
pub struct Gate {
    pub threshold: f32,
    pub min_speech_ms: u32,
}

impl Gate {
    /// A quarter of a second of speech at 0.4 or more.
    ///
    /// Measured with Silero v6.2.0 on 71 overs of one M17 net, 11 of them
    /// without speech: it stopped those 11 and none of the others. It is the
    /// middle of the settings that passed, not the best score. `AllStar` and
    /// D-Star audio have not been measured.
    pub const DEFAULT: Self = Self {
        threshold: 0.4,
        min_speech_ms: 250,
    };
}

/// A question, everything but the audio.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Ask {
    /// The Whisper model file.
    pub model: PathBuf,
    /// `"en"`, or `"auto"`.
    pub language: String,
    /// The Silero model; needed by `gate` and `want_probs`.
    pub vad_model: Option<PathBuf>,
    /// `None`: Whisper hears every over.
    pub gate: Option<Gate>,
    /// Ask for the speech probabilities as well.
    pub want_probs: bool,
    /// The beam width; `None` is greedy, best of 5.
    pub beam: Option<u8>,
}

/// A stretch of text and where it was heard.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Segment {
    pub start_ms: u64,
    pub end_ms: u64,
    pub text: String,
    /// How likely it is that nobody spoke here.
    pub no_speech: f32,
}

/// What the helper heard.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
pub struct Answer {
    pub segments: Vec<Segment>,
    /// `true`: the speech check found nothing.
    pub gated: bool,
    /// One per 512 samples (32 ms).
    pub probs: Option<Vec<f32>>,
}

/// What turns audio into text inside the helper.
pub trait Engine {
    /// An error is sent back to the asker, and the helper goes on.
    fn transcribe(&mut self, ask: &Ask, audio: &[i16]) -> Result<Answer, String>;
}

#[derive(Serialize, Deserialize)]
struct Question<A> {
    id: u64,
    samples: usize,
    #[serde(flatten)]
    ask: A,
}

/// The answer line: exactly one of `ok` and `error` is there.
#[derive(Serialize, Deserialize)]
pub(crate) struct Reply {
    pub(crate) id: u64,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub(crate) ok: Option<Answer>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub(crate) error: Option<String>,
}

/// The JSON line of a question, with its newline.
pub(crate) fn question_line(id: u64, samples: usize, ask: &Ask) -> io::Result<Vec<u8>> {
    let mut line = serde_json::to_vec(&Question { id, samples, ask })?;
    line.push(b'\n');
    Ok(line)
}

/// The next line without its newline, or `None` at the end of the input. A
/// line over [`MAX_LINE`] is `InvalidData`, and no more than that of it is
/// kept; input that ends part way through a line is `UnexpectedEof`.
pub(crate) fn read_line(r: &mut impl BufRead) -> io::Result<Option<Vec<u8>>> {
    let mut line = Vec::new();
    r.take(MAX_LINE as u64 + 1).read_until(b'\n', &mut line)?;
    if line.pop_if(|b| *b == b'\n').is_some() {
        Ok(Some(line))
    } else if line.len() > MAX_LINE {
        Err(invalid("a line is too long"))
    } else if line.is_empty() {
        Ok(None)
    } else {
        Err(io::ErrorKind::UnexpectedEof.into())
    }
}

fn invalid(why: &str) -> io::Error {
    io::Error::new(io::ErrorKind::InvalidData, why)
}

/// Serve until the reader ends. Returns `Ok` on a clean end of input.
///
/// A question that cannot be read ends the serving with an error, because
/// there is no telling where the next one starts.
pub fn serve(mut r: impl BufRead, mut w: impl Write, engine: &mut dyn Engine) -> io::Result<()> {
    while let Some(line) = read_line(&mut r)? {
        let Question { id, samples, ask }: Question<Ask> = serde_json::from_slice(&line)?;
        if samples > MAX_SAMPLES {
            return Err(invalid("too much audio"));
        }
        let mut bytes = vec![0; samples * 2];
        r.read_exact(&mut bytes)?;
        let audio: Vec<i16> = bytes
            .as_chunks::<2>()
            .0
            .iter()
            .map(|&pair| i16::from_le_bytes(pair))
            .collect();
        drop(bytes);
        let (ok, error) = match engine.transcribe(&ask, &audio) {
            Ok(answer) => (Some(answer), None),
            Err(why) => (None, Some(why)),
        };
        let mut reply = serde_json::to_vec(&Reply { id, ok, error })?;
        if reply.len() > MAX_LINE {
            reply = serde_json::to_vec(&Reply {
                id,
                ok: None,
                error: Some("the answer is too long".into()),
            })?;
        }
        reply.push(b'\n');
        w.write_all(&reply)?;
        w.flush()?;
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::ErrorKind;

    /// Answers with the model's name and the audio it got; `x` as a language
    /// is refused.
    struct Echo;

    impl Engine for Echo {
        fn transcribe(&mut self, ask: &Ask, audio: &[i16]) -> Result<Answer, String> {
            if ask.language == "x" {
                return Err("x".into());
            }
            Ok(Answer {
                segments: vec![Segment {
                    start_ms: 0,
                    end_ms: 1,
                    text: format!("{} {audio:?}", ask.model.display()),
                    no_speech: 0.25,
                }],
                gated: false,
                probs: ask.want_probs.then(|| vec![0.5]),
            })
        }
    }

    fn ask(language: &str) -> Ask {
        Ask {
            model: PathBuf::from("m.bin"),
            language: language.into(),
            vad_model: Some(PathBuf::from("v.bin")),
            gate: Some(Gate {
                threshold: 0.5,
                min_speech_ms: 250,
            }),
            want_probs: true,
            beam: Some(5),
        }
    }

    fn request(id: u64, ask: &Ask, audio: &[i16]) -> Vec<u8> {
        let mut bytes = question_line(id, audio.len(), ask).unwrap();
        bytes.extend(audio.iter().flat_map(|s| s.to_le_bytes()));
        bytes
    }

    fn run(input: &[u8]) -> (io::Result<()>, Vec<Reply>) {
        let mut out = Vec::new();
        let result = serve(input, &mut out, &mut Echo);
        let replies = String::from_utf8(out)
            .unwrap()
            .lines()
            .map(|line| serde_json::from_str(line).unwrap())
            .collect();
        (result, replies)
    }

    fn text(reply: &Reply) -> &str {
        &reply.ok.as_ref().unwrap().segments[0].text
    }

    #[test]
    fn two_requests_get_two_answers_with_their_ids() {
        let mut input = request(7, &ask("en"), &[1, -2, 300]);
        input.extend(request(8, &ask("en"), &[i16::MIN]));
        let (result, replies) = run(&input);
        result.unwrap();
        assert_eq!(replies.iter().map(|r| r.id).collect::<Vec<_>>(), [7, 8]);
        assert_eq!(text(&replies[0]), "m.bin [1, -2, 300]");
        assert_eq!(text(&replies[1]), "m.bin [-32768]");
        assert_eq!(replies[0].ok.as_ref().unwrap().probs, Some(vec![0.5]));
    }

    #[test]
    fn end_of_input_between_messages_is_ok() {
        let (result, replies) = run(b"");
        result.unwrap();
        assert!(replies.is_empty());
    }

    #[test]
    fn end_of_input_inside_the_audio_is_an_error() {
        let mut input = request(1, &ask("en"), &[1, 2, 3]);
        input.pop();
        let (result, replies) = run(&input);
        assert_eq!(result.unwrap_err().kind(), ErrorKind::UnexpectedEof);
        assert!(replies.is_empty());
    }

    #[test]
    fn end_of_input_inside_the_line_is_an_error() {
        let (result, _) = run(b"{\"id\":1");
        assert_eq!(result.unwrap_err().kind(), ErrorKind::UnexpectedEof);
    }

    #[test]
    fn too_many_samples_is_an_error_before_any_audio_is_read() {
        let line = question_line(1, MAX_SAMPLES + 1, &ask("en")).unwrap();
        // No audio follows: had serve tried to read it, this would be
        // UnexpectedEof.
        let (result, replies) = run(&line);
        assert_eq!(result.unwrap_err().kind(), ErrorKind::InvalidData);
        assert!(replies.is_empty());
    }

    #[test]
    fn a_line_that_is_too_long_is_an_error() {
        let (result, _) = run(&vec![b' '; MAX_LINE + 2]);
        assert_eq!(result.unwrap_err().kind(), ErrorKind::InvalidData);
    }

    #[test]
    fn a_line_that_is_not_a_question_is_an_error() {
        let (result, _) = run(b"hello\n");
        assert_eq!(result.unwrap_err().kind(), ErrorKind::InvalidData);
    }

    #[test]
    fn text_outside_ascii_survives() {
        let mut ask = ask("en");
        ask.model = PathBuf::from("73 — é 🎙");
        let (result, replies) = run(&request(1, &ask, &[]));
        result.unwrap();
        assert_eq!(text(&replies[0]), "73 — é 🎙 []");
    }

    #[test]
    fn a_refusal_is_answered_and_serving_goes_on() {
        let mut input = request(1, &ask("x"), &[1]);
        input.extend(request(2, &ask("en"), &[2]));
        let mut out = Vec::new();
        serve(&input[..], &mut out, &mut Echo).unwrap();
        let out = String::from_utf8(out).unwrap();
        let mut lines = out.lines();
        assert_eq!(lines.next(), Some(r#"{"id":1,"error":"x"}"#));
        assert!(lines.next().unwrap().starts_with(r#"{"id":2,"ok":{"#));
    }

    #[test]
    fn an_answer_too_long_for_a_line_is_refused() {
        let mut ask = ask("en");
        // Fits in a question, but Echo adds the audio to it in the answer.
        ask.model = PathBuf::from("m".repeat(MAX_LINE - 200));
        let (result, replies) = run(&request(1, &ask, &[1000; 100]));
        result.unwrap();
        assert!(replies[0].ok.is_none());
        assert_eq!(replies[0].error.as_deref(), Some("the answer is too long"));
    }
}
