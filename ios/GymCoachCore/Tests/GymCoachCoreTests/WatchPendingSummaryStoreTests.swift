import Foundation
import XCTest
@testable import GymCoachCore

final class WatchPendingSummaryStoreTests: XCTestCase {
    private let summary = WatchSessionSummary(
        id: "00000000-0000-4000-8000-000000000701",
        date: Fixture.day("2031-07-01"),
        dayName: "Pull C",
        startedAt: Fixture.instant("2031-07-01T07:00:00Z"),
        endedAt: Fixture.instant("2031-07-01T07:45:00Z"),
        completedSets: [],
        workout: WorkoutSummary(
            durationMin: 45,
            activeCalories: nil,
            totalCalories: nil,
            avgHR: nil,
            peakHR: nil,
            effort1to10: nil,
            zoneMinutes: [:]
        )
    )

    private func folder() -> URL {
        FileManager.default.temporaryDirectory.appending(path: "watch-pending-\(UUID().uuidString)")
    }

    private func corruptCopies(in folder: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))
            .filter { $0.hasPrefix("pending-summaries.corrupt-") }
    }

    func testOneMalformedSummaryDoesNotCostTheOthers() throws {
        let dir = folder()
        let fileURL = dir.appending(path: "pending-summaries.json")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let valid = String(decoding: try JSONEncoder().encode(summary), as: UTF8.self)
        try Data("[\(valid),{\"id\":\"broken\",\"dayName\":7}]".utf8).write(to: fileURL)

        let store = WatchPendingSummaryStore(fileURL: fileURL)
        XCTAssertEqual(store.load().map(\.id), [summary.id])
        XCTAssertEqual(try corruptCopies(in: dir).count, 1, "the unreadable entry is kept aside")
        XCTAssertEqual(store.load().map(\.id), [summary.id])
        XCTAssertEqual(try corruptCopies(in: dir).count, 1, "a second load does not copy again")
    }

    func testAnUnreadableFileIsMovedAsideBeforeStartingEmpty() throws {
        let dir = folder()
        let fileURL = dir.appending(path: "pending-summaries.json")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("[{\"id\":".utf8).write(to: fileURL)

        let store = WatchPendingSummaryStore(fileURL: fileURL)
        XCTAssertEqual(store.load(), [])
        let copies = try corruptCopies(in: dir)
        XCTAssertEqual(copies.count, 1)
        let kept = try Data(contentsOf: dir.appending(path: copies[0]))
        XCTAssertEqual(String(decoding: kept, as: UTF8.self), "[{\"id\":")

        try store.save(summary)
        XCTAssertEqual(store.load().map(\.id), [summary.id])
        XCTAssertEqual(try corruptCopies(in: dir).count, 1)
    }
}
