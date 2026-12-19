import GymCoachCore
import SwiftUI

/// A number that rolls digit by digit when it changes, with its unit set
/// smaller beside it. A missing value shows a dash, never a zero.
struct MetricText: View {
    let value: Double?
    var unit: String?
    var role: NumeralRole = .row
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(_ value: Double?, unit: String? = nil, role: NumeralRole = .row) {
        self.value = value
        self.unit = unit
        self.role = role
    }

    init(_ value: Double?, unit: WeightUnit, role: NumeralRole = .row) {
        self.init(value, unit: unit.rawValue, role: role)
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.xxs) {
            if let value {
                Text(value, format: Self.format)
                    .numeral(role)
                    .contentTransition(.numericText(value: value))
            } else {
                Text("—")
                    .numeral(role)
                    .foregroundStyle(Palette.muted)
            }
            if let unit {
                Text(unit)
                    .font(role.unitFont)
                    .foregroundStyle(Palette.muted)
            }
        }
        .animation(reduceMotion ? nil : .snappy, value: value)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Self.spoken(value, unit: unit))
    }

    nonisolated static let format = FloatingPointFormatStyle<Double>().precision(.fractionLength(0...2))

    nonisolated static func spoken(_ value: Double?, unit: String?) -> String {
        guard let value else { return "no value" }
        let number = value.formatted(format)
        switch unit {
        case nil: return number
        case "lb"?: return "\(number) pounds"
        case "kg"?: return "\(number) kilograms"
        case let other?: return "\(number) \(other)"
        }
    }
}
