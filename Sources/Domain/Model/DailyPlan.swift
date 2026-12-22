import Foundation

/// The user's commitment for one day. Plan items are a lightweight ordering on
/// top of tasks; the tasks themselves remain the source of truth.
public struct DailyPlan: Hashable, Codable, Sendable {
    public var day: EpochDay
    public var capacityMinutes: Int
    public var confirmedAt: Date?
    public var reviewedAt: Date?
    public var summary: String
    public var blockers: String

    public init(
        day: EpochDay,
        capacityMinutes: Int,
        confirmedAt: Date? = nil,
        reviewedAt: Date? = nil,
        summary: String = "",
        blockers: String = ""
    ) {
        self.day = day
        self.capacityMinutes = capacityMinutes
        self.confirmedAt = confirmedAt
        self.reviewedAt = reviewedAt
        self.summary = summary
        self.blockers = blockers
    }

    public var isConfirmed: Bool { confirmedAt != nil }
}
