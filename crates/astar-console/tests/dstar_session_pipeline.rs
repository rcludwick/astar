// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.
//! Hardware-FREE coverage of `DstarSession`'s decode-path policy (iax-b3e7
//! M0 spec §2): the priming cushion, the raw-frame queue that absorbs
//! network bursts, the end-of-stream drain, the talker-change discard, the
//! abandoned-stream guard, and the bound on every one of those flushes.
//!
//! D-Star is hardware-only since M0, so `DstarSession::connect` opens a real
//! `ThumbDV`. That made every functional D-Star test in this repo require a
//! dongle — against spec §5's "normal CI and other machines must stay green
//! with no dongle attached", and it left the run loop's own logic (which has
//! nothing to do with the chip) untestable anywhere. `connect_with_stream`
//! is the seam that fixes it: the session takes an injected
//! [`AmbeStream`], so everything below runs against an in-process
//! [`FakeVocoder`] on any machine, deterministically, with no serial port
//! opened and nothing that could key a transmitter.
//!
//! Packets reach the session the same way the hardware tests deliver them —
//! through a REAL `astar_dstar::Reflector` on 127.0.0.1, with a second
//! raw UDP socket standing in for the talker.
#![cfg(feature = "dstar")]

use std::collections::VecDeque;
use std::net::{SocketAddr, UdpSocket};
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Mutex};
use std::thread;
use std::time::{Duration, Instant};

use astar_audio::{
    AudioBackend, AudioError, AudioRouter, CallAudio, DeviceId, DeviceInfo, Direction, InputSink,
    MicId, OutputId, OutputSource, StreamConfig, StreamHandle,
};
use astar_codec::ambe::{AMBE_STREAM_MAX_IN_FLIGHT, AmbeBackend, AmbeStream};
use astar_console::{DstarConfig, DstarSession};
use astar_dstar::{DsvtPacket, LinkState, NULL_AMBE, Reflector, RfHeader};
use astar_record::frames::{CaptureMode, Dir, FrameEvent, Seq};
use astar_record::tap::{FRAME_TAP_CAPACITY, tap_channel};

// ---- the injected vocoder ---------------------------------------------------

/// What a test wants to know about the vocoder afterwards. Shared with the
/// run-loop thread, which owns the [`FakeVocoder`] itself.
#[derive(Default)]
struct VocoderStats {
    /// Frames the session actually got into the pipeline.
    submitted: usize,
    /// Frames the session offered while the pipeline was already at
    /// [`AMBE_STREAM_MAX_IN_FLIGHT`] — i.e. 20 ms of audio thrown away.
    dropped: usize,
    /// Frames handed back out through `poll_decoded`.
    polled: usize,
    /// Mic frames the session got into the ENCODE pipeline (iax-2f6b).
    encode_submitted: usize,
    /// Mic frames offered to a full encode pipeline — 20 ms of the
    /// operator's own transmitted audio thrown away each.
    encode_dropped: usize,
    /// Every PCM frame the encoder accepted, in order — what a recording's
    /// `Pcm{Tx}` events must reproduce.
    encode_inputs: Vec<[i16; 160]>,
    /// Whether the thread that last polled for decoded audio (the session's
    /// run-loop) had audio priority.
    audio_priority: Option<bool>,
}

/// An in-process stand-in for the pipelined `ThumbDV` worker: same bounded
/// in-flight contract, same "answers take a while" behaviour, no device.
///
/// `never_answers` models the failure this design has to survive — a worker
/// that is gone or wedged with frames outstanding, which is what turns an
/// unbounded drain loop into a hung run loop and a deadlocked `disconnect()`.
struct FakeVocoder {
    latency: Duration,
    never_answers: bool,
    /// Encode-direction-only wedge (iax-2f6b): `poll_encoded` never returns,
    /// modelling a `ThumbDV` worker that is gone/wedged mid-transmission —
    /// the TX-side twin of `never_answers`. Independent of `never_answers`
    /// so a test can wedge encode without also silencing decode.
    never_answers_encode: bool,
    /// Per-frame encode cost. Zero by default (most tests don't care), set
    /// to something like the real chip's measured ~15.9 ms by the sustained
    /// transmit test — an encoder that answers instantly hides every
    /// pipelining and cadence bug there is.
    encode_latency: Duration,
    /// Test-controlled encode STALL (iax-2f6b review): while set,
    /// `submit_encode` keeps accepting frames and `in_flight_encoded()` keeps
    /// growing — a chip that went quiet mid-transmission — but `poll_encoded`
    /// returns nothing, so an unkey hits `FLUSH_DEADLINE` with frames still
    /// owed. Clearing it releases them, which is how a test recreates "the
    /// previous over's encoded audio arrives after its flush gave up".
    stall_encode: Arc<AtomicBool>,
    /// Test-controlled decode STALL: while set, `submit_decode` keeps
    /// accepting frames but `poll_decoded` returns nothing, so a flush hits
    /// `FLUSH_DEADLINE` with frames still owed. Clearing it releases them.
    stall_decode: Arc<AtomicBool>,
    queue: VecDeque<(Instant, [i16; 160])>,
    stats: Arc<Mutex<VocoderStats>>,
    /// Encode-side stand-in (iax-2f6b `AmbeStream::submit_encode`/
    /// `poll_encoded`): maps a PCM frame's first sample to a 2-byte "AMBE"
    /// payload, the exact inverse of `submit_decode`'s mapping — so a PCM
    /// level pushed in as TX audio round-trips back to the same level once
    /// decoded, letting TX tests reuse the same `contains_level`/`Recorder`
    /// helpers the RX tests already use.
    encode_queue: VecDeque<(Instant, [u8; 9])>,
}

impl FakeVocoder {
    fn new(latency: Duration, stats: &Arc<Mutex<VocoderStats>>) -> Self {
        FakeVocoder {
            latency,
            never_answers: false,
            never_answers_encode: false,
            encode_latency: Duration::ZERO,
            stall_encode: Arc::new(AtomicBool::new(false)),
            stall_decode: Arc::new(AtomicBool::new(false)),
            queue: VecDeque::new(),
            stats: Arc::clone(stats),
            encode_queue: VecDeque::new(),
        }
    }

    /// [`FakeVocoder::new`] with a realistic per-frame encode cost.
    fn with_encode_latency(
        latency: Duration,
        encode_latency: Duration,
        stats: &Arc<Mutex<VocoderStats>>,
    ) -> Self {
        FakeVocoder {
            encode_latency,
            ..FakeVocoder::new(latency, stats)
        }
    }

    /// [`FakeVocoder::new`] sharing a caller-held stall flag — see
    /// `stall_encode`.
    fn stallable(stall: &Arc<AtomicBool>, stats: &Arc<Mutex<VocoderStats>>) -> Self {
        FakeVocoder {
            stall_encode: Arc::clone(stall),
            ..FakeVocoder::new(Duration::from_millis(2), stats)
        }
    }

    fn wedged(stats: &Arc<Mutex<VocoderStats>>) -> Self {
        FakeVocoder {
            never_answers: true,
            ..FakeVocoder::new(Duration::ZERO, stats)
        }
    }

    /// Encode-side wedge (iax-2f6b): `submit_encode` still accepts frames
    /// (so `in_flight_encoded()` grows, exactly like a real worker that
    /// stopped answering mid-stream), but `poll_encoded` never returns
    /// anything — proving a TX unkey still terminates the DSVT stream (with
    /// a bare all-zero-AMBE EOT frame) rather than hanging.
    fn wedged_encode(stats: &Arc<Mutex<VocoderStats>>) -> Self {
        FakeVocoder {
            never_answers_encode: true,
            ..FakeVocoder::new(Duration::ZERO, stats)
        }
    }
}

impl AmbeStream for FakeVocoder {
    fn submit_decode(&mut self, frame: astar_codec::ambe::ChannelFrame) {
        let mut stats = self.stats.lock().unwrap();
        if self.queue.len() >= AMBE_STREAM_MAX_IN_FLIGHT {
            stats.dropped += 1;
            return;
        }
        stats.submitted += 1;
        // The frame's payload carries the PCM level the test wants back, so
        // decoded audio can be attributed to the exact frame that produced
        // it (see `voice_frame`).
        let bytes = frame.as_slice();
        let value = i16::from_be_bytes([bytes[0], bytes[1]]);
        self.queue
            .push_back((Instant::now() + self.latency, [value; 160]));
    }

    fn poll_decoded(&mut self) -> Option<[i16; 160]> {
        self.stats.lock().unwrap().audio_priority =
            Some(astar_record::priority::runs_at_audio_priority());
        if self.never_answers || self.stall_decode.load(Ordering::Relaxed) {
            return None;
        }
        if self
            .queue
            .front()
            .is_none_or(|(due, _)| Instant::now() < *due)
        {
            return None;
        }
        let (_, pcm) = self.queue.pop_front().expect("checked above");
        self.stats.lock().unwrap().polled += 1;
        Some(pcm)
    }

    fn in_flight(&self) -> usize {
        self.queue.len()
    }

    fn submit_encode(&mut self, pcm: [i16; 160]) {
        if self.encode_queue.len() >= AMBE_STREAM_MAX_IN_FLIGHT {
            self.stats.lock().unwrap().encode_dropped += 1;
            return;
        }
        {
            let mut stats = self.stats.lock().unwrap();
            stats.encode_submitted += 1;
            stats.encode_inputs.push(pcm);
        }
        let b = pcm[0].to_be_bytes();
        self.encode_queue.push_back((
            Instant::now() + self.encode_latency,
            [b[0], b[1], 0, 0, 0, 0, 0, 0, 0],
        ));
    }

    fn poll_encoded(&mut self) -> Option<astar_codec::ambe::ChannelFrame> {
        if self.never_answers || self.never_answers_encode {
            return None;
        }
        if self.stall_encode.load(Ordering::Relaxed) {
            return None;
        }
        if self
            .encode_queue
            .front()
            .is_none_or(|(due, _)| Instant::now() < *due)
        {
            return None;
        }
        let (_, frame) = self.encode_queue.pop_front().expect("checked above");
        Some(astar_codec::ambe::ChannelFrame::Dstar(frame))
    }

    fn in_flight_encoded(&self) -> usize {
        self.encode_queue.len()
    }
}

// ---- a push+pull test backend (mic sink in, output tap out) ---------------
//
// iax-2f6b: D-Star now opens a real mic lane on connect (TX), so every test
// backend needs a working `open_input` — mirrors `m17_session.rs`'s
// `PushBackend`. Renamed from `PullBackend`: this file's TX tests need to
// push mic PCM in, not just pull decoded PCM out.

struct NullHandle;
impl StreamHandle for NullHandle {
    fn stop(self: Box<Self>) {}
    fn pause(&self) -> Result<(), AudioError> {
        Ok(())
    }
    fn resume(&self) -> Result<(), AudioError> {
        Ok(())
    }
}

fn dev(dir: Direction, tag: &str) -> DeviceInfo {
    DeviceInfo {
        id: DeviceId::new(tag.to_string()),
        name: tag.to_string(),
        direction: dir,
        channels: 1,
        native_sample_rates: vec![8_000],
    }
}

type OutputTap = Arc<Mutex<Option<Box<dyn OutputSource>>>>;
/// Stashes the router's real `MicLane` (handed to `open_input` as a boxed
/// `InputSink`) so a test can push mic PCM directly by calling
/// `sink.write(...)`, exactly as a real cpal capture callback would.
type MicSink = Arc<Mutex<Option<Box<dyn InputSink>>>>;

struct PushPullBackend {
    mic_sink: MicSink,
    output_tap: OutputTap,
}

impl AudioBackend for PushPullBackend {
    fn devices(&self) -> Result<Vec<DeviceInfo>, AudioError> {
        Ok(vec![
            dev(Direction::Input, "dstar-in"),
            dev(Direction::Output, "dstar-out"),
        ])
    }
    fn default_input(&self) -> Option<DeviceInfo> {
        Some(dev(Direction::Input, "dstar-in"))
    }
    fn default_output(&self) -> Option<DeviceInfo> {
        Some(dev(Direction::Output, "dstar-out"))
    }
    fn open_input(
        &self,
        _device: &DeviceInfo,
        _config: StreamConfig,
        sink: Box<dyn InputSink>,
        _overruns: Arc<AtomicU64>,
    ) -> Result<Box<dyn StreamHandle>, AudioError> {
        *self.mic_sink.lock().unwrap() = Some(sink);
        Ok(Box::new(NullHandle))
    }
    fn open_output(
        &self,
        _device: &DeviceInfo,
        _config: StreamConfig,
        source: Box<dyn OutputSource>,
    ) -> Result<Box<dyn StreamHandle>, AudioError> {
        *self.output_tap.lock().unwrap() = Some(source);
        Ok(Box::new(NullHandle))
    }
}

