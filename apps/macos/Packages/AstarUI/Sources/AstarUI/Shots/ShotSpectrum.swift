// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import AstarCore
import SwiftUI

/// The fixed sound behind the 3D spectrum's pictures: made-up speech, the
/// same every run.
extension ShotCatalog {
    /// Three seconds of a call: the far station, then a transmit stretch in
    /// the middle, then the far station again. It ends as a syllable is
    /// swelling, so the live line stands apart from the copies behind it.
    static let spectrumHistory = spectrumHistory(framesPerSecond: 62.5)

    /// The same with another number of frames a second. 10 give thirty lines,
    /// few enough for the shapes to draw them all.
    static func spectrumHistory(
        framesPerSecond: Double, seconds: Double = 3
    ) -> SpectrumHistory {
        history(seconds: seconds, framesPerSecond: framesPerSecond) { time in
            let tenths = (time - seconds + 3) * 10
            return (speech(at: 1.7 + tenths), (8..<16).contains(tenths))
        }
    }

    /// `seconds` of sound, read 30 times a second as the app does. `sound`
    /// gives the bins at a time, counted from 0, and whether they were sent.
    static func history(
        seconds: Double, framesPerSecond: Double, _ sound: (Double) -> ([Float], Bool)
    ) -> SpectrumHistory {
        var history = SpectrumHistory(seconds: seconds, framesPerSecond: framesPerSecond)
        var made = 0
        for poll in 1...Int(seconds * 30 + 2) {
            let due = Int(Double(poll) / 30 * framesPerSecond + 1e-6)
            let frames = (made..<due).map { sound(Double($0) / framesPerSecond) }
            made = due
            // A poll with sound from both sides of a switch gives it in two.
            let first = frames.first?.1 ?? false
            let same = frames.prefix { $0.1 == first }
            let rest = frames.dropFirst(same.count)
            history.append(
                same.map(\.0), isTransmit: first,
                elapsed: rest.isEmpty ? 1.0 / 30 : 1.0 / 60)
            if let sent = rest.first?.1 {
                history.append(rest.map(\.0), isTransmit: sent, elapsed: 1.0 / 60)
            }
        }
        return history
    }

    /// One more poll, for the change checks: a frame from the middle of a
    /// syllable, loud enough to reach the top of the scale.
    static func appendLoudReading(to history: inout SpectrumHistory) {
        history.append([speech(at: 63)], isTransmit: false, elapsed: 1.0 / 30)
    }

    /// A fifth of a second of that: enough new lines for one of them to be
    /// among those the shapes draw.
    static func appendLoudRidges(to history: inout SpectrumHistory) {
        for _ in 0..<6 {
            history.append(
                [speech(at: 63), speech(at: 63)], isTransmit: false, elapsed: 1.0 / 30)
        }
    }

    /// Speech-like bins: four humps that drift in pitch and swell with each
    /// syllable, over a low, slightly uneven noise floor. `ridge` counts time
    /// in tenths of a second.
    private static func speech(at ridge: Double) -> [Float] {
        let syllable = pow(max(0, sin(ridge * 0.62) + 0.25 * sin(ridge * 0.23)), 0.7)
        let humps: [(centre: Double, width: Double, level: Double)] = [
            (0.42 + 0.03 * sin(ridge * 0.21), 0.075, 88),
            (0.53 + 0.02 * sin(ridge * 0.33), 0.035, 76),
            (0.72 + 0.03 * sin(ridge * 0.17 + 1), 0.050, 82),
            (0.86 + 0.02 * sin(ridge * 0.27 + 2), 0.030, 78),
        ]
        return (0..<256).map { bin in
            let x = Double(bin) / 255
            let noise =
                5 + 1.5 * sin(x * 61 + ridge * 1.7) + 1.2 * sin(x * 137 - ridge * 2.3)
            let voice =
                humps.map { hump in
                    hump.level * exp(-pow((x - hump.centre) / hump.width, 2))
                }.max() ?? 0
            return Float(-120 + noise + syllable * voice)
        }
    }
}

extension ShotCatalog {
    /// The call spectrum in 3D, and the same at the Mac window's narrowest,
    /// where the legend, the switch and the ridges have the least room.
    static var spectrum3D: [ShotState] {
        both("levels-open-3d", open3D).map(\.tallOnPhone)
            + both("levels-open-3d-narrow", size: CGSize(width: 310, height: 760), open3D)
            .map { $0.only([.mac]) }
            + both("levels-open-3d-rainbow", open3DRainbow).map(\.tallOnPhone)
            + both(
                "levels-open-3d-rainbow-narrow", size: CGSize(width: 310, height: 760),
                open3DRainbow
            ).map { $0.only([.mac]) }
            + both("levels-open-3d-solid") { open3D($0, look: .solid) }.map(\.tallOnPhone)
            + both("levels-open-3d-tinted") { open3D($0, look: .tinted) }.map(\.tallOnPhone)
            + both("levels-open-3d-dark-lines") { open3D($0, look: .darkLines) }
            .map(\.tallOnPhone)
    }

