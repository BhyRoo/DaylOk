import Foundation
import os
@preconcurrency import UserNotifications
import Domain

/// The buttons a notification can carry.
public enum NotificationAction: String, CaseIterable, Sendable {
    case planNow
    case review
    case start
    case complete
    case pause
    case keepGoing
    case snooze
    case moveToTomorrow
    case join

    var title: String {
        switch self {
        case .planNow: String(localized: "Plan now")
        case .review: String(localized: "Review")
        case .start: String(localized: "Start")
        case .complete: String(localized: "Complete")
        case .pause: String(localized: "Pause")
        case .keepGoing: String(localized: "Keep going")
        case .snooze: String(localized: "Snooze")
        case .moveToTomorrow: String(localized: "Move to tomorrow")
        case .join: String(localized: "Join")
        }
    }

    /// Actions that show something bring Kynora forward; the rest work quietly.
    var opensApp: Bool { self == .planNow || self == .review }
}

/// Which set of buttons a notification offers. Start and Complete never
/// appear together, matching the task buttons in the app.
public enum NotificationCategory: String, CaseIterable, Sendable {
    case plain
    case planning
    case review
    case taskStart
    case missedStart
    case overEstimate
    /// A deadline or overdue nudge for work not started yet.
    case deadlineNotStarted
    /// The same for work already under way.
    case deadlineStarted
    /// Several reminders at once; opens the bell.
    case digest
    /// A meeting with a video-call link, and one without.
    case meeting
    case meetingWithoutLink
    /// Changes in the calendar; opens the bell.
    case incoming

    public var actions: [NotificationAction] {
        switch self {
        case .plain, .digest, .incoming: []
        case .meeting: [.join, .snooze]
        case .meetingWithoutLink: [.snooze]
        case .planning: [.planNow, .snooze]
        case .review: [.review]
        case .taskStart: [.start, .snooze]
        case .missedStart: [.start, .snooze, .moveToTomorrow]
        case .overEstimate: [.complete, .pause, .keepGoing]
        case .deadlineNotStarted: [.start, .snooze]
        case .deadlineStarted: [.complete, .snooze]
        }
    }
}

/// What the user did with a notification.
public struct NotificationResponse: Hashable, Sendable {
    /// `nil` = clicked the notification itself.
    public var action: NotificationAction?
    public var category: NotificationCategory
    public var kind: Reminder.Kind?
    public var taskID: TaskID?
    /// The meeting's calendar event.
    public var eventID: String?

    public init(
        action: NotificationAction?,
        category: NotificationCategory,
        kind: Reminder.Kind? = nil,
        taskID: TaskID? = nil,
        eventID: String? = nil
    ) {
        self.action = action
        self.category = category
        self.kind = kind
        self.taskID = taskID
        self.eventID = eventID
    }
}

/// Receives clicks and button presses from macOS, and lets banners appear
/// while Kynora is in front.
///
/// macOS may deliver the click that *launched* Kynora before the database is
/// open, so responses wait until `onResponse` is set.
@MainActor
public final class NotificationResponder: NSObject {
    public static let shared = NotificationResponder()

    private var waiting: [NotificationResponse] = []

    public var onResponse: ((NotificationResponse) -> Void)? {
        didSet {
            guard let onResponse else { return }
            let queued = waiting
            waiting = []
            queued.forEach(onResponse)
        }
    }

    /// Must run before the app finishes launching.
    public func install() {
        guard Bundle.main.bundleIdentifier != nil else { return }
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.setNotificationCategories(Set(NotificationCategory.allCases.map { category in
            UNNotificationCategory(
                identifier: category.rawValue,
                actions: category.actions.map {
                    UNNotificationAction(
                        identifier: $0.rawValue,
                        title: $0.title,
                        options: $0.opensApp ? [.foreground] : []
                    )
                },
                intentIdentifiers: []
            )
        }))
    }

    func receive(_ response: NotificationResponse) {
        if let onResponse { onResponse(response) } else { waiting.append(response) }
    }
}

extension NotificationResponder: UNUserNotificationCenterDelegate {
    nonisolated public func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    nonisolated public func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        guard response.actionIdentifier != UNNotificationDismissActionIdentifier else { return }
        let content = response.notification.request.content
        let parsed = NotificationResponse(
            action: NotificationAction(rawValue: response.actionIdentifier),
            category: NotificationCategory(rawValue: content.categoryIdentifier) ?? .plain,
            kind: (content.userInfo["kind"] as? String).flatMap(Reminder.Kind.init(rawValue:)),
            taskID: (content.userInfo["taskID"] as? String).map(TaskID.init(rawValue:)),
            eventID: content.userInfo["eventID"] as? String
        )
        await receive(parsed)
    }
}
