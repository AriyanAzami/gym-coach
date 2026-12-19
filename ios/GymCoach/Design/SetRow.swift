import GymCoachCore
import SwiftUI

/// What the inline stepper edits, kept apart from the view so stepping is
/// testable. The load step is the engine's `incrementFor`, never a constant.
struct SetDraft: Equatable, Sendable {
    enum Direction: Sendable {
        case up
        case down
    }

    var load: Double?
    var reps: Int
    var partial: Bool

    init(load: Double?, reps: Int, partial: Bool = false) {
        self.load = load
        self.reps = reps
        self.partial = partial
    }

    mutating func stepLoad(_ direction: Direction, by step: Double) {
        guard step > 0 else { return }
        switch direction {
        case .up:
            load = Self.cents((load ?? 0) + step)
        case .down:
            guard let current = load else { return }
            load = max(0, Self.cents(current - step))
        }
    }

    mutating func stepReps(_ direction: Direction) {
        reps = max(0, reps + (direction == .up ? 1 : -1))
    }

    /// Repeated converted steps such as 2.27 kg must not drift into 4.539999.
    private static func cents(_ value: Double) -> Double {
        (value * 100).rounded() / 100
    }
}

/// One set. Tapping the next set logs it at the target; tapping any other row
/// or long-pressing opens the inline stepper in place, with no sheet and no
/// keyboard. The numbers stay on the opaque row and only the controls around
/// them are glass.
struct SetRow: View {
    enum Status: Equatable, Sendable {
        case upcoming
        case next
        case logged
    }

    enum TapAction: Equatable, Sendable {
        case log
        case adjust
    }

    let number: Int
    let target: SetDraft
    let unit: WeightUnit
    let loadStep: Double
    let status: Status
    let onLog: (SetDraft) -> Void

    @State private var draft: SetDraft?
    @State private var logs = 0
    @State private var steps = 0
    @Namespace private var glass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    nonisolated static func tapAction(for status: Status) -> TapAction {
        status == .next ? .log : .adjust
    }

    nonisolated static func accessibilityDescription(number: Int, target: SetDraft, unit: WeightUnit, status: Status) -> String {
        var parts = [
            "Set \(number)",
            MetricText.spoken(target.load, unit: unit.rawValue),
            "\(target.reps) reps",
        ]
        if target.partial { parts.append("partial") }
        switch status {
        case .logged: parts.append("Logged")
        case .next: parts.append("Next")
        case .upcoming: parts.append("Upcoming")
        }
        return parts.joined(separator: ", ")
    }

    var body: some View {
        GlassEffectContainer(spacing: Space.s) {
            if let draft {
                editor(draft)
            } else {
                summary
            }
        }
        .padding(.horizontal, Space.s)
        .frame(minHeight: Hit.minimum)
        .background(fill, in: RoundedRectangle(cornerRadius: Radius.row, style: .continuous))
        .haptic(.setLogged, trigger: logs)
        .haptic(.step, trigger: steps)
    }

