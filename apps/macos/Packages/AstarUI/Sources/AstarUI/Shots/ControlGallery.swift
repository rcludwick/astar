// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import AstarCore
import SwiftUI

/// Pictures of astar's own controls, each state beside the stock control it
/// replaces. No screen of the app shows these.
///
/// A picture has nobody pressing or tabbing in it, so astar's controls are
/// told to look pressed or focused. A stock control cannot be, and its half
/// of those rows is empty. On the Mac the stock controls are grey, because
/// the pictures' window is never the active one.
enum ControlGallery {
    /// The simulator draws nothing but black in a picture over 8192 pixels
    /// tall, which is 2730 points.
    static let tallestOnPhone: CGFloat = 2700

    static var states: [ShotState] {
        gallery("switch", macHeight: 520) { switches }
            + gallery("buttons", macHeight: 1400, largeHeight: tallestOnPhone) { buttons }
            + gallery("disclosure", macHeight: 400) { disclosures }
            + gallery("slider", macHeight: 790, largeHeight: 2400) { sliders }
            + gallery("stepper", macHeight: 500) { steppers }
            + gallery("field", macHeight: 500, largeHeight: 2400) { fields }
            + gallery("picker", macHeight: 1300, largeHeight: tallestOnPhone) { pickers }
            + gallery("segmented", macHeight: 900, largeHeight: tallestOnPhone) { segments }
            + [iconSheet]
    }

    // MARK: - Icons

    /// The icon table's gallery: each SF Symbol, small and large, with its
    /// name. Light only, as it is a list to check names against.
    /// `Tools/look-page.py` cuts the symbols out of the Mac's picture to put
    /// each Android icon beside its own, so it has these numbers too.
    enum IconSheet {
        static let width: CGFloat = 470
        static let inset: CGFloat = 14
        static let columns = 2
        static let rowHeight: CGFloat = 32
        static let smallSlot: CGFloat = 28
        static let largeSlot: CGFloat = 42

        static var rows: Int { (AstarIcon.allCases.count + columns - 1) / columns }
        static var height: CGFloat { CGFloat(rows) * rowHeight + 2 * inset }
    }

    private static var iconSheet: ShotState {
        var state = ShotState(
            name: "gallery-icons-light", scheme: .light,
            size: CGSize(width: IconSheet.width, height: IconSheet.height), setup: { _ in },
            view: { _ in AnyView(iconPage) })
        state.isGallery = true
        state.phoneSizeOverride = CGSize(
            width: ShotCatalog.phoneSize.width,
            // Room for the status bar and home indicator on top of the page.
            height: IconSheet.height + 96)
        return state
    }

