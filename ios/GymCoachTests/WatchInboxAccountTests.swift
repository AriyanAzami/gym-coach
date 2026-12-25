import GymCoachCore
import XCTest
@testable import GymCoach

private typealias F = TrainingFixture

final class WatchInboxAccountTests: XCTestCase {
    private let ownerID = "00000000-0000-4000-8000-0000000008a1"
    private let otherID = "00000000-0000-4000-8000-0000000008b2"

    private let summary = WatchSessionSummary(
        id: "watch-run-account",
        date: F.today,
        dayIndex: 0,
        dayName: "Upper A",
        startedAt: F.now,
        endedAt: F.now.addingTimeInterval(30 * 60),
        completedSets: [
            WatchCompletedSet(
                id: "00000000-0000-4000-8000-0000000008c1",
                slotPosition: 0,
                slotID: "slot-bench",
                exerciseID: "ex-bench",
                exerciseName: "Bench press",
                setNumber: 1,
                weight: 52.5,
                unit: .kg,
                reps: 9,
                completedAt: F.now.addingTimeInterval(120)
            ),
        ],
        workout: WorkoutSummary(durationMin: 30)
    )

    @MainActor
    private func signedIn(_ userID: String) async -> (FakeTrainingBackend, TrainingStore) {
        let backend = FakeTrainingBackend()
        backend.userID = userID
        let store = makeTrainingStore(backend)
        await store.load()
        return (backend, store)
    }

    @MainActor
    func testASummaryKeptForOneAccountIsNeverImportedIntoAnother() async throws {
        let inbox = WatchSessionInbox(fileURL: nil)
        let (_, ownerStore) = await signedIn(ownerID)
        let kept = await inbox.receive(summary, store: ownerStore)
        XCTAssertEqual(kept, .queuedForConfirmation)

        let (_, otherStore) = await signedIn(otherID)
        let otherToday = TodayModel(store: otherStore)
        let otherSession = await otherToday.start()
        XCTAssertNotNil(otherSession)
        await otherStore.flush()

        let resent = await inbox.receive(summary, store: otherStore)
        XCTAssertEqual(resent, .queuedForConfirmation)
        let inserted = await inbox.confirm(summary.id, today: otherToday, store: otherStore)
        XCTAssertEqual(inserted, 0)
        let otherQueue = await otherStore.outbox.all
        XCTAssertFalse(otherQueue.contains { $0.table == "sets" })
        XCTAssertEqual(inbox.pending(for: otherID), [])
        XCTAssertEqual(inbox.pending(for: ownerID).map(\.id), [summary.id])

        let ownerToday = TodayModel(store: ownerStore)
        let ownerInserted = await inbox.confirm(summary.id, today: ownerToday, store: ownerStore)
        XCTAssertEqual(ownerInserted, 1)
        XCTAssertTrue(inbox.pendingSummaries.isEmpty)
    }

    @MainActor
    func testTheOwnerSurvivesARelaunch() async throws {
        let file = FileManager.default.temporaryDirectory
            .appending(path: "watch-inbox-\(UUID().uuidString)")
            .appending(path: "inbox.json")
        let (_, ownerStore) = await signedIn(ownerID)
        _ = await WatchSessionInbox(fileURL: file).receive(summary, store: ownerStore)

        let reopened = WatchSessionInbox(fileURL: file)
        XCTAssertEqual(reopened.pending(for: ownerID).map(\.id), [summary.id])
        XCTAssertEqual(reopened.pending(for: otherID), [])
    }

    @MainActor
    func testAnInboxFileFromVersion100StillLoadsAndItsSummariesAreVisible() throws {
        let file = FileManager.default.temporaryDirectory
            .appending(path: "watch-inbox-\(UUID().uuidString)")
            .appending(path: "inbox.json")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        struct Legacy: Encodable {
            var pending: [WatchSessionSummary]
            var processedIDs: [String]
            var workoutsByDate: [String: WorkoutSummary]
        }
        try JSONEncoder().encode(Legacy(pending: [summary], processedIDs: [], workoutsByDate: [:])).write(to: file)

        let inbox = WatchSessionInbox(fileURL: file)
        XCTAssertEqual(inbox.pending(for: otherID).map(\.id), [summary.id])
    }

    @MainActor
    func testAnUnownedSummaryBelongsToTheFirstAccountThatTriesToImportIt() async throws {
        let file = FileManager.default.temporaryDirectory
            .appending(path: "watch-inbox-\(UUID().uuidString)")
            .appending(path: "inbox.json")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        struct Legacy: Encodable {
            var pending: [WatchSessionSummary]
            var processedIDs: [String]
            var workoutsByDate: [String: WorkoutSummary]
        }
        var earlier = summary
        earlier.date = F.today.adding(days: -2)
        try JSONEncoder().encode(Legacy(pending: [earlier], processedIDs: [], workoutsByDate: [:])).write(to: file)

        let inbox = WatchSessionInbox(fileURL: file)
        let (_, ownerStore) = await signedIn(ownerID)
        let inserted = await inbox.confirm(earlier.id, today: TodayModel(store: ownerStore), store: ownerStore)
        XCTAssertEqual(inserted, 0)
        XCTAssertEqual(inbox.pending(for: ownerID).map(\.id), [earlier.id])
        XCTAssertEqual(inbox.pending(for: otherID), [])
    }

