import SwiftUI
import Observation
import Domain
import DesignSystem
import DemoBackend
import LogsFeature

// Backups of one Proxmox VM or container on all storages, and "Back Up Now".

@MainActor
@Observable
final class GuestBackupsModel {
    private(set) var overview: GuestBackupOverview?
    private(set) var error: BackendError?

    @ObservationIgnored let backend: any ServerBackend
    let guest: VirtualGuest
    let serverName: String

    init(backend: any ServerBackend, guest: VirtualGuest, serverName: String) {
        self.backend = backend
        self.guest = guest
        self.serverName = serverName
    }

    var backups: [GuestBackup] { overview?.backups ?? [] }
    var isRunning: Bool { overview?.lastRun?.isRunning ?? false }

    func load() async {
        do {
            overview = try await backend.backups(of: guest)
            error = nil
        } catch {
            let mapped = BackendError(error)
            if mapped != .cancelled { self.error = mapped }
        }
    }

    func pollWhileRunning() async {
        while isRunning, !Task.isCancelled {
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled else { return }
            await load()
        }
    }
}

struct GuestBackupsView: View {
    @State private var model: GuestBackupsModel
    @State private var showsStart = false
    @Environment(OperationCenter.self) private var center

    init(backend: any ServerBackend, guest: VirtualGuest, serverName: String) {
        _model = State(initialValue: GuestBackupsModel(backend: backend, guest: guest, serverName: serverName))
    }

    private var operation: OperationCenter.Operation? {
        center.visible(.guestBackup(guestID: model.guest.id), on: model.backend.serverID)
    }

    private var isStarting: Bool { operation.map { !$0.status.isFinished } ?? false }
    private var canStart: Bool { !(model.overview?.storages.isEmpty ?? true) && !isStarting && !model.isRunning }

    var body: some View {
        List {
            if let operation, !operation.status.isFinished {
                Section {
                    HStack {
                        Text(operation.title)
                        Spacer()
                        OperationStatusView(operation)
                    }
                }
            } else if let operation, case .failed = operation.status {
                Section { OperationErrorText(operation) }
            }
            if let run = model.overview?.lastRun { lastRun(run) }
            if !model.backups.isEmpty {
                Section {
                    ForEach(model.backups) { GuestBackupRow(backup: $0) }
                } header: {
                    Text("Backups")
                } footer: {
                    Text("Restore a backup in the web interface of the host.")
                }
            }
            if let missing = model.overview?.unreadableStorages, !missing.isEmpty {
                Section {
                    Label("Not reachable: \(missing.formatted(.list(type: .and)))", systemImage: "exclamationmark.triangle")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                } footer: {
                    Text("Backups on these storages are missing in the list.")
                }
            }
            if let error = model.error, model.overview != nil {
                Text(error.localizedDescription).font(.footnote).foregroundStyle(.red)
            }
        }
        .overlay { placeholder }
        .navigationTitle("Backups")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Back Up Now", systemImage: "plus") { showsStart = true }
                    .disabled(!canStart)
            }
        }
        .sheet(isPresented: $showsStart) {
            if let overview = model.overview, let storage = overview.suggestedStorage {
                BackUpGuestSheet(guest: model.guest, serverName: model.serverName, storages: overview.storages, storage: storage, start: start)
            }
        }
        .refreshable { await model.load() }
        .task { await model.load() }
        .task(id: model.isRunning) { await model.pollWhileRunning() }
        .onChange(of: center.completedCount) { Task { await model.load() } }
    }

    @ViewBuilder
    private var placeholder: some View {
        if model.overview == nil {
            if let error = model.error {
                ContentUnavailableView("Backups unavailable", systemImage: "externaldrive.badge.exclamationmark", description: Text(error.localizedDescription))
            } else {
                ProgressView()
            }
        } else if model.backups.isEmpty, model.overview?.lastRun == nil, operation == nil {
            ContentUnavailableView {
                Label("No backups", systemImage: "externaldrive.badge.timemachine")
            } description: {
                if model.overview?.storages.isEmpty == true {
                    Text("No reachable storage of “\(model.guest.node)” accepts backups. Allow the content type “Backup” for one under Datacenter → Storage.")
                } else {
                    Text("There is no backup of “\(model.guest.name)” on the storages of “\(model.guest.node)”.")
                }
            } actions: {
                if canStart { Button("Back Up Now") { showsStart = true }.buttonStyle(.borderedProminent) }
            }
        }
    }

    private func lastRun(_ run: GuestBackupRun) -> some View {
        Section {
            NavigationLink {
                TaskLogView(backend: model.backend, serverName: model.serverName, taskID: run.taskID, title: String(localized: "Backup of “\(model.guest.name)”"))
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        if let started = run.started {
                            Text(started, format: .dateTime.day().month().hour().minute())
                        } else {
                            Text("Log")
                        }
                        Spacer(minLength: 6)
                        BackupRunChip(result: run.result)
                    }
                    if let message = run.message {
                        Text(verbatim: message).font(.caption).foregroundStyle(.secondary).lineLimit(3)
                    }
                }
            }
        } header: {
            Text(run.isRunning ? "Running Now" : "Last Backup of This Guest Alone")
        }
    }

    /// Only deleting older backups needs Face ID; a backup itself changes nothing.
    private func start(_ options: GuestBackupOptions) {
        let backend = model.backend, guest = model.guest, serverName = model.serverName
        Task {
            if options.prunes {
                let reason = String(localized: "Back up “\(guest.name)” and delete older backups on “\(options.storage)” · \(serverName)")
                guard await center.authorize(reason) else { return }
            }
            center.enqueue(
                serverID: backend.serverID, serverName: serverName, kind: .guestBackup(guestID: guest.id),
                title: String(localized: "Start backup of “\(guest.name)”")
            ) { _ in
                try await backend.backUp(guest, options: options)
            }
        }
    }
}

