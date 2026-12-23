import SwiftUI
import Domain

/// "Restart needed": a newer kernel is installed than the one that is running. Used on the dashboard and in Updates.
public struct RestartHint: View {
    let restart: PendingRestart
    let backend: any ServerBackend
    let serverName: String
    let onIgnore: () -> Void

    @State private var asksRestart = false
    @State private var asksIgnore = false
    @State private var canRestart = true
    @Environment(OperationCenter.self) private var center

    public init(_ restart: PendingRestart, backend: any ServerBackend, serverName: String, onIgnore: @escaping () -> Void) {
        self.restart = restart
        self.backend = backend
        self.serverName = serverName
        self.onIgnore = onIgnore
    }

    public var body: some View {
        let operation = center.visible(.power(.restart), on: backend.serverID)
        let busy = center.isBusy(.power(.restart), on: backend.serverID) || center.isBusy(.power(.shutDown), on: backend.serverID)
        HStack(alignment: .top, spacing: 12) {
            IconBadge("arrow.clockwise", color: .orange, size: 34)
            VStack(alignment: .leading, spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Restart needed").font(.body.weight(.medium))
                    Text("Kernel \(restart.installed) is installed, but \(restart.running) is still running.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    OperationErrorText(operation)
                }
                HStack {
                    if canRestart {
                        Button("Restart…") { asksRestart = true }
                            .tint(.orange)
                            // Anchored to the button, so iPad shows the popover next to it.
                            .confirmationDialog("Restart “\(serverName)”?", isPresented: $asksRestart, titleVisibility: .visible) {
                                Button("Restart", role: .destructive) { run() }
                            } message: {
                                Text("“\(serverName)” restarts and is unavailable for a few minutes. Its virtual machines and containers are shut down; only those set to start at boot come back on their own. The app reconnects automatically.")
                            }
                    }
                    Button("Ignore…") { asksIgnore = true }
                        .tint(.secondary)
                        .confirmationDialog("Ignore this kernel?", isPresented: $asksIgnore, titleVisibility: .visible) {
                            Button("Ignore Until the Next Kernel") {
                                IgnoredKernel.ignore(restart, on: backend.serverID)
                                onIgnore()
                            }
                        } message: {
                            Text("Useful when the host is pinned to an older kernel. The hint comes back when a kernel other than \(restart.installed) is installed.")
                        }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(busy)
            }
            Spacer(minLength: 0)
            if let operation { OperationStatusView(operation) }
        }
        .task(id: center.completedCount) { canRestart = await !backend.deniedActions().contains(.power) }
    }

    /// Like the button in the Control Panel: always Face ID, never retried.
    private func run() {
        let backend = self.backend, name = serverName
        Task {
            guard await center.authorize(String(localized: "Restart “\(name)”")) else { return }
            center.enqueue(serverID: backend.serverID, serverName: name, kind: .power(.restart), title: String(localized: "Restart")) { progress in
                try await backend.perform(.restart, progress: progress)
            }
        }
    }
}
