// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import AstarCore
import SwiftUI
import XCTest

@testable import AstarUI

/// The icons of a picker row, on the Mac and the iPhone alike.
@MainActor
final class AstarPickerIconTests: XCTestCase {
    private func width(_ view: some View) -> CGFloat {
        #if os(macOS)
            let host = NSHostingController(rootView: view)
        #else
            let host = UIHostingController(rootView: view)
        #endif
        return host.sizeThatFits(in: CGSize(width: 1000, height: 1000)).width
    }

    private func picker(_ icons: [AstarIcon?], open: Bool) -> some View {
        AstarPickerRow(
            "Network", selection: .constant(0),
            options: icons.enumerated().map {
                AstarOption(value: $0.offset, title: "EchoLink", icon: $0.element)
            }, startsOpen: open)
    }

    /// An icon wider than its column would run into the words beside it.
    func testEveryIconFitsWithAGap() {
        for open in [false, true] {
            let plain = width(picker([nil], open: open))
            for icon in AstarIcon.allCases {
                let drawn = width(AstarIconView(icon).font(.astar(.body)))
                // Within the rounding of each width to the iPhone's pixels.
                XCTAssertGreaterThanOrEqual(
                    width(picker([icon], open: open)), plain + drawn + 3.5,
                    "\(icon), open \(open)")
            }
        }
    }

    /// One wide icon moves the titles of them all, so that they still line up.
    func testTheWidestIconSetsTheColumn() {
        for open in [false, true] {
            let widest = width(picker([.echoLink], open: open))
            XCTAssertEqual(width(picker([.star, .echoLink], open: open)), widest)
            XCTAssertGreaterThan(widest, width(picker([.star], open: open)))
        }
    }
}
