// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.
//! Measuring the speech helper over a folder of overs, for the hand-run tool
//! `examples/speech_check.rs`. A script reads the results and scores them.
//!
//! The set folder holds `manifest.json`, a list of `{"id", "wav"}` objects
//! with `wav` relative to the folder; other fields are ignored. The results
//! are one JSON object. `text`, `probs` and, when cutting, `pieces` go by
//! over id, and `gated` lists the ids the speech check dropped. `audio`,
//! `load`, `took` and `slowest` are in seconds: the length of the audio, the
//! uncounted first question that loads the model, all the overs, and the
//! longest wait for one over. `rss_gb` is the helper's peak memory, in units
//! of 10⁹ bytes.

use std::collections::BTreeMap;
use std::fs;
use std::io;
use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::time::Instant;

use serde::{Deserialize, Serialize};

use crate::{Ask, Cutter, Gate, Helper, HelperError, Model, RATE, models, time_limit};

/// One run over a set.
#[derive(Debug, Clone, Copy)]
pub struct Run<'a> {
    /// The folder with `manifest.json` and the audio.
    pub set: &'a Path,
    /// Where the results go.
    pub out: &'a Path,
    /// The Whisper model to measure.
    pub model: &'a Model,
    /// The speech check's model.
    pub silero: &'a Model,
    /// The folder both model files are in.
    pub models: &'a Path,
    /// The helper program.
    pub helper: &'a Path,
    pub gate: Option<Gate>,
    pub beam: Option<u8>,
    /// Put each over through [`Cutter`] first.
    pub cut: bool,
}

/// Why a run gave no results.
#[derive(Debug, thiserror::Error)]
pub enum CheckError {
    /// A file of the set, a model or the results is missing or wrong.
    #[error("{}: {why}", path.display())]
    File { path: PathBuf, why: String },
    #[error("cannot start the helper {}: {source}", path.display())]
    Start { path: PathBuf, source: io::Error },
    #[error("over {id}: {source}")]
    Over { id: String, source: HelperError },
}

#[allow(
    clippy::needless_pass_by_value,
    reason = "by value, so that map_err can hand it the error"
)]
fn wrong(path: &Path, why: impl ToString) -> CheckError {
    CheckError::File {
        path: path.to_owned(),
        why: why.to_string(),
    }
}

#[derive(Deserialize)]
struct Entry {
    id: String,
    wav: PathBuf,
}

struct Over {
    id: String,
    audio: Vec<i16>,
}

#[derive(Serialize)]
struct Results<'a> {
    text: BTreeMap<&'a str, String>,
    probs: BTreeMap<&'a str, Vec<f32>>,
    gated: Vec<&'a str>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pieces: Option<BTreeMap<&'a str, Vec<u64>>>,
    load: f64,
    took: f64,
    audio: f64,
    slowest: f64,
    rss_gb: f64,
    model: &'a str,
    beam: Option<u8>,
    gate: Option<Gate>,
}

/// What the helper made of one over, its pieces put back together.
struct Heard {
    text: String,
    probs: Vec<f32>,
    /// The speech check dropped every piece.
    gated: bool,
    pieces: Vec<u64>,
}

/// Run every over of the set through the helper and write the results.
/// Nothing is written unless all of them succeed.
///
/// # Errors
///
/// [`CheckError`] names the file or the over that stopped the run.
pub fn run(job: &Run) -> Result<(), CheckError> {
    // The helper only compares sizes, so a damaged file could crash it.
    let [model, silero] = [job.model, job.silero].map(|model| {
        let path = job.models.join(model.file);
        models::check(model, &path)
            .map(|()| path.clone())
            .map_err(|e| wrong(&path, e))
    });
    let ask = Ask {
        model: model?,
        language: "en".into(),
        vad_model: Some(silero?),
        gate: job.gate,
        want_probs: true,
        beam: job.beam,
    };
    let overs = read_set(job.set)?;
    // Now, so that a long run does not end with nowhere to put its results.
    if let Some(folder) = job.out.parent() {
        fs::create_dir_all(folder).map_err(|e| wrong(job.out, e))?;
    }

    let mut helper = Helper::start(job.helper).map_err(|source| CheckError::Start {
        path: job.helper.to_owned(),
        source,
    })?;
    // Loads the model. Without the gate, which could drop this over before
    // the helper has had to load anything.
    let warm_up = Ask {
        gate: None,
        ..ask.clone()
    };
    let began = Instant::now();
    if let Some(first) = overs.first() {
        hear(&mut helper, &warm_up, first, job.cut)?;
    }
    let load = began.elapsed().as_secs_f64();

    let mut results = Results {
        text: BTreeMap::new(),
        probs: BTreeMap::new(),
        gated: Vec::new(),
        pieces: job.cut.then(BTreeMap::new),
        load,
        took: 0.0,
        audio: 0.0,
        slowest: 0.0,
        rss_gb: 0.0,
        model: job.model.name,
        beam: job.beam,
        gate: job.gate,
    };
    for over in &overs {
        let began = Instant::now();
        let heard = hear(&mut helper, &ask, over, job.cut)?;
        let took = began.elapsed().as_secs_f64();
        results.took += took;
        results.slowest = results.slowest.max(took);
        results.audio += seconds(over.audio.len());
        results.text.insert(&over.id, heard.text);
        results.probs.insert(&over.id, heard.probs);
        if heard.gated {
            results.gated.push(&over.id);
        }
        if let Some(pieces) = &mut results.pieces {
            pieces.insert(&over.id, heard.pieces);
        }
    }
    // Its memory is counted once it has been stopped and waited for.
    drop(helper);
    results.rss_gb = children_peak_gb();

    let json = serde_json::to_vec(&results).map_err(|e| wrong(job.out, e))?;
    fs::write(job.out, json).map_err(|e| wrong(job.out, e))
}

