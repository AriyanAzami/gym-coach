import SwiftUI

@main
struct GymCoachWatchApp: App {
    @State private var model = WatchAppModel.shared

    var body: some Scene {
        WindowGroup {
            WatchRootView(model: model)
        }
    }
}

struct WatchRootView: View {
    let model: WatchAppModel
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Group {
            switch model.route {
            case .today:
                TodayWatchView(model: model)
            case .guided(let session):
                GuidedSessionView(session: session)
            case .summary(let summary, let savedToHealth):
                WatchSummaryView(
                    summary: summary,
                    deliveryStatus: model.deliveryStatus(for: summary.id),
                    savedToHealth: savedToHealth,
                    onDone: { model.returnToToday() }
                )
            }
        }
        .onChange(of: scenePhase) { _, phase in
            model.handleScenePhase(phase)
        }
    }
}
