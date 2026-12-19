import Foundation

/// Payloads between the phone and the watch over WatchConnectivity. Encoded as
/// JSON `Data`, which `sendMessageData` takes directly and which fits in a
/// `sendMessage` / `transferUserInfo` / `updateApplicationContext` dictionary
/// under `payloadKey`.
public enum WatchMessage: Hashable, Sendable, Codable {
    case todayPlan(PlanSummary)
    case workoutFinished(WorkoutSummary)
    case sessionCompleted(WatchSessionSummary)
    case sessionAcknowledged(String)
    case requestPlan

    public static let payloadKey = "gymcoach"

    private enum CodingKeys: String, CodingKey {
        case type, plan, workout, session, summaryID
    }

    private enum Kind: String, Codable {
        case todayPlan, workoutFinished, sessionCompleted, sessionAcknowledged, requestPlan
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decode(Kind.self, forKey: .type) {
        case .todayPlan: self = .todayPlan(try c.decode(PlanSummary.self, forKey: .plan))
        case .workoutFinished: self = .workoutFinished(try c.decode(WorkoutSummary.self, forKey: .workout))
        case .sessionCompleted: self = .sessionCompleted(try c.decode(WatchSessionSummary.self, forKey: .session))
        case .sessionAcknowledged: self = .sessionAcknowledged(try c.decode(String.self, forKey: .summaryID))
        case .requestPlan: self = .requestPlan
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .todayPlan(let plan):
            try c.encode(Kind.todayPlan, forKey: .type)
            try c.encode(plan, forKey: .plan)
        case .workoutFinished(let workout):
            try c.encode(Kind.workoutFinished, forKey: .type)
            try c.encode(workout, forKey: .workout)
        case .sessionCompleted(let session):
            try c.encode(Kind.sessionCompleted, forKey: .type)
            try c.encode(session, forKey: .session)
        case .sessionAcknowledged(let summaryID):
            try c.encode(Kind.sessionAcknowledged, forKey: .type)
            try c.encode(summaryID, forKey: .summaryID)
        case .requestPlan:
            try c.encode(Kind.requestPlan, forKey: .type)
        }
    }

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(self)
    }

    public init(data: Data) throws {
        self = try JSONDecoder().decode(WatchMessage.self, from: data)
    }

    public func dictionary() throws -> [String: Any] {
        [Self.payloadKey: try encoded()]
    }

    public init(dictionary: [String: Any]) throws {
        guard let data = dictionary[Self.payloadKey] as? Data else {
            throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "No \(Self.payloadKey) payload"))
        }
        try self.init(data: data)
    }
}
