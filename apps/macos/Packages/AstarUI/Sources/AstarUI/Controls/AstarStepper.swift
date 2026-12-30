// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import SwiftUI

/// astar's stepper: a title and a pair of buttons that move a number by one.
/// The title usually says the number, and takes the font and colour around it.
///
/// As with the stock ones, the Mac's sits right after its title and the
/// iPhone's at the far end of the row; `fixedSize()` brings them together.
struct AstarStepper: View {
    private let title: String
    @Binding private var value: Int
    private let range: ClosedRange<Int>
    private let spokenValue: String

    init(_ title: String, value: Binding<Int>, in range: ClosedRange<Int>, spokenValue: String) {
        self.title = title
        self._value = value
        self.range = range
        self.spokenValue = spokenValue
    }

    var body: some View {
        buttons
            .astarSpeaksAsStepper(title, value: $value, in: range, spokenValue: spokenValue)
    }

    /// What a mouse, a finger or a key works. VoiceOver works the system
    /// stepper that stands in for it instead.
    var buttons: some View {
        HStack(spacing: 0) {
            Text(title)
                .multilineTextAlignment(.leading)
            #if os(macOS)
                Spacer().frame(width: AstarSpace.gutter)
            #else
                Spacer(minLength: AstarSpace.gutter)
            #endif
            halves
        }
        .frame(minHeight: AstarMetrics.touchTarget)
        // Too long for its place, a title wraps and the row grows.
        .fixedSize(horizontal: false, vertical: true)
        .astarDimsWhenDisabled()
        .astarArrowKeys(move)
        .astarDrawsOwnFocus()
    }

    private func move(by steps: Int) {
        let new = min(max(value + steps, range.lowerBound), range.upperBound)
        if new != value { value = new }
    }

    private var halves: some View {
        let stacked = AstarMetrics.stepperIsStacked
        let layout =
            stacked ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
        let half = AstarMetrics.stepperHalf
        // More is above on the Mac, and on the right on the iPhone.
        return layout {
            button(steps: stacked ? 1 : -1, isFirst: true)
            button(steps: stacked ? -1 : 1, isFirst: false)
        }
        .overlay {
            Rectangle()
                .fill(AstarColor.tertiary)
                .frame(width: stacked ? half.width - 6 : 1, height: stacked ? 1 : half.height - 16)
                .frame(width: AstarStepperFace.size.width, height: AstarStepperFace.size.height)
                .astarOutlines(radius: AstarStepperFace.radius)
                .allowsHitTesting(false)
        }
        .fixedSize()
        // The last half answers touches a little past its face. The face is
        // what ends the row, in line with the controls above and below it.
        .padding(.trailing, min(0, half.width - AstarMetrics.touchTarget))
    }

    private func button(steps: Int, isFirst: Bool) -> some View {
        let atLimit = steps > 0 ? value >= range.upperBound : value <= range.lowerBound
        let name = steps > 0 ? "Increase" : "Decrease"
        return Button(name) { move(by: steps) }
            .buttonStyle(
                AstarStepperHalfStyle(goesUp: steps > 0, isFirst: isFirst, atLimit: atLimit)
            )
            .astarRepeatsWhileHeld()
            // The style draws a symbol in place of the name.
            .accessibilityLabel(name)
            // The stepper is one stop for the Tab key, not two.
            .focusable(false)
            .disabled(atLimit)
    }
}

/// The two halves drawn as one rounded face.
private enum AstarStepperFace {
    static var size: CGSize {
        let half = AstarMetrics.stepperHalf
        return AstarMetrics.stepperIsStacked
            ? CGSize(width: half.width, height: half.height * 2)
            : CGSize(width: half.width * 2, height: half.height)
    }

    static var radius: CGFloat {
        #if os(macOS)
            AstarRadius.field
        #else
            AstarRadius.card
        #endif
    }
}

private struct AstarStepperHalfStyle: ButtonStyle {
    let goesUp: Bool
    let isFirst: Bool
    let atLimit: Bool

    func makeBody(configuration: Configuration) -> some View {
        AstarStepperHalf(
            goesUp: goesUp, isFirst: isFirst, atLimit: atLimit, isPressed: configuration.isPressed)
    }
}

private struct AstarStepperHalf: View {
    let goesUp: Bool
    let isFirst: Bool
    let atLimit: Bool
    let isPressed: Bool

    @Environment(\.astarShownState) private var shown

    var body: some View {
        let half = AstarMetrics.stepperHalf
        let face = AstarStepperFace.size
        let stacked = AstarMetrics.stepperIsStacked
        // Toward the other half, so that the two faces meet.
        let inward: Alignment =
            stacked ? (isFirst ? .bottom : .top) : (isFirst ? .trailing : .leading)
        let outward: Alignment =
            stacked ? (isFirst ? .top : .bottom) : (isFirst ? .leading : .trailing)
        symbol
            .foregroundStyle(AstarColor.primary)
            // The whole stepper fades by itself when it cannot be used.
            .opacity(atLimit ? 0.4 : 1)
            .frame(width: half.width, height: half.height)
            .background(alignment: outward) {
                RoundedRectangle(cornerRadius: AstarStepperFace.radius, style: .continuous)
                    .fill(
                        shown?.isPressed ?? isPressed
                            ? AstarColor.controlPressed : AstarColor.control
                    )
                    .frame(width: face.width, height: face.height)
            }
            .clipped()
            .frame(
                minWidth: AstarMetrics.touchTarget, minHeight: AstarMetrics.touchTarget,
                alignment: inward
            )
            .contentShape(Rectangle())
    }

    private var symbol: some View {
        #if os(macOS)
            AstarIconView(goesUp ? .chevronUp : .chevronDown)
                .font(.astarSymbol(7, .semibold))
        #else
            AstarIconView(goesUp ? .plus : .minus)
                .font(.astarSymbol(16, .medium))
        #endif
    }
}
