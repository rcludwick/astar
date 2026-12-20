// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import XCTest

@testable import AstarCore

/// astar-b52e — export/import of the app's configuration.
///
/// The load-bearing rule: **nothing from the Keychain is ever written to an
/// archive.** The portal password, username and node stay where they are.
final class ConfigArchiveTests: XCTestCase {

    // MARK: - Section ownership

    func testEverySectionKeyBelongsToExactlyOneSection() {
        let defaults: [String: Any] = [
            "audio.inputGain": 0.4, "audio.setups": Data(), "audio.micProfiles": Data(),
            "audio.selectedSetup": "x", "audio.defaultSetup": "y",
            "serial.enabled": true, "m17.callsign": "AJ7HR",
            "m17.audio.txTrim": 1.0, "directory.nodes": Data(),
            "ui.showInDock": true,
        ]
        let settings = Set(ConfigArchive.settingsSlice(from: defaults).keys)
        let interface = Set(ConfigArchive.interfaceSlice(from: defaults).keys)
        XCTAssertTrue(settings.isDisjoint(with: interface))
        // Rig-, directory- and callsign-owned keys are carried by their own
        // typed sections and must not leak into the scalar slices.
        for owned in [
            "audio.setups", "audio.micProfiles", "audio.selectedSetup",
            "audio.defaultSetup", "directory.nodes", "m17.callsign",
        ] {
            XCTAssertFalse(settings.contains(owned), "\(owned) leaked into settings")
            XCTAssertFalse(interface.contains(owned), "\(owned) leaked into interface")
        }
    }

    func testSettingsSliceTakesAudioSerialAndM17Scalars() {
        let defaults: [String: Any] = [
            "audio.inputGain": 0.4, "serial.enabled": true, "m17.audio.txTrim": 1.5,
        ]
        XCTAssertEqual(
            Set(ConfigArchive.settingsSlice(from: defaults).keys),
            ["audio.inputGain", "serial.enabled", "m17.audio.txTrim"])
    }

    func testRadioIDSyncSettingStaysOnThisMac() {
        let defaults: [String: Any] = [
            "radioid.syncEnabled": true, "radioid.interval": "daily", "audio.inputGain": 0.4,
        ]
        XCTAssertEqual(Set(ConfigArchive.settingsSlice(from: defaults).keys), ["audio.inputGain"])
        XCTAssertTrue(ConfigArchive.interfaceSlice(from: defaults).isEmpty)
        XCTAssertFalse(ConfigArchive.isImportable(key: "radioid.syncEnabled"))
        XCTAssertFalse(ConfigArchive.isImportable(key: "radioid.interval"))
    }

    func testInterfaceSliceTakesOnlyUIKeys() {
        let defaults: [String: Any] = [
            "ui.showInDock": true, "ui.network": "allstar", "audio.inputGain": 0.4,
        ]
        XCTAssertEqual(
            Set(ConfigArchive.interfaceSlice(from: defaults).keys),
            ["ui.showInDock", "ui.network"])
    }

    func testForeignKeysAreIgnored() {
        // dictionaryRepresentation() also returns NSGlobalDomain noise.
        let defaults: [String: Any] = [
            "AppleLanguages": ["en"], "NSWindow Frame main": "0 0", "audio.inputGain": 0.4,
        ]
        XCTAssertEqual(Array(ConfigArchive.settingsSlice(from: defaults).keys), ["audio.inputGain"])
        XCTAssertTrue(ConfigArchive.interfaceSlice(from: defaults).isEmpty)
    }

    func testDeadKeysAreNotExported() {
        // audio.wideband is documented dead (astar-e542). Exporting it would
        // propagate cruft into every future import.
        let defaults: [String: Any] = ["audio.wideband": true, "audio.inputGain": 0.4]
        XCTAssertEqual(Array(ConfigArchive.settingsSlice(from: defaults).keys), ["audio.inputGain"])
    }

