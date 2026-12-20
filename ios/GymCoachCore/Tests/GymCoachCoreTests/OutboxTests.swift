import XCTest
@testable import GymCoachCore

private actor SendLog {
    private(set) var sent: [PendingWrite] = []
    private var failures: [String: WriteFailure]

    init(failing failures: [String: WriteFailure] = [:]) {
        self.failures = failures
    }

    func fail(_ rowID: String, with failure: WriteFailure) {
        failures[rowID] = failure
    }

    func send(_ write: PendingWrite) throws {
        if let failure = failures[write.rowIDs.first ?? ""] { throw failure }
        sent.append(write)
    }

    func heal(_ rowID: String) {
        failures[rowID] = nil
    }
}

private func setWrite(_ id: String, setNo: Int = 1) throws -> PendingWrite {
    try .insert(into: "sets", [SetInsert(id: id, sessionExerciseID: "x1", setNo: setNo, weight: 40, unit: .kg, reps: 10)])
}

private func temporaryFile() -> URL {
    FileManager.default.temporaryDirectory
        .appending(path: "outbox-tests-\(UUID().uuidString)")
        .appending(path: "outbox.json")
}

final class OutboxTests: XCTestCase {
    func testWritesSurviveARestartInOrder() async throws {
        let file = temporaryFile()
        let first = try setWrite("a")
        let second = try setWrite("b", setNo: 2)
        let outbox = Outbox(fileURL: file)
        try await outbox.enqueue(first)
        try await outbox.enqueue(second)

        let reopened = Outbox(fileURL: file)
        let saved = await reopened.all
        XCTAssertEqual(saved.map(\.qid), [first.qid, second.qid])
        XCTAssertEqual(saved.map(\.body), [first.body, second.body])
    }

    func testFlushSendsInOrderAndEmptiesTheQueue() async throws {
        let log = SendLog()
        let outbox = Outbox(fileURL: nil)
        try await outbox.enqueue(try setWrite("a"))
        try await outbox.enqueue(try setWrite("b", setNo: 2))

        let result = await outbox.flush { try await log.send($0) }
        XCTAssertEqual(result, Outbox.FlushResult(sent: 2, failed: 0, kept: 0))
        let sent = await log.sent.map(\.rowIDs)
        XCTAssertEqual(sent, [["a"], ["b"]])
    }

    func testARetryableFailureStopsSoNothingOvertakesIt() async throws {
        let log = SendLog(failing: ["a": .retryable("offline")])
        let outbox = Outbox(fileURL: nil)
        let blocked = try setWrite("a")
        try await outbox.enqueue(blocked)
        try await outbox.enqueue(try setWrite("b", setNo: 2))

        let result = await outbox.flush { try await log.send($0) }
        XCTAssertEqual(result, Outbox.FlushResult(sent: 0, failed: 0, kept: 2))
        let sent = await log.sent
        XCTAssertEqual(sent, [])
        let head = await outbox.all.first
        XCTAssertEqual(head?.qid, blocked.qid)
        XCTAssertEqual(head?.attempts, 1)
        XCTAssertEqual(head?.lastError, "offline")
        XCTAssertEqual(head?.failed, false)

        await log.heal("a")
        let retry = await outbox.flush { try await log.send($0) }
        XCTAssertEqual(retry, Outbox.FlushResult(sent: 2, failed: 0, kept: 0))
    }

    func testARejectedWriteIsKeptAndTheRestStillGo() async throws {
        let log = SendLog(failing: ["a": .rejected("violates check constraint")])
        let outbox = Outbox(fileURL: nil)
        try await outbox.enqueue(try setWrite("a"))
        try await outbox.enqueue(try setWrite("b", setNo: 2))

        let result = await outbox.flush { try await log.send($0) }
        XCTAssertEqual(result, Outbox.FlushResult(sent: 1, failed: 1, kept: 1))
        let failed = await outbox.failedCount
        XCTAssertEqual(failed, 1)
        let kept = await outbox.all.map(\.rowIDs)
        XCTAssertEqual(kept, [["a"]])
    }

