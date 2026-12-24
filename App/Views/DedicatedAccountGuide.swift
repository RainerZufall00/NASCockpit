import SwiftUI
import Domain

/// Shown after signing in to Proxmox as root: how to create an account with an API token for this app. Every step
/// links to its page in the web interface; the last one leads back to the sign-in form.
struct DedicatedAccountGuide: View {
    let kind: BackendKind
    let address: ServerAddress?
    let signInWithToken: () -> Void

    private var isBackupServer: Bool { kind == .proxmoxBackup }

    /// "nascockpit@pbs!app": the names used in the steps, prefilled in the form afterwards.
    static func suggestedTokenID(_ kind: BackendKind) -> String { "\(suggestedUser(kind))!app" }
    private static func suggestedUser(_ kind: BackendKind) -> String { kind == .proxmoxBackup ? "nascockpit@pbs" : "nascockpit@pve" }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("You signed in as root@pam. A dedicated user with an API token is safer: root stays out of the Keychain of this device, and you can revoke the token at any time.")

            step(1, "Create a user", page: .users) {
                isBackupServer
                    ? Text("Tap Add: user name “nascockpit”, realm “Proxmox Backup authentication server”, a long password.")
                    : Text("Tap Add: user name “nascockpit”, realm “Proxmox VE authentication server”, a long password.")
            }
            step(2, "Create an API token", page: .apiTokens) {
                isBackupServer
                    ? Text("Tap Add: user “nascockpit@pbs”, token name “app”. Copy the secret, it is shown only once.")
                    : Text("Tap Add: user “nascockpit@pve”, token ID “app”, turn off “Privilege Separation”. Copy the secret, it is shown only once.")
            }
            step(3, isBackupServer ? "Give both of them a role" : "Give the user a role", page: .permissions) {
                isBackupServer
                    ? Text("Tap Add → User Permission, then Add → API Token Permission. Both get the path “/” and the role Admin, or Audit if the app should only show things.")
                    : Text("Tap Add → User Permission: path “/”, your new user and the role Administrator, or PVEAuditor if the app should only show things.")
            }
            step(4, "Sign in with the token", page: nil) {
                Text("Come back here and paste the secret. The root password is not saved.")
            }
            Button("Sign In with an API Token", systemImage: "key.fill", action: signInWithToken)
                .buttonStyle(.bordered)
                .padding(.leading, 34)

            Text("The links open the web interface in your browser; sign in there as root. The browser may warn about the certificate, because it does not know that you trust it in this app.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private func step(_ number: Int, _ title: LocalizedStringKey, page: ProxmoxWebPage?, @ViewBuilder text: () -> some View) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: "\(number).circle.fill")
                .font(.title3)
                .foregroundStyle(.orange)
                .frame(width: 24)
                .accessibilityLabel(Text("Step \(number)"))
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.subheadline.weight(.semibold))
                text()
                if let page { ProxmoxPageLink(page: page, kind: kind, address: address) }
            }
        }
    }
}

/// "Access Control → User Management": opens the page in the browser, and says where it is in case the link misses it.
struct ProxmoxPageLink: View {
    let page: ProxmoxWebPage
    let kind: BackendKind
    let address: ServerAddress?

    var body: some View {
        if let url = address.flatMap({ page.url(for: kind, at: $0) }) {
            Link(destination: url) {
                Label { Text(verbatim: path) } icon: { Image(systemName: "arrow.up.forward.square") }
            }
        } else {
            Text(verbatim: path).foregroundStyle(.secondary)
        }
    }

    /// The names in the English web interface.
    private var path: String {
        if kind == .proxmoxBackup {
            switch page {
            case .users: "Access Control → User Management"
            case .apiTokens: "Access Control → API Token"
            case .permissions: "Access Control → Permissions"
            case .twoFactor: "Access Control → Two Factor Authentication"
            }
        } else {
            switch page {
            case .users: "Datacenter → Permissions → Users"
            case .apiTokens: "Datacenter → Permissions → API Tokens"
            case .permissions: "Datacenter → Permissions"
            case .twoFactor: "Datacenter → Permissions → Two Factor"
            }
        }
    }
}

#Preview {
    ScrollView {
        DedicatedAccountGuide(kind: .proxmoxBackup, address: ServerAddress(host: "pbs.home.example", port: 8007)) {}
            .font(.subheadline)
            .padding()
    }
}
