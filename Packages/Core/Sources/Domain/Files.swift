import Foundation

/// An entry in File Station. Paths start with the shared folder, e.g. `/photo/2024`.
public struct FileItem: Identifiable, Sendable, Hashable {
    public var id: String { path }
    public var path: String
    public var name: String
    public var isDirectory: Bool
    public var size: Int64?
    public var modified: Date?

    public init(path: String, name: String, isDirectory: Bool, size: Int64? = nil, modified: Date? = nil) {
        self.path = path
        self.name = name
        self.isDirectory = isDirectory
        self.size = size
        self.modified = modified
    }

    /// Folder that contains this item ("/" for a shared folder).
    public var parentPath: String { FileItem.parent(of: path) }

    public static func parent(of path: String) -> String {
        guard let slash = path.lastIndex(of: "/"), slash != path.startIndex else { return "/" }
        return String(path[..<slash])
    }

    public static func join(_ folder: String, _ name: String) -> String {
        folder == "/" ? "/\(name)" : "\(folder)/\(name)"
    }

    /// Folders first, then by name like Finder.
    public static func sorted(_ items: [FileItem]) -> [FileItem] {
        items.sorted { lhs, rhs in
            if lhs.isDirectory != rhs.isDirectory { return lhs.isDirectory }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }
}

/// What "Properties" shows beyond the list. The file system or the account may not provide everything.
public struct FileDetails: Sendable, Hashable {
    public var size: Int64?
    /// Where the item is on the NAS itself: "/volume1/photo/2025".
    public var realPath: String?
    public var owner: String?
    public var group: String?
    public var created: Date?
    public var modified: Date?
    public var accessed: Date?
    /// An access control list decides, so the Unix permissions say nothing.
    public var usesACL: Bool
    /// Unix permissions, written the usual way: 755.
    public var posixMode: Int?
    /// What the signed-in account may do.
    public var access: [FileAccess]?

    public init(size: Int64? = nil, realPath: String? = nil, owner: String? = nil, group: String? = nil, created: Date? = nil,
                modified: Date? = nil, accessed: Date? = nil, usesACL: Bool = false, posixMode: Int? = nil, access: [FileAccess]? = nil) {
        self.size = size
        self.realPath = realPath
        self.owner = owner
        self.group = group
        self.created = created
        self.modified = modified
        self.accessed = accessed
        self.usesACL = usesACL
        self.posixMode = posixMode
        self.access = access
    }

    /// 755 → "rwxr-xr-x". `nil` for anything that is not three octal digits.
    public static func symbolic(mode: Int) -> String? {
        guard (0...777).contains(mode) else { return nil }
        let digits = [mode / 100, mode / 10 % 10, mode % 10]
        guard digits.allSatisfy({ $0 < 8 }) else { return nil }
        return digits.map { ($0 & 4 != 0 ? "r" : "-") + ($0 & 2 != 0 ? "w" : "-") + ($0 & 1 != 0 ? "x" : "-") }.joined()
    }
}

public enum FileAccess: Sendable, Hashable, CaseIterable {
    case read, write, append, delete, execute
}

/// Everything below a folder. While the NAS is counting, the part it has seen so far.
public struct FolderSize: Sendable, Hashable {
    public var bytes: Int64
    public var files: Int
    public var folders: Int

    public init(bytes: Int64, files: Int, folders: Int) {
        self.bytes = bytes
        self.files = files
        self.folders = folders
    }
}

/// Matches of a search through a folder and everything below it.
public struct FileSearchResult: Sendable, Hashable {
    public var items: [FileItem]
    /// The NAS found more than the app loads.
    public var isTruncated: Bool

    public init(items: [FileItem], isTruncated: Bool = false) {
        self.items = items
        self.isTruncated = isTruncated
    }
}

public enum TransferMode: String, Sendable, Hashable {
    case copy, move
}

public enum FileValidation {
    /// A folder cannot be copied or moved into itself or one of its subfolders, or onto its own parent (move).
    public static func canTransfer(_ item: FileItem, to destination: String, mode: TransferMode) -> Bool {
        if destination == item.path || destination.hasPrefix(item.path + "/") { return false }
        if destination == "/" { return false }
        if mode == .move, destination == item.parentPath { return false }
        return true
    }

    /// "photo.jpg" → "photo 2.jpg", counting up until the name is free (case-insensitive, like DSM's shares).
    public static func freeName(for name: String, existing: some Sequence<String>) -> String {
        let taken = Set(existing.map { $0.lowercased() })
        guard taken.contains(name.lowercased()) else { return name }
        let path = name as NSString
        let suffix = path.pathExtension.isEmpty ? "" : ".\(path.pathExtension)"
        let base = suffix.isEmpty ? name : path.deletingPathExtension
        var number = 2
        while taken.contains("\(base) \(number)\(suffix)".lowercased()) { number += 1 }
        return "\(base) \(number)\(suffix)"
    }

    /// Names for files uploaded together into a folder that already holds `existing`.
    /// Only a name that was there before is replaced; two picked files never replace each other.
    public static func uploadNames(for names: [String], existing: [String], replacing: Bool) -> [(name: String, replaces: Bool)] {
        let present = Set(existing.map { $0.lowercased() })
        var used: Set<String> = []
        return names.map { name in
            let key = name.lowercased()
            if replacing, present.contains(key), used.insert(key).inserted { return (name, true) }
            let free = freeName(for: name, existing: present.union(used))
            used.insert(free.lowercased())
            return (free, false)
        }
    }

    /// DSM rejects these characters in file names.
    public static func isValidName(_ name: String) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        return !trimmed.isEmpty && trimmed != "." && trimmed != ".." && !trimmed.contains("/")
    }
}
