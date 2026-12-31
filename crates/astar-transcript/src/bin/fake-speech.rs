// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.
//! A speech helper with no Whisper in it, for the keeper's tests. The
//! question's language picks what it does. The measuring tool always asks in
//! English, so its tests steer with the audio instead.

use std::io::{self, BufRead, Read, Write};
use std::time::Duration;

use astar_transcript::{Answer, Ask, Engine, MAX_LINE, Segment, serve};

struct Fake;

impl Engine for Fake {
    fn transcribe(&mut self, ask: &Ask, audio: &[i16]) -> Result<Answer, String> {
        match ask.language.as_str() {
            "crash" => {
                for line in 1..=30 {
                    eprintln!("line {line}");
                }
                std::process::abort();
            }
            "hang" => hang(),
            "refuse" => return Err(format!("no such model: {}", ask.model.display())),
            // Each of these gets in ahead of the real answer.
            "garbage" => println!("hello"),
            "stale" => println!(r#"{{"id":0,"error":"an old answer"}}"#),
            "endless" => {
                // The keeper stops reading and kills us part way through, so
                // a failed write is expected.
                let _ = io::stdout().write_all(&vec![b'x'; MAX_LINE * 2]);
            }
            _ => {}
        }
        if audio.first() == Some(&i16::MIN) {
            return Err("cannot do this one".into());
        }
        // With a gate, silence is what has no speech in it.
        let gated = ask.gate.is_some() && audio.iter().all(|&s| s == 0);
        let heard = Segment {
            start_ms: 0,
            end_ms: 0,
            text: format!("{} samples", audio.len()),
            no_speech: 0.0,
        };
        Ok(Answer {
            segments: if gated { Vec::new() } else { vec![heard] },
            gated,
            probs: ask
                .want_probs
                .then(|| vec![0.25; audio.len().div_ceil(512)]),
        })
    }
}

fn hang() -> ! {
    loop {
        std::thread::sleep(Duration::from_secs(60));
    }
}

fn main() -> io::Result<()> {
    if std::env::var_os("FAKE_SPEECH_DEAF").is_some_and(|v| v == "1") {
        hang();
    }
    let mut stdin = io::stdin().lock();
    let mut line = String::new();
    stdin.read_line(&mut line)?;
    // `serve` reads all the audio before it asks the engine, so the one that
    // leaves part way through it has to be picked out here.
    if line.contains(r#""language":"quit""#) {
        stdin.read_exact(&mut [0; 16])?;
        std::process::exit(3);
    }
    serve(line.as_bytes().chain(stdin), io::stdout().lock(), &mut Fake)
}
