// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

//! An SSTV picture heard on an `AllStar` call keeps the packets it arrived
//! in. A caller on 127.0.0.1 plays the Robot 36 test recording into a
//! loopback node, as µ-law mini frames in real time, with two frames swapped
//! and one never sent. The output bus is pulled on a real clock with no
//! sound device, so the decoder hears what an operator would. Nothing here
//! leaves this machine and nothing is transmitted.
#![cfg(feature = "sstv")]

use std::net::{SocketAddr, UdpSocket};
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex, Once};
use std::thread;
use std::time::{Duration, Instant};

use std::sync::atomic::AtomicU64;

use astar_audio::pull_backend::{PullBackend, PullSink};
use astar_audio::stream::StreamHandle;
use astar_audio::{AudioError, DeviceInfo, InputSink, OutputSource, StreamConfig};
use astar_iax::{IncomingAuthPolicy, IncomingCallPolicy};
use astar_iax_core::Subclass;
use astar_iax_core::frame::{Frame, FullFrame, encode, is_media, parse_lenient};
use astar_iax_core::ie::Ies;
use astar_iax_core::subclass::{ControlSubclass, FrameType, IaxCommand, VoiceFormat};
use astar_record::pcap::read_pcap;
use astar_station::{
    AnswerPolicy, CallStatus, ConsoleSession, NodeConfig, OperatingMode, SstvConfig, SstvContext,
    Station, StationConfig,
};
use serde_json::Value;

const PEER_CALL: u16 = 13885;
const FRAME: usize = 160;
/// Frames of quiet before the picture: six seconds, so the caller is ahead
/// ([`AHEAD`]) before the packets kept with the picture begin.
const QUIET: usize = 300;
/// How far ahead of the node's playback the caller sends, in frames: two
/// seconds.
const AHEAD: usize = 100;

fn ms(n: u64) -> Duration {
    Duration::from_millis(n)
}

fn wait_for(secs: u64, mut f: impl FnMut() -> bool) -> bool {
    let deadline = Instant::now() + Duration::from_secs(secs);
    loop {
        if f() {
            return true;
        }
        if Instant::now() >= deadline {
            return false;
        }
        thread::sleep(ms(20));
    }
}

fn scratch(name: &str) -> PathBuf {
    let d = std::env::temp_dir().join(format!("astar-sstv-pkts-{}-{name}", std::process::id()));
    let _ = std::fs::remove_dir_all(&d);
    d
}

fn files(dir: &Path, ext: &str) -> Vec<PathBuf> {
    let Ok(entries) = std::fs::read_dir(dir) else {
        return Vec::new();
    };
    let mut out: Vec<PathBuf> = entries
        .flatten()
        .map(|e| e.path())
        .filter(|p| p.extension().is_some_and(|e| e == ext))
        .collect();
    out.sort();
    out
}

fn robot36() -> Vec<i16> {
    let path = PathBuf::from(env!("CARGO_MANIFEST_DIR"))
        .join("../astar-sstv/tests/fixtures/robot36-french-logo-8k.flac");
    let mut reader = claxon::FlacReader::open(path).expect("open flac");
    assert_eq!(reader.streaminfo().sample_rate, 8_000);
    reader
        .samples()
        .map(|s| i16::try_from(s.expect("sample")).expect("16-bit"))
        .collect()
}

fn enc(frame: &Frame<'_>) -> Vec<u8> {
    let mut b = Vec::new();
    encode(frame, &mut b).expect("encode");
    b
}

fn new_datagram() -> Vec<u8> {
    enc(&Frame::Full(Box::new(FullFrame {
        source_call: PEER_CALL,
        dest_call: 0,
        retransmission: false,
        timestamp: 0,
        oseqno: 0,
        iseqno: 0,
        frame_type: FrameType::Iax,
        subclass: Subclass::Iax(IaxCommand::New),
        ies: Ies {
            called_number: Some("s"),
            calling_number: Some("1001"),
            calling_name: Some("Test"),
            capability: Some(VoiceFormat::G711U.as_u32()),
            format: Some(VoiceFormat::G711U.as_u32()),
            version: Some(2),
            calltoken: Some(b""),
            ..Ies::empty()
        },
        payload: &[],
    })))
}

