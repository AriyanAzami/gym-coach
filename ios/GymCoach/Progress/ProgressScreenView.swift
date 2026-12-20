import Charts
import GymCoachCore
import SwiftUI
import UIKit

struct ProgressScreenView: View {
    @Bindable var model: ProgressModel
    let onOpenSessionInLog: (String) -> Void
    @Environment(\.openURL) private var openURL

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.m) {
                Picker("Progress section", selection: $model.section) {
                    ForEach(ProgressModel.Section.allCases) { item in
                        Text(item.title).tag(item)
                    }
                }
                .pickerStyle(.segmented)

                if let stale = model.store.staleMessage {
                    StatusBanner(kind: .warn, title: "Showing what was loaded earlier", message: stale)
                }

                switch model.section {
                case .lifts: liftsSection
                case .volume: volumeSection
                case .body: bodySection
                case .history: historySection
                }
            }
            .padding(Space.m)
        }
        .background(Palette.background)
        .navigationTitle("Progress")
        .navigationBarTitleDisplayMode(.large)
        .refreshable { await model.refresh() }
        .navigationDestination(for: WorkoutHistoryItem.self) { item in
            WorkoutDetailView(item: item, model: model, onOpenSessionInLog: onOpenSessionInLog)
        }
        .task { await model.appear() }
        .onChange(of: model.section) { _, _ in
            Task { await model.loadCurrentSection() }
        }
    }

    // MARK: - Lifts

    @ViewBuilder
    private var liftsSection: some View {
        let lifts = model.loggedLifts
        if model.store.data == nil {
            if case .failed(let message) = model.store.phase {
                StatusBanner(kind: .bad, title: "Progress could not load", message: message,
                             actionTitle: "Try again", action: { Task { await model.refresh() } })
            } else {
                SwiftUI.ProgressView()
                    .frame(maxWidth: .infinity, minHeight: 220)
            }
        } else if lifts.isEmpty {
            PlateCard {
                VStack(alignment: .leading, spacing: Space.xs) {
                    Text("No lifts logged yet")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(Palette.ink)
                    Text("Finish a session and your strength progression appears here.")
                        .font(.body)
                        .foregroundStyle(Palette.muted)
                }
            }
        } else if let active = model.activeLift {
            VStack(alignment: .leading, spacing: Space.m) {
                PlateCard {
                    VStack(alignment: .leading, spacing: Space.s) {
                        HStack {
                            Text("LIFT")
                                .font(.caption.weight(.bold))
                                .tracking(1)
                                .foregroundStyle(Palette.muted)
                            Spacer()
                            if let rate = model.trainingRatePerWeek {
                                Text("\(TrainingText.number(rate))/wk (4w)")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(Palette.muted)
                            }
                        }
                        Picker("Lift", selection: Binding(
                            get: { active.id },
                            set: { id in Task { await model.selectLift(id) } }
                        )) {
                            ForEach(lifts) { lift in
                                Text(lift.name).tag(lift.id)
                            }
                        }
                        .pickerStyle(.menu)
                        .tint(Palette.ink)
                        .frame(maxWidth: .infinity, alignment: .leading)

                        Picker("Metric", selection: $model.liftMetric) {
                            ForEach(LiftMetric.allCases) { metric in
                                Text(metric.label).tag(metric)
                            }
                        }
                        .pickerStyle(.segmented)

                        Picker("Range", selection: $model.liftRange) {
                            ForEach(LiftRange.allCases) { range in
                                Text(range.label).tag(range)
                            }
                        }
                        .pickerStyle(.segmented)
                    }
                }

                if let error = model.liftError {
                    StatusBanner(kind: .bad, title: "Could not load lift history", message: error,
                                 actionTitle: "Try again", action: { Task { await model.loadLift(active.id, force: true) } })
                } else if model.isLoadingLift && !model.hasLoadedActiveLift {
                    PlateCard {
                        SwiftUI.ProgressView()
                            .frame(maxWidth: .infinity, minHeight: 180)
                    }
                } else {
                    liftChartAndSummary(active: active, summary: model.liftSummary)
                }
            }
        }
    }

    private struct LiftChartPoint: Identifiable {
        let id: String
        let date: Date
        let value: Double
    }

    @ViewBuilder
    private func liftChartAndSummary(active: LoggedLift, summary: LiftSeriesSummary) -> some View {
        let chartPoints: [LiftChartPoint] = summary.exposures.compactMap { exp in
            guard let val = exp.value(for: model.liftMetric) else { return nil }
            return LiftChartPoint(
                id: exp.id,
                date: exp.date.startOfDay(in: model.store.timeZone),
                value: val
            )
        }

        if chartPoints.isEmpty {
            PlateCard {
                VStack(alignment: .leading, spacing: Space.s) {
                    Text("No sessions in this range")
                        .font(.headline)
                        .foregroundStyle(Palette.ink)
                    if model.liftRange != .all {
                        GlassPillButton("Show all") { model.liftRange = .all }
                    }
                }
            }
        } else {
            let domain = paddedDomain(chartPoints.map(\.value))
            PlateCard {
                VStack(alignment: .leading, spacing: Space.s) {
                    HStack(alignment: .firstTextBaseline, spacing: Space.xs) {
                        Text(model.liftMetric == .topLoad ? "Top set load" : "Estimated 1RM (Epley, iPhone only)")
                            .font(.headline)
                            .foregroundStyle(Palette.ink)
                        if active.perHand { PerHandBadge() }
                        Spacer()
                        if let unit = summary.unit {
                            Text(unit.rawValue)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Palette.muted)
                        }
                    }

                    Chart {
                        ForEach(chartPoints) { item in
                            AreaMark(
                                x: .value("Date", item.date),
                                yStart: .value("Baseline", domain.lowerBound),
                                yEnd: .value(model.liftMetric.label, item.value)
                            )
                            .foregroundStyle(Palette.accent.opacity(0.12))

                            LineMark(
                                x: .value("Date", item.date),
                                y: .value(model.liftMetric.label, item.value)
                            )
                            .foregroundStyle(Palette.accent)
                            .lineStyle(StrokeStyle(lineWidth: 2))

                            PointMark(
                                x: .value("Date", item.date),
                                y: .value(model.liftMetric.label, item.value)
                            )
                            .foregroundStyle(Palette.accent)
                            .symbolSize(36)
                        }
                    }
                    .chartYScale(domain: domain)
                    .chartYAxis { AxisMarks(position: .leading) }
                    .frame(height: 200)
                    .accessibilityLabel("\(active.name) \(model.liftMetric.label), \(chartPoints.count) sessions")

                    if let latest = summary.latest {
                        Divider().overlay(Palette.line)
                        liftKPIs(summary: summary, latest: latest)
                    }
                }
            }

            VStack(alignment: .leading, spacing: Space.xs) {
                Text("EXPOSURES (\(summary.exposures.count))")
                    .font(.caption.weight(.bold))
                    .tracking(1)
                    .foregroundStyle(Palette.muted)
                    .padding(.horizontal, Space.xxs)

                VStack(spacing: 0) {
                    ForEach(Array(summary.exposures.reversed().prefix(15).enumerated()), id: \.element.id) { idx, exp in
                        if idx > 0 { Divider().overlay(Palette.line) }
                        HStack(alignment: .firstTextBaseline, spacing: Space.s) {
                            VStack(alignment: .leading, spacing: Space.xxs) {
                                Text(TodayPlanner.display(exp.date, model.store.timeZone))
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(Palette.ink)
                                if !exp.reps.isEmpty {
                                    Text("Reps: \(exp.reps.map(String.init).joined(separator: " / "))")
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(Palette.muted)
                                }
                            }
                            Spacer(minLength: Space.xs)
                            VStack(alignment: .trailing, spacing: Space.xxs) {
                                MetricText(exp.topWeight, unit: exp.unit, role: .inline)
                                if let e1rm = exp.estimated1RM {
                                    Text("e1RM \(TrainingText.number(e1rm)) \(exp.unit.rawValue)")
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(Palette.muted)
                                }
                            }
                        }
                        .padding(.vertical, Space.s)
                        .accessibilityElement(children: .combine)
                    }
                }
                .padding(.horizontal, Space.m)
                .background(Palette.surface, in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: Radius.card, style: .continuous).strokeBorder(Palette.line, lineWidth: 1))
            }
        }
    }

    private func liftKPIs(summary: LiftSeriesSummary, latest: LiftExposure) -> some View {
        let isLoad = model.liftMetric == .topLoad
        let latestVal = isLoad ? latest.topWeight : latest.estimated1RM
        let bestVal = isLoad ? summary.bestWeight : summary.bestEstimated1RM
        let deltaVal = isLoad ? summary.weightDelta : summary.estimated1RMDelta

        return HStack(spacing: Space.m) {
            kpiColumn(title: "Latest", value: latestVal, unit: latest.unit.rawValue)
            kpiColumn(title: "Best", value: bestVal, unit: latest.unit.rawValue)
            if let deltaVal {
                VStack(alignment: .leading, spacing: Space.xxs) {
                    Text("Change")
                        .font(.caption)
                        .foregroundStyle(Palette.muted)
                    let sign = deltaVal > 0 ? "+" : ""
                    Text("\(sign)\(TrainingText.number(deltaVal)) \(latest.unit.rawValue)")
                        .numeral(.inline)
                        .foregroundStyle(deltaVal >= 0 ? Palette.accent : Palette.warnText)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func kpiColumn(title: String, value: Double?, unit: String) -> some View {
        VStack(alignment: .leading, spacing: Space.xxs) {
            Text(title)
                .font(.caption)
                .foregroundStyle(Palette.muted)
            MetricText(value, unit: unit, role: .inline)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Volume

    @ViewBuilder
    private var volumeSection: some View {
        let items = model.volumeItems
        if model.store.data == nil {
            SwiftUI.ProgressView()
                .frame(maxWidth: .infinity, minHeight: 220)
        } else if items.isEmpty {
            PlateCard {
                VStack(alignment: .leading, spacing: Space.xs) {
                    Text("No volume targets")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(Palette.ink)
                    Text("Add a rules document to measure weekly sets against your muscle minimums.")
                        .font(.body)
                        .foregroundStyle(Palette.muted)
                }
            }
        } else {
            let metCount = items.filter(\.isMet).count
            let maxScale = max(
                items.map { max($0.totalSets, $0.target ?? 0) }.max() ?? 1,
                1
            )

            PlateCard {
                VStack(alignment: .leading, spacing: Space.s) {
                    HStack(alignment: .firstTextBaseline) {
                        VStack(alignment: .leading, spacing: Space.xxs) {
                            Text("THIS WEEK")
                                .font(.caption.weight(.bold))
                                .tracking(1)
                                .foregroundStyle(Palette.muted)
                            Text("Weekly hard sets")
                                .font(.title3.weight(.semibold))
                                .foregroundStyle(Palette.ink)
                        }
                        Spacer()
                        Text("\(metCount) of \(items.count) met")
                            .font(.subheadline.weight(.semibold).monospacedDigit())
                            .foregroundStyle(metCount == items.count ? Palette.accent : Palette.muted)
                    }

                    Chart {
                        ForEach(items) { item in
                            BarMark(
                                x: .value("Sets", item.totalSets),
                                y: .value("Muscle", item.muscle)
                            )
                            .foregroundStyle(item.isMet ? Palette.accent : Palette.warn)
                            .cornerRadius(4)

                            if let target = item.target {
                                RectangleMark(
                                    x: .value("Target", target),
                                    y: .value("Muscle", item.muscle),
                                    width: .fixed(2),
                                    height: .ratio(0.85)
                                )
                                .foregroundStyle(Palette.ink)
                            }
                        }
                    }
                    .chartXScale(domain: 0...(maxScale * 1.15))
                    .chartYAxis { AxisMarks(position: .leading) }
                    .frame(height: CGFloat(max(items.count, 1)) * 38 + 20)
                    .accessibilityLabel("Weekly hard sets per muscle, \(metCount) of \(items.count) at target")

                    HStack(spacing: Space.m) {
                        legendDot(color: Palette.accent, label: "Met")
                        legendDot(color: Palette.warn, label: "Short")
                        HStack(spacing: Space.xxs) {
                            Rectangle()
                                .fill(Palette.ink)
                                .frame(width: 2, height: 10)
                            Text("Rules minimum")
                                .font(.caption)
                                .foregroundStyle(Palette.muted)
                        }
                    }
                }
            }

            VStack(spacing: 0) {
                ForEach(Array(items.enumerated()), id: \.element.id) { idx, item in
                    if idx > 0 { Divider().overlay(Palette.line) }
                    HStack(alignment: .firstTextBaseline, spacing: Space.s) {
                        Text("\(idx + 1)")
                            .numeral(.caption)
                            .foregroundStyle(Palette.muted)
                            .frame(width: 20, alignment: .leading)
                        VStack(alignment: .leading, spacing: Space.xxs) {
                            Text(item.muscle.capitalized)
                                .font(.headline)
                                .foregroundStyle(Palette.ink)
                            if let direct = item.directSets {
                                Text("Direct \(TrainingText.number(direct)) · Total \(TrainingText.number(item.totalSets))")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(Palette.muted)
                            }
                        }
                        Spacer(minLength: Space.xs)
                        VStack(alignment: .trailing, spacing: Space.xxs) {
                            let targetText = item.target.map { " / \(TrainingText.number($0))" } ?? ""
                            Text("\(TrainingText.number(item.totalSets))\(targetText)")
                                .numeral(.inline)
                                .foregroundStyle(Palette.ink)
                            Text(item.isMet ? "Met" : "Short \(TrainingText.number(item.shortBy))")
                                .font(.caption.weight(.semibold).monospacedDigit())
                                .foregroundStyle(item.isMet ? Palette.accent : Palette.warnText)
                        }
                    }
                    .padding(.vertical, Space.s)
                    .accessibilityElement(children: .combine)
                }
            }
            .padding(.horizontal, Space.m)
            .background(Palette.surface, in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Radius.card, style: .continuous).strokeBorder(Palette.line, lineWidth: 1))
        }
    }

    private func legendDot(color: Color, label: String) -> some View {
        HStack(spacing: Space.xxs) {
            Circle().fill(color).frame(width: 8, height: 8)
            Text(label).font(.caption).foregroundStyle(Palette.muted)
        }
    }

    // MARK: - Body

    @ViewBuilder
    private var bodySection: some View {
        let bodyData = model.bodyData
        VStack(alignment: .leading, spacing: Space.m) {
            PlateCard {
                VStack(alignment: .leading, spacing: Space.s) {
                    HStack {
                        Text("BODY WEIGHT")
                            .font(.caption.weight(.bold))
                            .tracking(1)
                            .foregroundStyle(Palette.muted)
                        Spacer()
                        Picker("Unit", selection: $model.bodyUnit) {
                            Text("kg").tag(WeightUnit.kg)
                            Text("lb").tag(WeightUnit.lb)
                        }
                        .pickerStyle(.segmented)
                        .frame(width: 110)
                    }

                    Picker("Time frame", selection: $model.bodyRange) {
                        ForEach(BodyRange.allCases) { range in
                            Text(range.label).tag(range)
                        }
                    }
                    .pickerStyle(.segmented)

                    HStack(spacing: Space.xs) {
                        overlayToggle("Trend line", isOn: $model.showLinearTrend)
                        overlayToggle("Average", isOn: $model.showAverage)
                        Spacer()
                    }
                }
            }

            if !bodyData.hasAnyData {
                PlateCard {
                    VStack(alignment: .leading, spacing: Space.xs) {
                        Text("No weigh-ins yet")
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(Palette.ink)
                        Text("Sync from Apple Health or log a weigh-in and your smoothed trend appears here.")
                            .font(.body)
                            .foregroundStyle(Palette.muted)
                    }
                }
            } else {
                PlateCard {
                    VStack(alignment: .leading, spacing: Space.s) {
                        if let latest = bodyData.latest {
                            HStack(alignment: .firstTextBaseline, spacing: Space.s) {
                                MetricText(latest.value, unit: bodyData.unit, role: .title)
                                Text(TodayPlanner.display(latest.date, model.store.timeZone))
                                    .font(.subheadline)
                                    .foregroundStyle(Palette.muted)
                            }
                        }

                        if bodyData.points.isEmpty {
                            Text("No weigh-ins in the last \(model.bodyRange.accessibleLabel.lowercased()).")
                                .font(.subheadline)
                                .foregroundStyle(Palette.muted)
                            if model.bodyRange != .all {
                                GlassPillButton("Show all") { model.bodyRange = .all }
                            }
                        } else {
                            bodyChart(bodyData)
                        }

                        Divider().overlay(Palette.line)
                        bodyStatusFooter(bodyData)
                    }
                }
            }
        }
    }

    private func overlayToggle(_ title: String, isOn: Binding<Bool>) -> some View {
        Button {
            isOn.wrappedValue.toggle()
        } label: {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(isOn.wrappedValue ? Palette.accentInk : Palette.ink)
                .padding(.horizontal, Space.s)
                .padding(.vertical, Space.xs)
                .background(isOn.wrappedValue ? Palette.accent : Palette.surfaceRaised, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn.wrappedValue ? .isSelected : [])
    }

    private func bodyChart(_ data: BodyChartData) -> some View {
        let tz = model.store.timeZone
        var allValues = data.points.map(\.value) + data.points.compactMap(\.smoothed)
        if model.showLinearTrend, let trend = data.linearTrend {
            allValues.append(trend.startValue)
            allValues.append(trend.endValue)
        }
        if model.showAverage, let avg = data.average {
            allValues.append(avg)
        }
        let domain = paddedDomain(allValues)

        return VStack(alignment: .leading, spacing: Space.xs) {
            Chart {
                ForEach(data.points) { pt in
                    let day = pt.date.startOfDay(in: tz)
                    PointMark(
                        x: .value("Date", day),
                        y: .value("Weight", pt.value)
                    )
                    .foregroundStyle(Palette.muted.opacity(0.65))
                    .symbolSize(28)

                    if let smooth = pt.smoothed {
                        LineMark(
                            x: .value("Date", day),
                            y: .value("Smoothed", smooth),
                            series: .value("Series", "7-day trend")
                        )
                        .foregroundStyle(Palette.accent)
                        .lineStyle(StrokeStyle(lineWidth: 2.5))
                        .interpolationMethod(.monotone)
                    }
                }

                if model.showLinearTrend, let trend = data.linearTrend {
                    LineMark(
                        x: .value("Date", trend.startDate.startOfDay(in: tz)),
                        y: .value("Linear trend", trend.startValue),
                        series: .value("Series", "Linear fit")
                    )
                    .foregroundStyle(Palette.warn)
                    .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [5, 4]))

                    LineMark(
                        x: .value("Date", trend.endDate.startOfDay(in: tz)),
                        y: .value("Linear trend", trend.endValue),
                        series: .value("Series", "Linear fit")
                    )
                    .foregroundStyle(Palette.warn)
                    .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                }

                if model.showAverage, let avg = data.average {
                    RuleMark(y: .value("Average", avg))
                        .foregroundStyle(Palette.muted)
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                }
            }
            .chartYScale(domain: domain)
            .chartYAxis { AxisMarks(position: .leading) }
            .frame(height: 210)
            .accessibilityLabel("Body weight trend, \(data.points.count) readings in \(data.unit.rawValue)")

            HStack(spacing: Space.m) {
                legendDot(color: Palette.accent, label: "7-day smoothed")
                legendDot(color: Palette.muted, label: "Weigh-ins")
                if model.showAverage, let avg = data.average {
                    Text("Avg \(avg.formatted(.number.precision(.fractionLength(1)))) \(data.unit.rawValue)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(Palette.muted)
                }
            }
        }
    }

    @ViewBuilder
    private func bodyStatusFooter(_ data: BodyChartData) -> some View {
        VStack(alignment: .leading, spacing: Space.xxs) {
            if let rate = data.rateInDisplayUnit {
                HStack(spacing: Space.xs) {
                    let sign = rate > 0 ? "+" : ""
                    Text("\(sign)\(TrainingText.number(rate)) \(data.unit.rawValue)/wk (3w)")
                        .font(.subheadline.weight(.semibold).monospacedDigit())
                        .foregroundStyle(Palette.ink)
                    if let verdict = data.status?.verdict {
                        verdictBadge(verdict)
                    }
                }
            } else {
                Text("Not enough weeks for a 3-week rate yet.")
                    .font(.footnote)
                    .foregroundStyle(Palette.muted)
            }
            if let protein = data.status?.proteinGPerDay {
                Text("Protein target: \(protein) g/day")
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(Palette.muted)
            }
        }
    }

    @ViewBuilder
    private func verdictBadge(_ verdict: String) -> some View {
        switch verdict {
        case "in_band":
            Text("IN BAND")
                .font(.caption2.weight(.bold))
                .foregroundStyle(Palette.accentInk)
                .padding(.horizontal, Space.xs)
                .padding(.vertical, Space.xxs)
                .background(Palette.accent, in: Capsule())
        case "below_band", "above_band":
            Text(verdict == "below_band" ? "BELOW BAND" : "ABOVE BAND")
                .font(.caption2.weight(.bold))
                .foregroundStyle(Palette.warnText)
                .padding(.horizontal, Space.xs)
                .padding(.vertical, Space.xxs)
                .background(Palette.warn.opacity(0.18), in: Capsule())
        case "stale_rate":
            Text("STALE RATE")
                .font(.caption2.weight(.bold))
                .foregroundStyle(Palette.muted)
                .padding(.horizontal, Space.xs)
                .padding(.vertical, Space.xxs)
                .background(Palette.surfaceRaised, in: Capsule())
        default:
            EmptyView()
        }
    }

    // MARK: - History (Apple Watch / HealthKit)

    @ViewBuilder
    private var historySection: some View {
        if !model.isHealthAvailable {
            PlateCard {
                VStack(alignment: .leading, spacing: Space.xs) {
                    Text("Apple Health is unavailable")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(Palette.ink)
                    Text("Workout history reads Apple Watch workouts from Health on devices that support HealthKit.")
                        .font(.body)
                        .foregroundStyle(Palette.muted)
                }
            }
        } else {
            VStack(alignment: .leading, spacing: Space.m) {
                Picker("Filter", selection: $model.historyFilter) {
                    ForEach(ProgressModel.HistoryFilter.allCases) { filter in
                        Text(filter.title).tag(filter)
                    }
                }
                .pickerStyle(.segmented)

                if let error = model.historyError {
                    StatusBanner(kind: .bad, title: "Could not read Apple Health", message: error,
                                 actionTitle: "Try again", action: { Task { await model.loadWorkoutHistory(force: true) } })
                } else if model.isLoadingHistory && !model.hasLoadedHistory {
                    PlateCard {
                        SwiftUI.ProgressView()
                            .frame(maxWidth: .infinity, minHeight: 180)
                    }
                } else {
                    let items = model.filteredHistoryItems
                    if items.isEmpty {
                        PlateCard {
                            VStack(alignment: .leading, spacing: Space.s) {
                                Text("No workouts in the last \(ProgressModel.workoutHistoryDays) days")
                                    .font(.headline)
                                    .foregroundStyle(Palette.ink)
                                if model.mayLackHealthAccess {
                                    Text("If you expected Apple Watch workouts here, check Health access for Gym Coach in Settings.")
                                        .font(.subheadline)
                                        .foregroundStyle(Palette.muted)
                                    GlassPillButton("Open Settings", systemImage: "gearshape") {
                                        if let url = URL(string: UIApplication.openSettingsURLString) {
                                            openURL(url)
                                        }
                                    }
                                }
                            }
                        }
                    } else {
                        VStack(spacing: Space.s) {
                            ForEach(items) { item in
                                NavigationLink(value: item) {
                                    workoutRow(item)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }
        }
    }

    private func workoutRow(_ item: WorkoutHistoryItem) -> some View {
        let w = item.workout
        let mins = Int((w.duration / 60).rounded())
        return VStack(alignment: .leading, spacing: Space.xs) {
            HStack(alignment: .center, spacing: Space.s) {
                Image(systemName: w.symbolName)
                    .font(.title3)
                    .foregroundStyle(w.isStrength ? Palette.accent : Palette.muted)
                    .frame(width: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text(w.activityName)
                        .font(.headline)
                        .foregroundStyle(Palette.ink)
                    Text(w.start.formatted(date: .abbreviated, time: .shortened))
                        .font(.caption)
                        .foregroundStyle(Palette.muted)
                }
                Spacer(minLength: Space.xs)
                Text("\(mins) min")
                    .numeral(.inline)
                    .foregroundStyle(Palette.ink)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Palette.muted)
            }

            HStack(spacing: Space.m) {
                if let kcal = w.activeKilocalories {
                    Label("\(Int(kcal.rounded())) kcal", systemImage: "flame.fill")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(Palette.muted)
                }
                if let avg = w.avgHeartRate {
                    let maxPart = w.maxHeartRate.map { " / \(Int($0.rounded()))" } ?? ""
                    Label("\(Int(avg.rounded()))\(maxPart) bpm", systemImage: "heart.fill")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(Palette.muted)
                }
                Spacer(minLength: 0)
                if let device = w.sourceDevice {
                    Text(device)
                        .font(.caption)
                        .foregroundStyle(Palette.muted)
                        .lineLimit(1)
                }
            }

            if let sessionTitle = item.matchingSessionTitle {
                HStack(spacing: Space.xxs) {
                    Image(systemName: "link")
                        .font(.caption2)
                        .foregroundStyle(Palette.accent)
                    Text("Gym Coach: \(sessionTitle)")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Palette.accent)
                }
            }
        }
        .padding(Space.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.surface, in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Radius.card, style: .continuous).strokeBorder(Palette.line, lineWidth: 1))
        .accessibilityElement(children: .combine)
    }

    private func paddedDomain(_ values: [Double]) -> ClosedRange<Double> {
        guard let lo = values.min(), let hi = values.max() else { return 0...1 }
        let span = hi - lo
        let pad = span > 0 ? span * 0.15 : max(1, abs(hi) * 0.05)
        return (lo - pad)...(hi + pad)
    }
}
