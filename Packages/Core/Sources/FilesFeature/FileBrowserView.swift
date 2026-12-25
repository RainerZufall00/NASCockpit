import PhotosUI
import QuickLook
import SwiftUI
import UniformTypeIdentifiers
import Observation
import Domain
import DesignSystem
import DemoBackend

/// A copy or move waiting for confirmation.
struct PendingTransfer: Identifiable, Equatable {
    let item: FileItem
    let destination: String
    let mode: TransferMode

    var id: String { "\(mode.rawValue)|\(item.path)|\(destination)" }

    var title: String {
        switch mode {
        case .copy: String(localized: "Copy “\(item.name)”?")
        case .move: String(localized: "Move “\(item.name)”?")
        }
    }

    var operationTitle: String {
        switch mode {
        case .copy: String(localized: "Copy \(item.name) to \(destination)")
        case .move: String(localized: "Move \(item.name) to \(destination)")
        }
    }

    func message(serverName: String) -> String {
        let action = mode == .copy
            ? String(localized: "“\(item.name)” will be copied to “\(destination)” on “\(serverName)”.")
            : String(localized: "“\(item.name)” will be moved from “\(item.parentPath)” to “\(destination)” on “\(serverName)”.")
        return action + " " + String(localized: "Items with the same name in the destination are skipped, nothing is replaced.")
    }
}

/// A confirmation a row is showing.
enum RowPrompt {
    case transfer(PendingTransfer)
    case delete(FileItem)
    /// Opening a large file.
    case open(FileItem)

    var title: String {
        switch self {
        case .transfer(let transfer): transfer.title
        case .delete(let item): String(localized: "Delete “\(item.name)”?")
        case .open(let item): String(localized: "Download “\(item.name)”?")
        }
    }

    func message(serverName: String) -> String {
        switch self {
        case .transfer(let transfer):
            transfer.message(serverName: serverName)
        case .delete(let item):
            item.isDirectory
                ? String(localized: "The folder “\(item.name)” and everything inside it will be deleted on “\(serverName)”. This cannot be undone.")
                : String(localized: "The file “\(item.name)” will be deleted on “\(serverName)”. This cannot be undone.")
        case .open(let item):
            String(localized: "The file is \(Format.bytes(item.size ?? 0)). It is loaded to this device before it can be shown.")
        }
    }
}

/// Root of File Station: the shared folders.
public struct FileBrowserView: View {
    let backend: any ServerBackend
    let serverName: String

    public init(backend: any ServerBackend, serverName: String) {
        self.backend = backend
        self.serverName = serverName
    }

    public var body: some View {
        FolderView(backend: backend, serverName: serverName, path: "/", title: String(localized: "File Station"))
    }
}

@MainActor
@Observable
final class FolderModel {
    private(set) var items: [FileItem] = []
    private(set) var isLoading = false
    private(set) var error: BackendError?
    private(set) var denied: Set<WriteAction> = []
    private(set) var search: Search = .idle

    /// The search through all subfolders, which runs on the NAS.
    enum Search {
        case idle, running
        case done(FileSearchResult)
        case failed(BackendError)
    }

    @ObservationIgnored let backend: any ServerBackend
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    let path: String

    init(backend: any ServerBackend, path: String) {
        self.backend = backend
        self.path = path
    }

    var isRoot: Bool { path == "/" }

    func load(foldersOnly: Bool = false) async {
        isLoading = true
        defer { isLoading = false }
        do {
            let all = isRoot ? try await backend.sharedFolders() : try await backend.folderContents(path)
            items = foldersOnly ? all.filter(\.isDirectory) : all
            error = nil
        } catch {
            let mapped = BackendError(error)
            if mapped != .cancelled { self.error = mapped }
        }
        denied = await backend.deniedActions()
    }

