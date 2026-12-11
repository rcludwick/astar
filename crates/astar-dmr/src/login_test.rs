// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.
//! Checks a radio ID and password against a master without linking to it.
//!
//! A master decides about the password at the second step of the login:
//! `RPTL` → salt → `RPTK` → `RPTACK` or `MSTNAK`. [`test_login`] walks exactly
//! that far with the ordinary [`DmrFsm`]. Once the digest is accepted it says
//! goodbye (`RPTCL`) instead of sending the config packet, so the station is
//! never linked, never listed as connected and never sent any traffic.
//!
//! UDP loses packets, so a silent attempt is followed by one more from the
//! start. Each attempt has its own socket. A master answering the first login
//! late would otherwise hand the second attempt a salt it has already
//! replaced, and the digest built from that salt would come back as "wrong
//! password" for a password that is right.
//!
//! # Secrets
//!
//! The password is moved into the [`DmrFsm`] and dropped with it. No
//! [`LoginTest`] and no error carries it, and nothing here logs.

use std::io;
use std::net::{Ipv4Addr, Ipv6Addr, SocketAddr, UdpSocket};
use std::time::{Duration, Instant};

use crate::fsm::{DmrFsm, FailureStage, FsmAction, LinkState};
use crate::master::MAX_DATAGRAM;
use crate::wire::{self, ConfigFields, RadioId, Timeslot};

/// How long [`test_login`] waits on one attempt before starting over.
pub const LOGIN_TEST_TIMEOUT: Duration = Duration::from_secs(4);

/// The first login, and one more in case a packet was lost.
const ATTEMPTS: usize = 2;

/// What a master made of a login.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum LoginTest {
    /// The password is right.
    Accepted,
    /// The master refused the radio ID before asking for a password.
    IdRefused,
    /// The master knows the ID and refused the password.
    PasswordRefused,
    /// Neither attempt got a full answer.
    NoAnswer,
    /// The master said it is closing.
    Closed,
}

/// Tests `password` for `id` on the master at `addr`, then leaves.
///
/// Blocks for at most two attempts of [`LOGIN_TEST_TIMEOUT`].
///
/// # Errors
/// Whatever binding the socket, sending or receiving returns. Silence is not
/// an error: it is [`LoginTest::NoAnswer`].
pub fn test_login(addr: SocketAddr, id: RadioId, password: String) -> io::Result<LoginTest> {
    test_login_with_timeout(addr, id, password, LOGIN_TEST_TIMEOUT)
}

/// Like [`test_login`], but with a caller-supplied wait for each of the two
/// attempts, so a test of a silent master need not take eight seconds.
///
/// # Errors
/// As [`test_login`].
pub fn test_login_with_timeout(
    addr: SocketAddr,
    id: RadioId,
    password: String,
    per_attempt: Duration,
) -> io::Result<LoginTest> {
    // The config fields, talkgroup and slot only matter once linked, and this
    // never links: nothing built from them is sent.
    let mut fsm = DmrFsm::new(
        id,
        0,
        Timeslot::Ts1,
        ConfigFields::softclient("", ""),
        password,
    );
    for attempt in 1..=ATTEMPTS {
        let socket = open_socket(addr)?;
        match run_attempt(&socket, addr, &mut fsm, per_attempt)? {
            Some(outcome) => {
                if outcome == LoginTest::Accepted {
                    say_goodbye(&socket, addr, id);
                }
                return Ok(outcome);
            }
            // The master may have heard a login whose answer we never did.
            None if attempt == ATTEMPTS => say_goodbye(&socket, addr, id),
            None => {}
        }
    }
    Ok(LoginTest::NoAnswer)
}

/// A socket on an ephemeral port, in the address family of `addr`.
fn open_socket(addr: SocketAddr) -> io::Result<UdpSocket> {
    if addr.is_ipv4() {
        UdpSocket::bind((Ipv4Addr::UNSPECIFIED, 0))
    } else {
        UdpSocket::bind((Ipv6Addr::UNSPECIFIED, 0))
    }
}

/// Best effort: a master that misses it drops the login on its own timeout,
/// and the outcome is already known.
fn say_goodbye(socket: &UdpSocket, addr: SocketAddr, id: RadioId) {
    let _ = socket.send_to(&wire::close(id), addr);
}

