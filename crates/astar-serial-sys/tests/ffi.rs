// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.
use std::ffi::{CStr, CString};

use astar_serial_sys::{IAX_ERR_NO_DEVICE, IAX_ERR_PORT_NOT_CONNECTED};
use astar_serial_sys::{IAX_ERR_NULL, iax_serial_autodetect, iax_serial_ptt_tick};
use astar_serial_sys::{IAX_ERR_OPEN, IAX_OK, iax_serial_error_text};
use astar_serial_sys::{IAX_ERR_PORT_AMBIGUOUS, IAX_ERR_PORT_UNSUPPORTED};
use astar_serial_sys::{IaxKeyLine, IaxRadioLine, IaxRxKeyMode, IaxSerialConfig};
use astar_serial_sys::{IaxSerialTransport, iax_serial_close, iax_serial_open};
use astar_serial_sys::{iax_serial_autodetect_usb, iax_serial_open_status};

#[test]
fn error_text_is_static_and_human_readable() {
    let ok = unsafe { CStr::from_ptr(iax_serial_error_text(IAX_OK)) };
    assert_eq!(ok.to_str().unwrap(), "ok");
    let open = unsafe { CStr::from_ptr(iax_serial_error_text(IAX_ERR_OPEN)) };
    assert_eq!(open.to_str().unwrap(), "serial open failed");
    let unknown = unsafe { CStr::from_ptr(iax_serial_error_text(-999)) };
    assert_eq!(unknown.to_str().unwrap(), "unknown error");
}

#[test]
fn config_maps_to_bridge_config_fields() {
    let cfg = IaxSerialConfig {
        port_path: std::ptr::null(),
        transport: IaxSerialTransport::Tty,
        key_line: IaxKeyLine::Dcd,
        key_active_high: false,
        radio_line: IaxRadioLine::Dtr,
        radio_active_high: true,
        cts_debounce_ms: 50,
        rx_mode: IaxRxKeyMode::RxActivity,
        rx_floor_db: -40.0,
        rx_hang_ms: 300,
    };
    // Exposed for testing via the crate's pub(crate) re-export helpers:
    let bc = astar_serial_sys::test_bridge_config(&cfg);
    assert!(!bc.cts_keyed_high);
    assert!(bc.rts_key_high);
    assert_eq!(bc.cts_debounce.as_millis(), 50);
    assert!((bc.rx_floor_db - (-40.0)).abs() < f32::EPSILON);
    assert_eq!(bc.rx_hang.as_millis(), 300);
}

fn bogus_config(path: &CString) -> IaxSerialConfig {
    IaxSerialConfig {
        port_path: path.as_ptr(),
        transport: IaxSerialTransport::Tty,
        key_line: IaxKeyLine::Cts,
        key_active_high: true,
        radio_line: IaxRadioLine::Rts,
        radio_active_high: true,
        cts_debounce_ms: 30,
        rx_mode: IaxRxKeyMode::RemotePtt,
        rx_floor_db: -45.0,
        rx_hang_ms: 250,
    }
}

#[test]
fn usb_transport_stays_on_usb_and_keeps_the_chosen_port() {
    // A port chosen with transport=Usb says which USB device to open. It never
    // turns the choice into the tty backend, which asserts RTS (the key line).
    let path = CString::new("/dev/cu.wchusbserialA11").unwrap();
    let mut cfg = IaxSerialConfig {
        transport: IaxSerialTransport::Usb,
        ..bogus_config(&path)
    };
    let plan = unsafe { astar_serial_sys::test_backend_plan(&cfg) };
    assert_eq!(plan, Some((true, Some("/dev/cu.wchusbserialA11".into()))));
    cfg.port_path = std::ptr::null();
    let plan = unsafe { astar_serial_sys::test_backend_plan(&cfg) };
    assert_eq!(plan, Some((true, None)), "null path = autodetect");
}

/// No device can be behind a port that does not exist, so this opens nothing
/// whatever is plugged in, and it says why.
#[test]
fn usb_open_of_a_missing_port_says_it_is_not_connected() {
    let path = CString::new("/dev/iax-nonexistent-serial").unwrap();
    let cfg = IaxSerialConfig {
        transport: IaxSerialTransport::Usb,
        ..bogus_config(&path)
    };
    let mut error = IAX_OK;
    let h = unsafe { iax_serial_open_status(&raw const cfg, &raw mut error) };
    assert!(h.is_null());
    assert_eq!(error, IAX_ERR_PORT_NOT_CONNECTED);
    assert!(unsafe { iax_serial_open(&raw const cfg) }.is_null());
}

