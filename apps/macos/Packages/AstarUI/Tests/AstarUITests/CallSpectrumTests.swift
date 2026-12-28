// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

#if os(macOS)
    import AstarCore
    import AstarStation
    import XCTest

    @testable import AstarUI

    /// The spectrum history the 3D view draws, fed through `poll()` from a
    /// fake station. No timer runs: each test takes the readings itself, on a
    /// clock of its own.
    @MainActor
    final class CallSpectrumTests: XCTestCase {
        private let station = ShotStation()
        private let spectrum = CallSpectrum()
        private var session: CallSession!
        private var suite = ""
        private var time = 1000.0

        override func setUp() async throws {
            suite = "astar.spectrum.\(UUID().uuidString)"
            session = CallSession(
                station: station, hasCredentials: false,
                dmrPasswords: InMemoryDmrPasswordStore(),
                echolinkPasswords: InMemoryEchoLinkCredentialStore(),
                userDefaults: UserDefaults(suiteName: suite)!)
            spectrum.attach(session: session)
            spectrum.clock = { [weak self] in self?.time ?? 0 }
        }

        override func tearDown() async throws {
            spectrum.stop()
            session = nil
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }

        private func key(_ on: Bool) {
            station.snapshot = CallSnapshot(
                status: .idle, ptt: on, remotePTT: false, txDB: -60, rxDB: -60, inputDB: -60,
                rttMS: nil)
            session.poll()
            XCTAssertEqual(session.ptt, on)
        }

        /// Start without the timer, so that a test's own polls are the only
        /// ones.
        private func start(_ pace: SpectrumPace = SpectrumPace()) {
            spectrum.start(pace: pace)
            spectrum.timer?.fireDate = .distantFuture
            spectrum.poll()
        }

        private func flat(_ level: Float) -> [Float] { [Float](repeating: level, count: 256) }

        /// A poll a thirtieth of a second after the last one.
        private func poll() {
            time += 1.0 / 30
            spectrum.poll()
        }

        /// The level of each line, and whether it was sent.
        private var lines: [String] {
            spectrum.history.ridges.map {
                "\($0.isTransmit ? "sent" : "received") \(Int($0.bins.first ?? 0))"
            }
        }

        /// A tenth of a second after unkeying, the sent trace has fallen by a
        /// tenth of the decay setting, however often it is read.
        func testTheFadeKeepsItsSpeedAtEitherPace() {
            let fall = Float(SpectrumDecayPref.current()) / 10
            for updates in [30, 60] {
                key(true)
                start(SpectrumPace(updatesPerSecond: updates))
                let loudest = spectrum.tx.max() ?? 0
                key(false)
                for _ in 0..<(updates / 10) { spectrum.poll() }
                XCTAssertEqual(
                    spectrum.tx.max() ?? -120, max(-120, loudest - fall), accuracy: 0.01,
                    "\(updates) a second")
            }
        }

        func testANewPaceStartsAfreshWithOneTimer() throws {
            start()
            let first = try XCTUnwrap(spectrum.timer)
            XCTAssertEqual(first.timeInterval, 1.0 / 30, accuracy: 1e-9)
            station.rxFrames.all += [flat(-40)]
            poll()
            XCTAssertEqual(spectrum.history.ridges.count, 1)

            let faster = SpectrumPace(updatesPerSecond: 60, seconds: 6)
            spectrum.start(pace: faster)
            XCTAssertFalse(first.isValid)
            let second = try XCTUnwrap(spectrum.timer)
            XCTAssertTrue(second.isValid)
            XCTAssertEqual(second.timeInterval, 1.0 / 60, accuracy: 1e-9)
            XCTAssertEqual(spectrum.history, SpectrumHistory(pace: faster))
            XCTAssertEqual(spectrum.history.seconds, 6)
            second.fireDate = .distantFuture
            poll()
            XCTAssertNil(spectrum.history.live, "sound from before is not read again")

            spectrum.stop()
            XCTAssertFalse(second.isValid)
            XCTAssertNil(spectrum.timer)
        }

        /// A tick the old timer had already queued must not put a reading in
        /// the new history.
        func testATickQueuedBeforeANewPaceDoesNothing() async {
            spectrum.start(pace: SpectrumPace())
            letTheTimerFire()
            spectrum.start(pace: SpectrumPace(seconds: 6))
            spectrum.timer?.fireDate = .distantFuture
            station.rxFrames.all += [flat(-40)]
            try? await Task.sleep(nanoseconds: 50_000_000)
            XCTAssertNil(spectrum.history.live)
            XCTAssertTrue(spectrum.rx.isEmpty)
        }

        // MARK: - A line for every frame

        /// However many of the engine's frames a poll finds, each becomes one
        /// line, in order, and none is read twice.
        func testEveryFrameBecomesALine() {
            start()
            var level: Float = -20
            for count in [2, 0, 3, 1, 2, 4] {
                for _ in 0..<count {
                    station.rxFrames.all.append(flat(level))
                    level -= 1
                }
                poll()
            }
            XCTAssertEqual(lines, (20...31).map { "received -\($0)" })
            XCTAssertEqual(spectrum.history.live?.bins.first, -31)
        }

        /// The lines move by the clock, not by the number of polls: those can
        /// be late.
        func testTheLinesMoveByTheClock() throws {
            start()
            station.rxFrames.all += [flat(-40)]
            poll()
            let heard = try XCTUnwrap(spectrum.history.ridges.first)
            let age = spectrum.history.age(of: heard)
            time += 0.7
            spectrum.poll()
            XCTAssertEqual(spectrum.history.age(of: heard), age + 0.7, accuracy: 1e-9)
        }

        /// The time from starting to the first poll, or from the last call,
        /// must not count.
        func testTheClockStartsWithTheGraph() {
            time += 500
            start()
            station.rxFrames.all += [flat(-40)]
            poll()
            XCTAssertLessThan(spectrum.history.now, 0.1)
        }

        /// The front line falls at the "Spectrum decay" when the sound stops
        /// coming.
        func testWithoutFramesTheFrontLineFades() throws {
            start()
            station.rxFrames.all += [flat(-20)]
            poll()
            for _ in 0..<5 { poll() }
            let quiet = 5.0 / 30 - 0.1
            XCTAssertEqual(
                try XCTUnwrap(spectrum.history.live?.bins.first),
                -20 - Float(SpectrumDecayPref.current() * quiet), accuracy: 0.01)
            XCTAssertEqual(lines, ["received -20"], "the line behind it does not")
        }

        func testTheSpacingIsTheEngines() {
            station.callFramesPerSecond = 31.25
            start()
            XCTAssertEqual(spectrum.history.framesPerSecond, 31.25)
            station.callFramesPerSecond = nil
            poll()
            XCTAssertEqual(spectrum.history.framesPerSecond, 31.25, "kept as a call ends")
        }

        // MARK: - Sent and received

        /// Keying: what was received until then still arrives, green, and
        /// from the next poll on what is sent.
        func testKeyingSwitchesTheSignalAndLosesNothing() {
            start()
            station.rxFrames.all += [flat(-30)]
            poll()
            // One more is received, then the key goes down.
            station.rxFrames.all += [flat(-31)]
            station.txFrames.all += [flat(-50)]
            key(true)
            poll()
            XCTAssertEqual(lines, ["received -30", "received -31"])
            station.rxFrames.all += [flat(-32)]
            station.txFrames.all += [flat(-51), flat(-52)]
            poll()
            XCTAssertEqual(lines, ["received -30", "received -31", "sent -51", "sent -52"])
            XCTAssertEqual(spectrum.history.live?.isTransmit, true)
        }

        /// The receive side runs on while the key is down. None of that may
        /// come out when it goes up.
        func testWhatIsReceivedWhileKeyedIsNeverDrawn() {
            key(true)
            start()
            station.txFrames.all += [flat(-50)]
            poll()
            for _ in 0..<20 {
                station.rxFrames.all += [flat(-30), flat(-30)]
                poll()
            }
            key(false)
            station.txFrames.all += [flat(-51)]
            poll()
            station.rxFrames.all += [flat(-35)]
            poll()
            XCTAssertEqual(lines, ["sent -50", "sent -51", "received -35"])
            XCTAssertFalse(spectrum.history.live?.isTransmit ?? true)
        }

        // MARK: - Starting and stopping

        func testStopClears() {
            start()
            station.rxFrames.all += [flat(-30)]
            poll()
            spectrum.stop()
            XCTAssertNil(spectrum.history.live)
            XCTAssertTrue(spectrum.history.ridges.isEmpty)
            XCTAssertEqual(spectrum.history.now, 0)
        }

        func testTheBandComesFromTheEngine() {
            XCTAssertNil(spectrum.topHz)
            spectrum.poll()
            XCTAssertEqual(spectrum.topHz, 7900)
            station.callTopHz = nil
            spectrum.poll()
            XCTAssertEqual(spectrum.topHz, 7900, "the marks stay put as a call ends")
            spectrum.stop()
            XCTAssertNil(spectrum.topHz)
            station.callTopHz = 3900
            spectrum.start(pace: SpectrumPace())
            XCTAssertEqual(spectrum.topHz, 3900, "known before the first reading")
        }

        /// Ridges from another band would sit over the wrong marks.
        func testAChangeOfBandForgetsTheRidges() {
            start()
            station.rxFrames.all += [flat(-30)]
            poll()
            station.callTopHz = 3900
            station.callFramesPerSecond = 31.25
            station.rxFrames.all += [flat(-40)]
            poll()
            XCTAssertEqual(spectrum.topHz, 3900)
            XCTAssertEqual(lines, ["received -40"])
            XCTAssertEqual(spectrum.history.framesPerSecond, 31.25)
        }

        /// The timer hands each tick to the main actor. Ticks still waiting
        /// there when the graph is folded must not read the engine again.
        func testATickQueuedBeforeStopDoesNothing() async {
            spectrum.start(pace: SpectrumPace())
            letTheTimerFire()
            spectrum.stop()
            try? await Task.sleep(nanoseconds: 50_000_000)
            XCTAssertNil(spectrum.history.live)
            XCTAssertTrue(spectrum.rx.isEmpty)
        }

        /// Turn the run loop long enough for several ticks. This test already
        /// runs on the main actor, so what the timer queues there waits.
        private func letTheTimerFire() {
            RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        }
    }
#endif
