// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import SwiftUI

/// astar's text field: SwiftUI's own, inside a border of astar's.
///
/// It has to be the system's field underneath. Space is push-to-talk during a
/// call unless a text field has the keyboard, and `SpaceKeyGuard` finds that
/// out by looking for the Mac's own text editor. A field that took its keys in
/// any other way would put a typed space on the air.
struct AstarTextField: View {
    private let prompt: String
    @Binding private var text: String
    private let isSecure: Bool
    private let bordered: Bool
    private let face: AstarFace
    private let outline: Color?

    @FocusState private var isFocused: Bool
    @Environment(\.font) private var font
    @Environment(\.astarShownState) private var shown

    /// `bordered: false` leaves out the border and the room it takes, for a
    /// field inside something that has its own. VoiceOver reads the prompt of
    /// an empty field, as with the stock one; a label set around it names it.
    /// `outline` rings the field as a warning about what is in it.
    init(
        _ prompt: String, text: Binding<String>, isSecure: Bool = false, bordered: Bool = true,
        face: AstarFace = .standard, outline: Color? = nil
    ) {
        self.prompt = prompt
        self._text = text
        self.isSecure = isSecure
        self.bordered = bordered
        self.face = face
        self.outline = outline
    }

    var body: some View {
        if bordered {
            let shape = RoundedRectangle(
                cornerRadius: AstarMetrics.controlRadius, style: .continuous)
            // Above and below, felt only when the text is large.
            let padding = CGSize(width: AstarMetrics.fieldPadding, height: 3)
            let focused = shown?.isFocused ?? isFocused
            field
                .astarSpeaksWithBorder(padding: padding, minHeight: AstarMetrics.fieldHeight)
                .padding(.horizontal, padding.width)
                .padding(.vertical, padding.height)
                .frame(minHeight: AstarMetrics.fieldHeight)
                .background { shape.fill(AstarColor.field).allowsHitTesting(false) }
                .overlay { edge(focused: focused) }
                .overlay { warning(focused: focused) }
                .frame(minHeight: AstarMetrics.touchTarget)
                // A frame with only a least height shrinks to what a low row
                // offers, and the border would be drawn over the rows around.
                .fixedSize(horizontal: false, vertical: true)
                .background { aroundTheWords }
                .astarDimsWhenDisabled()
        } else {
            field
        }
    }

    private func edge(focused: Bool) -> some View {
        let outset = AstarMetrics.fieldEdgeOutset
        let radius = AstarMetrics.controlRadius + outset
        return RoundedRectangle(cornerRadius: radius, style: .continuous)
            .strokeBorder(
                focused ? AstarColor.accent : AstarColor.fieldEdge, lineWidth: focused ? 2 : 1
            )
            .astarOutlines(radius: radius, hasFace: !focused, hasRing: false)
            .padding(-outset)
            .allowsHitTesting(false)
    }

    /// Over the border, or just inside it while that shows the keyboard is here.
    @ViewBuilder
    private func warning(focused: Bool) -> some View {
        if let outline {
            let outset = AstarMetrics.fieldEdgeOutset - (focused ? 2 : 0)
            RoundedRectangle(
                cornerRadius: AstarMetrics.controlRadius + outset, style: .continuous
            )
            .strokeBorder(outline, lineWidth: 1.5)
            .padding(-outset)
            .allowsHitTesting(false)
        }
    }

    private var field: some View {
        Group {
            if isSecure {
                SecureField(prompt, text: $text, prompt: greyPrompt)
            } else {
                TextField(prompt, text: $text, prompt: greyPrompt)
            }
        }
        .textFieldStyle(.plain)
        // A font set around the field wins, as with the buttons.
        .font((font ?? .astar(.body)).face(face))
        .focused($isFocused)
    }

    /// The Mac draws the words of a plain field twice while the keyboard is
    /// elsewhere. The system's prompt is see-through, so it comes out nearly as
    /// dark as typed text; an opaque grey stays as it is. nil is the system's.
    private var greyPrompt: Text? {
        #if os(macOS)
            prompt.isEmpty ? nil : Text(prompt).foregroundStyle(AstarColor.prompt)
        #else
            nil
        #endif
    }

    /// Meant to start typing on a press between the words and the border too.
    /// The border's fill is in front of this and lets presses through to it.
    /// Nobody has confirmed the press in the running app yet. This is behind
    /// the field, which places the cursor itself.
    private var aroundTheWords: some View {
        Color.clear
            .contentShape(Rectangle())
            .onTapGesture { isFocused = true }
            .accessibilityHidden(true)
    }
}
