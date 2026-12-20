import GymCoachCore
import SwiftUI

struct GuidedSessionView: View {
    @Bindable var session: GuidedWorkoutModel

    var body: some View {
        ZStack {
            TabView(selection: $session.currentPage) {
                ForEach(Array(session.plan.slots.enumerated()), id: \.element.id) { index, slot in
                    ExercisePageView(
                        session: session,
                        slot: slot,
                        pageIndex: index,
                        isCurrentPage: session.currentPage == index,
                        sessionWarnings: index == 0 ? session.plan.sessionWarnings : []
                    )
                    .tag(index)
                }

                FinishWorkoutPageView(session: session)
                    .tag(session.finishPageIndex)
            }
            .tabViewStyle(.verticalPage)
            .background(WatchPalette.background)

            if let rest = session.activeRest {
                RestCountdownOverlay(
                    rest: rest,
                    workoutManager: session.workoutManager,
                    onSkip: { session.skipRest() },
                    onExpired: { session.syncRest() }
                )
                .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: session.activeRest != nil)
    }
}

private struct ExercisePageView: View {
    @Bindable var session: GuidedWorkoutModel
    let slot: PlanSlot
    let pageIndex: Int
    let isCurrentPage: Bool
    let sessionWarnings: [String]
    @FocusState private var crownFocused: Bool
    /// When true the Crown and the plus/minus buttons change the weight, not the reps.
    @State private var editingWeight = false

    private var doneCount: Int {
        session.completedCount(for: slot)
    }

    private var nextSetNumber: Int {
        doneCount + 1
    }

    private var repsInt: Int {
        max(1, Int(session.repsValue(for: slot).rounded()))
    }

    private var repsBinding: Binding<Double> {
        Binding(
            get: { session.repsValue(for: slot) },
            set: { session.setReps($0, for: slot) }
        )
    }

    private var load: WatchLoadDraft {
        session.load(for: slot)
    }

    private var weightMode: Bool {
        editingWeight && load.isAdjustable
    }

    /// The Crown turns in whole load steps away from the target.
    private var loadStepsBinding: Binding<Double> {
        Binding(
            get: { Double(session.load(for: slot).stepsFromTarget) },
            set: { session.setLoadSteps(Int($0.rounded()), for: slot) }
        )
    }

    /// Down to zero, up to double the target (at least ten steps), or past it if the buttons went further.
    private var loadStepsRange: ClosedRange<Double> {
        let lowest = load.lowestSteps
        return Double(lowest)...Double(max(10, -lowest, load.stepsFromTarget))
    }

