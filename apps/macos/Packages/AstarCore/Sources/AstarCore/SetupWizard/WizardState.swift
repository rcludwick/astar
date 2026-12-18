// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import Foundation

/// What the wizard remembers between runs. Whether a network is ready is worked
/// out each time and never stored. Every key is under `wizard.`, which
/// `ConfigArchive` keeps out of exported configs.
public struct WizardState: Equatable, Sendable {
    public static let finishedKey = "wizard.finished"
    public static let tickedKey = "wizard.ticked"
    public static let madeConfigsKey = "wizard.madeConfigs"

    public var finished: Bool
    public var ticked: Set<Network>
    public var madeConfigIDs: Set<String>

    public init(finished: Bool = false, ticked: Set<Network> = [], madeConfigIDs: Set<String> = []) {
        self.finished = finished
        self.ticked = ticked
        self.madeConfigIDs = madeConfigIDs
    }

    public static func load(_ defaults: UserDefaults = ProcessStorage.defaults) -> WizardState {
        let raw = defaults.stringArray(forKey: tickedKey) ?? []
        return WizardState(
            finished: defaults.bool(forKey: finishedKey),
            ticked: Set(raw.compactMap(Network.init(rawValue:))),
            madeConfigIDs: Set(defaults.stringArray(forKey: madeConfigsKey) ?? []))
    }

    public func save(_ defaults: UserDefaults = ProcessStorage.defaults) {
        defaults.set(finished, forKey: Self.finishedKey)
        defaults.set(ticked.map(\.rawValue).sorted(), forKey: Self.tickedKey)
        defaults.set(madeConfigIDs.sorted(), forKey: Self.madeConfigsKey)
    }
}
