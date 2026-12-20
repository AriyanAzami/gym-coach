import GymCoachCore
import SwiftUI

struct LogView: View {
    @Bindable var model: LogModel
    let onOpenToday: () -> Void
    var pendingWatchSummaries: [WatchSessionSummary] = []
    var watchImportProblem: String? = nil
    var watchImportNotice: String? = nil
    var onDismissWatchNotice: (() -> Void)? = nil
    var onConfirmWatch: ((String) async -> Void)? = nil
    var onDismissWatch: ((String) -> Void)? = nil
    @State private var showingFailedWrites = false
    @State private var confirmSkipExercise: LogExercise?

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
                if pendingWatchSummaries.isEmpty && watchImportProblem == nil && watchImportNotice == nil {
                    ContentUnavailableView {
                        Label("No session running", systemImage: "figure.strengthtraining.traditional")
                    } description: {
                        Text("Start today's session from Today and its sets appear here.")
                    } actions: {
                        GlassPillButton("Go to Today", action: onOpenToday)
                    }
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: Space.m) {
                            watchBanners()
                            if !pendingWatchSummaries.isEmpty {
                                watchPendingSection(hasOpenSession: false)
                            }
                            PlateCard {
                                VStack(alignment: .leading, spacing: Space.s) {
                                    Text("No session running")
                                        .font(.title3.weight(.semibold))
                                        .foregroundStyle(Palette.ink)
                                    Text(pendingWatchSummaries.isEmpty
                                         ? "Start today's session from Today and its sets appear here."
                                         : "Confirm the Apple Watch session above to start today's session and save its sets, or open Today.")
                                        .font(.body)
                                        .foregroundStyle(Palette.muted)
                                    GlassPillButton("Go to Today", action: onOpenToday)
                                }
                            }
                        }
                        .padding(Space.m)
                    }
                }
            case .empty(let message):
                ContentUnavailableView {
                    Label("Nothing to log", systemImage: "list.bullet.rectangle")
                } description: {
                    Text(message ?? "This session has no exercises.")
                } actions: {
                    if message != nil, let sessionID = model.store.detail?.session.id {
                        GlassPillButton("Try again", prominent: true) {
                            Task { await model.store.open(sessionID, force: true) }
                        }
                    }
                    if model.isSessionOpen {
                        GlassPillButton("Finish session") { Task { await model.beginFinish() } }
                    }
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
        .sheet(isPresented: $showingFailedWrites) {
            FailedWritesSheet(store: model.store)
        }
        .confirmationDialog(
            "Skip \(confirmSkipExercise?.name ?? "exercise")?",
            isPresented: Binding(get: { confirmSkipExercise != nil }, set: { if !$0 { confirmSkipExercise = nil } }),
            titleVisibility: .visible
        ) {
            if let exercise = confirmSkipExercise {
                Button("Delete sets and skip", role: .destructive) {
                    confirmSkipExercise = nil
                    Task { await model.skipExercise(exercise.id) }
                }
            }
            Button("Cancel", role: .cancel) { confirmSkipExercise = nil }
        } message: {
            if let exercise = confirmSkipExercise {
                Text("This will delete \(exercise.loggedCount) logged \(exercise.loggedCount == 1 ? "set" : "sets"). Undo skip will not restore them.")
            }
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
                watchBanners()
                if !pendingWatchSummaries.isEmpty {
                    watchPendingSection(hasOpenSession: model.isSessionOpen)
                }
                if !model.isSessionOpen {
                    StatusBanner(
                        kind: .warn,
                        title: "This session is finished",
                        message: "It was finished elsewhere, so new sets are locked.",
                        actionTitle: "Close",
                        action: { model.store.close() }
                    )
                }
                if let message = model.store.syncMessage {
                    StatusBanner(kind: .warn, title: "\(model.store.pendingWrites) not saved yet",
                                 message: "Kept on this phone and sent when the server answers. \(message)")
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
                if let problem = model.problem {
                    StatusBanner(kind: .bad, title: "Could not log that set", message: problem)
                }
                if let rest = model.rest {
                    RestCard(rest: rest, skip: { model.skipRest() }, onExpired: { model.syncRest() })
                }
                if let focused {
                    focusedCard(focused)
                }
                ForEach(exercises.filter { $0.id != focused?.id }) { exercise in
                    collapsedRow(exercise)
                }
                if model.isSessionOpen {
                    GlassPillButton("Finish session", systemImage: "flag.checkered", prominent: model.allFinished) {
                        Task { await model.beginFinish() }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, Space.s)
                }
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
                    Text(exercise.isSkipped ? "Skipped" : "\(exercise.loggedCount) of \(exercise.targetSets)")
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
                if exercise.isSkipped {
                    Text("Skipped for this session.")
                        .font(.subheadline)
                        .foregroundStyle(Palette.muted)
                    if model.isSessionOpen {
                        Button("Undo skip") {
                            Task { await model.unskipExercise(exercise.id) }
                        }
                        .buttonStyle(.plain)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Palette.accent)
                        .frame(minHeight: Hit.minimum, alignment: .leading)
                    }
                } else {
                    ForEach(exercise.sets) { set in
                        SetRow(number: set.number, target: set.draft, unit: exercise.unit,
                               loadStep: exercise.loadStep ?? 0, status: set.status) { draft in
                            Task { await model.log(draft, setNumber: set.number, in: exercise.id) }
                        }
                        .disabled(!model.isSessionOpen)
                    }
                    if exercise.loadStep == nil, exercise.target.load != nil {
                        Text("The rules give no load step for this exercise, so only reps can be stepped.")
                            .font(.footnote)
                            .foregroundStyle(Palette.muted)
                    }
                    if let note = model.nextTimes[exercise.id] {
                        nextTime(note)
                    }
                    if model.isSessionOpen {
                        Button("Skip exercise") {
                            if exercise.loggedCount > 0 {
                                confirmSkipExercise = exercise
                            } else {
                                Task { await model.skipExercise(exercise.id) }
                            }
                        }
                        .buttonStyle(.plain)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Palette.muted)
                        .frame(minHeight: Hit.minimum, alignment: .leading)
                    }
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

    @ViewBuilder
    private func watchBanners() -> some View {
        if let watchImportProblem {
            StatusBanner(kind: .bad, title: "Apple Watch import", message: watchImportProblem)
        }
        if let watchImportNotice {
            StatusBanner(kind: .warn, title: "Apple Watch import", message: watchImportNotice,
                         actionTitle: "OK", action: { onDismissWatchNotice?() })
        }
    }

    @ViewBuilder
    private func watchPendingSection(hasOpenSession: Bool) -> some View {
        ForEach(pendingWatchSummaries) { summary in
            WatchImportCard(
                summary: summary,
                hasOpenSession: hasOpenSession,
                onConfirm: {
                    if let onConfirmWatch {
                        await onConfirmWatch(summary.id)
                    }
                },
                onDismiss: {
                    onDismissWatch?(summary.id)
                }
            )
        }
    }
}

private struct WatchImportCard: View {
    let summary: WatchSessionSummary
    let hasOpenSession: Bool
    let onConfirm: () async -> Void
    let onDismiss: () -> Void
    @State private var importing = false

    var body: some View {
        PlateCard {
            VStack(alignment: .leading, spacing: Space.s) {
                HStack(spacing: Space.xs) {
                    Image(systemName: "applewatch")
                        .foregroundStyle(Palette.accent)
                    Text("FROM APPLE WATCH")
                        .font(.caption.weight(.bold))
                        .tracking(1)
                        .foregroundStyle(Palette.muted)
                }
                Text(summary.dayName)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(Palette.ink)
                Text(metricsLine)
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(Palette.muted)
                if !summary.completedSets.isEmpty {
                    VStack(alignment: .leading, spacing: Space.xxs) {
                        ForEach(groupedExercises, id: \.name) { item in
                            Text("\(item.name) · \(item.detail)")
                                .font(.footnote.monospacedDigit())
                                .foregroundStyle(Palette.ink)
                        }
                    }
                }
                HStack(spacing: Space.s) {
                    GlassPillButton(
                        hasOpenSession ? "Import sets" : "Start & import",
                        systemImage: "square.and.arrow.down",
                        prominent: true
                    ) {
                        guard !importing else { return }
                        importing = true
                        Task {
                            await onConfirm()
                            importing = false
                        }
                    }
                    .disabled(importing)
                    Button("Dismiss", action: onDismiss)
                        .buttonStyle(.plain)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Palette.muted)
                        .frame(minWidth: Hit.minimum, minHeight: Hit.minimum)
                }
            }
        }
    }

    private var metricsLine: String {
        var parts: [String] = []
        let count = summary.completedSets.count
        parts.append("\(count) \(count == 1 ? "set" : "sets")")
        if let mins = WorkoutPrefill.rounded(summary.workout.durationMin), mins > 0 {
            parts.append("\(mins) min")
        }
        if let hr = WorkoutPrefill.rounded(summary.workout.avgHR), hr > 0 {
            parts.append("\(hr) bpm avg")
        }
        if let kcal = WorkoutPrefill.rounded(summary.workout.activeCalories), kcal > 0 {
            parts.append("\(kcal) kcal")
        }
        return parts.joined(separator: " · ")
    }

    private var groupedExercises: [(name: String, detail: String)] {
        var order: [String] = []
        var grouped: [String: [WatchCompletedSet]] = [:]
        for set in summary.completedSets.sorted(by: {
            if $0.slotPosition != $1.slotPosition { return $0.slotPosition < $1.slotPosition }
            return $0.setNumber < $1.setNumber
        }) {
            if grouped[set.exerciseName] == nil { order.append(set.exerciseName) }
            grouped[set.exerciseName, default: []].append(set)
        }
        return order.map { name in
            let sets = grouped[name] ?? []
            let reps = sets.map { String($0.reps) }.joined(separator: "/")
            let load = sets.first.map { TrainingText.load($0.weight, $0.unit) } ?? "—"
            return (name, "\(load) × \(reps)")
        }
    }
}

