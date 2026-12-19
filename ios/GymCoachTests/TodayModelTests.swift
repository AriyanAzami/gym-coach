import GymCoachCore
import XCTest
@testable import GymCoach

private typealias F = TrainingFixture

final class TodayModelTests: XCTestCase {
    @MainActor
    private func loaded(_ data: TrainingData = F.data()) async -> (TodayModel, TrainingStore, FakeTrainingBackend) {
        let backend = FakeTrainingBackend(data: data)
        let store = makeTrainingStore(backend)
        await store.load()
        return (TodayModel(store: store), store, backend)
    }

    private struct NoPlan: Error {
        let content: TodayContent
    }

    @MainActor
    private func todayPlan(_ model: TodayModel) throws -> TodayPlan {
        guard case .plan(let plan) = model.state.content else { throw NoPlan(content: model.state.content) }
        return plan
    }

    @MainActor
    func testThePlanIsTheEnginesPlanForTheRotationDay() async throws {
        let (model, store, _) = await loaded()
        let engine = try XCTUnwrap(store.engine)
        let plan = try todayPlan(model)

        let expected = try engine.plan(day: F.upper, slots: F.data().slots, exercises: F.data().exercises,
                                       states: F.data().liftState, rules: F.rules)
        XCTAssertEqual(plan.plan, expected)
        XCTAssertEqual(plan.name, "Upper A")
        XCTAssertEqual(plan.exercises.map(\.exerciseId), ["ex-bench", "ex-row"])
        XCTAssertEqual(plan.setCount, 5)
        XCTAssertEqual(model.startTitle, "Start Upper A")
    }

    @MainActor
    func testTheRotationPicksTheDay() async throws {
        var data = F.data()
        data.rotation = RotationRecord(blockID: "block-1", dayIndex: 1, dayID: "day-b", dayName: "Lower A")
        let (model, _, _) = await loaded(data)
        XCTAssertEqual(try todayPlan(model).name, "Lower A")
        XCTAssertEqual(model.startTitle, "Start Lower A")
    }

    @MainActor
    func testVolumeCountsMusclesAtTheRulesMinimum() async throws {
        let (model, _, _) = await loaded()
        XCTAssertEqual(try todayPlan(model).volume, VolumeSummary(onTarget: 1, total: 2))
    }

    @MainActor
    func testEmptyStates() async {
        var noRules = F.data()
        noRules.rules = nil
        var noBlock = F.data()
        noBlock.activeBlock = nil
        var noDays = F.data()
        noDays.days = []
        var noSlots = F.data()
        noSlots.slots = []

        let cases: [(TrainingData, TodayEmpty)] = [
            (noRules, .noRules),
            (noBlock, .noBlock),
            (noDays, .noDays),
            (noSlots, .noExercises(dayName: "Upper A")),
        ]
        for (data, expected) in cases {
            let (model, _, _) = await loaded(data)
            XCTAssertEqual(model.state.content, .empty(expected))
            XCTAssertNil(model.startTitle)
        }
    }

    @MainActor
    func testLoadingThenFailure() async {
        let backend = FakeTrainingBackend()
        backend.loadError = SupabaseError.transport("The Internet connection appears to be offline.")
        let store = makeTrainingStore(backend)
        let model = TodayModel(store: store)
        XCTAssertEqual(model.state.content, .loading)

        await store.load()
        guard case .failed(let message, let offersReload) = model.state.content else {
            return XCTFail("\(model.state.content)")
        }
        XCTAssertTrue(message.contains("Could not reach the server"), message)
        XCTAssertFalse(offersReload)
        XCTAssertNil(model.startTitle)
    }

    @MainActor
    func testAnExpiredWebSessionOffersAReload() async {
        let backend = FakeTrainingBackend()
        backend.loadError = SessionBridgeError.sessionExpired
        let store = makeTrainingStore(backend)
        await store.load()
        guard case .failed(_, let offersReload) = TodayModel(store: store).state.content else { return XCTFail() }
        XCTAssertTrue(offersReload)
    }

    @MainActor
    func testARefreshThatFailsKeepsThePlan() async throws {
        let (model, store, backend) = await loaded()
        backend.loadError = SupabaseError.transport("timed out")
        await store.load()
        XCTAssertEqual(try todayPlan(model).name, "Upper A")
        XCTAssertNotNil(store.staleMessage)
    }

