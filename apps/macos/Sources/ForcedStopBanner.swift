// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

#if os(macOS)
    import AstarCore
    import AstarStation
    import SwiftUI

    /// The orange line under the call controls that says why transmitting
    /// stopped when the operator did not stop it: "Transmit stopped after 2
    /// minutes. Release to talk again." or "Transmit stopped: B02PTT
    /// disconnected. Release the button, then press again."
    ///
    /// A transmit time-out latches every source it cut off, and a Bluetooth
    /// link lost while the button was held latches the button (an idle drop
    /// latches nothing: decided 2026-10-09, Rob, conditional latch), so the
    /// next press does nothing until the old one is released. Without this
    /// line that looks
    /// like a broken button. The text, which of the two stops is newer, and when
    /// it hides (8 s after the stop, or once a new key-up starts after it) are
    /// all `BluetoothPTTPresentation.bannerText`. This view re-reads it once a
    /// second, from a loop that runs while it is on screen, so the 8 s window
    /// closes on its own. No animation: it appears and
    /// disappears in place, which also respects Reduce Motion.
    struct ForcedStopBanner: View {
        @Environment(CallSession.self) private var session
        @Environment(BluetoothPTTController.self) private var bluetooth

        /// The clock the 8 s window is measured against, moved on once a
        /// second by the loop below while the banner could show.
        @State private var now = Date()

        var body: some View {
            if session.lastForcedStop != nil || bluetoothStop != nil {
                // A stack, so the once-a-second loop keeps running after the
                // text hides: a newer stop has to be able to hide again.
                ZStack {
                    if let text = BluetoothPTTPresentation.bannerText(
                        engine: session.lastForcedStop, bluetooth: bluetoothStop,
                        shortName: shortName, now: now,
                        keyedSince: session.keyedSince)
                    {
                        Label(text, systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 14)
                            .padding(.bottom, 8)
                            // VoiceOver hears this from AccessibilityAnnouncer
                            // the moment it happens; here it is one readable
                            // element for someone exploring the card later.
                            .accessibilityElement(children: .combine)
                    }
                }
                // Before the first frame: a banner coming back for a stop
                // that is already old must not show it for one frame on a
                // clock left over from last time.
                .onAppear { now = Date() }
                // Cancelled when the banner leaves the view tree.
                .task {
                    while !Task.isCancelled {
                        now = Date()
                        try? await Task.sleep(nanoseconds: 1_000_000_000)
                    }
                }
            }
        }

        /// A Bluetooth release only counts while a Bluetooth device is attached;
        /// after a switch to a serial config an old release must not resurface.
        private var bluetoothStop: BluetoothForcedRelease? {
            bluetooth.device == nil ? nil : bluetooth.lastForcedStop
        }

        /// Only Bluetooth wording uses the short name, and `bluetoothStop` is nil
        /// whenever there is no device, so the empty fallback is never shown.
        private var shortName: String { bluetooth.device?.namePrefix ?? "" }
    }
#endif
