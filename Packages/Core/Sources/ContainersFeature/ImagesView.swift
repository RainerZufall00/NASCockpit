import SwiftUI
import Domain
import DesignSystem
import DemoBackend

/// Local container images: download, update, and delete the ones no container uses.
struct ImagesView: View {
    let backend: any ServerBackend
    let serverName: String

    /// Something to delete, waiting for confirmation.
    private enum Deletion {
        case one(ContainerImage)
        case unused([ContainerImage])

        var images: [ContainerImage] {
            switch self {
            case .one(let image): [image]
            case .unused(let images): images
            }
        }
    }

    @State private var images: [ContainerImage] = []
    @State private var denied: Set<WriteAction> = []
    @State private var error: BackendError?
    @State private var isLoading = false
    @State private var searchText = ""
    @State private var showPull = false
    @State private var pullName = ""
    @State private var deletion: Deletion?
    @Environment(OperationCenter.self) private var center

    private var filtered: [ContainerImage] {
        let query = searchText.trimmingCharacters(in: .whitespaces)
        return query.isEmpty ? images : images.filter { $0.reference.localizedCaseInsensitiveContains(query) }
    }

    private var unused: [ContainerImage] { images.filter(\.usedBy.isEmpty) }
    private var allowed: Bool { !denied.contains(.imageControl) }

    /// Downloads of images that are not in the list yet.
    private var newPulls: [OperationCenter.Operation] {
        center.operations.filter { operation in
            guard operation.serverID == backend.serverID, operation.status != .succeeded, case .imagePull(let reference) = operation.kind else { return false }
            return !images.contains { $0.reference == reference }
        }
    }

