import Foundation

/// Persists completed Apple Watch session summaries on disk until the iPhone
/// acknowledges receipt.
public struct WatchPendingSummaryStore: Sendable {
    public let fileURL: URL

    public init(fileURL: URL = Self.defaultURL()) {
        self.fileURL = fileURL
    }

    public static func defaultURL() -> URL {
        URL.applicationSupportDirectory
            .appending(path: "watch", directoryHint: .isDirectory)
            .appending(path: "pending-summaries.json")
    }

    /// Reads the file one summary at a time, so one bad entry does not cost
    /// the others. Whatever cannot be read is kept in a `.corrupt-` copy next to
    /// the file before the readable part is written back.
    public func load() -> [WatchSessionSummary] {
        read().items
    }

    /// `safe` is false when an unreadable file could not be set aside, so
    /// writing over it would lose what it holds.
    private func read() -> (items: [WatchSessionSummary], safe: Bool) {
        let data: Data
        do {
            data = try Data(contentsOf: fileURL)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return ([], true)
        } catch {
            return ([], false)
        }
        guard let entries = try? JSONDecoder().decode([Entry].self, from: data) else {
            return ([], setAside(move: true))
        }
        let readable = entries.compactMap(\.summary)
        if readable.count < entries.count {
            guard setAside(move: false) else { return (readable, false) }
            try? write(readable)
        }
        return (readable, true)
    }

    private func itemsToRewrite() throws -> [WatchSessionSummary] {
        let (items, safe) = read()
        guard safe else { throw CocoaError(.fileWriteUnknown) }
        return items
    }

    private struct Entry: Decodable {
        let summary: WatchSessionSummary?

        init(from decoder: Decoder) throws {
            summary = try? WatchSessionSummary(from: decoder)
        }
    }

    private func setAside(move: Bool) -> Bool {
        let stamp = Int(Date().timeIntervalSince1970)
        let name = "\(fileURL.deletingPathExtension().lastPathComponent).corrupt-\(stamp)-\(UUID().uuidString.prefix(8)).json"
        let aside = fileURL.deletingLastPathComponent().appending(path: name)
        do {
            if move {
                try FileManager.default.moveItem(at: fileURL, to: aside)
            } else {
                try FileManager.default.copyItem(at: fileURL, to: aside)
            }
            return true
        } catch {
            return false
        }
    }

    @discardableResult
    public func save(_ summary: WatchSessionSummary) throws -> [WatchSessionSummary] {
        var items = try itemsToRewrite()
        if let index = items.firstIndex(where: { $0.id == summary.id }) {
            items[index] = summary
        } else {
            items.append(summary)
        }
        try write(items)
        return items
    }

    @discardableResult
    public func acknowledge(_ summaryID: String) throws -> [WatchSessionSummary] {
        var items = try itemsToRewrite()
        let originalCount = items.count
        items.removeAll { $0.id == summaryID }
        if items.count != originalCount {
            try write(items)
        }
        return items
    }

    public func contains(_ summaryID: String) -> Bool {
        load().contains { $0.id == summaryID }
    }

    private func write(_ items: [WatchSessionSummary]) throws {
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try JSONEncoder().encode(items).write(to: fileURL, options: [.atomic])
    }
}

/// Evaluates rest countdown deadlines (`endsAt`) so Watch haptics and page
/// advance recover accurately after wrist-down suspension or foreground resume.
public struct WatchRestSchedule: Equatable, Sendable {
    public enum Action: Equatable, Sendable {
        case finished(playHaptic: Bool)
        case playWarning(remainingSeconds: TimeInterval)
        case waitForWarning(secondsUntilWarning: TimeInterval)
        case waitForEnd(remainingSeconds: TimeInterval)
    }

    public static let warningLeadSeconds: TimeInterval = 10
    public static let lateHapticWindowSeconds: TimeInterval = 30

    public let totalSeconds: Int
    public let endsAt: Date
    public var warningPlayed: Bool

    public init(totalSeconds: Int, endsAt: Date, warningPlayed: Bool = false) {
        self.totalSeconds = totalSeconds
        self.endsAt = endsAt
        self.warningPlayed = warningPlayed
    }

    public func evaluate(at now: Date) -> Action {
        let remaining = endsAt.timeIntervalSince(now)
        if remaining <= 0 {
            let elapsedSinceEnd = now.timeIntervalSince(endsAt)
            return .finished(playHaptic: elapsedSinceEnd < Self.lateHapticWindowSeconds)
        }
        if totalSeconds > Int(Self.warningLeadSeconds), !warningPlayed {
            if remaining <= Self.warningLeadSeconds {
                return .playWarning(remainingSeconds: remaining)
            }
            return .waitForWarning(secondsUntilWarning: remaining - Self.warningLeadSeconds)
        }
        return .waitForEnd(remainingSeconds: remaining)
    }
}
