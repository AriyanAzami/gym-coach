import GymCoachCore
import XCTest
@testable import GymCoach

private typealias F = TrainingFixture

final class WatchSyncTests: XCTestCase {
    @MainActor
    func testPlanBuilderPopulatesTargetsPerHandRestAndRealCuesOnly() async throws {
        var data = F.data()
        data.rules = F.json("""
        {
          "units": { "weight": "kg", "body": "kg" },
          "progression": {
            "scheme": "double",
            "increments": { "barbell": 2.5, "dumbbell": 2, "machine": 5, "cable": 2.5 },
            "increment_unit": "kg",
            "most_recent_entry_decides": true,
            "partials_count": false
          },
          "stall": { "sessions_to_trigger": 3, "interventions": ["move_earlier", "lengthen_rest"] },
          "deload": { "triggers": { "stalled_exercises": 2, "effort_above": 8 }, "backstop_weeks": 12, "set_factor": 0.5 },
          "session": { "rest_s": { "compound": 150, "isolation": 75 } },
          "opener": { "policy": "conservative", "label": "first exposure", "fraction_of_similar": 0.7 },
          "rotation": { "complete_fraction": 0.6 },
          "volume": { "min_weekly_sets": { "default": 10 } },
          "priority": ["chest", "back"]
        }
        """)
        let press = CoachEngine.Exercise(
            id: "ex-bench",
            name: "Bench press",
            equipment: "barbell",
            primaryMuscle: "chest",
            secondaryMuscles: ["triceps"],
            loadMode: .total,
            cues: "brace and pause",
            flag: "left shoulder: stop at 8"
        )
        let dbRow = CoachEngine.Exercise(
            id: "ex-row",
            name: "Dumbbell row",
            equipment: "dumbbell",
            primaryMuscle: "back",
            loadMode: .perHand
        )
        var benchSlot = F.benchSlot
        benchSlot.notes = "belt on"
        var rowSlot = F.rowSlot
        rowSlot.notes = nil

        data.exercises = [press, dbRow]
        data.slots = [benchSlot, rowSlot]
        data.liftState = [
            CoachEngine.LiftState(
                exerciseId: "ex-bench",
                primaryMuscle: "chest",
                equipment: "barbell",
                loadMode: .total,
                lastWeight: 60,
                lastUnit: .kg,
                lastReps: [7, 7, 7],
                lastFullReps: [7, 7, 7],
                lastSets: 3,
                lastDate: TestData.day("2026-02-26"),
                stallCount: 3,
                floorMissCount: 0
            ),
        ]
        data.sessions = [
            SessionRecord(
                id: "s-prev",
                date: TestData.day("2026-02-28"),
                blockID: "block-1",
                dayIndex: 1,
                kind: "training",
                status: "done",
                effort: 9,
                pain: "mild elbow tightness"
            ),
        ]

        let store = makeTrainingStore(FakeTrainingBackend(data: data))
        await store.load()
        let todayModel = TodayModel(store: store)
        let loaded = try XCTUnwrap(store.data)

        let plan = try XCTUnwrap(WatchPlanBuilder.build(
            data: loaded,
            state: todayModel.state,
            today: F.today,
            timeZone: TestData.utc,
            engine: store.engine
        ))

        XCTAssertEqual(plan.dayName, "Upper A")
        XCTAssertEqual(plan.date, F.today)
        XCTAssertEqual(plan.slots.count, 2)

        let first = plan.slots[0]
        XCTAssertEqual(first.exerciseName, "Bench press")
        XCTAssertEqual(first.sets, 3)
        XCTAssertEqual(first.targetReps, 8)
        XCTAssertEqual(first.targetLoad, 60)
        XCTAssertEqual(first.targetUnit, .kg)
        XCTAssertEqual(first.loadStep, 2.5, "the Watch steps the weight by the rules increment for barbell")
        XCTAssertFalse(first.perHand)
        XCTAssertEqual(first.restSeconds, 150)
        XCTAssertEqual(first.doCues, ["brace and pause", "belt on"])
        XCTAssertEqual(first.dontCues, ["left shoulder: stop at 8", "move_earlier"])

        let second = plan.slots[1]
        XCTAssertEqual(second.exerciseName, "Dumbbell row")
        XCTAssertTrue(second.perHand)
        XCTAssertEqual(second.restSeconds, 90)
        XCTAssertEqual(second.doCues, [])
        XCTAssertEqual(second.dontCues, [], "opener label is not a warning and no cues should be invented")

        XCTAssertTrue(plan.sessionWarnings.contains(where: { $0.contains("Deload due") }))
        XCTAssertTrue(plan.sessionWarnings.contains(where: { $0.contains("mild elbow tightness") }))
    }

