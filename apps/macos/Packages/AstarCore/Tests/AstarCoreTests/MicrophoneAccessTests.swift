// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import AVFoundation
import XCTest

@testable import AstarCore

private final class FakeMic: MicrophoneAuthorizing {
    var status: MicrophoneAccess
    let answer: Bool
    init(_ s: MicrophoneAccess, answer: Bool) { status = s; self.answer = answer }
    func request() async -> Bool {
        status = answer ? .granted : .refused
        return answer
    }
}

final class MicrophoneAccessTests: XCTestCase {
    func testMicrophoneAccessMapping() {
        XCTAssertEqual(MicrophoneAccess(.notDetermined), .notAsked)
        XCTAssertEqual(MicrophoneAccess(.authorized), .granted)
        XCTAssertEqual(MicrophoneAccess(.denied), .refused)
        XCTAssertEqual(MicrophoneAccess(.restricted), .refused)
    }

    func testRequestUpdatesStatus() async {
        let fake = FakeMic(.notAsked, answer: true)
        let granted = await fake.request()
        XCTAssertTrue(granted)
        XCTAssertEqual(fake.status, .granted)
    }

    func testPrivacyURL() {
        XCTAssertEqual(MicrophoneAccess.privacyURL.scheme, "x-apple.systempreferences")
    }
}