/// One login from the top. `None` when `per_attempt` ran out.
fn run_attempt(
    socket: &UdpSocket,
    addr: SocketAddr,
    fsm: &mut DmrFsm,
    per_attempt: Duration,
) -> io::Result<Option<LoginTest>> {
    let started = Instant::now();
    for datagram in fsm.connect(started) {
        socket.send_to(&datagram, addr)?;
    }
    let mut buf = [0u8; MAX_DATAGRAM];
    loop {
        // One deadline for the whole attempt, so that datagrams which do not
        // count cannot stretch it.
        let left = per_attempt.saturating_sub(started.elapsed());
        if left.is_zero() {
            return Ok(None);
        }
        socket.set_read_timeout(Some(left))?;
        let n = match socket.recv_from(&mut buf) {
            Ok((n, from)) if from == addr => n,
            Ok(_) => continue,
            Err(e) if is_silence(&e) => continue,
            Err(e) => return Err(e),
        };
        let action = fsm.on_packet(&buf[..n], Instant::now());
        // The digest was accepted. `action` holds the config packet that would
        // go on to link the station, and it is dropped here unsent.
        if fsm.state() == LinkState::Configuring {
            return Ok(Some(LoginTest::Accepted));
        }
        match action {
            FsmAction::Send(datagram) => {
                socket.send_to(&datagram, addr)?;
            }
            FsmAction::Failed(stage) => return Ok(Some(refusal(stage))),
            FsmAction::None | FsmAction::Linked | FsmAction::Data(_) => {}
        }
    }
}

/// Read errors that mean "nothing yet". Windows reports an earlier datagram
/// that reached a closed port as a reset on the next read; that is a master
/// that is not answering, like any other.
fn is_silence(e: &io::Error) -> bool {
    matches!(
        e.kind(),
        io::ErrorKind::WouldBlock
            | io::ErrorKind::TimedOut
            | io::ErrorKind::Interrupted
            | io::ErrorKind::ConnectionReset
            | io::ErrorKind::ConnectionRefused
    )
}

