import Foundation

public enum WeightUnit: String, Hashable, Sendable, Codable {
    case kg
    case lb
}

public struct WeightSample: Hashable, Sendable {
    public var date: LocalDate
    public var value: Double
    public var unit: WeightUnit
    public var recordedAt: Date

    public init(date: LocalDate, value: Double, unit: WeightUnit, recordedAt: Date) {
        self.date = date
        self.value = value
        self.unit = unit
        self.recordedAt = recordedAt
    }

    public init(recordedAt: Date, value: Double, unit: WeightUnit, timeZone: TimeZone) {
        self.init(date: LocalDate(recordedAt, timeZone: timeZone), value: value, unit: unit, recordedAt: recordedAt)
    }
}

public struct BodyMetricRow: Codable, Hashable, Sendable {
    public let id: String?
    public let date: LocalDate
    public let weight: Double?
    public let unit: WeightUnit?
    public let notes: String?

    public init(id: String? = nil, date: LocalDate, weight: Double?, unit: WeightUnit?, notes: String? = nil) {
        self.id = id
        self.date = date
        self.weight = weight
        self.unit = unit
        self.notes = notes
    }

    enum CodingKeys: String, CodingKey {
        case id, date, weight, unit, notes
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id)
        date = try c.decode(LocalDate.self, forKey: .date)
        weight = try c.decodeNumericIfPresent(forKey: .weight)
        unit = try c.decodeIfPresent(WeightUnit.self, forKey: .unit)
        notes = try c.decodeIfPresent(String.self, forKey: .notes)
    }
}

/// A row for `body_metrics`. `user_id` is defaulted by the database.
public struct BodyMetricInsert: Encodable, Hashable, Sendable, Identifiable {
    /// Made on the phone, so a retry after a lost reply is recognised.
    public let id: String
    public let date: LocalDate
    public let weight: Double
    public let unit: WeightUnit
    public let notes: String?

    public init(date: LocalDate, weight: Double, unit: WeightUnit, notes: String? = nil, id: String = RowID.make()) {
        self.id = id
        self.date = date
        self.weight = weight
        self.unit = unit
        self.notes = notes
    }

    public init(_ sample: WeightSample, notes: String? = nil, id: String = RowID.make()) {
        self.init(date: sample.date, weight: sample.value, unit: sample.unit, notes: notes, id: id)
    }

    enum CodingKeys: String, CodingKey {
        case id, date, weight, unit, notes
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(date, forKey: .date)
        try c.encode(weight, forKey: .weight)
        try c.encode(unit, forKey: .unit)
        if let notes { try c.encode(notes, forKey: .notes) } else { try c.encodeNil(forKey: .notes) }
    }
}

public struct WeighInDisagreement: Hashable, Sendable {
    public let date: LocalDate
    public let stored: Double
    public let read: Double
    public let unit: WeightUnit

    public init(date: LocalDate, stored: Double, read: Double, unit: WeightUnit) {
        self.date = date
        self.stored = stored
        self.read = read
        self.unit = unit
    }
}

public struct WeighInPlan: Hashable, Sendable {
    public let add: [WeightSample]
    public let alreadyLogged: [WeightSample]
    public let disagree: [WeighInDisagreement]
}

public enum WeighIns {
    /// One sample per local date: the latest of the day. Sorted by date.
    public static func latestPerDay(_ samples: [WeightSample]) -> [WeightSample] {
        var byDate: [LocalDate: WeightSample] = [:]
        for sample in samples {
            if let have = byDate[sample.date], have.recordedAt > sample.recordedAt { continue }
            byDate[sample.date] = sample
        }
        return byDate.values.sorted { $0.date < $1.date }
    }

    /// Port of `newWeighIns` in `app/js/engine.js`. A date that already has a
    /// weigh-in is left alone; if the stored number disagrees with the reading
    /// it is reported, never overwritten. Readings in another unit are never
    /// compared.
    public static func newWeighIns(read: [WeightSample], existing: [BodyMetricRow]) -> WeighInPlan {
        var byDate: [LocalDate: BodyMetricRow] = [:]
        for row in existing { byDate[row.date] = row }

        var add: [WeightSample] = []
        var alreadyLogged: [WeightSample] = []
        var disagree: [WeighInDisagreement] = []
        for r in read {
            guard let have = byDate[r.date] else {
                add.append(r)
                continue
            }
            alreadyLogged.append(r)
            // Number(null) is 0 in the JavaScript this mirrors.
            let stored = have.weight ?? 0
            if have.unit == r.unit && abs(stored - r.value) > 0.05 {
                disagree.append(WeighInDisagreement(date: r.date, stored: stored, read: r.value, unit: r.unit))
            }
        }
        return WeighInPlan(add: add, alreadyLogged: alreadyLogged, disagree: disagree)
    }
}
