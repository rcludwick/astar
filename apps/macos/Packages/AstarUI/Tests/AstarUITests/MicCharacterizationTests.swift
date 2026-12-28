// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

#if os(macOS)
    import AstarCore
    import AstarStation
    import XCTest

    @testable import AstarUI

    /// What the mic analyzer keeps of the sound it reads, fed through `poll()`
    /// from a fake station. Except where a test says so, no timer fires: each
    /// test takes the readings itself.
    @MainActor
    final class MicCharacterizationTests: XCTestCase {
        private let station = ShotStation()
        private let mic = MicCharacterization()
        private var session: CallSession!
        private var suite = ""

        private let notDelivering = [Float](repeating: -120, count: 256)
        private func flat(_ level: Float) -> [Float] { [Float](repeating: level, count: 256) }

        override func setUp() async throws {
            suite = "astar.mic.\(UUID().uuidString)"
            session = CallSession(
                station: station, hasCredentials: false,
                dmrPasswords: InMemoryDmrPasswordStore(),
                echolinkPasswords: InMemoryEchoLinkCredentialStore(),
                userDefaults: UserDefaults(suiteName: suite)!)
            mic.attach(session: session)
            mic.clock = { [weak self] in self?.time ?? 0 }
        }

        override func tearDown() async throws {
            mic.stop()
            session = nil
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }

        private var time = 1000.0

        private func poll(_ times: Int) {
            for _ in 0..<times {
                time += 1.0 / 30
                mic.poll()
            }
        }

        /// The engine makes a frame at each of `levels`, and then the
        /// microphone is read.
        private func hear(_ levels: Float...) {
            station.micFrames.all += levels.map(flat)
            station.micBins = flat(levels.last ?? -120)
            poll(1)
        }

        private var lines: [Float?] { mic.history.ridges.map(\.bins.first) }

        // MARK: - Timing

        /// The background line is the average of the last second, however
        /// often the microphone is read.
        func testTheBackgroundLineAveragesOneSecondAtEitherPace() throws {
            for updates in [30, 60] {
                mic.start(input: nil, pace: SpectrumPace(updatesPerSecond: updates))
                defer { mic.stop() }
                station.micBins = flat(-80)
                poll(2 * updates)
                XCTAssertEqual(try XCTUnwrap(mic.floorMedianDb), -80, accuracy: 0.01)
                station.micBins = flat(-60)
                poll(updates / 2)
                XCTAssertEqual(
                    try XCTUnwrap(mic.floorMedianDb), -70, accuracy: 0.01, "\(updates) a second")
                poll(updates / 2 - 1)
                XCTAssertLessThan(try XCTUnwrap(mic.floorMedianDb), -60.1)
                poll(1)
                XCTAssertEqual(
                    try XCTUnwrap(mic.floorMedianDb), -60, accuracy: 0.01, "\(updates) a second")
            }
        }

        /// The engine makes some 31 frames a second of a microphone. At either
        /// pace each becomes one line, a frame's time after the last.
        func testEveryFrameBecomesALineAtEitherPace() {
            for updates in [30, 60] {
                mic.start(input: nil, pace: SpectrumPace(updatesPerSecond: updates))
                defer { mic.stop() }
                poll(1)
                var made = 0
                for poll in 1...(2 * updates) {
                    let due = Int(Double(poll) / Double(updates) * 31.25)
                    station.micFrames.all += (made..<due).map { flat(Float($0) - 100) }
                    made = due
                    time += 1 / Double(updates)
                    mic.poll()
                }
                XCTAssertEqual(lines, (0..<62).map { Float($0) - 100 }, "\(updates) a second")
                let times = mic.history.ridges.map(\.time)
                for (before, after) in zip(times, times.dropFirst()) {
                    XCTAssertEqual(after - before, 0.032, accuracy: 0.017)
                }
                XCTAssertEqual((times.last! - times.first!) / 61, 0.032, accuracy: 0.0005)
            }
        }

        /// The stay-silent capture lasts a second and a half by the clock,
        /// whatever is read in the meantime.
        func testReadingsDoNotHurryAnalyze() async {
            XCTAssertEqual(MicCharacterization.captureSeconds, 1.5)
            station.characterization = ShotCatalog.micCharacterization
            mic.start(input: nil, pace: SpectrumPace(updatesPerSecond: 60))
            let start = ProcessInfo.processInfo.systemUptime
            mic.analyze()
            poll(1000)
            while mic.analyzing, ProcessInfo.processInfo.systemUptime - start < 20 {
                try? await Task.sleep(nanoseconds: 5_000_000)
            }
            XCTAssertTrue(mic.hasResult)
            XCTAssertGreaterThanOrEqual(ProcessInfo.processInfo.systemUptime - start, 1.5)
        }

        func testANewPaceStartsAfreshWithOneTimer() throws {
            mic.start(input: nil)
            let first = try XCTUnwrap(mic.timer)
            XCTAssertEqual(first.timeInterval, 1.0 / 30, accuracy: 1e-9)
            poll(1)
            hear(-70)
            XCTAssertEqual(lines, [-70])

            let faster = SpectrumPace(updatesPerSecond: 60, seconds: 6)
            mic.start(input: nil, pace: faster)
            XCTAssertFalse(first.isValid)
            let second = try XCTUnwrap(mic.timer)
            XCTAssertEqual(second.timeInterval, 1.0 / 60, accuracy: 1e-9)
            XCTAssertEqual(mic.history, SpectrumHistory(pace: faster, framesPerSecond: 31.25))
            poll(1)
            XCTAssertEqual(lines, [], "sound from before is not read again")

            mic.stop()
            XCTAssertFalse(second.isValid)
            XCTAssertNil(mic.timer)
        }

        // MARK: - What is kept

        /// Never as sent sound, even with the key down.
        func testReadingsBecomeReceivedRidges() {
            station.snapshot = CallSnapshot(
                status: .idle, ptt: true, remotePTT: false, txDB: -60, rxDB: -60, inputDB: -60,
                rttMS: nil)
            session.poll()
            XCTAssertTrue(session.ptt)
            poll(1)
            hear(-70, -71)
            XCTAssertEqual(lines, [-70, -71])
            XCTAssertEqual(mic.history.ridges.map(\.isTransmit), [false, false])
            XCTAssertEqual(mic.history.live?.isTransmit, false)
        }

        /// Until a microphone starts, its bins are all at the bottom. That is
        /// no sound to keep. Once it has started it is: a headset's mute
        /// switch may send exactly that, and the graph must not stand still.
        func testOnlySilenceFromAStartedMicrophoneIsKept() {
            poll(1)
            hear(-120, -120)
            station.micBins = []
            poll(6)
            XCTAssertEqual(lines, [])
            XCTAssertNil(mic.history.live)

            hear(-120, -70)
            hear(-120)
            XCTAssertEqual(lines, [-70, -120])
        }

        /// The picker changes `selectedInput` first and calls `start` after.
        func testAnotherMicrophoneStartsAfresh() {
            mic.start(input: "Desk")
            poll(1)
            hear(-70)
            XCTAssertNotNil(mic.floorMedianDb)
            // The last sound of the old one, which no poll has read yet.
            station.micFrames.all.append(flat(-60))
            mic.selectedInput = "Headset"
            mic.start(input: "Headset")
            XCTAssertNil(mic.history.live)
            XCTAssertNil(mic.floorMedianDb)
            poll(1)
            hear(-50)
            XCTAssertEqual(lines, [-50])
        }

        /// Analyze starts the same microphone again.
        func testAnalyzeKeepsTheGraphAndThePace() {
            let pace = SpectrumPace(updatesPerSecond: 60, seconds: 6)
            mic.start(input: "Desk", pace: pace)
            poll(1)
            hear(-70, -71)
            let before = mic.history
            XCTAssertEqual(before.ridges.count, 2)
            mic.analyze()
            XCTAssertEqual(mic.history, before)
            XCTAssertEqual(mic.timer?.timeInterval ?? 0, 1.0 / 60, accuracy: 1e-9)
        }

        func testStopClears() {
            mic.start(input: nil)
            poll(1)
            hear(-70)
            mic.stop()
            XCTAssertEqual(mic.history, SpectrumHistory(framesPerSecond: 31.25))
        }

        /// Ridges from another band would sit over the wrong marks.
        func testAChangeOfBandForgetsTheRidges() {
            poll(1)
            hear(-70)
            station.micTopHz = 7900
            station.micFramesPerSecond = 62.5
            hear(-60)
            XCTAssertEqual(mic.spectrumTopHz, 7900)
            XCTAssertEqual(lines, [-60])
            XCTAssertEqual(mic.history.framesPerSecond, 62.5)
        }

        // MARK: - A call has the microphone

        private func call(_ status: IaxStatus) {
            station.snapshot = CallSnapshot(
                status: status, ptt: false, remotePTT: false, txDB: -60, rxDB: -60,
                inputDB: -60, rttMS: nil)
            station.callHasMicrophone = status == .dialing || status == .answered
            session.poll()
        }

        func testDuringACallItWaitsAndThenStartsOnceByItself() {
            call(.answered)
            mic.start(input: "Desk")
            XCTAssertTrue(mic.waitsForCall)
            XCTAssertNil(mic.openError)
            poll(3)
            XCTAssertEqual(mic.spectrum, [])
            mic.analyze()
            XCTAssertFalse(mic.analyzing, "there is no sound to measure")
            XCTAssertEqual(station.monitorInputs, ["Desk"])

            call(.hangup)
            XCTAssertFalse(mic.waitsForCall)
            XCTAssertEqual(station.monitorInputs, ["Desk", "Desk"])
            poll(1)
            hear(-70)
            XCTAssertEqual(lines, [-70])
            session.poll()
            XCTAssertEqual(station.monitorInputs.count, 2)
        }

        func testClosingThePaneDuringACallLeavesNoHold() throws {
            call(.answered)
            mic.start(input: "Desk")
            mic.stop()
            XCTAssertEqual(station.monitorStops, 1)
            call(.hangup)
            XCTAssertEqual(station.monitorInputs, ["Desk"], "nothing opens after the call")
            // The next hold is the first one again, so it opens and closes.
            try session.monitorRetain(input: "Desk")
            try session.monitorRelease()
            XCTAssertEqual(station.monitorInputs, ["Desk", "Desk"])
            XCTAssertEqual(station.monitorStops, 2)
        }

        func testAMicrophoneThatDoesNotOpenSaysSo() {
            struct Unplugged: Error {}
            station.monitorError = Unplugged()
            mic.start(input: "Desk")
            XCTAssertNotNil(mic.openError)
            XCTAssertFalse(mic.waitsForCall)
            station.monitorError = nil
            mic.start(input: "Headset")
            XCTAssertNil(mic.openError)
        }

        /// The timer hands each tick to the main actor. Ticks still waiting
        /// there when the pane closes must not bring the sound back.
        func testATickQueuedBeforeStopDoesNothing() async {
            mic.start(input: nil)
            RunLoop.current.run(until: Date().addingTimeInterval(0.3))
            mic.stop()
            try? await Task.sleep(nanoseconds: 50_000_000)
            XCTAssertTrue(mic.spectrum.isEmpty)
            XCTAssertNil(mic.history.live)
        }
    }
#endif
