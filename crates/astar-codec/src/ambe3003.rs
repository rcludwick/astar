// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.
//
// Ported from unamblify 50290f4 (`crates/unamblify-data/src/ambe3003.rs`,
// AGPL-3.0-only, Copyright (c) 2026 Rob Ludwick): the channel framing, the
// parity framing, the open handshake and its tests. The ownership model, the
// reader thread, the trust gate and the flow-control order are astar's.
//! The AMBE-3003 (`DVstick` 33, USB-3003): three AMBE-3000 channels behind
//! one serial port, each presented to the rest of the engine as a vocoder of
//! its own.
//!
//! # Wire format
//!
//! A channel is addressed by a `PKT_CHANNELn` field (`0x40 + n`) right after
//! the type byte of every packet it sends, and the chip puts the same field at
//! the front of every reply: `4n 00` (field and status) on a control reply, a
//! bare `4n` on a channel or speech packet (DVSI's USB-3000/3003 manual §4.9).
//! [`ChannelTransport`] adds that field on the way out and the chip's reader
//! strips it on the way in, so a channel speaks plain AMBE-3000 packets and
//! the existing per-mode init (RATEP, `PKT_INIT`, …) and pipelined stream run
//! on it unchanged.
//!
//! **Chip-wide requests are answered locally and never sent.** A `PKT_RESET`
//! on the wire resets all three channels, so a channel's own reset is answered
//! with `READY` by its [`ChannelTransport`]; the init that follows it
//! (`PKT_INIT` of the encoder and decoder, …) goes to that channel alone and
//! is what clears its state. PRODID and VERSTRING describe the chip, so they
//! are read once at open and answered from that.
//!
//! **The chip comes up with parity on** and silently drops any packet without
//! the parity field (`2F` and the XOR of every byte after the `0x61`). The open
//! handshake sends its reset and a `PKT_PARITYMODE 0` with parity, and
//! everything after that goes without it, the way the AMBE-3000 driver frames
//! its packets.
//!
//! # Safety (stricter than unamblify's)
//!
//! - The one opener, [`Ambe3003::open`], takes a [`VocoderTrust`] and refuses
//!   any path that is not a trusted port, and any trusted serial that was not
//!   enrolled as an AMBE-3003 (`SERIAL=AMBE3003`).
//! - The port is opened at [`BAUD_3003`] with **no** flow control, DTR and RTS
//!   are driven low before the first byte, and RTS/CTS is switched on only
//!   after the chip has answered the handshake with an `AMBE3003*` PRODID.
//!   DTR stays low.
//! - There is no process-global registry of chips: an [`Ambe3003`] is an
//!   owned `Arc`, held by the vocoder pool and by each channel in use, and
//!   dropping the last one closes the port. The one process-wide thing is a
//!   set of the port paths a [`Serial3003`] holds open, so a second open of a
//!   chip already in use in this process is refused before a byte (and so
//!   before any reset) is written, on top of the OS's exclusive open.
//! - **Never send this chip a serial break.** A `DVstick` 33 resets on one and
//!   then ignores the UART until it loses power (seen on two sticks,
//!   2026-10-10). Nothing in this crate can: a test scans the sources.
//!
//! # Threads
//!
//! One I/O thread per chip owns the port. It writes what the channels queue
//! and reads continuously, fanning replies out to three bounded per-channel
//! queues, so no channel's stream ever touches the port and none waits behind
//! another's read. A read or write error marks the chip dead and closes the
//! port: every channel then fails with `BrokenPipe`, and reopening means a
//! full handshake (the pool does that).

use std::collections::VecDeque;
use std::io;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::mpsc::{self, Receiver, RecvTimeoutError, Sender, SyncSender, TryRecvError};
use std::sync::{Arc, Mutex, PoisonError};
use std::thread::JoinHandle;
use std::time::{Duration, Instant};

use ambe_thumbdv::{ChipClass, Deframer, ProbeOutcome, RawPacket, Transport};

use crate::vocoder_trust::{VocoderCandidate, VocoderTrust};

/// Channels on one AMBE-3003.
pub const CHANNELS: u8 = 3;

/// The AMBE-3003's UART rate (the AMBE-3000 runs at 460 800).
pub const BAUD_3003: u32 = 921_600;

/// `PKT_CHANNEL0`; channel `n` is `CH0 + n`.
const CH0: u8 = 0x40;
const PKT_RESET: u8 = 0x33;
const PKT_READY: u8 = 0x39;
const PKT_PRODID: u8 = 0x30;
const PKT_VERSTRING: u8 = 0x31;
const PKT_PARITYMODE: u8 = 0x3F;
const PKT_PARITYBYTE: u8 = 0x2F;

/// Zero bytes sent ahead of the handshake to flush the chip's packet parser.
const FLUSH_ZEROS: usize = 350;

/// How long the handshake waits for each of `READY`, the parity-mode status,
/// PRODID and VERSTRING.
const OPEN_DEADLINE: Duration = Duration::from_millis(1_500);

/// How long the enrolment probe waits for each reply. Shorter than a real
/// open: a port that answers nothing is probably a cable, and the user is
/// waiting.
const PROBE_DEADLINE: Duration = Duration::from_millis(500);

/// The longest one read of the port blocks, so a queued write never waits
/// long behind it.
const IO_POLL: Duration = Duration::from_millis(2);

/// How long one write to the port may wait, for CTS among other things,
/// before the chip is given up as dead.
const WRITE_TIMEOUT: Duration = Duration::from_millis(500);

/// Replies a channel's queue holds before the reader drops the newest. A
/// paced stream has at most one of each kind outstanding, so this is only
/// ever reached by a channel whose user stopped reading.
const CHANNEL_QUEUE: usize = 32;

/// How long after a channel changes hands a reply its previous user was
/// still owed may arrive and be discarded as that user's: the AMBE-3003
/// channel's reply timeout (`Pacing::AMBE3003_CHANNEL`), after which the chip
/// is taken never to send it.
const STALE_WINDOW: Duration = Duration::from_millis(300);

/// Packet types, as the chip sends them back: a `PKT_CHANNEL` (an encode's
/// AMBE frame) and a `PKT_SPEECH` (a decode's PCM).
const PKT_TYPE_CHANNEL: u8 = 1;
const PKT_TYPE_SPEECH: u8 = 2;

/// Replies the chip still owed a channel's user when it let the channel go.
/// The chip-wide reset that would clear them is never sent for one channel,
/// so the next user discards them instead (see [`ChannelTransport`]).
#[derive(Debug, Clone, Copy, Default)]
struct Owed {
    /// Encode replies (`PKT_CHANNEL`) owed.
    encodes: u32,
    /// Decode replies (`PKT_SPEECH`) owed.
    decodes: u32,
    /// When the channel was let go.
    at: Option<Instant>,
}

impl Owed {
    /// Count one reply of type `ptype` paid; `true` if it was owed.
    fn pay(&mut self, ptype: u8) -> bool {
        let n = match ptype {
            PKT_TYPE_CHANNEL => &mut self.encodes,
            PKT_TYPE_SPEECH => &mut self.decodes,
            _ => return false,
        };
        if *n == 0 {
            return false;
        }
        *n -= 1;
        true
    }

    /// Count one request of type `ptype` sent.
    fn owe(&mut self, ptype: u8) {
        match ptype {
            // An encode request is speech in, an AMBE frame back.
            PKT_TYPE_SPEECH => self.encodes += 1,
            PKT_TYPE_CHANNEL => self.decodes += 1,
            _ => {}
        }
    }
}

/// `"<serial-or-port>#<n>"` → `("<serial-or-port>", Some(n))` for `n` <
/// [`CHANNELS`]; anything else → `(name, None)`.
#[must_use]
pub fn split_channel(name: &str) -> (&str, Option<u8>) {
    if let Some((base, n)) = name.rsplit_once('#')
        && let Ok(n) = n.parse::<u8>()
        && n < CHANNELS
        && !base.is_empty()
    {
        return (base, Some(n));
    }
    (name, None)
}

/// The three channel names of the AMBE-3003 called `base`: `base#0..#2`.
#[must_use]
pub fn channel_names(base: &str) -> Vec<String> {
    (0..CHANNELS).map(|n| format!("{base}#{n}")).collect()
}

/// DVSI packet framing: start byte, big-endian length, packet type, fields.
/// The vendored crate keeps its own builder private.
#[must_use]
pub(crate) fn dvsi_packet(ptype: u8, fields: &[u8]) -> Vec<u8> {
    let mut p = vec![0x61];
    let len = u16::try_from(fields.len()).unwrap_or(u16::MAX);
    p.extend_from_slice(&len.to_be_bytes());
    p.push(ptype);
    p.extend_from_slice(fields);
    p
}

