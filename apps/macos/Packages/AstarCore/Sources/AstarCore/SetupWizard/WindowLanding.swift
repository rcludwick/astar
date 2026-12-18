// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

/// Where the main window opens.
public enum WindowLanding: Equatable, Sendable {
    case dial(Network)
    case settings

    public static func decide(
        state: WizardState, facts: NetworkFacts, hasCredentials: Bool
    ) -> WindowLanding {
        let selected = facts.selectedNetwork ?? .allstar
        guard state.finished else {
            return FirstRunPresentation.opensOnSettings(hasCredentials: hasCredentials)
                ? .settings : .dial(selected)
        }
        let ready = { (n: Network) in
            NetworkReadiness.isReady(n, facts: facts, ticked: state.ticked)
        }
        if ready(selected) { return .dial(selected) }
        if let first = NetworkReadiness.offered(facts: facts).first(where: ready) {
            return .dial(first)
        }
        return .settings
    }
}