    @MainActor
    func testPlanBuilderIgnoresNonePainAndDeduplicatesCues() async throws {
        var data = F.data()
        var bench = F.bench
        bench.cues = "slow lowering"
        var slot = F.benchSlot
        slot.notes = "slow lowering"
        data.exercises = [bench, F.row]
        data.slots = [slot, F.rowSlot]
        data.sessions = [
            SessionRecord(
                id: "s-prev",
                date: TestData.day("2026-02-28"),
                blockID: "block-1",
                dayIndex: 1,
                kind: "training",
                status: "done",
                pain: "none"
            ),
        ]

        let store = makeTrainingStore(FakeTrainingBackend(data: data))
        await store.load()
        let todayModel = TodayModel(store: store)
        let plan = try XCTUnwrap(WatchPlanBuilder.build(
            data: try XCTUnwrap(store.data),
            state: todayModel.state,
            today: F.today,
            timeZone: TestData.utc
        ))

        XCTAssertEqual(plan.slots[0].doCues, ["slow lowering"])
        XCTAssertEqual(plan.slots[0].dontCues, [])
        XCTAssertEqual(plan.sessionWarnings, [])
    }

    @MainActor
    func testReceivingWatchSummaryWithOpenSessionEnqueuesWithoutDuplicates() async throws {
        let backend = FakeTrainingBackend()
        let store = makeTrainingStore(backend)
        await store.load()
        let todayModel = TodayModel(store: store)
        let sessionIDValue = await todayModel.start()
        let sessionID = try XCTUnwrap(sessionIDValue)
        await store.flush()

        let inbox = WatchSessionInbox(fileURL: nil)
        let summary = WatchSessionSummary(
            id: "watch-run-1",
            date: F.today,
            dayIndex: 0,
            dayName: "Upper A",
            startedAt: F.now,
            endedAt: F.now.addingTimeInterval(35 * 60),
            completedSets: [
                WatchCompletedSet(
                    id: "00000000-0000-4000-8000-00000000a001",
                    slotPosition: 0,
                    slotID: "slot-bench",
                    exerciseID: "ex-bench",
                    exerciseName: "Bench press",
                    setNumber: 1,
                    weight: 62.5,
                    unit: .kg,
                    reps: 6,
                    completedAt: F.now.addingTimeInterval(120)
                ),
                WatchCompletedSet(
                    id: "00000000-0000-4000-8000-00000000a002",
                    slotPosition: 0,
                    slotID: "slot-bench",
                    exerciseID: "ex-bench",
                    exerciseName: "Bench press",
                    setNumber: 2,
                    weight: 62.5,
                    unit: .kg,
                    reps: 7,
                    completedAt: F.now.addingTimeInterval(300)
                ),
            ],
            workout: WorkoutSummary(durationMin: 35, activeCalories: 240, avgHR: 124, peakHR: 158)
        )

        let firstOutcome = await inbox.receive(summary, store: store)
        XCTAssertEqual(firstOutcome, .imported(insertedCount: 2, sessionID: sessionID))
        XCTAssertTrue(inbox.pendingSummaries.isEmpty)
        XCTAssertEqual(store.detail?.sets.count, 2)

        let queued = await store.outbox.all
        XCTAssertEqual(queued.count, 2, "one outbox write per Watch set")
        XCTAssertTrue(queued.allSatisfy { $0.table == "sets" && $0.action == .insert && $0.groupID == sessionID })
        let insertedRows = queued.flatMap { $0.decodedBody([SetInsert].self) ?? [] }
        XCTAssertEqual(insertedRows.map(\.id), [
            "00000000-0000-4000-8000-00000000a001",
            "00000000-0000-4000-8000-00000000a002",
        ])
        XCTAssertEqual(insertedRows.map(\.reps), [6, 7])

        // Resending the same summary must be a complete no-op.
        let resendOutcome = await inbox.receive(summary, store: store)
        XCTAssertEqual(resendOutcome, .alreadyHandled)
        let countAfterResend = await store.outbox.count
        XCTAssertEqual(countAfterResend, 2)

        // A new summary whose sets reuse the same set ids is still a duplicate.
        var sameSetIDs = summary
        sameSetIDs.id = "watch-run-1-again"
        let sameSetsOutcome = await inbox.receive(sameSetIDs, store: store)
        XCTAssertEqual(sameSetsOutcome, .imported(insertedCount: 0, sessionID: sessionID))
        let countAfterSameSets = await store.outbox.count
        XCTAssertEqual(countAfterSameSets, 2)

        // Different sets at already-taken numbers are added after them, never dropped.
        var differentID = summary
        differentID.id = "watch-run-2"
        differentID.completedSets[0].id = "00000000-0000-4000-8000-00000000b001"
        differentID.completedSets[1].id = "00000000-0000-4000-8000-00000000b002"
        let overlapOutcome = await inbox.receive(differentID, store: store)
        XCTAssertEqual(overlapOutcome, .imported(insertedCount: 2, sessionID: sessionID))
        let afterOverlap = await store.outbox.all
        XCTAssertEqual(afterOverlap.count, 4)
        let appended = afterOverlap.flatMap { $0.decodedBody([SetInsert].self) ?? [] }
            .filter { $0.id.hasSuffix("b001") || $0.id.hasSuffix("b002") }
        XCTAssertEqual(appended.map(\.setNo), [3, 4])
        XCTAssertEqual(inbox.lastNotice, "2 Watch sets were added after your phone sets.")

        // Re-sending the same sets changes nothing and keeps the notice until it is dismissed.
        var again = differentID
        again.id = "watch-run-2-again"
        let againOutcome = await inbox.receive(again, store: store)
        XCTAssertEqual(againOutcome, .imported(insertedCount: 0, sessionID: sessionID))
        XCTAssertEqual(inbox.lastNotice, "2 Watch sets were added after your phone sets.")
        inbox.dismissNotice()
        XCTAssertNil(inbox.lastNotice)

        await store.flush()
        let serverSetRows = await backend.server.rowCount(in: "sets")
        XCTAssertEqual(serverSetRows, 4)
    }

