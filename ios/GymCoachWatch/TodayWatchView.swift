import GymCoachCore
import SwiftUI

struct TodayWatchView: View {
    let model: WatchAppModel

    var body: some View {
        NavigationStack {
            Group {
                if let plan = model.plan, !plan.slots.isEmpty {
                    if model.isPlanForToday {
                        planContent(plan)
                    } else {
                        stalePlanContent(plan)
                    }
                } else {
                    emptyContent
                }
            }
            .background(WatchPalette.background)
            .navigationTitle(model.isPlanForToday ? (model.plan?.dayName ?? "Gym Coach") : "Gym Coach")
        }
        .onAppear {
            model.flushPendingSummaries()
            model.refreshPlan()
        }
    }

    private func planContent(_ plan: PlanSummary) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                WatchActionPill("Start", systemImage: "play.fill", prominent: true) {
                    _ = model.startSession()
                }
                .accessibilityHint("Starts today's guided session")

                if let status = model.statusMessage {
                    statusBanner(status)
                }

                if !model.pendingSummaries.isEmpty {
                    pendingSyncBanner
                }

                if !plan.sessionWarnings.isEmpty {
                    WatchPlateCard {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(plan.sessionWarnings, id: \.self) { warning in
                                Label(warning, systemImage: "exclamationmark.triangle.fill")
                                    .font(.caption2)
                                    .foregroundStyle(WatchPalette.warn)
                            }
                        }
                    }
                }

                if let warmup = plan.warmupNote, !warmup.isEmpty {
                    Text(warmup)
                        .font(.caption2)
                        .foregroundStyle(WatchPalette.muted)
                        .padding(.horizontal, 4)
                }

                VStack(spacing: 6) {
                    ForEach(plan.slots) { slot in
                        exerciseRow(slot)
                    }
                }

                Button {
                    model.flushPendingSummaries()
                    model.refreshPlan()
                } label: {
                    Label("Sync from iPhone", systemImage: "arrow.clockwise")
                        .font(.caption2)
                        .foregroundStyle(WatchPalette.muted)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 4)
            .padding(.bottom, 12)
        }
    }

    private func stalePlanContent(_ plan: PlanSummary) -> some View {
        ScrollView {
            VStack(spacing: 10) {
                Image(systemName: "calendar.badge.exclamationmark")
                    .font(.title2)
                    .foregroundStyle(WatchPalette.warn)
                Text("Plan out of date")
                    .font(.headline)
                    .foregroundStyle(WatchPalette.ink)
                Text(model.statusMessage ?? "Saved plan (\(plan.dayName)) is from \(model.formattedDate(plan.date)), not today. Open Gym Coach on your iPhone to sync today's session.")
                    .font(.caption2)
                    .foregroundStyle(WatchPalette.muted)
                    .multilineTextAlignment(.center)
                if !model.pendingSummaries.isEmpty {
                    pendingSyncBanner
                }
                WatchActionPill("Sync Today's Plan", systemImage: "arrow.clockwise", prominent: true) {
                    model.flushPendingSummaries()
                    model.refreshPlan()
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 12)
        }
    }

    private func statusBanner(_ message: String) -> some View {
        WatchPlateCard {
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .font(.caption2)
                .foregroundStyle(WatchPalette.warn)
        }
    }

    private var pendingSyncBanner: some View {
        let count = model.pendingSummaries.count
        return WatchPlateCard {
            Label(
                "\(count) \(count == 1 ? "workout" : "workouts") waiting to sync to iPhone",
                systemImage: "clock.arrow.circlepath"
            )
            .font(.caption2)
            .foregroundStyle(WatchPalette.muted)
        }
    }

    private func exerciseRow(_ slot: PlanSlot) -> some View {
        WatchPlateCard {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(slot.exerciseName)
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(WatchPalette.ink)
                        .lineLimit(2)
                    Spacer(minLength: 4)
                    Text("\(slot.sets)×\(slot.resolvedTargetReps)")
                        .watchNumeral(.caption)
                        .foregroundStyle(WatchPalette.accent)
                }

                HStack(spacing: 6) {
                    Text(WatchText.load(slot.targetLoad, unit: slot.targetUnit, perHand: slot.perHand))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(WatchPalette.muted)
                    if let rest = WatchText.rest(slot.restSeconds) {
                        Text("· \(rest)")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(WatchPalette.muted)
                    }
                }

                if !slot.dontCues.isEmpty {
                    Label(slot.dontCues.joined(separator: " · "), systemImage: "exclamationmark.triangle.fill")
                        .font(.caption2)
                        .foregroundStyle(WatchPalette.warn)
                        .lineLimit(2)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var emptyContent: some View {
        ScrollView {
            VStack(spacing: 10) {
                Image(systemName: "figure.strengthtraining.traditional")
                    .font(.title2)
                    .foregroundStyle(WatchPalette.accent)
                Text("No plan synced")
                    .font(.headline)
                    .foregroundStyle(WatchPalette.ink)
                Text(model.statusMessage ?? "Open Gym Coach on your iPhone to sync today's session.")
                    .font(.caption2)
                    .foregroundStyle(WatchPalette.muted)
                    .multilineTextAlignment(.center)
                if !model.pendingSummaries.isEmpty {
                    pendingSyncBanner
                }
                WatchActionPill("Refresh", systemImage: "arrow.clockwise") {
                    model.flushPendingSummaries()
                    model.refreshPlan()
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 12)
        }
    }
}
