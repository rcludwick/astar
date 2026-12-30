// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import XCTest

@testable import AstarCore

final class AstarIconTests: XCTestCase {
    /// `apps/android/icons`, found from where this file is.
    private static let materialFolder: URL = {
        var url = URL(fileURLWithPath: #filePath)
        // AstarIconTests.swift, AstarCoreTests, Tests, AstarCore, Packages, macos.
        for _ in 0..<6 { url.deleteLastPathComponent() }
        return url.appendingPathComponent("android/icons", isDirectory: true)
    }()

    /// The names a stock Mac knows, and the system that first had each one.
    /// The iPhone simulator's tests cannot see the Mac's copy.
    func testEverySFSymbolExistsOnTheFloor() throws {
        let path =
            "/System/Library/CoreServices/CoreGlyphs.bundle/Contents/Resources/name_availability.plist"
        guard let data = FileManager.default.contents(atPath: path) else {
            throw XCTSkip("no SF Symbols availability list at \(path)")
        }
        let list = try XCTUnwrap(
            PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        let symbols = try XCTUnwrap(list["symbols"] as? [String: String])
        let releases = try XCTUnwrap(list["year_to_release"] as? [String: [String: String]])
        for icon in AstarIcon.allCases {
            guard let year = symbols[icon.sfSymbol], let release = releases[year] else {
                XCTFail("\(icon): there is no SF Symbol \(icon.sfSymbol)")
                continue
            }
            for (system, floor) in [("macOS", "14.0"), ("iOS", "17.0")] {
                let first = try XCTUnwrap(release[system])
                XCTAssertNotEqual(
                    first.compare(floor, options: .numeric), .orderedDescending,
                    "\(icon.sfSymbol) needs \(system) \(first), newer than \(floor)")
            }
        }
    }

    func testEveryMaterialIconHasAFile() throws {
        let used = Set(AstarIcon.allCases.map { "ms_\($0.materialSymbol).svg" })
        let there = Set(
            try FileManager.default.contentsOfDirectory(atPath: Self.materialFolder.path)
                .filter { $0.hasSuffix(".svg") })
        XCTAssertEqual(used.subtracting(there), [], "named in the table, no file")
        XCTAssertEqual(there.subtracting(used), [], "a file no icon uses")
    }

    func testFilledSymbolsUseTheFilledMaterialIcon() {
        for icon in AstarIcon.allCases {
            XCTAssertEqual(
                icon.sfSymbol.hasSuffix(".fill"), icon.materialSymbol.hasSuffix("_fill"),
                "\(icon): \(icon.sfSymbol) and \(icon.materialSymbol)")
        }
    }

    func testNoTwoIconsShareAnSFSymbol() {
        let shared = Dictionary(grouping: AstarIcon.allCases, by: \.sfSymbol)
            .filter { $0.value.count > 1 }
        XCTAssertEqual(shared, [:])
    }

    /// SOURCE.md says which file is which icon, and the page tool reads it.
    func testSourceNotesMatchTheTable() throws {
        let notes = try String(
            contentsOf: Self.materialFolder.appendingPathComponent("SOURCE.md"), encoding: .utf8)
        let rows = notes.split(separator: "\n").filter { $0.hasPrefix("| `") }
        XCTAssertEqual(
            rows.map(String.init),
            AstarIcon.allCases.map {
                "| `\($0.rawValue)` | `\($0.sfSymbol)` | `ms_\($0.materialSymbol).svg` |"
            })
    }
}
