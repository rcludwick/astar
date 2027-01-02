// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

#if os(macOS)
    import AstarCore
    import AstarTestSupport
    import SwiftUI
    import XCTest

    @testable import AstarUI

    /// The spectrum's pace and the 3D view's noise floor and colours: what is
    /// stored, how it is read back, and what the drawing does with it.
    @MainActor
    final class Spectrum3DSettingsTests: XCTestCase {
        private var suite = ""
        private var defaults: UserDefaults!

        override func setUp() async throws {
            let scratch = ScratchSuite("spectrum3d")
            suite = scratch.name
            defaults = scratch.defaults
        }

        /// The settings bound the way the views bind them, to this test's
        /// own preferences.
        private var floor: AppStorage<Double> {
            AppStorage(
                wrappedValue: Spectrum3DFloorPref.defaultValue, Spectrum3DFloorPref.key,
                store: defaults)
        }
        private var colors: AppStorage<RidgeColors> {
            AppStorage(wrappedValue: .signal, RidgeColors.key, store: defaults)
        }

        // MARK: - Noise floor

        func testTheFloorStartsAtMinus50() {
            XCTAssertEqual(Spectrum3DFloorPref.key, "ui.spectrum3DFloorDb")
            XCTAssertEqual(Spectrum3DFloorPref.range, -80 ... -30)
            XCTAssertEqual(Spectrum3DFloorPref.step, 5)
            XCTAssertEqual(floor.wrappedValue, -50)
            XCTAssertEqual(RidgeScale.forCall(floor: floor.wrappedValue), .call)
        }

        func testTheFloorIsKeptInItsRange() {
            XCTAssertEqual(
                [-500, -80, -65, -30, 0, .nan].map(Spectrum3DFloorPref.valid),
                [-80, -80, -65, -30, -30, -50])
        }

        /// The number beside the slider is then the one that is drawn.
        func testAFloorBetweenStepsGoesToTheNearestStep() {
            XCTAssertEqual(
                [-47.6, -47, -52.4, -78, -31].map(Spectrum3DFloorPref.valid),
                [-50, -45, -50, -80, -30])
            XCTAssertEqual(RidgeScale.forCall(floor: -47.6), .call)
        }

        func testAStoredFloorReachesTheScale() {
            for (stored, drawn) in [(-80, -80), (-35, -35), (-500, -80), (12, -30)] {
                floor.wrappedValue = Double(stored)
                XCTAssertEqual(defaults.double(forKey: "ui.spectrum3DFloorDb"), Double(stored))
                XCTAssertEqual(
                    RidgeScale.forCall(floor: floor.wrappedValue),
                    RidgeScale(floor: Float(drawn), top: -20))
            }
        }

        func testTheFloorIsWrittenWithAMinusSignAndSpokenInWords() {
            XCTAssertEqual(Spectrum3DFloorPref.shown(-50), "\u{2212}50 dB")
            XCTAssertEqual(Spectrum3DFloorPref.spoken(-50), "-50 decibels")
        }

        // MARK: - Angle

        /// The two keys bound as `RidgeAngle` binds them.
        private var elevation: AppStorage<Double?> {
            AppStorage(SpectrumCameraPref.elevationKey, store: defaults)
        }
        private var turn: AppStorage<Double?> {
            AppStorage(SpectrumCameraPref.turnKey, store: defaults)
        }
        private var camera: RidgeCamera { camera(in: defaults) }
        private func camera(in defaults: UserDefaults) -> RidgeCamera {
            func number(_ key: String) -> Double? {
                SpectrumCameraPref.number(
                    AppStorage<Double?>(key, store: defaults).wrappedValue,
                    storedAs: AppStorage<String?>(key, store: defaults).wrappedValue)
            }
            return SpectrumCameraPref.camera(
                elevation: number(SpectrumCameraPref.elevationKey),
                turn: number(SpectrumCameraPref.turnKey))
        }

        func testAGraphThatWasNeverTurnedIsAtTheStandardAngle() {
            XCTAssertEqual(SpectrumCameraPref.elevationKey, "ui.spectrum3DElevation")
            XCTAssertEqual(SpectrumCameraPref.turnKey, "ui.spectrum3DTurn")
            XCTAssertEqual(camera, .standard)
            // One without the other, as a file can have it.
            defaults.set(60.0, forKey: "ui.spectrum3DElevation")
            XCTAssertEqual(camera, RidgeCamera(elevation: 60, turn: 0))
        }

        func testAStoredAngleIsKeptInItsRange() {
            for (stored, read) in [
                (500, 90), (-5, 0), (90, 90), (0, 0), (33.5, 33.5),
                (.nan, 20), (.infinity, 20), (-.infinity, 20),
            ] as [(Double, Double)] {
                defaults.set(stored, forKey: "ui.spectrum3DElevation")
                XCTAssertEqual(camera, RidgeCamera(elevation: read, turn: 0), "\(stored)")
            }
            defaults.removeObject(forKey: "ui.spectrum3DElevation")
            for (stored, read) in [
                (-300, -45), (300, 45), (-45, -45), (12.5, 12.5),
                (.nan, 0), (.infinity, 0), (-.infinity, 0),
            ] as [(Double, Double)] {
                defaults.set(stored, forKey: "ui.spectrum3DTurn")
                XCTAssertEqual(camera, RidgeCamera(elevation: 20, turn: read), "\(stored)")
            }
        }

        func testAStoredTextIsNoAngle() {
            // The last ones are numbers to Swift, and 0 to the preferences.
            for text in ["steep", "nan", "inf", "-inf", "infinity", "1e999"] {
                defaults.set(text, forKey: "ui.spectrum3DElevation")
                defaults.set(text, forKey: "ui.spectrum3DTurn")
                XCTAssertEqual(camera, .standard, text)
            }
        }

        // MARK: - Colours

        func testTheColoursStartAsGreenAndRed() {
            XCTAssertEqual(RidgeColors.key, "ui.spectrum3DColors")
            XCTAssertEqual(RidgeColors.allCases.map(\.title), ["Green / red", "Rainbow"])
            XCTAssertEqual(colors.wrappedValue, .signal)
        }

        func testColoursAreRememberedAndAnUnknownNameIsGreenAndRed() {
            colors.wrappedValue = .rainbow
            XCTAssertEqual(defaults.string(forKey: "ui.spectrum3DColors"), "rainbow")
            XCTAssertEqual(colors.wrappedValue, .rainbow)
            defaults.set("plaid", forKey: "ui.spectrum3DColors")
            XCTAssertEqual(colors.wrappedValue, .signal)
        }

        // MARK: - Look

        private func look(in defaults: UserDefaults) -> AppStorage<RidgeLook> {
            AppStorage(wrappedValue: .outlines, RidgeLook.key, store: defaults)
        }

        func testTheLookStartsAsOutlines() {
            XCTAssertEqual(RidgeLook.key, "ui.spectrum3DStyle")
            XCTAssertEqual(
                RidgeLook.allCases.map(\.rawValue), ["outlines", "solid", "tinted", "darkLines"])
            XCTAssertEqual(
                RidgeLook.allCases.map(\.title), ["Outlines", "Solid", "Tinted", "Dark lines"])
            XCTAssertEqual(look(in: defaults).wrappedValue, .outlines)
        }

        func testTheLookIsRememberedAndAnUnknownNameIsOutlines() {
            for choice in RidgeLook.allCases {
                look(in: defaults).wrappedValue = choice
                XCTAssertEqual(defaults.string(forKey: "ui.spectrum3DStyle"), choice.rawValue)
                XCTAssertEqual(look(in: defaults).wrappedValue, choice)
            }
            defaults.set("plaid", forKey: "ui.spectrum3DStyle")
            XCTAssertEqual(look(in: defaults).wrappedValue, .outlines)
        }

        func testHowMuchEachLookFillsAndDarkens() {
            XCTAssertEqual(RidgeLook.allCases.map(\.fill), [0, 1, 0.45, 1])
            XCTAssertEqual(RidgeLook.allCases.map(\.lineBrightness), [1, 1, 1, 0.25])
        }

        /// A file from a newer astar can name a look this one doesn't have.
        func testALookFromANewerVersionsFileIsOutlines() throws {
            let target = ScratchSuite("spectrum3d.look").defaults
            func session(_ defaults: UserDefaults) -> CallSession {
                CallSession(
                    station: NullStation(),
                    directoryStore: UserDefaultsNodeDirectoryStore(defaults),
                    userDefaults: defaults)
            }
            for (stored, read) in [("darkLines", RidgeLook.darkLines), ("plaid", .outlines)] {
                defaults.set(stored, forKey: "ui.spectrum3DStyle")
                let archive = ConfigTransfer.archive(
                    sections: [.interface], session: session(defaults),
                    setupStore: UserDefaultsSetupStore(defaults),
                    profileStore: UserDefaultsMicProfileStore(defaults), defaults: defaults)
                ConfigTransfer.apply(
                    try ConfigArchive.decode(try ConfigArchive.encode(archive)),
                    session: session(target), setupStore: UserDefaultsSetupStore(target),
                    profileStore: UserDefaultsMicProfileStore(target), defaults: target)
                XCTAssertEqual(target.string(forKey: "ui.spectrum3DStyle"), stored)
                XCTAssertEqual(look(in: target).wrappedValue, read)
            }
        }

        func testRainbowShowsLoudnessOnly() {
            for strength in [1, 0.85, 0.7] {
                let rainbow = RidgePalette(.rainbow)
                XCTAssertEqual(
                    rainbow.stops(isTransmit: true, strength: strength),
                    rainbow.stops(isTransmit: false, strength: strength))
                let signal = RidgePalette(.signal)
                XCTAssertNotEqual(
                    signal.stops(isTransmit: true, strength: strength),
                    signal.stops(isTransmit: false, strength: strength))
            }
        }

        func testRainbowStopsAreWhereTheyWereChosen() {
            XCTAssertEqual(
                RidgePalette(.rainbow).stops(isTransmit: false, strength: 1).map(\.location),
                [0, 0.2, 0.4, 0.58, 0.76, 0.9, 1])
            XCTAssertEqual(
                RidgePalette(.signal).stops(isTransmit: false, strength: 1).map(\.location),
                [0, 0.25, 0.5, 0.75, 1])
        }

        /// A line has its full strength from 6 % of the scale up. It starts to
        /// show above the thickness of a line lying on the floor.
        func testALineStartsToShowAboveItsOwnThickness() {
            XCTAssertEqual(RidgePalette.fullStrengthAt, 0.06)
            // Half of a line 1.5 points thick, and half a point, out of 96.
            XCTAssertEqual(
                RidgePalette.visibleFrom(depth: 0, width: 1.5, height: 192), 1.25 / 96,
                accuracy: 1e-9)
            for depth in [0.0, 0.5, 1.0] {
                XCTAssertLessThan(
                    RidgePalette.visibleFrom(depth: depth, width: 1.5, height: 192), 0.06)
            }
            XCTAssertEqual(RidgePalette.visibleFrom(depth: 0, width: 1.5, height: 10), 0.06)
            XCTAssertEqual(RidgePalette.visibleFrom(depth: 0, width: 1.5, height: 0), 0.06)
        }

        // MARK: - Appearance

        /// What stands with a 3D graph is dark on every page. In 2D it has
        /// the page's look.
        func testWhatStandsWithA3DGraphIsDark() {
            for (page, is3D, expected) in [
                (ColorScheme.light, true, ColorScheme.dark), (.dark, true, .dark),
                (.light, false, .light), (.dark, false, .dark),
            ] {
                var seen: ColorScheme?
                let view = SchemeReader { seen = $0 }.darkWhen3D(is3D)
                    .environment(\.colorScheme, page)
                _ = ImageRenderer(content: view).cgImage
                XCTAssertEqual(seen, expected, "\(page), 3D \(is3D)")
            }
        }

        private struct SchemeReader: View {
            let read: (ColorScheme) -> Void
            @Environment(\.colorScheme) private var scheme

            var body: some View {
                read(scheme)
                return Color.clear.frame(width: 4, height: 4)
            }
        }

        // MARK: - Pace

        private var updates: AppStorage<Int> {
            AppStorage(
                wrappedValue: SpectrumPace().updatesPerSecond, SpectrumPacePref.updatesKey,
                store: defaults)
        }
        private var seconds: AppStorage<Int> {
            AppStorage(
                wrappedValue: SpectrumPace().seconds, SpectrumPacePref.secondsKey,
                store: defaults)
        }
        private var pace: SpectrumPace {
            SpectrumPace(updatesPerSecond: updates.wrappedValue, seconds: seconds.wrappedValue)
        }

        func testThePaceStartsAtThirtyAndThree() {
            XCTAssertEqual(SpectrumPacePref.updatesKey, "ui.spectrumUpdatesPerSec")
            XCTAssertEqual(SpectrumPacePref.secondsKey, "ui.spectrum3DSeconds")
            XCTAssertEqual(pace, SpectrumPace(updatesPerSecond: 30, seconds: 3))
        }

        func testThePaceIsRememberedAndUnknownNumbersAreTheDefault() {
            updates.wrappedValue = 60
            seconds.wrappedValue = 6
            XCTAssertEqual(defaults.integer(forKey: "ui.spectrumUpdatesPerSec"), 60)
            XCTAssertEqual(defaults.integer(forKey: "ui.spectrum3DSeconds"), 6)
            XCTAssertEqual(pace, SpectrumPace(updatesPerSecond: 60, seconds: 6))
            defaults.set(1000, forKey: "ui.spectrumUpdatesPerSec")
            defaults.set("soon", forKey: "ui.spectrum3DSeconds")
            XCTAssertEqual(pace, SpectrumPace())
        }

        // MARK: - Export

        func testAllAreExported() {
            floor.wrappedValue = -65
            colors.wrappedValue = .rainbow
            look(in: defaults).wrappedValue = .tinted
            updates.wrappedValue = 60
            seconds.wrappedValue = 6
            elevation.wrappedValue = 60
            turn.wrappedValue = -12.5
            let exported = ConfigArchive.interfaceSlice(
                from: defaults.persistentDomain(forName: suite) ?? [:])
            XCTAssertEqual(exported["ui.spectrum3DFloorDb"], .double(-65))
            XCTAssertEqual(exported["ui.spectrum3DColors"], .string("rainbow"))
            XCTAssertEqual(exported["ui.spectrum3DStyle"], .string("tinted"))
            XCTAssertEqual(exported["ui.spectrumUpdatesPerSec"], .int(60))
            XCTAssertEqual(exported["ui.spectrum3DSeconds"], .int(6))
            XCTAssertEqual(exported["ui.spectrum3DElevation"], .double(60))
            XCTAssertEqual(exported["ui.spectrum3DTurn"], .double(-12.5))
            XCTAssertTrue(exported.keys.allSatisfy(ConfigArchive.isImportable(key:)))
            XCTAssertEqual(ConfigVersion.current, 1)
        }

        /// Out to a `.astarconfig` file and into another Mac's preferences.
        /// JSON has one kind of number, so 60.0 comes back as a whole one.
        func testTheAngleGoesThroughAConfigFile() throws {
            let target = ScratchSuite("spectrum3d.import").defaults
            func session(_ defaults: UserDefaults) -> CallSession {
                CallSession(
                    station: NullStation(),
                    directoryStore: UserDefaultsNodeDirectoryStore(defaults),
                    userDefaults: defaults)
            }
            for (stored, read) in [
                ((60, -12.5), (60, -12.5)), ((33.5, 30), (33.5, 30)), ((0, 0), (0, 0)),
                ((500, -300), (90, -45)), ((-5.5, 45.5), (0, 45)),
            ] as [((Double, Double), (Double, Double))] {
                defaults.set(stored.0, forKey: "ui.spectrum3DElevation")
                defaults.set(stored.1, forKey: "ui.spectrum3DTurn")
                let archive = ConfigTransfer.archive(
                    sections: [.interface], session: session(defaults),
                    setupStore: UserDefaultsSetupStore(defaults),
                    profileStore: UserDefaultsMicProfileStore(defaults), defaults: defaults)
                XCTAssertEqual(
                    archive.interface?["ui.spectrum3DElevation"], .double(stored.0))
                XCTAssertEqual(archive.interface?["ui.spectrum3DTurn"], .double(stored.1))
                ConfigTransfer.apply(
                    try ConfigArchive.decode(try ConfigArchive.encode(archive)),
                    session: session(target), setupStore: UserDefaultsSetupStore(target),
                    profileStore: UserDefaultsMicProfileStore(target), defaults: target)
                XCTAssertEqual(
                    target.object(forKey: "ui.spectrum3DElevation") as? Double, stored.0)
                XCTAssertEqual(target.object(forKey: "ui.spectrum3DTurn") as? Double, stored.1)
                XCTAssertEqual(
                    camera(in: target), RidgeCamera(elevation: read.0, turn: read.1), "\(stored)")
            }
        }
    }
#endif
