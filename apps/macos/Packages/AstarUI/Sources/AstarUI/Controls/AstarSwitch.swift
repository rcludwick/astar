// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import SwiftUI

/// astar's on-off switch. A `Button` around plain shapes rather than a toggle
/// style, because Skip ignores custom toggle styles without saying so.
///
/// The title leads and the switch sits at the far end; `fixedSize()` brings
/// the two together. The title takes the font and colour around it.
///
/// It keeps its colour when its window is in the background, so what is on
/// can be read from another window. The Mac's own goes grey there.
struct AstarSwitch: View {
    private let title: String
    @Binding private var isOn: Bool
    private let tint: Color
    private let showsTitle: Bool

    /// `showsTitle: false` hides the words and keeps them for VoiceOver.
    init(
        _ title: String, isOn: Binding<Bool>, tint: Color = AstarColor.good,
        showsTitle: Bool = true
    ) {
        self.title = title
        self._isOn = isOn
        self.tint = tint
        self.showsTitle = showsTitle
    }

    var body: some View {
        button
            .astarSpeaksAsSwitch(title, isOn: $isOn, showsTitle: showsTitle)
    }

    /// What a mouse, a finger or a key works. VoiceOver works the system
    /// switch that stands in for it instead, so a press never counts twice.
    var button: some View {
        Button {
            isOn.toggle()
        } label: {
            if showsTitle {
                Text(title)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: AstarSpace.gutter)
            }
        }
        .buttonStyle(AstarSwitchStyle(isOn: isOn, tint: tint))
        .astarDrawsOwnFocus()
        .astarReturnKey { isOn.toggle() }
    }
}

/// The title and the drawn switch. A button style, because that is where a
/// button says whether it is being pressed.
private struct AstarSwitchStyle: ButtonStyle {
    let isOn: Bool
    let tint: Color

    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 0) {
            configuration.label
            AstarSwitchTrack(isOn: isOn, tint: tint, isPressed: configuration.isPressed)
        }
        .frame(minWidth: AstarMetrics.touchTarget, minHeight: AstarMetrics.touchTarget)
        // Too long for its place, a title wraps and the row grows.
        .fixedSize(horizontal: false, vertical: true)
        .contentShape(Rectangle())
        .astarDimsWhenDisabled()
    }
}

private struct AstarSwitchTrack: View {
    let isOn: Bool
    let tint: Color
    let isPressed: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.astarShownState) private var shown

    var body: some View {
        ZStack(alignment: isOn ? .trailing : .leading) {
            Capsule(style: .circular)
                .fill(isOn ? tint : AstarColor.switchOff)
            Capsule(style: .circular)
                .fill(Color.black.opacity(shown?.isPressed ?? isPressed ? 0.12 : 0))
            // The knob is white in light and dark, like the system's.
            Capsule(style: .circular)
                .fill(AstarColor.onFill)
                .shadow(color: .black.opacity(0.2), radius: 1, y: 0.5)
                .frame(width: AstarMetrics.switchKnob.width, height: AstarMetrics.switchKnob.height)
                .padding(.horizontal, AstarMetrics.switchInset)
        }
        .frame(width: AstarMetrics.switchTrack.width, height: AstarMetrics.switchTrack.height)
        .astarOutlines(radius: AstarMetrics.switchTrack.height / 2, style: .circular)
        .animation(
            AstarMotion.animation(.easeOut(duration: 0.15), reduceMotion: reduceMotion),
            value: isOn)
    }
}
