// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import Foundation
import SwiftUI
import simd

/// The angle the 3D spectrum is looked at from.
///
/// Think of the graph as a table with the sound standing on it. The elevation
/// says how high above the table the eye is, and the turn how far the table is
/// turned round.
struct RidgeCamera: Equatable {
    /// From level with the floor to straight above it, in degrees.
    static let elevations = 0.0...90.0
    /// To the left and to the right, in degrees.
    static let turns = -45.0...45.0

    /// The angle the graph is drawn at when nobody has turned it.
    static let standard = RidgeCamera()

    /// How far above the floor, in degrees.
    var elevation = 20.0
    /// How far the front edge is turned to the right, in degrees.
    var turn = 0.0

    var isStandard: Bool { self == .standard }

    /// Up to here, in degrees, the ridges look as tall as at the standard
    /// angle. Above it the graph turns into a map.
    static let sinking = 80.0
    /// From here on it is read like one, though it is only flat at the top.
    static let map = 88.0

    /// How much of the sound's own colour the surface between the lines has:
    /// none up to `sinking`, where it only hides what is behind it, and all
    /// from `map`.
    var surfaceColor: Double {
        let part = min(1, max(0, (elevation - Self.sinking) / (Self.map - Self.sinking)))
        return part * part * (3 - 2 * part)
    }

    /// How much the depth of a line changes within its width, 0 to 1, as if it
    /// were painted on an upright wall. Low down that isn't needed, so it
    /// begins at the standard angle, and the picture doesn't jump when it is
    /// turned away from there. By 40 degrees the ridges are so tall that it is.
    /// From straight above nothing upright is seen.
    var lineDepth: Double {
        min(1, max(0, (elevation - Self.standard.elevation) / 20)) * (1 - surfaceColor)
    }

    /// How strong the marks of a level are. On a map a level can't be seen,
    /// so they fade out on the way there.
    var levelMarkOpacity: Double {
        min(1, max(0, (Self.map - elevation) / (Self.map - Self.sinking)))
    }
}

extension RidgeCamera {
    /// The nearest angle the graph can be drawn from. What is not a number, or
    /// is endless, is taken for the standard one's.
    init(nearestElevation elevation: Double, turn: Double) {
        func nearest(
            _ degrees: Double, in range: ClosedRange<Double>, or standard: Double
        ) -> Double {
            guard degrees.isFinite else { return standard }
            return min(range.upperBound, max(range.lowerBound, degrees))
        }
        self.init(
            elevation: nearest(elevation, in: Self.elevations, or: Self.standard.elevation),
            turn: nearest(turn, in: Self.turns, or: Self.standard.turn))
    }
}

private struct RidgeCameraKey: EnvironmentKey {
    static let defaultValue: RidgeCamera? = nil
}

extension EnvironmentValues {
    /// The angle to look at the 3D spectrum from, or `nil`, as in the app, for
    /// the one it was turned to. Set by the tests only. It works only where
    /// the GPU draws.
    var ridgeCamera: RidgeCamera? {
        get { self[RidgeCameraKey.self] }
        set { self[RidgeCameraKey.self] = newValue }
    }
}

/// Where a camera puts the sound on the picture.
///
/// The sound stands in a box. `along`, 0 to 1, is the place across a ridge;
/// `age`, 0 to 1, how far back it is, which is `RidgeGeometry.depth`; and
/// `level`, 0 to 1, how loud it is on the scale. Places on the picture are
/// fractions of its width and height, with y counted down from the top. At
/// every angle the box fills the same part of the picture.
///
/// The camera is one with a shift lens, as architects use: it looks straight
/// ahead and still sees the floor from above, so what stands upright is
/// upright on the picture. That is what `RidgeGeometry.frame` draws, and at
/// the standard angle the two agree.
struct RidgeProjection: Equatable {
    static let standard = RidgeProjection(.standard)

    /// How high the loudest sound stands at the standard angle and below it,
    /// where the floor is 1 wide and 1 deep.
    private static let usual = tan(radians(RidgeCamera.standard.elevation)) / 1.05

    /// How high the loudest sound stands. Seen from higher up, something
    /// upright looks shorter, and the ridges would sink into the floor. So
    /// they grow as the camera rises, and look as tall as at the standard
    /// angle up to `RidgeCamera.sinking`. From there they look lower, until the
    /// graph is a map at the top, where no height is seen.
    let tall: Double

    /// The part of the picture the box fills, from its top to its bottom.
    private static let top = 0.12
    static let bottom = 0.84

    let camera: RidgeCamera

    /// The strength of the perspective: how much smaller things get with
    /// distance. From straight above it is 0, so the floor is a rectangle.
    let perspective: Double

    private let elevation: (sin: Double, cos: Double)
    private let turn: (sin: Double, cos: Double)
    /// What the box's corners span before it is fitted to the picture.
    private let low: SIMD2<Double>
    private let span: SIMD2<Double>