/// Build the ONE audio lane a [`DstarSession`] is now handed. The session no
/// longer owns a router, a mic or a bus — `ConsoleSession`'s `VoiceRoute`
/// does that in production, and this file owns it here — so a test that wants
/// to transmit keys the returned `MicId`'s gate itself, exactly as
/// `ConsoleSession::set_ptt` does.
///
/// Returns the router (which MUST be kept alive: it owns the streams), the
/// session's channel ends, and the mic whose gate is the PTT.
fn route(backend: Box<dyn AudioBackend>) -> (AudioRouter, CallAudio, MicId) {
    let mic = MicId::new(
        backend
            .default_input()
            .expect("the test backend has an input")
            .id
            .as_str(),
    );
    let out = OutputId::new(
        backend
            .default_output()
            .expect("the test backend has an output")
            .id
            .as_str(),
    );
    let mut router = AudioRouter::new(backend);
    let (audio, mic_tx, _mix) = router
        .open_monitor_call(&out, StreamConfig::default())
        .expect("bus");
    router
        .open_mic_lane(
            &mic,
            mic_tx,
            Arc::clone(&audio.preroll_lead),
            StreamConfig::default(),
        )
        .expect("mic");
    (router, audio, mic)
}

/// Push a constant-level PCM "tone" straight into the stashed mic sink (the
/// router's real `MicLane`), exactly as a single cpal capture callback
/// would. A CONSTANT level (not a sine tone) is deliberate: `FakeVocoder`'s
/// encode mapping keys off a frame's first sample, so a constant level
/// round-trips through encode-then-decode to the exact same
/// `contains_level`/`expected_sample` value the RX tests already assert
/// against — no separate "tone survived" analysis needed for a fake codec
/// whose mapping is exact by construction (see the module doc's roundtrip
/// note on `FakeVocoder::encode_queue`).
fn push_mic_level(mic_sink: &MicSink, level: i16, ms: u32) {
    let n = (8_000 * ms / 1_000) as usize;
    let sample = f32::from(level) / 32_768.0;
    let buf = vec![sample; n];
    if let Some(sink) = mic_sink.lock().unwrap().as_mut() {
        sink.write(&buf, 0.0);
    }
}

/// Pulls `n` samples from the stashed tap. The mixer converts each `i16`
/// sample to `f32` as `s / 32768.0` (see `astar_audio::mixer::read`), so
/// a frame submitted with level `V` comes back as a run of `V / 32768.0`.
fn pull_samples(output_tap: &OutputTap, n: usize) -> Vec<f32> {
    let mut buf = vec![0.0f32; n];
    let mut guard = output_tap.lock().unwrap();
    let Some(source) = guard.as_mut() else {
        return Vec::new();
    };
    source.read(&mut buf);
    buf
}

/// The PCM level a `voice_frame(.., level, ..)` frame decodes to, as it
/// appears on the output bus.
fn expected_sample(level: i16) -> f32 {
    f32::from(level) / 32768.0
}

/// `true` when `samples` contains anything at `level`'s amplitude.
fn contains_level(samples: &[f32], level: i16) -> bool {
    let want = expected_sample(level);
    samples.iter().any(|s| (s - want).abs() < 1e-4)
}

/// Accumulates everything the output bus ever produced.
///
/// Reading the tap CONSUMES the mixer's residual, so a bare
/// "poll until the audio shows up" helper destroys the very samples a later
/// assertion needs to inspect. Every pull goes through here instead, and
/// assertions run against the accumulated history.
struct Recorder {
    tap: OutputTap,
    samples: Vec<f32>,
}

impl Recorder {
    fn new(tap: &OutputTap) -> Recorder {
        Recorder {
            tap: Arc::clone(tap),
            samples: Vec::new(),
        }
    }

    /// Pull whatever is available and keep the non-silent part of it.
    fn drain(&mut self) {
        let pulled = pull_samples(&self.tap, 8_000);
        self.samples.extend(pulled.iter().filter(|s| **s != 0.0));
    }

    /// Drain repeatedly until `level` shows up or `timeout_ms` elapses.
    fn wait_for_level(&mut self, level: i16, timeout_ms: u64) -> bool {
        let deadline = Instant::now() + Duration::from_millis(timeout_ms);
        loop {
            self.drain();
            if contains_level(&self.samples, level) {
                return true;
            }
            if Instant::now() >= deadline {
                return false;
            }
            thread::sleep(Duration::from_millis(5));
        }
    }

    fn has(&self, level: i16) -> bool {
        contains_level(&self.samples, level)
    }

    fn forget(&mut self) {
        self.samples.clear();
    }
}

// ---- reflector plumbing -----------------------------------------------------

/// The read timeout every [`Talker`] socket carries by default.
const RECV_TIMEOUT: Duration = Duration::from_millis(500);

/// The mic PCM level [`FakeVocoder`] encoded into a transmitted frame's AMBE
/// payload — how a TX test recovers the injected audio level from the bytes
/// that actually reached the wire. Compared with a small tolerance by the
/// callers: the router's `f32` mic path round-trips `9_000` back as `8_999`.
fn decoded_tx_level(ambe: &[u8; 9]) -> i16 {
    i16::from_be_bytes([ambe[0], ambe[1]])
}

/// Parses `bytes` as a DSVT voice frame, panicking with context otherwise.
fn as_voice(bytes: &[u8]) -> (u16, u8, bool, [u8; 9]) {
    let pkt = DsvtPacket::parse(bytes).expect("every TX packet must be a valid DsvtPacket");
    match pkt {
        DsvtPacket::Voice {
            stream_id,
            seq,
            end,
            ambe,
            ..
        } => (stream_id, seq, end, ambe),
        other @ DsvtPacket::Header { .. } => panic!("expected a voice frame, got {other:?}"),
    }
}

fn wait_until(mut pred: impl FnMut() -> bool, timeout_ms: u64) -> bool {
    let deadline = Instant::now() + Duration::from_millis(timeout_ms);
    while Instant::now() < deadline {
        if pred() {
            return true;
        }
        thread::sleep(Duration::from_millis(5));
    }
    pred()
}

fn callsign8(cs: &str) -> [u8; 8] {
    let mut buf = [b' '; 8];
    buf[..cs.len()].copy_from_slice(cs.as_bytes());
    buf
}

fn connect_bytes(callsign: &str, dest_module: u8) -> Vec<u8> {
    let mut buf = Vec::with_capacity(11);
    buf.extend_from_slice(&callsign8(callsign));
    buf.push(b' ');
    buf.push(dest_module);
    buf.push(0x00);
    buf
}

fn talker_header(my_callsign: &str) -> RfHeader {
    let mut my = [b' '; 8];
    my[..my_callsign.len()].copy_from_slice(my_callsign.as_bytes());
    RfHeader {
        flags: [0x00, 0x00, 0x00],
        rpt2: *b"XRF757 G",
        rpt1: *b"XRF757 A",
        ur: *b"CQCQCQ  ",
        my,
        suffix: *b"    ",
    }
}

/// A voice frame whose AMBE payload encodes `level` — the PCM amplitude
/// [`FakeVocoder`] will decode it to, so decoded audio is attributable to
/// the frame (and therefore to the talker) that produced it.
fn voice_frame(stream_id: u16, seq: u8, level: i16, end: bool) -> DsvtPacket {
    let mut ambe = [0u8; 9];
    ambe[..2].copy_from_slice(&level.to_be_bytes());
    DsvtPacket::Voice {
        stream_id,
        seq,
        end,
        ambe,
        slow_data: [0x00, 0x00, 0x00],
    }
}

/// A linked raw-socket "talker": the reflector relays whatever it sends to
/// every OTHER client on the module, which is how the session under test
/// receives a stream.
struct Talker {
    sock: UdpSocket,
    addr: SocketAddr,
}

impl Talker {
    fn link(reflector: SocketAddr, callsign: &str, module: u8) -> Talker {
        let sock = UdpSocket::bind("127.0.0.1:0").expect("bind raw talker");
        sock.set_read_timeout(Some(RECV_TIMEOUT))
            .expect("set read timeout");
        sock.send_to(&connect_bytes(callsign, module), reflector)
            .expect("send link request");
        let mut buf = [0u8; 128];
        let (n, _) = sock.recv_from(&mut buf).expect("link ACK");
        assert!(buf[..n].ends_with(b"ACK\0"), "talker must link");
        Talker {
            sock,
            addr: reflector,
        }
    }

    fn send(&self, pkt: &DsvtPacket) {
        self.sock.send_to(&pkt.encode(), self.addr).expect("send");
    }

    fn header(&self, stream_id: u16, callsign: &str) {
        self.send(&DsvtPacket::Header {
            stream_id,
            header: talker_header(callsign),
        });
    }

    /// Blocks (bounded by the 500 ms read timeout set at `link()`) for the
    /// next packet the reflector relays to this socket — used as a "wire
    /// listener" in the TX tests: a `Talker` linked on the same module
    /// receives real-time relayed copies of whatever the [`DstarSession`]
    /// under test itself sends, which is the most direct way to assert on
    /// exactly what a TX-capable session put on the wire.
    fn recv_packet(&self) -> Vec<u8> {
        let mut buf = [0u8; 128];
        let (n, _) = self.sock.recv_from(&mut buf).expect("expected a packet");
        buf[..n].to_vec()
    }

    /// Collects every packet that arrives within `quiet_ms` of the previous
    /// one (or of the call, for the first), i.e. drains until the wire has
    /// been silent for `quiet_ms`. Used once a TX transmission is known to
    /// have finished, to gather the whole sequence of frames it emitted for
    /// bulk assertions (ordering, EOT placement) rather than counting exact
    /// arrivals one at a time.
    fn drain_quiet(&self, quiet_ms: u64) -> Vec<Vec<u8>> {
        self.sock
            .set_read_timeout(Some(Duration::from_millis(quiet_ms)))
            .expect("set read timeout");
        let mut out = Vec::new();
        let mut buf = [0u8; 128];
        while let Ok((n, _)) = self.sock.recv_from(&mut buf) {
            out.push(buf[..n].to_vec());
        }
        // Restore what `link()` established: leaving `quiet_ms` in place
        // would silently shorten a later `recv_packet()` on this socket into
        // a confusing "expected a packet" panic.
        self.sock
            .set_read_timeout(Some(RECV_TIMEOUT))
            .expect("restore read timeout");
        out
    }

    /// Like [`Talker::drain_quiet`], but timestamps each arrival — the TX
    /// cadence tests assert on inter-packet gaps, not just contents.
    fn drain_quiet_timed(&self, quiet_ms: u64) -> Vec<(Instant, Vec<u8>)> {
        self.sock
            .set_read_timeout(Some(Duration::from_millis(quiet_ms)))
            .expect("set read timeout");
        let mut out = Vec::new();
        let mut buf = [0u8; 128];
        while let Ok((n, _)) = self.sock.recv_from(&mut buf) {
            out.push((Instant::now(), buf[..n].to_vec()));
        }
        self.sock
            .set_read_timeout(Some(RECV_TIMEOUT))
            .expect("restore read timeout");
        out
    }
}

struct Fixture {
    session: Option<DstarSession>,
    reflector_addr: SocketAddr,
    mic_sink: MicSink,
    output_tap: OutputTap,
    stats: Arc<Mutex<VocoderStats>>,
    /// The lane the session rides. Kept alive for the fixture's lifetime —
    /// it owns the streams — and it is what [`Fixture::key`] gates.
    router: AudioRouter,
    mic: MicId,
    /// `None` when the session is pointed at a hand-rolled stand-in
    /// reflector (see `FakeReflector`) rather than the real loopback one.
    _reflector: Option<astar_dstar::ReflectorHandle>,
}

impl Fixture {
    fn start(vocoder: impl FnOnce(&Arc<Mutex<VocoderStats>>) -> FakeVocoder) -> Fixture {
        Fixture::start_named(None, vocoder)
    }

    /// [`Fixture::start`] with an explicit `DstarConfig::reflector_callsign`
    /// — the bare-IP case, where the session has no hostname to derive the
    /// destination reflector's callsign from.
    fn start_named(
        reflector_callsign: Option<&str>,
        vocoder: impl FnOnce(&Arc<Mutex<VocoderStats>>) -> FakeVocoder,
    ) -> Fixture {
        let reflector =
            Reflector::bind_parrot("127.0.0.1:0".parse().unwrap()).expect("bind reflector");
        let reflector_addr = reflector.local_addr();
        let handle = reflector.run();
        Fixture::connect(reflector_addr, Some(handle), reflector_callsign, vocoder)
    }

    /// [`Fixture::start`] against an already-running reflector stand-in — for
    /// the link-failure tests, which need to control when the link drops
    /// (the real loopback reflector never drops anyone).
    fn start_against(
        addr: SocketAddr,
        vocoder: impl FnOnce(&Arc<Mutex<VocoderStats>>) -> FakeVocoder,
    ) -> Fixture {
        Fixture::connect(addr, None, None, vocoder)
    }

