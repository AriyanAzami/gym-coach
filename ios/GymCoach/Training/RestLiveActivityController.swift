import ActivityKit
import Foundation
import GymCoachCore

/// Pure derivation from the in-app rest timer and focused exercise into the
/// Live Activity content state.
enum RestLiveActivityState {
    static func derive(rest: RestState?, focused: LogExercise?) -> RestActivityAttributes.ContentState? {
        guard let rest else { return nil }
        let startedAt = rest.endsAt.addingTimeInterval(-TimeInterval(max(rest.seconds, 0)))
        guard let focused else {
            return RestActivityAttributes.ContentState(
                exerciseName: rest.exerciseName,
                setNumber: 0,
                totalSets: 0,
                nextWeight: nil,
                nextUnit: nil,
                nextReps: nil,
                perHand: false,
                startedAt: startedAt,
                endsAt: rest.endsAt
            )
        }
        let nextSet = focused.sets.first { $0.status == .next }
        let totalSets = max(focused.targetSets, focused.sets.count)
        let setNumber = nextSet?.number ?? min(focused.loggedCount + 1, max(totalSets, 1))
        let draft = nextSet?.draft ?? focused.target
        return RestActivityAttributes.ContentState(
            exerciseName: focused.name,
            setNumber: setNumber,
            totalSets: totalSets,
            nextWeight: draft.load,
            nextUnit: focused.unit,
            nextReps: draft.reps > 0 ? draft.reps : nil,
            perHand: focused.perHand,
            startedAt: startedAt,
            endsAt: rest.endsAt
        )
    }
}

@MainActor
protocol RestLiveActivityControlling: AnyObject {
    func startOrUpdate(sessionID: String, state: RestActivityAttributes.ContentState)
    func end()
}

@MainActor
final class NoopRestLiveActivityController: RestLiveActivityControlling {
    func startOrUpdate(sessionID: String, state: RestActivityAttributes.ContentState) {}
    func end() {}
}

@MainActor
final class ActivityKitRestLiveActivityController: RestLiveActivityControlling {
    func startOrUpdate(sessionID: String, state: RestActivityAttributes.ContentState) {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        Task { await Self.apply(sessionID: sessionID, state: state) }
    }

    func end() {
        Task { await Self.endAll() }
    }

    private nonisolated static func apply(sessionID: String, state: RestActivityAttributes.ContentState) async {
        let content = ActivityContent(state: state, staleDate: state.endsAt)
        var updated = false
        for activity in Activity<RestActivityAttributes>.activities {
            if !updated, activity.attributes.sessionID == sessionID, activity.activityState == .active {
                await activity.update(content)
                updated = true
            } else {
                await activity.end(nil, dismissalPolicy: .immediate)
            }
        }
        if !updated {
            _ = try? Activity.request(
                attributes: RestActivityAttributes(sessionID: sessionID),
                content: content,
                pushType: nil
            )
        }
    }

    private nonisolated static func endAll() async {
        for activity in Activity<RestActivityAttributes>.activities {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
    }
}
