// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

#if os(iOS)
    import AstarCore
    import AstarStation
    import SwiftUI
    import UIKit
    import XCTest

    @testable import AstarUI

    /// Where things land in the iPhone's rows as its text grows, and what a
    /// phone leaves out.
    @MainActor
    final class MainPanelLargeTextTests: XCTestCase {
        private struct Thing {
            let name: String
            let value: String
            let frame: CGRect
        }

        // MARK: - The rows themselves

        /// A part that will not get narrower makes the row say how wide it is,
        /// or the tests of the panel's width would never hear of it.
        func testARowSaysSoWhenAPartIsTooWide() {
            func width(_ row: some View) -> CGFloat {
                UIHostingController(rootView: row)
                    .sizeThatFits(in: CGSize(width: 375, height: 1000)).width
            }
            let tooWide = Color.red.frame(width: 500, height: 20)
            XCTAssertGreaterThanOrEqual(width(AstarWrap(spacing: 6) { tooWide }), 500)
            XCTAssertGreaterThanOrEqual(
                width(
                    AstarLeadRow(spacing: 6, leastLead: 70, relativeTo: .body) {
                        Color.blue.frame(height: 20)
                        tooWide
                    }), 500)
            XCTAssertGreaterThanOrEqual(
                width(
                    AstarLeadRow(spacing: 6, leastLead: 70, relativeTo: .body) {
                        tooWide
                        Color.blue.frame(width: 20, height: 20)
                    }), 500)
            XCTAssertLessThanOrEqual(
                width(
                    AstarWrap(spacing: 6) {
                        Color.red.frame(width: 200, height: 20)
                        Color.blue.frame(width: 200, height: 20)
                    }), 375)
        }

        // MARK: - The status row

        func testTheRoundTripTimeGoesUnderALongName() throws {
            for size in [DynamicTypeSize.xxLarge, .xxxLarge, .accessibility3] {
                let things = try things(textSize: size, longName) { $0.statusRow }
                let name = try XCTUnwrap(
                    things.first { $0.name.contains(LongName.label) }, "\(things)")
                let time = try XCTUnwrap(things.first { $0.name == "42 ms" }, "\(things)")
                XCTAssertGreaterThanOrEqual(time.frame.minY, name.frame.maxY - 0.5, "\(size)")
            }
        }

        // MARK: - Hold to Talk

        /// A press must not move the buttons under the finger.
        func testHoldToTalkKeepsItsSizeOnTheAir() throws {
            for size in DynamicTypeSize.allCases {
                func buttons(onAir: Bool) throws -> [Thing] {
                    try things(textSize: size, { ShotCatalog.call($0, self.answered(onAir)) }) {
                        $0.callControls
                    }
                }
                let idle = try buttons(onAir: false)
                let onAir = try buttons(onAir: true)
                XCTAssertEqual(onAir.first { $0.name == "Push to talk" }?.value, "on air")
                for name in ["Push to talk", "Disconnect"] {
                    let before = try XCTUnwrap(idle.first { $0.name == name }?.frame)
                    let after = try XCTUnwrap(onAir.first { $0.name == name }?.frame)
                    XCTAssertEqual(before, after, "\(name) at \(size)")
                }
            }
        }

        /// Nor must VOX, which goes on the air by itself.
        func testTheVOXLineKeepsItsSizeOnTheAir() throws {
            for width in [CGFloat(320), 375, 393] {
                for size in DynamicTypeSize.allCases {
                    for everyButton in [false, true] {
                        try checkVOX(width: width, textSize: size, everyButton: everyButton)
                    }
                }
            }
        }

        private func checkVOX(
            width: CGFloat, textSize: DynamicTypeSize, everyButton: Bool
        ) throws {
            func buttons(onAir: Bool) throws -> [Thing] {
                try things(
                    textSize: textSize, width: width,
                    { env in
                        if everyButton {
                            env.defaults.set(ShotStation.outputs[1], forKey: "audio.monitor")
                            env.session.recordingSettings.debugMode = true
                        }
                        ShotCatalog.call(env, self.answered(onAir))
                        env.session.setVoxEnabled(true)
                    },
                    part: { $0.callControls })
            }
            let listening = try buttons(onAir: false)
            let onAir = try buttons(onAir: true)
            XCTAssertEqual(onAir.first { $0.name == "VOX" }?.value, "on air")
            for name in ["VOX", "Disconnect"] {
                let before = try XCTUnwrap(listening.first { $0.name == name }?.frame)
                let after = try XCTUnwrap(onAir.first { $0.name == name }?.frame)
                XCTAssertEqual(
                    before, after,
                    "\(name) at \(textSize), \(width) wide, every button: \(everyButton)")
            }
        }

        // MARK: - The mic analyzer

        /// "Analyze" stays one word: where the three buttons do not fit side by
        /// side, they take another line. A button of one line is as tall as
        /// Clear, whose one short word always fits.
        func testAnalyzeIsNeverBroken() throws {
            for width in [CGFloat(320), 375, 393] {
                for size in DynamicTypeSize.allCases {
                    let things = try things(
                        textSize: size, width: width, height: 2600, { _ in },
                        part: { _ in AnalyzerProbe() })
                    let analyze = try XCTUnwrap(things.first { $0.name.hasPrefix("Analyze") })
                    let clear = try XCTUnwrap(things.first { $0.name == "Clear" })
                    XCTAssertEqual(
                        analyze.frame.height, clear.frame.height, accuracy: 0.5,
                        "\(analyze.name) at \(size), \(width) wide")
                    XCTAssertLessThanOrEqual(clear.frame.maxX, width, "\(size), \(width) wide")
                }
            }
        }

        // MARK: - Words

        /// A mic profile's name breaks only between its words, in Quick settings
        /// and on a config's card. One word longer than the screen has to break;
        /// the picker is then as wide as the row.
        func testAMicProfilesNameBreaksOnlyBetweenWords() throws {
            let tooLong = String(repeating: "Microphone", count: 6)
            for name in ["Shack mic", "Communications", tooLong] {
                for size in DynamicTypeSize.allCases {
                    for width in [CGFloat(320), 375, 393] {
                        try checkProfile(name, width: width, textSize: size) {
                            QuickConfigView(networkContext: .allstar)
                        }
                    }
                    try checkProfile(name, width: 375, textSize: size) { SetupsProbe() }
                }
            }
        }

        private func checkProfile(
            _ name: String, width: CGFloat, textSize: DynamicTypeSize,
            @ViewBuilder in screen: @escaping () -> some View
        ) throws {
            let things = try things(
                textSize: textSize, width: width, height: 2600,
                { env in
                    ShotCatalog.everyAudioRow(env)
                    env.session.renameMicProfile(id: "shots-mic", to: name)
                }, part: { _ in screen() })
            let picker = try XCTUnwrap(
                things.first { $0.name == "Mic Profile" && $0.value == name }, "\(things)")
            let trash = try XCTUnwrap(
                things.first { $0.name == "Delete this mic profile" }, "\(things)")
            let what = "\(name) at \(textSize), \(width) wide: \(picker.frame)"
            let arrow = UIFontMetrics(forTextStyle: .body).scaledValue(
                for: AstarMetrics.pickerArrowColumn,
                compatibleWith: UITraitCollection(
                    preferredContentSizeCategory: UIContentSizeCategory(textSize)))
            let room =
                picker.frame.width - 2 * AstarMetrics.pickerPadding - AstarSpace.gutter - arrow
            let word = longestWord(of: name, font: .astar(.callout), textSize: textSize)
            // The last button ends the row, and its touch area is a little wider
            // than it is.
            let fillsTheRow = picker.frame.maxX >= trash.frame.maxX - 6
            XCTAssertTrue(
                room >= word - 0.5 || fillsTheRow,
                "\(what), room for \(room) of \(word)")
            XCTAssertGreaterThanOrEqual(picker.frame.height, 43.5, what)
            for thing in [picker, trash] {
                XCTAssertGreaterThanOrEqual(thing.frame.minX, 0, "\(thing.name), \(what)")
                XCTAssertLessThanOrEqual(thing.frame.maxX, width, "\(thing.name), \(what)")
            }
        }

        /// The same for the far station and "EchoLink" in an EchoLink call.
        func testAnEchoLinkCallBreaksOnlyBetweenWords() throws {
            for peer in ["9999", "*PICTURE*", "\(ShotCatalog.callsign)-R"] {
                for width in [CGFloat(320), 375, 393] {
                    for size in DynamicTypeSize.allCases {
                        try checkEchoLink(peer, width: width, textSize: size)
                    }
                }
            }
        }

        private func checkEchoLink(
            _ peer: String, width: CGFloat, textSize: DynamicTypeSize
        ) throws {
            let things = try things(
                textSize: textSize, width: width,
                { env in
                    ShotCatalog.sendOfferedOnEchoLink(env)
                    env.station.echolink = EchoLinkState(
                        login: .loggedIn, callsign: ShotCatalog.callsign, link: .connecting,
                        peer: peer)
                    env.session.poll()
                }, part: { _ in EchoLinkCallPane(onDisconnect: {}) })
            let status = "Calling on EchoLink…"
            // VoiceOver reads the two as one, whatever the text size.
            let said = things.filter { $0.name.contains(peer) || $0.name.contains(status) }
            XCTAssertEqual(said.map(\.name), ["\(peer), \(status)"], "\(textSize)")
            let heading = try XCTUnwrap(said.first, "\(things)").frame
            let disconnect = try XCTUnwrap(things.first { $0.name == "Disconnect" }).frame
            let what = "\(peer) at \(textSize), \(width) wide: \(heading), \(disconnect)"

            let name = size(of: peer, font: .astar(.headline), textSize: textSize)
            XCTAssertGreaterThanOrEqual(heading.width, name.width - 0.5, what)
            XCTAssertLessThanOrEqual(heading.maxX, width, what)
            // One line for the name and at most two for the status, "Calling on"
            // and "EchoLink…". Either of them broken makes another.
            let statusLine = size(of: "EchoLink…", font: .astar(.caption), textSize: textSize)
            XCTAssertLessThanOrEqual(statusLine.width, width - 20, what)
            // Beside a long name there is no room for the star, which then has
            // a line of its own.
            let star = try XCTUnwrap(things.first { $0.name == "Add to favorites" }).frame
            let starLine = star.minY >= heading.maxY - 5 ? star.height + 4 : 0
            XCTAssertLessThanOrEqual(
                disconnect.minY - heading.minY,
                name.height + starLine + 2 * statusLine.height + 12, what)
        }

        // MARK: - The settings gears

        /// Both are whole and on the screen, at the top right and bottom left.
        func testBothGearsAreOnTheScreen() throws {
            for width in [CGFloat(375), 393] {
                for size in DynamicTypeSize.allCases {
                    let gears = try things(
                        textSize: size, width: width, { _ in },
                        part: { _ in WholePanel() }
                    ).filter { $0.name == "Settings" }.map(\.frame)
                    let what = "\(size), \(width) wide: \(gears)"
                    XCTAssertEqual(gears.count, 2, what)
                    for gear in gears {
                        XCTAssertGreaterThanOrEqual(gear.minX, 0, what)
                        XCTAssertLessThanOrEqual(gear.maxX, width, what)
                        XCTAssertGreaterThanOrEqual(gear.minY, 0, what)
                        XCTAssertLessThanOrEqual(gear.maxY, 1400, what)
                        XCTAssertGreaterThanOrEqual(min(gear.width, gear.height), 43.5, what)
                    }
                }
            }
        }

        private func longestWord(
            of text: String, font: Font, textSize: DynamicTypeSize
        ) -> CGFloat {
            text.split(separator: " ")
                .map { size(of: String($0), font: font, textSize: textSize).width }.max() ?? 0
        }

        /// Of `text` on one line.
        private func size(of text: String, font: Font, textSize: DynamicTypeSize) -> CGSize {
            let shown = Text(verbatim: text).font(font).fixedSize()
                .environment(\.dynamicTypeSize, textSize)
            return UIHostingController(rootView: shown)
                .sizeThatFits(in: CGSize(width: 5000, height: 500))
        }

        private func answered(_ onAir: Bool) -> CallSnapshot {
            var snapshot = ShotStation.answered
            snapshot.ptt = onAir
            if onAir { snapshot.pttSources = [.manual] }
            return snapshot
        }

        // MARK: - The M600

        /// A phone cannot read the M600's extra keys, so its card says nothing
        /// of them, nor of the names only they make astar speak.
        func testTheM600OffersNoExtraKeys() throws {
            XCTAssertFalse(PlatformCapabilities.remoteKeys)
            let things = try things(
                textSize: .large, height: 2600,
                {
                    ShotCatalog.linkedConfig(
                        $0, deviceID: PushToTalkStep.m600ID, name: ShotCatalog.m600Name)
                }
            ) { _ in SetupsProbe() }
            let names = things.map(\.name)
            XCTAssertTrue(
                names.contains { $0.contains(BluetoothPTTSettingsText.selfTestHeading) },
                "\(names)")
            XCTAssertFalse(names.contains(BluetoothPTTSettingsText.speakNamesToggle))
            XCTAssertEqual(names.filter { $0.contains("keys") }, [])
        }

        // MARK: - Drawing

        private func longName(_ env: ShotEnvironment) {
            LongName.save(env)
            ShotCatalog.call(env)
        }

        private func things(
            textSize: DynamicTypeSize, width: CGFloat = ShotCatalog.phoneSize.width,
            height: CGFloat = 1400,
            _ setup: (ShotEnvironment) -> Void,
            @ViewBuilder part: @escaping (MainPanel) -> some View
        ) throws -> [Thing] {
            var things: [Thing] = []
            try withAccessibility {
                let env = ShotEnvironment()
                defer { env.tearDown() }
                setup(env)
                let host = UIHostingController(
                    rootView: PanelPart(part: part).appObjects(env.objects)
                        .environment(env.settingsDisclosure)
                        .defaultAppStorage(env.defaults)
                        .environment(\.dynamicTypeSize, textSize))
                let window = UIWindow(
                    frame: CGRect(x: 0, y: 0, width: width, height: height))
                window.rootViewController = host
                window.isHidden = false
                defer { window.isHidden = true }
                var before: [CGRect] = []
                for _ in 0..<100 {
                    window.layoutIfNeeded()
                    RunLoop.main.run(until: Date().addingTimeInterval(0.05))
                    things = voiceOverElements(in: host.view).map {
                        Thing(
                            name: $0.accessibilityLabel ?? "", value: $0.accessibilityValue ?? "",
                            frame: $0.accessibilityFrame)
                    }
                    let frames = things.map(\.frame)
                    if !frames.isEmpty, frames == before { return }
                    before = frames
                }
                XCTFail("still moving: \(things)")
            }
            return things
        }
    }

    /// The main panel out to the screen's edges, which `PanelPart` keeps 10 points
    /// clear of.
    private struct WholePanel: View {
        var body: some View { MainPanel().padding(-10) }
    }

    /// The fixed node saved under a name longer than a phone is wide.
    enum LongName {
        static let label = "Picture Check Mountain Top Repeater and Weather Net"

        @MainActor
        static func save(_ env: ShotEnvironment) {
            UserDefaultsNodeDirectoryStore(env.defaults).upsert(
                NodeEntry(
                    id: "shots-favorite", label: label, node: ShotCatalog.node, favorite: true,
                    lastUsed: ShotEnvironment.frozenNow))
        }
    }
#endif
