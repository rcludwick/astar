// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import AstarCore
import Foundation
import UniformTypeIdentifiers

/// The file picker half of config export/import (astar-b52e): two panels.
///
/// Everything that decides what is written or merged lives in AstarCore's
/// `ConfigTransfer`, where the tests can reach it. This file is deliberately
/// only the file picker, which `FilePanels` draws.
enum ConfigTransferPanels {
    static var contentTypes: [UTType] {
        [UTType(filenameExtension: ConfigTransfer.fileExtension) ?? .json, .json]
    }

    @MainActor
    static func runSavePanel(defaultName: String) -> URL? {
        FilePanels.saveFile(
            name: defaultName, types: contentTypes, title: "Export astar configuration")
    }

    @MainActor
    static func runOpenPanel() -> URL? {
        FilePanels.openFile(types: contentTypes, title: "Import astar configuration")
    }
}
