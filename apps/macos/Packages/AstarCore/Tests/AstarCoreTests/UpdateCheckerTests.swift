// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import AstarTestSupport
import Foundation
import Network
import XCTest

@testable import AstarCore

/// Nothing here leaves this Mac: every checker is handed a fake fetcher or a
/// session whose only protocol is a stub, and one test talks to a socket on
/// 127.0.0.1.
@MainActor
final class UpdateCheckerTests: XCTestCase {
    private final class Clock {
        var time = Date(timeIntervalSince1970: 1_800_000_000)
        func advance(_ seconds: TimeInterval) { time += seconds }
    }

    /// Holds its first fetch open until the test lets it go.
    @MainActor
    private final class HeldFetcher: ReflectorFeedFetching {
        private(set) var requests = 0
        private var held: CheckedContinuation<Void, Never>?
        private var isReleased = false
        let response: ReflectorFeedResponse

        init(_ response: ReflectorFeedResponse) {
            self.response = response
        }

        func fetch(_ request: ReflectorFeedRequest) async throws -> ReflectorFeedResponse {
            requests += 1
            if requests == 1, !isReleased {
                await withCheckedContinuation { held = $0 }
            }
            return response
        }

        /// Fails after ten seconds without a request, rather than waiting on.
        func waitForRequest(file: StaticString = #filePath, line: UInt = #line) async {
            let deadline = ContinuousClock.now + .seconds(10)
            while held == nil {
                guard ContinuousClock.now < deadline else {
                    XCTFail("no request was made", file: file, line: line)
                    return
                }
                await Task.yield()
            }
        }

        func release() {
            isReleased = true
            held?.resume()
            held = nil
        }
    }

    private let minute: TimeInterval = 60
    private let hour: TimeInterval = 3600
    private let day: TimeInterval = 86400

    private let suite = ScratchSuite("updates")
    private var defaults: UserDefaults { suite.defaults }
    private let clock = Clock()

    private func list(newest: String = "0.1.38-beta", ordinal: Int = 39, schema: Int = 1) -> Data {
        ReleaseFixtures.data(
            [.init(newest, ordinal), .init("0.1.37-beta", 38)], schema: schema)
    }

    private func payload(_ data: Data, etag: String = "\"one\"") -> ReflectorFeedResponse {
        .payload(data: data, etag: etag, lastModified: nil)
    }

    private func checker(
        _ fetcher: ReflectorFeedFetching, running: String = "0.1.37-beta",
        defaults: UserDefaults? = nil
    ) -> UpdateChecker {
        let clock = clock
        return UpdateChecker(
            runningVersion: running, defaults: defaults ?? self.defaults, fetcher: fetcher,
            now: { clock.time })
    }

    func testItIsOnAtFirstAndWritesNothingUntilChanged() {
        let checker = checker(FakeReflectorFeedFetcher())
        XCTAssertTrue(checker.isOn)
        XCTAssertNil(defaults.object(forKey: UpdateChecker.enabledKey))
        XCTAssertNil(checker.available)
    }

    func testACheckFindsTheNewVersion() async throws {
        let fetcher = FakeReflectorFeedFetcher(responses: [payload(list())])
        let checker = checker(fetcher)
        await checker.checkIfDue()

        XCTAssertEqual(checker.available?.version, "0.1.38-beta")
        XCTAssertEqual(fetcher.requests.count, 1)
        let request = try XCTUnwrap(fetcher.requests.first)
        XCTAssertEqual(request.url, ReleaseList.url)
        XCTAssertEqual(request.userAgent, "astar")
        XCTAssertNil(request.etag)
        XCTAssertNil(request.lastModified)
    }

    func testItWaitsADayAfterACheckThatWorked() async {
        let fetcher = FakeReflectorFeedFetcher(responses: [payload(list())])
        let checker = checker(fetcher)
        await checker.checkIfDue()

        clock.advance(day - minute)
        await checker.checkIfDue()
        XCTAssertEqual(fetcher.requests.count, 1)

        clock.advance(minute)
        await checker.checkIfDue()
        XCTAssertEqual(fetcher.requests.count, 2)
        XCTAssertEqual(fetcher.requests.last?.etag, "\"one\"")
    }

    func testNotModifiedCountsAsACheckThatWorked() async {
        let fetcher = FakeReflectorFeedFetcher(responses: [payload(list()), .notModified])
        let checker = checker(fetcher)
        await checker.checkIfDue()
        clock.advance(day)
        await checker.checkIfDue()
        XCTAssertEqual(fetcher.requests.count, 2)
        XCTAssertEqual(checker.available?.version, "0.1.38-beta")

        clock.advance(day - minute)
        await checker.checkIfDue()
        XCTAssertEqual(fetcher.requests.count, 2)

        clock.advance(minute)
        await checker.checkIfDue()
        XCTAssertEqual(fetcher.requests.count, 3)
        XCTAssertEqual(fetcher.requests.last?.etag, "\"one\"")
    }

