// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import CoreGraphics
import XCTest
import simd

@testable import AstarUI

/// Where the 3D spectrum's camera puts things on the picture.
final class RidgeCameraTests: XCTestCase {
    private static let tenths = (0...10).map { Double($0) / 10 }

    /// Every 5 degrees of both ranges.
    private static let cameras: [RidgeCamera] = stride(from: 0.0, through: 90, by: 5).flatMap {
        elevation in
        stride(from: -45.0, through: 45, by: 5).map {
            RidgeCamera(elevation: elevation, turn: $0)
        }
    }

    private func check(
        _ point: CGPoint, _ x: Double, _ y: Double, accuracy: Double, _ what: String = "",
        line: UInt = #line
    ) {
        XCTAssertEqual(point.x, x, accuracy: accuracy, "x \(what)", line: line)
        XCTAssertEqual(point.y, y, accuracy: accuracy, "y \(what)", line: line)
    }

    func testTheStandardCameraIsTodaysPicture() {
        XCTAssertTrue(RidgeCamera.standard.isStandard)
        XCTAssertFalse(RidgeCamera(elevation: 20.001).isStandard)
        XCTAssertFalse(RidgeCamera(turn: -0.001).isStandard)
        for age in Self.tenths {
            let frame = RidgeGeometry.frame(depth: age)
            for along in Self.tenths {
                for level in Self.tenths {
                    check(
                        RidgeProjection.standard.point(along: along, age: age, level: level),
                        frame.left + frame.width * along, frame.baseline - frame.height * level,
                        accuracy: 1e-9, "\(along) \(age) \(level)")
                }
            }
        }
    }

    func testTheBoxAlwaysFitsTheFrame() {
        for camera in Self.cameras {
            let projection = RidgeProjection(camera)
            var corners: [CGPoint] = []
            for along in [0.0, 1] {
                for age in [0.0, 1] {
                    for level in [0.0, 1] {
                        corners.append(projection.point(along: along, age: age, level: level))
                    }
                }
            }
            let (x, y) = (corners.map(\.x), corners.map(\.y))
            XCTAssertEqual(x.min()!, 0, accuracy: 1e-9, "\(camera)")
            XCTAssertEqual(x.max()!, 1, accuracy: 1e-9, "\(camera)")
            XCTAssertEqual(y.min()!, 0.12, accuracy: 1e-9, "\(camera)")
            XCTAssertEqual(y.max()!, 0.84, accuracy: 1e-9, "\(camera)")
        }
    }

    func testFromStraightAboveItIsARectangle() {
        let above = RidgeProjection(RidgeCamera(elevation: 90))
        for level in [0.0, 1] {
            check(above.point(along: 0.3, age: 0.5, level: level), 0.3, 0.48, accuracy: 1e-9)
        }
    }

    func testFromTheFloorsLevelTheFloorIsALine() {
        let level = RidgeProjection(RidgeCamera(elevation: 0))
        for along in Self.tenths {
            for age in Self.tenths {
                XCTAssertEqual(
                    level.point(along: along, age: age, level: 0).y, 0.84, accuracy: 1e-9)
            }
        }
    }

    func testTurningRightTakesTheFrontEdgeRight() {
        let right = RidgeProjection(RidgeCamera(turn: 45))
        let left = RidgeProjection(RidgeCamera(turn: -45))
        check(right.point(along: 0, age: 0, level: 0), 0.5, 0.84, accuracy: 0.001)
        check(right.point(along: 1, age: 0, level: 0), 1, 0.501, accuracy: 0.001)
        for along in Self.tenths {
            for age in Self.tenths {
                for level in Self.tenths {
                    let mirrored = left.point(along: 1 - along, age: age, level: level)
                    check(
                        right.point(along: along, age: age, level: level),
                        1 - mirrored.x, mirrored.y, accuracy: 1e-9)
                }
            }
        }
    }

    func testARidgeRunsFromLeftToRight() {
        for camera in Self.cameras {
            let projection = RidgeProjection(camera)
            for age in Self.tenths {
                for level in [0.0, 1] {
                    let x = Self.tenths.map {
                        projection.point(along: $0, age: age, level: level).x
                    }
                    XCTAssertTrue(zip(x, x.dropFirst()).allSatisfy(<), "\(camera) \(age)")
                }
            }
        }
    }

    /// `(x, z, h)` through the matrix, before the division.
    private func clip(_ matrix: [SIMD4<Float>], _ at: SIMD3<Double>) -> SIMD4<Double> {
        let columns = matrix.map { SIMD4<Double>($0) }
        return columns[0] * at.x + columns[1] * at.y + columns[2] * at.z + columns[3]
    }

    func testLinesStandUprightOnlyWhereTheyAreTall() {
        let depths = [0.0, 20, 30, 40, 60, 80, 84, 88, 90].map {
            RidgeCamera(elevation: $0).lineDepth
        }
        XCTAssertEqual(depths, [0, 0, 0.5, 1, 1, 1, 0.5, 0, 0])
    }