    @MainActor
    func testBannersForAnUnfinishedSessionAndARestWindow() async {
        var data = F.data()
        data.sessions = [SessionRecord(id: "old-session", date: TestData.day("2026-02-27"), blockID: "block-1", dayIndex: 1)]
        data.availability = [AvailabilityRow(id: "w1", startsOn: TestData.day("2026-03-01"), endsOn: TestData.day("2026-03-04"),
                                             sessionsPerWeek: nil, maxSessionMin: nil, reason: "Travel")]
        let (model, _, _) = await loaded(data)
        let banners = model.state.banners
        XCTAssertEqual(banners.map(\.id), ["unfinished", "rest"])
        XCTAssertEqual(banners[0].action, .finish(sessionID: "old-session"))
        XCTAssertEqual(banners[1].message, "Travel")
    }

    @MainActor
    func testStartWritesTheSessionAndFrozenTargets() async throws {
        let (model, store, backend) = await loaded()
        let plan = try todayPlan(model)

        let started = await model.start()
        let sessionID = try XCTUnwrap(started)
        XCTAssertEqual(sessionID, "00000000-0000-4000-8000-000000000001")
        XCTAssertEqual(model.startCount, 1)
        XCTAssertEqual(store.detail?.session.id, sessionID)
        XCTAssertEqual(store.detail?.exercises.count, 2)

        let queued = await store.outbox.all
        XCTAssertEqual(queued.map(\.table), ["sessions", "session_exercises"])
        let session = try XCTUnwrap(queued[0].decodedBody([SessionInsert].self)?.first)
        XCTAssertEqual(session, SessionInsert(id: sessionID, date: F.today, blockID: "block-1", dayIndex: 0))
        let targets = try XCTUnwrap(queued[1].decodedBody([SessionExerciseInsert].self))
        XCTAssertEqual(targets.map(\.position), [0, 1])
        XCTAssertEqual(targets.map(\.sessionID), [sessionID, sessionID])
        XCTAssertEqual(targets.map(\.targetWeight), plan.exercises.map(\.weight))
        XCTAssertEqual(targets.map(\.targetReps), plan.exercises.map(\.reps))
        XCTAssertEqual(targets.map(\.targetSets), plan.exercises.map(\.sets))
        XCTAssertEqual(targets.map(\.slotID), ["slot-bench", "slot-row"])

        await store.flush()
        let sent = await backend.server.received
        XCTAssertEqual(sent.map(\.qid), queued.map(\.qid))
        let left = await store.outbox.count
        XCTAssertEqual(left, 0)
    }

    @MainActor
    func testStartingTwiceResumesInsteadOfWritingAgain() async throws {
        let (model, store, _) = await loaded()
        let first = await model.start()
        XCTAssertEqual(model.startTitle, "Resume Upper A")
        store.close()

        let second = await model.start()
        XCTAssertEqual(second, first)
        XCTAssertEqual(store.detail?.session.id, first)
        let queued = await store.outbox.count
        XCTAssertEqual(queued, 2)
    }

    @MainActor
    func testASessionStartedOfflineSurvivesAReload() async throws {
        let (model, store, backend) = await loaded()
        backend.online = false
        let sessionID = await model.start()
        await store.flush()
        let queued = await store.outbox.count
        XCTAssertEqual(queued, 2)
        XCTAssertNotNil(store.syncMessage)

        await store.load()
        XCTAssertEqual(model.state.openSession?.id, sessionID)
        XCTAssertEqual(model.startTitle, "Resume Upper A")
    }

