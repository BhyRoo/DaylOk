import AppKit
import Foundation

/// Facts about this Mac and this installation that must survive a relaunch
/// but are not the user's data — so they are not part of a backup.
public struct SessionHistory: Sendable {
    private enum Key {
        static let lastActive = "lastActiveAt"
        static let offeredSetup = "hasOfferedSetup"
        static let hiddenStart = "startsHiddenAtLogin"
    }

    private let suiteName: String?
    private var defaults: UserDefaults { suiteName.flatMap(UserDefaults.init(suiteName:)) ?? .standard }

    public init(suiteName: String? = nil) {
        self.suiteName = suiteName
    }

    /// Refreshed every minute while Kynora runs.
    public var lastActive: Date? {
        get { defaults.object(forKey: Key.lastActive) as? Date }
        nonmutating set { defaults.set(newValue, forKey: Key.lastActive) }
    }

    /// Whether the one-time offer (login item, backup) was shown.
    public var hasOfferedSetup: Bool {
        get { defaults.bool(forKey: Key.offeredSetup) }
        nonmutating set { defaults.set(newValue, forKey: Key.offeredSetup) }
    }

    /// Copy of the two settings that decide whether a login launch shows the
    /// window — needed before the database is open.
    public var startsHiddenAtLogin: Bool {
        get { defaults.object(forKey: Key.hiddenStart) as? Bool ?? true }
        nonmutating set { defaults.set(newValue, forKey: Key.hiddenStart) }
    }

    /// When Kynora was last active, if the Mac was restarted since; else
    /// `nil` — macOS showed the reminders itself.
    public static func missedSince(lastActive: Date?, bootedAt: Date?) -> Date? {
        guard let lastActive, let bootedAt, bootedAt > lastActive else { return nil }
        return lastActive
    }

    public static var bootedAt: Date? {
        var time = timeval()
        var size = MemoryLayout<timeval>.stride
        var name = [CTL_KERN, KERN_BOOTTIME]
        guard sysctl(&name, 2, &time, &size, nil, 0) == 0 else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(time.tv_sec))
    }
}