    func startSearch(_ text: String) {
        let query = text.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return }
        searchTask?.cancel()
        search = .running
        let folders = isRoot ? items.map(\.path) : [path]
        searchTask = Task {
            do {
                var result = try await backend.searchFiles(query, in: folders)
                // What lies directly in this folder is already listed above.
                result.items.removeAll { $0.parentPath == path }
                if !Task.isCancelled { search = .done(result) }
            } catch {
                if !Task.isCancelled { search = .failed(BackendError(error)) }
            }
        }
    }

    /// The text changed: the old matches no longer belong to it.
    func resetSearch() {
        searchTask?.cancel()
        search = .idle
    }
}

struct FolderView: View {
    let serverName: String
    let title: String
    @State private var model: FolderModel
    @State private var searchText = ""
    @State private var picking: (item: FileItem, mode: TransferMode)?
    @State private var staged: PendingTransfer?
    @State private var pending: PendingTransfer?
    @State private var pendingDelete: FileItem?
    @State private var showNewFolder = false
    @State private var newFolderName = ""
    @State private var failure: String?
    @State private var download = FileDownload()
    @State private var upload: FileUpload
    @State private var pendingOpen: FileItem?
    @State private var renaming: FileItem?
    @State private var newName = ""
    @State private var showPhotos = false
    @State private var showFiles = false
    @State private var photos: [PhotosPickerItem] = []
    /// Folder of a search result the user wants to see.
    @State private var revealed: FileItem?
    @State private var inspected: FileItem?
    @Environment(OperationCenter.self) private var center

    /// Larger files are loaded only after a question.
    private static let openLimit: Int64 = 100_000_000

    init(backend: any ServerBackend, serverName: String, path: String, title: String) {
        self.serverName = serverName
        self.title = title
        _model = State(initialValue: FolderModel(backend: backend, path: path))
        _upload = State(initialValue: FileUpload(backend: backend, serverName: serverName, folder: path))
    }

    private var query: String { searchText.trimmingCharacters(in: .whitespaces) }

    private var filtered: [FileItem] {
        guard !query.isEmpty else { return model.items }
        return model.items.filter { $0.name.localizedCaseInsensitiveContains(query) }
    }

    /// Uploads into this folder that are not done yet, or that failed.
    private var uploads: [(operation: OperationCenter.Operation, name: String)] {
        center.operations.compactMap { operation in
            guard operation.serverID == model.backend.serverID, operation.status != .succeeded,
                  case .fileUpload(model.path, let name) = operation.kind else { return nil }
            // Stopped by the user: nothing to report.
            if case .failed(.cancelled) = operation.status { return nil }
            return (operation, name)
        }
    }

