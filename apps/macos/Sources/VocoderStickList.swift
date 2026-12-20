// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

#if os(macOS)
    import AstarCore
    import AstarStation
    import SwiftUI

    /// Every vocoder stick astar knows about, in one list: the trusted ones
    /// first, then each plugged-in stick that is not trusted yet.
    ///
    /// Settings → Hardware and the setup wizard's dongle page both draw it.
    /// It owns the 2-second loop that lists USB devices, refreshes the
    /// engine's stick report, and lets a xombe stick that was just plugged in
    /// be trusted by itself (`adoptAutoTrustableSticks()`). That call lives
    /// only in this loop, which runs only while one of those screens is up,
    /// and never in `refresh()`.
    struct VocoderStickList: View {
        @Environment(VocoderSettings.self) private var vocoders
        /// Whether trusted rows offer Remove (the wizard removes nothing).
        var allowsRemove: Bool = true
        /// Runs after each pass of the loop.
        var onTick: () -> Void = {}

        var body: some View {
            VStack(spacing: 6) {
                ForEach(vocoders.trusted) { stick in
                    TrustedVocoderRow(
                        stick: stick,
                        connected: vocoders.isConnected(serial: stick.serial),
                        port: vocoders.port(serial: stick.serial),
                        remove: allowsRemove ? { vocoders.remove(serial: stick.serial) } : nil,
                        report: vocoders.stickReport?.sticks.first { $0.serial == stick.serial })
                }
                ForEach(vocoders.addableCandidates, id: \.serial) { candidate in
                    DetectedVocoderRow(candidate: candidate, onEnrolled: onTick)
                }
            }
            .task {
                while !Task.isCancelled {
                    vocoders.refresh()
                    vocoders.refreshStickReport()
                    await vocoders.adoptAutoTrustableSticks()
                    onTick()
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                }
            }
        }
    }

    /// One plugged-in stick that is not trusted yet.
    struct DetectedVocoderRow: View {
        @Environment(VocoderSettings.self) private var vocoders
        let candidate: VocoderCandidate
        /// Runs after a successful "Use This Stick", so the screen updates at once.
        var onEnrolled: () -> Void = {}

        private var title: String { candidate.product ?? "USB device" }
        private var checking: Bool { vocoders.enrollingSerial == candidate.serial }

        /// A xombe stick the automatic check tried and could not trust. The
        /// same identity is already opened unprompted, so a click may retry.
        private var canTryAgain: Bool {
            VocoderAutoTrust.qualifies(candidate)
                && !vocoders.dismissed.contains(candidate.serial)
                && vocoders.outcomes[candidate.serial].map { !$0.isTrusted } == true
        }

        private func enrolByHand() {
            Task { @MainActor in
                if let outcome = await vocoders.enrol(candidate) {
                    AccessibilityAnnouncer.post(
                        VocoderOutcomeSummary(outcome).title, priority: .high)
                }
                onEnrolled()
            }
        }

        var body: some View {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "circle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(height: 16)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(title).font(.callout).lineLimit(1)
                        Text(candidate.serial)
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                        Text(candidate.port)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer(minLength: 8)
                    if !checking, vocoders.needsConfirmation(candidate) {
                        Button("Use This Stick") { enrolByHand() }
                            .controlSize(.small)
                            .disabled(vocoders.enrollingSerial != nil)
                            .accessibilityLabel("Use \(title), serial \(candidate.serial)")
                    } else if !checking, canTryAgain {
                        Button("Try Again") { enrolByHand() }
                            .controlSize(.small)
                            .disabled(vocoders.enrollingSerial != nil)
                            .accessibilityLabel("Try \(title) again, serial \(candidate.serial)")
                    }
                }
                detail
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(8)
            .background(
                Color.secondary.opacity(0.06),
                in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .accessibilityElement(children: .contain)
            .accessibilityLabel(
                "Detected stick, \(title), serial \(candidate.serial), not in use yet")
        }

        @ViewBuilder
        private var detail: some View {
            if checking {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Checking…").font(.caption.weight(.medium))
                        Text("Asking the chip what it is. This takes a couple of seconds.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .accessibilityElement(children: .combine)
            } else if vocoders.needsConfirmation(candidate),
                !VocoderAutoTrust.qualifies(candidate)
            {
                Label {
                    Text(
                        "Make sure this is not a radio’s CAT/PTT cable. Using it opens the "
                            + "device, and on a radio cable that can key the transmitter."
                    )
                    .fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
                outcomeLine
            } else {
                outcomeLine
            }
        }

        @ViewBuilder
        private var outcomeLine: some View {
            if let outcome = vocoders.outcomes[candidate.serial], !outcome.isTrusted {
                let summary = VocoderOutcomeSummary(outcome)
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: summary.systemImage)
                        .foregroundStyle(Color.orange)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(summary.title).font(.caption.weight(.medium))
                        Text(summary.detail)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        if outcome.result == .unsupported {
                            Text(
                                "astar drives the AMBE-3000 (DVstick 30, ThumbDV) and the "
                                    + "AMBE-3003 (DVstick 33)."
                            )
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .font(.caption)
            }
        }
    }
#endif