struct RestCard: View {
    let rest: RestState
    let skip: () -> Void
    var onExpired: (() -> Void)? = nil

    var body: some View {
        PlateCard {
            HStack(alignment: .center, spacing: Space.m) {
                VStack(alignment: .leading, spacing: Space.xxs) {
                    Text("REST")
                        .font(.caption.weight(.bold))
                        .tracking(1)
                        .foregroundStyle(Palette.muted)
                    RestClock(endsAt: rest.endsAt, role: .timer, onExpired: onExpired)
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
    var onExpired: (() -> Void)? = nil

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let left = max(0, Int(endsAt.timeIntervalSince(context.date).rounded(.up)))
            Text(TrainingText.clock(left))
                .numeral(role)
                .foregroundStyle(Palette.ink)
                .accessibilityLabel("Rest, \(left) seconds left")
                .onChange(of: left == 0) { _, expired in
                    if expired { onExpired?() }
                }
                .onAppear {
                    if left == 0 { onExpired?() }
                }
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
                if !form.healthCandidates.isEmpty {
                    Section("Apple Watch workouts") {
                        Text("Pick the workout that matches this session, or fill the fields by hand.")
                            .font(.footnote)
                            .foregroundStyle(Palette.muted)
                        ForEach(form.healthCandidates, id: \.start) { candidate in
                            Button {
                                form.selectCandidate(candidate)
                            } label: {
                                VStack(alignment: .leading, spacing: Space.xxs) {
                                    Text("\(candidate.start.formatted(date: .omitted, time: .shortened)) – \(candidate.end.formatted(date: .omitted, time: .shortened))")
                                        .font(.headline)
                                        .foregroundStyle(Palette.ink)
                                    let mins = Int((candidate.duration / 60).rounded())
                                    let calText = candidate.activeKilocalories.map { " · \(Int($0.rounded())) kcal" } ?? ""
                                    Text("\(mins) min\(calText)")
                                        .font(.footnote.monospacedDigit())
                                        .foregroundStyle(Palette.muted)
                                }
                                .frame(minHeight: Hit.minimum, alignment: .leading)
                            }
                        }
                    }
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

struct FailedWritesSheet: View {
    let store: TrainingStore
    @State private var confirmDiscard: PendingWrite?
    @State private var retrying = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if store.failedItems.isEmpty {
                    ContentUnavailableView("Nothing failed", systemImage: "checkmark.circle")
                } else {
                    Section {
                        Text("The database rejected these changes. They stay on this phone until you retry or discard them.")
                            .font(.footnote)
                            .foregroundStyle(Palette.muted)
                    }
                    Section {
                        ForEach(store.failedItems) { write in
                            VStack(alignment: .leading, spacing: Space.xxs) {
                                Text(Self.describe(write))
                                    .font(.headline)
                                    .foregroundStyle(Palette.ink)
                                Text(write.queuedAt.formatted(date: .abbreviated, time: .shortened))
                                    .font(.caption)
                                    .foregroundStyle(Palette.muted)
                                if let error = write.lastError {
                                    Text(error)
                                        .font(.footnote)
                                        .foregroundStyle(Palette.bad)
                                }
                                Button("Discard", role: .destructive) {
                                    confirmDiscard = write
                                }
                                .font(.subheadline.weight(.semibold))
                                .frame(minHeight: Hit.minimum, alignment: .leading)
                            }
                            .padding(.vertical, Space.xxs)
                        }
                    }
                }
            }
            .navigationTitle("Not saved")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
                if !store.failedItems.isEmpty {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Retry all") {
                            retrying = true
                            Task {
                                await store.flush()
                                await store.load()
                                retrying = false
                                if store.failedItems.isEmpty { dismiss() }
                            }
                        }
                        .disabled(retrying)
                    }
                }
            }
            .confirmationDialog(
                "Throw this change away?",
                isPresented: Binding(get: { confirmDiscard != nil }, set: { if !$0 { confirmDiscard = nil } }),
                titleVisibility: .visible
            ) {
                if let write = confirmDiscard {
                    Button("Discard", role: .destructive) {
                        confirmDiscard = nil
                        Task { await store.discardWrite(write.qid) }
                    }
                }
                Button("Cancel", role: .cancel) { confirmDiscard = nil }
            } message: {
                Text("It was rejected by the database and has not been saved anywhere else.")
            }
        }
    }

    nonisolated static func describe(_ write: PendingWrite) -> String {
        if let label = write.label { return label }
        let what: String = switch write.table {
        case "sets": "Logged set"
        case "session_exercises": "Session exercises"
        case "sessions": "Session"
        case "body_metrics": "Weigh-in"
        default: write.table
        }
        return "\(what) (\(write.action.rawValue))"
    }
}
