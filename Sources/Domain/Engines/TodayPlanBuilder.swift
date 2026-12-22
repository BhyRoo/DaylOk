import Foundation

/// The review buckets the Today Planning sheet walks the user through.
public struct TodayPlanProposal: Sendable {
    public let day: EpochDay
    public let carriedOver: [WorkTask]
    public let dueToday: [WorkTask]
    public let highPriority: [WorkTask]
    public let recurringDue: [WorkTask]
    public let upcomingDeadlines: [WorkTask]
    /// Everything else waiting in the Backlog, so planning never needs a
    /// detour to another screen.
    public let fromBacklog: [WorkTask]
    public let alreadyPlanned: [WorkTask]
    public let recommendations: [RecurrenceRecommendation]

    public init(
        day: EpochDay,
        carriedOver: [WorkTask],
        dueToday: [WorkTask],
        highPriority: [WorkTask],
        recurringDue: [WorkTask],
        upcomingDeadlines: [WorkTask],
        fromBacklog: [WorkTask] = [],
        alreadyPlanned: [WorkTask],
        recommendations: [RecurrenceRecommendation]
    ) {
        self.day = day
        self.carriedOver = carriedOver
        self.dueToday = dueToday
        self.highPriority = highPriority
        self.recurringDue = recurringDue
        self.upcomingDeadlines = upcomingDeadlines
        self.fromBacklog = fromBacklog
        self.alreadyPlanned = alreadyPlanned
        self.recommendations = recommendations
    }

    public var suggestionCount: Int {
        carriedOver.count + dueToday.count + highPriority.count
            + recurringDue.count + upcomingDeadlines.count + fromBacklog.count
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
        claimed.formUnion(upcoming.map(\.id))

        // 6. The rest of the Backlog: undated work nobody has scheduled yet.
        let fromBacklog = scheduler.activeOrder(
            openTasks.filter { task in
                !claimed.contains(task.id) && task.plannedDay == nil
            }
        )

        return TodayPlanProposal(
            day: day,
            carriedOver: carriedOver,
            dueToday: dueToday,
            highPriority: highPriority,
            recurringDue: recurringDue,
            upcomingDeadlines: upcoming,
            fromBacklog: fromBacklog,
            alreadyPlanned: scheduler.activeOrder(plannedManually),
            recommendations: recommendations
        )
    }
}
