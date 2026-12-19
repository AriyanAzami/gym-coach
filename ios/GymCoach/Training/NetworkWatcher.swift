import Foundation
import Network

/// Calls back when the network comes back, so queued writes go out without
/// waiting for the next log or the next launch.
@MainActor
final class NetworkWatcher {
    private let onReconnect: @MainActor () -> Void
    private var online = true
    private var monitor: NWPathMonitor?

    init(onReconnect: @escaping @MainActor () -> Void) {
        self.onReconnect = onReconnect
        monitor = Self.start { [weak self] isOnline in
            Task { @MainActor in self?.update(isOnline) }
        }
    }

    private func update(_ isOnline: Bool) {
        defer { online = isOnline }
        if isOnline && !online { onReconnect() }
    }

    private nonisolated static func start(_ onChange: @escaping @Sendable (Bool) -> Void) -> NWPathMonitor {
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { path in onChange(path.status == .satisfied) }
        monitor.start(queue: DispatchQueue(label: "network-watcher"))
        return monitor
    }
}