    func testUnrepresentableValuesAreDroppedNotCrashed() {
        let defaults: [String: Any] = ["audio.weird": Data([1, 2, 3]), "audio.inputGain": 0.4]
        XCTAssertEqual(Array(ConfigArchive.settingsSlice(from: defaults).keys), ["audio.inputGain"])
    }

    // MARK: - Scalar round trip

    func testScalarsSurviveAJSONRoundTrip() throws {
        let defaults: [String: Any] = [
            "audio.inputGain": Double(0.4022594),
            "audio.compression": true,
            "audio.voxHangtimeMS": Int(750),
            "audio.input": "USB Audio Device",
        ]
        let slice = ConfigArchive.settingsSlice(from: defaults)
        let data = try JSONEncoder().encode(slice)
        let back = try JSONDecoder().decode([String: SettingValue].self, from: data)
        XCTAssertEqual(back, slice)
        XCTAssertEqual(back["audio.compression"], .bool(true))
        XCTAssertEqual(back["audio.voxHangtimeMS"], .int(750))
        XCTAssertEqual(back["audio.input"], .string("USB Audio Device"))
    }

    func testBoolIsNotFlattenedToANumber() throws {
        // NSNumber bridging makes this easy to get wrong: a Bool that decodes
        // back as 1 would turn every toggle into a number on import.
        let slice = ConfigArchive.settingsSlice(from: ["audio.compression": true])
        let back = try JSONDecoder().decode(
            [String: SettingValue].self, from: try JSONEncoder().encode(slice))
        XCTAssertEqual(back["audio.compression"], .bool(true))
        XCTAssertNotEqual(back["audio.compression"], .int(1))
    }

    // MARK: - Building an archive

    private func sampleSources() -> ConfigArchive.Sources {
        ConfigArchive.Sources(
            defaults: [
                "audio.inputGain": 0.4, "serial.enabled": true, "ui.showInDock": true,
                "m17.callsign": "AJ7HR",
            ],
            setups: [Setup(id: "s1", name: "UCI150 desk", hardwareProfileID: "uci150")],
            micProfiles: [
                MicProfile(
                    id: "m1", name: "desk", deviceName: "USB Audio Device",
                    characterizationJSON: "{}")
            ],
            selectedSetupID: "s1", defaultSetupID: "s1",
            directory: [NodeEntry(id: "n1", label: "AJ7HR", node: "12345")],
            callsign: "AJ7HR", radioID: "3153591", nxdnRadioID: "1234")
    }

    /// The NXDN id is withheld by the same checkbox as the callsign: it
    /// identifies the operator, so a file shared without the identity section
    /// must not carry it.
    func testTheIdentitySectionCarriesBothRadioIDsOrNeither() {
        let with = ConfigArchive.make(sections: [.callsign], from: sampleSources())
        XCTAssertEqual(with.radioID, "3153591")
        XCTAssertEqual(with.nxdnRadioID, "1234")

        let without = ConfigArchive.make(sections: [.settings], from: sampleSources())
        XCTAssertNil(without.radioID)
        XCTAssertNil(without.nxdnRadioID)
        XCTAssertNil(without.settings?["nxdn.radioId"], "never in a scalar slice")
    }

    /// A v1 file written before the field existed still imports, and reads as
    /// "no NXDN id" rather than as a newer format.
    func testAnArchiveWithNoNXDNIDStillNamesTheIdentitySection() throws {
        let json = #"{"version":1,"exportedAt":"2026-08-01T00:00:00Z","callsign":"AJ7HR"}"#
        let back = try ConfigArchive.decode(Data(json.utf8))
        XCTAssertNil(back.nxdnRadioID)
        XCTAssertEqual(back.presentSections, [.callsign])
    }

    func testAnEmptySelectionProducesAnArchiveWithNoSections() {
        let archive = ConfigArchive.make(sections: [], from: sampleSources())
        XCTAssertNil(archive.rigs)
        XCTAssertNil(archive.directory)
        XCTAssertNil(archive.settings)
        XCTAssertNil(archive.callsign)
        XCTAssertNil(archive.interface)
        XCTAssertEqual(archive.version, ConfigArchive.currentVersion)
    }

