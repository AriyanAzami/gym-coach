import AppIntents
import Foundation

/// Siri / App Shortcuts intent on Apple Watch: opens the guided session for
/// today's synced plan immediately, refusing stale cached plans.
struct StartTodaySessionIntent: AppIntent {
    static let title: LocalizedStringResource = "Start Today's Session"
    static let description = IntentDescription("Opens Gym Coach on Apple Watch and starts today's guided workout.")
    static let openAppWhenRun: Bool = true

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let model = WatchAppModel.shared
        if model.startSession(), let dayName = model.plan?.dayName {
            return .result(dialog: "Starting \(dayName).")
        }
        if let plan = model.plan, model.isPlanStale {
            return .result(
                dialog: "Your saved plan is from \(model.formattedDate(plan.date)), not today. Open Gym Coach on your iPhone to sync today's plan."
            )
        }
        return .result(dialog: "Open Gym Coach on your iPhone to sync today's plan.")
    }
}

struct GymCoachWatchShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: StartTodaySessionIntent(),
            phrases: [
                "Start today's session in \(.applicationName)",
                "Start my workout in \(.applicationName)",
            ],
            shortTitle: "Start Today's Session",
            systemImageName: "figure.strengthtraining.traditional"
        )
    }
}
