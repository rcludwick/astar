// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.
//! Hardware facts about the xombe stick (a Pico 2 emulating an AMBE-3000R).
//!
//! Every test is gated on `XOMBE_STICK_TESTS=1`. Without it each test prints
//! "skipping" and passes, which is what `just ci` sees. The stick is found
//! only by its full USB identity (2e8a:0009, maker `x0rro`, product
//! `xombe-stick`); no FTDI/DVstick or radio-interface port is ever opened,
//! and nothing here opens a port at 1200 baud (that reboots the stick into
//! its bootloader).
#![cfg(feature = "ambe-hw")]
#![allow(
    clippy::similar_names,
    clippy::cast_sign_loss,
    clippy::chunks_exact_to_as_chunks,
    clippy::cast_precision_loss,
    clippy::cast_possible_truncation,
    clippy::many_single_char_names,
    clippy::redundant_closure_for_method_calls
)]

use std::sync::{Mutex, MutexGuard, OnceLock};
use std::time::{Duration, Instant};

use ambe_thumbdv::packet::verstring_query;
use ambe_thumbdv::{
    Deframer, FRAME_SAMPLES, RawPacket, Response, SerialTransport, Transport, channel_in,
    dcmode_off, ecmode_off, gain_zero, init_encdec, parse_response, prodid_query, ratep_dstar,
    reset, speech_in,
};
use serialport::SerialPortType;

const BAUD: u32 = 460_800;
/// Test tone. A vocoder resynthesises a quantised pitch with its own phase
/// every frame, so one long coherent Goertzel smears; the check therefore
/// looks for the strongest bin in short (40 ms) windows instead.
const TONE_HZ: f64 = 300.0;
const REPLY_WINDOW: Duration = Duration::from_millis(300);

fn armed() -> bool {
    std::env::var("XOMBE_STICK_TESTS").is_ok_and(|v| v == "1")
}

fn hw_lock() -> MutexGuard<'static, ()> {
    static LOCK: OnceLock<Mutex<()>> = OnceLock::new();
    LOCK.get_or_init(|| Mutex::new(()))
        .lock()
        .unwrap_or_else(|e| e.into_inner())
}

/// The xombe stick's port, by full USB identity; `None` if absent or if two
/// match (refuse to guess).
fn xombe_port() -> Option<String> {
    let ports = serialport::available_ports().ok()?;
    let mut hits: Vec<String> = ports
        .into_iter()
        .filter_map(|p| match p.port_type {
            SerialPortType::UsbPort(u)
                if u.vid == 0x2E8A
                    && u.pid == 0x0009
                    && u.manufacturer
                        .as_deref()
                        .is_some_and(|m| m.trim().eq_ignore_ascii_case("x0rro"))
                    && u.product.as_deref().is_some_and(|n| {
                        n.trim().to_lowercase().replace('_', "-") == "xombe-stick"
                    }) =>
            {
                Some(p.port_name)
            }
            _ => None,
        })
        .collect();
    // macOS lists /dev/cu.* and /dev/tty.* for one device; prefer cu.
    if hits.iter().any(|h| h.contains("/dev/cu.")) {
        hits.retain(|h| h.contains("/dev/cu."));
    }
    if hits.len() == 1 { hits.pop() } else { None }
}

fn open_stick(baud: u32) -> SerialTransport {
    let port = xombe_port().expect("xombe stick not found (or two matched)");
    SerialTransport::open(&port, baud).expect("open xombe stick")
}

