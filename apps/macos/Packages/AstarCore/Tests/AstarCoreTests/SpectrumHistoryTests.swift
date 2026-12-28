// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import XCTest

@testable import AstarCore

final class SpectrumPaceTests: XCTestCase {
    private let paces = [(30, 3), (30, 6), (60, 3), (60, 6)].map {
        SpectrumPace(updatesPerSecond: $0.0, seconds: $0.1)
    }

    func testTheIntervalIsOneUpdate() {
        XCTAssertEqual(paces[0].interval, 1.0 / 30, accuracy: 1e-12)
        XCTAssertEqual(paces[2].interval, 1.0 / 60, accuracy: 1e-12)
    }

    func testStartsAtThirtyUpdatesAndThreeSeconds() {
        XCTAssertEqual(SpectrumPace(), paces[0])
    }

    /// An imported file can hold any number. Each one is judged alone.
    func testAnUnknownValueReadsAsTheDefault() {
        for unknown in [Int.min, -30, 0, 1, 20, 59, 120, Int.max] {
            XCTAssertEqual(
                SpectrumPace(updatesPerSecond: unknown, seconds: unknown), SpectrumPace())
        }
        XCTAssertEqual(SpectrumPace(updatesPerSecond: 60, seconds: 4), paces[2])
        XCTAssertEqual(SpectrumPace(updatesPerSecond: 45, seconds: 6), paces[1])
    }

    /// How often it is read changes nothing about what it holds.
    func testAHistoryTakesItsLengthFromThePace() {
        for pace in paces {
            let history = SpectrumHistory(pace: pace, framesPerSecond: 31.25)
            XCTAssertEqual(history.seconds, Double(pace.seconds))
            XCTAssertEqual(history.framesPerSecond, 31.25)
        }
        XCTAssertEqual(SpectrumHistory(), SpectrumHistory(pace: SpectrumPace()))
        XCTAssertEqual(SpectrumHistory().framesPerSecond, 62.5)
        XCTAssertEqual(
            SpectrumHistory(pace: SpectrumPace(), framesPerSecond: nil), SpectrumHistory())
    }

    func testAFrameRateThatMakesNoSenseReadsAsTheUsualOne() {
        for rate in [0, -1, .nan, .infinity] {
            XCTAssertEqual(
                SpectrumHistory(seconds: 3, framesPerSecond: rate).framesPerSecond, 62.5)
        }
    }
}

final class SpectrumHistoryTests: XCTestCase {
    /// The numbers 0 to 1, always the same ones.
    private struct Dice {
        var state: UInt64 = 7
        mutating func roll() -> Double {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Double(state >> 40) / Double(1 << 24)
        }
    }

    /// Frame `n` of a made-up signal. No two are alike.
    private func frame(_ n: Int) -> [Float] { [-Float(n % 113), -Float(n / 113)] }

    private struct Stream {
        /// How many frames each poll finds, and how long after the last one
        /// it comes.
        var polls: [(frames: Int, elapsed: Double)] = []
        var frames: Int { polls.reduce(0) { $0 + $1.frames } }
    }

    /// `seconds` of sound that the audio device hands over in lumps of
    /// `lump` seconds, some a little late, polled about `updates` times a
    /// second by a timer that isn't exact either.
    private func stream(
        rate: Double, updates: Double, lump: Double, seconds: Double = 12
    ) -> Stream {
        var dice = Dice()
        var stream = Stream()
        var time = 0.0
        var read = 0
        while time < seconds {
            let elapsed = (0.8 + 0.4 * dice.roll()) / updates
            time += elapsed
            let late = 0.2 * lump * dice.roll()
            let lumps = lump > 0 ? ((time - late) / lump).rounded(.down) * lump : time
            let ready = max(read, Int(lumps * rate))
            stream.polls.append((ready - read, elapsed))
            read = ready
        }
        return stream
    }

    // MARK: - Every frame is a line

    func testEveryFrameIsOneLineInOrderAndEvenlySpaced() {
        for rate in [62.5, 31.25] {
            for updates in [30.0, 60] {
                for lump in [0, 0.0107, 0.02, 0.064, 0.085] {
                    let what = "\(rate) frames, \(updates) polls, lumps of \(lump) s"
                    let stream = stream(rate: rate, updates: updates, lump: lump)
                    var history = SpectrumHistory(seconds: 60, framesPerSecond: rate)
                    var sent = 0
                    for poll in stream.polls {
                        let frames = (sent..<(sent + poll.frames)).map(frame)
                        sent += poll.frames
                        history.append(frames, isTransmit: false, elapsed: poll.elapsed)
                    }
                    XCTAssertGreaterThan(sent, Int(11 * rate), what)
                    XCTAssertEqual(history.ridges.map(\.id), Array(0..<sent), what)
                    XCTAssertEqual(history.ridges.map(\.bins), (0..<sent).map(frame), what)
                    let gaps = zip(history.ridges, history.ridges.dropFirst()).map {
                        ($1.time - $0.time) * rate
                    }
                    XCTAssertGreaterThanOrEqual(gaps.min() ?? 0, 0.5 - 1e-9, what)
                    XCTAssertLessThanOrEqual(gaps.max() ?? 9, 2, what)
                    // And they keep up with the clock.
                    XCTAssertLessThan(
                        history.now - (history.ridges.last?.time ?? 0), 0.2, what)
                }
            }
        }
    }