    func testItWaitsAnHourAfterACheckThatFailed() async {
        let newer = list(newest: "0.1.39-beta", ordinal: 40)
        // Valid, and one byte over the megabyte a list may take.
        var oversize = newer
        oversize.append(Data(repeating: 0x20, count: 1_048_577 - newer.count))
        let failures: [(String, Error?, ReflectorFeedResponse)] = [
            ("offline", URLError(.notConnectedToInternet), .notModified),
            ("status 500", ReflectorFeedError.unexpectedStatus(500), .notModified),
            ("an HTML page", nil, payload(Data("<html></html>".utf8), etag: "\"two\"")),
            (
                "schema 2", nil,
                payload(list(newest: "0.1.39-beta", ordinal: 40, schema: 2), etag: "\"two\"")
            ),
            ("over 1 MB", nil, payload(oversize, etag: "\"two\"")),
        ]
        for (name, error, response) in failures {
            let suite = ScratchSuite("updates-failure")
            let fetcher = FakeReflectorFeedFetcher(responses: [payload(list())])
            let checker = checker(fetcher, defaults: suite.defaults)
            await checker.checkIfDue()
            clock.advance(day)

            fetcher.error = error
            fetcher.responses = [response]
            await checker.checkIfDue()
            XCTAssertEqual(fetcher.requests.count, 2, name)
            XCTAssertEqual(checker.available?.version, "0.1.38-beta", name)
            XCTAssertEqual(suite.defaults.data(forKey: UpdateChecker.listKey), list(), name)
            XCTAssertEqual(
                suite.defaults.string(forKey: UpdateChecker.etagKey), "\"one\"", name)

            clock.advance(59 * minute)
            await checker.checkIfDue()
            XCTAssertEqual(fetcher.requests.count, 2, name)

            clock.advance(minute)
            await checker.checkIfDue()
            XCTAssertEqual(fetcher.requests.count, 3, name)
        }
    }

    /// "Not modified" with no list to go by tells astar nothing.
    func testNotModifiedWithoutAListCountsAsACheckThatFailed() async {
        let fetcher = FakeReflectorFeedFetcher(responses: [.notModified])
        let checker = checker(fetcher)
        await checker.checkIfDue()
        XCTAssertNil(checker.available)
        XCTAssertEqual(fetcher.requests.count, 1)

        clock.advance(59 * minute)
        await checker.checkIfDue()
        XCTAssertEqual(fetcher.requests.count, 1)

        clock.advance(minute)
        await checker.checkIfDue()
        XCTAssertEqual(fetcher.requests.count, 2)
    }

    func testAFailureKeepsTheLastGoodAnswer() async {
        let fetcher = FakeReflectorFeedFetcher(responses: [payload(list())])
        let first = checker(fetcher)
        await first.checkIfDue()
        clock.advance(day)
        fetcher.error = URLError(.timedOut)
        await first.checkIfDue()

        XCTAssertEqual(fetcher.requests.count, 2)
        XCTAssertEqual(first.available?.version, "0.1.38-beta")
        XCTAssertEqual(
            checker(FakeReflectorFeedFetcher()).available?.version, "0.1.38-beta")
    }

    func testTheAnswerIsThereAtTheNextStartWithoutANetwork() async {
        await checker(FakeReflectorFeedFetcher(responses: [payload(list())])).checkIfDue()

        let fetcher = FakeReflectorFeedFetcher()
        let next = checker(fetcher)
        XCTAssertEqual(next.available?.version, "0.1.38-beta")
        XCTAssertTrue(fetcher.requests.isEmpty)
    }

    func testInstallingTheNewVersionEndsTheNotice() async {
        await checker(FakeReflectorFeedFetcher(responses: [payload(list())])).checkIfDue()

        let fetcher = FakeReflectorFeedFetcher()
        let updated = checker(fetcher, running: "0.1.38-beta")
        XCTAssertNil(updated.available)
        await updated.checkIfDue()
        XCTAssertTrue(fetcher.requests.isEmpty)
    }

    func testADamagedStoredListIsAskedForAgainInFull() async {
        await checker(FakeReflectorFeedFetcher(responses: [payload(list())])).checkIfDue()
        defaults.set(Data("junk".utf8), forKey: UpdateChecker.listKey)

        let fetcher = FakeReflectorFeedFetcher(responses: [payload(list())])
        fetcher.error = URLError(.notConnectedToInternet)
        let damaged = checker(fetcher)
        XCTAssertNil(damaged.available)
        // Due at once, although the last check was a moment ago.
        await damaged.checkIfDue()
        XCTAssertEqual(fetcher.requests.count, 1)
        XCTAssertNil(fetcher.requests.first?.etag)

        // The damage cancels the day's wait, not the hour after a failure.
        clock.advance(59 * minute)
        await damaged.checkIfDue()
        XCTAssertEqual(fetcher.requests.count, 1)

        clock.advance(minute)
        await damaged.checkIfDue()
        XCTAssertEqual(fetcher.requests.count, 2)
        XCTAssertNil(fetcher.requests.last?.etag)
        XCTAssertEqual(damaged.available?.version, "0.1.38-beta")
    }