#[test]
fn open_status_reports_the_other_failures() {
    let path = CString::new("/dev/iax-nonexistent-serial").unwrap();
    let cfg = bogus_config(&path);
    let mut error = IAX_OK;
    assert!(unsafe { iax_serial_open_status(&raw const cfg, &raw mut error) }.is_null());
    assert_eq!(error, IAX_ERR_OPEN);
    assert!(unsafe { iax_serial_open_status(std::ptr::null(), &raw mut error) }.is_null());
    assert_eq!(error, IAX_ERR_NULL);
    assert!(
        unsafe { iax_serial_open_status(&raw const cfg, std::ptr::null_mut()) }.is_null(),
        "the code is optional"
    );
}

#[test]
fn each_reason_for_choosing_no_device_has_its_own_words() {
    let texts: std::collections::HashSet<_> = [
        IAX_ERR_NO_DEVICE,
        IAX_ERR_PORT_NOT_CONNECTED,
        IAX_ERR_PORT_UNSUPPORTED,
        IAX_ERR_PORT_AMBIGUOUS,
    ]
    .into_iter()
    .map(|code| unsafe { CStr::from_ptr(iax_serial_error_text(code)) })
    .collect();
    assert_eq!(texts.len(), 4);
    assert!(!texts.contains(&unsafe { CStr::from_ptr(iax_serial_error_text(-999)) }));
}

#[test]
fn tty_transport_with_path_uses_the_path() {
    let path = CString::new("/dev/cu.usbserial").unwrap();
    let cfg = IaxSerialConfig {
        transport: IaxSerialTransport::Tty,
        ..bogus_config(&path)
    };
    let plan = unsafe { astar_serial_sys::test_backend_plan(&cfg) };
    assert_eq!(plan, Some((false, Some("/dev/cu.usbserial".to_string()))));
}

#[test]
fn tty_transport_null_path_means_autodetect() {
    let path = CString::new("ignored").unwrap();
    let cfg = IaxSerialConfig {
        transport: IaxSerialTransport::Tty,
        port_path: std::ptr::null(),
        ..bogus_config(&path)
    };
    let plan = unsafe { astar_serial_sys::test_backend_plan(&cfg) };
    assert_eq!(plan, Some((false, None)), "null path = autodetect");
}

#[test]
fn open_with_bogus_path_returns_null() {
    let path = CString::new("/dev/iax-nonexistent-serial").unwrap();
    let cfg = bogus_config(&path);
    let h = unsafe { iax_serial_open(&raw const cfg) };
    assert!(h.is_null());
}

#[test]
fn open_with_null_config_returns_null_and_close_null_is_noop() {
    assert!(unsafe { iax_serial_open(std::ptr::null()) }.is_null());
    unsafe { iax_serial_close(std::ptr::null_mut()) }; // must not crash
}

#[test]
fn error_text_is_secret_free() {
    for code in [IAX_OK, IAX_ERR_OPEN, -1, -2, -4, -5, -6, -7, -8, -9, -999] {
        let t = unsafe { CStr::from_ptr(iax_serial_error_text(code)) }
            .to_str()
            .unwrap()
            .to_lowercase();
        for bad in ["secret", "password", "pass", "token"] {
            assert!(!t.contains(bad), "leaked '{bad}' in: {t}");
        }
    }
}

#[test]
fn tick_null_guards() {
    let mut on = false;
    let mut changed = false;
    let rc = unsafe {
        iax_serial_ptt_tick(
            std::ptr::null_mut(),
            false,
            -60.0,
            &raw mut on,
            &raw mut changed,
        )
    };
    assert_eq!(rc, IAX_ERR_NULL);
}

#[test]
fn autodetect_into_small_buffer_or_no_device_is_negative() {
    // Either no WCH device is attached (IAX_ERR_NO_DEVICE) or one is, but a
    // 1-byte buffer cannot hold its path (IAX_ERR_BUFFER). Both are negative.
    let mut buf = [0i8; 1];
    for detect in [iax_serial_autodetect, iax_serial_autodetect_usb] {
        let rc = unsafe { detect(buf.as_mut_ptr(), buf.len()) };
        assert!(rc < 0, "expected negative, got {rc}");
        assert_eq!(unsafe { detect(std::ptr::null_mut(), 0) }, IAX_ERR_NULL);
    }
}
