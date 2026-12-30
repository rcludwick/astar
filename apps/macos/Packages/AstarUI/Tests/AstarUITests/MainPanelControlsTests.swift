// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

#if os(macOS)
    import AppKit
    import AstarCore
    import SwiftUI
    import XCTest

    @testable import AstarUI

    /// The main panel's controls, worked and read as VoiceOver does, on a
    /// station that does nothing. Nothing here keys: the push-to-talk button
    /// is only read.
    @MainActor
    final class MainPanelControlsTests: XCTestCase {
        private var env: ShotEnvironment!

        override func setUp() async throws { env = ShotEnvironment() }
        override func tearDown() async throws {
            env.tearDown()
            env = nil
        }

        private func panel(width: CGFloat = 470) -> OffscreenHost {
            OffscreenHost {
                MainPanel().appObjects(self.env.objects)
                    .defaultAppStorage(self.env.defaults)
                    .frame(width: width, height: 1200)
            }
        }

        func testTXSwitchTurnsTransmitOff() throws {
            ShotCatalog.call(env)
            let host = panel()
            XCTAssertFalse(env.session.txDisabled)
            try host.press("TX enabled")
            XCTAssertTrue(env.session.txDisabled)
            try host.press("TX disabled")
            XCTAssertFalse(env.session.txDisabled)
        }

        /// What VoiceOver reads on Hold to Talk, and the action it offers in
        /// place of the hold. The hold itself is a drag, which is not tried
        /// here.
        func testHoldToTalkReadsAsAButtonWithAToggle() throws {
            ShotCatalog.call(env)
            let button = try panel().element("Push to talk")
            XCTAssertEqual(button.spoken.role, NSAccessibility.Role.button.rawValue)
            XCTAssertEqual(button.value, "not transmitting")
            let actions =
                button.object.value(forKey: "accessibilityCustomActions")
                as? [NSAccessibilityCustomAction]
            XCTAssertEqual(actions?.map(\.name), ["Toggle transmit"])
            XCTAssertFalse(env.session.ptt)
        }

        /// The three fold-away headers open and close, and say which they are.
        func testHeadersFoldAndUnfold() throws {
            ShotCatalog.call(env)
            let host = panel()
            for (title, key) in [
                ("Levels & Spectrum", "ui.spectrumExpanded"), ("Dialpad", "ui.dtmfExpanded"),
                ("Quick settings", "ui.quickSettingsExpanded"),
            ] {
                XCTAssertEqual(try host.element(title).value, "collapsed", title)
                try host.press(title)
                XCTAssertEqual(try host.element(title).value, "expanded", title)
                XCTAssertTrue(env.defaults.bool(forKey: key), title)
                try host.press(title)
                XCTAssertFalse(env.defaults.bool(forKey: key), title)
            }
        }

        /// A window wide enough for each of the picker's segmented shapes: every
        /// network can be picked, and picking one clears the field, as its text
        /// means nothing on another network.
        func testEveryNetworkCanBePickedFromASegment() throws {
            offerEveryNetwork()
            for width in [900.0, 620.0] {
                env.dialer.networkRaw = AstarCore.Network.allstar.rawValue
                let host = panel(width: width)
                for network in env.dialer.availableNetworks.reversed() {
                    env.dialer.target = "2000"
                    let segment = try host.element(spoken(network))
                    XCTAssertEqual(
                        segment.spoken.role, NSAccessibility.Role.button.rawValue, "\(network)")
                    try host.press(spoken(network))
                    XCTAssertEqual(env.dialer.selectedNetwork, network)
                    XCTAssertEqual(env.dialer.target, "")
                    XCTAssertTrue(try host.element(spoken(network)).isSelected)
                }
            }
        }

        /// The picker takes the roomiest shape that fits: with all eight
        /// networks the regular segments from about 680 points of window, the
        /// small ones from about 592, and the row below that.
        func testThePickerTakesTheRoomiestShapeThatFits() throws {
            offerEveryNetwork()
            for (width, part) in [
                (690.0, 79.0), (670, 68), (600, 68), (585, nil), (310, nil),
            ] as [(CGFloat, CGFloat?)] {
                let host = panel(width: width)
                let segment = try? host.element("EchoLink").frame
                XCTAssertEqual(segment == nil, part == nil, "\(width) wide")
                if let segment, let part {
                    XCTAssertEqual(segment.width, part, accuracy: 1, "\(width) wide")
                }
            }
        }

        /// Too narrow for segments, the picker is a row that opens a list. Its
        /// options say "in testing" where a segment has no room to.
        func testEveryNetworkCanBePickedFromTheRow() throws {
            offerEveryNetwork()
            for width in [470.0, 310.0] {
                env.dialer.networkRaw = AstarCore.Network.allstar.rawValue
                let host = panel(width: width)
                for network in env.dialer.availableNetworks.reversed() {
                    env.dialer.target = "2000"
                    try host.press("Network")
                    XCTAssertEqual(env.dialer.target, "2000", "opening it changes nothing")
                    try host.press(spoken(network))
                    XCTAssertEqual(env.dialer.selectedNetwork, network)
                    XCTAssertEqual(env.dialer.target, "")
                    XCTAssertEqual(try host.element("Network").value, spoken(network))
                    XCTAssertFalse(
                        host.elements.contains { $0.label == "NXDN" }, "the list has closed")
                }
            }
        }

        private func offerEveryNetwork() {
            var snapshot = ShotStation.idle
            snapshot.dstarAvailable = true
            snapshot.ysfAvailable = true
            snapshot.nxdnAvailable = true
            snapshot.dmrAvailable = true
            snapshot.p25Available = true
            env.station.snapshot = snapshot
            env.session.poll()
            XCTAssertEqual(env.dialer.availableNetworks.count, 8)
        }

        private func spoken(_ network: AstarCore.Network) -> String {
            network.isInTesting ? "\(network.displayName), in testing" : network.displayName
        }
    }
#endif
