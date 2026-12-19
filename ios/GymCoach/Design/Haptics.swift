import SwiftUI
import UIKit

/// One haptic vocabulary for the whole app, so a logged set always feels the
/// same whether it came from a tap, the stepper or the Lock Screen.
enum Haptic: CaseIterable {
    case sessionStarted
    case setLogged
    case exerciseDone
    case restTick
    case restOver
    case step
    case undo

    var feedback: SensoryFeedback {
        switch self {
        case .sessionStarted: .impact(weight: .heavy)
        case .setLogged: .impact(weight: .medium)
        case .exerciseDone: .success
        case .restTick: .impact(weight: .light, intensity: 0.5)
        case .restOver: .warning
        case .step: .selection
        case .undo: .impact(weight: .light)
        }
    }

    /// For moments no view state changes with, such as a timer reaching zero.
    @MainActor
    func play() {
        switch self {
        case .sessionStarted: UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
        case .setLogged: UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        case .exerciseDone: UINotificationFeedbackGenerator().notificationOccurred(.success)
        case .restTick: UIImpactFeedbackGenerator(style: .light).impactOccurred(intensity: 0.5)
        case .restOver: UINotificationFeedbackGenerator().notificationOccurred(.warning)
        case .step: UISelectionFeedbackGenerator().selectionChanged()
        case .undo: UIImpactFeedbackGenerator(style: .light).impactOccurred()
        }
    }
}

extension View {
    func haptic(_ haptic: Haptic, trigger: some Equatable) -> some View {
        sensoryFeedback(haptic.feedback, trigger: trigger)
    }
}
