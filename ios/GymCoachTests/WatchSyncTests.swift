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
            timeZone: TestData.utc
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
        XCTAssertEqual(queued.count, 1)
        XCTAssertEqual(queued[0].table, "sets")
        XCTAssertEqual(queued[0].action, .insert)
        XCTAssertEqual(queued[0].groupID, sessionID)
        let insertedRows = try XCTUnwrap(queued[0].decodedBody([SetInsert].self))
        XCTAssertEqual(insertedRows.map(\.id), [
            "00000000-0000-4000-8000-00000000a001",
            "00000000-0000-4000-8000-00000000a002",
        ])
        XCTAssertEqual(insertedRows.map(\.reps), [6, 7])

        // Resending the same summary must be a complete no-op.
        let resendOutcome = await inbox.receive(summary, store: store)
        XCTAssertEqual(resendOutcome, .alreadyHandled)
        let countAfterResend = await store.outbox.count
        XCTAssertEqual(countAfterResend, 1)

        // Even a new summary ID carrying already-logged set numbers must not duplicate.
        var differentID = summary
        differentID.id = "watch-run-2"
        differentID.completedSets[0].id = "00000000-0000-4000-8000-00000000b001"
        differentID.completedSets[1].id = "00000000-0000-4000-8000-00000000b002"
        let overlapOutcome = await inbox.receive(differentID, store: store)
        XCTAssertEqual(overlapOutcome, .imported(insertedCount: 0, sessionID: sessionID))
        let countAfterOverlap = await store.outbox.count
        XCTAssertEqual(countAfterOverlap, 1)

        await store.flush()
        let serverSetRows = await backend.server.rowCount(in: "sets")
        XCTAssertEqual(serverSetRows, 2)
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
            watchWorkout: { date in reloadedInbox.workoutSummary(for: date) }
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
}
