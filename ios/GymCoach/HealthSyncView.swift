import GymCoachCore
import SwiftUI

struct HealthSyncView: View {
    @Bindable var model: HealthSyncModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                if model.isAvailable {
                    Section {
                        Button("Allow Health access") { Task { await model.requestAccess() } }
                    } footer: {
                        Text("Reads body mass, workouts, heart rate, energy and workout effort. Nothing is written to Health.")
                    }
                    weighInSection
                    workoutSection
                } else {
                    Section { Text("Health data is not available on this device.") }
                }
                if let message = model.message {
                    Section { Text(message) }
                }
            }
            .navigationTitle("Health sync")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    @ViewBuilder
    private var weighInSection: some View {
        Section("Weigh-ins") {
            Stepper("Last \(model.days) days", value: $model.days, in: HealthSyncModel.daysRange)
            Button("Check Health") { Task { await model.checkWeighIns() } }
                .disabled(model.isWorking)

            if let plan = model.plan {
                Text("\(plan.add.count) new, \(plan.alreadyLogged.count) already logged, \(plan.disagree.count) disagree")
                    .font(.headline)
                ForEach(plan.add, id: \.date) { sample in
                    LabeledContent(sample.date.description, value: weight(sample.value, sample.unit))
                }
                ForEach(plan.disagree, id: \.date) { item in
                    LabeledContent(item.date.description) {
                        Text("Logged \(weight(item.stored, item.unit)), Health \(weight(item.read, item.unit))")
                            .foregroundStyle(.orange)
                    }
                }
                if !plan.disagree.isEmpty {
                    Text("Disagreements are shown only. The logged weigh-in is never overwritten.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Button(plan.add.count == 1 ? "Save 1 new weigh-in" : "Save \(plan.add.count) new weigh-ins") {
                    Task { await model.saveNewWeighIns() }
                }
                .disabled(plan.add.isEmpty || model.isWorking)
            }
        }
    }

    @ViewBuilder
    private var workoutSection: some View {
        Section("Latest strength workout") {
            Button("Find workout from the last 24 hours") { Task { await model.findLatestWorkout() } }
                .disabled(model.isWorking)

            if let workout = model.workout {
                let summary = workout.summary
                LabeledContent("Ended", value: workout.end.formatted(date: .abbreviated, time: .shortened))
                LabeledContent("Duration", value: number(summary.durationMin, unit: "min"))
                LabeledContent("Active energy", value: number(summary.activeCalories, unit: "kcal"))
                LabeledContent("Total energy", value: number(summary.totalCalories, unit: "kcal"))
                LabeledContent("Average heart rate", value: number(summary.avgHR, unit: "bpm"))
                LabeledContent("Peak heart rate", value: number(summary.peakHR, unit: "bpm"))
                LabeledContent("Effort", value: number(summary.effort1to10, unit: "/ 10"))
                Button("Send to Finish Session") {
                    model.sendToFinishSession()
                    dismiss()
                }
            } else if model.hasSearchedWorkout {
                Text("No strength workout in the last 24 hours.")
            }
        }
    }

    private func weight(_ value: Double, _ unit: WeightUnit) -> String {
        "\(value.formatted(.number.precision(.fractionLength(0...2)))) \(unit.rawValue)"
    }

    private func number(_ value: Double?, unit: String) -> String {
        guard let value else { return "Not recorded" }
        return "\(value.formatted(.number.precision(.fractionLength(0)))) \(unit)"
    }
}
