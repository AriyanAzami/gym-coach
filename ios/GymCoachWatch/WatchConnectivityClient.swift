import Foundation
import GymCoachCore
import WatchConnectivity

/// Keeps the last `PlanSummary` received from the iPhone on disk so the Watch
/// opens directly into today's workout even when offline.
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
/// on startup, requests refreshes when reachable, and delivers completed
/// session summaries via `transferUserInfo` (plus `sendMessage` when reachable).
@MainActor
final class WatchConnectivityClient {
    private let onPlanReceived: @MainActor (PlanSummary) -> Void
    private var delegateBridge: WatchSessionBridgeDelegate?

    init(onPlanReceived: @escaping @MainActor (PlanSummary) -> Void) {
        self.onPlanReceived = onPlanReceived
        activateIfSupported()
    }

    func requestPlan() {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        if let cached = Self.decodePlan(from: session.receivedApplicationContext) {
            onPlanReceived(cached)
        }
        guard session.activationState == .activated, session.isReachable else { return }
        guard let payload = try? WatchMessage.requestPlan.dictionary() else { return }
        session.sendMessage(payload, replyHandler: { [weak self] reply in
            guard let plan = Self.decodePlan(from: reply) else { return }
            Task { @MainActor [weak self] in
                self?.onPlanReceived(plan)
            }
        }, errorHandler: nil)
    }

    /// Sends a completed session to the iPhone. Always queues via `transferUserInfo`
    /// for guaranteed background delivery; also uses `sendMessage` when reachable
    /// for immediate foreground import (the phone deduplicates by summary ID).
    @discardableResult
    func sendCompletedSession(_ summary: WatchSessionSummary) -> Bool {
        guard WCSession.isSupported() else { return false }
        let session = WCSession.default
        guard session.activationState == .activated else { return false }
        guard let payload = try? WatchMessage.sessionCompleted(summary).dictionary() else { return false }
        session.transferUserInfo(payload)
        if session.isReachable {
            session.sendMessage(payload, replyHandler: nil, errorHandler: nil)
        }
        return true
    }

    private func activateIfSupported() {
        guard WCSession.isSupported() else { return }
        let bridge = WatchSessionBridgeDelegate { [weak self] plan in
            Task { @MainActor [weak self] in
                self?.onPlanReceived(plan)
            }
        }
        delegateBridge = bridge
        let session = WCSession.default
        session.delegate = bridge
        session.activate()
    }

    nonisolated static func decodePlan(from dictionary: [String: Any]) -> PlanSummary? {
        guard let message = try? WatchMessage(dictionary: dictionary),
              case .todayPlan(let plan) = message else { return nil }
        return plan
    }

    nonisolated static func decodePlan(from data: Data) -> PlanSummary? {
        guard let message = try? WatchMessage(data: data),
              case .todayPlan(let plan) = message else { return nil }
        return plan
    }
}

private final class WatchSessionBridgeDelegate: NSObject, WCSessionDelegate, @unchecked Sendable {
    private let onPlan: @Sendable (PlanSummary) -> Void

    init(onPlan: @escaping @Sendable (PlanSummary) -> Void) {
        self.onPlan = onPlan
    }

    func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: (any Error)?) {
        guard activationState == .activated else { return }
        if let plan = WatchConnectivityClient.decodePlan(from: session.receivedApplicationContext) {
            onPlan(plan)
        }
    }

    func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        if let plan = WatchConnectivityClient.decodePlan(from: applicationContext) {
            onPlan(plan)
        }
    }

    func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        if let plan = WatchConnectivityClient.decodePlan(from: message) {
            onPlan(plan)
        }
    }

    func session(_ session: WCSession, didReceiveMessageData messageData: Data) {
        if let plan = WatchConnectivityClient.decodePlan(from: messageData) {
            onPlan(plan)
        }
    }
}