    fn connect(
        reflector_addr: SocketAddr,
        handle: Option<astar_dstar::ReflectorHandle>,
        reflector_callsign: Option<&str>,
        vocoder: impl FnOnce(&Arc<Mutex<VocoderStats>>) -> FakeVocoder,
    ) -> Fixture {
        let stats = Arc::new(Mutex::new(VocoderStats::default()));
        let mic_sink: MicSink = Arc::new(Mutex::new(None));
        let output_tap: OutputTap = Arc::new(Mutex::new(None));
        let cfg = DstarConfig {
            host: reflector_addr.ip().to_string(),
            port: reflector_addr.port(),
            module: b'A',
            callsign: "N0CALL".into(),
            reflector_callsign: reflector_callsign.map(str::to_string),
        };
        let (router, audio, mic) = route(Box::new(PushPullBackend {
            mic_sink: Arc::clone(&mic_sink),
            output_tap: Arc::clone(&output_tap),
        }));
        let session = DstarSession::connect_with_stream(
            cfg,
            audio,
            Box::new(vocoder(&stats)),
            AmbeBackend::Hardware,
        )
        .expect("connect with an injected vocoder must not need hardware");

        let f = Fixture {
            session: Some(session),
            reflector_addr,
            mic_sink,
            output_tap,
            stats,
            router,
            mic,
            _reflector: handle,
        };
        assert!(
            wait_until(|| f.session().state().link == LinkState::Linked, 2_000),
            "session must link to the local reflector"
        );
        f
    }

    fn session(&self) -> &DstarSession {
        self.session.as_ref().expect("session is live")
    }

    /// Mutable access for [`DstarSession::set_ptt`] (iax-2f6b).
    fn session_mut(&mut self) -> &mut DstarSession {
        self.session.as_mut().expect("session is live")
    }

    /// Key or unkey the way `ConsoleSession::set_ptt` does: the lane's gate
    /// FIRST in BOTH directions, then the session's protocol edge. On
    /// key-down that is what puts the pre-roll and the speech onset into
    /// `tx_frames` before the run loop ever sees the edge; on key-up it is
    /// what stops the lane capturing before the session drains its tail.
    fn key(&mut self, on: bool) {
        self.router.set_gate(&self.mic, on);
        self.session_mut().set_ptt(on);
    }

    /// Arm the lane's VOX look-back ring. `ConsoleSession` pushes this from
    /// the operator's `vox_preroll_ms` preference when it opens the route;
    /// a lane built by [`route`] starts with it disabled.
    fn set_preroll_ms(&self, ms: u32) {
        self.router.set_mic_preroll_ms(&self.mic, ms);
    }

    /// Takes the session out and disconnects it directly, bypassing
    /// `Fixture`'s own `Drop` — for tests that need to prove something about
    /// `disconnect()` itself (e.g. that it never hangs, or that it flushes a
    /// keyed transmission) rather than relying on teardown-at-end-of-test.
    fn take_session(&mut self) -> DstarSession {
        self.session.take().expect("session is live")
    }

    fn talker(&self, callsign: &str) -> Talker {
        Talker::link(self.reflector_addr, callsign, b'A')
    }

    fn stats(&self) -> (usize, usize, usize) {
        let s = self.stats.lock().unwrap();
        (s.submitted, s.dropped, s.polled)
    }

    /// `(encode_submitted, encode_dropped)` — the TX-side twin of
    /// [`Fixture::stats`].
    fn encode_stats(&self) -> (usize, usize) {
        let s = self.stats.lock().unwrap();
        (s.encode_submitted, s.encode_dropped)
    }
}

impl Drop for Fixture {
    fn drop(&mut self) {
        if let Some(s) = self.session.take() {
            s.disconnect();
        }
    }
}

// ---- the tests --------------------------------------------------------------

/// Spec §2, and the reason the raw-frame queue exists: `handle_dsvt` used to
/// do exactly one `submit_decode` and one `poll_decoded` per arriving packet,
/// so a burst that outran the vocoder's [`AMBE_STREAM_MAX_IN_FLIGHT`] bound
/// silently discarded every frame past it. UDP delivers 2-3 frames back to
/// back routinely — that is the ordinary case jitter buffers exist for, and
/// the mixer's jitter buffer sits downstream of the vocoder where it cannot
/// help. Ten frames arriving at once must decode to ten frames of audio.
#[test]
fn a_burst_of_arrivals_loses_no_frames() {
    const FRAMES: u8 = 10;
    const LEVEL: i16 = 12_000;

    // 15 ms per frame: slower than the burst arrives, which is the whole
    // point (the real chip needs ~7.45 ms and the burst lands in ~1 ms).
    let f = Fixture::start(|s| FakeVocoder::new(Duration::from_millis(15), s));
    let talker = f.talker("AJ7HR");

    talker.header(0x4242, "AJ7HR");
    for seq in 0..FRAMES {
        talker.send(&voice_frame(0x4242, seq, LEVEL, seq == FRAMES - 1));
    }

    assert!(
        wait_until(|| f.stats().2 >= usize::from(FRAMES), 4_000),
        "only {:?} of {FRAMES} frames made it through the vocoder",
        f.stats()
    );
    let (submitted, dropped, _) = f.stats();
    assert_eq!(
        dropped, 0,
        "a back-to-back burst must be absorbed by the session's frame queue, not thrown at the \
         vocoder's in-flight bound and dropped"
    );
    assert_eq!(
        submitted,
        usize::from(FRAMES),
        "every frame must be decoded"
    );
}

/// Spec §2's end-of-stream drain, hardware-free: a transmission SHORTER than
/// the 3-frame priming cushion never reaches a normal in-band poll, so
/// without the drain on `end` its audio never reaches the speaker at all.
#[test]
fn a_stream_shorter_than_the_priming_window_is_still_drained() {
    const LEVEL: i16 = 9_000;

    let f = Fixture::start(|s| FakeVocoder::new(Duration::from_millis(10), s));
    let mut rec = Recorder::new(&f.output_tap);
    let talker = f.talker("AJ7HR");

    talker.header(0x1313, "AJ7HR");
    talker.send(&voice_frame(0x1313, 0, LEVEL, false));
    talker.send(&voice_frame(0x1313, 1, LEVEL, true));

    assert!(
        rec.wait_for_level(LEVEL, 2_000),
        "a 2-frame stream must still be drained at `end`, not clipped entirely"
    );
}

/// Findings 3/6/11: a new `Header` with no preceding end-of-stream.
///
/// D-Star streams routinely end without their `end`-flagged frame (last
/// frame lost, talker's link drops, reflector switches talkers). Talker A's
/// residue was left sitting in the vocoder, and because `poll_decoded` is
/// FIFO the next talker's first polls returned **A's audio** — played out
/// while the snapshot reported talker B.
///
/// A deliberately transmits FEWER frames than the priming cushion, so none
/// of A's audio can legitimately have been emitted before B keys up: any
/// sample at A's level in the output after B's header is misattributed
/// cross-talker audio.
#[test]
fn a_new_header_never_replays_the_previous_talkers_audio() {
    const A_LEVEL: i16 = 15_000;
    const B_LEVEL: i16 = 4_000;

    let f = Fixture::start(|s| FakeVocoder::new(Duration::from_millis(10), s));
    let mut rec = Recorder::new(&f.output_tap);
    let talker = f.talker("AJ7HR");

    // Talker A: header + 2 frames, then the stream is simply abandoned (its
    // `end` frame was lost). 2 < AMBE_STREAM_PRIME_FRAMES, so nothing of A's
    // has been polled out yet.
    talker.header(0x0A0A, "AJ7HR");
    talker.send(&voice_frame(0x0A0A, 0, A_LEVEL, false));
    talker.send(&voice_frame(0x0A0A, 1, A_LEVEL, false));
    assert!(
        wait_until(|| f.stats().0 >= 2, 2_000),
        "A's frames must reach the vocoder before B keys up, or this proves nothing"
    );
    rec.drain();
    assert!(
        !rec.has(A_LEVEL),
        "A transmitted fewer frames than the priming cushion: none of its audio should have \
         been emitted yet"
    );
    // Everything from here on is post-header output.
    rec.forget();

    // Talker B keys up. No `end` was ever seen for A.
    talker.header(0x0B0B, "W1AW");
    for seq in 0..5u8 {
        talker.send(&voice_frame(0x0B0B, seq, B_LEVEL, seq == 4));
    }

    assert!(
        rec.wait_for_level(B_LEVEL, 3_000),
        "B's own audio must be decoded and played"
    );
    // Give the tail of B's transmission time to land too, so the check below
    // sees the whole post-header output, not just up to B's first frame.
    let settle = Instant::now() + Duration::from_millis(300);
    while Instant::now() < settle {
        rec.drain();
        thread::sleep(Duration::from_millis(5));
    }
    assert!(
        !rec.has(A_LEVEL),
        "the previous talker's residue was played out under the new talker's callsign"
    );
    assert_eq!(
        f.session().state().talker.as_deref(),
        Some("W1AW"),
        "the snapshot must report the new talker"
    );
    // The one-name `talker` slot only ever holds the newest; the history
    // keeps A too, which is the whole point of it.
    //
    // B's last frame was `end`-flagged, which refreshes B's row so `age_ms`
    // counts from the end of the over. That is a move-to-front: B must
    // appear exactly once.
    let heard: Vec<_> = f
        .session()
        .heard()
        .into_iter()
        .map(|e| (e.network, e.callsign))
        .collect();
    assert_eq!(
        heard.iter().filter(|(_, c)| c == "W1AW").count(),
        1,
        "the end-of-over refresh must not duplicate the talker: {heard:?}"
    );
    assert_eq!(
        heard,
        [
            ("dstar", "W1AW".to_string()),
            ("dstar", "AJ7HR".to_string())
        ],
        "the history keeps the first talker after the second replaces the line"
    );
}

/// The abandoned-stream guard: a tracked stream that simply goes quiet (no
/// `end`, no successor `Header`) must not hold frames in the vocoder
/// indefinitely. Without the idle timeout, `current_stream` stays `Some` and
/// those frames sit there until the next header — possibly forever.
#[test]
fn an_abandoned_stream_is_flushed_by_the_idle_timeout() {
    const LEVEL: i16 = 11_000;

    let f = Fixture::start(|s| FakeVocoder::new(Duration::from_millis(10), s));
    let mut rec = Recorder::new(&f.output_tap);
    let talker = f.talker("AJ7HR");

    talker.header(0x2222, "AJ7HR");
    talker.send(&voice_frame(0x2222, 0, LEVEL, false));
    talker.send(&voice_frame(0x2222, 1, LEVEL, false));

    // STREAM_IDLE_TIMEOUT is 400 ms; give the run loop room to notice.
    assert!(
        rec.wait_for_level(LEVEL, 3_000),
        "an abandoned stream's frames must be flushed out rather than stranded in the vocoder"
    );
    let (submitted, _, polled) = f.stats();
    assert_eq!(
        polled, submitted,
        "nothing may be left in flight once the stream has been declared abandoned"
    );
}

/// Finding 7: the flush must be bounded.
///
/// `flush_pipeline` runs on the run-loop thread. A vocoder whose worker died
/// with frames outstanding never decrements `in_flight` (`poll_decoded`
/// returns `None` forever), so an unbounded `while in_flight() > 0` loop
/// spins there for ever — and `disconnect()`/`Drop` `join()` that very
/// thread, deadlocking teardown from the caller's (UI) thread. iax-239a:
/// a wedged device surfaces as an error, never a hang.
#[test]
fn a_wedged_vocoder_cannot_hang_the_run_loop_or_disconnect() {
    let mut f = Fixture::start(FakeVocoder::wedged);
    let talker = f.talker("AJ7HR");

    talker.header(0x3333, "AJ7HR");
    for seq in 0..6u8 {
        talker.send(&voice_frame(0x3333, seq, 8_000, seq == 5));
    }
    assert!(
        wait_until(|| f.stats().0 > 0, 2_000),
        "frames must reach the wedged vocoder for this to prove anything"
    );

    // `disconnect()` joins the run-loop thread. Run it off-thread so a hang
    // is a test FAILURE rather than a suite that never finishes.
    let session = f.session.take().expect("session is live");
    let (tx, rx) = std::sync::mpsc::channel();
    thread::spawn(move || {
        session.disconnect();
        let _ = tx.send(());
    });
    assert!(
        rx.recv_timeout(Duration::from_secs(5)).is_ok(),
        "disconnect() hung: the run loop is stuck draining a vocoder that will never answer"
    );
}

// ---- TX coverage (iax-2f6b) -------------------------------------------------
//
// A `Talker` linked on the same module doubles as a wire listener here: the
// reflector's plain relay forwards whatever the `DstarSession` under test
// itself sends to every OTHER linked client in real time (independent of,
// and much sooner than, the parrot's own ~150 ms delayed echo back to the
// sender), which is the most direct way to assert on exactly what a keyed
// session put on the wire.

