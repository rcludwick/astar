// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.
//! astar-speech: the speech helper, Whisper in a program of its own.
//!
//! The program that wants text starts this one and talks to it over stdin and
//! stdout, in the messages of [`astar_transcript::wire`]. A crash in the C++
//! engine then ends only this program. It opens the model files a question
//! names and nothing else: no network connection, and no file for writing.

mod engine;

use std::fs::File;
use std::io;
use std::os::fd::AsFd as _;

use astar_transcript::serve;

use engine::Whisper;

/// How far to step back for other programs, on the scale of `nice`.
const NICENESS: libc::c_int = 10;

/// Answer questions until stdin ends.
///
/// The helper sees that its parent has gone only when it next reads or
/// writes. If the parent dies during an over, the helper therefore finishes
/// that over first and then exits.
fn main() -> io::Result<()> {
    let answers = take_stdout()?;
    whisper_rs::install_logging_hooks();
    // SAFETY: setpriority takes three numbers and touches no memory of ours;
    // 0 means this process.
    if unsafe { libc::setpriority(libc::PRIO_PROCESS, 0, NICENESS) } != 0 {
        // Text at the usual priority is better than no text.
        eprintln!(
            "astar-speech: could not lower its priority: {}",
            io::Error::last_os_error()
        );
    }
    serve(io::stdin().lock(), answers, &mut Whisper::default())
}

/// Keep stdout for the answers, and send whatever else is printed there to
/// stderr. A line printed by the C++ code would otherwise land between two
/// answers, and the reader would give up on this helper.
fn take_stdout() -> io::Result<File> {
    let answers = io::stdout().as_fd().try_clone_to_owned()?;
    // SAFETY: dup2 takes two descriptor numbers and touches no memory of ours.
    // Nothing in this program owns descriptor 1, so replacing it closes
    // nothing that is still in use.
    if unsafe { libc::dup2(libc::STDERR_FILENO, libc::STDOUT_FILENO) } < 0 {
        return Err(io::Error::last_os_error());
    }
    Ok(File::from(answers))
}