/// Send one packet, then read until `want` accepts a packet or 300 ms pass.
/// Returns the parsed packet and the raw bytes it was framed from.
fn transact(
    t: &mut SerialTransport,
    pkt: &[u8],
    want: impl Fn(&RawPacket) -> bool,
) -> Option<(RawPacket, Vec<u8>)> {
    t.send(pkt).expect("send");
    let mut d = Deframer::new();
    let mut raw = Vec::new();
    let end = Instant::now() + REPLY_WINDOW;
    let mut buf = [0u8; 512];
    while Instant::now() < end {
        let n = t
            .recv_some(&mut buf, Duration::from_millis(20))
            .expect("recv");
        raw.extend_from_slice(&buf[..n]);
        d.push(&buf[..n]);
        while let Some(p) = d.next_packet() {
            if want(&p) {
                // Raw bytes of exactly this packet: 4-byte header + payload.
                let len = 4 + p.payload.len();
                let start = raw.iter().position(|&b| b == 0x61).unwrap_or(0);
                let end = (start + len).min(raw.len());
                return Some((p.clone(), raw[start..end].to_vec()));
            }
        }
    }
    None
}

fn control_status(t: &mut SerialTransport, pkt: &[u8], field: u8) -> u8 {
    let (p, raw) = transact(t, pkt, |p| p.ptype == 0 && p.payload.contains(&field))
        .unwrap_or_else(|| panic!("no reply to {pkt:02X?}"));
    match parse_response(&p).expect("parse") {
        Response::Status { field: f, status } => {
            assert_eq!(f, field, "raw {raw:02X?}");
            status
        }
        other => panic!("expected status for field {field:#04x}, got {other:?}"),
    }
}

fn do_reset(t: &mut SerialTransport) -> Vec<u8> {
    let (_, raw) = transact(t, &reset(), |p| p.ptype == 0 && p.payload.contains(&0x39))
        .expect("no READY after RESET");
    raw
}

fn setup(t: &mut SerialTransport, rate: &[u8], rate_field: u8) {
    let ready = do_reset(t);
    assert_eq!(ready, [0x61, 0x00, 0x01, 0x00, 0x39], "READY bytes");
    assert_eq!(control_status(t, rate, rate_field), 0, "rate status");
    assert_eq!(control_status(t, &init_encdec(), 0x0B), 0, "init");
    assert_eq!(control_status(t, &ecmode_off(), 0x05), 0, "ecmode");
    assert_eq!(control_status(t, &dcmode_off(), 0x06), 0, "dcmode");
    assert_eq!(control_status(t, &gain_zero(), 0x4B), 0, "gain");
}

fn sine_frames(n: usize) -> Vec<[i16; FRAME_SAMPLES]> {
    (0..n)
        .map(|f| {
            let mut fr = [0i16; FRAME_SAMPLES];
            for (i, s) in fr.iter_mut().enumerate() {
                let k = (f * FRAME_SAMPLES + i) as f64;
                *s = (8000.0 * (2.0 * std::f64::consts::PI * TONE_HZ * k / 8000.0).sin()) as i16;
            }
            fr
        })
        .collect()
}

fn rms(pcm: &[i16]) -> f64 {
    (pcm.iter().map(|&s| f64::from(s).powi(2)).sum::<f64>() / pcm.len() as f64).sqrt()
}

/// Encode 50 sine frames; return each channel reply (bits, bytes).
fn encode_all(t: &mut SerialTransport) -> Vec<(u8, Vec<u8>)> {
    sine_frames(50)
        .iter()
        .map(|fr| {
            let (p, raw) =
                transact(t, &speech_in(fr), |p| p.ptype == 1).expect("no channel reply to speech");
            match parse_response(&p).expect("parse channel") {
                Response::Channel { bits, data } => {
                    let n = usize::from(bits).div_ceil(8);
                    let _ = raw;
                    (bits, data[..n].to_vec())
                }
                other => panic!("expected channel, got {other:?}"),
            }
        })
        .collect()
}

fn channel_packet(bits: u8, data: &[u8]) -> Vec<u8> {
    if bits == 72 {
        return channel_in(data.try_into().expect("9 bytes"));
    }
    // 61 <len16> 01 | 01 <bits> <bytes>
    let mut v = vec![0x61, 0x00, (2 + data.len()) as u8, 0x01, 0x01, bits];
    v.extend_from_slice(data);
    v
}

