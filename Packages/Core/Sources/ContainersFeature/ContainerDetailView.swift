import SwiftUI
import Domain
import DesignSystem
import DemoBackend

/// How one container is set up: ports, folders, networks and variables. Read-only.
struct ContainerDetailView: View {
    let backend: any ServerBackend
    let container: ContainerItem

    @State private var details: ContainerDetails?
    @State private var error: BackendError?
    /// Variables whose value the user chose to see.
    @State private var revealed: Set<String> = []

    var body: some View {
        List {
            Section {
                LabeledContent("Status") { ContainerStatusChip(item: container) }
                if let health = details?.health {
                    LabeledContent("Health Check") {
                        Text(health.capitalized).foregroundStyle(health == "unhealthy" ? .red : .secondary)
                    }
                }
                if let image = container.image { LabeledContent("Image", value: image) }
                if let project = container.projectName { LabeledContent("Project", value: project) }
                if let policy = details?.restartPolicy { LabeledContent("Restart Policy", value: policy) }
                if let count = details?.restartCount, count > 0 { LabeledContent("Automatic Restarts", value: count.formatted()) }
                if let created = details?.created {
                    LabeledContent("Created") { Text(created, format: .dateTime.day().month().year()) }
                }
            }
            Section {
                NavigationLink {
                    ContainerLogsView(backend: backend, container: container)
                } label: {
                    Label("Log", systemImage: "text.alignleft")
                }
            }
            if let details {
                sections(details)
            } else if let error {
                Section { Text(error.localizedDescription).foregroundStyle(.secondary) }
            } else {
                Section { ProgressView().frame(maxWidth: .infinity) }
            }
        }
        .navigationTitle(container.name)
        .refreshable { await load() }
        .task { await load() }
    }

    @ViewBuilder
    private func sections(_ details: ContainerDetails) -> some View {
        if !details.ports.isEmpty {
            Section("Ports") {
                ForEach(details.ports) { port in
                    LabeledContent {
                        Text(verbatim: port.container)
                    } label: {
                        if let host = port.host { Text(verbatim: host) } else { Text("Not published").foregroundStyle(.secondary) }
                    }
                    .monospacedDigit()
                }
            }
        }
        if !details.mounts.isEmpty {
            Section("Folders") {
                ForEach(details.mounts) { mount in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text(verbatim: mount.destination).font(.callout.monospaced())
                            Spacer(minLength: 8)
                            if mount.isReadOnly { Chip(title: "Read-only", color: .secondary) }
                        }
                        Text(verbatim: mount.source).font(.caption.monospaced()).foregroundStyle(.secondary)
                    }
                    .textSelection(.enabled)
                }
            }
        }
        if !details.networks.isEmpty {
            Section("Networks") {
                ForEach(details.networks) { network in
                    LabeledContent(network.name, value: network.address ?? "–")
                }
            }
        }
        if !details.environment.isEmpty {
            Section {
                ForEach(details.environment) { variable in
                    let isShown = revealed.contains(variable.name)
                    Button {
                        revealed.formSymmetricDifference([variable.name])
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(verbatim: variable.name).font(.callout.monospaced())
                            Text(verbatim: isShown ? variable.value : "••••••")
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                                .privacySensitive()
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(verbatim: variable.name))
                    .accessibilityValue(isShown ? Text(verbatim: variable.value) : Text("Hidden"))
                    .accessibilityHint(isShown ? Text("Hides the value") : Text("Shows the value"))
                }
            } header: {
                Text("Environment")
            } footer: {
                Text("Values can contain passwords. Tap a variable to show its value.")
            }
        }
    }

    private func load() async {
        do {
            details = try await backend.containerDetails(container.name)
            error = nil
        } catch {
            let mapped = BackendError(error)
            if mapped != .cancelled { self.error = mapped }
        }
    }
}

#Preview {
    NavigationStack {
        ContainerDetailView(backend: MockBackend.preview(), container: DemoData.servers[0].containers[0])
    }
}
