// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import AstarStation

/// The words and starting values of the wizard's Networks step and of each
/// network's own page. The views show these; the rules stay here, where they
/// are tested.
extension Network {
    /// The Networks step's one line under each network: what it needs.
    public var wizardNeeds: String {
        switch self {
        case .allstar: return "Needs a free allstarlink.org account."
        case .echolink: return "Needs a callsign validated by EchoLink."
        case .m17: return "Needs only your callsign."
        case .dstar: return "Works with a dongle or in software."
        case .dmr: return "Listen only. Needs a dongle and a radio ID."
        case .ysf: return "Listen only. Needs a dongle."
        case .nxdn: return "Listen only. Needs a dongle and an NXDN ID."
        case .p25: return "Listen only. In testing."
        case .hamlink: return ""
        }
    }
}

extension NetworkReadiness {
    /// Whether the network has something of its own saved (an account, an
    /// ID, a vocoder choice). M17, System Fusion and P25 have nothing of
    /// their own to save, so this is false for them. The Networks step marks
    /// these, and says that unticking one keeps what is saved.
    public static func hasSavedSetup(_ n: Network, facts: NetworkFacts) -> Bool {
        switch n {
        case .m17, .ysf, .p25, .hamlink: return false
        default: return isSetUp(n, facts: facts, ticked: [])
        }
    }

    /// What the Ready page says about a network that is ready: what was
    /// saved for it, in a few words. Never a password.
    public static func savedSummary(_ n: Network, facts: NetworkFacts) -> String {
        switch n {
        case .allstar: return "Signs in as \(facts.callsign)."
        case .echolink: return "Logs in as \(facts.echolinkCallsign)."
        case .m17: return "Uses your callsign."
        case .dstar:
            switch effectiveDStarChoice(facts) {
            case .software: return "Software vocoder, on this \(DeviceWords.device)."
            case .dongle: return "Uses a dongle."
            case .vocals: return "The vocals vocoder, on this \(DeviceWords.device)."
            }
        case .dmr:
            let names = facts.dmrSystemsWithPassword.sorted().map(DmrSystemCatalog.label(forSlug:))
            let list = names.isEmpty ? "" : " Password for \(names.joined(separator: ", "))."
            return "Radio ID \(facts.dmrRadioID).\(list)"
        case .ysf: return "Uses a dongle."
        case .nxdn: return "NXDN ID \(facts.nxdnID)."
        case .p25: return "Listen only, in testing."
        case .hamlink: return "Ready to use."
        }
    }
}

/// The D-Star page's starting point.
public enum DStarPage {
    /// The saved choice. When none was saved, Software if no dongle has been
    /// added (the wizard's start point, and the page says why) and Dongle
    /// otherwise. Settings' own default stays Dongle; only the wizard starts
    /// here.
    public static func initialChoice(facts: NetworkFacts) -> DStarVocoder {
        NetworkReadiness.effectiveDStarChoice(facts)
    }

    /// Whether the page should say it started on Software because no dongle
    /// has been added.
    public static func startedOnSoftwareForNoDongle(facts: NetworkFacts) -> Bool {
        facts.dstarChoiceSaved == nil && facts.trustedDongles.isEmpty
    }
}

/// The DMR page's network list and the network it opens on.
public enum DmrPage {
    /// TGIF's slug. TGIF publishes no servers to the directory, and it is the
    /// network astar recommends first, so it is always offered.
    public static let tgifSlug = "tgif"

    /// One network a password can be saved for.
    public struct Choice: Identifiable, Equatable, Sendable {
        public let slug: String
        /// A readable name, the same one the dial card uses.
        public let name: String
        /// The family heading it sits under.
        public let group: String
        public var id: String { slug }

        public init(slug: String, name: String, group: String) {
            self.slug = slug
            self.name = name
            self.group = group
        }
    }

    /// The networks the directory publishes a server for, then TGIF, then
    /// any network a password is saved under that neither of those named, so
    /// a saved password never disappears from the list that wrote it.
    public static func choices(
        entries: [DirectoryEntry], consented: Bool, saved: Set<String> = []
    ) -> [Choice] {
        var seen = Set<String>()
        var out: [Choice] = []
        for group in DmrSystemCatalog.grouped(entries, consented: consented) {
            for system in group.systems where seen.insert(system.slug).inserted {
                out.append(
                    Choice(
                        slug: system.slug, name: DmrSystemCatalog.label(forSlug: system.slug),
                        group: group.title))
            }
        }
        if seen.insert(tgifSlug).inserted {
            out.append(
                Choice(
                    slug: tgifSlug, name: DmrSystemCatalog.label(forSlug: tgifSlug),
                    group: DmrFamily.tgif.displayName))
        }
        for slug in saved.sorted() where seen.insert(slug).inserted {
            let family = DmrDial.family(ofSystem: slug)
            if family?.requiresConsent == true, !consented { continue }
            out.append(
                Choice(
                    slug: slug, name: DmrSystemCatalog.label(forSlug: slug),
                    group: family?.displayName ?? DmrSystemCatalog.independentTitle))
        }
        return out
    }

    /// The network the page opens on: the first one in the list with a saved
    /// password, else TGIF, else the first listed.
    public static func initialSystem(choices: [Choice], saved: Set<String>) -> String {
        if let first = choices.first(where: { saved.contains($0.slug) }) { return first.slug }
        if choices.contains(where: { $0.slug == tgifSlug }) { return tgifSlug }
        return choices.first?.slug ?? tgifSlug
    }
}
