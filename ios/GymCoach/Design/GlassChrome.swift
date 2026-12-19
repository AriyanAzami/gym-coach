import SwiftUI

struct GlassMorph {
    let id: String
    let namespace: Namespace.ID
}

/// Liquid Glass for chrome and transient controls only, never behind a number.
/// Under Reduce Transparency it becomes the raised surface (or the solid tint)
/// with a hairline, at the same size. Under Reduce Motion the morph id is
/// dropped, so a change between shapes is a crossfade instead of a morph.
private struct GlassChrome<S: Shape>: ViewModifier {
    let shape: S
    let tint: Color?
    let morph: GlassMorph?
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @ViewBuilder
    func body(content: Content) -> some View {
        if reduceTransparency {
            content
                .background(tint ?? Palette.surfaceRaised, in: shape)
                .overlay(shape.stroke(Palette.line, lineWidth: 1))
        } else if let morph, !reduceMotion {
            content
                .glassEffect(glass, in: shape)
                .glassEffectID(morph.id, in: morph.namespace)
        } else {
            content.glassEffect(glass, in: shape)
        }
    }

    private var glass: Glass {
        let base = Glass.regular.interactive()
        guard let tint else { return base }
        return base.tint(tint)
    }
}

extension View {
    func glassChrome<S: Shape>(_ shape: S, tint: Color? = nil, morph: GlassMorph? = nil) -> some View {
        modifier(GlassChrome(shape: shape, tint: tint, morph: morph))
    }
}
