import SwiftUI
import UIKit
import UniformTypeIdentifiers
import Domain
import DesignSystem
import DemoBackend

/// "Properties" of a file, folder or shared folder. What the list already knows is there at once, the rest follows.
/// The size of a folder is counted by the NAS while the sheet is open; closing it stops the count.
struct FilePropertiesView: View {
    let backend: any ServerBackend
    let item: FileItem
    let isShare: Bool

    @State private var details: FileDetails?
    @State private var detailsError: String?
    @State private var folderSize: FolderSize?
    @State private var isCounting = false
    @State private var sizeError: String?
    /// Counting starts with the sheet and again with "Try Again".
    @State private var sizeRun = 0
    @State private var checksum: String?
    @State private var isHashing = false
    @State private var checksumError: String?
    /// 0 until the user asks for the checksum.
    @State private var checksumRun = 0
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                generalSection
                sizeSection
                dateSection
                accessSection
                if let path = details?.realPath {
                    CopyableSection(title: "Path on the NAS", value: path)
                }
                if !item.isDirectory { checksumSection }
            }
            .navigationTitle("Properties")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .task { await loadDetails() }
        .task(id: sizeRun) { if item.isDirectory { await countSize() } }
        .task(id: checksumRun) { if checksumRun > 0 { await computeChecksum() } }
    }

    // MARK: Sections

    private var generalSection: some View {
        Section {
            HStack(spacing: 12) {
                FileIcon(item: item, isShare: isShare, size: 44)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.name)
                        .font(.headline)
                        .textSelection(.enabled)
                    Text(kind)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            if !isShare { LabeledContent("Location", value: item.parentPath) }
        }
    }

    private var sizeSection: some View {
        Section {
            if item.isDirectory {
                LabeledContent("Size") {
                    HStack(spacing: 8) {
                        if isCounting { ProgressView() }
                        if let folderSize { Text(sizeText(folderSize.bytes)) }
                    }
                }
                if let folderSize {
                    LabeledContent("Files", value: folderSize.files.formatted())
                    LabeledContent("Folders", value: folderSize.folders.formatted())
                }
                if let sizeError {
                    Text(sizeError).foregroundStyle(.red)
                    Button("Try Again", systemImage: "arrow.clockwise") { sizeRun += 1 }
                }
            } else if let size = details?.size ?? item.size {
                LabeledContent("Size", value: sizeText(size))
            }
        } footer: {
            if isCounting { Text("The NAS is still counting. Large folders take a while.") }
        }
    }

    private var dateSection: some View {
        Section {
            if let created = details?.created { date("Created", created) }
            if let modified = details?.modified ?? item.modified { date("Modified", modified) }
            if let accessed = details?.accessed { date("Last Accessed", accessed) }
        } footer: {
            if let detailsError {
                Text("More details could not be loaded: \(detailsError)")
            }
        }
    }

    @ViewBuilder
    private var accessSection: some View {
        if let details {
            Section {
                if let owner = details.owner { LabeledContent("Owner", value: owner) }
                if let group = details.group { LabeledContent("Group", value: group) }
                if details.usesACL {
                    LabeledContent("Permissions") { Text("Windows ACL") }
                } else if let mode = details.posixMode {
                    LabeledContent("Permissions", value: FileDetails.symbolic(mode: mode).map { "\($0) (\(mode))" } ?? String(mode))
                }
                if let access = details.access {
                    LabeledContent("Your Access", value: access.isEmpty ? String(localized: "None") : access.map(\.title).formatted(.list(type: .and)))
                }
            }
        }
    }

    @ViewBuilder
    private var checksumSection: some View {
        if let checksum {
            CopyableSection(title: "MD5 Checksum", value: checksum)
        } else {
            Section {
                Button { checksumRun += 1 } label: {
                    HStack {
                        Label("Calculate MD5 Checksum", systemImage: "number")
                        if isHashing { Spacer(); ProgressView() }
                    }
                }
                .disabled(isHashing)
                if let checksumError { Text(checksumError).foregroundStyle(.red) }
            } footer: {
                Text("The NAS reads the whole file for this.")
            }
        }
    }

    // MARK: Values

    private var kind: String {
        if isShare { return String(localized: "Shared Folder") }
        if item.isDirectory { return String(localized: "Folder") }
        let suffix = (item.name as NSString).pathExtension
        guard !suffix.isEmpty else { return String(localized: "File") }
        return UTType(filenameExtension: suffix)?.localizedDescription ?? String(localized: "\(suffix.uppercased()) File")
    }

    /// "3.1 MB (3,100,000 bytes)"
    private func sizeText(_ bytes: Int64) -> String {
        bytes < 1000 ? Format.bytes(bytes) : String(localized: "\(Format.bytes(bytes)) (\(bytes.formatted()) bytes)")
    }

    private func date(_ title: LocalizedStringKey, _ value: Date) -> some View {
        LabeledContent(title) { Text(value, format: .dateTime.day().month().year().hour().minute()) }
    }

    // MARK: Loading

    private func loadDetails() async {
        do {
            details = try await backend.fileDetails(item.path)
        } catch {
            let error = BackendError(error)
            if error != .cancelled { detailsError = error.localizedDescription }
        }
    }

    private func countSize() async {
        isCounting = true
        sizeError = nil
        defer { isCounting = false }
        do {
            folderSize = try await backend.folderSize(item.path) { value in
                // A late report must not replace the final result.
                Task { @MainActor in if isCounting { folderSize = value } }
            }
        } catch {
            let error = BackendError(error)
            guard error != .cancelled else { return }
            // A partial count would look like the real size.
            folderSize = nil
            sizeError = error.localizedDescription
        }
    }

    private func computeChecksum() async {
        isHashing = true
        checksumError = nil
        defer { isHashing = false }
        do {
            checksum = try await backend.checksum(ofFile: item.path)
        } catch {
            let error = BackendError(error)
            if error != .cancelled { checksumError = error.localizedDescription }
        }
    }
}

/// A long value in full, with a button that copies it.
private struct CopyableSection: View {
    let title: LocalizedStringKey
    let value: String

    var body: some View {
        Section(title) {
            HStack {
                Text(verbatim: value)
                    .font(.footnote.monospaced())
                    .textSelection(.enabled)
                Spacer(minLength: 8)
                Button("Copy", systemImage: "doc.on.doc") { UIPasteboard.general.string = value }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
            }
        }
    }
}

private extension FileAccess {
    var title: String {
        switch self {
        case .read: String(localized: "Read")
        case .write: String(localized: "Write")
        case .append: String(localized: "Append")
        case .delete: String(localized: "Delete")
        case .execute: String(localized: "Execute")
        }
    }
}

#Preview {
    FilePropertiesView(
        backend: MockBackend.preview(),
        item: FileItem(path: "/photo", name: "photo", isDirectory: true, modified: .now),
        isShare: true
    )
}
