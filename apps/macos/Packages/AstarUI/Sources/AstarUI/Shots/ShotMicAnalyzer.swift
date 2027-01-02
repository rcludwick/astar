// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import AstarCore
import SwiftUI

/// The mic analyzer's pictures: a made-up microphone with three steady tones
/// over its noise, the same every run.
extension ShotCatalog {
    /// The tones, in hertz. Analyzing the microphone finds the same three.
    static let micTones: [Double] = [610, 1950, 3100]
    static let micCharacterization = """
        {"noise_floor_dbfs": -71, "notches": [{"freq_hz": 610, "q": 30},
         {"freq_hz": 1950, "q": 30}, {"freq_hz": 3100, "q": 30}]}
        """

    /// Three seconds of that microphone. Someone says a short word near the
    /// middle.
    static let micHistory = micHistory(framesPerSecond: 31.25)

    static func micHistory(framesPerSecond: Double) -> SpectrumHistory {
        history(seconds: 3, framesPerSecond: framesPerSecond) {
            (mic(at: $0 * 10, hearing: micTones, levels: [-44, -50, -53]), false)
        }
    }

    /// A whine and its overtones: six tones, the most Analyze marks. They are
    /// about as high as six in a row can be, where their planes overlap most.
    static let combTones: [Double] = (1...6).map { 600 * Double($0) }
    static let combCharacterization: String = {
        let notches = combTones.map { "{\"freq_hz\": \($0), \"q\": 20}" }
        return "{\"noise_floor_dbfs\": -71, \"notches\": [\(notches.joined(separator: ", "))]}"
    }()
    static let combHistory = history(seconds: 3, framesPerSecond: 31.25) {
        (mic(at: $0 * 10, hearing: combTones, levels: [-44, -38, -40, -47, -50, -54]), false)
    }

    /// `ridge` counts time in tenths of a second.
    private static func mic(
        at ridge: Double, hearing hz: [Double], levels: [Double]
    ) -> [Float] {
        let tones = hz.compactMap {
            SpectrumAxis.binFraction($0, binCount: 256, topHz: 3900)
        }
        let word = exp(-pow((ridge - 14) / 2.5, 2))
        return (0..<256).map { bin in
            let x = Double(bin) / 255
            let noise = -84 + 2.5 * sin(x * 61 + ridge * 1.7) + 2 * sin(x * 137 - ridge * 2.3)
            let voice = -84 + 46 * word * exp(-pow((x - 0.42) / 0.12, 2))
            let tone =
                zip(tones, levels).map { $1 - pow((x - $0) / 0.006, 2) * 6 }.max()
                ?? -120
            return Float(max(noise, voice, tone))
        }
    }

    static var micAnalyzer: [ShotState] {
        let narrow = CGSize(width: 310, height: 760)
        // The smallest iPhone, with the largest text below the accessibility
        // sizes: the least room the name row ever has at an ordinary size.
        var largeText = ShotState(
            name: "mic-analyzer-3d-large-text-light", scheme: .light, size: narrow,
            setup: { env in
                analyzedMic3D(env)
                env.micCharacterization.profileName = "Desk microphone"
            },
            view: { AnyView(popover($0).environment(\.dynamicTypeSize, .xxxLarge)) })
        largeText.phoneSizeOverride = CGSize(width: 320, height: 760)
        // The graph is dark on both pages, so one page is enough here.
        let comb = ShotState(
            name: "mic-analyzer-3d-comb-light", scheme: .light, size: analyzerSize,
            setup: analyzedComb3D, view: { popover($0) })
        let narrowComb = ShotState(
            name: "mic-analyzer-3d-comb-narrow-light", scheme: .light, size: narrow,
            setup: analyzedComb3D, view: { popover($0) })
        return [largeText.only([.phone]), comb, narrowComb.only([.mac])]
            + both("mic-analyzer", size: analyzerSize) { $0.navigation.pane = .micAnalyzer }
            + both("mic-analyzer-narrow", size: narrow, analyzedMic).map { $0.only([.mac]) }
            // Two microphones with the chosen one's name. A phone lists none.
            + both("mic-analyzer-clash", size: analyzerSize) { env in
                env.deviceSource.plugIn(input: clashingInput)
                env.micCharacterization.selectedInput = clashingInput
                env.navigation.pane = .micAnalyzer
            }.map { $0.only([.mac]) }
            + both("mic-analyzer-3d", size: analyzerSize, analyzedMic3D)
            + both("mic-analyzer-3d-narrow", size: narrow, analyzedMic3D).map { $0.only([.mac]) }
            + both("mic-analyzer-3d-rainbow", size: analyzerSize, analyzedMic3DRainbow)
            + both("mic-analyzer-3d-rainbow-narrow", size: narrow, analyzedMic3DRainbow)
            .map { $0.only([.mac]) }
            + both("mic-analyzer-3d-solid", size: analyzerSize) { env in
                env.defaults.set(RidgeLook.solid.rawValue, forKey: RidgeLook.key)
                analyzedMic3D(env)
            }
            + both("mic-analyzer-in-call", size: analyzerSize, micInCall)
            + both("mic-analyzer-3d-in-call", size: analyzerSize) { env in
                env.defaults.set(true, forKey: MicSpectrum3DPref.key)
                env.spectrumHistory.history = SpectrumHistory()
                micInCall(env)
            }
    }

