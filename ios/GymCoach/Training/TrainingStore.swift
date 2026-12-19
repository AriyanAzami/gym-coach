import Foundation
import GymCoachCore
import Observation

struct TrainingSnapshot: Codable, Sendable {
    let userID: String?
    let data: TrainingData
    let detail: SessionDetail?
    let savedAt: Date
}

/// The native counterpart of store.js for Today and Log: the rows they read,
/// the open session, and the outbox every write goes through. Writes are
/// persisted durably in the outbox before updating local rows.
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
    private(set) var failedItems: [PendingWrite] = []
    private(set) var syncMessage: String?
    /// Bumped whenever `data`, `detail`, or the time zone changes, so screens
    /// can cache what they derive from them.
    private(set) var revision = 0
    private(set) var currentUserID: String?
    private(set) var liftHistory: [String: [LiftHistoryRow]] = [:]

    let engine: CoachEngine?
    let engineProblem: String?
    private(set) var outbox: Outbox
    let now: () -> Date
    let newID: () -> String
    private let timeZoneProvider: () -> TimeZone
    private let backend: any TrainingBackend
    private let flushesInBackground: Bool
    private let storageDirectory: URL?
    private let fixedSnapshotURL: URL?
    private let usesPerUserStorage: Bool
    private var hasRestoredSnapshot = false

    /// With `flushesInBackground` off, writes wait for an explicit `flush()`.
    init(
        backend: any TrainingBackend,
        outbox: Outbox? = nil,
        storageDirectory: URL? = nil,
        snapshotURL: URL? = nil,
        engine makeEngine: () throws -> CoachEngine = { try CoachEngine() },
        now: @escaping () -> Date = Date.init,
        timeZone: @escaping () -> TimeZone = { .autoupdatingCurrent },
        newID: @escaping () -> String = RowID.make,
        flushesInBackground: Bool = true
    ) {
        self.backend = backend
        self.storageDirectory = storageDirectory
        self.fixedSnapshotURL = snapshotURL
        self.now = now
        self.timeZoneProvider = timeZone
        self.newID = newID
        self.flushesInBackground = flushesInBackground

        if let outbox {
            self.outbox = outbox
            usesPerUserStorage = false
        } else if let storageDirectory {
            let lastUser = Self.readLastUserID(in: storageDirectory)
            currentUserID = lastUser
            self.outbox = Outbox(fileURL: Self.outboxURL(in: storageDirectory, userID: lastUser), ownerUserID: lastUser)
            usesPerUserStorage = true
        } else {
            self.outbox = Outbox(fileURL: nil)
            usesPerUserStorage = false
        }

        do {
            engine = try makeEngine()
            engineProblem = nil
        } catch {
            engine = nil
            engineProblem = "The coaching rules engine did not load, so no targets can be worked out. \(ErrorText.message(for: error))"
        }
    }

    static func storageDirectory() -> URL {
        URL.applicationSupportDirectory.appending(path: "training", directoryHint: .isDirectory)
    }

    static func outboxURL(in directory: URL, userID: String?) -> URL {
        directory.appending(path: "outbox-\(safeComponent(userID)).json")
    }

    static func snapshotURL(in directory: URL, userID: String?) -> URL {
        directory.appending(path: "snapshot-\(safeComponent(userID)).json")
    }

    var timeZone: TimeZone {
        timeZoneProvider()
    }

    var today: LocalDate {
        LocalDate(now(), timeZone: timeZone)
    }

    /// Restores the last cached snapshot and overlays any queued writes for the
    /// same account so an offline cold start still shows Today and the active workout.
    func restoreSavedIfNeeded() async {
        guard !hasRestoredSnapshot, data == nil else { return }
        hasRestoredSnapshot = true
        guard let url = activeSnapshotURL(),
              let raw = try? Data(contentsOf: url),
              let snapshot = try? JSONDecoder().decode(TrainingSnapshot.self, from: raw) else { return }

        if usesPerUserStorage, let dir = storageDirectory, let snapUser = snapshot.userID, snapUser != currentUserID {
            currentUserID = snapUser
            outbox = Outbox(fileURL: Self.outboxURL(in: dir, userID: snapUser), ownerUserID: snapUser)
        } else if currentUserID == nil {
            currentUserID = snapshot.userID
        }

        var restoredData = snapshot.data
        let queued = ownedWrites(from: await outbox.all)
        for write in queued { restoredData.apply(write) }
        for write in queued { replayFinish(write, into: &restoredData) }

        var restoredDetail = snapshot.detail?.session.isOpen == true ? snapshot.detail : nil
        if restoredDetail == nil {
            restoredDetail = Self.reconstructOpenDetail(from: queued, sessions: restoredData.sessions)
        }
        if var openDetail = restoredDetail {
            for write in queued { openDetail.apply(write) }
            restoredDetail = openDetail.session.isOpen ? openDetail : nil
        }

        data = restoredData
        detail = restoredDetail
        phase = .loaded
        revision += 1
        await refreshCounts()
    }

    func load() async {
        await restoreSavedIfNeeded()
        if data == nil { phase = .loading }
        do {
            var fresh = try await backend.load(today: today)
            if let freshUser = fresh.userID {
                let switched = currentUserID != nil && currentUserID != freshUser
                if switched {
                    detail = nil
                    detailMessage = nil
                    syncMessage = nil
                }
                if currentUserID != freshUser {
                    currentUserID = freshUser
                    if usesPerUserStorage, let dir = storageDirectory {
                        outbox = Outbox(fileURL: Self.outboxURL(in: dir, userID: freshUser), ownerUserID: freshUser)
                        Self.writeLastUserID(freshUser, in: dir)
                    }
                }
            }

            let queued = ownedWrites(from: await outbox.all)
            for write in queued { fresh.apply(write) }
            for write in queued { replayFinish(write, into: &fresh) }

            data = fresh
            liftHistory = [:]
            phase = .loaded
            staleMessage = nil
            offersWebReload = false

            if let currentDetail = detail,
               let updatedSession = fresh.sessions.first(where: { $0.id == currentDetail.session.id }) {
                if !updatedSession.isOpen {
                    var closed = currentDetail
                    closed.session = updatedSession
                    if var serverDetail = try? await backend.loadSession(updatedSession) {
                        for write in queued { serverDetail.apply(write) }
                        if !serverDetail.exercises.isEmpty || currentDetail.exercises.isEmpty {
                            closed = serverDetail
                        }
                    }
                    detail = closed
                    detailMessage = nil
                } else if detailMessage != nil || currentDetail.exercises.isEmpty {
                    do {
                        var reloaded = try await backend.loadSession(updatedSession)
                        for write in queued { reloaded.apply(write) }
                        if !reloaded.exercises.isEmpty || currentDetail.exercises.isEmpty {
                            detail = reloaded
                        } else {
                            detail?.session = updatedSession
                        }
                        detailMessage = nil
                    } catch {
                        detailMessage = ErrorText.message(for: error)
                    }
                } else {
                    detail?.session = updatedSession
                }
            }

            revision += 1
            saveSnapshot()
        } catch {
            offersWebReload = ErrorText.offersWebReload(error)
            let message = ErrorText.message(for: error)
            if (error as? SessionBridgeError) == .signedOut {
                data = nil
                detail = nil
                detailMessage = nil
                staleMessage = nil
                liftHistory = [:]
                phase = .failed(message)
                revision += 1
            } else if data == nil {
                phase = .failed(message)
            } else {
                staleMessage = message
            }
        }
        await refreshCounts()
    }

    /// Opens a session for logging, with anything still queued for it laid over.
    /// Retries automatically when an earlier load failed (`detailMessage != nil`).
    func open(_ sessionID: String, force: Bool = false) async {
        let shouldReload = force || detail?.session.id != sessionID || detailMessage != nil
        guard shouldReload,
              let session = data?.sessions.first(where: { $0.id == sessionID }) else { return }
        let previous = detail?.session.id == sessionID ? detail : nil
        detailMessage = nil
        let queued = ownedWrites(from: await outbox.all)
        do {
            var fresh = try await backend.loadSession(session)
            for write in queued { fresh.apply(write) }
            detail = fresh
            detailMessage = nil
            revision += 1
            saveSnapshot()
        } catch {
            let message = ErrorText.message(for: error)
            if let previous, !previous.exercises.isEmpty {
                detailMessage = message
            } else {
                var fallback = SessionDetail(session: session)
                for write in queued { fallback.apply(write) }
                detail = fallback
                detailMessage = fallback.exercises.isEmpty ? message : nil
            }
            revision += 1
        }
    }

    func begin(_ detail: SessionDetail) {
        self.detail = detail
        detailMessage = nil
        revision += 1
        saveSnapshot()
    }

    func close() {
        detail = nil
        detailMessage = nil
        revision += 1
        saveSnapshot()
    }

    /// Loads per-set history for one lift, cached until the next full reload.
    func loadLiftHistory(exerciseID: String, force: Bool = false) async throws -> [LiftHistoryRow] {
        if !force, let cached = liftHistory[exerciseID] { return cached }
        let rows = try await backend.loadLiftHistory(exerciseID: exerciseID)
        liftHistory[exerciseID] = rows
        return rows
    }

    /// Fetches a read-only session breakdown without changing the active open
    /// workout in `detail`.
    func fetchSessionDetail(_ session: SessionRecord) async throws -> SessionDetail {
        var fresh = try await backend.loadSession(session)
        let queued = ownedWrites(from: await outbox.all)
        for write in queued { fresh.apply(write) }
        return fresh
    }

    /// Lays a write over the local rows without queuing it.
    func apply(_ write: PendingWrite) {
        data?.apply(write)
        detail?.apply(write)
        revision += 1
        saveSnapshot()
    }

    /// Persists one write durably before returning, returning the stamped write.
    /// Throws if persistence fails.
    @discardableResult
    func enqueue(_ write: PendingWrite) async throws -> PendingWrite {
        let stamped = try await enqueue([write])
        return stamped.first ?? write
    }

    /// Persists a batch of writes atomically in one file write, stamped with the
    /// active account id, and returns the stamped writes.
    @discardableResult
    func enqueue(_ writes: [PendingWrite]) async throws -> [PendingWrite] {
        guard !writes.isEmpty else { return [] }
        let owner: String?
        if let currentUserID {
            owner = currentUserID
        } else {
            owner = await outbox.ownerUserID
        }
        let stamped = writes.map { write -> PendingWrite in
            var copy = write
            if copy.ownerUserID == nil { copy.ownerUserID = owner }
            return copy
        }
        try await outbox.enqueue(stamped)
        await refreshCounts()
        return stamped
    }

    /// Takes back a write that has not left the phone. False once it is sent
    /// or sending, when only a compensating write can undo it.
    func withdraw(_ write: PendingWrite) async -> Bool {
        let removed = await outbox.withdraw(write.qid)
        await refreshCounts()
        return removed
    }

    /// Discards a rejected (or queued) write the owner explicitly chose to drop,
    /// then reloads from the server when reachable so local state matches.
    func discardWrite(_ qid: UUID) async {
        _ = await outbox.withdraw(qid)
        await refreshCounts()
        await load()
    }

    func flush() async {
        if await outbox.count > 0 {
            do {
                let writer = try await backend.writer()
                if let writerUser = writer.userID, let current = currentUserID, current != writerUser {
                    syncMessage = "Signed in as a different account; pending changes were kept separate."
                } else {
                    _ = await outbox.flush(forUserID: writer.userID, using: writer.send)
                    let queue = await outbox.all
                    syncMessage = queue.first(where: { !$0.failed && $0.lastError != nil })?.lastError
                }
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

    /// Called on system time zone or significant-time changes so Today and date
    /// boundaries recompute immediately.
    func handleSignificantTimeChange() {
        revision += 1
    }

    /// `advanceRotation` in screens-workout.js: a finished session moves the
    /// rotation on without waiting for the server's view.
    func advanceRotation(after session: SessionRecord, status: String) {
        guard var data else { return }
        Self.advanceRotation(after: session, status: status, in: &data, engine: engine)
        self.data = data
        revision += 1
        saveSnapshot()
    }

    private func ownedWrites(from queue: [PendingWrite]) -> [PendingWrite] {
        guard let currentUserID else { return queue }
        return queue.filter { $0.ownerUserID == currentUserID }
    }

    private func activeSnapshotURL() -> URL? {
        fixedSnapshotURL ?? storageDirectory.map { Self.snapshotURL(in: $0, userID: currentUserID) }
    }

    private func saveSnapshot() {
        guard let url = activeSnapshotURL(), let data else { return }
        let openDetail = detail?.session.isOpen == true ? detail : nil
        let snapshot = TrainingSnapshot(userID: currentUserID, data: data, detail: openDetail, savedAt: now())
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(snapshot).write(to: url, options: [.atomic])
            if usesPerUserStorage, let dir = storageDirectory, let currentUserID {
                Self.writeLastUserID(currentUserID, in: dir)
            }
        } catch {}
    }

    private static func reconstructOpenDetail(from queue: [PendingWrite], sessions: [SessionRecord]) -> SessionDetail? {
        for write in queue.reversed() where write.table == "session_exercises" && write.action == .insert {
            guard let firstRow = write.decodedBody([SessionExerciseInsert].self)?.first,
                  let session = sessions.first(where: { $0.id == firstRow.sessionID && $0.isOpen }) else { continue }
            return SessionDetail(session: session)
        }
        return nil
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
        let queue = ownedWrites(from: await outbox.all)
        pendingWrites = queue.count
        failedItems = queue.filter(\.failed)
        failedWrites = failedItems.count
        if queue.isEmpty { syncMessage = nil }
    }

    private static func safeComponent(_ userID: String?) -> String {
        guard let userID, !userID.isEmpty else { return "default" }
        let cleaned = String(userID.map { ($0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_")) ? $0 : "_" })
        return cleaned.isEmpty ? "default" : cleaned
    }

    private static func lastUserURL(in directory: URL) -> URL {
        directory.appending(path: "last-user.txt")
    }

    private static func readLastUserID(in directory: URL) -> String? {
        guard let text = try? String(contentsOf: lastUserURL(in: directory), encoding: .utf8) else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func writeLastUserID(_ userID: String, in directory: URL) {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try userID.write(to: lastUserURL(in: directory), atomically: true, encoding: .utf8)
        } catch {}
    }
}
