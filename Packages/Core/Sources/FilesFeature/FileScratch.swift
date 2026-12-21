import CoreTransferable
import Foundation
import UniformTypeIdentifiers

/// Temporary copies for previews, sharing and uploads. Each file gets its own folder, so it keeps its real name.
enum FileScratch {
    /// Emptied once per launch: whatever an interrupted transfer left behind is gone then.
    private static let root: URL = {
        let url = URL.temporaryDirectory.appending(path: "FileStation", directoryHint: .isDirectory)
        try? FileManager.default.removeItem(at: url)
        return url
    }()

    /// Where a file with this name can be written.
    static func location(for name: String) throws -> URL {
        let folder = root.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appending(path: name, directoryHint: .notDirectory)
    }

    static func remove(_ file: URL) {
        let folder = file.deletingLastPathComponent()
        guard folder.deletingLastPathComponent().standardizedFileURL == root.standardizedFileURL else { return }
        try? FileManager.default.removeItem(at: folder)
    }

    /// Copies a file the user picked. Off the main actor: it may be large or still in iCloud.
    @concurrent
    static func copy(_ source: URL) async throws -> URL {
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        let copy = try location(for: source.lastPathComponent)
        try FileManager.default.copyItem(at: source, to: copy)
        return copy
    }
}

/// A photo or video from the system picker, in its original format. Needs no access to the photo library.
struct PickedMedia: Transferable {
    let file: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { PickedMedia(file: try await FileScratch.copy($0.file)) }
        FileRepresentation(importedContentType: .image) { PickedMedia(file: try await FileScratch.copy($0.file)) }
    }
}
