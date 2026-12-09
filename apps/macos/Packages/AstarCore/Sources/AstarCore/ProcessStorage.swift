// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import Foundation

/// Where this process keeps astar's preferences and Keychain items when a
/// caller does not hand a store one explicitly.
///
/// In the app this is always the real thing: `UserDefaults.standard` (the
/// `com.aj7hr.astar` domain) and the login Keychain. Every store and view
/// that used to say `.standard` or `SecItemBackend()` as its default now says
/// `ProcessStorage.defaults` or `ProcessStorage.keychainBackend`, so the
/// answer is the same.
///
/// The one other answer is the offscreen picture check (`--render-shots`),
/// which calls `isolate(suiteName:)` before it builds anything. From then on
/// every preference read or written lands in a throwaway suite, and every
/// Keychain read or write lands in memory, so drawing the Settings pane can
/// neither show a Keychain prompt nor read the operator's real settings. It
/// is one switch at the root rather than a branch in each class, so a store
/// added later is covered without anyone remembering to cover it.
public enum ProcessStorage {
    /// The preferences every default store and `@AppStorage` reads.
    nonisolated(unsafe) public private(set) static var defaults: UserDefaults = .standard
    /// The suite `defaults` points at, or `nil` for the real domain.
    nonisolated(unsafe) public private(set) static var defaultsSuiteName: String?
    /// The Keychain plumbing every `KeychainItem` uses by default.
    nonisolated(unsafe) static var keychainBackend: KeychainBackend = SecItemBackend()

    /// Whether Keychain reads and writes go to memory rather than the login
    /// Keychain.
    public static var keychainIsInMemory: Bool { keychainBackend is InMemoryKeychainBackend }

    /// Point this process at the preferences suite `suiteName` and an empty
    /// in-memory Keychain. Call it once, before anything reads either.
    @discardableResult
    public static func isolate(suiteName: String) -> UserDefaults {
        guard let suite = UserDefaults(suiteName: suiteName) else {
            preconditionFailure("UserDefaults refused the suite name \(suiteName)")
        }
        defaults = suite
        defaultsSuiteName = suiteName
        keychainBackend = InMemoryKeychainBackend()
        return suite
    }

    /// Back to the real preferences and the login Keychain. For tests that
    /// isolated and must not leave the next test isolated too.
    static func reset() {
        defaults = .standard
        defaultsSuiteName = nil
        keychainBackend = SecItemBackend()
    }
}

/// A Keychain that lives in a dictionary and dies with the process.
final class InMemoryKeychainBackend: KeychainBackend, @unchecked Sendable {
    private var items: [String: Data] = [:]
    private let lock = NSLock()

    private func key(_ service: String, _ account: String) -> String {
        "\(service)\u{1F}\(account)"
    }

    func read(service: String, account: String) -> Data? {
        lock.lock()
        defer { lock.unlock() }
        return items[key(service, account)]
    }

    func write(service: String, account: String, data: Data) throws {
        lock.lock()
        defer { lock.unlock() }
        items[key(service, account)] = data
    }

    func delete(service: String, account: String) throws {
        lock.lock()
        defer { lock.unlock() }
        items[key(service, account)] = nil
    }
}
