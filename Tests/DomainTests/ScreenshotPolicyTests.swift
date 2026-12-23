import Foundation
import Testing
@testable import Domain

@Suite("Screenshot rules")
struct ScreenshotPolicyTests {
    private let calendar = Fixture.calendar()
    // 2026-03-02 is a Monday.
    private func date(_ text: String) -> Date { Fixture.date(text, calendar: calendar) }
    private func day(_ text: String) -> EpochDay { Fixture.day(text, calendar: calendar) }

    private func policy(_ change: (inout ScreenshotPreferences) -> Void = { _ in }) -> ScreenshotPolicy {
        var preferences = ScreenshotPreferences()
        preferences.isEnabled = true
        preferences.email.isEnabled = true
        preferences.email.recipient = "lead@example.com"
        change(&preferences)
        return ScreenshotPolicy(preferences: preferences, calendar: calendar)
    }

    private let hours = WorkingHours(startMinutes: 540, endMinutes: 1020, overtimeMinutes: 60)

    @Test("Everything that records or sends is off by default")
    func defaults() {
        let preferences = AppSettings.default.screenshots
        #expect(!preferences.isEnabled && !preferences.email.isEnabled)
        #expect(preferences.email.reviewsBeforeSending && !preferences.email.attachesScreenshots)
        #expect(preferences.notifies && !preferences.notifiesWithSound)
        #expect(!AppSettings.default.cloudBackup.isEnabled)
    }