    private var allDontCues: [String] {
        var combined = slot.dontCues
        for warning in sessionWarnings where !combined.contains(warning) {
            combined.append(warning)
        }
        return combined
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                LiveMetricsStrip(workoutManager: session.workoutManager)

                Text(slot.exerciseName)
                    .font(.headline)
                    .foregroundStyle(WatchPalette.ink)
                    .lineLimit(2)

                setDotsRow

                targetPlate

                if !slot.doCues.isEmpty {
                    cueRow(
                        label: "Do",
                        text: slot.doCues.joined(separator: " · "),
                        systemImage: "checkmark.circle.fill",
                        tint: WatchPalette.accent
                    )
                }

                if !allDontCues.isEmpty {
                    cueRow(
                        label: "Don't",
                        text: allDontCues.joined(separator: " · "),
                        systemImage: "exclamationmark.triangle.fill",
                        tint: WatchPalette.warn
                    )
                }

                WatchActionPill(
                    doneCount >= slot.sets ? "Extra Set \(nextSetNumber)" : "Done Set \(nextSetNumber)",
                    systemImage: "checkmark",
                    prominent: true
                ) {
                    session.completeSet(for: slot, pageIndex: pageIndex)
                }
            }
            .padding(.horizontal, 4)
            .padding(.bottom, 10)
        }
        .onAppear {
            crownFocused = isCurrentPage && session.activeRest == nil
        }
        .onChange(of: isCurrentPage) { _, active in
            crownFocused = active && session.activeRest == nil
        }
        .onChange(of: session.activeRest != nil) { _, resting in
            crownFocused = isCurrentPage && !resting
        }
    }

    private var setDotsRow: some View {
        HStack(spacing: 5) {
            let dotCount = max(slot.sets, doneCount)
            ForEach(0..<max(dotCount, 1), id: \.self) { index in
                Circle()
                    .fill(dotColor(for: index))
                    .frame(width: 8, height: 8)
            }
            Spacer(minLength: 4)
            Text("\(doneCount)/\(slot.sets)")
                .watchNumeral(.caption)
                .foregroundStyle(WatchPalette.muted)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(doneCount) of \(slot.sets) sets done")
    }

    private func dotColor(for index: Int) -> Color {
        if index < doneCount { return WatchPalette.accent }
        if index == doneCount { return WatchPalette.ink }
        return WatchPalette.line
    }

    private var targetPlate: some View {
        WatchPlateCard {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    if let weight = load.weight {
                        Button {
                            guard load.isAdjustable else { return }
                            editingWeight.toggle()
                            crownFocused = isCurrentPage && session.activeRest == nil
                        } label: {
                            HStack(alignment: .firstTextBaseline, spacing: 4) {
                                Text(WatchText.number(weight))
                                    .watchNumeral(.hero)
                                    .foregroundStyle(weightMode ? WatchPalette.accent : WatchPalette.ink)
                                    .contentTransition(.numericText(value: weight))
                                if let unit = load.unit {
                                    Text(unit.rawValue)
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(WatchPalette.muted)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Weight \(WatchText.load(weight, unit: load.unit, perHand: slot.perHand))")
                        .accessibilityHint(load.isAdjustable ? "Switches the Crown between weight and reps" : "")
                    } else {
                        Text("BW")
                            .watchNumeral(.hero)
                            .foregroundStyle(WatchPalette.ink)
                    }
                    Text("×")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(WatchPalette.muted)
                    Text("\(repsInt)")
                        .watchNumeral(.hero)
                        .foregroundStyle(weightMode ? WatchPalette.ink : WatchPalette.accent)
                        .contentTransition(.numericText(value: Double(repsInt)))
                }

                HStack(spacing: 6) {
                    if slot.perHand {
                        Text("PER HAND")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(WatchPalette.muted)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(WatchPalette.surfaceRaised, in: .capsule)
                    }
                    Spacer(minLength: 2)
                    Button {
                        if weightMode {
                            session.adjustLoad(bySteps: -1, for: slot)
                        } else {
                            session.adjustReps(by: -1, for: slot)
                        }
                    } label: {
                        Image(systemName: "minus.circle.fill")
                            .font(.body)
                            .foregroundStyle(WatchPalette.muted)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(weightMode ? "Less weight" : "Fewer reps")

                    Text(weightMode ? "Weight" : "Reps")
                        .font(.caption2)
                        .foregroundStyle(WatchPalette.muted)

                    Button {
                        if weightMode {
                            session.adjustLoad(bySteps: 1, for: slot)
                        } else {
                            session.adjustReps(by: 1, for: slot)
                        }
                    } label: {
                        Image(systemName: "plus.circle.fill")
                            .font(.body)
                            .foregroundStyle(WatchPalette.muted)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(weightMode ? "More weight" : "More reps")
                }
            }
        }
        .focusable(true)
        .focused($crownFocused)
        .digitalCrownRotation(
            weightMode ? loadStepsBinding : repsBinding,
            from: weightMode ? loadStepsRange.lowerBound : 1,
            through: weightMode ? loadStepsRange.upperBound : 50,
            by: 1,
            sensitivity: .medium,
            isContinuous: false,
            isHapticFeedbackEnabled: true
        )
    }

    private func cueRow(label: String, text: String, systemImage: String, tint: Color) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: systemImage)
                .font(.caption)
                .foregroundStyle(tint)
                .padding(.top, 1)
            Text("\(label): \(text)")
                .font(.caption2)
                .foregroundStyle(WatchPalette.ink)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 4)
        .accessibilityElement(children: .combine)
    }
}