    var body: some View {
        List {
            if !uploads.isEmpty {
                Section {
                    ForEach(uploads, id: \.operation.id) { upload in
                        UploadRow(operation: upload.operation, name: upload.name) { center.cancel(upload.operation.id) }
                    }
                } header: {
                    Text("Uploads")
                } footer: {
                    if uploads.contains(where: { !$0.operation.status.isFinished }) {
                        Text("Uploads go on while you use another app. Closing NAS Cockpit in the app switcher stops them.")
                    }
                }
            }
            if !filtered.isEmpty {
                Section {
                    ForEach(filtered) { row($0) }
                }
            }
            if !query.isEmpty { subfolderSection }
        }
        .overlay {
            if model.items.isEmpty, uploads.isEmpty, query.isEmpty {
                if let error = model.error {
                    ContentUnavailableView("Folder unavailable", systemImage: "folder.badge.questionmark", description: Text(error.localizedDescription))
                } else if model.isLoading {
                    ProgressView()
                } else {
                    ContentUnavailableView("Empty folder", systemImage: "folder")
                }
            }
        }
        .searchable(text: $searchText, prompt: Text("Search"))
        .onSubmit(of: .search) { model.startSearch(searchText) }
        .onChange(of: searchText) { model.resetSearch() }
        .navigationTitle(title)
        .toolbar {
            if !model.isRoot {
                ToolbarItem(placement: .primaryAction) { addMenu }
            }
        }
        .modifier(UploadPickers(upload: upload, showPhotos: $showPhotos, showFiles: $showFiles, photos: $photos))
        .modifier(DownloadSheets(download: download))
        .sheet(item: $inspected) { item in
            // A search can start at the root, but only the first level there holds shared folders.
            FilePropertiesView(backend: model.backend, item: item, isShare: item.parentPath == "/")
        }
        .navigationDestination(item: $revealed) { folder in
            FolderView(backend: model.backend, serverName: serverName, path: folder.path, title: folder.name)
        }
        .alert("Rename", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } }), presenting: renaming) { item in
            TextField("Name", text: $newName)
                .autocorrectionDisabled()
            Button("Rename") { Task { await rename(item) } }
                .disabled(!FileValidation.isValidName(newName))
            Button("Cancel", role: .cancel) {}
        } message: { item in
            Text("New name for “\(item.name)” on “\(serverName)”.")
        }
        .alert("New Folder", isPresented: $showNewFolder) {
            TextField("Name", text: $newFolderName)
            Button("Create") { Task { await createFolder() } }
                .disabled(!FileValidation.isValidName(newFolderName))
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("In “\(model.path)” on “\(serverName)”.")
        }
        .alert("Action failed", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(failure ?? "")
        }
        .sheet(isPresented: Binding(get: { picking != nil }, set: { if !$0 { picking = nil } }), onDismiss: {
            // Ask only after the picker is gone, so the dialog can anchor to the row.
            pending = staged
            staged = nil
        }) {
            if let picking {
                FolderPickerView(backend: model.backend, serverName: serverName, item: picking.item, mode: picking.mode) { destination in
                    staged = PendingTransfer(item: picking.item, destination: destination, mode: picking.mode)
                    self.picking = nil
                }
            }
        }
        .refreshable { await model.load() }
        .task { await model.load() }
        .onChange(of: center.completedCount) { Task { await model.load() } }
    }

    private var addMenu: some View {
        Menu("Add", systemImage: "plus") {
            Button("New Folder", systemImage: "folder.badge.plus") {
                newFolderName = ""
                showNewFolder = true
            }
            if !model.denied.contains(.uploadFiles) {
                Divider()
                Button("Upload Photos and Videos…", systemImage: "photo.on.rectangle") { showPhotos = true }
                Button("Upload Files…", systemImage: "arrow.up.doc") { showFiles = true }
            }
        }
        .disabled(upload.isPreparing)
    }

    // MARK: Search in subfolders

    private var subfolderSection: some View {
        Section {
            switch model.search {
            case .idle:
                Button(model.isRoot ? "Search All Shared Folders" : "Search Subfolders", systemImage: "magnifyingglass") {
                    model.startSearch(searchText)
                }
            case .running:
                HStack(spacing: 12) {
                    ProgressView()
                    Text("Searching…").foregroundStyle(.secondary)
                }
            case .failed(let error):
                Text(error.localizedDescription).foregroundStyle(.red)
            case .done(let result):
                if result.items.isEmpty {
                    Text("No matches").foregroundStyle(.secondary)
                } else {
                    ForEach(result.items) { resultRow($0) }
                }
            }
        } header: {
            Text(model.isRoot ? "In All Shared Folders" : "In Subfolders")
        } footer: {
            if case .done(let result) = model.search, result.isTruncated {
                Text("There are more matches than shown here. Search for a longer part of the name.")
            }
        }
    }

    private func resultRow(_ item: FileItem) -> some View {
        entry(item, operation: nil, showsFolder: true)
            .contextMenu {
                shareButton(item)
                Button("Show in Folder", systemImage: "folder") {
                    let parent = item.parentPath
                    revealed = FileItem(path: parent, name: (parent as NSString).lastPathComponent, isDirectory: true)
                }
                propertiesButton(item)
            }
            .confirmationDialog(
                openPrompt(for: item)?.title ?? "",
                isPresented: Binding(get: { pendingOpen?.path == item.path }, set: { if !$0 { pendingOpen = nil } }),
                titleVisibility: .visible
            ) {
                Button("Download") { load(item, for: .preview) }
            } message: {
                Text(openPrompt(for: item)?.message(serverName: serverName) ?? "")
            }
    }

    // MARK: Rows

    /// A folder opens, a file is loaded and shown in Quick Look.
    @ViewBuilder
    private func entry(_ item: FileItem, operation: OperationCenter.Operation?, showsFolder: Bool = false) -> some View {
        let label = FileRow(item: item, isShare: model.isRoot && !showsFolder, operation: operation, showsFolder: showsFolder)
        if item.isDirectory {
            NavigationLink {
                FolderView(backend: model.backend, serverName: serverName, path: item.path, title: item.name)
            } label: {
                label
            }
        } else {
            Button {
                if (item.size ?? 0) > Self.openLimit {
                    pendingOpen = item
                } else {
                    load(item, for: .preview)
                }
            } label: {
                label.contentShape(.rect)
            }
            .buttonStyle(.plain)
        }
    }

    private func openPrompt(for item: FileItem) -> RowPrompt? {
        pendingOpen?.path == item.path ? .open(item) : nil
    }

    private func shareButton(_ item: FileItem) -> some View {
        Button(item.isDirectory ? "Share as ZIP…" : "Share…", systemImage: "square.and.arrow.up") {
            load(item, for: .share)
        }
    }

    private func propertiesButton(_ item: FileItem) -> some View {
        Button("Properties", systemImage: "info.circle") { inspected = item }
    }

    private func row(_ item: FileItem) -> some View {
        let operation = visibleOperation(for: item)
        let busy = isBusy(item)
        return entry(item, operation: operation)
        .swipeActions(edge: .trailing) {
            if !model.isRoot, !busy {
                if canDelete {
                    // Asked once the swipe cell has closed, so the dialog can anchor to the row (like copy/move).
                    Button("Delete", systemImage: "trash") { askDelete(item) }
                        .tint(.red)
                }
                transferButtons(item)
            }
        }
        .contextMenu {
            propertiesButton(item)
            if !model.isRoot, !busy {
                shareButton(item)
                Divider()
                if !model.denied.contains(.renameFiles) {
                    Button("Rename…", systemImage: "pencil") {
                        newName = item.name
                        renaming = item
                    }
                }
                transferButtons(item)
                if canDelete {
                    Divider()
                    Button("Delete…", systemImage: "trash", role: .destructive) { pendingDelete = item }
                }
            }
        }
        // One dialog per row: two `confirmationDialog` modifiers on the same view would cancel each other out.
        .confirmationDialog(
            prompt(for: item)?.title ?? "",
            isPresented: Binding(get: { prompt(for: item) != nil }, set: { if !$0 { pending = nil; pendingDelete = nil; pendingOpen = nil } }),
            titleVisibility: .visible,
            presenting: prompt(for: item)
        ) { prompt in
            switch prompt {
            case .transfer(let transfer):
                Button(transfer.mode == .copy ? "Copy" : "Move") { run(transfer) }
            case .delete(let target):
                Button("Delete", role: .destructive) { confirmDelete(target) }
            case .open(let target):
                Button("Download") { load(target, for: .preview) }
            }
        } message: { prompt in
            Text(prompt.message(serverName: serverName))
        }
    }

    private var canDelete: Bool { !model.denied.contains(.deleteFiles) }

    private func askDelete(_ item: FileItem) {
        Task {
            try? await Task.sleep(for: .milliseconds(450))
            pendingDelete = item
        }
    }

    /// What the row is asking about right now, if anything.
    private func prompt(for item: FileItem) -> RowPrompt? {
        if let pending, pending.item.path == item.path { return .transfer(pending) }
        if let pendingDelete, pendingDelete.path == item.path { return .delete(pendingDelete) }
        return openPrompt(for: item)
    }

    @ViewBuilder
    private func transferButtons(_ item: FileItem) -> some View {
        Button("Move to…", systemImage: "folder") { picking = (item, .move) }
            .tint(.orange)
        Button("Copy to…", systemImage: "doc.on.doc") { picking = (item, .copy) }
            .tint(.blue)
    }

    private func kinds(_ item: FileItem) -> [OperationCenter.Kind] {
        [.fileTransfer(.copy, path: item.path), .fileTransfer(.move, path: item.path), .fileDelete(path: item.path)]
    }

    private func isBusy(_ item: FileItem) -> Bool {
        kinds(item).contains { center.isBusy($0, on: model.backend.serverID) }
    }

    private func visibleOperation(for item: FileItem) -> OperationCenter.Operation? {
        kinds(item).compactMap { center.visible($0, on: model.backend.serverID) }.max { $0.createdAt < $1.createdAt }
    }

    private func load(_ item: FileItem, for purpose: FileDownload.Purpose) {
        download.start(item, for: purpose, from: model.backend, serverName: serverName, center: center)
    }

    private func run(_ transfer: PendingTransfer) {
        let backend = model.backend
        center.enqueue(serverID: backend.serverID, serverName: serverName, kind: .fileTransfer(transfer.mode, path: transfer.item.path), title: transfer.operationTitle) { progress in
            try await backend.transfer(transfer.item.path, to: transfer.destination, mode: transfer.mode, progress: progress)
        }
    }

    /// Deleting is destructive: Face ID / passcode first, then the delete runs in the operation queue.
    private func confirmDelete(_ item: FileItem) {
        let backend = model.backend
        let name = serverName
        Task {
            guard await center.authorize(String(localized: "Delete “\(item.name)” on \(name)")) else { return }
            center.enqueue(serverID: backend.serverID, serverName: name, kind: .fileDelete(path: item.path),
                           title: String(localized: "Delete \(item.name)")) { progress in
                try await backend.delete([item.path], progress: progress)
            }
        }
    }

    private func rename(_ item: FileItem) async {
        let name = newName.trimmingCharacters(in: .whitespaces)
        guard name != item.name else { return }
        do {
            try await model.backend.rename(item.path, to: name)
        } catch {
            failure = BackendError(error).localizedDescription
        }
        await model.load()
    }

    private func createFolder() async {
        let name = newFolderName.trimmingCharacters(in: .whitespaces)
        do {
            try await model.backend.createFolder(named: name, in: model.path)
        } catch {
            failure = BackendError(error).localizedDescription
        }
        await model.load()
    }
}