/// A DVSI packet with the parity field: `2F` and the XOR of every byte from
/// the length through the `2F`.
#[must_use]
pub(crate) fn parity_packet(ptype: u8, fields: &[u8]) -> Vec<u8> {
    let len = u16::try_from(fields.len() + 2).unwrap_or(u16::MAX);
    let mut p = Vec::with_capacity(fields.len() + 6);
    p.push(0x61);
    p.extend_from_slice(&len.to_be_bytes());
    p.push(ptype);
    p.extend_from_slice(fields);
    p.push(PKT_PARITYBYTE);
    let x = p[1..].iter().fold(0u8, |a, b| a ^ b);
    p.push(x);
    p
}

/// Whether `pkt` ends in a parity field that checks out. Only the simulated
/// chip checks: the real one's replies are read whether or not they carry it.
#[cfg(test)]
#[must_use]
pub(crate) fn has_parity(pkt: &RawPacket) -> bool {
    let n = pkt.payload.len();
    if n < 2 || pkt.payload[n - 2] != PKT_PARITYBYTE {
        return false;
    }
    let len = u16::try_from(n).unwrap_or(u16::MAX).to_be_bytes();
    let x = len
        .iter()
        .chain(std::iter::once(&pkt.ptype))
        .chain(&pkt.payload[..n - 1])
        .fold(0u8, |a, b| a ^ b);
    x == pkt.payload[n - 1]
}

fn string_reply(field: u8, s: &str) -> Vec<u8> {
    let mut f = vec![field];
    f.extend_from_slice(s.as_bytes());
    f.push(0);
    dvsi_packet(0, &f)
}

/// What one packet a channel sends turns into.
#[derive(Debug, PartialEq, Eq)]
enum Outbound {
    /// Send these bytes to the chip.
    Wire(Vec<u8>),
    /// Answer the channel with these bytes, without asking the chip.
    Local(Vec<u8>),
}

/// The identity strings read at open.
#[derive(Debug, Clone)]
struct Ids {
    prodid: String,
    version: String,
}

/// A packet from channel `ch`, addressed to it: the channel field after the
/// type byte. The chip-wide control requests are answered locally.
fn outbound(pkt: &RawPacket, ch: u8, ids: &Ids) -> Outbound {
    if pkt.ptype == 0 {
        match pkt.payload.first() {
            Some(&PKT_RESET) => return Outbound::Local(dvsi_packet(0, &[PKT_READY])),
            Some(&PKT_PRODID) => return Outbound::Local(string_reply(PKT_PRODID, &ids.prodid)),
            Some(&PKT_VERSTRING) => {
                return Outbound::Local(string_reply(PKT_VERSTRING, &ids.version));
            }
            _ => {}
        }
    }
    let mut fields = Vec::with_capacity(pkt.payload.len() + 1);
    fields.push(CH0 + ch);
    fields.extend_from_slice(&pkt.payload);
    Outbound::Wire(dvsi_packet(pkt.ptype, &fields))
}

/// A packet from the chip: `(channel, the packet without its channel
/// field)`, or `None` for one that names no channel (`READY`, PRODID). A
/// control reply's `4n 00` goes; a nonzero status on the channel field itself
/// is kept as a status reply for field `0x40`, so the init step that drew it
/// fails with that status.
fn inbound(pkt: &RawPacket) -> Option<(u8, Vec<u8>)> {
    let first = *pkt.payload.first()?;
    if !(CH0..CH0 + CHANNELS).contains(&first) {
        return None;
    }
    let ch = first - CH0;
    let rest = if pkt.ptype == 0 {
        match pkt.payload.get(1) {
            Some(0) => &pkt.payload[2..],
            Some(&status) => return Some((ch, dvsi_packet(0, &[CH0, status]))),
            None => &pkt.payload[1..],
        }
    } else {
        &pkt.payload[1..]
    };
    Some((ch, dvsi_packet(pkt.ptype, rest)))
}

/// A port an AMBE-3003 can run on: a [`Transport`] whose RTS/CTS flow control
/// can be switched on once the chip is known to be an AMBE-3003.
pub trait ChipPort: Transport {
    /// Switch RTS/CTS hardware flow control on. Called once, only after the
    /// handshake read an `AMBE3003*` PRODID; never before the first write.
    ///
    /// # Errors
    /// The port refused the setting; the open fails.
    fn enable_hardware_flow_control(&mut self) -> io::Result<()>;
}

/// Why an AMBE-3003 would not open, or a channel of it would not be taken.
#[derive(Debug, thiserror::Error)]
pub enum Ambe3003Error {
    /// The path is not the port of a trusted stick.
    #[error("{path} is not a trusted vocoder port")]
    Untrusted {
        /// The path asked for.
        path: String,
    },
    /// The stick is trusted, but was not enrolled as an AMBE-3003.
    #[error("vocoder {serial} was not enrolled as an AMBE-3003 (DVstick 33)")]
    NotEnrolledAs3003 {
        /// Its USB serial.
        serial: String,
    },
    /// The port would not open, or its DTR/RTS could not be driven low.
    #[error("{path}: cannot open: {source}")]
    Open {
        /// The path.
        path: String,
        /// The OS error.
        source: io::Error,
    },
    /// No reply to a handshake step in time.
    #[error("{path}: no {what} reply from the AMBE-3003 within {ms} ms")]
    NoReply {
        /// The path.
        path: String,
        /// Which step.
        what: &'static str,
        /// The deadline it missed, ms.
        ms: u128,
    },
    /// The chip refused to turn parity off.
    #[error("{path}: the AMBE-3003 refused to turn parity off (status {status:?})")]
    ParityRefused {
        /// The path.
        path: String,
        /// The status byte, if there was one.
        status: Option<u8>,
    },
    /// The chip answered, but not as an AMBE-3003. Flow control was never
    /// switched on.
    #[error("{path}: PRODID {prodid:?} is not an AMBE-3003")]
    NotAnAmbe3003 {
        /// The path.
        path: String,
        /// What it said it is.
        prodid: String,
    },
    /// A channel number of 3 or more.
    #[error("AMBE-3003 channel {0} out of range (0..{CHANNELS})")]
    NoSuchChannel(u8),
    /// That channel is already taken by another stream.
    #[error("{port}#{channel} is already in use")]
    ChannelBusy {
        /// The chip's port.
        port: String,
        /// The channel.
        channel: u8,
    },
    /// The chip's port failed; it must be reopened.
    #[error("{port}: the AMBE-3003's port failed; reopen it")]
    Dead {
        /// The chip's port.
        port: String,
    },
}

fn dead(port: &str) -> io::Error {
    io::Error::new(
        io::ErrorKind::BrokenPipe,
        format!("{port}: the AMBE-3003's port failed; reopen it"),
    )
}

/// Send `req` and read until a packet `want` accepts, skipping replies the
/// chip still owed from before. `None` when `deadline` passes first.
fn await_reply<T, F>(
    t: &mut T,
    req: &[u8],
    want: F,
    deadline: Duration,
) -> io::Result<Option<RawPacket>>
where
    T: Transport + ?Sized,
    F: Fn(&RawPacket) -> bool,
{
    t.send(req)?;
    let until = Instant::now() + deadline;
    let mut deframer = Deframer::new();
    let mut buf = [0u8; 1024];
    while Instant::now() < until {
        let n = t.recv_some(&mut buf, Duration::from_millis(20))?;
        deframer.push(&buf[..n]);
        while let Some(pkt) = deframer.next_packet() {
            if want(&pkt) {
                return Ok(Some(pkt));
            }
        }
    }
    Ok(None)
}

/// A control reply for `field`.
fn ctl(field: u8) -> impl Fn(&RawPacket) -> bool {
    move |p: &RawPacket| p.ptype == 0 && p.payload.first() == Some(&field)
}

fn reply_string(pkt: &RawPacket) -> String {
    let bytes = pkt.payload.get(1..).unwrap_or_default();
    let s = bytes.split(|&b| b == 0).next().unwrap_or_default();
    String::from_utf8_lossy(s).into_owned()
}

