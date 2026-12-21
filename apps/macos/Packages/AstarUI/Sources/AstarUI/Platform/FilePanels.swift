// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import Foundation
import UniformTypeIdentifiers

#if os(macOS)
    import AppKit
#endif

/// A file panel that is open, so its owner can close it early.
struct FilePanelHandle {
    let cancel: () -> Void
}

/// The Mac's file panels and Finder, behind one type so the settings views
/// carry no AppKit. A phone has none of them: `canPick` is false, the
/// choosers do nothing, and each call site disables its button with
/// `.disabled(!FilePanels.canPick)`.
@MainActor
enum FilePanels {
    /// Whether this platform can pick folders and files for the person.
    static var canPick: Bool {
        #if os(macOS)
            true
        #else
            false
        #endif
    }

    /// Choose a folder in a sheet on the key window rather than
    /// `runModal()`: a modal panel runs the main run loop in its own mode,
    /// which would stall the session's poll timer. `completion` runs only
    /// when a folder was chosen.
    @discardableResult
    static func chooseFolder(
        message: String, startingAt: URL?, completion: @escaping (URL) -> Void
    ) -> FilePanelHandle? {
        #if os(macOS)
            let panel = NSOpenPanel()
            panel.canChooseDirectories = true
            panel.canChooseFiles = false
            panel.canCreateDirectories = true
            panel.allowsMultipleSelection = false
            panel.prompt = "Choose"
            panel.message = message
            panel.directoryURL = startingAt
            let chosen: (NSApplication.ModalResponse) -> Void = { response in
                guard response == .OK, let url = panel.url else { return }
                completion(url)
            }
            if let window = NSApp.keyWindow {
                panel.beginSheetModal(for: window, completionHandler: chosen)
            } else {
                panel.begin(completionHandler: chosen)
            }
            return FilePanelHandle { panel.cancel(nil) }
        #else
            return nil
        #endif
    }

    /// Choose one file of `types` in a sheet on the key window. `completion`
    /// runs on every close, with the file or nil when it was cancelled.
    @discardableResult
    static func chooseFile(
        types: [UTType], message: String, completion: @escaping (URL?) -> Void
    ) -> FilePanelHandle? {
        #if os(macOS)
            let panel = NSOpenPanel()
            panel.allowedContentTypes = types
            panel.canChooseDirectories = false
            panel.allowsMultipleSelection = false
            panel.prompt = "Choose"
            panel.message = message
            let chosen: (NSApplication.ModalResponse) -> Void = { response in
                completion(response == .OK ? panel.url : nil)
            }
            if let window = NSApp.keyWindow {
                panel.beginSheetModal(for: window, completionHandler: chosen)
            } else {
                panel.begin(completionHandler: chosen)
            }
            return FilePanelHandle { panel.cancel(nil) }
        #else
            return nil
        #endif
    }

    /// A blocking save panel, for the one-shot config export.
    static func saveFile(name: String, types: [UTType], title: String) -> URL? {
        #if os(macOS)
            let panel = NSSavePanel()
            panel.allowedContentTypes = types
            panel.nameFieldStringValue = name
            panel.canCreateDirectories = true
            panel.title = title
            return panel.runModal() == .OK ? panel.url : nil
        #else
            return nil
        #endif
    }

    /// A blocking open panel, for the one-shot config import.
    static func openFile(types: [UTType], title: String) -> URL? {
        #if os(macOS)
            let panel = NSOpenPanel()
            panel.allowedContentTypes = types
            panel.allowsMultipleSelection = false
            panel.canChooseDirectories = false
            panel.title = title
            return panel.runModal() == .OK ? panel.url : nil
        #else
            return nil
        #endif
    }

    /// Show `url` in Finder.
    static func reveal(_ url: URL) {
        #if os(macOS)
            NSWorkspace.shared.activateFileViewerSelecting([url])
        #endif
    }

    /// The system alert sound, for a button that could not do its job.
    static func beep() {
        #if os(macOS)
            NSSound.beep()
        #endif
    }
}
