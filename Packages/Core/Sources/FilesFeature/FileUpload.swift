import Observation
import PhotosUI
import SwiftUI
import Domain
import DesignSystem

/// Prepares picked photos and files, asks about names that are taken, and queues the uploads.
@MainActor
@Observable
final class FileUpload {
    /// Copies waiting for the answer to "already exists".
    struct Batch {
        let files: [URL]
        /// Names already present in the folder.
        let conflicts: [String]
        /// A folder of the same name cannot be replaced by a file.
        let canReplace: Bool

        var title: String {
            conflicts.count == 1
                ? String(localized: "“\(conflicts[0])” already exists")
                : String(localized: "\(conflicts.count) files already exist")
        }
    }

    private(set) var isPreparing = false
    var question: Batch?
    var failure: String?

    @ObservationIgnored let backend: any ServerBackend
    let serverName: String
    let folder: String

    init(backend: any ServerBackend, serverName: String, folder: String) {
        self.backend = backend
        self.serverName = serverName
        self.folder = folder
    }

    func add(photos: [PhotosPickerItem], center: OperationCenter) async {
        await prepare(photos, center: center) { item in
            guard let media = try await item.loadTransferable(type: PickedMedia.self) else { throw CocoaError(.fileReadUnknown) }
            return media.file
        }
    }

    func add(files: [URL], center: OperationCenter) async {
        await prepare(files, center: center) { try await FileScratch.copy($0) }
    }

    private func prepare<Source: Sendable>(_ sources: [Source], center: OperationCenter, copy: @MainActor (Source) async throws -> URL) async {
        guard !sources.isEmpty else { return }
        isPreparing = true
        defer { isPreparing = false }
        var files: [URL] = []
        var unreadable = 0
        for source in sources {
            do { files.append(try await copy(source)) } catch { unreadable += 1 }
        }
        if unreadable > 0 { failure = String(localized: "\(unreadable) of \(sources.count) files could not be read.") }
        guard !files.isEmpty else { return }
        do {
            // Fresh list: the names decide whether something would be replaced.
            let existing = try await backend.folderContents(folder)
            let names = Set(files.map { Self.name(of: $0).lowercased() })
            let conflicts = existing.filter { names.contains($0.name.lowercased()) }
            if conflicts.isEmpty {
                enqueue(files, existing: existing.map(\.name), replacing: false, center: center)
            } else {
                question = Batch(files: files, conflicts: conflicts.map(\.name), canReplace: !conflicts.contains(where: \.isDirectory))
            }
        } catch {
            files.forEach(FileScratch.remove)
            failure = BackendError(error).localizedDescription
        }
    }

    /// Replacing destroys the file on the NAS, so it needs Face ID / passcode like deleting.
    func upload(_ batch: Batch, replacing replace: Bool, center: OperationCenter) async {
        if replace {
            guard await center.authorize(String(localized: "Replace \(batch.conflicts.count) files on \(serverName)")) else {
                batch.files.forEach(FileScratch.remove)
                return
            }
        }
        do {
            let existing = try await backend.folderContents(folder)
            enqueue(batch.files, existing: existing.map(\.name), replacing: replace, center: center)
        } catch {
            batch.files.forEach(FileScratch.remove)
            failure = BackendError(error).localizedDescription
        }
    }

    func discard(_ batch: Batch) {
        batch.files.forEach(FileScratch.remove)
    }

    private func enqueue(_ files: [URL], existing: [String], replacing: Bool, center: OperationCenter) {
        let names = FileValidation.uploadNames(for: files.map { Self.name(of: $0) }, existing: existing, replacing: replacing)
        for (file, target) in zip(files, names) {
            let backend = self.backend, folder = self.folder
            center.enqueue(serverID: backend.serverID, serverName: serverName, kind: .fileUpload(folder: folder, name: target.name),
                           title: String(localized: "Upload \(target.name)")) { progress in
                defer { FileScratch.remove(file) }
                try await backend.upload(file, named: target.name, to: folder, replacing: target.replaces, progress: progress)
            }
        }
    }

    /// iOS may hand out names with decomposed umlauts; the NAS and other computers expect composed ones.
    private static func name(of file: URL) -> String {
        file.lastPathComponent.precomposedStringWithCanonicalMapping
    }
}

/// One running, waiting or failed upload at the top of the folder.
struct UploadRow: View {
    let operation: OperationCenter.Operation
    let name: String
    let cancel: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            IconBadge("arrow.up.doc.fill", color: .blue, size: 34)
            VStack(alignment: .leading, spacing: 4) {
                Text(name).lineLimit(1).truncationMode(.middle)
                if case .running(let progress) = operation.status {
                    if let progress { ProgressView(value: progress) } else { ProgressView().controlSize(.mini) }
                }
                OperationErrorText(operation)
            }
            Spacer(minLength: 0)
            if operation.status.isFinished || operation.status == .queued {
                OperationStatusView(operation)
            }
            if !operation.status.isFinished {
                Button("Cancel Upload", systemImage: "xmark.circle.fill", action: cancel)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
            }
        }
    }
}
