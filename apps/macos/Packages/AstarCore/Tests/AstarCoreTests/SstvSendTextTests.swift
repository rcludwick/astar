// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import AstarStation
import XCTest

@testable import AstarCore

/// Every sentence Send Picture shows, word for word.
final class SstvSendTextTests: XCTestCase {
    private func outgoing(_ phase: SstvOutgoing.Phase) -> SstvOutgoing {
        SstvOutgoing(mode: "Scottie 2", totalSecs: 77.1, phase: phase)
    }

    func testDurationRoundsUpToAWholeSecond() {
        XCTAssertEqual(SstvSendText.duration(77.1), "1 min 18 s")
        XCTAssertEqual(SstvSendText.duration(42), "42 s")
        XCTAssertEqual(SstvSendText.duration(59.2), "1 min")
        XCTAssertEqual(SstvSendText.duration(120), "2 min")
    }

    func testTakes() {
        XCTAssertEqual(
            SstvSendText.takes(77.1),
            "Takes 1 min 18 s. Your transmitter is keyed the whole time.")
    }

    func testTooLong() {
        XCTAssertEqual(
            SstvSendText.tooLong(timeoutSeconds: 120),
            "This is longer than your transmit time-out (2 min). Raise the time-out in "
                + "Settings → Transmit, or pick a shorter mode.")
    }

    func testEchoLinkNote() {
        XCTAssertEqual(SstvSendText.echolinkNote, "EchoLink’s voice codec softens pictures.")
    }

    func testPrepareFailed() {
        XCTAssertEqual(SstvSendText.prepareFailed(""), "The picture could not be prepared.")
        XCTAssertEqual(
            SstvSendText.prepareFailed("The image has no pixels."),
            "The picture could not be prepared. The image has no pixels.")
    }

    func testProgress() {
        XCTAssertEqual(SstvSendText.progress(outgoing(.starting)), "Starting…")
        XCTAssertEqual(
            SstvSendText.progress(outgoing(.sending(sentSecs: 32.9, totalSecs: 77.1))),
            "Sending Scottie 2 · 0:32 of 1:18", "the total is the one the sheet gave")
        XCTAssertEqual(
            SstvSendText.progress(outgoing(.sending(sentSecs: 77.1, totalSecs: 77.1))),
            "Sending Scottie 2 · 1:17 of 1:18")
        XCTAssertEqual(
            SstvSendText.progress(outgoing(.sending(sentSecs: 119.9, totalSecs: 120))),
            "Sending Scottie 2 · 1:59 of 2:00")
        XCTAssertEqual(
            SstvSendText.progress(outgoing(.sending(sentSecs: 80, totalSecs: 77.1))),
            "Sending Scottie 2 · 1:18 of 1:18", "never more than the total")
        XCTAssertEqual(
            SstvSendText.progress(outgoing(.ended(.sent, at: Date()))), "Picture sent")
    }

    func testProgressAsAFraction() {
        XCTAssertEqual(outgoing(.starting).fraction, 0)
        XCTAssertEqual(outgoing(.sending(sentSecs: 20, totalSecs: 80)).fraction, 0.25)
        XCTAssertEqual(outgoing(.sending(sentSecs: 90, totalSecs: 80)).fraction, 1)
        XCTAssertEqual(outgoing(.sending(sentSecs: -1, totalSecs: 80)).fraction, 0)
        XCTAssertEqual(outgoing(.sending(sentSecs: 5, totalSecs: 0)).fraction, 0)
        XCTAssertEqual(outgoing(.sending(sentSecs: .nan, totalSecs: 80)).fraction, 0)
        XCTAssertEqual(outgoing(.ended(.sent, at: Date())).fraction, 1)
    }

    func testEnded() {
        XCTAssertEqual(SstvSendText.ended(.sent), "Picture sent")
        XCTAssertEqual(SstvSendText.ended(.cancelled), "Stopped")
        XCTAssertEqual(SstvSendText.ended(.timedOut), "Cut off by the transmit time limit")
        XCTAssertEqual(SstvSendText.ended(.callEnded), "The call ended")
    }

    func testBlockedReasons() {
        XCTAssertEqual(SstvSendText.cannotCarry("M17"), "M17 can’t carry a picture")
        XCTAssertEqual(SstvSendText.onAir, "Not while transmitting")
        XCTAssertEqual(SstvSendText.receiving, "Not while a picture is being received")
        XCTAssertEqual(SstvSendText.listenOnly, "Not while transmitting is disabled")
    }

    func testRefusals() {
        XCTAssertEqual(SstvSendText.refusal(nil), "The picture could not be sent.")
        XCTAssertEqual(SstvSendText.refusal(.engine), "The picture could not be sent.")
        XCTAssertEqual(
            SstvSendText.refusal(.wrongNetwork("D-Star")), "D-Star can’t carry a picture")
        XCTAssertEqual(
            SstvSendText.refusal(.tooLong(pictureSecs: 193, timeoutSecs: 120)),
            SstvSendText.tooLong(timeoutSeconds: 120))
        XCTAssertEqual(SstvSendText.refusal(.onAir), "Not while transmitting")
        for refusal: PictureRefusal in [
            .notAllowed, .noCall, .wrongNetwork(""), .onAir, .engine,
            .tooLong(pictureSecs: 1, timeoutSecs: 1),
        ] {
            XCTAssertFalse(SstvSendText.refusal(refusal).isEmpty)
        }
    }
}
