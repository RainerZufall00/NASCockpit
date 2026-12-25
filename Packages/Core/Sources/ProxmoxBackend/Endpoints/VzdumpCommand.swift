import Foundation

/// What a vzdump task was asked to do. Proxmox does not say which backup job a task belongs to, but every log names the
/// command: "INFO: starting new backup job: vzdump 100 101 --mode snapshot --storage nas".
struct VzdumpCommand: Sendable, Equatable {
    let vmids: Set<Int>
    let options: [String: String]

    init?(log lines: [String]) {
        // Not always the first line: a task may have to wait for another backup.
        let marker = "starting new backup job: vzdump"
        guard let line = lines.first(where: { $0.contains(marker) }), let range = line.range(of: marker) else { return nil }
        var vmids: Set<Int> = []
        var options: [String: String] = [:]
        var key: String?
        for word in Self.words(line[range.upperBound...]) {
            if let name = key {
                options[name] = word
                key = nil
            } else if word.hasPrefix("--") {
                key = String(word.dropFirst(2))
            } else if let vmid = Int(word) {
                vmids.insert(vmid)
            }
        }
        self.vmids = vmids
        self.options = options
    }

    /// Splits like a shell: values with special characters are quoted.
    static func words(_ text: Substring) -> [String] {
        var words: [String] = []
        var word: String?
        var quote: Character?
        var isEscaped = false
        for character in text {
            if isEscaped {
                word = (word ?? "") + String(character)
                isEscaped = false
            } else if character == "\\", quote != "'" {
                isEscaped = true
            } else if let open = quote {
                if character == open { quote = nil } else { word = (word ?? "") + String(character) }
            } else if character == "'" || character == "\"" {
                quote = character
                word = word ?? ""
            } else if character.isWhitespace {
                if let finished = word { words.append(finished) }
                word = nil
            } else {
                word = (word ?? "") + String(character)
            }
        }
        if let word { words.append(word) }
        return words
    }

    /// The job this command comes from: same guests, same storage. If that fits several, the one whose other settings
    /// fit best, then an active one.
    func job(in jobs: [BackupJobDTO], node: String?) -> BackupJobDTO? {
        jobs.filter { ($0.node == nil || $0.node == node) && covers(sameAs: $0) }
            .max { (similarity(to: $0), $0.enabled ? 1 : 0) < (similarity(to: $1), $1.enabled ? 1 : 0) }
    }

    private func covers(sameAs job: BackupJobDTO) -> Bool {
        options["storage"] == job.storage && (options["all"] == "1") == job.backsUpAll && options["pool"] == job.string("pool")
            && vmids == job.vmids && Self.parts(options["exclude"]) == Self.parts(job.string("exclude"))
    }

    private func similarity(to job: BackupJobDTO) -> Int {
        job.replayParameters.filter { !["vmid", "storage", "all", "pool", "exclude"].contains($0.key) }
            .reduce(0) { $0 + (Self.parts(options[$1.key]) == Self.parts($1.value) ? 1 : -1) }
    }

    /// The order inside a list or a property string such as "keep-daily=7,keep-weekly=4" means nothing.
    private static func parts(_ value: String?) -> Set<Substring> {
        Set((value ?? "").split { $0 == "," || $0 == " " })
    }
}
