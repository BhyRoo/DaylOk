import Foundation

/// When an automatic backup is due, and which old ones may go.
public struct BackupSchedule: Sendable {
    /// An existing automatic backup, as far as the rules care.
    public struct Copy: Hashable, Sendable {
        public var id: String
        public var createdAt: Date
        public var bytes: Int

        public init(id: String, createdAt: Date, bytes: Int) {
            self.id = id
            self.createdAt = createdAt
            self.bytes = bytes
        }
    }

    private let preferences: BackupPreferences
    private let timeMinutes: Int
    private let calendar: Calendar

    public init(settings: AppSettings, calendar: Calendar) {
        self.preferences = settings.backup
        self.timeMinutes = settings.backup.timeMinutes ?? settings.workdayEndMinutes
        self.calendar = calendar
    }

    /// The latest moment, at or before `now`, a backup was meant to happen.
    /// A Mac that was off then finds itself past the slot and catches up.
    private func latestSlot(now: Date) -> Date {
        let today = calendar.epochDay(for: now)
        let slot = calendar.date(day: today, minutesFromMidnight: timeMinutes)
        return slot <= now ? slot : calendar.date(day: today.adding(days: -1), minutesFromMidnight: timeMinutes)
    }

    public func isDue(now: Date, lastBackup: Date?) -> Bool {
        guard preferences.isEnabled, preferences.frequency != .manual else { return false }
        guard let lastBackup else { return true }
        let slot = latestSlot(now: now)
        guard lastBackup < slot else { return false }
        return preferences.frequency == .daily || calendar.dayDistance(from: lastBackup, to: slot) >= 7
    }

    /// Automatic copies to remove: too old, or beyond the space limit (oldest
    /// first). The newest copy always stays.
    public func expired(_ copies: [Copy], now: Date) -> [Copy] {
        let newestFirst = copies.sorted { $0.createdAt > $1.createdAt }
        guard let newest = newestFirst.first else { return [] }
        let today = calendar.epochDay(for: now)
        let limit = preferences.maxMegabytes.map { $0 * 1_000_000 }

        var used = newest.bytes
        var expired: [Copy] = []
        for copy in newestFirst.dropFirst() {
            let age = today.value - calendar.epochDay(for: copy.createdAt).value
            let isTooOld = preferences.retentionDays.map { age > $0 } ?? false
            // Once one copy does not fit, everything older goes too.
            let isTooMuch = limit.map { used + copy.bytes > $0 } ?? false
            if isTooOld || isTooMuch { expired.append(copy) }
            used += copy.bytes
        }
        return expired
    }
}
