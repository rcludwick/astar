// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.
//! The measuring tool's run, against the fake speech helper, over made-up
//! tones and silence.

use std::fs;
use std::path::{Path, PathBuf};

use astar_transcript::check::{CheckError, Run, parse_gate, run};
use astar_transcript::{Gate, Model, RATE};
use serde_json::{Value, json};
use tempfile::TempDir;

const FAKE: &str = env!("CARGO_BIN_EXE_fake-speech");

/// Stand-ins for the model files: three bytes and their published SHA-256.
const fn made_up(name: &'static str, file: &'static str) -> Model {
    Model {
        name,
        file,
        url: "http://127.0.0.1:1/never-asked",
        bytes: 3,
        sha256: "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
    }
}
const WHISPER: Model = made_up("made-up", "w.bin");
const SILERO: Model = made_up("made-up-silero", "s.bin");

/// A folder of its own with the models, a set of overs and the results.
struct Bench(TempDir);

impl Bench {
    fn new(overs: &[(&str, &[i16])]) -> Bench {
        let bench = Bench(tempfile::tempdir().unwrap());
        for model in [WHISPER, SILERO] {
            fs::write(bench.0.path().join(model.file), "abc").unwrap();
        }
        fs::create_dir(bench.set()).unwrap();
        let manifest: Vec<Value> = overs
            .iter()
            .map(|(id, samples)| {
                let wav = format!("{id}.wav");
                write_wav(&bench.set().join(&wav), 1, RATE, samples);
                // The tool ignores what it does not know.
                json!({"id": id, "wav": wav, "secs": 0.0, "who": "nobody"})
            })
            .collect();
        let manifest = serde_json::to_vec(&manifest).unwrap();
        fs::write(bench.set().join("manifest.json"), manifest).unwrap();
        bench
    }

    fn set(&self) -> PathBuf {
        self.0.path().join("set")
    }

    fn out(&self) -> PathBuf {
        self.0.path().join("out/results.json")
    }

    fn run(&self, change: impl FnOnce(&mut Run)) -> Result<(), CheckError> {
        let (set, out) = (self.set(), self.out());
        let mut job = Run {
            set: &set,
            out: &out,
            model: &WHISPER,
            silero: &SILERO,
            models: self.0.path(),
            helper: Path::new(FAKE),
            gate: None,
            beam: None,
            cut: false,
        };
        change(&mut job);
        run(&job)
    }

    fn results(&self) -> Value {
        serde_json::from_slice(&fs::read(self.out()).unwrap()).unwrap()
    }
}

fn write_wav(path: &Path, channels: u16, rate: u32, samples: &[i16]) {
    let spec = hound::WavSpec {
        channels,
        sample_rate: rate,
        bits_per_sample: 16,
        sample_format: hound::SampleFormat::Int,
    };
    let mut wav = hound::WavWriter::create(path, spec).unwrap();
    for &sample in samples {
        wav.write_sample(sample).unwrap();
    }
    wav.finalize().unwrap();
}

/// A square wave, so that every 20 ms of it is equally loud.
fn tone(seconds: u32) -> Vec<i16> {
    (0..seconds * RATE)
        .map(|n| if n / 20 % 2 == 0 { 8000 } else { -8000 })
        .collect()
}

fn silence(seconds: u32) -> Vec<i16> {
    vec![0; (seconds * RATE) as usize]
}

fn number(results: &Value, name: &str) -> f64 {
    results[name].as_f64().unwrap()
}

#[test]
fn every_over_is_in_the_results() {
    let bench = Bench::new(&[("first", &tone(1)), ("second", &tone(2))]);
    bench.run(|_| {}).unwrap();

    let results = bench.results();
    assert_eq!(
        results["text"],
        json!({"first": "16000 samples", "second": "32000 samples"})
    );
    // One probability for every 512 samples.
    assert_eq!(results["probs"]["first"].as_array().unwrap().len(), 32);
    assert_eq!(results["probs"]["second"].as_array().unwrap().len(), 63);
    assert_eq!(results["gated"], json!([]));
    assert_eq!(results["model"], "made-up");
    assert_eq!(results["beam"], Value::Null);
    assert_eq!(results["gate"], Value::Null);
    // The warm-up is not counted: 3 s of audio, not 4.
    assert!((number(&results, "audio") - 3.0).abs() < 1e-9);
    assert!(number(&results, "load") > 0.0);
    assert!(number(&results, "slowest") > 0.0);
    assert!(number(&results, "took") >= number(&results, "slowest"));
    assert!(number(&results, "rss_gb") > 0.0);
    let mut fields: Vec<_> = results.as_object().unwrap().keys().collect();
    fields.sort_unstable();
    assert_eq!(
        fields,
        [
            "audio", "beam", "gate", "gated", "load", "model", "probs", "rss_gb", "slowest",
            "text", "took"
        ]
    );
}

