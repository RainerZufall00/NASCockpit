import SwiftUI
import UIKit
import Observation
import Domain

// A root shell in a Proxmox container, inside the app.

/// One open console page. Created when the user opens it, after Face ID.
@MainActor
@Observable
final class GuestConsoleModel: Hashable {
    enum Phase: Equatable {
        case snapshot, connecting, connected, ended
        case failed(String)
    }

    private(set) var phase = Phase.connecting
    /// Counts up to connect again.
    private(set) var attempt = 0
    /// Offered until the user runs it. Only they see whether the shell is ready: it may still ask for a login, or show a
    /// program that runs since last time.
    private(set) var command: String?

    let guest: VirtualGuest
    let serverName: String
    @ObservationIgnored let terminal = ConsoleTerminal()
    @ObservationIgnored private let backend: any ServerBackend
    @ObservationIgnored private var takesSnapshot: Bool
    @ObservationIgnored private var session: (any ConsoleSession)?

    /// `command`: offered once the console is open. `takesSnapshot`: before that.
    init(backend: any ServerBackend, guest: VirtualGuest, serverName: String, command: String? = nil, takesSnapshot: Bool = false) {
        self.backend = backend
        self.guest = guest
        self.serverName = serverName
        self.command = command
        self.takesSnapshot = takesSnapshot
        terminal.onInput = { [weak self] data in self?.session?.send(data) }
        terminal.onResize = { [weak self] columns, rows in self?.session?.resize(columns: columns, rows: rows) }
    }

    nonisolated static func == (lhs: GuestConsoleModel, rhs: GuestConsoleModel) -> Bool { lhs === rhs }
    nonisolated func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(self)) }

    static func authorizationReason(_ guest: VirtualGuest, on serverName: String) -> String {
        String(localized: "Open a console in “\(guest.name)” on “\(serverName)”")
    }

    /// Runs until the connection ends or the page is left.
    func run(center: OperationCenter) async {
        if takesSnapshot {
            phase = .snapshot
            let problem = await takeSnapshot(center)
            guard !Task.isCancelled else { return }
            if let problem {
                phase = .failed(problem)
                return
            }
            takesSnapshot = false
        }
        phase = .connecting
        let columns = terminal.columns, rows = terminal.rows
        do {
            let session = try await backend.openConsole(of: guest, columns: columns, rows: rows)
            guard !Task.isCancelled else {
                session.close()
                return
            }
            self.session = session
            // The keyboard may have changed the size in the meantime.
            if columns != terminal.columns || rows != terminal.rows { session.resize(columns: terminal.columns, rows: terminal.rows) }
            phase = .connected
            terminal.showKeyboard()
            for await data in session.output { terminal.feed(data) }
            session.close()
            // SwiftUI may have built the page again, and with it a new connection.
            guard self.session === session else { return }
            self.session = nil
            if !Task.isCancelled { phase = .ended }
        } catch {
            let mapped = BackendError(error)
            if mapped != .cancelled { phase = .failed(mapped.localizedDescription) }
        }
    }

    func reconnect() { attempt += 1 }

    func runCommand() {
        guard let command, let session else { return }
        session.send(Data("\(command)\r".utf8))
        self.command = nil
    }

    /// iOS cuts the connection a few seconds after the app left the screen. Closing it at once leaves no half-open
    /// session, and no keyboard that types into it from behind the lock screen.
    func enterBackground() {
        terminal.hideKeyboard()
        session?.close()
    }

    /// Returns what went wrong.
    private func takeSnapshot(_ center: OperationCenter) async -> String? {
        let backend = backend, guest = guest, name = GuestSnapshotName.suggested()
        let id = center.enqueue(
            serverID: backend.serverID, serverName: serverName,
            kind: .guestSnapshot(.create, guestID: guest.id, name: name), title: String(localized: "Take snapshot “\(name)”")
        ) { progress in
            try await backend.createSnapshot(
                of: guest, name: name, description: String(localized: "Before an update with NAS Cockpit"), includeMemory: false, progress: progress
            )
        }
        while !Task.isCancelled {
            switch center.operations.first(where: { $0.id == id })?.status {
            case .succeeded:
                return nil
            case .failed(let error):
                return String(localized: "No snapshot was taken: \(error.localizedDescription)")
            case .queued, .running:
                try? await Task.sleep(for: .milliseconds(300))
            case nil:
                return String(localized: "It is unknown whether the snapshot was taken. Check “Snapshots”.")
            }
        }
        return nil
    }
}

