import SwiftUI

/// The type scale for numbers. Rounded, bold and with monospaced digits so a
/// load never shifts sideways as it changes; every size scales with Dynamic
/// Type from the base size here.
enum NumeralRole: CaseIterable {
    case hero
    case timer
    case title
    case row
    case inline
    case caption

    var baseSize: CGFloat {
        switch self {
        case .hero: 56
        case .timer: 40
        case .title: 28
        case .row: 22
        case .inline: 17
        case .caption: 13
        }
    }

    var textStyle: Font.TextStyle {
        switch self {
        case .hero: .largeTitle
        case .timer: .largeTitle
        case .title: .title
        case .row: .title3
        case .inline: .body
        case .caption: .caption
        }
    }

    var weight: Font.Weight {
        switch self {
        case .hero, .timer, .title: .bold
        case .row, .inline: .semibold
        case .caption: .medium
        }
    }

    /// The unit or label set beside a number of this role.
    var unitFont: Font {
        switch self {
        case .hero, .timer, .title: .subheadline.weight(.semibold)
        case .row, .inline: .footnote.weight(.semibold)
        case .caption: .caption2
        }
    }
}

private struct NumeralFont: ViewModifier {
    @ScaledMetric private var size: CGFloat
    private let weight: Font.Weight

    init(_ role: NumeralRole) {
        _size = ScaledMetric(wrappedValue: role.baseSize, relativeTo: role.textStyle)
        weight = role.weight
    }

    func body(content: Content) -> some View {
        content.font(.system(size: size, weight: weight, design: .rounded).monospacedDigit())
    }
}

extension View {
    func numeral(_ role: NumeralRole) -> some View {
        modifier(NumeralFont(role))
    }
}
