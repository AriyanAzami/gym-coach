import SwiftUI

/// The glass action: Start, Resume, Skip rest, Done. Text only; a load or a rep
/// count never goes on glass. Give two pills the same morph id inside one
/// `GlassEffectContainer` and the change between them morphs.
struct GlassPillButton: View {
    let title: String
    var systemImage: String?
    var prominent = false
    var morph: GlassMorph?
    let action: () -> Void

    init(_ title: String, systemImage: String? = nil, prominent: Bool = false, morph: GlassMorph? = nil,
         action: @escaping () -> Void) {
        self.title = title
        self.systemImage = systemImage
        self.prominent = prominent
        self.morph = morph
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Group {
                if let systemImage {
                    Label(title, systemImage: systemImage)
                } else {
                    Text(title)
                }
            }
            .font(.headline)
            .foregroundStyle(prominent ? Palette.accentInk : Palette.ink)
            .padding(.horizontal, Space.l)
            .frame(minHeight: Hit.minimum)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .glassChrome(Capsule(), tint: prominent ? Palette.accent : nil, morph: morph)
    }
}
