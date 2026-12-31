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

    // Lets a page below hold the panel and draw one of its sections alone.
    extension MainPanel: DynamicProperty {}

    /// A part of the main panel outside its scroll view, which hides what is in
    /// it from a test.
    struct PanelPart<Part: View>: View {
        var panel = MainPanel()
        @ViewBuilder let part: (MainPanel) -> Part

        var body: some View {
            VStack(spacing: 0) { part(panel) }.padding(10)
        }
    }

    /// Everything VoiceOver finds in `object`.
    @MainActor
    func voiceOverElements(in object: NSObject) -> [NSObject] {
        if object.isAccessibilityElement { return [object] }
        return (object.accessibilityElements as? [NSObject] ?? [])
            .flatMap(voiceOverElements(in:))
    }

    /// The two cards of Settings → Audio configs, out of their list.
    struct SetupsProbe: View {
        @Environment(SetupController.self) private var setups
        @Environment(AudioDeviceMonitor.self) private var devices

        var body: some View {
            SystemDefaultCard()
            if let setup = setups.setups.first(where: { $0.id == ShotCatalog.headsetSetup.id }) {
                ConfigCard(
                    setup: setup, inputs: devices.inputs, outputs: devices.outputs,
                    devicesListed: devices.hasListed)
            }
        }
    }

    struct AnalyzerProbe: View {
        @Environment(MicAnalyzerController.self) private var micAnalyzer

        var body: some View { MicAnalyzerView(vm: micAnalyzer.vm) }
    }

    /// No two controls answer a finger in the same place. Where they do, the
    /// later one wins: a press on the edge of the saved-nodes icon would work
    /// the star beside it and remove a favorite.
    @MainActor
    final class MainPanelTouchTests: XCTestCase {
        func testTheDialRow() throws {
            let areas = try areas("idle-light", count: 5) { $0.connectControls }
            for icon in ["Search the AllStar node directory", "Saved nodes", "Add to favorites"] {
                let area = try XCTUnwrap(areas.first { $0.name.hasPrefix(icon) }?.frame, icon)
                XCTAssertGreaterThanOrEqual(area.height, 44, icon)
                XCTAssertGreaterThanOrEqual(area.width, 27.5, icon)
            }
        }

        func testTheDmrRow() throws {
            _ = try areas("main-dmr-talkgroups-menu-light", count: 9) { $0.connectControls }
        }

        func testTheDialpad() throws {
            _ = try areas("dialpad-open-light", count: 20) { $0.dialpadSection }
        }

        func testTheVocoderHint() throws {
            _ = try areas("idle-light", count: 2) { $0.vocoderHint }
        }

        // The main panel's rows with large text, where they take more lines.

        func testTheDialRowWithLargeText() throws {
            for size in Self.largeSizes {
                let allstar = try areas(count: 5, textSize: size, picture("idle-light")) {
                    $0.connectControls
                }
                try checkHeights(
                    of: ["field"],
                    startingWith: ["Search the AllStar node directory", "Saved nodes", "Connect"],
                    in: allstar)
                let dmr = try areas(
                    count: 9, textSize: size, picture("main-dmr-talkgroups-menu-light")
                ) { $0.connectControls }
                try checkHeights(of: ["field"], in: dmr)
            }
        }

        func testTheDialpadWithLargeText() throws {
            for size in Self.largeSizes {
                _ = try areas(count: 20, textSize: size, picture("dialpad-open-light")) {
                    $0.dialpadSection
                }
            }
        }

        func testTheStatusRowWithLargeText() throws {
            for size in Self.largeSizes {
                let areas = try areas(count: 1, textSize: size, everyCallButton) { $0.statusRow }
                try checkHeights(of: ["TX enabled"], in: areas)
            }
        }

        /// Hold to Talk keeps a finger's height and more than twice its width,
        /// with every button there can be beside or under it.
        func testTheCallControlsWithLargeText() throws {
            for size in Self.largeSizes {
                let areas = try areas(
                    count: 4, awaiting: "Disconnect", textSize: size, everyCallButton
                ) { $0.callControls }
                try checkHeights(of: ["Push to talk", "Disconnect"], in: areas)
                let talk = try XCTUnwrap(areas.first { $0.name == "Push to talk" }?.frame)
                XCTAssertGreaterThanOrEqual(talk.width, 100, "\(size)")
                for area in areas {
                    XCTAssertGreaterThanOrEqual(area.frame.minX, 0, area.name)
                    XCTAssertLessThanOrEqual(
                        area.frame.maxX, ShotCatalog.phoneSize.width, area.name)
                }
            }
        }

        func testTheReceivedPicture() throws {
            let content = SstvPanelContent(
                mode: "PD120", time: ShotEnvironment.frozenNow, lines: 1, height: 2,
                finished: true, lost: false)
            _ = try areas("idle-light", count: 2) { _ in
                SstvPanelView(content: content, onDismiss: {}, onShowAll: {})
            }
        }

        // Quick settings, a config's card and the microphone screens, with
        // every row they can show, at the usual text size and at a large one.

        func testQuickSettings() throws {
            for size in Self.textSizes {
                let areas = try areas(count: 18, textSize: size) { _ in
                    QuickConfigView(networkContext: .allstar)
                }
                try checkHeights(
                    of: ["Config", "In", "Mic Level", "Mic Profile", "Vol", "Monitor"], in: areas)
            }
        }

        func testAConfigsCard() throws {
            for size in Self.textSizes {
                let areas = try areas(count: 18, textSize: size) { _ in
                    SetupsProbe()
                }
                try checkHeights(
                    of: [
                        "Apply this config", "Set as launch default", "Delete this config",
                        "Delete this mic profile", "Input", "Voice compression",
                    ], in: areas)
            }
        }

        /// The card of a config whose button is linked over Bluetooth, which has
        /// a part of its own for it.
        func testABluetoothConfigsCard() throws {
            for size in Self.textSizes {
                let areas = try areas(count: 20, textSize: size, linkedButton) { _ in
                    SetupsProbe()
                }
                try checkHeights(
                    of: [
                        BluetoothPTTSettingsText.searchButton,
                        BluetoothPTTSettingsText.advancedTitle,
                    ], in: areas)
            }
        }

        func testAMicProfilesRow() throws {
            for size in Self.textSizes {
                _ = try areas(count: 2, textSize: size) { _ in
                    MicProfileRow(
                        profile: MicProfile(
                            id: "shots-mic", name: "Shack mic", deviceName: "USB Audio Device",
                            characterizationJSON: "{}"))
                }
            }
        }

        func testTheMicAnalyzer() throws {
            for size in Self.textSizes {
                _ = try areas(count: 6, textSize: size) { _ in
                    AnalyzerProbe()
                }
            }
        }

        // Settings, with every section open, out of its list.

        func testTheHeaderOfSettings() throws {
            for size in Self.textSizes {
                let areas = try areas(count: 3, textSize: size, openSettings) { $0.settingsHeader }
                try checkHeights(of: ["Back", "Set up astar…", "Collapse All"], in: areas)
            }
        }

        func testASectionsHeaderAndItsAddButton() throws {
            for size in Self.textSizes {
                let areas = try areas(count: 3, textSize: size, openSettings) { _ in
                    HStack(spacing: AstarSpace.gutter) {
                        AstarPickerRow(
                            "Beside", selection: .constant(1),
                            options: [AstarOption(value: 1, title: "One")], fillsWidth: true)
                        AddButton(help: "Beside a picker") {}
                    }
                    SettingsSection(.micProfiles) {
                    } accessory: {
                        AddButton(help: "Add") {}
                    }
                }
                try checkHeights(of: ["Beside a picker", "Mic Profiles", "Add"], in: areas)
            }
        }

        func testTheLogins() throws {
            for size in Self.textSizes {
                let account = try areas(count: 5, textSize: size, openSettings) { _ in
                    CredentialsView()
                }
                try checkHeights(
                    of: [
                        "Test WebTransceiver sign-in", "Test AppAuth sign-in", "Clear", "Advanced",
                    ], in: account)
                let echolink = try areas(count: 7, textSize: size, savedEchoLink) { _ in
                    EchoLinkSettingsView()
                }
                try checkHeights(
                    of: ["Show password", "Log in automatically", "Log in", "Clear"], in: echolink)
                let dmr = try areas(count: 6, textSize: size, openSettings) { _ in
                    DmrSettingsView()
                }
                try checkHeights(
                    of: ["Test password for tgif", "Remove password for tgif"], in: dmr)
            }
        }

        func testVocodersAndFavorites() throws {
            for size in Self.textSizes {
                let vocoders = try areas(count: 3, textSize: size, openSettings) { _ in
                    VocoderSettingsView()
                }
                try checkHeights(of: ["D-Star vocoder", "M17 vocoder"], in: vocoders)
                let favorites = try areas(count: 11, textSize: size, openSettings) { _ in
                    FavoritesSettingsView(directoryRevision: .constant(0))
                }
                try checkHeights(
                    of: ["Talk timer (default)", "Delete this favorite", "Talk timer", "Add"],
                    in: favorites)
            }
        }

        func testTheOtherSections() throws {
            for size in Self.textSizes {
                _ = try areas(count: 2, textSize: size, openSettings) { _ in
                    TransmitTimeoutSettingsView()
                }
                let recording = try areas(count: 5, textSize: size, openSettings) { _ in
                    RecordingSettingsView()
                }
                try checkHeights(of: ["Choose…", "Show in Files", "Advanced"], in: recording)
                let sstv = try areas(count: 5, textSize: size, openSettings) { _ in
                    SstvSettingsView()
                }
                try checkHeights(of: ["Choose…", "Show in Files"], in: sstv)
                let directories = try areas(count: 3, textSize: size, openSettings) { _ in
                    ReflectorSettingsView()
                }
                try checkHeights(of: ["Sync Now", "Sync AllStar nodes now"], in: directories)
                _ = try areas(count: 3, textSize: size, openSettings) { _ in
                    ConfigTransferView(directoryRevision: .constant(0))
                }
            }
        }

        // The setup wizard and the search panes. Their scroll views and lists
        // hide what is in them, so the steps stand alone here.

        func testTheWizardsHeaderAndFooter() throws {
            for size in Self.textSizes {
                let areas = try areas(count: 4, height: 900, textSize: size, wizard(at: .sound)) {
                    SetupWizardView(model: $0.wizard)
                }
                try checkHeights(of: ["Leave setup", "Back", "Skip", "Continue"], in: areas)
            }
        }

        func testTheWizardsSteps() throws {
            for size in Self.textSizes {
                let sound = try areas(
                    count: 4, textSize: size,
                    { env in
                        self.wizard(at: .sound)(env)
                        env.wizard.soundKind = .headset
                    },
                    part: { WizardSoundStep(model: $0.wizard) })
                try checkHeights(of: ["Microphone", "Speaker"], in: sound)
                let button = try XCTUnwrap(BLEButtonDevices.all.first)
                let ptt = try areas(count: 3, textSize: size, picture("wizard-ptt-choose-light")) {
                    WizardPushToTalkStep(model: $0.wizard)
                }
                try checkHeights(
                    of: ["Set up the \(button.namePrefix)"],
                    startingWith: ["No extra button"] + BLEButtonDevices.all.map(\.displayName),
                    in: ptt)
                let networks = try areas(count: 5, textSize: size, wizard(at: .networks)) {
                    WizardNetworksStep(model: $0.wizard)
                }
                try checkHeights(
                    of: [Network.allstar, .echolink, .dstar, .dmr, .nxdn].map(\.wizardName),
                    in: networks)
                let ready = try areas(count: 2, textSize: size, wizard(at: .ready)) {
                    WizardReadyStep(model: $0.wizard)
                }
                try checkHeights(
                    of: ["Callsign", "Sound", "Push-to-talk", "Networks", "Dongles"].map {
                        "Change \($0)"
                    }, in: ready)
            }
        }

        func testTheWizardsNetworkPages() throws {
            for size in Self.textSizes {
                // The fields have no names of their own here: "field" is each.
                for (network, count, names, starts) in [
                    (
                        Network.allstar, 3,
                        ["Test WebTransceiver sign-in", "Test AppAuth sign-in", "field"], []
                    ),
                    (.echolink, 2, ["field"], []),
                    (.dstar, 2, [], ["Software, on this iPhone", "A dongle"]),
                    (
                        .dmr, 4, ["field", "Which DMR network the password is for"],
                        ["Test the password for"]
                    ),
                    (.nxdn, 1, ["field"], []),
                ] as [(Network, Int, [String], [String])] {
                    let areas = try areas(
                        count: count, textSize: size, wizard(at: .network(network))
                    ) {
                        WizardNetworkPage(model: $0.wizard, network: network)
                    }
                    try checkHeights(of: names, startingWith: starts, in: areas)
                }
            }
        }

        func testTheReflectorSearch() throws {
            for size in Self.textSizes {
                let areas = try areas(count: 3, height: 900, textSize: size, reflectors) {
                    $0.reflectorsPane
                }
                try checkHeights(of: ["Back to the call", "Network filter"], in: areas)
            }
        }

        func testTheEchoLinkStations() throws {
            for size in Self.textSizes {
                let areas = try areas(count: 6, height: 900, textSize: size, echolinkStations) {
                    $0.echolinkStationsPane
                }
                try checkHeights(
                    of: ["Back to the call", "Log out", "Refresh station list", "Choose"],
                    in: areas)
            }
        }

        /// Its line under the dial row, in each state with something to press,
        /// and what a call has.
        func testTheEchoLinkLoginLineAndCall() throws {
            for size in Self.textSizes {
                let loggedIn = try areas(count: 1, textSize: size, echolinkStations) { _ in
                    EchoLinkLoginLine(onOpenSettings: {})
                }
                try checkHeights(of: ["Log out"], in: loggedIn)
                let loggedOut = try areas(count: 1, textSize: size, savedEchoLink) { _ in
                    EchoLinkLoginLine(onOpenSettings: {})
                }
                try checkHeights(of: ["Log In"], in: loggedOut)
                let nothingSaved = try areas(count: 1, textSize: size) { _ in
                    EchoLinkLoginLine(onOpenSettings: {})
                }
                try checkHeights(of: ["Open EchoLink Settings…"], in: nothingSaved)
                let call = try areas(
                    count: 4, awaiting: "Add to favorites", textSize: size, echolinkCall
                ) { _ in
                    EchoLinkCallPane(onDisconnect: {})
                }
                try checkHeights(
                    of: ["Add to favorites", "Disconnect", "Send message", "field"], in: call)
            }
        }

        private func wizard(at step: WizardStep) -> @MainActor (ShotEnvironment) -> Void {
            { env in
                env.wizard.open()
                env.navigation.pane = .setupWizard
                env.wizard.ticked = [.allstar, .echolink, .dstar, .dmr, .nxdn]
                env.wizard.go(to: step)
            }
        }

        /// What a picture of the catalog sets up.
        private func picture(_ name: String) -> @MainActor (ShotEnvironment) -> Void {
            { env in ShotCatalog.phone.first { $0.name == name }?.setup(env) }
        }

        private var reflectors: @MainActor (ShotEnvironment) -> Void {
            picture("reflectors-open-light")
        }

        private var echolinkStations: @MainActor (ShotEnvironment) -> Void {
            picture("echolink-stations-light")
        }

        /// A call on the pretend station, which is what brings the star.
        private func echolinkCall(_ env: ShotEnvironment) {
            echolinkStations(env)
            let station = ShotCatalog.echolinkMadeUpStations[0]
            XCTAssertNoThrow(
                try env.session.connect(node: String(station.node), network: .echolink))
            var snap = ShotStation.answered
            snap.echolinkLoggedIn = true
            snap.echolinkActive = true
            env.station.snapshot = snap
            env.session.poll()
        }

        private func openSettings(_ env: ShotEnvironment) {
            ShotCatalog.savedPasswords(env)
            ShotCatalog.customTalkTimer(env)
            env.settingsDisclosure.setAll(true)
        }

        private func savedEchoLink(_ env: ShotEnvironment) {
            openSettings(env)
            env.session.setEchoLinkCallsign(ShotCatalog.callsign)
            env.session.echolinkSavePassword(
                ShotCatalog.madeUpPassword, callsign: ShotCatalog.callsign)
        }

        /// The headset config with every row, and a Bluetooth button that is
        /// linked. No Bluetooth is opened: the link is told by hand.
        private func linkedButton(_ env: ShotEnvironment) {
            // Before the config is applied, which attaches the button.
            ShotCatalog.bluetoothSearching(env)
            ShotCatalog.everyAudioRow(env)
            for var setup in env.setups.setups where setup.id == ShotCatalog.headsetSetup.id {
                setup.bluetoothPTT = BluetoothPTTSpec(deviceID: ShotCatalog.bluetoothDeviceID)
                env.setups.update(setup)
                env.setups.apply(id: setup.id)
                env.setups.focusNewID = setup.id
            }
            env.bluetooth.centralAdapterChanged(.on)
            ShotCatalog.bluetoothConnect(env)
        }

        /// A call with every button its row can have.
        private func everyCallButton(_ env: ShotEnvironment) {
            env.defaults.set(ShotStation.outputs[1], forKey: "audio.monitor")
            env.session.recordingSettings.debugMode = true
            ShotCatalog.call(env)
        }

        private static let textSizes: [DynamicTypeSize] = [.large, .accessibility3]
        private static let largeSizes: [DynamicTypeSize] = [
            .xLarge, .xxxLarge, .accessibility1, .accessibility3, .accessibility5,
        ]

        /// `starts` is for rows whose name goes on into their second line.
        private func checkHeights(
            of names: [String], startingWith starts: [String] = [],
            in areas: [(name: String, frame: CGRect)]
        ) throws {
            func check(_ name: String, _ found: [(name: String, frame: CGRect)]) {
                XCTAssertFalse(found.isEmpty, "\(name) is not among \(areas.map(\.name))")
                for area in found { XCTAssertGreaterThanOrEqual(area.frame.height, 43.5, name) }
            }
            for name in names { check(name, areas.filter { $0.name == name }) }
            for start in starts { check(start, areas.filter { $0.name.hasPrefix(start) }) }
        }

        private func areas(
            _ name: String, count: Int, @ViewBuilder part: @escaping (MainPanel) -> some View
        ) throws -> [(name: String, frame: CGRect)] {
            let state = try XCTUnwrap(ShotCatalog.phone.first { $0.name == name })
            return try areas(count: count, height: state.phoneSize.height, state.setup, part: part)
        }

        /// Where each control of `part` answers a finger, after checking that
        /// they keep out of each other's way. `awaiting` is one that must be there.
        private func areas(
            count: Int, awaiting: String? = nil, height: CGFloat = 2600,
            textSize: DynamicTypeSize = .large,
            _ setup: @MainActor (ShotEnvironment) -> Void = { ShotCatalog.everyAudioRow($0) },
            @ViewBuilder part: @escaping (MainPanel) -> some View
        ) throws -> [(name: String, frame: CGRect)] {
            var areas: [(name: String, frame: CGRect)] = []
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
                    frame: CGRect(x: 0, y: 0, width: ShotCatalog.phoneSize.width, height: height))
                window.rootViewController = host
                window.isHidden = false
                // Until nothing moves: what a screen loads as it appears can
                // slide the rows below it down.
                var before: [CGRect] = []
                var isSettled = false
                for _ in 0..<100 where !isSettled {
                    window.layoutIfNeeded()
                    RunLoop.main.run(until: Date().addingTimeInterval(0.05))
                    areas = elements(in: host.view)
                        .filter {
                            !$0.accessibilityTraits.isDisjoint(with: [.button, .adjustable])
                        }
                        .map { ($0.accessibilityLabel ?? "", $0.accessibilityFrame) }
                    areas += fields(in: host.view).map { field in
                        // It answers in its border too, as tall as a finger needs.
                        let words = field.convert(field.bounds, to: nil)
                        let above = min(0, (words.height - AstarMetrics.touchTarget) / 2)
                        return ("field", words.insetBy(dx: -AstarMetrics.fieldPadding, dy: above))
                    }
                    let isThere = awaiting == nil || areas.contains { $0.name == awaiting }
                    isSettled = isThere && areas.count >= count && areas.map(\.frame) == before
                    before = areas.map(\.frame)
                }
                XCTAssertTrue(
                    isSettled,
                    "still moving, fewer than \(count) controls, or no "
                        + "\(awaiting ?? "one missing"): \(areas.map(\.name))")
            }
            for (index, one) in areas.enumerated() {
                for other in areas[(index + 1)...] {
                    let shared = one.frame.intersection(other.frame)
                    if !shared.isNull, shared.width > 0.5, shared.height > 0.5 {
                        XCTFail("\(one) and \(other) share \(shared.size)")
                    }
                }
            }
            return areas
        }

        private func elements(in object: NSObject) -> [NSObject] {
            voiceOverElements(in: object)
        }

        private func fields(in view: UIView) -> [UITextField] {
            if let field = view as? UITextField { return [field] }
            return view.subviews.flatMap(fields)
        }
    }
#endif