/// The destination half of the RF header, end to end: what a keyed session
/// actually puts on the wire must NAME the reflector it is linked to.
///
/// Every astar transmission used to go out with `RPT1`/`RPT2` blank —
/// `Station::dstar_connect` hard-coded `reflector_callsign: None` and the
/// host-derivation behind it could not name an XLX reflector — which is not
/// cosmetic: `xlxd`'s `DPlus` path gates on `IsValidModule(rpt2.GetModule())`
/// and drops such a transmission with no error at the client, and every
/// receiving radio and dashboard renders both fields.
///
/// This fixture connects over 127.0.0.1 (nothing to derive from) as
/// `XLX836`, so it pins both halves of the fix: the configured callsign
/// reaches the header at all, and it is addressed by its `DExtra` `XRF` alias
/// — the form the real XLX458 capture in `astar_dstar::dsvt` carries.
#[test]
fn the_tx_header_addresses_the_configured_reflector_and_module() {
    let mut f = Fixture::start_named(Some("XLX836"), |s| {
        FakeVocoder::new(Duration::from_millis(2), s)
    });
    let listener = f.talker("N7WIRE");

    f.key(true);
    assert!(
        wait_until(|| f.session().state().ptt, 1_000),
        "set_ptt(true) must be applied by the run-loop"
    );

    let header_bytes = listener.recv_packet();
    let header_pkt = DsvtPacket::parse(&header_bytes).expect("valid header packet");
    let DsvtPacket::Header { header, .. } = header_pkt else {
        panic!("the first packet a freshly keyed session sends must be its header");
    };
    assert_eq!(
        &header.rpt2, b"XRF836 A",
        "RPT2 must name the destination reflector and the linked module"
    );
    assert_eq!(
        &header.rpt1, b"XRF836 G",
        "RPT1 must name that reflector's gateway"
    );

    f.key(false);
    assert!(
        wait_until(|| !f.session().state().ptt, 1_000),
        "set_ptt(false) must be applied by the run-loop"
    );
}

/// Happy path: keying PTT emits exactly one header packet before any voice
/// frame, the operator's OWN callsign is in that header, mic audio flows out
/// as a run of ordinary (`end = false`) voice frames sharing the header's
/// `stream_id`, and unkey emits a terminating (`end = true`) frame — and only
/// that one frame carries the EOT bit.
///
/// The frame COUNT and the AMBE PAYLOADS are asserted, not just "something
/// was sent" (iax-2f6b review): with only a non-empty check, deleting
/// `set_gate(mic, true)` from the key-down path — or breaking
/// `frame_to_array`/`drain_tx_mic_frames` — collapses the transmission to a
/// header plus one bare EOT frame and every hardware-free test still passes.
/// A station that transmits nothing but silence must not be green.
#[test]
fn keying_ptt_emits_header_then_voice_and_unkey_emits_one_terminating_frame() {
    const LEVEL: i16 = 9_000;
    const FRAMES: usize = 10;

    let mut f = Fixture::start(|s| FakeVocoder::new(Duration::from_millis(2), s));
    let listener = f.talker("N7WIRE");

    assert!(!f.session().state().ptt, "must start unkeyed");
    f.key(true);
    assert!(
        wait_until(|| f.session().state().ptt, 1_000),
        "set_ptt(true) must be applied by the run-loop"
    );

    let header_bytes = listener.recv_packet();
    let header_pkt = DsvtPacket::parse(&header_bytes).expect("valid header packet");
    let DsvtPacket::Header { stream_id, header } = header_pkt else {
        panic!(
            "the FIRST packet a freshly keyed session sends must be its header, got {header_pkt:?}"
        );
    };
    assert_ne!(
        stream_id, 0,
        "a zero stream id is refused outright by real reflectors"
    );
    // Station identification: the one header field that legally must be
    // right. `general_call_header` takes three consecutive [u8; 8] params —
    // trivially transposable — and nothing else in the tree pins this.
    assert_eq!(
        &header.my, b"N0CALL  ",
        "the RF header must carry the operator's own callsign in MY"
    );
    assert_eq!(&header.ur, b"CQCQCQ  ", "a general call addresses CQCQCQ");

    // 200 ms = 10 complete 20 ms frames.
    push_mic_level(&f.mic_sink, LEVEL, 200);

    f.key(false);
    assert!(
        wait_until(|| !f.session().state().ptt, 1_000),
        "set_ptt(false) must be applied by the run-loop"
    );

    let tail = listener.drain_quiet(300);
    assert_eq!(
        tail.len(),
        FRAMES,
        "every one of the {FRAMES} captured mic frames must reach the wire (got {})",
        tail.len()
    );
    let mut end_count = 0;
    for (i, bytes) in tail.iter().enumerate() {
        let (sid, _seq, end, ambe) = as_voice(bytes);
        assert_eq!(
            sid, stream_id,
            "every voice frame must share the header's stream_id"
        );
        let level = decoded_tx_level(&ambe);
        assert!(
            (i32::from(level) - i32::from(LEVEL)).abs() <= 2,
            "frame {i} decoded to level {level}, not the injected {LEVEL} — the mic gate or the \
             mic drain is broken and this station is transmitting silence"
        );
        if end {
            end_count += 1;
            assert_eq!(
                i,
                tail.len() - 1,
                "the end=true frame must be the LAST frame sent, not an earlier one"
            );
        }
    }
    assert_eq!(
        end_count, 1,
        "exactly one frame may carry the EOT bit — got {end_count} in {tail:?}"
    );
}

/// The VOX pre-roll must survive the window between the gate opening and the
/// run loop noticing the key.
///
/// `ConsoleSession::set_ptt` opens the lane's gate and only THEN stores the
/// PTT request, and the run loop applies that request once per pass — so the
/// lane's look-back ring (and the speech onset behind it) lands in
/// `tx_frames` while the loop still reads as unkeyed. The unkeyed
/// drain-and-drop therefore has to run on the SAME pass that read the
/// request, before anything can block. Behind the 50 ms idle socket read it
/// ate exactly the audio it exists to protect: the operator's first syllable,
/// silently, on every over.
///
/// The sleep before the key is what puts the run loop inside that idle read,
/// which is where a real operator's key-down lands almost every time.
#[test]
fn the_preroll_flushed_before_the_run_loop_sees_the_key_is_transmitted() {
    /// Speech captured BEFORE the key: held in the lane's look-back ring.
    const PREROLL: i16 = 6_000;
    /// Speech captured after it.
    const LIVE: i16 = 11_000;

    let mut f = Fixture::start(|s| FakeVocoder::new(Duration::from_millis(2), s));
    let listener = f.talker("W1AW");
    f.set_preroll_ms(200);

    // 100 ms of speech while unkeyed: five 20 ms frames into the ring, none
    // of them anywhere near the wire yet.
    push_mic_level(&f.mic_sink, PREROLL, 100);
    // Settle the run loop into its idle socket read, so the key below lands
    // mid-pass — after that pass has already read `ptt_request` as false.
    thread::sleep(Duration::from_millis(80));

    f.key(true);
    // The capture callback that observes the gate's false->true edge and
    // flushes the ring ahead of the live audio. This is the delivery that
    // used to be eaten.
    push_mic_level(&f.mic_sink, LIVE, 100);

    assert!(
        wait_until(|| f.session().state().ptt, 1_000),
        "set_ptt(true) must be applied by the run-loop"
    );
    // Long enough for the 20 ms pacer to put all ten frames out.
    thread::sleep(Duration::from_millis(300));
    f.key(false);
    assert!(
        wait_until(|| !f.session().state().ptt, 1_000),
        "set_ptt(false) must be applied by the run-loop"
    );

    let sent = listener.drain_quiet(300);
    let levels: Vec<i16> = sent
        .iter()
        .filter_map(|bytes| match DsvtPacket::parse(bytes) {
            Ok(DsvtPacket::Voice { ambe, .. }) => Some(decoded_tx_level(&ambe)),
            _ => None,
        })
        .collect();
    let near = |want: i16| {
        levels
            .iter()
            .any(|l| (i32::from(*l) - i32::from(want)).abs() <= 2)
    };
    assert!(
        near(PREROLL),
        "the pre-roll flushed at the gate edge never reached the wire — the unkeyed drain ate \
         the operator's speech onset. levels transmitted: {levels:?}"
    );
    assert!(
        near(LIVE),
        "the live audio after the key must be transmitted too, levels: {levels:?}"
    );
    // Ordering: the pre-roll leads the live stream, as the lane flushed it.
    let first_preroll = levels
        .iter()
        .position(|l| (i32::from(*l) - i32::from(PREROLL)).abs() <= 2)
        .expect("checked above");
    let first_live = levels
        .iter()
        .position(|l| (i32::from(*l) - i32::from(LIVE)).abs() <= 2)
        .expect("checked above");
    assert!(
        first_preroll < first_live,
        "the pre-roll must lead the live stream, got {levels:?}"
    );
}

/// Cadence (iax-2f6b review findings 8/12): DSVT voice frames must egress on
/// the 20 ms frame clock `astar_dstar::tx` documents, NOT in bursts at
/// whatever rate the run loop happens to wake up.
///
/// Before the fix the socket read timeout stayed at `SOCKET_POLL_TIMEOUT`
/// (50 ms) for the whole transmission — `want_fast` consulted only the RX
/// backlog, which is empty by construction while keyed — so each pass emitted
/// every frame the encoder had finished, back to back, and then went silent
/// for ~50 ms. Average rate correct, instantaneous cadence wrong, which is
/// what a receiver's small isochronous ring actually hears.
#[test]
fn transmitted_voice_frames_are_paced_on_the_20ms_frame_clock() {
    const FRAMES: usize = 15;

    let mut f = Fixture::start(|s| FakeVocoder::new(Duration::from_millis(2), s));
    let listener = f.talker("N7WIRE");

    f.key(true);
    assert!(wait_until(|| f.session().state().ptt, 1_000), "must key");
    let _header = listener.recv_packet();

    // One burst of 300 ms (15 frames) of capture, exactly like a cpal
    // callback delivering a block: the session — not the capture cadence — is
    // what has to pace the wire.
    push_mic_level(&f.mic_sink, 9_000, 300);

    let timed = listener.drain_quiet_timed(400);
    let arrivals: Vec<Instant> = timed.iter().map(|(t, _)| *t).collect();
    assert!(
        arrivals.len() >= FRAMES,
        "expected at least {FRAMES} paced voice frames, got {}",
        arrivals.len()
    );

    let span = arrivals[FRAMES - 1].duration_since(arrivals[0]);
    // 15 frames paced at 20 ms span ~280 ms. A burst-per-poll implementation
    // delivers them in a handful of ~50 ms clumps — under 150 ms total.
    assert!(
        span >= Duration::from_millis(200),
        "{FRAMES} voice frames spanned only {span:?}: they were bursted, not paced on the 20 ms \
         frame clock"
    );
    let worst = arrivals
        .windows(2)
        .map(|w| w[1].duration_since(w[0]))
        .max()
        .expect("at least two frames");
    assert!(
        worst < Duration::from_millis(45),
        "worst inter-frame gap was {worst:?}: the wire went quiet for more than two frame times, \
         which is the burst-then-silence pattern receivers stutter on"
    );
}

/// Regression, iax-2f6b review's Critical finding: encoded frames left in
/// flight by a deadline-truncated unkey must NEVER be transmitted as the next
/// transmission's first voice frames.
///
/// The interleaving: the vocoder stalls mid-over, so the unkey flush hits
/// `FLUSH_DEADLINE` with frames still owed and gives up on them; the chip
/// then answers (or times them out into substitutes) with nobody polling; the
/// operator keys again, and — without the key-down drain — the first frames
/// of the NEW stream id carry the PREVIOUS over's audio, with the whole
/// transmission running a permanent lag behind the mic. RX has always been
/// guarded against exactly this on a fresh header; this is the TX twin.
#[test]
fn a_second_keying_never_transmits_the_previous_overs_leftover_audio() {
    const FIRST: i16 = 15_000;
    const SECOND: i16 = 4_000;

    let stall = Arc::new(AtomicBool::new(false));
    let stall_for_vocoder = Arc::clone(&stall);
    let mut f = Fixture::start(move |s| FakeVocoder::stallable(&stall_for_vocoder, s));
    let listener = f.talker("N7WIRE");

    // First over: key, speak, and stall the encoder so the unkey flush is
    // truncated by FLUSH_DEADLINE with frames still owed.
    f.key(true);
    assert!(wait_until(|| f.session().state().ptt, 1_000), "must key");
    let _first_header = listener.recv_packet();
    stall.store(true, Ordering::Relaxed);
    push_mic_level(&f.mic_sink, FIRST, 160);
    thread::sleep(Duration::from_millis(60));
    f.key(false);
    assert!(
        wait_until(|| !f.session().state().ptt, 2_000),
        "unkey must complete even with the encoder stalled (FLUSH_DEADLINE)"
    );
    let _first_tail = listener.drain_quiet(300);

    // The chip comes back: the abandoned frames are now sitting in the
    // encoder's output queue with nobody polling them.
    stall.store(false, Ordering::Relaxed);
    thread::sleep(Duration::from_millis(50));

    // Second over.
    f.key(true);
    assert!(
        wait_until(|| f.session().state().ptt, 1_000),
        "must key a second time"
    );
    let second_header = listener.recv_packet();
    let DsvtPacket::Header {
        stream_id: second_id,
        ..
    } = DsvtPacket::parse(&second_header).expect("valid header")
    else {
        panic!("the second keying must start with its own header");
    };
    push_mic_level(&f.mic_sink, SECOND, 200);
    f.key(false);
    assert!(
        wait_until(|| !f.session().state().ptt, 2_000),
        "second unkey must complete"
    );

    let tail = listener.drain_quiet(300);
    assert!(!tail.is_empty(), "the second over must transmit something");
    for (i, bytes) in tail.iter().enumerate() {
        let (sid, _seq, _end, ambe) = as_voice(bytes);
        assert_eq!(sid, second_id, "frame {i} must belong to the new stream");
        let level = decoded_tx_level(&ambe);
        assert!(
            (i32::from(level) - i32::from(FIRST)).abs() > 2,
            "frame {i} of the SECOND transmission decoded to level {level} — the FIRST over's \
             audio: stale encoded frames survived the key-down"
        );
        assert!(
            (i32::from(level) - i32::from(SECOND)).abs() <= 2,
            "frame {i} of the SECOND transmission decoded to level {level}, not the {SECOND} \
             actually spoken into it"
        );
    }
}

