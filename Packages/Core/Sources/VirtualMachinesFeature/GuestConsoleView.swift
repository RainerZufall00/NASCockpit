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
    /// Typed at the prompt, but not started: only the user sees whether the prompt is ready for it.
    private(set) var typedCommand: String?

    let guest: VirtualGuest
    let serverName: String
    @ObservationIgnored let terminal = ConsoleTerminal()
    @ObservationIgnored private let backend: any ServerBackend
    @ObservationIgnored private var command: String?
    @ObservationIgnored private var takesSnapshot: Bool
    @ObservationIgnored private var session: (any ConsoleSession)?

    /// `command`: typed in once the console is open. `takesSnapshot`: before that.
    init(backend: any ServerBackend, guest: VirtualGuest, serverName: String, command: String? = nil, takesSnapshot: Bool = false) {
        self.backend = backend
        self.guest = guest
        self.serverName = serverName
        self.command = command
        self.takesSnapshot = takesSnapshot
        terminal.onInput = { [weak self] data in
            self?.session?.send(data)
            // Return, Ctrl-C and Ctrl-U: the typed command runs or is gone.
            if data.contains(where: { [13, 3, 21].contains($0) }) { self?.typedCommand = nil }
        }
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
            if command == nil { terminal.showKeyboard() }
            let typing = Task { await self.type(into: session) }
            for await data in session.output { terminal.feed(data) }
            typing.cancel()
            session.close()
            // SwiftUI may have built the page again, and with it a new connection.
            guard self.session === session else { return }
            self.session = nil
            typedCommand = nil
            if !Task.isCancelled { phase = .ended }
        } catch {
            let mapped = BackendError(error)
            if mapped != .cancelled { phase = .failed(mapped.localizedDescription) }
        }
    }

    func reconnect() { attempt += 1 }

    func runTypedCommand() {
        session?.send(Data([13]))
        typedCommand = nil
    }

    /// iOS cuts the connection a few seconds after the app left the screen. Closing it at once leaves no half-open
    /// session, and no keyboard that types into it from behind the lock screen.
    func enterBackground() {
        terminal.hideKeyboard()
        session?.close()
    }

    private func type(into session: any ConsoleSession) async {
        // First the prompt draws itself again.
        guard let command, (try? await Task.sleep(for: .milliseconds(700))) != nil else { return }
        self.command = nil
        session.send(Data(command.utf8))
        typedCommand = command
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
            if let command = model.typedCommand {
                bar {
                    Text("“\(command)” is typed in. Start it when the prompt is ready.")
                    Spacer()
                    Button("Run") { model.runTypedCommand() }.buttonStyle(.borderedProminent)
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

/// "Console" and, for containers of the Helper-Scripts, "Update…". Rows of a list.
struct ConsoleButtons: View {
    let guest: VirtualGuest
    let canTakeSnapshot: Bool
    let open: (_ command: String?, _ takesSnapshot: Bool) -> Void

    @State private var asksAboutUpdate = false

    var body: some View {
        Button { open(nil, false) } label: { Label("Console", systemImage: "terminal.fill") }
        if guest.isHelperScript {
            let command = VirtualGuest.helperScriptUpdateCommand
            Button { asksAboutUpdate = true } label: { Label("Update…", systemImage: "arrow.down.circle") }
                .confirmationDialog("Update “\(guest.name)”?", isPresented: $asksAboutUpdate, titleVisibility: .visible) {
                    if canTakeSnapshot {
                        Button("Take Snapshot First") { open(command, true) }
                        Button("Without Snapshot") { open(command, false) }
                    } else {
                        Button("Open Console") { open(command, false) }
                    }
                } message: {
                    Text("The console opens with the command “\(command)” of the Helper-Scripts typed in; you start it yourself. It downloads the current script from the internet and runs it as root in the container.")
                }
        }
    }
}
