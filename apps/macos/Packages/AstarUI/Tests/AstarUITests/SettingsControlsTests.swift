// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

#if os(macOS)
    import AppKit
    import AstarCore
    import SwiftUI
    import XCTest

    @testable import AstarUI

    // Lets the page below hold the section and draw one of its sheets alone,
    // with switches that move.
    extension ConfigTransferView: DynamicProperty {}

    private struct SheetProbe<Part: View>: View {
        var transfer: ConfigTransferView
        @ViewBuilder let part: (ConfigTransferView) -> Part

        var body: some View { part(transfer) }
    }

    /// The Settings pane, worked and read as VoiceOver does, on a station that
    /// does nothing and a Keychain held in memory.
    @MainActor
    final class SettingsControlsTests: XCTestCase {
        private var env: ShotEnvironment!

        override func setUp() async throws { env = ShotEnvironment() }
        override func tearDown() async throws {
            env.tearDown()
            env = nil
        }

        /// The real pane, in its real list, with these sections open.
        private func pane(_ open: SettingsSectionID...) -> OffscreenHost { pane(open) }

        private func pane(_ open: [SettingsSectionID], width: CGFloat = 390) -> OffscreenHost {
            for id in SettingsSectionID.allCases {
                env.settingsDisclosure.setExpanded(id, open.contains(id))
            }
            env.navigation.pane = .settings
            return OffscreenHost {
                ShotCatalog.popover(self.env).appObjects(self.env.objects)
                    .defaultAppStorage(self.env.defaults)
                    .frame(width: width, height: open.count > 2 ? 5000 : 1400)
            }
        }

        private func fields(in host: OffscreenHost) throws -> [NSTextField] {
            func all(_ view: NSView) -> [NSTextField] {
                ((view as? NSTextField).map { [$0] } ?? []) + view.subviews.flatMap(all)
            }
            return all(try XCTUnwrap(host.window.contentView)).filter(\.isEditable)
        }

        // MARK: - Advanced

        /// astar-signinadv: the list kept the row at its folded height, so
        /// pressing Advanced showed nothing.
        func testAdvancedOpensInsideTheSettingsList() throws {
            let host = pane(.account)
            let below = try XCTUnwrap(host.element("EchoLink").frame)
            XCTAssertNil(try? host.element("Sign-in method"))
            try host.press("Advanced")
            host.settle()
            let picker = try host.element("Sign-in method")
            XCTAssertEqual(picker.value, AllStarSignIn.label(env.session.signInMethod))
            let moved = try XCTUnwrap(host.element("EchoLink").frame)
            let frame = try XCTUnwrap(picker.frame)
            XCTAssertGreaterThan(
                abs(moved.midY - below.midY), frame.height, "the row grew to make room for it")
            XCTAssertFalse(moved.intersects(frame), "and nothing is drawn over it")

            try host.press("Sign-in method")
            try host.press(AllStarSignIn.label(.appAuthOnly))
            XCTAssertEqual(env.session.signInMethod, .appAuthOnly)
            try host.press("Advanced")
            XCTAssertNil(try? host.element("Sign-in method"))
        }

        /// The same in a config's card, for a Bluetooth button.
        func testABluetoothButtonsAdvancedOpens() throws {
            var setup = ShotCatalog.headsetSetup
            setup.bluetoothPTT = BluetoothPTTSpec(deviceID: ShotCatalog.bluetoothDeviceID)
            env.setups.update(setup)
            env.setups.focusNewID = setup.id
            let host = pane(.savedConfigs)
            let title = BluetoothPTTSettingsText.advancedTitle
            XCTAssertNil(try? host.element(BluetoothPTTSettingsText.forgetButton))
            try host.press(title)
            XCTAssertEqual(try host.element(title).value, "expanded")
            XCTAssertFalse(
                try host.element(BluetoothPTTSettingsText.forgetButton).isEnabled,
                "there is nothing to forget")
        }

        // MARK: - The transmit time-out

        func testTransmitTimeoutCannotReachOff() throws {
            for (seconds, up, words) in [(60, false, "1 minute"), (600, true, "10 minutes")] {
                env.session.setTxTimeoutSeconds(seconds)
                let host = pane(.transmit)
                let label = TransmitTimeoutPresentation.label
                env.station.txTimeouts = []
                try host.adjust(label, up: up)
                XCTAssertEqual(env.session.txTimeoutSeconds, seconds)
                XCTAssertEqual(try host.element(label).valueDescription, words)
                XCTAssertEqual(env.station.txTimeouts, [], "nothing changed")
                try host.adjust(label, up: !up)
                let moved = seconds + (up ? -60 : 60)
                XCTAssertEqual(env.session.txTimeoutSeconds, moved)
                XCTAssertEqual(env.station.txTimeouts, [.seconds(moved)], "told once")
            }
        }

        // MARK: - Spectrum

        func testTheSpectrumsSlidersSaveAndSpeak() throws {
            let host = pane(.spectrum)
            env.station.spectrumDecays = []
            try host.adjust("Decay", up: true)
            XCTAssertEqual(env.defaults.double(forKey: SpectrumDecayPref.key), 825)
            XCTAssertEqual(env.station.spectrumDecays, [825], "the engine is told once")
            XCTAssertEqual(
                try host.element("Decay").valueDescription, "825 decibels per second")
            try host.adjust("3D noise floor", up: false)
            XCTAssertEqual(env.defaults.double(forKey: Spectrum3DFloorPref.key), -55)
            XCTAssertEqual(try host.element("3D noise floor").valueDescription, "-55 decibels")
        }

        func testTheSpectrumsChoicesAreSaved() throws {
            let host = pane(.spectrum)
            for (old, new) in [
                ("30 a second", "60 a second"), ("3 seconds", "6 seconds"),
                ("Green / red", "Rainbow"),
            ] {
                XCTAssertTrue(try host.element(old).isSelected, old)
                try host.press(new)
                XCTAssertTrue(try host.element(new).isSelected, new)
                XCTAssertFalse(try host.element(old).isSelected, old)
            }
            XCTAssertEqual(env.defaults.integer(forKey: SpectrumPacePref.updatesKey), 60)
            XCTAssertEqual(env.defaults.integer(forKey: SpectrumPacePref.secondsKey), 6)
            XCTAssertEqual(env.defaults.string(forKey: RidgeColors.key), "rainbow")

            var old = "Outlines"
            XCTAssertTrue(try host.element(old).isSelected, old)
            for (new, stored) in [
                ("Solid", "solid"), ("Tinted", "tinted"), ("Dark lines", "darkLines"),
            ] {
                try host.press(new)
                XCTAssertEqual(env.defaults.string(forKey: RidgeLook.key), stored)
                XCTAssertTrue(try host.element(new).isSelected, new)
                XCTAssertFalse(try host.element(old).isSelected, old)
                old = new
            }
        }

        /// Every sample and its name is whole, whatever the room: four side by
        /// side, two by two, or one below the other. The largest is about the
        /// size of the iPhone's largest text, which a Mac can't be set to.
        func testTheStyleSamplesTakeTheRoomThereIs() throws {
            for (width, size, columns) in [
                (420.0, 12.0, 4), (300, 12, 2), (353, 51, 1), (120, 12, 1),
            ] {
                let host = OffscreenHost {
                    RidgeLookPicker(selection: .constant(.outlines), colors: .signal)
                        .font(.system(size: size))
                        .frame(width: width, height: 700, alignment: .topLeading)
                }
                let frames = try RidgeLook.allCases.map {
                    try XCTUnwrap(host.element($0.title).frame)
                }
                let what = "\(width) wide, text of \(size)"
                XCTAssertEqual(Set(frames.map { $0.minX.rounded() }).count, columns, what)
                XCTAssertEqual(Set(frames.map { $0.width.rounded() }).count, 1, what)
                let all = frames.reduce(CGRect.null) { $0.union($1) }
                XCTAssertLessThanOrEqual(all.width, width, what)
                for (i, frame) in frames.enumerated() {
                    // The sample, and one line of text under it.
                    XCTAssertGreaterThan(frame.height, 56 + size, what)
                    XCTAssertLessThan(frame.height, 56 + 2 * size + 16, what)
                    for other in frames.dropFirst(i + 1) {
                        let shared = frame.intersection(other)
                        XCTAssertLessThan(min(shared.width, shared.height), 1, what)
                    }
                }
            }
        }

        /// The row in the real list, in the window at its narrowest: nothing
        /// reaches into the pane's margins but the face around a sample.
        func testTheStyleRowFitsTheNarrowestWindow() throws {
            let width = ShotCatalog.narrowSize.width
            let host = pane([.spectrum], width: width)
            XCTAssertEqual(host.size.width, width)
            let inside = host.window.frame.insetBy(
                dx: AstarSpace.paneH - RidgeLookPicker.inset, dy: 0)
            for look in RidgeLook.allCases {
                let frame = try XCTUnwrap(host.element(look.title).frame)
                XCTAssertGreaterThan(frame.width, 88, look.title)
                XCTAssertTrue(inside.contains(frame), "\(look.title): \(frame) in \(inside)")
            }
        }

        /// A sample is its usual size at the usual text and below, and stops
        /// growing before two of them are too wide for an iPhone.
        func testTheStyleSamplesGrowWithTheText() {
            XCTAssertEqual(
                [0.8, 1, 1.4, 1.75, 3.2].map(RidgeLookSample.scale), [1, 1, 1.4, 1.75, 1.75])
        }

        // MARK: - Fields

        /// What a password manager reads to know which field is which, also
        /// while the password is shown.
        func testLoginFieldsKeepTheirAutofillKinds() throws {
            let host = pane(.echolink)
            func check(secure: Bool, holds text: String) throws {
                let fields = try fields(in: host)
                XCTAssertEqual(fields.compactMap(\.contentType), [.username, .password])
                let password = try field(.password, in: host)
                XCTAssertEqual(password is NSSecureTextField, secure)
                XCTAssertEqual(password.stringValue, text)
            }
            try check(secure: true, holds: "")
            try type("made-up", in: .password, of: host)
            try host.press("Show password")
            try check(secure: false, holds: "made-up")
            try host.press("Hide password")
            try check(secure: true, holds: "made-up")
        }

        /// A saved password that is on show belongs to the callsign beside it.
        /// Under another one it is gone, and is not saved for that one.
        func testAShownPasswordGoesWhenTheCallsignChanges() throws {
            let (first, other) = (ShotCatalog.callsign, ShotCatalog.callsign + "-L")
            XCTAssertTrue(env.session.setEchoLinkCallsign(first))
            env.session.echolinkSavePassword("made-up", callsign: first)
            wait { self.env.session.echolinkHasSavedPassword(callsign: first) }
            let host = pane(.echolink)
            try host.press("Show password")
            wait { (try? self.field(.password, in: host).stringValue) == "made-up" }
            XCTAssertEqual(try field(.password, in: host).stringValue, "made-up")
            XCTAssertFalse(try field(.password, in: host) is NSSecureTextField)

            try type(other, in: .username, of: host)
            XCTAssertEqual(try field(.password, in: host).stringValue, "")
            XCTAssertTrue(try field(.password, in: host) is NSSecureTextField)
            wait { self.env.session.echolinkCallsign == other }
            XCTAssertEqual(env.session.echolinkCallsign, other, "the edit is saved")
            XCTAssertFalse(env.session.echolinkHasSavedPassword(callsign: other))
            XCTAssertTrue(env.session.echolinkHasSavedPassword(callsign: first))
        }

        private func field(
            _ kind: NSTextContentType, in host: OffscreenHost
        ) throws -> NSTextField {
            try XCTUnwrap(fields(in: host).first { $0.contentType == kind })
        }

        /// Type over what is in a field.
        private func type(
            _ text: String, in kind: NSTextContentType, of host: OffscreenHost
        ) throws {
            XCTAssertTrue(host.window.makeFirstResponder(try field(kind, in: host)))
            let editor = try XCTUnwrap(host.window.firstResponder as? NSTextView)
            editor.selectAll(nil)
            editor.insertText(text, replacementRange: editor.selectedRange())
            host.settle()
        }

        /// Until it is so, or two seconds have gone.
        private func wait(until isSo: () -> Bool) {
            for _ in 0..<100 where !isSo() {
                RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            }
        }

        /// Every password starts as dots, and none is filled in.
        func testPasswordsAreDotsAndNeverFilledIn() throws {
            ShotCatalog.savedPasswords(env)
            let secure = try fields(in: pane(.account, .echolink, .dmr))
                .compactMap { $0 as? NSSecureTextField }
            XCTAssertEqual(secure.count, 3)
            XCTAssertEqual(secure.map(\.stringValue), ["", "", ""])
        }

        // MARK: - Saving

        func testOpeningSettingsWritesNothing() throws {
            ShotCatalog.savedPasswords(env)
            env.session.poll()
            func stored() -> NSDictionary {
                var all = env.defaults.persistentDomain(forName: env.suiteName) ?? [:]
                // Which sections are open is what the test itself changes.
                all = all.filter { !$0.key.hasPrefix("ui.settings.") }
                return all as NSDictionary
            }
            let before = stored()
            let account = KeychainCredentialStore().load()
            // Every section, Hardware too: what lists the serial ports and the
            // vocoder sticks here is pretended, and looks at no real ones.
            let host = pane(SettingsSectionID.allCases)
            // Past the 0.7 seconds after which an edit is saved.
            RunLoop.main.run(until: Date().addingTimeInterval(1))
            host.settle()
            // One from the top of the list, one from the end.
            XCTAssertNotNil(try host.element("Add a new config"))
            XCTAssertNotNil(try host.element("Always record"))
            XCTAssertEqual(stored(), before)
            XCTAssertEqual(KeychainCredentialStore().load(), account)
        }

        func testSwitchesAndPickersSave() throws {
            let host = pane(.recording, .sstv)
            XCTAssertFalse(env.session.recordingSettings.alwaysRecord)
            try host.press("Always record")
            XCTAssertTrue(env.session.recordingSettings.alwaysRecord)
            try host.press("Layout")
            XCTAssertEqual(env.session.recordingSettings.layout, .stereo)
            try host.press("Mixed")
            XCTAssertEqual(env.session.recordingSettings.layout, .mixed)
            let decoding = env.session.sstvSettings.enabled
            try host.press("Decode SSTV pictures")
            XCTAssertNotEqual(env.session.sstvSettings.enabled, decoding)
        }

        func testTheUpdatesSwitchSaves() throws {
            let host = pane(.updates)
            let title = "Tell me when a new version is out"
            XCTAssertEqual(try host.element(title).value, "1")
            XCTAssertNil(env.defaults.object(forKey: UpdateChecker.enabledKey))
            try host.press(title)
            XCTAssertFalse(env.updates.isOn)
            XCTAssertEqual(
                env.defaults.object(forKey: UpdateChecker.enabledKey) as? Bool, false)
            try host.press(title)
            XCTAssertTrue(env.updates.isOn)
        }

        /// Sending pictures is off until someone turns it on, and opening
        /// Advanced is not turning it on.
        func testSendPictureIsOffUntilItsSwitchIsPressed() throws {
            let host = pane(.sstv)
            XCTAssertNil(try? host.element("Show Send Picture"))
            try host.press("Advanced")
            XCTAssertFalse(env.session.sstvSettings.sendShown)
            try host.press("Show Send Picture")
            XCTAssertTrue(env.session.sstvSettings.sendShown)
        }

        /// The talk timer's stepper says what the system's did.
        func testTheTalkTimerSpeaksAndSteps() throws {
            env.defaults.set(true, forKey: TalkTimerDefaults.enabledKey)
            env.defaults.set(5, forKey: TalkTimerDefaults.minutesKey)
            let host = pane(.favorites)
            let stock = OffscreenHost {
                Stepper(value: .constant(5), in: 1...30) { Text("5 min limit") }
                    .controlSize(.small)
            }
            func stepper(_ host: OffscreenHost) throws -> OffscreenHost.Element {
                try XCTUnwrap(
                    host.elements.first {
                        $0.spoken.role == NSAccessibility.Role.incrementor.rawValue
                    })
            }
            let ours = try stepper(host)
            XCTAssertEqual(ours.label, "5 min limit")
            // VoiceOver reads the description, or the value where there is none.
            func words(_ stepper: OffscreenHost.Element) -> String? {
                stepper.valueDescription ?? stepper.value
            }
            XCTAssertEqual(words(ours), words(try stepper(stock)))
            ours.adjust(up: true)
            host.settle()
            XCTAssertEqual(env.defaults.integer(forKey: TalkTimerDefaults.minutesKey), 6)
        }

        /// A favorite's own timer is saved as it is chosen, and a wrong node is
        /// kept in the field and explained.
        func testAFavoritesTimerSaves() throws {
            let host = pane(.favorites)
            func entry() throws -> NodeEntry {
                try XCTUnwrap(env.session.directoryFavorites().first)
            }
            XCTAssertNil(try entry().talkTimerEnabled)
            try host.press("Talk timer")
            try host.press("Custom")
            XCTAssertEqual(try entry().talkTimerEnabled, true)
            let minutes = try XCTUnwrap(entry().talkTimerSeconds) / 60
            try host.adjust("\(minutes) min", up: true)
            XCTAssertEqual(try entry().talkTimerSeconds, (minutes + 1) * 60)
            try host.press("Talk timer")
            try host.press("Off")
            XCTAssertEqual(try entry().talkTimerEnabled, false)
        }

        // MARK: - Vocoders

        /// One that this Mac cannot run stays in the list, greyed out.
        func testAVocoderThatIsMissingCannotBePicked() throws {
            env.pretendM17ReferenceMissing()
            env.vocoders.setM17Vocoder(.astar)
            let chosen = env.vocoders.m17Vocoder
            let host = pane(.vocoders)
            try host.press("M17 vocoder")
            let missing = VocoderModeRow.m17ReferenceLabel
            let option = try XCTUnwrap(
                host.elements.last {
                    $0.label == missing && $0.spoken.role == NSAccessibility.Role.button.rawValue
                })
            XCTAssertFalse(option.isEnabled)
            option.press()
            host.settle()
            XCTAssertEqual(env.vocoders.m17Vocoder, chosen)
        }

        // MARK: - Backup

        /// The words under a switch are the ones to hear before it is turned
        /// on: the export sheet's say that the file will name you.
        func testTheExportSheetsSwitchesSayWhatTheyShare() throws {
            let host = sheet { $0.exportSheet }
            for section in ConfigSection.allCases {
                XCTAssertEqual(
                    host.elements.compactMap(\.label).filter { $0.contains(section.title) },
                    ["\(section.title), \(section.detail)"], "one element, which says it all")
            }
            let callsign =
                "Callsign and radio IDs, Identifies you — leave off to share this file"
            XCTAssertEqual(try host.element(callsign).value, "0")
            try host.press(callsign)
            XCTAssertEqual(try host.element(callsign).value, "1")
        }

        func testTheImportSheetsSwitchesSayWhatTheyBring() throws {
            let archive = ConfigArchive.make(
                sections: [.rigs, .callsign],
                from: .init(
                    defaults: [:], setups: [ShotCatalog.headsetSetup], micProfiles: [],
                    selectedSetupID: nil, defaultSetupID: nil, directory: [],
                    callsign: ShotCatalog.callsign))
            let host = sheet(pending: archive) { $0.importSheet }
            for label in [
                "Audio configs (1 config), \(ConfigSection.rigs.detail)",
                "Callsign and radio IDs (\(ShotCatalog.callsign)), \(ConfigSection.callsign.detail)",
            ] {
                XCTAssertEqual(try host.element(label).value, "1")
                try host.press(label)
                XCTAssertEqual(try host.element(label).value, "0")
            }
        }

        private func sheet(
            pending: ConfigArchive? = nil,
            @ViewBuilder _ part: @escaping (ConfigTransferView) -> some View
        ) -> OffscreenHost {
            OffscreenHost {
                SheetProbe(
                    transfer: ConfigTransferView(directoryRevision: .constant(0), pending: pending),
                    part: part
                )
                .appObjects(self.env.objects).defaultAppStorage(self.env.defaults)
            }
        }

        // MARK: - DMR

        /// The system's menu opens from astar's face, and has to say what it is.
        func testTheDmrNetworkMenuSaysWhatIsChosen() throws {
            let menu = try pane(.dmr).element("Which DMR network this password is for")
            XCTAssertEqual(menu.value, "TGIF, tgif")
        }
    }
#endif
