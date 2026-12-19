import GymCoachCore
import XCTest
@testable import GymCoach

private typealias F = TrainingFixture

final class LogModelTests: XCTestCase {
    @MainActor
    private struct Rig {
        let backend: FakeTrainingBackend
        let store: TrainingStore
        let log: LogModel
        let alerts: FakeRestAlerts
        let clock: Box<Date>

        var bench: LogExercise { log.exercises[0] }
        var row: LogExercise { log.exercises[1] }
    }

    /// Today's session started and sent, with nothing logged yet.
    @MainActor
    private func started() async throws -> Rig {
        let backend = FakeTrainingBackend()
        let clock = Box(F.now)
        let store = makeTrainingStore(backend, clock: clock)
        await store.load()
        let alerts = FakeRestAlerts()
        let log = LogModel(store: store, alerts: alerts, health: nil)
        let started = await TodayModel(store: store).start()
        XCTAssertNotNil(started)
        await store.flush()
        let rig = Rig(backend: backend, store: store, log: log, alerts: alerts, clock: clock)
        XCTAssertEqual(log.exercises.map(\.name), ["Bench press", "Cable row"])
        return rig
    }

    @MainActor
    private func logNext(_ rig: Rig, _ exercise: LogExercise) async throws {
        let next = try XCTUnwrap(exercise.sets.first { $0.status == .next })
        await rig.log.log(next.draft, setNumber: next.number, in: exercise.id)
    }

    @MainActor
    func testWithNoSessionLogSaysSo() async {
        let store = makeTrainingStore(FakeTrainingBackend())
        let log = LogModel(store: store, alerts: FakeRestAlerts(), health: nil)
        XCTAssertEqual(log.content, .loading)
        await log.appear()
        XCTAssertEqual(log.content, .noSession)
        XCTAssertNil(log.pill)
    }

    @MainActor
    func testTheEngineSetsTheUnitStepAndRest() async throws {
        let rig = try await started()
        let engine = try XCTUnwrap(rig.store.engine)

        XCTAssertEqual(rig.bench.unit, .kg)
        let increment = try engine.increment(for: F.bench, rules: F.rules)
        XCTAssertEqual(rig.bench.loadStep, try engine.toUnit(increment.value, from: increment.unit, to: .kg))
        XCTAssertEqual(rig.bench.restSeconds, try engine.rest(for: F.benchSlot, exercise: F.bench, rules: F.rules))
        XCTAssertEqual(rig.row.restSeconds, try engine.rest(for: F.rowSlot, exercise: F.row, rules: F.rules))
        XCTAssertEqual(rig.bench.sets.map(\.status), [.next, .upcoming, .upcoming])
    }

    @MainActor
    func testOneTapWritesOneSetWithAnIdMadeOnThePhone() async throws {
        let rig = try await started()
        let bench = rig.bench
        try await logNext(rig, bench)

        let queued = await rig.store.outbox.all
        XCTAssertEqual(queued.count, 1)
        let write = queued[0]
        XCTAssertEqual(write.table, "sets")
        XCTAssertEqual(write.action, .insert)
        let set = try XCTUnwrap(write.decodedBody([SetInsert].self)?.first)
        XCTAssertEqual(write.rowIDs, [set.id])
        XCTAssertEqual(set.id, "00000000-0000-4000-8000-000000000004")
        XCTAssertEqual(set.sessionExerciseID, bench.id)
        XCTAssertEqual(set.setNo, 1)
        XCTAssertEqual(set.weight, bench.target.load)
        XCTAssertEqual(set.unit, .kg)
        XCTAssertEqual(set.reps, bench.target.reps)
        XCTAssertTrue(set.done)
        XCTAssertFalse(set.partial)

        XCTAssertEqual(rig.bench.sets.map(\.status), [.logged, .next, .upcoming])
        XCTAssertEqual(rig.log.undo?.write, write)
    }

    @MainActor
    func testARetryAfterALostReplyDoesNotDuplicate() async throws {
        let rig = try await started()
        await rig.backend.server.loseNextReply()
        try await logNext(rig, rig.bench)

        await rig.store.flush()
        let stillQueued = await rig.store.outbox.count
        XCTAssertEqual(stillQueued, 1)
        XCTAssertEqual(rig.store.pendingWrites, 1)

        await rig.store.flush()
        let sends = await rig.backend.server.writes(to: "sets")
        XCTAssertEqual(sends.count, 2)
        XCTAssertEqual(sends[0].rowIDs, sends[1].rowIDs)
        XCTAssertEqual(sends[0].body, sends[1].body)
        let rows = await rig.backend.server.rowCount(in: "sets")
        XCTAssertEqual(rows, 1)
        let left = await rig.store.outbox.count
        XCTAssertEqual(left, 0)
    }

