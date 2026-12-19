import SwiftUI

/// The validated colour tokens from `app/css/app.css`, as asset colours with a
/// light and a dark value each. They passed the palette validator against both
/// surfaces; change the stylesheet and re-run the validator first, never nudge
/// a value here by eye.
enum Palette {
    enum Token: String, CaseIterable {
        case background = "TokenBackground"
        case surface = "TokenSurface"
        case surfaceRaised = "TokenSurfaceRaised"
        case line = "TokenLine"
        case ink = "TokenInk"
        case muted = "TokenMuted"
        case accent = "AccentColor"
        case accentInk = "TokenAccentInk"
        case warn = "TokenWarn"
        case warnText = "TokenWarnText"
        case bad = "TokenBad"

        var cssName: String {
            switch self {
            case .background: "--bg"
            case .surface: "--surface"
            case .surfaceRaised: "--surface-2"
            case .line: "--line"
            case .ink: "--text"
            case .muted: "--muted"
            case .accent: "--accent"
            case .accentInk: "--accent-ink"
            case .warn: "--warn"
            case .warnText: "--warn-text"
            case .bad: "--bad"
            }
        }

        var color: Color { Color(rawValue) }
    }

    static var background: Color { Token.background.color }
    static var surface: Color { Token.surface.color }
    static var surfaceRaised: Color { Token.surfaceRaised.color }
    static var line: Color { Token.line.color }
    static var ink: Color { Token.ink.color }
    static var muted: Color { Token.muted.color }
    static var accent: Color { Token.accent.color }
    static var accentInk: Color { Token.accentInk.color }
    static var warn: Color { Token.warn.color }
    static var warnText: Color { Token.warnText.color }
    static var bad: Color { Token.bad.color }
}
