import Foundation
import Testing
import Domain
@testable import SynologyBackend

@Suite("File Station: rename, search, download, upload")
struct FileTransferTests {
    private func temporaryFile(_ content: String = "hello") throws -> URL {
        let url = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try Data(content.utf8).write(to: url)
        return url
    }

    @Test func renamesAsPOST() async throws {
        let test = try await TestBackend.connected()
        try await test.backend.rename("/photo/a \"b\".jpg", to: "c.jpg")
        let call = try #require(test.transport.calls("SYNO.FileStation.Rename", "rename").first)
        #expect(call.method == "POST")
        #expect(call.params["path"] == #"["/photo/a \"b\".jpg"]"#)
        #expect(call.params["name"] == #"["c.jpg"]"#)
    }

    @Test func explainsFileErrors() async throws {
        let test = try await TestBackend.connected(configuration: { var c = FakeDSM.Configuration(); c.errors["SYNO.FileStation.Rename/rename"] = 414; return c }())
        await #expect(throws: BackendError.operationFailed("A file or folder with this name already exists.")) {
            try await test.backend.rename("/photo/a.jpg", to: "b.jpg")
        }
    }

    @Test func searchPollsUntilFinishedAndCleansUp() async throws {
        let test = try await TestBackend.connected()
        let result = try await test.backend.searchFiles("IMG", in: ["/photo", "/home"])
        #expect(result.items.map(\.path) == ["/photo/2025/IMG_1.jpg"])
        #expect(!result.isTruncated)
        let start = try #require(test.transport.calls("SYNO.FileStation.Search", "start").first)
        #expect(start.params["folder_path"] == #"["/photo","/home"]"#)
        #expect(start.params["recursive"] == "true")
        #expect(test.transport.calls("SYNO.FileStation.Search", "list").count == 3)
        for _ in 0..<200 where test.transport.calls("SYNO.FileStation.Search", "clean").isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        #expect(test.transport.calls("SYNO.FileStation.Search", "stop").count == 1)
        #expect(test.transport.calls("SYNO.FileStation.Search", "clean").count == 1)
    }

    @Test func commaInSearchIsNotASeparator() {
        #expect(DSMEndpoints.FileStation.searchPattern("a, b") == "*a? b*")
        #expect(DSMEndpoints.FileStation.searchPattern("report") == "report")
    }

    @Test func downloadsToTheDestination() async throws {
        let test = try await TestBackend.connected()
        let target = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: target) }
        try await test.backend.download("/photo/a.jpg", to: target) { _ in }
        #expect(try String(contentsOf: target, encoding: .utf8) == "file content")
        #expect(test.transport.calls("SYNO.FileStation.Download", "download").first?.params["path"] == #"["/photo/a.jpg"]"#)
    }

    /// A JSON file on the NAS must not be mistaken for an answer of the API.
    @Test func downloadsJSONFiles() async throws {
        let test = try await TestBackend.connected(configuration: { var c = FakeDSM.Configuration(); c.fileContent = Data(#"{"a":1}"#.utf8); return c }())
        let target = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: target) }
        try await test.backend.download("/docker/a.json", to: target) { _ in }
        #expect(try String(contentsOf: target, encoding: .utf8) == #"{"a":1}"#)
    }

    @Test func reportsDownloadErrorsInsteadOfSavingThem() async throws {
        let test = try await TestBackend.connected(configuration: { var c = FakeDSM.Configuration(); c.downloadError = 408; return c }())
        let target = URL.temporaryDirectory.appending(path: UUID().uuidString)
        await #expect(throws: BackendError.operationFailed("The file or folder no longer exists.")) {
            try await test.backend.download("/photo/gone.jpg", to: target) { _ in }
        }
        #expect(!FileManager.default.fileExists(atPath: target.path()))
    }

    @Test func downloadSignsInAgainOnce() async throws {
        let test = try await TestBackend.connected(configuration: { var c = FakeDSM.Configuration(); c.expiredSIDs = ["sid-1"]; return c }())
        let target = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: target) }
        try await test.backend.download("/photo/a.jpg", to: target) { _ in }
        #expect(test.transport.loginCount == 2)
        #expect(FileManager.default.fileExists(atPath: target.path()))
    }

    @Test func uploadsAsMultipart() async throws {
        let test = try await TestBackend.connected()
        let file = try temporaryFile("line 1\r\nline 2")
        defer { try? FileManager.default.removeItem(at: file) }
        try await test.backend.upload(file, named: "My \"best\" photo.txt", to: "/photo/2025", replacing: false) { _ in }

        let call = try #require(test.transport.calls("SYNO.FileStation.Upload", "upload").first)
        #expect(call.params["version"] == "2")
        #expect(call.params["_sid"] == "sid-1")
        let body = String(decoding: try #require(test.transport.uploads.first), as: UTF8.self)
        let boundary = try #require(body.split(separator: "\r\n").first)
        #expect(body.contains("name=\"path\"\r\n\r\n/photo/2025\r\n"))
        #expect(body.contains("filename=\"My %22best%22 photo.txt\""))
        #expect(body.contains("\r\n\r\nline 1\r\nline 2\r\n\(boundary)--\r\n"))
        // Without permission to replace, DSM has to reject an existing file instead of skipping it silently.
        #expect(!body.contains("overwrite"))
    }

    @Test func uploadReplacesOnlyWhenAsked() async throws {
        let test = try await TestBackend.connected()
        let file = try temporaryFile()
        defer { try? FileManager.default.removeItem(at: file) }
        try await test.backend.upload(file, named: "a.txt", to: "/photo", replacing: true) { _ in }
        let body = String(decoding: try #require(test.transport.uploads.first), as: UTF8.self)
        #expect(body.contains("name=\"overwrite\"\r\n\r\ntrue\r\n"))
    }

    @Test func uploadIsNotRepeatedWhenTheConnectionDrops() async throws {
        let test = try await TestBackend.connected()
        let file = try temporaryFile()
        defer { try? FileManager.default.removeItem(at: file) }
        test.transport.configure { $0.hostErrors["nas.lan"] = .unreachable }
        await #expect(throws: BackendError.unreachable) {
            try await test.backend.upload(file, named: "a.txt", to: "/photo", replacing: false) { _ in }
        }
        #expect(test.transport.calls("SYNO.FileStation.Upload", "upload").count == 1)
    }
}
