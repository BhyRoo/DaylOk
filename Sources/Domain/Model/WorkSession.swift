import Foundation

public typealias SessionID = Identifier<WorkSession>

/// One continuous stretch of work on a task. A task may have many sessions;
/// actual duration is always the sum of its sessions, never a typed-in number.
public struct WorkSession: Identifiable, Hashable, Codable, Sendable {
    public var id: SessionID
    public var taskID: TaskID
    public var startedAt: Date
    public var endedAt: Date?
    public var note: String?

    public init(
        id: SessionID = SessionID(),
        taskID: TaskID,
        startedAt: Date,
        endedAt: Date? = nil,
        note: String? = nil
    ) {
        self.id = id
        self.taskID = taskID
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.note = note
    }

    public var isRunning: Bool { endedAt == nil }

    /// Elapsed seconds; a running session is measured against `now`.
    public func seconds(now: Date) -> Int {
        let end = endedAt ?? now
        return max(0, Int(end.timeIntervalSince(startedAt)))
    }

    /// Splits the session across calendar days so a session that crosses
    /// midnight is attributed to each day it actually covers.
    public func minutesPerDay(now: Date, calendar: Calendar) -> [EpochDay: Int] {
        let end = endedAt ?? now
        guard end > startedAt else { return [:] }
        var result: [EpochDay: Int] = [:]
        var cursor = startedAt
        while cursor < end {
            let day = calendar.epochDay(for: cursor)
            let nextDayStart = calendar.date(from: day.adding(days: 1))
            let sliceEnd = min(end, nextDayStart)
            let minutes = Int(sliceEnd.timeIntervalSince(cursor) / 60)
            if minutes > 0 { result[day, default: 0] += minutes }
            cursor = sliceEnd
        }
        return result
    }
}
