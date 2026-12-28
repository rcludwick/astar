// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.
//! Offline tests of the C-ABI, exercised through the `rlib` crate-type by
//! calling the `extern "C"` functions directly. No network, no fixed ports,
//! no hardware: only handle lifecycle, idle snapshots, null-guards, and error
//! codes are covered (live dial is manual parrot acceptance).

use std::ffi::{CStr, CString};
use std::ptr;

use astar_sys::*;

fn null_config() -> IaxConfig {
    IaxConfig {
        input: ptr::null(),
        output: ptr::null(),
        portal_user: ptr::null(),
        portal_pass: ptr::null(),
        portal_node: ptr::null(),
        secret: ptr::null(),
        codec_policy: ptr::null(),
        app_client_id: ptr::null(),
        portal_auth: 0,
    }
}

// --- iax-3e53: codec_policy config string at construction ---

#[test]
fn codec_policy_null_empty_and_default_construct() {
    // NULL (covered by null_config everywhere), "", and "default" all select
    // the library default policy — construction succeeds.
    for policy in ["", "default"] {
        let c = CString::new(policy).unwrap();
        let cfg = IaxConfig {
            codec_policy: c.as_ptr(),
            ..null_config()
        };
        let st = unsafe { iax_station_new(std::ptr::from_ref(&cfg)) };
        assert!(!st.is_null(), "policy string {policy:?} must construct");
        unsafe { iax_station_free(st) };
    }
}

#[test]
fn codec_policy_documented_strings_construct() {
    for policy in ["ulaw_only", "allow_slin", "prefer_slin", "prefer_slin16"] {
        let c = CString::new(policy).unwrap();
        let cfg = IaxConfig {
            codec_policy: c.as_ptr(),
            ..null_config()
        };
        let st = unsafe { iax_station_new(std::ptr::from_ref(&cfg)) };
        assert!(!st.is_null(), "policy string {policy:?} must construct");
        unsafe { iax_station_free(st) };
    }
}

#[test]
fn codec_policy_invalid_string_fails_construction() {
    // An unknown policy string must fail construction (NULL), not silently
    // fall back to the default.
    for bad in ["opus", "slin16", "PREFER_SLIN16", "prefer_slin16 "] {
        let c = CString::new(bad).unwrap();
        let cfg = IaxConfig {
            codec_policy: c.as_ptr(),
            ..null_config()
        };
        let st = unsafe { iax_station_new(std::ptr::from_ref(&cfg)) };
        assert!(st.is_null(), "policy string {bad:?} must fail construction");
    }
}

// --- IaxConfig.portal_auth: the AllStarLink sign-in method ---

#[test]
fn portal_auth_documented_values_construct_and_others_fail() {
    for v in [
        IAX_PORTAL_AUTH_WT_FIRST,
        IAX_PORTAL_AUTH_APPAUTH_FIRST,
        IAX_PORTAL_AUTH_APPAUTH_ONLY,
        IAX_PORTAL_AUTH_WT_ONLY,
    ] {
        let cfg = IaxConfig {
            portal_auth: v,
            ..null_config()
        };
        let st = unsafe { iax_station_new(std::ptr::from_ref(&cfg)) };
        assert!(!st.is_null(), "portal_auth {v} must construct");
        unsafe { iax_station_free(st) };
    }
    assert_eq!(
        IAX_PORTAL_AUTH_WT_FIRST, 0,
        "a zeroed struct keeps WT first"
    );
    for bad in [-1, 4, 99] {
        let cfg = IaxConfig {
            portal_auth: bad,
            ..null_config()
        };
        let st = unsafe { iax_station_new(std::ptr::from_ref(&cfg)) };
        assert!(st.is_null(), "portal_auth {bad} must fail construction");
    }
}

#[test]
fn set_portal_auth_accepts_the_four_values_and_refuses_others() {
    let cfg = null_config();
    let st = unsafe { iax_station_new(std::ptr::from_ref(&cfg)) };
    assert!(!st.is_null());
    for v in 0..=3 {
        assert_eq!(unsafe { iax_station_set_portal_auth(st, v) }, IAX_OK, "{v}");
    }
    assert_eq!(
        unsafe { iax_station_set_portal_auth(st, 7) },
        IAX_ERR_INVALID
    );
    assert_eq!(
        unsafe { iax_station_set_portal_auth(std::ptr::null_mut(), 0) },
        IAX_ERR_NULL
    );
    unsafe { iax_station_free(st) };
}

// --- Task 3.2: handle lifecycle ---

#[test]
fn new_then_free() {
    let cfg = null_config();
    let st = unsafe { iax_station_new(std::ptr::from_ref(&cfg)) };
    assert!(!st.is_null());
    unsafe { iax_station_free(st) };
}

#[test]
fn new_with_null_config_is_null() {
    let st = unsafe { iax_station_new(ptr::null()) };
    assert!(st.is_null());
}

#[test]
fn free_null_is_noop() {
    unsafe { iax_station_free(ptr::null_mut()) };
}

// --- Task 3.3: snapshot fill + error codes ---

#[test]
// One poisoned literal per `IaxState` field, so the length is the struct's.
#[allow(clippy::too_many_lines)]
fn snapshot_fills_idle_state() {
    let cfg = null_config();
    let st = unsafe { iax_station_new(std::ptr::from_ref(&cfg)) };
    // Pre-poison the struct so we can prove it is overwritten.
    let mut state = IaxState {
        status: IaxStatus::Hangup,
        ptt: true,
        remote_ptt: true,
        tx_db: 0.0,
        rx_db: 0.0,
        input_db: 0.0,
        rtt_ms: 99,
        mode: IaxMode::Node,
        tx_reanchors: 7,
        tx_capture_overruns: 11,
        rx_underruns: 13,
        rx_jitter_ms: 17,
        rx_jb_depth_ms: 19,
        rx_frames_lost: 23,
        rx_frames_late: 29,
        rx_frames_ooo: 31,
        rx_jb_enabled: false,
        rx_jb_min_ms: 1,
        rx_jb_max_ms: 2,
        denoise_chain: IaxDenoiseChain::NotCapturing,
        denoise_device_rate: 0,
        denoise_live: false,
        negotiated_format: 64,
        dtmf_played: 5,
        dtmf_total: 9,
        m17_available: true,
        m17_active: true,
        dstar_available: true,
        dstar_active: true,
        ysf_available: true,
        ysf_active: true,
        nxdn_available: true,
        nxdn_active: true,
        dmr_available: true,
        dmr_active: true,
        p25_available: true,
        p25_active: true,
        echolink_available: false,
        echolink_active: true,
        echolink_logged_in: true,
        speaker_stopped: true,
        mic_stopped: true,
        ptt_sources: 0x1F,
        ptt_latched: 0x1F,
        ptt_forced_seq: 77,
        ptt_forced_sources: 0x1F,
        ptt_forced_reason: 9,
        ptt_tx_timeout_ms: 1,
        vox_db: 0.0,
    };
    let rc = unsafe { iax_station_snapshot(st, std::ptr::from_mut(&mut state)) };
    assert_eq!(rc, IAX_OK);
    assert!(matches!(state.status, IaxStatus::Idle));
    assert!(!state.ptt);
    assert!(!state.remote_ptt);
    // iax-f2b8 Task 5: a never-connected station never reports a live M17
    // session, proving the field is overwritten from the pre-poisoned value.
    assert!(!state.m17_active);
    // iax-4c8e: likewise for D-Star. `dstar_available` is deliberately NOT
    // asserted here — it reports whether a ThumbDV is plugged into the
    // machine running the test, which is not ours to pin.
    assert!(!state.dstar_active);
    // astar-e7b3: and for YSF. `ysf_available` is skipped for the same
    // reason `dstar_available` is — both read the one ThumbDV probe, and
    // whether a dongle is plugged into the machine running this test is not
    // ours to pin.
    assert!(!state.ysf_active);
    // iax-b9c2: and for NXDN. `nxdn_available` is skipped for the same reason
    // the other two are — it is the same one ThumbDV probe.
    assert!(!state.nxdn_active);
    // iax-d4f7: and for DMR. `dmr_available` is skipped for the same reason
    // again — one dongle, one probe, one answer.
    assert!(!state.dmr_active);
    // P25: never live on a new station, and `p25_available` is only the
    // build's feature, so it is pinned exactly (no hardware goes into it).
    assert!(!state.p25_active);
    assert_eq!(state.p25_available, cfg!(feature = "p25"));
    // Bluetooth PTT: a new station holds nothing, has latched nothing, has
    // never been forced off, and runs on the two-minute transmit time-out.
    // Every value is pre-poisoned above, so each assertion proves a write.
    assert_eq!(state.ptt_sources, 0);
    assert_eq!(state.ptt_latched, 0);
    assert_eq!(state.ptt_forced_seq, 0);
    assert_eq!(state.ptt_forced_sources, 0);
    assert_eq!(state.ptt_forced_reason, IAX_PTT_FORCED_NONE);
    assert_eq!(state.ptt_tx_timeout_ms, 120_000);
    assert_eq!(state.rtt_ms, -1);
    // iax-5c30: idle (no active call) reports the silence floor.
    assert!((state.input_db + 60.0).abs() < 1e-3);
    assert!((state.vox_db + 60.0).abs() < 1e-3);
    // A fresh station defaults to WT mode.
    assert!(matches!(state.mode, IaxMode::Wt));
    // iax-9e55: idle (no active call) zeroes the TX health counters, proving
    // they are overwritten from the pre-poisoned values.
    assert_eq!(state.tx_reanchors, 0);
    assert_eq!(state.tx_capture_overruns, 0);
    // iax-rxjb: idle zeroes the RX health counters too, and reports the
    // jitter buffer's EFFECTIVE configuration — Asterisk chan_iax2's defaults
    // on a fresh station — overwriting the pre-poisoned values.
    assert_eq!(state.rx_underruns, 0);
    assert_eq!(state.rx_jitter_ms, 0);
    assert_eq!(state.rx_jb_depth_ms, 0);
    assert_eq!(state.rx_frames_lost, 0);
    assert_eq!(state.rx_frames_late, 0);
    assert_eq!(state.rx_frames_ooo, 0);
    assert!(state.rx_jb_enabled);
    assert_eq!(state.rx_jb_min_ms, 40);
    assert_eq!(state.rx_jb_max_ms, 200);

    // And the three fields round-trip through the ABI setter, clamped: a
    // min_ms past the ceiling comes back at the ceiling, and a max_ms below
    // min_ms is raised to meet it rather than refused.
    assert_eq!(
        unsafe { iax_station_set_rx_jitter(st, false, 900, 10) },
        IAX_OK
    );
    let rc = unsafe { iax_station_snapshot(st, std::ptr::from_mut(&mut state)) };
    assert_eq!(rc, IAX_OK);
    assert!(!state.rx_jb_enabled);
    assert_eq!(state.rx_jb_min_ms, 500);
    assert_eq!(state.rx_jb_max_ms, 500);
    assert_eq!(
        unsafe { iax_station_set_rx_jitter(st, true, 120, 240) },
        IAX_OK
    );
    let rc = unsafe { iax_station_snapshot(st, std::ptr::from_mut(&mut state)) };
    assert_eq!(rc, IAX_OK);
    assert!(state.rx_jb_enabled);
    assert_eq!(state.rx_jb_min_ms, 120);
    assert_eq!(state.rx_jb_max_ms, 240);
    // iax-3e53: idle (no active call) reports no negotiated codec (0),
    // overwriting the pre-poisoned value.
    assert_eq!(state.negotiated_format, 0);

    // set_ptt while idle → not connected.
    assert_eq!(
        unsafe { iax_station_set_ptt(st, true) },
        IAX_ERR_NOT_CONNECTED
    );

    unsafe { iax_station_free(st) };
}

#[test]
fn null_guards_return_err_null() {
    let mut state = IaxState {
        status: IaxStatus::Idle,
        ptt: false,
        remote_ptt: false,
        tx_db: 0.0,
        rx_db: 0.0,
        input_db: 0.0,
        rtt_ms: -1,
        mode: IaxMode::Wt,
        tx_reanchors: 0,
        tx_capture_overruns: 0,
        rx_underruns: 0,
        rx_jitter_ms: 0,
        rx_jb_depth_ms: 0,
        rx_frames_lost: 0,
        rx_frames_late: 0,
        rx_frames_ooo: 0,
        rx_jb_enabled: true,
        rx_jb_min_ms: 40,
        rx_jb_max_ms: 200,
        denoise_chain: IaxDenoiseChain::NotCapturing,
        denoise_device_rate: 0,
        denoise_live: false,
        negotiated_format: 0,
        dtmf_played: 5,
        dtmf_total: 9,
        m17_available: false,
        m17_active: false,
        dstar_available: false,
        dstar_active: false,
        ysf_available: false,
        ysf_active: false,
        nxdn_available: false,
        nxdn_active: false,
        dmr_available: false,
        dmr_active: false,
        p25_available: false,
        p25_active: false,
        echolink_available: false,
        echolink_active: false,
        echolink_logged_in: false,
        speaker_stopped: false,
        mic_stopped: false,
        ptt_sources: 0,
        ptt_latched: 0,
        ptt_forced_seq: 0,
        ptt_forced_sources: 0,
        ptt_forced_reason: IAX_PTT_FORCED_NONE,
        ptt_tx_timeout_ms: 120_000,
        vox_db: 0.0,
    };
    assert_eq!(
        unsafe { iax_station_snapshot(ptr::null_mut(), std::ptr::from_mut(&mut state)) },
        IAX_ERR_NULL
    );
    let cfg = null_config();
    let st = unsafe { iax_station_new(std::ptr::from_ref(&cfg)) };
    assert_eq!(
        unsafe { iax_station_snapshot(st, ptr::null_mut()) },
        IAX_ERR_NULL
    );
    assert_eq!(
        unsafe { iax_station_set_ptt(ptr::null_mut(), true) },
        IAX_ERR_NULL
    );
    assert_eq!(
        unsafe { iax_station_disconnect(ptr::null_mut()) },
        IAX_ERR_NULL
    );
    unsafe { iax_station_free(st) };
}

#[test]
fn send_dtmf_idle_and_validation_codes() {
    // Reinterpret an ASCII byte as the platform `c_char` (i8 or u8) without a
    // sign-wrap lint.
    let cc = |b: u8| core::ffi::c_char::from_ne_bytes([b]);
    let cfg = null_config();
    let st = unsafe { iax_station_new(std::ptr::from_ref(&cfg)) };

    // Valid DTMF keys — now the full 16-key set, A-D included — with no active
    // call → not connected.
    for key in *b"5*#AD" {
        assert_eq!(
            unsafe { iax_station_send_dtmf(st, cc(key)) },
            IAX_ERR_NOT_CONNECTED,
            "byte {key} is a valid DTMF key → not-connected (no active call)"
        );
    }
    // A non-DTMF character → invalid digit, and validation happens before the
    // not-connected check.
    for bad in *b"xE +" {
        assert_eq!(
            unsafe { iax_station_send_dtmf(st, cc(bad)) },
            IAX_ERR_INVALID_DIGIT,
            "byte {bad} must be rejected as an invalid digit"
        );
    }
    // NULL handle → null guard.
    assert_eq!(
        unsafe { iax_station_send_dtmf(ptr::null_mut(), cc(b'5')) },
        IAX_ERR_NULL
    );

    unsafe { iax_station_free(st) };
}

// --- iax-7fff: per-call DTMF emission mode (in-band tone vs protocol frames) ---

#[test]
fn set_dtmf_mode_accepts_both_modes() {
    // The setter stores the mode on the station (applies to future digits), so
    // idle is fine — both documented modes return IAX_OK, repeatedly.
    let cfg = null_config();
    let st = unsafe { iax_station_new(std::ptr::from_ref(&cfg)) };
    assert_eq!(
        unsafe { iax_station_set_dtmf_mode(st, IaxDtmfMode::Protocol) },
        IAX_OK
    );
    assert_eq!(
        unsafe { iax_station_set_dtmf_mode(st, IaxDtmfMode::InBand) },
        IAX_OK
    );
    unsafe { iax_station_free(st) };
}

