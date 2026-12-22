import Foundation

/// The six review buckets the Today Planning screen walks the user through.
public struct TodayPlanProposal: Sendable {
    public let day: EpochDay
    public let carriedOver: [WorkTask]
    public let dueToday: [WorkTask]
    public let highPriority: [WorkTask]
    public let recurringDue: [WorkTask]
    public let upcomingDeadlines: [WorkTask]
    public let alreadyPlanned: [WorkTask]
    public let recommendations: [RecurrenceRecommendation]

    public init(
        day: EpochDay,
        carriedOver: [WorkTask],
        dueToday: [WorkTask],
        highPriority: [WorkTask],
        recurringDue: [WorkTask],
        upcomingDeadlines: [WorkTask],
        alreadyPlanned: [WorkTask],
        recommendations: [RecurrenceRecommendation]
    ) {
        self.day = day
        self.carriedOver = carriedOver
        self.dueToday = dueToday
        self.highPriority = highPriority
        self.recurringDue = recurringDue
        self.upcomingDeadlines = upcomingDeadlines
        self.alreadyPlanned = alreadyPlanned
        self.recommendations = recommendations
    }

    public var suggestionCount: Int {
        carriedOver.count + dueToday.count + highPriority.count
            + recurringDue.count + upcomingDeadlines.count
    }
}

/// Builds today's proposal from open work. Pure: the caller supplies the
/// candidates, this decides which bucket each one belongs in and in what order.
public struct TodayPlanBuilder: Sendable {
    private let settings: AppSettings
    private let calendar: Calendar

    public init(settings: AppSettings, calendar: Calendar) {
        self.settings = settings
        self.calendar = calendar
    }

    public func build(
        day: EpochDay,
        openTasks: [WorkTask],
        recommendations: [RecurrenceRecommendation],
        upcomingHorizonDays: Int = 7,
        now: Date
    ) -> TodayPlanProposal {
        let scheduler = TaskScheduler(
            timeSource: FixedTimeSource(now: now, calendar: calendar),
            settings: settings
        )

        // Occurrences generated from a recurring template are reviewed in their
        // own bucket even though they are already dated for this day — the user
        // still decides whether today's copy belongs in today's plan.
        let planned = openTasks.filter { $0.plannedDay == day }
        let plannedRecurring = planned.filter { $0.templateID != nil }
        let plannedManually = planned.filter { $0.templateID == nil }
        let plannedIDs = Set(plannedManually.map(\.id))

        // 1. Yesterday and earlier, still open — never silently dropped.
        let carriedOver = scheduler.activeOrder(
            openTasks.filter { task in
                !plannedIDs.contains(task.id) && task.isCarryOverCandidate(at: now, calendar: calendar)
            }
        )
        var claimed = Set(carriedOver.map(\.id)).union(plannedIDs)

        // 2. Deadline falls on this day.
        let dueToday = scheduler.activeOrder(
            openTasks.filter { task in
                guard !claimed.contains(task.id), let dueAt = task.dueAt else { return false }
                return calendar.epochDay(for: dueAt) == day
            }
        )
        claimed.formUnion(dueToday.map(\.id))

        // 3. Unplanned high and critical work. Only tasks with no day at all:
        // work the user already put on a later day stays there, and today's
        // recurring copies are reviewed in their own bucket below.
        let highPriority = scheduler.activeOrder(
            openTasks.filter { task in
                !claimed.contains(task.id) && task.plannedDay == nil && task.priority >= .high
            }
        )
        claimed.formUnion(highPriority.map(\.id))

        // 4. Recurring occurrences generated for this day.
        let recurringDue = plannedRecurring
            .filter { !claimed.contains($0.id) }
            .sorted { ($0.scheduledStartMinutes ?? 0) < ($1.scheduledStartMinutes ?? 0) }
        claimed.formUnion(recurringDue.map(\.id))

        // 5. Deadlines inside the horizon.
        let horizonEnd = day.adding(days: upcomingHorizonDays)
        let upcoming = openTasks
            .filter { task in
                guard !claimed.contains(task.id), let dueAt = task.dueAt else { return false }
                let dueDay = calendar.epochDay(for: dueAt)
                return dueDay > day && dueDay <= horizonEnd
            }
            .sorted { ($0.dueAt ?? .distantFuture) < ($1.dueAt ?? .distantFuture) }

        return TodayPlanProposal(
            day: day,
            carriedOver: carriedOver,
            dueToday: dueToday,
            highPriority: highPriority,
            recurringDue: recurringDue,
            upcomingDeadlines: upcoming,
            alreadyPlanned: scheduler.activeOrder(plannedManually),
            recommendations: recommendations
        )
    }
}
