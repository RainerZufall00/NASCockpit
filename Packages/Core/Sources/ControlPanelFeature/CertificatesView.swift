import SwiftUI
import Domain
import DesignSystem
import DemoBackend

extension CertificateItem {
    var expiryColor: Color {
        if isExpired() { return .red }
        return expiresSoon() ? .orange : .green
    }
}

/// Certificates installed on the NAS, soonest to expire first. Read-only.
struct CertificatesView: View {
    let backend: any ServerBackend

    @State private var certificates: [CertificateItem] = []
    @State private var error: BackendError?
    @State private var isLoading = false

    var body: some View {
        List {
            ForEach(certificates) { certificate in
                Section {
                    HStack(spacing: 12) {
                        IconBadge("checkmark.seal.fill", color: certificate.expiryColor, size: 34)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(verbatim: certificate.name).font(.body.weight(.medium))
                            if let issuer = certificate.issuer {
                                Text(verbatim: issuer).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Spacer(minLength: 0)
                        if certificate.isDefault { StatusChip("Default", color: .blue) }
                    }
                    if let validUntil = certificate.validUntil {
                        LabeledContent(certificate.isExpired() ? "Expired" : "Valid Until") {
                            VStack(alignment: .trailing) {
                                Text(validUntil, format: .dateTime.day().month().year())
                                Text(validUntil, format: .relative(presentation: .numeric))
                                    .font(.caption)
                            }
                            .foregroundStyle(certificate.expiresSoon() ? certificate.expiryColor : .secondary)
                        }
                    }
                    if !certificate.alternativeNames.isEmpty {
                        LabeledContent("Valid For", value: certificate.alternativeNames.formatted(.list(type: .and)))
                    }
                    if certificate.services.isEmpty {
                        LabeledContent("Used By") { Text("Nothing") }
                    } else {
                        LabeledContent("Used By", value: certificate.services.formatted(.list(type: .and)))
                    }
                }
            }
            if !certificates.isEmpty {
                Section {} footer: {
                    Text("DSM renews certificates from Let's Encrypt on its own. If one is about to expire, the renewal has probably failed: check port 80 and your domain in DSM.")
                }
            }
        }
        .overlay {
            if certificates.isEmpty {
                if let error {
                    ContentUnavailableView("Certificates unavailable", systemImage: "checkmark.seal", description: Text(error.localizedDescription))
                } else if isLoading {
                    ProgressView()
                } else {
                    ContentUnavailableView("No certificates", systemImage: "checkmark.seal")
                }
            }
        }
        .navigationTitle("Certificates")
        .refreshable { await load() }
        .task { await load() }
    }

    private func load() async {
        isLoading = true
        defer { isLoading = false }
        do {
            certificates = try await backend.certificates()
            error = nil
        } catch {
            let mapped = BackendError(error)
            if mapped != .cancelled { self.error = mapped }
        }
    }
}

#Preview {
    NavigationStack {
        CertificatesView(backend: MockBackend.preview())
    }
}
