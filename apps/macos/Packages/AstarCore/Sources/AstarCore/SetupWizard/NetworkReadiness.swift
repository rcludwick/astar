// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import AstarStation
import Foundation

/// What the wizard knows about this Mac's setup, gathered by the caller from
/// the same places Settings reads. Plain values only, so the rules below stay
/// pure. No secret is held here: passwords appear only as "is one saved".
public struct NetworkFacts: Equatable, Sendable {
    public var compiled: CompiledNetworks
    public var hasPortalPassword: Bool
    public var echolinkCallsign: String
    public var echolinkSavedCallsigns: Set<String>
    public var dmrRadioID: String
    public var dmrSystemsWithPassword: Set<String>
    public var nxdnID: String
    /// nil when `vocoder.dstar` was never written.
    public var dstarChoiceSaved: DStarVocoder?
    public var trustedDongles: [TrustedVocoder]
    public var connectedDongleSerials: Set<String>
    public var callsign: String
    public var selectedNetwork: Network?

    public init(
        compiled: CompiledNetworks, hasPortalPassword: Bool, echolinkCallsign: String,
        echolinkSavedCallsigns: Set<String>, dmrRadioID: String,
        dmrSystemsWithPassword: Set<String>, nxdnID: String, dstarChoiceSaved: DStarVocoder?,
        trustedDongles: [TrustedVocoder], connectedDongleSerials: Set<String>,
        callsign: String, selectedNetwork: Network?
    ) {
        self.compiled = compiled
        self.hasPortalPassword = hasPortalPassword
        self.echolinkCallsign = echolinkCallsign
        self.echolinkSavedCallsigns = echolinkSavedCallsigns
        self.dmrRadioID = dmrRadioID
        self.dmrSystemsWithPassword = dmrSystemsWithPassword
        self.nxdnID = nxdnID
        self.dstarChoiceSaved = dstarChoiceSaved
        self.trustedDongles = trustedDongles
        self.connectedDongleSerials = connectedDongleSerials
        self.callsign = callsign
        self.selectedNetwork = selectedNetwork
    }
}

/// What "set up" and "ready" mean for each network (design, "What 'set up' and
/// 'ready' mean"). Ready is worked out each time and never stored, and it has
/// no test input: a failed Test or a server down for an evening changes nothing.
public enum NetworkReadiness {
    /// The networks the wizard lists, in order, minus those this build lacks.
    /// Hamlink is never offered.
    public static func offered(facts: NetworkFacts) -> [Network] {
        let all: [(Network, CompiledNetworks?)] = [
            (.allstar, nil), (.echolink, .echolink), (.m17, .m17), (.dstar, .dstar),
            (.dmr, .dmr), (.ysf, .ysf), (.nxdn, .nxdn), (.p25, .p25),
        ]
        return all.compactMap { n, flag in
            guard let flag else { return n }
            return facts.compiled.contains(flag) ? n : nil
        }
    }

    /// Whether what the network needs has been saved.
    public static func isSetUp(_ n: Network, facts: NetworkFacts, ticked: Set<Network>) -> Bool {
        switch n {
        case .allstar: return facts.hasPortalPassword
        case .echolink:
            return !facts.echolinkCallsign.isEmpty
                && facts.echolinkSavedCallsigns.contains(facts.echolinkCallsign)
        case .dmr: return !facts.dmrRadioID.isEmpty && !facts.dmrSystemsWithPassword.isEmpty
        case .nxdn: return !facts.nxdnID.isEmpty
        case .dstar: return facts.dstarChoiceSaved != nil
        case .m17, .ysf, .p25: return ticked.contains(n) || facts.selectedNetwork == n
        case .hamlink: return false
        }
    }

    /// Whether the network needs a dongle, given the D-Star choice in force.
    public static func needsDongle(_ n: Network, facts: NetworkFacts) -> Bool {
        switch n {
        case .dmr, .ysf, .nxdn: return true
        case .dstar: return effectiveDStarChoice(facts) == .dongle
        default: return false
        }
    }

    /// The D-Star choice the wizard works with: the saved one, or, when none was
    /// saved, Software if no dongle has been added (the wizard's start point)
    /// and Dongle otherwise.
    static func effectiveDStarChoice(_ facts: NetworkFacts) -> DStarVocoder {
        facts.dstarChoiceSaved ?? (facts.trustedDongles.isEmpty ? .software : .dongle)
    }

    /// Ticked, set up, a callsign, and the dongle it needs (if any) trusted and
    /// plugged in.
    public static func isReady(_ n: Network, facts: NetworkFacts, ticked: Set<Network>) -> Bool {
        guard ticked.contains(n), isSetUp(n, facts: facts, ticked: ticked),
            !facts.callsign.isEmpty
        else { return false }
        guard needsDongle(n, facts: facts) else { return true }
        return facts.trustedDongles.contains { facts.connectedDongleSerials.contains($0.serial) }
    }
}

extension NetworkFacts {
    /// The facts as they stand now, read from the same places Settings reads
    /// them. Passwords appear only as "one is saved": the AllStarLink account
    /// as the session's `hasCredentials`, DMR as the names of the networks
    /// with one. `selectedNetwork` is the dial card's network.
    @MainActor
    public static func current(
        session: CallSession, vocoders: VocoderSettings, selectedNetwork: Network?,
        defaults: UserDefaults
    ) -> NetworkFacts {
        let trusted = vocoders.trusted
        return NetworkFacts(
            compiled: session.compiledNetworks,
            hasPortalPassword: session.hasCredentials,
            echolinkCallsign: session.echolinkCallsign,
            echolinkSavedCallsigns: session.echolinkSavedCallsigns,
            dmrRadioID: session.dmrRadioID,
            dmrSystemsWithPassword: session.dmrSystemsWithPassword(),
            nxdnID: session.nxdnRadioID,
            dstarChoiceSaved: defaults.string(forKey: DStarVocoderPreference.key)
                .flatMap(DStarVocoder.init(rawValue:)),
            trustedDongles: trusted,
            connectedDongleSerials: Set(
                trusted.map(\.serial).filter { vocoders.isConnected(serial: $0) }),
            callsign: session.operatorCallsign.trimmingCharacters(in: .whitespaces),
            selectedNetwork: selectedNetwork)
    }
}
