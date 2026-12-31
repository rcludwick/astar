// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.
//! The keeper of the speech helper: starts it, asks it, gives up on it when it
//! takes too long, and stops it.
//!
//! A helper that hangs stops reading, so writing the audio could block for
//! ever. A writer thread does it instead, and the caller only waits for the
//! answer, up to its limit. Killing the helper breaks the pipe, which ends a
//! blocked write.

use std::collections::VecDeque;
use std::io::{self, BufRead, BufReader, Read, Write};
use std::path::Path;
use std::process::{Child, ChildStderr, ChildStdin, ChildStdout, Command, Stdio};
use std::sync::mpsc::{self, Receiver, RecvTimeoutError, Sender, SyncSender};
use std::sync::{Arc, Mutex, PoisonError};
use std::thread;
use std::time::{Duration, Instant};

use crate::wire::{Answer, Ask, MAX_LINE, MAX_SAMPLES, Reply, question_line, read_line};

/// How many of the helper's last stderr lines are kept.
const STDERR_LINES: usize = 20;
/// A longer stderr line is split, so that one without an end cannot grow.
const STDERR_LINE: u64 = 4096;
/// How long a helper that closed its stdout gets to finish exiting.
const GRACE: Duration = Duration::from_secs(1);
/// Samples turned into bytes at a time.
const CHUNK: usize = 32_768;

/// Why the helper gave no answer.
#[derive(Debug, thiserror::Error)]
pub enum HelperError {
    /// It exited, or was stopped after an earlier question.
    #[error("the speech helper is gone ({status}): {stderr}")]
    Gone { status: String, stderr: String },
    /// It took too long, and was killed.
    #[error("the speech helper took too long and was stopped")]
    TimedOut,
    /// It could not do this one. It is still up.
    #[error("the speech helper refused: {0}")]
    Refused(String),
    /// It said something that is not an answer, and was killed.
    #[error("the speech helper sent something unreadable: {0}")]
    Garbled(String),
}

/// 120 s + 4 × the audio's length; the 120 s covers loading a model.
#[must_use]
pub fn time_limit(samples: usize) -> Duration {
    // At 16,000 samples a second, four times the length is 250 µs a sample.
    Duration::from_secs(120) + Duration::from_micros(samples as u64 * 250)
}

/// A question on its way to the writer thread.
struct Job {
    line: Vec<u8>,
    audio: Arc<[i16]>,
}

/// The ways to and from the writer and reader threads. Dropping it ends both.
struct Link {
    jobs: Sender<Job>,
    /// A line of the helper's stdout, or why it could not be one.
    lines: Receiver<Result<Vec<u8>, String>>,
}

/// A running speech helper. Dropping it kills the process and waits for it.
pub struct Helper {
    child: Mutex<Child>,
    /// `None` once the helper is killed or found to have exited.
    link: Option<Link>,
    stderr: Arc<Mutex<VecDeque<String>>>,
    /// Disconnects when all of stderr has been read.
    stderr_done: Receiver<()>,
    next_id: u64,
}

impl Helper {
    /// Start the helper program.
    pub fn start(program: &Path) -> io::Result<Helper> {
        Self::start_command(Command::new(program))
    }

    /// [`Helper::start`] with arguments or environment already set; the
    /// tests use it.
    #[doc(hidden)]
    pub fn start_command(mut command: Command) -> io::Result<Helper> {
        let mut child = command
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::piped())
            .spawn()?;
        let (Some(stdin), Some(stdout), Some(stderr)) =
            (child.stdin.take(), child.stdout.take(), child.stderr.take())
        else {
            unreachable!("all three streams were piped");
        };

        let (jobs, job_queue) = mpsc::channel();
        thread::spawn(move || write_jobs(stdin, job_queue));
        // One line of room: a helper that chatters is left to block.
        let (line_queue, lines) = mpsc::sync_channel(1);
        thread::spawn(move || read_lines(stdout, &line_queue));
        let tail = Arc::new(Mutex::new(VecDeque::new()));
        let (done, stderr_done) = mpsc::channel();
        let kept = Arc::clone(&tail);
        thread::spawn(move || keep_stderr(stderr, &kept, done));