/// Sustained transmit (iax-2f6b review finding 4): a long over against a
/// realistically slow encoder must not silently drop mic frames.
///
/// `MAX_PENDING_TX_FRAMES` is 32 frames — 640 ms — and overflow discards the
/// newest mic frame with nothing but a log line: audible gaps punched into the
/// middle of a live transmission. The hardware round trip deliberately sizes
/// its burst UNDER that bound, so only a sustained feed exercises it. Feeding
/// in real time (as a capture device does) with a ~16 ms/frame encoder, the
/// session must keep up: every pushed frame encoded, none dropped.
#[test]
fn a_sustained_transmission_drops_no_mic_frames() {
    const CHUNK_MS: u32 = 100;
    const CHUNKS: usize = 12; // 1.2 s — well past the 640 ms queue bound
    const FRAMES: usize = (8_000 * CHUNK_MS as usize / 1_000) / 160 * CHUNKS;

    let mut f = Fixture::start(|s| {
        FakeVocoder::with_encode_latency(
            Duration::from_millis(2),
            // The real ThumbDV's measured synchronous encode cost.
            Duration::from_millis(16),
            s,
        )
    });
    let listener = f.talker("N7WIRE");

    f.key(true);
    assert!(wait_until(|| f.session().state().ptt, 1_000), "must key");
    let _header = listener.recv_packet();

    // Real-time-ish feed: a capture callback's worth of audio every CHUNK_MS.
    for _ in 0..CHUNKS {
        push_mic_level(&f.mic_sink, 9_000, CHUNK_MS);
        thread::sleep(Duration::from_millis(u64::from(CHUNK_MS)));
    }

    f.key(false);
    assert!(
        wait_until(|| !f.session().state().ptt, 2_000),
        "unkey must complete"
    );
    let _tail = listener.drain_quiet(400);

    let (submitted, dropped) = f.encode_stats();
    assert_eq!(
        dropped, 0,
        "{dropped} mic frame(s) were dropped mid-transmission (submitted {submitted} of \
         {FRAMES}): the TX queue overflowed, punching audible gaps into a live over"
    );
    assert!(
        submitted >= FRAMES - 2,
        "only {submitted} of {FRAMES} mic frames reached the encoder"
    );
}

/// A hand-rolled stand-in reflector: ACKs the link like the real one, records
/// every DSVT packet it receives, and — on the test's command — sends the
/// `"DISCONNECTED"` datagram a restarting or unlinking reflector sends, which
/// is what drives a client's [`LinkState`] out of `Linked` without waiting
/// out the 30 s keepalive timeout.
struct FakeReflector {
    addr: SocketAddr,
    drop_link: Arc<AtomicBool>,
    dsvt_seen: Arc<Mutex<Vec<Vec<u8>>>>,
}

impl FakeReflector {
    fn spawn() -> FakeReflector {
        let sock = UdpSocket::bind("127.0.0.1:0").expect("bind fake reflector");
        sock.set_read_timeout(Some(Duration::from_millis(20)))
            .expect("set read timeout");
        let addr = sock.local_addr().expect("local addr");
        let drop_link = Arc::new(AtomicBool::new(false));
        let dsvt_seen: Arc<Mutex<Vec<Vec<u8>>>> = Arc::new(Mutex::new(Vec::new()));
        let thread_drop = Arc::clone(&drop_link);
        let thread_seen = Arc::clone(&dsvt_seen);
        thread::spawn(move || {
            let mut peer: Option<SocketAddr> = None;
            let mut dropped = false;
            let mut buf = [0u8; 256];
            loop {
                if let Ok((n, src)) = sock.recv_from(&mut buf) {
                    peer = Some(src);
                    let data = &buf[..n];
                    if n == 11 {
                        // 14-byte connect ACK: only the trailing "ACK\0"
                        // is checked by DextraFsm (see its module docs).
                        let mut ack = [0u8; 14];
                        ack[..8].copy_from_slice(&data[..8]);
                        ack[8] = data[8];
                        ack[9] = data[9];
                        ack[10..].copy_from_slice(b"ACK\0");
                        let _ = sock.send_to(&ack, src);
                    } else if data.starts_with(b"DSVT") {
                        thread_seen.lock().unwrap().push(data.to_vec());
                    }
                }
                if !dropped
                    && thread_drop.load(Ordering::Relaxed)
                    && let Some(p) = peer
                {
                    let _ = sock.send_to(b"DISCONNECTED", p);
                    dropped = true;
                }
            }
        });
        FakeReflector {
            addr,
            drop_link,
            dsvt_seen,
        }
    }

    fn voice_frames_seen(&self) -> usize {
        self.dsvt_seen
            .lock()
            .unwrap()
            .iter()
            .filter(|b| matches!(DsvtPacket::parse(b), Ok(DsvtPacket::Voice { .. })))
            .count()
    }
}

/// Safety (iax-2f6b review finding 2): losing the reflector link while keyed
/// must force an unkey — gate shut, stream terminated, transmit stopped.
///
/// Before the fix nothing in the run loop reacted to the FSM leaving
/// `Linked`: the session kept the gate open, kept feeding the encoder and
/// kept sending DSVT voice frames at a peer that no longer had it linked,
/// indefinitely, with `ptt` still reporting `true`. A transmit path that can
/// get stuck keyed is a safety defect, not a bug.
#[test]
fn losing_the_link_while_keyed_forces_an_unkey_and_stops_transmitting() {
    let reflector = FakeReflector::spawn();
    let mut f = Fixture::start_against(reflector.addr, |s| {
        FakeVocoder::new(Duration::from_millis(2), s)
    });

    f.key(true);
    assert!(wait_until(|| f.session().state().ptt, 1_000), "must key");
    push_mic_level(&f.mic_sink, 9_000, 200);
    assert!(
        wait_until(|| reflector.voice_frames_seen() > 0, 2_000),
        "the session must actually be transmitting before the link is dropped"
    );

    // The reflector goes away mid-transmission.
    reflector.drop_link.store(true, Ordering::Relaxed);
    assert!(
        wait_until(|| !f.session().state().ptt, 3_000),
        "losing the link while keyed must force an unkey, got link {:?}",
        f.session().state().link
    );
    assert_ne!(
        f.session().state().link,
        LinkState::Linked,
        "the link must be reported as down"
    );

    // Terminated, then silent: the last voice frame carries EOT and nothing
    // more goes out, even though PTT is still held down.
    //
    // `ptt` reading false does not mean the EOT is on the wire yet. Key-up
    // publishes `ptt = false` FIRST, on purpose (`key_up` in dstar.rs: a UI
    // must not show "keyed" during the flush), and only then drains the mic
    // queue, waits out the frames still in the vocoder and sends the
    // terminating frame. Reading the last frame the instant `ptt` drops
    // raced that flush and saw an ordinary voice frame about 4 runs in 100.
    // So wait, bounded, for the frame that ends the stream.
    let last_is_eot = || {
        reflector
            .dsvt_seen
            .lock()
            .unwrap()
            .iter()
            .rev()
            .find(|b| matches!(DsvtPacket::parse(b), Ok(DsvtPacket::Voice { .. })))
            .is_some_and(|b| as_voice(b).2)
    };
    assert!(
        wait_until(last_is_eot, 2_000),
        "a forced unkey must still terminate the stream with an EOT frame"
    );
    let after = reflector.voice_frames_seen();
    push_mic_level(&f.mic_sink, 9_000, 200);
    thread::sleep(Duration::from_millis(250));
    assert_eq!(
        reflector.voice_frames_seen(),
        after,
        "nothing may be transmitted after a forced unkey while PTT is still held"
    );
}

/// The other half of the same rule: PTT is REFUSED, not silently accepted,
/// while the link is not up. Before the fix `set_ptt(true)` sent an RF header
/// and a full voice stream at a reflector that had already dropped the
/// client, with the operator's UI happily reporting "KEYED — transmitting".
#[test]
fn keying_is_refused_while_the_link_is_not_up() {
    let reflector = FakeReflector::spawn();
    let mut f = Fixture::start_against(reflector.addr, |s| {
        FakeVocoder::new(Duration::from_millis(2), s)
    });

    reflector.drop_link.store(true, Ordering::Relaxed);
    assert!(
        wait_until(|| f.session().state().link != LinkState::Linked, 2_000),
        "the fake reflector must drop the link first"
    );
    let before = reflector.voice_frames_seen();

    f.key(true);
    thread::sleep(Duration::from_millis(250));
    assert!(
        !f.session().state().ptt,
        "a key-down must be refused while the link is down"
    );
    assert_eq!(
        reflector.voice_frames_seen(),
        before,
        "a refused key-down must put nothing on the wire"
    );
    f.key(false);
}

/// A backend with NO capture device at all (and whose `open_input` fails
/// outright, belt and braces) — a machine with no microphone, one whose only
/// input is exclusively held, or a macOS app whose mic permission was denied.
struct OutputOnlyBackend {
    output_tap: OutputTap,
}

impl AudioBackend for OutputOnlyBackend {
    fn devices(&self) -> Result<Vec<DeviceInfo>, AudioError> {
        Ok(vec![dev(Direction::Output, "dstar-out")])
    }
    fn default_input(&self) -> Option<DeviceInfo> {
        None
    }
    fn default_output(&self) -> Option<DeviceInfo> {
        Some(dev(Direction::Output, "dstar-out"))
    }
    fn open_input(
        &self,
        _device: &DeviceInfo,
        _config: StreamConfig,
        _sink: Box<dyn InputSink>,
        _overruns: Arc<AtomicU64>,
    ) -> Result<Box<dyn StreamHandle>, AudioError> {
        Err(AudioError::DeviceNotFound("no capture device".into()))
    }
    fn open_output(
        &self,
        _device: &DeviceInfo,
        _config: StreamConfig,
        source: Box<dyn OutputSource>,
    ) -> Result<Box<dyn StreamHandle>, AudioError> {
        *self.output_tap.lock().unwrap() = Some(source);
        Ok(Box::new(NullHandle))
    }
}

/// Receive-only D-Star must work on a machine with no usable microphone
/// (iax-2f6b review finding 5).
///
/// The TX work made `connect` resolve AND open a capture device
/// unconditionally, so a user who denied mic permission — or has no input
/// device at all — could no longer even LISTEN to a reflector, a capability
/// that worked before. Connect must succeed and audio must decode and play
/// over a lane that has an output bus and no mic lane at all.
///
/// The other half — that a key request is REFUSED on such a machine — is no
/// longer this session's decision and no longer testable here: the lane
/// knows whether a capture device exists, so `ConsoleSession::set_ptt`
/// refuses with `NoCaptureDevice` and forwards nothing. See
/// `session.rs`'s `keying_a_receive_only_route_is_refused_for_dstar`.
#[test]
fn a_session_with_no_capture_device_still_connects_and_receives() {
    const LEVEL: i16 = 11_000;

    let reflector = Reflector::bind_parrot("127.0.0.1:0".parse().unwrap()).expect("bind reflector");
    let reflector_addr = reflector.local_addr();
    let handle = reflector.run();

    let stats = Arc::new(Mutex::new(VocoderStats::default()));
    let output_tap: OutputTap = Arc::new(Mutex::new(None));
    let cfg = DstarConfig {
        host: reflector_addr.ip().to_string(),
        port: reflector_addr.port(),
        module: b'A',
        callsign: "N0CALL".into(),
        reflector_callsign: None,
    };
    // The receive-only shape of a `VoiceRoute`: an output bus, no mic lane.
    let backend = Box::new(OutputOnlyBackend {
        output_tap: Arc::clone(&output_tap),
    });
    let out = OutputId::new(backend.default_output().expect("an output").id.as_str());
    let mut router = AudioRouter::new(backend);
    let (audio, _mic_tx, _mix) = router
        .open_monitor_call(&out, StreamConfig::default())
        .expect("the output bus opens even with no capture device");
    let session = DstarSession::connect_with_stream(
        cfg,
        audio,
        Box::new(FakeVocoder::new(Duration::from_millis(2), &stats)),
        AmbeBackend::Hardware,
    )
    .expect("a machine with no microphone must still be able to LISTEN to a reflector");

    assert!(
        wait_until(|| session.state().link == LinkState::Linked, 2_000),
        "the receive-only session must link"
    );

    // RX still works end to end.
    let talker = Talker::link(reflector_addr, "AJ7HR", b'A');
    talker.header(0x7070, "AJ7HR");
    for seq in 0..5u8 {
        talker.send(&voice_frame(0x7070, seq, LEVEL, seq == 4));
    }
    let mut rec = Recorder::new(&output_tap);
    assert!(
        rec.wait_for_level(LEVEL, 3_000),
        "a session with no capture device must still decode and play received audio"
    );

    session.disconnect();
    drop(handle);
}