#[test]
fn set_dtmf_mode_null_guard() {
    assert_eq!(
        unsafe { iax_station_set_dtmf_mode(ptr::null_mut(), IaxDtmfMode::InBand) },
        IAX_ERR_NULL
    );
}

#[test]
fn next_event_idle_is_none() {
    let cfg = null_config();
    let st = unsafe { iax_station_new(std::ptr::from_ref(&cfg)) };
    let mut ev = IaxEvent {
        kind: IaxEventKind::Answered,
        remote_ptt: true,
    };
    let rc = unsafe { iax_station_next_event(st, std::ptr::from_mut(&mut ev)) };
    assert_eq!(rc, IAX_OK);
    assert!(matches!(ev.kind, IaxEventKind::None));
    unsafe { iax_station_free(st) };
}

#[test]
fn connect_wt_without_portal_is_portal_err() {
    let cfg = null_config(); // no portal_* → no WT path
    let st = unsafe { iax_station_new(std::ptr::from_ref(&cfg)) };
    let node = CString::new("55553").unwrap();
    let rc = unsafe { iax_station_connect_wt(st, node.as_ptr()) };
    assert_eq!(rc, IAX_ERR_PORTAL);
    unsafe { iax_station_free(st) };
}

// --- iax-6b58: standalone WT credential validation (mint + discard) ---

#[test]
fn mint_token_without_portal_is_portal_err() {
    // No portal_* fields → no WT credentials held → a clean Portal error, and
    // crucially no call is placed (offline, deterministic).
    let cfg = null_config();
    let st = unsafe { iax_station_new(std::ptr::from_ref(&cfg)) };
    let rc = unsafe { iax_station_mint_token(st) };
    assert_eq!(rc, IAX_ERR_PORTAL);
    // The mint opened no call: the station is still Idle.
    let mut state = IaxState {
        status: IaxStatus::Hangup,
        ptt: false,
        remote_ptt: false,
        tx_db: 0.0,
        rx_db: 0.0,
        input_db: 0.0,
        rtt_ms: -1,
        mode: IaxMode::Wt,
        tx_reanchors: 0,
        tx_capture_overruns: 0,
        rx_underruns: 0,
        rx_jitter_ms: 0,
        rx_jb_depth_ms: 0,
        rx_frames_lost: 0,
        rx_frames_late: 0,
        rx_frames_ooo: 0,
        rx_jb_enabled: true,
        rx_jb_min_ms: 40,
        rx_jb_max_ms: 200,
        denoise_chain: IaxDenoiseChain::NotCapturing,
        denoise_device_rate: 0,
        denoise_live: false,
        negotiated_format: 0,
        dtmf_played: 5,
        dtmf_total: 9,
        m17_available: false,
        m17_active: false,
        dstar_available: false,
        dstar_active: false,
        ysf_available: false,
        ysf_active: false,
        nxdn_available: false,
        nxdn_active: false,
        dmr_available: false,
        dmr_active: false,
        p25_available: false,
        p25_active: false,
        echolink_available: false,
        echolink_active: false,
        echolink_logged_in: false,
        speaker_stopped: false,
        mic_stopped: false,
        ptt_sources: 0,
        ptt_latched: 0,
        ptt_forced_seq: 0,
        ptt_forced_sources: 0,
        ptt_forced_reason: IAX_PTT_FORCED_NONE,
        ptt_tx_timeout_ms: 120_000,
        vox_db: 0.0,
    };
    assert_eq!(
        unsafe { iax_station_snapshot(st, std::ptr::from_mut(&mut state)) },
        IAX_OK
    );
    assert!(matches!(state.status, IaxStatus::Idle));
    unsafe { iax_station_free(st) };
}

#[test]
fn mint_token_null_guard() {
    assert_eq!(
        unsafe { iax_station_mint_token(ptr::null_mut()) },
        IAX_ERR_NULL
    );
}

#[test]
fn disconnect_idle_is_ok() {
    let cfg = null_config();
    let st = unsafe { iax_station_new(std::ptr::from_ref(&cfg)) };
    assert_eq!(unsafe { iax_station_disconnect(st) }, IAX_OK);
    unsafe { iax_station_free(st) };
}

#[test]
fn gains_are_ok() {
    let cfg = null_config();
    let st = unsafe { iax_station_new(std::ptr::from_ref(&cfg)) };
    assert_eq!(unsafe { iax_station_set_input_gain(st, 0.5) }, IAX_OK);
    assert_eq!(unsafe { iax_station_set_output_gain(st, 1.5) }, IAX_OK);
    // iax-a4e7: output gain's ceiling is 4.0, above the input side's 2.0 —
    // the FFI entry point itself imposes no ceiling (Station/ConsoleSession
    // clamp underneath), so a value above the OLD 2.0 ceiling must still
    // return IAX_OK end to end.
    assert_eq!(unsafe { iax_station_set_output_gain(st, 3.5) }, IAX_OK);
    unsafe { iax_station_free(st) };
}

#[test]
fn rx_compression_toggles_are_ok() {
    // iax-a4e7 PHASE 1: RX/output compression, mirroring the mic-side
    // compression FFI smoke test.
    let cfg = null_config();
    let st = unsafe { iax_station_new(std::ptr::from_ref(&cfg)) };
    assert_eq!(unsafe { iax_station_set_rx_compression(st, true) }, IAX_OK);
    assert_eq!(unsafe { iax_station_set_rx_compression(st, false) }, IAX_OK);
    // Strength: in-range, and out-of-range (clamped underneath, still OK).
    assert_eq!(
        unsafe { iax_station_set_rx_compression_level(st, 0.5) },
        IAX_OK
    );
    assert_eq!(
        unsafe { iax_station_set_rx_compression_level(st, 2.0) },
        IAX_OK
    );
    assert_eq!(
        unsafe { iax_station_set_rx_compression_level(st, -1.0) },
        IAX_OK
    );
    unsafe { iax_station_free(st) };
}

#[test]
fn rx_compression_toggles_null_guard() {
    assert_eq!(
        unsafe { iax_station_set_rx_compression(ptr::null_mut(), true) },
        IAX_ERR_NULL
    );
    assert_eq!(
        unsafe { iax_station_set_rx_compression_level(ptr::null_mut(), 0.5) },
        IAX_ERR_NULL
    );
    assert_eq!(
        unsafe { iax_station_set_rx_jitter(ptr::null_mut(), true, 40, 200) },
        IAX_ERR_NULL
    );
}

#[test]
fn mic_dsp_toggles_are_ok() {
    let cfg = null_config();
    let st = unsafe { iax_station_new(std::ptr::from_ref(&cfg)) };
    // Idle (no active call) is fine — the toggle is stored and applied on connect.
    assert_eq!(unsafe { iax_station_set_compression(st, true) }, IAX_OK);
    assert_eq!(unsafe { iax_station_set_compression(st, false) }, IAX_OK);
    assert_eq!(unsafe { iax_station_set_noise_reduction(st, true) }, IAX_OK);
    assert_eq!(
        unsafe { iax_station_set_noise_reduction(st, false) },
        IAX_OK
    );
    // Compression level: in-range, and out-of-range (clamped, still OK).
    assert_eq!(
        unsafe { iax_station_set_compression_level(st, 0.5) },
        IAX_OK
    );
    assert_eq!(
        unsafe { iax_station_set_compression_level(st, 2.0) },
        IAX_OK
    );
    assert_eq!(
        unsafe { iax_station_set_compression_level(st, -1.0) },
        IAX_OK
    );
    // VOX pre-roll (iax-2733): disabled, in-range, and over-the-cap (clamped).
    assert_eq!(unsafe { iax_station_set_vox_preroll_ms(st, 0) }, IAX_OK);
    assert_eq!(unsafe { iax_station_set_vox_preroll_ms(st, 150) }, IAX_OK);
    assert_eq!(
        unsafe { iax_station_set_vox_preroll_ms(st, 10_000) },
        IAX_OK
    );
    // Spectrum decay (iax-8616): default, in-range, and out-of-range (clamped,
    // still OK) — idle is fine (applies to currently-live analyzers only).
    assert_eq!(unsafe { iax_station_set_spectrum_decay(st, 100.0) }, IAX_OK);
    assert_eq!(unsafe { iax_station_set_spectrum_decay(st, 5.0) }, IAX_OK);
    assert_eq!(
        unsafe { iax_station_set_spectrum_decay(st, 99_999.0) },
        IAX_OK
    );
    assert_eq!(unsafe { iax_station_set_spectrum_decay(st, -1.0) }, IAX_OK);
    unsafe { iax_station_free(st) };
}

#[test]
fn mic_dsp_toggles_null_guard() {
    assert_eq!(
        unsafe { iax_station_set_compression(ptr::null_mut(), true) },
        IAX_ERR_NULL
    );
    assert_eq!(
        unsafe { iax_station_set_noise_reduction(ptr::null_mut(), true) },
        IAX_ERR_NULL
    );
    assert_eq!(
        unsafe { iax_station_set_compression_level(ptr::null_mut(), 0.5) },
        IAX_ERR_NULL
    );
    assert_eq!(
        unsafe { iax_station_set_vox_preroll_ms(ptr::null_mut(), 100) },
        IAX_ERR_NULL
    );
    // iax-8616: NULL station → IAX_ERR_NULL on the spectrum-decay setter.
    assert_eq!(
        unsafe { iax_station_set_spectrum_decay(ptr::null_mut(), 100.0) },
        IAX_ERR_NULL
    );
}

#[test]
fn monitor_null_guards() {
    // iax-2377: NULL station → IAX_ERR_NULL on both monitor fns (input may be
    // NULL — that means "system default" — so it is not a guard).
    assert_eq!(
        unsafe { iax_station_monitor_start(ptr::null_mut(), ptr::null()) },
        IAX_ERR_NULL
    );
    assert_eq!(
        unsafe { iax_station_monitor_stop(ptr::null_mut()) },
        IAX_ERR_NULL
    );
}

#[test]
fn monitor_stop_when_idle_is_noop() {
    // Stopping a monitor that was never started is a harmless no-op.
    let cfg = null_config();
    let st = unsafe { iax_station_new(std::ptr::from_ref(&cfg)) };
    assert_eq!(unsafe { iax_station_monitor_stop(st) }, IAX_OK);
    unsafe { iax_station_free(st) };
}

#[test]
fn mic_spectrum_null_guards_and_idle_zero() {
    // iax-e73e: NULL station → IAX_ERR_NULL.
    let mut buf = [0.0_f32; 64];
    assert_eq!(
        unsafe { iax_station_mic_spectrum(ptr::null_mut(), buf.as_mut_ptr(), buf.len()) },
        IAX_ERR_NULL
    );
    let cfg = null_config();
    let st = unsafe { iax_station_new(std::ptr::from_ref(&cfg)) };
    // NULL out with cap > 0 → IAX_ERR_NULL.
    assert_eq!(
        unsafe { iax_station_mic_spectrum(st, ptr::null_mut(), 64) },
        IAX_ERR_NULL
    );
    // cap == 0 is a no-op that returns 0 (sizing-style call).
    assert_eq!(
        unsafe { iax_station_mic_spectrum(st, ptr::null_mut(), 0) },
        0
    );
    // Not monitoring → 0 bins.
    assert_eq!(
        unsafe { iax_station_mic_spectrum(st, buf.as_mut_ptr(), buf.len()) },
        0
    );
    unsafe { iax_station_free(st) };
}

#[test]
fn tx_rx_spectrum_null_guards_and_idle_zero() {
    // iax-3f34: the live-call TX/RX spectrum entrypoints share mic_spectrum's
    // contract — NULL guards, cap==0 no-op, and 0 bins with no active call.
    let mut buf = [0.0_f32; 64];
    for f in [iax_station_tx_spectrum, iax_station_rx_spectrum] {
        assert_eq!(
            unsafe { f(ptr::null_mut(), buf.as_mut_ptr(), buf.len()) },
            IAX_ERR_NULL
        );
        let cfg = null_config();
        let st = unsafe { iax_station_new(std::ptr::from_ref(&cfg)) };
        // NULL out with cap > 0 → IAX_ERR_NULL.
        assert_eq!(unsafe { f(st, ptr::null_mut(), 64) }, IAX_ERR_NULL);
        // cap == 0 is a no-op that returns 0.
        assert_eq!(unsafe { f(st, ptr::null_mut(), 0) }, 0);
        // No active call → 0 bins.
        assert_eq!(unsafe { f(st, buf.as_mut_ptr(), buf.len()) }, 0);
        unsafe { iax_station_free(st) };
    }
}

#[test]
fn spectrum_frames_null_guards_and_idle_zero() {
    let mut buf = [0.0_f32; 2 * IAX_SPECTRUM_BINS];
    for f in [
        iax_station_mic_spectrum_frames,
        iax_station_tx_spectrum_frames,
        iax_station_rx_spectrum_frames,
    ] {
        let mut cursor = 5_u64;
        let at = &raw mut cursor;
        assert_eq!(
            unsafe { f(ptr::null_mut(), at, buf.as_mut_ptr(), 2) },
            IAX_ERR_NULL
        );
        let cfg = null_config();
        let st = unsafe { iax_station_new(std::ptr::from_ref(&cfg)) };
        assert_eq!(
            unsafe { f(st, ptr::null_mut(), buf.as_mut_ptr(), 2) },
            IAX_ERR_NULL
        );
        assert_eq!(unsafe { f(st, at, ptr::null_mut(), 2) }, IAX_ERR_NULL);
        // Nothing is running → no frames, and the caller's place is kept.
        assert_eq!(unsafe { f(st, at, ptr::null_mut(), 0) }, 0);
        assert_eq!(unsafe { f(st, at, buf.as_mut_ptr(), 2) }, 0);
        assert_eq!(cursor, 5);
        unsafe { iax_station_free(st) };
    }
}

#[test]
fn spectrum_hi_hz_null_guards_and_idle_zero() {
    for f in [
        iax_station_mic_spectrum_hi_hz,
        iax_station_call_spectrum_hi_hz,
        iax_station_mic_spectrum_fft_rate_milli_hz,
        iax_station_call_spectrum_fft_rate_milli_hz,
    ] {
        assert_eq!(unsafe { f(ptr::null_mut()) }, IAX_ERR_NULL);
        let cfg = null_config();
        let st = unsafe { iax_station_new(std::ptr::from_ref(&cfg)) };
        assert_eq!(unsafe { f(st) }, 0, "nothing is running");
        unsafe { iax_station_free(st) };
    }
}

#[test]
fn characterize_null_guard_and_idle_empty() {
    // iax-5fb6: NULL station → IAX_ERR_NULL.
    let mut buf = [0_i8; 256];
    assert_eq!(
        unsafe { iax_station_characterize(ptr::null_mut(), false, buf.as_mut_ptr(), buf.len()) },
        IAX_ERR_NULL
    );
    let cfg = null_config();
    let st = unsafe { iax_station_new(std::ptr::from_ref(&cfg)) };
    // Not monitoring → empty JSON, length 0 (size query also returns 0).
    assert_eq!(
        unsafe { iax_station_characterize(st, false, ptr::null_mut(), 0) },
        0
    );
    assert_eq!(
        unsafe { iax_station_characterize(st, true, buf.as_mut_ptr(), buf.len()) },
        0
    );
    unsafe { iax_station_free(st) };
}

#[test]
fn characterize_opts_null_station_is_err_null() {
    // iax-5fb6 / mic noise floor: NULL station → IAX_ERR_NULL, whatever the
    // options say.
    let mut buf = [0_i8; 256];
    let opts = CString::new("{}").unwrap();
    assert_eq!(
        unsafe {
            iax_station_characterize_opts(
                ptr::null_mut(),
                opts.as_ptr(),
                buf.as_mut_ptr(),
                buf.len(),
            )
        },
        IAX_ERR_NULL
    );
}

