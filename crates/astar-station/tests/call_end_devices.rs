// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.
//! What a call that ends by itself does with the sound devices.
//!
//! The far end hanging up, or refusing the dial, must close the call's
//! microphone and speaker without waiting for `disconnect()`, and the mic
//! monitor must work straight after. The peers are UDP sockets on 127.0.0.1
//! and the backend counts its open streams, so no test touches a device.

use std::net::{SocketAddr, UdpSocket};
use std::sync::atomic::AtomicU64;
use std::sync::mpsc::{Receiver, Sender, TryRecvError, channel};
use std::sync::{Arc, Mutex, Weak};
use std::thread;
use std::time::{Duration, Instant};

use astar_audio::{
    AudioBackend, AudioError, DeviceInfo, InputSink, NullBackend, OutputSource, StreamConfig,
    StreamHandle,
};
use astar_console::{CallStatus, ConsoleConfig, ConsoleSession};
use astar_iax::{CallMode, CodecPolicy, LinkMode};
use astar_iax_core::frame::{Frame, FullFrame, Subclass, encode, parse_lenient};
use astar_iax_core::ie::Ies;
use astar_iax_core::subclass::{FrameType, IaxCommand};
use astar_station::{Station, StationConfig};

// ---- a backend that counts its streams ----------------------------------

#[derive(Default)]
struct Counts {
    /// The name of every input ever opened, in order.
    inputs_opened: Vec<String>,
    inputs_live: usize,
    outputs_live: usize,
    /// Streams that were closed while the session lock was held.
    closed_under_lock: usize,
}

#[derive(Clone)]
struct CountingBackend {
    null: NullBackend,
    counts: Arc<Mutex<Counts>>,
    session: Weak<Mutex<ConsoleSession>>,
}

struct CountedStream {
    backend: CountingBackend,
    input: bool,
}

impl StreamHandle for CountedStream {
    fn stop(self: Box<Self>) {}
    fn pause(&self) -> Result<(), AudioError> {
        Ok(())
    }
    fn resume(&self) -> Result<(), AudioError> {
        Ok(())
    }
}

impl Drop for CountedStream {
    fn drop(&mut self) {
        let locked = self
            .backend
            .session
            .upgrade()
            .is_some_and(|s| s.try_lock().is_err());
        let mut counts = self.backend.counts.lock().unwrap();
        counts.closed_under_lock += usize::from(locked);
        if self.input {
            counts.inputs_live -= 1;
        } else {
            counts.outputs_live -= 1;
        }
    }
}

impl AudioBackend for CountingBackend {
    fn devices(&self) -> Result<Vec<DeviceInfo>, AudioError> {
        self.null.devices()
    }
    fn default_input(&self) -> Option<DeviceInfo> {
        self.null.default_input()
    }
    fn default_output(&self) -> Option<DeviceInfo> {
        self.null.default_output()
    }
    fn open_input(
        &self,
        device: &DeviceInfo,
        _config: StreamConfig,
        _sink: Box<dyn InputSink>,
        _overruns: Arc<AtomicU64>,
    ) -> Result<Box<dyn StreamHandle>, AudioError> {
        let mut counts = self.counts.lock().unwrap();
        counts.inputs_opened.push(device.name.clone());
        counts.inputs_live += 1;
        Ok(Box::new(CountedStream {
            backend: self.clone(),
            input: true,
        }))
    }
    fn open_output(
        &self,
        _device: &DeviceInfo,
        _config: StreamConfig,
        _source: Box<dyn OutputSource>,
    ) -> Result<Box<dyn StreamHandle>, AudioError> {
        self.counts.lock().unwrap().outputs_live += 1;
        Ok(Box::new(CountedStream {
            backend: self.clone(),
            input: false,
        }))
    }
}

// ---- a far end on 127.0.0.1 ---------------------------------------------

const PEER_CALL: u16 = 21;

fn send(peer: &UdpSocket, to: SocketAddr, frame: FullFrame<'_>) {
    let mut bytes = Vec::new();
    encode(&Frame::Full(Box::new(frame)), &mut bytes).expect("encode");
    let _ = peer.send_to(&bytes, to);
}