    @MainActor
    func testReceivingWatchSummaryWithoutOpenSessionWaitsForConfirmationAndPrefillsFinish() async throws {
        let inboxFile = FileManager.default.temporaryDirectory
            .appending(path: "watch-inbox-\(UUID().uuidString)")
            .appending(path: "inbox.json")
        let backend = FakeTrainingBackend()
        let store = makeTrainingStore(backend)
        await store.load()
        let todayModel = TodayModel(store: store)

        let summary = WatchSessionSummary(
            id: "watch-run-pending",
            date: F.today,
            dayIndex: 0,
            dayName: "Upper A",
            startedAt: F.now,
            endedAt: F.now.addingTimeInterval(40 * 60),
            completedSets: [
                WatchCompletedSet(
                    id: "00000000-0000-4000-8000-00000000c001",
                    slotPosition: 0,
                    slotID: "slot-bench",
                    exerciseID: "ex-bench",
                    exerciseName: "Bench press",
                    setNumber: 1,
                    weight: 62.5,
                    unit: .kg,
                    reps: 6,
                    completedAt: F.now.addingTimeInterval(180)
                ),
            ],
            workout: WorkoutSummary(durationMin: 40, activeCalories: 295, avgHR: 126, peakHR: 161)
        )

        let inbox = WatchSessionInbox(fileURL: inboxFile)
        let outcome = await inbox.receive(summary, store: store)
        XCTAssertEqual(outcome, .queuedForConfirmation)
        XCTAssertEqual(inbox.pendingSummaries.count, 1)
        let queuedBeforeConfirm = await store.outbox.count
        XCTAssertEqual(queuedBeforeConfirm, 0)

        // Resend while pending does not duplicate the card.
        _ = await inbox.receive(summary, store: store)
        XCTAssertEqual(inbox.pendingSummaries.count, 1)

        // Persisted across relaunch.
        let reloadedInbox = WatchSessionInbox(fileURL: inboxFile)
        XCTAssertEqual(reloadedInbox.pendingSummaries.map(\.id), ["watch-run-pending"])

        let inserted = await reloadedInbox.confirm("watch-run-pending", today: todayModel, store: store)
        XCTAssertEqual(inserted, 1)
        XCTAssertTrue(reloadedInbox.pendingSummaries.isEmpty)
        XCTAssertEqual(store.detail?.sets.count, 1)

        let log = LogModel(
            store: store,
            alerts: FakeRestAlerts(),
            health: nil,
            watchWorkout: { date in reloadedInbox.workoutSummary(for: date, userID: store.currentUserID) }
        )
        await log.beginFinish()
        let form = try XCTUnwrap(log.finishForm)
        XCTAssertEqual(form.durationMin, "40")
        XCTAssertEqual(form.activeCalories, "295")
        XCTAssertEqual(form.avgHR, "126")
        XCTAssertEqual(form.peakHR, "161")
    }