    func testWithdrawTakesOutAWriteNotYetSent() async throws {
        let outbox = Outbox(fileURL: nil)
        let write = try setWrite("a")
        try await outbox.enqueue(write)

        let withdrawn = await outbox.withdraw(write.qid)
        XCTAssertTrue(withdrawn)
        let count = await outbox.count
        XCTAssertEqual(count, 0)
        let again = await outbox.withdraw(write.qid)
        XCTAssertFalse(again)
    }

    func testWithdrawKeepsTheWriteWhenTheRemovalCannotBeSaved() async throws {
        let file = temporaryFile()
        let outbox = Outbox(fileURL: file)
        let write = try setWrite("a")
        try await outbox.enqueue(write)

        let folder = file.deletingLastPathComponent()
        try FileManager.default.removeItem(at: folder)
        try Data("not-a-directory".utf8).write(to: folder)

        let withdrawn = await outbox.withdraw(write.qid)
        XCTAssertFalse(withdrawn)
        let stillQueued = await outbox.contains(write.qid)
        XCTAssertTrue(stillQueued)
    }

    func testARetryableWritePastTheAttemptLimitFailsAndTheQueueMoves() async throws {
        let log = SendLog(failing: ["a": .retryable("bad gateway")])
        let outbox = Outbox(fileURL: nil, maxAttempts: 3)
        try await outbox.enqueue(try setWrite("a"))
        try await outbox.enqueue(try setWrite("b", setNo: 2))

        for _ in 0..<2 {
            let held = await outbox.flush { try await log.send($0) }
            XCTAssertEqual(held, Outbox.FlushResult(sent: 0, failed: 0, kept: 2))
        }
        let third = await outbox.flush { try await log.send($0) }
        XCTAssertEqual(third, Outbox.FlushResult(sent: 1, failed: 1, kept: 1))
        let head = await outbox.all.first
        XCTAssertEqual(head?.rowIDs, ["a"])
        XCTAssertEqual(head?.failed, true)
        XCTAssertEqual(head?.attempts, 3)
    }

    func testSignInWaitsNeverCountTowardTheAttemptLimit() async throws {
        let log = SendLog(failing: ["a": .unauthorized("JWT expired")])
        let outbox = Outbox(fileURL: nil, maxAttempts: 2)
        try await outbox.enqueue(try setWrite("a"))

        for _ in 0..<5 {
            let result = await outbox.flush { try await log.send($0) }
            XCTAssertEqual(result, Outbox.FlushResult(sent: 0, failed: 0, kept: 1))
        }
        let head = await outbox.all.first
        XCTAssertEqual(head?.failed, false)
        XCTAssertEqual(head?.attempts, 0)
        XCTAssertEqual(head?.lastError, "JWT expired")
    }

    func testGoingOfflineKeepsAFailedWriteFailed() async throws {
        let log = SendLog(failing: ["a": .rejected("violates check constraint")])
        let outbox = Outbox(fileURL: nil)
        try await outbox.enqueue(try setWrite("a"))
        _ = await outbox.flush { try await log.send($0) }

        await log.fail("a", with: .offline("The Internet connection appears to be offline."))
        _ = await outbox.flush { try await log.send($0) }
        let head = await outbox.all.first
        XCTAssertEqual(head?.failed, true)
        XCTAssertEqual(head?.lastError, "violates check constraint")
    }

    func testAWorkoutLoggedWithoutSignalNeverCountsTowardTheAttemptLimit() async throws {
        let log = SendLog(failing: ["a": .offline("The Internet connection appears to be offline.")])
        let outbox = Outbox(fileURL: nil, maxAttempts: 2)
        try await outbox.enqueue(try setWrite("a"))
        try await outbox.enqueue(try setWrite("b", setNo: 2))

        for _ in 0..<12 {
            let result = await outbox.flush { try await log.send($0) }
            XCTAssertEqual(result, Outbox.FlushResult(sent: 0, failed: 0, kept: 2))
        }
        let head = await outbox.all.first
        XCTAssertEqual(head?.failed, false)
        XCTAssertEqual(head?.attempts, 0)
    }

