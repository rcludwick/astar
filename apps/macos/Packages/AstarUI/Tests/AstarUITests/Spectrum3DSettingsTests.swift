// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

#if os(macOS)
    import AstarCore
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
            suite = "astar.spectrum3d.\(UUID().uuidString)"
            defaults = UserDefaults(suiteName: suite)
        }

        override func tearDown() async throws {
            defaults.removePersistentDomain(forName: suite)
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
            updates.wrappedValue = 60
            seconds.wrappedValue = 6
            let exported = ConfigArchive.interfaceSlice(
                from: defaults.persistentDomain(forName: suite) ?? [:])
            XCTAssertEqual(exported["ui.spectrum3DFloorDb"], .double(-65))
            XCTAssertEqual(exported["ui.spectrum3DColors"], .string("rainbow"))
            XCTAssertEqual(exported["ui.spectrumUpdatesPerSec"], .int(60))
            XCTAssertEqual(exported["ui.spectrum3DSeconds"], .int(6))
            XCTAssertTrue(exported.keys.allSatisfy(ConfigArchive.isImportable(key:)))
        }
    }
#endif
