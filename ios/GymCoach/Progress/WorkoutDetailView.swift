import Charts
import GymCoachCore
import SwiftUI

struct WorkoutDetailView: View {
    let item: WorkoutHistoryItem
    let model: ProgressModel
    let onOpenSessionInLog: (String) -> Void

    @State private var sessionDetail: SessionDetail?
    @State private var loadingSession = false
    @State private var sessionError: String?

    private var workout: HealthWorkout { item.workout }
    private var samples: [HeartRateReading] { model.workoutHeartRates[workout.id] ?? [] }
    private var isLoadingHR: Bool { model.loadingHeartRates.contains(workout.id) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.m) {
                summaryPlate
                heartRatePlate
                if let session = item.matchingSession {
                    matchingSessionCard(session)
                }
            }
            .padding(Space.m)
        }
        .background(Palette.background)
        .navigationTitle(workout.activityName)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await model.loadHeartRates(for: workout)
            if let session = item.matchingSession {
                await loadSession(session)
            }
        }
    }

    private var summaryPlate: some View {
        let stats = WorkoutHistoryMapper.heartRateStats(workout: workout, samples: samples)
        let mins = Int((workout.duration / 60).rounded())
        return PlateCard {
            VStack(alignment: .leading, spacing: Space.s) {
                HStack(spacing: Space.xs) {
                    Image(systemName: workout.symbolName)
                        .foregroundStyle(workout.isStrength ? Palette.accent : Palette.muted)
                    Text(workout.start.formatted(date: .abbreviated, time: .shortened))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Palette.ink)
                    Text("– \(workout.end.formatted(date: .omitted, time: .shortened))")
                        .font(.subheadline)
                        .foregroundStyle(Palette.muted)
                }

                if let device = workout.sourceDevice {
                    Text("Recorded on \(device)")
                        .font(.footnote)
                        .foregroundStyle(Palette.muted)
                }

                Divider().overlay(Palette.line)

                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], alignment: .leading, spacing: Space.m) {
                    statBlock("Duration", value: Double(mins), unit: "min")
                    statBlock("Active energy", value: workout.activeKilocalories?.rounded(), unit: "kcal")
                    statBlock("Avg heart rate", value: stats.avg?.rounded(), unit: "bpm")
                    statBlock("Max heart rate", value: stats.max?.rounded(), unit: "bpm")
                }
            }
        }
    }

    private func statBlock(_ label: String, value: Double?, unit: String) -> some View {
        VStack(alignment: .leading, spacing: Space.xxs) {
            Text(label)
                .font(.caption)
                .foregroundStyle(Palette.muted)
            MetricText(value, unit: unit, role: .row)
        }
    }

    private struct IndexedHeartRate: Identifiable {
        let id: Int
        let reading: HeartRateReading
    }

    /// Plain heart-rate chart: the rules document defines no HR zone boundaries,
    /// so we never invent coaching thresholds in Swift.
    private var heartRatePlate: some View {
        PlateCard {
            VStack(alignment: .leading, spacing: Space.s) {
                Text("HEART RATE")
                    .font(.caption.weight(.bold))
                    .tracking(1)
                    .foregroundStyle(Palette.muted)

                if isLoadingHR {
                    SwiftUI.ProgressView()
                        .frame(maxWidth: .infinity, minHeight: 160)
                } else if samples.isEmpty {
                    Text("No heart-rate samples were recorded for this workout.")
                        .font(.subheadline)
                        .foregroundStyle(Palette.muted)
                } else {
                    let bpms = samples.map(\.bpm)
                    let minBPM = bpms.min() ?? 60
                    let maxBPM = bpms.max() ?? 160
                    let floorY = max(30, floor((minBPM - 8) / 10) * 10)
                    let ceilY = max(floorY + 20, ceil((maxBPM + 8) / 10) * 10)
                    let indexed = samples.enumerated().map { IndexedHeartRate(id: $0.offset, reading: $0.element) }

                    Chart(indexed) { item in
                        AreaMark(
                            x: .value("Time", item.reading.date),
                            yStart: .value("Floor", floorY),
                            yEnd: .value("BPM", item.reading.bpm)
                        )
                        .foregroundStyle(Palette.accent.opacity(0.14))

                        LineMark(
                            x: .value("Time", item.reading.date),
                            y: .value("BPM", item.reading.bpm)
                        )
                        .foregroundStyle(Palette.accent)
                        .lineStyle(StrokeStyle(lineWidth: 2))
                    }
                    .chartYScale(domain: floorY...ceilY)
                    .chartYAxis { AxisMarks(position: .leading) }
                    .frame(height: 190)
                    .accessibilityLabel("Heart rate chart with \(samples.count) samples")
                }
            }
        }
    }

    private func matchingSessionCard(_ session: SessionRecord) -> some View {
        PlateCard {
            VStack(alignment: .leading, spacing: Space.s) {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: Space.xxs) {
                        Text("MATCHING GYM COACH SESSION")
                            .font(.caption.weight(.bold))
                            .tracking(1)
                            .foregroundStyle(Palette.muted)
                        Text(item.matchingSessionTitle ?? "Training Session")
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(Palette.ink)
                    }
                    Spacer()
                    Text(session.status.capitalized)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(session.status == "done" ? Palette.accent : Palette.warnText)
                }

                if case .string(let rawZones)? = session.hrZones?["raw"], !rawZones.isEmpty {
                    Text("Saved HR zones: \(rawZones)")
                        .font(.footnote.monospacedDigit())
                        .foregroundStyle(Palette.muted)
                }

                if let notes = session.notes, !notes.isEmpty {
                    Text(notes)
                        .font(.subheadline)
                        .foregroundStyle(Palette.muted)
                }

                if loadingSession {
                    SwiftUI.ProgressView()
                } else if let sessionError {
                    Text(sessionError)
                        .font(.footnote)
                        .foregroundStyle(Palette.bad)
                } else if let detail = sessionDetail, !detail.exercises.isEmpty {
                    Divider().overlay(Palette.line)
                    ForEach(detail.exercises) { row in
                        let sets = detail.sets(of: row.id).filter(\.done)
                        let perHand = model.isPerHand(row.exerciseID)
                        VStack(alignment: .leading, spacing: Space.xxs) {
                            HStack(spacing: Space.xs) {
                                Text(model.exerciseName(row.exerciseID))
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(Palette.ink)
                                if perHand { PerHandBadge() }
                            }
                            if sets.isEmpty {
                                Text(row.isSkipped ? "Skipped" : "No sets logged")
                                    .font(.caption)
                                    .foregroundStyle(Palette.muted)
                            } else {
                                Text(sets.map { s in
                                    let load = TrainingText.load(s.weight, s.unit)
                                    let reps = s.reps.map(String.init) ?? "—"
                                    return "\(load) × \(reps)\(s.partial ? " (partial)" : "")"
                                }.joined(separator: " · "))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(Palette.muted)
                            }
                        }
                    }
                }

                if session.isOpen {
                    GlassPillButton("Open in Log", systemImage: "checklist", prominent: true) {
                        onOpenSessionInLog(session.id)
                    }
                }
            }
        }
    }

    private func loadSession(_ session: SessionRecord) async {
        loadingSession = true
        sessionError = nil
        defer { loadingSession = false }
        do {
            sessionDetail = try await model.fetchSessionDetail(session)
        } catch {
            sessionError = ErrorText.message(for: error)
        }
    }
}
