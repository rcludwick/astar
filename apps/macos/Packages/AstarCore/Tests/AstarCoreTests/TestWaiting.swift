// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import Foundation
import XCTest

/// Pump the main run loop until `condition` holds or `timeout` passes, so a
/// dial's background hop and its return to the main thread both land. Fails
/// the calling test on a timeout.
@MainActor
func waitUntil(
    _ condition: () -> Bool, timeout: TimeInterval = 2, file: StaticString = #filePath,
    line: UInt = #line
) {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition() && Date() < deadline {
        RunLoop.main.run(until: Date().addingTimeInterval(0.01))
    }
    XCTAssertTrue(condition(), "timed out waiting", file: file, line: line)
}
