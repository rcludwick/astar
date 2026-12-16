// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.
// StationPictureTests.swift — picture sending as Swift sees it.
//
// Offline and hardware-free: no test here makes a call, so nothing can key.
// The live tests read `Station.pictureSendingCompiled` and check whichever
// kind of build this is.

import CAstarStation
import XCTest

@testable import AstarStation

@available(macOS 13.0, iOS 16.0, *)
final class StationPictureTests: XCTestCase {

    private func decode(_ json: String) throws -> PictureSendState {
        try JSONDecoder().decode(PictureSendState.self, from: Data(json.utf8))
    }

    private func assertCode(
        _ code: Int32, _ message: String, file: StaticString = #filePath, line: UInt = #line,
        _ body: () throws -> Void
    ) {
        XCTAssertThrowsError(try body(), message, file: file, line: line) { error in
            guard let e = error as? StationError else {
                return XCTFail("expected StationError, got \(error)", file: file, line: line)
            }
            XCTAssertEqual(e.code, code, message, file: file, line: line)
        }
    }

    // MARK: Decoding

    func testIdleDecodes() throws {
        let s = try decode(#"{"state":"idle","pending":false,"allowed":false}"#)
        XCTAssertEqual(s, PictureSendState(phase: .idle, pending: false, allowed: false))
    }

    func testSendingDecodes() throws {
        let s = try decode(
            #"{"state":"sending","mode":"Scottie 2","sent_secs":32.1,"total_secs":77.1,"pending":false,"allowed":true}"#
        )
        XCTAssertEqual(
            s.phase, .sending(mode: "Scottie 2", sentSecs: 32.1, totalSecs: 77.1))
        XCTAssertTrue(s.allowed)
        XCTAssertNil(s.refused)
    }

    func testEndedDecodes() throws {
        let s = try decode(
            #"{"state":"ended","mode":"Scottie 2","end":"sent","pending":true,"allowed":true}"#)
        XCTAssertEqual(s.phase, .ended(mode: "Scottie 2", end: .sent))
        XCTAssertTrue(s.pending)
    }

    func testEveryEndWordDecodes() throws {
        let words: [(String, PictureEnd)] = [
            ("sent", .sent), ("cancelled", .cancelled), ("timed_out", .timedOut),
            ("call_ended", .callEnded),
        ]
        for (word, end) in words {
            let s = try decode(
                #"{"state":"ended","mode":"M","end":"\#(word)","pending":false,"allowed":true}"#)
            XCTAssertEqual(s.phase, .ended(mode: "M", end: end), word)
        }
    }

    func testEveryRefusalDecodes() throws {
        let base = #""state":"idle","pending":false,"allowed":true"#
        let cases: [(String, PictureRefusal)] = [
            (#""refused":"not_allowed""#, .notAllowed),
            (#""refused":"no_call""#, .noCall),
            (#""refused":"wrong_network","network":"M17""#, .wrongNetwork("M17")),
            (
                #""refused":"too_long","picture_secs":120.5,"timeout_secs":60.0"#,
                .tooLong(pictureSecs: 120.5, timeoutSecs: 60.0)
            ),
            (#""refused":"on_air""#, .onAir),
            (#""refused":"engine""#, .engine),
        ]
        for (extra, refusal) in cases {
            XCTAssertEqual(try decode("{\(base),\(extra)}").refused, refusal, extra)
        }
    }

    func testUnknownRefusalWordIsAnEngineRefusal() throws {
        let s = try decode(
            #"{"state":"idle","pending":false,"allowed":true,"refused":"something_new"}"#)
        XCTAssertEqual(s.refused, .engine)
    }

    func testSendingAlongsideOnAirRefusal() throws {
        let s = try decode(
            #"{"state":"sending","mode":"Scottie 2","sent_secs":1.0,"total_secs":77.1,"pending":false,"allowed":true,"refused":"on_air"}"#
        )
        XCTAssertEqual(s.phase, .sending(mode: "Scottie 2", sentSecs: 1.0, totalSecs: 77.1))
        XCTAssertEqual(s.refused, .onAir)
    }

    func testUnknownEndThrows() {
        XCTAssertThrowsError(
            try decode(
                #"{"state":"ended","mode":"M","end":"exploded","pending":false,"allowed":true}"#))
    }

    func testUnknownStateThrows() {
        XCTAssertThrowsError(try decode(#"{"state":"dancing","pending":false,"allowed":true}"#))
    }

    func testModesDecode() throws {
        let json =
            #"{"default":2,"lead_secs":4.0,"modes":[{"height":240,"index":0,"name":"Robot 36","seconds":42.0,"width":320}]}"#
        let m = try JSONDecoder().decode(PictureModes.self, from: Data(json.utf8))
        XCTAssertEqual(m.defaultIndex, 2)
        XCTAssertEqual(m.leadSecs, 4.0)
        XCTAssertEqual(
            m.modes, [PictureMode(index: 0, name: "Robot 36", width: 320, height: 240, seconds: 42.0)])
    }

    // MARK: Header constants

    func testPictureBitMatchesTheHeader() {
        XCTAssertEqual(StationPTTSourceSet.picture.rawValue, 1 << UInt32(IAX_PTT_PICTURE))
    }

    func testPictureCodesMatchTheHeader() {
        XCTAssertEqual(StationError.pictureRefusedCode, Int32(IAX_ERR_PICTURE))
        XCTAssertEqual(StationError.pictureSupersededCode, Int32(IAX_ERR_SUPERSEDED))
    }

    // MARK: Live, through whichever build this is

    func testPictureSendingIsBuiltInByDefault() {
        // `just xcframework` builds `sstv-tx` in; only ASTAR_SSTV_TX=0 leaves
        // it out.
        if ProcessInfo.processInfo.environment["ASTAR_SSTV_TX"] != "0" {
            XCTAssertTrue(Station.pictureSendingCompiled)
        }
    }

    func testPictureCallsOnAFreshStation() throws {
        let station = try Station()
        let unsupported = Int32(IAX_ERR_UNSUPPORTED)
        if !Station.pictureSendingCompiled {
            let mode = PictureMode(index: 0, name: "x", width: 2, height: 2, seconds: 1)
            assertCode(unsupported, "set") { try station.setPictureSendingAllowed(true) }
            assertCode(unsupported, "allowed") { _ = try station.pictureSendingAllowed() }
            assertCode(unsupported, "modes") { _ = try station.pictureModes() }
            assertCode(unsupported, "prepare") {
                _ = try station.preparePicture(
                    rgba: Data(count: 16), width: 2, height: 2, mode: mode, framing: .fill)
            }
            assertCode(unsupported, "send") { try station.sendPicture() }
            assertCode(unsupported, "cancel") { try station.cancelPicture() }
            assertCode(unsupported, "discard") { try station.discardPicture() }
            assertCode(unsupported, "state") { _ = try station.pictureState() }
            return
        }

        XCTAssertFalse(try station.pictureSendingAllowed())
        let list = try station.pictureModes()
        XCTAssertEqual(list.modes.count, 8)
        XCTAssertEqual(list.modes[list.defaultIndex].name, "Scottie 2")
        XCTAssertEqual(list.leadSecs, 4.0)

        let scottie2 = list.modes[list.defaultIndex]
        let prepared = try station.preparePicture(
            rgba: Data(repeating: 128, count: 2 * 2 * 4), width: 2, height: 2, mode: scottie2,
            framing: .fill)
        XCTAssertEqual(prepared.width, 320)
        XCTAssertEqual(prepared.height, 256)
        XCTAssertEqual(prepared.rgb.count, 245_760)
        XCTAssertTrue(try station.pictureState().pending)

        // Not allowed: the engine refuses, and says why.
        assertCode(StationError.pictureRefusedCode, "send while not allowed") {
            try station.sendPicture()
        }
        XCTAssertEqual(try station.pictureState().refused, .notAllowed)

        // The refused send used the picture up, so a second has nothing to send.
        assertCode(Int32(IAX_ERR_INVALID), "send with nothing pending") {
            try station.sendPicture()
        }
        try station.discardPicture()
        XCTAssertFalse(try station.pictureState().pending)
    }
}
