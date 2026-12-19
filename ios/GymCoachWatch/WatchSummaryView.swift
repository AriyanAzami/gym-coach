import GymCoachCore
import SwiftUI

struct WatchSummaryView: View {
    let summary: WatchSessionSummary
    let sentToPhone: Bool
    let savedToHealth: Bool
    let onDone: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(WatchPalette.accent)
                    Text(summary.dayName)
                        .font(.headline)
                        .foregroundStyle(WatchPalette.ink)
                        .lineLimit(1)
                }

                WatchPlateCard {
                    VStack(alignment: .leading, spacing: 6) {
                        metricRow("Sets", value: "\(summary.completedSets.count)")
                        metricRow("Duration", value: formattedDuration)
                        metricRow("Avg HR", value: formattedAvgHR)
                        metricRow("Active kcal", value: formattedCalories)
                    }
                }

                VStack(alignment: .leading, spacing: 3) {
                    Label(
                        sentToPhone ? "Sent to iPhone" : "Will sync to iPhone",
                        systemImage: sentToPhone ? "iphone.and.arrow.forward" : "arrow.triangle.2.circlepath"
                    )
                    .font(.caption2)
                    .foregroundStyle(WatchPalette.muted)

                    if savedToHealth {
                        Label("Saved to Apple Health", systemImage: "heart.fill")
                            .font(.caption2)
                            .foregroundStyle(WatchPalette.muted)
                    }
                }
                .padding(.horizontal, 4)

                WatchActionPill("Done", prominent: true, action: onDone)
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 8)
        }
        .background(WatchPalette.background)
    }

    private func metricRow(_ title: String, value: String) -> some View {
        HStack {
            Text(title)
                .font(.caption2)
                .foregroundStyle(WatchPalette.muted)
            Spacer()
            Text(value)
                .watchNumeral(.metric)
                .foregroundStyle(WatchPalette.ink)
        }
    }

    private var formattedDuration: String {
        let mins = WorkoutPrefill.rounded(summary.workout.durationMin)
            ?? max(1, Int((summary.endedAt.timeIntervalSince(summary.startedAt) / 60).rounded()))
        return "\(mins) min"
    }

    private var formattedAvgHR: String {
        guard let hr = WorkoutPrefill.rounded(summary.workout.avgHR), hr > 0 else { return "—" }
        return "\(hr) bpm"
    }

    private var formattedCalories: String {
        guard let kcal = WorkoutPrefill.rounded(summary.workout.activeCalories) else { return "—" }
        return "\(kcal) kcal"
    }
}
