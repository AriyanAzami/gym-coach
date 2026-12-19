import GymCoachCore
import SwiftUI

struct TodayView: View {
    let model: TodayModel
    let onBanner: (TodayBanner.Action) -> Void
    let onOpenWeb: (WebSection) -> Void
    var onOpenVolume: (() -> Void)? = nil
    let onReloadWeb: () -> Void
    @State private var showingFailedWrites = false

    var body: some View {
        let state = model.state
        ScrollView {
            VStack(alignment: .leading, spacing: Space.m) {
                if case .plan(let plan) = state.content {
                    Text("\(plan.exercises.count) exercises · \(plan.setCount) sets")
                        .font(.subheadline)
                        .foregroundStyle(Palette.muted)
                }
                if let stale = model.store.staleMessage {
                    StatusBanner(kind: .warn, title: "Showing what was loaded earlier", message: stale)
                }
                if model.store.failedWrites > 0 {
                    StatusBanner(
                        kind: .bad,
                        title: "\(model.store.failedWrites) could not be saved",
                        message: "The server refused them. They stay on this phone until they are dealt with.",
                        actionTitle: "Review",
                        action: { showingFailedWrites = true }
                    )
                }
                if let problem = model.startProblem {
                    StatusBanner(kind: .bad, title: "Could not start", message: problem)
                }
                content(state)
            }
            .padding(Space.m)
        }
        .background(Palette.background)
        .navigationTitle(title(state))
        .navigationBarTitleDisplayMode(.large)
        .refreshable { await model.store.load() }
        .sheet(isPresented: $showingFailedWrites) {
            FailedWritesSheet(store: model.store)
        }
    }

    @ViewBuilder
    private func content(_ state: TodayState) -> some View {
        switch state.content {
        case .loading:
            ProgressView()
                .frame(maxWidth: .infinity, minHeight: 240)
        case .failed(let message, let offersReload):
            StatusBanner(
                kind: .bad,
                title: "Today could not load",
                message: message,
                actionTitle: offersReload ? "Reload the web app" : "Try again",
                action: offersReload ? onReloadWeb : { Task { await model.store.load() } }
            )
        case .empty(let empty):
            banners(state.banners)
            PlateCard {
                VStack(alignment: .leading, spacing: Space.s) {
                    Text(empty.title)
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(Palette.ink)
                    Text(empty.message)
                        .font(.body)
                        .foregroundStyle(Palette.muted)
                    GlassPillButton(empty.actionTitle, systemImage: "arrow.up.forward.app") { onOpenWeb(empty.section) }
                }
            }
        case .plan(let plan):
            banners(state.banners)
            if let first = plan.exercises.first {
                plate(first, warmup: plan.plan.warmupNote)
            }
            if plan.exercises.count > 1 {
                VStack(spacing: 0) {
                    ForEach(Array(plan.exercises.dropFirst().enumerated()), id: \.offset) { index, target in
                        if index > 0 { Divider().overlay(Palette.line) }
                        row(target)
                    }
                }
                .padding(.horizontal, Space.m)
                .background(Palette.surface, in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: Radius.card, style: .continuous).strokeBorder(Palette.line, lineWidth: 1))
            }
            if let volume = plan.volume {
                Button {
                    if let onOpenVolume { onOpenVolume() } else { onOpenWeb(.progress) }
                } label: {
                    HStack {
                        Text("\(volume.onTarget) of \(volume.total) muscles on target this week")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Palette.ink)
                        Spacer(minLength: Space.xs)
                        Image(systemName: "chevron.right")
                            .foregroundStyle(Palette.muted)
                    }
                    .frame(minHeight: Hit.minimum)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityHint("Opens Progress")
            }
        }
    }

    private func title(_ state: TodayState) -> String {
        if case .plan(let plan) = state.content { return plan.name }
        return "Today"
    }

    @ViewBuilder
    private func banners(_ banners: [TodayBanner]) -> some View {
        ForEach(banners) { banner in
            StatusBanner(
                kind: banner.kind,
                title: banner.title,
                message: banner.message,
                actionTitle: banner.actionTitle,
                action: banner.action.map { action -> () -> Void in { onBanner(action) } }
            )
        }
    }

    private func plate(_ target: CoachEngine.Target, warmup: String?) -> some View {
        PlateCard {
            VStack(alignment: .leading, spacing: Space.xs) {
                Text("FIRST LIFT")
                    .font(.caption.weight(.bold))
                    .tracking(1)
                    .foregroundStyle(Palette.muted)
                Text(target.name ?? "Unknown exercise")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(Palette.ink)
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: Space.s) {
                        MetricText(target.weight, unit: target.unit, role: .hero)
                        if target.perHand { PerHandBadge() }
                    }
                    VStack(alignment: .leading, spacing: Space.xxs) {
                        MetricText(target.weight, unit: target.unit, role: .hero)
                        if target.perHand { PerHandBadge() }
                    }
                }
                Text(TrainingText.setsByReps(target.sets, target.reps))
                    .numeral(.title)
                    .foregroundStyle(Palette.ink)
                    .accessibilityLabel("\(target.sets ?? 0) sets of \(target.reps ?? 0) reps")
                details(target)
                if let warmup, !warmup.isEmpty {
                    Text(warmup)
                        .font(.footnote)
                        .foregroundStyle(Palette.muted)
                }
            }
        }
    }

    private func row(_ target: CoachEngine.Target) -> some View {
        VStack(alignment: .leading, spacing: Space.xxs) {
            HStack(alignment: .firstTextBaseline, spacing: Space.xs) {
                Text(target.name ?? "Unknown exercise")
                    .font(.headline)
                    .foregroundStyle(Palette.ink)
                if target.perHand { PerHandBadge() }
                Spacer(minLength: Space.xs)
                MetricText(target.weight, unit: target.unit)
            }
            Text(TrainingText.setsByReps(target.sets, target.reps))
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(Palette.ink)
            details(target)
        }
        .padding(.vertical, Space.s)
        .accessibilityElement(children: .combine)
    }

    private func details(_ target: CoachEngine.Target) -> some View {
        VStack(alignment: .leading, spacing: Space.xxs) {
            let last = TrainingText.last(target.lastLogged, timeZone: model.store.timeZone)
            Text([last, TrainingText.rest(target.restS)].compactMap { $0 }.joined(separator: " · "))
                .font(.footnote.monospacedDigit())
                .foregroundStyle(Palette.muted)
            if let label = target.label {
                Text(label)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Palette.warnText)
            }
            if let notes = target.notes, !notes.isEmpty {
                Text(notes)
                    .font(.footnote)
                    .foregroundStyle(Palette.muted)
            }
        }
    }
}