#[test]
fn the_gate_and_beam_are_asked_for_and_recorded() {
    let bench = Bench::new(&[("quiet", &silence(1)), ("loud", &tone(1))]);
    bench
        .run(|job| {
            job.gate = Some(Gate {
                threshold: 0.5,
                min_speech_ms: 250,
            });
            job.beam = Some(5);
        })
        .unwrap();

    let results = bench.results();
    assert_eq!(results["gated"], json!(["quiet"]));
    assert_eq!(
        results["text"],
        json!({"quiet": "", "loud": "16000 samples"})
    );
    assert_eq!(results["beam"], 5);
    assert_eq!(
        results["gate"],
        json!({"threshold": 0.5, "min_speech_ms": 250})
    );
}

#[test]
fn a_long_over_is_cut_into_pieces() {
    let bench = Bench::new(&[("long", &tone(70))]);
    bench.run(|job| job.cut = true).unwrap();

    let results = bench.results();
    assert_eq!(results["pieces"], json!({"long": [30_000, 30_000, 10_000]}));
    assert_eq!(
        results["text"]["long"],
        "480000 samples | 480000 samples | 160000 samples"
    );
    assert_eq!(
        results["probs"]["long"].as_array().unwrap().len(),
        938 + 938 + 313
    );
    assert!((number(&results, "audio") - 70.0).abs() < 1e-9);
}

#[test]
fn an_over_is_gated_only_if_every_piece_is() {
    let mut half = silence(30);
    half.extend(tone(10));
    let bench = Bench::new(&[("half", &half), ("quiet", &silence(40))]);
    bench
        .run(|job| {
            job.cut = true;
            job.gate = Some(Gate {
                threshold: 0.5,
                min_speech_ms: 250,
            });
        })
        .unwrap();
    assert_eq!(bench.results()["gated"], json!(["quiet"]));
}

#[test]
fn a_wav_of_the_wrong_kind_is_refused_by_name() {
    for (channels, rate) in [(1, 44_100), (2, RATE)] {
        let bench = Bench::new(&[("good", &tone(1)), ("odd", &tone(1))]);
        write_wav(&bench.set().join("odd.wav"), channels, rate, &[0; 100]);

        let why = bench.run(|_| {}).unwrap_err().to_string();

        assert!(why.contains("odd.wav"), "{why}");
        assert!(why.contains("16 kHz mono 16-bit"), "{why}");
        assert!(!bench.out().exists());
    }
}

#[test]
fn an_id_listed_twice_is_refused() {
    // One would overwrite the other in the results.
    let bench = Bench::new(&[("same", &tone(1)), ("same", &tone(2))]);
    let why = bench.run(|_| {}).unwrap_err().to_string();
    assert!(why.contains("same is listed twice"), "{why}");
}

#[test]
fn a_helper_error_names_the_over() {
    // The fake helper refuses audio that starts with the lowest sample.
    let bench = Bench::new(&[("fine", &tone(1)), ("bad-one", &[i16::MIN; 160])]);

    let error = bench.run(|_| {}).unwrap_err();

    assert!(matches!(error, CheckError::Over { .. }), "{error}");
    let why = error.to_string();
    assert!(why.contains("bad-one"), "{why}");
    assert!(why.contains("refused"), "{why}");
    assert!(!bench.out().exists());
}

#[test]
fn a_model_is_checked_before_the_helper_starts() {
    for model in [WHISPER, SILERO] {
        for damage in [Some("abd"), None] {
            let bench = Bench::new(&[("a", &tone(1))]);
            let path = bench.0.path().join(model.file);
            match damage {
                Some(bytes) => fs::write(&path, bytes).unwrap(),
                None => fs::remove_file(&path).unwrap(),
            }
            // Had it got as far as starting a helper, the error would be
            // that there is none.
            let why = bench
                .run(|job| job.helper = Path::new("/no/such/helper"))
                .unwrap_err()
                .to_string();
            assert!(why.contains(model.file), "{why}");
        }
    }
}

#[test]
fn a_gate_is_a_threshold_and_a_time() {
    assert_eq!(
        parse_gate("0.5:250"),
        Ok(Gate {
            threshold: 0.5,
            min_speech_ms: 250
        })
    );
    for wrong in ["", "0.5", ":250", "0.5:", "0.5:-1", "nan:250", "2:250"] {
        assert!(parse_gate(wrong).is_err(), "{wrong:?}");
    }
}