/// One step of a handshake that failed.
#[derive(Debug)]
enum StepError {
    Io(io::Error),
    NoReply(&'static str),
    ParityRefused(Option<u8>),
}

impl From<io::Error> for StepError {
    fn from(e: io::Error) -> Self {
        StepError::Io(e)
    }
}

/// Flush the parser, reset with parity and await READY, turn parity off and
/// read PRODID. Shared by the open handshake and the enrolment probe.
fn reset_parity_off_prodid<T: Transport + ?Sized>(
    t: &mut T,
    deadline: Duration,
) -> Result<String, StepError> {
    t.send(&[0u8; FLUSH_ZEROS])?;
    await_reply(t, &parity_packet(0, &[PKT_RESET]), ctl(PKT_READY), deadline)?
        .ok_or(StepError::NoReply("READY"))?;
    let mode = await_reply(
        t,
        &parity_packet(0, &[PKT_PARITYMODE, 0]),
        ctl(PKT_PARITYMODE),
        deadline,
    )?
    .ok_or(StepError::NoReply("parity-mode"))?;
    if mode.payload.get(1) != Some(&0) {
        return Err(StepError::ParityRefused(mode.payload.get(1).copied()));
    }
    let prodid = await_reply(t, &dvsi_packet(0, &[PKT_PRODID]), ctl(PKT_PRODID), deadline)?
        .ok_or(StepError::NoReply("PRODID"))?;
    Ok(reply_string(&prodid))
}

/// One AMBE-3003 on one port, shared by its [`ChannelTransport`]s. Dropping
/// the last `Arc` stops its I/O thread and closes the port.
pub struct Ambe3003 {
    port: String,
    serial: String,
    ids: Ids,
    /// `None` only while dropping, so the I/O thread sees its queue close.
    write_tx: Option<Sender<Vec<u8>>>,
    queues: [Mutex<Receiver<Vec<u8>>>; CHANNELS as usize],
    claimed: [AtomicBool; CHANNELS as usize],
    /// What each channel's last user was still owed when it let go.
    left_owed: [Mutex<Owed>; CHANNELS as usize],
    dead: Arc<AtomicBool>,
    dropped_replies: Arc<AtomicU64>,
    io: Option<JoinHandle<()>>,
}

impl std::fmt::Debug for Ambe3003 {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("Ambe3003")
            .field("port", &self.port)
            .field("serial", &self.serial)
            .field("prodid", &self.ids.prodid)
            .field("dead", &self.is_dead())
            .finish_non_exhaustive()
    }
}

impl Ambe3003 {
    /// Open the trusted AMBE-3003 at `path`.
    ///
    /// Refused, with nothing opened, unless `path` is the port of a stick
    /// whose USB serial is in `trust` **and** was enrolled as an AMBE-3003.
    /// Then: open at [`BAUD_3003`] with no flow control, drive DTR/RTS low,
    /// flush, reset and turn parity off (both with parity), read PRODID —
    /// which must be `AMBE3003*` — and VERSTRING, and only then switch RTS/CTS
    /// on and start the chip's I/O thread.
    ///
    /// # Errors
    /// [`Ambe3003Error`]: untrusted, not enrolled as a 3003, the port would
    /// not open, or the handshake failed.
    pub fn open(trust: &VocoderTrust, path: &str) -> Result<Arc<Self>, Ambe3003Error> {
        if trust.is_empty() {
            return Err(Ambe3003Error::Untrusted {
                path: path.to_string(),
            });
        }
        Self::open_trusted_with(
            trust,
            path,
            &crate::vocoder_trust::list_vocoder_candidates(),
            open_serial_3003,
        )
    }

    /// [`Ambe3003::open`] with the attached-port listing and the port opener
    /// injected — the hardware-free seam. `open_port` must open without flow
    /// control; this drives DTR/RTS low itself before the first write either
    /// way.
    pub(crate) fn open_trusted_with(
        trust: &VocoderTrust,
        path: &str,
        candidates: &[VocoderCandidate],
        open_port: impl FnOnce(&str) -> io::Result<Box<dyn ChipPort>>,
    ) -> Result<Arc<Self>, Ambe3003Error> {
        let serial = trusted_3003_serial(trust, path, candidates)?;
        let mut port = open_port(path).map_err(|source| Ambe3003Error::Open {
            path: path.to_string(),
            source,
        })?;
        // Lines that cannot be driven low may be keying a radio: refuse,
        // having written nothing.
        port.deassert_control_lines()
            .map_err(|source| Ambe3003Error::Open {
                path: path.to_string(),
                source,
            })?;
        Self::handshake(path, &serial, port)
    }

    /// Take over `port` (the chip at `path`, opened without flow control and
    /// with DTR/RTS low): the handshake, then RTS/CTS, then the I/O thread.
    fn handshake(
        path: &str,
        serial: &str,
        mut port: Box<dyn ChipPort>,
    ) -> Result<Arc<Self>, Ambe3003Error> {
        let step = |e: StepError| match e {
            StepError::Io(source) => Ambe3003Error::Open {
                path: path.to_string(),
                source,
            },
            StepError::NoReply(what) => Ambe3003Error::NoReply {
                path: path.to_string(),
                what,
                ms: OPEN_DEADLINE.as_millis(),
            },
            StepError::ParityRefused(status) => Ambe3003Error::ParityRefused {
                path: path.to_string(),
                status,
            },
        };
        let prodid = reset_parity_off_prodid(port.as_mut(), OPEN_DEADLINE).map_err(step)?;
        if ChipClass::of(&prodid) != ChipClass::Ambe3003 {
            return Err(Ambe3003Error::NotAnAmbe3003 {
                path: path.to_string(),
                prodid,
            });
        }
        let version = await_reply(
            port.as_mut(),
            &dvsi_packet(0, &[PKT_VERSTRING]),
            ctl(PKT_VERSTRING),
            OPEN_DEADLINE,
        )
        .map_err(|e| step(StepError::Io(e)))?
        .ok_or_else(|| step(StepError::NoReply("VERSTRING")))?;
        let version = reply_string(&version);
        // Confirmed an AMBE-3003: only now does RTS/CTS go on.
        port.enable_hardware_flow_control()
            .map_err(|source| Ambe3003Error::Open {
                path: path.to_string(),
                source,
            })?;
        tracing::info!("{path}: {prodid} {version}, {CHANNELS} channels");

        let (write_tx, write_rx) = mpsc::channel::<Vec<u8>>();
        let mut senders = Vec::with_capacity(usize::from(CHANNELS));
        let mut receivers = Vec::with_capacity(usize::from(CHANNELS));
        for _ in 0..CHANNELS {
            let (tx, rx) = mpsc::sync_channel::<Vec<u8>>(CHANNEL_QUEUE);
            senders.push(tx);
            receivers.push(Mutex::new(rx));
        }
        let queues: [Mutex<Receiver<Vec<u8>>>; CHANNELS as usize] = receivers
            .try_into()
            .unwrap_or_else(|_| unreachable!("exactly CHANNELS receivers"));
        let dead = Arc::new(AtomicBool::new(false));
        let dropped = Arc::new(AtomicU64::new(0));
        let io = {
            let dead = Arc::clone(&dead);
            let dropped = Arc::clone(&dropped);
            let thread_path = path.to_string();
            std::thread::Builder::new()
                .name(format!("ambe3003 {serial}"))
                .spawn(move || {
                    io_loop(port, &write_rx, &senders, &dead, &dropped, &thread_path);
                })
                .map_err(|source| Ambe3003Error::Open {
                    path: path.to_string(),
                    source,
                })?
        };
        Ok(Arc::new(Self {
            port: path.to_string(),
            serial: serial.to_string(),
            ids: Ids { prodid, version },
            write_tx: Some(write_tx),
            queues,
            claimed: Default::default(),
            left_owed: Default::default(),
            dead,
            dropped_replies: dropped,
            io: Some(io),
        }))
    }

    /// The port this chip is on.
    #[must_use]
    pub fn port(&self) -> &str {
        &self.port
    }

    /// Its USB serial number.
    #[must_use]
    pub fn serial(&self) -> &str {
        &self.serial
    }

    /// The chip's PRODID (`AMBE3003…`).
    #[must_use]
    pub fn prodid(&self) -> &str {
        &self.ids.prodid
    }

    /// The chip's VERSTRING.
    #[must_use]
    pub fn version(&self) -> &str {
        &self.ids.version
    }

    /// Whether the port has failed (unplugged, power-cycled). A dead chip
    /// never recovers; open it again.
    #[must_use]
    pub fn is_dead(&self) -> bool {
        self.dead.load(Ordering::Acquire)
    }

    /// Replies the reader dropped because a channel's queue was full.
    #[must_use]
    pub fn dropped_replies(&self) -> u64 {
        self.dropped_replies.load(Ordering::Relaxed)
    }

    /// Whether channel `n` is taken by a [`ChannelTransport`] right now.
    #[must_use]
    pub fn channel_in_use(&self, n: u8) -> bool {
        self.claimed
            .get(usize::from(n))
            .is_some_and(|c| c.load(Ordering::Acquire))
    }

