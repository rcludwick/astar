// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

#if os(iOS)
    import AstarCore
    import SwiftUI
    import UIKit
    import XCTest

    @testable import AstarStation
    @testable import AstarUI

    /// The main panel is never wider than the screen, whatever the text size.
    /// A row that needs more room than there is widens the whole panel, and
    /// both of its edges are then off the screen.
    @MainActor
    final class MainPanelWidthTests: XCTestCase {
        /// An iPhone SE's or 13 mini's width, and an iPhone 17's.
        private static let screens: [CGFloat] = [375, 393]

        private static let networks = Network.allCases.filter { $0 != .hamlink }

        func testIdleOnEveryNetwork() throws {
            for network in Self.networks {
                try check("idle on \(network)") { env in
                    self.offerEveryNetwork(env)
                    env.dialer.networkRaw = network.rawValue
                }
            }
        }

        /// With no callsign or radio ID the dial card says what is missing, in
        /// rows of its own.
        func testIdleWithNothingFilledIn() throws {
            for network in Self.networks {
                try check("idle, nothing filled in, on \(network)") { env in
                    self.offerEveryNetwork(env)
                    env.session.operatorCallsign = ""
                    env.dialer.networkRaw = network.rawValue
                }
            }
        }

        func testInACallOnEveryNetwork() throws {
            for network in Self.networks {
                try check("in a call on \(network)") { try self.call(network, $0) }
            }
        }

        func testEverySectionOpen() throws {
            for network in Self.networks {
                try check("open, idle on \(network)") { env in
                    self.openSections(env)
                    self.offerEveryNetwork(env)
                    env.dialer.networkRaw = network.rawValue
                }
                try check("open, in a call on \(network)") { env in
                    self.openSections(env)
                    try self.call(network, env)
                    env.dialer.networkRaw = network.rawValue
                }
            }
        }

        func testTheLevelsOpen() throws {
            try check("levels open") { env in
                env.defaults.set(true, forKey: "ui.spectrumExpanded")
                ShotCatalog.receiving(env)
            }
        }

        /// Every button the row under the meters can have, and each thing that
        /// can stand in Hold to Talk's place.
        func testTheCallControls() throws {
            func everyButton(_ env: ShotEnvironment) {
                env.defaults.set(ShotStation.outputs[1], forKey: "audio.monitor")
                env.session.recordingSettings.debugMode = true
                ShotCatalog.call(env)
            }
            try check("every button") { everyButton($0) }
            try check("on the air") { env in
                everyButton(env)
                env.station.snapshot.ptt = true
                env.station.snapshot.pttSources = [.manual]
                env.session.poll()
            }
            try check("listen only") { env in
                everyButton(env)
                env.session.setTxDisabled(true)
            }
            try check("VOX") { env in
                everyButton(env)
                env.session.setVoxEnabled(true)
            }
        }

        func testWhatCanAppearBetweenTheCards() throws {
            try check("a dial that needs a vocoder") { env in
                self.offerEveryNetwork(env)
                env.dialer.showError(
                    CallSession.ConnectError.noTrustedVocoder(.dstar).localizedDescription)
            }
            try check("an unfinished reflector") { env in
                self.offerEveryNetwork(env)
                env.dialer.networkRaw = Network.m17.rawValue
                env.dialer.target = "M17-002"
            }
            try check("an address that names no node") { env in
                env.dialer.target = "node.example.invalid:4569"
            }
            try check("an EchoLink station that is not listed") { env in
                ShotCatalog.echolinkLoggedIn(env)
                env.dialer.networkRaw = Network.echolink.rawValue
                env.dialer.target = "9990009"
            }
            try check("a DMR network with a list") { ShotCatalog.dmrTalkgroupsSeeded($0) }
            try check("a Bluetooth button") { env in
                ShotCatalog.bluetoothSearching(env)
                ShotCatalog.bluetoothConnect(env)
            }
            try check("two microphones of one name") { env in
                self.openSections(env)
                env.defaults.set(ShotCatalog.clashingInput, forKey: "audio.input")
                env.deviceSource.plugIn(input: ShotCatalog.clashingInput)
            }
            try check("connecting") { env in
                var snap = ShotStation.idle
                snap.status = .dialing
                ShotCatalog.call(env, snap)
            }
        }

        func testWhatACallCanAdd() throws {
            try check("a recording running") { env in
                ShotCatalog.call(env)
                env.session.toggleRecording()
                XCTAssertTrue(env.session.recording)
            }
            try check("a long station name") { env in
                LongName.save(env)
                ShotCatalog.call(env)
            }
            try check("stations heard") { env in
                ShotCatalog.m17Receiving(env)
                XCTAssertFalse(env.session.heardHistory.isEmpty)
            }
            try check("a D-Star message") { env in
                try self.call(.dstar, env)
                let json = """
                    {"link": "linked", "talker": "\(ShotCatalog.callsign)",
                    "slow_text": "PICTURE CHECK MSG 20"}
                    """
                env.station.dstar = try XCTUnwrap(DStarState(json: json))
                env.station.heardList = ShotCatalog.heardList(network: "dstar")
                env.station.snapshot.dstarActive = true
                env.station.snapshot.remotePTT = true
                env.session.poll()
                XCTAssertEqual(env.session.dstarSlowText, "PICTURE CHECK MSG 20")
            }
        }

        /// The build stamp a development build has, which a test's bundle lacks.
        func testTheFooterOfADevelopmentBuild() {
            let env = ShotEnvironment()
            defer { env.tearDown() }
            for screen in Self.screens {
                for textSize in DynamicTypeSize.allCases {
                    let host = UIHostingController(
                        rootView: PanelPart {
                            $0.footer(version: "0.1.30-beta · dev 2026-11-01 19:30", update: nil)
                        }
                        .appObjects(env.objects)
                        .environment(\.dynamicTypeSize, textSize))
                    let width = host.sizeThatFits(in: CGSize(width: screen, height: 3000)).width
                    XCTAssertLessThanOrEqual(width, screen + 0.5, "\(textSize)")
                }
            }
        }

        // MARK: - Setting up

        private func offerEveryNetwork(_ env: ShotEnvironment) {
            env.station.snapshot = everyNetwork(ShotStation.idle)
            env.session.poll()
        }

        private func everyNetwork(_ snapshot: CallSnapshot) -> CallSnapshot {
            var snapshot = snapshot
            snapshot.dstarAvailable = true
            snapshot.ysfAvailable = true
            snapshot.nxdnAvailable = true
            snapshot.dmrAvailable = true
            snapshot.p25Available = true
            return snapshot
        }

        private func openSections(_ env: ShotEnvironment) {
            env.defaults.set(true, forKey: "ui.dtmfExpanded")
            env.defaults.set(true, forKey: "ui.quickSettingsExpanded")
            ShotCatalog.everyAudioRow(env)
        }

        /// Answered by the pretend station: every host here ends in `.invalid`.
        private func call(_ network: Network, _ env: ShotEnvironment) throws {
            var answered = ShotStation.answered
            switch network {
            case .allstar, .hamlink:
                try env.session.connect(node: ShotCatalog.node, network: .allstar)
            case .m17:
                try env.session.connect(node: "M17-002 A", network: .m17)
            case .p25:
                ShotCatalog.p25Receiving(env)
                answered = env.station.snapshot
            case .echolink:
                env.station.echolinkList = ShotCatalog.echolinkMadeUpStations
                ShotCatalog.echolinkLoggedIn(env)
                try env.session.connect(
                    node: String(ShotCatalog.echolinkMadeUpStations[0].node), network: .echolink)
                answered.echolinkLoggedIn = true
                answered.echolinkActive = true
            case .dmr:
                ShotCatalog.dmrTalkgroupsSeeded(env)
                env.session.dmrRadioID = ShotCatalog.dmrRadioID
                try env.dmrPasswords.save(ShotCatalog.madeUpPassword, system: "tgif")
                offerEveryNetwork(env)
                // The directory itself arrives later, from memory.
                env.session.reflectorIndex = ReflectorIndex(entries: [
                    DirectoryEntry(
                        network: .dmr, id: "TGIF-Check", name: "Picture Check DMR",
                        dial: .mmdvm(system: "tgif", host: "dmr.invalid", port: 62031))
                ])
                try env.session.connect(node: env.dialer.target, network: .dmr)
            case .dstar:
                offerEveryNetwork(env)
                try env.session.connect(node: "XLX000 A", network: .dstar)
            case .ysf:
                offerEveryNetwork(env)
                try env.session.connect(node: "ysf.invalid:42000", network: .ysf)
            case .nxdn:
                offerEveryNetwork(env)
                env.session.nxdnRadioID = "1"
                try env.session.connect(node: "nxdn.invalid:41400/100", network: .nxdn)
            }
            env.station.snapshot = everyNetwork(answered)
            env.session.poll()
            XCTAssertEqual(env.session.activeCallNetwork, network)
            XCTAssertEqual(env.session.status, .answered)
        }

        // MARK: - Measuring

        /// Fails with the panel's width at each text size it is too wide at.
        private func check(
            _ name: String, _ setup: (ShotEnvironment) throws -> Void
        ) throws {
            let env = ShotEnvironment()
            defer { env.tearDown() }
            try setup(env)
            func panel(_ textSize: DynamicTypeSize) -> some View {
                MainPanel().appObjects(env.objects)
                    .defaultAppStorage(env.defaults)
                    .environment(\.dynamicTypeSize, textSize)
            }
            let host = UIHostingController(rootView: panel(.large))
            let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 393, height: 3000))
            window.rootViewController = host
            window.isHidden = false
            defer { window.isHidden = true }
            var tooWide: [String] = []
            for screen in Self.screens {
                window.frame.size.width = screen
                for textSize in DynamicTypeSize.allCases {
                    host.rootView = panel(textSize)
                    window.layoutIfNeeded()
                    RunLoop.main.run(until: Date().addingTimeInterval(0.02))
                    let width = host.sizeThatFits(in: CGSize(width: screen, height: 3000)).width
                    if width > screen + 0.5 {
                        tooWide.append(
                            "\(Int(width.rounded(.up))) of \(Int(screen)) at \(textSize)")
                    }
                }
            }
            XCTAssertTrue(tooWide.isEmpty, "\(name): \(tooWide.joined(separator: ", "))")
        }
    }
#endif