#[test]
fn characterize_opts_rejects_bad_json() {
    let cfg = null_config();
    let st = unsafe { iax_station_new(std::ptr::from_ref(&cfg)) };
    let mut buf = [0_i8; 256];
    for bad in [
        "not json",
        "[1,2]",
        r#"{"peak_margin_db":"loud"}"#,
        // A dBFS level is a number or `null`; a string is not a level.
        r#"{"threshold_dbfs":"x"}"#,
        r#"{"threshold_dbfs":true}"#,
    ] {
        let opts = CString::new(bad).unwrap();
        assert_eq!(
            unsafe {
                iax_station_characterize_opts(st, opts.as_ptr(), buf.as_mut_ptr(), buf.len())
            },
            IAX_ERR_IAX,
            "unparsable options {bad:?} must be rejected"
        );
    }
    unsafe { iax_station_free(st) };
}

#[test]
fn characterize_opts_with_defaults_matches_the_bool_call_when_idle() {
    let cfg = null_config();
    let st = unsafe { iax_station_new(std::ptr::from_ref(&cfg)) };
    let mut buf = [0_i8; 256];
    // Dirty the buffer before every call: returning 0 is only half the claim,
    // the other half is that an empty string was actually written.
    // Not monitoring → empty string, length 0 — same as the bool call.
    buf[0] = b'x'.cast_signed();
    assert_eq!(
        unsafe { iax_station_characterize(st, false, buf.as_mut_ptr(), buf.len()) },
        0
    );
    assert_eq!(buf[0], 0, "the bool call writes an empty string");
    // NULL, empty and explicit options all take the default path.
    buf[0] = b'x'.cast_signed();
    assert_eq!(
        unsafe { iax_station_characterize_opts(st, ptr::null(), buf.as_mut_ptr(), buf.len()) },
        0
    );
    assert_eq!(buf[0], 0, "NULL options write an empty string");
    for good in [
        "",
        "{}",
        r#"{"harmonic_comb":true,"peak_margin_db":24.0}"#,
        // An absolute detection threshold, as a number and as an explicit
        // `null` (which means "no absolute threshold", like an absent key).
        r#"{"threshold_dbfs":-60}"#,
        r#"{"threshold_dbfs":-60.0,"harmonic_comb":true}"#,
        r#"{"threshold_dbfs":null}"#,
        // Unknown keys are ignored, so a newer front-end can talk to an older
        // library.
        r#"{"future_key":1}"#,
    ] {
        let opts = CString::new(good).unwrap();
        buf[0] = b'x'.cast_signed();
        assert_eq!(
            unsafe {
                iax_station_characterize_opts(st, opts.as_ptr(), buf.as_mut_ptr(), buf.len())
            },
            0,
            "idle characterize with {good:?} writes an empty profile"
        );
        assert_eq!(buf[0], 0, "options {good:?} write an empty string");
    }
    unsafe { iax_station_free(st) };
}

#[test]
fn set_mic_profile_null_guards_clear_and_round_trip() {
    // iax-2095: NULL station → IAX_ERR_NULL.
    assert_eq!(
        unsafe { iax_station_set_mic_profile(ptr::null_mut(), ptr::null()) },
        IAX_ERR_NULL
    );
    let cfg = null_config();
    let st = unsafe { iax_station_new(std::ptr::from_ref(&cfg)) };
    // NULL json CLEARS the profile (no active call) → IAX_OK.
    assert_eq!(
        unsafe { iax_station_set_mic_profile(st, ptr::null()) },
        IAX_OK
    );
    // A valid secret-free MicProfile JSON applies → IAX_OK.
    let good = CString::new(
        r#"{"highpass_hz":90.0,"notches":[{"freq_hz":588.0,"q":20.0}],"noise_floor_dbfs":-52.0,"gate_threshold_db":-46.0}"#,
    )
    .unwrap();
    assert_eq!(
        unsafe { iax_station_set_mic_profile(st, good.as_ptr()) },
        IAX_OK
    );
    // Malformed JSON → IAX_ERR_AUDIO (never a panic).
    let bad = CString::new("{not valid json").unwrap();
    assert_eq!(
        unsafe { iax_station_set_mic_profile(st, bad.as_ptr()) },
        IAX_ERR_AUDIO
    );
    unsafe { iax_station_free(st) };
}

#[test]
fn set_devices_then_unset() {
    let cfg = null_config();
    let st = unsafe { iax_station_new(std::ptr::from_ref(&cfg)) };
    let mic = CString::new("USB Audio").unwrap();
    assert_eq!(
        unsafe { iax_station_set_devices(st, mic.as_ptr(), ptr::null()) },
        IAX_OK
    );
    assert_eq!(
        unsafe { iax_station_set_devices(st, ptr::null(), ptr::null()) },
        IAX_OK
    );
    unsafe { iax_station_free(st) };
}

#[test]
fn list_inputs_sizing_query_and_fill() {
    let cfg = null_config();
    let st = unsafe { iax_station_new(std::ptr::from_ref(&cfg)) };
    // Sizing query (len == 0) returns the needed byte count without writing.
    let needed = unsafe { iax_station_list_inputs(st, ptr::null_mut(), 0) };
    assert!(needed >= 0, "needed = {needed}");
    // Fill into a generous buffer.
    let mut buf = vec![0i8; 4096];
    let n = unsafe { iax_station_list_inputs(st, buf.as_mut_ptr(), buf.len()) };
    assert_eq!(n, needed);
    unsafe { iax_station_free(st) };
}

#[test]
fn error_text_is_static_and_secret_free() {
    use std::ffi::CStr;
    for code in [
        IAX_OK,
        IAX_ERR_PANIC,
        IAX_ERR_NULL,
        IAX_ERR_NOT_CONNECTED,
        IAX_ERR_ALREADY_CONNECTED,
        IAX_ERR_PORTAL,
        IAX_ERR_RESOLVE,
        IAX_ERR_AUDIO,
        IAX_ERR_IAX,
        IAX_ERR_SERIAL,
        IAX_ERR_UTF8,
        -999, // unknown
    ] {
        let p = unsafe { iax_error_text(code) };
        assert!(!p.is_null());
        let s = unsafe { CStr::from_ptr(p) }.to_str().unwrap();
        let low = s.to_lowercase();
        assert!(!low.contains("secret"), "code {code}: {s}");
        assert!(!low.contains("password"), "code {code}: {s}");
        assert!(!low.contains("token"), "code {code}: {s}");
    }
}

// --- iax-4cfe: WT/Node mode + node config surface (offline) ---

#[test]
fn fresh_station_reports_wt_mode() {
    let cfg = null_config();
    let st = unsafe { iax_station_new(std::ptr::from_ref(&cfg)) };
    let mut mode = IaxMode::Node;
    let rc = unsafe { iax_station_mode(st, std::ptr::from_mut(&mut mode)) };
    assert_eq!(rc, IAX_OK);
    assert!(matches!(mode, IaxMode::Wt));
    unsafe { iax_station_free(st) };
}

fn node_cfg() -> (IaxNodeConfig, CString) {
    // Ephemeral loopback bind keeps this hardware/port-free; storing the config
    // does not start the listener (that happens on set_mode(Node)).
    let bind = CString::new("127.0.0.1:0").unwrap();
    let cfg = IaxNodeConfig {
        bind: bind.as_ptr(),
        answer: IaxAnswerPolicy::Manual,
        auth: IaxAuthPolicy::Off,
        registrar: ptr::null(),
        register_user: ptr::null(),
        refresh_secs: 0,
    };
    (cfg, bind)
}

#[test]
fn set_node_config_stores_listen_only_config() {
    let scfg = null_config();
    let st = unsafe { iax_station_new(std::ptr::from_ref(&scfg)) };
    let (ncfg, _bind) = node_cfg();
    let rc = unsafe { iax_station_set_node_config(st, std::ptr::from_ref(&ncfg)) };
    assert_eq!(rc, IAX_OK);
    unsafe { iax_station_free(st) };
}

#[test]
fn set_node_config_rejects_bad_bind_address() {
    let scfg = null_config();
    let st = unsafe { iax_station_new(std::ptr::from_ref(&scfg)) };
    let bind = CString::new("not-an-address").unwrap();
    let ncfg = IaxNodeConfig {
        bind: bind.as_ptr(),
        answer: IaxAnswerPolicy::Auto,
        auth: IaxAuthPolicy::Off,
        registrar: ptr::null(),
        register_user: ptr::null(),
        refresh_secs: 0,
    };
    let rc = unsafe { iax_station_set_node_config(st, std::ptr::from_ref(&ncfg)) };
    assert_eq!(rc, IAX_ERR_RESOLVE);
    unsafe { iax_station_free(st) };
}

#[test]
fn set_node_config_registrar_without_user_is_null_err() {
    let scfg = null_config();
    let st = unsafe { iax_station_new(std::ptr::from_ref(&scfg)) };
    let bind = CString::new("0.0.0.0:4569").unwrap();
    let registrar = CString::new("127.0.0.1:4569").unwrap();
    let ncfg = IaxNodeConfig {
        bind: bind.as_ptr(),
        answer: IaxAnswerPolicy::Auto,
        auth: IaxAuthPolicy::Off,
        registrar: registrar.as_ptr(),
        register_user: ptr::null(), // missing → error, no secret involved
        refresh_secs: 60,
    };
    let rc = unsafe { iax_station_set_node_config(st, std::ptr::from_ref(&ncfg)) };
    assert_eq!(rc, IAX_ERR_NULL);
    unsafe { iax_station_free(st) };
}

#[test]
fn answer_and_reject_in_wt_mode_are_not_connected() {
    // `answer`/`reject` in WT mode (or with no pending offer) now return
    // IAX_ERR_NOT_CONNECTED (-3) — `ModeMismatch` is retired; the semantic
    // is "no pending call to answer/reject".
    let scfg = null_config();
    let st = unsafe { iax_station_new(std::ptr::from_ref(&scfg)) };
    assert_eq!(unsafe { iax_station_answer(st) }, IAX_ERR_NOT_CONNECTED);
    assert_eq!(unsafe { iax_station_reject(st) }, IAX_ERR_NOT_CONNECTED);
    unsafe { iax_station_free(st) };
}

#[test]
fn incoming_from_is_empty_before_any_call() {
    let scfg = null_config();
    let st = unsafe { iax_station_new(std::ptr::from_ref(&scfg)) };
    let needed = unsafe { iax_station_incoming_from(st, ptr::null_mut(), 0) };
    assert_eq!(needed, 0, "no incoming caller id yet");
    unsafe { iax_station_free(st) };
}

#[test]
fn node_surface_null_guards() {
    assert_eq!(
        unsafe { iax_station_set_mode(ptr::null_mut(), IaxMode::Node) },
        IAX_ERR_NULL
    );
    assert_eq!(
        unsafe { iax_station_mode(ptr::null_mut(), ptr::null_mut()) },
        IAX_ERR_NULL
    );
    assert_eq!(
        unsafe { iax_station_set_node_config(ptr::null_mut(), ptr::null()) },
        IAX_ERR_NULL
    );
    assert_eq!(unsafe { iax_station_answer(ptr::null_mut()) }, IAX_ERR_NULL);
    assert_eq!(unsafe { iax_station_reject(ptr::null_mut()) }, IAX_ERR_NULL);
    assert_eq!(
        unsafe { iax_station_incoming_from(ptr::null_mut(), ptr::null_mut(), 0) },
        IAX_ERR_NULL
    );
}

// --- iax-a1fb P4: enable_inbound / disable_inbound / register / deregister ---

#[test]
fn enable_disable_inbound_over_ffi() {
    // Build a station, set node config bound to an ephemeral loopback port,
    // then toggle the inbound listener.  NULL registrar means no registration.
    unsafe {
        let scfg = null_config();
        let st = iax_station_new(std::ptr::from_ref(&scfg));
        assert!(!st.is_null());
        let (nc, _bind) = node_cfg(); // 127.0.0.1:0, no registrar
        assert_eq!(
            iax_station_set_node_config(st, std::ptr::from_ref(&nc)),
            IAX_OK
        );
        assert_eq!(
            iax_station_enable_inbound(st, std::ptr::from_ref(&nc)),
            IAX_OK
        );
        assert_eq!(iax_station_disable_inbound(st), IAX_OK);
        iax_station_free(st);
    }
}

#[test]
fn enable_inbound_deregister_null_guards() {
    // NULL station handle → IAX_ERR_NULL on all four new fns.
    assert_eq!(
        unsafe { iax_station_enable_inbound(ptr::null_mut(), ptr::null()) },
        IAX_ERR_NULL
    );
    assert_eq!(
        unsafe { iax_station_disable_inbound(ptr::null_mut()) },
        IAX_ERR_NULL
    );
    assert_eq!(
        unsafe { iax_station_register(ptr::null_mut(), ptr::null()) },
        IAX_ERR_NULL
    );
    assert_eq!(
        unsafe { iax_station_deregister(ptr::null_mut()) },
        IAX_ERR_NULL
    );
}

#[test]
fn set_credential_resolver_accepts_callback_and_null_guards() {
    extern "C" fn noop(
        _user: *const std::ffi::c_char,
        _out: *mut std::ffi::c_char,
        _cap: usize,
        _data: *mut std::ffi::c_void,
    ) -> i32 {
        IAX_OK
    }
    let scfg = null_config();
    let st = unsafe { iax_station_new(std::ptr::from_ref(&scfg)) };
    assert_eq!(
        unsafe { iax_station_set_credential_resolver(st, noop, ptr::null_mut()) },
        IAX_OK
    );
    unsafe { iax_station_free(st) };
}

// ---------------------------------------------------------------------------
// Link surface (iax-1075)
// ---------------------------------------------------------------------------

#[test]
fn link_null_guards_return_err_null() {
    let node = CString::new("55553").unwrap();
    let cid = CString::new("cid").unwrap();
    let sec = CString::new("s").unwrap();
    assert_eq!(
        unsafe {
            iax_station_link_connect(
                ptr::null_mut(),
                node.as_ptr(),
                IaxLinkMode::Monitor,
                cid.as_ptr(),
                sec.as_ptr(),
                false,
            )
        },
        IAX_ERR_NULL
    );
    let scfg = null_config();
    let st = unsafe { iax_station_new(std::ptr::from_ref(&scfg)) };
    assert_eq!(
        unsafe {
            iax_station_link_connect(
                st,
                ptr::null(),
                IaxLinkMode::Monitor,
                cid.as_ptr(),
                sec.as_ptr(),
                false,
            )
        },
        IAX_ERR_NULL
    );
    assert_eq!(
        unsafe {
            iax_station_link_connect_at(
                st,
                node.as_ptr(),
                ptr::null(),
                IaxLinkMode::Monitor,
                cid.as_ptr(),
                sec.as_ptr(),
                false,
            )
        },
        IAX_ERR_NULL
    );
    assert_eq!(
        unsafe { iax_station_link_disconnect(st, ptr::null()) },
        IAX_ERR_NULL
    );
    assert_eq!(
        unsafe { iax_station_link_next_event(st, ptr::null_mut()) },
        IAX_ERR_NULL
    );
    unsafe { iax_station_free(st) };
}

#[test]
fn link_ops_without_engine_report_link_error_not_crash() {
    let scfg = null_config();
    let st = unsafe { iax_station_new(std::ptr::from_ref(&scfg)) };
    let node = CString::new("55553").unwrap();
    assert_eq!(
        unsafe { iax_station_link_disconnect(st, node.as_ptr()) },
        IAX_ERR_LINK,
        "no engine/link yet -> IAX_ERR_LINK"
    );
    assert_eq!(
        unsafe { iax_station_link_set_mode(st, node.as_ptr(), IaxLinkMode::Monitor) },
        IAX_ERR_LINK
    );
    assert_eq!(
        unsafe { iax_station_link_key(st, node.as_ptr(), true) },
        IAX_ERR_LINK
    );
    unsafe { iax_station_free(st) };
}

