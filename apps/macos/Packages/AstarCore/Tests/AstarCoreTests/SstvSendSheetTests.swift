// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import AstarStation
import XCTest

@testable import AstarCore

/// The Send Picture sheet's model over a real `CallSession` and a
/// `FakeStation`. The picture queue is stepped by hand, so a test decides
/// when a load, a prepare or a send happens, and in what order they finish.
@MainActor
final class SstvSendSheetTests: XCTestCase {
    private var queued: [() -> Void] = []
    private var fake: FakeStation!
    private var store: MemorySstvSettingsStore!
    private var session: CallSession!

    private let robot36 = PictureMode(
        index: 0, name: "Robot 36", width: 320, height: 240, seconds: 42)
    private let scottie2 = PictureMode(
        index: 2, name: "Scottie 2", width: 320, height: 256, seconds: 77.1)
    private let pd120 = PictureMode(
        index: 6, name: "PD120", width: 640, height: 496, seconds: 120)
    private let pd180 = PictureMode(
        index: 7, name: "PD180", width: 640, height: 496, seconds: 193)

    override func setUp() async throws {
        queued = []
        fake = FakeStation()
        fake.pictureModesValue = PictureModes(
            defaultIndex: 2, leadSecs: 4, modes: [robot36, scottie2, pd120, pd180])
        store = MemorySstvSettingsStore()
        store.settings.sendShown = true
        session = makeSession()
    }

    override func tearDown() async throws {
        session = nil
        fake = nil
        store = nil
        queued = []
    }

