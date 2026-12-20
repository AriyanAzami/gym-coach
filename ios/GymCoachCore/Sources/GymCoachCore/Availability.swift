import Foundation

public enum AvailabilityInsertError: Error, Hashable, Sendable {
    case endsBeforeStart(startsOn: LocalDate, endsOn: LocalDate)
    case sessionsPerWeekOutOfRange(Double)
    case maxSessionMinOutOfRange(Int)
    /// A busy window saved with no cap would read as "no training at all".
    case busyWindowNeedsSessionCap
}

/// A row for `availability`. `user_id` is left out because the database
/// defaults it to `auth.uid()`. The ranges are the table's check constraints.
public struct AvailabilityInsert: Encodable, Hashable, Sendable, Identifiable {
    /// Made on the phone, so a retry after a lost reply is recognised.
    public let id: String
    public let startsOn: LocalDate
    public let endsOn: LocalDate
    public let sessionsPerWeek: Double?
    public let maxSessionMin: Int?
    public let reason: String

    public init(
        startsOn: LocalDate,
        endsOn: LocalDate,
        sessionsPerWeek: Double?,
        maxSessionMin: Int?,
        reason: String,
        id: String = RowID.make()
    ) throws {
        guard startsOn <= endsOn else {
            throw AvailabilityInsertError.endsBeforeStart(startsOn: startsOn, endsOn: endsOn)
        }
        if let sessionsPerWeek, !(sessionsPerWeek.isFinite && (0...14).contains(sessionsPerWeek)) {
            throw AvailabilityInsertError.sessionsPerWeekOutOfRange(sessionsPerWeek)
        }
        if let maxSessionMin, !(1...300).contains(maxSessionMin) {
            throw AvailabilityInsertError.maxSessionMinOutOfRange(maxSessionMin)
        }
        self.id = id
        self.startsOn = startsOn
        self.endsOn = endsOn
        self.sessionsPerWeek = sessionsPerWeek
        self.maxSessionMin = maxSessionMin
        self.reason = reason
    }

    public init(confirmed window: ProposedWindow, id: String = RowID.make()) throws {
        if window.kind == .busy && window.sessionsPerWeek == nil {
            throw AvailabilityInsertError.busyWindowNeedsSessionCap
        }
        try self.init(
            startsOn: window.startsOn,
            endsOn: window.endsOn,
            sessionsPerWeek: window.sessionsPerWeek,
            maxSessionMin: window.maxSessionMin,
            reason: window.reason,
            id: id
        )
    }

    enum CodingKeys: String, CodingKey {
        case id
        case startsOn = "starts_on"
        case endsOn = "ends_on"
        case sessionsPerWeek = "sessions_per_week"
        case maxSessionMin = "max_session_min"
        case reason
    }

    /// Nulls are written out so every row in a bulk insert has the same keys,
    /// which PostgREST requires.
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(startsOn, forKey: .startsOn)
        try c.encode(endsOn, forKey: .endsOn)
        if let sessionsPerWeek { try c.encode(sessionsPerWeek, forKey: .sessionsPerWeek) } else { try c.encodeNil(forKey: .sessionsPerWeek) }
        if let maxSessionMin { try c.encode(maxSessionMin, forKey: .maxSessionMin) } else { try c.encodeNil(forKey: .maxSessionMin) }
        try c.encode(reason, forKey: .reason)
    }
}

public struct AvailabilityRow: Codable, Hashable, Sendable {
    public let id: String
    public let startsOn: LocalDate
    public let endsOn: LocalDate
    public let sessionsPerWeek: Double?
    public let maxSessionMin: Int?
    public let reason: String

    public init(id: String, startsOn: LocalDate, endsOn: LocalDate, sessionsPerWeek: Double?, maxSessionMin: Int?, reason: String) {
        self.id = id
        self.startsOn = startsOn
        self.endsOn = endsOn
        self.sessionsPerWeek = sessionsPerWeek
        self.maxSessionMin = maxSessionMin
        self.reason = reason
    }

    enum CodingKeys: String, CodingKey {
        case id
        case startsOn = "starts_on"
        case endsOn = "ends_on"
        case sessionsPerWeek = "sessions_per_week"
        case maxSessionMin = "max_session_min"
        case reason
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        startsOn = try c.decode(LocalDate.self, forKey: .startsOn)
        endsOn = try c.decode(LocalDate.self, forKey: .endsOn)
        sessionsPerWeek = try c.decodeNumericIfPresent(forKey: .sessionsPerWeek)
        maxSessionMin = try c.decodeIfPresent(Int.self, forKey: .maxSessionMin)
        reason = try c.decodeIfPresent(String.self, forKey: .reason) ?? ""
    }
}

extension KeyedDecodingContainer {
    /// Postgres `numeric` arrives as a JSON number, or as a string when the
    /// server is set to preserve precision.
    func decodeNumericIfPresent(forKey key: Key) throws -> Double? {
        guard contains(key), try !decodeNil(forKey: key) else { return nil }
        if let number = try? decode(Double.self, forKey: key) { return number }
        let text = try decode(String.self, forKey: key)
        guard let number = Double(text) else {
            throw DecodingError.dataCorruptedError(forKey: key, in: self, debugDescription: "Not a number")
        }
        return number
    }
}
