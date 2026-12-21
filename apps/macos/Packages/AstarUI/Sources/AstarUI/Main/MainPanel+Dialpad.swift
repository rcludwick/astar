// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import AstarCore
import AstarStation
import SwiftUI

#if os(macOS)
    import AppKit
#endif

extension MainPanel {
    /// The "Dialpad" disclosure: the 16-key DTMF keypad behind a native
    /// `DisclosureGroup`. Default collapsed; expansion is remembered across
    /// launches (`ui.dtmfExpanded`).
    ///
    /// IDLE (not connected): the keypad is purely an input method that appends
    /// into the node-entry field above — the restored Node-number `TextField`
    /// is the single source of truth (the physical keyboard types into it too).
    /// No separate display / Connect here. CONNECTED: compose-then-send
    /// (astar-7d21) — taps and the keyboard build an editable command, and
    /// Send plays it as one engine-timed tone sequence; nothing goes on the
    /// air while composing.
    var dialpadSection: some View {
        DisclosureGroup(isExpanded: $dtmfExpanded) {
            VStack(spacing: 10) {
                // Connected mode gets the compose/Send command bar above the
                // keypad. Idle mode has no display here — the keypad feeds
                // the node-entry field above.
                if isInCall { dialpadCommandBar }
                if isInCall && !dtmfHistory.isEmpty { dialpadHistoryLine }
                dialpadKeypad
                Text(
                    isInCall
                        ? "Compose a command, then Send plays it as tones (e.g. *3\u{200B}<node>)."
                        : "Tap to type into the node number above, or use your keyboard."
                )
                .font(.caption2)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } label: {
            Label("Dialpad", systemImage: "circle.grid.3x3.fill")
                .font(.callout.weight(.medium))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    /// Whether a composed command is currently playing out. Latches on the
    /// local echo (`dtmfPlaying`) so the field locks the instant Send is
    /// pressed, before the next snapshot poll reports engine progress.
    private var isSequencePlaying: Bool { dtmfPlaying != nil || session.dtmfTotal > 0 }

    /// Connected-mode command bar (astar-7d21): an editable compose field
    /// with Clear + Send while idle; a locked progress readout (played
    /// digits dimmed) with Stop while the sequence plays.
    private var dialpadCommandBar: some View {
        HStack(spacing: 8) {
            if let playing = dtmfPlaying {
                let split = DialpadComposer.progressSplit(
                    command: playing, played: session.dtmfPlayed)
                (Text(split.played).foregroundColor(.secondary) + Text(split.pending))
                    .font(.title3.monospaced())
                    .lineLimit(1)
                    .truncationMode(.head)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(
                        Color.secondary.opacity(0.10),
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                    )
                    .accessibilityLabel("Sending command")
                    .accessibilityValue(playing)

                Button(action: stopDTMFCommand) {
                    Image(systemName: "stop.circle.fill").font(.title3)
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.red)
                .help("Stop sending — drops the rest of the command")
                .accessibilityLabel("Stop sending")
            } else {
                TextField("Command (e.g. *3 node)", text: $dtmfCommand)
                    .textFieldStyle(.roundedBorder)
                    .font(.body.monospaced())
                    .onChange(of: dtmfCommand) { value in
                        // Paste-safe 16-key filter; lowercase a-d uppercase.
                        let filtered = DialpadComposer.filtered(value)
                        if filtered != value { dtmfCommand = filtered }
                    }
                    .onSubmit(sendDTMFCommand)
                    .accessibilityLabel("DTMF command")

                Button {
                    dtmfCommand = ""
                } label: {
                    Image(systemName: "xmark.circle").font(.body)
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .disabled(dtmfCommand.isEmpty)
                .help("Clear the command")
                .accessibilityLabel("Clear command")

                Button(action: sendDTMFCommand) {
                    Image(systemName: "paperplane.fill").font(.body)
                }
                .buttonStyle(.borderedProminent)
                .disabled(
                    !DialpadComposer.canSend(
                        command: dtmfCommand,
                        answered: session.status == .answered,
                        playing: isSequencePlaying)
                )
                .help("Send the command as touch tones")
                .accessibilityLabel("Send command")
            }
        }
    }

    /// The subdued per-call "Sent" history line under the command bar.
    private var dialpadHistoryLine: some View {
        Text("Sent: \(dtmfHistory.joined(separator: " · "))")
            .font(.caption.monospaced())
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.head)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityLabel("Commands sent")
            .accessibilityValue(dtmfHistory.joined(separator: ", "))
    }

    /// The full 16-key DTMF grid: 1-9 * 0 #, with the A/B/C/D column on the
    /// right (4×4). Each key taps through to `dialpadTap`, which appends (idle)
    /// or sends one tone (connected). A-D are DTMF-only — they send tones when
    /// connected but are disabled when idle (not valid node-number characters,
    /// see `dialpadKeyEnabled(_:)`).
    private var dialpadKeypad: some View {
        let rows: [[String]] = [
            ["1", "2", "3", "A"],
            ["4", "5", "6", "B"],
            ["7", "8", "9", "C"],
            ["*", "0", "#", "D"],
        ]
        return VStack(spacing: 8) {
            ForEach(rows, id: \.self) { row in
                HStack(spacing: 8) {
                    ForEach(row, id: \.self) { key in
                        DialpadKey(
                            label: key,
                            flashed: flashedKey == key,
                            enabled: dialpadKeyEnabled(key),
                            action: { dialpadTap(key) }
                        )
                    }
                }
            }
        }
    }

    /// The A/B/C/D keys (DTMF-only — not valid node-number characters).
    private static let letterKeys: Set<String> = ["A", "B", "C", "D"]

    /// Whether a given dialpad key is live. When connected, keys need an
    /// answered call and no sequence playing — taps compose, they never
    /// interrupt a playing command (astar-7d21). When idle, only the 12
    /// node-number keys (`1-9 * #`) are live — they feed the node field;
    /// A-D are DTMF-only commands, not valid node characters, so they're
    /// greyed until connected.
    private func dialpadKeyEnabled(_ key: String) -> Bool {
        if isInCall {
            return session.status == .answered && !isSequencePlaying
        }
        // Idle: A-D can't append to a node number, so disable them.
        return session.hasCredentials && !Self.letterKeys.contains(key)
    }

    /// One tap = one action. IDLE: append the key to the node field (A-D never
    /// reach here — they're disabled idle). CONNECTED: append the key to the
    /// composed command — nothing goes on the air until Send (astar-7d21).
    /// Either way, flash the key.
    private func dialpadTap(_ key: String) {
        flashKey(key)
        guard let digit = key.first else { return }
        if isInCall {
            guard session.status == .answered, !isSequencePlaying else { return }
            dtmfCommand.append(digit)
        } else {
            // Defensive: A-D are DTMF-only and disabled while idle, so they
            // must never land in a node number even if a tap slips through.
            guard !Self.letterKeys.contains(key) else { return }
            dialer.target.append(digit)
        }
    }

    /// Send the composed command as one engine-timed tone sequence
    /// (astar-7d21). On success the field locks (the command moves to
    /// `dtmfPlaying` and progress dims it); on failure the command stays in
    /// the field — engine validation is all-or-nothing, nothing was sent.
    private func sendDTMFCommand() {
        guard
            DialpadComposer.canSend(
                command: dtmfCommand,
                answered: session.status == .answered,
                playing: isSequencePlaying)
        else { return }
        do {
            try session.sendDTMF(sequence: dtmfCommand)
            dtmfPlaying = dtmfCommand
            dtmfCommand = ""
        } catch {
            NSLog("[astar] sendDTMF sequence FAILED: %@", String(describing: error))
        }
    }

    /// Stop: drop the un-played remainder (the digit currently sounding
    /// finishes). The played prefix still lands in the history line.
    private func stopDTMFCommand() {
        try? session.cancelDTMF()
        finishDTMFSequence(playedOnly: true)
    }

    /// Sequence over — completed (`playedOnly: false`) or stopped
    /// (`playedOnly: true`, only the played prefix counts). Moves the
    /// command into the per-call history and unlocks the compose field.
    func finishDTMFSequence(playedOnly: Bool) {
        guard let playing = dtmfPlaying else { return }
        let sent =
            playedOnly
            ? DialpadComposer.progressSplit(command: playing, played: session.dtmfPlayed)
                .played
            : playing
        if !sent.isEmpty { dtmfHistory.append(sent) }
        dtmfPlaying = nil
    }

    /// Visual-only key flash (v1 feedback — no synthesized sidetone). Lights the
    /// key, then clears it after a beat with a gentle ease-out.
    private func flashKey(_ key: String) {
        flashedKey = key
        withAnimation(.easeOut(duration: 0.25)) { flashedKey = nil }
    }
}