    /// On an answered AllStar call, with Send Picture shown.
    private func makeSession() -> CallSession {
        let suite = "astar.tests.sstvsheet.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let session = CallSession(
            station: fake, hasCredentials: true, audioStore: MemoryAudioStore(),
            directoryStore: MemoryNodeDirectoryStore(), userDefaults: defaults,
            recordingStore: MemoryRecordingSettingsStore(), sstvStore: store,
            pictureSendingCompiled: true)
        session.runSstvWork = { $0() }
        session.runRecordingWork = { $0() }
        session.runPictureWork = { [unowned self] in self.queued.append($0) }
        session.scheduleSstvClock = { _, _ in {} }
        poll(.answered, session)
        return session
    }

    private func poll(
        _ status: IaxStatus, sources: StationPTTSourceSet = [], _ session: CallSession? = nil
    ) {
        var snapshot = CallSnapshot(
            status: status, ptt: !sources.isEmpty, remotePTT: false, txDB: -60, rxDB: -60,
            rttMS: nil)
        snapshot.pttSources = sources
        fake.snapshotToReturn = snapshot
        (session ?? self.session).poll()
    }

    /// Run one waiting piece of work, the oldest unless told otherwise.
    private func step(_ index: Int = 0) { queued.remove(at: index)() }

    /// Run everything waiting, and what that leads to.
    private func runQueued() { while !queued.isEmpty { step() } }

    private func png(_ width: Int = 4, _ height: Int = 2) throws -> Data {
        try TestImage.encoded(width: width, height: height) { _, _ in TestImage.red }
    }

    /// A sheet with beach.jpg chosen and its preview up.
    private func readySheet() throws -> SstvSendSheet {
        let sheet = SstvSendSheet(session: session)
        sheet.choose(data: try png(), name: "beach.jpg")
        runQueued()
        XCTAssertTrue(sheet.canSend)
        return sheet
    }

    private func refuse(_ reason: PictureRefusal) {
        fake.sendPictureError = StationError(
            code: StationError.pictureRefusedCode, text: "picture not sent")
        fake.pictureStateValue = PictureSendState(
            phase: .idle, pending: false, allowed: true, refused: reason)
    }

    // MARK: - Test card

    func testUseTestImageLoadsCardAtModeSize() {
        let sheet = SstvSendSheet(session: session)
        sheet.useTestImage()
        runQueued()
        let mode = sheet.mode!
        XCTAssertEqual(sheet.image?.name, "Test card")
        XCTAssertEqual(sheet.image?.width, mode.width)
        XCTAssertEqual(sheet.image?.height, mode.height)
        XCTAssertTrue(sheet.showsTestCard)
    }

    func testModeChangeRedrawsTestCard() {
        let sheet = SstvSendSheet(session: session)
        sheet.mode = robot36
        sheet.useTestImage()
        runQueued()
        XCTAssertEqual(sheet.image?.height, 240)
        sheet.mode = pd120
        runQueued()
        XCTAssertEqual(sheet.image?.width, 640)
        XCTAssertEqual(sheet.image?.height, 496)
        XCTAssertTrue(sheet.showsTestCard)
    }

    func testChosenImageReplacesTestCard() throws {
        let sheet = SstvSendSheet(session: session)
        sheet.useTestImage()
        runQueued()
        sheet.choose(data: try png(), name: "beach.jpg")
        runQueued()
        XCTAssertFalse(sheet.showsTestCard)
        sheet.mode = pd120
        runQueued()
        XCTAssertEqual(sheet.image?.name, "beach.jpg")
    }

    func testUseTestImageIgnoredWhileSending() throws {
        let sheet = try readySheet()
        sheet.send {}
        XCTAssertTrue(sheet.isSending)
        let before = sheet.image
        sheet.useTestImage()
        XCTAssertEqual(sheet.image, before)
        XCTAssertFalse(sheet.showsTestCard)
    }

    func testARefusedSendRedrawsTheCardForAModeChangedMeanwhile() {
        let sheet = SstvSendSheet(session: session)
        sheet.mode = robot36
        sheet.useTestImage()
        runQueued()
        XCTAssertTrue(sheet.canSend)
        refuse(.onAir)
        sheet.send { XCTFail("refused") }
        sheet.mode = pd120
        runQueued()
        XCTAssertFalse(sheet.isSending)
        XCTAssertTrue(sheet.showsTestCard)
        XCTAssertEqual(sheet.image?.width, 640)
        XCTAssertEqual(sheet.image?.height, 496)
    }

    func testCardCarriesOperatorCallsign() {
        session.operatorCallsign = "AJ7XX"
        let sheet = SstvSendSheet(session: session)
        sheet.useTestImage()
        runQueued()
        let mode = sheet.mode!
        XCTAssertEqual(
            sheet.image,
            SstvTestCard.draw(
                width: mode.width, height: mode.height, modeName: mode.name, callsign: "AJ7XX"))
    }

    // MARK: - Mode and framing

    func testStartsAtTheRememberedModeAndFill() {
        store.settings.sendMode = "PD120"
        session = makeSession()
        let sheet = SstvSendSheet(session: session)
        XCTAssertEqual(sheet.modes, [robot36, scottie2, pd120, pd180])
        XCTAssertEqual(sheet.mode, pd120)
        XCTAssertEqual(sheet.framing, .fill)
        XCTAssertNil(sheet.image)
        XCTAssertNil(sheet.preview)
        XCTAssertFalse(sheet.isPreparing)
        XCTAssertFalse(sheet.isSending)
        XCTAssertNil(sheet.problem)
        XCTAssertFalse(sheet.canSend)
    }

    func testAModeThatIsNotListedStartsAtTheEnginesDefault() {
        store.settings.sendMode = "Scottie 9"
        session = makeSession()
        XCTAssertEqual(SstvSendSheet(session: session).mode, scottie2)
        XCTAssertEqual(store.settings.sendMode, "Scottie 9", "only the person changes it")
    }

    func testChangingTheModeSavesItsName() {
        let sheet = SstvSendSheet(session: session)
        sheet.mode = robot36
        XCTAssertEqual(store.settings.sendMode, "Robot 36")
        XCTAssertEqual(SstvSendSheet(session: session).mode, robot36)
        XCTAssertEqual(queued.count, 0, "with no image there is nothing to prepare")
    }

    // MARK: - Preparing

    func testChoosingAnImagePreparesItOnThePictureQueue() throws {
        let sheet = SstvSendSheet(session: session)
        sheet.choose(data: try png(), name: "beach.jpg")
        XCTAssertTrue(sheet.isPreparing)
        XCTAssertNil(sheet.image, "nothing is read on the main thread")
        step()
        XCTAssertEqual(sheet.image?.name, "beach.jpg")
        XCTAssertEqual(fake.pictureLog, [], "nothing reaches the station before the queue runs")
        XCTAssertTrue(sheet.isPreparing)
        step()
        XCTAssertFalse(sheet.isPreparing)
        XCTAssertEqual(
            fake.picturePrepares,
            [
                .init(
                    rgba: Data((0..<8).flatMap { _ in TestImage.red }), width: 4, height: 2,
                    mode: "Scottie 2", framing: .fill)
            ])
        XCTAssertEqual(sheet.preview?.width, 320)
        XCTAssertEqual(sheet.preview?.height, 256)
        XCTAssertTrue(sheet.canSend)
        XCTAssertEqual(sheet.previewLabel, "beach.jpg, Scottie 2, 320 by 256")
        XCTAssertEqual(
            sheet.durationText, "Takes 1 min 18 s. Your transmitter is keyed the whole time.")
        XCTAssertEqual(sheet.warnings, [])
    }

    /// One corner of the fake's picture is coloured. Swapped channels, a wrong
    /// row length or an upside-down picture would each move or change it.
    func testThePreviewShowsThePreparedPixels() throws {
        let preview = try XCTUnwrap(try readySheet().preview)
        let (width, height) = (preview.width, preview.height)
        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        try rgba.withUnsafeMutableBytes { bytes in
            let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
            let context = try XCTUnwrap(
                CGContext(
                    data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8,
                    bytesPerRow: width * 4, space: space,
                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
            context.draw(preview, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        func pixel(_ x: Int, _ y: Int) -> [UInt8] {
            let at = (y * width + x) * 4
            return Array(rgba[at..<(at + 3)])
        }
        let grey: [UInt8] = [0x80, 0x80, 0x80]
        XCTAssertEqual(pixel(width - 1, height - 1), FakeStation.preparedCorner)
        XCTAssertEqual(pixel(width - 2, height - 1), grey)
        XCTAssertEqual(pixel(0, height - 1), grey)
        XCTAssertEqual(pixel(width - 1, 0), grey)
        XCTAssertEqual(pixel(0, 0), grey)
    }

    func testChoosingAFileNamesItAfterTheFile() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("astar-\(UUID().uuidString).png")
        try png().write(to: url)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        let sheet = SstvSendSheet(session: session)
        sheet.choose(url: url)
        runQueued()
        XCTAssertEqual(sheet.image?.name, url.lastPathComponent)
        XCTAssertTrue(sheet.canSend)
    }

    func testChangingTheModeOrFramingPreparesAgain() throws {
        let sheet = try readySheet()
        sheet.framing = .fit
        XCTAssertFalse(sheet.canSend)
        runQueued()
        XCTAssertTrue(sheet.canSend)
        sheet.mode = robot36
        XCTAssertFalse(sheet.canSend)
        runQueued()
        XCTAssertTrue(sheet.canSend)
        XCTAssertEqual(
            fake.picturePrepares.map { "\($0.mode) \($0.framing)" },
            ["Scottie 2 fill", "Scottie 2 fit", "Robot 36 fit"])
        XCTAssertEqual(sheet.preview?.height, 240)

        sheet.mode = robot36
        sheet.framing = .fit
        XCTAssertEqual(queued.count, 0, "nothing changed")
    }

    /// The image is still loading when the mode changes. It is prepared once,
    /// in the mode now chosen.
    func testAModeChangedWhileLoadingIsTheOnePrepared() throws {
        let sheet = SstvSendSheet(session: session)
        sheet.choose(data: try png(), name: "beach.jpg")
        sheet.mode = robot36
        runQueued()
        XCTAssertEqual(fake.picturePrepares.map(\.mode), ["Robot 36"])
        XCTAssertTrue(sheet.canSend)
    }

    func testSendWaitsForThePreviewThatMatches() throws {
        let sheet = try readySheet()
        let first = sheet.preview

        // Two changes: the prepare for the first is out of date.
        sheet.mode = robot36
        sheet.mode = pd120
        XCTAssertEqual(queued.count, 2)
        XCTAssertFalse(sheet.canSend)
        sheet.send { XCTFail("nothing was sent") }
        XCTAssertEqual(queued.count, 2, "Send does nothing until the preview matches")

        // The engine says the first was overtaken.
        fake.preparePictureError = StationError(
            code: StationError.pictureSupersededCode, text: "replaced by a newer request")
        step()
        XCTAssertTrue(sheet.preview === first)
        XCTAssertNil(sheet.problem)
        XCTAssertTrue(sheet.isPreparing)
        XCTAssertFalse(sheet.canSend)

        fake.preparePictureError = nil
        step()
        XCTAssertEqual(sheet.preview?.height, 496)
        XCTAssertTrue(sheet.canSend)

        // An older prepare that finishes last, well or badly.
        for error in [nil, NullStationError.noEngine] {
            sheet.mode = robot36
            sheet.mode = scottie2
            step(1)
            let current = sheet.preview
            XCTAssertEqual(current?.height, 256)
            XCTAssertTrue(sheet.canSend)
            fake.preparePictureError = error
            step()
            XCTAssertTrue(sheet.preview === current)
            XCTAssertNil(sheet.problem)
            XCTAssertTrue(sheet.canSend)
            fake.preparePictureError = nil
        }
        XCTAssertFalse(fake.pictureLog.contains("send"))
    }

    func testAnOlderImageThatLoadsLateChangesNothing() throws {
        let sheet = SstvSendSheet(session: session)
        sheet.choose(data: try png(), name: "old.png")
        sheet.choose(data: try png(), name: "new.png")
        step(1)
        step()
        runQueued()
        XCTAssertEqual(sheet.image?.name, "new.png")
        XCTAssertEqual(fake.picturePrepares.count, 1)
        XCTAssertTrue(sheet.canSend)
    }

    // MARK: - A dropped image still on its way

    func testSendIsOffFromTheDropUntilItsImageIsPrepared() throws {
        let sheet = try readySheet()
        let request = try XCTUnwrap(sheet.expectImage())
        XCTAssertTrue(sheet.isPreparing)
        XCTAssertFalse(sheet.canSend, "the old picture is not the one just dropped")
        sheet.send { XCTFail("nothing was sent") }
        XCTAssertEqual(queued.count, 0)

        // Nothing to prepare yet, and the old image must not be prepared
        // again in its place.
        sheet.mode = robot36
        sheet.framing = .fit
        XCTAssertEqual(queued.count, 0)
        XCTAssertTrue(sheet.isPreparing)

        sheet.choose(data: try png(), name: "dropped.png", for: request)
        runQueued()
        XCTAssertEqual(sheet.image?.name, "dropped.png")
        XCTAssertEqual(fake.picturePrepares.last?.mode, "Robot 36")
        XCTAssertFalse(sheet.isPreparing)
        XCTAssertTrue(sheet.canSend)
    }

    func testADroppedFileArrives() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("astar-\(UUID().uuidString).png")
        try png().write(to: url)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        let sheet = SstvSendSheet(session: session)
        let request = try XCTUnwrap(sheet.expectImage())
        sheet.choose(url: url, for: request)
        runQueued()
        XCTAssertEqual(sheet.image?.name, url.lastPathComponent)
        XCTAssertTrue(sheet.canSend)
    }

    /// The other app failed, or had nothing to give: the view passes on `nil`.
    func testADropThatBringsNothingIsAProblemAndTheNextImageWorks() throws {
        let sheet = try readySheet()
        let request = try XCTUnwrap(sheet.expectImage())
        sheet.choose(data: nil, name: "the dropped image", for: request)
        runQueued()
        XCTAssertFalse(sheet.isPreparing)
        XCTAssertEqual(sheet.problem, "astar can’t read the dropped image as an image.")
        XCTAssertEqual(sheet.failures, 1)
        XCTAssertFalse(sheet.canSend)

        sheet.choose(data: try png(), name: "beach.jpg")
        runQueued()
        XCTAssertTrue(sheet.canSend)
    }

    /// A newer pick or drop does not wait for one that may never arrive, and
    /// the older one changes nothing if it does.
    func testANewerPickOrDropOvertakesADropStillOnItsWay() throws {
        let sheet = try readySheet()
        let first = try XCTUnwrap(sheet.expectImage())
        let second = try XCTUnwrap(sheet.expectImage())
        sheet.choose(data: nil, name: "first", for: first)
        XCTAssertEqual(queued.count, 0)
        XCTAssertTrue(sheet.isPreparing, "still waiting for the second")

        sheet.choose(data: try png(), name: "picked.png")
        runQueued()
        XCTAssertTrue(sheet.canSend, "the pick is ready, with the second drop still missing")
        sheet.choose(data: try png(), name: "second", for: second)
        XCTAssertEqual(queued.count, 0)
        XCTAssertEqual(sheet.image?.name, "picked.png")
        XCTAssertNil(sheet.problem)
        XCTAssertFalse(sheet.isPreparing)
        XCTAssertTrue(sheet.canSend)
    }

    func testClosingForgetsADropStillOnItsWay() throws {
        let sheet = try readySheet()
        let request = try XCTUnwrap(sheet.expectImage())
        sheet.close()
        XCTAssertFalse(sheet.isPreparing)
        runQueued()
        sheet.choose(data: try png(), name: "late.png", for: request)
        XCTAssertEqual(queued.count, 0)
        XCTAssertFalse(sheet.isPreparing)
        XCTAssertNil(sheet.expectImage(), "a closed sheet takes no drops")
    }

    /// The controls are off while a send is starting, and so are drops.
    func testNoDropsWhileASendIsStarting() throws {
        let sheet = try readySheet()
        refuse(.onAir)
        sheet.send { XCTFail("refused") }
        XCTAssertNil(sheet.expectImage())
        XCTAssertFalse(sheet.isPreparing)
        runQueued()
        XCTAssertTrue(sheet.canSend, "the refused picture is ready again")
        XCTAssertNotNil(sheet.expectImage())
    }

    // MARK: - Problems

    func testAFileThatIsNotAnImageIsAProblemUntilAGoodOne() throws {
        let sheet = try readySheet()
        sheet.choose(data: Data("hello".utf8), name: "notes.txt")
        runQueued()
        XCTAssertEqual(sheet.problem, "astar can’t read notes.txt as an image.")
        XCTAssertNil(sheet.preview)
        XCTAssertNil(sheet.image)
        XCTAssertFalse(sheet.isPreparing)
        XCTAssertFalse(sheet.canSend)

        sheet.choose(data: try png(), name: "beach.jpg")
        runQueued()
        XCTAssertNil(sheet.problem)
        XCTAssertTrue(sheet.canSend)
    }

    func testAFailedPrepareIsAProblemUntilAGoodOne() throws {
        let sheet = try readySheet()
        fake.preparePictureError = StationError(
            code: -26, text: "invalid argument", detail: "The image has no pixels.")
        sheet.framing = .fit
        runQueued()
        XCTAssertEqual(sheet.problem, "The picture could not be prepared. The image has no pixels.")
        XCTAssertNil(sheet.preview)
        XCTAssertFalse(sheet.isPreparing)
        XCTAssertFalse(sheet.canSend)

        fake.preparePictureError = nil
        sheet.choose(data: try png(), name: "beach.jpg")
        runQueued()
        XCTAssertNil(sheet.problem)
        XCTAssertTrue(sheet.canSend)
    }

    /// With no mode to fit the image to, the sheet says so rather than
    /// waiting for a preview that never comes.
    func testWithNoModesAnImageIsAProblem() throws {
        fake.pictureModesValue = PictureModes(defaultIndex: 0, leadSecs: 4, modes: [])
        let sheet = SstvSendSheet(session: session)
        XCTAssertNil(sheet.mode)
        XCTAssertNil(sheet.problem, "nobody has chosen an image yet")
        sheet.choose(data: try png(), name: "beach.jpg")
        runQueued()
        XCTAssertFalse(sheet.isPreparing)
        XCTAssertEqual(
            sheet.problem, "The picture could not be prepared. There is no mode to send it in.")
        XCTAssertFalse(sheet.canSend)
        XCTAssertEqual(fake.pictureLog, [])
    }

    func testAModeClearedWhileLoadingOrPreparingIsAProblemUntilOneIsPicked() throws {
        let sheet = SstvSendSheet(session: session)
        let noMode = "The picture could not be prepared. There is no mode to send it in."
        sheet.choose(data: try png(), name: "beach.jpg")
        sheet.mode = nil
        runQueued()
        XCTAssertFalse(sheet.isPreparing)
        XCTAssertEqual(sheet.problem, noMode)

        sheet.mode = robot36
        sheet.mode = nil
        runQueued()
        XCTAssertFalse(sheet.isPreparing)
        XCTAssertNil(sheet.preview, "the prepare for the mode before is out of date")
        XCTAssertEqual(sheet.problem, noMode)

        sheet.mode = robot36
        runQueued()
        XCTAssertNil(sheet.problem)
        XCTAssertTrue(sheet.canSend)
    }

    /// The view speaks these, and only these: the announcement feed already
    /// speaks a refused send. A count, so the same failure twice is two.
    func testFailuresCountLoadsAndPreparesButNotRefusals() throws {
        let sheet = try readySheet()
        XCTAssertEqual(sheet.failures, 0)
        for count in 1...2 {
            sheet.choose(data: Data("hello".utf8), name: "notes.txt")
            runQueued()
            XCTAssertEqual(sheet.failures, count)
        }
        sheet.choose(data: try png(), name: "beach.jpg")
        fake.preparePictureError = NullStationError.noEngine
        runQueued()
        XCTAssertEqual(sheet.failures, 3)
        fake.preparePictureError = nil
        sheet.framing = .fit
        runQueued()
        refuse(.onAir)
        sheet.send { XCTFail("refused") }
        runQueued()
        XCTAssertNotNil(sheet.problem)
        XCTAssertEqual(sheet.failures, 3)
    }

    // MARK: - Whether it can be sent

    func testAPictureAsLongAsTheTimeoutFitsAndALongerOneDoesNot() throws {
        session.setTxTimeoutSeconds(120)
        let sheet = try readySheet()
        sheet.mode = pd120
        runQueued()
        XCTAssertTrue(sheet.canSend, "exactly as long is allowed, as in the engine")
        XCTAssertEqual(sheet.warnings, [])

        sheet.mode = pd180
        runQueued()
        XCTAssertNotNil(sheet.preview)
        XCTAssertFalse(sheet.canSend)
        XCTAssertEqual(
            sheet.warnings,
            [
                "This is longer than your transmit time-out (2 min). "
                    + "Raise the time-out in Settings → Transmit, or pick a shorter mode."
            ])
        XCTAssertEqual(session.txTimeoutSeconds, 120, "the sheet never changes the time-out")

        session.setTxTimeoutSeconds(240)
        XCTAssertTrue(sheet.canSend)
        XCTAssertEqual(sheet.warnings, [])
    }

    func testWarningsFollowTheCall() async throws {
        let sheet = try readySheet()
        var seen: [[String]] = []
        let token = watch {
            sheet.warnings
        } onChange: {
            seen.append($0)
        }
        func settle() async { for _ in 0..<20 { await Task.yield() } }

        session.setActiveCallNetwork(.echolink)
        XCTAssertTrue(sheet.canSend)
        await settle()
        session.setActiveCallNetwork(.m17)
        XCTAssertFalse(sheet.canSend)
        await settle()
        session.setActiveCallNetwork(.allstar)
        await settle()
        poll(.answered, sources: .manual)
        XCTAssertFalse(sheet.canSend)
        await settle()
        poll(.idle)
        XCTAssertFalse(sheet.canSend)
        await settle()
        XCTAssertEqual(
            seen,
            [
                [], ["EchoLink’s voice codec softens pictures."], ["M17 can’t carry a picture"], [],
                ["Not while transmitting"], ["The call has ended."],
            ])
        withExtendedLifetime(token) {}
    }

    func testSeveralWarningsShowTogetherInOrder() throws {
        session.setTxTimeoutSeconds(120)
        let sheet = try readySheet()
        sheet.mode = pd180
        session.setActiveCallNetwork(.echolink)
        poll(.answered, sources: .manual)
        XCTAssertEqual(
            sheet.warnings,
            [
                SstvSendText.tooLong(timeoutSeconds: 120), SstvSendText.echolinkNote,
                SstvSendText.onAir,
            ])
    }

    func testTurningTheSwitchOffWithTheSheetOpenSaysSo() throws {
        let sheet = try readySheet()
        session.sstvSettings.sendShown = false
        XCTAssertFalse(sheet.canSend)
        XCTAssertEqual(sheet.warnings, ["Sending pictures is turned off in Settings → SSTV."])
    }

    // MARK: - Sending

    func testOnlySendSends() throws {
        let sheet = try readySheet()
        sheet.mode = robot36
        sheet.framing = .fit
        sheet.choose(data: try png(8, 8), name: "other.png")
        runQueued()
        sheet.close()
        runQueued()
        XCTAssertEqual(Set(fake.pictureLog), ["prepare", "discard"])
        XCTAssertNil(session.sstvOutgoing)
    }

    func testSendReportsStartedOnceTheEngineHasThePicture() throws {
        let sheet = try readySheet()
        var started = 0
        sheet.send { started += 1 }
        XCTAssertTrue(sheet.isSending)
        XCTAssertFalse(sheet.canSend)
        XCTAssertEqual(sheet.warnings, [], "its own picture is not a reason it can't be sent")
        XCTAssertEqual(session.sstvOutgoing?.mode, "Scottie 2")
        sheet.send { XCTFail("a second press") }
        XCTAssertEqual(started, 0)
        XCTAssertEqual(queued.count, 1)

        step()
        XCTAssertEqual(started, 1)
        XCTAssertFalse(sheet.isSending)
        XCTAssertFalse(sheet.canSend, "the engine has used the picture up")
        XCTAssertNil(sheet.problem)
        XCTAssertEqual(
            sheet.warnings, [], "a sheet on its way out doesn't complain about its own picture")
        XCTAssertEqual(fake.pictureLog, ["prepare", "send"])
    }

    /// Stopped from the call card before the engine had it. Nothing was
    /// refused, so the sheet closes and the card says "Stopped".
    func testASendStoppedBeforeItStartedIsNotAProblem() throws {
        let sheet = try readySheet()
        var started = 0
        sheet.send { started += 1 }
        session.stopPicture()
        step()
        XCTAssertEqual(started, 1)
        XCTAssertNil(sheet.problem)
        XCTAssertFalse(sheet.canSend, "the picture was dropped with the send")
        XCTAssertFalse(fake.pictureLog.contains("send"))
        XCTAssertNil(session.lastPictureRefusal)
    }

    func testARefusalIsShownAndThePicturePreparedAgain() throws {
        let sheet = try readySheet()
        refuse(.onAir)
        sheet.send { XCTFail("refused") }
        step()
        XCTAssertEqual(sheet.problem, "Not while transmitting")
        XCTAssertEqual(session.lastPictureRefusal?.reason, "Not while transmitting", "spoken")
        XCTAssertFalse(sheet.isSending)
        XCTAssertNotNil(sheet.preview)
        XCTAssertFalse(sheet.canSend, "the engine dropped the picture")

        runQueued()
        XCTAssertEqual(fake.pictureLog, ["prepare", "send", "prepare"])
        XCTAssertTrue(sheet.canSend)
        XCTAssertEqual(
            sheet.problem, "Not while transmitting", "preparing again doesn't hide the reason")

        fake.sendPictureError = nil
        var started = 0
        sheet.send { started += 1 }
        XCTAssertNil(sheet.problem, "a new press starts clean")
        step()
        XCTAssertEqual(started, 1)
    }

    /// The mode changed while the refused send was on its way: what is
    /// prepared again is what the sheet now shows.
    func testARefusalPreparesWhatTheSheetNowShows() throws {
        let sheet = try readySheet()
        refuse(.onAir)
        sheet.send { XCTFail("refused") }
        sheet.mode = robot36
        runQueued()
        XCTAssertEqual(fake.picturePrepares.last?.mode, "Robot 36")
        XCTAssertEqual(sheet.preview?.height, 240)
        XCTAssertEqual(sheet.problem, "Not while transmitting")
        XCTAssertTrue(sheet.canSend)
    }

    /// An image was chosen while the send was on its way. The load's own
    /// prepare must not take the refusal away unread; a later change does.
    func testARefusalStaysUpWhileAnImageChosenBeforeItLoads() throws {
        let sheet = try readySheet()
        refuse(.onAir)
        sheet.send { XCTFail("refused") }
        sheet.choose(data: try png(), name: "other.png")
        step()
        XCTAssertEqual(sheet.problem, "Not while transmitting")
        runQueued()
        XCTAssertEqual(sheet.image?.name, "other.png")
        XCTAssertTrue(sheet.canSend)
        XCTAssertEqual(sheet.problem, "Not while transmitting")

        sheet.framing = .fit
        runQueued()
        XCTAssertNil(sheet.problem, "the person has moved on")
    }

    // MARK: - Closing

    func testCloseDiscardsThePictureOnce() throws {
        let sheet = try readySheet()
        sheet.close()
        XCTAssertFalse(sheet.canSend)
        XCTAssertEqual(fake.pictureLog, ["prepare"], "the discard waits its turn on the queue")
        sheet.close()
        runQueued()
        // A second discard could drop the picture of a sheet opened since.
        XCTAssertEqual(fake.pictureLog, ["prepare", "discard"])
    }

    /// Cancel straight after Send, before the engine has the picture: the
    /// person has changed their mind, so nothing goes out.
    func testCancelStopsThisSheetsSendIfItIsStillStarting() throws {
        let sheet = try readySheet()
        sheet.send { XCTFail("the sheet is already closed") }
        sheet.cancel()
        runQueued()
        XCTAssertFalse(fake.pictureLog.contains("send"))
        XCTAssertFalse(fake.pictureOnAir)
        XCTAssertEqual(session.sstvOutgoing?.inProgress, false)
        XCTAssertEqual(fake.pictureLog.last, "discard")
    }

    /// Cancel after the engine took the picture but before the main thread
    /// has heard so: the picture is on the air, and must come off it.
    func testCancelStopsAPictureTheEngineHasJustTaken() async throws {
        let sheet = try readySheet()
        sheet.send { XCTFail("the sheet is already closed") }
        // Off the main thread, as in the app, so the answer waits for the
        // main thread, which this test is holding.
        let work = queued.removeFirst()
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            work()
            done.signal()
        }
        waitOnThisThread(done)
        XCTAssertTrue(fake.pictureOnAir)
        XCTAssertTrue(sheet.isSending, "the answer has not arrived")

        sheet.cancel()
        XCTAssertFalse(fake.pictureOnAir)
        XCTAssertEqual(fake.pictureLog, ["prepare", "send", "cancel"])
        XCTAssertEqual(session.sstvOutgoing?.inProgress, false)

        // The late answer brings nothing back.
        await withCheckedContinuation { next in DispatchQueue.main.async { next.resume() } }
        runQueued()
        XCTAssertFalse(sheet.isSending)
        XCTAssertFalse(fake.pictureOnAir)
        XCTAssertEqual(session.sstvOutgoing?.inProgress, false)
        XCTAssertEqual(fake.pictureLog, ["prepare", "send", "cancel", "discard"])
    }

    /// Holds the main thread until `done`. Not async, so that it may.
    private func waitOnThisThread(_ done: DispatchSemaphore) {
        XCTAssertEqual(done.wait(timeout: .now() + 10), .success)
    }

    /// A sheet that has sent nothing has nothing to stop.
    func testCancelOtherwiseOnlyCloses() throws {
        let sheet = try readySheet()
        sheet.cancel()
        sheet.cancel()
        runQueued()
        XCTAssertEqual(fake.pictureLog, ["prepare", "discard"])
        XCTAssertNil(session.sstvOutgoing)

        let sent = try readySheet()
        sent.send {}
        runQueued()
        sent.cancel()
        XCTAssertEqual(session.sstvOutgoing?.inProgress, true, "the card's Stop is for that")
    }

    func testCloseDoesNotStopAPictureGoingOut() throws {
        let sheet = try readySheet()
        sheet.send { [unowned sheet] in sheet.close() }
        runQueued()
        XCTAssertEqual(fake.pictureLog, ["prepare", "send", "discard"])
        XCTAssertTrue(fake.pictureOnAir)
        XCTAssertEqual(session.sstvOutgoing?.inProgress, true)
    }

    func testAfterCloseALatePrepareOrLoadChangesNothing() throws {
        let sheet = try readySheet()
        let preview = sheet.preview
        sheet.mode = robot36
        sheet.close()
        runQueued()
        XCTAssertTrue(sheet.preview === preview)
        XCTAssertFalse(sheet.canSend)
        XCTAssertEqual(fake.pictureLog.last, "discard", "nothing is left in the engine")

        let loading = SstvSendSheet(session: session)
        loading.choose(data: try png(), name: "beach.jpg")
        loading.close()
        runQueued()
        XCTAssertNil(loading.image)
        XCTAssertEqual(fake.pictureLog.last, "discard")

        loading.choose(data: try png(), name: "beach.jpg")
        loading.framing = .fit
        XCTAssertEqual(queued.count, 0, "a closed sheet prepares nothing")
    }

    /// Closed while the send was on its way, then refused: preparing again
    /// would put a picture in the engine that no sheet shows.
    func testARefusalAfterClosePreparesNothing() throws {
        let sheet = try readySheet()
        refuse(.onAir)
        sheet.send { XCTFail("refused") }
        sheet.close()
        runQueued()
        XCTAssertEqual(fake.pictureLog, ["prepare", "send", "discard"])
        XCTAssertEqual(session.lastPictureRefusal?.reason, "Not while transmitting")
    }

    // MARK: - The real queue

    func testPreparesOnTheRealPictureQueue() async throws {
        session.runPictureWork = CallSession.backgroundPictureWork()
        let sheet = SstvSendSheet(session: session)
        let ready = expectation(description: "the preview lands")
        let token = watch {
            sheet.canSend
        } onChange: {
            if $0 { ready.fulfill() }
        }
        sheet.choose(data: try png(), name: "beach.jpg")
        await fulfillment(of: [ready], timeout: 10)
        XCTAssertEqual(sheet.preview?.width, 320)
        withExtendedLifetime(token) {}
    }
}
