import AppIntents
import Foundation

/// Siri / Shortcuts intent on iPhone: opens Today and starts (or resumes) today's
/// planned session through `TodayModel.start()`.
struct StartTodaySessionIntent: AppIntent {
    static let title: LocalizedStringResource = "Start Today's Session"
    static let description = IntentDescription("Opens Today in Gym Coach and starts today's training session.")
    static let openAppWhenRun: Bool = true

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let app = AppModel.shared
        app.router.select(.today)
        if app.training.data == nil {
            await app.training.load()
        }
        let dayName: String?
        if case .plan(let plan) = app.today.state.content {
            dayName = plan.name
        } else {
            dayName = nil
        }

        if await app.today.start() != nil {
            app.watchSync.syncTodayPlan()
            app.router.select(.log)
            if let dayName {
                return .result(dialog: "Started \(dayName).")
            }
            return .result(dialog: "Started today's session.")
        }

        return .result(dialog: "Opened Today in Gym Coach.")
    }
}

struct GymCoachShortcuts: AppShortcutsProvider {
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
