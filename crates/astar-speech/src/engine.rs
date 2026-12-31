// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.
//! From the audio of one over to its text: the speech check, then Whisper.

use std::borrow::Cow;
use std::fs::File;
use std::path::{Path, PathBuf};

use astar_transcript::{Answer, Ask, Engine, MODELS, Model, RATE, Segment, has_speech};
use whisper_rs::{
    FullParams, SamplingStrategy, WhisperContext, WhisperContextParameters, WhisperState,
    WhisperVadContext, WhisperVadContextParams, get_lang_id,
};

/// The least audio Whisper is given, in samples: 1.1 s. It returns nothing at
/// all for a very short over, so those are filled up with silence.
const SHORTEST: usize = RATE as usize * 11 / 10;
/// The widest beam whisper.cpp can search (its `WHISPER_MAX_DECODERS`).
const WIDEST_BEAM: u8 = 8;
/// Processor threads for each of the two engines.
const THREADS: i32 = 4;

/// The engine of the speech helper. It keeps the last Whisper model loaded,
/// because loading one takes seconds.
#[derive(Default)]
pub struct Whisper {
    model: Option<(PathBuf, WhisperContext)>,
}

impl Engine for Whisper {
    fn transcribe(&mut self, ask: &Ask, audio: &[i16]) -> Result<Answer, String> {
        if audio.is_empty() {
            return Ok(Answer::default());
        }
        check(ask)?;
        if ask.language != "auto" && get_lang_id(&ask.language).is_none() {
            return Err(format!("Whisper has no language {:?}", ask.language));
        }

        let probs = if ask.gate.is_some() || ask.want_probs {
            let model = ask
                .vad_model
                .as_deref()
                .ok_or("the speech check needs a model file, and none was named")?;
            Some(speech_probs(model, audio)?)
        } else {
            None
        };
        let gated = match (ask.gate, &probs) {
            (Some(gate), Some(probs)) => !has_speech(probs, gate),
            _ => false,
        };
        let segments = if gated {
            Vec::new()
        } else {
            hear(self.load(&ask.model)?, ask, audio)?
        };
        Ok(Answer {
            segments,
            gated,
            probs: probs.filter(|_| ask.want_probs),
        })
    }
}

impl Whisper {
    /// The Whisper model at `path`, loaded now if it is not the one in memory.
    fn load(&mut self, path: &Path) -> Result<&WhisperContext, String> {
        let loaded = self.model.as_ref().is_some_and(|(at, _)| at == path);
        if !loaded {
            // A refused path leaves the model in memory alone.
            known(path, Role::Whisper)?;
        }
        let model = match self.model.take() {
            Some(model) if loaded => model,
            old => {
                // A model can take gigabytes, so the old one goes first.
                drop(old);
                let context =
                    WhisperContext::new_with_params(path, WhisperContextParameters::default())
                        .map_err(|e| unloadable(path, e))?;
                (path.to_owned(), context)
            }
        };
        Ok(&self.model.insert(model).1)
    }
}

/// Refuse a question that would be misread, or that would crash Whisper.
fn check(ask: &Ask) -> Result<(), String> {
    // The library panics on a zero byte here.
    if ask.language.contains('\0') {
        return Err("the language has a zero byte in it".into());
    }
    if ask.gate.is_some_and(|gate| !gate.threshold.is_finite()) {
        return Err("the speech check's threshold is not a finite number".into());
    }
    if ask.beam.is_some_and(|b| !(1..=WIDEST_BEAM).contains(&b)) {
        return Err(format!("the beam must be 1 to {WIDEST_BEAM} wide"));
    }
    Ok(())
}

/// What a model file is for.
#[derive(Clone, Copy, PartialEq, Eq)]
enum Role {
    /// Text.
    Whisper,
    /// The speech check.
    Silero,
}

impl Role {
    fn of(model: &Model) -> Self {
        if model.name == "silero" {
            Self::Silero
        } else {
            Self::Whisper
        }
    }

    fn name(self) -> &'static str {
        match self {
            Self::Whisper => "Whisper",
            Self::Silero => "Silero",
        }
    }
}

