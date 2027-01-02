// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

#if os(macOS)
    import AppKit
    import AstarCore
    import SwiftUI
    import XCTest

    @testable import AstarUI

    // Lets the page below hold the panel and draw its footer alone.
    extension MainPanel: DynamicProperty {}

    private struct FooterProbe: View {
        var panel = MainPanel()
        let version: String
        let update: AvailableUpdate?

        var body: some View { panel.footer(version: version, update: update) }
    }

    /// The Update button beside the version, worked and read as VoiceOver
    /// does. Nothing here opens a page or asks a website.
    @MainActor
    final class UpdateNoticeTests: XCTestCase {
        private static let narrowest: CGFloat = 310
        private static let release = "0.1.37-beta"
        private static let development = "0.1.37-beta · dev 2026-12-30 19:30"
        private static let update = AvailableUpdate(
            version: "0.1.38-beta",
            page: URL(string: "https://github.com/rcludwick/astar/releases/tag/v0.1.38-beta")!)

        private var env: ShotEnvironment!

        override func setUp() async throws { env = ShotEnvironment() }
        override func tearDown() async throws {
            env.tearDown()
            env = nil
        }

        private func content(
            _ version: String, _ update: AvailableUpdate?, textSize: DynamicTypeSize = .large
        ) -> some View {
            FooterProbe(version: version, update: update).appObjects(env.objects)
                .defaultAppStorage(env.defaults)
                .environment(\.dynamicTypeSize, textSize)
        }

        private func footer(
            _ version: String, _ update: AvailableUpdate?, width: CGFloat = 470,
            textSize: DynamicTypeSize = .large
        ) -> OffscreenHost {
            OffscreenHost { content(version, update, textSize: textSize).frame(width: width) }
        }

        private func notices(in host: OffscreenHost) -> [String] {
            host.elements.compactMap(\.label).filter { $0.hasSuffix("is available") }
        }

        func testNoUpdateNoButton() {
            XCTAssertEqual(notices(in: footer(Self.release, nil)), [])
        }

        func testTheButtonNamesTheVersionAndOpensItsPage() throws {
            for (version, width) in [(Self.release, 470), (Self.development, Self.narrowest)] {
                var opened: [URL] = []
                let host = OffscreenHost {
                    content(version, Self.update).frame(width: width)
                        .environment(
                            \.openURL,
                            OpenURLAction { url in
                                opened.append(url)
                                return .handled
                            })
                }
                XCTAssertEqual(notices(in: host), ["astar 0.1.38-beta is available"])
                let button = try host.element("astar 0.1.38-beta is available")
                XCTAssertEqual(button.spoken.role, NSAccessibility.Role.button.rawValue)
                try host.press("astar 0.1.38-beta is available")
                XCTAssertEqual(opened, [Self.update.page])
            }
        }

        /// The words are as tall and as wide as they need, on one line or,
        /// where the text may wrap, on several.
        func testTheFooterFitsTheNarrowestWindow() throws {
            for version in [Self.release, Self.development] {
                for textSize in DynamicTypeSize.allCases {
                    let what = "\(version) at \(textSize)"
                    let asked = NSHostingController(
                        rootView: content(version, Self.update, textSize: textSize)
                    ).sizeThatFits(in: CGSize(width: Self.narrowest, height: 3000))
                    XCTAssertLessThanOrEqual(asked.width, Self.narrowest + 0.5, what)

                    let host = footer(
                        version, Self.update, width: Self.narrowest, textSize: textSize)
                    for element in host.elements {
                        let frame = try XCTUnwrap(element.frame)
                        let name = "\(what): \(element.label ?? element.value ?? "")"
                        XCTAssertGreaterThanOrEqual(frame.minX, -0.5, name)
                        XCTAssertLessThanOrEqual(frame.maxX, Self.narrowest + 0.5, name)
                    }

                    // Squeezed, the button's one word would break over lines.
                    let button = try XCTUnwrap(host.element(Self.update.notice).frame)
                    XCTAssertEqual(button.height, AstarMetrics.smallControlHeight, what)

                    let drawn = try XCTUnwrap(host.element(version).frame)
                    let words = NSHostingController(
                        rootView: Text(version).font(.astar(.caption2)).monospacedDigit())
                    let needed = words.sizeThatFits(
                        in: CGSize(width: drawn.width + 0.5, height: 3000))
                    XCTAssertGreaterThanOrEqual(drawn.width, needed.width - 1, what)
                    XCTAssertGreaterThanOrEqual(drawn.height, needed.height - 1, what)
                }
            }
        }

        func testAWideWindowKeepsOneLine() {
            XCTAssertEqual(
                footer(Self.release, Self.update).size.height,
                footer(Self.release, nil).size.height)
        }

        /// The footer has two shapes to choose from, and Quit is in both. Only
        /// the chosen one may be there: once for VoiceOver, once for ⌘Q.
        func testQuitIsThereOnceInEitherShape() throws {
            final class Refusal: NSObject, NSApplicationDelegate {
                var asked = 0
                func applicationShouldTerminate(
                    _ sender: NSApplication
                ) -> NSApplication.TerminateReply {
                    asked += 1
                    return .terminateCancel
                }
            }
            let refusal = Refusal()
            let before = NSApplication.shared.delegate
            NSApplication.shared.delegate = refusal
            defer { NSApplication.shared.delegate = before }

            for (version, width) in [(Self.release, 470), (Self.development, Self.narrowest)] {
                refusal.asked = 0
                let host = footer(version, Self.update, width: width)
                XCTAssertEqual(host.elements.filter { $0.label == "Quit astar" }.count, 1)
                XCTAssertEqual(host.elements.filter { $0.label == "Settings" }.count, 1)
                let key = try XCTUnwrap(
                    NSEvent.keyEvent(
                        with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
                        windowNumber: host.window.windowNumber, context: nil, characters: "q",
                        charactersIgnoringModifiers: "q", isARepeat: false, keyCode: 12))
                XCTAssertTrue(host.window.performKeyEquivalent(with: key))
                host.settle()
                XCTAssertEqual(refusal.asked, 1)
            }
        }

        /// An answer that comes while the window is open shows at once, and
        /// goes at once when the switch is turned off.
        func testTheButtonFollowsTheChecker() {
            let host = OffscreenHost {
                MainPanel().appObjects(self.env.objects).defaultAppStorage(self.env.defaults)
                    .frame(width: 470, height: 760)
            }
            XCTAssertEqual(notices(in: host), [])
            env.pretendUpdate()
            for _ in 0..<100 where env.pendingWork > 0 {
                RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            }
            host.settle()
            XCTAssertEqual(notices(in: host), ["astar 0.1.38-beta is available"])
            env.updates.isOn = false
            host.settle()
            XCTAssertEqual(notices(in: host), [])
        }
    }
#endif
