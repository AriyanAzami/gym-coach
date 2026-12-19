import GymCoachCore
import XCTest
@testable import GymCoach

private typealias F = TrainingFixture

private struct StubLogHealthSource: HealthSource {
    var isAvailable = true
    let workouts: [StrengthWorkout]
    func requestAuthorization() async throws {}
    func preferredWeightUnit() async throws -> WeightUnit { .kg }
    func bodyMass(from start: Date, to end: Date) async throws -> [BodyMassReading] { [] }
    func latestStrengthWorkout(since: Date) async throws -> StrengthWorkout? { workouts.first }
    func strengthWorkouts(from start: Date, to end: Date) async throws -> [StrengthWorkout] { workouts }
}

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

    @MainActor
    func testLoggingRefusesToWriteWhenSessionClosedElsewhere() async throws {
        let rig = try await started()
        var closedSession = try XCTUnwrap(rig.store.detail?.session)
        closedSession.status = "done"
        rig.backend.data.sessions = [closedSession]

        await rig.store.load()
        XCTAssertFalse(rig.log.isSessionOpen)
        XCTAssertNil(rig.log.pill)

        await rig.log.log(rig.bench.target, setNumber: 1, in: rig.bench.id)
        XCTAssertEqual(rig.log.problem, "This session is already finished.")
        let queued = await rig.store.outbox.count
        XCTAssertEqual(queued, 0)
    }

    @MainActor
    func testLogDoesNotOfferUndoOrMutateStateWhenPersistenceFails() async throws {
        let blocker = FileManager.default.temporaryDirectory.appending(path: "log-blocker-\(UUID().uuidString)")
        try Data("not-a-directory".utf8).write(to: blocker)
        let unwritable = blocker.appending(path: "outbox.json")

        let backend = FakeTrainingBackend()
        let store = makeTrainingStore(backend, outbox: Outbox(fileURL: unwritable))
        await store.load()
        let session = SessionRecord(id: "s-1", date: F.today, blockID: "block-1", dayIndex: 0)
        let row = SessionExerciseRecord(id: "sx-1", sessionID: "s-1", slotID: "slot-bench", exerciseID: "ex-bench",
                                        position: 0, targetWeight: 62.5, targetUnit: .kg, targetReps: 6, targetSets: 3)
        store.begin(SessionDetail(session: session, exercises: [row]))
        let log = LogModel(store: store, alerts: FakeRestAlerts(), health: nil)

        await log.log(SetDraft(load: 62.5, reps: 6), setNumber: 1, in: "sx-1")
        XCTAssertNotNil(log.problem)
        XCTAssertNil(log.undo)
        XCTAssertEqual(store.detail?.sets, [])
    }

    @MainActor
    func testUndoIsOfferedOnlyAfterWriteIsQueued() async throws {
        let rig = try await started()
        try await logNext(rig, rig.bench)

        let undo = try XCTUnwrap(rig.log.undo)
        let queuedBeforeUndo = await rig.store.outbox.contains(undo.write.qid)
        XCTAssertTrue(queuedBeforeUndo)
        XCTAssertEqual(undo.revert.blocksGroup, true)
    }

    @MainActor
    func testCorrectingAPartialSetPreservesPartialAndSupportsToggling() async throws {
        let rig = try await started()
        let benchID = rig.bench.id

        await rig.log.log(SetDraft(load: 62.5, reps: 5, partial: true), setNumber: 1, in: benchID)
        XCTAssertEqual(rig.bench.sets.first?.draft.partial, true)
        let firstInsertPending = await rig.store.outbox.all
        let firstInsert = try XCTUnwrap(firstInsertPending.last?.decodedBody([SetInsert].self)?.first)
        XCTAssertTrue(firstInsert.partial)

        var corrected = try XCTUnwrap(rig.bench.sets.first?.draft)
        corrected.reps = 6
        await rig.log.log(corrected, setNumber: 1, in: benchID)
        let preservedUpdatePending = await rig.store.outbox.all
        let preservedUpdate = try XCTUnwrap(preservedUpdatePending.last?.decodedBody(SetUpdate.self))
        XCTAssertTrue(preservedUpdate.partial)
        XCTAssertEqual(preservedUpdate.reps, 6)

        corrected.partial = false
        await rig.log.log(corrected, setNumber: 1, in: benchID)
        let toggledUpdatePending = await rig.store.outbox.all
        let toggledUpdate = try XCTUnwrap(toggledUpdatePending.last?.decodedBody(SetUpdate.self))
        XCTAssertFalse(toggledUpdate.partial)
    }

    @MainActor
    func testSkipAndUnskipExerciseWriteDeviationNoteAndDeleteSets() async throws {
        let rig = try await started()
        let benchID = rig.bench.id
        try await logNext(rig, rig.bench)
        await rig.store.flush()
        XCTAssertEqual(rig.bench.loggedCount, 1)

        await rig.log.skipExercise(benchID)
        XCTAssertTrue(rig.bench.isSkipped)
        XCTAssertTrue(rig.bench.isFinished)
        XCTAssertEqual(rig.bench.loggedCount, 0)
        let queuedSkip = await rig.store.outbox.all
        XCTAssertEqual(queuedSkip.map(\.action), [.delete, .update])
        XCTAssertEqual(queuedSkip[0].table, "sets")
        XCTAssertEqual(queuedSkip[1].table, "session_exercises")
        let skipBody = try XCTUnwrap(queuedSkip[1].decodedBody(SessionExerciseDeviation.self))
        XCTAssertEqual(skipBody.deviationNote, SessionExerciseRecord.skippedNote)

        await rig.store.flush()
        await rig.log.unskipExercise(benchID)
        XCTAssertFalse(rig.bench.isSkipped)
        let unskipWritePending = await rig.store.outbox.all
        let unskipWrite = try XCTUnwrap(unskipWritePending.last)
        let unskipBody = try XCTUnwrap(unskipWrite.decodedBody(SessionExerciseDeviation.self))
        XCTAssertNil(unskipBody.deviationNote)
    }

    @MainActor
    func testRestSyncClearsRestAndCancelsNotificationWhenEndsAtPasses() async throws {
        let rig = try await started()
        let seconds = try XCTUnwrap(rig.bench.restSeconds)
        try await logNext(rig, rig.bench)
        XCTAssertNotNil(rig.log.rest)
        XCTAssertEqual(rig.alerts.cancelled, 0)

        rig.clock.value = F.now.addingTimeInterval(TimeInterval(seconds) + 2)
        rig.log.syncRest()
        XCTAssertNil(rig.log.rest)
        XCTAssertEqual(rig.log.restFinishedCount, 1)
        XCTAssertEqual(rig.alerts.cancelled, 1)
    }

    @MainActor
    func testFinishHealthMatchRejectsOtherDaysAndFlagsAmbiguousWorkouts() async throws {
        let morning = StrengthWorkout(
            start: TestData.at("2026-03-02T07:00:00Z"),
            end: TestData.at("2026-03-02T07:45:00Z"),
            duration: 2700,
            activeKilocalories: 260,
            basalKilocalories: 70,
            heartRates: [],
            effortScore: 6
        )
        let evening = StrengthWorkout(
            start: TestData.at("2026-03-02T17:25:00Z"),
            end: TestData.at("2026-03-02T18:15:00Z"),
            duration: 3000,
            activeKilocalories: 340,
            basalKilocalories: 80,
            heartRates: [],
            effortScore: 8
        )
        let oldSession = SessionRecord(id: "old", date: TestData.day("2026-02-27"), createdAt: "2026-02-27T17:00:00Z")
        XCTAssertEqual(WorkoutMatch.match(session: oldSession, workouts: [evening], now: F.now, timeZone: TestData.utc), .none)

        let todaySession = SessionRecord(id: "today", date: F.today, createdAt: "2026-03-02T17:30:00Z")
        XCTAssertEqual(
            WorkoutMatch.match(session: todaySession, workouts: [morning, evening], now: TestData.at("2026-03-02T18:20:00Z"), timeZone: TestData.utc),
            .matched(evening)
        )
        XCTAssertEqual(
            WorkoutMatch.match(session: todaySession, workouts: [morning], now: TestData.at("2026-03-02T18:20:00Z"), timeZone: TestData.utc),
            .ambiguous([morning])
        )

        let backend = FakeTrainingBackend()
        let clock = Box(TestData.at("2026-03-02T18:20:00Z"))
        let store = makeTrainingStore(backend, clock: clock)
        await store.load()
        store.begin(SessionDetail(session: todaySession))
        let log = LogModel(store: store, alerts: FakeRestAlerts(), health: StubLogHealthSource(workouts: [morning]))

        await log.beginFinish()
        var form = try XCTUnwrap(log.finishForm)
        XCTAssertEqual(form.source, .clock)
        XCTAssertEqual(form.healthCandidates, [morning])

        form.selectCandidate(morning)
        XCTAssertEqual(form.source, .health)
        XCTAssertEqual(form.activeCalories, "260")
        XCTAssertEqual(form.healthCandidates, [])
    }

    @MainActor
    func testDiscardFailedWriteRemovesItFromStore() async throws {
        let rig = try await started()
        try await logNext(rig, rig.bench)
        await rig.backend.server.rejectNext("violates check constraint")

        await rig.store.flush()
        XCTAssertEqual(rig.store.failedWrites, 1)
        let failed = try XCTUnwrap(rig.store.failedItems.first)

        await rig.store.discardWrite(failed.qid)
        XCTAssertEqual(rig.store.failedWrites, 0)
        XCTAssertTrue(rig.store.failedItems.isEmpty)
    }

    func testSetRowTapBehaviorAndVoiceOverDescription() {
        XCTAssertEqual(SetRow.tapAction(for: .next), .log)
        XCTAssertEqual(SetRow.tapAction(for: .upcoming), .adjust)
        XCTAssertEqual(SetRow.tapAction(for: .logged), .adjust)

        XCTAssertEqual(
            SetRow.accessibilityDescription(number: 2, target: SetDraft(load: 24, reps: 9), unit: .kg, status: .logged),
            "Set 2, 24 kilograms, 9 reps, Logged"
        )
        XCTAssertEqual(
            SetRow.accessibilityDescription(number: 3, target: SetDraft(load: 24, reps: 8, partial: true), unit: .kg, status: .upcoming),
            "Set 3, 24 kilograms, 8 reps, partial, Upcoming"
        )
    }
}
