import Foundation

/// How full a day is: open tasks and meetings against its working hours.
public struct DayLoad: Hashable, Sendable {
    public enum Level: Hashable, Sendable { case free, light, full, overloaded }

    public var plannedMinutes: Int
    public var capacityMinutes: Int

    /// A meeting that was added as a task counts once.
    public init(agenda: DayAgenda, hours: WorkingHours, isWorkingDay: Bool, defaultEstimate: Int) {
        let tasks = agenda.tasks.filter(\.status.isOpen)
        let linked = Set(agenda.tasks.compactMap(\.calendarEventID))
        let meetings = agenda.events.filter { $0.blocksTime && !linked.contains($0.id) }
        plannedMinutes = tasks.reduce(0) { $0 + $1.plannedMinutes(default: defaultEstimate) }
            + meetings.reduce(0) { $0 + $1.durationMinutes }
        capacityMinutes = isWorkingDay ? hours.capacityMinutes : 0
    }

    public var level: Level {
        if plannedMinutes == 0 { return .free }
        if plannedMinutes > capacityMinutes { return .overloaded }
        return Double(plannedMinutes) >= Double(capacityMinutes) * 0.8 ? .full : .light
    }
}

/// What a kind of work really takes, from finished tasks like it.
public struct ActualEstimate: Hashable, Sendable {
    public var minutes: Int
    public var sampleCount: Int

    /// `actual` holds logged minutes per finished task. `nil` when fewer than
    /// two similar tasks have any time logged.
    public init?(similar: [WorkTask], actual: [TaskID: Int]) {
        let samples = similar.filter { $0.status == .completed }.compactMap { actual[$0.id] }.filter { $0 > 0 }.sorted()
        guard samples.count >= 2 else { return nil }
        let middle = samples.count / 2
        let median = samples.count.isMultiple(of: 2) ? (samples[middle - 1] + samples[middle]) / 2 : samples[middle]
        // To the nearest five minutes: more precision would be false.
        minutes = max(5, Int((Double(median) / 5).rounded()) * 5)
        sampleCount = samples.count
    }

    /// Whether `estimate` is far enough off to be worth a word.
    public func differs(from estimate: Int) -> Bool {
        abs(estimate - minutes) >= 10 && Double(abs(estimate - minutes)) >= Double(minutes) * 0.3
    }
}

/// Patterns in the user's own records.
public struct WorkInsights: Hashable, Sendable {
    public struct CategoryOverrun: Hashable, Sendable, Identifiable {
        public var id: String { name }
        public var name: String
        /// Logged time divided by estimated time.
        public var ratio: Double
        public var taskCount: Int
    }

    public struct DelayReason: Hashable, Sendable, Identifiable {
        public var id: String { reason }
        public var reason: String
        public var count: Int
    }

    /// Minutes worked in each hour of the day, 0–23.
    public var minutesByHour: [Int]
    public var overruns: [CategoryOverrun]
    public var delayReasons: [DelayReason]

    public init(minutesByHour: [Int], overruns: [CategoryOverrun], delayReasons: [DelayReason]) {
        self.minutesByHour = minutesByHour
        self.overruns = overruns
        self.delayReasons = delayReasons
    }

    public var isEmpty: Bool { minutesByHour.allSatisfy { $0 == 0 } && overruns.isEmpty && delayReasons.isEmpty }

    /// The two hours in a row with the most work, once there is enough to go by.
    public var bestHour: Int? {
        guard minutesByHour.reduce(0, +) >= 300 else { return nil }
        return (0..<23).max { minutesByHour[$0] + minutesByHour[$0 + 1] < minutesByHour[$1] + minutesByHour[$1 + 1] }
    }

    public static func build(
        tasks: [WorkTask], sessions: [WorkSession], categories: [CategoryID: TaskCategory], now: Date, calendar: Calendar
    ) -> WorkInsights {
        var byHour = Array(repeating: 0.0, count: 24)
        for session in sessions {
            var cursor = session.startedAt
            let end = min(session.endedAt ?? now, now)
            while cursor < end {
                let hour = calendar.dateInterval(of: .hour, for: cursor)
                let next = min(end, max(hour?.end ?? end, cursor.addingTimeInterval(1)))
                byHour[calendar.component(.hour, from: cursor)] += next.timeIntervalSince(cursor) / 60
                cursor = next
            }
        }

        let actual = sessions.reduce(into: [TaskID: Int]()) { $0[$1.taskID, default: 0] += $1.seconds(now: now) / 60 }
        let measured = tasks.filter { $0.status == .completed && ($0.estimatedMinutes ?? 0) > 0 && (actual[$0.id] ?? 0) > 0 }
        let overruns = Dictionary(grouping: measured) { $0.displayCategoryName(in: categories) }
            .compactMap { name, group -> CategoryOverrun? in
                guard group.count >= 3 else { return nil }
                let estimated = group.reduce(0) { $0 + ($1.estimatedMinutes ?? 0) }
                let logged = group.reduce(0) { $0 + (actual[$1.id] ?? 0) }
                let ratio = Double(logged) / Double(estimated)
                return ratio >= 1.15 ? CategoryOverrun(name: name, ratio: ratio, taskCount: group.count) : nil
            }
            .sorted { ($0.ratio, $1.name) > ($1.ratio, $0.name) }

        let reasons = Dictionary(grouping: tasks.compactMap { task -> String? in
            let reason = task.delayReason?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return reason.isEmpty ? nil : reason
        }, by: { $0.lowercased() })
        return WorkInsights(
            minutesByHour: byHour.map { Int($0.rounded()) },
            overruns: Array(overruns.prefix(5)),
            delayReasons: reasons.values.map { DelayReason(reason: $0[0], count: $0.count) }
                .sorted { ($0.count, $1.reason) > ($1.count, $0.reason) }.prefix(5).map(\.self)
        )
    }
}

/// Last week in numbers, and what next week starts with.
public struct WeeklyReview: Sendable {
    public var lastWeek: ClosedRange<EpochDay>
    public var nextWeek: ClosedRange<EpochDay>
    public var statistics: RangeStatistics
    public var completedPoints: Int
    public var pointsPerDay: Double
    /// Open tasks carried over at least twice, worst first.
    public var oftenDelayed: [WorkTask]
    /// Open work left on days that have passed.
    public var leftovers: [WorkTask]
    public var insights: WorkInsights

    public init(
        lastWeek: ClosedRange<EpochDay>, nextWeek: ClosedRange<EpochDay>, statistics: RangeStatistics,
        completedPoints: Int, pointsPerDay: Double, oftenDelayed: [WorkTask], leftovers: [WorkTask], insights: WorkInsights
    ) {
        self.lastWeek = lastWeek
        self.nextWeek = nextWeek
        self.statistics = statistics
        self.completedPoints = completedPoints
        self.pointsPerDay = pointsPerDay
        self.oftenDelayed = oftenDelayed
        self.leftovers = leftovers
        self.insights = insights
    }
}
