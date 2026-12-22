import Foundation
import Testing
@testable import Domain

@Suite("Per-day working hours")
struct WorkingHoursTests {
    private let calendar = Fixture.calendar()

    @Test("Starting late shifts the whole day; overtime is capped at two hours")
    func shiftAndCap() {
        let usual = WorkingHours(startMinutes: 9 * 60, endMinutes: 18 * 60)
        let late = usual.shifted(toStart: 10 * 60)
        #expect(late.startMinutes == 10 * 60)
        #expect(late.endMinutes == 19 * 60)
        #expect(late.capacityMinutes == 9 * 60)

        let overtime = WorkingHours(startMinutes: 9 * 60, endMinutes: 18 * 60, overtimeMinutes: 300)
        #expect(overtime.overtimeMinutes == WorkingHours.maxOvertimeMinutes)
        #expect(overtime.latestEndMinutes == 20 * 60)
        #expect(overtime.capacityMinutes == 11 * 60)
        #expect(overtime.window == (9 * 60)..<(20 * 60))
    }

    @Test("A plan's own hours override the settings and keep capacity in step")
    func planHours() {
        var settings = AppSettings.default
        settings.workdayStartMinutes = 9 * 60
        settings.workdayEndMinutes = 17 * 60
        var plan = DailyPlan(day: EpochDay(100), capacityMinutes: settings.dailyCapacityMinutes)
        #expect(!plan.hasCustomHours)
        #expect(plan.workingHours(settings: settings) == WorkingHours(settings: settings))

        plan.setWorkingHours(WorkingHours(startMinutes: 10 * 60, endMinutes: 18 * 60, overtimeMinutes: 60), settings: settings)
        #expect(plan.hasCustomHours)
        #expect(plan.capacityMinutes == 9 * 60)
        #expect(plan.workingHours(settings: settings).latestEndMinutes == 19 * 60)

        plan.setWorkingHours(nil, settings: settings)
        #expect(!plan.hasCustomHours)
        #expect(plan.capacityMinutes == 8 * 60)
    }

    @Test("Older plan archives without hours still decode")
    func decodesWithoutHours() throws {
        // An archive written before this change has no hour keys at all.
        var object = try #require(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(DailyPlan(day: EpochDay(100), capacityMinutes: 480))) as? [String: Any]
        )
        for key in ["workdayStartMinutes", "workdayEndMinutes", "overtimeMinutes"] { object[key] = nil }
        let data = try JSONSerialization.data(withJSONObject: object)
        let plan = try JSONDecoder().decode(DailyPlan.self, from: data)
        #expect(plan.workdayStartMinutes == nil)
        #expect(!plan.hasCustomHours)
    }

    @Test("Overtime counts towards what is left of today")
    func remainingWithOvertime() {
        var settings = AppSettings.default
        settings.workdayStartMinutes = 9 * 60
        settings.workdayEndMinutes = 17 * 60
        let planner = WorkloadPlanner(settings: settings, calendar: calendar)
        let now = Fixture.date("2026-03-02 16:30", calendar: calendar)

        #expect(planner.remainingCapacity(openTasksInPlanOrder: [], now: now).remainingMinutes == 30)
        let longer = WorkingHours(startMinutes: 9 * 60, endMinutes: 17 * 60, overtimeMinutes: 90)
        #expect(planner.remainingCapacity(openTasksInPlanOrder: [], now: now, hours: longer).remainingMinutes == 120)
        // A late start: at 09:30 the day has not begun yet.
        let late = WorkingHours(startMinutes: 10 * 60, endMinutes: 18 * 60)
        let early = Fixture.date("2026-03-02 09:30", calendar: calendar)
        #expect(!planner.remainingCapacity(openTasksInPlanOrder: [], now: early, hours: late).hasWorkdayStarted)
    }
}
