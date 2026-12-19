import SwiftUI

/// The opaque plate every number sits on. Never glass: gym light washes out
/// anything behind a translucent surface, and a load has to read at arm's length.
struct PlateCard<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(Space.l)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Palette.surface, in: shape)
            .overlay(shape.strokeBorder(Palette.line, lineWidth: 1))
    }

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: Radius.plate, style: .continuous)
    }
}

/// Marks a load that is per dumbbell or per handle, so 24 never reads as the
/// total on the bar.
struct PerHandBadge: View {
    var body: some View {
        Text("PER HAND")
            .font(.caption2.weight(.bold))
            .tracking(0.8)
            .foregroundStyle(Palette.muted)
            .padding(.horizontal, Space.xs)
            .padding(.vertical, Space.xxs)
            .background(Palette.surfaceRaised, in: .capsule)
            .accessibilityLabel("per hand")
    }
}
