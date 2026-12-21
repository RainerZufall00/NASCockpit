import SwiftUI
import Domain
import DesignSystem
import DemoBackend

/// DSM's Task Scheduler: what runs when, the last results, and "Run Now".
struct ScheduledTasksView: View {
    let backend: any ServerBackend
    let serverName: String

    @State private var tasks: [ScheduledTask] = []
    @State private var error: BackendError?
    @State private var isLoading = false

    var body: some View {
        List(tasks) { task in
            NavigationLink {
                ScheduledTaskView(backend: backend, serverName: serverName, task: task)
            } label: {
                HStack(spacing: 12) {
                    IconBadge("calendar.badge.clock", color: task.isEnabled ? .orange : .gray, size: 34)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: task.name).font(.body.weight(.medium))
                        Group {
                            if !task.isEnabled {
                                Text("Disabled")
                            } else if let next = task.nextRun {
                                Text("Next run \(next, format: .dateTime.weekday().day().month().hour().minute())")
                            } else {
                                Text("No next run")
                            }
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                }
                .accessibilityElement(children: .combine)
            }
        }
        .overlay {
            if tasks.isEmpty {
                if let error {
                    ContentUnavailableView("Tasks unavailable", systemImage: "calendar.badge.clock", description: Text(error.localizedDescription))
                } else if isLoading {
                    ProgressView()
                } else {
                    ContentUnavailableView("No tasks", systemImage: "calendar.badge.clock", description: Text("Create tasks in DSM under Control Panel → Task Scheduler."))
                }
            }
        }
        .navigationTitle("Task Scheduler")
        .refreshable { await load() }
        .task { await load() }
    }

    private func load() async {
        isLoading = true
        defer { isLoading = false }
        do {
            tasks = try await backend.scheduledTasks()
            error = nil
        } catch {
            let mapped = BackendError(error)
            if mapped != .cancelled { self.error = mapped }
        }
    }
}

struct ScheduledTaskView: View {
    let backend: any ServerBackend
    let serverName: String
    let task: ScheduledTask

    @State private var runs: [ScheduledTaskRun]?
    @State private var denied: Set<WriteAction> = []
    @State private var error: BackendError?
    @State private var askRun = false
    @Environment(OperationCenter.self) private var center

    var body: some View {
        let operation = center.visible(.taskRun(taskID: task.id), on: backend.serverID)
        List {
            Section {
                if let action = task.action {
                    Text(verbatim: action).font(.callout.monospaced()).textSelection(.enabled)
                }
                if !task.owner.isEmpty { LabeledContent("Runs As", value: task.owner) }
                LabeledContent("Schedule") { Text(task.isEnabled ? "Enabled" : "Disabled") }
                if let next = task.nextRun {
                    LabeledContent("Next Run") { Text(next, format: .dateTime.weekday().day().month().hour().minute()) }
                }
            }
            if !denied.contains(.runTask) {
                Section {
                    Button { askRun = true } label: {
                        HStack {
                            Label("Run Now", systemImage: "play.fill")
                            Spacer()
                            if let operation { OperationStatusView(operation) }
                        }
                    }
                    .disabled(center.isBusy(.taskRun(taskID: task.id), on: backend.serverID))
                    .confirmationDialog("Run “\(task.name)”?", isPresented: $askRun, titleVisibility: .visible) {
                        Button("Run Now") { run() }
                    } message: {
                        Text(task.owner.isEmpty
                             ? "The task starts right away on “\(serverName)”."
                             : "The task starts right away on “\(serverName)” as “\(task.owner)”.")
                    }
                    OperationErrorText(operation)
                } footer: {
                    Text("DSM only confirms the start. Pull down to refresh the results below.")
                }
            }
            Section("Last Results") {
                if let runs {
                    if runs.isEmpty {
                        Text("No results saved").foregroundStyle(.secondary)
                    } else {
                        ForEach(runs) { RunRow(run: $0) }
                    }
                } else if let error {
                    Text(error.localizedDescription).foregroundStyle(.secondary)
                } else {
                    ProgressView()
                }
            }
        }
        .navigationTitle(task.name)
        .refreshable { await load() }
        .task { await load() }
        .onChange(of: center.completedCount) { Task { await load() } }
    }

    private func run() {
        let backend = self.backend, task = self.task
        center.enqueue(serverID: backend.serverID, serverName: serverName, kind: .taskRun(taskID: task.id),
                       title: String(localized: "Run \(task.name)")) { _ in
            try await backend.run(task)
        }
    }

    private func load() async {
        do {
            runs = try await backend.runs(ofTask: task)
            error = nil
        } catch {
            let mapped = BackendError(error)
            if mapped != .cancelled { self.error = mapped }
        }
        denied = await backend.deniedActions()
    }
}

private struct RunRow: View {
    let run: ScheduledTaskRun

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 3) {
                if let started = run.started {
                    Text(started, format: .dateTime.weekday().day().month().hour().minute())
                }
                if let started = run.started, let finished = run.finished, finished >= started {
                    Text("Took \(Duration.seconds(finished.timeIntervalSince(started)), format: .units(allowed: [.hours, .minutes, .seconds], width: .abbreviated))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            if run.hasFailed, let code = run.exitCode {
                StatusChip("Exited (\(code))", color: .red)
            } else if run.finished == nil {
                StatusChip("Running", color: .blue)
            } else {
                StatusChip("Done", color: .green)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

#Preview {
    NavigationStack {
        ScheduledTasksView(backend: MockBackend.preview(), serverName: "Home NAS")
    }
    .environment(OperationCenter())
}
