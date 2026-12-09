// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.
//! A button's extra keys (volume up, volume down, one repeater key), as a pure
//! clock-driven machine.
//!
//! The button sends one report byte whose bits are the keys currently down.
//! The machine holds at most one key at a time, the first one pressed. Other
//! bits that arrive while it is held, and bits it does not know, are ignored.
//! A report that no longer carries the held key's bit releases it.
//!
//! * A volume key acts on the press, then again after `repeat_delay`, then
//!   every `repeat_every` while held.
//! * The repeater key acts on release: a tap is [`RemoteAction::RepeaterNext`].
//!   Held for `hold` it is [`RemoteAction::RepeaterPrevious`], once, and its
//!   release then does nothing.
//!
//! Time is a `Duration` from an arbitrary origin, passed in by the caller.

use std::time::Duration;

use crate::devices::RemoteKeys;

/// What a key press asks the client to do.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum RemoteAction {
    VolumeUp,
    VolumeDown,
    RepeaterNext,
    RepeaterPrevious,
}

/// The machine's timing.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct RemoteKeysConfig {
    /// How long the repeater key is held to count as a hold.
    pub hold: Duration,
    /// How long a volume key is held before it starts repeating.
    pub repeat_delay: Duration,
    /// The gap between repeats once repeating.
    pub repeat_every: Duration,
}

impl Default for RemoteKeysConfig {
    fn default() -> Self {
        Self {
            hold: Duration::from_millis(600),
            repeat_delay: Duration::from_millis(400),
            repeat_every: Duration::from_millis(100),
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Held {
    Volume {
        bit: u8,
        action: RemoteAction,
        next_due: Duration,
    },
    Repeater {
        since: Duration,
        fired: bool,
    },
}

/// The remote-keys machine for one button.
#[derive(Clone, Debug)]
pub struct RemoteKeysMachine {
    keys: RemoteKeys,
    config: RemoteKeysConfig,
    held: Option<Held>,
}

impl RemoteKeysMachine {
    #[must_use]
    pub fn new(keys: RemoteKeys, config: RemoteKeysConfig) -> Self {
        Self {
            keys,
            config,
            held: None,
        }
    }

    /// Forget any held key. Used when the device goes away.
    pub fn reset(&mut self) {
        self.held = None;
    }

    fn held_bit(&self) -> Option<u8> {
        match self.held? {
            Held::Volume { bit, .. } => Some(bit),
            Held::Repeater { .. } => Some(self.keys.repeater),
        }
    }

    /// One report byte arrived at `now`.
    pub fn report(&mut self, byte: u8, now: Duration) -> Option<RemoteAction> {
        if let Some(bit) = self.held_bit() {
            if byte & bit != 0 {
                return None; // still held; other bits are ignored
            }
            return self.release(now);
        }
        let k = self.keys;
        if byte & k.volume_up != 0 {
            Some(self.press_volume(k.volume_up, RemoteAction::VolumeUp, now))
        } else if byte & k.volume_down != 0 {
            Some(self.press_volume(k.volume_down, RemoteAction::VolumeDown, now))
        } else {
            if byte & k.repeater != 0 {
                self.held = Some(Held::Repeater {
                    since: now,
                    fired: false,
                });
            }
            None
        }
    }

    fn press_volume(&mut self, bit: u8, action: RemoteAction, now: Duration) -> RemoteAction {
        self.held = Some(Held::Volume {
            bit,
            action,
            next_due: now + self.config.repeat_delay,
        });
        action
    }

    fn release(&mut self, now: Duration) -> Option<RemoteAction> {
        match self.held.take()? {
            Held::Volume { .. } | Held::Repeater { fired: true, .. } => None,
            Held::Repeater { since, .. } => {
                Some(if now.saturating_sub(since) >= self.config.hold {
                    RemoteAction::RepeaterPrevious
                } else {
                    RemoteAction::RepeaterNext
                })
            }
        }
    }

    /// Time passed to `now` with no report.
    pub fn tick(&mut self, now: Duration) -> Option<RemoteAction> {
        let every = self.config.repeat_every;
        let hold = self.config.hold;
        match self.held.as_mut()? {
            Held::Volume {
                action, next_due, ..
            } => {
                if now < *next_due {
                    return None;
                }
                let mut due = *next_due + every;
                if due <= now {
                    due = now + every;
                }
                *next_due = due;
                Some(*action)
            }
            Held::Repeater { since, fired } => {
                if *fired || now.saturating_sub(*since) < hold {
                    return None;
                }
                *fired = true;
                Some(RemoteAction::RepeaterPrevious)
            }
        }
    }
}
