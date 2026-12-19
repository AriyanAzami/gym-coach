import SwiftUI

/// The tab bar's bottom accessory: "Start Upper A" before a session and the
/// live session pill during one. Both carry the same morph id, so Start becomes
/// the session; under Reduce Motion `glassChrome` drops the id and it crossfades.
struct SessionAccessory: View {
    let today: TodayModel
    let log: LogModel
    let onStart: () -> Void
    let onOpenLog: () -> Void
    @Namespace private var glass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let pill = log.pill
        GlassEffectContainer(spacing: Space.s) {
            if let pill {
                Button(action: onOpenLog) {
                    HStack(spacing: Space.s) {
                        Text(pill.title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Palette.ink)
                            .lineLimit(1)
                        Spacer(minLength: Space.xs)
                        if let endsAt = pill.restEndsAt {
                            RestClock(endsAt: endsAt, role: .inline, onExpired: { log.syncRest() })
                                .padding(.horizontal, Space.xs)
                                .padding(.vertical, Space.xxs)
                                .background(Palette.surface, in: .capsule)
                        }
                    }
                    .padding(.horizontal, Space.m)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(.capsule)
                }
                .buttonStyle(.plain)
                .glassChrome(Capsule(), morph: morph)
                .accessibilityHint("Opens Log")
            } else if let title = today.startTitle {
                GlassPillButton(title, systemImage: "figure.strengthtraining.traditional", prominent: true,
                                morph: morph, action: onStart)
                    .disabled(today.isStarting)
            } else {
                Text(placeholder)
                    .font(.subheadline)
                    .foregroundStyle(Palette.muted)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .animation(reduceMotion ? .easeInOut(duration: 0.2) : .bouncy, value: pill != nil)
        .haptic(.sessionStarted, trigger: today.startCount)
    }

    private var morph: GlassMorph {
        GlassMorph(id: "session", namespace: glass)
    }

    private var placeholder: String {
        if case .loading = today.state.content { return "Loading today's plan" }
        return "No session planned"
    }
}
