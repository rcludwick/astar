// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.
//! astar-transcript: speech to text for astar.
//!
//! Whisper needs gigabytes of memory and could crash, so it runs in a program
//! of its own, the speech helper, which the program that needs text starts as
//! a child. [`wire`] is what the two say to each other over the helper's stdin
//! and stdout, and [`helper`] starts, asks, times out and stops the helper.
//! [`gate`] decides whether an over has speech in it, [`cut`] splits long
//! overs, and [`models`] lists the model files and, with the `download`
//! feature, fetches them. Nothing here contains Whisper or any C++. With the
//! `check` feature, `check` measures a helper over a folder of overs.

#[cfg(feature = "check")]
pub mod check;
pub mod cut;
pub mod gate;
pub mod helper;
pub mod models;
pub mod wire;

pub use cut::{Cutter, Piece};
pub use gate::{has_speech, speech_ms};
pub use helper::{Helper, HelperError, time_limit};
pub use models::{MODELS, Model, ModelError};
pub use wire::{Answer, Ask, Engine, Gate, MAX_LINE, MAX_SAMPLES, RATE, Segment, serve};