/// A pushed page on purpose: a full-screen cover would lie above the lock screen of the app.
struct GuestConsoleView: View {
    let model: GuestConsoleModel

    @AppStorage("console.fontSize") private var fontSize = ConsoleTerminal.defaultFontSize
    @Environment(OperationCenter.self) private var center
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            ConsoleTerminalView(terminal: model.terminal)
            statusBar
        }
        .background(.black)
        .navigationTitle(model.guest.name)
        .navigationBarTitleDisplayMode(.inline)
        // Also turns off the swipe back, which would get in the way of selecting text.
        .navigationBarBackButtonHidden()
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button("Done") { dismiss() }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu("Options", systemImage: "textformat.size") {
                    Button("Larger Text", systemImage: "textformat.size.larger") { fontSize += 1 }
                        .disabled(fontSize >= ConsoleTerminal.fontSizes.upperBound)
                    Button("Smaller Text", systemImage: "textformat.size.smaller") { fontSize -= 1 }
                        .disabled(fontSize <= ConsoleTerminal.fontSizes.lowerBound)
                    Divider()
                    Button("Paste", systemImage: "doc.on.clipboard") { model.terminal.paste() }
                        .disabled(model.phase != .connected)
                }
            }
        }
        .task(id: model.attempt) { await model.run(center: center) }
        .onChange(of: fontSize, initial: true) { model.terminal.setFontSize(fontSize) }
        .onChange(of: scenePhase) { if scenePhase == .background { model.enterBackground() } }
        // An update may take longer than the screen stays on.
        .onChange(of: model.phase, initial: true) { UIApplication.shared.isIdleTimerDisabled = model.phase == .connected }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
    }

    @ViewBuilder
    private var statusBar: some View {
        switch model.phase {
        case .snapshot:
            bar { ProgressView(); Text("Taking a snapshot…"); Spacer() }
        case .connecting:
            bar { ProgressView(); Text("Connecting…"); Spacer() }
        case .connected:
            if let command = model.command {
                bar {
                    Text("Run “\(command)” once the shell is ready. If it asks for a login, sign in first.")
                    Spacer()
                    Button("Run") { model.runCommand() }.buttonStyle(.borderedProminent)
                }
            }
        case .ended:
            bar {
                Text("Disconnected. Programs in the container keep running.")
                Spacer()
                reconnectButton("Reconnect")
            }
        case .failed(let message):
            bar {
                Text(message)
                Spacer()
                reconnectButton("Try Again")
            }
        }
    }

    private func bar(@ViewBuilder _ content: () -> some View) -> some View {
        HStack(spacing: 12, content: content)
            .font(.subheadline)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity)
            .background(.bar)
    }

    private func reconnectButton(_ title: LocalizedStringKey) -> some View {
        Button(title) {
            Task {
                guard await center.authorize(GuestConsoleModel.authorizationReason(model.guest, on: model.serverName)) else { return }
                model.reconnect()
            }
        }
        .buttonStyle(.bordered)
    }
}

/// "Console" and, if the app knows how, "Update…". Rows of a list.
struct ConsoleButtons: View {
    let guest: VirtualGuest
    let update: GuestUpdateMethod?
    let canTakeSnapshot: Bool
    let open: (_ command: String?, _ takesSnapshot: Bool) -> Void

    @State private var asksAboutUpdate = false

    var body: some View {
        Button { open(nil, false) } label: { Label("Console", systemImage: "terminal.fill") }
        if let update {
            Button { asksAboutUpdate = true } label: { Label("Update…", systemImage: "arrow.down.circle") }
                .confirmationDialog("Update “\(guest.name)”?", isPresented: $asksAboutUpdate, titleVisibility: .visible) {
                    if canTakeSnapshot {
                        Button("Take Snapshot First") { open(update.command, true) }
                        Button("Without Snapshot") { open(update.command, false) }
                    } else {
                        Button("Open Console") { open(update.command, false) }
                    }
                } message: {
                    switch update {
                    case .helperScript:
                        Text("The console opens and offers the command “\(update.command)” of the Helper-Scripts; you start it yourself. It downloads the current script from the internet and runs it as root in the container.")
                    case .packages:
                        Text("The console opens and offers “\(update.command)”; you start it yourself, signed in as root. It updates the packages of the system, not what was installed in other ways, such as Docker containers.")
                    }
                }
        }
    }
}