    func testAnOutboxFileFromVersion100StillLoads() async throws {
        let file = temporaryFile()
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let json = """
        {"ownerUserID":"00000000-0000-4000-8000-0000000000aa","items":[{"qid":"00000000-0000-4000-8000-00000000e001",
         "table":"sets","action":"insert","rowIDs":["r1","r2"],"queuedAt":0,"groupID":"s1",
         "blocksGroup":false,"waitsForGroup":false,"attempts":2,"failed":false}]}
        """
        try Data(json.utf8).write(to: file)
        let outbox = Outbox(fileURL: file)
        let items = await outbox.all
        XCTAssertEqual(items.map(\.rowIDs), [["r1", "r2"]])
        XCTAssertEqual(items.first?.attempts, 2)
        XCTAssertNil(items.first?.label)
    }

    func testAWriteBeingSentCannotBeWithdrawn() async throws {
        let outbox = Outbox(fileURL: nil)
        let write = try setWrite("a")
        try await outbox.enqueue(write)

        let gate = AsyncStream<Void>.makeStream()
        let entered = AsyncStream<Void>.makeStream()
        let flushing = Task {
            await outbox.flush { _ in
                entered.continuation.yield()
                for await _ in gate.stream { break }
            }
        }
        for await _ in entered.stream { break }

        let withdrawn = await outbox.withdraw(write.qid)
        XCTAssertFalse(withdrawn)
        gate.continuation.yield()
        let result = await flushing.value
        XCTAssertEqual(result.sent, 1)
    }

    func testAWriteAddedDuringAFlushIsSentInTheSamePass() async throws {
        let outbox = Outbox(fileURL: nil)
        let late = try setWrite("late", setNo: 2)
        let log = SendLog()
        try await outbox.enqueue(try setWrite("a"))

        let result = await outbox.flush { write in
            if write.rowIDs == ["a"] { try await outbox.enqueue(late) }
            try await log.send(write)
        }
        XCTAssertEqual(result.sent, 2)
        let sent = await log.sent.map(\.rowIDs)
        XCTAssertEqual(sent, [["a"], ["late"]])
    }

    func testFlushRefusesWritesOwnedByAnotherAccount() async throws {
        let file = temporaryFile()
        let outbox = Outbox(fileURL: file, ownerUserID: "user-a")
        try await outbox.enqueue(try setWrite("a"))

        let reopened = Outbox(fileURL: file, ownerUserID: "user-b")
        let log = SendLog()
        let result = await reopened.flush(forUserID: "user-b") { try await log.send($0) }
        XCTAssertEqual(result, Outbox.FlushResult(sent: 0, failed: 0, kept: 1))
        let sent = await log.sent
        XCTAssertEqual(sent, [])
        let owner = await reopened.ownerUserID
        XCTAssertEqual(owner, "user-a")
    }

    func testAtomicBatchEnqueueRollsBackWhenSaveFails() async throws {
        let blocker = FileManager.default.temporaryDirectory
            .appending(path: "outbox-blocker-\(UUID().uuidString)")
        try Data("not-a-directory".utf8).write(to: blocker)
        let unwritable = blocker.appending(path: "outbox.json")
        let outbox = Outbox(fileURL: unwritable)

        do {
            try await outbox.enqueue([try setWrite("a"), try setWrite("b", setNo: 2)])
            XCTFail("expected save error")
        } catch {}

        let count = await outbox.count
        XCTAssertEqual(count, 0)
    }

