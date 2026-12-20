// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import XCTest

@testable import AstarCore

@MainActor
final class DmrTalkgroupDirectoryTests: XCTestCase {
    private var tmp: URL!
    private let path = "dmr/examplenet/talkgroups.json"
    private let payload = Data(
        #"{"attribution":"Example Net","talkgroups":[{"tg":91,"name":"Worldwide"},{"tg":9,"name":"Local"}]}"#
            .utf8)
    private var clock = Date(timeIntervalSince1970: 1_800_000_000)

    override func setUp() {
        super.setUp()
        tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("dmr-tg-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: tmp)
        super.tearDown()
    }

    private func makeDirectory(_ fetcher: FakeReflectorFeedFetcher) -> DmrTalkgroupDirectory {
        let config = ReflectorDirectory.Configuration(
            feedURL: URL(string: "https://feeds.example.invalid/api/v1/reflectors.json")!,
            appVersion: "test")
        return DmrTalkgroupDirectory(
            cacheDirectory: tmp, fetcher: fetcher, configuration: config,
            now: { [unowned self] in self.clock })
    }

    private func cacheFile(_ slug: String = "examplenet") -> URL {
        tmp.appendingPathComponent("\(slug).json")
    }

    func testFirstSelectFetchesPublishesAndCaches() async {
        let fetcher = FakeReflectorFeedFetcher(responses: [
            .payload(data: payload, etag: nil, lastModified: nil)
        ])
        let dir = makeDirectory(fetcher)
        var published: [(String, DmrTalkgroupList)] = []
        dir.onChange = { published.append(($0, $1)) }
        await dir.select(system: "examplenet", path: path)
        XCTAssertEqual(fetcher.requests.count, 1)
        XCTAssertEqual(
            fetcher.requests.first?.url.absoluteString,
            "https://feeds.example.invalid/api/v1/dmr/examplenet/talkgroups.json")
        XCTAssertEqual(dir.lists["examplenet"]?.talkgroups.count, 2)
        XCTAssertEqual(published.last?.0, "examplenet")
        XCTAssertTrue(FileManager.default.fileExists(atPath: cacheFile().path))
    }

    func testSecondSelectWithinRefreshWindowMakesNoRequest() async {
        let fetcher = FakeReflectorFeedFetcher(responses: [
            .payload(data: payload, etag: nil, lastModified: nil)
        ])
        let dir = makeDirectory(fetcher)
        await dir.select(system: "examplenet", path: path)
        clock = clock.addingTimeInterval(6 * 86_400)
        await dir.select(system: "examplenet", path: path)
        XCTAssertEqual(fetcher.requests.count, 1)
        XCTAssertEqual(dir.lists["examplenet"]?.talkgroups.count, 2)
    }

    func testFreshDirectoryPublishesCacheWithoutFetchingWhenNotDue() async {
        let first = FakeReflectorFeedFetcher(responses: [
            .payload(data: payload, etag: nil, lastModified: nil)
        ])
        await makeDirectory(first).select(system: "examplenet", path: path)
        clock = clock.addingTimeInterval(3_600)
        let second = FakeReflectorFeedFetcher()
        let dir = makeDirectory(second)
        var published = 0
        dir.onChange = { _, _ in published += 1 }
        await dir.select(system: "examplenet", path: path)
        XCTAssertTrue(second.requests.isEmpty)
        XCTAssertEqual(dir.lists["examplenet"]?.talkgroups.count, 2)
        XCTAssertEqual(published, 1)
    }

    func testNotModifiedKeepsCachedList() async {
        let first = FakeReflectorFeedFetcher(responses: [
            .payload(data: payload, etag: "\"a\"", lastModified: nil)
        ])
        await makeDirectory(first).select(system: "examplenet", path: path)
        clock = clock.addingTimeInterval(8 * 86_400)
        let second = FakeReflectorFeedFetcher(responses: [.notModified])
        let dir = makeDirectory(second)
        await dir.select(system: "examplenet", path: path)
        XCTAssertEqual(second.requests.count, 1)
        XCTAssertEqual(second.requests.first?.etag, "\"a\"")
        XCTAssertEqual(dir.lists["examplenet"]?.talkgroups.count, 2)
    }

    func testNonJsonPayloadLeavesCacheUntouched() async throws {
        let first = FakeReflectorFeedFetcher(responses: [
            .payload(data: payload, etag: nil, lastModified: nil)
        ])
        await makeDirectory(first).select(system: "examplenet", path: path)
        let before = try Data(contentsOf: cacheFile())
        clock = clock.addingTimeInterval(8 * 86_400)
        let second = FakeReflectorFeedFetcher(responses: [
            .payload(data: Data("not json".utf8), etag: nil, lastModified: nil)
        ])
        let dir = makeDirectory(second)
        await dir.select(system: "examplenet", path: path)
        XCTAssertEqual(second.requests.count, 1)
        XCTAssertEqual(try Data(contentsOf: cacheFile()), before)
        XCTAssertEqual(dir.lists["examplenet"]?.talkgroups.count, 2)
    }

    func testFetchErrorKeepsListsAndDebouncesRetry() async {
        let fetcher = FakeReflectorFeedFetcher()
        fetcher.error = URLError(.notConnectedToInternet)
        let dir = makeDirectory(fetcher)
        await dir.select(system: "examplenet", path: path)
        XCTAssertNil(dir.lists["examplenet"])
        clock = clock.addingTimeInterval(600)
        await dir.select(system: "examplenet", path: path)
        XCTAssertEqual(fetcher.requests.count, 1)
    }

    func testRefusedSystemOrPathMakesNoRequestAndWritesNothing() async {
        let fetcher = FakeReflectorFeedFetcher()
        let dir = makeDirectory(fetcher)
        await dir.select(system: "../x", path: path)
        await dir.select(system: "examplenet", path: "https://other.example.invalid/t.json")
        await dir.select(system: "examplenet", path: "../secrets.json")
        XCTAssertTrue(fetcher.requests.isEmpty)
        XCTAssertTrue(dir.lists.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: tmp.path))
    }

