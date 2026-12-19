import GymCoachCore
import XCTest
@testable import GymCoach

private typealias F = TrainingFixture

final class RestLiveActivityTests: XCTestCase {

    // MARK: - Pure state derivation

    func testDeriveReturnsNilWhenNotResting() {
        let exercise = LogExercise(
            id: "sx-1", name: "Bench press", perHand: false, unit: .kg,
            target: SetDraft(load: 62.5, reps: 6), targetSets: 3, loadStep: 2.5, restSeconds: 150,
            notes: nil, sets: [], loggedCount: 0, isSkipped: false
        )
        XCTAssertNil(RestLiveActivityState.derive(rest: nil, focused: exercise))
    }

    func testDeriveUsesFocusedExerciseNextSetAndTarget() throws {
        let endsAt = F.now.addingTimeInterval(150)
        let rest = RestState(endsAt: endsAt, seconds: 150, exerciseName: "Bench press")
        let focused = LogExercise(
            id: "sx-1",
            name: "Dumbbell press",
            perHand: true,
            unit: .kg,
            target: SetDraft(load: 24, reps: 10),
            targetSets: 3,
            loadStep: 2,
            restSeconds: 120,
            notes: nil,
            sets: [
                LogSet(number: 1, draft: SetDraft(load: 24, reps: 10), status: .logged),
                LogSet(number: 2, draft: SetDraft(load: 24, reps: 10), status: .next),
                LogSet(number: 3, draft: SetDraft(load: 24, reps: 10), status: .upcoming),
            ],
            loggedCount: 1,
            isSkipped: false
        )

        let state = try XCTUnwrap(RestLiveActivityState.derive(rest: rest, focused: focused))
        XCTAssertEqual(state.exerciseName, "Dumbbell press")
        XCTAssertEqual(state.setNumber, 2)
        XCTAssertEqual(state.totalSets, 3)
        XCTAssertEqual(state.nextWeight, 24)
        XCTAssertEqual(state.nextUnit, .kg)
        XCTAssertEqual(state.nextReps, 10)
        XCTAssertTrue(state.perHand)
        XCTAssertEqual(state.startedAt, F.now)
        XCTAssertEqual(state.endsAt, endsAt)
        XCTAssertEqual(state.setProgressText, "Set 2 of 3")
        XCTAssertEqual(state.compactSetText, "2/3")
        XCTAssertEqual(state.nextTargetText, "24 kg × 10")
        XCTAssertEqual(state.timerInterval, F.now...endsAt)
    }

    func testDeriveFallsBackGracefullyWhenNoFocusedExercise() throws {
        let endsAt = F.now.addingTimeInterval(90)
        let rest = RestState(endsAt: endsAt, seconds: 90, exerciseName: "Cable row")
        let state = try XCTUnwrap(RestLiveActivityState.derive(rest: rest, focused: nil))
        XCTAssertEqual(state.exerciseName, "Cable row")
        XCTAssertNil(state.setProgressText)
        XCTAssertNil(state.compactSetText)
        XCTAssertNil(state.nextTargetText)
        XCTAssertEqual(state.startedAt, F.now)
        XCTAssertEqual(state.endsAt, endsAt)
    }

    // MARK: - LogModel Live Activity lifecycle

    @MainActor
    func testRestTimerStartsUpdatesAndEndsLiveActivity() async throws {
        let backend = FakeTrainingBackend()
        let clock = Box(F.now)
        let store = makeTrainingStore(backend, clock: clock)
        await store.load()
        let alerts = FakeRestAlerts()
        let liveActivity = FakeRestLiveActivityController()
        let log = LogModel(store: store, alerts: alerts, health: nil, liveActivity: liveActivity)

        let startedID = await TodayModel(store: store).start()
        let sessionID = try XCTUnwrap(startedID)
        let bench = try XCTUnwrap(log.exercises.first)

        // Log set 1 of 3 -> Live Activity starts for Set 2 of 3.
        await log.log(bench.target, setNumber: 1, in: bench.id)
        XCTAssertEqual(liveActivity.started.count, 1)
        XCTAssertEqual(liveActivity.started[0].sessionID, sessionID)
        XCTAssertEqual(liveActivity.started[0].state.exerciseName, "Bench press")
        XCTAssertEqual(liveActivity.started[0].state.setNumber, 2)
        XCTAssertEqual(liveActivity.started[0].state.totalSets, 3)

        // Skip rest -> ends Live Activity.
        log.skipRest()
        XCTAssertEqual(liveActivity.endedCount, 1)

        // Log set 2 -> starts Live Activity for Set 3 of 3; time elapses -> syncRest ends it.
        await log.log(bench.target, setNumber: 2, in: bench.id)
        XCTAssertEqual(liveActivity.started.count, 2)
        XCTAssertEqual(liveActivity.started[1].state.setNumber, 3)
        let seconds = try XCTUnwrap(bench.restSeconds)
        clock.value = clock.value.addingTimeInterval(TimeInterval(seconds) + 1)
        log.syncRest()
        XCTAssertEqual(liveActivity.endedCount, 2)

        // Log set 3 (finishes Bench) -> Live Activity transitions to Cable row Set 1 of 2.
        await log.log(bench.target, setNumber: 3, in: bench.id)
        XCTAssertEqual(liveActivity.started.count, 3)
        XCTAssertEqual(liveActivity.started[2].state.exerciseName, "Cable row")
        XCTAssertEqual(liveActivity.started[2].state.setNumber, 1)
        XCTAssertEqual(liveActivity.started[2].state.totalSets, 2)

        // Finish remaining sets of Cable row -> Live Activity ends when all exercises finish.
        let row = try XCTUnwrap(log.exercises.last)
        await log.log(row.target, setNumber: 1, in: row.id)
        await log.log(row.target, setNumber: 2, in: row.id)
        XCTAssertTrue(log.allFinished)
        XCTAssertNil(log.rest)
        XCTAssertEqual(liveActivity.endedCount, 3)
    }
}
