import Foundation
import GymCoachCore

enum ErrorText {
    static func message(for error: any Error) -> String {
        if let error = error as? SupabaseError {
            switch error {
            case .unauthorized:
                return SessionBridgeError.signedOut.localizedDescription
            case .http(_, _, let message?):
                return message
            case .http(let status, _, nil):
                return "The server answered with status \(status)."
            case .transport(let message):
                return "Could not reach the server. \(message)"
            case .decoding, .invalidResponse:
                return "The server sent a response the app could not read."
            case .invalidURL:
                return "The server address is invalid."
            }
        }
        if let error = error as? AvailabilityInsertError {
            switch error {
            case .endsBeforeStart:
                return "The end date is before the start date."
            case .sessionsPerWeekOutOfRange:
                return "Sessions per week is outside the range the database accepts."
            case .maxSessionMinOutOfRange:
                return "Max minutes is outside the range the database accepts."
            case .busyWindowNeedsSessionCap:
                return "Set sessions per week or mark No training"
            }
        }
        return error.localizedDescription
    }

    /// Whether reloading the web app is the way out of this error.
    static func offersWebReload(_ error: any Error) -> Bool {
        (error as? SessionBridgeError) == .sessionExpired
    }
}