    func testRigsSectionCarriesSetupsAndProfiles() {
        let archive = ConfigArchive.make(sections: [.rigs], from: sampleSources())
        XCTAssertEqual(archive.rigs?.setups.map(\.id), ["s1"])
        XCTAssertEqual(archive.rigs?.micProfiles.map(\.id), ["m1"])
        XCTAssertEqual(archive.rigs?.defaultSetupID, "s1")
        XCTAssertNil(archive.directory, "rigs must not drag the directory along")
        XCTAssertNil(archive.settings)
    }

    func testChoosingOneSectionExcludesTheOthers() {
        let archive = ConfigArchive.make(sections: [.directory], from: sampleSources())
        XCTAssertEqual(archive.directory?.map(\.node), ["12345"])
        XCTAssertNil(archive.rigs)
        XCTAssertNil(archive.settings)
        XCTAssertNil(archive.interface)
        XCTAssertNil(archive.callsign)
    }

    func testCallsignIsItsOwnSectionAndNotPartOfSettings() {
        let withCallsign = ConfigArchive.make(sections: [.callsign], from: sampleSources())
        XCTAssertEqual(withCallsign.callsign, "AJ7HR")
        XCTAssertNil(withCallsign.settings)

        let withSettings = ConfigArchive.make(sections: [.settings], from: sampleSources())
        XCTAssertNil(withSettings.callsign)
        XCTAssertNil(withSettings.settings?["m17.callsign"])
    }

    func testEverySectionAtOnce() {
        let archive = ConfigArchive.make(
            sections: Set(ConfigSection.allCases), from: sampleSources())
        XCTAssertNotNil(archive.rigs)
        XCTAssertNotNil(archive.directory)
        XCTAssertNotNil(archive.settings)
        XCTAssertNotNil(archive.interface)
        XCTAssertNotNil(archive.callsign)
    }

    // MARK: - Filtering an archive on the way IN

    func testFilteringKeepsOnlyTheChosenSections() {
        let full = ConfigArchive.make(sections: Set(ConfigSection.allCases), from: sampleSources())
        let only = full.filtered(to: [.directory])
        XCTAssertNotNil(only.directory)
        XCTAssertNil(only.rigs)
        XCTAssertNil(only.settings)
        XCTAssertNil(only.callsign)
        XCTAssertNil(only.interface)
    }

    func testFilteringCannotConjureASectionTheFileLacks() {
        // Ticking "Node directory" for a file that has none must not produce an
        // empty directory that then wipes nothing / imports nothing confusingly.
        let rigsOnly = ConfigArchive.make(sections: [.rigs], from: sampleSources())
        let asked = rigsOnly.filtered(to: Set(ConfigSection.allCases))
        XCTAssertNil(asked.directory)
        XCTAssertNotNil(asked.rigs)
    }

    func testFilteringToNothingLeavesNothing() {
        let full = ConfigArchive.make(sections: Set(ConfigSection.allCases), from: sampleSources())
        XCTAssertTrue(full.filtered(to: []).presentSections.isEmpty)
    }

    func testFilteringPreservesTheEnvelope() {
        let full = ConfigArchive.make(sections: Set(ConfigSection.allCases), from: sampleSources())
        let only = full.filtered(to: [.rigs])
        XCTAssertEqual(only.version, full.version)
        XCTAssertEqual(only.exportedAt, full.exportedAt)
    }

    func testPresentSectionsReportsWhatAFileActuallyHas() {
        let some = ConfigArchive.make(sections: [.rigs, .callsign], from: sampleSources())
        XCTAssertEqual(some.presentSections, [.rigs, .callsign])
    }

    // MARK: - The secret-free contract

    func testNoArchiveEverCarriesCredentials() throws {
        let archive = ConfigArchive.make(
            sections: Set(ConfigSection.allCases), from: sampleSources())
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let json = String(decoding: try encoder.encode(archive), as: UTF8.self).lowercased()
        for forbidden in [
            "portalpass", "portaluser", "portalnode", "password", "secret", "keychain",
        ] {
            XCTAssertFalse(json.contains(forbidden), "archive leaked \(forbidden):\n\(json)")
        }
    }

