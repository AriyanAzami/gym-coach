import XCTest
@testable import GymCoachCore

private actor SendLog {
    private(set) var sent: [PendingWrite] = []
    private var failures: [String: WriteFailure]

    init(failing failures: [String: WriteFailure] = [:]) {
        self.failures = failures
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
        await outbox.enqueue(first)
        await outbox.enqueue(second)

        let reopened = Outbox(fileURL: file)
        let saved = await reopened.all
        XCTAssertEqual(saved.map(\.qid), [first.qid, second.qid])
        XCTAssertEqual(saved.map(\.body), [first.body, second.body])
    }

    func testFlushSendsInOrderAndEmptiesTheQueue() async throws {
        let log = SendLog()
        let outbox = Outbox(fileURL: nil)
        await outbox.enqueue(try setWrite("a"))
        await outbox.enqueue(try setWrite("b", setNo: 2))

        let result = await outbox.flush { try await log.send($0) }
        XCTAssertEqual(result, Outbox.FlushResult(sent: 2, failed: 0, kept: 0))
        let sent = await log.sent.map(\.rowIDs)
        XCTAssertEqual(sent, [["a"], ["b"]])
    }

    func testARetryableFailureStopsSoNothingOvertakesIt() async throws {
        let log = SendLog(failing: ["a": .retryable("offline")])
        let outbox = Outbox(fileURL: nil)
        let blocked = try setWrite("a")
        await outbox.enqueue(blocked)
        await outbox.enqueue(try setWrite("b", setNo: 2))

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
        await outbox.enqueue(try setWrite("a"))
        await outbox.enqueue(try setWrite("b", setNo: 2))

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
        await outbox.enqueue(write)

        let withdrawn = await outbox.withdraw(write.qid)
        XCTAssertTrue(withdrawn)
        let count = await outbox.count
        XCTAssertEqual(count, 0)
        let again = await outbox.withdraw(write.qid)
        XCTAssertFalse(again)
    }

    func testAWriteBeingSentCannotBeWithdrawn() async throws {
        let outbox = Outbox(fileURL: nil)
        let write = try setWrite("a")
        await outbox.enqueue(write)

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
        await outbox.enqueue(try setWrite("a"))

        let result = await outbox.flush { write in
            if write.rowIDs == ["a"] { await outbox.enqueue(late) }
            try await log.send(write)
        }
        XCTAssertEqual(result.sent, 2)
        let sent = await log.sent.map(\.rowIDs)
        XCTAssertEqual(sent, [["a"], ["late"]])
    }
}
