import Foundation
import GymCoachCore
import WatchConnectivity

/// Keeps the last `PlanSummary` received from the iPhone on disk so the Watch
/// can inspect the latest synced plan even when offline.
struct WatchPlanStore {
    let fileURL: URL

    init(fileURL: URL = Self.defaultURL()) {
        self.fileURL = fileURL
    }

    static func defaultURL() -> URL {
        URL.applicationSupportDirectory
            .appending(path: "watch", directoryHint: .isDirectory)
            .appending(path: "last-plan.json")
    }

    func load() -> PlanSummary? {
        guard let data = try? Data(contentsOf: fileURL) else { return nil }
        return try? JSONDecoder().decode(PlanSummary.self, from: data)
    }

    func save(_ plan: PlanSummary) {
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(plan).write(to: fileURL, options: [.atomic])
        } catch {}
    }
}

/// Watch-side WatchConnectivity wrapper. Reads the phone's application context
/// on startup, requests refreshes when reachable, delivers completed session
/// summaries via `transferUserInfo` only (durable single path), and listens for
/// phone acknowledgements.
@MainActor
final class WatchConnectivityClient {
    private let onPlanReceived: @MainActor (PlanSummary) -> Void
    private let onSummaryAcknowledged: @MainActor (String) -> Void
    private let onActivated: @MainActor () -> Void
    private let onTransferFailed: @MainActor (String) -> Void
    private var delegateBridge: WatchSessionBridgeDelegate?

    init(
        onPlanReceived: @escaping @MainActor (PlanSummary) -> Void,
        onSummaryAcknowledged: @escaping @MainActor (String) -> Void = { _ in },
        onActivated: @escaping @MainActor () -> Void = {},
        onTransferFailed: @escaping @MainActor (String) -> Void = { _ in }
    ) {
        self.onPlanReceived = onPlanReceived
        self.onSummaryAcknowledged = onSummaryAcknowledged
        self.onActivated = onActivated
        self.onTransferFailed = onTransferFailed
        activateIfSupported()
    }

    func requestPlan() {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        if let message = Self.decodeMessage(from: session.receivedApplicationContext) {
            handle(message)
        }
        guard session.activationState == .activated, session.isReachable else { return }
        guard let payload = try? WatchMessage.requestPlan.dictionary() else { return }
        session.sendMessage(payload, replyHandler: { [weak self] reply in
            guard let message = Self.decodeMessage(from: reply) else { return }
            Task { @MainActor [weak self] in
                self?.handle(message)
            }
        }, errorHandler: nil)
    }

    /// Queues a completed session to the iPhone via `transferUserInfo` (the
    /// single durable delivery path). Skips enqueuing a duplicate transfer if
    /// an identical summary ID is already outstanding in WatchConnectivity.
    @discardableResult
    func sendCompletedSession(_ summary: WatchSessionSummary) -> Bool {
        guard WCSession.isSupported() else { return false }
        let session = WCSession.default
        guard session.activationState == .activated else { return false }
        guard let payload = try? WatchMessage.sessionCompleted(summary).dictionary() else { return false }

        let alreadyQueued = session.outstandingUserInfoTransfers.contains { transfer in
            Self.completedSessionID(from: transfer.userInfo) == summary.id
        }
        if !alreadyQueued {
            session.transferUserInfo(payload)
        }
        return true
    }

    private func handle(_ message: WatchMessage) {
        switch message {
        case .todayPlan(let plan):
            onPlanReceived(plan)
        case .sessionAcknowledged(let summaryID):
            onSummaryAcknowledged(summaryID)
        case .workoutFinished, .sessionCompleted, .requestPlan:
            break
        }
    }

    private func activateIfSupported() {
        guard WCSession.isSupported() else { return }
        let bridge = WatchSessionBridgeDelegate(
            onMessage: { [weak self] message in
                Task { @MainActor [weak self] in
                    self?.handle(message)
                }
            },
            onActivated: { [weak self] in
                Task { @MainActor [weak self] in
                    self?.onActivated()
                }
            },
            onTransferFailed: { [weak self] summaryID in
                Task { @MainActor [weak self] in
                    self?.onTransferFailed(summaryID)
                }
            }
        )
        delegateBridge = bridge
        let session = WCSession.default
        session.delegate = bridge
        session.activate()
    }

    nonisolated static func decodeMessage(from dictionary: [String: Any]) -> WatchMessage? {
        try? WatchMessage(dictionary: dictionary)
    }

    nonisolated static func decodeMessage(from data: Data) -> WatchMessage? {
        try? WatchMessage(data: data)
    }

    nonisolated static func completedSessionID(from dictionary: [String: Any]) -> String? {
        guard let message = decodeMessage(from: dictionary),
              case .sessionCompleted(let summary) = message else { return nil }
        return summary.id
    }
}

private final class WatchSessionBridgeDelegate: NSObject, WCSessionDelegate, @unchecked Sendable {
    private let onMessage: @Sendable (WatchMessage) -> Void
    private let onActivated: @Sendable () -> Void
    private let onTransferFailed: @Sendable (String) -> Void

    init(
        onMessage: @escaping @Sendable (WatchMessage) -> Void,
        onActivated: @escaping @Sendable () -> Void,
        onTransferFailed: @escaping @Sendable (String) -> Void
    ) {
        self.onMessage = onMessage
        self.onActivated = onActivated
        self.onTransferFailed = onTransferFailed
    }

    func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: (any Error)?) {
        guard activationState == .activated else { return }
        if let message = WatchConnectivityClient.decodeMessage(from: session.receivedApplicationContext) {
            onMessage(message)
        }
        onActivated()
    }

    func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        if let message = WatchConnectivityClient.decodeMessage(from: applicationContext) {
            onMessage(message)
        }
    }

    func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any]) {
        if let message = WatchConnectivityClient.decodeMessage(from: userInfo) {
            onMessage(message)
        }
    }

    func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        if let decoded = WatchConnectivityClient.decodeMessage(from: message) {
            onMessage(decoded)
        }
    }

    func session(_ session: WCSession, didReceiveMessageData messageData: Data) {
        if let decoded = WatchConnectivityClient.decodeMessage(from: messageData) {
            onMessage(decoded)
        }
    }

    func session(_ session: WCSession, didFinish userInfoTransfer: WCSessionUserInfoTransfer, error: (any Error)?) {
        guard error != nil,
              let summaryID = WatchConnectivityClient.completedSessionID(from: userInfoTransfer.userInfo) else { return }
        onTransferFailed(summaryID)
    }
}