fn decode_all(t: &mut SerialTransport, frames: &[(u8, Vec<u8>)]) -> Vec<i16> {
    let mut pcm = Vec::new();
    for (bits, data) in frames {
        let (p, _) = transact(t, &channel_packet(*bits, data), |p| p.ptype == 2)
            .expect("no speech reply to channel");
        match parse_response(&p).expect("parse speech") {
            Response::Speech(s) => pcm.extend_from_slice(&s),
            other => panic!("expected speech, got {other:?}"),
        }
    }
    pcm
}

/// Round trip; returns the last 40 decoded frames.
fn round_trip(rate: &[u8], rate_field: u8, expect_bits: u8) -> Vec<i16> {
    let mut t = open_stick(BAUD);
    setup(&mut t, rate, rate_field);
    let enc = encode_all(&mut t);
    assert!(
        enc.iter().all(|(b, _)| *b == expect_bits),
        "channel bits {:?}",
        enc.iter().map(|(b, _)| *b).collect::<Vec<_>>()
    );
    let pcm = decode_all(&mut t, &enc);
    pcm[10 * FRAME_SAMPLES..].to_vec()
}

const WINDOW: usize = 320;

/// Goertzel power at `freq` of a Hann-windowed 320-sample block.
fn windowed_power(block: &[i16], freq: f64) -> f64 {
    let n = block.len() as f64;
    let w = 2.0 * std::f64::consts::PI * freq / 8000.0;
    let (mut s1, mut s2) = (0.0f64, 0.0f64);
    for (i, &x) in block.iter().enumerate() {
        let h = 0.5 - 0.5 * (2.0 * std::f64::consts::PI * i as f64 / (n - 1.0)).cos();
        let s0 = f64::from(x) * h + 2.0 * w.cos() * s1 - s2;
        s2 = s1;
        s1 = s0;
    }
    s1 * s1 + s2 * s2 - 2.0 * w.cos() * s1 * s2
}

/// Per 320-sample window, the strongest frequency from 100 to 2000 Hz in
/// 25 Hz steps. Returns the peaks (Hz), one per whole window.
fn window_peaks(pcm: &[i16]) -> Vec<f64> {
    pcm.chunks_exact(WINDOW)
        .map(|blk| {
            let mut best = (0.0, -1.0);
            let mut f = 100.0;
            while f <= 2000.0 {
                let p = windowed_power(blk, f);
                if p > best.1 {
                    best = (f, p);
                }
                f += 25.0;
            }
            best.0
        })
        .collect()
}

/// Fraction of windows whose peak is within +-50 Hz of `tone`, and the
/// peak histogram (Hz, window count).
fn tone_fraction(pcm: &[i16], tone: f64) -> (f64, Vec<(u32, usize)>) {
    let peaks = window_peaks(pcm);
    let mut hist: std::collections::BTreeMap<u32, usize> = std::collections::BTreeMap::default();
    for p in &peaks {
        *hist.entry(*p as u32).or_default() += 1;
    }
    let near = peaks.iter().filter(|p| (**p - tone).abs() <= 50.0).count();
    (near as f64 / peaks.len() as f64, hist.into_iter().collect())
}

/// Audible: rms above 1000 and the peak sits at the tone in >= 80% of windows.
fn audible(pcm: &[i16]) {
    let r = rms(pcm);
    let (frac, hist) = tone_fraction(pcm, TONE_HZ);
    eprintln!("rms={r:.1} peak-in-band={frac:.2} histogram(Hz->windows)={hist:?}");
    assert!(r > 1000.0, "rms {r} too low");
    assert!(
        frac >= 0.8,
        "only {frac:.2} of windows peak near {TONE_HZ} Hz: {hist:?}"
    );
}

macro_rules! gate {
    () => {
        if !armed() {
            eprintln!("skipping: set XOMBE_STICK_TESTS=1 with the xombe stick attached");
            return;
        }
        assert!(std::env::var_os("IAX_THUMBDV_PORT").is_none());
        let _g = hw_lock();
    };
}

