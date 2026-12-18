// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import AstarStation

@testable import AstarCore

/// Facts for the wizard tests: everything compiled in, nothing saved.
func wizardFacts(
    compiled: CompiledNetworks = .all,
    hasPortalPassword: Bool = false,
    echolinkCallsign: String = "",
    echolinkSavedCallsigns: Set<String> = [],
    dmrRadioID: String = "",
    dmrSystemsWithPassword: Set<String> = [],
    nxdnID: String = "",
    dstarChoiceSaved: DStarVocoder? = nil,
    trustedDongles: [TrustedVocoder] = [],
    connectedDongleSerials: Set<String> = [],
    callsign: String = "N0CALL",
    selectedNetwork: Network? = nil
) -> NetworkFacts {
    NetworkFacts(
        compiled: compiled, hasPortalPassword: hasPortalPassword,
        echolinkCallsign: echolinkCallsign, echolinkSavedCallsigns: echolinkSavedCallsigns,
        dmrRadioID: dmrRadioID, dmrSystemsWithPassword: dmrSystemsWithPassword,
        nxdnID: nxdnID, dstarChoiceSaved: dstarChoiceSaved, trustedDongles: trustedDongles,
        connectedDongleSerials: connectedDongleSerials, callsign: callsign,
        selectedNetwork: selectedNetwork)
}

let wizardDongle = TrustedVocoder(serial: "T1", prodid: nil, model: nil, lastSeen: nil)
