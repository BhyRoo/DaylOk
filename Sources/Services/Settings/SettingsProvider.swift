import Foundation
import os
import Domain

/// Read access to the current settings from any isolation domain.
public protocol SettingsProviding: Sendable {
    var current: AppSettings { get }
}

/// Thread-safe holder for the live settings value.
///
/// Settings are read by engines on background work and written from the UI;
/// a lock around a single value is the smallest correct mechanism, and avoids
/// making every engine call `await`.
public final class SettingsBox: SettingsProviding, @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock<AppSettings>(initialState: .default)

    public init(_ settings: AppSettings = .default) {
        lock.withLock { $0 = settings }
    }

    public var current: AppSettings {
        lock.withLock { $0 }
    }

    public func update(_ settings: AppSettings) {
        lock.withLock { $0 = settings }
    }
}