    /// Take channel `n` as an AMBE-3000 [`Transport`]. One user per channel:
    /// it is free again when the returned transport is dropped. Replies left
    /// over from its previous user are discarded — those already queued now,
    /// and those the chip still owed it as they arrive, within
    /// [`STALE_WINDOW`] — so they never reach the new user's init or stream.
    ///
    /// # Errors
    /// `n` ≥ [`CHANNELS`], the channel is taken, or the chip is dead.
    pub fn channel(self: &Arc<Self>, n: u8) -> Result<ChannelTransport, Ambe3003Error> {
        let Some(claim) = self.claimed.get(usize::from(n)) else {
            return Err(Ambe3003Error::NoSuchChannel(n));
        };
        if self.is_dead() {
            return Err(Ambe3003Error::Dead {
                port: self.port.clone(),
            });
        }
        if claim
            .compare_exchange(false, true, Ordering::AcqRel, Ordering::Acquire)
            .is_err()
        {
            return Err(Ambe3003Error::ChannelBusy {
                port: self.port.clone(),
                channel: n,
            });
        }
        let mut stale = std::mem::take(
            &mut *self.left_owed[usize::from(n)]
                .lock()
                .unwrap_or_else(PoisonError::into_inner),
        );
        {
            let rx = self.queues[usize::from(n)]
                .lock()
                .unwrap_or_else(PoisonError::into_inner);
            while let Ok(p) = rx.try_recv() {
                stale.pay(p.get(3).copied().unwrap_or(0));
            }
        }
        Ok(ChannelTransport {
            chip: Arc::clone(self),
            ch: n,
            deframer: Deframer::new(),
            out: VecDeque::new(),
            owed: Owed::default(),
            stale,
        })
    }

    fn write(&self, bytes: Vec<u8>) -> io::Result<()> {
        if self.is_dead() {
            return Err(dead(&self.port));
        }
        match &self.write_tx {
            Some(tx) => tx.send(bytes).map_err(|_| dead(&self.port)),
            None => Err(dead(&self.port)),
        }
    }
}

impl Drop for Ambe3003 {
    fn drop(&mut self) {
        // Closing the write queue is the I/O thread's signal to stop; it then
        // drops the port, which closes the descriptor.
        self.write_tx = None;
        if let Some(io) = self.io.take()
            && io.thread().id() != std::thread::current().id()
        {
            let _ = io.join();
        }
    }
}

/// The chip's I/O thread: write what is queued, read what is there, hand
/// each reply to its channel. Returns — dropping, and so closing, the port —
/// when the chip's handle goes away or the port fails.
fn io_loop(
    mut port: Box<dyn ChipPort>,
    write_rx: &Receiver<Vec<u8>>,
    senders: &[SyncSender<Vec<u8>>],
    dead: &AtomicBool,
    dropped: &AtomicU64,
    path: &str,
) {
    let mut deframer = Deframer::new();
    let mut buf = [0u8; 2048];
    loop {
        loop {
            match write_rx.try_recv() {
                Ok(bytes) => {
                    if let Err(e) = port.send(&bytes) {
                        tracing::warn!("{path}: AMBE-3003 write failed: {e}; the chip is dead");
                        dead.store(true, Ordering::Release);
                        return;
                    }
                }
                Err(TryRecvError::Empty) => break,
                Err(TryRecvError::Disconnected) => return,
            }
        }
        let n = match port.recv_some(&mut buf, IO_POLL) {
            Ok(n) => n,
            Err(e) => {
                tracing::warn!("{path}: AMBE-3003 read failed: {e}; the chip is dead");
                dead.store(true, Ordering::Release);
                return;
            }
        };
        if n == 0 {
            continue;
        }
        deframer.push(&buf[..n]);
        while let Some(pkt) = deframer.next_packet() {
            let Some((ch, reply)) = inbound(&pkt) else {
                tracing::debug!(
                    "{path}: dropped a reply that names no channel (type {}, {} bytes)",
                    pkt.ptype,
                    pkt.payload.len()
                );
                continue;
            };
            if let Err(mpsc::TrySendError::Full(_)) = senders[usize::from(ch)].try_send(reply) {
                dropped.fetch_add(1, Ordering::Relaxed);
                tracing::warn!("{path}#{ch}: reply queue full, dropping a reply");
            }
        }
    }
}

/// One channel of an AMBE-3003, as an AMBE-3000 [`Transport`].
pub struct ChannelTransport {
    chip: Arc<Ambe3003>,
    ch: u8,
    deframer: Deframer,
    /// Reply bytes not handed to the reader yet: local answers and the rest
    /// of a packet longer than the reader's buffer.
    out: VecDeque<u8>,
    /// Replies the chip owes this user: left on the chip when it is dropped,
    /// for the next user to discard.
    owed: Owed,
    /// Replies the chip owed this channel's previous user, still to be
    /// discarded if they arrive within [`STALE_WINDOW`] of its letting go.
    stale: Owed,
}

impl std::fmt::Debug for ChannelTransport {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("ChannelTransport")
            .field("port", &self.chip.port)
            .field("ch", &self.ch)
            .finish_non_exhaustive()
    }
}

impl ChannelTransport {
    /// The chip this channel is on.
    #[must_use]
    pub fn chip(&self) -> &Arc<Ambe3003> {
        &self.chip
    }

    /// Which channel.
    #[must_use]
    pub fn channel(&self) -> u8 {
        self.ch
    }
}

impl Transport for ChannelTransport {
    fn send(&mut self, bytes: &[u8]) -> io::Result<()> {
        self.deframer.push(bytes);
        while let Some(pkt) = self.deframer.next_packet() {
            match outbound(&pkt, self.ch, &self.chip.ids) {
                Outbound::Wire(b) => {
                    self.chip.write(b)?;
                    self.owed.owe(pkt.ptype);
                }
                Outbound::Local(b) => self.out.extend(b),
            }
        }
        Ok(())
    }

    fn recv_some(&mut self, buf: &mut [u8], timeout: Duration) -> io::Result<usize> {
        if self.out.is_empty() {
            let rx = self.chip.queues[usize::from(self.ch)]
                .lock()
                .unwrap_or_else(PoisonError::into_inner);
            match rx.recv_timeout(timeout) {
                Ok(p) => {
                    let ptype = p.get(3).copied().unwrap_or(0);
                    let in_window = self.stale.at.is_some_and(|at| at.elapsed() < STALE_WINDOW);
                    if in_window && self.stale.pay(ptype) {
                        tracing::debug!(
                            "{}#{}: discarded a reply owed to the channel's last user",
                            self.chip.port,
                            self.ch
                        );
                        return Ok(0);
                    }
                    self.owed.pay(ptype);
                    self.out.extend(p);
                }
                Err(RecvTimeoutError::Timeout) => {
                    return if self.chip.is_dead() {
                        Err(dead(&self.chip.port))
                    } else {
                        Ok(0)
                    };
                }
                Err(RecvTimeoutError::Disconnected) => return Err(dead(&self.chip.port)),
            }
        }
        let n = buf.len().min(self.out.len());
        for (b, v) in buf.iter_mut().zip(self.out.drain(..n)) {
            *b = v;
        }
        Ok(n)
    }
}

impl Drop for ChannelTransport {
    fn drop(&mut self) {
        // Leave the debt for the next user before the channel is free.
        *self.chip.left_owed[usize::from(self.ch)]
            .lock()
            .unwrap_or_else(PoisonError::into_inner) = Owed {
            at: Some(Instant::now()),
            ..self.owed
        };
        self.chip.claimed[usize::from(self.ch)].store(false, Ordering::Release);
    }
}

/// The serial number of the trusted, AMBE-3003-enrolled stick at `path`.
fn trusted_3003_serial(
    trust: &VocoderTrust,
    path: &str,
    candidates: &[VocoderCandidate],
) -> Result<String, Ambe3003Error> {
    let Some(c) = candidates
        .iter()
        .find(|c| c.port == path && trust.contains(&c.serial))
    else {
        return Err(Ambe3003Error::Untrusted {
            path: path.to_string(),
        });
    };
    if !trust.is_ambe3003(&c.serial) {
        return Err(Ambe3003Error::NotEnrolledAs3003 {
            serial: c.serial.clone(),
        });
    }
    Ok(c.serial.clone())
}

/// The flow control [`Serial3003`] opens with. RTS/CTS comes later
/// ([`ChipPort::enable_hardware_flow_control`]).
pub(crate) const OPEN_FLOW_CONTROL: serialport::FlowControl = serialport::FlowControl::None;

/// An AMBE-3003's serial port: [`BAUD_3003`], 8N1, opened with no flow
/// control and DTR/RTS driven low before it is returned. Like
/// `ambe_thumbdv::SerialTransport` otherwise (a read timeout is `Ok(0)`).
pub struct Serial3003 {
    port: Box<dyn serialport::SerialPort>,
    _claim: PortClaim,
}

