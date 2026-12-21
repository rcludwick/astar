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
    var header: some View {
        HStack(spacing: 10) {
            // The bare rainbow asterisk (astar-a056) — NOT the badged app
            // icon: NSApp.applicationIconImage goes through icon services,
            // which can serve a stale cached icon after a rebrand.
            Image("BrandAsterisk", bundle: .main)
                .resizable()
                .frame(width: 34, height: 34)
            VStack(alignment: .leading, spacing: 1) {
                Text("astar").font(.headline)
                Text("AllStarLink client")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }

    /// Marketing version of the *running* bundle, read once from
    /// `CFBundleShortVersionString` (XcodeGen fills that from
    /// `MARKETING_VERSION` in `apps/macos/project.yml` — currently
    /// `0.1.0beta`). Read at runtime, never hard-coded here, so the string
    /// in the footer can't drift from the build the user is actually on.
    /// Falls back to a visibly wrong marker rather than an empty gap if the
    /// key is ever missing.
    static let appVersion: String =
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        ?? "unknown"

    /// A development build's stamp — "dev 2026-11-01 19:30 MST · 31e675c" —
    /// written into Info.plist by `Tools/build.sh` for Debug builds only,
    /// because every Debug build shares its release's marketing version and
    /// the version alone can't say which build is running. Release builds
    /// have none, so a published DMG shows its plain version.
    static let buildStamp: String? =
        Bundle.main.object(forInfoDictionaryKey: "AstarBuildStamp") as? String

    /// What the footer shows: the version, plus the build's date and time
    /// for a development build. The commit is in the tooltip and in the
    /// selectable full text, so the footer stays short.
    static let versionLabel: String = {
        guard let stamp = buildStamp else { return appVersion }
        // "dev 2026-11-01 19:30", without the zone, to keep the footer
        // short at the window's narrowest width.
        let when = stamp.components(separatedBy: " ").prefix(3).joined(separator: " ")
        return "\(appVersion) · \(when)"
    }()

    static let versionFull: String = {
        guard let stamp = buildStamp else { return appVersion }
        return "\(appVersion) (\(stamp))"
    }()

    var footer: some View {
        HStack(spacing: 12) {
            Button {
                navigation.showsSettings = true
            } label: {
                Image(systemName: "slider.horizontal.3")
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
            .help("Audio settings")
            // astar-a9c3 F4: icon-only (slider.horizontal.3).
            .accessibilityLabel("Audio settings")
            // The running build's version, so a user can say what they're on
            // without digging through Get Info — and copy it into a bug report
            // (textSelection). Leading-aligned next to the settings button with
            // Quit trailing: a centred label between two buttons of unequal
            // width only *looks* centred at one popover size, and the window is
            // resizable (minWidth 310) with a text size the user controls, so it
            // would drift off-centre or collide. fixedSize + lineLimit(1) keep it
            // from ever truncating; the Spacer absorbs the slack instead.
            Text(Self.versionLabel)
                .font(.caption2)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .fixedSize()
                .textSelection(.enabled)
                .help("astar version \(Self.versionFull)")
                .accessibilityLabel("astar version \(Self.versionFull)")
            Spacer(minLength: 8)
            #if os(macOS)
                Button {
                    NSApp.terminate(nil)
                } label: {
                    Text("Quit astar")
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .keyboardShortcut("q")
            #endif
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    /// The P25 dial area's note: the "In testing" tag, then what to expect
    /// — it listens and does not transmit, and it needs no vocoder stick,
    /// which is worth saying because every other digital mode but M17
    /// does.
    var inTestingDialNote: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            InTestingTag(network: selectedNetwork)
            Text(inTestingDialCaption)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(
            "\(selectedNetwork.displayName) is in testing. \(inTestingDialCaption)")
    }

    /// The dial note's sentence, named after the selected network so the
    /// visible text and the spoken one can never disagree.
    private var inTestingDialCaption: String {
        "Receive only for now. No dongle needed — astar decodes "
            + "\(selectedNetwork.displayName) on this Mac."
    }
}
