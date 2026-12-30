// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import AstarCore
import AstarStation
import SwiftUI
import UniformTypeIdentifiers

/// The Send Picture sheet: choose an image, see it as the mode will send
/// it, then Send or Cancel. `SstvSendSheet` decides everything; this draws
/// it and passes on what the person does.
///
/// Send keys the transmitter for a minute or more, so it is only ever
/// pressed on purpose: it has no keyboard shortcut and is not the default
/// button, so Return does nothing here.
struct SstvSendSheetView: View {
    @Bindable var sheet: SstvSendSheet
    /// Take the sheet down. Its model is already closed by then.
    let onClose: () -> Void

    @State private var dropTargeted = false
    @State private var openPanel: FilePanelHandle?

    private static let width: CGFloat = 360
    /// Tall enough for the tallest shape a mode has (5:4) at the full
    /// width. The same for every mode, so the controls under it stay put
    /// when the mode changes.
    private static let previewHeight: CGFloat = 288

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 6) {
                Text("Send Picture").font(.astar(.headline))
                ExperimentalBadge()
            }
            Group {
                chooseRow
                preview
                options
            }
            .disabled(sheet.isSending)
            messages
            buttons
        }
        .frame(width: Self.width)
        .padding(20)
        // Anywhere on the sheet: the frame lights up to show where the
        // image will go.
        .onDrop(of: [.fileURL, .image], isTargeted: $dropTargeted, perform: drop)
        // A refused send is spoken by the session's announcement feed.
        // An image that could not be read or prepared is known only here.
        .onChange(of: sheet.failures) { _ in
            if let problem = sheet.problem {
                AccessibilityAnnouncer.post(problem, priority: .high)
            }
        }
        // However the sheet goes away, the engine must not keep a picture
        // nobody is looking at.
        .onDisappear {
            openPanel?.cancel()
            sheet.close()
        }
    }

    // MARK: - The image

    private var chooseRow: some View {
        HStack(spacing: 8) {
            Button("Choose Image…", action: chooseImage)
                .astarButton()
                .fixedSize()
                .disabled(!FilePanels.canPick)
            Button("Use Test Image") { sheet.useTestImage() }
                .astarButton()
                .fixedSize()
                .help(
                    "Load a test card drawn for this mode: colour bars, grey steps, fine lines, and your callsign with the mode's name. Loading it sends nothing; only Send transmits."
                )
            Text("or drop one here")
                .font(.astar(.callout))
                .foregroundStyle(AstarTone.secondary)
            Spacer(minLength: 0)
            if sheet.isPreparing {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityLabel("Preparing the picture")
            }
        }
    }

    private var preview: some View {
        let shape = RoundedRectangle(cornerRadius: AstarRadius.well, style: .continuous)
        return ZStack {
            if let image = sheet.preview {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .clipShape(shape)
                    .overlay(shape.strokeBorder(AstarColor.hairline, lineWidth: 1))
            } else {
                shape.fill(AstarColor.dropWell)
                shape.strokeBorder(
                    AstarColor.dropEdge,
                    style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
                AstarIconView(.picture)
                    .font(.astarSymbol(32, .light))
                    .foregroundStyle(AstarTone.secondary)
            }
        }
        .overlay {
            if dropTargeted {
                shape.strokeBorder(AstarColor.accent, lineWidth: 3)
            }
        }
        .frame(width: Self.width, height: Self.previewHeight)
        .accessibilityElement()
        .accessibilityLabel(sheet.preview == nil ? "No picture yet" : sheet.previewLabel)
        .accessibilityAddTraits(sheet.preview == nil ? [] : .isImage)
    }

    /// A sheet on this sheet rather than `runModal()`, which would stall
    /// the session's poll timer during a call.
    private func chooseImage() {
        openPanel = FilePanels.chooseFile(types: [.image], message: "Choose an image to send.") {
            url in
            openPanel = nil
            guard let url else { return }
            sheet.choose(url: url)
        }
    }

    /// A file from Finder, or an image's own data from an app that has no
    /// file for it, such as a browser or Photos. A link to an image on the
    /// web is neither, and is not accepted: nothing here fetches anything.
    private func drop(_ providers: [NSItemProvider]) -> Bool {
        func offering(_ type: UTType) -> NSItemProvider? {
            providers.first { $0.hasItemConformingToTypeIdentifier(type.identifier) }
        }
        // The data arrives later. `expectImage()` turns Send off until
        // then, and refuses the drop while a send is starting.
        if let provider = offering(.fileURL) {
            guard let request = sheet.expectImage() else { return false }
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                DispatchQueue.main.async {
                    if let url {
                        sheet.choose(url: url, for: request)
                    } else {
                        sheet.choose(
                            data: nil, name: Self.droppedName(provider), for: request)
                    }
                }
            }
            return true
        }
        if let provider = offering(.image) {
            guard let request = sheet.expectImage() else { return false }
            _ = provider.loadDataRepresentation(for: .image) { data, _ in
                DispatchQueue.main.async {
                    sheet.choose(data: data, name: Self.droppedName(provider), for: request)
                }
            }
            return true
        }
        return false
    }

    private static func droppedName(_ provider: NSItemProvider) -> String {
        provider.suggestedName ?? "the dropped image"
    }

    // MARK: - Mode and framing

    private var options: some View {
        Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 10) {
            // By the words, or an open list would pull "Mode" down beside it.
            GridRow(alignment: .firstTextBaseline) {
                Text("Mode")
                    .accessibilityHidden(true)
                HStack(spacing: 10) {
                    AstarPickerRow(
                        "Mode", selection: modeIndex,
                        options: sheet.modes.map { AstarOption(value: $0.index, title: $0.name) }
                    )
                    if let mode = sheet.mode {
                        Text("\(mode.width) × \(mode.height)")
                            .monospacedDigit()
                            .foregroundStyle(AstarTone.secondary)
                            .fixedSize()
                            .accessibilityLabel("\(mode.width) by \(mode.height) pixels")
                    }
                }
            }
            GridRow {
                Text("Framing")
                    .accessibilityHidden(true)
                AstarSegmented(
                    "Framing", selection: $sheet.framing,
                    options: [
                        AstarOption(value: PictureFraming.fill, title: "Fill"),
                        AstarOption(value: PictureFraming.fit, title: "Fit"),
                    ],
                    help: "Fill covers the whole picture and crops what is left over. "
                        + "Fit keeps the whole image, with black bars beside it."
                )
                .fixedSize()
            }
        }
        .font(.astar(.callout))
    }

    private var modeIndex: Binding<Int?> {
        Binding(
            get: { sheet.mode?.index },
            set: { index in sheet.mode = sheet.modes.first { $0.index == index } })
    }

    // MARK: - What to know before sending

    private var messages: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let duration = sheet.durationText {
                Text(duration)
                    .font(.astar(.callout))
                    .fixedSize(horizontal: false, vertical: true)
            }
            // A refusal can have the same words as the reason Send is off
            // now. Once is enough.
            ForEach(sheet.warnings.filter { $0 != sheet.problem }, id: \.self) { warning in
                message(warning, icon: .warningFill, AstarColor.warnText)
            }
            if let problem = sheet.problem {
                message(problem, icon: .failedFill, AstarColor.badText)
            }
        }
    }

    private func message(_ text: String, icon: AstarIcon, _ color: Color) -> some View {
        Label(text, icon: icon)
            .font(.astar(.caption))
            .foregroundStyle(color)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(text)
    }

    // MARK: - Cancel and Send

    private var buttons: some View {
        HStack {
            Spacer()
            Button("Cancel") {
                sheet.cancel()
                onClose()
            }
            .astarButton()
            .keyboardShortcut(.cancelAction)
            Button("Send") {
                sheet.send {
                    sheet.close()
                    onClose()
                }
            }
            .astarButton()
            .disabled(!sheet.canSend)
            .accessibilityHint("Keys your transmitter until the picture has been sent")
        }
    }
}
