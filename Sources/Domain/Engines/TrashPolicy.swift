import Foundation

/// How long a deleted task waits in the Trash before it is removed for good.
///
/// Deleting moves a task to the Trash rather than erasing it, so a slip of the
/// mouse never costs any work. The Trash empties itself of anything older
/// than `retentionDays`; the user can also restore, delete permanently or
/// empty it at any time.
public struct TrashPolicy: Hashable, Sendable {
    public static let `default` = TrashPolicy()

    /// Days a task stays in the Trash.
    public let retentionDays: Int

    public init(retentionDays: Int = 30) {
        self.retentionDays = max(1, retentionDays)
    }

    /// Whether a task trashed at `deletedAt` is due for permanent removal.
    public func isExpired(deletedAt: Date, now: Date, calendar: Calendar) -> Bool {
        guard let limit = calendar.date(byAdding: .day, value: retentionDays, to: deletedAt) else { return false }
        return now >= limit
    }

    /// The moment a task trashed at `deletedAt` will be removed.
    public func expiry(deletedAt: Date, calendar: Calendar) -> Date {
        calendar.date(byAdding: .day, value: retentionDays, to: deletedAt) ?? deletedAt
    }
}