    var body: some View {
        List {
            if !newPulls.isEmpty {
                Section("Downloads") {
                    ForEach(newPulls) { operation in
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(operation.title)
                                OperationErrorText(operation)
                            }
                            Spacer(minLength: 0)
                            OperationStatusView(operation)
                        }
                    }
                }
            }
            if !filtered.isEmpty {
                Section {
                    ForEach(filtered) { row($0) }
                } footer: {
                    Text("After an update, containers keep running the old image until you rebuild their project or recreate them in Container Manager.")
                }
            }
        }
        .overlay {
            if images.isEmpty, newPulls.isEmpty {
                if let error {
                    ContentUnavailableView("Images unavailable", systemImage: "opticaldisc", description: Text(error.localizedDescription))
                } else if isLoading {
                    ProgressView()
                } else {
                    ContentUnavailableView("No images", systemImage: "opticaldisc")
                }
            } else if filtered.isEmpty, newPulls.isEmpty {
                ContentUnavailableView.search(text: searchText)
            }
        }
        .searchable(text: $searchText, prompt: Text("Search images"))
        .navigationTitle("Images")
        .toolbar {
            if allowed {
                ToolbarItem(placement: .primaryAction) {
                    Menu("More", systemImage: "ellipsis") {
                        Button("Download Image…", systemImage: "arrow.down.circle") {
                            pullName = ""
                            showPull = true
                        }
                        Button("Delete Unused Images…", systemImage: "trash", role: .destructive) { deletion = .unused(unused) }
                            .disabled(unused.isEmpty)
                    }
                }
            }
        }
        .alert("Download Image", isPresented: $showPull) {
            TextField("Name", text: $pullName, prompt: Text(verbatim: "nginx:latest"))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button("Download") {
                if let image = ContainerImage.parse(pullName) { pull(image.repository, tag: image.tag) }
            }
            .disabled(ContainerImage.parse(pullName) == nil)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("From the registry that is active in Container Manager on “\(serverName)”. Without a tag, “latest” is used.")
        }
        .alert(
            deletionTitle,
            isPresented: Binding(get: { deletion != nil }, set: { if !$0 { deletion = nil } }),
            presenting: deletion
        ) { deletion in
            Button("Delete", role: .destructive) { delete(deletion.images) }
            Button("Cancel", role: .cancel) {}
        } message: { deletion in
            Text(deletionMessage(deletion))
        }
        .refreshable { await load() }
        .task { await load() }
        .onChange(of: center.completedCount) { Task { await load() } }
    }

    private func row(_ image: ContainerImage) -> some View {
        let kinds: [OperationCenter.Kind] = [.imagePull(image.reference), .imageDelete(image.reference)]
        let busy = kinds.contains { center.isBusy($0, on: backend.serverID) }
        let operation = kinds.compactMap { center.visible($0, on: backend.serverID) }.max { $0.createdAt < $1.createdAt }
        return ImageRow(image: image, operation: operation)
            .swipeActions(edge: .trailing) {
                if allowed, !busy { buttons(image) }
            }
            .contextMenu {
                if allowed, !busy { buttons(image) }
            }
    }

    @ViewBuilder
    private func buttons(_ image: ContainerImage) -> some View {
        if image.usedBy.isEmpty {
            Button("Delete…", systemImage: "trash") { deletion = .one(image) }
                .tint(.red)
        }
        Button(image.hasUpdate ? "Update" : "Download Again", systemImage: "arrow.down.circle") {
            pull(image.repository, tag: image.tag)
        }
        .tint(.blue)
    }

    private var deletionTitle: String {
        switch deletion {
        case .one(let image): String(localized: "Delete “\(image.reference)”?")
        case .unused(let images): String(localized: "Delete \(images.count) unused images?")
        case nil: ""
        }
    }

    private func deletionMessage(_ deletion: Deletion) -> String {
        let size = Format.bytes(deletion.images.compactMap(\.sizeBytes).reduce(0, +))
        return switch deletion {
        case .one:
            String(localized: "No container on “\(serverName)” uses this image (\(size)). It can be downloaded again as long as the registry offers it.")
        case .unused(let images):
            String(localized: "No container on “\(serverName)” uses them (up to \(size)): \(images.map(\.reference).formatted(.list(type: .and))). They can be downloaded again as long as the registry offers them.")
        }
    }

    private func pull(_ repository: String, tag: String) {
        let backend = self.backend
        let reference = "\(repository):\(tag)"
        guard !center.isBusy(.imagePull(reference), on: backend.serverID) else { return }
        center.enqueue(serverID: backend.serverID, serverName: serverName, kind: .imagePull(reference),
                       title: String(localized: "Download \(reference)")) { progress in
            try await backend.pullImage(repository, tag: tag, progress: progress)
        }
    }

    private func delete(_ targets: [ContainerImage]) {
        let backend = self.backend
        let name = serverName
        Task {
            let reason = targets.count == 1
                ? String(localized: "Delete “\(targets[0].reference)” on \(name)")
                : String(localized: "Delete \(targets.count) unused images on \(name)")
            guard await center.authorize(reason) else { return }
            for image in targets {
                center.enqueue(serverID: backend.serverID, serverName: name, kind: .imageDelete(image.reference),
                               title: String(localized: "Delete \(image.reference)")) { _ in
                    try await backend.deleteImage(image.repository, tag: image.tag)
                }
            }
        }
    }

    private func load() async {
        isLoading = true
        defer { isLoading = false }
        do {
            images = try await backend.containerImages()
            error = nil
        } catch {
            let mapped = BackendError(error)
            if mapped != .cancelled { self.error = mapped }
        }
        denied = await backend.deniedActions()
    }
}

struct ImageRow: View {
    let image: ContainerImage
    let operation: OperationCenter.Operation?

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            IconBadge("opticaldisc.fill", color: image.usedBy.isEmpty ? .gray : .indigo, size: 34)
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: image.repository).font(.body.weight(.medium)).lineLimit(2).truncationMode(.middle)
                HStack(spacing: 8) {
                    Text(verbatim: image.tag).font(.caption.monospaced())
                    if let size = image.sizeBytes { Text(Format.bytes(size)) }
                    if let created = image.created { Text(created, format: .dateTime.day().month().year()) }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                Group {
                    if image.usedBy.isEmpty {
                        Text("Not in use")
                    } else {
                        Text("Used by \(image.usedBy.formatted(.list(type: .and)))")
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                OperationErrorText(operation)
            }
            Spacer(minLength: 0)
            if let operation, !operation.status.isFinished {
                OperationStatusView(operation)
            } else if image.hasUpdate {
                Chip(title: "Update", color: .blue)
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}

#Preview {
    NavigationStack {
        ImagesView(backend: MockBackend.preview(), serverName: "Home NAS")
    }
    .environment(OperationCenter())
}
