// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import Foundation

/// A published release that is newer than the one running.
public struct AvailableUpdate: Hashable, Sendable {
    /// The release's version, such as "0.1.38-beta".
    public let version: String
    /// Its page on GitHub, where the download is.
    public let page: URL

    public init(version: String, page: URL) {
        self.version = version
        self.page = page
    }

    public var notice: String { "astar \(version) is available" }
}

/// The list of every release that the website publishes
/// (`ci/version_manifest.py`, designed in docs/design/version-manifest.md).
///
/// Only the fields the decision needs are decoded, so fields added later are
/// ignored. A change to what a field means raises `schema`, and a list with a
/// schema this build does not know is refused rather than guessed at.
public struct ReleaseList: Sendable {
    public static let url = URL(string: "https://rcludwick.github.io/astar/api/v1/releases.json")!

    private static let schema = 1

    private struct Release: Decodable, Sendable {
        let version: String
        /// 1 for the first release ever, then up by one with every release.
        let ordinal: Int
        /// Kept as text, so that one bad link costs the button and not the
        /// whole list.
        let page: String

        enum CodingKeys: String, CodingKey {
            case version, ordinal
            case page = "release_url"
        }
    }

    private struct Header: Decodable {
        let schema: Int
    }

    private struct Document: Decodable {
        let current: Release
        let releases: [Release]
    }

    private let newest: Release
    private let releases: [Release]

    private struct UnknownSchema: Error {}

    /// Throws when `data` is not a release list this build understands.
    public init(data: Data) throws {
        let decoder = JSONDecoder()
        // The schema first: another one may not have the rest of these fields.
        guard try decoder.decode(Header.self, from: data).schema == Self.schema else {
            throw UnknownSchema()
        }
        let document = try decoder.decode(Document.self, from: data)
        newest = document.current
        releases = document.releases
    }

    /// The newest release, when it is newer than the version `running`.
    ///
    /// Ordinals decide, so no version string is ever parsed. A version that is
    /// not in the list gets `nil`: nothing says whether that build is older or
    /// newer.
    public func update(for running: String) -> AvailableUpdate? {
        guard let mine = releases.first(where: { $0.version == running }),
            newest.ordinal > mine.ordinal,
            let page = URL(string: newest.page),
            Self.isReleasePage(page)
        else { return nil }
        return AvailableUpdate(version: newest.version, page: page)
    }

    /// Whether `url` is an address under astar's own GitHub repository.
    ///
    /// The link comes from a downloaded file and a browser will open it, so
    /// this accepts one spelling only. Matching the start of the whole address
    /// refuses another scheme, host or port, and a user name before the host.
    /// The rest refuses what a browser would read as a step back up the path:
    /// `..`, its escaped forms, and backslashes.
    static func isReleasePage(_ url: URL) -> Bool {
        let root = "https://github.com/rcludwick/astar/"
        let text = url.absoluteString
        guard text.hasPrefix(root), !text.contains("%"), !text.contains("\\") else { return false }
        let path = text.dropFirst(root.count).prefix { $0 != "?" && $0 != "#" }
        return !path.split(separator: "/").contains { $0 == "." || $0 == ".." }
    }
}
