// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.
//! `Station::connect_wt_at` — explicit-address `WebTransceiver` dial (iax-5991).
//!
//! The address is parsed BEFORE the token mint, so these run fully offline:
//! a bad address fails fast at parse (no portal/network needed), and a good
//! address with no portal config proves the parse path reached the mint step
//! (→ `Portal`) WITHOUT consulting the `AllStar` directory (`resolve_node`).

use astar_station::{Station, StationConfig, StationError};

fn test_station(cfg: StationConfig) -> Station {
    Station::with_backend_factory(cfg, Box::new(|| Box::new(astar_audio::NullBackend::new())))
}

#[test]
fn connect_wt_at_bad_address_fails_at_parse_before_mint() {
    // No portal configured. A garbage/empty address must yield Resolve
    // (parse-first), NOT Portal — proving the address is validated before the
    // token mint and without any network round-trip.
    let s = test_station(StationConfig::default());
    for bad in ["", "   ", "127.0.0.1:99999"] {
        let err = s.connect_wt_at("77777", bad).unwrap_err();
        assert!(
            matches!(err, StationError::Resolve(_)),
            "addr {bad:?} should be Resolve, got {err:?}"
        );
    }
}

#[test]
fn connect_wt_at_good_address_reaches_mint() {
    // Default config has no portal, so a VALID address parses and the mint step
    // then fails with Portal. This proves connect_wt_at got PAST address parsing
    // (and never called resolve_node, which would need the AllStar directory).
    let s = test_station(StationConfig::default());
    let err = s.connect_wt_at("77777", "127.0.0.1:4569").unwrap_err();
    assert!(
        matches!(err, StationError::Portal(_)),
        "valid address with no portal should reach the mint (Portal), got {err:?}"
    );
}

/// The dial's `CALLING_NAME` is exactly what the mint returned: here the Web
/// Transceiver mint is gone, so `AppAuth`'s `TOKEN/CALLSIGN` (callsign
/// upper-cased). Everything stays on 127.0.0.1: a stub plays both sign-in
/// services, and a bare UDP socket stands in for the node, reading the NEW
/// and never answering it.
#[test]
fn an_appauth_dial_carries_token_slash_callsign_as_calling_name() {
    use astar_asl3::PortalCredentials;
    use astar_http::Response;
    use astar_iax_core::Subclass;
    use astar_iax_core::frame::{Frame, parse_lenient};
    use astar_iax_core::subclass::IaxCommand;

    let stub = astar_http::testing::serve(|rq| {
        if rq.target.starts_with("/v1/appauth/request") {
            Response::text(200, r#"{"status":true,"auth-token":"Tk9xYz"}"#)
        } else {
            Response::text(404, "not found")
        }
    });
    let node = std::net::UdpSocket::bind("127.0.0.1:0").unwrap();
    node.set_read_timeout(Some(std::time::Duration::from_secs(5)))
        .unwrap();
    let addr = node.local_addr().unwrap().to_string();

    let s = test_station(StationConfig {
        portal: Some(PortalCredentials {
            user: "aj7hr".into(),
            password: "not-a-real-password".into(),
            node: String::new(),
        }),
        portal_base: Some(stub.url()),
        ..StationConfig::default()
    });
    s.connect_wt_at("1999", &addr).expect("dial placed");

    let mut buf = [0u8; 1500];
    let new_ies = loop {
        let (n, _) = node.recv_from(&mut buf).expect("a NEW within 5 s");
        if let Ok(Frame::Full(f)) = parse_lenient(&buf[..n])
            && f.subclass == Subclass::Iax(IaxCommand::New)
        {
            break (
                f.ies.calling_name.map(str::to_string),
                f.ies.calling_number.map(str::to_string),
                f.ies.called_number.map(str::to_string),
            );
        }
    };
    s.disconnect();
    assert_eq!(new_ies.0.as_deref(), Some("Tk9xYz/AJ7HR"), "CALLING_NAME");
    // The rest of the WT call shape is unchanged.
    assert_eq!(new_ies.1.as_deref(), Some("1999"), "CALLING_NUMBER");
    assert_eq!(new_ies.2.as_deref(), Some("s"), "CALLED_NUMBER");
}