    @MainActor
    func testDismissingPendingWatchSummaryBlocksResend() async {
        let store = makeTrainingStore(FakeTrainingBackend())
        await store.load()
        let inbox = WatchSessionInbox(fileURL: nil)
        let summary = WatchSessionSummary(
            id: "watch-dismiss-1",
            date: F.today,
            dayIndex: 0,
            dayName: "Upper A",
            startedAt: F.now,
            endedAt: F.now.addingTimeInterval(1200),
            completedSets: [],
            workout: WorkoutSummary(durationMin: 20)
        )

        let queued = await inbox.receive(summary, store: store)
        XCTAssertEqual(queued, .queuedForConfirmation)
        inbox.dismiss("watch-dismiss-1")
        XCTAssertTrue(inbox.pendingSummaries.isEmpty)

        let resent = await inbox.receive(summary, store: store)
        XCTAssertEqual(resent, .alreadyHandled)
        XCTAssertTrue(inbox.pendingSummaries.isEmpty)
    }

    @MainActor
    func testConcurrentDuplicateDeliveriesOnlyEnqueueOnce() async throws {
        let backend = FakeTrainingBackend()
        let store = makeTrainingStore(backend)
        await store.load()
        let todayModel = TodayModel(store: store)
        let sessionIDValue = await todayModel.start()
        let sessionID = try XCTUnwrap(sessionIDValue)
        await store.flush()

        let inbox = WatchSessionInbox(fileURL: nil)
        let summary = WatchSessionSummary(
            id: "watch-concurrent-1",
            date: F.today,
            dayIndex: 0,
            dayName: "Upper A",
            startedAt: F.now,
            endedAt: F.now.addingTimeInterval(30 * 60),
            completedSets: [
                WatchCompletedSet(
                    id: "00000000-0000-4000-8000-00000000d001",
                    slotPosition: 0,
                    slotID: "slot-bench",
                    exerciseID: "ex-bench",
                    exerciseName: "Bench press",
                    setNumber: 1,
                    weight: 62.5,
                    unit: .kg,
                    reps: 6,
                    completedAt: F.now.addingTimeInterval(120)
                ),
                WatchCompletedSet(
                    id: "00000000-0000-4000-8000-00000000d002",
                    slotPosition: 0,
                    slotID: "slot-bench",
                    exerciseID: "ex-bench",
                    exerciseName: "Bench press",
                    setNumber: 2,
                    weight: 62.5,
                    unit: .kg,
                    reps: 6,
                    completedAt: F.now.addingTimeInterval(240)
                ),
            ],
            workout: WorkoutSummary(durationMin: 30),
            sessionID: sessionID
        )

        let firstTask = Task { @MainActor in
            await inbox.receive(summary, store: store)
        }
        let secondTask = Task { @MainActor in
            await inbox.receive(summary, store: store)
        }
        let outcomes = await [firstTask.value, secondTask.value]

        XCTAssertTrue(outcomes.contains(.imported(insertedCount: 2, sessionID: sessionID)))
        XCTAssertTrue(outcomes.contains(.alreadyHandled))
        XCTAssertEqual(store.detail?.sets.count, 2)
        let queued = await store.outbox.all
        XCTAssertEqual(queued.count, 2)
        XCTAssertTrue(inbox.hasDurablyRecorded(summary.id))

        await store.flush()
        let serverSetRows = await backend.server.rowCount(in: "sets")
        XCTAssertEqual(serverSetRows, 2)
    }