/// The port paths this process holds open as an AMBE-3003.
static OPEN_3003_PORTS: Mutex<Vec<String>> = Mutex::new(Vec::new());

/// A claim on a port path in [`OPEN_3003_PORTS`], released on drop.
///
/// Each `open_ambe_stream` builds a pool of its own, so a second call while a
/// `DVstick` 33 is in use would open the chip again and run its handshake,
/// which starts with a chip-wide reset that would cut the live call off. The
/// OS's exclusive open (TIOCEXCL) already refuses that; this refuses it in
/// the process first, so it holds even where exclusivity does not.
#[derive(Debug)]
struct PortClaim(String);

impl PortClaim {
    fn take(path: &str) -> io::Result<Self> {
        let mut open = OPEN_3003_PORTS
            .lock()
            .unwrap_or_else(PoisonError::into_inner);
        if open.iter().any(|p| p == path) {
            return Err(io::Error::new(
                io::ErrorKind::ResourceBusy,
                format!("{path}: this AMBE-3003 is already open in astar"),
            ));
        }
        open.push(path.to_string());
        Ok(Self(path.to_string()))
    }
}

impl Drop for PortClaim {
    fn drop(&mut self) {
        OPEN_3003_PORTS
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .retain(|p| p != &self.0);
    }
}

fn serial_err(e: serialport::Error) -> io::Error {
    match e.kind {
        serialport::ErrorKind::Io(k) => io::Error::new(k, e.description),
        _ => io::Error::other(e.description),
    }
}

impl Serial3003 {
    /// Open `path`. Not trust-gated on its own: only [`Ambe3003::open`]
    /// calls it, after the gate.
    fn open(path: &str) -> io::Result<Self> {
        // Before the OS open, so a chip in use is never touched.
        let claim = PortClaim::take(path)?;
        let port = serialport::new(path, BAUD_3003)
            .data_bits(serialport::DataBits::Eight)
            .parity(serialport::Parity::None)
            .stop_bits(serialport::StopBits::One)
            .flow_control(OPEN_FLOW_CONTROL)
            .timeout(Duration::from_millis(100))
            .open()
            .map_err(serial_err)?;
        let mut s = Self {
            port,
            _claim: claim,
        };
        s.deassert_control_lines()?;
        Ok(s)
    }
}

impl Transport for Serial3003 {
    fn send(&mut self, bytes: &[u8]) -> io::Result<()> {
        // The port's one timeout is shared with reads, which set it to a
        // couple of milliseconds. A write that short could time out while the
        // chip holds CTS off for a moment, and any write error kills all three
        // channels, so writes get a timeout of their own.
        self.port.set_timeout(WRITE_TIMEOUT).map_err(serial_err)?;
        io::Write::write_all(&mut self.port, bytes)
    }

    fn recv_some(&mut self, buf: &mut [u8], timeout: Duration) -> io::Result<usize> {
        self.port
            .set_timeout(timeout.max(Duration::from_millis(1)))
            .map_err(serial_err)?;
        match io::Read::read(&mut self.port, buf) {
            Ok(n) => Ok(n),
            Err(e) if e.kind() == io::ErrorKind::TimedOut => Ok(0),
            Err(e) => Err(e),
        }
    }

    fn deassert_control_lines(&mut self) -> io::Result<()> {
        self.port
            .write_data_terminal_ready(false)
            .map_err(serial_err)?;
        self.port.write_request_to_send(false).map_err(serial_err)
    }
}

impl ChipPort for Serial3003 {
    fn enable_hardware_flow_control(&mut self) -> io::Result<()> {
        self.port
            .set_flow_control(serialport::FlowControl::Hardware)
            .map_err(serial_err)
    }
}

/// The real port opener behind [`Ambe3003::open`].
pub(crate) fn open_serial_3003(path: &str) -> io::Result<Box<dyn ChipPort>> {
    Ok(Box::new(Serial3003::open(path)?))
}

/// Ask the chip on `t` whether it is an AMBE-3003, for enrolment: flush,
/// RESET and `PARITYMODE 0` with parity, PRODID, and then a parity RESET so
/// the chip is left as it powered up (parity on, nothing configured). The
/// final reset is sent whenever the first one was answered, whatever happened
/// in between.
pub(crate) fn probe_3003<T: Transport + ?Sized>(t: &mut T) -> Option<String> {
    let r = reset_parity_off_prodid(t, PROBE_DEADLINE);
    let reached_chip = !matches!(r, Err(StepError::NoReply("READY") | StepError::Io(_)));
    if reached_chip {
        let _ = await_reply(
            t,
            &parity_packet(0, &[PKT_RESET]),
            ctl(PKT_READY),
            PROBE_DEADLINE,
        );
    }
    r.ok()
}

/// The AMBE-3003 half of enrolment over a `(port, baud)` transport factory:
/// open at [`BAUD_3003`] (no flow control), drive DTR/RTS low before any
/// write — refusing the port if that fails — run [`probe_3003`], and close.
pub(crate) fn probe_3003_with<T, F>(port: &str, open: &mut F) -> ProbeOutcome
where
    T: Transport,
    F: FnMut(&str, u32) -> io::Result<T>,
{
    let mut t = match open(port, BAUD_3003) {
        Ok(t) => t,
        Err(e) => return ProbeOutcome::OpenFailed(e),
    };
    if let Err(e) = t.deassert_control_lines() {
        return ProbeOutcome::OpenFailed(e);
    }
    let prodid = probe_3003(&mut t);
    drop(t);
    match prodid {
        Some(prodid) => ProbeOutcome::Answered {
            class: ChipClass::of(&prodid),
            prodid,
            baud: BAUD_3003,
        },
        None => ProbeOutcome::NoAnswer,
    }
}

/// Is anything at [`BAUD_3003`] answering PRODID? The first step of
/// enrolment, and the only one sent before a stick has answered at that rate.
///
/// A `DVstick` 33 runs at 921 600 baud, and anything sent to it at a slower
/// rate risks going deaf until it is unplugged (backlog iax-dv33deaf): at
/// half the rate, a `0x00` byte holds the line low longer than a whole
/// character at the chip's rate, which it reads as a serial break. So this
/// asks first, at the 33's own rate, with nothing a stick at another rate could
/// mistake for a break either: no zero flush and no reset, only two short
/// PRODID requests — one with the parity field, which a 33 fresh from power-up
/// insists on, and one without, which a 33 already told `PARITYMODE 0`
/// expects. Only a stick that answers here is sent the full handshake
/// ([`probe_3003_with`]), and only a stick that does not is tried at an
/// AMBE-3000's rates.
///
/// Opens at [`BAUD_3003`] with no flow control, drives DTR/RTS low before any
/// write (refusing the port if that fails), and closes again.
pub(crate) fn query_at_3003_baud_with<T, F>(port: &str, open: &mut F) -> ProbeOutcome
where
    T: Transport,
    F: FnMut(&str, u32) -> io::Result<T>,
{
    let mut t = match open(port, BAUD_3003) {
        Ok(t) => t,
        Err(e) => return ProbeOutcome::OpenFailed(e),
    };
    if let Err(e) = t.deassert_control_lines() {
        return ProbeOutcome::OpenFailed(e);
    }
    let mut drain = [0u8; 1024];
    let _ = t.recv_some(&mut drain, Duration::from_millis(50));
    let mut prodid = None;
    for req in [
        parity_packet(0, &[PKT_PRODID]),
        dvsi_packet(0, &[PKT_PRODID]),
    ] {
        match await_reply(&mut t, &req, ctl(PKT_PRODID), PROBE_DEADLINE) {
            Ok(Some(pkt)) => {
                prodid = Some(reply_string(&pkt));
                break;
            }
            Ok(None) => {}
            Err(_) => break,
        }
    }
    drop(t);
    match prodid {
        Some(prodid) => ProbeOutcome::Answered {
            class: ChipClass::of(&prodid),
            prodid,
            baud: BAUD_3003,
        },
        None => ProbeOutcome::NoAnswer,
    }
}

#[cfg(test)]
pub(crate) mod test_ports {
    //! Recording and failing ports for the tests here and in the pool.
    use super::{ChipPort, Transport};
    use std::io;
    use std::sync::atomic::{AtomicBool, Ordering};
    use std::sync::{Arc, Mutex};
    use std::time::Duration;

    /// What a [`Recording`] port saw, in order.
    #[derive(Debug, Clone, PartialEq, Eq)]
    pub enum Op {
        Deassert,
        Send(Vec<u8>),
        Recv(usize),
        EnableFlow,
        Close,
    }

