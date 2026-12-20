import GymCoachCore
import XCTest
@testable import GymCoach

private typealias F = TrainingFixture

final class WatchImportFailureTests: XCTestCase {
    private let setIDs = [
        "00000000-0000-4000-8000-00000000c301",
        "00000000-0000-4000-8000-00000000c302",
        "00000000-0000-4000-8000-00000000c303",
    ]

    private func summary(sessionID: String) -> WatchSessionSummary {
        WatchSessionSummary(
            id: "watch-run-reject",
            date: F.today,
            dayIndex: 0,
            dayName: "Upper A",
            startedAt: F.now,
            endedAt: F.now.addingTimeInterval(30 * 60),
            completedSets: setIDs.enumerated().map { index, id in
                WatchCompletedSet(
                    id: id,
                    slotPosition: 0,
                    slotID: "slot-bench",
                    exerciseID: "ex-bench",
                    exerciseName: "Bench press",
                    setNumber: index + 1,
                    weight: 57.5,
                    unit: .kg,
                    reps: 5,
                    completedAt: F.now.addingTimeInterval(Double(index + 1) * 120)
                )
            },
            workout: WorkoutSummary(durationMin: 30),
            sessionID: sessionID
        )
    }

    @MainActor
    func testOneRejectedWatchSetFailsAloneAndTheOthersLand() async throws {
        let backend = FakeTrainingBackend()
        let store = makeTrainingStore(backend)
        await store.load()
        let todayModel = TodayModel(store: store)
        let sessionIDValue = await todayModel.start()
        let sessionID = try XCTUnwrap(sessionIDValue)
        await store.flush()

        await backend.server.rejectRow(setIDs[1], "duplicate key value violates unique constraint (23505)")

        let inbox = WatchSessionInbox(fileURL: nil)
        let outcome = await inbox.receive(summary(sessionID: sessionID), store: store)
        XCTAssertEqual(outcome, .imported(insertedCount: 3, sessionID: sessionID))

        await store.flush()

        let landed = await backend.server.rowCount(in: "sets")
        XCTAssertEqual(landed, 2)
        let left = await store.outbox.all
        XCTAssertEqual(left.count, 1)
        XCTAssertEqual(left.first?.rowIDs, [setIDs[1]])
        XCTAssertEqual(left.first?.failed, true)
        XCTAssertEqual(store.failedItems.count, 1)
        XCTAssertEqual(left.first.map(FailedWritesSheet.describe), "Apple Watch set: Bench press, set 2")
    }

    @MainActor
    func testAWatchSetClashingWithAPhoneSetIsAddedAfterIt() async throws {
        let backend = FakeTrainingBackend()
        let store = makeTrainingStore(backend)
        await store.load()
        let todayModel = TodayModel(store: store)
        let sessionIDValue = await todayModel.start()
        let sessionID = try XCTUnwrap(sessionIDValue)
        await store.flush()
        let benchRow = try XCTUnwrap(store.detail?.exercises.first { $0.exerciseID == "ex-bench" })

        let phoneSet = SetInsert(
            id: "00000000-0000-4000-8000-00000000c3f1",
            sessionExerciseID: benchRow.id,
            setNo: 1,
            weight: 60,
            unit: .kg,
            reps: 6,
            partial: false
        )
        let phoneWrite = try PendingWrite.insert(into: "sets", [phoneSet], ownerUserID: store.currentUserID, groupID: sessionID)
        store.apply(try await store.enqueue(phoneWrite))

        var oneSet = summary(sessionID: sessionID)
        oneSet.completedSets = [oneSet.completedSets[0]]
        let inbox = WatchSessionInbox(fileURL: nil)
        let outcome = await inbox.receive(oneSet, store: store)
        XCTAssertEqual(outcome, .imported(insertedCount: 1, sessionID: sessionID))

        let queued = await store.outbox.all
        let rows = queued.flatMap { $0.decodedBody([SetInsert].self) ?? [] }
        XCTAssertEqual(rows.first { $0.id == phoneSet.id }?.setNo, 1, "the phone set is never overwritten")
        XCTAssertEqual(rows.first { $0.id == setIDs[0] }?.setNo, 2)
        XCTAssertEqual(inbox.lastNotice, "1 Watch set was added after your phone sets.")
    }
}

final class PendingWriteCompatibilityTests: XCTestCase {
    func testABatchedSetsWriteFromVersion100StillDecodes() throws {
        let rows = #"[{"id":"00000000-0000-4000-8000-00000000c3a1","session_exercise_id":"se-1","set_no":1,"reps":5,"partial":false},{"id":"00000000-0000-4000-8000-00000000c3a2","session_exercise_id":"se-1","set_no":2,"reps":5,"partial":false}]"#
        let body = Data(rows.utf8).base64EncodedString()
        let json = """
        {"qid":"00000000-0000-4000-8000-00000000c3a0","table":"sets","action":"insert",
         "rowIDs":["00000000-0000-4000-8000-00000000c3a1","00000000-0000-4000-8000-00000000c3a2"],"body":"\(body)","queuedAt":0,
         "blocksGroup":false,"waitsForGroup":false,"attempts":0,"failed":false}
        """
        let write = try JSONDecoder().decode(PendingWrite.self, from: Data(json.utf8))
        XCTAssertNil(write.label)
        XCTAssertEqual(write.rowIDs, ["00000000-0000-4000-8000-00000000c3a1", "00000000-0000-4000-8000-00000000c3a2"])
        XCTAssertEqual(FailedWritesSheet.describe(write), "Logged set (insert)")
    }
}
