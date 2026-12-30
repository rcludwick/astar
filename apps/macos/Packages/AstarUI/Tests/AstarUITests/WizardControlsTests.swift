// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

#if os(macOS)
    import AppKit
    import AstarCore
    import SwiftUI
    import XCTest

    @testable import AstarUI

    /// The setup wizard, the search panes and the Send Picture sheet, worked
    /// and read as VoiceOver does, on a station that does nothing and a
    /// Keychain held in memory.
    @MainActor
    final class WizardControlsTests: XCTestCase {
        private var env: ShotEnvironment!

        override func setUp() async throws { env = ShotEnvironment() }
        override func tearDown() async throws {
            env.tearDown()
            env = nil
        }

        private var wizard: SetupWizardModel { env.wizard }

        private func host(
            size: CGSize = CGSize(width: 390, height: 1400), picking: Bool = false,
            _ view: some View
        ) -> OffscreenHost {
            OffscreenHost {
                view.appObjects(self.env.objects).defaultAppStorage(self.env.defaults)
                    .environment(
                        \.astarShownState, picking ? AstarShownState(opensPickers: true) : nil
                    )
                    .frame(width: size.width, height: size.height)
            }
        }

        private func wizardHost(picking: Bool = false) -> OffscreenHost {
            host(picking: picking, SetupWizardView(model: wizard))
        }

        /// The main panel in one of the catalog's states.
        private func panel(_ name: String, width: CGFloat = 390) throws -> OffscreenHost {
            let state = try XCTUnwrap(ShotCatalog.mac.first { $0.name == name })
            state.setup(env)
            wait { self.env.pendingWork == 0 }
            return host(size: CGSize(width: width, height: 760), ShotCatalog.popover(env))
        }

        /// Until it is so, or two seconds have gone.
        private func wait(until isSo: () -> Bool) {
            for _ in 0..<100 where !isSo() {
                RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            }
        }

        /// The key as a window offers it to its buttons first. Whether one took it.
        @discardableResult
        private func key(_ characters: String, _ code: UInt16, in host: OffscreenHost) throws
            -> Bool
        {
            let event = try XCTUnwrap(
                NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                    windowNumber: host.window.windowNumber, context: nil, characters: characters,
                    charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
            let used = host.window.performKeyEquivalent(with: event)
            host.settle()
            return used
        }

        private func pressReturn(in host: OffscreenHost) throws -> Bool {
            try key("\r", 36, in: host)
        }

        private func pressEscape(in host: OffscreenHost) throws -> Bool {
            try key("\u{1b}", 53, in: host)
        }

        /// Down and up, as a key without a shortcut arrives: at whatever has
        /// the keyboard.
        private func pressSpace(in host: OffscreenHost) throws {
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                host.window.sendEvent(
                    try XCTUnwrap(
                        NSEvent.keyEvent(
                            with: type, location: .zero, modifierFlags: [], timestamp: 0,
                            windowNumber: host.window.windowNumber, context: nil, characters: " ",
                            charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49)))
            }
            host.settle()
        }

        /// So that a Space which does nothing in a test below means something.
        func testSpaceReachesWhatHasTheKeyboard() throws {
            wizard.open()
            wizard.callsignDraft = ""
            let host = wizardHost()
            let field = try XCTUnwrap(fields(in: host).first)
            try type("a", in: field, of: host)
            try pressSpace(in: host)
            XCTAssertEqual((host.window.firstResponder as? NSTextView)?.string.last, " ")
        }

        private func fields(in host: OffscreenHost) throws -> [NSTextField] {
            func all(_ view: NSView) -> [NSTextField] {
                ((view as? NSTextField).map { [$0] } ?? []) + view.subviews.flatMap(all)
            }
            return all(try XCTUnwrap(host.window.contentView)).filter(\.isEditable)
        }

        private func type(_ text: String, in field: NSTextField, of host: OffscreenHost) throws {
            XCTAssertTrue(host.window.makeFirstResponder(field))
            let editor = try XCTUnwrap(host.window.firstResponder as? NSTextView)
            editor.selectAll(nil)
            editor.insertText(text, replacementRange: editor.selectedRange())
            host.settle()
        }

        private func has(_ label: String, _ host: OffscreenHost) -> Bool {
            host.elements.contains { $0.label == label }
        }

        private func openHeadsetStep() {
            wait { self.env.deviceMonitor.hasListed }
            wizard.open()
            env.navigation.pane = .setupWizard
            wizard.go(to: .sound)
            wizard.soundKind = .headset
            wizard.headsetInput = ShotStation.inputs[0]
            wizard.headsetOutput = ShotStation.outputs[0]
        }

        /// Not the one the pretend station starts with.
        private static let newCallsign = "N0CALL-T"

        // MARK: - The wizard's keys

        func testReturnStillContinuesTheWizard() throws {
            // With a field being typed in.
            wizard.open()
            let first = wizardHost()
            try type("n0call-t", in: try XCTUnwrap(fields(in: first).first), of: first)
            XCTAssertTrue(try pressReturn(in: first))
            XCTAssertEqual(wizard.current, .sound)
            XCTAssertEqual(env.session.operatorCallsign, Self.newCallsign)

            // With a picker open.
            openHeadsetStep()
            let sound = wizardHost(picking: true)
            XCTAssertTrue(has(ShotStation.inputs[0], sound), "the microphones are listed")
            XCTAssertTrue(try pressReturn(in: sound))
            XCTAssertEqual(wizard.current, .pushToTalk)
        }

        func testEscapeStillLeavesIt() throws {
            for picking in [false, true] {
                openHeadsetStep()
                let host = wizardHost(picking: picking)
                XCTAssertEqual(has(ShotStation.inputs[0], host), picking)
                XCTAssertTrue(try pressEscape(in: host))
                XCTAssertEqual(env.navigation.pane, .call, "picking \(picking)")
                XCTAssertEqual(wizard.current, .sound, "it did not go on")
            }
            wizard.open()
            env.navigation.pane = .setupWizard
            let typing = wizardHost()
            try type("n0call-t", in: try XCTUnwrap(fields(in: typing).first), of: typing)
            XCTAssertEqual(wizard.callsignDraft, Self.newCallsign)
            XCTAssertTrue(try pressEscape(in: typing))
            XCTAssertEqual(env.navigation.pane, .call)
            XCTAssertNotEqual(env.session.operatorCallsign, Self.newCallsign, "nothing was saved")
        }

        // MARK: - What the wizard saves

        /// Every page, opened one after another with its lists open. Neither
        /// Skip nor Continue is pressed.
        func testLookingThroughTheWizardSavesNothing() throws {
            ShotCatalog.savedPasswords(env)
            try env.dmrPasswords.save(ShotCatalog.madeUpPassword, system: "tgif")
            env.session.poll()
            func stored() -> NSDictionary {
                (env.defaults.persistentDomain(forName: env.suiteName) ?? [:]) as NSDictionary
            }
            let before = stored()
            let account = KeychainCredentialStore().load()
            wizard.open()
            wizard.ticked = [.allstar, .echolink, .dstar, .dmr, .nxdn]
            for step in [
                WizardStep.callsign, .sound, .pushToTalk, .networks, .network(.allstar),
                .network(.echolink), .network(.dstar), .network(.dmr), .network(.nxdn), .ready,
            ] {
                wizard.go(to: step)
                _ = wizardHost(picking: true)
            }
            XCTAssertEqual(stored(), before)
            XCTAssertEqual(KeychainCredentialStore().load(), account)
            XCTAssertEqual(env.dmrPasswords.systems(), ["tgif"])
        }

        // MARK: - The sound step

        /// The microphone listened to is the one picked, and only a pick
        /// changes it. The speaker with the microphone's name comes with it.
        func testPickingAMicrophoneListensToItAndPairsItsSpeaker() throws {
            openHeadsetStep()
            env.station.monitorInputs = []
            let host = wizardHost()
            XCTAssertEqual(env.station.monitorInputs, [ShotStation.inputs[0]])
            XCTAssertEqual(try host.element("Microphone").value, ShotStation.inputs[0])
            try requireAstarPicker("Microphone", host)
            try host.press("Microphone")
            XCTAssertEqual(env.station.monitorInputs.count, 1, "opening the list picks nothing")
            XCTAssertEqual(wizard.headsetInput, ShotStation.inputs[0])
            try host.press(ShotStation.inputs[1])
            XCTAssertEqual(wizard.headsetInput, ShotStation.inputs[1])
            XCTAssertEqual(wizard.headsetOutput, ShotStation.outputs[1])
            XCTAssertEqual(env.station.monitorInputs, ShotStation.inputs)
        }

        /// Named and marked when it is not plugged in, asked for when there is
        /// none.
        func testTheDevicePickersSayWhatIsChosen() throws {
            openHeadsetStep()
            wizard.headsetInput = "Old Headset"
            let host = wizardHost()
            XCTAssertEqual(try host.element("Microphone").value, "Old Headset (not connected)")
            wizard.headsetInput = ""
            wizard.headsetOutput = ""
            host.settle()
            XCTAssertEqual(try host.element("Speaker").value, "Choose…")
        }

        /// Until the list of devices has arrived nobody knows what is plugged
        /// in, so the chosen one is offered and not called missing.
        func testADeviceIsNotCalledMissingBeforeTheListArrives() {
            func titles(_ names: [String], _ chosen: String, listed: Bool) -> [String] {
                AstarOption.namedDevices(names, chosen: chosen, listed: listed).map(\.title)
            }
            XCTAssertEqual(titles([], "Headset", listed: false), ["Headset"])
            XCTAssertEqual(titles([], "Headset", listed: true), ["Headset (not connected)"])
            XCTAssertEqual(titles(["Headset"], "Headset", listed: true), ["Headset"])
            XCTAssertEqual(titles([], "", listed: false), [])
            // What is picked is the device's name, whatever it reads as.
            for listed in [false, true] {
                XCTAssertEqual(
                    AstarOption.namedDevices([], chosen: "Headset", listed: listed).map(\.value),
                    ["Headset"])
            }
        }

        // MARK: - Passwords

        /// Dots, empty, and known to a password manager. What is typed is saved
        /// by Continue and by nothing before it.
        func testTheWizardsPasswords() throws {
            for (network, fieldCount) in [(Network.allstar, 1), (.echolink, 2), (.dmr, 2)] {
                env.session.operatorCallsign = ShotCatalog.callsign
                env.session.flushCallsignFollow()
                wizard.open()
                wizard.ticked = [network]
                wizard.go(to: .network(network))
                let host = wizardHost()
                XCTAssertEqual(try fields(in: host).count, fieldCount, "\(network)")
                let secure = try fields(in: host).compactMap { $0 as? NSSecureTextField }
                XCTAssertEqual(secure.map(\.stringValue), [""], "\(network)")
                XCTAssertEqual(secure.map(\.contentType), [.password], "\(network)")
            }
            XCTAssertFalse(env.dmrPasswords.systems().contains("tgif"))
            let host = wizardHost()
            let password = try XCTUnwrap(
                fields(in: host).compactMap { $0 as? NSSecureTextField }.first)
            try type("made-up", in: password, of: host)
            XCTAssertEqual(wizard.dmrPassword, "made-up")
            XCTAssertFalse(env.dmrPasswords.systems().contains(wizard.dmrSystem))
            XCTAssertTrue(try pressReturn(in: host))
            XCTAssertTrue(env.dmrPasswords.systems().contains(wizard.dmrSystem))
            XCTAssertEqual(wizard.dmrPassword, "")
        }

        /// A saved one is only said to be saved, until Change is pressed.
        func testASavedPasswordIsNotShown() throws {
            try env.dmrPasswords.save(ShotCatalog.madeUpPassword, system: "tgif")
            wizard.open()
            wizard.ticked = [.dmr]
            wizard.go(to: .network(.dmr))
            let host = wizardHost()
            XCTAssertEqual(try fields(in: host).filter { $0 is NSSecureTextField }.count, 0)
            let change = try XCTUnwrap(
                host.elements.first { $0.label?.hasPrefix("Change the Password for") == true })
            change.press()
            host.settle()
            let secure = try fields(in: host).compactMap { $0 as? NSSecureTextField }
            XCTAssertEqual(secure.map(\.stringValue), [""])
            try host.press("Keep the saved password")
            XCTAssertEqual(try fields(in: host).filter { $0 is NSSecureTextField }.count, 0)
        }

        // MARK: - Send Picture

        func testSendIsStillAButtonAPersonPresses() throws {
            ShotCatalog.sendOffered(env)
            let sheet = ShotCatalog.openSheet(env)
            wait { sheet.canSend }
            XCTAssertTrue(sheet.canSend)
            var closed = 0
            let host = host(
                size: CGSize(width: 400, height: 900), picking: true,
                SstvSendSheetView(sheet: sheet, onClose: { closed += 1 }))
            func assertNothingSent(_ after: String, line: UInt = #line) {
                // A send is handed to the session's own queue.
                RunLoop.main.run(until: Date().addingTimeInterval(0.1))
                XCTAssertFalse(sheet.isSending, after, line: line)
                XCTAssertEqual(env.station.picturesSent, 0, after, line: line)
            }
            assertNothingSent("drawing it")
            XCTAssertTrue(has("Martin 1", host), "the modes are listed")
            XCTAssertFalse(try pressReturn(in: host))
            assertNothingSent("Return, with the modes listed")
            try pressSpace(in: host)
            assertNothingSent("Space")
            try host.press("Martin 1")
            XCTAssertEqual(sheet.mode?.name, "Martin 1")
            wait { sheet.canSend }
            assertNothingSent("picking a mode")
            try host.press("Fit")
            XCTAssertEqual(sheet.framing, .fit)
            wait { sheet.canSend }
            assertNothingSent("changing the framing")
            XCTAssertFalse(try pressReturn(in: host))
            assertNothingSent("Return, with the list closed")

            XCTAssertEqual(
                try host.element("Send").spoken.help,
                "Keys your transmitter until the picture has been sent")
            // The station here only counts it.
            try host.press("Send")
            wait { self.env.station.picturesSent == 1 }
            XCTAssertEqual(env.station.picturesSent, 1)
        }

        func testEscapeCancelsTheSheetWithItsModesListed() throws {
            ShotCatalog.sendOffered(env)
            let sheet = ShotCatalog.openSheet(env)
            wait { sheet.canSend }
            var closed = 0
            let host = host(
                size: CGSize(width: 400, height: 900), picking: true,
                SstvSendSheetView(sheet: sheet, onClose: { closed += 1 }))
            XCTAssertTrue(has("Martin 1", host))
            XCTAssertTrue(try pressEscape(in: host))
            XCTAssertEqual(closed, 1)
            XCTAssertEqual(env.station.picturesSent, 0)
        }

        // MARK: - The search panes

        func testTheReflectorFilterNarrowsTheList() throws {
            let host = try panel("reflectors-open-light")
            XCTAssertEqual(try host.element("Network filter").value, "All networks")
            XCTAssertTrue(has("XLX000", host))
            XCTAssertTrue(has("Picture Check M17", host))
            try requireAstarPicker("Network filter", host)
            try host.press("Network filter")
            try host.press("M17")
            XCTAssertEqual(try host.element("Network filter").value, "M17")
            XCTAssertFalse(has("XLX000", host))
            XCTAssertTrue(has("Picture Check M17", host))
        }

        /// Its two steps: the reflector, then the module. Neither connects.
        func testChoosingAModuleFillsTheDialField() throws {
            let host = try panel("reflectors-open-light")
            try host.press("Picture Check M17")
            XCTAssertEqual(env.navigation.pane, .reflectors)
            XCTAssertTrue(has("Module A", host))
            try host.press("Back to the reflector list")
            XCTAssertFalse(has("Module A", host))
            try host.press("Picture Check M17")
            try host.press("Module B")
            XCTAssertEqual(env.navigation.pane, .call)
            XCTAssertEqual(env.dialer.target, "M17-002 B")
            XCTAssertEqual(env.session.status, .idle)
        }

        func testClearSearchEmptiesTheField() throws {
            let host = try panel("reflectors-open-light")
            XCTAssertFalse(has("Clear search", host))
            try type("xlx", in: try XCTUnwrap(fields(in: host).first), of: host)
            XCTAssertFalse(has("Picture Check M17", host))
            try host.press("Clear search")
            XCTAssertTrue(has("Picture Check M17", host))
            XCTAssertEqual(try fields(in: host).first?.stringValue, "")
        }

        /// Segments where they fit, and a picker where they don't.
        func testTheStationFilterAndChoose() throws {
            let wide = try panel("echolink-stations-light", width: 800)
            XCTAssertFalse(try wide.element("Choose").isEnabled, "nothing is selected")
            XCTAssertTrue(try wide.element("All").isSelected)
            try wide.press("Conferences")
            XCTAssertTrue(try wide.element("Conferences").isSelected)
            XCTAssertTrue(has("Show stations", wide))
            XCTAssertTrue(wide.elements.contains { $0.value == "1 of 3 stations" })
            XCTAssertEqual(env.navigation.pane, .echolinkStations)

            let narrow = try panel("echolink-stations-light")
            XCTAssertEqual(try narrow.element("Show stations").value, "All")
            try requireAstarPicker("Show stations", narrow)
            try narrow.press("Show stations")
            try narrow.press("Conferences")
            XCTAssertEqual(try narrow.element("Show stations").value, "Conferences")
            XCTAssertTrue(narrow.elements.contains { $0.value == "1 of 3 stations" })
        }

        func testATalkgroupsNameIsFullySpoken() throws {
            var picked: [UInt32] = []
            let host = OffscreenHost {
                DmrTalkgroupSearchView(
                    sections: DmrTalkgroupPicker.sections(
                        published: ShotCatalog.dmrMadeUpTalkgroups, used: [91]),
                    total: 2, credit: nil, onPick: { picked.append($0) })
            }
            try host.press("Talkgroup 91, Test Worldwide")
            XCTAssertEqual(picked, [91])
        }

        // MARK: -

        /// Pressing a stock pop-up would open the system's menu and wait there.
        private func requireAstarPicker(_ name: String, _ host: OffscreenHost) throws {
            let role = try host.element(name).spoken.role
            guard role == NSAccessibility.Role.button.rawValue else {
                XCTFail("\(name) is a stock \(role ?? "control")")
                throw OffscreenHost.NotFound(label: name)
            }
        }
    }
#endif