/// Half-duplex mute: while keyed, an inbound DSVT stream from another talker
/// must be ignored entirely (no talker/decode activity) — proving this
/// session never decodes and encodes against the one `ThumbDV` link at once.
/// Once unkeyed, the exact same traffic (fresh header/frames) IS processed
/// normally, proving this is a deliberate mute, not a broken RX path.
#[test]
fn half_duplex_ignores_inbound_traffic_while_transmitting() {
    let mut f = Fixture::start(|s| FakeVocoder::new(Duration::from_millis(2), s));
    let talker = f.talker("AJ7HR");

    f.key(true);
    assert!(
        wait_until(|| f.session().state().ptt, 1_000),
        "must key before sending inbound traffic"
    );

    talker.header(0x5151, "AJ7HR");
    for seq in 0..5u8 {
        talker.send(&voice_frame(0x5151, seq, 7_000, seq == 4));
    }
    // No fixed sleep: give the run-loop several ticks' worth of real time to
    // have processed this (it won't) before asserting the negative.
    thread::sleep(Duration::from_millis(200));
    assert_eq!(
        f.session().state().talker,
        None,
        "inbound DSVT traffic must be ignored entirely while transmitting"
    );

    f.key(false);
    assert!(
        wait_until(|| !f.session().state().ptt, 1_000),
        "set_ptt(false) must be applied"
    );

    // The SAME kind of traffic, sent again after unkey, must now be heard —
    // proving RX was muted, not broken. A DIFFERENT callsign for the second
    // stream is what makes that provable: with one callsign for both, "the
    // mute worked and the new stream was heard" and "the muted stream's
    // buffered header was decoded late" satisfy the assertion identically.
    talker.header(0x5252, "W7VRY");
    for seq in 0..5u8 {
        talker.send(&voice_frame(0x5252, seq, 7_000, seq == 4));
    }
    assert!(
        wait_until(
            || f.session().state().talker.as_deref() == Some("W7VRY"),
            2_000
        ),
        "once unkeyed, inbound traffic must be processed normally again, got {:?}",
        f.session().state().talker
    );
}

/// Safety: disconnecting while STILL KEYED (no explicit unkey first) must
/// still flush the queued audio and emit a properly terminated (`end =
/// true`) DSVT stream before the unlink — mirroring the RX-side
/// `a_wedged_vocoder_cannot_hang_the_run_loop_or_disconnect` test's shape,
/// but for the TX teardown path (`unlink_flushing_eot_if_keyed`).
/// `disconnect()` itself must not hang.
#[test]
fn disconnect_while_keyed_flushes_and_terminates_the_stream() {
    let mut f = Fixture::start(|s| FakeVocoder::new(Duration::from_millis(2), s));
    let listener = f.talker("N7WIRE");

    f.key(true);
    assert!(
        wait_until(|| f.session().state().ptt, 1_000),
        "must key before disconnecting while keyed"
    );
    let _header_bytes = listener.recv_packet();
    push_mic_level(&f.mic_sink, 6_000, 100); // 5 frames, never explicitly unkeyed

    // disconnect() joins the run-loop thread; run it off-thread so a hang is
    // a test FAILURE rather than a suite that never finishes (iax-239a).
    let session = f.take_session();
    let (done_tx, done_rx) = std::sync::mpsc::channel();
    thread::spawn(move || {
        session.disconnect();
        let _ = done_tx.send(());
    });
    assert!(
        done_rx.recv_timeout(Duration::from_secs(5)).is_ok(),
        "disconnect() while keyed hung: the shutdown branch must flush+unkey unconditionally"
    );

    let tail = listener.drain_quiet(300);
    assert!(
        !tail.is_empty(),
        "disconnecting while keyed must still flush a terminating frame onto the wire"
    );
    let last =
        DsvtPacket::parse(tail.last().expect("checked non-empty above")).expect("valid DsvtPacket");
    let DsvtPacket::Voice { end, .. } = last else {
        panic!("expected the flushed tail's last packet to be a voice frame, got {last:?}");
    };
    assert!(
        end,
        "the last frame flushed by a disconnect-while-keyed must carry the EOT bit"
    );
}

/// Safety: an encoder that stops answering mid-transmission (the TX-side
/// twin of `a_wedged_vocoder_cannot_hang_the_run_loop_or_disconnect`) must
/// still let unkey terminate — bounded by `FLUSH_DEADLINE` — rather than
/// leaving the stream open on the wire forever. With nothing ever
/// successfully encoded, the terminating frame is a bare all-zero-AMBE EOT.
#[test]
fn unkey_terminates_even_when_the_encoder_never_answers() {
    let mut f = Fixture::start(FakeVocoder::wedged_encode);
    let listener = f.talker("N7WIRE");

    f.key(true);
    assert!(
        wait_until(|| f.session().state().ptt, 1_000),
        "must key before pushing audio into the wedged encoder"
    );
    let _header_bytes = listener.recv_packet();
    push_mic_level(&f.mic_sink, 5_000, 100); // submitted, but never comes back

    // set_ptt(false) itself never blocks (it only stores a request atomic);
    // the run-loop's own unkey flush is bounded by FLUSH_DEADLINE (250ms) —
    // `wait_until`'s 1s budget gives that comfortable margin without hanging
    // the test if the bound were ever broken.
    let before_unkey = Instant::now();
    f.key(false);
    assert!(
        wait_until(|| !f.session().state().ptt, 2_000),
        "unkey must still complete (bounded by FLUSH_DEADLINE) even when the encoder never answers"
    );
    // The budget above and the bound below must NOT be the same number: with
    // `wait_until(.., 1_000)` followed by `elapsed() < 1s`, the assertion is
    // satisfied by construction and could never catch FLUSH_DEADLINE being
    // raised — the exact regression it exists for. 600 ms is comfortably
    // above the 250 ms deadline plus one 50 ms poll and the snapshot's own
    // polling granularity, and comfortably below the 2 s wait budget.
    assert!(
        before_unkey.elapsed() < Duration::from_millis(600),
        "unkey took {:?}, longer than FLUSH_DEADLINE (250 ms) plus a poll should ever allow",
        before_unkey.elapsed()
    );

    let tail = listener.drain_quiet(600);
    assert!(
        !tail.is_empty(),
        "unkey must still emit a terminating frame even when the encoder never answers"
    );
    let last =
        DsvtPacket::parse(tail.last().expect("checked non-empty above")).expect("valid packet");
    let DsvtPacket::Voice { end, ambe, .. } = last else {
        panic!("expected a voice frame, got {last:?}");
    };
    assert!(end, "the bailout frame must still carry the EOT bit");
    assert_eq!(
        ambe, NULL_AMBE,
        "with nothing ever successfully encoded, the bare EOT frame must carry D-Star's NULL \
         codeword (an all-zero payload is not silence to an AMBE decoder)"
    );
}

// ---- the run-loop thread's priority ----------------------------------------

/// The session's run-loop carries live audio both ways, so it runs ahead of
/// ordinary work. The vocoder is polled from that thread.
#[cfg(target_os = "macos")]
#[test]
fn the_session_thread_runs_at_audio_priority() {
    let f = Fixture::start(|stats| FakeVocoder::new(Duration::ZERO, stats));
    let talker = f.talker("W1ABC");
    talker.header(1, "W1ABC");
    talker.send(&voice_frame(1, 0, 1_000, false));
    assert!(
        wait_until(|| f.stats.lock().unwrap().audio_priority.is_some(), 30_000),
        "the vocoder was never polled"
    );
    assert_eq!(f.stats.lock().unwrap().audio_priority, Some(true));
}

// ---- iax-dstaraudio: the listener-side preferences reach a D-Star session ---

// ---- iax-4c8e: the ConsoleSession snapshot mirrors D-Star -------------------

/// A `ConsoleState` snapshot must report a live D-Star session the same way it
/// reports an M17 one: `dstar_active` set, `status` tracking the link, and
/// both cleared again after disconnect.
///
/// This is what a front-end reads to decide whether to draw a connected
/// station and offer PTT, so a snapshot that never mentions D-Star leaves the
/// UI blind to a session that is genuinely transmitting and receiving.
#[test]
fn the_console_snapshot_tracks_a_dstar_session_and_its_link() {
    use astar_console::{CallStatus, ConsoleSession};

    let reflector = Reflector::bind_parrot("127.0.0.1:0".parse().unwrap()).expect("bind reflector");
    let reflector_addr = reflector.local_addr();
    let handle = reflector.run();

    let mut console = ConsoleSession::new();

    // Idle: no session, and D-Star reports itself inactive.
    let idle = console.snapshot();
    assert!(!idle.dstar_active, "no session yet");
    assert_eq!(idle.status, CallStatus::Idle);

    let stats = Arc::new(Mutex::new(VocoderStats::default()));
    let output_tap: OutputTap = Arc::new(Mutex::new(None));
    let tap_for_backend = Arc::clone(&output_tap);
    let cfg = DstarConfig {
        host: reflector_addr.ip().to_string(),
        port: reflector_addr.port(),
        module: b'A',
        callsign: "N0CALL".into(),
        reflector_callsign: None,
    };
    // The three-step connect the facade performs: reserve the lane, build
    // the session off it, adopt. `dstar_adopt` refuses a session that
    // arrives without a route reserved on its behalf.
    let audio = console
        .open_voice_route(None, None, move || {
            Box::new(OutputOnlyBackend {
                output_tap: Arc::clone(&tap_for_backend),
            }) as Box<dyn AudioBackend>
        })
        .expect("the voice route opens");
    let session = DstarSession::connect_with_stream(
        cfg,
        audio,
        Box::new(FakeVocoder::new(Duration::from_millis(2), &stats)),
        AmbeBackend::Hardware,
    )
    .expect("connect to the loopback reflector");
    console.dstar_adopt(session).expect("adopt the session");

    // Linked → Answered, exactly as the M17 branch maps its own link state,
    // so a front-end runs ONE connection state machine for every network.
    assert!(
        wait_until(|| console.snapshot().status == CallStatus::Answered, 2_000),
        "status must reach Answered once the reflector ACKs the link"
    );
    let linked = console.snapshot();
    assert!(linked.dstar_active, "a live session must report as active");
    assert!(
        !linked.ptt,
        "a freshly linked session is not keyed — nothing may report transmit before a key-down"
    );

    console.dstar_disconnect();
    let after = console.snapshot();
    assert!(!after.dstar_active, "disconnect must clear the flag");
    assert_eq!(after.status, CallStatus::Idle);

    handle.shutdown();
}

// ---- recording taps -------------------------------------------------------

/// Drain `events` until `done` says the collected list is complete, or
/// `timeout_ms` passes. Uses `try_recv` only, as the tap contract asks.
fn collect_events(
    events: &std::sync::mpsc::Receiver<FrameEvent>,
    done: impl Fn(&[FrameEvent]) -> bool,
    timeout_ms: u64,
) -> Vec<FrameEvent> {
    let mut got = Vec::new();
    let deadline = Instant::now() + Duration::from_millis(timeout_ms);
    loop {
        while let Ok(ev) = events.try_recv() {
            got.push(ev);
        }
        if done(&got) || Instant::now() >= deadline {
            return got;
        }
        thread::sleep(Duration::from_millis(5));
    }
}

fn dir_of(ev: &FrameEvent) -> Dir {
    match ev {
        FrameEvent::Start { dir, .. }
        | FrameEvent::Frame { dir, .. }
        | FrameEvent::Pcm { dir, .. }
        | FrameEvent::End { dir } => *dir,
    }
}

fn ends(events: &[FrameEvent], dir: Dir) -> usize {
    events
        .iter()
        .filter(|e| matches!(e, FrameEvent::End { dir: d } if *d == dir))
        .count()
}

/// Every `Pcm` must come after the `Frame` it decodes from (or encodes to):
/// the frame writer pairs them by arrival and drops a `Pcm` with no frame
/// waiting for it.
fn assert_frames_lead_pcm(events: &[FrameEvent], dir: Dir) {
    let (mut frames, mut pcms) = (0usize, 0usize);
    for ev in events.iter().filter(|e| dir_of(e) == dir) {
        match ev {
            FrameEvent::Frame { .. } => frames += 1,
            FrameEvent::Pcm { .. } => {
                pcms += 1;
                assert!(
                    pcms <= frames,
                    "Pcm #{pcms} arrived before its Frame: {events:?}"
                );
            }
            _ => {}
        }
    }
}