    func testALineNeverMovesForward() {
        for updates in [30.0, 60] {
            let stream = stream(rate: 62.5, updates: updates, lump: 0.064)
            var history = SpectrumHistory()
            var ages: [Int: Double] = [:]
            var sent = 0
            for (n, poll) in stream.polls.enumerated() {
                let frames = (sent..<(sent + poll.frames)).map(frame)
                sent += poll.frames
                // Keying does not hold up or hurry the lines either.
                history.append(frames, isTransmit: n / 40 % 2 == 1, elapsed: poll.elapsed)
                for ridge in history.ridges {
                    let age = history.age(of: ridge)
                    XCTAssertGreaterThanOrEqual(age, ages[ridge.id] ?? 0)
                    ages[ridge.id] = age
                }
            }
        }
    }

    /// However many frames come, none is from the future: they would gather
    /// at the front and wait there for the clock. Halfway, nothing comes for
    /// half a second.
    func testNoLineIsLaterThanNowHoweverFastTheFramesCome() {
        for rate in [62.5, 31.25] {
            for speed in [1.0, 2, 4, 8] {
                for updates in [30.0, 60] {
                    for lump in [0, 0.0107, 0.064] {
                        let what =
                            "\(speed) times \(rate) frames, \(updates) polls, \(lump) s"
                        var polls = stream(
                            rate: rate * speed, updates: updates, lump: lump, seconds: 4
                        ).polls
                        let pause = Array(
                            repeating: (frames: 0, elapsed: 1 / updates), count: Int(updates / 2))
                        polls.insert(contentsOf: pause, at: polls.count / 2)
                        var history = SpectrumHistory(seconds: 60, framesPerSecond: rate)
                        var sent = 0
                        var latest = -Double.infinity
                        for poll in polls {
                            let frames = (sent..<(sent + poll.frames)).map(frame)
                            sent += poll.frames
                            history.append(frames, isTransmit: false, elapsed: poll.elapsed)
                            let time = history.ridges.last?.time ?? 0
                            latest = max(latest, time - history.now)
                        }
                        XCTAssertLessThanOrEqual(latest, 0, what)
                        XCTAssertEqual(history.ridges.map(\.id), Array(0..<sent), what)
                        let gaps = zip(history.ridges, history.ridges.dropFirst()).map {
                            $1.time - $0.time
                        }
                        XCTAssertGreaterThanOrEqual(gaps.min() ?? -1, 0, what)
                    }
                }
            }
        }
    }

    /// A stall in the app leaves the frames waiting. They are all drawn, as
    /// long ago as they were heard.
    func testFramesThatWaitedOutAStallAreSpreadOverIt() throws {
        var history = SpectrumHistory()
        history.append([frame(0)], isTransmit: false, elapsed: 0)
        history.append((1...50).map(frame), isTransmit: false, elapsed: 0.8)
        XCTAssertEqual(history.ridges.count, 51)
        for (n, ridge) in history.ridges.enumerated() {
            XCTAssertEqual(history.age(of: ridge), 0.8 - Double(n) * 0.016, accuracy: 1e-6)
        }
    }

    /// A pause in which no sound was analyzed stays a pause.
    func testAPauseLeavesAGap() {
        var history = SpectrumHistory()
        history.append([frame(0)], isTransmit: false, elapsed: 0)
        history.append([frame(1), frame(2)], isTransmit: false, elapsed: 1)
        let ages = history.ridges.map(history.age)
        XCTAssertEqual(ages[0], 1, accuracy: 1e-9)
        XCTAssertEqual(ages[1], 0.016, accuracy: 1e-9)
        XCTAssertEqual(ages[2], 0, accuracy: 1e-9)
    }

    func testAPollWithNoFramesMovesEveryLineBack() {
        var history = SpectrumHistory()
        history.append([frame(0), frame(1)], isTransmit: false, elapsed: 0)
        let before = history.ridges.map(history.age)
        history.append([], isTransmit: false, elapsed: 0.033)
        XCTAssertEqual(history.ridges.count, 2)
        for (was, now) in zip(before, history.ridges.map(history.age)) {
            XCTAssertEqual(now - was, 0.033, accuracy: 1e-9)
        }
    }

