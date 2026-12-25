import SwiftUI
import Domain
import DesignSystem
import DemoBackend

/// Everything one task wrote while it ran. Opens at the end, where the result is, and follows a running task.
public struct TaskLogView: View {
    let backend: any ServerBackend
    let serverName: String
    let taskID: String
    let title: String

    @State private var lines: [TaskLogPage.Line] = []
    @State private var total = 0
    @State private var isRunning = false
    @State private var isLoading = false
    @State private var hasLoaded = false
    @State private var error: BackendError?
    @State private var asksToStop = false
    @State private var isStopping = false
    @State private var stopError: BackendError?

    private let pageSize = 500

    public init(backend: any ServerBackend, serverName: String, taskID: String, title: String) {
        self.backend = backend
        self.serverName = serverName
        self.taskID = taskID
        self.title = title
    }

    private var first: Int { lines.first?.id ?? 1 }

    public var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 6) {
                if first > 1 {
                    Button("Load Earlier Lines") { Task { await loadEarlier() } }
                        .buttonStyle(.bordered)
                        .disabled(isLoading)
                        .frame(maxWidth: .infinity)
                }
                ForEach(lines) { TaskLogRow(line: $0) }
                if let error, !lines.isEmpty {
                    Text(error.localizedDescription).font(.footnote).foregroundStyle(.red)
                }
                if isRunning {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text(isStopping ? "Stopping…" : "Still running").foregroundStyle(.secondary)
                        Spacer()
                        stopButton
                    }
                    .font(.footnote)
                    if let stopError {
                        Text(stopError.localizedDescription).font(.footnote).foregroundStyle(.red)
                    }
                }
            }
            .padding()
            .textSelection(.enabled)
        }
        .defaultScrollAnchor(.bottom)
        .overlay {
            if lines.isEmpty {
                if let error {
                    ContentUnavailableView("Log unavailable", systemImage: "list.bullet.rectangle", description: Text(error.localizedDescription))
                } else if hasLoaded {
                    ContentUnavailableView("The log is empty", systemImage: "list.bullet.rectangle")
                } else {
                    ProgressView()
                }
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                ShareLink(item: exportText, subject: Text(title)) {
                    Label("Export", systemImage: "square.and.arrow.up")
                }
                .disabled(lines.isEmpty)
            }
        }
        .refreshable { await loadNew() }
        .task { await follow() }
    }

    private var stopButton: some View {
        Button("Stop Task…", role: .destructive) { asksToStop = true }
            .buttonStyle(.bordered)
            .disabled(isStopping)
            .confirmationDialog("Stop this task?", isPresented: $asksToStop, titleVisibility: .visible) {
                Button("Stop Task", role: .destructive) { Task { await stop() } }
            } message: {
                Text("“\(serverName)” aborts “\(title)” right away. What it has done so far may be incomplete.")
            }
    }

    /// The log shows when the task has really ended.
    private func stop() async {
        isStopping = true
        stopError = nil
        do {
            try await backend.stopTask(taskID)
        } catch {
            stopError = BackendError(error)
            isStopping = false
        }
    }

    /// The loaded lines; says so when earlier ones are missing.
    private var exportText: String {
        let text = lines.map { line in (line.date.map { $0.formatted(.iso8601) + "  " } ?? "") + line.text }.joined(separator: "\n")
        return first > 1 ? String(localized: "Lines \(first) to \(first + lines.count - 1) of \(total)") + "\n" + text : text
    }

    /// Loads the end of the log, then whatever a running task adds.
    private func follow() async {
        await loadNew()
        while !Task.isCancelled, error == nil {
            let isBehind = (lines.last?.id ?? 0) < total
            guard isRunning || isBehind else { return }
            if !isBehind { try? await Task.sleep(for: .seconds(3)) }
            guard !Task.isCancelled else { return }
            let count = lines.count
            await loadNew()
            // A finished task that announces more lines than it sends must not keep the loop busy.
            if !isRunning, lines.count == count { return }
        }
    }

    private func loadNew() async {
        do {
            let page = try await backend.taskLog(taskID, from: lines.last.map { $0.id + 1 }, limit: pageSize)
            let last = lines.last?.id ?? 0
            lines += page.lines.filter { $0.id > last }
            total = page.total
            isRunning = page.isRunning
            error = nil
        } catch {
            show(error)
        }
        hasLoaded = true
    }

    private func loadEarlier() async {
        isLoading = true
        defer { isLoading = false }
        let end = first
        let start = max(1, end - pageSize)
        do {
            let page = try await backend.taskLog(taskID, from: start, limit: end - start)
            lines = page.lines.filter { $0.id < end } + lines
        } catch {
            show(error)
        }
    }

    private func show(_ failure: any Error) {
        let mapped = BackendError(failure)
        if mapped != .cancelled { error = mapped }
    }
}

struct TaskLogRow: View {
    let line: TaskLogPage.Line

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            if let date = line.date {
                Text(date, format: .dateTime.day().month().hour().minute().second())
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Text(line.text)
                .font(.footnote.monospaced())
                .foregroundStyle(color)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private var color: Color {
        switch line.level {
        case .info: .primary
        case .warning: .orange
        case .error: .red
        }
    }
}

#Preview {
    NavigationStack {
        TaskLogView(backend: MockBackend.preview(DemoData.backupServerID), serverName: "Backup Server", taskID: "demo/verify:v-1", title: "Verification · main")
    }
}