    @MainActor
    func testUndoBeforeSendingNeverReachesTheServer() async throws {
        let rig = try await started()
        rig.backend.online = false
        try await logNext(rig, rig.bench)
        await rig.store.flush()

        await rig.log.undoLast()
        let queued = await rig.store.outbox.count
        XCTAssertEqual(queued, 0)
        XCTAssertEqual(rig.store.detail?.sets, [])
        XCTAssertEqual(rig.bench.sets.map(\.status), [.next, .upcoming, .upcoming])
        XCTAssertNil(rig.log.undo)
        XCTAssertEqual(rig.log.undoCount, 1)

        rig.backend.online = true
        await rig.store.flush()
        let sends = await rig.backend.server.writes(to: "sets")
        XCTAssertEqual(sends, [])
    }

    @MainActor
    func testUndoAfterSendingDeletesTheSameRow() async throws {
        let rig = try await started()
        try await logNext(rig, rig.bench)
        await rig.store.flush()
        let insert = try XCTUnwrap(rig.log.undo?.write)

        await rig.log.undoLast()
        let queued = await rig.store.outbox.all
        XCTAssertEqual(queued.map(\.action), [.delete])
        XCTAssertEqual(queued.first?.rowIDs, insert.rowIDs)

        await rig.store.flush()
        let rows = await rig.backend.server.rowCount(in: "sets")
        XCTAssertEqual(rows, 0)
    }

    @MainActor
    func testUndoRestoresACorrectedSet() async throws {
        let rig = try await started()
        try await logNext(rig, rig.bench)
        let first = try XCTUnwrap(rig.store.detail?.sets.first)

        await rig.log.log(SetDraft(load: first.weight, reps: 3), setNumber: 1, in: rig.bench.id)
        XCTAssertEqual(rig.store.detail?.sets.first?.reps, 3)
        XCTAssertEqual(rig.store.detail?.sets.count, 1)
        let update = try XCTUnwrap(rig.log.undo?.write)
        XCTAssertEqual(update.action, .update)
        XCTAssertEqual(update.rowIDs, [first.id])

        await rig.log.undoLast()
        XCTAssertEqual(rig.store.detail?.sets.first?.reps, first.reps)
    }

    @MainActor
    func testRestStartsWithTheEnginesRestAndAlertsAtZero() async throws {
        let rig = try await started()
        let seconds = try XCTUnwrap(rig.bench.restSeconds)
        try await logNext(rig, rig.bench)

        XCTAssertEqual(rig.log.rest?.seconds, seconds)
        XCTAssertEqual(rig.log.rest?.endsAt, F.now.addingTimeInterval(TimeInterval(seconds)))
        XCTAssertEqual(rig.alerts.scheduled, [F.now.addingTimeInterval(TimeInterval(seconds))])
        XCTAssertEqual(rig.log.pill?.restEndsAt, rig.log.rest?.endsAt)

        rig.log.skipRest()
        XCTAssertNil(rig.log.rest)
        XCTAssertEqual(rig.alerts.cancelled, 1)
    }

    @MainActor
    func testNextTimeAppearsAfterTheLastSet() async throws {
        let rig = try await started()
        let engine = try XCTUnwrap(rig.store.engine)
        let benchID = rig.bench.id
        for _ in 0..<3 { try await logNext(rig, rig.bench) }

        let note = try XCTUnwrap(rig.log.nextTimes[benchID])
        let target = try XCTUnwrap(rig.store.detail?.exercises.first)
        let reps = try XCTUnwrap(target.targetReps)
        let afterToday = CoachEngine.LiftState(
            exerciseId: "ex-bench", primaryMuscle: "chest", equipment: "barbell", loadMode: .total,
            lastWeight: target.targetWeight, lastUnit: .kg, lastReps: [reps, reps, reps], lastFullReps: [reps, reps, reps],
            lastSets: 3, lastDate: F.today, stallCount: 0, floorMissCount: 0,
            lastWeightDelta: target.targetWeight.map { $0 - 60 }
        )
        let expected = try engine.nextTarget(slot: F.benchSlot, exercise: F.bench, state: afterToday,
                                             similar: rig.store.data?.liftState ?? [], rules: F.rules)
        XCTAssertEqual(note.weight, expected.weight)
        XCTAssertEqual(note.reps, expected.reps)
        XCTAssertEqual(rig.log.exercisesDoneCount, 1)
        XCTAssertEqual(rig.log.focused?.name, "Cable row")
    }

    @MainActor
    func testNoNextTimeBeforeTheLastSet() async throws {
        let rig = try await started()
        try await logNext(rig, rig.bench)
        XCTAssertTrue(rig.log.nextTimes.isEmpty)
        XCTAssertEqual(rig.log.exercisesDoneCount, 0)
    }

