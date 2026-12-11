// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import AstarStation
import Foundation

/// The AllStarLink sign-in method: Settings → AllStarLink account → Advanced.
///
/// Stored in the preferences domain under `allstar.signIn` as the engine's
/// config spelling (`wt-first`, `appauth-first`, `appauth-only`, `wt-only`).
/// The `allstar.` prefix is one `ConfigArchive` exports with the settings, so
/// it travels in an `.astarconfig`; adding it did not move `ConfigVersion`
/// (an older reader ignores the key, and an absent key reads as the default).
public enum AllStarSignIn {
    /// The preferences key.
    public static let defaultsKey = "allstar.signIn"

    /// The default: WebTransceiver, then AppAuth.
    public static let defaultMethod: PortalAuth = .wtFirst

    /// The footnote under the picker.
    public static let retirementNote =
        "AllStarLink retires WebTransceiver sign-in on June 3, 2027."

    /// The stored method, or the default when none is stored or the stored
    /// spelling is unknown.
    public static func load(_ defaults: UserDefaults = ProcessStorage.defaults) -> PortalAuth {
        defaults.string(forKey: defaultsKey).flatMap(PortalAuth.init(configValue:))
            ?? defaultMethod
    }

    /// Store `method`.
    public static func save(
        _ method: PortalAuth, _ defaults: UserDefaults = ProcessStorage.defaults
    ) {
        defaults.set(method.configValue, forKey: defaultsKey)
    }

    /// One sign-in AllStarLink offers, as Settings tests it.
    public struct ServiceTest: Equatable, Sendable {
        /// The mode that contacts this service and no other.
        public let mode: PortalAuth
        public let name: String
        public var help: String { "Signs in with \(name), without placing a call." }
    }

    /// The Test rows under the account password, in order.
    public static let tests = [
        ServiceTest(mode: .wtOnly, name: "WebTransceiver"),
        ServiceTest(mode: .appAuthOnly, name: "AppAuth"),
    ]

    /// The picker's label for `method`.
    public static func label(_ method: PortalAuth) -> String {
        switch method {
        case .wtFirst: return "WebTransceiver, then AppAuth (default)"
        case .appAuthFirst: return "AppAuth, then WebTransceiver"
        case .appAuthOnly: return "AppAuth only"
        case .wtOnly: return "WebTransceiver only"
        }
    }
}
