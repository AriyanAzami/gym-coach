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
    public internal(set) var attempts = 0
    public internal(set) var lastError: String?
    /// The database rejected it. It stays queued until it is withdrawn.
    public internal(set) var failed = false

    public var id: UUID { qid }

    init(qid: UUID, table: String, action: Action, rowIDs: [String], body: Data?, queuedAt: Date) {
        self.qid = qid
        self.table = table
        self.action = action
        self.rowIDs = rowIDs
        self.body = body
        self.queuedAt = queuedAt
    }

    public static func insert<Row: Encodable & Identifiable>(
        into table: String, _ rows: [Row], qid: UUID = UUID(), queuedAt: Date = Date()
    ) throws -> PendingWrite where Row.ID == String {
        PendingWrite(qid: qid, table: table, action: .insert, rowIDs: rows.map(\.id), body: try encode(rows), queuedAt: queuedAt)
    }

    public static func update<Body: Encodable>(
        _ table: String, id: String, _ body: Body, qid: UUID = UUID(), queuedAt: Date = Date()
    ) throws -> PendingWrite {
        PendingWrite(qid: qid, table: table, action: .update, rowIDs: [id], body: try encode(body), queuedAt: queuedAt)
    }

    public static func delete(from table: String, id: String, qid: UUID = UUID(), queuedAt: Date = Date()) -> PendingWrite {
        PendingWrite(qid: qid, table: table, action: .delete, rowIDs: [id], body: nil, queuedAt: queuedAt)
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
    /// The network, a timeout or an expired token. The flush stops, so no later
    /// write can overtake it.
    case retryable(String)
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

    private static let errorLength = 200

    private let fileURL: URL?
    private var items: [PendingWrite]
    private var inFlight: Set<UUID> = []
    private var running: Task<FlushResult, Never>?

    /// With no file the queue lives in memory only.
    public init(fileURL: URL?) {
        self.fileURL = fileURL
        if let fileURL, let data = try? Data(contentsOf: fileURL),
           let saved = try? JSONDecoder().decode([PendingWrite].self, from: data) {
            items = saved
        } else {
            items = []
        }
    }

    public var all: [PendingWrite] { items }
    public var count: Int { items.count }
    public var failedCount: Int { items.filter(\.failed).count }

    public func enqueue(_ write: PendingWrite) {
        items.append(write)
        save()
    }

    /// Takes a write out before it has been sent. Returns false when it is being
    /// sent right now or is already gone; the caller then has to undo it with a
    /// write of its own.
    public func withdraw(_ qid: UUID) -> Bool {
        guard !inFlight.contains(qid), let index = items.firstIndex(where: { $0.qid == qid }) else { return false }
        items.remove(at: index)
        save()
        return true
    }

    public func contains(_ qid: UUID) -> Bool {
        items.contains { $0.qid == qid }
    }

    /// Sends queued writes in order. A second call while one is running waits
    /// for that one rather than sending anything twice.
    public func flush(using send: @escaping @Sendable (PendingWrite) async throws -> Void) async -> FlushResult {
        if let running { return await running.value }
        let task = Task { await drain(send) }
        running = task
        let result = await task.value
        if running == task { running = nil }
        return result
    }

    private func drain(_ send: @Sendable (PendingWrite) async throws -> Void) async -> FlushResult {
        var result = FlushResult()
        var attempted: Set<UUID> = []
        while let next = items.first(where: { !attempted.contains($0.qid) }) {
            attempted.insert(next.qid)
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

            switch failure {
            case nil:
                items.removeAll { $0.qid == next.qid }
                result.sent += 1
            case .rejected(let message)?:
                mark(next.qid, error: message, failed: true)
                result.failed += 1
            case .retryable(let message)?:
                mark(next.qid, error: message, failed: false)
                save()
                result.kept = items.count
                return result
            }
            save()
        }
        result.kept = items.count
        return result
    }

    private func mark(_ qid: UUID, error: String, failed: Bool) {
        guard let index = items.firstIndex(where: { $0.qid == qid }) else { return }
        items[index].attempts += 1
        items[index].lastError = String(error.prefix(Self.errorLength))
        items[index].failed = failed
    }

    /// A save that fails leaves the queue working in memory; the next change
    /// tries again.
    private func save() {
        guard let fileURL else { return }
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(items).write(to: fileURL, options: [.atomic])
        } catch {}
    }
}
