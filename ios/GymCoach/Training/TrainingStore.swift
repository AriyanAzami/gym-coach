import Foundation
import GymCoachCore
import Observation

/// The native counterpart of store.js for Today and Log: the rows they read,
/// the open session, and the outbox every write goes through. A write is laid
/// over local rows first, so the screen never waits on the network.
@MainActor
@Observable
final class TrainingStore {
    enum Phase: Equatable {
        case idle
        case loading
        case loaded
        case failed(String)
    }

    private(set) var data: TrainingData?
    private(set) var phase: Phase = .idle
    private(set) var offersWebReload = false
    /// Why the last refresh failed while older rows are still on screen.
    private(set) var staleMessage: String?
    private(set) var detail: SessionDetail?
    private(set) var detailMessage: String?
    private(set) var pendingWrites = 0
    private(set) var failedWrites = 0
    private(set) var syncMessage: String?
    /// Bumped whenever `data` or `detail` changes, so screens can cache what
    /// they derive from them.
    private(set) var revision = 0

    let engine: CoachEngine?
    let engineProblem: String?
    let outbox: Outbox
    let now: () -> Date
    let timeZone: TimeZone
    let newID: () -> String
    private let backend: any TrainingBackend
    private let flushesInBackground: Bool

    /// With `flushesInBackground` off, writes wait for an explicit `flush()`.
    init(
        backend: any TrainingBackend,
        outbox: Outbox,
        engine makeEngine: () throws -> CoachEngine = { try CoachEngine() },
        now: @escaping () -> Date = Date.init,
        timeZone: TimeZone = .current,
        newID: @escaping () -> String = RowID.make,
        flushesInBackground: Bool = true
    ) {
        self.backend = backend
        self.outbox = outbox
        self.now = now
        self.timeZone = timeZone
        self.newID = newID
        self.flushesInBackground = flushesInBackground
        do {
            engine = try makeEngine()
            engineProblem = nil
        } catch {
            engine = nil
            engineProblem = "The coaching rules engine did not load, so no targets can be worked out. \(ErrorText.message(for: error))"
        }
    }

    static func outboxURL() -> URL {
        URL.applicationSupportDirectory.appending(path: "outbox.json")
    }

    var today: LocalDate {
        LocalDate(now(), timeZone: timeZone)
    }

    func load() async {
        if data == nil { phase = .loading }
        do {
            var fresh = try await backend.load(today: today)
            let queued = await outbox.all
            for write in queued { fresh.apply(write) }
            for write in queued { replayFinish(write, into: &fresh) }
            data = fresh
            phase = .loaded
            staleMessage = nil
            offersWebReload = false
            revision += 1
        } catch {
            offersWebReload = ErrorText.offersWebReload(error)
            let message = ErrorText.message(for: error)
            if data == nil { phase = .failed(message) } else { staleMessage = message }
        }
        await refreshCounts()
    }

    /// Opens a session for logging, with anything still queued for it laid over.
    func open(_ sessionID: String) async {
        guard detail?.session.id != sessionID,
              let session = data?.sessions.first(where: { $0.id == sessionID }) else { return }
        detailMessage = nil
        var fresh: SessionDetail
        do {
            fresh = try await backend.loadSession(session)
        } catch {
            fresh = SessionDetail(session: session)
            detailMessage = ErrorText.message(for: error)
        }
        for write in await outbox.all { fresh.apply(write) }
        if !fresh.exercises.isEmpty { detailMessage = nil }
        detail = fresh
        revision += 1
    }

    func begin(_ detail: SessionDetail) {
        self.detail = detail
        detailMessage = nil
        revision += 1
    }

    func close() {
        detail = nil
        detailMessage = nil
        revision += 1
    }

    /// Lays a write over the local rows without queuing it.
    func apply(_ write: PendingWrite) {
        data?.apply(write)
        detail?.apply(write)
        revision += 1
    }

    func enqueue(_ write: PendingWrite) async {
        await outbox.enqueue(write)
        await refreshCounts()
    }

    /// Takes back a write that has not left the phone. False once it is sent
    /// or sending, when only a compensating write can undo it.
    func withdraw(_ write: PendingWrite) async -> Bool {
        let removed = await outbox.withdraw(write.qid)
        await refreshCounts()
        return removed
    }

    func flush() async {
        if await outbox.count > 0 {
            do {
                let send = try await backend.writer()
                _ = await outbox.flush(using: send)
                syncMessage = await outbox.all.first?.lastError
            } catch {
                syncMessage = ErrorText.message(for: error)
            }
        }
        await refreshCounts()
    }

    func flushSoon(thenReload: Bool = false) {
        guard flushesInBackground else { return }
        Task {
            await flush()
            if thenReload { await load() }
        }
    }

    /// `advanceRotation` in screens-workout.js: a finished session moves the
    /// rotation on without waiting for the server's view.
    func advanceRotation(after session: SessionRecord, status: String) {
        guard var data else { return }
        Self.advanceRotation(after: session, status: status, in: &data, engine: engine)
        self.data = data
        revision += 1
    }

    private func replayFinish(_ write: PendingWrite, into data: inout TrainingData) {
        guard write.table == "sessions", write.action == .update,
              let finish = write.decodedBody(SessionFinish.self),
              let session = data.sessions.first(where: { $0.id == write.rowIDs.first }) else { return }
        Self.advanceRotation(after: session, status: finish.status, in: &data, engine: engine)
    }

    private static func advanceRotation(after session: SessionRecord, status: String, in data: inout TrainingData, engine: CoachEngine?) {
        guard status == "done", let engine, var rotation = data.rotation, !data.days.isEmpty,
              session.blockID == rotation.blockID,
              let next = try? engine.nextDayIndex(lastCompleteIndex: session.dayIndex, dayCount: data.days.count) else { return }
        let day = data.days.first { $0.dayIndex == next }
        rotation.dayIndex = next
        rotation.dayID = day?.id
        rotation.dayName = day?.name
        data.rotation = rotation
    }

    private func refreshCounts() async {
        let queue = await outbox.all
        pendingWrites = queue.count
        failedWrites = queue.filter(\.failed).count
        if queue.isEmpty { syncMessage = nil }
    }
}
