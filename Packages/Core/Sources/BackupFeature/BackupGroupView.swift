import SwiftUI
import Observation
import Domain
import DesignSystem

// Proxmox Backup Server: the backups of one VM, container or host, and what can be done with a single one.

@MainActor
@Observable
final class BackupGroupModel {
    private(set) var snapshots = Loaded<[BackupSnapshot]>()

    @ObservationIgnored let backend: any ServerBackend
    let serverName: String
    let group: BackupGroup

    init(backend: any ServerBackend, serverName: String, group: BackupGroup) {
        self.backend = backend
        self.serverName = serverName
        self.group = group
    }

    func snapshot(_ date: Date) -> BackupSnapshot? { snapshots.value?.first { $0.date == date } }

    func load() async {
        let result = await attempt { try await backend.backupSnapshots(of: group) }
        snapshots.finish(result)
    }

    /// Identifies one backup, or the whole group, in the operation center.
    func target(_ date: Date?) -> String {
        date.map { "\(group.id)/\(Int($0.timeIntervalSince1970))" } ?? group.id
    }

    func verification(_ date: Date?, in center: OperationCenter) -> OperationCenter.Operation? {
        center.visible(.verifyBackup(target: target(date)), on: backend.serverID)
    }

    func deletion(_ date: Date, in center: OperationCenter) -> OperationCenter.Operation? {
        center.visible(.deleteBackup(target: target(date)), on: backend.serverID)
    }

    func verify(_ snapshot: BackupSnapshot?, center: OperationCenter) {
        let backend = backend, group = group
        center.enqueue(
            serverID: backend.serverID, serverName: serverName, kind: .verifyBackup(target: target(snapshot?.date)),
            title: String(localized: "Verify “\(group.title)”")
        ) { _ in
            try await backend.verify(group, snapshot: snapshot)
        }
    }

    /// Always asks for Face ID, independent of the app lock.
    func delete(_ snapshot: BackupSnapshot, center: OperationCenter) async {
        let backend = backend, group = group
        let title = String(localized: "Delete backup of “\(group.title)”")
        guard await center.authorize("\(title) · \(serverName)") else { return }
        center.enqueue(
            serverID: backend.serverID, serverName: serverName, kind: .deleteBackup(target: target(snapshot.date)), title: title
        ) { _ in
            try await backend.delete(snapshot, in: group)
        }
    }
}

extension OperationCenter.Operation? {
    var isActive: Bool { map { !$0.status.isFinished } ?? false }
}

/// A button that asks first. The dialog belongs to the button, so it opens right there.
private struct ConfirmedButton: View {
    let title: LocalizedStringKey
    let symbol: String
    var role: ButtonRole?
    let question: String
    let message: String
    let confirm: LocalizedStringKey
    let action: () -> Void
    @State private var isAsking = false

    var body: some View {
        Button(title, systemImage: symbol, role: role) { isAsking = true }
            .confirmationDialog(question, isPresented: $isAsking, titleVisibility: .visible) {
                Button(confirm, role: role, action: action)
            } message: {
                Text(message)
            }
    }
}

// MARK: List

struct BackupGroupView: View {
    @State private var model: BackupGroupModel
    @Environment(OperationCenter.self) private var center

    init(backend: any ServerBackend, serverName: String, group: BackupGroup) {
        _model = State(initialValue: BackupGroupModel(backend: backend, serverName: serverName, group: group))
    }

