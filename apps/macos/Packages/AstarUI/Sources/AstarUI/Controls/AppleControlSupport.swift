// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import AstarCore
import SwiftUI

#if os(iOS)
    import UIKit
#endif

// What astar's controls need from Apple's platforms and Skip does not have:
// speaking as a system control, menus, keys, focus, and Increase Contrast.
// Another platform replaces this file and leaves the controls alone.

// MARK: - State

/// What a control is drawn as when nobody is touching it. The gallery's
/// pictures set it; in the app it is nil and the control's own state counts.
struct AstarShownState {
    var isPressed = false
    var isFocused = false
    /// Counts an open picker's first option as having the keyboard, which a
    /// window never shown cannot give it. Only tests set it.
    var hasOptionFocus = false
    /// Opens pickers as they appear, for a picture of a screen with its list
    /// open.
    var opensPickers = false
}

private struct AstarShownStateKey: EnvironmentKey {
    static let defaultValue: AstarShownState? = nil
}

private struct AstarIncreasedContrastKey: EnvironmentKey {
    static let defaultValue: Bool? = nil
}

extension EnvironmentValues {
    var astarShownState: AstarShownState? {
        get { self[AstarShownStateKey.self] }
        set { self[AstarShownStateKey.self] = newValue }
    }

    /// Whether controls draw their high-contrast outline. nil reads the
    /// system setting; pictures set it.
    var astarIncreasedContrast: Bool? {
        get { self[AstarIncreasedContrastKey.self] }
        set { self[AstarIncreasedContrastKey.self] = newValue }
    }
}

// MARK: - Menus

extension View {
    /// A system menu that opens from a grey face. Its label draws the arrow.
    func astarMenu(size: AstarButtonStyle.Size = .regular) -> some View {
        menuStyle(.button).menuIndicator(.hidden).astarButton(size: size)
    }

    /// A system menu that opens from a picker's face, which draws the arrows.
    func astarPickerMenu(_ face: some ButtonStyle) -> some View {
        menuStyle(.button).menuIndicator(.hidden).buttonStyle(face).astarDrawsOwnFocus()
    }

    /// As `astarIconButton`, for a menu that opens from an icon alone.
    func astarIconMenu(gap: CGFloat? = nil) -> some View {
        menuStyle(.button).menuIndicator(.hidden).astarIconButton(gap: gap)
    }
}

// MARK: - Lists

extension View {
    /// Sections of a `List` right under each other, for headers that carry
    /// room for a finger themselves. The Mac's keep the system's distance.
    func astarCloseSections() -> some View {
        #if os(macOS)
            self
        #else
            listSectionSpacing(0)
        #endif
    }
}

// MARK: - Large text

extension View {
    /// Shows `words` large in the middle of the screen while a finger rests
    /// here, at the iPhone's accessibility text sizes. The stock segments do.
    func astarShowsLargeWhenHeld(_ words: String) -> some View {
        accessibilityShowsLargeContentViewer { Text(words) }
    }
}

// MARK: - Outlines

/// The two outlines a control can have: a thin one when the system asks for
/// more contrast, on a control that `hasFace`, and the focus ring around it.
private struct AstarOutlines: ViewModifier {
    let radius: CGFloat
    let style: RoundedCornerStyle
    let hasFace: Bool
    let hasRing: Bool

    @Environment(\.isFocused) private var isFocused
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.astarIncreasedContrast) private var pretendContrast
    @Environment(\.astarShownState) private var shown

    private static var ringWidth: CGFloat { 3 }
    /// Between the control and the ring, or it would not show around a button
    /// whose face is the accent colour too.
    private static var ringGap: CGFloat { 1 }

    func body(content: Content) -> some View {
        content
            .overlay {
                if hasFace, pretendContrast ?? (contrast == .increased) {
                    RoundedRectangle(cornerRadius: radius, style: style)
                        .strokeBorder(AstarColor.primary.opacity(0.5), lineWidth: 1)
                }
            }
            .overlay {
                if hasRing, shown?.isFocused ?? isFocused {
                    // Outside the control, so its corners are rounder by as much.
                    let outset = Self.ringGap + Self.ringWidth
                    RoundedRectangle(cornerRadius: radius + outset, style: style)
                        .strokeBorder(AstarColor.accent, lineWidth: Self.ringWidth)
                        .padding(-outset)
                }
            }
    }
}

