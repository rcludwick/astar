// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import AstarCore
import SwiftUI

/// The shared look of the in-call control row: push-to-talk (and the VOX,
/// listen-only and receive-only blocks that stand in its place), Record and
/// Disconnect.
///
/// The row's height is set here once, rather than grown from each control's
/// content. Padding alone let the content decide: the Disconnect button's
/// `phone.down.fill` symbol is only 8 pt tall, so it came out at 28 pt while a
/// line of text or the taller `record.circle` came out at 35 pt. Disconnect
/// was the one that looked right, so 28 pt is its natural height, and every
/// control now stands at least that tall whatever its label or clock says.
/// A label that wraps at a narrow window grows rather than spilling out.
struct CallControlChrome: ViewModifier {
    var fill: Color

    @Environment(\.dynamicTypeSize) private var textSize

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: AstarRadius.card, style: .continuous)
        content
            .font(.astar(.callout, .semibold))
            // Room around words that are as tall as the face, or taller.
            .padding(.vertical, textSize.isAboveUsual ? 6 : 0)
            .frame(minHeight: Self.height(at: textSize))
            .background(fill, in: shape)
            .contentShape(shape)
    }

    /// On an iPhone with larger text the face itself is as tall as a finger
    /// needs.
    static func height(at textSize: DynamicTypeSize) -> CGFloat {
        textSize.isAboveUsual
            ? max(AstarMetrics.touchTarget, AstarMetrics.inCallHeight) : AstarMetrics.inCallHeight
    }
}

/// Where a button in the row answers a finger above and below its face.
private struct CallControlReach: ViewModifier {
    @Environment(\.dynamicTypeSize) private var textSize

    func body(content: Content) -> some View {
        let spare = AstarMetrics.touchTarget - CallControlChrome.height(at: textSize)
        content.padding(.vertical, -max(0, spare) / 2)
    }
}

extension View {
    /// Font, height, fill and hit shape of one in-call control.
    func callControlChrome(fill: Color) -> some View {
        modifier(CallControlChrome(fill: fill))
    }

    /// A button in the row, whose label wears the chrome. On the iPhone it
    /// answers a finger above and below its face too, in the padding the row
    /// has there, so the row stays as tall as it looks.
    func callControlButton() -> some View {
        astarButton(.quiet).modifier(CallControlReach())
    }
}

/// The speaker monitor's mute button, between the packet capture button
/// and Disconnect. It exists only while a monitor device is set (Quick
/// settings → Speaker → Monitor); otherwise its body is empty.
///
/// On, it is `speaker.wave.2`; muted, a greyed `speaker.slash`. The glyph
/// carries the state, so colour is never the only signal, and orange
/// stays the packet capture button's.
/// Mute is live-only: the monitor stream stays open, so unmuting is
/// instant, and nothing is saved.
///
/// It does not wait for the call to be answered: the monitor plays
/// whatever reaches the output, so it can be silenced while dialling too.
struct MonitorMuteButton: View {
    @Environment(CallSession.self) private var session
    /// The saved monitor device (`AudioSettings.monitor`), read straight
    /// from its key so the button appears and vanishes with the picker.
    @AppStorage("audio.monitor") private var monitorDevice: String?
    @ScaledMetric(relativeTo: .callout) private var glyphWidth: CGFloat = 18

    var body: some View {
        if monitorDevice != nil {
            let muted = session.monitorMuted
            Button {
                try? session.setMonitorMuted(!muted)
            } label: {
                AstarIconView(muted ? .speakerOff : .speakerOn)
                    .foregroundStyle(muted ? AstarColor.secondary : AstarColor.primary)
                    // Both glyphs in one fixed box, so the button keeps
                    // its width when the waves disappear.
                    .frame(width: glyphWidth)
                    .padding(.horizontal, 12)
                    .callControlChrome(fill: AstarColor.control)
            }
            .callControlButton()
            .astarAnimation(.easeOut(duration: 0.12), value: muted)
            .help(muted ? "Unmute the monitor speaker" : "Mute the monitor speaker")
            .accessibilityLabel("Monitor speaker")
            .accessibilityValue(muted ? "Muted" : "On")
        }
    }
}

/// A small grey "Muted" capsule beside a Monitor picker while the
/// monitor is muted, so a mute left on from the last call is visible in
/// settings and not only in the call controls.
struct MonitorMutedTag: View {
    var body: some View {
        Text("Muted")
            .font(.astar(.caption2, .medium))
            .foregroundStyle(AstarTone.secondary)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(AstarColor.badge, in: Capsule())
            .help("The monitor speaker is muted. Unmute it from the call controls.")
            .accessibilityLabel("Monitor muted")
    }
}