    /// Wraps a port, logging every operation, failing on demand.
    pub struct Recording<T> {
        pub inner: T,
        pub log: Arc<Mutex<Vec<Op>>>,
        pub fail: Arc<AtomicBool>,
    }

    impl<T> Recording<T> {
        pub fn new(inner: T) -> Self {
            Self {
                inner,
                log: Arc::default(),
                fail: Arc::default(),
            }
        }
    }

    impl<T: Transport> Transport for Recording<T> {
        fn send(&mut self, bytes: &[u8]) -> io::Result<()> {
            if self.fail.load(Ordering::Acquire) {
                return Err(io::Error::from(io::ErrorKind::BrokenPipe));
            }
            self.log.lock().unwrap().push(Op::Send(bytes.to_vec()));
            self.inner.send(bytes)
        }
        fn recv_some(&mut self, buf: &mut [u8], timeout: Duration) -> io::Result<usize> {
            if self.fail.load(Ordering::Acquire) {
                return Err(io::Error::other("device unplugged"));
            }
            let n = self.inner.recv_some(buf, timeout)?;
            if n > 0 {
                self.log.lock().unwrap().push(Op::Recv(n));
            }
            Ok(n)
        }
        fn deassert_control_lines(&mut self) -> io::Result<()> {
            self.log.lock().unwrap().push(Op::Deassert);
            Ok(())
        }
    }

    impl<T: Transport> ChipPort for Recording<T> {
        fn enable_hardware_flow_control(&mut self) -> io::Result<()> {
            self.log.lock().unwrap().push(Op::EnableFlow);
            Ok(())
        }
    }

    impl<T> Drop for Recording<T> {
        fn drop(&mut self) {
            if let Ok(mut l) = self.log.lock() {
                l.push(Op::Close);
            }
        }
    }
}

#[cfg(test)]
mod tests {
    #[test]
    fn a_port_claimed_as_an_ambe3003_cannot_be_claimed_twice() {
        // A path no test or stick uses: the claim set is process-wide.
        let path = "/dev/cu.claim-test-only";
        let first = super::PortClaim::take(path).expect("free");
        let again = super::PortClaim::take(path).expect_err("already open");
        assert_eq!(again.kind(), std::io::ErrorKind::ResourceBusy);
        drop(first);
        let _ = super::PortClaim::take(path).expect("free again once dropped");
    }

    use super::test_ports::{Op, Recording};
    use super::*;
    use crate::ambe::{AmbeStream, ChannelFrame, StreamChip, VocoderMode, open_hw_stream_for_chip};
    use crate::ambe_sim::{Sim3003, SimTransport};

    fn raw(bytes: &[u8]) -> RawPacket {
        let mut d = Deframer::new();
        d.push(bytes);
        d.next_packet().unwrap()
    }

    fn ids() -> Ids {
        Ids {
            prodid: "AMBE3003F".into(),
            version: "V1".into(),
        }
    }

    const STICK33: &str = "/dev/cu.usbserial-TESTSER3";
    const STICK30: &str = "/dev/cu.usbserial-TESTSER1";
    const CAT: &str = "/dev/cu.usbserial-CATCABLE";

    fn candidates() -> Vec<VocoderCandidate> {
        [
            (STICK30, "TESTSER1"),
            (STICK33, "TESTSER3"),
            (CAT, "CATCABLE"),
        ]
        .into_iter()
        .map(|(port, serial)| VocoderCandidate {
            serial: serial.into(),
            port: port.into(),
            product: None,
            vid: 0x0403,
            pid: 0x6015,
            family: crate::stick::StickFamily::Dvsi,
        })
        .collect()
    }

    fn trust() -> VocoderTrust {
        VocoderTrust::parse_list("TESTSER1,TESTSER3=AMBE3003")
    }

    fn open_sim(sim: Sim3003) -> Arc<Ambe3003> {
        Ambe3003::open_trusted_with(&trust(), STICK33, &candidates(), move |_| {
            Ok(Box::new(Recording::new(sim)))
        })
        .expect("a trusted, enrolled 3003 opens")
    }

    /// Frame `i` of a run: every frame of a run is distinct.
    fn pcm(i: usize) -> [i16; 160] {
        let mut f = [0i16; 160];
        for (k, s) in f.iter_mut().enumerate() {
            *s = i16::try_from((i * 53 + k * 7) % 4_000).unwrap() - 2_000;
        }
        f
    }

    fn wait<T>(mut poll: impl FnMut() -> Option<T>) -> T {
        let until = Instant::now() + Duration::from_secs(5);
        loop {
            if let Some(v) = poll() {
                return v;
            }
            assert!(Instant::now() < until, "timed out waiting on the stream");
            std::thread::sleep(Duration::from_millis(1));
        }
    }

    /// Encode `n` frames, then decode what came back, through `stream`.
    fn round_trip(stream: &mut dyn AmbeStream, n: usize) -> (Vec<ChannelFrame>, Vec<[i16; 160]>) {
        let mut frames = Vec::new();
        for i in 0..n {
            while stream.in_flight_encoded() >= stream.max_in_flight() {
                if let Some(f) = stream.poll_encoded() {
                    frames.push(f);
                }
            }
            stream.submit_encode(pcm(i));
        }
        while frames.len() < n {
            frames.push(wait(|| stream.poll_encoded()));
        }
        let mut out = Vec::new();
        for f in &frames {
            while stream.in_flight() >= stream.max_in_flight() {
                if let Some(p) = stream.poll_decoded() {
                    out.push(p);
                }
            }
            stream.submit_decode(*f);
        }
        while out.len() < n {
            out.push(wait(|| stream.poll_decoded()));
        }
        (frames, out)
    }

    // ---- Ported from unamblify 50290f4 ----------------------------------

    #[test]
    fn channel_names_split_and_join() {
        assert_eq!(split_channel("TESTSER3#2"), ("TESTSER3", Some(2)));
        assert_eq!(
            split_channel("/dev/cu.usbserial-AB12"),
            ("/dev/cu.usbserial-AB12", None)
        );
        assert_eq!(split_channel("/dev/x#3"), ("/dev/x#3", None));
        assert_eq!(split_channel("#1"), ("#1", None));
        assert_eq!(
            channel_names("p"),
            vec!["p#0".to_owned(), "p#1".into(), "p#2".into()]
        );
    }

    #[test]
    fn outbound_adds_the_channel_field_and_answers_chip_wide_requests() {
        // RATEP on channel 1: 0x41 goes in after the type byte.
        let ratep = dvsi_packet(0, &[0x0A, 1, 2, 3]);
        assert_eq!(
            outbound(&raw(&ratep), 1, &ids()),
            Outbound::Wire(dvsi_packet(0, &[0x41, 0x0A, 1, 2, 3]))
        );
        // A channel frame on channel 2.
        let chan = dvsi_packet(1, &[0x01, 0x48, 9, 9]);
        assert_eq!(
            outbound(&raw(&chan), 2, &ids()),
            Outbound::Wire(dvsi_packet(1, &[0x42, 0x01, 0x48, 9, 9]))
        );
        // A channel's reset never reaches the chip.
        assert_eq!(
            outbound(&raw(&dvsi_packet(0, &[PKT_RESET])), 0, &ids()),
            Outbound::Local(dvsi_packet(0, &[PKT_READY]))
        );
        assert_eq!(
            outbound(&raw(&dvsi_packet(0, &[PKT_PRODID])), 0, &ids()),
            Outbound::Local(string_reply(PKT_PRODID, "AMBE3003F"))
        );
        assert_eq!(
            outbound(&raw(&dvsi_packet(0, &[PKT_VERSTRING])), 2, &ids()),
            Outbound::Local(string_reply(PKT_VERSTRING, "V1"))
        );
    }

    #[test]
    fn inbound_strips_the_channel_field_the_way_the_chip_sends_it() {
        // A configure reply: `4n 00` then a status per field.
        let ctl = dvsi_packet(0, &[0x41, 0x00, 0x0A, 0x00]);
        assert_eq!(
            inbound(&raw(&ctl)),
            Some((1, dvsi_packet(0, &[0x0A, 0x00])))
        );
        // A channel packet: `61 00 0C 01 4n 01 48 <9 bytes>`.
        let mut f = vec![0x42, 0x01, 0x48];
        f.extend([7u8; 9]);
        let chan = dvsi_packet(1, &f);
        assert_eq!(chan[..4], [0x61, 0x00, 0x0C, 0x01]);
        assert_eq!(inbound(&raw(&chan)), Some((2, dvsi_packet(1, &f[1..]))));
        // A refused channel field keeps its status.
        let bad = dvsi_packet(0, &[0x40, 0x05, 0x0A, 0x00]);
        assert_eq!(
            inbound(&raw(&bad)),
            Some((0, dvsi_packet(0, &[0x40, 0x05])))
        );
        // READY names no channel.
        assert_eq!(inbound(&raw(&dvsi_packet(0, &[PKT_READY]))), None);
    }