    @MainActor
    func testFinishWritesTheStatusAndMovesTheRotation() async throws {
        let rig = try await started()
        for _ in 0..<3 { try await logNext(rig, rig.bench) }
        for _ in 0..<2 { try await logNext(rig, rig.row) }
        XCTAssertTrue(rig.log.allFinished)
        XCTAssertNil(rig.log.rest)

        rig.clock.value = F.now.addingTimeInterval(52 * 60)
        await rig.log.beginFinish()
        var form = try XCTUnwrap(rig.log.finishForm)
        XCTAssertEqual(form.durationMin, "52")
        XCTAssertEqual(form.source, .clock)
        form.effort = "8"

        let saved = await rig.log.finish(form)
        XCTAssertTrue(saved)
        XCTAssertNil(rig.store.detail)
        XCTAssertEqual(rig.store.data?.rotation?.dayIndex, 1)
        XCTAssertEqual(rig.store.data?.rotation?.dayName, "Lower A")

        let queued = await rig.store.outbox.all
        let finish = try XCTUnwrap(queued.last)
        XCTAssertEqual(finish.table, "sessions")
        let body = try XCTUnwrap(finish.decodedBody(SessionFinish.self))
        XCTAssertEqual(body.status, "done")
        XCTAssertEqual(body.durationMin, 52)
        XCTAssertEqual(body.effort, 8)
        XCTAssertEqual(body.pain, "none")
    }

    @MainActor
    func testFinishWithOnlyTheSecondLiftIsPartial() async throws {
        let rig = try await started()
        try await logNext(rig, rig.row)
        await rig.log.beginFinish()
        let form = try XCTUnwrap(rig.log.finishForm)
        let saved = await rig.log.finish(form)
        XCTAssertTrue(saved)
        let queued = await rig.store.outbox.all
        let finish = try XCTUnwrap(queued.last?.decodedBody(SessionFinish.self))
        XCTAssertEqual(finish.status, "partial")
        XCTAssertEqual(rig.store.data?.rotation?.dayIndex, 0)
    }

    @MainActor
    func testFinishRefusesAnEffortOutsideTheScale() async throws {
        let rig = try await started()
        await rig.log.beginFinish()
        var form = try XCTUnwrap(rig.log.finishForm)
        form.effort = "11"
        let saved = await rig.log.finish(form)
        XCTAssertFalse(saved)
        XCTAssertEqual(rig.log.finishProblem, "Effort is from 1 to 10.")
        XCTAssertNotNil(rig.store.detail)
    }

    func testProjectionCountsARepeatAsAStall() {
        let previous = CoachEngine.LiftState(exerciseId: "ex-bench", lastWeight: 60, lastUnit: .kg,
                                             lastReps: [8, 8, 7], lastFullReps: [8, 8, 7], stallCount: 1)
        let sets = [8, 8, 7].enumerated().map { index, reps in
            SetRecord(id: "set-\(index)", sessionExerciseID: "x1", setNo: index + 1, weight: 60, unit: .kg, reps: reps)
        }
        let state = LiftStateProjection.after(sets: sets, date: F.today, exerciseID: "ex-bench", previous: previous, repMin: 6)
        XCTAssertEqual(state?.stallCount, 2)
        XCTAssertEqual(state?.lastWeightDelta, 0)
        XCTAssertEqual(state?.lastSets, 3)
        XCTAssertEqual(state?.lastDate, F.today)
    }

    func testProjectionCountsAFloorMissAtTheSameWeight() {
        let previous = CoachEngine.LiftState(exerciseId: "ex-bench", lastWeight: 60, lastUnit: .kg,
                                             lastReps: [6, 5, 5], lastFullReps: [6, 5, 5], stallCount: 0, floorMissCount: 1)
        let sets = [6, 5, 4].enumerated().map { index, reps in
            SetRecord(id: "set-\(index)", sessionExerciseID: "x1", setNo: index + 1, weight: 60, unit: .kg, reps: reps)
        }
        let state = LiftStateProjection.after(sets: sets, date: F.today, exerciseID: "ex-bench", previous: previous, repMin: 6)
        XCTAssertEqual(state?.floorMissCount, 2)
        XCTAssertEqual(state?.stallCount, 0)

        let heavier = sets.map { SetRecord(id: $0.id, sessionExerciseID: "x1", setNo: $0.setNo, weight: 62.5, unit: .kg, reps: $0.reps) }
        let moved = LiftStateProjection.after(sets: heavier, date: F.today, exerciseID: "ex-bench", previous: previous, repMin: 6)
        XCTAssertEqual(moved?.floorMissCount, 1)
        XCTAssertEqual(moved?.lastWeightDelta, 2.5)
    }
}
