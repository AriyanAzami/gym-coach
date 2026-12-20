import Foundation

/// The weight a Watch set is logged at. It starts at the slot's target and moves
/// only in whole load steps sent by the phone, so the Watch never invents one.
public struct WatchLoadDraft: Hashable, Sendable {
    public let target: Double?
    public let unit: WeightUnit?
    public let step: Double?
    public private(set) var weight: Double?

    public init(slot: PlanSlot) {
        let target = slot.targetLoad.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
        self.target = target
        unit = target == nil ? nil : slot.targetUnit
        step = slot.loadStep.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        weight = target
    }

    public var isAdjustable: Bool {
        target != nil && step != nil
    }

    public var isEdited: Bool {
        weight != target
    }

    /// Whole steps between the current weight and the target.
    public var stepsFromTarget: Int {
        guard let target, let step, let weight else { return 0 }
        return Int(((weight - target) / step).rounded())
    }

    /// The most steps down before the weight would go below zero.
    public var lowestSteps: Int {
        guard let target, let step else { return 0 }
        // A converted step can divide to just under a whole number, such as 2.9999999999999996.
        return -Int((target / step + 1e-9).rounded(.down))
    }

    public mutating func setSteps(_ steps: Int) {
        guard let target, let step else { return }
        let value = target + Double(max(steps, lowestSteps)) * step
        weight = max(0, (value * 100).rounded() / 100)
    }

    public mutating func adjust(by steps: Int) {
        setSteps(stepsFromTarget + steps)
    }
}

extension WatchCompletedSet {
    /// A set done on the Watch, logged at the weight the owner confirmed.
    public init(id: String, slot: PlanSlot, setNumber: Int, reps: Int, load: WatchLoadDraft, completedAt: Date) {
        self.init(
            id: id,
            slotPosition: slot.position,
            slotID: slot.slotID,
            exerciseID: slot.exerciseID,
            exerciseName: slot.exerciseName,
            setNumber: setNumber,
            weight: load.weight,
            unit: load.unit,
            reps: reps,
            partial: false,
            completedAt: completedAt
        )
    }
}
