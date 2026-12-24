import Foundation
import Domain

// The rest of File Station: rename, search, properties, download, upload. All documented in Synology's
// File Station API guide.

extension DSMEndpoints.FileStation {
    static let renameAPI = "SYNO.FileStation.Rename"
    static let searchAPI = "SYNO.FileStation.Search"
    static let folderSizeAPI = "SYNO.FileStation.DirSize"
    static let checksumAPI = "SYNO.FileStation.MD5"
    static let downloadAPI = "SYNO.FileStation.Download"
    static let uploadAPI = "SYNO.FileStation.Upload"

    static func rename(_ path: String, to name: String) -> DSMEndpoint<EmptyResponse> {
        DSMEndpoint(api: renameAPI, method: "rename", versions: 2...2, params: [
            "path": DSMEndpoints.jsonArray([path]),
            "name": DSMEndpoints.jsonArray([name]),
        ], isWrite: true, documentation: .official, timeout: 30)
    }

    static func startSearch(_ text: String, in folders: [String]) -> DSMEndpoint<TaskStartDTO> {
        DSMEndpoint(api: searchAPI, method: "start", versions: 2...2, params: [
            "folder_path": DSMEndpoints.jsonArray(folders),
            "recursive": "true",
            "pattern": DSMEndpoints.jsonString(searchPattern(text)),
        ], documentation: .official, timeout: 20)
    }

    /// DSM matches part of the name on its own. A comma would separate several patterns, so it becomes "any character".
    static func searchPattern(_ text: String) -> String {
        text.contains(",") ? "*\(text.replacing(",", with: "?"))*" : text
    }

    static func searchResults(task: String, limit: Int) -> DSMEndpoint<FileListDTO> {
        DSMEndpoint(api: searchAPI, method: "list", versions: 2...2, params: [
            "taskid": DSMEndpoints.jsonString(task),
            "offset": "0",
            "limit": String(limit),
            "additional": DSMEndpoints.jsonArray(["size", "time"]),
        ], documentation: .official, timeout: 20)
    }

    /// Ends the search and removes its temporary results on the NAS.
    static func endSearch(task: String, method: String) -> DSMEndpoint<EmptyResponse> {
        DSMEndpoint(api: searchAPI, method: method, versions: 2...2, params: ["taskid": DSMEndpoints.jsonString(task)],
                    documentation: .official)
    }

    static func details(_ path: String) -> DSMEndpoint<FileListDTO> {
        DSMEndpoint(api: listAPI, method: "getinfo", versions: 2...2, params: [
            "path": DSMEndpoints.jsonArray([path]),
            "additional": DSMEndpoints.jsonArray(["real_path", "size", "owner", "time", "perm"]),
        ], documentation: .official, timeout: 20)
    }

    static func startFolderSize(_ path: String) -> DSMEndpoint<TaskStartDTO> {
        DSMEndpoint(api: folderSizeAPI, method: "start", versions: 2...2, params: ["path": DSMEndpoints.jsonArray([path])],
                    documentation: .official, timeout: 20)
    }

    static func startChecksum(_ path: String) -> DSMEndpoint<TaskStartDTO> {
        DSMEndpoint(api: checksumAPI, method: "start", versions: 2...2, params: ["file_path": DSMEndpoints.jsonString(path)],
                    documentation: .official, timeout: 20)
    }

    /// Folder size and checksum are asked for and stopped in the same way.
    static func fileTaskStatus(_ api: String, task: String) -> DSMEndpoint<FileTaskDTO> {
        DSMEndpoint(api: api, method: "status", versions: 2...2, params: ["taskid": DSMEndpoints.jsonString(task)],
                    documentation: .official, timeout: 20)
    }

    static func stopFileTask(_ api: String, task: String) -> DSMEndpoint<EmptyResponse> {
        DSMEndpoint(api: api, method: "stop", versions: 2...2, params: ["taskid": DSMEndpoints.jsonString(task)],
                    documentation: .official)
    }

    /// A folder is sent as a ZIP archive.
    static func download(_ path: String) -> DSMEndpoint<EmptyResponse> {
        DSMEndpoint(api: downloadAPI, method: "download", versions: 2...2, params: [
            "path": DSMEndpoints.jsonArray([path]),
            "mode": DSMEndpoints.jsonString("download"),
        ], documentation: .official, timeout: 120)
    }

    /// Version 2 takes `overwrite` as true/false; version 3 changed it to other values.
    static var upload: DSMEndpoint<EmptyResponse> {
        DSMEndpoint(api: uploadAPI, method: "upload", versions: 2...2, isWrite: true, documentation: .official)
    }

    /// Without `overwrite`, DSM rejects the upload when the file exists. `false` would skip it and report success.
    static func uploadFields(folder: String, replacing: Bool) -> [(String, String)] {
        [("path", folder), ("create_parents", "false")] + (replacing ? [("overwrite", "true")] : [])
    }

    /// Error codes of the File Station guide in words. `nil` for codes that say nothing useful to the user.
    static func explanation(code: Int) -> String? {
        switch code {
        case 407: String(localized: "This account has no permission for that file or folder.")
        case 408: String(localized: "The file or folder no longer exists.")
        case 414, 1805: String(localized: "A file or folder with this name already exists.")
        case 415, 416: String(localized: "There is not enough space or quota left on the NAS.")
        case 418, 419: String(localized: "The NAS does not allow this name.")
        case 1804: String(localized: "The file is too large for the file system of this folder.")
        default: nil
        }
    }
}