    @MainActor
    func testUnmatchedWatchSetsKeepSummaryPendingAndDoNotAttachWrongExercise() async throws {
        let backend = FakeTrainingBackend()
        let store = makeTrainingStore(backend)
        await store.load()
        let todayModel = TodayModel(store: store)
        _ = await todayModel.start()
        await store.flush()

        let inbox = WatchSessionInbox(fileURL: nil)
        let summary = WatchSessionSummary(
            id: "watch-unmatched-1",
            date: F.today,
            dayIndex: 0,
            dayName: "Upper A",
            startedAt: F.now,
            endedAt: F.now.addingTimeInterval(25 * 60),
            completedSets: [
                WatchCompletedSet(
                    id: "00000000-0000-4000-8000-00000000e001",
                    slotPosition: 0,
                    slotID: "slot-bench",
                    exerciseID: "ex-bench",
                    exerciseName: "Bench press",
                    setNumber: 1,
                    weight: 62.5,
                    unit: .kg,
                    reps: 6,
                    completedAt: F.now.addingTimeInterval(120)
                ),
                WatchCompletedSet(
                    id: "00000000-0000-4000-8000-00000000e002",
                    slotPosition: 0,
                    slotID: "slot-squat",
                    exerciseID: "ex-squat",
                    exerciseName: "Back squat",
                    setNumber: 1,
                    weight: 100,
                    unit: .kg,
                    reps: 5,
                    completedAt: F.now.addingTimeInterval(240)
                ),
            ],
            workout: WorkoutSummary(durationMin: 25)
        )

        let outcome = await inbox.receive(summary, store: store)
        XCTAssertEqual(outcome, .queuedForConfirmation)
        XCTAssertEqual(inbox.pendingSummaries.map(\.id), ["watch-unmatched-1"])
        XCTAssertNotNil(inbox.lastError)
        XCTAssertEqual(store.detail?.sets.count, 1)
        XCTAssertEqual(store.detail?.sets.first?.id, "00000000-0000-4000-8000-00000000e001")

        // Must not be marked processed, so a resend stays pending rather than returning alreadyHandled.
        let retryOutcome = await inbox.receive(summary, store: store)
        XCTAssertEqual(retryOutcome, .queuedForConfirmation)
        XCTAssertEqual(inbox.pendingSummaries.map(\.id), ["watch-unmatched-1"])
    }