    /// Settings → Spectrum where it has the least room: the Mac window at its
    /// narrowest, and the iPhone with large accessibility text. Both are drawn
    /// taller: words take more lines in the narrow window, and on the iPhone
    /// the folded sections above it grow as well.
    static var spectrumSettingsFits: [ShotState] {
        let narrow = both(
            "settings-spectrum-narrow", size: CGSize(width: 310, height: 1500)
        ) { openSettings($0, expanded: .spectrum) }
        var largeText = ShotState(
            name: "settings-spectrum-large-text-light", scheme: .light, size: settingsSize,
            setup: { openSettings($0, expanded: .spectrum) },
            view: { AnyView(popover($0).environment(\.dynamicTypeSize, .accessibility2)) })
        // Past 2730 points, which is 8192 pixels, a picture comes out black.
        largeText.phoneSizeOverride = CGSize(width: phoneSize.width, height: 2700)
        return narrow.map { $0.only([.mac]) } + [largeText, largestText].map { $0.only([.phone]) }
    }

    /// The section alone at the iPhone's largest text, where the samples of the
    /// 3D style go one below the other. The whole page is too long to draw then.
    private static var largestText: ShotState {
        var state = ShotState(
            name: "settings-spectrum-largest-text-light", scheme: .light, size: settingsSize,
            setup: { openSettings($0, expanded: .spectrum) },
            view: { env in
                AnyView(
                    List { SpectrumSettingsView() }
                        .listStyle(.inset)
                        .astarCloseSections()
                        .environment(\.defaultMinListRowHeight, 4)
                        .environment(env.settingsDisclosure)
                        .environment(\.dynamicTypeSize, .accessibility5))
            })
        state.phoneSizeOverride = CGSize(width: phoneSize.width, height: 2700)
        return state
    }

    /// New ridges must push the others back and be drawn at the front.
    static var spectrum3DUpdates: ShotChangeCheck {
        ShotChangeCheck(
            name: "spectrum-3d-updates", before: light3D("levels-open-3d-light", open3D),
            mutate: { appendLoudRidges(to: &$0.spectrumHistory.history) },
            target: light3D("levels-open-3d-later-light") { env in
                open3D(env)
                appendLoudRidges(to: &env.spectrumHistory.history)
            })
    }

    /// One new reading must move the live line.
    static var spectrum3DLive: ShotChangeCheck {
        ShotChangeCheck(
            name: "spectrum-3d-live", before: light3D("levels-open-3d-light", open3D),
            mutate: { appendLoudReading(to: &$0.spectrumHistory.history) },
            target: light3D("levels-open-3d-live-light") { env in
                open3D(env)
                appendLoudReading(to: &env.spectrumHistory.history)
            })
    }

    /// Moving the noise floor must redraw every ridge of an open graph,
    /// those already standing included.
    static var spectrum3DFloor: ShotChangeCheck {
        ShotChangeCheck(
            name: "spectrum-3d-floor", before: light3D("levels-open-3d-light", open3D),
            mutate: { $0.defaults.set(-80.0, forKey: Spectrum3DFloorPref.key) },
            target: light3D("levels-open-3d-floor-80-light") { env in
                env.defaults.set(-80.0, forKey: Spectrum3DFloorPref.key)
                open3D(env)
            })
    }

    /// Picking the other colours must recolour every ridge of an open graph
    /// at once, and swap the legend with them.
    static var spectrum3DColors: ShotChangeCheck {
        ShotChangeCheck(
            name: "spectrum-3d-colors", before: light3D("levels-open-3d-light", open3D),
            mutate: { $0.defaults.set(RidgeColors.rainbow.rawValue, forKey: RidgeColors.key) },
            target: light3D("levels-open-3d-rainbow-light", open3DRainbow))
    }

    /// Picking another style must redraw every ridge of an open graph at once.
    static var spectrum3DLook: ShotChangeCheck {
        ShotChangeCheck(
            name: "spectrum-3d-look", before: light3D("levels-open-3d-light", open3D),
            mutate: { $0.defaults.set(RidgeLook.solid.rawValue, forKey: RidgeLook.key) },
            target: light3D("levels-open-3d-solid-light") { open3D($0, look: .solid) })
    }

    private static func light3D(
        _ name: String, _ setup: @escaping @MainActor (ShotEnvironment) -> Void
    ) -> ShotState {
        ShotState(
            name: name, scheme: .light, size: mainSize, setup: setup, view: { popover($0) }
        ).tallOnPhone
    }

    @MainActor
    private static func open3D(_ env: ShotEnvironment) {
        env.defaults.set(true, forKey: "ui.spectrumExpanded")
        env.defaults.set(true, forKey: "ui.spectrum3D")
        receiving(env)
    }

    @MainActor
    private static func open3D(_ env: ShotEnvironment, look: RidgeLook) {
        env.defaults.set(look.rawValue, forKey: RidgeLook.key)
        open3D(env)
    }

    @MainActor
    private static func open3DRainbow(_ env: ShotEnvironment) {
        env.defaults.set(RidgeColors.rainbow.rawValue, forKey: RidgeColors.key)
        open3D(env)
    }
}