/// Acknowledge everything the node sends, without waiting. True when its
/// ANSWER was among it.
fn pump_acks(sock: &UdpSocket, node: SocketAddr) -> bool {
    let mut buf = [0u8; 4096];
    let mut answered = false;
    loop {
        let Ok((n, _)) = sock.recv_from(&mut buf) else {
            return answered;
        };
        let Ok(Frame::Full(f)) = parse_lenient(&buf[..n]) else {
            continue;
        };
        answered |= f.subclass == Subclass::Control(ControlSubclass::Answer);
        if !matches!(f.subclass, Subclass::Iax(IaxCommand::Ack)) {
            let ack = enc(&Frame::Full(Box::new(FullFrame {
                source_call: PEER_CALL,
                dest_call: f.source_call,
                retransmission: false,
                timestamp: f.timestamp,
                oseqno: f.iseqno,
                iseqno: f.oseqno.wrapping_add(1),
                frame_type: FrameType::Iax,
                subclass: Subclass::Iax(IaxCommand::Ack),
                ies: Ies::empty(),
                payload: &[],
            })));
            let _ = sock.send_to(&ack, node);
        }
    }
}

/// No microphone, and an output bus pulled on a real clock.
struct PulledOutput {
    input: astar_audio::NullBackend,
    output: PullBackend,
}

impl astar_audio::AudioBackend for PulledOutput {
    fn devices(&self) -> Result<Vec<DeviceInfo>, AudioError> {
        let mut all = self.input.devices()?;
        all.extend(self.output.devices()?);
        Ok(all)
    }
    fn default_input(&self) -> Option<DeviceInfo> {
        self.input.default_input()
    }
    fn default_output(&self) -> Option<DeviceInfo> {
        self.output.default_output()
    }
    fn open_input(
        &self,
        device: &DeviceInfo,
        config: StreamConfig,
        sink: Box<dyn InputSink>,
        overruns: Arc<AtomicU64>,
    ) -> Result<Box<dyn StreamHandle>, AudioError> {
        self.input.open_input(device, config, sink, overruns)
    }
    fn open_output(
        &self,
        device: &DeviceInfo,
        config: StreamConfig,
        source: Box<dyn OutputSource>,
    ) -> Result<Box<dyn StreamHandle>, AudioError> {
        self.output.open_output(device, config, source)
    }
}

/// Run this thread ahead of ordinary work, as the system runs a sound card's.
///
/// The app's output is pulled by a real-time audio thread, which a busy
/// machine doesn't hold up. The thread that stands in for it here is an
/// ordinary one, and beside other tests it was held up for 100 to 200 ms at
/// a time. The mixer skips what is that overdue, so the picture's header was
/// heard with holes in it and no picture started. The far end needs the same:
/// it is another machine, not one short of processor time.
///
/// Only macOS lets a program ask for this without special rights; elsewhere
/// the thread stays an ordinary one.
fn run_as_audio() {
    #[cfg(target_os = "macos")]
    // SAFETY: takes no pointer, and changes only the calling thread.
    let refused = unsafe {
        libc::pthread_set_qos_class_self_np(libc::qos_class_t::QOS_CLASS_USER_INTERACTIVE, 0)
    };
    #[cfg(target_os = "macos")]
    assert_eq!(refused, 0, "audio priority");
}

/// A loopback node whose output bus is pulled on a real clock.
fn node_station() -> Station {
    let cfg = StationConfig {
        mode: OperatingMode::Node,
        node: Some(NodeConfig {
            bind: "127.0.0.1:0".parse().unwrap(),
            policy: IncomingCallPolicy {
                auth: IncomingAuthPolicy::Off,
                ..IncomingCallPolicy::default()
            },
            answer: AnswerPolicy::Auto,
            register: None,
            max_calls: 4,
            allowlist: None,
        }),
        ..StationConfig::default()
    };
    // Called on the pull thread, every tick.
    let asked = Once::new();
    let sink: PullSink = Arc::new(move |_| asked.call_once(run_as_audio));
    let station = Station::with_shared_session(
        cfg,
        Arc::new(Mutex::new(ConsoleSession::new())),
        Box::new(move || {
            Box::new(PulledOutput {
                input: astar_audio::NullBackend::new(),
                output: PullBackend::new(Arc::clone(&sink)),
            })
        }),
    );
    // No jitter buffer: audio plays in the order it arrives, and none is
    // skipped for being late. These tests are about the packets kept with a
    // picture, and one frame skipped in its one-second header means no
    // picture. The buffer has its own tests, on a clock they control.
    station.set_rx_jitter(false, 0, 0);
    station
}