    @MainActor
    func testAWorkoutIsOnlyShownToTheAccountItWasKeptFor() async throws {
        let file = FileManager.default.temporaryDirectory
            .appending(path: "watch-inbox-\(UUID().uuidString)")
            .appending(path: "inbox.json")
        let inbox = WatchSessionInbox(fileURL: file)
        let (_, ownerStore) = await signedIn(ownerID)
        _ = await inbox.receive(summary, store: ownerStore)
        let (_, otherStore) = await signedIn(otherID)
        _ = await inbox.receive(summary, store: otherStore)

        XCTAssertEqual(inbox.workoutSummary(for: F.today, userID: ownerID)?.durationMin, 30)
        XCTAssertNil(inbox.workoutSummary(for: F.today, userID: otherID))
        XCTAssertNil(inbox.workoutSummary(for: F.today, userID: nil))

        var otherSummary = summary
        otherSummary.id = "watch-run-other-account"
        otherSummary.workout = WorkoutSummary(durationMin: 45)
        _ = await inbox.receive(otherSummary, store: otherStore)

        let reopened = WatchSessionInbox(fileURL: file)
        XCTAssertEqual(reopened.workoutSummary(for: F.today, userID: ownerID)?.durationMin, 30)
        XCTAssertEqual(reopened.workoutSummary(for: F.today, userID: otherID)?.durationMin, 45)
    }

    @MainActor
    func testAnImportedWorkoutStaysWithTheAccountThatImportedIt() async throws {
        let inbox = WatchSessionInbox(fileURL: nil)
        let (_, ownerStore) = await signedIn(ownerID)
        _ = await inbox.receive(summary, store: ownerStore)
        let inserted = await inbox.confirm(summary.id, today: TodayModel(store: ownerStore), store: ownerStore)
        XCTAssertEqual(inserted, 1)
        XCTAssertTrue(inbox.pendingSummaries.isEmpty)

        XCTAssertEqual(inbox.workoutSummary(for: F.today, userID: ownerID)?.durationMin, 30)
        XCTAssertNil(inbox.workoutSummary(for: F.today, userID: otherID))
    }

    @MainActor
    func testWorkoutsAnOlderVersionSavedWithoutAnAccountAreShownToNobody() throws {
        let file = FileManager.default.temporaryDirectory
            .appending(path: "watch-inbox-\(UUID().uuidString)")
            .appending(path: "inbox.json")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        struct Legacy: Encodable {
            var pending: [WatchSessionSummary]
            var processedIDs: [String]
            var workoutsByDate: [String: WorkoutSummary]
            var owners: [String: String]
        }
        let earlier = F.today.adding(days: -2)
        try JSONEncoder().encode(Legacy(
            pending: [summary],
            processedIDs: [],
            workoutsByDate: [earlier.description: WorkoutSummary(durationMin: 50)],
            owners: [summary.id: ownerID]
        )).write(to: file)

        let inbox = WatchSessionInbox(fileURL: file)
        XCTAssertNil(inbox.workoutSummary(for: earlier, userID: ownerID))
        XCTAssertNil(inbox.workoutSummary(for: earlier, userID: otherID))
        XCTAssertEqual(inbox.workoutSummary(for: F.today, userID: ownerID)?.durationMin, 30)
        XCTAssertNil(inbox.workoutSummary(for: F.today, userID: otherID))
    }

    @MainActor
    func testAnAccountSwitchDuringAnImportKeepsTheSetsOutOfTheOtherAccount() async throws {
        let (backend, store) = await signedIn(ownerID)
        let started = await TodayModel(store: store).start()
        let sessionID = try XCTUnwrap(started)
        await store.flush()
        let opened = try XCTUnwrap(store.detail)
        backend.data.sessions = [opened.session]
        backend.sessionDetails[sessionID] = opened
        store.close()
        await store.load()

        let other = otherID
        backend.duringLoadSession = {
            backend.userID = other
            await store.load()
        }
        let inbox = WatchSessionInbox(fileURL: nil)
        let outcome = await inbox.receive(summary, store: store)

        XCTAssertEqual(store.currentUserID, otherID)
        XCTAssertEqual(outcome, .queuedForConfirmation)
        let queued = await store.outbox.all
        XCTAssertFalse(queued.contains { $0.table == "sets" })
        XCTAssertEqual(inbox.pending(for: ownerID).map(\.id), [summary.id])
        XCTAssertEqual(inbox.pending(for: otherID), [])
        XCTAssertNil(inbox.workoutSummary(for: F.today, userID: otherID))
    }
}
