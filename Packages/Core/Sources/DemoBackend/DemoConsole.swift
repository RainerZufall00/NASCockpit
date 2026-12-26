import Foundation
import Synchronization
import Domain

/// A tiny pretend shell, so the console can be tried without a server.
final class DemoConsole: ConsoleSession {
    let output: AsyncStream<Data>
    private let continuation: AsyncStream<Data>.Continuation
    private let line = Mutex("")
    private let name: String

    init(name: String) {
        self.name = name
        (output, continuation) = AsyncStream.makeStream(of: Data.self)
        write("Demo console of \(name). Type “help” to see what it knows.\r\n\r\n\(prompt)")
    }

    private var prompt: String { "\u{1b}[1;32mroot@\(name)\u{1b}[0m:~# " }

    private func write(_ text: String) { continuation.yield(Data(text.utf8)) }

    func send(_ data: Data) {
        for character in String(decoding: data, as: UTF8.self) {
            switch character {
            case "\r", "\n", "\r\n":
                let command = line.withLock { line in
                    defer { line = "" }
                    return line.trimmingCharacters(in: .whitespaces)
                }
                write("\r\n\(answer(command))\(prompt)")
            case "\u{7f}", "\u{8}":
                if line.withLock({ $0.popLast() }) != nil { write("\u{8} \u{8}") }
            case "\u{3}":
                line.withLock { $0 = "" }
                write("^C\r\n\(prompt)")
            case " "..."~":
                line.withLock { $0.append(character) }
                write(String(character))
            default:
                break
            }
        }
    }

    private func answer(_ command: String) -> String {
        switch command {
        case "": ""
        case "help": "Demo commands: update, apt update, hostname, clear\r\n"
        case "hostname": "\(name)\r\n"
        case "clear": "\u{1b}[2J\u{1b}[H"
        case let apt where apt.hasPrefix("apt "): "All packages are up to date.\r\n"
        case GuestUpdateMethod.helperScript.command:
            "\u{1b}[32m ✔\u{1b}[0m Checked for a new version of \(name)\r\n\u{1b}[32m ✔\u{1b}[0m Already up to date\r\n"
        default: "bash: \(command.prefix { $0 != " " }): command not found\r\n"
        }
    }

    func resize(columns: Int, rows: Int) {}

    func close() { continuation.finish() }
}
