// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

/// One page of the setup wizard.
public enum WizardStep: Hashable, Sendable {
    case callsign, sound, pushToTalk, networks
    /// The page for one ticked network that needs something beyond a callsign.
    case network(Network)
    /// The single dongle page, shared by every ticked network that needs one.
    case dongles
    case ready
}
