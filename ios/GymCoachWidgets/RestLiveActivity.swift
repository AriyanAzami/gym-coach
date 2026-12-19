import ActivityKit
import GymCoachCore
import SwiftUI
import UIKit
import WidgetKit

/// Exact light/dark tokens mirrored from `docs/ios-design.md` for the widget
/// bundle, so Live Activity numbers always sit on an opaque plate.
private enum WidgetPalette {
    static let surface = dynamic(light: 0xFFFFFF, dark: 0x181B1E)
    static let surfaceRaised = dynamic(light: 0xEEF1F4, dark: 0x20242A)
    static let line = dynamic(light: 0xDFE4EA, dark: 0x2C3238)
    static let ink = dynamic(light: 0x15181B, dark: 0xEEF1F4)
    static let muted = dynamic(light: 0x5D6974, dark: 0x98A2AD)
    static let accent = dynamic(light: 0x17805C, dark: 0x42AB7F)

    private static func dynamic(light: UInt32, dark: UInt32) -> Color {
        Color(uiColor: UIColor { traits in
            let hex = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(
                red: CGFloat((hex >> 16) & 0xFF) / 255,
                green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255,
                alpha: 1
            )
        })
    }
}

struct RestLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: RestActivityAttributes.self) { context in
            RestLockScreenView(state: context.state)
                .activityBackgroundTint(WidgetPalette.surface)
                .activitySystemActionForegroundColor(WidgetPalette.ink)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(context.state.exerciseName)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                        if let setText = context.state.setProgressText {
                            Text(setText)
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Text(timerInterval: context.state.timerInterval, countsDown: true)
                        .font(.system(.title2, design: .rounded, weight: .bold).monospacedDigit())
                        .multilineTextAlignment(.trailing)
                        .frame(minWidth: 56, alignment: .trailing)
                        .foregroundStyle(WidgetPalette.accent)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    if let target = context.state.nextTargetText {
                        HStack(spacing: 8) {
                            Text("NEXT")
                                .font(.caption2.weight(.bold))
                                .tracking(0.8)
                                .foregroundStyle(WidgetPalette.muted)
                            Text(target)
                                .font(.system(.headline, design: .rounded, weight: .semibold).monospacedDigit())
                                .foregroundStyle(WidgetPalette.ink)
                            if context.state.perHand {
                                Text("PER HAND")
                                    .font(.caption2.weight(.bold))
                                    .foregroundStyle(WidgetPalette.muted)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(WidgetPalette.surfaceRaised, in: Capsule())
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(WidgetPalette.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                }
            } compactLeading: {
                HStack(spacing: 4) {
                    Image(systemName: "timer")
                        .foregroundStyle(WidgetPalette.accent)
                    if let compact = context.state.compactSetText {
                        Text(compact)
                            .font(.system(.caption, design: .rounded, weight: .semibold).monospacedDigit())
                    }
                }
            } compactTrailing: {
                Text(timerInterval: context.state.timerInterval, countsDown: true)
                    .font(.system(.caption, design: .rounded, weight: .bold).monospacedDigit())
                    .multilineTextAlignment(.trailing)
                    .frame(maxWidth: 46, alignment: .trailing)
                    .foregroundStyle(WidgetPalette.accent)
            } minimal: {
                ProgressView(timerInterval: context.state.timerInterval, countsDown: true) {
                    EmptyView()
                } currentValueLabel: {
                    Image(systemName: "timer")
                        .font(.caption2)
                        .foregroundStyle(WidgetPalette.accent)
                }
                .progressViewStyle(.circular)
                .tint(WidgetPalette.accent)
            }
        }
    }
}

private struct RestLockScreenView: View {
    let state: RestActivityAttributes.ContentState

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("REST")
                        .font(.caption2.weight(.bold))
                        .tracking(1)
                        .foregroundStyle(WidgetPalette.muted)
                    Text(state.exerciseName)
                        .font(.headline)
                        .foregroundStyle(WidgetPalette.ink)
                        .lineLimit(1)
                    if let setText = state.setProgressText {
                        Text(setText)
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(WidgetPalette.muted)
                    }
                }
                Spacer(minLength: 8)
                Text(timerInterval: state.timerInterval, countsDown: true)
                    .font(.system(.largeTitle, design: .rounded, weight: .bold).monospacedDigit())
                    .multilineTextAlignment(.trailing)
                    .frame(minWidth: 88, alignment: .trailing)
                    .foregroundStyle(WidgetPalette.ink)
            }

            if let target = state.nextTargetText {
                HStack(spacing: 8) {
                    Text("NEXT TARGET")
                        .font(.caption2.weight(.bold))
                        .tracking(0.8)
                        .foregroundStyle(WidgetPalette.muted)
                    Text(target)
                        .font(.system(.headline, design: .rounded, weight: .semibold).monospacedDigit())
                        .foregroundStyle(WidgetPalette.ink)
                    if state.perHand {
                        Text("PER HAND")
                            .font(.caption2.weight(.bold))
                            .tracking(0.6)
                            .foregroundStyle(WidgetPalette.muted)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(WidgetPalette.surface, in: Capsule())
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(WidgetPalette.surfaceRaised, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(WidgetPalette.line, lineWidth: 1))
            }
        }
        .padding(16)
        .background(WidgetPalette.surface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(WidgetPalette.line, lineWidth: 1))
    }
}