    /// Row by row, so the cell at `index` is in column `index % columns`.
    private static var iconPage: some View {
        let icons = AstarIcon.allCases
        return VStack(spacing: 0) {
            ForEach(0..<IconSheet.rows, id: \.self) { row in
                HStack(spacing: 0) {
                    ForEach(0..<IconSheet.columns, id: \.self) { column in
                        let index = row * IconSheet.columns + column
                        Group {
                            if index < icons.count {
                                iconCell(icons[index])
                            } else {
                                Color.clear
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .frame(height: IconSheet.rowHeight)
            }
        }
        .padding(IconSheet.inset)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .panelBackground()
    }

    private static func iconCell(_ icon: AstarIcon) -> some View {
        HStack(spacing: 0) {
            AstarIconView(icon).font(.astar(.body))
                .frame(width: IconSheet.smallSlot)
            AstarIconView(icon).font(.astar(.title2))
                .frame(width: IconSheet.largeSlot)
            Text(icon.sfSymbol).font(.astar(.caption2))
                .lineLimit(2)
                .minimumScaleFactor(0.7)
        }
    }

    // MARK: - Pages

    @ViewBuilder
    private static var switches: some View {
        row("On") {
            stockSwitch(true)
        } astar: {
            astarSwitch(true)
        }
        row("Off") {
            stockSwitch(false)
        } astar: {
            astarSwitch(false)
        }
        row("Words beside") {
            stockSwitch(true).fixedSize()
        } astar: {
            astarSwitch(true).fixedSize()
        }
        row("No words") {
            stockSwitch(true).labelsHidden()
        } astar: {
            AstarSwitch("Jitter buffer", isOn: .constant(true), showsTitle: false)
        }
        row("Long words") {
            Toggle(longWords, isOn: .constant(true)).toggleStyle(.switch).controlSize(.small)
                .tint(.green)
        } astar: {
            AstarSwitch(longWords, isOn: .constant(true))
        }
        row("Disabled, on") {
            stockSwitch(true).disabled(true)
        } astar: {
            astarSwitch(true).disabled(true)
        }
        row("Disabled, off") {
            stockSwitch(false).disabled(true)
        } astar: {
            astarSwitch(false).disabled(true)
        }
        row("Focused") {
        } astar: {
            astarSwitch(true).environment(\.astarShownState, AstarShownState(isFocused: true))
        }
        row("Pressed") {
        } astar: {
            astarSwitch(true).environment(\.astarShownState, AstarShownState(isPressed: true))
        }
    }

    private static let longWords = "Smooth out the timing of calls over slow links"

    private static func stockSwitch(_ isOn: Bool) -> some View {
        Toggle("Jitter buffer", isOn: .constant(isOn))
            .toggleStyle(.switch)
            // The size the app uses.
            .controlSize(.small)
            .tint(.green)
    }

    private static func astarSwitch(_ isOn: Bool) -> some View {
        AstarSwitch("Jitter buffer", isOn: .constant(isOn))
    }

    @ViewBuilder
    private static var buttons: some View {
        ForEach(AstarButtonStyle.Kind.allCases, id: \.self) { kind in
            let name = "\(kind)".capitalized
            row("\(name), small") {
                stockButton(kind).controlSize(.small)
            } astar: {
                Button("Connect") {}.astarButton(kind, size: .small)
            }
            row("\(name), regular") {
                stockButton(kind).controlSize(.regular)
            } astar: {
                Button("Connect") {}.astarButton(kind)
            }
            buttonStates(kind)
        }
        row("Icon, small") {
            Button {
            } label: {
                Image(systemName: "plus")
            }
            .buttonStyle(.borderless).controlSize(.small)
        } astar: {
            Button {
            } label: {
                Image(systemName: "plus")
            }.astarButton(.quiet, size: .small)
        }
        row("Long words") {
            Button("Remove the downloaded data from this device") {}
                .buttonStyle(.bordered).controlSize(.regular)
        } astar: {
            Button("Remove the downloaded data from this device") {}.astarButton()
        }
    }

    /// Left out of the large-text picture, where size is the question and the
    /// page would be taller than the simulator can draw.
    private static func buttonStates(_ kind: AstarButtonStyle.Kind) -> some View {
        NormalTextOnly {
            row("Disabled") {
                stockButton(kind).controlSize(.regular).disabled(true)
            } astar: {
                Button("Connect") {}.astarButton(kind).disabled(true)
            }
            row("Focused") {
            } astar: {
                Button("Connect") {}.astarButton(kind)
                    .environment(\.astarShownState, AstarShownState(isFocused: true))
            }
            row("Pressed") {
            } astar: {
                Button("Connect") {}.astarButton(kind)
                    .environment(\.astarShownState, AstarShownState(isPressed: true))
            }
        }
    }

    @ViewBuilder
    private static func stockButton(_ kind: AstarButtonStyle.Kind) -> some View {
        switch kind {
        case .standard: Button("Connect") {}.buttonStyle(.bordered)
        case .prominent: Button("Connect") {}.buttonStyle(.borderedProminent)
        case .destructive: Button("Connect", role: .destructive) {}.buttonStyle(.bordered)
        case .quiet: Button("Connect") {}.buttonStyle(.borderless)
        case .link:
            #if os(macOS)
                Button("Connect") {}.buttonStyle(.link)
            #else
                Button("Connect") {}.buttonStyle(.borderless)
            #endif
        }
    }

    @ViewBuilder
    private static var disclosures: some View {
        row("Closed") {
            stockDisclosure(false)
        } astar: {
            astarDisclosure(false)
        }
        row("Open") {
            stockDisclosure(true)
        } astar: {
            astarDisclosure(true)
        }
        row("Disabled") {
            stockDisclosure(false).disabled(true)
        } astar: {
            astarDisclosure(false).disabled(true)
        }
        row("Focused") {
        } astar: {
            astarDisclosure(true).environment(\.astarShownState, AstarShownState(isFocused: true))
        }
        row("Pressed") {
        } astar: {
            astarDisclosure(false).environment(\.astarShownState, AstarShownState(isPressed: true))
        }
    }

    private static func stockDisclosure(_ open: Bool) -> some View {
        DisclosureGroup(isExpanded: .constant(open)) {
            disclosureContent
        } label: {
            disclosureLabel
        }
    }

    private static func astarDisclosure(_ open: Bool) -> some View {
        AstarDisclosure(isExpanded: .constant(open)) {
            disclosureContent
        } label: {
            disclosureLabel
        }
    }

    private static var disclosureLabel: some View {
        Label("Quick settings", systemImage: "slider.horizontal.3")
            .font(.astar(.callout, .medium))
    }

    private static var disclosureContent: some View {
        Text("What is inside")
            .font(.astar(.caption))
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private static var sliders: some View {
        sliderRow("Plain")
        sliderRow("Red", tint: AstarColor.bad)
        sliderRow("Green", tint: AstarColor.good)
        sliderRow("Orange", tint: AstarColor.warn)
        sliderRow("Blue", tint: .blue)
        sliderRow("At the start", value: 0)
        sliderRow("At the end", value: 1)
        sliderRow("Ten stops", value: 3, range: 1...10, step: 1)
        sliderRow("Ten stops, at the end", value: 10, range: 1...10, step: 1)
        row("Ten stops, stock small") {
            Slider(value: .constant(3), in: 1...10, step: 1).controlSize(.small)
        } astar: {
            astarSlider(3, 1...10, 1, AstarColor.accent)
        }
        row("Plain, stock small") {
            Slider(value: .constant(0.4)).controlSize(.small)
        } astar: {
            astarSlider(0.4, 0...1, nil, AstarColor.accent)
        }
        sliderRow("63 stops", value: 500, range: 50...1600, step: 25)
        sliderRow("29 stops", value: 500, range: 100...1500, step: 50)
        row("Disabled") {
            Slider(value: .constant(0.4)).disabled(true)
        } astar: {
            astarSlider(0.4, 0...1, nil, AstarColor.accent).disabled(true)
        }
        row("Focused") {
        } astar: {
            astarSlider(0.4, 0...1, nil, AstarColor.accent)
                .environment(\.astarShownState, AstarShownState(isFocused: true))
                // Room for the ring under the words above.
                .padding(.top, 4)
        }
        row("Focused, ten stops") {
        } astar: {
            astarSlider(1, 1...10, 1, AstarColor.accent)
                .environment(\.astarShownState, AstarShownState(isFocused: true))
                // Room for the ring under the words above.
                .padding(.top, 4)
        }
    }

    private static func sliderRow(
        _ name: String, value: Double = 0.4, range: ClosedRange<Double> = 0...1,
        step: Double? = nil, tint: Color? = nil
    ) -> some View {
        row(name) {
            if let step {
                Slider(value: .constant(value), in: range, step: step).tint(tint)
            } else {
                Slider(value: .constant(value), in: range).tint(tint)
            }
        } astar: {
            astarSlider(value, range, step, tint ?? AstarColor.accent)
        }
    }

    private static func astarSlider(
        _ value: Double, _ range: ClosedRange<Double>, _ step: Double?, _ tint: Color
    ) -> some View {
        AstarSlider(
            "Mic Level", value: .constant(value), in: range, step: step, tint: tint,
            spokenValue: "")
    }

    @ViewBuilder
    private static var steppers: some View {
        stepperRow("Between", 5)
        stepperRow("At the least", 1)
        stepperRow("At the most", 30)
        row("Small grey words, side by side") {
            stockStepper(5).font(.astar(.caption)).foregroundStyle(AstarColor.secondary)
                .fixedSize()
        } astar: {
            astarStepper(5).font(.astar(.caption)).foregroundStyle(AstarColor.secondary)
                .fixedSize()
        }
        row("Long words") {
            Stepper(longWords, value: .constant(5), in: 1...30).controlSize(.small)
        } astar: {
            AstarStepper(longWords, value: .constant(5), in: 1...30, spokenValue: "")
        }
        row("Disabled") {
            stockStepper(5).disabled(true)
        } astar: {
            astarStepper(5).disabled(true)
        }
        row("Disabled, at the most") {
            stockStepper(30).disabled(true)
        } astar: {
            astarStepper(30).disabled(true)
        }
        row("Focused") {
        } astar: {
            astarStepper(5).environment(\.astarShownState, AstarShownState(isFocused: true))
        }
        // Both halves; in use it is only ever one.
        row("Pressed") {
        } astar: {
            astarStepper(5).environment(\.astarShownState, AstarShownState(isPressed: true))
        }
    }

    private static func stepperRow(_ name: String, _ value: Int) -> some View {
        row(name) {
            stockStepper(value)
        } astar: {
            astarStepper(value)
        }
    }

    private static func stockStepper(_ value: Int) -> some View {
        Stepper("\(value) min limit", value: .constant(value), in: 1...30)
            // The size the app uses.
            .controlSize(.small)
    }

    private static func astarStepper(_ value: Int) -> some View {
        AstarStepper(
            "\(value) min limit", value: .constant(value), in: 1...30, spokenValue: "\(value)")
    }

    @ViewBuilder
    private static var fields: some View {
        fieldRow("Empty", "")
        fieldRow("Filled", "N0CALL")
        fieldRow("Secure", "password", isSecure: true)
        fieldRow("Secure, empty", "", isSecure: true)
        row("Same-width letters") {
            stockField("N0CALL").font(.astar(.body, face: .mono))
        } astar: {
            AstarTextField("Callsign", text: .constant("N0CALL"), face: .mono)
        }
        fieldRow("Too long for it", "A message that is longer than the field it is typed in")
        row("Disabled") {
            stockField("N0CALL").disabled(true)
        } astar: {
            AstarTextField("Callsign", text: .constant("N0CALL")).disabled(true)
        }
        row("Focused") {
        } astar: {
            AstarTextField("Callsign", text: .constant("N0CALL"))
                .environment(\.astarShownState, AstarShownState(isFocused: true))
        }
        row("Without a border") {
            TextField("Callsign", text: .constant("N0CALL")).textFieldStyle(.plain)
        } astar: {
            AstarTextField("Callsign", text: .constant("N0CALL"), bordered: false)
        }
    }

    private static func fieldRow(_ name: String, _ text: String, isSecure: Bool = false)
        -> some View
    {
        row(name) {
            if isSecure {
                SecureField("Callsign", text: .constant(text)).textFieldStyle(.roundedBorder)
            } else {
                stockField(text)
            }
        } astar: {
            AstarTextField("Callsign", text: .constant(text), isSecure: isSecure)
        }
    }

    private static func stockField(_ text: String) -> some View {
        TextField("Callsign", text: .constant(text)).textFieldStyle(.roundedBorder)
    }

    private static let inputs = [
        AstarOption(value: 0, title: "Built-in"), AstarOption(value: 1, title: "USB Audio"),
        AstarOption(value: 2, title: "Headset"),
    ]

    private static let networks = [
        AstarOption(value: 0, title: "AllStar", icon: .star),
        AstarOption(value: 1, title: "EchoLink", icon: .echoLink),
    ]

    /// The first is apart from the rest, and the last is ambiguous.
    private static let twins = [
        AstarOption(value: 0, title: "Off", hasDivider: true),
        AstarOption(value: 1, title: "Built-in"),
        AstarOption(value: 2, title: "USB Audio", color: AstarColor.warnText),
    ]

    @ViewBuilder
    private static var pickers: some View {
        row("Closed") {
            stockPicker(1, inputs)
        } astar: {
            astarPicker(1, inputs)
        }
        row("Icon") {
            stockPicker(0, networks)
        } astar: {
            astarPicker(0, networks)
        }
        NormalTextOnly {
            row("As wide as its place") {
                // Stock ones only grow this way inside a form.
            } astar: {
                astarPicker(1, inputs, fillsWidth: true)
            }
        }
        row("Long words") {
            stockPicker(0, [AstarOption(value: 0, title: longWords)])
        } astar: {
            astarPicker(0, [AstarOption(value: 0, title: longWords)])
        }
        row("No longer in the list") {
            stockPicker(9, inputs)
        } astar: {
            astarPicker(9, inputs)
        }
        row("Disabled") {
            stockPicker(1, inputs).disabled(true)
        } astar: {
            astarPicker(1, inputs).disabled(true)
        }
        NormalTextOnly {
            row("Focused") {
            } astar: {
                astarPicker(1, inputs)
                    .environment(\.astarShownState, AstarShownState(isFocused: true))
                    // Room for the ring under the words above.
                    .padding(.top, 4)
            }
            row("Pressed") {
            } astar: {
                astarPicker(1, inputs)
                    .environment(\.astarShownState, AstarShownState(isPressed: true))
            }
        }
        NormalTextOnly {
            row("Open") {
            } astar: {
                astarPicker(1, inputs, startsOpen: true)
            }
        }
        // Its label stays beside the face.
        row("Open, beside a label") {
        } astar: {
            HStack {
                Text("Input")
                astarPicker(1, inputs, startsOpen: true)
            }
        }
        NormalTextOnly {
            row("Open, with icons") {
            } astar: {
                astarPicker(0, networks, startsOpen: true)
            }
        }
        NormalTextOnly {
            row("Two devices with one name, open") {
            } astar: {
                AstarPickerRow(
                    "Input", selection: .constant(2), options: twins, outline: AstarColor.bad,
                    startsOpen: true)
            }
        }
        row("Open, with 40") {
        } astar: {
            astarPicker(
                20, (0..<40).map { AstarOption(value: $0, title: "Device \($0)") },
                startsOpen: true)
        }
    }

    private static func stockPicker(_ value: Int, _ options: [AstarOption<Int>]) -> some View {
        Picker("Input", selection: .constant(value)) {
            ForEach(options) { option in
                if let icon = option.icon {
                    Label(option.title, icon: icon)
                } else {
                    Text(option.title)
                }
            }
        }
        .pickerStyle(.menu)
        .labelsHidden()
    }

    private static func astarPicker(
        _ value: Int, _ options: [AstarOption<Int>], fillsWidth: Bool = false,
        startsOpen: Bool = false
    ) -> some View {
        AstarPickerRow(
            "Input", selection: .constant(value), options: options, fillsWidth: fillsWidth,
            startsOpen: startsOpen)
    }

    @ViewBuilder
    private static var segments: some View {
        segmentRow("Two", ["TS1", "TS2"])
        segmentRow("Two, small", ["TS1", "TS2"], small: true)
        segmentRow("Three", ["Fit", "Fill", "Stretch"], 1)
        segmentRow("Three, small", ["Fit", "Fill", "Stretch"], 1, small: true)
        segmentRow("Nine", nine, 3)
        segmentRow("Nine, small", nine, 3, small: true)
        NormalTextOnly {
            segmentRow("Nine short ones", (1...9).map(String.init), 4, small: true)
        }
        segmentRow("Nothing chosen", ["Fit", "Fill", "Stretch"], 7)
        row("Disabled") {
            stockSegments(["TS1", "TS2"], 0).disabled(true)
        } astar: {
            astarSegments(["TS1", "TS2"], 0).disabled(true)
        }
        NormalTextOnly {
            // All of them; in use it is only ever one.
            row("Focused") {
            } astar: {
                astarSegments(["TS1", "TS2"], 0)
                    .environment(\.astarShownState, AstarShownState(isFocused: true))
                    .padding(.top, 4)
            }
            row("Pressed") {
            } astar: {
                astarSegments(["TS1", "TS2"], 0)
                    .environment(\.astarShownState, AstarShownState(isPressed: true))
            }
        }
    }

    private static let nine = [
        "AllStar", "M17", "D-Star", "DMR", "YSF", "NXDN", "P25", "EchoLink", "Other",
    ]

    private static func segmentRow(
        _ name: String, _ titles: [String], _ chosen: Int = 0, small: Bool = false
    ) -> some View {
        row(name) {
            stockSegments(titles, chosen).controlSize(small ? .small : .regular)
                // On the Mac it will not shrink, and would push astar's out.
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading).clipped()
        } astar: {
            astarSegments(titles, chosen, size: small ? .small : .regular)
        }
    }

    private static func stockSegments(_ titles: [String], _ chosen: Int) -> some View {
        Picker("Show", selection: .constant(chosen)) {
            ForEach(titles.indices, id: \.self) { Text(titles[$0]) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
    }

    private static func astarSegments(
        _ titles: [String], _ chosen: Int, size: AstarButtonStyle.Size = .regular
    ) -> some View {
        AstarSegmented(
            "Show", selection: .constant(chosen),
            options: titles.enumerated().map { AstarOption(value: $0.offset, title: $0.element) },
            size: size)
    }

    // MARK: - Layout

    /// One state: its name, the stock control, and astar's.
    private static func row(
        _ name: String, @ViewBuilder stock: @escaping () -> some View,
        @ViewBuilder astar: @escaping () -> some View
    ) -> some View {
        GalleryRow {
            VStack(alignment: .leading, spacing: 2) {
                caption(name)
                stock()
            }
        } trailing: {
            VStack(alignment: .leading, spacing: 2) {
                // Above, it already names both.
                NormalTextOnly { caption(name) }
                astar()
            }
        }
    }

    private static func caption(_ name: String) -> some View {
        Text(name).font(.astar(.caption2)).foregroundStyle(AstarColor.secondary)
    }

    /// The pictures of one page: light, dark, light with the high-contrast
    /// outline, and on the iPhone light with text at an accessibility size.
    /// Only astar's half has the outline: the stock controls read the system
    /// setting, which a picture cannot change.
    private static func gallery(
        _ name: String, macHeight: CGFloat, largeHeight: CGFloat = 1900,
        @ViewBuilder _ rows: @escaping @MainActor () -> some View
    ) -> [ShotState] {
        func state(
            _ suffix: String, _ scheme: ColorScheme, contrast: Bool = false, large: Bool = false
        ) -> ShotState {
            var state = ShotState(
                name: "gallery-\(name)-\(suffix)", scheme: scheme,
                size: CGSize(width: 470, height: macHeight), setup: { _ in },
                view: { _ in
                    AnyView(
                        page(rows)
                            .environment(\.astarIncreasedContrast, contrast)
                            .transformEnvironment(\.dynamicTypeSize) {
                                if large { $0 = .accessibility3 }
                            })
                })
            state.isGallery = true
            state.phoneSizeOverride = CGSize(
                width: ShotCatalog.phoneSize.width,
                height: large
                    ? largeHeight
                    : min(max(ShotCatalog.phoneSize.height, macHeight * 2), tallestOnPhone))
            return large ? state.only([.phone]) : state
        }
        return [
            state("light", .light), state("dark", .dark),
            state("contrast-light", .light, contrast: true),
            state("large-light", .light, large: true),
        ]
    }

    @MainActor
    private static func page(_ rows: @MainActor () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            NormalTextOnly {
                GalleryRow {
                    Text("Stock").font(.astar(.headline))
                } trailing: {
                    Text("astar").font(.astar(.headline))
                }
            } large: {
                Text("Stock above, astar below").font(.astar(.headline))
                    // Never cut short, or a page too tall would pass for one
                    // that fits.
                    .fixedSize(horizontal: false, vertical: true)
            }
            rows()
        }
        .padding(AstarSpace.paneH)
        // The Mac's window grows to the height the page needs at its narrowest,
        // so say how narrow that is.
        .frame(minWidth: 390, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .panelBackground()
    }
}

/// The stock half on the left and astar's on the right, or one above the
/// other when the text is too large for two columns.
private struct GalleryRow<Leading: View, Trailing: View>: View {
    @ViewBuilder let leading: () -> Leading
    @ViewBuilder let trailing: () -> Trailing

    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        let layout =
            textSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(alignment: .top, spacing: 20))
        layout {
            leading().frame(maxWidth: .infinity, alignment: .leading)
            trailing().frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct NormalTextOnly<Content: View, Large: View>: View {
    @ViewBuilder let content: () -> Content
    @ViewBuilder var large: () -> Large

    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        if textSize.isAccessibilitySize { large() } else { content() }
    }
}

extension NormalTextOnly where Large == EmptyView {
    init(@ViewBuilder content: @escaping () -> Content) {
        self.init(content: content, large: { EmptyView() })
    }
}
