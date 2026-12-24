import Testing
import Domain

@Suite("File details")
struct FileDetailsTests {
    @Test func symbolicPermissions() {
        #expect(FileDetails.symbolic(mode: 755) == "rwxr-xr-x")
        #expect(FileDetails.symbolic(mode: 640) == "rw-r-----")
        #expect(FileDetails.symbolic(mode: 0) == "---------")
        #expect(FileDetails.symbolic(mode: 789) == nil)
        #expect(FileDetails.symbolic(mode: 1777) == nil)
    }
}
