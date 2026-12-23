// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI
import UniformTypeIdentifiers

/// Per-export draft options isolated from global `AppSettings`.
struct ExportDraftOptions: Equatable {
    var format: ExportFormat
    var quality: Double
    var albumName: String

    var albumDisplayName: String { albumName.isEmpty ? "所有照片" : albumName }

    init(format: ExportFormat = .png, quality: Double = 0.85, albumName: String = "") {
        self.format = format
        self.quality = quality
        self.albumName = albumName
    }

    @MainActor
    init(settings: AppSettings) {
        self.init(format: settings.defaultExportFormat, quality: settings.exportQuality, albumName: settings.targetAlbumName)
    }
}

/// Lightweight `FileDocument` wrapper for exporting generated PDF bytes to the Files app.
struct PDFExportDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.pdf] }

    let data: Data

    init(data: Data) {
        self.data = data
    }

    init(configuration: ReadConfiguration) throws {
        self.data = configuration.file.regularFileContents ?? Data()
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        makeFileWrapper()
    }

    func makeFileWrapper() -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}