extension View {
    /// The high-contrast outline and the focus ring, for something inside a
    /// `Button`'s style: that is where the button's focus can be read.
    /// `radius` and `style` are those of the control's own corners. A part of a
    /// control whose ring is drawn around another part has none.
    func astarOutlines(
        radius: CGFloat, style: RoundedCornerStyle = .continuous, hasFace: Bool = true,
        hasRing: Bool = true
    ) -> some View {
        modifier(AstarOutlines(radius: radius, style: style, hasFace: hasFace, hasRing: hasRing))
    }

    /// Leaves the focus ring to `astarOutlines`.
    func astarDrawsOwnFocus() -> some View {
        focusEffectDisabled()
    }

    // MARK: - Keys

    /// Return works this control while it has the focus, as Space does. During
    /// a call Space belongs to push-to-talk. Holding Return acts once.
    func astarReturnKey(_ action: @escaping () -> Void) -> some View {
        modifier(AstarReturnKey(action: action))
    }

    /// While `isPicking`, Space works this control and is not push-to-talk.
    /// Only the Mac has a Space for that.
    func astarTakesSpace(while isPicking: Bool) -> some View {
        #if os(macOS)
            modifier(AstarSpaceClaim(isPicking: isPicking))
        #else
            self
        #endif
    }

    /// The arrow keys move this control's value while it has the focus, over
    /// and over when held. Only someone who tabs between controls gives it the
    /// focus: a click does not, as with the system's.
    func astarArrowKeys(_ move: @escaping (_ steps: Int) -> Void) -> some View {
        modifier(AstarArrowKeys(move: move))
    }

    // MARK: - Pointer and touch

    /// Hears a press of the mouse or a sideways drag of a finger: where it
    /// began and where it is now, each time it moves, then once that it is
    /// over, also when something else took it away.
    ///
    /// A finger that sets off up or down is left to the page. On the iPhone
    /// that takes UIKit: a SwiftUI drag stops the page from scrolling even
    /// while it does nothing with the touch.
    func astarSliderDrag(
        onMove: @escaping (_ start: CGPoint, _ location: CGPoint) -> Void,
        onEnd: @escaping () -> Void
    ) -> some View {
        #if os(macOS)
            modifier(AstarMouseDrag(onMove: onMove, onEnd: onEnd))
        #else
            overlay { AstarSidewaysPan(onMove: onMove, onEnd: onEnd) }
        #endif
    }

    /// Held down, a button acts again and again.
    func astarRepeatsWhileHeld() -> some View {
        buttonRepeatBehavior(.enabled)
    }

    // MARK: - VoiceOver

    /// Announced, and adjusted, as the system's own slider.
    func astarSpeaksAsSlider(
        _ title: String, value: Binding<Double>, in range: ClosedRange<Double>, step: Double?,
        spokenValue: String
    ) -> some View {
        accessibilityRepresentation {
            Group {
                if let step, step > 0 {
                    Slider(value: value, in: range, step: step)
                } else {
                    Slider(value: value, in: range)
                }
            }
            .accessibilityLabel(title)
            .accessibilityValue(spokenValue)
            // As large as the slider it stands for, so that VoiceOver's
            // outline goes around that.
            .frame(maxWidth: .infinity)
            .frame(height: max(AstarMetrics.sliderKnob.height, AstarMetrics.touchTarget))
        }
    }

    /// Announced, and adjusted, as the system's own stepper.
    func astarSpeaksAsStepper(
        _ title: String, value: Binding<Int>, in range: ClosedRange<Int>, spokenValue: String
    ) -> some View {
        astarStandIn {
            Stepper(title, value: value, in: range)
                .accessibilityValue(spokenValue)
        }
    }