    func testCredentialKeysInDefaultsWouldStillNotBeExported() {
        // Defence in depth: credentials live in the Keychain, but if anything
        // ever wrote one into the defaults domain it must not ride along.
        let defaults: [String: Any] = [
            "audio.inputGain": 0.4,
            "audio.portalPass": "hunter2",
            "serial.portalPassword": "hunter2",
        ]
        let keys = Set(ConfigArchive.settingsSlice(from: defaults).keys)
        XCTAssertEqual(keys, ["audio.inputGain"])
    }

    // MARK: - Bluetooth PTT

    func testSettingsDetailNamesBluetoothPTT() {
        XCTAssertEqual(
            ConfigSection.settings.detail,
            "Devices, gains, VOX, compression, serial and Bluetooth PTT")
    }

    /// The confirm-press binding is per-Mac and must never travel. The real
    /// binding is `Data`, which `SettingValue` drops on its own. So this domain
    /// also holds a scalar under the same prefix. Without it, the rule that
    /// `blePTT.` is outside every section would go untested.
    func testBluetoothConfirmationsAreNotExported() {
        let defaults: [String: Any] = [
            "audio.txTimeoutSeconds": 120,
            UserDefaultsBluetoothPTTLocalStore.key: Data(#"{"inrico-b02ptt":[]}"#.utf8),
            "blePTT.lastName": "B02PTT-6522",
        ]
        XCTAssertEqual(
            Set(ConfigArchive.settingsSlice(from: defaults).keys), ["audio.txTimeoutSeconds"])
        XCTAssertTrue(ConfigArchive.interfaceSlice(from: defaults).isEmpty)
    }

    /// The same rule against a real defaults domain written by the real store.
    func testBluetoothConfirmationsInARealDomainAreNotExported() throws {
        let name = "astar.tests.archive.bleptt.\(UUID().uuidString)"
        let d = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { d.removePersistentDomain(forName: name) }
        UserDefaultsBluetoothPTTLocalStore(d).confirm(
            BLEConfirmation(
                platformID: try XCTUnwrap(UUID(uuidString: "1B3E5C2A-7D44-4F0B-9A61-2C8E0F5D7A13")),
                advertisedName: "B02PTT-6522",
                confirmedAt: Date(timeIntervalSince1970: 1_791_000_000)),
            deviceID: "inrico-b02ptt")
        d.set(300, forKey: "audio.txTimeoutSeconds")
        d.set("B02PTT-6522", forKey: "blePTT.lastName")

        let keys = Set(ConfigArchive.settingsSlice(from: d.dictionaryRepresentation()).keys)
        let ours: Set<String> = [
            "audio.txTimeoutSeconds", UserDefaultsBluetoothPTTLocalStore.key, "blePTT.lastName",
        ]
        XCTAssertEqual(keys.intersection(ours), ["audio.txTimeoutSeconds"])
    }

    func testExportCarriesSpecInRigs() throws {
        let spec = BluetoothPTTSpec(deviceID: "inrico-b02ptt", preferredName: "B02PTT-6522")
        let rig = Setup(
            id: "s1", name: "Handheld", hardwareProfileID: HardwareProfileRegistry.headsetID,
            serial: .uci150, bluetoothPTT: spec)
        let sources = ConfigArchive.Sources(
            defaults: [
                "audio.txTimeoutSeconds": 300,
                UserDefaultsBluetoothPTTLocalStore.key: Data(#"{"inrico-b02ptt":[]}"#.utf8),
                "blePTT.lastName": "B02PTT-6522",
            ],
            setups: [rig], micProfiles: [], selectedSetupID: "s1", defaultSetupID: "s1",
            directory: [], callsign: nil)

        let data = try ConfigArchive.encode(
            ConfigArchive.make(sections: Set(ConfigSection.allCases), from: sources))
        let back = try ConfigArchive.decode(data)

        XCTAssertEqual(back.rigs?.setups, [rig])
        XCTAssertEqual(back.rigs?.setups.first?.bluetoothPTT, spec)
        XCTAssertEqual(back.settings, ["audio.txTimeoutSeconds": .int(300)])
        XCTAssertEqual(back.version, 1, "an added field is not a new format")
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("blePTT"))
    }

    // MARK: - Archive round trip

    func testArchiveSurvivesAFullJSONRoundTrip() throws {
        let archive = ConfigArchive.make(
            sections: Set(ConfigSection.allCases), from: sampleSources())
        let data = try ConfigArchive.encode(archive)
        let back = try ConfigArchive.decode(data)
        XCTAssertEqual(back.rigs?.setups.map(\.id), ["s1"])
        XCTAssertEqual(back.directory?.map(\.id), ["n1"])
        XCTAssertEqual(back.callsign, "AJ7HR")
        // Both radio IDs travel with the callsign, in the same section and
        // through the same checkbox. Added without moving `ConfigVersion`:
        // an older reader ignores what it does not recognise.
        XCTAssertEqual(back.radioID, "3153591")
        XCTAssertEqual(back.nxdnRadioID, "1234")
        XCTAssertEqual(back.version, 1, "an added field is not a new format")
        XCTAssertEqual(back.settings?["audio.inputGain"], .double(0.4))
        XCTAssertEqual(back.interface?["ui.showInDock"], .bool(true))
    }

    func testEncodedArchiveIsHumanReadable() throws {
        // An exported file is something a user may open, read and email. Setups
        // must not land as an opaque base64 blob the way UserDefaults holds them.
        let data = try ConfigArchive.encode(
            ConfigArchive.make(sections: [.rigs], from: sampleSources()))
        let json = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(json.contains("UCI150 desk"), json)
        XCTAssertTrue(json.contains("\n"), "should be pretty-printed")
    }

    func testARejectedFileFailsCleanly() {
        XCTAssertThrowsError(try ConfigArchive.decode(Data("not json".utf8)))
    }

    func testAFutureVersionIsRefused() throws {
        var archive = ConfigArchive.make(sections: [.rigs], from: sampleSources())
        archive.version = ConfigArchive.currentVersion + 1
        let data = try JSONEncoder().encode(archive)
        XCTAssertThrowsError(try ConfigArchive.decode(data)) { error in
            XCTAssertTrue(
                "\(error)".lowercased().contains("newer"), "unhelpful error: \(error)")
        }
    }

    func testPacketLogKeysAreNotExported() {
        var sources = sampleSources()
        sources.defaults["recording.packetLogDebugMode"] = true
        sources.defaults["recording.packetLogFolder"] = "/Users/me/Packet Logs"
        sources.defaults["recording.packetLogMaxBytes"] = 2_000_000_000
        let archive = ConfigArchive.make(sections: Set(ConfigSection.allCases), from: sources)
        let keys = Set(
            (archive.settings ?? [:]).keys.map { $0 } + (archive.interface ?? [:]).keys.map { $0 })
        XCTAssertFalse(keys.contains { $0.hasPrefix("recording.packetLog") })
    }

    func testPacketLogKeysAreRefusedOnImport() {
        for key in [
            "recording.packetLog", "recording.packetLogDebugMode", "recording.packetLogFolder",
            "recording.packetLogMaxBytes",
        ] {
            XCTAssertFalse(ConfigArchive.isImportable(key: key), key)
        }
        XCTAssertTrue(ConfigArchive.isImportable(key: "audio.inputGain"))

        let suite = "astar.tests.archive.pl.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        var archive = ConfigArchive.make(sections: [.settings], from: sampleSources())
        archive.settings = (archive.settings ?? [:]).merging([
            "recording.packetLogDebugMode": .bool(true)
        ]) { $1 }
        ConfigTransfer.apply(
            archive,
            session: CallSession(
                station: NullStation(), userDefaults: defaults),
            setupStore: UserDefaultsSetupStore(defaults),
            profileStore: UserDefaultsMicProfileStore(defaults), defaults: defaults)
        XCTAssertFalse(UserDefaultsRecordingSettingsStore(defaults).load().debugMode)
    }

    func testSstvKeysAreNotExported() {
        var sources = sampleSources()
        sources.defaults["sstv.enabled"] = false
        sources.defaults["sstv.folder"] = "/Users/me/SSTV"
        sources.defaults["sstv.send.shown"] = true
        sources.defaults["sstv.send.mode"] = "Martin 1"
        let archive = ConfigArchive.make(sections: Set(ConfigSection.allCases), from: sources)
        let keys = Set(
            (archive.settings ?? [:]).keys.map { $0 } + (archive.interface ?? [:]).keys.map { $0 })
        XCTAssertFalse(keys.contains { $0.hasPrefix("sstv.") })
    }

    func testSstvKeysAreRefusedOnImport() {
        for key in ["sstv.enabled", "sstv.folder", "sstv.send.shown", "sstv.send.mode"] {
            XCTAssertFalse(ConfigArchive.isImportable(key: key), key)
        }

        let suite = "astar.tests.archive.sstv.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        var archive = ConfigArchive.make(sections: [.settings], from: sampleSources())
        archive.settings = (archive.settings ?? [:]).merging([
            "sstv.folder": .string("/tmp/planted"),
            "sstv.send.shown": .bool(true),
        ]) { $1 }
        ConfigTransfer.apply(
            archive,
            session: CallSession(
                station: NullStation(), userDefaults: defaults),
            setupStore: UserDefaultsSetupStore(defaults),
            profileStore: UserDefaultsMicProfileStore(defaults), defaults: defaults)
        XCTAssertNil(defaults.object(forKey: "sstv.folder"), "a file cannot plant a folder")
        XCTAssertNil(
            defaults.object(forKey: "sstv.send.shown"), "a file cannot turn sending on")
        XCTAssertFalse(UserDefaultsSstvSettingsStore(defaults).load().sendShown)
        XCTAssertEqual(
            UserDefaultsSstvSettingsStore(defaults).load().folder, SstvSettings.defaultFolder)
    }

    func testUsedTalkgroupsAreNotExported() {
        let suite = "astar.tests.archive.dmrused.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        DmrUsedTalkgroups(defaults: defaults).record(91, system: "freedmr-network")
        var sources = sampleSources()
        sources.defaults["dmr.usedTalkgroups"] = ["freedmr-network": [91]]
        sources.defaults["dmr.radioId"] = "3153591"
        let archive = ConfigArchive.make(sections: Set(ConfigSection.allCases), from: sources)
        let keys = Set(
            (archive.settings ?? [:]).keys.map { $0 } + (archive.interface ?? [:]).keys.map { $0 })
        XCTAssertFalse(keys.contains("dmr.usedTalkgroups"))
        XCTAssertFalse(keys.contains { $0.hasPrefix("dmr.usedTalkgroups") })
    }

    func testUsedTalkgroupsAreRefusedOnImport() {
        XCTAssertFalse(ConfigArchive.isImportable(key: "dmr.usedTalkgroups"))
        XCTAssertTrue(ConfigArchive.isImportable(key: "audio.inputGain"))

        let suite = "astar.tests.archive.dmrused2.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        var archive = ConfigArchive.make(sections: [.settings], from: sampleSources())
        archive.settings = (archive.settings ?? [:]).merging([
            "dmr.usedTalkgroups": .string("planted")
        ]) { $1 }
        ConfigTransfer.apply(
            archive,
            session: CallSession(
                station: NullStation(), userDefaults: defaults),
            setupStore: UserDefaultsSetupStore(defaults),
            profileStore: UserDefaultsMicProfileStore(defaults), defaults: defaults)
        XCTAssertNil(defaults.object(forKey: "dmr.usedTalkgroups"))
        XCTAssertEqual(DmrUsedTalkgroups(defaults: defaults).used(system: "freedmr-network"), [])
    }
}
