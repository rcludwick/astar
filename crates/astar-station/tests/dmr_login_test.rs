// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.
//! `Station::test_dmr_login`: check a DMR password without linking.
//!
//! Every master here is a socket on `127.0.0.1`. The login test opens no
//! vocoder, and `dmr_connect` is only called with arguments it refuses before
//! it looks for one.

use astar_station::{Station, StationConfig, StationError};

const PASSWORD: &str = "passw0rd";
const RADIO_ID: u32 = 3_153_591;

fn test_station() -> Station {
    Station::with_backend_factory(
        StationConfig::default(),
        Box::new(|| Box::new(astar_audio::NullBackend::new())),
    )
}

/// The refusals `dmr_connect` makes, made here too and in the same words, with
/// the `dmr` feature on or off. The port is one nothing answers on, and none
/// of these gets as far as a socket.
#[test]
fn it_refuses_what_dmr_connect_refuses() {
    let station = test_station();
    for (system, id, password) in [
        ("", RADIO_ID, PASSWORD),
        ("   ", RADIO_ID, PASSWORD),
        ("brandmeister", RADIO_ID, PASSWORD),
        ("BrandMeister-3102", RADIO_ID, PASSWORD),
        ("brandmeister3102", RADIO_ID, PASSWORD),
        ("tgif", 0, PASSWORD),
        ("tgif", 0x0100_0000, PASSWORD),
        ("tgif", RADIO_ID, ""),
    ] {
        let tested = station
            .test_dmr_login(system, "127.0.0.1", 9, id, password.into())
            .expect_err("refused");
        let dialed = station
            .dmr_connect(
                system,
                "127.0.0.1",
                9,
                id,
                "KC0ABC",
                31_313,
                2,
                password.into(),
            )
            .expect_err("refused");
        assert!(matches!(tested, StationError::Dmr(_)), "{tested:?}");
        assert_eq!(tested.to_string(), dialed.to_string(), "{system:?} {id}");
        assert!(!format!("{tested} {tested:?}").contains(PASSWORD));
    }
}

#[cfg(not(feature = "dmr"))]
#[test]
fn without_the_feature_it_says_so() {
    let e = test_station()
        .test_dmr_login("tgif", "127.0.0.1", 9, RADIO_ID, PASSWORD.into())
        .expect_err("not compiled");
    assert!(
        matches!(e, StationError::Dmr(ref m) if m == "dmr support not compiled"),
        "{e:?}"
    );
}

#[cfg(feature = "dmr")]
mod with_dmr {
    use super::*;
    use astar_codec::ambe::{AmbeBackend, AmbeStream, ChannelFrame};
    use astar_console::{ConsoleConfig, ConsoleSession, DmrConfig, DmrLink};
    use astar_dmr::{DmrNetwork, Master, Timeslot};
    use astar_iax_core::frame::{Frame, FullFrame, encode, parse_lenient};
    use astar_iax_core::subclass::{FrameType, IaxCommand};
    use astar_iax_core::{Ies, Subclass};
    use astar_station::{CallMode, CallStatus, CodecPolicy, DmrLoginOutcome, LinkMode};
    use std::net::{SocketAddr, UdpSocket};
    use std::sync::{Arc, Mutex, mpsc};
    use std::time::{Duration, Instant};

    fn loopback() -> SocketAddr {
        "127.0.0.1:0".parse().expect("addr")
    }

    fn login(station: &Station, port: u16, password: &str) -> DmrLoginOutcome {
        station
            .test_dmr_login("tgif", "127.0.0.1", port, RADIO_ID, password.into())
            .expect("an outcome")
    }

    #[test]
    fn it_tells_a_right_password_from_a_wrong_one_and_the_station_stays_idle() {
        let master = Master::bind(loopback(), PASSWORD).expect("bind");
        let port = master.local_addr().port();
        let _running = master.run();
        let station = test_station();
        assert_eq!(login(&station, port, PASSWORD), DmrLoginOutcome::Accepted);
        let refused = login(&station, port, "wrong-one");
        assert_eq!(refused, DmrLoginOutcome::PasswordRefused);
        assert!(!format!("{refused:?}").contains("wrong-one"));
        let snap = station.snapshot();
        assert!(!snap.dmr_active);
        assert!(matches!(snap.status, CallStatus::Idle));
    }

    /// Both fail inside this host: a name with a NUL in it is refused before
    /// any lookup, and nothing can be sent to port 0.
    #[test]
    fn a_name_or_a_socket_that_fails_is_unreachable() {
        let station = test_station();
        assert_eq!(login(&station, 0, PASSWORD), DmrLoginOutcome::Unreachable);
        assert_eq!(
            station
                .test_dmr_login("tgif", "no\0name", 62031, RADIO_ID, PASSWORD.into())
                .expect("an outcome"),
            DmrLoginOutcome::Unreachable
        );
    }

