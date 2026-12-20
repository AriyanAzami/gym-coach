import Foundation

/// One write waiting to reach the database: the native form of an op in
/// `app/js/outbox.js`. The body is encoded when the write is made, so a retry
/// sends the same bytes, including the row ids made on the phone.
public struct PendingWrite: Codable, Hashable, Sendable, Identifiable {
    public enum Action: String, Codable, Sendable {
        case insert
        case update
        case delete
    }

    /// The queue's own key. Two writes to one row stay separately removable.
    public let qid: UUID
    public let table: String
    public let action: Action
    /// The rows an insert creates, or the one row an update or delete targets.
    public let rowIDs: [String]
    public let body: Data?
    public let queuedAt: Date
    /// Account that created this write; refused if flushed under another user.
    public var ownerUserID: String?
    /// Logical group (typically the session id) used to keep dependent writes ordered.
    public var groupID: String?
    /// If rejected, holds every later write in the same `groupID`.
    public var blocksGroup: Bool
    /// Held behind any rejected write in the same `groupID` (e.g. session Finish).
    public var waitsForGroup: Bool
    /// What the owner sees for this write if it fails, when the table name is not enough.
    public var label: String?
    public internal(set) var attempts = 0
    public internal(set) var lastError: String?
    /// The database rejected it. It stays queued until it is withdrawn.
    public internal(set) var failed = false

    public var id: UUID { qid }

    init(
        qid: UUID,
        table: String,
        action: Action,
        rowIDs: [String],
        body: Data?,
        queuedAt: Date,
        ownerUserID: String? = nil,
        groupID: String? = nil,
        blocksGroup: Bool = false,
        waitsForGroup: Bool = false,
        label: String? = nil
    ) {
        self.qid = qid
        self.table = table
        self.action = action
        self.rowIDs = rowIDs
        self.body = body
        self.queuedAt = queuedAt
        self.ownerUserID = ownerUserID
        self.groupID = groupID
        self.blocksGroup = blocksGroup
        self.waitsForGroup = waitsForGroup
        self.label = label
    }

    enum CodingKeys: String, CodingKey {
        case qid, table, action, rowIDs, body, queuedAt
        case ownerUserID, groupID, blocksGroup, waitsForGroup, label
        case attempts, lastError, failed
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        qid = try c.decode(UUID.self, forKey: .qid)
        table = try c.decode(String.self, forKey: .table)
        action = try c.decode(Action.self, forKey: .action)
        rowIDs = try c.decode([String].self, forKey: .rowIDs)
        body = try c.decodeIfPresent(Data.self, forKey: .body)
        queuedAt = try c.decode(Date.self, forKey: .queuedAt)
        ownerUserID = try c.decodeIfPresent(String.self, forKey: .ownerUserID)
        groupID = try c.decodeIfPresent(String.self, forKey: .groupID)
        blocksGroup = try c.decodeIfPresent(Bool.self, forKey: .blocksGroup) ?? false
        waitsForGroup = try c.decodeIfPresent(Bool.self, forKey: .waitsForGroup) ?? false
        label = try c.decodeIfPresent(String.self, forKey: .label)
        attempts = try c.decodeIfPresent(Int.self, forKey: .attempts) ?? 0
        lastError = try c.decodeIfPresent(String.self, forKey: .lastError)
        failed = try c.decodeIfPresent(Bool.self, forKey: .failed) ?? false
    }

    public static func insert<Row: Encodable & Identifiable>(
        into table: String,
        _ rows: [Row],
        qid: UUID = UUID(),
        queuedAt: Date = Date(),
        ownerUserID: String? = nil,
        groupID: String? = nil,
        blocksGroup: Bool = false,
        waitsForGroup: Bool = false,
        label: String? = nil
    ) throws -> PendingWrite where Row.ID == String {
        PendingWrite(
            qid: qid,
            table: table,
            action: .insert,
            rowIDs: rows.map(\.id),
            body: try encode(rows),
            queuedAt: queuedAt,
            ownerUserID: ownerUserID,
            groupID: groupID,
            blocksGroup: blocksGroup,
            waitsForGroup: waitsForGroup,
            label: label
        )
    }

    public static func update<Body: Encodable>(
        _ table: String,
        id: String,
        _ body: Body,
        qid: UUID = UUID(),
        queuedAt: Date = Date(),
        ownerUserID: String? = nil,
        groupID: String? = nil,
        blocksGroup: Bool = false,
        waitsForGroup: Bool = false
    ) throws -> PendingWrite {
        PendingWrite(
            qid: qid,
            table: table,
            action: .update,
            rowIDs: [id],
            body: try encode(body),
            queuedAt: queuedAt,
            ownerUserID: ownerUserID,
            groupID: groupID,
            blocksGroup: blocksGroup,
            waitsForGroup: waitsForGroup
        )
    }