    @MainActor
    func testSkippedExerciseKeepsSummaryPendingUntilUnskipped() async throws {
        let backend = FakeTrainingBackend()
        let store = makeTrainingStore(backend)
        await store.load()
        let todayModel = TodayModel(store: store)
        _ = await todayModel.start()
        let log = LogModel(store: store, alerts: FakeRestAlerts(), health: nil)
        let rowID = try XCTUnwrap(store.detail?.exercises.first(where: { $0.slotID == "slot-row" })?.id)
        await log.skipExercise(rowID)
        await store.flush()

        let inbox = WatchSessionInbox(fileURL: nil)
        let summary = WatchSessionSummary(
            id: "watch-skipped-1",
            date: F.today,
            dayIndex: 0,
            dayName: "Upper A",
            startedAt: F.now,
            endedAt: F.now.addingTimeInterval(25 * 60),
            completedSets: [
                WatchCompletedSet(
                    id: "00000000-0000-4000-8000-00000000f001",
                    slotPosition: 0,
                    slotID: "slot-bench",
                    exerciseID: "ex-bench",
                    exerciseName: "Bench press",
                    setNumber: 1,
                    weight: 62.5,
                    unit: .kg,
                    reps: 6,
                    completedAt: F.now.addingTimeInterval(120)
                ),
                WatchCompletedSet(
                    id: "00000000-0000-4000-8000-00000000f002",
                    slotPosition: 1,
                    slotID: "slot-row",
                    exerciseID: "ex-row",
                    exerciseName: "Cable row",
                    setNumber: 1,
                    weight: 45,
                    unit: .kg,
                    reps: 10,
                    completedAt: F.now.addingTimeInterval(240)
                ),
            ],
            workout: WorkoutSummary(durationMin: 25)
        )

        let first = await inbox.receive(summary, store: store)
        XCTAssertEqual(first, .queuedForConfirmation)
        XCTAssertEqual(inbox.pendingSummaries.map(\.id), ["watch-skipped-1"])
        XCTAssertNotNil(inbox.lastError)
        XCTAssertEqual(store.detail?.sets.count, 1)

        await log.unskipExercise(rowID)
        let confirmed = await inbox.confirm("watch-skipped-1", today: todayModel, store: store)
        XCTAssertEqual(confirmed, 1)
        XCTAssertTrue(inbox.pendingSummaries.isEmpty)
        XCTAssertNil(inbox.lastError)
        XCTAssertEqual(store.detail?.sets.count, 2)

        let afterDone = await inbox.receive(summary, store: store)
        XCTAssertEqual(afterDone, .alreadyHandled)
    }

    @MainActor
    func testConfirmRefusesClosedTodaySessionAndNeverStartsDuplicateSession() async throws {
        let backend = FakeTrainingBackend()
        let store = makeTrainingStore(backend)
        await store.load()
        let todayModel = TodayModel(store: store)
        let startedIDValue = await todayModel.start()
        let startedID = try XCTUnwrap(startedIDValue)
        let log = LogModel(store: store, alerts: FakeRestAlerts(), health: nil)
        await log.beginFinish()
        let form = try XCTUnwrap(log.finishForm)
        let finished = await log.finish(form)
        XCTAssertTrue(finished)
        await store.flush()

        let inbox = WatchSessionInbox(fileURL: nil)
        let summary = WatchSessionSummary(
            id: "watch-closed-today",
            date: F.today,
            dayIndex: 0,
            dayName: "Upper A",
            startedAt: F.now,
            endedAt: F.now.addingTimeInterval(20 * 60),
            completedSets: [
                WatchCompletedSet(
                    id: "00000000-0000-4000-8000-00000000f101",
                    slotPosition: 0,
                    slotID: "slot-bench",
                    exerciseID: "ex-bench",
                    exerciseName: "Bench press",
                    setNumber: 1,
                    weight: 62.5,
                    unit: .kg,
                    reps: 6,
                    completedAt: F.now.addingTimeInterval(120)
                ),
            ],
            workout: WorkoutSummary(durationMin: 20),
            sessionID: startedID
        )

        let outcome = await inbox.receive(summary, store: store)
        XCTAssertEqual(outcome, .queuedForConfirmation)

        let inserted = await inbox.confirm(summary.id, today: todayModel, store: store)
        XCTAssertEqual(inserted, 0)
        XCTAssertEqual(inbox.pendingSummaries.map(\.id), [summary.id])
        XCTAssertNotNil(inbox.lastError)
        XCTAssertEqual(store.data?.sessions.count, 1)
        XCTAssertNil(store.detail)
    }