    /// Announced, and worked, as the system's own switch.
    func astarSpeaksAsSwitch(_ title: String, isOn: Binding<Bool>, showsTitle: Bool)
        -> some View
    {
        astarStandIn {
            #if os(macOS)
                if showsTitle {
                    // The words are an element of their own on the Mac, so they
                    // and the switch each go where astar draws them.
                    Toggle(isOn: isOn) {
                        Text(title).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .toggleStyle(.switch).controlSize(.small)
                } else {
                    Toggle(title, isOn: isOn).toggleStyle(.switch).labelsHidden()
                }
            #else
                // One element, which still says its hidden title. With the
                // title shown it would end where the words and switch do.
                Toggle(title, isOn: isOn).toggleStyle(.switch).labelsHidden()
            #endif
        }
    }

    /// Puts VoiceOver's outline around a text field's border, which has this
    /// much padding around the field in it and is at least `minHeight` high.
    func astarSpeaksWithBorder(padding: CGSize, minHeight: CGFloat) -> some View {
        contentShape(.accessibility, AstarBorderShape(padding: padding, minHeight: minHeight))
    }

    /// VoiceOver goes back to this control each time `count` changes, because
    /// what it was on has gone.
    func astarVoiceOverReturns(after count: Int) -> some View {
        modifier(AstarVoiceOverReturn(count: count))
    }

    /// Lets VoiceOver work a system control in this one's place, exactly where
    /// this one is drawn. Left to itself the system's takes its own size, at
    /// the start of the row, and VoiceOver's outline misses what is drawn.
    private func astarStandIn(@ViewBuilder _ control: @escaping () -> some View) -> some View {
        modifier(AstarStandIn(control: control))
    }
}

private struct AstarStandIn<Control: View>: ViewModifier {
    @ViewBuilder let control: () -> Control
    @State private var drawn: CGSize?

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGSize.self) {
                $0.size
            } action: {
                drawn = $0
            }
            .accessibilityRepresentation {
                Color.clear
                    .frame(width: drawn?.width, height: drawn?.height)
                    .overlay { control().frame(maxWidth: .infinity, maxHeight: .infinity) }
            }
    }
}

struct AstarBorderShape: Shape {
    let padding: CGSize
    let minHeight: CGFloat

    func path(in rect: CGRect) -> Path {
        let above = max(padding.height, (minHeight - rect.height) / 2)
        return Path(rect.insetBy(dx: -padding.width, dy: -above))
    }
}

private struct AstarVoiceOverReturn: ViewModifier {
    let count: Int
    @AccessibilityFocusState private var isFocused: Bool

    func body(content: Content) -> some View {
        content
            .accessibilityFocused($isFocused)
            .onChange(of: count) { isFocused = true }
    }
}

private struct AstarReturnKey: ViewModifier {
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled

    func body(content: Content) -> some View {
        content.onKeyPress(.return, phases: .down) { press in
            guard isEnabled, press.modifiers.isEmpty else { return .ignored }
            action()
            return .handled
        }
    }
}

enum AstarArrow {
    static let keys: Set<KeyEquivalent> = [.leftArrow, .rightArrow, .upArrow, .downArrow]

    /// Left and down are less, right and up are more.
    static func steps(for key: KeyEquivalent) -> Int {
        key == .leftArrow || key == .downArrow ? -1 : 1
    }
}

private struct AstarArrowKeys: ViewModifier {
    let move: (Int) -> Void
    @Environment(\.isEnabled) private var isEnabled

    func body(content: Content) -> some View {
        content
            .focusable(interactions: .activate)
            .onKeyPress(keys: AstarArrow.keys, phases: [.down, .repeat]) { press in
                // An arrow key always carries modifiers of its own, so look
                // only for the ones a person holds.
                guard isEnabled,
                    press.modifiers.isDisjoint(with: [.command, .option, .control, .shift])
                else { return .ignored }
                move(AstarArrow.steps(for: press.key))
                return .handled
            }
    }
}

