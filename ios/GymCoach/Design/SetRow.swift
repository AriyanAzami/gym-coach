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

/// One set. A tap logs it at the target; a long press opens a stepper in place,
/// with no sheet and no keyboard. The numbers stay on the opaque row and only
/// the controls around them are glass. On a logged set the stepper corrects it,
/// and `onLog` receives the corrected values.
struct SetRow: View {
    enum Status: Equatable {
        case upcoming
        case next
        case logged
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
        HStack(spacing: Space.s) {
            Text(number, format: .number)
                .numeral(.caption)
                .foregroundStyle(Palette.muted)
                .frame(minWidth: Space.l, alignment: .leading)
            loadAndReps(target)
            Spacer(minLength: Space.xs)
            statusMark
        }
        .frame(minHeight: Hit.minimum)
        .contentShape(.rect)
        .onTapGesture { if status != .logged { log(target) } }
        .onLongPressGesture(minimumDuration: 0.4) { open() }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Set \(number), \(MetricText.spoken(target.load, unit: unit.rawValue)), \(target.reps) reps")
        .accessibilityValue(status == .logged ? "Logged" : "Not logged")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { if status != .logged { log(target) } }
        .accessibilityAction(named: "Adjust") { open() }
    }

    private func loadAndReps(_ value: SetDraft) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.xs) {
            MetricText(value.load, unit: unit)
            Text("×")
                .font(.body)
                .foregroundStyle(Palette.muted)
            MetricText(Double(value.reps))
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
            HStack(spacing: Space.s) {
                stepButton("minus", label: "Less weight") { draft?.stepLoad(.down, by: loadStep) }
                MetricText(value.load, unit: unit).frame(maxWidth: .infinity)
                stepButton("plus", label: "More weight") { draft?.stepLoad(.up, by: loadStep) }
            }
            HStack(spacing: Space.s) {
                stepButton("minus", label: "Fewer reps") { draft?.stepReps(.down) }
                MetricText(Double(value.reps), unit: "reps").frame(maxWidth: .infinity)
                stepButton("plus", label: "More reps") { draft?.stepReps(.up) }
            }
            HStack(spacing: Space.s) {
                Button("Cancel") { close() }
                    .buttonStyle(.plain)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Palette.muted)
                    .frame(minWidth: Hit.minimum, minHeight: Hit.minimum)
                Spacer()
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
        }
        .padding(.vertical, Space.xs)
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