    /// The shader draws the live line up to 0.14 nearer than it is, and what
    /// comes out below 0 is cut off. What is beyond 1 is cut off too. The
    /// ridges are tallest between 80 degrees and the top, so look closely there.
    func testNothingIsCutOffNearOrFar() {
        for elevation in stride(from: 0.0, through: 90, by: 0.5) {
            for turn in [-45.0, -20, 0, 30, 45] {
                let camera = RidgeCamera(elevation: elevation, turn: turn)
                let projection = RidgeProjection(camera)
                for across in [-0.5, 0.5] {
                    for back in [-0.5, 0.5] {
                        for height in [0, projection.tall] {
                            let at = clip(projection.matrix, SIMD3(across, back, height))
                            XCTAssertGreaterThan(at.z / at.w, 0.142, "\(camera)")
                            XCTAssertLessThan(at.z / at.w, 0.98, "\(camera)")
                        }
                    }
                }
            }
        }
    }

    /// Two points on one line of sight: they fall on the same place of the
    /// picture, and the one farther from the eye has the larger depth.
    func testDepthGrowsAwayFromTheEye() {
        for camera in Self.cameras {
            let projection = RidgeProjection(camera)
            let matrix = projection.matrix
            let tall = projection.tall
            let (elevation, turn) = (camera.elevation * .pi / 180, camera.turn * .pi / 180)
            let q = 0.5 * cos(elevation) / cos(20 * .pi / 180)
            var pairs = 0
            for along in Self.tenths {
                for age in Self.tenths {
                    for level in Self.tenths {
                        let near = SIMD3(
                            along - 0.5, projection.floorPlace(age: age), level * tall)
                        let depth = clip(matrix, near)
                        XCTAssertTrue((0...1).contains(depth.z / depth.w), "\(camera) \(near)")

                        // Away from the eye, in the camera's own directions:
                        // to the right, back and up.
                        let u = near.x * cos(turn) - near.y * sin(turn)
                        let v = near.x * sin(turn) + near.y * cos(turn)
                        let away = SIMD3(
                            q * u * cos(elevation), (1 + q * v) * cos(elevation),
                            q * near.z * cos(elevation) - sin(elevation))
                        let far =
                            near + 0.05
                            * SIMD3(
                                away.x * cos(turn) + away.y * sin(turn),
                                away.y * cos(turn) - away.x * sin(turn), away.z)
                        guard abs(far.x) <= 0.5, abs(far.y) <= 0.5, (0...tall).contains(far.z)
                        else { continue }
                        pairs += 1
                        let farther = clip(matrix, far)
                        XCTAssertEqual(farther.x / farther.w, depth.x / depth.w, accuracy: 1e-5)
                        XCTAssertEqual(farther.y / farther.w, depth.y / depth.w, accuracy: 1e-5)
                        XCTAssertGreaterThan(
                            farther.z / farther.w, depth.z / depth.w + 1e-3, "\(camera) \(near)")
                    }
                }
            }
            XCTAssertGreaterThan(pairs, 100, "\(camera)")
        }
    }

    func testTheMatrixAgreesWithThePoint() {
        for camera in Self.cameras {
            let projection = RidgeProjection(camera)
            let matrix = projection.matrix
            for along in Self.tenths {
                for age in Self.tenths {
                    for level in [0.0, 0.5, 1] {
                        let at = clip(
                            matrix,
                            SIMD3(
                                along - 0.5, projection.floorPlace(age: age),
                                level * projection.tall))
                        check(
                            projection.point(along: along, age: age, level: level),
                            (at.x / at.w + 1) / 2, (1 - at.y / at.w) / 2, accuracy: 1e-5,
                            "\(camera)")
                    }
                }
            }
        }
    }

    /// The surface has the floor's colour up to 80 degrees, and its own from
    /// 88.
    func testTheSurfaceTakesOnColourNearTheTop() {
        let seen = [0.0, 20, 60, 80, 84, 88, 90].map { RidgeCamera(elevation: $0).surfaceColor }
        for (seen, expected) in zip(seen, [0, 0, 0, 0, 0.5, 1, 1]) {
            XCTAssertEqual(seen, expected, accuracy: 1e-12)
        }
    }

    /// How tall the loudest sound looks at the front edge, as a part of the
    /// picture's height.
    private func looks(_ elevation: Double) -> Double {
        let projection = RidgeProjection(RidgeCamera(elevation: elevation))
        return projection.point(along: 0.5, age: 0, level: 0).y
            - projection.point(along: 0.5, age: 0, level: 1).y
    }

    /// Up to 80 degrees the ridges look as tall as at the standard angle. From
    /// there they sink steadily, without a jump, and are flat from above.
    func testRidgesStayTallUpToEightyDegrees() {
        for elevation in 20...80 {
            XCTAssertEqual(looks(Double(elevation)), looks(20), accuracy: 1e-9, "\(elevation)")
        }
        XCTAssertEqual(looks(90), 0, accuracy: 1e-9)
        let tall = (80...90).map { looks(Double($0)) }
        for (lower, higher) in zip(tall, tall.dropFirst()) {
            XCTAssertLessThan(higher, lower)
            XCTAssertLessThan(lower - higher, 0.09)
        }
        XCTAssertEqual(looks(89.999), looks(90), accuracy: 1e-4)
    }
}
