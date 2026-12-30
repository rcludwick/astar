// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import AstarCore
import SwiftUI

/// A scrolling time-history graph of the TX and RX audio levels (dBFS), beyond
/// the instantaneous meters. The history is `CallMeters.levels`, which the
/// session's 20 Hz poll appends to, and the graph draws its two series as
/// filled line graphs that scroll right-to-left over time. Only this view
/// reads the history, so each tick redraws the graph and nothing else
/// (astar-3e04).
///
/// TX is red and RX is green to match the `LevelMeter` bars in the popover.
/// −60…0 dBFS maps to the graph height; a thin baseline anchors the floor.
struct LevelGraphView: View {
    /// The live session whose meters feed the graph.
    let session: CallSession

    /// A history to draw instead of the live one. `nil` in the app. The
    /// offscreen picture check sets it, because a live history follows the
    /// wall clock and never draws the same picture twice.
    @Environment(\.levelGraphFixedHistory) private var fixedHistory

    private let txColor = AstarColor.transmit
    private let rxColor = AstarColor.receive

    var body: some View {
        // `session.meters` is a constant, so reading it tracks nothing on the
        // session; reading `levels` tracks the history alone.
        let history = fixedHistory?.history ?? session.meters.levels
        ZStack {
            // Thin baseline at the floor.
            HLineShape(fraction: 1, inset: 0.5)
                .stroke(AstarColor.baseline, lineWidth: 1)
            // RX first (drawn underneath), then TX on top.
            series(history.rx, capacity: history.capacity, color: rxColor)
            series(history.tx, capacity: history.capacity, color: txColor)
        }
        // The shapes do not clip on their own; anything past the edge is cut,
        // as it always was.
        .clipped()
        // Drawn as one flat layer, as the old drawing-context view was:
        // labels land on the same pixels and gradients within one level.
        // Mac and iPhone only; Android draws its own (see GraphShapes.swift).
        .drawingGroup()
        .background(
            RoundedRectangle(cornerRadius: AstarRadius.well, style: .continuous)
                .fill(AstarColor.wellFaint)
        )
        .overlay(alignment: .topLeading) { legend }
        .frame(height: 64)
    }

    /// One dBFS series as a filled area under a line across the full width.
    @ViewBuilder
    private func series(_ values: [Float], capacity: Int, color: Color) -> some View {
        LevelSeriesShape(series: values, capacity: capacity, filled: true)
            .fill(
                LinearGradient(
                    colors: [color.opacity(0.35), color.opacity(0.04)],
                    startPoint: .top, endPoint: .bottom))
        LevelSeriesShape(series: values, capacity: capacity, filled: false)
            .stroke(color, style: StrokeStyle(lineWidth: 1.5, lineJoin: .round))
    }

    // MARK: - Legend

    private var legend: some View {
        HStack(spacing: 10) {
            legendChip("TX", txColor)
            legendChip("RX", rxColor)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        // astar-a9c3 F5: decorative — a color key for a drawn graph that has
        // no accessibility representation of its own (F14, out of scope here).
        .accessibilityHidden(true)
    }

    private func legendChip(_ label: String, _ color: Color) -> some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(label)
                .font(.astar(.caption2, .semibold, face: .mono))
                .foregroundStyle(AstarTone.secondary)
        }
    }
}

/// A fixed history for the level graph to draw, for the offscreen picture
/// check. Observable, so a change check can append to it and watch the graph
/// follow.
@Observable
final class LevelGraphFixedHistory {
    var history: LevelHistory

    init(_ history: LevelHistory) {
        self.history = history
    }
}

private struct LevelGraphFixedHistoryKey: EnvironmentKey {
    static let defaultValue: LevelGraphFixedHistory? = nil
}

extension EnvironmentValues {
    /// See `LevelGraphView.fixedHistory`.
    var levelGraphFixedHistory: LevelGraphFixedHistory? {
        get { self[LevelGraphFixedHistoryKey.self] }
        set { self[LevelGraphFixedHistoryKey.self] = newValue }
    }
}

#if DEBUG
    #Preview("Sample data") {
        LevelGraphPreviewHarness()
            .padding()
            .frame(width: 288)
    }

    /// Drives a `LevelGraphView` with a `CallSession` over `NullStation`.
    private struct LevelGraphPreviewHarness: View {
        @State private var session = CallSession(station: NullStation())

        var body: some View {
            LevelGraphView(session: session)
        }
    }
#endif
