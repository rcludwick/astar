// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import AstarCore
import SwiftUI

/// One thing to choose, in a picker row or a segmented picker.
struct AstarOption<Value: Hashable>: Identifiable {
    let value: Value
    let title: String
    /// Drawn before the title in a picker row. Segments have no room for one.
    var icon: AstarIcon? = nil
    /// What VoiceOver says in place of the title.
    var spoken: String? = nil
    /// Of its words and icon in a picker row, in the list and on the face.
    var color: Color? = nil
    /// Draws a line after it in a picker row's list, unless it is the last.
    var hasDivider = false
    /// One that cannot be picked stays in a picker row's list, greyed out, so
    /// that people can see it is there.
    var isEnabled = true

    var id: Value { value }
    var spokenTitle: String { spoken ?? title }
}

/// astar's pop-up: a face with the chosen option on it. Pressing it opens the
/// options underneath, in the page, and picking one closes them again.
///
/// It does not draw its title, which the app's rows have beside them; the
/// title names it for VoiceOver. Only picking a different option writes the
/// selection. One that matches no option reads "Choose…" and is left alone.
///
/// Escape does nothing here: in a sheet it already means Cancel.
struct AstarPickerRow<Value: Hashable>: View {
    private let title: String
    @Binding private var selection: Value
    private let options: [AstarOption<Value>]
    private let fillsWidth: Bool
    private let outline: Color?

    /// What in the picker has the keyboard.
    enum Place: Hashable {
        case face
        case option(Value)
    }