private struct FinishWorkoutPageView: View {
    let session: GuidedWorkoutModel

    var body: some View {
        ScrollView {
            VStack(spacing: 10) {
                LiveMetricsStrip(workoutManager: session.workoutManager)

                WatchPlateCard {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(session.plan.dayName)
                            .font(.headline)
                            .foregroundStyle(WatchPalette.ink)
                        Text("\(session.completedSets.count) of \(session.totalPlannedSets) sets logged")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(WatchPalette.muted)
                    }
                }

                WatchActionPill(
                    session.isFinishing ? "Saving…" : "Finish Workout",
                    systemImage: "flag.checkered",
                    prominent: true
                ) {
                    Task { await session.finishWorkout() }
                }
                .disabled(session.isFinishing)
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 8)
        }
    }
}

private struct RestCountdownOverlay: View {
    let rest: WatchRestState
    let workoutManager: WatchWorkoutManager
    let onSkip: () -> Void
    let onExpired: () -> Void

    var body: some View {
        VStack(spacing: 8) {
            LiveMetricsStrip(workoutManager: workoutManager)

            Spacer(minLength: 2)

            Text("REST")
                .font(.caption2.weight(.bold))
                .tracking(1)
                .foregroundStyle(WatchPalette.muted)

            TimelineView(.periodic(from: .now, by: 1)) { context in
                let remaining = max(0, Int(rest.endsAt.timeIntervalSince(context.date).rounded(.up)))
                Text(WatchText.clock(remaining))
                    .watchNumeral(.timer)
                    .foregroundStyle(remaining <= 10 ? WatchPalette.warn : WatchPalette.ink)
                    .contentTransition(.numericText(countsDown: true))
                    .accessibilityLabel("Rest, \(remaining) seconds left")
                    .onChange(of: remaining == 0) { _, expired in
                        if expired { onExpired() }
                    }
                    .onAppear {
                        if remaining == 0 { onExpired() }
                    }
            }

            Text(rest.nextPrompt)
                .font(.caption2)
                .foregroundStyle(WatchPalette.muted)
                .lineLimit(2)
                .multilineTextAlignment(.center)

            Spacer(minLength: 2)

            WatchActionPill("Skip Rest", systemImage: "forward.fill", action: onSkip)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(WatchPalette.background)
    }
}

struct LiveMetricsStrip: View {
    let workoutManager: WatchWorkoutManager

    var body: some View {
        HStack(spacing: 8) {
            metricChip(
                systemImage: "heart.fill",
                tint: WatchPalette.bad,
                value: workoutManager.heartRate.map { "\(Int($0.rounded()))" } ?? "—",
                unit: "bpm"
            )
            Spacer(minLength: 2)
            metricChip(
                systemImage: "flame.fill",
                tint: WatchPalette.warn,
                value: workoutManager.activeCalories.map { "\(Int($0.rounded()))" } ?? "—",
                unit: "kcal"
            )
        }
    }

    private func metricChip(systemImage: String, tint: Color, value: String, unit: String) -> some View {
        HStack(spacing: 3) {
            Image(systemName: systemImage)
                .font(.caption2)
                .foregroundStyle(tint)
            Text(value)
                .watchNumeral(.caption)
                .foregroundStyle(WatchPalette.ink)
            Text(unit)
                .font(.system(size: 10))
                .foregroundStyle(WatchPalette.muted)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(WatchPalette.surfaceRaised, in: .capsule)
        .accessibilityElement(children: .combine)
    }
}