    /// The pane opened while a call has the microphone.
    @MainActor
    private static func micInCall(_ env: ShotEnvironment) {
        env.station.callHasMicrophone = true
        env.station.snapshot = ShotStation.answered
        env.session.poll()
        env.navigation.pane = .micAnalyzer
    }

    /// A new ridge must reach the 3D graph of the open pane.
    static var micAnalyzer3DUpdates: ShotChangeCheck {
        ShotChangeCheck(
            name: "mic-analyzer-3d-updates",
            before: mic3DState("mic-analyzer-3d-plain-light", mic3D),
            mutate: { appendLoudRidges(to: &$0.spectrumHistory.history) },
            target: mic3DState("mic-analyzer-3d-later-light") { env in
                mic3D(env)
                appendLoudRidges(to: &env.spectrumHistory.history)
            })
    }

    /// Dragging the slider must move the threshold line in 3D too.
    static var micAnalyzer3DThreshold: ShotChangeCheck {
        ShotChangeCheck(
            name: "mic-analyzer-3d-threshold",
            before: mic3DState("mic-analyzer-3d-plain-light", mic3D),
            mutate: { $0.micCharacterization.thresholdDbfs = -40 },
            target: mic3DState("mic-analyzer-3d-threshold-40-light") { env in
                env.defaults.set(-40.0, forKey: "micAnalyzer.thresholdDbfs")
                mic3D(env)
            })
    }

    /// Picking another style must redraw the open pane too.
    static var micAnalyzer3DLook: ShotChangeCheck {
        ShotChangeCheck(
            name: "mic-analyzer-3d-look",
            before: mic3DState("mic-analyzer-3d-plain-light", mic3D),
            mutate: { $0.defaults.set(RidgeLook.solid.rawValue, forKey: RidgeLook.key) },
            target: mic3DState("mic-analyzer-3d-plain-solid-light") { env in
                env.defaults.set(RidgeLook.solid.rawValue, forKey: RidgeLook.key)
                mic3D(env)
            })
    }

    private static func mic3DState(
        _ name: String, _ setup: @escaping @MainActor (ShotEnvironment) -> Void
    ) -> ShotState {
        ShotState(
            name: name, scheme: .light, size: analyzerSize, setup: setup, view: { popover($0) })
    }

    @MainActor
    private static func mic3D(_ env: ShotEnvironment) {
        env.defaults.set(true, forKey: MicSpectrum3DPref.key)
        openMic(env, hearing: micHistory)
    }

    /// The pane listening to the microphone above. The 3D graph draws the
    /// fixed history, and what the pane reads itself is its last line.
    @MainActor
    private static func openMic(_ env: ShotEnvironment, hearing history: SpectrumHistory) {
        env.spectrumHistory.history = history
        env.station.micBins = history.live?.bins ?? []
        env.navigation.pane = .micAnalyzer
    }

    /// The same once Analyze has found the tones.
    @MainActor
    private static func analyzedMic(_ env: ShotEnvironment) {
        analyze(env, hearing: micHistory, finding: micCharacterization)
    }

    @MainActor
    private static func analyze(
        _ env: ShotEnvironment, hearing history: SpectrumHistory, finding result: String
    ) {
        openMic(env, hearing: history)
        env.station.characterization = result
        let mic = env.micCharacterization
        mic.analyze()
        env.track {
            while mic.analyzing { try? await Task.sleep(nanoseconds: 5_000_000) }
        }
    }

    @MainActor
    private static func analyzedMic3D(_ env: ShotEnvironment) {
        env.defaults.set(true, forKey: MicSpectrum3DPref.key)
        analyzedMic(env)
    }

    @MainActor
    private static func analyzedComb3D(_ env: ShotEnvironment) {
        env.defaults.set(true, forKey: MicSpectrum3DPref.key)
        env.micCharacterization.harmonicComb = true
        analyze(env, hearing: combHistory, finding: combCharacterization)
    }

    @MainActor
    private static func analyzedMic3DRainbow(_ env: ShotEnvironment) {
        env.defaults.set(RidgeColors.rainbow.rawValue, forKey: RidgeColors.key)
        analyzedMic3D(env)
    }
}
