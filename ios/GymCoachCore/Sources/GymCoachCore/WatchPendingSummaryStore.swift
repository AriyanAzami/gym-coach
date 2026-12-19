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

    public func load() -> [WatchSessionSummary] {
        guard let data = try? Data(contentsOf: fileURL) else { return [] }
        return (try? JSONDecoder().decode([WatchSessionSummary].self, from: data)) ?? []
    }

    @discardableResult
    public func save(_ summary: WatchSessionSummary) throws -> [WatchSessionSummary] {
        var items = load()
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
        var items = load()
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