/// A recorded over is the reflector's stream, frame for frame: the `.ambe`
/// side holds exactly the AMBE the talker sent, with its DSVT sequence
/// numbers, and the `.flac` side exactly what the vocoder made of each one.
#[test]
fn a_recorded_dstar_over_matches_what_the_reflector_sent() {
    const FRAMES: u8 = 30;

    let f = Fixture::start(|s| FakeVocoder::new(Duration::from_millis(2), s));
    let (tap, events) = tap_channel(FRAME_TAP_CAPACITY);
    f.session().frame_tap().set(Some(tap));
    let talker = f.talker("W1ABC");

    talker.header(0x5151, "W1ABC");
    let mut sent = Vec::new();
    for i in 0..FRAMES {
        let level = 1_000 + i16::from(i) * 100;
        let pkt = voice_frame(0x5151, i % 21, level, i == FRAMES - 1);
        if let DsvtPacket::Voice { ambe, .. } = &pkt {
            sent.push((*ambe, level, i % 21));
        }
        talker.send(&pkt);
        thread::sleep(Duration::from_millis(2));
    }

    let got = collect_events(&events, |e| ends(e, Dir::Rx) >= 1, 4_000);
    let rx: Vec<&FrameEvent> = got.iter().filter(|e| dir_of(e) == Dir::Rx).collect();

    match rx.first() {
        Some(FrameEvent::Start {
            network,
            mode,
            talker,
            vocoder,
            ..
        }) => {
            assert_eq!(*network, "dstar");
            assert_eq!(*mode, CaptureMode::Dstar);
            assert_eq!(talker.as_deref(), Some("W1ABC"));
            assert_eq!(*vocoder, "thumbdv");
        }
        other => panic!("the stream must open with Start{{Rx}}, got {other:?}"),
    }
    assert!(
        matches!(rx.last(), Some(FrameEvent::End { .. })),
        "the stream must close with End{{Rx}}, got {rx:?}"
    );

    let frames: Vec<(Vec<u8>, Option<Seq>)> = rx
        .iter()
        .filter_map(|e| match e {
            FrameEvent::Frame { bytes, seq, .. } => Some((bytes.clone(), *seq)),
            _ => None,
        })
        .collect();
    let want_frames: Vec<(Vec<u8>, Option<Seq>)> = sent
        .iter()
        .map(|(ambe, _, seq)| {
            (
                ambe.to_vec(),
                Some(Seq {
                    value: u16::from(*seq),
                    modulus: 21,
                }),
            )
        })
        .collect();
    assert_eq!(
        frames, want_frames,
        "Frame{{Rx}} must be the sent AMBE, in order"
    );

    let pcms: Vec<[i16; 160]> = rx
        .iter()
        .filter_map(|e| match e {
            FrameEvent::Pcm { pcm, .. } => Some(*pcm),
            _ => None,
        })
        .collect();
    let want_pcm: Vec<[i16; 160]> = sent.iter().map(|(_, level, _)| [*level; 160]).collect();
    assert_eq!(
        pcms, want_pcm,
        "Pcm{{Rx}} must be the vocoder's decodes, in order"
    );
    assert_frames_lead_pcm(&got, Dir::Rx);
}

/// D-Star streams routinely end with no `end` frame. A fresh header must
/// close the old recording before it opens the new one, so two talkers never
/// share one file.
#[test]
fn a_new_header_without_end_closes_the_old_stream() {
    let f = Fixture::start(|s| FakeVocoder::new(Duration::from_millis(2), s));
    let (tap, events) = tap_channel(FRAME_TAP_CAPACITY);
    f.session().frame_tap().set(Some(tap));
    let talker = f.talker("W1ABC");

    talker.header(0x1111, "W1ABC");
    for seq in 0..5 {
        talker.send(&voice_frame(0x1111, seq, 2_000, false));
        thread::sleep(Duration::from_millis(2));
    }
    talker.header(0x2222, "K2DEF");
    for seq in 0..5 {
        talker.send(&voice_frame(0x2222, seq, 3_000, seq == 4));
        thread::sleep(Duration::from_millis(2));
    }

    let got = collect_events(&events, |e| ends(e, Dir::Rx) >= 2, 4_000);
    let edges: Vec<String> = got
        .iter()
        .filter_map(|e| match e {
            FrameEvent::Start {
                dir: Dir::Rx,
                talker,
                ..
            } => Some(format!("start {}", talker.as_deref().unwrap_or("?"))),
            FrameEvent::End { dir: Dir::Rx } => Some("end".to_string()),
            _ => None,
        })
        .collect();
    assert_eq!(
        edges,
        ["start W1ABC", "end", "start K2DEF", "end"],
        "the second header must close the first stream: {got:?}"
    );
    // The first stream's tail was decoded while the second header flushed
    // it: it is not played, but it is recorded, so its `.flac` keeps one
    // block per `.ambe` frame.
    let first = &got[..got
        .iter()
        .position(|e| matches!(e, FrameEvent::End { dir: Dir::Rx }))
        .expect("first End")];
    let frames = first
        .iter()
        .filter(|e| matches!(e, FrameEvent::Frame { dir: Dir::Rx, .. }))
        .count();
    let pcms = first
        .iter()
        .filter(|e| matches!(e, FrameEvent::Pcm { dir: Dir::Rx, .. }))
        .count();
    assert_eq!(
        (frames, pcms),
        (5, 5),
        "every frame of the cut-off stream has its audio"
    );
}

/// Keying up mid-stream hands the vocoder to the encoder: the received
/// stream is flushed and its recording closed right there, after our own
/// transmit opened.
#[test]
fn keying_mid_stream_closes_the_received_recording() {
    let mut f = Fixture::start(|s| FakeVocoder::new(Duration::from_millis(2), s));
    let (tap, events) = tap_channel(FRAME_TAP_CAPACITY);
    f.session().frame_tap().set(Some(tap));
    let talker = f.talker("W1ABC");

    talker.header(0x3333, "W1ABC");
    for seq in 0..5 {
        talker.send(&voice_frame(0x3333, seq, 2_000, false));
        thread::sleep(Duration::from_millis(2));
    }
    // Wait for the frames to arrive (no `end`), then key well inside the
    // 400 ms abandoned-stream window.
    let mut got = collect_events(
        &events,
        |e| {
            e.iter()
                .filter(|e| matches!(e, FrameEvent::Frame { dir: Dir::Rx, .. }))
                .count()
                >= 5
        },
        2_000,
    );
    f.key(true);
    got.extend(collect_events(&events, |e| ends(e, Dir::Rx) >= 1, 2_000));

    let start_tx = got
        .iter()
        .position(|e| matches!(e, FrameEvent::Start { dir: Dir::Tx, .. }))
        .expect("Start{Tx}");
    let end_rx = got
        .iter()
        .position(|e| matches!(e, FrameEvent::End { dir: Dir::Rx }))
        .expect("End{Rx} at the handoff");
    assert!(
        start_tx < end_rx,
        "End{{Rx}} must come from the key-down handoff, after Start{{Tx}}: {got:?}"
    );
    f.key(false);
}

/// A keyed over is recorded from the encoder's side: `Pcm{Tx}` is exactly
/// what the encoder was fed, and `Frame{Tx}` exactly what reached the
/// reflector, each frame ahead of the audio it came from.
#[test]
fn keyed_transmit_emits_tx_frames_after_encode() {
    const LEVEL: i16 = 9_000;
    const FRAMES: usize = 10;

    let mut f = Fixture::start(|s| FakeVocoder::new(Duration::from_millis(2), s));
    let (tap, events) = tap_channel(FRAME_TAP_CAPACITY);
    f.session().frame_tap().set(Some(tap));
    let listener = f.talker("N7WIRE");

    f.key(true);
    assert!(wait_until(|| f.session().state().ptt, 1_000), "keyed");
    let header = listener.recv_packet();
    assert!(matches!(
        DsvtPacket::parse(&header),
        Ok(DsvtPacket::Header { .. })
    ));
    push_mic_level(&f.mic_sink, LEVEL, 200);
    f.key(false);
    assert!(wait_until(|| !f.session().state().ptt, 1_000), "unkeyed");
    let wire = listener.drain_quiet(300);
    assert_eq!(wire.len(), FRAMES, "every mic frame reaches the wire");

    let got = collect_events(&events, |e| ends(e, Dir::Tx) >= 1, 2_000);
    let tx: Vec<&FrameEvent> = got.iter().filter(|e| dir_of(e) == Dir::Tx).collect();

    match tx.first() {
        Some(FrameEvent::Start {
            network,
            mode,
            talker,
            vocoder,
            ..
        }) => {
            assert_eq!(*network, "dstar");
            assert_eq!(*mode, CaptureMode::Dstar);
            assert_eq!(talker.as_deref(), Some("N0CALL"), "our own callsign");
            assert_eq!(*vocoder, "thumbdv");
        }
        other => panic!("the over must open with Start{{Tx}}, got {other:?}"),
    }
    assert!(
        matches!(tx.last(), Some(FrameEvent::End { .. })),
        "the over must close with End{{Tx}}, got {tx:?}"
    );

    let frames: Vec<(Vec<u8>, Option<Seq>)> = tx
        .iter()
        .filter_map(|e| match e {
            FrameEvent::Frame { bytes, seq, .. } => Some((bytes.clone(), *seq)),
            _ => None,
        })
        .collect();
    let on_wire: Vec<(Vec<u8>, Option<Seq>)> = wire
        .iter()
        .map(|b| {
            let (_, seq, _, ambe) = as_voice(b);
            (
                ambe.to_vec(),
                Some(Seq {
                    value: u16::from(seq),
                    modulus: 21,
                }),
            )
        })
        .collect();
    assert_eq!(
        frames, on_wire,
        "Frame{{Tx}} must be what reached the reflector"
    );

    let pcms: Vec<[i16; 160]> = tx
        .iter()
        .filter_map(|e| match e {
            FrameEvent::Pcm { pcm, .. } => Some(*pcm),
            _ => None,
        })
        .collect();
    let fed = f.stats.lock().unwrap().encode_inputs.clone();
    assert_eq!(pcms, fed, "Pcm{{Tx}} must be the encoder's input");

    // Strictly Frame, Pcm, Frame, Pcm ... between Start and End.
    for (i, ev) in tx[1..tx.len() - 1].iter().enumerate() {
        let want_frame = i % 2 == 0;
        assert_eq!(
            matches!(ev, FrameEvent::Frame { .. }),
            want_frame,
            "event {i} out of Frame/Pcm order: {tx:?}"
        );
    }
}

// ---- picking an over up again after a gap ----------------------------------
//
// Each of these makes its gap by waiting for the recording's `End`, which is
// the run loop saying it has given the stream up, rather than by sleeping.

/// Sends voice frames `seqs` of `stream_id` at `level`, none of them `end`.
fn send_voice(talker: &Talker, stream_id: u16, seqs: std::ops::Range<u8>, level: i16) {
    for seq in seqs {
        talker.send(&voice_frame(stream_id, seq, level, false));
    }
}

/// One received recording, and everything its tap has delivered so far.
struct Recording {
    events: std::sync::mpsc::Receiver<FrameEvent>,
    got: Vec<FrameEvent>,
}

impl Recording {
    fn start(f: &Fixture) -> Recording {
        let (tap, events) = tap_channel(FRAME_TAP_CAPACITY);
        f.session().frame_tap().set(Some(tap));
        Recording {
            events,
            got: Vec::new(),
        }
    }

    /// Blocks until `n` received recordings have been closed.
    fn wait_for_ends(&mut self, n: usize) {
        let have = ends(&self.got, Dir::Rx);
        let more = collect_events(&self.events, |e| have + ends(e, Dir::Rx) >= n, 3_000);
        self.got.extend(more);
        assert_eq!(ends(&self.got, Dir::Rx), n, "{:?}", self.edges());
    }

    /// `start <talker>` and `end`, for every received recording.
    fn edges(&self) -> Vec<String> {
        self.got
            .iter()
            .filter_map(|e| match e {
                FrameEvent::Start {
                    dir: Dir::Rx,
                    talker,
                    ..
                } => Some(format!("start {}", talker.as_deref().unwrap_or("?"))),
                FrameEvent::End { dir: Dir::Rx } => Some("end".to_string()),
                _ => None,
            })
            .collect()
    }

    /// The level of every received frame that was recorded, in order.
    fn levels(&self) -> Vec<i16> {
        self.got
            .iter()
            .filter_map(|e| match e {
                FrameEvent::Frame {
                    dir: Dir::Rx,
                    bytes,
                    ..
                } => Some(i16::from_be_bytes([bytes[0], bytes[1]])),
                _ => None,
            })
            .collect()
    }
}

/// A last over from a second station, ended cleanly. Waiting for it proves the
/// session has handled everything sent before it.
fn barrier_over(talker: &Talker, rec: &mut Recording, ends_after: usize) {
    talker.header(0x7E7E, "K2DEF");
    talker.send(&voice_frame(0x7E7E, 0, 1_000, true));
    rec.wait_for_ends(ends_after);
}

const TWO_OVERS: [&str; 4] = ["start W1ABC", "end", "start K2DEF", "end"];

