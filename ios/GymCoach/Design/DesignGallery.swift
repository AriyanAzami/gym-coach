#if DEBUG
import GymCoachCore
import SwiftUI

/// Every design component with fabricated values, for checking light and dark,
/// Dynamic Type, Reduce Transparency and Reduce Motion on a device.
struct DesignGallery: View {
    @Environment(\.dismiss) private var dismiss
    @Namespace private var morph
    @State private var heroLoad = 24.0
    @State private var sessionRunning = false
    @State private var logged: Set<Int> = [1]

    private let sampleSets = [
        SetDraft(load: 24, reps: 9),
        SetDraft(load: 24, reps: 9),
        SetDraft(load: 24, reps: 8),
    ]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.xl) {
                    section("Tokens") { tokens }
                    section("Numerals") { numerals }
                    section("Plate") { plate }
                    section("Today row") { todayRows }
                    section("Glass") { glass }
                    section("Set rows") { setRows }
                    section("Status") { banners }
                    section("Haptics") { haptics }
                }
                .padding(Space.m)
            }
            .background(Palette.background)
            .navigationTitle("Design gallery")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: Space.s) {
            Text(title.uppercased())
                .font(.caption.weight(.bold))
                .tracking(1)
                .foregroundStyle(Palette.muted)
            content()
        }
    }

    private var tokens: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 96), spacing: Space.s)], spacing: Space.s) {
            ForEach(Palette.Token.allCases, id: \.self) { token in
                VStack(alignment: .leading, spacing: Space.xxs) {
                    RoundedRectangle(cornerRadius: Radius.row, style: .continuous)
                        .fill(token.color)
                        .overlay(RoundedRectangle(cornerRadius: Radius.row, style: .continuous).strokeBorder(Palette.line))
                        .frame(height: 44)
                    Text(token.cssName)
                        .font(.caption.monospaced())
                        .foregroundStyle(Palette.ink)
                }
            }
        }
    }

    private var numerals: some View {
        PlateCard {
            VStack(alignment: .leading, spacing: Space.xs) {
                ForEach(NumeralRole.allCases, id: \.self) { role in
                    MetricText(62.5, unit: .kg, role: role)
                }
            }
        }
    }

    private var plate: some View {
        PlateCard {
            VStack(alignment: .leading, spacing: Space.xs) {
                Text("FIRST LIFT")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(Palette.muted)
                Text("Incline dumbbell press")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(Palette.ink)
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: Space.s) { heroLoadText; PerHandBadge() }
                    VStack(alignment: .leading, spacing: Space.xxs) { heroLoadText; PerHandBadge() }
                }
                Text("3 × 8–10")
                    .numeral(.title)
                    .foregroundStyle(Palette.ink)
                Text("Last 22 × 10 · 10 · 9 · rest 1:30")
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(Palette.muted)
                Button("Step load") { heroLoad += 2 }
                    .font(.subheadline.weight(.semibold))
                    .frame(minHeight: Hit.minimum)
            }
        }
    }

    private var heroLoadText: some View {
        MetricText(heroLoad, unit: .kg, role: .hero)
            .foregroundStyle(Palette.ink)
    }

    private var todayRows: some View {
        PlateCard {
            VStack(spacing: 0) {
                todayRow("Seated row", load: 55, unit: .kg, detail: "3 × 10 · last 52.5 × 10 · 10 · 10")
                Divider().overlay(Palette.line)
                todayRow("Cable lateral raise", load: 7.5, unit: .kg, detail: "2 × 12–15 · last 7.5 × 14 · 13")
                Divider().overlay(Palette.line)
                todayRow("Push-up", load: nil, unit: .kg, detail: "2 × 15 · first exposure")
            }
        }
    }

    private func todayRow(_ name: String, load: Double?, unit: WeightUnit, detail: String) -> some View {
        VStack(alignment: .leading, spacing: Space.xxs) {
            HStack(alignment: .firstTextBaseline) {
                Text(name)
                    .font(.headline)
                    .foregroundStyle(Palette.ink)
                Spacer(minLength: Space.xs)
                MetricText(load, unit: unit)
                    .foregroundStyle(Palette.ink)
            }
            Text(detail)
                .font(.footnote.monospacedDigit())
                .foregroundStyle(Palette.muted)
        }
        .padding(.vertical, Space.s)
        .accessibilityElement(children: .combine)
    }

    private var glass: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            HStack(spacing: Space.s) {
                GlassPillButton("Skip rest", systemImage: "forward.fill") {}
                GlassPillButton("Done", prominent: true) {}
            }
            GlassEffectContainer(spacing: Space.s) {
                HStack(spacing: Space.s) {
                    if sessionRunning {
                        GlassPillButton("Resume", systemImage: "play.fill", prominent: true,
                                        morph: GlassMorph(id: "start", namespace: morph)) {}
                        GlassPillButton("End", systemImage: "stop.fill",
                                        morph: GlassMorph(id: "end", namespace: morph)) { toggleSession() }
                    } else {
                        GlassPillButton("Start Upper A", systemImage: "figure.strengthtraining.traditional", prominent: true,
                                        morph: GlassMorph(id: "start", namespace: morph)) { toggleSession() }
                    }
                }
            }
            .haptic(.setLogged, trigger: sessionRunning)
        }
        .padding(Space.m)
        .background(
            LinearGradient(colors: [Palette.accent.opacity(0.35), Palette.warn.opacity(0.25)],
                           startPoint: .topLeading, endPoint: .bottomTrailing),
            in: RoundedRectangle(cornerRadius: Radius.plate, style: .continuous)
        )
    }

    private func toggleSession() {
        withAnimation(.bouncy) { sessionRunning.toggle() }
    }

    private var setRows: some View {
        PlateCard {
            VStack(spacing: Space.xs) {
                ForEach(Array(sampleSets.enumerated()), id: \.offset) { index, set in
                    let number = index + 1
                    SetRow(number: number, target: set, unit: .kg, loadStep: 2, status: status(of: number)) { _ in
                        logged.insert(number)
                    }
                }
                Button("Reset") { logged = [1] }
                    .font(.subheadline.weight(.semibold))
                    .frame(minHeight: Hit.minimum)
            }
        }
    }

    private func status(of number: Int) -> SetRow.Status {
        if logged.contains(number) { return .logged }
        let next = (1...sampleSets.count).first { !logged.contains($0) }
        return number == next ? .next : .upcoming
    }

    private var banners: some View {
        VStack(spacing: Space.s) {
            StatusBanner(kind: .warn, title: "Deload due",
                         message: "2 lifts stalled; the rules call a deload at 2.",
                         actionTitle: "Plan a deload week") {}
            StatusBanner(kind: .bad, title: "Set not saved yet",
                         message: "Kept on this phone. It is sent when the connection returns.",
                         actionTitle: "Retry now") {}
            StatusBanner(kind: .warn, title: "Check-in due", message: "15 days since the last one.")
        }
    }

    private var haptics: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: Space.s)], spacing: Space.s) {
            ForEach(Haptic.allCases, id: \.self) { haptic in
                Button(String(describing: haptic)) { haptic.play() }
                    .buttonStyle(.bordered)
                    .frame(minHeight: Hit.minimum)
            }
        }
    }
}

#Preview {
    DesignGallery()
}
#endif