private struct BackupRunChip: View {
    let result: BackupResult?

    var body: some View {
        switch result {
        case nil: StatusChip("Running", color: .blue)
        case .success: StatusChip("Successful", color: .green)
        case .partial: StatusChip("Warnings", color: .orange)
        case .failed: StatusChip("Failed", color: .red)
        case .cancelled: StatusChip("Cancelled", color: .gray)
        }
    }
}

struct GuestBackupRow: View {
    let backup: GuestBackup

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Group {
                    if let date = backup.date {
                        Text(date, format: .dateTime.weekday().day().month().year().hour().minute())
                    } else {
                        Text(verbatim: backup.id).lineLimit(1).truncationMode(.middle)
                    }
                }
                .font(.subheadline.weight(.medium))
                if backup.isProtected {
                    Image(systemName: "lock.fill").font(.caption).foregroundStyle(.secondary).accessibilityLabel("Protected")
                }
                if backup.isEncrypted {
                    Image(systemName: "key.fill").font(.caption).foregroundStyle(.secondary).accessibilityLabel("Encrypted")
                }
                Spacer(minLength: 6)
                switch backup.verification {
                case .ok: StatusChip("Verified", color: .green)
                case .failed: StatusChip("Damaged", color: .red)
                case nil: EmptyView()
                }
            }
            Text(verbatim: [backup.sizeBytes.map(Format.bytes), backup.storage].compactMap { $0 }.joined(separator: " · "))
                .font(.caption)
                .foregroundStyle(.secondary)
            if let notes = backup.notes {
                Text(verbatim: notes).font(.caption).foregroundStyle(.secondary).lineLimit(3)
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}

struct BackUpGuestSheet: View {
    let guest: VirtualGuest
    let serverName: String
    let storages: [BackupStorage]
    let start: (GuestBackupOptions) -> Void

    @State private var options: GuestBackupOptions
    @Environment(\.dismiss) private var dismiss

    init(guest: VirtualGuest, serverName: String, storages: [BackupStorage], storage: String, start: @escaping (GuestBackupOptions) -> Void) {
        self.guest = guest
        self.serverName = serverName
        self.storages = storages
        self.start = start
        _options = State(initialValue: GuestBackupOptions(storage: storage))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Storage", selection: $options.storage) {
                        ForEach(storages) { storage in
                            Text(verbatim: storage.name).tag(storage.name)
                        }
                    }
                    if let storage = storages.first(where: { $0.name == options.storage }), storage.totalBytes > 0 {
                        LabeledContent("Free", value: Format.bytes(storage.freeBytes))
                    }
                } footer: {
                    Text("“\(serverName)” backs up “\(guest.name)” now. The backup keeps running there when you close the app.")
                }
                Section {
                    Picker("Mode", selection: $options.mode) {
                        Text("Snapshot").tag(GuestBackupOptions.Mode.snapshot)
                        Text("Suspend").tag(GuestBackupOptions.Mode.suspend)
                        Text("Stop").tag(GuestBackupOptions.Mode.stop)
                    }
                } footer: {
                    switch options.mode {
                    case .snapshot: Text("The guest keeps running.")
                    case .suspend: Text("Proxmox pauses the guest during the backup. For VMs, Snapshot is the better choice.")
                    case .stop: Text("The guest shuts down for the backup and starts again if it was running. A VM is back after a short time, a container only when the backup is done.")
                    }
                }
                Section {
                    TextField("Note", text: $options.notes, prompt: Text(verbatim: guest.name), axis: .vertical)
                        .lineLimit(1...4)
                    Toggle("Protected", isOn: $options.isProtected)
                } footer: {
                    Text("Nothing deletes a protected backup until someone removes the protection.")
                }
                Section {
                    Toggle("Delete Older Backups Afterwards", isOn: $options.prunes)
                } footer: {
                    Text("Applies the retention rules of the storage to this guest. Without it, the backup fails when these rules allow no further one.")
                }
            }
            .navigationTitle("Back Up Now")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Back Up") {
                        start(options)
                        dismiss()
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

#Preview {
    NavigationStack {
        GuestBackupsView(
            backend: MockBackend.preview(DemoData.proxmoxID),
            guest: VirtualGuest(id: "qemu/100", vmid: 100, name: "homeassistant", node: "pve", kind: .virtualMachine, status: .running),
            serverName: "Proxmox Lab"
        )
    }
    .environment(OperationCenter())
}
