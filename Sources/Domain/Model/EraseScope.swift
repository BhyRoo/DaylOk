import Foundation

/// What "erase" removes.
public enum EraseScope: String, CaseIterable, Sendable {
    /// Tasks and everything recorded about work; settings and categories stay.
    case work
    /// The whole database, back to a first launch.
    case everything
}
