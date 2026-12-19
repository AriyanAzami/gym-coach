import GymCoachCore
import SwiftUI

struct LogView: View {
    @Bindable var model: LogModel
    let onOpenToday: () -> Void

    var body: some View {
        Group {
            switch model.content {
            case .loading:
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .unavailable(let message):
                ScrollView {
                    StatusBanner(kind: .bad, title: "Log is unavailable", message: message,
                                 actionTitle: "Try again", action: { Task { await model.store.load() } })
                        .padding(Space.m)
                }
            case .noSession:
                ContentUnavailableView {
                    Label("No session running", systemImage: "figure.strengthtraining.traditional")
                } description: {
                    Text("Start today's session from Today and its sets appear here.")
                } actions: {
                    GlassPillButton("Go to Today", action: onOpenToday)
                }
            case .empty(let message):
                ContentUnavailableView {
                    Label("Nothing to log", systemImage: "list.bullet.rectangle")
                } description: {
                    Text(message ?? "This session has no exercises.")
                } actions: {
                    GlassPillButton("Finish session") { Task { await model.beginFinish() } }
                }
            case .exercises(let exercises):
                list(exercises)
            }
        }
        .background(Palette.background)
        .navigationTitle("Log")
        .navigationBarTitleDisplayMode(.inline)
        .overlay(alignment: .bottom) {
            if let undo = model.undo {
                UndoToast(message: undo.message) { Task { await model.undoLast() } }
                    .task(id: undo.id) {
                        try? await Task.sleep(for: .seconds(4))
                        model.dismissUndo(undo.id)
                    }
            }
        }
        .animation(.snappy, value: model.undo?.id)
        .sheet(item: $model.finishForm) { form in
            FinishSheet(form: form, problem: model.finishProblem) { await model.finish($0) }
        }
        .haptic(.exerciseDone, trigger: model.exercisesDoneCount)
        .haptic(.restOver, trigger: model.restFinishedCount)
        .haptic(.undo, trigger: model.undoCount)
        .task { await model.appear() }
    }

    private func list(_ exercises: [LogExercise]) -> some View {
        let focused = model.focused
        return ScrollView {
            VStack(alignment: .leading, spacing: Space.m) {
                if let message = model.store.syncMessage {
                    StatusBanner(kind: .warn, title: "\(model.store.pendingWrites) not saved yet",
                                 message: "Kept on this phone and sent when the server answers. \(message)")
                }
                if model.store.failedWrites > 0 {
                    StatusBanner(kind: .bad, title: "\(model.store.failedWrites) could not be saved",
                                 message: "The server refused them. They stay on this phone until they are dealt with.")
                }
                if let problem = model.problem {
                    StatusBanner(kind: .bad, title: "Could not log that set", message: problem)
                }
                if let rest = model.rest {
                    RestCard(rest: rest) { model.skipRest() }
                }
                if let focused {
                    focusedCard(focused)
                }
                ForEach(exercises.filter { $0.id != focused?.id }) { exercise in
                    collapsedRow(exercise)
                }
                GlassPillButton("Finish session", systemImage: "flag.checkered", prominent: model.allFinished) {
                    Task { await model.beginFinish() }
                }
                .frame(maxWidth: .infinity)
                .padding(.top, Space.s)
            }
            .padding(Space.m)
        }
    }

    private func focusedCard(_ exercise: LogExercise) -> some View {
        PlateCard {
            VStack(alignment: .leading, spacing: Space.s) {
                HStack(alignment: .firstTextBaseline) {
                    Text(exercise.name)
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(Palette.ink)
                    if exercise.perHand { PerHandBadge() }
                    Spacer(minLength: Space.xs)
                    Text("\(exercise.loggedCount) of \(exercise.targetSets)")
                        .numeral(.caption)
                        .foregroundStyle(Palette.muted)
                }
                if let rest = TrainingText.rest(exercise.restSeconds) {
                    Text(rest)
                        .font(.footnote.monospacedDigit())
                        .foregroundStyle(Palette.muted)
                }
                if let notes = exercise.notes, !notes.isEmpty {
                    Text(notes)
                        .font(.footnote)
                        .foregroundStyle(Palette.muted)
                }
                ForEach(exercise.sets) { set in
                    SetRow(number: set.number, target: set.draft, unit: exercise.unit,
                           loadStep: exercise.loadStep ?? 0, status: set.status) { draft in
                        Task { await model.log(draft, setNumber: set.number, in: exercise.id) }
                    }
                }
                if exercise.loadStep == nil, exercise.target.load != nil {
                    Text("The rules give no load step for this exercise, so only reps can be stepped.")
                        .font(.footnote)
                        .foregroundStyle(Palette.muted)
                }
                if let note = model.nextTimes[exercise.id] {
                    nextTime(note)
                }
            }
        }
        .transition(.opacity)
    }

