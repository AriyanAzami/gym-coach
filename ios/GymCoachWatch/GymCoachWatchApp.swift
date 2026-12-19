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

    var body: some View {
        Group {
            switch model.route {
            case .today:
                TodayWatchView(model: model)
            case .guided(let session):
                GuidedSessionView(session: session)
            case .summary(let summary, let sentToPhone, let savedToHealth):
                WatchSummaryView(
                    summary: summary,
                    sentToPhone: sentToPhone,
                    savedToHealth: savedToHealth,
                    onDone: { model.returnToToday() }
                )
            }
        }
    }
}
