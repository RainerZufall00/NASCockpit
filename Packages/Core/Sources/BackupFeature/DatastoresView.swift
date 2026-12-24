import SwiftUI
import Domain
import DesignSystem
import DemoBackend

// Proxmox Backup Server: datastores → VMs, containers and hosts with backups → their backups (`BackupGroupView`).

/// The last answer of the server and the last error; the old content stays while a refresh fails.
struct Loaded<Value> {
    var value: Value?
    var error: BackendError?

    mutating func finish(_ result: Result<Value, any Error>) {
        switch result {
        case .success(let new):
            value = new
            error = nil
        case .failure(let failure):
            let mapped = BackendError(failure)
            if mapped != .cancelled { error = mapped }
        }
    }
}

@MainActor
func attempt<T>(_ work: @MainActor () async throws -> T) async -> Result<T, any Error> {
    do { return .success(try await work()) } catch { return .failure(error) }
}

/// Fills the space of an empty list: spinner, error or "nothing here".
struct LoadedOverlay<Item>: View {
    let content: Loaded<[Item]>
    let emptyTitle: LocalizedStringKey
    let symbol: String

    var body: some View {
        if content.value?.isEmpty != false {
            if let error = content.error {
                ContentUnavailableView("Not available", systemImage: symbol, description: Text(error.localizedDescription))
            } else if content.value == nil {
                ProgressView()
            } else {
                ContentUnavailableView(emptyTitle, systemImage: symbol)
            }
        }
    }
}

// MARK: Datastores

public struct DatastoresView: View {
    let backend: any ServerBackend
    let serverName: String
    @State private var stores = Loaded<[Datastore]>()

    public init(backend: any ServerBackend, serverName: String) {
        self.backend = backend
        self.serverName = serverName
    }

    public var body: some View {
        List {
            if let error = stores.error, stores.value?.isEmpty == false {
                Text(error.localizedDescription).font(.footnote).foregroundStyle(.red)
            }
            ForEach(stores.value ?? []) { store in
                NavigationLink {
                    BackupGroupsView(backend: backend, serverName: serverName, store: store.name)
                } label: {
                    DatastoreRow(store: store)
                }
                // Nothing to list while the server cannot read it.
                .disabled(store.isUnplugged || store.error != nil)
            }
        }
        .overlay { LoadedOverlay(content: stores, emptyTitle: "No datastores", symbol: "cylinder.split.1x2") }
        .navigationTitle("Datastores")
        .refreshable { await load() }
        .task { await load() }
    }

    private func load() async {
        let result = await attempt { try await backend.datastores() }
        stores.finish(result)
    }
}

struct DatastoreRow: View {
    let store: Datastore

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(store.name).font(.body.weight(.medium))
                Spacer(minLength: 6)
                if store.isUnplugged {
                    StatusChip("Not plugged in", color: .gray)
                } else if let maintenance = store.maintenance {
                    StatusChip(verbatim: String(localized: "Maintenance: \(maintenance)"), color: .orange)
                } else {
                    HealthBadge(store.status)
                }
            }
            if let comment = store.comment {
                Text(comment).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            if store.totalBytes > 0 {
                UsageBar(fraction: store.usage, height: 8)
                Text("\(Format.bytes(store.usedBytes)) of \(Format.bytes(store.totalBytes)) used (\(Format.percent(store.usage)))")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            if let factor = store.deduplication {
                Text("Deduplication: \(factor.formatted(.number.precision(.fractionLength(1))))×")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let full = store.estimatedFull {
                // Less than a month left is worth a colour.
                Text("Full \(full, format: .relative(presentation: .named)) at the current rate")
                    .font(.caption)
                    .foregroundStyle(full.timeIntervalSinceNow < 30 * 86_400 ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
            }
            if let error = store.error {
                Text(error).font(.caption).foregroundStyle(store.status.isProblem ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}

// MARK: Groups

extension BackupGroup {
    var symbol: String {
        switch kind {
        case .virtualMachine: "desktopcomputer"
        case .container: "shippingbox.fill"
        case .host: "server.rack"
        }
    }

    /// "homeassistant" when Proxmox VE wrote the guest's name into the comment, else "VM 101".
    var title: String {
        if let line = comment?.split(whereSeparator: \.isNewline).first { return String(line) }
        return identifier
    }

    var identifier: String {
        switch kind {
        case .virtualMachine: "VM \(backupID)"
        case .container: "CT \(backupID)"
        case .host: backupID
        }
    }
}

struct BackupGroupsView: View {
    let backend: any ServerBackend
    let serverName: String
    let store: String
    @State private var groups = Loaded<[BackupGroup]>()
    @State private var namespaces: [String] = []
    @State private var namespace = ""
    @State private var search = ""

    private var visible: [BackupGroup] {
        let all = groups.value ?? []
        guard !search.isEmpty else { return all }
        return all.filter { "\($0.title) \($0.identifier) \($0.owner ?? "")".localizedCaseInsensitiveContains(search) }
    }

    var body: some View {
        List {
            if namespaces.count > 1 {
                Picker("Namespace", selection: $namespace) {
                    ForEach(namespaces, id: \.self) { path in
                        (path.isEmpty ? Text("Root") : Text(verbatim: path)).tag(path)
                    }
                }
            }
            if let error = groups.error, groups.value?.isEmpty == false {
                Text(error.localizedDescription).font(.footnote).foregroundStyle(.red)
            }
            Section {
                ForEach(visible) { group in
                    NavigationLink {
                        BackupGroupView(backend: backend, serverName: serverName, group: group)
                    } label: {
                        BadgeLabel(verbatim: group.title, systemImage: group.symbol, color: .teal, subtitle: subtitle(group))
                    }
                }
            }
        }
        .overlay {
            if !search.isEmpty, visible.isEmpty, groups.value?.isEmpty == false {
                ContentUnavailableView.search(text: search)
            } else {
                LoadedOverlay(content: groups, emptyTitle: "No backups", symbol: "archivebox")
            }
        }
        .searchable(text: $search, prompt: "Name, number or owner")
        .navigationTitle(store)
        .refreshable { await load() }
        .task { namespaces = (try? await backend.namespaces(in: store)) ?? [] }
        .onChange(of: namespace) { groups = Loaded() }
        .task(id: namespace) { await load() }
    }

    private func subtitle(_ group: BackupGroup) -> Text {
        let count = group.count == 1 ? String(localized: "1 backup") : String(localized: "\(group.count) backups")
        let identifier = group.title == group.identifier ? "" : group.identifier + " · "
        guard let last = group.lastBackup else { return Text(verbatim: identifier + count) }
        return Text(verbatim: "\(identifier)\(count) · \(last.formatted(.relative(presentation: .named)))")
    }

    private func load() async {
        let namespace = namespace
        let result = await attempt { try await backend.backupGroups(in: store, namespace: namespace) }
        // The user picked another namespace in the meantime.
        guard namespace == self.namespace else { return }
        groups.finish(result)
    }
}

#Preview {
    NavigationStack {
        DatastoresView(backend: MockBackend.preview(DemoData.backupServerID), serverName: "Backup Server")
    }
    .environment(OperationCenter())
}