    @MainActor
    func testConfirmNeverImportsYesterdaySummaryIntoTodayOrStartsWrongDate() async throws {
        let backend = FakeTrainingBackend()
        let store = makeTrainingStore(backend)
        await store.load()
        let todayModel = TodayModel(store: store)
        _ = await todayModel.start()
        await store.flush()

        let yesterday = F.today.adding(days: -1)
        let inbox = WatchSessionInbox(fileURL: nil)
        let summary = WatchSessionSummary(
            id: "watch-yesterday-1",
            date: yesterday,
            dayIndex: 0,
            dayName: "Upper A",
            startedAt: F.now.addingTimeInterval(-86_400),
            endedAt: F.now.addingTimeInterval(-84_600),
            completedSets: [
                WatchCompletedSet(
                    id: "00000000-0000-4000-8000-00000000f201",
                    slotPosition: 0,
                    slotID: "slot-bench",
                    exerciseID: "ex-bench",
                    exerciseName: "Bench press",
                    setNumber: 1,
                    weight: 60,
                    unit: .kg,
                    reps: 8,
                    completedAt: F.now.addingTimeInterval(-85_800)
                ),
            ],
            workout: WorkoutSummary(durationMin: 30)
        )

        let outcome = await inbox.receive(summary, store: store)
        XCTAssertEqual(outcome, .queuedForConfirmation)

        let insertedIntoOpenToday = await inbox.confirm(summary.id, today: todayModel, store: store)
        XCTAssertEqual(insertedIntoOpenToday, 0)
        XCTAssertEqual(inbox.pendingSummaries.map(\.id), [summary.id])
        XCTAssertNotNil(inbox.lastError)
        XCTAssertEqual(store.detail?.sets.count, 0)

        // Closing Log so store.detail is nil must also refuse to start today for yesterday's summary.
        store.close()
        let insertedWhenClosed = await inbox.confirm(summary.id, today: todayModel, store: store)
        XCTAssertEqual(insertedWhenClosed, 0)
        XCTAssertEqual(inbox.pendingSummaries.map(\.id), [summary.id])
        XCTAssertEqual(store.data?.sessions.count, 1)
    }