struct Caller {
    sock: UdpSocket,
    node: SocketAddr,
}

/// Dial the node. From here on the caller has to keep acknowledging what the
/// node sends, or after about 15 s the node takes it for gone and hangs up.
/// So have the audio ready first ([`on_the_wire`]) and play it at once:
/// preparing it takes longer than that on a very busy machine.
fn answered_caller(station: &Station) -> Caller {
    run_as_audio();
    let node = station.node_bind_addr().expect("node listener bound");
    let sock = UdpSocket::bind("127.0.0.1:0").unwrap();
    sock.set_read_timeout(Some(ms(20))).unwrap();
    sock.send_to(&new_datagram(), node).unwrap();
    // Wait for the ANSWER itself, as a real caller does. The station's status
    // says "answered" as soon as it decides to, which can be before the node
    // has sent its ACCEPT and settled the codec. Reading the status is also
    // what lets the station answer, so it is read on every pass.
    let mut answered = false;
    assert!(
        wait_for(5, || {
            let taken = station.snapshot().status == CallStatus::Answered;
            answered |= pump_acks(&sock, node);
            taken && answered
        }),
        "the loopback call must be answered"
    );
    sock.set_nonblocking(true).unwrap();
    Caller { sock, node }
}

/// The Robot 36 recording with [`QUIET`] frames of quiet before it and three
/// seconds after, as the µ-law mini frames a caller sends.
fn on_the_wire() -> Vec<Vec<u8>> {
    let mut audio = vec![0i16; QUIET * FRAME];
    audio.extend(robot36());
    audio.extend(std::iter::repeat_n(0, 3 * 8_000));
    audio
        .chunks(FRAME)
        .enumerate()
        .map(|(i, pcm)| {
            let stamp = u16::try_from((40 + i * 20) % 65_536).unwrap();
            let mut b = PEER_CALL.to_be_bytes().to_vec();
            b.extend_from_slice(&stamp.to_be_bytes());
            b.extend(pcm.iter().map(|&x| astar_codec::g711::ulaw_encode(x)));
            b.resize(4 + FRAME, 0xff);
            b
        })
        .collect()
}

impl Caller {
    /// Send `frames`, one every 20 ms on a deadline clock, and check that
    /// the call lasted. Frames `swap` and `swap + 1` go the wrong way round;
    /// frame `lost` (if any) is never sent.
    ///
    /// The opening quiet goes out faster than that, until the caller is
    /// [`AHEAD`] frames ahead of what the node plays, and it stays there. The
    /// node's network threads are ordinary ones, and on a busy machine they
    /// are held up for half a second at a time. With two seconds in hand that
    /// leaves no hole in what is heard. See also [`node_station`].
    fn play(
        &self,
        station: &Station,
        frames: &[Vec<u8>],
        swap: Option<usize>,
        lost: Option<usize>,
    ) {
        let mut order: Vec<usize> = (0..frames.len()).collect();
        if let Some(k) = swap {
            order.swap(k, k + 1);
        }
        let start = Instant::now();
        for (slot, &i) in order.iter().enumerate() {
            let due = start + ms(20) * u32::try_from(slot - AHEAD.min(slot / 2)).unwrap();
            if let Some(wait) = due.checked_duration_since(Instant::now()) {
                thread::sleep(wait);
            }
            if Some(i) != lost {
                self.sock.send_to(&frames[i], self.node).unwrap();
            }
            pump_acks(&self.sock, self.node);
        }
        assert_eq!(
            station.snapshot().status,
            CallStatus::Answered,
            "the call must last as long as the picture"
        );
    }
}

fn sstv_on(station: &Station, dir: &Path) {
    station
        .sstv_configure(Some(SstvConfig {
            dir: dir.to_path_buf(),
            utc_offset_secs: 0,
        }))
        .unwrap();
    station.sstv_set_context(SstvContext {
        network: "AllStar".to_owned(),
        target: "1999".to_owned(),
        talker: Some("N0CALL".to_owned()),
    });
}

