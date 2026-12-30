// swift-tools-version: 5.9
// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.
//
// AstarUI — the SwiftUI screens shared by the Mac app and the iPhone app.
// The app targets keep only their shell (entry point, menu bar, windows).
import PackageDescription

let package = Package(
    name: "AstarUI",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [
        .library(name: "AstarUI", targets: ["AstarUI"]),
    ],
    dependencies: [
        .package(path: "../AstarCore"),
        .package(path: "../../../../bindings/astar-station"),
        .package(path: "../../../../bindings/swift-serial"),
    ],
    targets: [
        .target(
            name: "AstarUI",
            dependencies: [
                "AstarCore",
                .product(name: "AstarStation", package: "astar-station"),
                .product(name: "AstarSerial", package: "swift-serial", condition: .when(platforms: [.macOS])),
            ]
        ),
        .testTarget(
            name: "AstarUITests",
            dependencies: [
                "AstarUI",
                .product(name: "AstarTestSupport", package: "AstarCore"),
            ]
        ),
    ]
)
