import Foundation
import os
@preconcurrency import UserNotifications
import Domain

/// What a reminder looks like once it leaves the domain.
public struct NotificationRequest: Sendable, Hashable {
    public let identifier: String
    public let title: String
    public let body: String
    public let fireAt: Date
    public let isTimeSensitive: Bool
    public let taskID: TaskID?

    public init(
        identifier: String,
        title: String,
        body: String,
        fireAt: Date,
        isTimeSensitive: Bool,
        taskID: TaskID?
    ) {
        self.identifier = identifier
        self.title = title
        self.body = body
        self.fireAt = fireAt
        self.isTimeSensitive = isTimeSensitive
        self.taskID = taskID
    }
}

public enum NotificationPermission: String, Sendable {
    case notDetermined
    case authorised
    case denied
    case unavailable
}

/// Delivery mechanism, abstracted so the whole reminder pipeline can be tested
/// without the notification daemon (and so an unbundled run degrades quietly
/// instead of trapping).
public protocol NotificationDelivering: Sendable {
    func permission() async -> NotificationPermission
    @discardableResult
    func requestPermission() async -> NotificationPermission
    func schedule(_ requests: [NotificationRequest]) async
    func cancel(identifiers: [String]) async
    func cancelAll() async
    func pendingIdentifiers() async -> Set<String>
}

/// macOS `UserNotifications` implementation.
public final class UserNotificationService: NotificationDelivering {
    private let logger = Logger(subsystem: "com.daylok.app", category: "notifications")
    private let center: UNUserNotificationCenter?

    public init() {
        // `UNUserNotificationCenter.current()` traps in a process without a
        // bundle identifier (unit tests, `swift run`), so it is resolved once,
        // defensively, and every call degrades to a no-op when absent.
        if Bundle.main.bundleIdentifier != nil {
            center = UNUserNotificationCenter.current()
        } else {
            center = nil
        }
    }

    public var isAvailable: Bool { center != nil }

    public func permission() async -> NotificationPermission {
        guard let center else { return .unavailable }
        let settings = await center.notificationSettings()
        return switch settings.authorizationStatus {
        case .authorized, .provisional, .ephemeral: .authorised
        case .denied: .denied
        case .notDetermined: .notDetermined
        @unknown default: .notDetermined
        }
    }

    @discardableResult
    public func requestPermission() async -> NotificationPermission {
        guard let center else { return .unavailable }
        do {
            let granted = try await center.requestAuthorization(options: [.alert, .sound, .badge])
            logger.info("Notification permission granted: \(granted)")
            return granted ? .authorised : .denied
        } catch {
            logger.error("Notification permission request failed: \(error.localizedDescription, privacy: .public)")
            return .denied
        }
    }

    public func schedule(_ requests: [NotificationRequest]) async {
        guard let center, !requests.isEmpty else { return }
        let now = Date()
        for request in requests {
            let interval = request.fireAt.timeIntervalSince(now)
            guard interval > 0 else { continue }

            let content = UNMutableNotificationContent()
            content.title = request.title
            content.body = request.body
            content.sound = request.isTimeSensitive ? .defaultCritical : .default
            if #available(macOS 12.0, *) {
                content.interruptionLevel = request.isTimeSensitive ? .timeSensitive : .active
            }
            if let taskID = request.taskID {
                content.userInfo = ["taskID": taskID.rawValue]
            }

            do {
                try await center.add(
                    UNNotificationRequest(
                        identifier: request.identifier,
                        content: content,
                        trigger: UNTimeIntervalNotificationTrigger(timeInterval: interval, repeats: false)
                    )
                )
            } catch {
                logger.error("Could not schedule notification: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    public func cancel(identifiers: [String]) async {
        guard let center, !identifiers.isEmpty else { return }
        center.removePendingNotificationRequests(withIdentifiers: identifiers)
    }

    public func cancelAll() async {
        center?.removeAllPendingNotificationRequests()
    }

    public func pendingIdentifiers() async -> Set<String> {
        guard let center else { return [] }
        return Set(await center.pendingNotificationRequests().map(\.identifier))
    }
}

/// Collects what would have been delivered. Used by tests and by previews.
public final class RecordingNotificationService: NotificationDelivering {
    /// Every piece of mutable state lives behind this one lock, so concurrent
    /// schedule / cancel / permission calls from different tasks never race.
    private struct State: Sendable {
        var scheduled: [String: NotificationRequest] = [:]
        var permission: NotificationPermission
    }

    private let state: OSAllocatedUnfairLock<State>

    public init(permission: NotificationPermission = .authorised) {
        self.state = OSAllocatedUnfairLock(initialState: State(permission: permission))
    }

    public var permissionState: NotificationPermission {
        state.withLock { $0.permission }
    }

    public func permission() async -> NotificationPermission { permissionState }

    @discardableResult
    public func requestPermission() async -> NotificationPermission {
        state.withLock { state in
            state.permission = .authorised
            return state.permission
        }
    }

    public func schedule(_ requests: [NotificationRequest]) async {
        state.withLock { state in
            for request in requests { state.scheduled[request.identifier] = request }
        }
    }

    public func cancel(identifiers: [String]) async {
        state.withLock { state in
            for identifier in identifiers { state.scheduled.removeValue(forKey: identifier) }
        }
    }

    public func cancelAll() async {
        state.withLock { $0.scheduled.removeAll() }
    }

    public func pendingIdentifiers() async -> Set<String> {
        state.withLock { Set($0.scheduled.keys) }
    }

    public var pending: [NotificationRequest] {
        state.withLock { Array($0.scheduled.values) }.sorted { $0.fireAt < $1.fireAt }
    }
}