#if os(macOS)
    private struct AstarSpaceClaim: ViewModifier {
        let isPicking: Bool
        @State private var claim = SpaceClaim()

        func body(content: Content) -> some View {
            content
                .background { AstarWindowReader(claim: claim) }
                .onAppear { claim.isHeld = isPicking }
                .onChange(of: isPicking) { claim.isHeld = isPicking }
                .onDisappear { claim.isHeld = false }
        }
    }

    /// Tells a claim which window it is in, and that it is in none any more.
    private struct AstarWindowReader: NSViewRepresentable {
        let claim: SpaceClaim

        final class Reader: NSView {
            var claim: SpaceClaim?
            override func viewDidMoveToWindow() { claim?.window = window }
            override func hitTest(_ point: NSPoint) -> NSView? { nil }
        }

        func makeNSView(context: Context) -> Reader {
            let view = Reader()
            view.claim = claim
            return view
        }

        func updateNSView(_ view: Reader, context: Context) {}
    }

    private struct AstarMouseDrag: ViewModifier {
        let onMove: (CGPoint, CGPoint) -> Void
        let onEnd: () -> Void

        /// Falls back to false when the press is taken away too, which
        /// `onEnded` never hears of.
        @GestureState private var isDown = false

        func body(content: Content) -> some View {
            content
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .updating($isDown) { _, down, _ in down = true }
                        .onChanged { onMove($0.startLocation, $0.location) }
                        .onEnded {
                            onMove($0.startLocation, $0.location)
                            onEnd()
                        }
                )
                .onChange(of: isDown) { _, down in
                    if !down { onEnd() }
                }
        }
    }
#else
    /// A clear view over the slider that takes only sideways drags.
    struct AstarSidewaysPan: UIViewRepresentable {
        let onMove: (CGPoint, CGPoint) -> Void
        let onEnd: () -> Void

        func makeCoordinator() -> Coordinator { Coordinator(self) }

        func makeUIView(context: Context) -> UIView {
            let view = UIView()
            view.isAccessibilityElement = false
            let pan = UIPanGestureRecognizer(
                target: context.coordinator, action: #selector(Coordinator.moved))
            pan.maximumNumberOfTouches = 1
            pan.delegate = context.coordinator
            view.addGestureRecognizer(pan)
            return view
        }

        func updateUIView(_ view: UIView, context: Context) {
            context.coordinator.drag = self
            // Turning it off also ends a drag under way.
            for recognizer in view.gestureRecognizers ?? [] {
                recognizer.isEnabled = context.environment.isEnabled
            }
        }

        final class Coordinator: NSObject, UIGestureRecognizerDelegate {
            var drag: AstarSidewaysPan
            /// Where the finger landed. The recognizer's own translation
            /// leaves out the distance it took to begin.
            private var start = CGPoint.zero

            init(_ drag: AstarSidewaysPan) { self.drag = drag }

            func gestureRecognizer(
                _ recognizer: UIGestureRecognizer, shouldReceive touch: UITouch
            ) -> Bool {
                // Not where a second finger lands.
                if recognizer.numberOfTouches == 0 { start = touch.location(in: recognizer.view) }
                return true
            }

            func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
                let location = recognizer.location(in: recognizer.view)
                return AstarSliderMath.startsDrag(
                    CGSize(width: location.x - start.x, height: location.y - start.y), touch: true)
            }

            @objc func moved(_ pan: UIPanGestureRecognizer) {
                switch pan.state {
                case .began, .changed:
                    drag.onMove(start, pan.location(in: pan.view))
                case .ended:
                    // A quick flick can go most of its way since the last move.
                    drag.onMove(start, pan.location(in: pan.view))
                    drag.onEnd()
                case .cancelled, .failed:
                    // This can come while SwiftUI is updating the slider, as
                    // when it is disabled, and state must not change then.
                    DispatchQueue.main.async { self.drag.onEnd() }
                default:
                    break
                }
            }
        }
    }
#endif
