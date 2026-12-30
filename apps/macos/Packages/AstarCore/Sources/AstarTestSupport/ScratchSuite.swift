// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import Foundation

/// A preferences suite for one test, kept out of `~/Library/Preferences`.
///
/// A suite with an ordinary name gets its file in `~/Library/Preferences`,
/// and `removePersistentDomain(forName:)` only empties that file, so every
/// test run used to leave hundreds of empty files behind. A suite whose name
/// is an absolute path keeps its file at that path instead. So each suite
/// here is named by a path inside a folder that belongs to this test process,
/// and the folder is removed when the process exits.
///
/// A test needs no cleanup of its own. Every call makes a new suite, so tests
/// running in parallel never share one.
///
/// Only test targets link this library; the app does not.
public struct ScratchSuite {
    /// The suite's name: an absolute path. Pass it to
    /// `UserDefaults(suiteName:)` to open the same suite a second time, or to
    /// `persistentDomain(forName:)`.
    public let name: String
    /// The suite, empty when made.
    public let defaults: UserDefaults

    /// `label` says which tests made the suite; it only shows up in the name.
    public init(_ label: String) {
        name =
            Self.folder
            .appendingPathComponent("astar.tests.\(label).\(UUID().uuidString)").path
        guard let suite = UserDefaults(suiteName: name) else {
            preconditionFailure("UserDefaults refused the suite name \(name)")
        }
        defaults = suite
    }

    /// This process's folder, made on first use. `atexit` covers a normal
    /// exit. A test run that crashes or is killed leaves its folder in the
    /// temporary folder, which macOS clears out by itself.
    private static let folder: URL = {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("astar-scratch-suites-\(getpid())", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        atexit { try? FileManager.default.removeItem(at: ScratchSuite.folder) }
        return url
    }()
}