#[test]
fn tone_check_helper_is_sound() {
    let sine = |hz: f64| -> Vec<i16> {
        (0..6400)
            .map(|k| {
                (8000.0 * (2.0 * std::f64::consts::PI * hz * f64::from(k) / 8000.0).sin()) as i16
            })
            .collect()
    };
    assert!(tone_fraction(&sine(300.0), TONE_HZ).0 >= 0.8);
    assert!(tone_fraction(&sine(1000.0), TONE_HZ).0 < 0.2);
    // Deterministic white-ish noise (xorshift).
    let mut x = 0x1234_5678u32;
    let noise: Vec<i16> = (0..6400)
        .map(|_| {
            x ^= x << 13;
            x ^= x >> 17;
            x ^= x << 5;
            ((x >> 16) as i16) / 4
        })
        .collect();
    assert!(tone_fraction(&noise, TONE_HZ).0 < 0.5);
}

#[test]
fn xombe_answers_reset_and_names_itself() {
    gate!();
    let mut t = open_stick(BAUD);
    let ready = do_reset(&mut t);
    assert_eq!(ready, [0x61, 0x00, 0x01, 0x00, 0x39]);
    let (p, raw) = transact(&mut t, &prodid_query(), |p| {
        p.ptype == 0 && p.payload.contains(&0x30)
    })
    .expect("no PRODID");
    assert_eq!(
        parse_response(&p).unwrap(),
        Response::ProdId("AMBE3000R".into())
    );
    eprintln!("PRODID raw: {raw:02X?}");
    let n = raw.len();
    assert_eq!(raw[n - 2], 0x2F, "parity field id");
    let x = raw[1..n - 1].iter().fold(0u8, |a, b| a ^ b);
    assert_eq!(raw[n - 1], x, "parity xor");
    let (p, raw) = transact(&mut t, &verstring_query(), |p| {
        p.ptype == 0 && p.payload.contains(&0x31)
    })
    .expect("no VERSTRING");
    match parse_response(&p).unwrap() {
        Response::Version(v) => eprintln!("VERSTRING: {v:?} raw {raw:02X?}"),
        other => panic!("{other:?}"),
    }
}

#[test]
fn xombe_dstar_round_trip_is_audible() {
    gate!();
    audible(&round_trip(&ratep_dstar(), 0x0A, 72));
}

#[test]
fn xombe_dmr_round_trip_is_audible() {
    gate!();
    let dmr = [
        0x61, 0x00, 0x0D, 0x00, 0x0A, 0x04, 0x31, 0x07, 0x54, 0x24, 0x00, 0x00, 0x00, 0x00, 0x00,
        0x6F, 0x48,
    ];
    assert_eq!(dmr.to_vec(), astar_codec::dmr::ratep_dmr());
    audible(&round_trip(&dmr, 0x0A, 72));
}

#[test]
fn xombe_ratet_34_round_trip_is_audible() {
    gate!();
    let ratet34 = [0x61, 0x00, 0x02, 0x00, 0x09, 0x22];
    audible(&round_trip(&ratet34, 0x09, 49));
}

#[test]
fn xombe_ratep_dn_is_accepted_but_silent() {
    gate!();
    let pcm = round_trip(&astar_codec::ysf::ratep_dn(), 0x0A, 49);
    let r = rms(&pcm);
    eprintln!("DN rms={r:.1}");
    assert!(r < 50.0, "DN RATEP was audible: rms {r}");
}

#[test]
fn xombe_answers_after_dtr_drop_and_reopen() {
    gate!();
    for i in 0..5 {
        let mut t = open_stick(BAUD);
        let raw = do_reset(&mut t);
        assert_eq!(raw, [0x61, 0x00, 0x01, 0x00, 0x39], "round {i}");
        drop(t);
    }
}

#[test]
fn xombe_answers_at_230400_too() {
    gate!();
    let mut t = open_stick(230_400);
    assert_eq!(do_reset(&mut t), [0x61, 0x00, 0x01, 0x00, 0x39]);
}

// ---- Engine-level tests: the engine's own open/pool/pipeline paths. ----
//
// The trust holds only the xombe stick's serial (plus a fake one in the
// fallback test), so nothing else can be opened.

