import Foundation
import Synchronization
import Domain
import Networking

/// The console of a container, as the web interface opens it: `termproxy` on the host, reached through a WebSocket.
/// To the host go "0:<bytes>:<data>", "1:<columns>:<rows>:" and "2" (keep-alive); plain terminal output comes back.
/// Proxmox runs the console in `dtach`, so it survives a lost connection, and every client sees the same session.
final class PVEConsole: ConsoleSession {
    let output: AsyncStream<Data>

    private let outputContinuation: AsyncStream<Data>.Continuation
    private let frames: AsyncStream<Data>.Continuation
    private let socket: any WebSocketConnection
    private let size: Mutex<(columns: Int, rows: Int)>
    private let tasks = Mutex<[Task<Void, Never>]>([])

    /// Signs in with the ticket from `termproxy`, which is only valid for a few seconds.
    static func open(
        _ socket: any WebSocketConnection, user: String, ticket: String, columns: Int, rows: Int, timeout: Duration = .seconds(15)
    ) async throws -> PVEConsole {
        do {
            let greeting = try await withThrowingTaskGroup(of: Data.self) { group in
                group.addTask {
                    try await socket.send(Data("\(user):\(ticket)\n".utf8))
                    var answer = Data()
                    while answer.count < 2 { answer += try await socket.receive() }
                    return answer
                }
                group.addTask {
                    try await Task.sleep(for: timeout)
                    throw TransportError.timeout
                }
                defer { group.cancelAll() }
                do {
                    return try await group.next() ?? Data()
                } catch {
                    // Ends a `receive` that is still waiting; the group waits for it.
                    socket.close()
                    throw error
                }
            }
            guard greeting.starts(with: Data("OK".utf8)) else {
                socket.close()
                throw refused
            }
            return PVEConsole(socket, firstOutput: Data(greeting.dropFirst(2)), columns: columns, rows: rows)
        } catch let error as TransportError {
            switch error {
            // The host closes the connection without a reason when it does not accept the ticket.
            case .unreachable, .httpStatus, .invalidResponse: throw refused
            default: throw PVEError.transport(error)
            }
        }
    }

    private static var refused: PVEError {
        .taskFailed(String(localized: "Proxmox closed the console before it started. With an API token this needs an up-to-date Proxmox VE 9. Signing in with user name and password also works with older versions."))
    }

    private init(_ socket: any WebSocketConnection, firstOutput: Data, columns: Int, rows: Int) {
        self.socket = socket
        size = Mutex((columns, rows))
        (output, outputContinuation) = AsyncStream.makeStream(of: Data.self)
        let (queue, frames) = AsyncStream.makeStream(of: Data.self)
        self.frames = frames
        if !firstOutput.isEmpty { outputContinuation.yield(firstOutput) }

        let output = outputContinuation
        let sender = Task {
            for await frame in queue {
                do { try await socket.send(frame) } catch { break }
            }
            output.finish()
        }
        let receiver = Task {
            while !Task.isCancelled, let data = try? await socket.receive() { output.yield(data) }
            output.finish()
        }
        let keepAlive = Task {
            while (try? await Task.sleep(for: .seconds(30))) != nil { frames.yield(Data("2".utf8)) }
        }
        // A running program or prompt only draws itself again when the size changes. Without this, the screen of a
        // session that was open before stays black until the first key.
        frames.yield(Self.resizeFrame(columns, max(1, rows - 1)))
        let redraw = Task { [weak self] in
            guard (try? await Task.sleep(for: .milliseconds(250))) != nil, let self else { return }
            let size = self.size.withLock { $0 }
            frames.yield(Self.resizeFrame(size.columns, size.rows))
        }
        tasks.withLock { $0 = [sender, receiver, keepAlive, redraw] }
    }

    deinit { close() }

    func send(_ data: Data) {
        // The host reads at most 128 KB at once.
        var rest = data[...]
        while !rest.isEmpty {
            let part = rest.prefix(16 * 1024)
            frames.yield(Data("0:\(part.count):".utf8) + part)
            rest = rest.dropFirst(part.count)
        }
    }

    func resize(columns: Int, rows: Int) {
        guard columns > 0, rows > 0 else { return }
        size.withLock { $0 = (columns, rows) }
        frames.yield(Self.resizeFrame(columns, rows))
    }

    func close() {
        frames.finish()
        outputContinuation.finish()
        tasks.withLock { tasks in
            tasks.forEach { $0.cancel() }
            tasks = []
        }
        socket.close()
    }

    private static func resizeFrame(_ columns: Int, _ rows: Int) -> Data { Data("1:\(columns):\(rows):".utf8) }
}
