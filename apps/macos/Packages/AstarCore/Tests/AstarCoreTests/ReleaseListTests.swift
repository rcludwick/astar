// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import Foundation
import XCTest

@testable import AstarCore

/// Release lists in the shape `ci/version_manifest.py` publishes.
enum ReleaseFixtures {
    struct Release {
        var version: String
        var ordinal: Int
        var page: String

        init(_ version: String, _ ordinal: Int, page: String? = nil) {
            self.version = version
            self.ordinal = ordinal
            self.page = page ?? "https://github.com/rcludwick/astar/releases/tag/v\(version)"
        }

        var json: [String: Any] {
            [
                "version": version, "semver": version, "ordinal": ordinal,
                "date": "2026-12-30",
                "notes_url": "https://rcludwick.github.io/astar/changelog/",
                "release_url": page,
            ]
        }
    }

    /// A list whose newest release, and so `current`, is the first one given.
    static func data(_ releases: [Release], schema: Int = 1) -> Data {
        encode([
            "schema": schema, "product": "astar", "current": releases[0].json,
            "releases": releases.map(\.json),
        ])
    }

    static func encode(_ object: Any) -> Data {
        // Only strings, numbers, arrays and dictionaries go in, so this
        // cannot fail. Sorted, so the same list is the same bytes every time.
        try! JSONSerialization.data(withJSONObject: object, options: .sortedKeys)
    }
}

final class ReleaseListTests: XCTestCase {
    private typealias Release = ReleaseFixtures.Release

    private func list(_ releases: [Release]) throws -> ReleaseList {
        try ReleaseList(data: ReleaseFixtures.data(releases))
    }

    func testANewerReleaseIsOffered() throws {
        let list = try list([Release("0.1.37-beta", 38), Release("0.1.36-beta", 37)])
        let update = try XCTUnwrap(list.update(for: "0.1.36-beta"))
        XCTAssertEqual(update.version, "0.1.37-beta")
        XCTAssertEqual(
            update.page.absoluteString,
            "https://github.com/rcludwick/astar/releases/tag/v0.1.37-beta")
        XCTAssertEqual(update.notice, "astar 0.1.37-beta is available")
    }

    func testTheNewestReleaseIsOfferedNothing() throws {
        let list = try list([Release("0.1.37-beta", 38), Release("0.1.36-beta", 37)])
        XCTAssertNil(list.update(for: "0.1.37-beta"))
    }

    func testTheOrdinalDecidesNotTheName() throws {
        // As text, "0.1.10-beta" sorts before "0.1.9beta".
        let newer = try list([Release("0.1.10-beta", 10), Release("0.1.9beta", 9)])
        XCTAssertEqual(newer.update(for: "0.1.9beta")?.version, "0.1.10-beta")

        let older = try list([Release("0.1.10-beta", 9), Release("0.1.9beta", 10)])
        XCTAssertNil(older.update(for: "0.1.9beta"))
    }

    func testAVersionNotInTheListIsOfferedNothing() throws {
        let list = try list([Release("0.1.37-beta", 38), Release("0.1.36-beta", 37)])
        XCTAssertNil(list.update(for: "0.1.99-beta"))
        XCTAssertNil(list.update(for: "unknown"))
        XCTAssertNil(list.update(for: ""))
    }

    func testAnotherSchemaIsRefused() {
        XCTAssertThrowsError(
            try ReleaseList(
                data: ReleaseFixtures.data([Release("0.1.37-beta", 38)], schema: 2)))
        for junk in ["{}", "[]", "<!DOCTYPE html><html><body>404</body></html>", ""] {
            XCTAssertThrowsError(try ReleaseList(data: Data(junk.utf8)), "accepted: \(junk)")
        }
    }

    func testFieldsAddedLaterAreIgnored() throws {
        var newest = Release("0.1.37-beta", 38).json
        newest["sha256"] = "0000"
        var oldest = Release("0.1.36-beta", 37).json
        oldest["yanked"] = false
        let data = ReleaseFixtures.encode([
            "schema": 1, "product": "astar", "mirrors": ["x"], "current": newest,
            "releases": [newest, oldest],
        ])
        XCTAssertEqual(
            try ReleaseList(data: data).update(for: "0.1.36-beta")?.version, "0.1.37-beta")
    }

    func testOnlyAstarsOwnReleasePagesAreOpened() throws {
        let good = "https://github.com/rcludwick/astar/releases/tag/v0.1.38-beta"
        XCTAssertTrue(ReleaseList.isReleasePage(try XCTUnwrap(URL(string: good))))

        let refused = [
            "https://github.com/rcludwick/astar/../../someone/else",
            "https://github.com.example.com/rcludwick/astar/",
            "https://github.com@example.com/rcludwick/astar/",
            "https://github.com/rcludwick/astar/%2e%2e/%2e%2e/someone/else",
            "http://github.com/rcludwick/astar/releases/tag/v0.1.38-beta",
            "https://github.com/rcludwick/astar-other/x",
            "https://github.com:8443/rcludwick/astar/x",
            "file:///rcludwick/astar/x",
        ]
        for link in refused {
            let url = try XCTUnwrap(URL(string: link), link)
            XCTAssertFalse(ReleaseList.isReleasePage(url), link)
            let list = try list([
                Release("0.1.38-beta", 39, page: link), Release("0.1.37-beta", 38),
            ])
            XCTAssertNil(list.update(for: "0.1.37-beta"), link)
        }
    }
}