    public static func delete(
        from table: String,
        id: String,
        qid: UUID = UUID(),
        queuedAt: Date = Date(),
        ownerUserID: String? = nil,
        groupID: String? = nil,
        blocksGroup: Bool = false,
        waitsForGroup: Bool = false
    ) -> PendingWrite {
        PendingWrite(
            qid: qid,
            table: table,
            action: .delete,
            rowIDs: [id],
            body: nil,
            queuedAt: queuedAt,
            ownerUserID: ownerUserID,
            groupID: groupID,
            blocksGroup: blocksGroup,
            waitsForGroup: waitsForGroup
        )
    }

    /// The rows of an insert, or the body of an update, read back as `type`.
    public func decodedBody<Body: Decodable>(_ type: Body.Type) -> Body? {
        guard let body else { return nil }
        return try? JSONDecoder().decode(type, from: body)
    }

    private static func encode<Value: Encodable>(_ value: Value) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(value)
    }
}

/// How a write failed, which decides what the queue does with it.
public enum WriteFailure: Error, Hashable, Sendable {
    /// The database will reject it however often it is sent. It is kept and
    /// marked failed, and the writes behind it still go.
    case rejected(String)
    /// A server error or a timeout. The flush stops, so no later write can
    /// overtake it, until the write has failed `maxAttempts` times.
    case retryable(String)
    /// No connection. The flush stops and the attempt is not counted, so a
    /// workout logged without signal never turns into failed writes.
    case offline(String)
    /// Signed out or an expired token. The flush stops and the attempt is not
    /// counted, so waiting for sign-in never turns a write into a failure.
    case unauthorized(String)
}

