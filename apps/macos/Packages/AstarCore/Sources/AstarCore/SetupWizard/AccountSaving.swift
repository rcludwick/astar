// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import AstarStation
import Foundation

/// Saves the accounts and IDs that both Settings and the setup wizard write.
///
/// Every function writes only what differs from what is already saved, and
/// answers `true` only when it wrote something. So pressing Continue on a
/// step whose answers were already saved changes nothing, and running the
/// wizard again leaves a finished setup as it was. Passwords go to the
/// stores handed in (the Keychain in the app) and nowhere else.
public enum AccountSaving {
    public enum SaveError: Error, Equatable {
        /// There is no password to save and none saved to keep.
        case noPassword
    }

    /// Save the AllStarLink portal account. A nil or empty `password` keeps
    /// the saved one, so fixing a callsign needs no retyping.
    @discardableResult
    public static func saveAllStar(
        password: String?, callsign: String, store: CredentialStore
    ) throws -> Bool {
        let saved = store.load()
        let typed = (password ?? "").isEmpty ? nil : password
        guard let pass = typed ?? saved?.portalPass, !pass.isEmpty else {
            throw SaveError.noPassword
        }
        let creds = Credentials(portalUser: callsign, portalPass: pass)
        guard creds != saved else { return false }
        try store.save(creds)
        return true
    }

    /// Save the EchoLink password for `callsign`.
    @discardableResult
    public static func saveEchoLink(
        password: String, callsign: String, store: EchoLinkCredentialStore
    ) throws -> Bool {
        guard !callsign.isEmpty, !password.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return false }
        if try store.password(callsign: callsign) == password { return false }
        try store.save(password, callsign: callsign)
        return true
    }

    /// Save the DMR radio ID (to the session's preferences) and, when one is
    /// given, the password for `system`. A nil `radioID` leaves the saved ID
    /// alone, which is what a password-only save passes.
    @discardableResult
    public static func saveDMR(
        radioID: String?, system: String, password: String?, session: CallSession,
        store: DmrPasswordStore
    ) throws -> Bool {
        var wrote = false
        if let radioID {
            let clean = RadioID.sanitized(radioID)
            if clean != session.dmrRadioID {
                session.dmrRadioID = clean
                wrote = true
            }
        }
        if let password, !password.isEmpty, store.password(system: system) != password {
            try store.save(password, system: system)
            wrote = true
        }
        return wrote
    }

    /// Save the NXDN ID.
    @discardableResult
    public static func saveNXDN(id: String, session: CallSession) -> Bool {
        let clean = NxdnID.sanitized(id)
        guard clean != session.nxdnRadioID else { return false }
        session.nxdnRadioID = clean
        return true
    }

    /// Save D-Star's vocoder choice. It writes even when the choice is the
    /// default if nothing was saved before: that write is what makes D-Star
    /// "set up".
    @discardableResult
    public static func saveDStar(_ choice: DStarVocoder, defaults: UserDefaults) -> Bool {
        guard defaults.string(forKey: DStarVocoderPreference.key) != choice.rawValue else {
            return false
        }
        DStarVocoderPreference.save(choice, defaults)
        return true
    }

    /// EchoLink keeps its own callsign. It follows a change of the operator's
    /// callsign only if it was empty or the same as the old one.
    public static func echolinkCallsignAfterRename(
        old: String, new: String, current: String
    ) -> String {
        func norm(_ s: String) -> String { s.trimmingCharacters(in: .whitespaces).uppercased() }
        let cur = norm(current)
        guard cur.isEmpty || cur == norm(old) else { return current }
        return norm(new)
    }
}
