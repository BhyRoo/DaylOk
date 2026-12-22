import Foundation

/// Priority is a *scheduling and visibility* rule. It never changes a task's
/// status on its own — nothing in the system completes work for the user.
public enum Priority: Int, Codable, CaseIterable, Sendable, Comparable {
    case low = 0
    case medium = 1
    case high = 2
    case critical = 3

    public static func < (lhs: Priority, rhs: Priority) -> Bool { lhs.rawValue < rhs.rawValue }

    public var title: String {
        switch self {
        case .low: "Low"
        case .medium: "Medium"
        case .high: "High"
        case .critical: "Critical"
        }
    }

    public var symbolName: String {
        switch self {
        case .low: "arrow.down"
        case .medium: "minus"
        case .high: "arrow.up"
        case .critical: "exclamationmark.2"
        }
    }

    /// Tasks at or above this level must be explicitly completed or rescheduled —
    /// they are never silently dropped from a plan.
    public var requiresExplicitResolution: Bool { self >= .high }

    /// Low-priority work is the first thing the planner offers to move when a
    /// day is overloaded.
    public var isFlexible: Bool { self == .low }

    /// Relative weight used when ordering the active task list.
    public var schedulingWeight: Int {
        switch self {
        case .low: 1
        case .medium: 10
        case .high: 100
        case .critical: 1_000
        }
    }

    // MARK: - Reminders
    //
    // Priority changes *when* and *how often* the user is nudged; the values
    // live here so every per-priority rule is in one place and a new level
    // cannot be added without deciding them.

    /// Multiplier applied to the user's deadline lead time: critical work is
    /// flagged earlier, low-priority work later.
    public var deadlineLeadMultiplier: Double {
        switch self {
        case .low: 0.5
        case .medium: 1
        case .high: 2
        case .critical: 4
        }
    }

    /// How long before a scheduled start the start reminder fires.
    public var startLeadMinutes: Int {
        switch self {
        case .low, .medium: 0
        case .high: 5
        case .critical: 10
        }
    }

    /// Whether a missed deadline earns a follow-up "overdue" reminder.
    public var remindsWhenOverdue: Bool { self >= .medium }

    /// Whether work planned for a day without a time or deadline still gets
    /// one nudge at the start of the working day.
    public var remindsAtWorkdayStart: Bool { self == .critical }
}