/// A durable queue of writes, so logging a set never fails for lack of signal.
/// Saved as JSON after every change. Nothing in it is dropped by the queue
/// itself: a rejected write stays until it is withdrawn.
public actor Outbox {
    public struct FlushResult: Hashable, Sendable {
        public var sent = 0
        public var failed = 0
        public var kept = 0

        public init(sent: Int = 0, failed: Int = 0, kept: Int = 0) {
            self.sent = sent
            self.failed = failed
            self.kept = kept
        }
    }

    private struct Envelope: Codable {
        var ownerUserID: String?
        var items: [PendingWrite]
    }

    private static let errorLength = 200
    /// A sync setting, not a coaching number: how many retryable failures a
    /// write may have before it is marked failed so the queue behind it moves.
    public static let defaultMaxAttempts = 10

    private let fileURL: URL?
    private let maxAttempts: Int
    public private(set) var ownerUserID: String?
    private var items: [PendingWrite]
    private var inFlight: Set<UUID> = []
    private var running: Task<FlushResult, Never>?

    /// With no file the queue lives in memory only.
    public init(fileURL: URL?, ownerUserID: String? = nil, maxAttempts: Int = Outbox.defaultMaxAttempts) {
        self.fileURL = fileURL
        self.maxAttempts = max(1, maxAttempts)
        if let fileURL, let data = try? Data(contentsOf: fileURL) {
            if let envelope = try? JSONDecoder().decode(Envelope.self, from: data) {
                items = envelope.items
                self.ownerUserID = envelope.ownerUserID ?? ownerUserID
            } else if let saved = try? JSONDecoder().decode([PendingWrite].self, from: data) {
                items = saved
                self.ownerUserID = ownerUserID
            } else {
                items = []
                self.ownerUserID = ownerUserID
            }
        } else {
            items = []
            self.ownerUserID = ownerUserID
        }
    }

    public var all: [PendingWrite] { items }
    public var count: Int { items.count }
    public var failedCount: Int { items.filter(\.failed).count }

    /// Persists one write durably before returning. Rolls back in memory if saving fails.
    public func enqueue(_ write: PendingWrite) throws {
        try enqueue([write])
    }

    /// Persists a batch of writes atomically in a single file write. Rolls back
    /// all of them in memory if saving fails.
    public func enqueue(_ writes: [PendingWrite]) throws {
        guard !writes.isEmpty else { return }
        let previousItems = items
        let previousOwner = ownerUserID
        if ownerUserID == nil, items.isEmpty {
            ownerUserID = writes.compactMap(\.ownerUserID).first
        }
        let stamped = writes.map { write -> PendingWrite in
            var copy = write
            if copy.ownerUserID == nil { copy.ownerUserID = ownerUserID }
            return copy
        }
        items.append(contentsOf: stamped)
        do {
            try save()
        } catch {
            items = previousItems
            ownerUserID = previousOwner
            throw error
        }
    }

    /// Takes a write out before it has been sent. Returns false when it is being
    /// sent right now, is already gone, or the removal could not be saved (it
    /// would come back after a relaunch); the caller then has to undo it with a
    /// write of its own.
    public func withdraw(_ qid: UUID) -> Bool {
        guard !inFlight.contains(qid), let index = items.firstIndex(where: { $0.qid == qid }) else { return false }
        let removed = items.remove(at: index)
        do {
            try save()
        } catch {
            items.insert(removed, at: index)
            return false
        }
        return true
    }

    public func contains(_ qid: UUID) -> Bool {
        items.contains { $0.qid == qid }
    }

    /// Sends queued writes in order. A second call while one is running waits
    /// for that one rather than sending anything twice. When `userID` is given,
    /// writes owned by any other account are refused and kept untouched.
    public func flush(
        forUserID userID: String? = nil,
        using send: @escaping @Sendable (PendingWrite) async throws -> Void
    ) async -> FlushResult {
        if let userID, let ownerUserID, ownerUserID != userID {
            return FlushResult(sent: 0, failed: 0, kept: items.count)
        }
        if let running { return await running.value }
        let task = Task { await drain(forUserID: userID, send) }
        running = task
        let result = await task.value
        if running == task { running = nil }
        return result
    }

    private func drain(
        forUserID userID: String?,
        _ send: @Sendable (PendingWrite) async throws -> Void
    ) async -> FlushResult {
        var result = FlushResult()
        var attempted: Set<UUID> = []
        var blockedGroups: Set<String> = []
        var failedGroups: Set<String> = []
        var blockedRowIDs: Set<String> = []

        while let next = items.first(where: { !attempted.contains($0.qid) }) {
            attempted.insert(next.qid)
            if let userID, next.ownerUserID != userID {
                continue
            }
            if isBlocked(next, blockedGroups: blockedGroups, failedGroups: failedGroups, blockedRowIDs: blockedRowIDs) {
                continue
            }

            inFlight.insert(next.qid)
            let failure: WriteFailure?
            do {
                try await send(next)
                failure = nil
            } catch let error as WriteFailure {
                failure = error
            } catch {
                failure = .retryable(String(describing: error))
            }
            inFlight.remove(next.qid)

            var rejection: String?
            switch failure {
            case nil:
                items.removeAll { $0.qid == next.qid }
                result.sent += 1
            case .rejected(let message)?:
                rejection = message
            case .retryable(let message)?:
                if next.attempts + 1 >= maxAttempts {
                    rejection = "Gave up after \(next.attempts + 1) tries: \(message)"
                } else {
                    mark(next.qid, error: message, failed: false)
                    try? save()
                    result.kept = items.count
                    return result
                }
            case .unauthorized(let message)?, .offline(let message)?:
                if !next.failed {
                    mark(next.qid, error: message, failed: false, counts: false)
                }
                try? save()
                result.kept = items.count
                return result
            }
            if let rejection {
                mark(next.qid, error: rejection, failed: true)
                result.failed += 1
                if let group = next.groupID {
                    failedGroups.insert(group)
                    if next.blocksGroup { blockedGroups.insert(group) }
                }
                for id in next.rowIDs { blockedRowIDs.insert(id) }
            }
            try? save()
        }
        result.kept = items.count
        return result
    }

    private func isBlocked(
        _ write: PendingWrite,
        blockedGroups: Set<String>,
        failedGroups: Set<String>,
        blockedRowIDs: Set<String>
    ) -> Bool {
        if let group = write.groupID {
            if blockedGroups.contains(group) { return true }
            if write.waitsForGroup && failedGroups.contains(group) { return true }
        }
        if write.action != .insert, write.rowIDs.contains(where: { blockedRowIDs.contains($0) }) {
            return true
        }
        return false
    }

    private func mark(_ qid: UUID, error: String, failed: Bool, counts: Bool = true) {
        guard let index = items.firstIndex(where: { $0.qid == qid }) else { return }
        if counts { items[index].attempts += 1 }
        items[index].lastError = String(error.prefix(Self.errorLength))
        items[index].failed = failed
    }

    private func save() throws {
        guard let fileURL else { return }
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let envelope = Envelope(ownerUserID: ownerUserID, items: items)
        try JSONEncoder().encode(envelope).write(to: fileURL, options: [.atomic])
    }
}
