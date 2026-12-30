// swift-tools-version: 5.9
// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.
//
// AstarCore — astar's testable logic layer (no SwiftUI). Holds the CallSession
// view-model that wraps the AstarStation binding behind a poll loop. Depends on
// the engine's own Swift binding at bindings/astar-station; the SwiftUI app depends on
// AstarCore.
import PackageDescription

let package = Package(
    name: "AstarCore",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [
        .library(name: "AstarCore", targets: ["AstarCore"]),
        // Helpers for test targets, here and in AstarUI. The app does not
        // link it.
        .library(name: "AstarTestSupport", targets: ["AstarTestSupport"]),
    ],
    dependencies: [
        // The engine's Swift binding. Its package identity is the directory
        // name ("astar-station"), so products must be named with `package:`.
        .package(path: "../../../../bindings/astar-station"),
    ],
    targets: [
        .target(
            name: "AstarCore",
            dependencies: [.product(name: "AstarStation", package: "astar-station")]
        ),
        .target(name: "AstarTestSupport"),
        .testTarget(
            name: "AstarCoreTests",
            dependencies: ["AstarCore", "AstarTestSupport"],
            // A real exported config, kept verbatim (bar a scrub of the
            // operator's callsign, two of their nodes and the USB adapter's
            // hardware serial) so the v1 format has a fixture no future change
            // can quietly break. See ConfigFixtureTests.
            resources: [.copy("Fixtures")]
        ),
    ]
)