/// The outcome for a login that failed at `stage`.
fn refusal(stage: FailureStage) -> LoginTest {
    match stage {
        FailureStage::Login => LoginTest::IdRefused,
        FailureStage::Auth => LoginTest::PasswordRefused,
        // `Closed` is the only one of these a login that stops before the
        // config packet can reach.
        FailureStage::Closed
        | FailureStage::Config
        | FailureStage::Session
        | FailureStage::Timeout => LoginTest::Closed,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::master::Master;
    use std::sync::atomic::{AtomicBool, Ordering};
    use std::sync::{Arc, Mutex};
    use std::thread::JoinHandle;

    const PASSWORD: &str = "passw0rd";
    const SALT: [u8; 4] = [0x0A, 0x7E, 0xD4, 0x98];
    /// Long enough that a loaded machine still answers inside it.
    const PATIENT: Duration = Duration::from_secs(4);
    /// For a test that has to sit an attempt out.
    const SHORT: Duration = Duration::from_secs(1);

    type Seen = Arc<Mutex<Vec<Vec<u8>>>>;

    fn id() -> RadioId {
        RadioId::new(3_153_591).expect("id")
    }

    fn loopback() -> SocketAddr {
        "127.0.0.1:0".parse().expect("addr")
    }

    fn tagged(tag: &[u8], tail: [u8; 4]) -> Vec<u8> {
        [tag, tail.as_slice()].concat()
    }

    /// A scripted master on 127.0.0.1 that records every datagram it is sent.
    struct Stub {
        addr: SocketAddr,
        seen: Seen,
        stop: Arc<AtomicBool>,
        thread: JoinHandle<()>,
    }

    impl Stub {
        /// `reply` gets the socket, the datagram and its sender.
        fn start(mut reply: impl FnMut(&UdpSocket, &[u8], SocketAddr) + Send + 'static) -> Stub {
            let socket = UdpSocket::bind(loopback()).expect("bind");
            socket
                .set_read_timeout(Some(Duration::from_millis(50)))
                .expect("timeout");
            let addr = socket.local_addr().expect("addr");
            let seen = Seen::default();
            let stop = Arc::new(AtomicBool::new(false));
            let thread = {
                let (seen, stop) = (Arc::clone(&seen), Arc::clone(&stop));
                std::thread::spawn(move || {
                    let mut buf = [0u8; MAX_DATAGRAM];
                    loop {
                        // Read before the wait, so everything sent before
                        // `finish` is drained before the thread leaves.
                        let stopping = stop.load(Ordering::SeqCst);
                        match socket.recv_from(&mut buf) {
                            Ok((n, from)) => {
                                seen.lock().expect("seen").push(buf[..n].to_vec());
                                reply(&socket, &buf[..n], from);
                            }
                            Err(_) if stopping => break,
                            Err(_) => {}
                        }
                    }
                })
            };
            Stub {
                addr,
                seen,
                stop,
                thread,
            }
        }

        /// Everything the stub was sent, once nothing more is waiting.
        fn finish(self) -> Vec<Vec<u8>> {
            self.stop.store(true, Ordering::SeqCst);
            self.thread.join().expect("stub thread");
            std::mem::take(&mut *self.seen.lock().expect("seen"))
        }
    }

    /// The command each datagram carries, `RPTCL` told apart from `RPTC`.
    fn commands(seen: &[Vec<u8>]) -> Vec<&'static str> {
        seen.iter()
            .map(|d| {
                ["RPTL", "RPTK", "RPTCL", "RPTC"]
                    .into_iter()
                    .find(|tag| d.starts_with(tag.as_bytes()))
                    .unwrap_or("other")
            })
            .collect()
    }

    /// Answer an `RPTK` the way a master holding `salt` would.
    fn judge(socket: &UdpSocket, datagram: &[u8], from: SocketAddr, salt: [u8; 4]) {
        let tag = if datagram[8..] == wire::auth_digest(salt, PASSWORD) {
            b"RPTACK"
        } else {
            b"MSTNAK"
        };
        let _ = socket.send_to(&tagged(tag, id().to_be_bytes()), from);
    }

    #[test]
    fn right_password_is_accepted_and_never_configures() {
        let stub = Stub::start(|socket, d, from| {
            if d.starts_with(b"RPTL") {
                let _ = socket.send_to(&tagged(b"RPTACK", SALT), from);
            } else if d.starts_with(b"RPTK") {
                judge(socket, d, from, SALT);
            }
        });
        let got = test_login_with_timeout(stub.addr, id(), PASSWORD.into(), PATIENT);
        assert_eq!(got.expect("io"), LoginTest::Accepted);
        let seen = stub.finish();
        assert_eq!(commands(&seen), ["RPTL", "RPTK", "RPTCL"]);
        assert_eq!(seen[2], wire::close(id()));
    }

    /// The same password, against the strict loopback master and through the
    /// public entry point.
    #[test]
    fn the_loopback_master_accepts_the_right_password() {
        let master = Master::bind(loopback(), PASSWORD).expect("bind");
        let addr = master.local_addr();
        let handle = master.run();
        let got = test_login(addr, id(), PASSWORD.into());
        assert_eq!(got.expect("io"), LoginTest::Accepted);
        assert_eq!(handle.auth_failures(), 0);
    }

    #[test]
    fn wrong_password_is_password_refused() {
        let master = Master::bind(loopback(), PASSWORD).expect("bind");
        let addr = master.local_addr();
        let handle = master.run();
        let got = test_login(addr, id(), "not-it".into());
        assert_eq!(got.expect("io"), LoginTest::PasswordRefused);
        assert_eq!(handle.auth_failures(), 1, "one refusal is final");
    }

    #[test]
    fn nothing_is_sent_after_a_refused_password() {
        let stub = Stub::start(|socket, d, from| {
            if d.starts_with(b"RPTL") {
                let _ = socket.send_to(&tagged(b"RPTACK", SALT), from);
            } else if d.starts_with(b"RPTK") {
                judge(socket, d, from, SALT);
            }
        });
        let got = test_login_with_timeout(stub.addr, id(), "not-it".into(), PATIENT);
        assert_eq!(got.expect("io"), LoginTest::PasswordRefused);
        assert_eq!(commands(&stub.finish()), ["RPTL", "RPTK"]);
    }

    #[test]
    fn a_nak_to_the_login_is_id_refused() {
        let stub = Stub::start(|socket, _, from| {
            let _ = socket.send_to(&tagged(b"MSTNAK", id().to_be_bytes()), from);
        });
        let got = test_login_with_timeout(stub.addr, id(), PASSWORD.into(), PATIENT);
        assert_eq!(got.expect("io"), LoginTest::IdRefused);
        assert_eq!(commands(&stub.finish()), ["RPTL"], "a refusal is final");
    }

    #[test]
    fn a_closing_master_is_closed() {
        let stub = Stub::start(|socket, _, from| {
            let mut closing = b"MSTCL".to_vec();
            closing.extend_from_slice(&id().to_be_bytes());
            let _ = socket.send_to(&closing, from);
        });
        let got = test_login_with_timeout(stub.addr, id(), PASSWORD.into(), PATIENT);
        assert_eq!(got.expect("io"), LoginTest::Closed);
        assert_eq!(commands(&stub.finish()), ["RPTL"]);
    }

    #[test]
    fn silence_is_no_answer_within_both_attempts() {
        let stub = Stub::start(|_, _, _| {});
        let started = Instant::now();
        let got = test_login_with_timeout(stub.addr, id(), PASSWORD.into(), SHORT);
        let took = started.elapsed();
        assert_eq!(got.expect("io"), LoginTest::NoAnswer);
        assert!(took >= SHORT * 2, "both attempts run: {took:?}");
        assert!(took < SHORT * 2 + Duration::from_secs(2), "{took:?}");
        assert_eq!(commands(&stub.finish()), ["RPTL", "RPTL", "RPTCL"]);
        assert!(
            LOGIN_TEST_TIMEOUT * 2 < Duration::from_secs(10),
            "a silent server is reported within ten seconds"
        );
    }

    /// The first `RPTK` goes unanswered. The second attempt logs in again and
    /// its digest is built from the second salt.
    #[test]
    fn one_lost_login_is_retried_with_a_fresh_salt() {
        let mut logins = 0u8;
        let stub = Stub::start(move |socket, d, from| {
            if d.starts_with(b"RPTL") {
                logins += 1;
                let _ = socket.send_to(&tagged(b"RPTACK", [logins; 4]), from);
            } else if d.starts_with(b"RPTK") && logins == 2 {
                judge(socket, d, from, [2; 4]);
            }
        });
        let got = test_login_with_timeout(stub.addr, id(), PASSWORD.into(), SHORT);
        assert_eq!(got.expect("io"), LoginTest::Accepted);
        let seen = stub.finish();
        assert_eq!(commands(&seen), ["RPTL", "RPTK", "RPTL", "RPTK", "RPTCL"]);
        assert_eq!(seen[1], wire::auth(id(), [1; 4], PASSWORD));
        assert_eq!(seen[3], wire::auth(id(), [2; 4], PASSWORD));
    }

    /// A master slower than one attempt answers the first login after the
    /// second has gone out. Its stale salt must not reach the second attempt:
    /// the digest would be wrong and the right password reported as refused.
    #[test]
    fn a_late_answer_to_the_first_login_does_not_spoil_the_second() {
        let mut first: Option<SocketAddr> = None;
        let stub = Stub::start(move |socket, d, from| {
            if d.starts_with(b"RPTL") {
                let Some(earlier) = first else {
                    first = Some(from);
                    return;
                };
                let _ = socket.send_to(&tagged(b"RPTACK", [1; 4]), earlier);
                let _ = socket.send_to(&tagged(b"RPTACK", [2; 4]), from);
            } else if d.starts_with(b"RPTK") {
                judge(socket, d, from, [2; 4]);
            }
        });
        let got = test_login_with_timeout(stub.addr, id(), PASSWORD.into(), SHORT);
        assert_eq!(got.expect("io"), LoginTest::Accepted);
        stub.finish();
    }

    /// A stranger who finds our port cannot refuse the login for the master.
    #[test]
    fn packets_from_another_address_are_ignored() {
        let stranger = UdpSocket::bind(loopback()).expect("bind");
        let stub = Stub::start(move |socket, d, from| {
            let _ = stranger.send_to(&tagged(b"MSTNAK", id().to_be_bytes()), from);
            if d.starts_with(b"RPTL") {
                let _ = socket.send_to(&tagged(b"RPTACK", SALT), from);
            } else if d.starts_with(b"RPTK") {
                judge(socket, d, from, SALT);
            }
        });
        let got = test_login_with_timeout(stub.addr, id(), PASSWORD.into(), PATIENT);
        assert_eq!(got.expect("io"), LoginTest::Accepted);
        stub.finish();
    }

    /// Nor can a stranger keep the test running past its time.
    #[test]
    fn a_stranger_cannot_stretch_an_attempt() {
        let stranger = UdpSocket::bind(loopback()).expect("bind");
        let stub = Stub::start(move |_, d, from| {
            if d.starts_with(b"RPTL") {
                let chatter = stranger.try_clone().expect("clone");
                std::thread::spawn(move || {
                    for _ in 0..100 {
                        let _ = chatter.send_to(b"noise", from);
                        std::thread::sleep(Duration::from_millis(50));
                    }
                });
            }
        });
        let started = Instant::now();
        let got = test_login_with_timeout(stub.addr, id(), PASSWORD.into(), SHORT);
        assert_eq!(got.expect("io"), LoginTest::NoAnswer);
        assert!(started.elapsed() < Duration::from_secs(4));
        stub.finish();
    }

    /// Port 0 cannot be sent to, so this fails on the host, not on a network.
    #[test]
    fn an_address_that_cannot_be_sent_to_is_an_error_without_the_password() {
        let e = test_login(loopback(), id(), PASSWORD.into()).expect_err("port 0");
        assert!(!format!("{e} {e:?}").contains(PASSWORD));
    }
}