use astar_codec::ambe::{
    AMBE_STREAM_MAX_IN_FLIGHT, AmbeBackend, ChannelFrame, VocoderMode, open_ambe_stream,
    vocoder_sticks,
};
use astar_codec::stick::{CHOSEN_STICK_MISSING, StickChoice};
use astar_codec::vocoder_trust::VocoderTrust;

/// The serial of the one attached xombe stick; fails on zero or two.
fn xombe_serial() -> String {
    let hits: Vec<_> = SerialTransport::list_candidates()
        .into_iter()
        .filter(|c| c.family == ambe_thumbdv::StickFamily::Xombe)
        .collect();
    assert_eq!(hits.len(), 1, "expected exactly one xombe stick");
    hits[0].serial.clone()
}

fn xombe_trust() -> VocoderTrust {
    VocoderTrust::new([xombe_serial()])
}

fn engine_round_trip(mode: VocoderMode, trust: &VocoderTrust) {
    let (mut s, backend) = open_ambe_stream(Some(AmbeBackend::Hardware), mode, trust)
        .expect("engine opened no stream on the xombe stick");
    assert_eq!(backend, AmbeBackend::Hardware);
    let deadline = Instant::now() + Duration::from_secs(20);

    let frames = sine_frames(50);
    let (mut next, mut enc): (usize, Vec<ChannelFrame>) = (0, Vec::new());
    while enc.len() < frames.len() {
        assert!(Instant::now() < deadline, "encode stalled at {}", enc.len());
        if next < frames.len() && s.in_flight_encoded() < AMBE_STREAM_MAX_IN_FLIGHT {
            s.submit_encode(frames[next]);
            next += 1;
        }
        match s.poll_encoded() {
            Some(f) => enc.push(f),
            None => std::thread::sleep(Duration::from_millis(1)),
        }
    }

    let (mut next, mut pcm): (usize, Vec<i16>) = (0, Vec::new());
    let mut got = 0;
    while got < enc.len() {
        assert!(Instant::now() < deadline, "decode stalled at {got}");
        if next < enc.len() && s.in_flight() < AMBE_STREAM_MAX_IN_FLIGHT {
            s.submit_decode(enc[next]);
            next += 1;
        }
        match s.poll_decoded() {
            Some(f) => {
                pcm.extend_from_slice(&f);
                got += 1;
            }
            None => std::thread::sleep(Duration::from_millis(1)),
        }
    }
    audible(&pcm[10 * FRAME_SAMPLES..]);
}

#[test]
fn engine_lists_the_xombe_with_its_kind() {
    gate!();
    let trust = xombe_trust();
    let report = vocoder_sticks(&trust);
    assert_eq!(report.rows.len(), 1);
    let row = &report.rows[0];
    assert!(row.attached);
    assert!(row.active);
    assert_eq!(row.kind.expect("kind").as_str(), "xombe-3000");
}

#[test]
fn engine_round_trip_dstar() {
    gate!();
    engine_round_trip(VocoderMode::Dstar, &xombe_trust());
}

#[test]
fn engine_round_trip_dmr() {
    gate!();
    engine_round_trip(VocoderMode::Dmr, &xombe_trust());
}

#[test]
fn engine_round_trip_ysf_dn() {
    gate!();
    engine_round_trip(VocoderMode::YsfDn, &xombe_trust());
}

#[test]
fn engine_with_a_chosen_missing_stick_falls_back_to_the_xombe() {
    gate!();
    let trust = VocoderTrust::new([xombe_serial(), "NOT-PLUGGED-IN".to_string()])
        .with_choice(StickChoice::Serial("NOT-PLUGGED-IN".into()));
    let report = vocoder_sticks(&trust);
    let want = CHOSEN_STICK_MISSING.replace("{serial}", "NOT-PLUGGED-IN");
    assert_eq!(report.notice.as_deref(), Some(want.as_str()));
    engine_round_trip(VocoderMode::Dstar, &trust);
}
