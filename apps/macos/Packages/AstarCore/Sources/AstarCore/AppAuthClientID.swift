// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import Foundation

/// This install's AllStarLink AppAuth `client-id` (ASL002).
///
/// AppAuth is the sign-in the engine falls back to when the Web Transceiver
/// token cannot be minted. Its token request carries a UUID that identifies the
/// installation; AllStarLink uses it only to rate-limit (one request a second,
/// three live tokens per account), so it is not a credential and is kept in
/// the preferences domain, not the Keychain. It is generated the first time it
/// is asked for and then never changes. The key sits outside every prefix
/// `ConfigArchive` exports, so it never travels to another Mac in a file.
public enum AppAuthClientID {
    /// The preferences key holding the UUID.
    public static let defaultsKey = "appauth.clientId"

    /// The stored client id, generating and storing one first if there is
    /// none (or the stored value is not a UUID).
    public static func load(_ defaults: UserDefaults = ProcessStorage.defaults) -> String {
        if let stored = defaults.string(forKey: defaultsKey), UUID(uuidString: stored) != nil {
            return stored
        }
        let fresh = UUID().uuidString.lowercased()
        defaults.set(fresh, forKey: defaultsKey)
        return fresh
    }
}