/// Refuse a file that cannot be opened, or that has the size of none of the
/// models astar knows for `role`.
///
/// The library checks only how a file starts and trusts the rest, so one that
/// is cut short, or that is the other engine's model, could crash it. Damage
/// that leaves the size alone is not looked for here: finding it means
/// reading the whole file, which `astar_transcript::models::check` does.
fn known(path: &Path, role: Role) -> Result<(), String> {
    let bytes = File::open(path)
        .and_then(|file| file.metadata())
        .map_err(|e| format!("cannot open {}: {e}", path.display()))?
        .len();
    if MODELS
        .iter()
        .any(|model| Role::of(model) == role && model.bytes == bytes)
    {
        return Ok(());
    }
    Err(format!(
        "{} is not one of the {} models astar knows, or it is cut short (it has {bytes} bytes)",
        path.display(),
        role.name()
    ))
}

fn unloadable(path: &Path, why: impl std::fmt::Display) -> String {
    format!("cannot load {} as a model: {why}", path.display())
}

/// How likely each 32 ms of the over is to be speech, from Silero.
///
/// The model is under a megabyte, so it is loaded afresh for every over.
fn speech_probs(model: &Path, audio: &[i16]) -> Result<Vec<f32>, String> {
    known(model, Role::Silero)?;
    let name = model
        .to_str()
        .ok_or_else(|| format!("{} is not a UTF-8 path", model.display()))?;
    let mut params = WhisperVadContextParams::new();
    params.set_n_threads(THREADS);
    params.set_use_gpu(false);
    let mut silero = WhisperVadContext::new(name, params).map_err(|e| unloadable(model, e))?;
    silero
        .detect_speech(&floats(audio))
        .map_err(|e| format!("the speech check failed: {e}"))?;
    // A value that is not a finite number counts as speech. That does not
    // cover a check that fails partway: whisper.cpp then leaves the values it
    // did not reach at zero, which reads as silence, and still reports
    // success.
    let probs = silero.probabilities().iter();
    Ok(probs.map(|&p| finite_or(p, 1.0)).collect())
}

/// Run Whisper over the audio.
fn hear(context: &WhisperContext, ask: &Ask, audio: &[i16]) -> Result<Vec<Segment>, String> {
    let failed = |e| format!("Whisper failed: {e}");
    // A fresh state, so nothing of the over before leaks into this one.
    let mut state = context.create_state().map_err(failed)?;
    state
        .full(params(ask), &floats(&padded(audio)))
        .map_err(failed)?;
    segments(&state, audio.len()).map_err(failed)
}

fn params(ask: &Ask) -> FullParams<'_, 'static> {
    let mut params = FullParams::new(match ask.beam {
        None => SamplingStrategy::Greedy { best_of: 5 },
        Some(beam) => SamplingStrategy::BeamSearch {
            beam_size: beam.into(),
            patience: -1.0,
        },
    });
    params.set_language(Some(&ask.language));
    params.set_translate(false);
    params.set_no_context(true);
    params.set_suppress_nst(true);
    params.set_temperature(0.0);
    params.set_temperature_inc(0.2);
    params.set_n_threads(THREADS);
    params.set_print_special(false);
    params.set_print_progress(false);
    params.set_print_realtime(false);
    params.set_print_timestamps(false);
    params
}

/// What Whisper heard in an over of `samples` samples.
fn segments(
    state: &WhisperState,
    samples: usize,
) -> Result<Vec<Segment>, whisper_rs::WhisperError> {
    let over_ms = samples as u64 * 1000 / u64::from(RATE);
    let mut segments = Vec::new();
    for segment in state.as_iter() {
        let text = segment.to_str_lossy()?;
        let text = text.trim();
        if text.is_empty() {
            continue;
        }
        segments.push(Segment {
            start_ms: ms(segment.start_timestamp(), over_ms),
            end_ms: ms(segment.end_timestamp(), over_ms),
            text: text.to_owned(),
            // There is text here, and an unknown value is no reason to doubt
            // it.
            no_speech: finite_or(segment.no_speech_probability(), 0.0),
        });
    }
    Ok(segments)
}