    @MainActor
    func testConfirmTodaySummaryDoesNotAttachToYesterdaysOpenSession() async throws {
        let yesterday = F.today.adding(days: -1)
        let oldSession = SessionRecord(id: "s-yesterday", date: yesterday, blockID: "block-1", dayIndex: 0)
        var data = F.data()
        data.sessions = [oldSession]

        let backend = FakeTrainingBackend(data: data)
        backend.sessionDetails["s-yesterday"] = SessionDetail(
            session: oldSession,
            exercises: [
                SessionExerciseRecord(
                    id: "sx-old-bench",
                    sessionID: "s-yesterday",
                    slotID: "slot-bench",
                    exerciseID: "ex-bench",
                    position: 0,
                    targetWeight: 60,
                    targetUnit: .kg,
                    targetReps: 8,
                    targetSets: 3
                ),
            ]
        )

        let store = makeTrainingStore(backend)
        await store.load()
        await store.open("s-yesterday")
        XCTAssertEqual(store.detail?.session.id, "s-yesterday")

        let todayModel = TodayModel(store: store)
        let inbox = WatchSessionInbox(fileURL: nil)
        let summary = WatchSessionSummary(
            id: "watch-today-vs-yesterday",
            date: F.today,
            dayIndex: 0,
            dayName: "Upper A",
            startedAt: F.now,
            endedAt: F.now.addingTimeInterval(20 * 60),
            completedSets: [
                WatchCompletedSet(
                    id: "00000000-0000-4000-8000-00000000f301",
                    slotPosition: 0,
                    slotID: "slot-bench",
                    exerciseID: "ex-bench",
                    exerciseName: "Bench press",
                    setNumber: 1,
                    weight: 62.5,
                    unit: .kg,
                    reps: 6,
                    completedAt: F.now.addingTimeInterval(120)
                ),
            ],
            workout: WorkoutSummary(durationMin: 20)
        )

        let receiveOutcome = await inbox.receive(summary, store: store)
        XCTAssertEqual(receiveOutcome, .queuedForConfirmation)
        XCTAssertEqual(store.detail?.session.id, "s-yesterday")
        XCTAssertEqual(store.detail?.sets.count, 0)

        let inserted = await inbox.confirm(summary.id, today: todayModel, store: store)
        XCTAssertEqual(inserted, 1)
        XCTAssertTrue(inbox.pendingSummaries.isEmpty)
        XCTAssertEqual(store.detail?.session.date, F.today)
        XCTAssertNotEqual(store.detail?.session.id, "s-yesterday")
        XCTAssertEqual(store.detail?.sets.count, 1)
    }

    @MainActor
    func testConfirmRespectsExplicitClosedSessionID() async throws {
        let closedToday = SessionRecord(
            id: "s-closed-target",
            date: F.today,
            blockID: "block-1",
            dayIndex: 0,
            kind: "training",
            status: "done"
        )
        let otherOpenToday = SessionRecord(
            id: "s-other-open",
            date: F.today,
            blockID: "block-1",
            dayIndex: 0,
            kind: "training",
            status: "planned"
        )
        var data = F.data()
        data.sessions = [closedToday, otherOpenToday]

        let backend = FakeTrainingBackend(data: data)
        backend.sessionDetails["s-other-open"] = SessionDetail(
            session: otherOpenToday,
            exercises: [
                SessionExerciseRecord(
                    id: "sx-other-bench",
                    sessionID: "s-other-open",
                    slotID: "slot-bench",
                    exerciseID: "ex-bench",
                    position: 0,
                    targetWeight: 62.5,
                    targetUnit: .kg,
                    targetReps: 6,
                    targetSets: 3
                ),
            ]
        )

        let store = makeTrainingStore(backend)
        await store.load()
        await store.open("s-other-open")
        let todayModel = TodayModel(store: store)
        let inbox = WatchSessionInbox(fileURL: nil)

        let summary = WatchSessionSummary(
            id: "watch-explicit-closed",
            date: F.today,
            dayIndex: 0,
            dayName: "Upper A",
            startedAt: F.now,
            endedAt: F.now.addingTimeInterval(20 * 60),
            completedSets: [
                WatchCompletedSet(
                    id: "00000000-0000-4000-8000-00000000f401",
                    slotPosition: 0,
                    slotID: "slot-bench",
                    exerciseID: "ex-bench",
                    exerciseName: "Bench press",
                    setNumber: 1,
                    weight: 62.5,
                    unit: .kg,
                    reps: 6,
                    completedAt: F.now.addingTimeInterval(120)
                ),
            ],
            workout: WorkoutSummary(durationMin: 20),
            sessionID: "s-closed-target"
        )

        let receiveOutcome = await inbox.receive(summary, store: store)
        XCTAssertEqual(receiveOutcome, .queuedForConfirmation)

        let inserted = await inbox.confirm(summary.id, today: todayModel, store: store)
        XCTAssertEqual(inserted, 0)
        XCTAssertEqual(inbox.pendingSummaries.map(\.id), [summary.id])
        XCTAssertNotNil(inbox.lastError)
        XCTAssertEqual(store.detail?.sets.count, 0)
    }
}