    @MainActor
    func testAccountSwitchKeepsPreviousUsersOutboxSeparate() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "training-acct-\(UUID().uuidString)")
        let backend = FakeTrainingBackend()
        backend.userID = "user-a"
        let store = makeTrainingStore(backend, outbox: nil, storageDirectory: dir)
        await store.load()

        let model = TodayModel(store: store)
        backend.online = false
        let startedA = await model.start()
        XCTAssertNotNil(startedA)
        let aQueued = await store.outbox.count
        XCTAssertEqual(aQueued, 2)

        backend.userID = "user-b"
        backend.online = true
        await store.load()
        XCTAssertNil(store.detail)
        XCTAssertNil(model.state.openSession)
        let bQueued = await store.outbox.count
        XCTAssertEqual(bQueued, 0)

        await store.flush()
        let sent = await backend.server.received
        XCTAssertEqual(sent, [])

        let aOutbox = Outbox(fileURL: TrainingStore.outboxURL(in: dir, userID: "user-a"), ownerUserID: "user-a")
        let aStillOnDisk = await aOutbox.count
        XCTAssertEqual(aStillOnDisk, 2)
    }

    @MainActor
    func testOfflineColdStartRestoresCachedPlanAndOpenWorkout() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "training-offline-\(UUID().uuidString)")
        let backend = FakeTrainingBackend()
        backend.userID = "user-a"
        let store = makeTrainingStore(backend, outbox: nil, storageDirectory: dir)
        await store.load()

        let today = TodayModel(store: store)
        let log = LogModel(store: store, alerts: FakeRestAlerts(), health: nil)
        backend.online = false
        let startedID = await today.start()
        let sessionID = try XCTUnwrap(startedID)
        let bench = try XCTUnwrap(log.exercises.first)
        await log.log(bench.target, setNumber: 1, in: bench.id)

        // Simulate app termination and offline cold relaunch.
        let offlineBackend = FakeTrainingBackend()
        offlineBackend.userID = "user-a"
        offlineBackend.loadError = SupabaseError.transport("The Internet connection appears to be offline.")
        offlineBackend.online = false

        let relaunched = makeTrainingStore(offlineBackend, outbox: nil, storageDirectory: dir)
        await relaunched.load()

        let relaunchedToday = TodayModel(store: relaunched)
        XCTAssertEqual(try todayPlan(relaunchedToday).name, "Upper A")
        XCTAssertNotNil(relaunched.staleMessage)
        XCTAssertEqual(relaunched.detail?.session.id, sessionID)
        XCTAssertEqual(relaunched.detail?.sets.count, 1)
        XCTAssertEqual(relaunched.pendingWrites, 3)
    }

    @MainActor
    func testStartDoesNotMutateLocalStateWhenOutboxPersistenceFails() async throws {
        let blocker = FileManager.default.temporaryDirectory.appending(path: "start-blocker-\(UUID().uuidString)")
        try Data("not-a-directory".utf8).write(to: blocker)
        let unwritable = blocker.appending(path: "outbox.json")

        let backend = FakeTrainingBackend()
        let store = makeTrainingStore(backend, outbox: Outbox(fileURL: unwritable))
        await store.load()
        let model = TodayModel(store: store)

        let started = await model.start()
        XCTAssertNil(started)
        XCTAssertNotNil(model.startProblem)
        XCTAssertNil(store.detail)
        XCTAssertTrue(store.data?.sessions.isEmpty == true)
        XCTAssertEqual(model.startCount, 0)
    }

    @MainActor
    func testTimeZoneChangeRecomputesTodayAndSessionDate() async throws {
        let clock = Box(TestData.at("2026-03-02T23:30:00Z"))
        let tz = Box(TestData.utc)
        let backend = FakeTrainingBackend()
        let store = makeTrainingStore(backend, clock: clock, timeZone: tz)
        await store.load()
        let model = TodayModel(store: store)
        XCTAssertEqual(store.today, TestData.day("2026-03-02"))

        tz.value = TimeZone(identifier: "Asia/Tokyo")!
        store.handleSignificantTimeChange()
        XCTAssertEqual(store.today, TestData.day("2026-03-03"))

        let startedValue = await model.start()
        let started = try XCTUnwrap(startedValue)
        let session = try XCTUnwrap(store.data?.sessions.first(where: { $0.id == started }))
        XCTAssertEqual(session.date, TestData.day("2026-03-03"))
    }

    @MainActor
    func testFailedOfflineSessionLoadRecoversOnReloadAndRetry() async throws {
        let existingSession = SessionRecord(id: "s-open", date: F.today, blockID: "block-1", dayIndex: 0)
        var data = F.data()
        data.sessions = [existingSession]

        let backend = FakeTrainingBackend(data: data)
        backend.sessionDetails["s-open"] = SessionDetail(
            session: existingSession,
            exercises: [SessionExerciseRecord(
                id: "sx-1", sessionID: "s-open", slotID: "slot-bench", exerciseID: "ex-bench",
                position: 0, targetWeight: 62.5, targetUnit: .kg, targetReps: 6, targetSets: 3
            )]
        )
        let store = makeTrainingStore(backend)
        await store.load()

        backend.online = false
        await store.open("s-open")
        XCTAssertEqual(store.detail?.exercises.count, 0)
        XCTAssertNotNil(store.detailMessage)

        backend.online = true
        await store.load()
        XCTAssertEqual(store.detail?.exercises.count, 1)
        XCTAssertNil(store.detailMessage)
    }
}
