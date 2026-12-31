// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.
//! The speech check's rule: does an over have enough speech in it for Whisper
//! to hear? [`Gate`] holds the two numbers.

use crate::wire::Gate;

/// Milliseconds of audio one probability covers.
const VALUE_MS: u32 = 32;

/// Total time at or above the threshold, 32 ms per value.
#[must_use]
pub fn speech_ms(probs: &[f32], threshold: f32) -> u32 {
    let values = probs.iter().filter(|&&p| p >= threshold).count();
    u32::try_from(values)
        .unwrap_or(u32::MAX)
        .saturating_mul(VALUE_MS)
}

/// Whether there is at least [`Gate::min_speech_ms`] of speech.
#[must_use]
pub fn has_speech(probs: &[f32], gate: Gate) -> bool {
    speech_ms(probs, gate.threshold) >= gate.min_speech_ms
}

#[cfg(test)]
mod tests {
    use super::*;

    fn gate(min_speech_ms: u32) -> Gate {
        Gate {
            threshold: 0.5,
            min_speech_ms,
        }
    }

    #[test]
    fn values_at_or_above_the_threshold_count_32_ms_each() {
        assert_eq!(speech_ms(&[0.6, 0.4, 0.5], 0.5), 64);
    }

    #[test]
    fn speech_starts_at_the_minimum() {
        assert!(has_speech(&[0.6, 0.4, 0.5], gate(64)));
        assert!(!has_speech(&[0.6, 0.4, 0.5], gate(65)));
    }

    #[test]
    fn nothing_heard_is_not_speech() {
        assert_eq!(speech_ms(&[], 0.5), 0);
        assert!(!has_speech(&[], gate(250)));
    }

    #[test]
    fn a_minimum_of_zero_is_always_speech() {
        assert!(has_speech(&[], gate(0)));
        assert!(has_speech(&[0.1], gate(0)));
    }
}