    init(_ camera: RidgeCamera) {
        self.camera = camera
        let (up, round) = (Self.radians(camera.elevation), Self.radians(camera.turn))
        elevation = (sin(up), cos(up))
        turn = (sin(round), cos(round))
        perspective = 0.5 * elevation.cos / cos(Self.radians(RidgeCamera.standard.elevation))
        let tall = Self.tall(elevation: camera.elevation, perspective: perspective)
        self.tall = tall

        var low = SIMD2(repeating: Double.infinity)
        var high = -low
        for corner in 0..<8 {
            let seen = Self.seen(
                SIMD3(
                    corner & 1 == 0 ? -0.5 : 0.5, corner & 2 == 0 ? -0.5 : 0.5,
                    corner & 4 == 0 ? 0 : tall),
                elevation, turn, perspective)
            let place = SIMD2(seen.x, seen.y) / seen.z
            low = simd_min(low, place)
            high = simd_max(high, place)
        }
        self.low = low
        span = high - low
    }

    static func == (a: RidgeProjection, b: RidgeProjection) -> Bool { a.camera == b.camera }

    private static func tall(elevation: Double, perspective: Double) -> Double {
        let (sinking, above) = (RidgeCamera.sinking, RidgeCamera.elevations.upperBound)
        guard elevation > RidgeCamera.standard.elevation, elevation < above else { return usual }
        // The part of the box's height on the picture that the loudest sound
        // covers at the front edge: 1.25 / 1.8 at the standard angle, where
        // the perspective is 0.5.
        let part = max(0, (elevation - sinking) / (above - sinking))
        let covered = 1.25 / 1.8 * (1 - part * part * (3 - 2 * part))
        // As high as this, it covers that much from here. It is never lower than
        // usual: from above no height is seen, but the depth is made of it.
        let (near, far) = (1 - perspective / 2, 1 + perspective / 2)
        return max(usual, covered * tan(radians(elevation)) / (far - covered * near))
    }

    private static func radians(_ degrees: Double) -> Double { degrees * .pi / 180 }

    /// A place in the box as the camera sees it: to the right, up, and what
    /// both are still to be divided by, which grows with the distance. `at` is
    /// its place across the floor and back along it, from the floor's middle,
    /// and its height.
    private static func seen(
        _ at: SIMD3<Double>, _ elevation: (sin: Double, cos: Double),
        _ turn: (sin: Double, cos: Double), _ perspective: Double
    ) -> SIMD3<Double> {
        let back = at.x * turn.sin + at.y * turn.cos
        return SIMD3(
            at.x * turn.cos - at.y * turn.sin, back * elevation.sin + at.z * elevation.cos,
            1 + perspective * back)
    }

    /// How far back on the floor sound of `age` stands: -0.5 at the front edge
    /// and 0.5 at the back one.
    ///
    /// Equal times are equally far apart on the picture as long as the graph
    /// is not turned, so on the floor they are farther apart at the back.
    func floorPlace(age: Double) -> Double {
        let half = perspective / 2
        return (1 - half) * age / ((1 + half) - perspective * age) - 0.5
    }

    func point(along: Double, age: Double, level: Double) -> CGPoint {
        let seen = Self.seen(
            SIMD3(along - 0.5, floorPlace(age: age), level * tall), elevation, turn,
            perspective)
        let place = (SIMD2(seen.x, seen.y) / seen.z - low) / span
        return CGPoint(x: place.x, y: Self.bottom - place.y * (Self.bottom - Self.top))
    }

    /// How much nearer to the eye the loudest sound comes than at the standard
    /// angle, because it stands taller.
    private var grown: Double { (tall - Self.usual) * elevation.sin }

    /// What a depth of 1 is in `matrix`, where the floor is 1 deep. The depth
    /// has to end at 1, so it is measured in larger steps when the ridges are
    /// taller. Near the top they are ten times as tall as the floor is deep.
    var depthUnit: Double { 4 + 1.4 * grown }

    /// The same for the GPU, with the depth that decides what hides what: the
    /// four columns of a matrix from (across, back, height, 1), measured as in
    /// `seen`, to Metal's clip space. The depth is at least 0.158, and grows
    /// away from the eye along every line of sight.
    var matrix: [SIMD4<Float>] {
        // What each row of the matrix takes of (across, back, height, 1).
        let right = SIMD4(turn.cos, -turn.sin, 0, 0)
        let back = SIMD4(turn.sin, turn.cos, 0, 0)
        let height = SIMD4(0.0, 0, 1, 0)
        let one = SIMD4(0.0, 0, 0, 1)

        let w = one + back * perspective
        let up = back * elevation.sin + height * elevation.cos
        let x = (right - w * low.x) * (2 / span.x) - w
        let y =
            (up - w * low.y) * (2 * (Self.bottom - Self.top) / span.y)
            + w * (1 - 2 * Self.bottom)
        // Taller ridges come nearer to the eye: step back by a little more than
        // that.
        let room = 1.2 + 1.25 * grown
        let z = (one * room + back * elevation.cos - height * elevation.sin) / depthUnit
        return (0..<4).map { SIMD4<Float>(SIMD4(x[$0], y[$0], z[$0], w[$0])) }
    }
}