    @Test("Missing keys keep their defaults and settings survive a round trip")
    func coding() throws {
        let partial = Data(#"{"isEnabled":true,"intervalMinutes":1,"email":{"recipient":"a@b.co"}}"#.utf8)
        let decoded = try JSONDecoder().decode(ScreenshotPreferences.self, from: partial)
        #expect(decoded.isEnabled && decoded.intervalMinutes == ScreenshotPreferences.minimumInterval)
        #expect(decoded.maxMegabytes == 500 && decoded.retentionDays == 30 && decoded.onlyWorkingHours)
        #expect(decoded.email.recipient == "a@b.co" && !decoded.email.isEnabled && decoded.email.reviewsBeforeSending)
        #expect(try JSONDecoder().decode(AppSettings.self, from: Data("{}".utf8)).screenshots == ScreenshotPreferences())

        var settings = AppSettings.default
        settings.screenshots = decoded
        settings.screenshots.excludedApps = [.init(bundleID: "com.example.bank", name: "Bank")]
        settings.screenshots.pausedUntil = date("2026-03-02 11:00")
        settings.cloudBackup.isEnabled = true
        settings.cloudBackup.parts = [.notes, .settings]
        settings.cloudBackup.months = 3
        settings.cloudBackup.retentionDays = nil
        #expect(try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(settings)) == settings)
    }

    @Test("Only one plain address is a valid recipient", arguments: [
        ("lead@example.com", true), ("", false), ("lead", false), ("a@b.co, c@d.co", false), ("Lead <a@b.co>", false),
    ])
    func recipient(address: String, isValid: Bool) {
        var email = ScreenshotPreferences.Email()
        email.recipient = address
        #expect(email.isRecipientValid == isValid)
    }

    @Test("Active only in the time the user agreed to")
    func active() {
        func isActive(_ time: String, workingDay: Bool = true, _ change: (inout ScreenshotPreferences) -> Void = { _ in }) -> Bool {
            policy(change).isActive(at: date("2026-03-02 \(time)"), hours: hours, isWorkingDay: workingDay)
        }
        #expect(isActive("09:00") && isActive("16:59"))
        #expect(!isActive("08:59") && !isActive("17:00"))
        #expect(isActive("17:30") { $0.includesOvertime = true })
        #expect(!isActive("18:00") { $0.includesOvertime = true })
        #expect(!isActive("10:00", workingDay: false))
        #expect(isActive("22:00", workingDay: false) { $0.onlyWorkingHours = false })
        #expect(!isActive("10:00") { $0.isEnabled = false })
        #expect(!isActive("10:00") { $0.pausedUntil = date("2026-03-02 10:30") })
        #expect(isActive("10:30") { $0.pausedUntil = date("2026-03-02 10:30") })
    }

    @Test("Due after the interval, and after a clock that was set back")
    func due() {
        let now = date("2026-03-02 10:00")
        #expect(policy().isDue(at: now, last: nil))
        #expect(!policy().isDue(at: now, last: now.addingTimeInterval(-599)))
        #expect(policy().isDue(at: now, last: now.addingTimeInterval(-600)))
        #expect(policy().isDue(at: now, last: now.addingTimeInterval(60)))
    }

    @Test("Old captures go first, then the oldest until the rest fits")
    func expired() {
        func capture(_ text: String, megabytes: Int) -> ScreenCapture {
            ScreenCapture(takenAt: date(text), day: day(String(text.prefix(10))), fileName: "x", byteSize: megabytes * 1_000_000)
        }
        let old = capture("2026-01-30 10:00", megabytes: 1)
        let first = capture("2026-02-28 10:00", megabytes: 40)
        let second = capture("2026-03-01 10:00", megabytes: 40)
        let third = capture("2026-03-02 10:00", megabytes: 40)
        let now = date("2026-03-02 12:00")
        #expect(policy().expired([old, first, second, third], now: now) == [old])
        #expect(policy { $0.maxMegabytes = 80 }.expired([old, first, second, third], now: now) == [old, first])
        #expect(policy().expired([], now: now).isEmpty)
    }

    @Test("A daily summary covers the last finished workday once")
    func dailySummary() {
        func period(_ now: String, last: String, _ change: (inout ScreenshotPreferences) -> Void = { _ in }) -> Range<Date>? {
            policy(change).summaryPeriod(
                now: date(now), last: date(last), hours: { _ in hours }, isWorkingDay: { $0 != day("2026-03-01") && $0 != day("2026-02-28") }
            )
        }
        let monday = date("2026-03-02 09:00")..<date("2026-03-02 18:00")
        #expect(period("2026-03-02 17:59", last: "2026-02-27 18:00") == nil)
        #expect(period("2026-03-02 18:00", last: "2026-03-02 08:00") == monday)
        #expect(period("2026-03-03 08:00", last: "2026-03-02 08:00") == monday)
        #expect(period("2026-03-02 19:00", last: "2026-03-02 18:00") == nil)
        #expect(period("2026-03-02 18:00", last: "2026-03-02 08:00") { $0.isEnabled = false } == nil)
        #expect(period("2026-03-02 18:00", last: "2026-03-02 08:00") { $0.email.isEnabled = false } == nil)
        #expect(period("2026-03-02 18:00", last: "2026-03-02 08:00") { $0.email.recipient = "nobody" } == nil)
    }

    @Test("Hourly summaries follow full hours; missed ones become one")
    func hourlySummary() {
        func period(_ now: String, last: String, workingDay: Bool = true) -> Range<Date>? {
            policy { $0.email.schedule = .hourly }.summaryPeriod(
                now: date("2026-03-02 \(now)"), last: date("2026-03-02 \(last)"), hours: { _ in hours }, isWorkingDay: { _ in workingDay }
            )
        }
        #expect(period("10:01", last: "08:00") == date("2026-03-02 09:00")..<date("2026-03-02 10:00"))
        #expect(period("10:59", last: "10:00") == nil)
        #expect(period("13:05", last: "10:00") == date("2026-03-02 10:00")..<date("2026-03-02 13:00"))
        #expect(period("20:00", last: "17:00") == date("2026-03-02 17:00")..<date("2026-03-02 18:00"))
        #expect(period("21:00", last: "18:00") == nil)
        #expect(period("08:30", last: "07:00") == nil)
        #expect(period("10:01", last: "08:00", workingDay: false) == nil)
    }

    @Test("The digest names the work and describes the gaps in words")
    func digest() {
        let task = Fixture.task("Quarterly report", status: .inProgress)
        func session(_ from: String, _ to: String?) -> WorkSession {
            WorkSession(taskID: task.id, startedAt: date("2026-03-02 \(from)"), endedAt: to.map { date("2026-03-02 \($0)") })
        }
        let period = date("2026-03-02 10:00")..<date("2026-03-02 12:00")
        let deleted = ScreenCapture(takenAt: date("2026-03-02 10:10"), day: day("2026-03-02"), deletedAt: date("2026-03-02 11:00"))
        let digest = ProgressDigest(
            period: period, tasks: [task], sessions: [session("09:30", "10:20"), session("11:00", "11:30"), session("11:35", nil)],
            captures: [deleted], now: date("2026-03-02 12:30"), calendar: calendar
        )
        #expect(digest.subject.contains("10:00–12:00"))
        #expect(digest.body.contains("Quarterly report · 1h 15m (10:00–10:20, 11:00–11:30, 11:35–12:00)"))
        // Five minutes between two sessions is not worth mentioning.
        #expect(digest.body.contains("No task running: 10:20–11:00\n"))
        #expect(digest.body.contains("1 taken, 1 deleted by the user"))
    }

    @Test("Without any work the digest says just that")
    func emptyDigest() {
        let digest = ProgressDigest(
            period: date("2026-03-02 10:00")..<date("2026-03-02 11:00"), tasks: [], sessions: [], captures: [],
            now: date("2026-03-02 11:00"), calendar: calendar
        )
        #expect(digest.body.hasPrefix("No task was running in this period."))
        #expect(!digest.body.contains("Screenshots"))
    }
}