    private func collapsedRow(_ exercise: LogExercise) -> some View {
        Button { model.selectedExerciseID = exercise.id } label: {
            VStack(alignment: .leading, spacing: Space.xxs) {
                HStack(alignment: .firstTextBaseline, spacing: Space.xs) {
                    Image(systemName: exercise.isFinished ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(exercise.isFinished ? Palette.accent : Palette.muted)
                        .accessibilityHidden(true)
                    Text(exercise.name)
                        .font(.headline)
                        .foregroundStyle(Palette.ink)
                    Spacer(minLength: Space.xs)
                    Text(exercise.isSkipped ? "Skipped" : "\(exercise.loggedCount) of \(exercise.targetSets)")
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(Palette.muted)
                }
                if let note = model.nextTimes[exercise.id] {
                    Text(TrainingText.nextTime(note))
                        .font(.subheadline.weight(.semibold).monospacedDigit())
                        .foregroundStyle(Palette.ink)
                }
            }
            .padding(Space.m)
            .frame(maxWidth: .infinity, minHeight: Hit.minimum, alignment: .leading)
            .background(Palette.surface, in: RoundedRectangle(cornerRadius: Radius.row, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Radius.row, style: .continuous).strokeBorder(Palette.line, lineWidth: 1))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Opens this exercise")
    }

    private func nextTime(_ note: NextTimeNote) -> some View {
        VStack(alignment: .leading, spacing: Space.xxs) {
            HStack(alignment: .firstTextBaseline, spacing: Space.xs) {
                Text(TrainingText.nextTime(note))
                    .font(.headline.monospacedDigit())
                    .foregroundStyle(Palette.ink)
                if note.perHand { PerHandBadge() }
            }
            if let label = note.label {
                Text(label)
                    .font(.footnote)
                    .foregroundStyle(Palette.muted)
            }
        }
        .padding(Space.s)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.surfaceRaised, in: RoundedRectangle(cornerRadius: Radius.row, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

struct RestCard: View {
    let rest: RestState
    let skip: () -> Void

    var body: some View {
        PlateCard {
            HStack(alignment: .center, spacing: Space.m) {
                VStack(alignment: .leading, spacing: Space.xxs) {
                    Text("REST")
                        .font(.caption.weight(.bold))
                        .tracking(1)
                        .foregroundStyle(Palette.muted)
                    RestClock(endsAt: rest.endsAt, role: .timer)
                }
                Spacer(minLength: Space.s)
                GlassPillButton("Skip rest", action: skip)
            }
        }
    }
}

/// Seconds left until `endsAt`, counted from the same instant everywhere it shows.
struct RestClock: View {
    let endsAt: Date
    var role: NumeralRole = .timer

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let left = max(0, Int(endsAt.timeIntervalSince(context.date).rounded(.up)))
            Text(TrainingText.clock(left))
                .numeral(role)
                .foregroundStyle(Palette.ink)
                .accessibilityLabel("Rest, \(left) seconds left")
        }
    }
}

struct UndoToast: View {
    let message: String
    let undo: () -> Void

    var body: some View {
        HStack(spacing: Space.s) {
            Text(message)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Palette.ink)
            Spacer(minLength: Space.s)
            Button("Undo", action: undo)
                .buttonStyle(.plain)
                .font(.headline)
                .foregroundStyle(Palette.accent)
                .frame(minWidth: Hit.minimum, minHeight: Hit.minimum)
        }
        .padding(.horizontal, Space.m)
        .glassChrome(Capsule())
        .padding(Space.m)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }
}

struct FinishSheet: View {
    @State private var form: FinishForm
    let problem: String?
    let save: (FinishForm) async -> Bool
    @State private var saving = false
    @Environment(\.dismiss) private var dismiss

    init(form: FinishForm, problem: String?, save: @escaping (FinishForm) async -> Bool) {
        _form = State(initialValue: form)
        self.problem = problem
        self.save = save
    }

    var body: some View {
        NavigationStack {
            Form {
                switch form.source {
                case .health:
                    Label("Filled in from your Apple Watch workout", systemImage: "heart.fill")
                        .foregroundStyle(Palette.muted)
                case .clock:
                    Label("Duration is the time since you started", systemImage: "clock")
                        .foregroundStyle(Palette.muted)
                case .none:
                    EmptyView()
                }
                Section("Workout") {
                    field("Duration", unit: "min", text: $form.durationMin)
                    field("Effort", unit: "1–10", text: $form.effort)
                    field("Active calories", unit: "kcal", text: $form.activeCalories)
                    field("Total calories", unit: "kcal", text: $form.totalCalories)
                }
                Section("Heart rate") {
                    field("Average", unit: "bpm", text: $form.avgHR)
                    field("Peak", unit: "bpm", text: $form.peakHR)
                    TextField("Zones, e.g. z2:20 z3:12", text: $form.zones)
                        .textInputAutocapitalization(.never)
                }
                Section("How it went") {
                    TextField("Pain", text: $form.pain)
                    TextField("Notes", text: $form.notes, axis: .vertical)
                }
                if let problem {
                    Text(problem)
                        .foregroundStyle(Palette.bad)
                }
            }
            .navigationTitle("Finish session")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        saving = true
                        Task {
                            _ = await save(form)
                            saving = false
                        }
                    }
                    .disabled(saving)
                }
            }
        }
    }

    private func field(_ title: String, unit: String, text: Binding<String>) -> some View {
        LabeledContent(title) {
            HStack(spacing: Space.xxs) {
                TextField(title, text: text)
                    .keyboardType(.numberPad)
                    .multilineTextAlignment(.trailing)
                    .font(.body.monospacedDigit())
                Text(unit)
                    .foregroundStyle(Palette.muted)
            }
        }
    }
}
