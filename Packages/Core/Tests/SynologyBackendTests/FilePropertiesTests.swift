import Foundation
import Synchronization
import Testing
import Domain
@testable import SynologyBackend

@Suite("File Station: properties")
struct FilePropertiesTests {
    @Test func readsTheDetailsOfAFile() async throws {
        let test = try await TestBackend.connected()
        let details = try await test.backend.fileDetails("/photo/cover.jpg")
        #expect(details == FileDetails(
            size: 3_100_000, realPath: "/volume1/photo/cover.jpg", owner: "anna", group: "users",
            created: Date(timeIntervalSince1970: 1_762_300_000), modified: Date(timeIntervalSince1970: 1_762_400_000),
            accessed: Date(timeIntervalSince1970: 1_762_500_000), posixMode: 644, access: [.read, .write, .append]
        ))
        let call = try #require(test.transport.calls("SYNO.FileStation.List", "getinfo").first)
        #expect(call.params["path"] == #"["/photo/cover.jpg"]"#)
    }

    /// With an ACL, DSM still sends Unix permissions, but they do not apply.
    @Test func hidesUnixPermissionsBehindAnACL() async throws {
        let test = try await TestBackend.connected(configuration: { var c = FakeDSM.Configuration()
            c.fileInfo = #"{"success":true,"data":{"files":[{"path":"/photo","name":"photo","isdir":true,"additional":{"size":4096,"time":{"crtime":0,"mtime":5},"perm":{"is_acl_mode":true,"posix":777}}}]}}"#
            return c }())
        let details = try await test.backend.fileDetails("/photo")
        #expect(details == FileDetails(modified: Date(timeIntervalSince1970: 5), usesACL: true))
    }

    /// DSM answers "success" for a missing file and puts the error into the entry.
    @Test func reportsAMissingFile() async throws {
        let test = try await TestBackend.connected(configuration: { var c = FakeDSM.Configuration()
            c.fileInfo = #"{"success":true,"data":{"files":[{"path":"/photo/gone.jpg","code":408}]}}"#
            return c }())
        await #expect(throws: BackendError.operationFailed("The file or folder no longer exists.")) {
            try await test.backend.fileDetails("/photo/gone.jpg")
        }
    }

    @Test func countsAFolderAndReportsTheWay() async throws {
        let test = try await TestBackend.connected()
        let seen = Mutex<[Int64]>([])
        let size = try await test.backend.folderSize("/photo") { value in seen.withLock { $0.append(value.bytes) } }
        #expect(size == FolderSize(bytes: 3000, files: 30, folders: 3))
        #expect(seen.withLock { $0 } == [1000, 2000])
        #expect(test.transport.calls("SYNO.FileStation.DirSize", "start").first?.params["path"] == #"["/photo"]"#)
        #expect(test.transport.calls("SYNO.FileStation.DirSize", "stop").isEmpty)
    }

    @Test func leavingStopsTheCountOnTheNAS() async throws {
        let test = try await TestBackend.connected(configuration: { var c = FakeDSM.Configuration(); c.unfinishedPolls = 100_000; return c }())
        let count = Task { try await test.backend.folderSize("/photo") { _ in } }
        for _ in 0..<400 where test.transport.calls("SYNO.FileStation.DirSize", "status").isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        count.cancel()
        await #expect(throws: BackendError.cancelled) { try await count.value }
        for _ in 0..<400 where test.transport.calls("SYNO.FileStation.DirSize", "stop").isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        #expect(test.transport.calls("SYNO.FileStation.DirSize", "stop").first?.params["taskid"] == #""FileStation_51D00B7912CDE0B2""#)
    }

    @Test func computesTheChecksum() async throws {
        let test = try await TestBackend.connected()
        #expect(try await test.backend.checksum(ofFile: "/photo/cover.jpg") == "6336c5a59aa63dd2042783f88e15410a")
        #expect(test.transport.calls("SYNO.FileStation.MD5", "start").first?.params["file_path"] == #""/photo/cover.jpg""#)
    }
}