    @State private var isOpen: Bool
    @State private var picks = 0
    @FocusState private var focus: Place?
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.astarShownState) private var shown
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .body) private var optionHeight = AstarMetrics.optionHeight

    /// More options than this scroll.
    private static var mostShown: Int { 8 }

    /// As wide as its widest option, or with `fillsWidth` as the room it has.
    /// `outline` rings the face alone, as a warning about what is chosen.
    init(
        _ title: String, selection: Binding<Value>, options: [AstarOption<Value>],
        fillsWidth: Bool = false, outline: Color? = nil, startsOpen: Bool = false
    ) {
        self.title = title
        self._selection = selection
        self.options = options
        self.fillsWidth = fillsWidth
        self.outline = outline
        self._isOpen = State(initialValue: startsOpen)
    }

    var body: some View {
        Group {
            if fillsWidth {
                row
            } else {
                // Its own width where there is room for that, else what
                // there is, with the words wrapped.
                ViewThatFits(in: .horizontal) {
                    row.fixedSize(horizontal: true, vertical: false)
                    row
                }
            }
        }
        .onAppear {
            if shown?.opensPickers == true { isOpen = true }
        }
        // Out here, so that they outlive a change from one width to the other.
        .onChange(of: isEnabled, initial: true) {
            if !isEnabled { isOpen = false }
        }
        .astarTakesSpace(
            while: Self.spacePicks(
                shown?.hasOptionFocus == true ? options.first.map { .option($0.value) } : focus,
                isOpen: isOpen && isEnabled, options: options))
    }

    /// Whether Space picks an option rather than being push-to-talk: only
    /// while an option itself has the keyboard. The list being open is not
    /// enough, or opening it with the mouse would take push-to-talk away.
    static func spacePicks(
        _ focus: Place?, isOpen: Bool, options: [AstarOption<Value>]
    ) -> Bool {
        guard isOpen, case .option(let value) = focus else { return false }
        return options.contains { $0.value == value }
    }

    /// Where the keyboard goes when the list closes. An option that had it is
    /// gone, so the face takes it. Otherwise it stays: someone typing in a
    /// field while they click here keeps it there, and with it their spaces
    /// out of push-to-talk.
    static func focusAfterClosing(_ focus: Place?) -> Place? {
        if case .option = focus { return .face }
        return focus
    }

    private var chosen: AstarOption<Value>? { options.first { $0.value == selection } }

    private var icons: [AstarIcon] { options.compactMap(\.icon) }

    private var row: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button {
                setOpen(!isOpen)
            } label: {
                AstarOptionLabel(
                    title: chosen?.title ?? "Choose…", icon: chosen?.icon, icons: icons,
                    color: chosen?.color)
            }
            .buttonStyle(AstarPickerFaceStyle(widths: fillsWidth ? [] : options, outline: outline))
            .astarDrawsOwnFocus()
            .astarReturnKey { setOpen(!isOpen) }
            .focused($focus, equals: .face)
            .accessibilityLabel(title)
            .accessibilityValue(chosen?.spokenTitle ?? "Choose…")
            .accessibilityHint(isOpen ? "Hides the choices" : "Shows the choices")
            .astarVoiceOverReturns(after: picks)
            .disabled(options.isEmpty)
            .alignmentGuide(.astarPickerFace) { $0[VerticalAlignment.center] }
            if isOpen {
                // As far from what is under it as the face is when closed.
                list.padding(.bottom, AstarMetrics.pickerTouchInset)
            }
        }
        // Centred on its face and not on the face and list together, so that a
        // label beside it stays where it is when the list opens.
        .alignmentGuide(VerticalAlignment.center) { $0[.astarPickerFace] }
    }

    private var list: some View {
        Group {
            if options.count > Self.mostShown {
                ScrollViewReader { scroller in
                    ScrollView {
                        choices
                    }
                    .frame(
                        height: optionHeight * CGFloat(Self.mostShown) + AstarOptionStyle.inset * 2
                            + AstarOptionDivider.height
                            * CGFloat(
                                // One after the last shown is out of sight.
                                options.prefix(Self.mostShown - 1).filter(\.hasDivider).count)
                    )
                    .onAppear { scroller.scrollTo(selection, anchor: .center) }
                }
            } else {
                choices
            }
        }
        .background { listShape.fill(AstarColor.card) }
        // Options scrolled half out of it stop at its rounded corners.
        .clipShape(listShape)
        .overlay {
            listShape.strokeBorder(AstarColor.track, lineWidth: 1).allowsHitTesting(false)
        }
        .astarOutlines(
            radius: AstarMetrics.controlRadius + AstarOptionStyle.inset, hasRing: false
        )
        // A group of its own, so that a label or hint a screen puts on the
        // picker does not become the name of every option.
        .accessibilityElement(children: .contain)
    }

    private var listShape: RoundedRectangle {
        RoundedRectangle(
            cornerRadius: AstarMetrics.controlRadius + AstarOptionStyle.inset, style: .continuous)
    }

    private var choices: some View {
        VStack(spacing: 0) {
            ForEach(options) { option in
                let isChosen = option.value == selection
                VStack(spacing: 0) {
                    Button {
                        pick(option.value)
                    } label: {
                        AstarOptionLabel(
                            title: option.title, icon: option.icon, icons: icons,
                            color: option.color)
                    }
                    .buttonStyle(AstarOptionStyle(isChosen: isChosen, height: optionHeight))
                    .astarDrawsOwnFocus()
                    .astarReturnKey { pick(option.value) }
                    .focused($focus, equals: .option(option.value))
                    .accessibilityLabel(option.spokenTitle)
                    .accessibilityAddTraits(isChosen ? .isSelected : [])
                    .disabled(!option.isEnabled)
                    if option.hasDivider, option.value != options.last?.value {
                        AstarOptionDivider()
                    }
                }
            }
        }
        .padding(AstarOptionStyle.inset)
    }

    private func setOpen(_ open: Bool) {
        if !open {
            let next = Self.focusAfterClosing(focus)
            if next != focus { focus = next }
        }
        withAnimation(
            AstarMotion.animation(.easeInOut(duration: 0.18), reduceMotion: reduceMotion)
        ) {
            isOpen = open
        }
    }

    private func pick(_ value: Value) {
        setOpen(false)
        picks += 1
        if value != selection { selection = value }
    }
}

extension VerticalAlignment {
    private enum AstarPickerFaceCentre: AlignmentID {
        static func defaultValue(in context: ViewDimensions) -> CGFloat {
            context[VerticalAlignment.center]
        }
    }

    fileprivate static let astarPickerFace = VerticalAlignment(AstarPickerFaceCentre.self)
}

/// The line after an option that is apart from the rest, such as Off.
private struct AstarOptionDivider: View {
    private static let gap: CGFloat = 4
    static let height = gap * 2 + 1

    var body: some View {
        Rectangle()
            .fill(AstarColor.track)
            .frame(height: 1)
            .padding(.vertical, Self.gap)
            .padding(.horizontal, 4)
            .accessibilityHidden(true)
    }
}

/// An option's icon and words.
struct AstarOptionLabel: View {
    let title: String
    let icon: AstarIcon?
    /// Those of all the options.
    let icons: [AstarIcon]
    var color: Color? = nil

    @ScaledMetric(relativeTo: .body) private var iconColumn = AstarMetrics.pickerIconColumn

    var body: some View {
        HStack(spacing: 4) {
            if let icon {
                // In a column as wide as the widest of them, so that the titles
                // of a list line up and no icon runs into its title.
                ZStack {
                    AstarIconView(icon)
                    ForEach(icons.indices, id: \.self) {
                        AstarIconView(icons[$0]).frame(height: 0).hidden()
                    }
                }
                .frame(minWidth: iconColumn)
                .accessibilityHidden(true)
            }
            Text(title).multilineTextAlignment(.leading)
        }
        .foregroundStyle(color ?? AstarColor.primary)
    }
}