fn frame(client: u16, oseqno: u8, iseqno: u8, cmd: IaxCommand, ies: Ies<'_>) -> FullFrame<'_> {
    FullFrame {
        source_call: PEER_CALL,
        dest_call: client,
        retransmission: false,
        timestamp: 0,
        oseqno,
        iseqno,
        frame_type: FrameType::Iax,
        subclass: Subclass::Iax(cmd),
        ies,
        payload: &[],
    }
}

/// Answer the dial, or refuse it with `refuse`. Then hang up when `end` says
/// so. Ends when the test drops its end of the channel.
#[allow(clippy::needless_pass_by_value)] // the thread owns its end of the channel
fn run_peer(peer: &UdpSocket, refuse: bool, end: Receiver<()>) {
    let mut buf = [0u8; 4096];
    let mut client: Option<(SocketAddr, u16, u8)> = None;
    let (mut challenged, mut settled) = (false, false);
    loop {
        match end.try_recv() {
            Ok(()) => {
                let (to, call, iseqno) = client.expect("a call to hang up");
                let ies = Ies {
                    cause: Some("far end left"),
                    ..Ies::empty()
                };
                send(peer, to, frame(call, 2, iseqno, IaxCommand::Hangup, ies));
            }
            Err(TryRecvError::Disconnected) => return,
            Err(TryRecvError::Empty) => {}
        }
        let Ok((n, from)) = peer.recv_from(&mut buf) else {
            continue; // the read timed out
        };
        let Ok(Frame::Full(got)) = parse_lenient(&buf[..n]) else {
            continue;
        };
        if matches!(got.subclass, Subclass::Iax(IaxCommand::Ack)) {
            continue;
        }
        let (call, next) = (got.source_call, got.oseqno.wrapping_add(1));
        client = Some((from, call, next));
        let ack = FullFrame {
            timestamp: got.timestamp,
            ..frame(call, got.iseqno, next, IaxCommand::Ack, Ies::empty())
        };
        send(peer, from, ack);
        match got.subclass {
            Subclass::Iax(IaxCommand::New) if !challenged => {
                challenged = true;
                let ies = Ies {
                    challenge: Some("c0ffee"),
                    authmethods: Some(2),
                    ..Ies::empty()
                };
                send(peer, from, frame(call, 0, next, IaxCommand::AuthReq, ies));
            }
            Subclass::Iax(IaxCommand::AuthRep) if !settled => {
                settled = true;
                if refuse {
                    let ies = Ies {
                        cause: Some("no such node"),
                        ..Ies::empty()
                    };
                    send(peer, from, frame(call, 1, next, IaxCommand::Reject, ies));
                } else {
                    let accept = frame(call, 1, next, IaxCommand::Accept, Ies::empty());
                    send(peer, from, accept);
                }
            }
            _ => {}
        }
    }
}

// ---- the rig ------------------------------------------------------------

struct Rig {
    station: Station,
    session: Arc<Mutex<ConsoleSession>>,
    backend: CountingBackend,
}

impl Rig {
    fn new() -> Self {
        let session = Arc::new(Mutex::new(ConsoleSession::new()));
        let backend = CountingBackend {
            null: NullBackend::with_inputs(&["in:a", "in:b"]),
            counts: Arc::default(),
            session: Arc::downgrade(&session),
        };
        let factory = backend.clone();
        let station = Station::with_shared_session(
            StationConfig::default(),
            Arc::clone(&session),
            Box::new(move || Box::new(factory.clone())),
        );
        Self {
            station,
            session,
            backend,
        }
    }

    /// Dial a peer of our own. Sending on the channel makes it hang up.
    fn dial(&self, refuse: bool) -> Sender<()> {
        let peer = UdpSocket::bind("127.0.0.1:0").expect("bind peer");
        peer.set_read_timeout(Some(Duration::from_millis(10)))
            .expect("read timeout");
        let addr = peer.local_addr().expect("peer address");
        let (hang_up, end) = channel();
        thread::spawn(move || run_peer(&peer, refuse, end));
        self.session
            .lock()
            .unwrap()
            .connect(
                Box::new(self.backend.clone()),
                addr,
                ConsoleConfig {
                    node: "55553".into(),
                    calling_node: "55553".into(),
                    secret: "allstar".into(),
                    name: "call-end-test".into(),
                    input_device: Some("in:a".into()),
                    output_device: None,
                    codec_policy: CodecPolicy::default(),
                },
            )
            .expect("the dial starts");
        hang_up
    }

    /// Dial and wait for the answer.
    fn call(&self) -> Sender<()> {
        let hang_up = self.dial(false);
        self.wait_for(|s| *s == CallStatus::Answered);
        hang_up
    }

    fn wait_for(&self, want: impl Fn(&CallStatus) -> bool) -> CallStatus {
        let deadline = Instant::now() + Duration::from_secs(20);
        loop {
            let status = self.station.snapshot().status;
            if want(&status) {
                return status;
            }
            assert!(Instant::now() < deadline, "still {status:?}");
            thread::sleep(Duration::from_millis(5));
        }
    }

    /// (inputs open now, outputs open now)
    fn live(&self) -> (usize, usize) {
        let counts = self.backend.counts.lock().unwrap();
        (counts.inputs_live, counts.outputs_live)
    }

    fn opened(&self) -> Vec<String> {
        self.backend.counts.lock().unwrap().inputs_opened.clone()
    }
}

fn hung_up(status: &CallStatus) -> bool {
    matches!(status, CallStatus::Hangup { .. })
}

// ---- the tests ----------------------------------------------------------

#[test]
fn a_far_end_hang_up_closes_the_devices_and_keeps_the_status() {
    let rig = Rig::new();
    let hang_up = rig.call();
    assert_eq!(
        rig.live(),
        (1, 1),
        "the call has its microphone and speaker"
    );

    hang_up.send(()).unwrap();
    let ended = rig.wait_for(hung_up);
    assert_eq!(rig.live(), (0, 0), "nothing stays open after the call");
    assert_eq!(
        rig.backend.counts.lock().unwrap().closed_under_lock,
        0,
        "closing a stream can stall, so it is never done under the session lock"
    );

    let CallStatus::Hangup { reason } = &ended else {
        unreachable!()
    };
    assert!(reason.contains("far end left"), "{reason}");
    let later = rig.station.snapshot();
    assert_eq!(later.status, ended, "the reason stays to be read");
    for level in [
        later.tx_level_db,
        later.rx_level_db,
        later.input_level_db,
        later.vox_level_db,
    ] {
        assert!((level + 60.0).abs() < f32::EPSILON, "silence: {level}");
    }

    rig.station.disconnect();
    assert_eq!(rig.station.snapshot().status, CallStatus::Idle);
    let _second = rig.call();
    assert_eq!(rig.live(), (1, 1), "the next call opens its own");
}

#[test]
fn the_monitor_opens_after_a_far_end_hang_up() {
    let rig = Rig::new();
    rig.call().send(()).unwrap();
    rig.wait_for(hung_up);

    rig.station.monitor_start(Some("in:b")).expect("monitor");
    assert_eq!(rig.station.monitor_input().as_deref(), Some("in:b"));
    assert_eq!(rig.opened(), ["in:a", "in:b"], "opened once");
    assert_eq!(rig.live().0, 1);
    rig.station.monitor_stop();
    assert_eq!(rig.live().0, 0);
}

#[test]
fn a_refused_dial_closes_the_devices_and_the_monitor_opens() {
    let rig = Rig::new();
    let _peer = rig.dial(true);
    let status = rig.wait_for(|s| matches!(s, CallStatus::Failed { .. }));
    assert_eq!(rig.live(), (0, 0));
    let CallStatus::Failed { reason } = &status else {
        unreachable!()
    };
    assert!(reason.contains("no such node"), "{reason}");

    rig.station.monitor_start(Some("in:a")).expect("monitor");
    assert_eq!(rig.opened(), ["in:a", "in:a"], "the call's, then ours");
    assert_eq!(rig.live().0, 1);
    assert_eq!(rig.station.snapshot().status, status);
}

#[test]
fn the_monitor_opens_nothing_while_a_call_is_dialing_or_live() {
    let rig = Rig::new();
    let peer = UdpSocket::bind("127.0.0.1:0").expect("bind a silent peer");
    rig.session
        .lock()
        .unwrap()
        .connect(
            Box::new(rig.backend.clone()),
            peer.local_addr().unwrap(),
            ConsoleConfig {
                node: "55553".into(),
                calling_node: "55553".into(),
                secret: String::new(),
                name: "call-end-test".into(),
                input_device: Some("in:a".into()),
                output_device: None,
                codec_policy: CodecPolicy::default(),
            },
        )
        .expect("the dial starts");
    assert_eq!(rig.station.snapshot().status, CallStatus::Dialing);
    rig.station.monitor_start(Some("in:b")).expect("a no-op");
    assert!(!rig.station.is_monitoring());
    rig.station.disconnect();

    let _hang_up = rig.call();
    rig.station.monitor_start(Some("in:b")).expect("a no-op");
    assert!(!rig.station.is_monitoring());
    assert_eq!(rig.opened(), ["in:a", "in:a"], "only the two calls' own");
}

/// Listening to the old microphone under the new one's name would be wrong,
/// and the new one cannot open until the call ends.
#[test]
fn asking_for_another_microphone_during_a_call_stops_the_old_monitor() {
    let rig = Rig::new();
    rig.station.monitor_start(Some("in:a")).expect("monitor");
    let hang_up = rig.call();
    rig.station.monitor_start(Some("in:a")).expect("the same");
    assert!(rig.station.is_monitoring(), "the same one is left alone");
    rig.station.monitor_start(Some("in:b")).expect("another");
    assert!(!rig.station.is_monitoring());
    assert_eq!(rig.live().0, 1, "the call's");

    hang_up.send(()).unwrap();
    rig.wait_for(hung_up);
    rig.station.monitor_start(Some("in:b")).expect("monitor");
    assert_eq!(rig.station.monitor_input().as_deref(), Some("in:b"));
}

/// A link's calls live in the same engine and may share the devices.
#[test]
fn a_link_survives_the_call_ending_and_keeps_the_devices_it_uses() {
    for (mode, left) in [(LinkMode::Monitor, (0, 1)), (LinkMode::Transceive, (1, 1))] {
        let rig = Rig::new();
        let hang_up = rig.call();
        let far = UdpSocket::bind("127.0.0.1:0").expect("bind a silent link");
        rig.station
            .link_connect_at(
                "1999",
                &far.local_addr().unwrap().to_string(),
                mode,
                "1998",
                "",
                CallMode::Standard,
                false,
            )
            .expect("link");
        assert_eq!(rig.station.call_count(), 2);

        hang_up.send(()).unwrap();
        rig.wait_for(hung_up);
        assert_eq!(rig.live(), left, "{mode:?}");
        assert!(rig.session.lock().unwrap().has_engine());
        assert_eq!(rig.station.call_count(), 1, "{mode:?}: the link's");
        assert_eq!(rig.station.link_roster().links.len(), 1, "{mode:?}");
    }
}

#[test]
fn a_key_held_through_the_end_does_not_carry_into_the_next_call() {
    let rig = Rig::new();
    let hang_up = rig.call();
    rig.station.set_ptt(true).expect("key");
    assert!(rig.station.snapshot().ptt);

    hang_up.send(()).unwrap();
    rig.wait_for(hung_up);
    assert_eq!(rig.station.ptt_snapshot().sources, 0, "released");
    assert!(!rig.station.snapshot().ptt, "and it stays so");
    assert!(
        rig.station.set_ptt(true).is_err(),
        "there is no call to key"
    );
    assert!(!rig.station.snapshot().ptt);

    rig.station.disconnect();
    let _second = rig.call();
    assert!(!rig.station.snapshot().ptt);
    assert_eq!(rig.station.ptt_snapshot().sources, 0);
}
