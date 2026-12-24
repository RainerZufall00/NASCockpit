import SwiftUI
import Domain
import DesignSystem
import DemoBackend

// Proxmox Backup Server: datastores → backups of one VM, container or host → single backups.
// Read-only, except for "Verify". Deleting backups stays in the web interface.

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
private func attempt<T>(_ work: () async throws -> T) async -> Result<T, any Error> {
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
        .task(id: namespace) {
            groups = Loaded()
            await load()
        }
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

// MARK: Backups of one group

struct BackupGroupView: View {
    /// What the confirmation asks about: one backup, or all of the group.
    private struct Target: Identifiable {
        let snapshot: BackupSnapshot?
        var id: Date { snapshot?.date ?? .distantPast }
    }

    let backend: any ServerBackend
    let serverName: String
    let group: BackupGroup
    @State private var snapshots = Loaded<[BackupSnapshot]>()
    @State private var canVerify = true
    @State private var pending: Target?
    @Environment(OperationCenter.self) private var center

    var body: some View {
        List {
            if let error = snapshots.error, snapshots.value?.isEmpty == false {
                Text(error.localizedDescription).font(.footnote).foregroundStyle(.red)
            }
            Section {
                LabeledContent("Datastore", value: group.namespace.isEmpty ? group.store : "\(group.store)/\(group.namespace)")
                LabeledContent("Type and ID", value: group.identifier)
                if let owner = group.owner { LabeledContent("Owner", value: owner) }
            }
            if let list = snapshots.value, !list.isEmpty {
                Section {
                    ForEach(list) { snapshot in
                        BackupSnapshotRow(snapshot: snapshot, operation: operation(snapshot))
                            .swipeActions { verifyButton(snapshot) }
                            .contextMenu { verifyButton(snapshot) }
                    }
                } header: {
                    Text("Backups")
                } footer: {
                    Text("Verifying reads a backup on the server and compares it with its checksums. Pull down to see the result; the task list under Logs shows the progress.")
                }
                if canVerify {
                    Section {
                        Button("Verify All Backups…", systemImage: "checkmark.shield") { pending = Target(snapshot: nil) }
                            .disabled(operation(nil).map { !$0.status.isFinished } ?? false)
                        OperationErrorText(operation(nil))
                    }
                }
            }
        }
        .overlay { LoadedOverlay(content: snapshots, emptyTitle: "No backups", symbol: "archivebox") }
        .navigationTitle(group.title)
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await load() }
        .task { await load() }
        .onChange(of: center.completedCount) { Task { await load() } }
        .confirmationDialog(
            pending?.snapshot == nil ? "Verify all backups of “\(group.title)”?" : "Verify this backup?",
            isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
            titleVisibility: .visible,
            presenting: pending
        ) { target in
            Button("Verify") { verify(target.snapshot) }
        } message: { target in
            if let date = target.snapshot?.date {
                Text("“\(serverName)” checks the backup of “\(group.title)” from \(date.formatted(date: .abbreviated, time: .shortened)) now. Large backups take a while and keep the drives busy.")
            } else {
                Text("“\(serverName)” checks every backup that was not verified in the last 30 days. This can take hours and keeps the drives busy.")
            }
        }
    }

    private func target(_ snapshot: BackupSnapshot?) -> String {
        snapshot.map { "\(group.id)/\(Int($0.date.timeIntervalSince1970))" } ?? group.id
    }

    private func operation(_ snapshot: BackupSnapshot?) -> OperationCenter.Operation? {
        center.visible(.verifyBackup(target: target(snapshot)), on: backend.serverID)
    }

    @ViewBuilder
    private func verifyButton(_ snapshot: BackupSnapshot) -> some View {
        if canVerify, operation(snapshot).map({ !$0.status.isFinished }) != true {
            Button("Verify", systemImage: "checkmark.shield") { pending = Target(snapshot: snapshot) }
                .tint(.blue)
        }
    }

    private func verify(_ snapshot: BackupSnapshot?) {
        let backend = backend, group = group
        center.enqueue(
            serverID: backend.serverID, serverName: serverName, kind: .verifyBackup(target: target(snapshot)),
            title: String(localized: "Verify “\(group.title)”")
        ) { _ in
            try await backend.verify(group, snapshot: snapshot)
        }
    }

    private func load() async {
        let result = await attempt { try await backend.backupSnapshots(of: group) }
        snapshots.finish(result)
        canVerify = !(await backend.deniedActions()).contains(.verifyBackups)
    }
}

struct BackupSnapshotRow: View {
    let snapshot: BackupSnapshot
    let operation: OperationCenter.Operation?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(snapshot.date, format: .dateTime.weekday().day().month().year().hour().minute())
                    .font(.subheadline.weight(.medium))
                if snapshot.isProtected {
                    Image(systemName: "lock.fill").font(.caption).foregroundStyle(.secondary).accessibilityLabel("Protected")
                }
                if snapshot.isEncrypted {
                    Image(systemName: "key.fill").font(.caption).foregroundStyle(.secondary).accessibilityLabel("Encrypted")
                }
                Spacer(minLength: 6)
                if let operation, !operation.status.isFinished {
                    OperationStatusView(operation)
                } else {
                    switch snapshot.verification {
                    case .ok: StatusChip("Verified", color: .green)
                    case .failed: StatusChip("Damaged", color: .red)
                    case nil: StatusChip("Not verified", color: .gray)
                    }
                }
            }
            HStack(spacing: 4) {
                Text(snapshot.sizeBytes.map(Format.bytes) ?? String(localized: "Incomplete or still running"))
                if let comment = snapshot.comment {
                    Text(verbatim: "·")
                    Text(comment)
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            OperationErrorText(operation)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}

#Preview {
    NavigationStack {
        DatastoresView(backend: MockBackend.preview(DemoData.backupServerID), serverName: "Backup Server")
    }
    .environment(OperationCenter())
}
