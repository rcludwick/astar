// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import SwiftUI

/// astar's buttons. Use `astarButton(_:size:)`, which also hands the focus
/// ring to the style.
struct AstarButtonStyle: ButtonStyle {
    enum Kind: CaseIterable {
        /// A grey face.
        case standard
        /// The one thing a screen is for: an accent face.
        case prominent
        /// A grey face with red words, for what cannot be undone.
        case destructive
        /// No face and grey, for icons and small actions beside content.
        case quiet
        /// Words that read as a link.
        case link
    }

    enum Size {
        case small, regular

        /// As tall as a text field beside it.
        static let besideField: Size = AstarMetrics.touchTarget > 0 ? .small : .regular
    }

    private let kind: Kind
    private let size: Size
    private let touchWidth: CGFloat

    /// `touchWidth` is the least it answers a finger in from side to side, for
    /// one with neighbours closer than a finger needs.
    init(
        _ kind: Kind = .standard, size: Size = .regular,
        touchWidth: CGFloat = AstarMetrics.touchTarget
    ) {
        self.kind = kind
        self.size = size
        self.touchWidth = touchWidth
    }

    func makeBody(configuration: Configuration) -> some View {
        AstarButtonBody(
            kind: kind, size: size, touchWidth: touchWidth, label: configuration.label,
            isPressed: configuration.isPressed)
    }
}

extension View {
    func astarButton(
        _ kind: AstarButtonStyle.Kind = .standard, size: AstarButtonStyle.Size = .regular
    ) -> some View {
        buttonStyle(AstarButtonStyle(kind, size: size))
            .astarDrawsOwnFocus()
    }

    /// A quiet button around an icon alone. On the iPhone it answers a finger
    /// in more room than it takes up, so that icons in a row stay as close
    /// together as they look.
    ///
    /// `gap` is the space its row leaves between it and what is beside it. It
    /// answers in half of that and no further, or it would take presses meant
    /// for its neighbour. nil is for one with nothing to press beside it.
    func astarIconButton(gap: CGFloat? = nil) -> some View {
        modifier(AstarIconButton(gap: gap))
    }
}

private struct AstarIconButton: ViewModifier {
    let gap: CGFloat?

    /// The room it takes up in its row.
    @ScaledMetric(relativeTo: .body) private var side: CGFloat = 22

    func body(content: Content) -> some View {
        // The Mac's takes up just the icon.
        if AstarMetrics.touchTarget > 0 {
            content
                .buttonStyle(
                    AstarButtonStyle(
                        .quiet, touchWidth: gap.map { side + $0 } ?? AstarMetrics.touchTarget)
                )
                .astarDrawsOwnFocus()
                .frame(width: side, height: side)
        } else {
            content.astarButton(.quiet)
        }
    }
}

private struct AstarButtonBody<Label: View>: View {
    let kind: AstarButtonStyle.Kind
    let size: AstarButtonStyle.Size
    let touchWidth: CGFloat
    let label: Label
    let isPressed: Bool

    @Environment(\.font) private var font
    @Environment(\.astarShownState) private var shown

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let pressed = shown?.isPressed ?? isPressed
        label
            // A font set around the button wins, as with the system's styles.
            .font(font ?? .astar(size == .small ? .subheadline : .body))
            .foregroundStyle(ink)
            .multilineTextAlignment(.center)
            .opacity(!hasFace && pressed ? 0.5 : 1)
            .padding(.horizontal, hasFace ? sidePadding : 0)
            .padding(.vertical, hasFace ? edgePadding : 0)
            .frame(minHeight: hasFace ? height : 0)
            .background {
                if hasFace {
                    shape.fill(face(pressed: pressed))
                    if kind == .prominent && pressed {
                        shape.fill(Color.black.opacity(0.18))
                    }
                }
            }
            .astarOutlines(radius: radius, hasFace: hasFace)
            .frame(minWidth: touchWidth, minHeight: AstarMetrics.touchTarget)
            // Too long for its place, a label wraps and the button grows.
            .fixedSize(horizontal: false, vertical: true)
            .contentShape(Rectangle())
            .astarDimsWhenDisabled()
    }

    private var hasFace: Bool {
        switch kind {
        case .standard, .prominent, .destructive: true
        case .quiet, .link: false
        }
    }

    private var ink: Color {
        switch kind {
        case .standard: AstarColor.primary
        case .prominent: AstarColor.onFill
        case .destructive: AstarColor.badText
        case .quiet: AstarColor.secondary
        case .link: AstarColor.link
        }
    }

    private func face(pressed: Bool) -> Color {
        if kind == .prominent { return AstarColor.accent }
        return pressed ? AstarColor.controlPressed : AstarColor.control
    }

    private var height: CGFloat {
        size == .small ? AstarMetrics.smallControlHeight : AstarMetrics.buttonHeight
    }

    private var radius: CGFloat {
        // Only the focus ring shows it on a button without a face.
        guard hasFace else { return AstarRadius.field }
        #if os(macOS)
            return size == .small ? AstarRadius.field : AstarRadius.card
        #else
            return size == .small ? AstarRadius.card : AstarRadius.key
        #endif
    }

    /// Between the words and the top and bottom of the face, felt only when a
    /// label wraps or its text is large.
    private var edgePadding: CGFloat {
        #if os(macOS)
            2
        #else
            6
        #endif
    }

    /// Between the words and the ends of the face.
    private var sidePadding: CGFloat {
        #if os(macOS)
            size == .small ? 10 : 12
        #else
            size == .small ? 13 : 18
        #endif
    }
}

private struct AstarDisabledDim: ViewModifier {
    @Environment(\.isEnabled) private var isEnabled

    func body(content: Content) -> some View {
        // Faded as one drawing, or a switch's track would show through its knob.
        content.compositingGroup().opacity(isEnabled ? 1 : 0.4)
    }
}

extension View {
    /// How every astar control looks when it cannot be used; Hold to Talk
    /// does the same.
    func astarDimsWhenDisabled() -> some View {
        modifier(AstarDisabledDim())
    }
}