#[test]
fn link_roster_json_is_empty_list_before_any_link() {
    let scfg = null_config();
    let st = unsafe { iax_station_new(std::ptr::from_ref(&scfg)) };
    let mut buf = [0i8; 256];
    let n = unsafe { iax_station_link_roster_json(st, buf.as_mut_ptr(), buf.len()) };
    assert!(n >= 0, "roster json fills, got {n}");
    let json = unsafe { std::ffi::CStr::from_ptr(buf.as_ptr()) }
        .to_str()
        .unwrap();
    assert_eq!(json, r#"{"links":[]}"#);
    unsafe { iax_station_free(st) };
}

#[test]
fn heard_json_is_an_empty_array_before_any_link() {
    let scfg = null_config();
    let st = unsafe { iax_station_new(std::ptr::from_ref(&scfg)) };
    let mut buf = [0i8; 256];
    let n = unsafe { iax_station_heard_json(st, buf.as_mut_ptr(), buf.len()) };
    assert!(n >= 0, "heard json fills, got {n}");
    let json = unsafe { CStr::from_ptr(buf.as_ptr()) }.to_str().unwrap();
    assert_eq!(json, "[]", "nothing has keyed up on a station with no link");
    let sizing = unsafe { iax_station_heard_json(st, std::ptr::null_mut(), 0) };
    assert_eq!(
        sizing, 2,
        "a sizing query answers the byte length of \"[]\""
    );
    unsafe { iax_station_free(st) };
}

#[test]
fn heard_json_null_station_is_err_null() {
    assert_eq!(
        unsafe { iax_station_heard_json(std::ptr::null_mut(), std::ptr::null_mut(), 0) },
        IAX_ERR_NULL
    );
}

#[test]
fn link_next_event_with_none_pending_returns_zero_and_kind_none() {
    let scfg = null_config();
    let st = unsafe { iax_station_new(std::ptr::from_ref(&scfg)) };
    let mut ev = IaxLinkEvent {
        kind: IaxLinkEventKind::Keyed,
        call: 7,
        keyed: true,
    };
    let rc = unsafe { iax_station_link_next_event(st, &raw mut ev) };
    assert_eq!(rc, 0, "no events pending");
    assert!(ev.kind == IaxLinkEventKind::None && ev.call == 0 && !ev.keyed);
    unsafe { iax_station_free(st) };
}

// ---------------------------------------------------------------------------
// WireGuard link transport (iax-912e)
// ---------------------------------------------------------------------------

/// 32 zero bytes base64 — length-valid x25519 key material (mirrors the
/// engine's transport tests). Never a real secret.
const WG_KEY32: &str = "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=";

/// Owned C strings backing a valid [`IaxWireguardConfig`]; the config borrows
/// them, so the struct must outlive the `iax_station_set_wireguard` call.
struct WgCfgStrings {
    endpoint: CString,
    peer_public_key: CString,
    tunnel_ip: CString,
    private_key: CString,
}

impl WgCfgStrings {
    fn valid() -> Self {
        // A loopback endpoint keeps this offline: setting the transport with
        // no engine defers the tunnel build, so no traffic is sent here.
        Self {
            endpoint: CString::new("127.0.0.1:51820").unwrap(),
            peer_public_key: CString::new(WG_KEY32).unwrap(),
            tunnel_ip: CString::new("10.99.0.2/32").unwrap(),
            private_key: CString::new(WG_KEY32).unwrap(),
        }
    }

    fn cfg(&self) -> IaxWireguardConfig {
        IaxWireguardConfig {
            endpoint: self.endpoint.as_ptr(),
            peer_public_key: self.peer_public_key.as_ptr(),
            tunnel_ip: self.tunnel_ip.as_ptr(),
            allowed_ips: ptr::null(),
            keepalive_secs: 0,
            private_key: self.private_key.as_ptr(),
            also_bind_udp: ptr::null(),
        }
    }
}

#[test]
fn set_wireguard_valid_config_then_null_clear_round_trips() {
    let scfg = null_config();
    let st = unsafe { iax_station_new(std::ptr::from_ref(&scfg)) };
    let s = WgCfgStrings::valid();
    let cfg = s.cfg();
    assert_eq!(
        unsafe { iax_station_set_wireguard(st, std::ptr::from_ref(&cfg)) },
        IAX_OK,
        "valid config before connect must be accepted"
    );
    // NULL config clears back to plain OS UDP.
    assert_eq!(
        unsafe { iax_station_set_wireguard(st, ptr::null()) },
        IAX_OK
    );
    unsafe { iax_station_free(st) };
}

#[test]
fn set_wireguard_accepts_optional_fields() {
    let scfg = null_config();
    let st = unsafe { iax_station_new(std::ptr::from_ref(&scfg)) };
    let s = WgCfgStrings::valid();
    // Comma-separated allowed-IPs (with breathing space) + an extra plain UDP
    // bind + an explicit keepalive.
    let allowed = CString::new("10.99.0.0/24, 192.168.7.0/24").unwrap();
    let also = CString::new("0.0.0.0:4569").unwrap();
    let cfg = IaxWireguardConfig {
        allowed_ips: allowed.as_ptr(),
        also_bind_udp: also.as_ptr(),
        keepalive_secs: 15,
        ..s.cfg()
    };
    assert_eq!(
        unsafe { iax_station_set_wireguard(st, std::ptr::from_ref(&cfg)) },
        IAX_OK
    );
    assert_eq!(
        unsafe { iax_station_set_wireguard(st, ptr::null()) },
        IAX_OK
    );
    unsafe { iax_station_free(st) };
}

#[test]
fn set_wireguard_null_station_guard() {
    let s = WgCfgStrings::valid();
    let cfg = s.cfg();
    assert_eq!(
        unsafe { iax_station_set_wireguard(ptr::null_mut(), std::ptr::from_ref(&cfg)) },
        IAX_ERR_NULL
    );
    // NULL station beats NULL config.
    assert_eq!(
        unsafe { iax_station_set_wireguard(ptr::null_mut(), ptr::null()) },
        IAX_ERR_NULL
    );
}

#[test]
fn set_wireguard_missing_required_field_is_null_err() {
    let scfg = null_config();
    let st = unsafe { iax_station_new(std::ptr::from_ref(&scfg)) };
    let s = WgCfgStrings::valid();
    for cfg in [
        IaxWireguardConfig {
            endpoint: ptr::null(),
            ..s.cfg()
        },
        IaxWireguardConfig {
            peer_public_key: ptr::null(),
            ..s.cfg()
        },
        IaxWireguardConfig {
            tunnel_ip: ptr::null(),
            ..s.cfg()
        },
        IaxWireguardConfig {
            private_key: ptr::null(),
            ..s.cfg()
        },
    ] {
        assert_eq!(
            unsafe { iax_station_set_wireguard(st, std::ptr::from_ref(&cfg)) },
            IAX_ERR_NULL,
            "each required field must be NULL-guarded"
        );
    }
    unsafe { iax_station_free(st) };
}

#[test]
fn set_wireguard_non_utf8_string_is_utf8_err() {
    let scfg = null_config();
    let st = unsafe { iax_station_new(std::ptr::from_ref(&scfg)) };
    let s = WgCfgStrings::valid();
    // A NUL-terminated byte string that is not valid UTF-8.
    let bad = [0xffu8, 0xfe, 0x00];
    let cfg = IaxWireguardConfig {
        endpoint: bad.as_ptr().cast(),
        ..s.cfg()
    };
    assert_eq!(
        unsafe { iax_station_set_wireguard(st, std::ptr::from_ref(&cfg)) },
        IAX_ERR_UTF8
    );
    unsafe { iax_station_free(st) };
}

#[test]
fn set_wireguard_bad_tunnel_cidr_is_link_err() {
    let scfg = null_config();
    let st = unsafe { iax_station_new(std::ptr::from_ref(&scfg)) };
    let s = WgCfgStrings::valid();
    let bad = CString::new("not-a-cidr").unwrap();
    let cfg = IaxWireguardConfig {
        tunnel_ip: bad.as_ptr(),
        ..s.cfg()
    };
    assert_eq!(
        unsafe { iax_station_set_wireguard(st, std::ptr::from_ref(&cfg)) },
        IAX_ERR_LINK
    );
    unsafe { iax_station_free(st) };
}

#[test]
fn set_wireguard_bad_peer_key_base64_is_link_err() {
    let scfg = null_config();
    let st = unsafe { iax_station_new(std::ptr::from_ref(&scfg)) };
    let s = WgCfgStrings::valid();
    let bad = CString::new("not-base64!!").unwrap();
    let cfg = IaxWireguardConfig {
        peer_public_key: bad.as_ptr(),
        ..s.cfg()
    };
    assert_eq!(
        unsafe { iax_station_set_wireguard(st, std::ptr::from_ref(&cfg)) },
        IAX_ERR_LINK
    );
    unsafe { iax_station_free(st) };
}

#[test]
fn set_wireguard_bad_endpoint_is_resolve_err() {
    let scfg = null_config();
    let st = unsafe { iax_station_new(std::ptr::from_ref(&scfg)) };
    let s = WgCfgStrings::valid();
    // No port → immediate parse error, no DNS traffic.
    let bad = CString::new("nope").unwrap();
    let cfg = IaxWireguardConfig {
        endpoint: bad.as_ptr(),
        ..s.cfg()
    };
    assert_eq!(
        unsafe { iax_station_set_wireguard(st, std::ptr::from_ref(&cfg)) },
        IAX_ERR_RESOLVE
    );
    unsafe { iax_station_free(st) };
}

#[test]
fn set_wireguard_bad_allowed_ip_entry_is_link_err() {
    let scfg = null_config();
    let st = unsafe { iax_station_new(std::ptr::from_ref(&scfg)) };
    let s = WgCfgStrings::valid();
    let bad = CString::new("10.99.0.0/24,xyz").unwrap();
    let cfg = IaxWireguardConfig {
        allowed_ips: bad.as_ptr(),
        ..s.cfg()
    };
    assert_eq!(
        unsafe { iax_station_set_wireguard(st, std::ptr::from_ref(&cfg)) },
        IAX_ERR_LINK
    );
    unsafe { iax_station_free(st) };
}

#[test]
fn set_wireguard_bad_also_bind_udp_is_resolve_err() {
    let scfg = null_config();
    let st = unsafe { iax_station_new(std::ptr::from_ref(&scfg)) };
    let s = WgCfgStrings::valid();
    let bad = CString::new("not-an-address").unwrap();
    let cfg = IaxWireguardConfig {
        also_bind_udp: bad.as_ptr(),
        ..s.cfg()
    };
    assert_eq!(
        unsafe { iax_station_set_wireguard(st, std::ptr::from_ref(&cfg)) },
        IAX_ERR_RESOLVE
    );
    unsafe { iax_station_free(st) };
}

#[test]
fn set_wireguard_error_texts_never_carry_key_material() {
    // The only error-message surface across this ABI is `iax_error_text`
    // (static, generic strings). Assert none of the codes the WG setter can
    // return carries the private key passed in — defense-in-depth for the
    // house secret rule.
    use std::ffi::CStr;
    for code in [
        IAX_OK,
        IAX_ERR_NULL,
        IAX_ERR_UTF8,
        IAX_ERR_LINK,
        IAX_ERR_RESOLVE,
        IAX_ERR_ALREADY_CONNECTED,
        IAX_ERR_PANIC,
    ] {
        let p = unsafe { iax_error_text(code) };
        let s = unsafe { CStr::from_ptr(p) }.to_str().unwrap();
        assert!(!s.contains(WG_KEY32), "code {code} leaked key material");
        let low = s.to_lowercase();
        assert!(!low.contains("key"), "code {code} names key material: {s}");
    }
}

// NOTE: the AlreadyConnected refusal (set while a session is up) is covered at
// the station layer (crates/astar-station/tests/wireguard_transport.rs)
// via a shared-session arrangement this C ABI deliberately does not expose;
// the code mapping (StationError::AlreadyConnected → IAX_ERR_ALREADY_CONNECTED)
// is the same `err_code` path every other setter uses.

// --- iax-4b7a: send_dtmf_string sequencer + snapshot progress ---

#[test]
fn send_dtmf_string_idle_and_validation_codes() {
    let cfg = null_config();
    let st = unsafe { iax_station_new(std::ptr::from_ref(&cfg)) };

    // Any invalid character rejects the whole command — before the
    // not-connected check, sending nothing.
    let bad = CString::new("*3x").unwrap();
    assert_eq!(
        unsafe { iax_station_send_dtmf_string(st, bad.as_ptr()) },
        IAX_ERR_INVALID_DIGIT
    );
    // An empty command has nothing to send.
    let empty = CString::new("").unwrap();
    assert_eq!(
        unsafe { iax_station_send_dtmf_string(st, empty.as_ptr()) },
        IAX_ERR_INVALID_DIGIT
    );
    // A valid command with no active call → not connected, nothing queued.
    let ok = CString::new("*3AD").unwrap();
    assert_eq!(
        unsafe { iax_station_send_dtmf_string(st, ok.as_ptr()) },
        IAX_ERR_NOT_CONNECTED
    );
    // Null guards: handle and string.
    assert_eq!(
        unsafe { iax_station_send_dtmf_string(ptr::null_mut(), ok.as_ptr()) },
        IAX_ERR_NULL
    );
    assert_eq!(
        unsafe { iax_station_send_dtmf_string(st, ptr::null()) },
        IAX_ERR_NULL
    );

    // cancel is idle-safe and null-guarded.
    assert_eq!(unsafe { iax_station_cancel_dtmf(st) }, IAX_OK);
    assert_eq!(
        unsafe { iax_station_cancel_dtmf(ptr::null_mut()) },
        IAX_ERR_NULL
    );

    // Idle snapshot reports no sequence (the new-field-zero pattern, iax-9e55).
    let mut state = unsafe { std::mem::zeroed::<IaxState>() };
    assert_eq!(unsafe { iax_station_snapshot(st, &raw mut state) }, IAX_OK);
    assert_eq!(
        (state.dtmf_played, state.dtmf_total),
        (0, 0),
        "idle snapshot must report no DTMF sequence"
    );

    unsafe { iax_station_free(st) };
}

// ---------------------------------------------------------------------------
// M17 (iax-f2b8 Task 5)
// ---------------------------------------------------------------------------

/// Reinterpret an ASCII byte as the platform `c_char` (i8 or u8) without a
/// sign-wrap lint (mirrors `send_dtmf_idle_and_validation_codes`'s helper).
fn cc(b: u8) -> core::ffi::c_char {
    core::ffi::c_char::from_ne_bytes([b])
}

#[test]
fn connect_m17_null_guards() {
    let host = CString::new("127.0.0.1").unwrap();
    let call = CString::new("N0CALL").unwrap();
    let scfg = null_config();
    let st = unsafe { iax_station_new(std::ptr::from_ref(&scfg)) };

    assert_eq!(
        unsafe {
            iax_station_connect_m17(
                ptr::null_mut(),
                host.as_ptr(),
                17000,
                cc(b'A'),
                call.as_ptr(),
            )
        },
        IAX_ERR_NULL,
        "NULL station"
    );
    assert_eq!(
        unsafe { iax_station_connect_m17(st, ptr::null(), 17000, cc(b'A'), call.as_ptr()) },
        IAX_ERR_NULL,
        "NULL host"
    );
    assert_eq!(
        unsafe { iax_station_connect_m17(st, host.as_ptr(), 17000, cc(b'A'), ptr::null()) },
        IAX_ERR_NULL,
        "NULL callsign"
    );
    assert_eq!(
        unsafe { iax_station_m17_disconnect(ptr::null_mut()) },
        IAX_ERR_NULL
    );
    assert_eq!(
        unsafe { iax_station_set_codec_dirs(ptr::null_mut(), ptr::null()) },
        IAX_ERR_NULL
    );

    unsafe { iax_station_free(st) };
}

#[test]
fn connect_m17_utf8_guard() {
    let scfg = null_config();
    let st = unsafe { iax_station_new(std::ptr::from_ref(&scfg)) };
    // A NUL-terminated byte string that is not valid UTF-8.
    let bad = [0xffu8, 0xfe, 0x00];
    let call = CString::new("N0CALL").unwrap();
    assert_eq!(
        unsafe { iax_station_connect_m17(st, bad.as_ptr().cast(), 17000, cc(b'A'), call.as_ptr()) },
        IAX_ERR_UTF8,
        "non-UTF-8 host"
    );
    let host = CString::new("127.0.0.1").unwrap();
    assert_eq!(
        unsafe { iax_station_connect_m17(st, host.as_ptr(), 17000, cc(b'A'), bad.as_ptr().cast()) },
        IAX_ERR_UTF8,
        "non-UTF-8 callsign"
    );
    unsafe { iax_station_free(st) };
}

#[test]
fn connect_m17_non_ascii_module_is_m17_err() {
    let scfg = null_config();
    let st = unsafe { iax_station_new(std::ptr::from_ref(&scfg)) };
    let host = CString::new("127.0.0.1").unwrap();
    let call = CString::new("N0CALL").unwrap();
    // A high-bit byte (non-ASCII) is never a valid module letter, guarded
    // here before the station's own A-Z validation ever runs.
    assert_eq!(
        unsafe { iax_station_connect_m17(st, host.as_ptr(), 17000, cc(0xe9), call.as_ptr()) },
        IAX_ERR_M17
    );
    unsafe { iax_station_free(st) };
}

#[test]
fn connect_m17_to_dead_port_does_not_hang() {
    // Non-blocking-ish per the station's contract: `connect` binds + spawns;
    // link failure surfaces later via snapshot. Hermetic: this station is
    // built via `iax_station_new` (the real `CpalBackend`, not the crate's
    // test-only `NullBackend`), so the outcome legitimately varies by
    // machine: IAX_OK (codec2 + a usable audio device are both present —
    // clean it up immediately), IAX_ERR_M17 (codec2/the `m17` feature is
    // unavailable), or IAX_ERR_AUDIO (no accessible input/output device —
    // the common case on a headless/sandboxed test runner with no mic
    // permission). Any of the three proves the call returned promptly
    // instead of hanging.
    let scfg = null_config();
    let st = unsafe { iax_station_new(std::ptr::from_ref(&scfg)) };
    let host = CString::new("127.0.0.1").unwrap();
    let call = CString::new("N0CALL").unwrap();
    let rc = unsafe { iax_station_connect_m17(st, host.as_ptr(), 1, cc(b'A'), call.as_ptr()) };
    assert!(
        rc == IAX_OK || rc == IAX_ERR_M17 || rc == IAX_ERR_AUDIO,
        "unexpected code {rc} connecting to a dead port"
    );
    if rc == IAX_OK {
        assert_eq!(unsafe { iax_station_m17_disconnect(st) }, IAX_OK);
    }
    unsafe { iax_station_free(st) };
}

#[test]
fn m17_disconnect_idle_is_ok() {
    let scfg = null_config();
    let st = unsafe { iax_station_new(std::ptr::from_ref(&scfg)) };
    assert_eq!(unsafe { iax_station_m17_disconnect(st) }, IAX_OK);
    unsafe { iax_station_free(st) };
}

// --- iax-4c8e: D-Star entry points ---
//
// Deliberately NO connect-to-a-dead-port test here, unlike M17's above.
// `iax_station_connect_dstar` scans serial ports and runs the ThumbDV init
// cookbook before it ever touches the network, so such a test would seize the
// dongle out from under whatever else is using it every time anyone runs
// `cargo test`. The hardware path is covered, gated behind
// `IAX_THUMBDV_TESTS=1`, in `astar-station/tests/dstar_thumbdv_hardware.rs`.
// Everything below returns before any hardware work begins.

#[test]
fn connect_dstar_null_guards() {
    let host = CString::new("127.0.0.1").unwrap();
    let call = CString::new("N0CALL").unwrap();
    let scfg = null_config();
    let st = unsafe { iax_station_new(std::ptr::from_ref(&scfg)) };

    assert_eq!(
        unsafe {
            iax_station_connect_dstar(
                ptr::null_mut(),
                host.as_ptr(),
                30001,
                cc(b'A'),
                call.as_ptr(),
                ptr::null(),
            )
        },
        IAX_ERR_NULL,
        "NULL station"
    );
    assert_eq!(
        unsafe {
            iax_station_connect_dstar(st, ptr::null(), 30001, cc(b'A'), call.as_ptr(), ptr::null())
        },
        IAX_ERR_NULL,
        "NULL host"
    );
    assert_eq!(
        unsafe {
            iax_station_connect_dstar(st, host.as_ptr(), 30001, cc(b'A'), ptr::null(), ptr::null())
        },
        IAX_ERR_NULL,
        "NULL callsign"
    );
    assert_eq!(
        unsafe { iax_station_dstar_disconnect(ptr::null_mut()) },
        IAX_ERR_NULL
    );
    assert_eq!(
        unsafe { iax_station_dstar_state(ptr::null_mut(), ptr::null_mut(), 0) },
        IAX_ERR_NULL
    );

    unsafe { iax_station_free(st) };
}

#[test]
fn connect_dstar_utf8_guard() {
    let scfg = null_config();
    let st = unsafe { iax_station_new(std::ptr::from_ref(&scfg)) };
    // A NUL-terminated byte string that is not valid UTF-8.
    let bad = [0xffu8, 0xfe, 0x00];
    let call = CString::new("N0CALL").unwrap();
    assert_eq!(
        unsafe {
            iax_station_connect_dstar(
                st,
                bad.as_ptr().cast(),
                30001,
                cc(b'A'),
                call.as_ptr(),
                ptr::null(),
            )
        },
        IAX_ERR_UTF8,
        "non-UTF-8 host"
    );
    let host = CString::new("127.0.0.1").unwrap();
    assert_eq!(
        unsafe {
            iax_station_connect_dstar(
                st,
                host.as_ptr(),
                30001,
                cc(b'A'),
                bad.as_ptr().cast(),
                ptr::null(),
            )
        },
        IAX_ERR_UTF8,
        "non-UTF-8 callsign"
    );
    // The optional reflector callsign (which fills the transmitted RF
    // header's RPT1/RPT2) is held to the same strict-UTF-8 rule as the
    // required strings: a lossy conversion here would transmit a corrupted
    // destination callsign rather than refusing. Rejected BEFORE any dongle
    // scan, like every other guard in this file.
    assert_eq!(
        unsafe {
            iax_station_connect_dstar(
                st,
                host.as_ptr(),
                30001,
                cc(b'A'),
                call.as_ptr(),
                bad.as_ptr().cast(),
            )
        },
        IAX_ERR_UTF8,
        "non-UTF-8 reflector callsign"
    );
    unsafe { iax_station_free(st) };
}

#[test]
fn connect_dstar_non_ascii_module_is_dstar_err() {
    let scfg = null_config();
    let st = unsafe { iax_station_new(std::ptr::from_ref(&scfg)) };
    let host = CString::new("127.0.0.1").unwrap();
    let call = CString::new("N0CALL").unwrap();
    // A high-bit byte (non-ASCII) is never a valid module letter, guarded
    // here before the station's own A-Z validation — and, critically, before
    // the dongle scan.
    assert_eq!(
        unsafe {
            iax_station_connect_dstar(
                st,
                host.as_ptr(),
                30001,
                cc(0xe9),
                call.as_ptr(),
                ptr::null(),
            )
        },
        IAX_ERR_DSTAR
    );
    unsafe { iax_station_free(st) };
}

#[test]
fn dstar_disconnect_idle_is_ok() {
    let scfg = null_config();
    let st = unsafe { iax_station_new(std::ptr::from_ref(&scfg)) };
    assert_eq!(unsafe { iax_station_dstar_disconnect(st) }, IAX_OK);
    // Idempotent.
    assert_eq!(unsafe { iax_station_dstar_disconnect(st) }, IAX_OK);
    unsafe { iax_station_free(st) };
}

#[test]
fn dstar_state_with_no_session_is_an_empty_json_object() {
    let scfg = null_config();
    let st = unsafe { iax_station_new(std::ptr::from_ref(&scfg)) };

    // A len == 0 call is a sizing query: it reports the needed bytes and must
    // tolerate a NULL buffer.
    let needed = unsafe { iax_station_dstar_state(st, ptr::null_mut(), 0) };
    assert_eq!(needed, 2, "\"{{}}\" is two bytes, excluding the NUL");

    let mut buf = [0i8; 64];
    let n = unsafe { iax_station_dstar_state(st, buf.as_mut_ptr().cast(), buf.len()) };
    assert_eq!(n, 2);
    let s = unsafe { std::ffi::CStr::from_ptr(buf.as_ptr().cast()) }
        .to_str()
        .expect("the JSON must be valid UTF-8");
    assert_eq!(s, "{}", "no session → an empty object, never a partial one");
    unsafe { iax_station_free(st) };
}

#[test]
fn dstar_state_truncates_safely_into_a_short_buffer() {
    let scfg = null_config();
    let st = unsafe { iax_station_new(std::ptr::from_ref(&scfg)) };
    // One byte holds nothing but the NUL. The report must still be the FULL
    // length so a caller can detect the truncation and re-ask with a bigger
    // buffer.
    let mut buf = [0x7fi8; 1];
    let n = unsafe { iax_station_dstar_state(st, buf.as_mut_ptr().cast(), buf.len()) };
    assert_eq!(n, 2, "the report is what the full text needs, not what fit");
    assert_eq!(
        buf[0], 0,
        "the buffer must be NUL-terminated, never overrun"
    );
    unsafe { iax_station_free(st) };
}

#[test]
fn set_codec_dirs_null_and_empty_and_colon_list_are_ok() {
    let scfg = null_config();
    let st = unsafe { iax_station_new(std::ptr::from_ref(&scfg)) };
    // NULL clears.
    assert_eq!(
        unsafe { iax_station_set_codec_dirs(st, ptr::null()) },
        IAX_OK
    );
    // Empty string clears.
    let empty = CString::new("").unwrap();
    assert_eq!(
        unsafe { iax_station_set_codec_dirs(st, empty.as_ptr()) },
        IAX_OK
    );
    // ':'-separated list.
    let dirs = CString::new("/opt/app/lib:/usr/local/lib").unwrap();
    assert_eq!(
        unsafe { iax_station_set_codec_dirs(st, dirs.as_ptr()) },
        IAX_OK
    );
    unsafe { iax_station_free(st) };
}

#[test]
fn idle_snapshot_m17_active_is_false() {
    let scfg = null_config();
    let st = unsafe { iax_station_new(std::ptr::from_ref(&scfg)) };
    let mut state = unsafe { std::mem::zeroed::<IaxState>() };
    assert_eq!(unsafe { iax_station_snapshot(st, &raw mut state) }, IAX_OK);
    assert!(!state.m17_active, "idle station must report no M17 session");
    unsafe { iax_station_free(st) };
}

// --- astar-e7b3 §2: the YSF state document, offline ---

/// No link, no document — and specifically `{}`, not `null` and not an
/// object full of zeroes a UI would render as a dead reflector.
///
/// Also exercises the two-call sizing contract every string-out entry point
/// in this ABI shares: a `len == 0` call returns the byte length needed and
/// writes nothing.
#[test]
fn ysf_state_is_an_empty_object_while_idle() {
    let cfg = null_config();
    let st = unsafe { iax_station_new(ptr::from_ref(&cfg)) };
    assert!(!st.is_null());

    let needed = unsafe { iax_station_ysf_state(st, ptr::null_mut(), 0) };
    assert_eq!(needed, 2, "`{{}}` is two bytes, excluding the NUL");

    let mut buf = [0 as std::ffi::c_char; 64];
    let n = unsafe { iax_station_ysf_state(st, buf.as_mut_ptr(), buf.len()) };
    assert_eq!(n, 2);
    let got = unsafe { CStr::from_ptr(buf.as_ptr()) }
        .to_str()
        .expect("the document is always UTF-8");
    assert_eq!(got, "{}");

    unsafe { iax_station_free(st) };
}

/// Disconnecting with nothing connected is a no-op, not an error — a UI that
/// tears down unconditionally on view-disappear must not see a failure.
#[test]
fn ysf_disconnect_while_idle_is_ok() {
    let cfg = null_config();
    let st = unsafe { iax_station_new(ptr::from_ref(&cfg)) };
    assert_eq!(unsafe { iax_station_ysf_disconnect(st) }, IAX_OK);
    assert_eq!(
        unsafe { iax_station_ysf_disconnect(st) },
        IAX_OK,
        "and it is idempotent"
    );
    unsafe { iax_station_free(st) };
}

/// No session, no document — `{}`, not `null` and not an object of zeroes a
/// UI would render as a dead link. Also exercises the two-call sizing
/// contract, exactly as the YSF test above does.
#[test]
fn m17_state_is_an_empty_object_while_idle() {
    let cfg = null_config();
    let st = unsafe { iax_station_new(ptr::from_ref(&cfg)) };
    assert!(!st.is_null());

    let needed = unsafe { iax_station_m17_state(st, ptr::null_mut(), 0) };
    assert_eq!(needed, 2, "`{{}}` is two bytes, excluding the NUL");

    let mut buf = [0 as std::ffi::c_char; 64];
    let n = unsafe { iax_station_m17_state(st, buf.as_mut_ptr(), buf.len()) };
    assert_eq!(n, 2);
    let got = unsafe { CStr::from_ptr(buf.as_ptr()) }
        .to_str()
        .expect("the document is always UTF-8");
    assert_eq!(got, "{}");

    unsafe { iax_station_free(st) };
}

/// A NULL station is refused rather than dereferenced on the M17 state entry
/// point too — the same contract the rest of this ABI gives.
#[test]
fn m17_state_refuses_a_null_station() {
    assert_eq!(
        unsafe { iax_station_m17_state(ptr::null_mut(), ptr::null_mut(), 0) },
        IAX_ERR_NULL
    );
}

/// A NULL station is refused rather than dereferenced, on every YSF entry
/// point — the same contract the rest of this ABI gives.
#[test]
fn ysf_entry_points_refuse_a_null_station() {
    assert_eq!(
        unsafe { iax_station_connect_ysf(ptr::null_mut(), ptr::null(), ptr::null(), ptr::null()) },
        IAX_ERR_NULL
    );
    assert_eq!(
        unsafe { iax_station_ysf_disconnect(ptr::null_mut()) },
        IAX_ERR_NULL
    );
    assert_eq!(
        unsafe { iax_station_ysf_state(ptr::null_mut(), ptr::null_mut(), 0) },
        IAX_ERR_NULL
    );
}

// --- iax-b9c2: the NXDN state document, offline ---

/// No link, no document — `{}`, exactly as YSF and M17 report it, and the
/// same two-call sizing contract.
#[test]
fn nxdn_state_is_an_empty_object_while_idle() {
    let cfg = null_config();
    let st = unsafe { iax_station_new(ptr::from_ref(&cfg)) };
    assert!(!st.is_null());

    let needed = unsafe { iax_station_nxdn_state(st, ptr::null_mut(), 0) };
    assert_eq!(needed, 2, "`{{}}` is two bytes, excluding the NUL");

    let mut buf = [0 as std::ffi::c_char; 64];
    let n = unsafe { iax_station_nxdn_state(st, buf.as_mut_ptr(), buf.len()) };
    assert_eq!(n, 2);
    let got = unsafe { CStr::from_ptr(buf.as_ptr()) }
        .to_str()
        .expect("the document is always UTF-8");
    assert_eq!(got, "{}");

    unsafe { iax_station_free(st) };
}

/// Disconnecting with nothing linked is a no-op, not an error — a UI that
/// tears down unconditionally on view-disappear must not see a failure.
#[test]
fn nxdn_disconnect_while_idle_is_ok() {
    let cfg = null_config();
    let st = unsafe { iax_station_new(ptr::from_ref(&cfg)) };
    assert_eq!(unsafe { iax_station_nxdn_disconnect(st) }, IAX_OK);
    assert_eq!(
        unsafe { iax_station_nxdn_disconnect(st) },
        IAX_OK,
        "and it is idempotent"
    );
    unsafe { iax_station_free(st) };
}

/// A NULL host or callsign is a NULL error, not a panic and not a connect
/// attempt. Both are required; `radio_id`/`talkgroup` are plain scalars and
/// cannot be NULL at all.
#[test]
fn nxdn_connect_requires_a_host_and_a_callsign() {
    let cfg = null_config();
    let st = unsafe { iax_station_new(ptr::from_ref(&cfg)) };
    let call = CString::new("N0CALL").unwrap();
    assert_eq!(
        unsafe { iax_station_connect_nxdn(st, ptr::null(), call.as_ptr(), 1, 1) },
        IAX_ERR_NULL,
        "a NULL host must be refused"
    );
    let host = CString::new("127.0.0.1:41400").unwrap();
    assert_eq!(
        unsafe { iax_station_connect_nxdn(st, host.as_ptr(), ptr::null(), 1, 1) },
        IAX_ERR_NULL,
        "a NULL callsign must be refused"
    );
    unsafe { iax_station_free(st) };
}

/// A NULL host or callsign is a NULL error, not a panic and not a connect
/// attempt. `options` is the optional one.
#[test]
fn ysf_connect_requires_a_host_and_a_callsign() {
    let cfg = null_config();
    let st = unsafe { iax_station_new(ptr::from_ref(&cfg)) };
    let call = CString::new("N0CALL").unwrap();
    assert_eq!(
        unsafe { iax_station_connect_ysf(st, ptr::null(), call.as_ptr(), ptr::null()) },
        IAX_ERR_NULL,
        "a NULL host must be refused"
    );
    let host = CString::new("127.0.0.1:42000").unwrap();
    assert_eq!(
        unsafe { iax_station_connect_ysf(st, host.as_ptr(), ptr::null(), ptr::null()) },
        IAX_ERR_NULL,
        "a NULL callsign must be refused"
    );
    unsafe { iax_station_free(st) };
}

// --- Vocoder trust (on-air safety) ---
//
// Nothing here opens a serial port. A station with an empty trust list
// refuses every AMBE connect before it enumerates anything, which is what
// makes the connect test below safe to run on a machine with sticks and
// radio cables plugged in. Enrolment itself is never exercised against real
// hardware: only its argument guards are.

fn read_trust(st: *mut IaxStation) -> String {
    let mut buf = [0u8; 256];
    let n = unsafe { iax_station_vocoder_trust(st, buf.as_mut_ptr().cast(), buf.len()) };
    assert!(n >= 0);
    CStr::from_bytes_until_nul(&buf)
        .unwrap()
        .to_str()
        .unwrap()
        .to_string()
}

#[test]
fn vocoder_trust_round_trips_and_null_clears() {
    let scfg = null_config();
    let st = unsafe { iax_station_new(std::ptr::from_ref(&scfg)) };
    assert_eq!(read_trust(st), "", "a new station trusts nothing");

    let list = CString::new("TESTSER1, TESTSER2\nTESTSER1").unwrap();
    assert_eq!(
        unsafe { iax_station_set_vocoder_trust(st, list.as_ptr()) },
        IAX_OK
    );
    assert_eq!(read_trust(st), "TESTSER1\nTESTSER2");

    // A DVstick 33's tag survives the round trip.
    let list = CString::new("TESTSER1,TESTSER3=AMBE3003").unwrap();
    assert_eq!(
        unsafe { iax_station_set_vocoder_trust(st, list.as_ptr()) },
        IAX_OK
    );
    assert_eq!(read_trust(st), "TESTSER1\nTESTSER3=AMBE3003");

    assert_eq!(
        unsafe { iax_station_set_vocoder_trust(st, ptr::null()) },
        IAX_OK
    );
    assert_eq!(read_trust(st), "", "NULL trusts nothing");
    unsafe { iax_station_free(st) };
}

#[test]
fn vocoder_trust_guards() {
    let list = CString::new("TESTSER1").unwrap();
    assert_eq!(
        unsafe { iax_station_set_vocoder_trust(ptr::null_mut(), list.as_ptr()) },
        IAX_ERR_NULL
    );
    assert_eq!(
        unsafe { iax_station_vocoder_trust(ptr::null_mut(), ptr::null_mut(), 0) },
        IAX_ERR_NULL
    );
    let scfg = null_config();
    let st = unsafe { iax_station_new(std::ptr::from_ref(&scfg)) };
    let bad: &[u8] = b"\xff\xfe\0";
    assert_eq!(
        unsafe { iax_station_set_vocoder_trust(st, bad.as_ptr().cast()) },
        IAX_ERR_UTF8
    );
    unsafe { iax_station_free(st) };
}

#[test]
fn connect_dstar_with_no_trusted_vocoder_is_refused_by_name() {
    let scfg = null_config();
    let st = unsafe { iax_station_new(std::ptr::from_ref(&scfg)) };
    let host = CString::new("127.0.0.1").unwrap();
    let call = CString::new("N0CALL").unwrap();
    let rc = unsafe {
        iax_station_connect_dstar(
            st,
            host.as_ptr(),
            30001,
            cc(b'A'),
            call.as_ptr(),
            ptr::null(),
        )
    };
    assert_eq!(rc, IAX_ERR_DSTAR);
    let mut buf = [0u8; 256];
    unsafe { iax_station_last_error(st, buf.as_mut_ptr().cast(), buf.len()) };
    let msg = CStr::from_bytes_until_nul(&buf).unwrap().to_str().unwrap();
    assert!(
        msg.ends_with("No trusted vocoder — add one in Settings → Hardware"),
        "the refusal names its reason, got {msg:?}"
    );
    unsafe { iax_station_free(st) };
}

#[test]
fn vocoder_enrol_guards() {
    assert_eq!(
        unsafe { astar_vocoder_enrol(ptr::null(), ptr::null_mut(), 0) },
        IAX_ERR_NULL
    );
    let bad: &[u8] = b"\xff\xfe\0";
    assert_eq!(
        unsafe { astar_vocoder_enrol(bad.as_ptr().cast(), ptr::null_mut(), 0) },
        IAX_ERR_UTF8
    );
}

#[test]
fn vocoder_enrol_codes_are_stable() {
    assert_eq!(IaxVocoderEnrol::Trusted as i32, 0);
    assert_eq!(IaxVocoderEnrol::Unsupported as i32, 1);
    assert_eq!(IaxVocoderEnrol::WrongDevice as i32, 2);
    assert_eq!(IaxVocoderEnrol::NoAnswer as i32, 3);
    assert_eq!(IaxVocoderEnrol::OpenFailed as i32, 4);
    assert_eq!(IaxVocoderEnrol::NotFound as i32, 5);
    assert_eq!(IaxVocoderEnrol::NotCompiled as i32, 6);
}

// --- EchoLink: error code, idle documents, flags and NULL guards (offline) ---
//
// None of these logs in or calls anyone: a fresh station is logged out, and
// every refusal below happens before a socket is opened.

#[test]
fn echolink_error_code_has_its_text() {
    // -24, not -23: -23 is IAX_ERR_RECORD.
    assert_eq!(IAX_ERR_ECHOLINK, -24);
    assert_ne!(IAX_ERR_ECHOLINK, IAX_ERR_DMR);
    let text = unsafe { CStr::from_ptr(iax_error_text(IAX_ERR_ECHOLINK)) };
    assert_eq!(text.to_str().expect("utf8"), "echolink error");
}

#[test]
fn echolink_state_is_empty_object_when_logged_out() {
    let cfg = null_config();
    let st = unsafe { iax_station_new(std::ptr::from_ref(&cfg)) };
    let needed = unsafe { iax_station_echolink_state(st, ptr::null_mut(), 0) };
    assert_eq!(needed, 2, "a sizing query reports the length of `{{}}`");
    let mut buf = vec![0 as std::ffi::c_char; 16];
    let n = unsafe { iax_station_echolink_state(st, buf.as_mut_ptr(), buf.len()) };
    assert_eq!(n, needed);
    let json = unsafe { CStr::from_ptr(buf.as_ptr()) }.to_str().unwrap();
    assert_eq!(json, "{}");
    unsafe { iax_station_free(st) };
}

#[test]
fn echolink_stations_is_an_empty_array_when_logged_out() {
    let cfg = null_config();
    let st = unsafe { iax_station_new(std::ptr::from_ref(&cfg)) };
    let needed = unsafe { iax_station_echolink_stations(st, ptr::null_mut(), 0) };
    assert_eq!(needed, 2);
    let mut buf = vec![0 as std::ffi::c_char; 16];
    let n = unsafe { iax_station_echolink_stations(st, buf.as_mut_ptr(), buf.len()) };
    assert_eq!(n, needed);
    let json = unsafe { CStr::from_ptr(buf.as_ptr()) }.to_str().unwrap();
    assert_eq!(json, "[]");
    unsafe { iax_station_free(st) };
}

#[test]
fn echolink_flags_are_false_on_a_fresh_station() {
    let cfg = null_config();
    let st = unsafe { iax_station_new(std::ptr::from_ref(&cfg)) };
    let mut state = IaxState {
        status: IaxStatus::Hangup,
        ptt: false,
        remote_ptt: false,
        tx_db: 0.0,
        rx_db: 0.0,
        input_db: 0.0,
        rtt_ms: -1,
        mode: IaxMode::Wt,
        tx_reanchors: 0,
        tx_capture_overruns: 0,
        rx_underruns: 0,
        rx_jitter_ms: 0,
        rx_jb_depth_ms: 0,
        rx_frames_lost: 0,
        rx_frames_late: 0,
        rx_frames_ooo: 0,
        rx_jb_enabled: true,
        rx_jb_min_ms: 40,
        rx_jb_max_ms: 200,
        denoise_chain: IaxDenoiseChain::NotCapturing,
        denoise_device_rate: 0,
        denoise_live: false,
        negotiated_format: 0,
        dtmf_played: 0,
        dtmf_total: 0,
        m17_available: false,
        m17_active: false,
        dstar_available: false,
        dstar_active: false,
        ysf_available: false,
        ysf_active: false,
        nxdn_available: false,
        nxdn_active: false,
        dmr_available: false,
        dmr_active: false,
        p25_available: false,
        p25_active: false,
        // Pre-poisoned, to prove the snapshot overwrites them.
        echolink_available: !cfg!(feature = "echolink"),
        echolink_active: true,
        echolink_logged_in: true,
        speaker_stopped: true,
        mic_stopped: true,
        ptt_sources: 0,
        ptt_latched: 0,
        ptt_forced_seq: 0,
        ptt_forced_sources: 0,
        ptt_forced_reason: IAX_PTT_FORCED_NONE,
        ptt_tx_timeout_ms: 120_000,
        vox_db: 0.0,
    };
    assert_eq!(
        unsafe { iax_station_snapshot(st, std::ptr::from_mut(&mut state)) },
        IAX_OK
    );
    assert!(!state.echolink_active);
    assert!(!state.echolink_logged_in);
    // Availability is this library's own `echolink` feature (and the
    // station's): on in a default build, off without the feature.
    #[cfg(feature = "echolink")]
    assert!(state.echolink_available, "a default build has EchoLink");
    #[cfg(not(feature = "echolink"))]
    assert!(
        !state.echolink_available,
        "a build without the feature must not offer EchoLink"
    );
    unsafe { iax_station_free(st) };
}

#[test]
fn null_arguments_are_iax_err_null() {
    let null = ptr::null_mut();
    let call = c"KX7ABC".as_ptr();
    let pass = c"pw".as_ptr();
    let servers = c"127.0.0.1:5200".as_ptr();
    // A NULL station, on every entry point.
    unsafe {
        assert_eq!(
            iax_station_echolink_login(null, call, pass, servers),
            IAX_ERR_NULL
        );
        assert_eq!(iax_station_echolink_logout(null), IAX_ERR_NULL);
        assert_eq!(iax_station_echolink_connect(null, call), IAX_ERR_NULL);
        assert_eq!(iax_station_echolink_disconnect(null), IAX_ERR_NULL);
        assert_eq!(iax_station_echolink_refresh_list(null), IAX_ERR_NULL);
        assert_eq!(iax_station_echolink_send_chat(null, call), IAX_ERR_NULL);
        assert_eq!(iax_station_echolink_set_location(null, call), IAX_ERR_NULL);
        assert_eq!(
            iax_station_echolink_state(null, ptr::null_mut(), 0),
            IAX_ERR_NULL
        );
        assert_eq!(
            iax_station_echolink_stations(null, ptr::null_mut(), 0),
            IAX_ERR_NULL
        );
    }
    // A NULL string argument on a real station. A NULL password is a caller
    // bug, not an empty password. Without this library's `echolink` feature
    // the gate refuses before any argument is read, so the code is
    // IAX_ERR_ECHOLINK there.
    let want = if cfg!(feature = "echolink") {
        IAX_ERR_NULL
    } else {
        IAX_ERR_ECHOLINK
    };
    let cfg = null_config();
    let st = unsafe { iax_station_new(std::ptr::from_ref(&cfg)) };
    unsafe {
        assert_eq!(
            iax_station_echolink_login(st, ptr::null(), pass, servers),
            want
        );
        assert_eq!(
            iax_station_echolink_login(st, call, ptr::null(), servers),
            want
        );
        assert_eq!(
            iax_station_echolink_login(st, call, pass, ptr::null()),
            want
        );
        assert_eq!(iax_station_echolink_connect(st, ptr::null()), want);
        assert_eq!(iax_station_echolink_send_chat(st, ptr::null()), want);
        assert_eq!(iax_station_echolink_set_location(st, ptr::null()), want);
    }
    unsafe { iax_station_free(st) };
}

#[cfg(feature = "echolink")]
#[test]
fn echolink_refusals_report_the_echolink_code() {
    // Every one of these is refused before a thread or a socket starts.
    let cfg = null_config();
    let st = unsafe { iax_station_new(std::ptr::from_ref(&cfg)) };
    let servers = c"127.0.0.1:5200".as_ptr();
    unsafe {
        // Empty callsign, empty password, no non-empty server.
        assert_eq!(
            iax_station_echolink_login(st, c"".as_ptr(), c"pw".as_ptr(), servers),
            IAX_ERR_ECHOLINK
        );
        assert_eq!(
            iax_station_echolink_login(st, c"KX7ABC".as_ptr(), c"".as_ptr(), servers),
            IAX_ERR_ECHOLINK
        );
        assert_eq!(
            iax_station_echolink_login(st, c"KX7ABC".as_ptr(), c"pw".as_ptr(), c"\n  \n".as_ptr()),
            IAX_ERR_ECHOLINK
        );
        // An empty target, and a call while not logged in.
        assert_eq!(
            iax_station_echolink_connect(st, c" ".as_ptr()),
            IAX_ERR_ECHOLINK
        );
        assert_eq!(
            iax_station_echolink_connect(st, c"1234".as_ptr()),
            IAX_ERR_ECHOLINK
        );
        // Chat with no call in hand.
        assert_eq!(
            iax_station_echolink_send_chat(st, c"hi".as_ptr()),
            IAX_ERR_NOT_CONNECTED
        );
        // A fresh list needs a login.
        assert_eq!(iax_station_echolink_refresh_list(st), IAX_ERR_ECHOLINK);
        // A password the directory line cannot carry: CR, LF, or a 0xAC
        // byte (U+00AC is C2 AC in UTF-8).
        for bad in [c"pa\rss", c"pa\nss", c"pa\u{ac}ss"] {
            assert_eq!(
                iax_station_echolink_login(st, c"KX7ABC".as_ptr(), bad.as_ptr(), servers),
                IAX_ERR_ECHOLINK
            );
        }
        // Logout, hang-up and location are fine with nothing running.
        assert_eq!(
            iax_station_echolink_set_location(st, c"Seattle".as_ptr()),
            IAX_OK
        );
        assert_eq!(iax_station_echolink_disconnect(st), IAX_OK);
        assert_eq!(iax_station_echolink_logout(st), IAX_OK);
    }
    // The last error never carries the password. The servers are refused
    // AFTER the callsign and password are accepted, so the password has been
    // copied and handed over by the time the error is written.
    let mut buf = vec![0 as std::ffi::c_char; 512];
    unsafe {
        assert_eq!(
            iax_station_echolink_login(
                st,
                c"KX7ABC".as_ptr(),
                c"hunter2".as_ptr(),
                c"   \n \t ".as_ptr()
            ),
            IAX_ERR_ECHOLINK
        );
        iax_station_last_error(st, buf.as_mut_ptr(), buf.len());
    }
    let last = unsafe { CStr::from_ptr(buf.as_ptr()) }.to_str().unwrap();
    assert_ne!(last, "");
    assert!(!last.contains("hunter2"), "{last}");
    unsafe { iax_station_free(st) };
}

/// Without this library's `echolink` feature, a well-formed login is refused
/// at the gate, even though astar-station below still has `EchoLink` from its
/// own defaults: off here means nothing starts. The server is loopback, so
/// even a broken gate could reach nothing but this machine.
#[cfg(not(feature = "echolink"))]
#[test]
fn echolink_entry_points_refuse_without_the_feature() {
    let cfg = null_config();
    let st = unsafe { iax_station_new(std::ptr::from_ref(&cfg)) };
    let call = c"KX7ABC".as_ptr();
    unsafe {
        assert_eq!(
            iax_station_echolink_login(st, call, c"pw".as_ptr(), c"127.0.0.1:5200".as_ptr()),
            IAX_ERR_ECHOLINK
        );
        let mut buf = vec![0 as std::ffi::c_char; 512];
        iax_station_last_error(st, buf.as_mut_ptr(), buf.len());
        let last = CStr::from_ptr(buf.as_ptr()).to_str().unwrap();
        assert!(last.contains("echolink support not compiled in"), "{last}");
        // Nothing started: no login is running or failed.
        let mut doc = vec![0 as std::ffi::c_char; 64];
        iax_station_echolink_state(st, doc.as_mut_ptr(), doc.len());
        assert_eq!(CStr::from_ptr(doc.as_ptr()).to_str().unwrap(), "{}");
        // Every other action is refused the same way.
        assert_eq!(iax_station_echolink_logout(st), IAX_ERR_ECHOLINK);
        assert_eq!(
            iax_station_echolink_connect(st, c"1234".as_ptr()),
            IAX_ERR_ECHOLINK
        );
        assert_eq!(iax_station_echolink_disconnect(st), IAX_ERR_ECHOLINK);
        assert_eq!(iax_station_echolink_refresh_list(st), IAX_ERR_ECHOLINK);
        assert_eq!(
            iax_station_echolink_send_chat(st, c"hi".as_ptr()),
            IAX_ERR_ECHOLINK
        );
        assert_eq!(
            iax_station_echolink_set_location(st, c"Seattle".as_ptr()),
            IAX_ERR_ECHOLINK
        );
        let mut stations = vec![0 as std::ffi::c_char; 64];
        iax_station_echolink_stations(st, stations.as_mut_ptr(), stations.len());
        assert_eq!(CStr::from_ptr(stations.as_ptr()).to_str().unwrap(), "[]");
    }
    unsafe { iax_station_free(st) };
}

// --- Recording: iax_station_record_start / _stop / _state_json ---

/// Read `iax_station_record_state_json` into a `String`: size, then fill.
fn record_state_json(st: *mut IaxStation) -> String {
    let needed = unsafe { iax_station_record_state_json(st, ptr::null_mut(), 0) };
    assert!(needed > 0, "the state is never empty JSON");
    let mut buf = vec![0 as std::ffi::c_char; usize::try_from(needed).unwrap() + 1];
    let wrote = unsafe { iax_station_record_state_json(st, buf.as_mut_ptr(), buf.len()) };
    assert_eq!(wrote, needed);
    unsafe { CStr::from_ptr(buf.as_ptr()) }
        .to_str()
        .unwrap()
        .to_owned()
}

/// With no call or digital session there is nothing to record: the start is
/// refused as not connected, and `last_error` says so.
#[test]
fn record_start_while_idle_returns_not_connected() {
    let cfg = null_config();
    let st = unsafe { iax_station_new(ptr::from_ref(&cfg)) };
    let dir = CString::new(
        std::env::temp_dir()
            .join("astar-ffi-record")
            .to_str()
            .unwrap(),
    )
    .unwrap();
    let label = CString::new("AllStar 2000").unwrap();
    let rc = unsafe { iax_station_record_start(st, dir.as_ptr(), 0, false, label.as_ptr(), 0) };
    assert_eq!(rc, IAX_ERR_NOT_CONNECTED);
    let mut buf = [0 as std::ffi::c_char; 128];
    let n = unsafe { iax_station_last_error(st, buf.as_mut_ptr(), buf.len()) };
    assert!(n > 0, "the refusal is explained through last_error");
    unsafe { iax_station_free(st) };
}

/// Only 0, 1 and 2 name a layout; anything else is unsupported, and NULL or
/// non-UTF-8 strings are refused before the station is asked.
#[test]
fn record_start_rejects_an_unknown_layout() {
    let cfg = null_config();
    let st = unsafe { iax_station_new(ptr::from_ref(&cfg)) };
    let dir = CString::new("/tmp/astar-ffi-record").unwrap();
    let label = CString::new("AllStar 2000").unwrap();
    for layout in [7, -1, 3] {
        assert_eq!(
            unsafe { iax_station_record_start(st, dir.as_ptr(), layout, false, label.as_ptr(), 0) },
            IAX_ERR_UNSUPPORTED,
            "layout {layout}"
        );
    }
    assert_eq!(
        unsafe { iax_station_record_start(st, ptr::null(), 0, false, label.as_ptr(), 0) },
        IAX_ERR_NULL
    );
    assert_eq!(
        unsafe { iax_station_record_start(st, dir.as_ptr(), 0, false, ptr::null(), 0) },
        IAX_ERR_NULL
    );
    let bad = CString::new(vec![0xff_u8, 0xfe]).unwrap();
    assert_eq!(
        unsafe { iax_station_record_start(st, bad.as_ptr(), 0, false, label.as_ptr(), 0) },
        IAX_ERR_UTF8
    );
    assert_eq!(
        unsafe { iax_station_record_start(st, dir.as_ptr(), 0, false, bad.as_ptr(), 0) },
        IAX_ERR_UTF8
    );
    assert_eq!(
        unsafe {
            iax_station_record_start(ptr::null_mut(), dir.as_ptr(), 0, false, label.as_ptr(), 0)
        },
        IAX_ERR_NULL
    );
    unsafe { iax_station_free(st) };
}

/// A new station reports the idle state with every pinned key; a stop while
/// idle is a no-op.
#[test]
fn record_state_json_reports_idle() {
    let cfg = null_config();
    let st = unsafe { iax_station_new(ptr::from_ref(&cfg)) };
    assert_eq!(unsafe { iax_station_record_stop(st) }, IAX_OK);
    assert_eq!(unsafe { iax_station_record_stop(st) }, IAX_OK);
    let v: serde_json::Value = serde_json::from_str(&record_state_json(st)).unwrap();
    assert_eq!(v["recording"], false);
    assert_eq!(v["elapsed_ms"], 0);
    assert_eq!(v["files"], serde_json::json!([]));
    assert_eq!(v["dropped_frames"], 0);
    assert!(v["error"].is_null());
    assert_eq!(v["layout"], "stereo");
    assert_eq!(
        unsafe { iax_station_record_stop(ptr::null_mut()) },
        IAX_ERR_NULL
    );
    unsafe { iax_station_free(st) };
}

/// `len == 0` is a sizing query; a short buffer is truncated, NUL-terminated,
/// and still reports the full size.
#[test]
fn record_state_json_fill_buf_reports_needed_size() {
    let cfg = null_config();
    let st = unsafe { iax_station_new(ptr::from_ref(&cfg)) };
    let needed = unsafe { iax_station_record_state_json(st, ptr::null_mut(), 0) };
    assert!(needed > 0);
    let mut short = [0x7f as std::ffi::c_char; 8];
    let n = unsafe { iax_station_record_state_json(st, short.as_mut_ptr(), short.len()) };
    assert_eq!(n, needed);
    assert_eq!(short[7], 0, "a truncated fill is NUL-terminated");
    assert_eq!(
        unsafe { iax_station_record_state_json(ptr::null_mut(), ptr::null_mut(), 0) },
        IAX_ERR_NULL
    );
    unsafe { iax_station_free(st) };
}

/// A new station reports no stopped speaker or mic. Every byte is poisoned
/// to `0x01` first (so both bools read `true`), so each assertion proves the
/// snapshot wrote the flag.
#[test]
fn a_new_station_reports_nothing_stopped() {
    let cfg = null_config();
    let st = unsafe { iax_station_new(std::ptr::from_ref(&cfg)) };
    assert!(!st.is_null());
    let mut out = std::mem::MaybeUninit::<IaxState>::uninit();
    // SAFETY: writes `size_of::<IaxState>()` bytes into storage of that size.
    unsafe { out.as_mut_ptr().write_bytes(0x01, 1) };
    assert_eq!(
        unsafe { iax_station_snapshot(st, out.as_mut_ptr()) },
        IAX_OK
    );
    // SAFETY: the snapshot returned `IAX_OK`, so it wrote a whole `IaxState`.
    let state = unsafe { out.assume_init() };
    assert!(!state.speaker_stopped);
    assert!(!state.mic_stopped);
    unsafe { iax_station_free(st) };
}

/// The two stopped-device flags are appended after `echolink_logged_in` and
/// nothing else moved. A binding that mirrors `IaxState` by hand (the Python
/// one does) must add them in this order, before the six PTT fields that
/// follow them.
#[test]
fn the_stopped_flags_are_the_last_two_fields() {
    use std::mem::offset_of;
    assert_eq!(
        offset_of!(IaxState, speaker_stopped),
        offset_of!(IaxState, echolink_logged_in) + 1
    );
    assert_eq!(
        offset_of!(IaxState, mic_stopped),
        offset_of!(IaxState, speaker_stopped) + 1
    );
}

// --- Bluetooth PTT: station PTT sources, the lease, the transmit time-out ---
//
// On-air safety: every station below is idle (built from `null_config()` and
// never connected), so a press is refused by the console with
// IAX_ERR_NOT_CONNECTED before anything could key. Nothing here dials, binds
// a port, or opens a device.

fn new_station() -> *mut IaxStation {
    let cfg = null_config();
    let st = unsafe { iax_station_new(ptr::from_ref(&cfg)) };
    assert!(!st.is_null(), "station construction must succeed");
    st
}

fn snapshot_of(st: *mut IaxStation) -> IaxState {
    let mut state = unsafe { std::mem::zeroed::<IaxState>() };
    assert_eq!(unsafe { iax_station_snapshot(st, &raw mut state) }, IAX_OK);
    state
}

fn last_error_of(st: *mut IaxStation) -> String {
    let mut buf = [cc(0); 256];
    let rc = unsafe { iax_station_last_error(st, buf.as_mut_ptr(), buf.len()) };
    assert!(rc >= 0, "iax_station_last_error returned {rc}");
    unsafe { CStr::from_ptr(buf.as_ptr()) }
        .to_str()
        .unwrap()
        .to_owned()
}

#[test]
fn ptt_error_codes_and_texts_are_pinned() {
    assert_eq!(
        [IAX_ERR_NOT_LEASED, IAX_ERR_INVALID, IAX_ERR_PTT_LATCHED],
        [-25, -26, -27]
    );
    for (code, want) in [
        (IAX_ERR_NOT_LEASED, "ptt source holds no lease"),
        (IAX_ERR_INVALID, "invalid argument"),
        (
            IAX_ERR_PTT_LATCHED,
            "ptt source is latched: release it first",
        ),
    ] {
        let text = unsafe { CStr::from_ptr(iax_error_text(code)) }
            .to_str()
            .unwrap();
        assert_eq!(text, want, "code {code}");
    }
    assert_eq!(
        [
            IAX_PTT_MANUAL,
            IAX_PTT_VOX,
            IAX_PTT_SERIAL,
            IAX_PTT_BLUETOOTH,
            IAX_PTT_LEGACY,
            IAX_PTT_PICTURE
        ],
        [0, 1, 2, 3, 4, 5]
    );
    assert_eq!(
        [
            IAX_PTT_FORCED_NONE,
            IAX_PTT_FORCED_LEASE_EXPIRED,
            IAX_PTT_FORCED_TX_TIMEOUT
        ],
        [0, 1, 2]
    );
}

#[test]
fn ptt_entry_points_refuse_a_null_station() {
    let null = ptr::null_mut();
    assert_eq!(
        unsafe { iax_station_ptt_source(null, IAX_PTT_MANUAL, true) },
        IAX_ERR_NULL
    );
    assert_eq!(unsafe { iax_station_ptt_stop_all(null) }, IAX_ERR_NULL);
    assert_eq!(
        unsafe { iax_station_ptt_lease_press(null, IAX_PTT_BLUETOOTH, 1500) },
        IAX_ERR_NULL
    );
    assert_eq!(
        unsafe { iax_station_ptt_lease_renew(null, IAX_PTT_BLUETOOTH) },
        IAX_ERR_NULL
    );
    assert_eq!(
        unsafe { iax_station_set_tx_timeout_ms(null, 120_000) },
        IAX_ERR_NULL
    );
}

/// The time-out can never be turned off or set outside 1 to 10 minutes from
/// C, and a refusal keeps whatever value was in force, not the default. A
/// zero-length lease is refused too: it would be a press that unkeys itself
/// on the next watchdog tick, which no caller means.
#[test]
fn ffi_rejects_zero_ttl_and_out_of_range_tx_timeout() {
    let st = new_station();
    assert_eq!(snapshot_of(st).ptt_tx_timeout_ms, 120_000);

    for ms in [0, 1, 59_999, 600_001, u32::MAX] {
        assert_eq!(
            unsafe { iax_station_set_tx_timeout_ms(st, ms) },
            IAX_ERR_INVALID,
            "{ms} ms must be refused"
        );
        assert_eq!(
            snapshot_of(st).ptt_tx_timeout_ms,
            120_000,
            "a refused {ms} ms must keep the old value"
        );
    }

    assert_eq!(unsafe { iax_station_set_tx_timeout_ms(st, 60_000) }, IAX_OK);
    assert_eq!(snapshot_of(st).ptt_tx_timeout_ms, 60_000);
    for ms in [0, 59_999, 600_001] {
        assert_eq!(
            unsafe { iax_station_set_tx_timeout_ms(st, ms) },
            IAX_ERR_INVALID,
            "{ms} ms must be refused"
        );
        assert_eq!(
            snapshot_of(st).ptt_tx_timeout_ms,
            60_000,
            "a refused {ms} ms must keep the value in force, not the default"
        );
    }
    assert_eq!(
        unsafe { iax_station_set_tx_timeout_ms(st, 600_000) },
        IAX_OK
    );
    assert_eq!(snapshot_of(st).ptt_tx_timeout_ms, 600_000);
    assert_eq!(
        unsafe { iax_station_set_tx_timeout_ms(st, 0) },
        IAX_ERR_INVALID
    );
    assert_eq!(snapshot_of(st).ptt_tx_timeout_ms, 600_000);

    assert_eq!(
        unsafe { iax_station_ptt_lease_press(st, IAX_PTT_BLUETOOTH, 0) },
        IAX_ERR_INVALID,
        "a 0 ms lease is refused"
    );
    let s = snapshot_of(st);
    assert_eq!(s.ptt_sources, 0, "a refused TTL must not hold");
    assert_eq!(s.ptt_latched, 0, "a refused TTL must not latch");
    unsafe { iax_station_free(st) };
}

#[test]
fn ptt_lease_press_bounds_and_bluetooth_only() {
    let st = new_station();
    assert_eq!(
        unsafe { iax_station_ptt_lease_press(st, IAX_PTT_BLUETOOTH, 5001) },
        IAX_ERR_INVALID,
        "a lease longer than 5 s is refused"
    );
    for src in [IAX_PTT_MANUAL, IAX_PTT_VOX, IAX_PTT_SERIAL, IAX_PTT_LEGACY] {
        assert_eq!(
            unsafe { iax_station_ptt_lease_press(st, src, 1500) },
            IAX_ERR_INVALID,
            "source {src} cannot hold a lease"
        );
    }
    assert_eq!(
        snapshot_of(st).ptt_latched,
        0,
        "argument refusals latch nothing"
    );

    // Both TTL boundaries are accepted as arguments and reach the console,
    // which refuses because the station is idle: the press is rolled back
    // and the source latched until it releases.
    for ttl in [1, 5000] {
        assert_eq!(
            unsafe { iax_station_ptt_lease_press(st, IAX_PTT_BLUETOOTH, ttl) },
            IAX_ERR_NOT_CONNECTED,
            "ttl {ttl} ms is in range"
        );
        let s = snapshot_of(st);
        assert_eq!(s.ptt_sources, 0);
        assert_eq!(s.ptt_latched, 1 << IAX_PTT_BLUETOOTH);
        assert_eq!(
            unsafe { iax_station_ptt_source(st, IAX_PTT_BLUETOOTH, false) },
            IAX_OK
        );
        assert_eq!(snapshot_of(st).ptt_latched, 0, "release re-arms");
    }
    unsafe { iax_station_free(st) };
}

#[test]
fn renew_on_an_unleased_source_is_not_leased() {
    let st = new_station();
    assert_eq!(
        unsafe { iax_station_ptt_lease_renew(st, IAX_PTT_BLUETOOTH) },
        IAX_ERR_NOT_LEASED
    );
    assert_eq!(last_error_of(st), "ptt source holds no lease");
    assert_eq!(
        unsafe { iax_station_ptt_lease_renew(st, IAX_PTT_MANUAL) },
        IAX_ERR_NOT_LEASED
    );

    // A refused lease press leaves no lease behind, and renew never presses.
    assert_eq!(
        unsafe { iax_station_ptt_lease_press(st, IAX_PTT_BLUETOOTH, 1500) },
        IAX_ERR_NOT_CONNECTED
    );
    assert_eq!(
        unsafe { iax_station_ptt_lease_renew(st, IAX_PTT_BLUETOOTH) },
        IAX_ERR_NOT_LEASED
    );
    assert_eq!(snapshot_of(st).ptt_sources, 0, "renew must never press");
    unsafe { iax_station_free(st) };
}

#[test]
fn stop_all_while_idle_is_ok() {
    let st = new_station();
    assert_eq!(unsafe { iax_station_ptt_stop_all(st) }, IAX_OK);
    let s = snapshot_of(st);
    assert_eq!(s.ptt_sources, 0);
    assert_eq!(s.ptt_latched, 0, "nothing was held, so nothing is latched");
    assert_eq!(s.ptt_forced_seq, 0, "stop_all is not a forced stop");
    unsafe { iax_station_free(st) };
}

#[test]
fn release_is_never_refused_even_idle() {
    let st = new_station();
    for src in [
        IAX_PTT_MANUAL,
        IAX_PTT_VOX,
        IAX_PTT_SERIAL,
        IAX_PTT_BLUETOOTH,
        IAX_PTT_LEGACY,
        IAX_PTT_PICTURE,
    ] {
        assert_eq!(
            unsafe { iax_station_ptt_source(st, src, false) },
            IAX_OK,
            "release of source {src}"
        );
    }
    unsafe { iax_station_free(st) };
}

/// A source id this library does not define is refused, never mapped onto a
/// default: a newer binding's id must not key as `Manual`.
#[test]
fn unknown_ptt_source_is_invalid_and_touches_nothing() {
    let st = new_station();
    for src in [6, 31, u32::MAX] {
        for on in [true, false] {
            assert_eq!(
                unsafe { iax_station_ptt_source(st, src, on) },
                IAX_ERR_INVALID,
                "ptt_source({src}, {on})"
            );
        }
        assert_eq!(
            unsafe { iax_station_ptt_lease_press(st, src, 1500) },
            IAX_ERR_INVALID,
            "lease_press({src})"
        );
        assert_eq!(
            unsafe { iax_station_ptt_lease_renew(st, src) },
            IAX_ERR_INVALID,
            "lease_renew({src})"
        );
    }
    assert_eq!(last_error_of(st), "invalid argument: unknown ptt source");
    let s = snapshot_of(st);
    assert_eq!(s.ptt_sources, 0);
    assert_eq!(s.ptt_latched, 0);
    unsafe { iax_station_free(st) };
}

/// Only the engine's picture sender holds `IAX_PTT_PICTURE`: a press from a
/// client is refused and holds or latches nothing.
#[test]
fn picture_source_cannot_be_pressed_from_outside() {
    let st = new_station();
    assert_eq!(
        unsafe { iax_station_ptt_source(st, IAX_PTT_PICTURE, true) },
        IAX_ERR_INVALID
    );
    assert_eq!(
        last_error_of(st),
        "invalid argument: picture presses come only from send_picture"
    );
    let s = snapshot_of(st);
    assert_eq!((s.ptt_sources, s.ptt_latched), (0, 0));
    unsafe { iax_station_free(st) };
}

#[test]
fn ptt_source_refused_press_latches_until_release() {
    let st = new_station();
    assert_eq!(
        unsafe { iax_station_ptt_source(st, IAX_PTT_MANUAL, true) },
        IAX_ERR_NOT_CONNECTED
    );
    let s = snapshot_of(st);
    assert!(!s.ptt);
    assert_eq!(s.ptt_sources, 0, "a refused press is rolled back");
    assert_eq!(s.ptt_latched, 1 << IAX_PTT_MANUAL);
    assert_eq!(
        unsafe { iax_station_ptt_source(st, IAX_PTT_MANUAL, true) },
        IAX_ERR_PTT_LATCHED,
        "held through a refusal: let go before keying again"
    );
    assert_eq!(
        unsafe { iax_station_ptt_source(st, IAX_PTT_MANUAL, false) },
        IAX_OK
    );
    assert_eq!(snapshot_of(st).ptt_latched, 0);
    assert_eq!(
        unsafe { iax_station_ptt_source(st, IAX_PTT_MANUAL, true) },
        IAX_ERR_NOT_CONNECTED,
        "a fresh press after release is judged afresh"
    );
    unsafe { iax_station_free(st) };
}

/// `iax_station_set_ptt` is the `Legacy` source, and a Legacy press the
/// console refuses latches nothing (Rob, 2026-10-09): a `/key` sent before a
/// call is up must not make the next `/key` answer "latched". The same holds
/// for `iax_station_ptt_source(IAX_PTT_LEGACY, true)`.
#[test]
fn legacy_press_refused_while_idle_latches_nothing() {
    let st = new_station();
    for attempt in 1..=2 {
        assert_eq!(
            unsafe { iax_station_set_ptt(st, true) },
            IAX_ERR_NOT_CONNECTED,
            "set_ptt(true) attempt {attempt} is the console's refusal, not PTT_LATCHED"
        );
        let s = snapshot_of(st);
        assert_eq!(s.ptt_sources, 0, "a refused Legacy press is rolled back");
        assert_eq!(s.ptt_latched, 0, "a refused Legacy press latches nothing");
    }
    for attempt in 1..=2 {
        assert_eq!(
            unsafe { iax_station_ptt_source(st, IAX_PTT_LEGACY, true) },
            IAX_ERR_NOT_CONNECTED,
            "ptt_source(LEGACY) attempt {attempt}"
        );
        assert_eq!(snapshot_of(st).ptt_latched, 0);
    }
    assert_eq!(
        unsafe { iax_station_set_ptt(st, false) },
        IAX_ERR_NOT_CONNECTED,
        "set_ptt(false) still reaches the console, which is idle"
    );
    assert_eq!(snapshot_of(st).ptt_latched, 0);
    unsafe { iax_station_free(st) };
}

/// Bluetooth keys only through a lease: a plain press is refused before the
/// arbiter is touched, so nothing holds and nothing latches, and the engine
/// bounds every Bluetooth hold. Its release is still accepted.
#[test]
fn bluetooth_press_without_lease_is_invalid() {
    let st = new_station();
    assert_eq!(
        unsafe { iax_station_ptt_source(st, IAX_PTT_BLUETOOTH, true) },
        IAX_ERR_INVALID
    );
    assert_eq!(
        last_error_of(st),
        "invalid argument: bluetooth presses need a lease"
    );
    let s = snapshot_of(st);
    assert_eq!(s.ptt_sources, 0, "a refused Bluetooth press holds nothing");
    assert_eq!(s.ptt_latched, 0, "and latches nothing");
    assert_eq!(
        unsafe { iax_station_ptt_source(st, IAX_PTT_BLUETOOTH, false) },
        IAX_OK,
        "a Bluetooth release is never refused"
    );
    unsafe { iax_station_free(st) };
}

/// The six PTT fields are appended after `mic_stopped`, the last field main
/// had, and nothing else moved. At 0ef2114 `IaxState` was 136 bytes on `arm64`
/// and `x86_64` (the bool run ending at `dmr_active` finishes at 134);
/// `EchoLink`'s three flags and the two stopped-device flags then took 134..139.
/// The six `u32`s start at the next 4-byte boundary, 140, and end at 164,
/// padded to 168 for the 8-byte alignment the `u64` counters impose.
/// `dtmf_total`, `dmr_active` and `mic_stopped` are pinned, so a field
/// inserted mid-struct fails at its own line. The VOX loudness `f32`
/// appended after them lands in that padding (164..168), so the size holds.
///
/// P25's two flags then went in right after `dmr_active` (134 and 135),
/// moving the `EchoLink` and stopped-device run to 136..141. The `u32`s
/// start at 144, `vox_db` sits at 168, and the size pads to 176.
#[test]
fn iax_state_size_grows_by_exactly_the_six_ptt_fields() {
    use std::mem::{offset_of, size_of};
    const SIZE_BEFORE_PTT_FIELDS: usize = 144;
    assert_eq!(iax_state_size(), size_of::<IaxState>());
    assert_eq!(iax_state_size(), SIZE_BEFORE_PTT_FIELDS + 24 + 8);
    assert_eq!(offset_of!(IaxState, dtmf_total), 120);
    assert_eq!(offset_of!(IaxState, dmr_active), 133);
    assert_eq!(offset_of!(IaxState, p25_available), 134);
    assert_eq!(offset_of!(IaxState, p25_active), 135);
    assert_eq!(offset_of!(IaxState, mic_stopped), 140);
    let first = offset_of!(IaxState, ptt_sources);
    assert_eq!(first, SIZE_BEFORE_PTT_FIELDS);
    assert_eq!(offset_of!(IaxState, ptt_latched), first + 4);
    assert_eq!(offset_of!(IaxState, ptt_forced_seq), first + 8);
    assert_eq!(offset_of!(IaxState, ptt_forced_sources), first + 12);
    assert_eq!(offset_of!(IaxState, ptt_forced_reason), first + 16);
    assert_eq!(offset_of!(IaxState, ptt_tx_timeout_ms), first + 20);
    // `vox_db` came after them and fits in that tail padding: it sits at 164
    // and the size stays 168.
    assert_eq!(offset_of!(IaxState, vox_db), first + 24);
}

// --- Sending a picture: the C interface exists in every build ---

/// The nine picture functions, as the header must declare them.
const PICTURE_FUNCTIONS: [&str; 9] = [
    "iax_station_picture_compiled",
    "iax_station_picture_set_allowed",
    "iax_station_picture_allowed",
    "iax_station_picture_modes_json",
    "iax_station_picture_prepare",
    "iax_station_picture_send",
    "iax_station_picture_cancel",
    "iax_station_picture_discard",
    "iax_station_picture_state_json",
];

#[test]
fn the_header_declares_the_nine_picture_functions() {
    let header = std::fs::read_to_string(concat!(env!("CARGO_MANIFEST_DIR"), "/include/astar.h"))
        .expect("the committed header");
    for name in PICTURE_FUNCTIONS {
        assert!(
            header.contains(&format!(" {name}(")),
            "astar.h does not declare {name}"
        );
    }
    assert!(header.contains("#define IAX_ERR_PICTURE -29"));
    assert!(header.contains("#define IAX_ERR_SUPERSEDED -30"));
}

#[test]
fn the_picture_error_codes_have_their_own_text() {
    assert_eq!(IAX_ERR_PICTURE, -29);
    let text = unsafe { CStr::from_ptr(iax_error_text(IAX_ERR_PICTURE)) };
    assert_eq!(text.to_str().unwrap(), "picture not sent");
    assert_eq!(IAX_ERR_SUPERSEDED, -30);
    // Distinct from every other code, P25's included.
    assert_ne!(IAX_ERR_PICTURE, IAX_ERR_P25);
    assert_ne!(IAX_ERR_SUPERSEDED, IAX_ERR_P25);
    let text = unsafe { CStr::from_ptr(iax_error_text(IAX_ERR_SUPERSEDED)) };
    assert_eq!(text.to_str().unwrap(), "replaced by a newer request");
}

#[test]
fn picture_functions_refuse_a_null_station() {
    let mut allowed = false;
    let (mut w, mut h) = (0u32, 0u32);
    unsafe {
        assert_eq!(
            iax_station_picture_set_allowed(ptr::null_mut(), true),
            IAX_ERR_NULL
        );
        assert_eq!(
            iax_station_picture_allowed(ptr::null_mut(), &raw mut allowed),
            IAX_ERR_NULL
        );
        assert_eq!(
            iax_station_picture_modes_json(ptr::null_mut(), ptr::null_mut(), 0),
            IAX_ERR_NULL
        );
        assert_eq!(
            iax_station_picture_prepare(
                ptr::null_mut(),
                ptr::null(),
                0,
                0,
                0,
                0,
                0,
                ptr::null_mut(),
                0,
                &raw mut w,
                &raw mut h,
            ),
            IAX_ERR_NULL
        );
        assert_eq!(iax_station_picture_send(ptr::null_mut()), IAX_ERR_NULL);
        assert_eq!(iax_station_picture_cancel(ptr::null_mut()), IAX_ERR_NULL);
        assert_eq!(iax_station_picture_discard(ptr::null_mut()), IAX_ERR_NULL);
        assert_eq!(
            iax_station_picture_state_json(ptr::null_mut(), ptr::null_mut(), 0),
            IAX_ERR_NULL
        );
    }
}

/// Without `sstv-tx` every picture function is a stub that says so and
/// writes nothing, and `iax_station_picture_compiled` is 0.
#[cfg(not(feature = "sstv-tx"))]
#[test]
fn without_sstv_tx_every_picture_function_is_unsupported_and_writes_nothing() {
    assert_eq!(iax_station_picture_compiled(), 0);
    let st = new_station();
    unsafe {
        assert_eq!(
            iax_station_picture_set_allowed(st, true),
            IAX_ERR_UNSUPPORTED
        );
        let mut allowed = true;
        assert_eq!(
            iax_station_picture_allowed(st, &raw mut allowed),
            IAX_ERR_UNSUPPORTED
        );
        assert!(allowed, "the out-value is not written");

        let mut buf = [0xABu8; 64];
        assert_eq!(
            iax_station_picture_modes_json(st, buf.as_mut_ptr().cast(), buf.len()),
            IAX_ERR_UNSUPPORTED
        );
        assert!(buf.iter().all(|&b| b == 0xAB));
        assert_eq!(
            iax_station_picture_state_json(st, buf.as_mut_ptr().cast(), buf.len()),
            IAX_ERR_UNSUPPORTED
        );
        assert!(buf.iter().all(|&b| b == 0xAB));

        let rgba = vec![255u8; 320 * 256 * 4];
        let mut rgb = vec![0xABu8; 320 * 256 * 3];
        let (mut w, mut h) = (7u32, 9u32);
        assert_eq!(
            iax_station_picture_prepare(
                st,
                rgba.as_ptr(),
                rgba.len(),
                320,
                256,
                2,
                0,
                rgb.as_mut_ptr(),
                rgb.len(),
                &raw mut w,
                &raw mut h,
            ),
            IAX_ERR_UNSUPPORTED
        );
        assert!(rgb.iter().all(|&b| b == 0xAB), "rgb_out is not written");
        assert_eq!((w, h), (7, 9), "the size is not written");

        assert_eq!(iax_station_picture_send(st), IAX_ERR_UNSUPPORTED);
        assert_eq!(iax_station_picture_cancel(st), IAX_ERR_UNSUPPORTED);
        assert_eq!(iax_station_picture_discard(st), IAX_ERR_UNSUPPORTED);
        assert!(!snapshot_of(st).ptt, "nothing keyed");
        iax_station_free(st);
    }
}

/// `IAX_PTT_PICTURE` stays the engine's: the lease press cannot reach it
/// either (`picture_source_cannot_be_pressed_from_outside` covers the plain
/// press).
#[test]
fn the_picture_source_cannot_be_lease_pressed() {
    let st = new_station();
    assert_eq!(
        unsafe { iax_station_ptt_lease_press(st, IAX_PTT_PICTURE, 1_000) },
        IAX_ERR_INVALID
    );
    let s = snapshot_of(st);
    assert_eq!((s.ptt_sources, s.ptt_latched), (0, 0));
    unsafe { iax_station_free(st) };
}