/// The audio, filled up with silence to [`SHORTEST`] if it is shorter.
fn padded(audio: &[i16]) -> Cow<'_, [i16]> {
    if audio.len() >= SHORTEST {
        return Cow::Borrowed(audio);
    }
    let mut longer = audio.to_vec();
    longer.resize(SHORTEST, 0);
    Cow::Owned(longer)
}

/// The audio as the library takes it: -1.0 to 1.0.
fn floats(audio: &[i16]) -> Vec<f32> {
    audio.iter().map(|&s| f32::from(s) / 32_768.0).collect()
}

/// Whisper's hundredths of a second as milliseconds within the over. The
/// silence added by [`padded`] can put them past its end.
fn ms(centis: i64, over_ms: u64) -> u64 {
    u64::try_from(centis)
        .unwrap_or(0)
        .saturating_mul(10)
        .min(over_ms)
}

/// `value`, or `unknown` if it is infinite or not a number. JSON has no way
/// to write those: they would arrive as `null`, and the reader would give up
/// on this helper.
fn finite_or(value: f32, unknown: f32) -> f32 {
    if value.is_finite() { value } else { unknown }
}

#[cfg(test)]
mod tests {
    use super::*;
    use astar_transcript::Gate;

    fn ask() -> Ask {
        Ask {
            model: PathBuf::from("/models/none.bin"),
            language: "en".into(),
            vad_model: None,
            gate: None,
            want_probs: false,
            beam: None,
        }
    }

    fn gated_at(threshold: f32) -> Ask {
        Ask {
            gate: Some(Gate {
                threshold,
                min_speech_ms: 250,
            }),
            ..ask()
        }
    }

    #[test]
    fn a_short_over_is_filled_up_with_silence() {
        let audio = padded(&[1; 800]);
        assert_eq!(audio.len(), 17_600);
        assert!(audio[..800].iter().all(|&s| s == 1));
        assert!(audio[800..].iter().all(|&s| s == 0));
    }

    #[test]
    fn an_over_of_1100_ms_or_more_is_left_alone() {
        for len in [17_600, 17_601, 80_000] {
            assert_eq!(*padded(&vec![1; len]), vec![1; len]);
        }
    }

    #[test]
    fn samples_become_fractions_of_full_scale() {
        assert_eq!(floats(&[i16::MIN, 0, 16_384]), [-1.0, 0.0, 0.5]);
    }

    #[test]
    fn times_stay_within_the_over() {
        assert_eq!(ms(12, 5000), 120);
        assert_eq!(ms(500, 5000), 5000);
        assert_eq!(ms(501, 5000), 5000);
        assert_eq!(ms(i64::MAX, 5000), 5000);
    }

    #[test]
    fn times_are_never_negative() {
        assert_eq!(ms(-1, 5000), 0);
        assert_eq!(ms(i64::MIN, 5000), 0);
    }

    #[test]
    fn only_finite_numbers_go_into_an_answer() {
        assert_eq!(finite_or(0.25, 1.0).to_bits(), 0.25_f32.to_bits());
        for value in [f32::NAN, f32::INFINITY, f32::NEG_INFINITY] {
            assert_eq!(finite_or(value, 1.0).to_bits(), 1.0_f32.to_bits());
            assert_eq!(finite_or(value, 0.0).to_bits(), 0.0_f32.to_bits());
        }
    }

    #[test]
    fn a_threshold_must_be_finite() {
        assert_eq!(check(&gated_at(0.5)), Ok(()));
        for threshold in [f32::NAN, f32::INFINITY, f32::NEG_INFINITY] {
            let why = check(&gated_at(threshold)).unwrap_err();
            assert!(why.contains("threshold"), "{why}");
        }
    }

    #[test]
    fn a_beam_must_be_one_whisper_can_search() {
        for beam in [1, 5, 8] {
            let ask = Ask {
                beam: Some(beam),
                ..ask()
            };
            assert_eq!(check(&ask), Ok(()));
        }
        for beam in [0, 9, 255] {
            let ask = Ask {
                beam: Some(beam),
                ..ask()
            };
            assert!(check(&ask).is_err(), "{beam}");
        }
    }

    #[test]
    fn a_zero_byte_in_the_language_is_refused() {
        let ask = Ask {
            language: "e\0n".into(),
            ..ask()
        };
        assert!(check(&ask).is_err());
    }
}
