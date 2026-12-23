import Foundation

/// When a screenshot may be taken, which old ones go, and when the summary
/// for someone else is due.
public struct ScreenshotPolicy: Sendable {
    private let preferences: ScreenshotPreferences
    private let calendar: Calendar

    public init(preferences: ScreenshotPreferences, calendar: Calendar) {
        self.preferences = preferences
        self.calendar = calendar
    }

    /// Whether this moment falls in the time the user agreed to. Whether a
    /// task runs or the screen is locked is the caller's to check.
    public func isActive(at now: Date, hours: WorkingHours, isWorkingDay: Bool) -> Bool {
        guard preferences.isEnabled, !preferences.isPaused(at: now) else { return false }
        guard preferences.onlyWorkingHours else { return true }
        guard isWorkingDay else { return false }
        let day = calendar.epochDay(for: now)
        let end = preferences.includesOvertime ? hours.latestEndMinutes : hours.endMinutes
        return now >= calendar.date(day: day, minutesFromMidnight: hours.startMinutes)
            && now < calendar.date(day: day, minutesFromMidnight: end)
    }

    public func isDue(at now: Date, last: Date?) -> Bool {
        guard let last else { return true }
        // A clock set back must not stop captures for good.
        return last > now || now.timeIntervalSince(last) >= TimeInterval(max(ScreenshotPreferences.minimumInterval, preferences.intervalMinutes) * 60)
    }

    /// Stored captures to remove: past the retention, then oldest first until
    /// the rest fits. `captures` are oldest first.
    public func expired(_ captures: [ScreenCapture], now: Date) -> [ScreenCapture] {
        let firstKept = calendar.epochDay(for: now).adding(days: -preferences.retentionDays)
        var expired = captures.filter { $0.day < firstKept }
        let kept = captures.filter { $0.day >= firstKept }
        var used = kept.reduce(0) { $0 + $1.byteSize }
        for capture in kept where used > preferences.maxMegabytes * 1_000_000 {
            used -= capture.byteSize
            expired.append(capture)
        }
        return expired
    }

    /// The period the next summary covers, if one is due. Several missed hours
    /// become one summary; a missed day is caught up once.
    public func summaryPeriod(now: Date, last: Date, hours: (EpochDay) -> WorkingHours, isWorkingDay: (EpochDay) -> Bool) -> Range<Date>? {
        guard preferences.isEnabled, preferences.email.isEnabled, preferences.email.isRecipientValid else { return nil }
        let today = calendar.epochDay(for: now)
        func moment(_ day: EpochDay, _ minutes: Int) -> Date { calendar.date(day: day, minutesFromMidnight: minutes) }
        switch preferences.email.schedule {
        case .daily:
            for back in 0...3 {
                let day = today.adding(days: -back)
                guard isWorkingDay(day) else { continue }
                let end = moment(day, hours(day).latestEndMinutes)
                guard end <= now else { continue }
                return end > last ? moment(day, hours(day).startMinutes)..<end : nil
            }
            return nil
        case .hourly:
            guard isWorkingDay(today) else { return nil }
            let hours = hours(today)
            let minutes = min(calendar.minutesFromMidnight(now) / 60 * 60, hours.latestEndMinutes)
            let from = max(moment(today, hours.startMinutes), last), to = moment(today, minutes)
            return from < to && to <= now && to > last ? from..<to : nil
        }
    }
}

/// The text of a progress summary: what was worked on, and when no task ran.
/// Time without a task is only ever described in words, never pictured.
public struct ProgressDigest: Hashable, Sendable {
    public var subject: String
    public var body: String

    public init(
        period: Range<Date>, tasks: [WorkTask], sessions: [WorkSession], captures: [ScreenCapture],
        now: Date, calendar: Calendar, minimumGapMinutes: Int = 10
    ) {
        let time = Date.FormatStyle(locale: Locale(identifier: "en_GB"), calendar: calendar, timeZone: calendar.timeZone)
            .hour(.twoDigits(amPM: .omitted)).minute(.twoDigits)
        let date = Date.FormatStyle(date: .abbreviated, time: .omitted, locale: Locale(identifier: "en_GB"), calendar: calendar, timeZone: calendar.timeZone)
        func span(_ range: Range<Date>) -> String { "\(range.lowerBound.formatted(time))–\(range.upperBound.formatted(time))" }

        let worked = sessions.compactMap { session -> (task: TaskID, range: Range<Date>)? in
            let from = max(session.startedAt, period.lowerBound), to = min(session.endedAt ?? now, period.upperBound)
            return from < to ? (session.taskID, from..<to) : nil
        }
        .sorted { $0.range.lowerBound < $1.range.lowerBound }

        subject = "Progress \(period.lowerBound.formatted(date)), \(span(period))"
        var lines: [String] = []
        if worked.isEmpty {
            lines.append("No task was running in this period.")
        } else {
            lines.append("Worked on:")
            let byID = Dictionary(tasks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            var seen: [TaskID] = []
            for entry in worked where !seen.contains(entry.task) { seen.append(entry.task) }
            for id in seen {
                let ranges = worked.filter { $0.task == id }.map(\.range)
                let minutes = Int(ranges.reduce(0) { $0 + $1.upperBound.timeIntervalSince($1.lowerBound) } / 60)
                let status = byID[id].map { $0.status == .completed ? "completed" : "\($0.completionPercent)%" } ?? ""
                lines.append("- \(byID[id]?.title ?? "Deleted task") · \(WorkloadPlanner.format(minutes)) (\(ranges.map(span).joined(separator: ", "))) · \(status)")
            }
            var gaps: [Range<Date>] = []
            var cursor = period.lowerBound
            for range in worked.map(\.range) + [period.upperBound..<period.upperBound] {
                if range.lowerBound.timeIntervalSince(cursor) >= Double(minimumGapMinutes * 60) { gaps.append(cursor..<range.lowerBound) }
                cursor = max(cursor, range.upperBound)
            }
            if !gaps.isEmpty { lines += ["", "No task running: " + gaps.map(span).joined(separator: ", ")] }
        }
        if !captures.isEmpty {
            let deleted = captures.count { $0.deletedAt != nil }
            lines += ["", "Screenshots: \(captures.count) taken" + (deleted > 0 ? ", \(deleted) deleted by the user" : "")]
        }
        lines += ["", "Sent by Kynora."]
        body = lines.joined(separator: "\n")
    }
}