    #[test]
    fn the_opener_refuses_a_single_channel_chip_and_never_enables_flow_control() {
        let port = Recording::new(SimTransport::new());
        let log = Arc::clone(&port.log);
        let err = Ambe3003::open_trusted_with(&trust(), STICK33, &candidates(), move |_| {
            Ok(Box::new(port))
        })
        .unwrap_err();
        assert!(err.to_string().contains("not an AMBE-3003"), "{err}");
        let ops = log.lock().unwrap().clone();
        assert!(!ops.contains(&Op::EnableFlow), "{ops:?}");
        assert_eq!(ops.last(), Some(&Op::Close), "the port is closed: {ops:?}");
    }

    #[test]
    fn parity_framing_matches_what_a_dvstick_33_sends_and_takes() {
        // Bytes seen on a DVstick 33 (2026-10-10): its READY after a reset,
        // and the PRODID request it answered.
        assert_eq!(
            parity_packet(0, &[PKT_READY]),
            [0x61, 0x00, 0x03, 0x00, 0x39, 0x2F, 0x15]
        );
        assert_eq!(
            parity_packet(0, &[PKT_PRODID]),
            [0x61, 0x00, 0x03, 0x00, 0x30, 0x2F, 0x1C]
        );
        assert!(has_parity(&raw(&parity_packet(0, &[PKT_PARITYMODE, 0]))));
        assert!(!has_parity(&raw(&dvsi_packet(0, &[PKT_PRODID]))));
        let mut bad = parity_packet(0, &[PKT_PRODID]);
        *bad.last_mut().unwrap() ^= 1;
        assert!(!has_parity(&raw(&bad)));
    }

    #[test]
    fn the_chip_ignores_packets_without_parity_until_the_opener_turns_it_off() {
        let mut chip = Sim3003::new();
        chip.send(&dvsi_packet(0, &[PKT_PRODID])).unwrap();
        let mut buf = [0u8; 64];
        assert_eq!(chip.recv_some(&mut buf, Duration::ZERO).unwrap(), 0);
        // The open gets through and leaves parity off.
        let chip = open_sim(chip);
        assert_eq!(chip.prodid(), "AMBE3003F");
        assert_eq!(chip.serial(), "TESTSER3");
    }

    #[test]
    fn three_channels_init_and_round_trip_at_once_on_one_chip() {
        let chip = open_sim(Sim3003::new());
        let handles: Vec<_> = (0..CHANNELS)
            .map(|ch| {
                let t = chip.channel(ch).unwrap();
                std::thread::spawn(move || {
                    let (mut s, _w) = open_hw_stream_for_chip(
                        t,
                        VocoderMode::Dstar,
                        StreamChip::Ambe3003Channel,
                        ambe_thumbdv::StickFamily::Dvsi,
                    )
                    .unwrap();
                    let (frames, out) = round_trip(&mut s, 25);
                    (frames, out)
                })
            })
            .collect();
        let results: Vec<_> = handles.into_iter().map(|h| h.join().unwrap()).collect();
        // Same PCM, same firmware: every channel encodes it alike, and each
        // decodes back to the PCM it encoded.
        assert!(results.iter().all(|r| r.0 == results[0].0));
        for (_, out) in &results {
            for (i, p) in out.iter().enumerate() {
                assert_eq!(p, &pcm(i), "frame {i} decodes back");
            }
        }
    }

    // ---- astar's safety rules -------------------------------------------

    #[test]
    fn the_opener_refuses_untrusted_paths_and_opens_nothing() {
        let opened = std::cell::Cell::new(0);
        let try_open = |trust: &VocoderTrust, path: &str| {
            Ambe3003::open_trusted_with(trust, path, &candidates(), |_| {
                opened.set(opened.get() + 1);
                Ok(Box::new(Recording::new(Sim3003::new())))
            })
            .unwrap_err()
        };
        // The CAT cable: enumerated, FT-X, not trusted.
        assert!(matches!(
            try_open(&trust(), CAT),
            Ambe3003Error::Untrusted { .. }
        ));
        // A path nothing enumerates.
        assert!(matches!(
            try_open(&trust(), "/dev/cu.wchusbserialRADIO"),
            Ambe3003Error::Untrusted { .. }
        ));
        // A trusted stick that was enrolled as an AMBE-3000.
        assert!(matches!(
            try_open(&trust(), STICK30),
            Ambe3003Error::NotEnrolledAs3003 { .. }
        ));
        // The 33, trusted but not tagged: it is not driven as a 3003.
        assert!(matches!(
            try_open(&VocoderTrust::new(["TESTSER3"]), STICK33),
            Ambe3003Error::NotEnrolledAs3003 { .. }
        ));
        // Nothing trusted at all.
        assert!(matches!(
            try_open(&VocoderTrust::none(), STICK33),
            Ambe3003Error::Untrusted { .. }
        ));
        assert_eq!(opened.get(), 0, "no refused path is ever opened");
        // The real entry point with empty trust returns before enumerating.
        assert!(matches!(
            Ambe3003::open(&VocoderTrust::none(), STICK33),
            Err(Ambe3003Error::Untrusted { .. })
        ));
    }

    #[test]
    fn lines_go_low_before_the_first_write_and_flow_control_only_after_the_handshake() {
        assert_eq!(OPEN_FLOW_CONTROL, serialport::FlowControl::None);
        let port = Recording::new(Sim3003::new());
        let log = Arc::clone(&port.log);
        let chip = Ambe3003::open_trusted_with(&trust(), STICK33, &candidates(), move |_| {
            Ok(Box::new(port))
        })
        .unwrap();
        let ops = log.lock().unwrap().clone();
        let deassert = ops.iter().position(|o| *o == Op::Deassert);
        let first_send = ops.iter().position(|o| matches!(o, Op::Send(_)));
        let flow = ops.iter().position(|o| *o == Op::EnableFlow);
        assert_eq!(deassert, Some(0), "DTR/RTS low first: {ops:?}");
        assert!(first_send.is_some_and(|s| s > 0));
        let flow = flow.expect("flow control on after a 3003 handshake");
        // Every handshake write — the flush, reset, parity mode, PRODID and
        // VERSTRING — happened before RTS/CTS went on, and the reply that
        // confirmed the chip was read before it too.
        let sends_before = ops[..flow]
            .iter()
            .filter(|o| matches!(o, Op::Send(_)))
            .count();
        assert_eq!(sends_before, 5, "{ops:?}");
        assert!(matches!(ops[flow - 1], Op::Recv(_)), "{ops:?}");
        assert!(matches!(&ops[1], Op::Send(z) if z.iter().all(|&b| b == 0) && z.len() == 350));
        drop(chip);
    }

    #[test]
    fn no_code_path_sends_a_serial_break() {
        // A DVstick 33 resets on a break and then ignores its UART until it
        // is power-cycled. Scan every source file that can touch a vocoder
        // port for the calls that would send one.
        let sources = [
            ("ambe3003.rs", include_str!("ambe3003.rs")),
            ("ambe.rs", include_str!("ambe.rs")),
            ("vocoder_pool.rs", include_str!("vocoder_pool.rs")),
            ("vocoder_trust.rs", include_str!("vocoder_trust.rs")),
            ("ambe_sim.rs", include_str!("ambe_sim.rs")),
            (
                "vendor transport.rs",
                include_str!("../../../vendor/ambe-thumbdv/src/transport.rs"),
            ),
            (
                "vendor device.rs",
                include_str!("../../../vendor/ambe-thumbdv/src/device.rs"),
            ),
            (
                "vendor enrol.rs",
                include_str!("../../../vendor/ambe-thumbdv/src/enrol.rs"),
            ),
        ];
        // Built at run time so this test's own text never matches.
        let needles = [
            ["set", "_break"].concat(),
            ["send", "_break"].concat(),
            ["TIOC", "SBRK"].concat(),
            ["tc", "sendbreak"].concat(),
        ];
        for (name, text) in sources {
            for n in &needles {
                assert!(!text.contains(n.as_str()), "{name} contains {n}");
            }
        }
    }