#[test]
fn an_over_is_picked_up_again_after_a_gap() {
    const BEFORE: i16 = 2_000;
    const FIRST_BACK: i16 = 3_000;
    const AFTER: i16 = 4_000;

    let f = Fixture::start(|s| FakeVocoder::new(Duration::from_millis(2), s));
    let mut audio = Recorder::new(&f.output_tap);
    let mut rec = Recording::start(&f);
    let talker = f.talker("W1ABC");

    talker.header(0x4444, "W1ABC");
    send_voice(&talker, 0x4444, 1..6, BEFORE);
    rec.wait_for_ends(1);

    send_voice(&talker, 0x4444, 6..7, FIRST_BACK);
    send_voice(&talker, 0x4444, 7..11, AFTER);
    talker.send(&voice_frame(0x4444, 11, AFTER, true));
    rec.wait_for_ends(2);

    for level in [BEFORE, FIRST_BACK, AFTER] {
        assert!(audio.wait_for_level(level, 2_000), "level {level} unheard");
    }
    assert_eq!(f.session().state().talker.as_deref(), Some("W1ABC"));
    assert_eq!(rec.edges(), ["start W1ABC", "end", "start W1ABC", "end"]);
    let mut want = vec![BEFORE; 5];
    want.push(FIRST_BACK);
    want.extend([AFTER; 5]);
    assert_eq!(rec.levels(), want, "both parts, with no frame missing");
    let heard: Vec<_> = f
        .session()
        .heard()
        .into_iter()
        .map(|e| e.callsign)
        .collect();
    assert_eq!(heard, ["W1ABC"]);
}

#[test]
fn an_over_is_picked_up_more_than_once() {
    let f = Fixture::start(|s| FakeVocoder::new(Duration::from_millis(2), s));
    let mut audio = Recorder::new(&f.output_tap);
    let mut rec = Recording::start(&f);
    let talker = f.talker("W1ABC");

    talker.header(0x4545, "W1ABC");
    send_voice(&talker, 0x4545, 1..6, 2_000);
    rec.wait_for_ends(1);
    send_voice(&talker, 0x4545, 6..11, 3_000);
    rec.wait_for_ends(2);
    send_voice(&talker, 0x4545, 11..16, 4_000);
    rec.wait_for_ends(3);

    for level in [2_000, 3_000, 4_000] {
        assert!(audio.wait_for_level(level, 2_000), "level {level} unheard");
    }
    assert_eq!(
        rec.edges(),
        [
            "start W1ABC",
            "end",
            "start W1ABC",
            "end",
            "start W1ABC",
            "end"
        ]
    );
    assert_eq!(rec.levels().len(), 15);
}

#[test]
fn another_talkers_header_forgets_the_abandoned_over() {
    let f = Fixture::start(|s| FakeVocoder::new(Duration::from_millis(2), s));
    let mut rec = Recording::start(&f);
    let talker = f.talker("W1ABC");

    talker.header(0x4646, "W1ABC");
    send_voice(&talker, 0x4646, 1..6, 2_000);
    rec.wait_for_ends(1);

    // The second station's whole over, so that no stream is current when the
    // first one's late frames arrive.
    talker.header(0x4747, "N0FAR");
    talker.send(&voice_frame(0x4747, 0, 3_000, true));
    rec.wait_for_ends(2);
    send_voice(&talker, 0x4646, 6..11, 4_000);
    barrier_over(&talker, &mut rec, 3);

    assert_eq!(
        rec.edges(),
        [
            "start W1ABC",
            "end",
            "start N0FAR",
            "end",
            "start K2DEF",
            "end"
        ]
    );
    assert!(!rec.levels().contains(&4_000), "{:?}", rec.levels());
}

#[test]
fn a_cleanly_ended_over_is_not_picked_up() {
    let f = Fixture::start(|s| FakeVocoder::new(Duration::from_millis(2), s));
    let mut rec = Recording::start(&f);
    let talker = f.talker("W1ABC");

    talker.header(0x4848, "W1ABC");
    send_voice(&talker, 0x4848, 1..6, 2_000);
    talker.send(&voice_frame(0x4848, 6, 2_000, true));
    rec.wait_for_ends(1);
    send_voice(&talker, 0x4848, 7..12, 4_000);
    barrier_over(&talker, &mut rec, 2);

    assert_eq!(rec.edges(), TWO_OVERS);
    assert!(!rec.levels().contains(&4_000), "{:?}", rec.levels());
}

#[test]
fn a_lone_end_frame_after_the_gap_starts_nothing() {
    let f = Fixture::start(|s| FakeVocoder::new(Duration::from_millis(2), s));
    let mut rec = Recording::start(&f);
    let talker = f.talker("W1ABC");

    talker.header(0x4949, "W1ABC");
    send_voice(&talker, 0x4949, 1..6, 2_000);
    rec.wait_for_ends(1);
    talker.send(&voice_frame(0x4949, 6, 3_000, true));
    // The over is finished with: frames straggling in behind its `end` are
    // dropped too.
    send_voice(&talker, 0x4949, 7..12, 4_000);
    barrier_over(&talker, &mut rec, 2);

    assert_eq!(rec.edges(), TWO_OVERS);
    assert!(!rec.levels().contains(&3_000), "{:?}", rec.levels());
    assert!(!rec.levels().contains(&4_000), "{:?}", rec.levels());
}

/// Keying up while an over is remembered forgets it: what arrives after our
/// own transmission is not joined to what came before it.
#[test]
fn keying_forgets_the_abandoned_over() {
    // Not the parrot: it would echo our own header back, which forgets the
    // over by itself.
    let reflector = Reflector::bind("127.0.0.1:0".parse().unwrap()).expect("bind reflector");
    let addr = reflector.local_addr();
    let _handle = reflector.run();
    let mut f = Fixture::start_against(addr, |s| FakeVocoder::new(Duration::from_millis(2), s));
    let mut rec = Recording::start(&f);
    let talker = f.talker("W1ABC");

    talker.header(0x4A4A, "W1ABC");
    send_voice(&talker, 0x4A4A, 1..6, 2_000);
    rec.wait_for_ends(1);
    f.key(true);
    assert!(wait_until(|| f.session().state().ptt, 1_000), "keyed");
    f.key(false);
    assert!(wait_until(|| !f.session().state().ptt, 1_000), "unkeyed");
    send_voice(&talker, 0x4A4A, 6..11, 4_000);
    barrier_over(&talker, &mut rec, 2);

    assert_eq!(rec.edges(), TWO_OVERS);
    assert!(!rec.levels().contains(&4_000), "{:?}", rec.levels());
}

/// A session linked to a bare socket standing in for the reflector, so that a
/// test decides exactly what the session is sent. Returns the fixture, the
/// socket and the session's address.
fn linked_to_a_bare_socket() -> (Fixture, UdpSocket, SocketAddr) {
    let reflector = UdpSocket::bind("127.0.0.1:0").expect("bind hand-rolled reflector");
    reflector
        .set_read_timeout(Some(Duration::from_secs(2)))
        .expect("set read timeout");
    let addr = reflector.local_addr().expect("local addr");
    let answer = thread::spawn(move || {
        let mut buf = [0u8; 64];
        let (n, peer) = reflector.recv_from(&mut buf).expect("the link request");
        assert_eq!(n, 11);
        let mut ack = [0u8; 14];
        ack[..10].copy_from_slice(&buf[..10]);
        ack[10..].copy_from_slice(b"ACK\0");
        reflector.send_to(&ack, peer).expect("send ACK");
        (reflector, peer)
    });
    let f = Fixture::start_against(addr, |s| FakeVocoder::new(Duration::from_millis(2), s));
    let (reflector, session) = answer.join().expect("reflector thread");
    (f, reflector, session)
}

/// A reflector that drops us has disconnected us: nothing from before that is
/// picked up, whether the over had already been given up as abandoned when the
/// link went or was still current.
fn a_disconnect_stops_the_over_being_picked_up(after_abandonment: bool) {
    let (f, reflector, session) = linked_to_a_bare_socket();
    let send = |pkt: &DsvtPacket| {
        reflector.send_to(&pkt.encode(), session).expect("send");
    };
    let header = |stream_id, callsign| DsvtPacket::Header {
        stream_id,
        header: talker_header(callsign),
    };
    let disconnect = || {
        reflector
            .send_to(b"DISCONNECTED", session)
            .expect("send DISCONNECTED");
        assert!(wait_until(
            || f.session().state().link == LinkState::Failed,
            1_000
        ));
    };
    let mut rec = Recording::start(&f);

    send(&header(0x4B4B, "W1ABC"));
    for seq in 1..6 {
        send(&voice_frame(0x4B4B, seq, 2_000, false));
    }
    if after_abandonment {
        rec.wait_for_ends(1);
        disconnect();
    } else {
        disconnect();
        rec.wait_for_ends(1);
    }
    for seq in 6..11 {
        send(&voice_frame(0x4B4B, seq, 4_000, false));
    }
    send(&header(0x7E7E, "K2DEF"));
    send(&voice_frame(0x7E7E, 0, 1_000, true));
    rec.wait_for_ends(2);

    assert_eq!(rec.edges(), TWO_OVERS);
    assert!(!rec.levels().contains(&4_000), "{:?}", rec.levels());
}

#[test]
fn a_reflector_disconnect_forgets_the_abandoned_over() {
    a_disconnect_stops_the_over_being_picked_up(true);
}

#[test]
fn a_reflector_disconnect_keeps_a_current_over_from_being_picked_up() {
    a_disconnect_stops_the_over_being_picked_up(false);
}

/// A vocoder that stalls past the abandonment flush's deadline still holds
/// audio from before the gap when the over is picked up. It is thrown away,
/// not played or recorded as part of what came after.
#[test]
fn a_pick_up_discards_what_the_abandonment_flush_left_behind() {
    const BEFORE: i16 = 2_000;
    const AFTER: i16 = 4_000;

    let held = Arc::new(AtomicBool::new(true));
    let f = Fixture::start(|s| FakeVocoder {
        stall_decode: Arc::clone(&held),
        ..FakeVocoder::new(Duration::from_millis(2), s)
    });
    let mut audio = Recorder::new(&f.output_tap);
    let mut rec = Recording::start(&f);
    let talker = f.talker("W1ABC");

    talker.header(0x4D4D, "W1ABC");
    send_voice(&talker, 0x4D4D, 1..3, BEFORE);
    rec.wait_for_ends(1);
    // The recording closes only after the flush, so it has given up by now.
    assert_eq!(f.stats().2, 0, "the first flush must have given up");
    // The vocoder comes back, still holding both frames.
    held.store(false, Ordering::Relaxed);

    talker.send(&voice_frame(0x4D4D, 3, AFTER, false));
    rec.wait_for_ends(2);
    audio.drain();

    let second = rec
        .got
        .iter()
        .rposition(|e| matches!(e, FrameEvent::Start { .. }))
        .expect("the second recording");
    let stale = rec.got[second..]
        .iter()
        .filter(|e| matches!(e, FrameEvent::Pcm { pcm, .. } if pcm[0] == BEFORE))
        .count();
    assert_eq!(
        stale, 0,
        "audio from before the gap in the second recording"
    );
    assert!(!audio.has(BEFORE), "audio from before the gap was played");
    assert_eq!(
        rec.levels(),
        [BEFORE, BEFORE, AFTER],
        "the frame that picked the over up is not lost"
    );
}

/// Half a text message from before the gap must not join onto a half from
/// after it.
#[test]
fn a_text_message_is_not_joined_across_the_gap() {
    /// Frame `seq` of `stream_id` carrying `plain` scrambled slow data.
    fn text_frame(stream_id: u16, seq: u8, plain: [u8; 3], end: bool) -> DsvtPacket {
        let mut pkt = voice_frame(stream_id, seq, 2_000, end);
        if let DsvtPacket::Voice { slow_data, .. } = &mut pkt {
            *slow_data = std::array::from_fn(|i| plain[i] ^ astar_dstar::SCRAMBLE[i]);
        }
        pkt
    }

    let f = Fixture::start(|s| FakeVocoder::new(Duration::from_millis(2), s));
    let mut rec = Recording::start(&f);
    let talker = f.talker("W1ABC");

    // Three of the message's four chunks, and the first half of the fourth.
    talker.header(0x4C4C, "W1ABC");
    for chunk in 0..3u8 {
        talker.send(&text_frame(
            0x4C4C,
            chunk * 2 + 1,
            [0x40 + chunk, b'A', b'B'],
            false,
        ));
        talker.send(&text_frame(0x4C4C, chunk * 2 + 2, *b"CDE", false));
    }
    talker.send(&text_frame(0x4C4C, 7, [0x43, b'A', b'B'], false));
    rec.wait_for_ends(1);
    talker.send(&text_frame(0x4C4C, 8, *b"CDE", false));
    // The last chunk again, whole: the three from before the gap must not
    // complete it either.
    talker.send(&text_frame(0x4C4C, 9, [0x43, b'A', b'B'], false));
    talker.send(&text_frame(0x4C4C, 10, *b"CDE", true));
    rec.wait_for_ends(2);

    assert_eq!(rec.edges(), ["start W1ABC", "end", "start W1ABC", "end"]);
    assert_eq!(f.session().state().slow_text, None);
}
