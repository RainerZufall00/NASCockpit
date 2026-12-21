import SwiftUI
import Domain
import DesignSystem
import DemoBackend

/// Container networks, read-only.
struct NetworksView: View {
    let backend: any ServerBackend

    @State private var networks: [ContainerNetwork] = []
    @State private var error: BackendError?
    @State private var isLoading = false

    var body: some View {
        List(networks) { network in
            Section {
                if let subnet = network.subnet { LabeledContent("Subnet", value: subnet) }
                if let gateway = network.gateway { LabeledContent("Gateway", value: gateway) }
                if network.containerNames.isEmpty {
                    Text("No containers").foregroundStyle(.secondary)
                } else {
                    LabeledContent("Containers", value: network.containerNames.formatted(.list(type: .and)))
                }
            } header: {
                HStack {
                    Text(verbatim: network.name)
                    Spacer()
                    if let driver = network.driver { Text(verbatim: driver) }
                }
                .textCase(nil)
            }
        }
        .overlay {
            if networks.isEmpty {
                if let error {
                    ContentUnavailableView("Networks unavailable", systemImage: "network", description: Text(error.localizedDescription))
                } else if isLoading {
                    ProgressView()
                } else {
                    ContentUnavailableView("No networks", systemImage: "network")
                }
            }
        }
        .navigationTitle("Networks")
        .refreshable { await load() }
        .task { await load() }
    }

    private func load() async {
        isLoading = true
        defer { isLoading = false }
        do {
            networks = try await backend.containerNetworks()
            error = nil
        } catch {
            let mapped = BackendError(error)
            if mapped != .cancelled { self.error = mapped }
        }
    }
}

#Preview {
    NavigationStack {
        NetworksView(backend: MockBackend.preview())
    }
}
