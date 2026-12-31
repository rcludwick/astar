// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.
//! Measure the speech helper, by hand. `just speech-models` and `just
//! speech-check` run it; [`astar_transcript::check`] says what it reads and
//! writes.

use std::error::Error;
use std::path::PathBuf;
use std::process::ExitCode;

use astar_transcript::check::{Run, parse_gate, run};
use astar_transcript::{Gate, MODELS, Model, models};
use clap::{Parser, Subcommand};

#[derive(Parser)]
#[command(about = "Measure astar's speech helper over a folder of overs.")]
struct Cli {
    #[command(subcommand)]
    command: Command,
}

#[derive(Subcommand)]
enum Command {
    /// Download models into the folder astar keeps them in.
    Get {
        #[arg(required = true)]
        models: Vec<String>,
    },
    /// Run a set of overs through the helper and save the results.
    Run {
        /// The folder with manifest.json and the audio.
        set: PathBuf,
        /// Where to write the results.
        out: PathBuf,
        /// The Whisper model to measure.
        #[arg(long)]
        model: String,
        /// The astar-speech program.
        #[arg(long)]
        helper: PathBuf,
        /// The speech check, as <threshold>:<min ms>; without it, none.
        #[arg(long, value_parser = parse_gate)]
        gate: Option<Gate>,
        /// The beam width; without it, greedy.
        #[arg(long)]
        beam: Option<u8>,
        /// Cut long overs into pieces first.
        #[arg(long)]
        cut: bool,
    },
}

fn main() -> ExitCode {
    match act(Cli::parse().command) {
        Ok(()) => ExitCode::SUCCESS,
        Err(e) => {
            eprintln!("speech_check: {e}");
            ExitCode::FAILURE
        }
    }
}

fn act(command: Command) -> Result<(), Box<dyn Error>> {
    let dir = models::default_dir().ok_or("no home folder to keep models in")?;
    match command {
        Command::Get { models: names } => {
            // Every name first, so that a slip does not show after gigabytes.
            let wanted = names
                .iter()
                .map(|name| find(name))
                .collect::<Result<Vec<_>, _>>()?;
            for model in wanted {
                let mut shown = None;
                let path = models::download(model, &dir, &mut |got| {
                    let percent = got * 100 / model.bytes;
                    if shown != Some(percent) {
                        shown = Some(percent);
                        eprint!("\r{}: {percent}%", model.name);
                    }
                });
                if shown.is_some() {
                    eprintln!();
                }
                println!("{}", path?.display());
            }
        }
        Command::Run {
            set,
            out,
            model,
            helper,
            gate,
            beam,
            cut,
        } => {
            run(&Run {
                set: &set,
                out: &out,
                model: find(&model)?,
                silero: find("silero")?,
                models: &dir,
                helper: &helper,
                gate,
                beam,
                cut,
            })?;
            println!("{}", out.display());
        }
    }
    Ok(())
}

fn find(name: &str) -> Result<&'static Model, String> {
    models::find(name).ok_or_else(|| {
        let known: Vec<_> = MODELS.iter().map(|model| model.name).collect();
        format!("no model called {name}; there are {}", known.join(", "))
    })
}
