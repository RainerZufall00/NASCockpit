import Foundation
import Testing
@testable import Domain

@Suite("File and image names")
struct FileAndImageNameTests {
    @Test func findsAFreeName() {
        #expect(FileValidation.freeName(for: "a.jpg", existing: ["b.jpg"]) == "a.jpg")
        #expect(FileValidation.freeName(for: "a.jpg", existing: ["A.JPG", "a 2.jpg"]) == "a 3.jpg")
        #expect(FileValidation.freeName(for: "Makefile", existing: ["Makefile"]) == "Makefile 2")
    }

    @Test func pickedFilesNeverReplaceEachOther() {
        let keep = FileValidation.uploadNames(for: ["a.jpg", "a.jpg", "b.jpg"], existing: ["a.jpg"], replacing: false)
        #expect(keep.map(\.name) == ["a 2.jpg", "a 3.jpg", "b.jpg"])
        #expect(keep.allSatisfy { !$0.replaces })

        let replace = FileValidation.uploadNames(for: ["a.jpg", "A.jpg", "b.jpg"], existing: ["a.jpg", "A 2.jpg"], replacing: true)
        #expect(replace.map(\.name) == ["a.jpg", "A 3.jpg", "b.jpg"])
        #expect(replace.map(\.replaces) == [true, false, false])
    }

    @Test(arguments: [
        ("nginx", "nginx", "latest"),
        ("grafana/grafana:11.2", "grafana/grafana", "11.2"),
        ("registry.lan:5000/team/app", "registry.lan:5000/team/app", "latest"),
        (" ghcr.io:443/a/b:v1 ", "ghcr.io:443/a/b", "v1"),
    ])
    func parsesImageNames(_ text: String, _ repository: String, _ tag: String) throws {
        let image = try #require(ContainerImage.parse(text))
        #expect(image.repository == repository)
        #expect(image.tag == tag)
    }

    @Test(arguments: ["", "a b", "nginx:", ":latest", "nginx@sha256:abc"])
    func rejectsWhatIsNoImageName(_ text: String) {
        #expect(ContainerImage.parse(text) == nil)
    }
}
