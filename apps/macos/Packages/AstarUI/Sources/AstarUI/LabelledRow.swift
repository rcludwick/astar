// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import AstarCore
import SwiftUI

/// A label with its control beside it. At the iPhone's accessibility text
/// sizes there is no room for both on one line, so the control goes under it.
struct LabelledRow<Label: View, Control: View>: View {
    var alignment: VerticalAlignment = .center
    @ViewBuilder let label: () -> Label
    @ViewBuilder let control: () -> Control

    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        let layout =
            textSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
            : AnyLayout(HStackLayout(alignment: alignment, spacing: AstarSpace.gutter))
        layout {
            label()
            control()
        }
    }
}

/// A label, a slider, and what the slider is set to. The last is in a column as
/// wide as its longest value, so that the slider keeps its length as it moves.
struct SliderRow<Label: View>: View {
    private let slider: AstarSlider
    private let readout: Text
    private let label: Label
    @ScaledMetric private var readoutWidth: CGFloat

    init(_ slider: AstarSlider, readout: Text, readoutWidth: CGFloat = 40, label: Label) {
        self.slider = slider
        self.readout = readout
        self.label = label
        self._readoutWidth = ScaledMetric(wrappedValue: readoutWidth, relativeTo: .caption)
    }

    var body: some View {
        LabelledRow {
            label
        } control: {
            HStack(spacing: AstarSpace.gutter) {
                slider
                readout
                    .font(.astar(.caption, face: .digits))
                    .foregroundStyle(AstarTone.secondary)
                    .frame(width: readoutWidth, alignment: .trailing)
            }
        }
    }
}

/// Beside a device picker whose choice has the name of more than one device.
/// The picker has a red outline then too, and this says why in words.
struct AmbiguousDeviceMark: View {
    var body: some View {
        AstarIconView(.warningFill)
            .foregroundStyle(AstarColor.bad)
            .font(.astar(.caption))
            .help(
                "More than one device has this name. astar can't tell them apart, so it "
                    + "can't open the one you choose. Unplug one of them."
            )
            .accessibilityLabel("Ambiguous device")
    }
}

extension AstarOption where Value == String? {
    /// The choices of a sound device picker: the system's own, then one for
    /// each name. The engine finds a device by its name and refuses one that two
    /// devices share, so a second row for it would be no second choice. Such a
    /// name is in the warning colour.
    ///
    /// A saved device that is not plugged in is named too, or the picker would
    /// not say what is saved. `listed` is `AudioDeviceMonitor.hasListed`.
    static func soundDevices(
        _ devices: [String], saved: String?, listed: Bool
    ) -> [AstarOption] {
        let ambiguous = Set(AudioDeviceList.duplicated(in: devices))
        return [AstarOption(value: nil, title: "System Default")]
            + AudioDeviceList.selectable(from: devices).map {
                AstarOption(
                    value: $0, title: $0,
                    color: ambiguous.contains($0) ? AstarColor.warnText : nil)
            } + missing(saved, from: devices, listed: listed)
    }

    /// The choices of the Monitor picker: Off, apart from the rest, then each
    /// output it may use.
    static func monitors(_ choices: [String], saved: String?, listed: Bool) -> [AstarOption] {
        [AstarOption(value: nil, title: "Off", hasDivider: true)]
            + choices.map { AstarOption(value: $0, title: $0) }
            + missing(saved, from: choices, listed: listed)
    }

    static func micProfiles(_ profiles: [MicProfile]) -> [AstarOption] {
        [AstarOption(value: nil, title: "Default (no filter)")]
            + profiles.map { AstarOption(value: $0.id, title: $0.name) }
    }

    /// The saved device when a picker does not offer it. The list of devices
    /// takes a moment to arrive, and until then one that is plugged in is
    /// missing too, so nothing is said about that yet.
    private static func missing(
        _ saved: String?, from choices: [String], listed: Bool
    ) -> [AstarOption] {
        guard let saved, !choices.contains(saved) else { return [] }
        return [AstarOption(value: saved, title: listed ? "\(saved) (not connected)" : saved)]
    }
}

extension AstarOption where Value == String {
    /// The choices where a device must be named, as in the setup wizard: there
    /// is no System Default, and empty is nothing chosen yet.
    static func namedDevices(_ names: [String], chosen: String, listed: Bool) -> [AstarOption] {
        names.map { AstarOption(value: $0, title: $0) }
            + AstarOption<String?>.missing(
                chosen.isEmpty ? nil : chosen, from: names, listed: listed
            ).map { AstarOption(value: chosen, title: $0.title) }
    }
}
