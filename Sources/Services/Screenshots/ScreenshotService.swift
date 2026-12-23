import CoreGraphics
import Foundation
import os
import Domain

/// Periodic screenshots of work in progress: only while the user has them on,
/// a task is running, and the time is one they agreed to.
public actor ScreenshotService {
    public enum State: Hashable, Sendable {
        case off
        case needsPermission
        case paused(until: Date)
        /// On, but this is not a time to record.
        case waiting
        case recording
    }

    public struct Sample: Sendable {
        public var file: URL
        public var bytes: Int
    }

    private static let logger = Logger(subsystem: "com.kynora.app", category: "screenshots")

    private let store: any ScreenCaptureRepository
    private let tasks: any TaskRepository
    private let sessions: any WorkSessionRepository
    private let plans: any DailyPlanRepository
    private let writer: any PersistenceWriting
    private let grabber: any ScreenGrabbing
    private let mail: any MailSending
    private let reminders: ReminderScheduler
    private let timeSource: any TimeSource
    private let settings: any SettingsProviding
    nonisolated public let folder: URL

    private var lastAttempt: Date?
    private var fingerprints: [[UInt8]] = []
    private var isWorking = false
    private var mailFailure: (message: String, at: Date)?

    init(
        store: any ScreenCaptureRepository, tasks: any TaskRepository, sessions: any WorkSessionRepository,
        plans: any DailyPlanRepository, writer: any PersistenceWriting, grabber: any ScreenGrabbing, mail: any MailSending,
        reminders: ReminderScheduler, timeSource: any TimeSource, settings: any SettingsProviding, folder: URL
    ) {
        self.store = store
        self.tasks = tasks
        self.sessions = sessions
        self.plans = plans
        self.writer = writer
        self.grabber = grabber
        self.mail = mail
        self.reminders = reminders
        self.timeSource = timeSource
        self.settings = settings
        self.folder = folder
    }

    private var preferences: ScreenshotPreferences { settings.current.screenshots }
    private var policy: ScreenshotPolicy { ScreenshotPolicy(preferences: preferences, calendar: timeSource.calendar) }

    // MARK: - Taking

    nonisolated public func requestPermission() -> Bool { grabber.requestPermission() }

    public func state() async -> State {
        let now = timeSource.now, preferences = preferences
        guard preferences.isEnabled else { return .off }
        if let until = preferences.pausedUntil, until > now { return .paused(until: until) }
        guard grabber.hasPermission() else { return .needsPermission }
        guard await isActive(at: now), let running = try? await sessions.runningSessions(), !running.isEmpty else { return .waiting }
        return .recording
    }

    private func isActive(at now: Date) async -> Bool {
        let day = await day(timeSource.epochDay(now))
        return policy.isActive(at: now, hours: day.hours, isWorkingDay: day.isWorkingDay)
    }

    private func day(_ day: EpochDay) async -> (hours: WorkingHours, isWorkingDay: Bool) {
        let plan = try? await plans.plan(day: day)
        let current = settings.current
        return (
            plan?.workingHours(settings: current) ?? WorkingHours(settings: current),
            current.isWorkingDay(day, calendar: timeSource.calendar) || plan?.isConfirmed == true
        )
    }

    /// Called every half minute. Returns whether a capture was recorded.
    @discardableResult
    public func runIfDue(isOnBreak: Bool = false) async -> Bool {
        guard !isWorking, !isOnBreak, preferences.isEnabled else { return false }
        isWorking = true
        defer { isWorking = false }
        let now = timeSource.now
        do {
            if lastAttempt == nil {
                let today = timeSource.today
                lastAttempt = try await store.captures(in: today.value...today.value).last?.takenAt
            }
            guard policy.isDue(at: now, last: lastAttempt), await isActive(at: now), grabber.hasPermission(), !grabber.isScreenHidden(),
                  let running = try await sessions.runningSessions().last, let task = try await tasks.task(id: running.taskID)
            else { return false }
            lastAttempt = now

            let images = try await grabber.grab(preferences.area, excluding: Set(preferences.excludedApps.map(\.bundleID)))
            // The user may have paused, stopped or locked while macOS worked.
            guard !images.isEmpty, await isActive(at: timeSource.now), !grabber.isScreenHidden(),
                  try await sessions.runningSessions().contains(where: { $0.taskID == task.id })
            else { return false }
            try await record(images, for: task, at: now)
            return true
        } catch {
            Self.logger.error("Screenshot failed: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    private func record(_ images: [CGImage], for task: WorkTask, at now: Date) async throws {
        let day = timeSource.epochDay(now)
        var captures: [ScreenCapture] = []
        var prints: [[UInt8]] = []
        for (index, image) in images.enumerated() {
            let fingerprint = ImageShrinker.fingerprint(image)
            prints.append(fingerprint)
            var capture = ScreenCapture(takenAt: now, day: day, taskID: task.id)
            if fingerprints.indices.contains(index), ImageShrinker.isUnchanged(fingerprints[index], fingerprint) {
                capture.isUnchanged = true
            } else {
                guard let data = ImageShrinker.heic(image, maxPixels: preferences.quality.maxPixels) else {
                    throw DomainError.persistence("The screenshot could not be compressed.")
                }
                let name = "\(day.value)/\(capture.id.rawValue).heic"
                let url = folder.appendingPathComponent(name)
                try FileManager.default.createDirectory(
                    at: url.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
                )
                try data.write(to: url, options: .atomic)
                capture.fileName = name
                capture.byteSize = data.count
            }
            captures.append(capture)
        }
        fingerprints = prints
        do {
            try await save(captures)
        } catch {
            for name in captures.compactMap(\.fileName) { try? FileManager.default.removeItem(at: folder.appendingPathComponent(name)) }
            throw error
        }
        if preferences.notifies {
            await reminders.notifyScreenshot(
                taskTitle: task.title, isUnchanged: captures.allSatisfy(\.isUnchanged), withSound: preferences.notifiesWithSound
            )
        }
        try await removeExpired()
    }

    /// What a screenshot looks like with the current settings. Not recorded.
    public func takeSample() async throws -> Sample {
        guard grabber.hasPermission() else {
            throw DomainError.invalidInput("Allow Kynora to record the screen in System Settings → Privacy & Security first.")
        }
        guard let image = try await grabber.grab(preferences.area, excluding: Set(preferences.excludedApps.map(\.bundleID))).first,
              let data = ImageShrinker.heic(image, maxPixels: preferences.quality.maxPixels)
        else { throw DomainError.persistence("There was nothing to capture.") }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("Kynora sample.heic")
        try data.write(to: file, options: .atomic)
        return Sample(file: file, bytes: data.count)
    }

    // MARK: - Looking and deleting

    public func captures(in range: ClosedRange<Int>) async throws -> [ScreenCapture] { try await store.captures(in: range) }

    public func captures(for taskID: TaskID) async throws -> [ScreenCapture] { try await store.captures(taskID: taskID) }

    nonisolated public func file(for capture: ScreenCapture) -> URL? { capture.fileName.map(folder.appendingPathComponent) }

    /// A small JPEG for lists.
    nonisolated public func thumbnail(for capture: ScreenCapture) async -> Data? {
        guard let file = file(for: capture) else { return nil }
        return await Task.detached { ImageShrinker.thumbnail(of: file)?.data }.value
    }

    public func usage() async throws -> (count: Int, bytes: Int) {
        let stored = try await store.stored()
        return (stored.count, stored.reduce(0) { $0 + $1.byteSize })
    }

    /// Deletes images by hand; the record stays, so a report can say so.
    public func delete(_ captures: [ScreenCapture]) async throws { try await remove(captures, deletedAt: timeSource.now) }

    public func deleteAll() async throws { try await delete(try await store.stored()) }

    func removeExpired() async throws {
        let expired = policy.expired(try await store.stored(), now: timeSource.now)
        if !expired.isEmpty { try await remove(expired, deletedAt: nil) }
    }

    /// The next image is stored even when the screen looks the same.
    func forgetLast() {
        fingerprints = []
        lastAttempt = nil
    }

    private func remove(_ captures: [ScreenCapture], deletedAt: Date?) async throws {
        // "Unchanged" must never point at an image that is gone.
        fingerprints = []
        let fileManager = FileManager.default
        for url in captures.compactMap(file) where fileManager.fileExists(atPath: url.path) { try fileManager.removeItem(at: url) }
        try await save(captures.filter { $0.fileName != nil }.map { capture in
            var copy = capture
            copy.fileName = nil
            copy.byteSize = 0
            copy.deletedAt = deletedAt
            return copy
        })
    }

    private func save(_ captures: [ScreenCapture]) async throws {
        guard !captures.isEmpty else { return }
        var changes = ChangeSet()
        changes.captures = captures
        try await writer.commit(changes)
    }

    // MARK: - Summary by email

    private struct MailState: Codable { var lastSummary: Date }

    private var stateFile: URL { folder.appendingPathComponent("summary-state.json") }

    /// Sends the summary that is due, if any.
    @discardableResult
    public func sendSummaryIfDue() async -> Bool {
        let preferences = preferences
        guard preferences.isEnabled, preferences.email.isEnabled else {
            // Turned on again later, it starts from then.
            try? FileManager.default.removeItem(at: stateFile)
            return false
        }
        let now = timeSource.now
        guard let state = (try? Data(contentsOf: stateFile)).flatMap({ try? JSONDecoder().decode(MailState.self, from: $0) }) else {
            try? remember(now)
            return false
        }
        if let mailFailure, now.timeIntervalSince(mailFailure.at) < 3600 { return false }
        let today = timeSource.today
        var days: [EpochDay: (hours: WorkingHours, isWorkingDay: Bool)] = [:]
        for back in 0...3 { days[today.adding(days: -back)] = await day(today.adding(days: -back)) }
        guard let period = policy.summaryPeriod(
            now: now, last: state.lastSummary,
            hours: { days[$0]?.hours ?? WorkingHours(settings: settings.current) }, isWorkingDay: { days[$0]?.isWorkingDay ?? false }
        ) else { return false }
        do {
            try await sendSummary(for: period)
            // After sending, so a failure is tried again.
            try remember(period.upperBound)
            mailFailure = nil
            return true
        } catch {
            Self.logger.error("Summary failed: \(error.localizedDescription, privacy: .public)")
            if mailFailure == nil {
                await reminders.notifyFailure(id: "summary", title: "Progress summary not sent", message: error.localizedDescription)
            }
            mailFailure = (error.localizedDescription, now)
            return false
        }
    }

    private func remember(_ date: Date) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(MailState(lastSummary: date)).write(to: stateFile, options: .atomic)
    }

    private func sendSummary(for period: Range<Date>) async throws {
        let email = preferences.email
        let worked = try await sessions.sessions(in: period.lowerBound...period.upperBound)
        let days = timeSource.epochDay(period.lowerBound).value...timeSource.epochDay(period.upperBound).value
        let captures = try await store.captures(in: days).filter { period.contains($0.takenAt) }
        let digest = ProgressDigest(
            period: period, tasks: try await tasks.tasks(ids: Array(Set(worked.map(\.taskID)))), sessions: worked,
            captures: captures, now: timeSource.now, calendar: timeSource.calendar
        )
        let pictured = email.attachesScreenshots ? captures.filter { $0.fileName != nil } : []
        let attachments = try thumbnails(for: pictured)
        try await mail.deliver(
            MailMessage(recipient: email.recipient, sender: email.sender, subject: digest.subject, body: digest.body, attachments: attachments),
            forReview: email.reviewsBeforeSending
        )
        try await save(pictured.map { capture in
            var copy = capture
            copy.sentAt = timeSource.now
            return copy
        })
    }

    public func sendTestMail() async throws {
        let email = preferences.email
        guard email.isRecipientValid else { throw DomainError.invalidInput("Enter one valid email address first.") }
        try await mail.deliver(MailMessage(
            recipient: email.recipient, sender: email.sender, subject: "Kynora test",
            body: "Progress summaries from Kynora will arrive like this one.", attachments: []
        ), forReview: email.reviewsBeforeSending)
    }

    /// Small copies for Mail. Mail reads them after this returns, so they stay
    /// until the next summary replaces them.
    private func thumbnails(for captures: [ScreenCapture]) throws -> [URL] {
        let directory = folder.appendingPathComponent("Mail", isDirectory: true)
        try? FileManager.default.removeItem(at: directory)
        guard !captures.isEmpty else { return [] }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeSource.calendar.timeZone
        formatter.dateFormat = "yyyy-MM-dd HH.mm"
        return try captures.enumerated().compactMap { index, capture in
            guard let file = file(for: capture), let small = ImageShrinker.thumbnail(of: file, maxPixels: 1000) else { return nil }
            let url = directory.appendingPathComponent("\(formatter.string(from: capture.takenAt)) (\(index + 1)).jpg")
            try small.data.write(to: url)
            return url
        }
    }

    // MARK: - Reports

    /// Captures with small images, for the Excel report.
    func reportCaptures(in range: ClosedRange<Int>) async throws -> [ReportCapture] {
        guard preferences.includesInReports else { return [] }
        let captures = try await store.captures(in: range)
        let titles = Dictionary(
            try await tasks.tasks(ids: Array(Set(captures.compactMap(\.taskID)))).map { ($0.id, $0.title) }, uniquingKeysWith: { first, _ in first }
        )
        return captures.map { capture in
            let small = file(for: capture).flatMap { ImageShrinker.thumbnail(of: $0) }
            return ReportCapture(
                takenAt: capture.takenAt, taskTitle: capture.taskID.flatMap { titles[$0] } ?? "",
                state: capture.stateText, jpeg: small?.data, width: small?.width ?? 0, height: small?.height ?? 0
            )
        }
    }
}

extension ScreenCapture {
    /// Why there is no image, or empty when there is one.
    public var stateText: String {
        if isUnchanged { return "Unchanged since the one before" }
        if deletedAt != nil { return "Deleted by the user" }
        return fileName == nil ? "Removed after its storage time" : ""
    }
}

/// A capture as the Excel report shows it.
public struct ReportCapture: Hashable, Sendable {
    public var takenAt: Date
    public var taskTitle: String
    public var state: String
    public var jpeg: Data?
    public var width: Int
    public var height: Int
}
