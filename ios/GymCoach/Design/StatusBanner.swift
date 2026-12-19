import SwiftUI

/// An opaque card for something that needs attention, with at most one action.
/// Colour is never the only cue: each kind has its own symbol, and the title
/// says what is wrong.
struct StatusBanner: View {
    enum Kind {
        case warn
        case bad
    }

    let kind: Kind
    let title: String
    var message: String?
    var actionTitle: String?
    var action: (() -> Void)?

    var body: some View {
        HStack(alignment: .top, spacing: Space.s) {
            Image(systemName: kind == .warn ? "exclamationmark.triangle.fill" : "xmark.octagon.fill")
                .font(.title3)
                .foregroundStyle(tint)
                .accessibilityLabel(kind == .warn ? "Warning" : "Problem")
            VStack(alignment: .leading, spacing: Space.xxs) {
                Text(title)
                    .font(.headline)
                    .foregroundStyle(titleColor)
                if let message {
                    Text(message)
                        .font(.subheadline)
                        .foregroundStyle(Palette.ink)
                }
                if let actionTitle, let action {
                    Button(actionTitle, action: action)
                        .buttonStyle(.plain)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(titleColor)
                        .underline()
                        .frame(minHeight: Hit.minimum, alignment: .leading)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(Space.m)
        .background {
            shape.fill(Palette.surface)
            shape.fill(tint.opacity(0.14))
        }
        .overlay(alignment: .leading) {
            Rectangle().fill(tint).frame(width: 4)
        }
        .clipShape(shape)
        .overlay(shape.strokeBorder(tint.opacity(0.45), lineWidth: 1))
        .accessibilityElement(children: .combine)
    }

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
    }

    private var tint: Color {
        kind == .warn ? Palette.warn : Palette.bad
    }

    private var titleColor: Color {
        kind == .warn ? Palette.warnText : Palette.bad
    }
}