    func testAClockSetBackDoesNotStopTheChecks() async {
        // A check that worked while the clock ran 30 days ahead.
        let fetcher = FakeReflectorFeedFetcher(responses: [payload(list())])
        let worked = checker(fetcher)
        clock.advance(30 * day)
        await worked.checkIfDue()
        clock.advance(-30 * day)
        fetcher.error = URLError(.timedOut)
        await worked.checkIfDue()
        XCTAssertEqual(fetcher.requests.count, 2)

        // That one failed, and the hour holds despite the date still stored.
        await worked.checkIfDue()
        XCTAssertEqual(fetcher.requests.count, 2)
        clock.advance(hour)
        await worked.checkIfDue()
        XCTAssertEqual(fetcher.requests.count, 3)

        // A check that failed while the clock ran 30 days ahead.
        let other = ScratchSuite("updates-clock")
        let failing = FakeReflectorFeedFetcher(responses: [payload(list())])
        failing.error = URLError(.timedOut)
        let failed = checker(failing, defaults: other.defaults)
        clock.advance(30 * day)
        await failed.checkIfDue()
        clock.advance(-30 * day)
        await failed.checkIfDue()
        XCTAssertEqual(failing.requests.count, 2)
    }

    func testOffMeansNoRequestAndNoNotice() async {
        let fetcher = FakeReflectorFeedFetcher(responses: [payload(list())])
        let checker = checker(fetcher)
        await checker.checkIfDue()
        clock.advance(day)

        checker.isOn = false
        XCTAssertNil(checker.available)
        XCTAssertEqual(defaults.object(forKey: UpdateChecker.enabledKey) as? Bool, false)
        await checker.checkIfDue()
        XCTAssertEqual(fetcher.requests.count, 1)

        let next = self.checker(fetcher)
        XCTAssertFalse(next.isOn)
        XCTAssertNil(next.available)

        checker.isOn = true
        XCTAssertEqual(checker.available?.version, "0.1.38-beta")
        XCTAssertEqual(fetcher.requests.count, 1)
    }

    /// `defaults write` stores text unless it is told `-bool`.
    func testASwitchWrittenByHandCounts() {
        let written: [(Any, Bool)] = [
            ("NO", false), ("false", false), ("0", false), (0, false),
            ("YES", true), ("true", true), ("1", true), (1, true),
        ]
        for (value, isOn) in written {
            defaults.set(value, forKey: UpdateChecker.enabledKey)
            XCTAssertEqual(checker(FakeReflectorFeedFetcher()).isOn, isOn, "\(value)")
        }
    }

    func testTurningItOffDuringACheckDropsTheAnswer() async {
        let fetcher = HeldFetcher(payload(list()))
        let checker = checker(fetcher)
        let check = Task { await checker.checkIfDue() }
        await fetcher.waitForRequest()
        checker.isOn = false
        fetcher.release()
        await check.value

        XCTAssertNil(checker.available)
        for key in [
            UpdateChecker.listKey, UpdateChecker.etagKey, UpdateChecker.successKey,
            UpdateChecker.attemptKey,
        ] {
            XCTAssertNil(defaults.object(forKey: key), key)
        }
    }

    func testTwoChecksAtOnceMakeOneRequest() async {
        let fetcher = HeldFetcher(payload(list()))
        let checker = checker(fetcher)
        let first = Task { await checker.checkIfDue() }
        let second = Task { await checker.checkIfDue() }
        await fetcher.waitForRequest()
        // The second one ends while the first is still waiting.
        await second.value
        XCTAssertEqual(fetcher.requests, 1)
        fetcher.release()
        await first.value
        XCTAssertEqual(fetcher.requests, 1)
        XCTAssertEqual(checker.available?.version, "0.1.38-beta")
    }

    /// The test below makes its own session, so this ties the one the app
    /// uses to the same configuration.
    func testTheLiveFetcherUsesTheLiveConfiguration() {
        let live = UpdateChecker.liveFetcher().session.configuration
        let expected = UpdateChecker.liveConfiguration()
        XCTAssertEqual(live.httpShouldSetCookies, expected.httpShouldSetCookies)
        XCTAssertEqual(live.httpCookieAcceptPolicy, expected.httpCookieAcceptPolicy)
        XCTAssertNil(live.httpCookieStorage)
        XCTAssertNil(live.urlCache)
        XCTAssertEqual(live.timeoutIntervalForRequest, expected.timeoutIntervalForRequest)
        XCTAssertEqual(live.timeoutIntervalForResource, expected.timeoutIntervalForResource)
        XCTAssertEqual(
            live.httpAdditionalHeaders as? [String: String],
            expected.httpAdditionalHeaders as? [String: String])
    }

