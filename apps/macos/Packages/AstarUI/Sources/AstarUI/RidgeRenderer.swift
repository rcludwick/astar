// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import SwiftUI

/// What draws the ridges of the 3D spectrum. The two draw the same picture;
/// the GPU does it with much less of the processor's time.
///
/// There is no setting for it. `SpectrumRidges` uses the GPU as soon as it is
/// known to work, and the shapes until then, once the GPU is given up
/// (`RidgeLoss.gpu`), and on a platform with no Metal. A graph that was left
/// turned shows its empty panel until the GPU has been tried, because the
/// shapes can't be turned.
enum RidgeRenderer: Equatable {
    /// Metal (`RidgeMetal.swift`).
    case gpu
    /// SwiftUI shapes (`SpectrumRidgeShape`).
    case shapes

    /// `forced` is the picture checks' and tests' way to say which one. It
    /// cannot bring up a GPU that is not ready.
    static func choose(gpuReady: Bool, forced: RidgeRenderer?) -> RidgeRenderer {
        gpuReady && forced != .shapes ? .gpu : .shapes
    }
}

private struct RidgeRendererKey: EnvironmentKey {
    static let defaultValue: RidgeRenderer? = nil
}

extension EnvironmentValues {
    /// The renderer to use, or `nil`, as in the app, to choose by itself. The
    /// picture checks ask for the shapes, so that their pictures come out the
    /// same on a machine with no GPU.
    var ridgeRenderer: RidgeRenderer? {
        get { self[RidgeRendererKey.self] }
        set { self[RidgeRendererKey.self] = newValue }
    }
}