    /// A node link is not `active`, so it is the case an exclusion check is
    /// most likely to miss.
    #[test]
    fn it_is_refused_while_a_link_is_live() {
        let peer = UdpSocket::bind(loopback()).expect("bind");
        let station = test_station();
        link_to(&station, &peer);
        assert_refused(&station);
    }

    fn link_to(station: &Station, peer: &UdpSocket) {
        station
            .link_connect_at(
                "1999",
                &peer.local_addr().expect("addr").to_string(),
                LinkMode::Monitor,
                "1998",
                "",
                CallMode::Standard,
                false,
            )
            .expect("link");
    }

    /// Port 9 would give an outcome, not an error, so an error means nothing
    /// was tried.
    fn assert_refused(station: &Station) {
        let e = station
            .test_dmr_login("tgif", "127.0.0.1", 9, RADIO_ID, PASSWORD.into())
            .expect_err("something is live");
        assert!(matches!(e, StationError::AlreadyConnected), "{e:?}");
    }

    /// A station whose session the test can reach, to put a call or a link on
    /// it without a registrar, a portal or a dongle.
    fn shared_station() -> (Station, Arc<Mutex<ConsoleSession>>) {
        let session = Arc::new(Mutex::new(ConsoleSession::new()));
        let station = Station::with_shared_session(
            StationConfig::default(),
            Arc::clone(&session),
            Box::new(|| Box::new(astar_audio::NullBackend::new())),
        );
        (station, session)
    }

    /// Decodes nothing: these links never carry voice.
    struct NoVoice;
    impl AmbeStream for NoVoice {
        fn submit_decode(&mut self, _frame: ChannelFrame) {}
        fn poll_decoded(&mut self) -> Option<[i16; 160]> {
            None
        }
        fn in_flight(&self) -> usize {
            0
        }
        fn submit_encode(&mut self, _pcm: [i16; 160]) {}
        fn poll_encoded(&mut self) -> Option<ChannelFrame> {
            None
        }
        fn in_flight_encoded(&self) -> usize {
            0
        }
    }

    /// Link to the master on `port`, as `dmr_connect` would with a dongle.
    fn dmr_link(session: &Mutex<ConsoleSession>, port: u16, password: &str) {
        let mut session = session.lock().expect("session");
        let audio = session
            .open_voice_route(None, None, || Box::new(astar_audio::NullBackend::new()))
            .expect("route");
        let link = DmrLink::connect_with_stream(
            DmrConfig {
                system: "tgif".into(),
                family: Some(DmrNetwork::Tgif),
                host: "127.0.0.1".into(),
                port,
                radio_id: RADIO_ID,
                callsign: "KC0ABC".into(),
                talkgroup: 31_313,
                timeslot: Timeslot::Ts2,
                password: password.into(),
            },
            audio,
            Box::new(NoVoice),
            AmbeBackend::Hardware,
        )
        .expect("link");
        session.dmr_adopt(link).expect("adopt");
    }

    /// Place an `AllStarLink` call to a node on this host that refuses it.
    fn refused_call(session: &Mutex<ConsoleSession>) {
        let node = UdpSocket::bind(loopback()).expect("bind");
        node.set_read_timeout(Some(Duration::from_secs(5)))
            .expect("timeout");
        session
            .lock()
            .expect("session")
            .connect(
                Box::new(astar_audio::NullBackend::new()),
                node.local_addr().expect("addr"),
                ConsoleConfig {
                    node: "1999".into(),
                    calling_node: "1999".into(),
                    secret: String::new(),
                    name: "login-test".into(),
                    input_device: None,
                    output_device: None,
                    codec_policy: CodecPolicy::default(),
                },
            )
            .expect("dial");
        let mut buf = [0u8; 4096];
        let (n, from) = node.recv_from(&mut buf).expect("the NEW");
        let Ok(Frame::Full(new)) = parse_lenient(&buf[..n]) else {
            panic!("a NEW is a full frame");
        };
        let mut reject = Vec::new();
        encode(
            &Frame::Full(Box::new(FullFrame {
                source_call: 21,
                dest_call: new.source_call,
                retransmission: false,
                timestamp: 0,
                oseqno: 0,
                iseqno: new.oseqno.wrapping_add(1),
                frame_type: FrameType::Iax,
                subclass: Subclass::Iax(IaxCommand::Reject),
                ies: Ies::empty(),
                payload: &[],
            })),
            &mut reject,
        )
        .expect("encode");
        node.send_to(&reject, from).expect("reject");
    }