    func testLinesOlderThanTheHistoryAreDropped() {
        for seconds in [3.0, 6] {
            var history = SpectrumHistory(seconds: seconds, framesPerSecond: 50)
            for n in 0..<1000 {
                history.append([frame(n)], isTransmit: false, elapsed: 0.02)
                XCTAssertLessThanOrEqual(
                    history.ridges.map(history.age).max() ?? 0, seconds)
            }
            XCTAssertEqual(Double(history.ridges.count), seconds * 50, accuracy: 1)
            XCTAssertEqual(history.ridges.last?.id, 999)
            history.append([], isTransmit: false, elapsed: 10)
            XCTAssertEqual(history.ridges, [])
        }
    }

    func testAFinishedLineNeverChanges() {
        var history = SpectrumHistory()
        var first: [Int: SpectrumRidge] = [:]
        for n in 0..<150 {
            history.append(
                n % 5 == 0 ? [] : [frame(n)], isTransmit: n / 20 % 2 == 1, elapsed: 0.016)
            for ridge in history.ridges {
                XCTAssertEqual(ridge, first[ridge.id] ?? ridge)
                first[ridge.id] = ridge
            }
        }
        XCTAssertEqual(first.count, 120)
    }

    func testEachLineKeepsWhoseSoundItIs() {
        var history = SpectrumHistory()
        history.append([frame(0)], isTransmit: false, elapsed: 0.016)
        history.append([frame(1), frame(2)], isTransmit: true, elapsed: 0.032)
        history.append([frame(3)], isTransmit: false, elapsed: 0.016)
        XCTAssertEqual(history.ridges.map(\.isTransmit), [false, true, true, false])
    }

    // MARK: - The live line

    func testLiveIsTheNewestFrame() {
        var history = SpectrumHistory()
        XCTAssertNil(history.live)
        history.append([frame(1), frame(2)], isTransmit: false, elapsed: 0.033)
        XCTAssertEqual(history.live, history.ridges.last)
        XCTAssertEqual(history.live?.bins, frame(2))
        history.append([frame(3)], isTransmit: true, elapsed: 0.033)
        XCTAssertEqual(history.live, history.ridges.last)
        XCTAssertEqual(history.live?.isTransmit, true)
        history.append([], isTransmit: false, elapsed: 0.033)
        XCTAssertEqual(history.live?.bins, frame(3), "one empty poll says nothing")
        XCTAssertEqual(history.live?.isTransmit, true)
    }

    /// Nothing new for a tenth of a second: the front line comes down at the
    /// decay's speed, and the lines behind keep what they have.
    func testTheFrontLineFadesWhenNothingComes() {
        for updates in [30, 60] {
            var history = SpectrumHistory()
            history.append([[-20, -110]], isTransmit: true, elapsed: 0)
            for _ in 0..<(updates / 10) {
                history.append([], isTransmit: false, elapsed: 1 / Double(updates), decay: 200)
            }
            XCTAssertEqual(history.live?.bins ?? [], [-20, -110])
            for _ in 0..<(updates / 5) {
                history.append([], isTransmit: false, elapsed: 1 / Double(updates), decay: 200)
            }
            XCTAssertEqual(history.live?.bins[0] ?? 0, -60, accuracy: 0.01, "\(updates)")
            XCTAssertEqual(history.live?.bins[1], -120)
            XCTAssertEqual(history.live?.isTransmit, true, "it is still the sound that ended")
            XCTAssertEqual(history.ridges.map(\.bins), [[-20, -110]])
            for _ in 0..<updates {
                history.append([], isTransmit: false, elapsed: 1 / Double(updates), decay: 200)
            }
            XCTAssertEqual(history.live?.bins, [], "and is gone")
            history.append([[-30, -30]], isTransmit: false, elapsed: 0.033)
            XCTAssertEqual(history.live?.bins, [-30, -30])
        }
    }

    func testValuesAreClampedToTheRange() {
        var history = SpectrumHistory()
        history.append([[-200, 5, .nan]], isTransmit: false, elapsed: 0)
        XCTAssertEqual(history.ridges.map(\.bins), [[-120, 0, -120]])
        XCTAssertEqual(history.live?.bins, [-120, 0, -120])
    }

    // MARK: - Nothing yet, and nothing left

    /// So that an idle graph is not drawn again and again.
    func testWaitingForTheFirstFrameChangesNothing() {
        var history = SpectrumHistory()
        for _ in 0..<10 { history.append([], isTransmit: false, elapsed: 0.033) }
        XCTAssertEqual(history, SpectrumHistory())
    }

    func testClearLeavesAFreshHistory() {
        var history = SpectrumHistory()
        for n in 0..<40 { history.append([frame(n)], isTransmit: true, elapsed: 0.016) }
        history.append([], isTransmit: true, elapsed: 0.05)
        history.clear()
        XCTAssertEqual(history, SpectrumHistory())
        history.append([frame(1)], isTransmit: false, elapsed: 0.016)
        XCTAssertEqual(history.ridges.map(\.id), [0])
    }
}
