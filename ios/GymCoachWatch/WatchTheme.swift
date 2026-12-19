import GymCoachCore
import SwiftUI

/// Dark-surface palette mirrored from `app/css/app.css` and `docs/ios-design.md`.
/// Numbers always sit on opaque surfaces; Liquid Glass is reserved for controls.
enum WatchPalette {
    static let background = Color(red: 0x10 / 255, green: 0x12 / 255, blue: 0x14 / 255)
    static let surface = Color(red: 0x18 / 255, green: 0x1b / 255, blue: 0x1e / 255)
    static let surfaceRaised = Color(red: 0x20 / 255, green: 0x24 / 255, blue: 0x2a / 255)
    static let line = Color(red: 0x2c / 255, green: 0x32 / 255, blue: 0x38 / 255)
    static let ink = Color(red: 0xee / 255, green: 0xf1 / 255, blue: 0xf4 / 255)
    static let muted = Color(red: 0x98 / 255, green: 0xa2 / 255, blue: 0xad / 255)
    static let accent = Color("AccentColor")
    static let accentInk = Color(red: 0x06 / 255, green: 0x23 / 255, blue: 0x1a / 255)
    static let warn = Color(red: 0xb5 / 255, green: 0x8b / 255, blue: 0x28 / 255)
    static let bad = Color(red: 0xd9 / 255, green: 0x62 / 255, blue: 0x5a / 255)
}

enum WatchNumeralRole {
    case hero
    case timer
    case metric
    case caption

    var baseSize: CGFloat {
        switch self {
        case .hero: 30
        case .timer: 42
        case .metric: 18
        case .caption: 13
        }
    }

    var textStyle: Font.TextStyle {
        switch self {
        case .hero, .timer: .title2
        case .metric: .headline
        case .caption: .caption
        }
    }

    var weight: Font.Weight {
        switch self {
        case .hero, .timer: .bold
        case .metric: .semibold
        case .caption: .medium
        }
    }
}

private struct WatchNumeralFont: ViewModifier {
    @ScaledMetric private var size: CGFloat
    private let weight: Font.Weight

    init(_ role: WatchNumeralRole) {
        _size = ScaledMetric(wrappedValue: role.baseSize, relativeTo: role.textStyle)
        weight = role.weight
    }

    func body(content: Content) -> some View {
        content.font(.system(size: size, weight: weight, design: .rounded).monospacedDigit())
    }
}

/// Liquid Glass chrome on watchOS 26+, falling back to an opaque raised surface
/// on watchOS 11–25 or when Reduce Transparency is enabled.
private struct WatchGlassChrome<S: Shape>: ViewModifier {
    let shape: S
    let tint: Color?
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @ViewBuilder
    func body(content: Content) -> some View {
        if reduceTransparency {
            fallback(content)
        } else if #available(watchOS 26.0, *) {
            content.glassEffect(glass, in: shape)
        } else {
            fallback(content)
        }
    }

    private func fallback(_ content: Content) -> some View {
        content
            .background(tint ?? WatchPalette.surfaceRaised, in: shape)
            .overlay(shape.stroke(WatchPalette.line, lineWidth: 1))
    }

    @available(watchOS 26.0, *)
    private var glass: Glass {
        let base = Glass.regular.interactive()
        guard let tint else { return base }
        return base.tint(tint)
    }
}

extension View {
    func watchNumeral(_ role: WatchNumeralRole) -> some View {
        modifier(WatchNumeralFont(role))
    }

    func watchGlassChrome<S: Shape>(_ shape: S, tint: Color? = nil) -> some View {
        modifier(WatchGlassChrome(shape: shape, tint: tint))
    }
}

struct WatchPlateCard<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(WatchPalette.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(WatchPalette.line, lineWidth: 1)
            )
    }
}

struct WatchActionPill: View {
    let title: String
    var systemImage: String?
    var prominent = false
    let action: () -> Void

    init(_ title: String, systemImage: String? = nil, prominent: Bool = false, action: @escaping () -> Void) {
        self.title = title
        self.systemImage = systemImage
        self.prominent = prominent
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let systemImage {
                    Image(systemName: systemImage)
                }
                Text(title)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .font(.headline)
            .foregroundStyle(prominent ? WatchPalette.accentInk : WatchPalette.ink)
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .watchGlassChrome(Capsule(), tint: prominent ? WatchPalette.accent : nil)
    }
}

enum WatchText {
    private static let loadFormat = FloatingPointFormatStyle<Double>().precision(.fractionLength(0...2))

    static func number(_ value: Double?) -> String {
        value?.formatted(loadFormat) ?? "—"
    }

    static func load(_ weight: Double?, unit: WeightUnit?, perHand: Bool) -> String {
        guard let weight else { return "BW" }
        let value = number(weight)
        let suffix = unit.map { " \($0.rawValue)" } ?? ""
        return perHand ? "\(value)\(suffix)/h" : "\(value)\(suffix)"
    }

    static func clock(_ seconds: Int) -> String {
        Duration.seconds(max(0, seconds)).formatted(.time(pattern: .minuteSecond))
    }

    static func rest(_ seconds: Int?) -> String? {
        seconds.map { "Rest \(clock($0))" }
    }
}