    private var summary: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: Space.s) {
                Text(number, format: .number)
                    .numeral(.caption)
                    .foregroundStyle(Palette.muted)
                    .frame(minWidth: Space.l, alignment: .leading)
                loadAndReps(target)
                if target.partial { partialBadge }
                Spacer(minLength: Space.xs)
                statusMark
            }
            VStack(alignment: .leading, spacing: Space.xs) {
                HStack(spacing: Space.s) {
                    Text("Set \(number)")
                        .font(.footnote.weight(.semibold).monospacedDigit())
                        .foregroundStyle(Palette.muted)
                    if target.partial { partialBadge }
                    Spacer(minLength: Space.xs)
                    statusMark
                }
                loadAndReps(target)
            }
            .padding(.vertical, Space.xs)
        }
        .frame(minHeight: Hit.minimum)
        .contentShape(.rect)
        .onTapGesture { handlePrimaryAction() }
        .onLongPressGesture(minimumDuration: 0.55) { open() }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Self.accessibilityDescription(number: number, target: target, unit: unit, status: status))
        .accessibilityHint(status == .next ? "Logs this set" : "Opens the stepper to adjust this set")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { handlePrimaryAction() }
        .accessibilityAction(named: "Adjust") { open() }
    }

    private var partialBadge: some View {
        Text("PARTIAL")
            .font(.caption2.weight(.bold))
            .tracking(0.6)
            .foregroundStyle(Palette.warnText)
            .padding(.horizontal, Space.xs)
            .padding(.vertical, Space.xxs)
            .background(Palette.warn.opacity(0.16), in: .capsule)
    }

    private func loadAndReps(_ value: SetDraft) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: Space.xs) {
                MetricText(value.load, unit: unit)
                Text("×")
                    .font(.body)
                    .foregroundStyle(Palette.muted)
                MetricText(Double(value.reps))
            }
            VStack(alignment: .leading, spacing: Space.xxs) {
                MetricText(value.load, unit: unit)
                MetricText(Double(value.reps), unit: "reps")
            }
        }
    }

    @ViewBuilder
    private var statusMark: some View {
        let size = Hit.minimum - Space.xs
        if status == .logged {
            Image(systemName: "checkmark.circle.fill")
                .font(.title2)
                .foregroundStyle(Palette.accent)
                .frame(width: size, height: size)
        } else {
            Image(systemName: "checkmark")
                .font(.headline)
                .foregroundStyle(status == .next ? Palette.accentInk : Palette.muted)
                .frame(width: size, height: size)
                .glassChrome(Circle(), tint: status == .next ? Palette.accent : nil, morph: morph("confirm"))
        }
    }

    private func editor(_ value: SetDraft) -> some View {
        VStack(spacing: Space.xs) {
            stepperRow(
                minusLabel: "Less weight",
                plusLabel: "More weight",
                onMinus: { draft?.stepLoad(.down, by: loadStep) },
                onPlus: { draft?.stepLoad(.up, by: loadStep) }
            ) {
                MetricText(value.load, unit: unit)
            }
            stepperRow(
                minusLabel: "Fewer reps",
                plusLabel: "More reps",
                onMinus: { draft?.stepReps(.down) },
                onPlus: { draft?.stepReps(.up) }
            ) {
                MetricText(Double(value.reps), unit: "reps")
            }
            Button {
                draft?.partial.toggle()
                steps += 1
            } label: {
                HStack(spacing: Space.xs) {
                    Image(systemName: value.partial ? "checkmark.square.fill" : "square")
                        .foregroundStyle(value.partial ? Palette.warnText : Palette.muted)
                    Text("Partial set")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Palette.ink)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, Space.xs)
                .frame(minHeight: Hit.minimum)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Partial set")
            .accessibilityValue(value.partial ? "On" : "Off")
            ViewThatFits(in: .horizontal) {
                HStack(spacing: Space.s) {
                    cancelButton
                    Spacer()
                    confirmButton
                }
                VStack(spacing: Space.xs) {
                    confirmButton.frame(maxWidth: .infinity)
                    cancelButton.frame(maxWidth: .infinity)
                }
            }
        }
        .padding(.vertical, Space.xs)
    }

    @ViewBuilder
    private func stepperRow<Content: View>(
        minusLabel: String,
        plusLabel: String,
        onMinus: @escaping () -> Void,
        onPlus: @escaping () -> Void,
        @ViewBuilder metric: () -> Content
    ) -> some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(spacing: Space.xs) {
                metric()
                HStack(spacing: Space.s) {
                    stepButton("minus", label: minusLabel, action: onMinus)
                    Spacer()
                    stepButton("plus", label: plusLabel, action: onPlus)
                }
            }
        } else {
            HStack(spacing: Space.s) {
                stepButton("minus", label: minusLabel, action: onMinus)
                metric().frame(maxWidth: .infinity)
                stepButton("plus", label: plusLabel, action: onPlus)
            }
        }
    }

    private var cancelButton: some View {
        Button("Cancel") { close() }
            .buttonStyle(.plain)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(Palette.muted)
            .frame(minWidth: Hit.minimum, minHeight: Hit.minimum)
    }

    private var confirmButton: some View {
        Button { confirm() } label: {
            Label(status == .logged ? "Save" : "Log", systemImage: "checkmark")
                .font(.headline)
                .foregroundStyle(Palette.accentInk)
                .padding(.horizontal, Space.l)
                .frame(minHeight: Hit.minimum)
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .glassChrome(Capsule(), tint: Palette.accent, morph: morph("confirm"))
    }

    private func stepButton(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button {
            action()
            steps += 1
        } label: {
            Image(systemName: symbol)
                .font(.title3.weight(.semibold))
                .foregroundStyle(Palette.ink)
                .frame(width: Hit.minimum, height: Hit.minimum)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .glassChrome(Circle())
        .accessibilityLabel(label)
    }

    private var fill: Color {
        if draft != nil { return Palette.surfaceRaised }
        return status == .next ? Palette.accent.opacity(0.12) : .clear
    }

    private func morph(_ id: String) -> GlassMorph {
        GlassMorph(id: id, namespace: glass)
    }

    private func handlePrimaryAction() {
        switch Self.tapAction(for: status) {
        case .log: log(target)
        case .adjust: open()
        }
    }

    private func log(_ value: SetDraft) {
        logs += 1
        onLog(value)
    }

    private func open() {
        change { draft = target }
    }

    private func close() {
        change { draft = nil }
    }

    private func confirm() {
        guard let draft else { return }
        log(draft)
        close()
    }

    private func change(_ update: () -> Void) {
        withAnimation(reduceMotion ? Animation.easeInOut(duration: 0.2) : .bouncy) { update() }
    }
}