    #[test]
    fn a_dead_port_fails_every_channel_with_broken_pipe_and_closes_it() {
        let port = Recording::new(Sim3003::new());
        let (log, fail) = (Arc::clone(&port.log), Arc::clone(&port.fail));
        let chip = Ambe3003::open_trusted_with(&trust(), STICK33, &candidates(), move |_| {
            Ok(Box::new(port))
        })
        .unwrap();
        let mut chans: Vec<_> = (0..CHANNELS).map(|n| chip.channel(n).unwrap()).collect();
        fail.store(true, Ordering::Release);
        let until = Instant::now() + Duration::from_secs(2);
        while !chip.is_dead() {
            assert!(Instant::now() < until, "the reader notices the failure");
            std::thread::sleep(Duration::from_millis(1));
        }
        let mut buf = [0u8; 16];
        for c in &mut chans {
            let e = c.recv_some(&mut buf, Duration::from_millis(5)).unwrap_err();
            assert_eq!(e.kind(), io::ErrorKind::BrokenPipe);
            let e = c.send(&dvsi_packet(0, &[0x0A, 0])).unwrap_err();
            assert_eq!(e.kind(), io::ErrorKind::BrokenPipe);
        }
        assert!(matches!(chip.channel(0), Err(Ambe3003Error::Dead { .. })));
        let until = Instant::now() + Duration::from_secs(2);
        while log.lock().unwrap().last() != Some(&Op::Close) {
            assert!(Instant::now() < until, "a dead chip's port is closed");
            std::thread::sleep(Duration::from_millis(1));
        }
    }

    #[test]
    fn a_channel_has_one_user_at_a_time() {
        let chip = open_sim(Sim3003::new());
        let a = chip.channel(1).unwrap();
        assert!(matches!(
            chip.channel(1),
            Err(Ambe3003Error::ChannelBusy { channel: 1, .. })
        ));
        assert!(chip.channel_in_use(1));
        drop(a);
        assert!(!chip.channel_in_use(1));
        assert!(chip.channel(1).is_ok());
        assert!(matches!(
            chip.channel(3),
            Err(Ambe3003Error::NoSuchChannel(3))
        ));
    }

    /// A chip whose replies reach the port `lag` after it sends them, the way
    /// a busy 3003's do: what lets a reply owed to a channel's previous user
    /// arrive after the next user has taken the channel.
    struct Lagged<T> {
        inner: T,
        lag: Duration,
        held: VecDeque<(Instant, Vec<u8>)>,
    }

    impl<T: Transport> Transport for Lagged<T> {
        fn send(&mut self, bytes: &[u8]) -> io::Result<()> {
            self.inner.send(bytes)
        }
        fn recv_some(&mut self, buf: &mut [u8], timeout: Duration) -> io::Result<usize> {
            let mut tmp = [0u8; 2048];
            loop {
                let n = self.inner.recv_some(&mut tmp, Duration::ZERO)?;
                if n == 0 {
                    break;
                }
                self.held.push_back((Instant::now(), tmp[..n].to_vec()));
            }
            match self.held.front() {
                Some((at, b)) if at.elapsed() >= self.lag && b.len() <= buf.len() => {
                    let (_, b) = self.held.pop_front().unwrap();
                    buf[..b.len()].copy_from_slice(&b);
                    Ok(b.len())
                }
                _ => {
                    std::thread::sleep(timeout.min(Duration::from_millis(1)));
                    Ok(0)
                }
            }
        }
    }

    impl<T: Transport> ChipPort for Lagged<T> {
        fn enable_hardware_flow_control(&mut self) -> io::Result<()> {
            Ok(())
        }
    }

    #[test]
    fn a_reply_owed_to_a_channels_last_user_never_reaches_the_next_ones_init() {
        let lagged = Lagged {
            inner: Sim3003::new(),
            lag: Duration::from_millis(60),
            held: VecDeque::new(),
        };
        let chip = Ambe3003::open_trusted_with(&trust(), STICK33, &candidates(), move |_| {
            Ok(Box::new(lagged))
        })
        .unwrap();
        // A stream that ends with an encode and a decode still on the chip:
        // the call hung up mid-frame.
        let (mut s, worker) = open_hw_stream_for_chip(
            chip.channel(0).unwrap(),
            VocoderMode::Dstar,
            StreamChip::Ambe3003Channel,
            ambe_thumbdv::StickFamily::Dvsi,
        )
        .unwrap();
        s.submit_encode(pcm(0));
        let frame = wait(|| s.poll_encoded());
        s.submit_encode(pcm(1));
        s.submit_decode(frame);
        drop(s);
        worker.join().unwrap();
        assert!(!chip.channel_in_use(0));
        // The next user's init runs while those two replies are still owed.
        let (mut s, _w) = open_hw_stream_for_chip(
            chip.channel(0).unwrap(),
            VocoderMode::Dstar,
            StreamChip::Ambe3003Channel,
            ambe_thumbdv::StickFamily::Dvsi,
        )
        .expect("a stale reply must not fail the next user's init");
        let (_, out) = round_trip(&mut s, 3);
        assert_eq!(out, vec![pcm(0), pcm(1), pcm(2)]);
    }

    #[test]
    fn dropping_the_chip_closes_its_port() {
        let port = Recording::new(Sim3003::new());
        let log = Arc::clone(&port.log);
        let chip = Ambe3003::open_trusted_with(&trust(), STICK33, &candidates(), move |_| {
            Ok(Box::new(port))
        })
        .unwrap();
        let ch = chip.channel(0).unwrap();
        drop(chip);
        assert_ne!(
            log.lock().unwrap().last(),
            Some(&Op::Close),
            "a channel holds it"
        );
        drop(ch);
        assert_eq!(log.lock().unwrap().last(), Some(&Op::Close));
    }

    // ---- Pacing ----------------------------------------------------------

    #[test]
    fn a_3003_channel_takes_one_in_flight_per_side_and_the_chip_stays_within_three_and_three() {
        let sim = Sim3003::new();
        let stats = sim.stats();
        let chip = open_sim(sim);
        let handles: Vec<_> = (0..CHANNELS)
            .map(|ch| {
                let t = chip.channel(ch).unwrap();
                std::thread::spawn(move || {
                    let (mut s, _w) = open_hw_stream_for_chip(
                        t,
                        VocoderMode::Dstar,
                        StreamChip::Ambe3003Channel,
                        ambe_thumbdv::StickFamily::Dvsi,
                    )
                    .unwrap();
                    assert_eq!(s.max_in_flight(), 1);
                    // A second submit while one is in flight is refused.
                    s.submit_encode(pcm(0));
                    s.submit_encode(pcm(1));
                    assert_eq!(s.in_flight_encoded(), 1);
                    let _ = wait(|| s.poll_encoded());
                    let (_frames, out) = round_trip(&mut s, 40);
                    assert_eq!(out.len(), 40);
                    let c = s.counters().unwrap();
                    assert_eq!(c.dropped_full, 1);
                    assert_eq!(c.encode_timeouts + c.decode_timeouts, 0);
                })
            })
            .collect();
        for h in handles {
            h.join().unwrap();
        }
        let s = stats.lock().unwrap().clone();
        assert!(s.peak_encodes_in_flight <= 3, "{s:?}");
        assert!(s.peak_decodes_in_flight <= 3, "{s:?}");
        for (e, d) in s.peak_per_channel {
            assert_eq!((e, d), (1, 1), "one of each per channel: {s:?}");
        }
        assert!(
            s.peak_encodes_in_flight >= 2 || s.peak_decodes_in_flight >= 2,
            "the three channels really ran at once: {s:?}"
        );
    }

    // ---- Enrolment probe -------------------------------------------------

    #[test]
    fn the_3003_probe_reads_prodid_and_leaves_the_chip_reset() {
        let sim = Sim3003::new();
        let stats = sim.stats();
        let mut port = Recording::new(sim);
        assert_eq!(probe_3003(&mut port).as_deref(), Some("AMBE3003F"));
        let s = stats.lock().unwrap().clone();
        assert_eq!(s.chip_resets, 2, "the probe's reset and the clean-up reset");
        // The clean-up reset is the last thing sent, framed with parity.
        let ops = port.log.lock().unwrap().clone();
        let last_send = ops.iter().rev().find_map(|o| match o {
            Op::Send(b) => Some(b.clone()),
            _ => None,
        });
        assert_eq!(last_send, Some(parity_packet(0, &[PKT_RESET])));
    }

    #[test]
    fn the_3003_probe_of_a_silent_port_is_none() {
        struct Silent;
        impl Transport for Silent {
            fn send(&mut self, _: &[u8]) -> io::Result<()> {
                Ok(())
            }
            fn recv_some(&mut self, _: &mut [u8], t: Duration) -> io::Result<usize> {
                std::thread::sleep(t.min(Duration::from_millis(1)));
                Ok(0)
            }
        }
        assert_eq!(probe_3003(&mut Silent), None);
    }
}
