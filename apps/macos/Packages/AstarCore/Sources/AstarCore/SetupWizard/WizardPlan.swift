// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

/// The wizard's page order and its starting ticks.
public enum WizardPlan {
    /// Networks whose page asks for something beyond a callsign.
    static let needsPage: Set<Network> = [.allstar, .echolink, .dstar, .dmr, .nxdn]

    public static func steps(ticked: Set<Network>, facts: NetworkFacts) -> [WizardStep] {
        var steps: [WizardStep] = [.callsign, .sound, .pushToTalk, .networks]
        let chosen = Network.allCases.filter { ticked.contains($0) }
        steps += chosen.filter { needsPage.contains($0) }.map { .network($0) }
        if chosen.contains(where: { NetworkReadiness.needsDongle($0, facts: facts) }) {
            steps.append(.dongles)
        }
        steps.append(.ready)
        return steps
    }

    /// "Step N of M" counts every step before Ready.
    public static func stepCount(_ steps: [WizardStep]) -> Int {
        steps.filter { $0 != .ready }.count
    }

    /// The ticks the Networks step starts with: each offered network that is
    /// already set up, or AllStarLink alone when none is.
    public static func initialTicks(facts: NetworkFacts, state: WizardState) -> Set<Network> {
        let setUp = NetworkReadiness.offered(facts: facts).filter {
            NetworkReadiness.isSetUp($0, facts: facts, ticked: state.ticked)
        }
        return setUp.isEmpty ? [.allstar] : Set(setUp)
    }
}
