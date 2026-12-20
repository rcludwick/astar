// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.
// RadioIDDatabaseTests.swift — offline tests; temp dirs and 127.0.0.1 only.

import CAstarStation
import XCTest

@testable import AstarStation

final class RadioIDDatabaseTests: XCTestCase {
    private func tempDB() throws -> (dir: URL, db: URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("radioid-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return (dir, dir.appendingPathComponent("radioid.sqlite"))
    }

    func testStatsOfMissingFileIsEmptyAndCreatesNothing() throws {
        let (_, db) = try tempDB()
        XCTAssertEqual(try RadioIDDatabase.stats(path: db), .empty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: db.path))
    }

    func testPathWithASpaceReachesTheEngineIntact() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("radioid test \(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let db = dir.appendingPathComponent("radioid.sqlite")
        XCTAssertEqual(try RadioIDDatabase.stats(path: db), .empty)
        XCTAssertNoThrow(try RadioIDDatabase.remove(path: db))
        XCTAssertFalse(FileManager.default.fileExists(atPath: db.path))
    }

    func testRemoveMissingFileSucceeds() throws {
        let (_, db) = try tempDB()
        XCTAssertNoThrow(try RadioIDDatabase.remove(path: db))
    }

    func testSyncAgainstClosedLoopbackPortThrowsWithMessage() throws {
        let (_, db) = try tempDB()
        XCTAssertThrowsError(
            try RadioIDDatabase.sync(
                path: db, manual: true, intervalSeconds: 604_800, baseURL: "http://127.0.0.1:9")
        ) { error in
            XCTAssertFalse(String(describing: error).isEmpty)
            XCTAssertEqual((error as? StationError)?.code, IAX_ERR_RADIOID)
        }
    }

    func testAutomaticSyncWithIntervalZeroIsDisabled() throws {
        let (_, db) = try tempDB()
        XCTAssertEqual(
            try RadioIDDatabase.sync(path: db, manual: false, intervalSeconds: 0), .disabled)
    }
}