/// The closed picker: the chosen option, and arrows that say there are more.
struct AstarPickerFaceStyle<Value: Hashable>: ButtonStyle {
    /// The options it is to be wide enough for.
    let widths: [AstarOption<Value>]
    let outline: Color?

    func makeBody(configuration: Configuration) -> some View {
        AstarPickerFace(
            widths: widths, outline: outline, label: configuration.label,
            isPressed: configuration.isPressed)
    }
}

private struct AstarPickerFace<Value: Hashable, Label: View>: View {
    let widths: [AstarOption<Value>]
    let outline: Color?
    let label: Label
    let isPressed: Bool

    @Environment(\.font) private var font
    @Environment(\.astarShownState) private var shown
    @ScaledMetric(relativeTo: .body) private var arrowSize = AstarMetrics.pickerArrow
    @ScaledMetric(relativeTo: .body) private var arrowColumn = AstarMetrics.pickerArrowColumn

    var body: some View {
        HStack(spacing: AstarSpace.gutter) {
            VStack(alignment: .leading, spacing: 0) {
                label
                // Nothing to see: they only make it wide enough for each.
                ForEach(widths) { option in
                    AstarOptionLabel(
                        title: option.title, icon: option.icon, icons: widths.compactMap(\.icon)
                    )
                    .lineLimit(1)
                    .frame(height: 0)
                    .hidden()
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            AstarIconView(.popUp)
                .font(.astarSymbol(arrowSize, .semibold))
                .foregroundStyle(AstarColor.pickerArrow)
                .frame(width: arrowColumn, alignment: .trailing)
                .accessibilityHidden(true)
        }
        .font(font ?? .astar(.body))
        .padding(.horizontal, AstarMetrics.pickerPadding)
        .padding(.vertical, AstarMetrics.pickerEdgePadding)
        .frame(minHeight: AstarMetrics.pickerHeight)
        .background {
            shape
                .fill(
                    shown?.isPressed ?? isPressed ? AstarColor.controlPressed : AstarColor.control)
        }
        .astarOutlines(radius: AstarMetrics.controlRadius)
        .padding(.vertical, AstarMetrics.pickerTouchInset)
        // Too long for its place, a title wraps and the face grows.
        .fixedSize(horizontal: false, vertical: true)
        .contentShape(Rectangle())
        .astarDimsWhenDisabled()
        // A warning still holds while the picker cannot be used, as in a call,
        // so it does not fade with the rest.
        .overlay {
            if let outline {
                shape.strokeBorder(outline, lineWidth: 1.5)
                    .padding(.vertical, AstarMetrics.pickerTouchInset)
                    .allowsHitTesting(false)
            }
        }
    }

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: AstarMetrics.controlRadius, style: .continuous)
    }
}

/// One option in the open list, with a tick when it is the chosen one.
private struct AstarOptionStyle: ButtonStyle {
    let isChosen: Bool
    let height: CGFloat

    /// Between the options and the list's edge, which holds the focus ring.
    static let inset: CGFloat = 4

    func makeBody(configuration: Configuration) -> some View {
        AstarOptionRow(
            isChosen: isChosen, height: height, label: configuration.label,
            isPressed: configuration.isPressed)
    }
}

private struct AstarOptionRow<Label: View>: View {
    let isChosen: Bool
    let height: CGFloat
    let label: Label
    let isPressed: Bool

    @Environment(\.font) private var font
    @ScaledMetric(relativeTo: .body) private var tickSize = AstarMetrics.pickerArrow
    @ScaledMetric(relativeTo: .body) private var tickColumn = AstarMetrics.pickerArrowColumn

    var body: some View {
        HStack(spacing: 4) {
            AstarIconView(.check)
                .font(.astarSymbol(tickSize, .semibold))
                .opacity(isChosen ? 1 : 0)
                .frame(width: tickColumn)
                .accessibilityHidden(true)
            label
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(font ?? .astar(.body))
        .foregroundStyle(AstarColor.primary)
        .padding(.horizontal, 4)
        .padding(.vertical, AstarMetrics.pickerEdgePadding)
        .frame(minHeight: height)
        .fixedSize(horizontal: false, vertical: true)
        .background {
            if isPressed {
                RoundedRectangle(cornerRadius: AstarMetrics.controlRadius, style: .continuous)
                    .fill(AstarColor.controlPressed)
            }
        }
        .astarOutlines(radius: AstarMetrics.controlRadius, hasFace: false)
        .contentShape(Rectangle())
        .astarDimsWhenDisabled()
    }
}