/// A gate written as `<threshold>:<minimum speech in ms>`.
///
/// # Errors
///
/// Says what is wrong with `text`.
pub fn parse_gate(text: &str) -> Result<Gate, String> {
    let (threshold, ms) = text
        .split_once(':')
        .ok_or("a gate is <threshold>:<min ms>, such as 0.4:250")?;
    let threshold: f32 = threshold
        .parse()
        .ok()
        .filter(|t| (0.0..=1.0).contains(t))
        .ok_or("the threshold is a number from 0 to 1")?;
    let min_speech_ms = ms
        .parse()
        .map_err(|_| "the minimum is a whole number of milliseconds")?;
    Ok(Gate {
        threshold,
        min_speech_ms,
    })
}

/// Every over of the set, all read before the run starts, so that a bad file
/// stops it at once.
fn read_set(set: &Path) -> Result<Vec<Over>, CheckError> {
    let manifest = set.join("manifest.json");
    let json = fs::read(&manifest).map_err(|e| wrong(&manifest, e))?;
    let entries: Vec<Entry> = serde_json::from_slice(&json).map_err(|e| wrong(&manifest, e))?;
    if entries.is_empty() {
        return Err(wrong(&manifest, "it lists no overs"));
    }
    let mut ids: Vec<&str> = entries.iter().map(|entry| entry.id.as_str()).collect();
    ids.sort_unstable();
    if let Some(&[twice, ..]) = ids.windows(2).find(|pair| pair[0] == pair[1]) {
        return Err(wrong(&manifest, format!("{twice} is listed twice")));
    }
    entries
        .into_iter()
        .map(|entry| {
            let audio = read_wav(&set.join(entry.wav))?;
            Ok(Over {
                id: entry.id,
                audio,
            })
        })
        .collect()
}

fn read_wav(path: &Path) -> Result<Vec<i16>, CheckError> {
    let mut wav = hound::WavReader::open(path).map_err(|e| wrong(path, e))?;
    let spec = wav.spec();
    let wanted = hound::WavSpec {
        channels: 1,
        sample_rate: RATE,
        bits_per_sample: 16,
        sample_format: hound::SampleFormat::Int,
    };
    if spec != wanted {
        return Err(wrong(
            path,
            format!(
                "not 16 kHz mono 16-bit (it is {} Hz, {} channels, {}-bit {:?})",
                spec.sample_rate, spec.channels, spec.bits_per_sample, spec.sample_format
            ),
        ));
    }
    wav.samples()
        .collect::<Result<_, _>>()
        .map_err(|e| wrong(path, e))
}

fn hear(helper: &mut Helper, ask: &Ask, over: &Over, cut: bool) -> Result<Heard, CheckError> {
    let pieces = if cut {
        let mut cutter = Cutter::new(RATE);
        let mut pieces = cutter.push(&over.audio);
        pieces.extend(cutter.finish());
        pieces.into_iter().map(|piece| piece.samples).collect()
    } else {
        vec![over.audio.clone()]
    };

    let mut texts = Vec::new();
    let mut heard = Heard {
        text: String::new(),
        probs: Vec::new(),
        gated: true,
        pieces: Vec::new(),
    };
    for samples in pieces {
        heard
            .pieces
            .push(samples.len() as u64 * 1000 / u64::from(RATE));
        let limit = time_limit(samples.len());
        let audio: Arc<[i16]> = samples.into();
        let answer = helper
            .transcribe(ask, audio, limit)
            .map_err(|source| CheckError::Over {
                id: over.id.clone(),
                source,
            })?;
        let words: Vec<&str> = answer.segments.iter().map(|s| s.text.as_str()).collect();
        texts.push(words.join(" "));
        heard.probs.extend(answer.probs.unwrap_or_default());
        heard.gated &= answer.gated;
    }
    heard.text = texts.join(" | ");
    Ok(heard)
}

#[allow(
    clippy::cast_precision_loss,
    reason = "far fewer samples than an f64 holds exactly"
)]
fn seconds(samples: usize) -> f64 {
    samples as f64 / f64::from(RATE)
}

/// The most memory any child this program has waited for had in use, or 0 if
/// the system will not say.
#[allow(
    clippy::cast_precision_loss,
    reason = "bytes of memory, to a few decimal places"
)]
fn children_peak_gb() -> f64 {
    // macOS counts in bytes, Linux in KiB.
    let unit = if cfg!(target_os = "macos") { 1 } else { 1024 };
    // SAFETY: rusage is plain numbers, for which all zeros is a value.
    let mut usage: libc::rusage = unsafe { std::mem::zeroed() };
    // SAFETY: getrusage writes only into the struct it is given.
    if unsafe { libc::getrusage(libc::RUSAGE_CHILDREN, &raw mut usage) } != 0 {
        return 0.0;
    }
    (usage.ru_maxrss as f64) * f64::from(unit) / 1e9
}
