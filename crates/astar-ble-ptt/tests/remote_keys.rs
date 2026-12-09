// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.
//! The remote-keys machine: a clock-driven reading of a button's extra keys.

use std::time::Duration;

use astar_ble_ptt::{DEVICES, RemoteAction, RemoteKeysConfig, RemoteKeysMachine};

fn ms(n: u64) -> Duration {
    Duration::from_millis(n)
}

fn machine() -> RemoteKeysMachine {
    let keys = DEVICES[2].remote_keys.expect("M600 has remote keys");
    RemoteKeysMachine::new(keys, RemoteKeysConfig::default())
}

#[test]
fn defaults_are_600_400_100() {
    let c = RemoteKeysConfig::default();
    assert_eq!(c.hold, ms(600));
    assert_eq!(c.repeat_delay, ms(400));
    assert_eq!(c.repeat_every, ms(100));
}

#[test]
fn volume_tap_steps_once() {
    let mut m = machine();
    assert_eq!(m.report(0x40, ms(0)), Some(RemoteAction::VolumeUp));
    assert_eq!(m.report(0x00, ms(100)), None);
    assert_eq!(m.tick(ms(500)), None);
}

#[test]
fn volume_hold_repeats() {
    let mut m = machine();
    assert_eq!(m.report(0x40, ms(0)), Some(RemoteAction::VolumeUp));
    assert_eq!(m.tick(ms(399)), None);
    assert_eq!(m.tick(ms(400)), Some(RemoteAction::VolumeUp));
    assert_eq!(m.tick(ms(450)), None);
    assert_eq!(m.tick(ms(500)), Some(RemoteAction::VolumeUp));
}

#[test]
fn volume_down_works() {
    let mut m = machine();
    assert_eq!(m.report(0x20, ms(0)), Some(RemoteAction::VolumeDown));
    assert_eq!(m.tick(ms(400)), Some(RemoteAction::VolumeDown));
}

#[test]
fn repeater_tap_is_next() {
    let mut m = machine();
    assert_eq!(m.report(0x01, ms(0)), None);
    assert_eq!(m.report(0x00, ms(200)), Some(RemoteAction::RepeaterNext));
}

#[test]
fn repeater_hold_is_previous_once() {
    let mut m = machine();
    assert_eq!(m.report(0x01, ms(0)), None);
    assert_eq!(m.tick(ms(599)), None);
    assert_eq!(m.tick(ms(600)), Some(RemoteAction::RepeaterPrevious));
    assert_eq!(m.tick(ms(900)), None);
    assert_eq!(m.report(0x00, ms(1000)), None);
}

#[test]
fn repeater_released_after_hold_time_without_tick_is_previous() {
    let mut m = machine();
    assert_eq!(m.report(0x01, ms(0)), None);
    assert_eq!(
        m.report(0x00, ms(700)),
        Some(RemoteAction::RepeaterPrevious)
    );
}

#[test]
fn second_key_while_held_is_ignored() {
    let mut m = machine();
    assert_eq!(m.report(0x40, ms(0)), Some(RemoteAction::VolumeUp));
    assert_eq!(m.report(0x60, ms(50)), None);
    assert_eq!(m.tick(ms(400)), Some(RemoteAction::VolumeUp));
    assert_eq!(m.tick(ms(500)), Some(RemoteAction::VolumeUp));
}

#[test]
fn several_bits_at_once_pick_the_first_in_order() {
    let mut m = machine();
    assert_eq!(m.report(0x60, ms(0)), Some(RemoteAction::VolumeUp));
}

#[test]
fn unknown_bits_ignored() {
    let mut m = machine();
    assert_eq!(m.report(0x80, ms(0)), None);
    assert_eq!(m.tick(ms(1000)), None);
}

#[test]
fn reset_forgets_a_held_key() {
    let mut m = machine();
    assert_eq!(m.report(0x40, ms(0)), Some(RemoteAction::VolumeUp));
    m.reset();
    assert_eq!(m.tick(ms(500)), None);
    assert_eq!(m.report(0x20, ms(600)), Some(RemoteAction::VolumeDown));
}

#[test]
fn release_with_nothing_held_is_none() {
    let mut m = machine();
    assert_eq!(m.report(0x00, ms(0)), None);
}

#[test]
fn report_without_the_held_bit_releases_and_does_not_start_another() {
    let mut m = machine();
    assert_eq!(m.report(0x40, ms(0)), Some(RemoteAction::VolumeUp));
    assert_eq!(m.report(0x20, ms(50)), None);
    assert_eq!(m.tick(ms(500)), None);
    assert_eq!(m.report(0x20, ms(600)), Some(RemoteAction::VolumeDown));
}
