import UIKit
import XCTest
@testable import GymCoach

final class DesignSystemTests: XCTestCase {
    /// A token with no colour set renders as nothing, which is the native form
    /// of a chart mark with no CSS rule.
    func testEveryTokenIsAnAssetColourWithLightAndDarkValues() throws {
        let light = UITraitCollection(userInterfaceStyle: .light)
        let dark = UITraitCollection(userInterfaceStyle: .dark)
        for token in Palette.Token.allCases {
            let color = try XCTUnwrap(UIColor(named: token.rawValue, in: .main, compatibleWith: nil), token.rawValue)
            XCTAssertNotEqual(color.resolvedColor(with: light), color.resolvedColor(with: dark), token.rawValue)
        }
    }

    func testTheAccentTokenMatchesTheStylesheet() throws {
        let accent = try XCTUnwrap(UIColor(named: Palette.Token.accent.rawValue, in: .main, compatibleWith: nil))
        XCTAssertEqual(hex(accent.resolvedColor(with: UITraitCollection(userInterfaceStyle: .dark))), "42AB7F")
        XCTAssertEqual(hex(accent.resolvedColor(with: UITraitCollection(userInterfaceStyle: .light))), "17805C")
    }

    func testLoadStepsUpAndDownByTheGivenIncrement() {
        var draft = SetDraft(load: 60, reps: 8)
        draft.stepLoad(.up, by: 2.5)
        XCTAssertEqual(draft.load, 62.5)
        draft.stepLoad(.down, by: 2.5)
        draft.stepLoad(.down, by: 2.5)
        XCTAssertEqual(draft.load, 57.5)
    }

    func testConvertedStepsDoNotDrift() {
        var draft = SetDraft(load: 0, reps: 8)
        for _ in 0..<3 { draft.stepLoad(.up, by: 2.27) }
        XCTAssertEqual(draft.load, 6.81)
    }

    func testLoadNeverGoesBelowZeroAndANoLoadSetStaysUnloadedGoingDown() {
        var light = SetDraft(load: 2.5, reps: 8)
        light.stepLoad(.down, by: 5)
        XCTAssertEqual(light.load, 0)

        var bodyweight = SetDraft(load: nil, reps: 12)
        bodyweight.stepLoad(.down, by: 5)
        XCTAssertNil(bodyweight.load)
        bodyweight.stepLoad(.up, by: 5)
        XCTAssertEqual(bodyweight.load, 5)
    }

    func testAZeroStepChangesNothing() {
        var draft = SetDraft(load: 40, reps: 8)
        draft.stepLoad(.up, by: 0)
        XCTAssertEqual(draft.load, 40)
    }

    func testRepsStepByOneAndNeverGoNegative() {
        var draft = SetDraft(load: 40, reps: 1)
        draft.stepReps(.up)
        XCTAssertEqual(draft.reps, 2)
        draft.stepReps(.down)
        draft.stepReps(.down)
        draft.stepReps(.down)
        XCTAssertEqual(draft.reps, 0)
    }

    func testSpokenLoadsNameTheUnit() {
        XCTAssertEqual(MetricText.spoken(nil, unit: "kg"), "no value")
        XCTAssertTrue(MetricText.spoken(24, unit: "kg").hasSuffix(" kilograms"))
        XCTAssertTrue(MetricText.spoken(55, unit: "lb").hasSuffix(" pounds"))
        XCTAssertTrue(MetricText.spoken(8, unit: "reps").hasSuffix(" reps"))
    }

    private func hex(_ color: UIColor) -> String {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        color.getRed(&r, green: &g, blue: &b, alpha: &a)
        return [r, g, b].map { String(format: "%02X", Int(($0 * 255).rounded())) }.joined()
    }
}
