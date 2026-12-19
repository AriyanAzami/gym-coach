import Foundation

/// The open session with its frozen targets and whatever has been logged.
public struct SessionDetail: Codable, Hashable, Sendable {
    public var session: SessionRecord
    public var exercises: [SessionExerciseRecord]
    public var sets: [SetRecord]

    public init(session: SessionRecord, exercises: [SessionExerciseRecord] = [], sets: [SetRecord] = []) {
        self.session = session
        self.exercises = exercises.sorted { $0.position < $1.position }
        self.sets = sets
    }

    /// The sets of one exercise in set order.
    public func sets(of sessionExerciseID: String) -> [SetRecord] {
        sets.filter { $0.sessionExerciseID == sessionExerciseID }.sorted { $0.setNo < $1.setNo }
    }

    /// Lays a write over these rows, as `mirror` in store.js does: once when the
    /// write is made, and again over rows fetched from the server while it is
    /// still queued, so a set logged with no signal never disappears.
    public mutating func apply(_ write: PendingWrite) {
        switch (write.table, write.action) {
        case ("sessions", .update):
            guard write.rowIDs.first == session.id else { return }
            SessionRecord.patch(&session, with: write)
        case ("session_exercises", .insert):
            for row in write.decodedBody([SessionExerciseInsert].self) ?? []
            where row.sessionID == session.id && !exercises.contains(where: { $0.id == row.id }) {
                exercises.append(SessionExerciseRecord(row))
            }
            exercises.sort { $0.position < $1.position }
        case ("session_exercises", .update):
            guard let id = write.rowIDs.first, let index = exercises.firstIndex(where: { $0.id == id }),
                  let patch = write.decodedBody([String: JSONValue].self), let note = patch["deviation_note"] else { return }
            if case .string(let text) = note { exercises[index].deviationNote = text } else { exercises[index].deviationNote = nil }
        case ("sets", .insert):
            for row in write.decodedBody([SetInsert].self) ?? []
            where exercises.contains(where: { $0.id == row.sessionExerciseID }) && !sets.contains(where: { $0.id == row.id }) {
                sets.append(SetRecord(row))
            }
        case ("sets", .update):
            guard let id = write.rowIDs.first, let index = sets.firstIndex(where: { $0.id == id }),
                  let update = write.decodedBody(SetUpdate.self) else { return }
            sets[index].weight = update.weight
            sets[index].unit = update.unit
            sets[index].reps = update.reps
            sets[index].partial = update.partial
            sets[index].done = update.done
        case ("sets", .delete):
            sets.removeAll { $0.id == write.rowIDs.first }
        default:
            return
        }
    }
}

extension SessionRecord {
    /// Lays a session insert or update over a list of sessions, newest first.
    public static func apply(_ write: PendingWrite, to sessions: inout [SessionRecord]) {
        switch write.action {
        case .insert where write.table == "sessions":
            let created = ISO8601DateFormatter().string(from: write.queuedAt)
            for row in (write.decodedBody([SessionInsert].self) ?? []).reversed() where !sessions.contains(where: { $0.id == row.id }) {
                sessions.insert(
                    SessionRecord(id: row.id, date: row.date, blockID: row.blockID, dayIndex: row.dayIndex,
                                  kind: row.kind, status: row.status, pain: "none", createdAt: created),
                    at: 0
                )
            }
        case .update where write.table == "sessions":
            guard let index = sessions.firstIndex(where: { $0.id == write.rowIDs.first }) else { return }
            patch(&sessions[index], with: write)
        default:
            return
        }
    }

    static func patch(_ session: inout SessionRecord, with write: PendingWrite) {
        if let finish = write.decodedBody(SessionFinish.self) {
            session.status = finish.status
            session.durationMin = finish.durationMin
            session.calories = finish.calories
            session.totalCalories = finish.totalCalories
            session.avgHR = finish.avgHR
            session.peakHR = finish.peakHR
            session.effort = finish.effort
            session.hrZones = finish.hrZones
            session.pain = finish.pain
            session.notes = finish.notes
        } else if case .string(let status)? = write.decodedBody([String: JSONValue].self)?["status"] {
            session.status = status
        }
    }
}