/// Photo and file picker, and the question about names that are taken.
private struct UploadPickers: ViewModifier {
    @Bindable var upload: FileUpload
    @Binding var showPhotos: Bool
    @Binding var showFiles: Bool
    @Binding var photos: [PhotosPickerItem]
    @Environment(OperationCenter.self) private var center

    func body(content: Content) -> some View {
        content
            // `.current` keeps HEIC and HEVC instead of converting them.
            .photosPicker(isPresented: $showPhotos, selection: $photos, matching: .any(of: [.images, .videos]), preferredItemEncoding: .current)
            .onChange(of: photos) { _, picked in
                guard !picked.isEmpty else { return }
                photos = []
                Task { await upload.add(photos: picked, center: center) }
            }
            .fileImporter(isPresented: $showFiles, allowedContentTypes: [.data], allowsMultipleSelection: true) { result in
                switch result {
                case .success(let files): Task { await upload.add(files: files, center: center) }
                case .failure(let error): upload.failure = error.localizedDescription
                }
            }
            .overlay(alignment: .bottom) {
                if upload.isPreparing {
                    Label { Text("Preparing upload…") } icon: { ProgressView() }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(.regularMaterial, in: .capsule)
                        .padding(.bottom, 12)
                }
            }
            .alert(
                upload.question?.title ?? "",
                isPresented: Binding(get: { upload.question != nil }, set: { if !$0 { upload.question = nil } }),
                presenting: upload.question
            ) { batch in
                Button("Keep Both") { Task { await upload.upload(batch, replacing: false, center: center) } }
                if batch.canReplace {
                    Button("Replace", role: .destructive) { Task { await upload.upload(batch, replacing: true, center: center) } }
                }
                Button("Cancel", role: .cancel) { upload.discard(batch) }
            } message: { batch in
                Text(batch.canReplace
                     ? "In “\(upload.folder)” on “\(upload.serverName)”. Replacing deletes the version on the NAS."
                     : "In “\(upload.folder)” on “\(upload.serverName)”.")
            }
            .alert("Upload failed", isPresented: Binding(get: { upload.failure != nil }, set: { if !$0 { upload.failure = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(upload.failure ?? "")
            }
    }
}

/// Progress, then Quick Look or the share sheet.
private struct DownloadSheets: ViewModifier {
    @Bindable var download: FileDownload
    @Environment(OperationCenter.self) private var center

    private var progress: Double? {
        guard case .running(let value) = center.operations.last(where: { $0.id == download.operationID })?.status else { return nil }
        return value
    }

    func body(content: Content) -> some View {
        content
            .overlay {
                if let job = download.job {
                    DownloadProgressView(item: job.item, progress: progress, cancel: download.cancel)
                }
            }
            .quickLookPreview($download.preview)
            .sheet(item: $download.shared) { ShareSheet(file: $0.url) }
            .onDisappear { download.cancel() }
            .alert("Download failed", isPresented: Binding(get: { download.failure != nil }, set: { if !$0 { download.failure = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(download.failure ?? "")
            }
    }
}

struct FileIcon: View {
    let item: FileItem
    let isShare: Bool
    let size: CGFloat

    var body: some View {
        if isShare {
            IconBadge("externaldrive.fill", color: .indigo, size: size)
        } else {
            IconBadge(item.isDirectory ? "folder.fill" : FileRow.symbol(for: item.name),
                      color: Palette.fileColor(for: item.name, isDirectory: item.isDirectory), size: size)
        }
    }
}

struct FileRow: View {
    let item: FileItem
    let isShare: Bool
    var operation: OperationCenter.Operation?
    /// Search results: where the item is.
    var showsFolder = false

    var body: some View {
        HStack(spacing: 12) {
            FileIcon(item: item, isShare: isShare, size: 34)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name)
                    .fixedSize(horizontal: false, vertical: true)
                if showsFolder {
                    Text(item.parentPath)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.head)
                }
                HStack(spacing: 8) {
                    if let size = item.size { Text(Format.bytes(size)) }
                    if let modified = item.modified {
                        Text(modified, format: .dateTime.day().month().year())
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                if let operation {
                    OperationErrorText(operation)
                }
            }
            Spacer(minLength: 0)
            if let operation {
                OperationStatusView(operation)
            }
        }
        .accessibilityElement(children: .combine)
    }

    static func symbol(for name: String) -> String {
        switch (name as NSString).pathExtension.lowercased() {
        case "jpg", "jpeg", "png", "heic", "gif", "webp": "photo.fill"
        case "mov", "mp4", "mkv", "avi": "film.fill"
        case "mp3", "flac", "m4a", "wav": "music.note"
        case "pdf": "doc.richtext.fill"
        case "zip", "tar", "gz", "7z": "doc.zipper"
        case "txt", "md", "log", "yaml", "yml", "json": "doc.text.fill"
        default: "doc.fill"
        }
    }
}

#Preview {
    NavigationStack {
        FileBrowserView(backend: MockBackend.preview(), serverName: "Home NAS")
    }
    .environment(OperationCenter())
}