    fn wait_for(station: &Station, what: &str, done: impl Fn(&CallStatus) -> bool) {
        let deadline = Instant::now() + Duration::from_secs(5);
        loop {
            let status = station.snapshot().status;
            if done(&status) {
                return;
            }
            assert!(Instant::now() < deadline, "never {what}: {status:?}");
            std::thread::sleep(Duration::from_millis(10));
        }
    }

    fn ended(status: &CallStatus) -> bool {
        matches!(
            status,
            CallStatus::Hangup { .. } | CallStatus::Failed { .. }
        )
    }

    /// The station keeps a link that ended until the next dial clears it. It
    /// is nobody's session any more, so it must not hold off the test, which
    /// is most wanted right after a login was refused. The test leaves it in
    /// place, so the app still has its failure to show.
    #[test]
    fn it_runs_after_a_master_refused_the_link() {
        let master = Master::bind(loopback(), PASSWORD).expect("bind");
        let port = master.local_addr().port();
        let _running = master.run();
        let (station, session) = shared_station();
        dmr_link(&session, port, "wrong-one");
        wait_for(&station, "refused", ended);

        assert_eq!(login(&station, port, PASSWORD), DmrLoginOutcome::Accepted);
        let snap = station.snapshot();
        assert!(ended(&snap.status), "{:?}", snap.status);
        assert_eq!(station.dmr_state().expect("kept").failure, Some("auth"));
    }

    #[test]
    fn it_is_refused_while_a_dmr_link_is_live_and_leaves_it_linked() {
        let master = Master::bind(loopback(), PASSWORD).expect("bind");
        let port = master.local_addr().port();
        let _running = master.run();
        let (station, session) = shared_station();
        dmr_link(&session, port, PASSWORD);
        assert_refused(&station);
        wait_for(&station, "linked", |s| *s == CallStatus::Answered);
        assert_refused(&station);
        assert_eq!(station.snapshot().status, CallStatus::Answered);
    }

    /// A dial holds the voice route while it opens the dongle, before there is
    /// any link to ask about.
    #[test]
    fn it_is_refused_while_a_dial_is_setting_up() {
        let (station, session) = shared_station();
        let _audio = session
            .lock()
            .expect("session")
            .open_voice_route(None, None, || Box::new(astar_audio::NullBackend::new()))
            .expect("route");
        assert_refused(&station);
    }

    #[test]
    fn it_runs_after_an_allstarlink_call_was_refused() {
        let master = Master::bind(loopback(), PASSWORD).expect("bind");
        let port = master.local_addr().port();
        let _running = master.run();
        let (station, session) = shared_station();
        refused_call(&session);
        wait_for(&station, "refused", ended);
        assert_eq!(login(&station, port, PASSWORD), DmrLoginOutcome::Accepted);
    }

    /// Why the check lives here, and the app doesn't just `disconnect` a
    /// station that reads as hung up: a node link never shows in `status`, so
    /// one can be up beside a call that ended, and `disconnect` would drop the
    /// engine the link runs on.
    #[test]
    fn a_link_beside_a_call_that_ended_is_still_live() {
        let peer = UdpSocket::bind(loopback()).expect("bind");
        let (station, session) = shared_station();
        link_to(&station, &peer);
        refused_call(&session);
        wait_for(&station, "refused", ended);
        assert_eq!(station.call_count(), 1, "the link");

        assert_refused(&station);
        assert_eq!(station.call_count(), 1, "and it is still there");

        station.disconnect();
        assert_eq!(station.call_count(), 0, "a disconnect ends the link too");
    }

    /// The master answers only once a snapshot has come back. If the test held
    /// the session lock while it waited, the snapshot would wait for the test
    /// and the test would end in `NoAnswer`.
    #[test]
    fn the_station_answers_while_the_test_waits_on_the_network() {
        let master = UdpSocket::bind(loopback()).expect("bind");
        master
            .set_read_timeout(Some(Duration::from_secs(10)))
            .expect("timeout");
        let port = master.local_addr().expect("addr").port();
        let station = test_station();
        std::thread::scope(|scope| {
            let (done, outcome) = mpsc::channel();
            let st = &station;
            scope.spawn(move || done.send(login(st, port, PASSWORD)));
            let mut buf = [0u8; 64];
            let (_, from) = master.recv_from(&mut buf).expect("the login");
            let _ = station.snapshot();
            let mut nak = b"MSTNAK".to_vec();
            nak.extend_from_slice(&RADIO_ID.to_be_bytes());
            master.send_to(&nak, from).expect("answer");
            assert_eq!(outcome.recv().expect("outcome"), DmrLoginOutcome::IdRefused);
        });
    }
}
