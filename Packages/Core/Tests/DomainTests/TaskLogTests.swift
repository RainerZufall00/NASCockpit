import Foundation
import Testing
import Domain

@Suite("Task log lines")
struct TaskLogTests {
    @Test func timeIsSplitOff() {
        let line = TaskLogPage.Line(id: 1, raw: "2026-12-24T02:00:00+01:00: verify main:vm/101")
        #expect(line.date == Date(timeIntervalSince1970: 1_798_074_000))
        #expect(line.text == "verify main:vm/101")
        // No time in front: the line stays as it is.
        #expect(TaskLogPage.Line(id: 2, raw: "INFO: done") == TaskLogPage.Line(id: 2, date: nil, text: "INFO: done"))
    }

    @Test(arguments: [
        ("TASK OK", LogLevel.info), ("TASK WARNINGS: 2", .warning), ("TASK ERROR: verification failed", .error),
        ("  verified 1.20/3.40 MiB in 0.10 seconds, speed 12.00/34.00 MiB/s (0 errors)", .info),
        ("  verified 1.20/3.40 MiB in 0.10 seconds, speed 12.00/34.00 MiB/s (10 errors)", .error),
        ("warning: no snapshots found", .warning),
    ])
    func problemsStandOut(text: String, level: LogLevel) {
        #expect(TaskLogPage.Line(id: 1, date: nil, text: text).level == level)
    }
}