    func testUnderscoreSlugIsAccepted() async {
        let fetcher = FakeReflectorFeedFetcher(responses: [
            .payload(data: payload, etag: nil, lastModified: nil)
        ])
        let dir = makeDirectory(fetcher)
        await dir.select(system: "hb_it_bat", path: path)
        XCTAssertEqual(fetcher.requests.count, 1)
        XCTAssertEqual(dir.lists["hb_it_bat"]?.talkgroups.count, 2)
        for bad in ["..", ".", "a/b", "Upper", "a.b", ""] {
            await dir.select(system: bad, path: path)
        }
        XCTAssertEqual(fetcher.requests.count, 1)
    }

    func testCorruptCacheWithSavedValidatorsRefetchesUnconditionally() async throws {
        let first = FakeReflectorFeedFetcher(responses: [
            .payload(data: payload, etag: "\"a\"", lastModified: "Mon")
        ])
        await makeDirectory(first).select(system: "examplenet", path: path)
        try Data("garbage".utf8).write(to: cacheFile())
        clock = clock.addingTimeInterval(8 * 86_400)
        let second = FakeReflectorFeedFetcher(responses: [
            .payload(data: payload, etag: "\"b\"", lastModified: nil)
        ])
        let dir = makeDirectory(second)
        await dir.select(system: "examplenet", path: path)
        XCTAssertEqual(second.requests.count, 1)
        XCTAssertNil(second.requests.first?.etag)
        XCTAssertNil(second.requests.first?.lastModified)
        XCTAssertEqual(dir.lists["examplenet"]?.talkgroups.count, 2)
    }

    func testMissingCacheWithSavedValidatorsRefetchesEvenWhenNotDue() async throws {
        let first = FakeReflectorFeedFetcher(responses: [
            .payload(data: payload, etag: "\"a\"", lastModified: nil)
        ])
        await makeDirectory(first).select(system: "examplenet", path: path)
        try FileManager.default.removeItem(at: cacheFile())
        clock = clock.addingTimeInterval(3_700)
        let second = FakeReflectorFeedFetcher(responses: [
            .payload(data: payload, etag: nil, lastModified: nil)
        ])
        let dir = makeDirectory(second)
        await dir.select(system: "examplenet", path: path)
        XCTAssertEqual(second.requests.count, 1)
        XCTAssertNil(second.requests.first?.etag)
        XCTAssertEqual(dir.lists["examplenet"]?.talkgroups.count, 2)
    }

    func testChangedListPathWithinASessionIsFetchedFromTheNewURL() async {
        let fetcher = FakeReflectorFeedFetcher(responses: [
            .payload(data: payload, etag: nil, lastModified: nil)
        ])
        let dir = makeDirectory(fetcher)
        await dir.select(system: "examplenet", path: path)
        clock = clock.addingTimeInterval(8 * 86_400)
        await dir.select(system: "examplenet", path: "dmr/moved/talkgroups.json")
        XCTAssertEqual(fetcher.requests.count, 2)
        XCTAssertEqual(
            fetcher.requests.last?.url.absoluteString,
            "https://feeds.example.invalid/api/v1/dmr/moved/talkgroups.json")
    }

    func testRetriesAfterTheHourFollowingAnError() async {
        let fetcher = FakeReflectorFeedFetcher(responses: [
            .payload(data: payload, etag: nil, lastModified: nil)
        ])
        fetcher.error = URLError(.notConnectedToInternet)
        let dir = makeDirectory(fetcher)
        await dir.select(system: "examplenet", path: path)
        XCTAssertNil(dir.lists["examplenet"])
        clock = clock.addingTimeInterval(3_601)
        await dir.select(system: "examplenet", path: path)
        XCTAssertEqual(fetcher.requests.count, 2)
        XCTAssertEqual(dir.lists["examplenet"]?.talkgroups.count, 2)
    }

    func testConcurrentSelectsMakeOneRequestAndEndOnTheFetchedList() async throws {
        // A stale cache on disk, due for refresh.
        let stale = Data(#"{"talkgroups":[{"tg":1,"name":"Old"}]}"#.utf8)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        try stale.write(to: cacheFile())
        let fetcher = FakeReflectorFeedFetcher(responses: [
            .payload(data: payload, etag: nil, lastModified: nil)
        ])
        let dir = makeDirectory(fetcher)
        async let a: Void = dir.select(system: "examplenet", path: path)
        async let b: Void = dir.select(system: "examplenet", path: path)
        _ = await (a, b)
        XCTAssertEqual(fetcher.requests.count, 1)
        XCTAssertEqual(dir.lists["examplenet"]?.talkgroups.count, 2)
    }
}