/// Wait until every picture that started has been reported.
///
/// The picture is decoded twice, once from what was heard and once from its
/// packets, and each decode takes anything from two seconds to many minutes,
/// depending on the core it gets and what else is running. So how long it
/// takes says nothing. What counts is that it ends: the wait lasts while a
/// decode or a save is under way, and is over the moment none is. The time
/// limit is only for a decode that never returns.
fn wait_until_reported(station: &Station) {
    let stuck = Instant::now() + Duration::from_secs(60 * 60);
    while station.sstv_busy_for_test() {
        assert!(
            Instant::now() < stuck,
            "a picture is stuck: {:?}",
            station.sstv_state()
        );
        thread::sleep(ms(20));
    }
}

#[test]
fn an_allstar_picture_keeps_its_packets_beside_the_png() {
    let dir = scratch("kept");
    let frames = on_the_wire();
    let station = node_station();
    sstv_on(&station, &dir);
    let caller = answered_caller(&station);

    // Swapped and lost frames both inside the picture.
    let swap = QUIET + 600;
    let lost = QUIET + 1_100;
    caller.play(&station, &frames, Some(swap), Some(lost));

    let heard = station.snapshot();
    assert!(
        wait_for(20, || station.sstv_state().seq > 0),
        "no picture started, with {} underruns: {:?}",
        heard.rx_underruns,
        station.sstv_state()
    );
    wait_until_reported(&station);
    let state = station.sstv_state();
    assert!(
        state.last.as_ref().is_some_and(|l| !l.lost),
        "the picture was lost: {state:?}"
    );
    let newest = state.last.clone().unwrap();
    assert_eq!(newest.mode, "Robot 36");
    assert!(state.error.is_none(), "{:?}", state.error);
    let png = PathBuf::from(newest.file.expect("saved"));
    let pcap = png.with_extension("pcap");
    assert!(pcap.exists(), "the packets beside {}", png.display());
    assert_eq!(files(&dir, "png").len(), 1);
    assert_eq!(files(&dir, "pcap"), vec![pcap.clone()]);

    let packets = read_pcap(&std::fs::read(&pcap).unwrap()).expect("a whole pcap");
    assert!(packets.iter().all(|p| is_media(&p.payload)), "voice only");
    // The picture is about 36 s of 20 ms frames, and the window reaches
    // a few seconds before its header.
    assert!(packets.len() > 1_700, "{} packets", packets.len());
    assert!(
        packets.windows(2).all(|w| w[0].ts_ns <= w[1].ts_ns),
        "in arrival order"
    );

    let lines: Vec<Value> = std::fs::read_to_string(dir.join("pictures.jsonl"))
        .unwrap()
        .lines()
        .map(|l| serde_json::from_str(l).unwrap())
        .collect();
    assert_eq!(lines.len(), 1);
    let line = &lines[0];
    assert_eq!(line["codec"], "ulaw");
    assert_eq!(line["packets"], pcap.file_name().unwrap().to_str().unwrap());
    let source = line["source"].as_str().expect("a source");
    assert!(source == "live" || source == "packets", "{source}");
    eprintln!("kept the {source} decode from {} packets", packets.len());

    station.disconnect();
    station.sstv_configure(None).unwrap();
    let _ = std::fs::remove_dir_all(&dir);
}

/// SSTV on, then off, then the same picture the test above keeps: with
/// the decoder and its packet tap gone, nothing is written. Were either
/// left in place, the picture and its packets would land in `dir`.
#[test]
fn with_sstv_off_no_packets_are_kept() {
    let dir = scratch("off");
    let frames = on_the_wire();
    let station = node_station();
    sstv_on(&station, &dir);
    station.sstv_configure(None).unwrap();
    let caller = answered_caller(&station);
    caller.play(&station, &frames, None, None);
    // A decoder left in place would have started the picture by now, long
    // before it could finish one.
    let landed = wait_for(20, || {
        let state = station.sstv_state();
        state.seq > 0 || state.last.is_some() || !files(&dir, "png").is_empty()
    });
    station.disconnect();
    assert!(!landed, "nothing decoded: {:?}", station.sstv_state());
    assert_eq!(files(&dir, "pcap"), Vec::<PathBuf>::new());
    assert_eq!(files(&dir, "png"), Vec::<PathBuf>::new());
    let _ = std::fs::remove_dir_all(&dir);
}