    var body: some View {
        let group = model.group
        List {
            if let error = model.snapshots.error, model.snapshots.value?.isEmpty == false {
                Text(error.localizedDescription).font(.footnote).foregroundStyle(.red)
            }
            Section {
                LabeledContent("Datastore", value: group.namespace.isEmpty ? group.store : "\(group.store)/\(group.namespace)")
                LabeledContent("Type and ID", value: group.identifier)
                if let owner = group.owner { LabeledContent("Owner", value: owner) }
            }
            if let list = model.snapshots.value, !list.isEmpty {
                Section("Backups") {
                    ForEach(list) { snapshot in
                        NavigationLink {
                            BackupSnapshotView(model: model, date: snapshot.date)
                        } label: {
                            BackupSnapshotRow(
                                snapshot: snapshot,
                                operation: model.deletion(snapshot.date, in: center) ?? model.verification(snapshot.date, in: center)
                            )
                        }
                    }
                }
                Section {
                    let operation = model.verification(nil, in: center)
                    ConfirmedButton(
                        title: "Verify All Backups…", symbol: "checkmark.shield",
                        question: String(localized: "Verify all backups of “\(group.title)”?"),
                        message: String(localized: "“\(model.serverName)” checks every backup that was not verified in the last 30 days. This can take hours and keeps the drives busy."),
                        confirm: "Verify"
                    ) { model.verify(nil, center: center) }
                        .disabled(operation.isActive)
                    OperationErrorText(operation)
                } footer: {
                    Text("Verifying reads the backups on the server and compares them with their checksums. It keeps running there; pull down to see the result. The tasks under Logs show the progress.")
                }
            }
        }
        .overlay { LoadedOverlay(content: model.snapshots, emptyTitle: "No backups", symbol: "archivebox") }
        .navigationTitle(group.title)
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await model.load() }
        .task { await model.load() }
        .onChange(of: center.completedCount) { Task { await model.load() } }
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
                    VerificationChip(snapshot.verification)
                }
            }
            HStack(spacing: 4) {
                Text(snapshot.sizeText)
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

private struct VerificationChip: View {
    let verification: BackupSnapshot.Verification?

    init(_ verification: BackupSnapshot.Verification?) { self.verification = verification }

    var body: some View {
        switch verification {
        case .ok: StatusChip("Verified", color: .green)
        case .failed: StatusChip("Damaged", color: .red)
        case nil: StatusChip("Not verified", color: .gray)
        }
    }
}

extension BackupSnapshot {
    var sizeText: String { sizeBytes.map(Format.bytes) ?? String(localized: "Incomplete or still running") }
}

// MARK: One backup

struct BackupSnapshotView: View {
    let model: BackupGroupModel
    let date: Date
    /// The whole comment; `nil` until the server has sent it, so nobody overwrites lines they never saw.
    @State private var comment: String?
    @State private var isEditing = false
    @State private var isRemovingProtection = false
    @State private var isChangingProtection = false
    @State private var error: BackendError?
    @Environment(OperationCenter.self) private var center
    @Environment(\.dismiss) private var dismiss

    private var when: String { date.formatted(date: .abbreviated, time: .shortened) }

    var body: some View {
        List {
            if let snapshot = model.snapshot(date) {
                details(snapshot)
                commentSection(snapshot)
                protectionSection(snapshot)
                verifySection(snapshot)
                deleteSection(snapshot)
            }
        }
        .navigationTitle(when)
        .navigationBarTitleDisplayMode(.inline)
        .refreshable {
            await model.load()
            await loadComment()
        }
        .task { await loadComment() }
        .onChange(of: center.completedCount) { Task { await model.load() } }
        // Deleted here or somewhere else.
        .onChange(of: model.snapshot(date) == nil) { _, isGone in
            if isGone { dismiss() }
        }
        .sheet(isPresented: $isEditing) {
            CommentSheet(text: comment ?? "") { text in
                try await model.backend.setComment(text, of: BackupSnapshot(date: date), in: model.group)
                comment = text
                await model.load()
            }
        }
    }

    private func details(_ snapshot: BackupSnapshot) -> some View {
        Section {
            LabeledContent("Backup of", value: model.group.title)
            LabeledContent("Size", value: snapshot.sizeText)
            LabeledContent("Verification") { VerificationChip(snapshot.verification) }
            LabeledContent("Encrypted") { Text(snapshot.isEncrypted ? "Yes" : "No") }
        }
    }

    private func commentSection(_ snapshot: BackupSnapshot) -> some View {
        Section("Comment") {
            if let text = comment ?? snapshot.comment, !text.isEmpty {
                Text(text).textSelection(.enabled)
            }
            Button("Edit Comment", systemImage: "square.and.pencil") { isEditing = true }
                .disabled(comment == nil)
        }
    }

    private func protectionSection(_ snapshot: BackupSnapshot) -> some View {
        Section {
            Toggle("Protected", systemImage: "lock", isOn: Binding(
                get: { snapshot.isProtected },
                set: { isOn in
                    if isOn { setProtection(true, snapshot) } else { isRemovingProtection = true }
                }
            ))
            .disabled(isChangingProtection)
            .confirmationDialog("Remove the protection?", isPresented: $isRemovingProtection, titleVisibility: .visible) {
                Button("Remove Protection", role: .destructive) { setProtection(false, snapshot) }
            } message: {
                Text("The next prune job on “\(model.serverName)” may delete the backup of “\(model.group.title)” from \(when).")
            }
            if let error {
                Text(error.localizedDescription).font(.footnote).foregroundStyle(.red)
            }
        } footer: {
            Text("Prune jobs keep a protected backup, and it cannot be deleted.")
        }
    }

    private func verifySection(_ snapshot: BackupSnapshot) -> some View {
        Section {
            let operation = model.verification(date, in: center)
            ConfirmedButton(
                title: "Verify…", symbol: "checkmark.shield",
                question: String(localized: "Verify this backup?"),
                message: String(localized: "“\(model.serverName)” checks the backup of “\(model.group.title)” from \(when) now. Large backups take a while and keep the drives busy."),
                confirm: "Verify"
            ) { model.verify(snapshot, center: center) }
                .disabled(operation.isActive)
            OperationErrorText(operation)
        } footer: {
            Text("The check keeps running on the server. Pull down to see the result.")
        }
    }

    private func deleteSection(_ snapshot: BackupSnapshot) -> some View {
        Section {
            let operation = model.deletion(date, in: center)
            ConfirmedButton(
                title: "Delete Backup…", symbol: "trash", role: .destructive,
                question: String(localized: "Delete this backup?"),
                message: deleteMessage,
                confirm: "Delete Backup"
            ) { Task { await model.delete(snapshot, center: center) } }
                .disabled(snapshot.isProtected || operation.isActive)
            OperationErrorText(operation)
        } footer: {
            snapshot.isProtected
                ? Text("Remove the protection first.")
                : Text("The space becomes free with the next garbage collection of the datastore.")
        }
    }

    private var deleteMessage: String {
        let message = String(localized: "“\(model.serverName)” deletes the backup of “\(model.group.title)” from \(when). This cannot be undone.")
        guard model.snapshots.value?.count == 1 else { return message }
        return message + " " + String(localized: "It is the only backup of “\(model.group.title)” here.")
    }

    private func loadComment() async {
        let result = await attempt { try await model.backend.comment(of: BackupSnapshot(date: date), in: model.group) }
        // Without it the page still shows the first line; editing stays off.
        if case .success(let text) = result { comment = text }
    }

    private func setProtection(_ isOn: Bool, _ snapshot: BackupSnapshot) {
        Task {
            isChangingProtection = true
            defer { isChangingProtection = false }
            let result = await attempt { try await model.backend.setProtection(isOn, of: snapshot, in: model.group) }
            switch result {
            case .success: error = nil
            case .failure(let failure): error = BackendError(failure)
            }
            await model.load()
        }
    }
}

private struct CommentSheet: View {
    @State var text: String
    let save: @MainActor (String) async throws -> Void
    @State private var isSaving = false
    @State private var error: BackendError?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Comment", text: $text, axis: .vertical)
                        .lineLimit(3...12)
                } footer: {
                    if let error {
                        Text(error.localizedDescription).foregroundStyle(.red)
                    } else {
                        Text("Lists show only the first line.")
                    }
                }
            }
            .navigationTitle("Edit Comment")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: submit).disabled(isSaving)
                }
            }
        }
        .presentationDetents([.medium, .large])
        .interactiveDismissDisabled(isSaving)
    }

    private func submit() {
        Task {
            isSaving = true
            defer { isSaving = false }
            do {
                try await save(text.trimmingCharacters(in: .whitespacesAndNewlines))
                dismiss()
            } catch {
                self.error = BackendError(error)
            }
        }
    }
}
