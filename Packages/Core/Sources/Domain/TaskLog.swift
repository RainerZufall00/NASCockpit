import Foundation

/// A part of what one task (backup, verification, prune …) wrote while it ran.
public struct TaskLogPage: Sendable, Hashable {
    public struct Line: Identifiable, Sendable, Hashable {
        /// Line number, from 1.
        public var id: Int
        public var date: Date?
        public var text: String

        public init(id: Int, date: Date?, text: String) {
            self.id = id
            self.date = date
            self.text = text
        }

        /// "2026-12-24T02:00:00+01:00: starting …": the server puts the time in front of the text.
        public init(id: Int, raw: String) {
            if let separator = raw.range(of: ": "), let date = try? Date(String(raw[..<separator.lowerBound]), strategy: .iso8601) {
                self.init(id: id, date: date, text: String(raw[separator.upperBound...]))
            } else {
                self.init(id: id, date: nil, text: raw)
            }
        }

        /// A guess from the words, to make problems stand out. The server does not mark lines.
        public var level: LogLevel {
            if text.hasPrefix("TASK WARNINGS") { return .warning }
            let words = text.lowercased().replacingOccurrences(of: "(0 errors)", with: "")
            if words.contains("error") || words.contains("failed") { return .error }
            return words.contains("warn") ? .warning : .info
        }
    }

    public var lines: [Line]
    /// Lines in the whole log so far.
    public var total: Int
    public var isRunning: Bool

    public init(lines: [Line], total: Int, isRunning: Bool) {
        self.lines = lines
        self.total = total
        self.isRunning = isRunning
    }
}