        Ok(Helper {
            child: Mutex::new(child),
            link: Some(Link { jobs, lines }),
            stderr: tail,
            stderr_done,
            next_id: 1,
        })
    }

    /// Ask for the text of `audio` and wait for it, at most `limit`, which
    /// covers writing the audio too.
    pub fn transcribe(
        &mut self,
        ask: &Ask,
        audio: Arc<[i16]>,
        limit: Duration,
    ) -> Result<Answer, HelperError> {
        if !self.is_up() {
            return Err(self.gone());
        }
        // The helper would stop serving over either of these, so they are
        // never sent.
        if audio.len() > MAX_SAMPLES {
            return Err(HelperError::Refused("too much audio".into()));
        }
        let id = self.next_id;
        self.next_id += 1;
        let question =
            question_line(id, audio.len(), ask).map_err(|e| HelperError::Refused(e.to_string()))?;
        if question.len() > MAX_LINE + 1 {
            return Err(HelperError::Refused("the question is too long".into()));
        }
        let Some(link) = &self.link else {
            return Err(self.gone());
        };
        // A writer that has stopped means a broken pipe; the reader tells
        // what became of the helper.
        let _ = link.jobs.send(Job {
            line: question,
            audio,
        });
        match link.lines.recv_timeout(limit) {
            Ok(Ok(reply)) => self.read_reply(id, &reply),
            Ok(Err(why)) => {
                self.kill();
                Err(HelperError::Garbled(why))
            }
            Err(RecvTimeoutError::Timeout) => {
                self.kill();
                Err(HelperError::TimedOut)
            }
            Err(RecvTimeoutError::Disconnected) => Err(self.gone()),
        }
    }

    /// Whether the helper can still be asked.
    #[must_use]
    pub fn is_up(&self) -> bool {
        self.link.is_some() && matches!(self.child().try_wait(), Ok(None))
    }

    /// The helper's process id.
    #[must_use]
    pub fn pid(&self) -> u32 {
        self.child().id()
    }

    fn child(&self) -> std::sync::MutexGuard<'_, Child> {
        self.child.lock().unwrap_or_else(PoisonError::into_inner)
    }

    fn read_reply(&mut self, id: u64, line: &[u8]) -> Result<Answer, HelperError> {
        if let Ok(reply) = serde_json::from_slice::<Reply>(line)
            && reply.id == id
        {
            match (reply.ok, reply.error) {
                (Some(answer), None) => return Ok(answer),
                (None, Some(why)) => return Err(HelperError::Refused(why)),
                _ => {}
            }
        }
        self.kill();
        let shown = String::from_utf8_lossy(line).chars().take(200).collect();
        Err(HelperError::Garbled(shown))
    }

    fn kill(&mut self) {
        self.link = None;
        let mut child = self.child();
        // Neither can fail for a child of ours that nothing else waits for,
        // and there would be nothing to do about it.
        let _ = child.kill();
        let _ = child.wait();
    }

    /// The helper has exited, or is about to; say how.
    fn gone(&mut self) -> HelperError {
        self.link = None;
        let began = Instant::now();
        let status = loop {
            let mut child = self.child();
            match child.try_wait() {
                Ok(Some(status)) => break status.to_string(),
                Ok(None) if began.elapsed() < GRACE => {}
                _ => {
                    let _ = child.kill();
                    break match child.wait() {
                        Ok(status) => status.to_string(),
                        Err(e) => e.to_string(),
                    };
                }
            }
            drop(child);
            thread::sleep(Duration::from_millis(10));
        };
        // Let the last of stderr arrive. Something the helper started could
        // hold it open, so not for ever.
        let _ = self.stderr_done.recv_timeout(GRACE);
        let stderr = self.stderr.lock().unwrap_or_else(PoisonError::into_inner);
        let stderr = stderr
            .iter()
            .map(String::as_str)
            .collect::<Vec<_>>()
            .join("\n");
        HelperError::Gone { status, stderr }
    }
}

impl Drop for Helper {
    fn drop(&mut self) {
        self.kill();
    }
}

fn write_jobs(mut stdin: ChildStdin, jobs: Receiver<Job>) {
    let mut bytes = Vec::new();
    for job in jobs {
        if write_job(&mut stdin, &job, &mut bytes).is_err() {
            return;
        }
    }
}

fn write_job(w: &mut impl Write, job: &Job, bytes: &mut Vec<u8>) -> io::Result<()> {
    w.write_all(&job.line)?;
    for chunk in job.audio.chunks(CHUNK) {
        bytes.clear();
        bytes.extend(chunk.iter().flat_map(|s| s.to_le_bytes()));
        w.write_all(bytes)?;
    }
    w.flush()
}

fn read_lines(stdout: ChildStdout, lines: &SyncSender<Result<Vec<u8>, String>>) {
    let mut stdout = BufReader::new(stdout);
    loop {
        match read_line(&mut stdout) {
            Ok(Some(line)) => {
                if lines.send(Ok(line)).is_err() {
                    return;
                }
            }
            Err(e) if e.kind() == io::ErrorKind::InvalidData => {
                let _ = lines.send(Err(e.to_string()));
                return;
            }
            // It closed its stdout, part way through a line or not.
            Ok(None) | Err(_) => return,
        }
    }
}

/// Keep the last [`STDERR_LINES`] lines. `_done` is dropped on return.
fn keep_stderr(stderr: ChildStderr, tail: &Mutex<VecDeque<String>>, _done: Sender<()>) {
    let mut stderr = BufReader::new(stderr);
    let mut line = Vec::new();
    loop {
        line.clear();
        match (&mut stderr).take(STDERR_LINE).read_until(b'\n', &mut line) {
            Ok(0) | Err(_) => return,
            Ok(_) => {}
        }
        let mut tail = tail.lock().unwrap_or_else(PoisonError::into_inner);
        if tail.len() == STDERR_LINES {
            tail.pop_front();
        }
        tail.push_back(String::from_utf8_lossy(&line).trim_end().to_owned());
    }
}