    func testTheRequestThatLeavesTheMacSaysOnlyAstar() async throws {
        let configuration = UpdateChecker.liveConfiguration()
        XCTAssertFalse(configuration.httpShouldSetCookies)
        XCTAssertNil(configuration.httpCookieStorage)
        // The session's time-out applies, though each request still reads 60.
        XCTAssertEqual(configuration.timeoutIntervalForRequest, 15)
        XCTAssertEqual(configuration.timeoutIntervalForResource, 60)
        configuration.protocolClasses = [StubProtocol.self]
        StubProtocol.answer(list())

        let checker = checker(
            URLSessionReflectorFeedFetcher(session: URLSession(configuration: configuration)))
        await checker.checkIfDue()

        XCTAssertEqual(checker.available?.version, "0.1.38-beta")
        let request = try XCTUnwrap(StubProtocol.request)
        XCTAssertEqual(request.value(forHTTPHeaderField: "User-Agent"), "astar")
        XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
        XCTAssertEqual(request.value(forHTTPHeaderField: "Accept-Language"), "en")
        for (name, value) in request.allHTTPHeaderFields ?? [:] {
            XCTAssertFalse(value.contains("0.1.37"), "\(name): \(value)")
        }
        XCTAssertEqual(request.url, ReleaseList.url)
    }

    /// A stub sees the request before macOS has finished writing it, so this
    /// one reads the bytes from a socket on this Mac.
    func testTheBytesOnTheWireNameNoLanguageButEnglish() async throws {
        let server = try OneRequestServer()
        defer { server.stop() }
        let port = try await server.start()
        let configuration = UpdateChecker.liveConfiguration()
        configuration.connectionProxyDictionary = [:]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }

        _ = try await URLSessionReflectorFeedFetcher(session: session).fetch(
            ReflectorFeedRequest(
                url: try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/releases.json")),
                userAgent: "astar"))

        let lines = server.received.components(separatedBy: "\r\n")
        XCTAssertEqual(lines.first, "GET /releases.json HTTP/1.1")
        func values(of name: String) -> [String] {
            lines.filter { $0.lowercased().hasPrefix("\(name.lowercased()): ") }
                .map { String($0.dropFirst(name.count + 2)) }
        }
        XCTAssertEqual(values(of: "Accept-Language"), ["en"], server.received)
        XCTAssertEqual(values(of: "User-Agent"), ["astar"], server.received)
        XCTAssertEqual(values(of: "Cookie"), [], server.received)
    }
}

/// Listens on 127.0.0.1 only, keeps the head of the one request it is sent,
/// and answers it with an empty list.
private final class OneRequestServer: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "OneRequestServer")
    private let lock = NSLock()
    private var bytes = Data()

    var received: String { lock.withLock { String(decoding: bytes, as: UTF8.self) } }

    init() throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
    }

    /// Returns the port once the listener is ready.
    func start() async throws -> UInt16 {
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return }
            connection.start(queue: queue)
            read(connection)
        }
        return try await withCheckedThrowingContinuation { continuation in
            listener.stateUpdateHandler = { [listener] state in
                switch state {
                case .ready:
                    listener.stateUpdateHandler = nil
                    continuation.resume(returning: listener.port!.rawValue)
                case .failed(let error):
                    listener.stateUpdateHandler = nil
                    continuation.resume(throwing: error)
                default:
                    break
                }
            }
            listener.start(queue: queue)
        }
    }

    func stop() { listener.cancel() }

    private func read(_ connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) {
            [weak self] data, _, isComplete, error in
            guard let self else { return }
            let haveHead = lock.withLock {
                self.bytes.append(data ?? Data())
                return self.bytes.range(of: Data("\r\n\r\n".utf8)) != nil
            }
            if haveHead {
                let answer = "HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\n{}"
                connection.send(
                    content: Data(answer.utf8),
                    completion: .contentProcessed { _ in connection.cancel() })
            } else if !isComplete, error == nil {
                read(connection)
            }
        }
    }
}

/// Answers every request of the session it is installed in, so none leaves
/// the process, and remembers the request. One test uses it.
private final class StubProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var body = Data()
    nonisolated(unsafe) private static var seen: URLRequest?

    static var request: URLRequest? { lock.withLock { seen } }

    static func answer(_ data: Data) {
        lock.withLock {
            body = data
            seen = nil
        }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let body = Self.lock.withLock {
            Self.seen = request
            return Self.body
        }
        let response = HTTPURLResponse(
            url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: [:])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