    func testRejectedParentBlocksChildrenAndFinishInSameSession() async throws {
        let sessionA = try PendingWrite.insert(
            into: "sessions",
            [SessionInsert(id: "s1", date: Fixture.day("2026-03-02"), blockID: "b1", dayIndex: 0)],
            groupID: "s1",
            blocksGroup: true
        )
        let childExercise = try PendingWrite.insert(
            into: "session_exercises",
            [SessionExerciseInsert(id: "sx1", sessionID: "s1", slotID: nil, exerciseID: "e1", position: 0,
                                   targetWeight: 40, targetUnit: .kg, targetReps: 8, targetSets: 3)],
            groupID: "s1",
            blocksGroup: true
        )
        let childSet = try PendingWrite.insert(
            into: "sets",
            [SetInsert(id: "set1", sessionExerciseID: "sx1", setNo: 1, weight: 40, unit: .kg, reps: 8)],
            groupID: "s1"
        )
        let finishA = try PendingWrite.update(
            "sessions",
            id: "s1",
            SessionFinish(status: "done", durationMin: 40, calories: nil, totalCalories: nil,
                          avgHR: nil, peakHR: nil, effort: 7, hrZones: nil, pain: "none", notes: nil),
            groupID: "s1",
            waitsForGroup: true
        )
        let otherSession = try PendingWrite.insert(
            into: "sets",
            [SetInsert(id: "set-other", sessionExerciseID: "sx-other", setNo: 1, weight: 30, unit: .kg, reps: 10)],
            groupID: "s2"
        )

        let log = SendLog(failing: ["s1": .rejected("violates check")])
        let outbox = Outbox(fileURL: nil)
        try await outbox.enqueue([sessionA, childExercise, childSet, finishA, otherSession])

        let result = await outbox.flush { try await log.send($0) }
        XCTAssertEqual(result, Outbox.FlushResult(sent: 1, failed: 1, kept: 4))
        let sentIDs = await log.sent.map(\.rowIDs)
        XCTAssertEqual(sentIDs, [["set-other"]])
        let remaining = await outbox.all
        XCTAssertEqual(remaining.map(\.failed), [true, false, false, false])
    }

    func testFinishDoesNotOvertakeARejectedSetInSameSession() async throws {
        let badSet = try PendingWrite.insert(
            into: "sets",
            [SetInsert(id: "set-bad", sessionExerciseID: "sx1", setNo: 1, weight: 40, unit: .kg, reps: 8)],
            groupID: "s1"
        )
        let goodSet = try PendingWrite.insert(
            into: "sets",
            [SetInsert(id: "set-good", sessionExerciseID: "sx1", setNo: 2, weight: 40, unit: .kg, reps: 8)],
            groupID: "s1"
        )
        let finish = try PendingWrite.update(
            "sessions",
            id: "s1",
            SessionFinish(status: "done", durationMin: 45, calories: nil, totalCalories: nil,
                          avgHR: nil, peakHR: nil, effort: 8, hrZones: nil, pain: "none", notes: nil),
            groupID: "s1",
            waitsForGroup: true
        )

        let log = SendLog(failing: ["set-bad": .rejected("violates check")])
        let outbox = Outbox(fileURL: nil)
        try await outbox.enqueue([badSet, goodSet, finish])

        let first = await outbox.flush { try await log.send($0) }
        XCTAssertEqual(first, Outbox.FlushResult(sent: 1, failed: 1, kept: 2))
        let sentAfterFirst = await log.sent.map(\.rowIDs)
        XCTAssertEqual(sentAfterFirst, [["set-good"]])

        let discarded = await outbox.withdraw(badSet.qid)
        XCTAssertTrue(discarded)
        let second = await outbox.flush { try await log.send($0) }
        XCTAssertEqual(second, Outbox.FlushResult(sent: 1, failed: 0, kept: 0))
        let sentAfterSecond = await log.sent.map(\.rowIDs)
        XCTAssertEqual(sentAfterSecond, [["set-good"], ["s1"]])
    }

    func testRejectedDeleteHoldsReloggedSetInSameSession() async throws {
        let deleteOld = PendingWrite.delete(from: "sets", id: "set-old", groupID: "s1", blocksGroup: true)
        let insertNew = try PendingWrite.insert(
            into: "sets",
            [SetInsert(id: "set-new", sessionExerciseID: "sx1", setNo: 1, weight: 42.5, unit: .kg, reps: 8)],
            groupID: "s1"
        )

        let log = SendLog(failing: ["set-old": .rejected("row-level security")])
        let outbox = Outbox(fileURL: nil)
        try await outbox.enqueue([deleteOld, insertNew])

        let result = await outbox.flush { try await log.send($0) }
        XCTAssertEqual(result, Outbox.FlushResult(sent: 0, failed: 1, kept: 2))
        let sent = await log.sent
        XCTAssertEqual(sent, [])
        let failedFlags = await outbox.all.map(\.failed)
        XCTAssertEqual(failedFlags, [true, false])
    }
}
