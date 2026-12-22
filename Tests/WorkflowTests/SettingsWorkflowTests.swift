import Foundation
import Testing
@testable import Domain
@testable import Services

@Suite("Settings")
struct SettingsWorkflowTests {
    @Test("Settings saved by an older version keep every value the user set")
    func olderSettingsKeepTheirValues() throws {
        // Written before `showsMenuBarExtra`, `keepsRunningWhenWindowClosed`
        // and `maxRunningTasks` existed.
        let json = #"{"workdayStartMinutes":420,"workdayEndMinutes":960,"defaultEstimateMinutes":45,"notificationsEnabled":false}"#
        let settings = try JSONDecoder().decode(AppSettings.self, from: Data(json.utf8))

        #expect(settings.workdayStartMinutes == 420)
        #expect(settings.workdayEndMinutes == 960)
        #expect(settings.defaultEstimateMinutes == 45)
        #expect(settings.notificationsEnabled == false)
        // Preferences the old version never saved take their defaults.
        #expect(settings.showsMenuBarExtra == AppSettings.default.showsMenuBarExtra)
        #expect(settings.maxRunningTasks == AppSettings.default.maxRunningTasks)
    }

    @Test("Settings survive an encode/decode round trip unchanged")
    func roundTrip() throws {
        var settings = AppSettings.default
        settings.maxRunningTasks = 4
        settings.workingWeekdays = [.monday, .wednesday]
        let decoded = try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(settings))
        #expect(decoded == settings)
    }

    @Test("Changing the running-task limit applies to the next start")
    func runningLimitFollowsSettings() async throws {
        let environment = try await AppEnvironment.inMemory()
        var settings = environment.settings
        settings.maxRunningTasks = 1
        try await environment.updateSettings(settings)
        #expect(environment.tasks.maxRunningTasks == 1)

        let first = try await environment.tasks.quickCapture("One")
        let second = try await environment.tasks.quickCapture("Two")
        _ = try await environment.tasks.start(first.id)
        await #expect(throws: RunningLimitReached.self) {
            try await environment.tasks.start(second.id)
        }

        settings.maxRunningTasks = 2
        try await environment.updateSettings(settings)
        _ = try await environment.tasks.start(second.id)
        #expect(try await environment.tasks.runningTasks().count == 2)
    }

    @Test("An out-of-range limit is clamped")
    func limitIsClamped() async throws {
        let environment = try await AppEnvironment.inMemory()
        var settings = environment.settings
        settings.maxRunningTasks = 99
        try await environment.updateSettings(settings)
        #expect(environment.tasks.maxRunningTasks == AppSettings.runningTaskLimitRange.upperBound)
    }
}
