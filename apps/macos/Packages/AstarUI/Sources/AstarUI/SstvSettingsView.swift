// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import AstarCore
import SwiftUI

/// Settings → SSTV: whether heard audio is decoded for SSTV pictures,
/// which folder they are saved in, and the way into the gallery.
///
/// Writes straight into `session.sstvSettings`, whose setter saves and
/// tells the engine. These keys stay on this Mac: no `.astarconfig`
/// section carries them.
struct SstvSettingsView: View {
    @Environment(CallSession.self) private var session
    @Environment(AppNavigation.self) private var navigation
    /// Why Show in Finder could not make the folder, shown under the
    /// folder row until the next attempt or a new folder.
    @State private var folderError: String?
    @AppStorage("sstv.advanced.expanded") private var advancedExpanded = false

    /// Whether the Show Send Picture row is drawn. A phone never shows it, so
    /// nothing there can turn sending on.
    static func showsSendPictureRow(sendPictureCapable: Bool) -> Bool {
        sendPictureCapable
    }

    var body: some View {
        @Bindable var session = session
        SettingsSection(.sstv) {
            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    AstarSwitch("Decode SSTV pictures", isOn: $session.sstvSettings.enabled)
                    Text(
                        "Saves pictures sent as SSTV on AllStar and EchoLink. M17 and D-Star voice codecs can’t carry them."
                    )
                    .font(.astar(.caption))
                    .foregroundStyle(AstarTone.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                }

                VStack(alignment: .leading, spacing: 2) {
                    SettingsFolderRow(
                        label: "SSTV pictures folder", folder: session.sstvSettings.folder,
                        choose: chooseFolder,
                        show: { showInFinder(session.sstvSettings.folder) })
                    if let folderError {
                        Text(folderError)
                            .font(.astar(.caption))
                            .foregroundStyle(AstarColor.badText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let error = session.sstvError {
                        Text(error)
                            .font(.astar(.caption))
                            .foregroundStyle(AstarColor.badText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                Button {
                    navigation.showSstvGallery()
                } label: {
                    HStack(spacing: 4) {
                        AstarIconView(.gallery).accessibilityHidden(true)
                        Text("Show Pictures")
                    }
                }
                .astarButton(size: .small)
                .help("Open the window of every picture received")
            }
            .font(.astar(.callout))
            .listRowSeparator(.hidden)

            // Sending is all there is under Advanced, so a build without
            // the sender has no Advanced either. The header and what it
            // opens are separate rows of the Settings `List`, as in Recording.
            if session.pictureSendingCompiled
                && Self.showsSendPictureRow(sendPictureCapable: PlatformCapabilities.sendPicture)
            {
                SettingsAdvancedRow(
                    isExpanded: $advancedExpanded, help: "Show the Send Picture switch")
                if advancedExpanded {
                    VStack(alignment: .leading, spacing: 2) {
                        AstarSwitch("Show Send Picture", isOn: $session.sstvSettings.sendShown)
                        ExperimentalBadge()
                        Text(
                            "Adds a Send Picture button during AllStarLink and EchoLink calls. Sending keys your transmitter for the whole picture, which can be over two minutes. It is experimental: new, and little used on real nodes yet."
                        )
                        .font(.astar(.caption))
                        .foregroundStyle(AstarTone.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    }
                    .font(.astar(.callout))
                    .settingsAdvancedIndent()
                    .listRowSeparator(.hidden)
                }
            }
        }
    }

    /// A sheet on the settings window rather than `runModal()`, which
    /// would stall the session's poll timer.
    private func chooseFolder() {
        let session = self.session
        FilePanels.chooseFolder(
            message: "Choose where astar saves SSTV pictures.",
            startingAt: session.sstvSettings.folder
        ) { url in
            session.sstvSettings.folder = url
            folderError = nil
        }
    }

    /// Reveal the folder, making it first if no picture has yet.
    private func showInFinder(_ folder: URL) {
        do {
            try FileManager.default.createDirectory(
                at: folder, withIntermediateDirectories: true)
        } catch {
            FilePanels.beep()
            folderError =
                "Can’t create the folder: \(error.localizedDescription) Choose another one."
            return
        }
        folderError = nil
        FilePanels.reveal(folder)
    }
}
