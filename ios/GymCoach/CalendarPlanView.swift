import GymCoachCore
import SwiftUI
import UIKit

struct CalendarPlanView: View {
    @Bindable var model: CalendarPlanModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var newKeyword = ""

    var body: some View {
        NavigationStack {
            Form {
                switch model.access {
                case .notDetermined:
                    Section {
                        Button("Allow Calendar access") { Task { await model.requestAccess() } }
                    } footer: {
                        Text("Events are read to propose availability windows. Nothing is saved until you tap Save selected.")
                    }
                case .denied:
                    Section {
                        Text("Calendar access is off. Turn on full access for Gym Coach in Settings.")
                        Button("Open Settings") {
                            if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                        }
                    }
                case .granted:
                    optionsSections
                    proposalSections
                }
                if let message = model.message {
                    Section {
                        Text(message).foregroundStyle(.red)
                        if model.offersWebReload {
                            Button("Reload web app") { model.reloadWebApp() }
                        }
                    }
                }
            }
            .navigationTitle("Plan from Calendar")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save selected") { Task { await model.saveSelected() } }
                        .disabled(!model.canSave)
                }
            }
            .task { await model.start() }
        }
    }

    @ViewBuilder
    private var optionsSections: some View {
        Section("Calendars") {
            NavigationLink {
                CalendarPickerView(model: model)
            } label: {
                LabeledContent("Calendars", value: "\(model.selectedCalendarIDs.count) selected")
            }
            Stepper("Weeks ahead: \(model.weeksAhead)", value: $model.weeksAhead, in: CalendarPlanModel.weeksRange)
        }

        Section {
            ForEach(model.settings.blockingKeywords, id: \.self) { Text($0) }
                .onDelete { model.removeKeywords(at: $0) }
            HStack {
                TextField("Add keyword", text: $newKeyword)
                    .textInputAutocapitalization(.never)
                    .onSubmit { addKeyword() }
                Button("Add") { addKeyword() }
                    .disabled(newKeyword.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        } header: {
            Text("Blocking keywords")
        } footer: {
            Text("An event whose title contains one of these becomes a no-training window.")
        }

        Section {
            LabeledContent("Busy hours per week") {
                TextField("Off", value: $model.settings.busyHoursThreshold, format: .number)
                    .keyboardType(.decimalPad)
                    .multilineTextAlignment(.trailing)
            }
        } footer: {
            Text("Weeks with more hours of events than this are proposed as busy. Leave empty to turn off.")
        }

        Section {
            Button("Find windows") { Task { await model.findWindows() } }
                .disabled(model.isWorking || model.selectedCalendarIDs.isEmpty)
        } footer: {
            if model.selectedCalendarIDs.isEmpty {
                Text("Choose at least one calendar.")
            }
        }
    }

    @ViewBuilder
    private var proposalSections: some View {
        if let saved = model.savedCount {
            Section {
                Label(saved == 1 ? "Saved 1 window." : "Saved \(saved) windows.", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            }
        }
        if model.hasSearched && model.rows.isEmpty && model.savedCount == nil {
            Section { Text("No windows to propose for these weeks.") }
        }
        if let reason = model.saveBlockedReason {
            Section { Text(reason).foregroundStyle(.red) }
        }
        ForEach($model.rows) { $row in
            ProposalRowSection(
                row: $row,
                alreadyPlanned: model.overlapping(row),
                problem: model.problem(for: row),
                timeZone: model.timeZone
            )
        }
    }

    private func addKeyword() {
        model.addKeyword(newKeyword)
        newKeyword = ""
    }
}

private struct ProposalRowSection: View {
    @Binding var row: ProposalRow
    let alreadyPlanned: [AvailabilityRow]
    let problem: String?
    let timeZone: TimeZone

    var body: some View {
        Section {
            Button {
                row.isSelected.toggle()
            } label: {
                HStack {
                    Image(systemName: row.isSelected ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(row.isSelected ? Color.accentColor : .secondary)
                    VStack(alignment: .leading) {
                        Text(row.window.kind == .busy ? "Busy week" : "No training")
                            .font(.headline)
                        if !row.window.sourceEventTitles.isEmpty {
                            Text(row.window.sourceEventTitles.joined(separator: ", "))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .foregroundStyle(.primary)

            if !alreadyPlanned.isEmpty {
                Label("Already planned: \(alreadyPlanned.map { describe($0) }.joined(separator: "; "))", systemImage: "exclamationmark.triangle")
                    .font(.footnote)
                    .foregroundStyle(.orange)
            }

            DatePicker("Starts", selection: date($row.window.startsOn), displayedComponents: .date)
            DatePicker("Ends", selection: date($row.window.endsOn), displayedComponents: .date)

            if row.window.kind == .busy {
                Toggle("No training", isOn: $row.markedNoTraining)
            }
            if !row.markedNoTraining {
                LabeledContent("Sessions per week") {
                    TextField("None", value: $row.window.sessionsPerWeek, format: .number)
                        .keyboardType(.decimalPad)
                        .multilineTextAlignment(.trailing)
                }
                LabeledContent("Max minutes") {
                    TextField("None", value: $row.window.maxSessionMin, format: .number)
                        .keyboardType(.numberPad)
                        .multilineTextAlignment(.trailing)
                }
            }
            TextField("Reason", text: $row.window.reason)

            if row.isSelected, let problem {
                Text(problem)
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
        } footer: {
            if row.window.kind == .noTraining && row.window.sessionsPerWeek == nil {
                Text("Empty sessions per week means no training.")
            }
        }
    }

    private func describe(_ existing: AvailabilityRow) -> String {
        let range = existing.startsOn == existing.endsOn
            ? existing.startsOn.description
            : "\(existing.startsOn) to \(existing.endsOn)"
        return existing.reason.isEmpty ? range : "\(range) (\(existing.reason))"
    }

    private func date(_ local: Binding<LocalDate>) -> Binding<Date> {
        let timeZone = timeZone
        return Binding(
            get: { local.wrappedValue.startOfDay(in: timeZone) },
            set: { local.wrappedValue = LocalDate($0, timeZone: timeZone) }
        )
    }
}

private struct CalendarPickerView: View {
    @Bindable var model: CalendarPlanModel

    var body: some View {
        List {
            ForEach(model.calendarGroups) { group in
                Section(group.source) {
                    ForEach(group.calendars) { calendar in
                        Button {
                            model.toggleCalendar(calendar.id)
                        } label: {
                            HStack {
                                Text(calendar.title)
                                Spacer()
                                if model.selectedCalendarIDs.contains(calendar.id) {
                                    Image(systemName: "checkmark")
                                        .foregroundStyle(Color.accentColor)
                                }
                            }
                        }
                        .foregroundStyle(.primary)
                    }
                }
            }
        }
        .overlay {
            if model.calendars.isEmpty {
                ContentUnavailableView("No calendars", systemImage: "calendar")
            }
        }
        .navigationTitle("Calendars")
    }
}
