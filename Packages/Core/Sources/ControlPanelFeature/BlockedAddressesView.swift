import SwiftUI
import Domain
import DesignSystem
import DemoBackend

/// Addresses DSM's Auto Block has locked out after failed sign-ins.
struct BlockedAddressesView: View {
    let backend: any ServerBackend
    let serverName: String

    @State private var addresses: [BlockedAddress] = []
    @State private var denied: Set<WriteAction> = []
    @State private var error: BackendError?
    @State private var isLoading = false
    @State private var searchText = ""
    @State private var pending: BlockedAddress?
    @State private var unblocking: String?
    @State private var failure: String?

    private var filtered: [BlockedAddress] {
        let query = searchText.trimmingCharacters(in: .whitespaces)
        return query.isEmpty ? addresses : addresses.filter { $0.address.localizedCaseInsensitiveContains(query) }
    }

    var body: some View {
        List {
            if !filtered.isEmpty {
                Section {
                    ForEach(filtered) { row($0) }
                } footer: {
                    Text("DSM blocks an address after several failed sign-ins. Unblock only addresses you know.")
                }
            }
        }
        .overlay {
            if addresses.isEmpty {
                if let error {
                    ContentUnavailableView("Block list unavailable", systemImage: "hand.raised", description: Text(error.localizedDescription))
                } else if isLoading {
                    ProgressView()
                } else {
                    ContentUnavailableView("Nothing blocked", systemImage: "hand.raised", description: Text("Auto Block has not locked out any address."))
                }
            } else if filtered.isEmpty {
                ContentUnavailableView.search(text: searchText)
            }
        }
        .searchable(text: $searchText, prompt: Text("Search addresses"))
        .navigationTitle("Blocked Addresses")
        .alert("Change failed", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(failure ?? "")
        }
        .refreshable { await load() }
        .task { await load() }
    }

    private func row(_ item: BlockedAddress) -> some View {
        HStack(spacing: 12) {
            IconBadge("hand.raised.fill", color: .red, size: 34)
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: item.address).font(.body.monospaced())
                Group {
                    if let blockedAt = item.blockedAt {
                        Text("Blocked \(blockedAt, format: .relative(presentation: .named))")
                    }
                    if let expires = item.expires {
                        Text("Until \(expires, format: .dateTime.day().month().year().hour().minute())")
                    } else {
                        Text("Until you unblock it")
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            if unblocking == item.address {
                ProgressView()
            } else if !denied.contains(.unblockAddress) {
                Button("Unblock") { pending = item }
                    .buttonStyle(.bordered)
                    .disabled(unblocking != nil)
            }
        }
        .confirmationDialog(
            "Unblock \(item.address)?",
            isPresented: Binding(get: { pending?.id == item.id }, set: { if !$0 { pending = nil } }),
            titleVisibility: .visible
        ) {
            Button("Unblock") { Task { await unblock(item) } }
        } message: {
            Text("This address can sign in to “\(serverName)” again.")
        }
    }

    private func unblock(_ item: BlockedAddress) async {
        unblocking = item.address
        defer { unblocking = nil }
        do {
            try await backend.unblock(item.address)
        } catch {
            failure = BackendError(error).localizedDescription
        }
        await load()
    }

    private func load() async {
        isLoading = true
        defer { isLoading = false }
        do {
            addresses = try await backend.blockedAddresses()
            error = nil
        } catch {
            let mapped = BackendError(error)
            if mapped != .cancelled { self.error = mapped }
        }
        denied = await backend.deniedActions()
    }
}

#Preview {
    NavigationStack {
        BlockedAddressesView(backend: MockBackend.preview(), serverName: "Home NAS")
    }
}
