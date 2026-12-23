import Foundation

/// A stretch of undisturbed work on one task, followed by a break.
public struct FocusSession: Hashable, Codable, Sendable {
    public enum Phase: Hashable, Sendable {
        case working(until: Date)
        case onBreak(until: Date)
        case over
    }

    public var taskID: TaskID
    public var title: String
    public var startedAt: Date
    public var focusMinutes: Int
    public var breakMinutes: Int

    public init(taskID: TaskID, title: String, startedAt: Date, focusMinutes: Int, breakMinutes: Int) {
        self.taskID = taskID
        self.title = title
        self.startedAt = startedAt
        self.focusMinutes = max(1, focusMinutes)
        self.breakMinutes = max(0, breakMinutes)
    }

    public var focusEnds: Date { startedAt.addingTimeInterval(TimeInterval(focusMinutes * 60)) }
    public var breakEnds: Date { focusEnds.addingTimeInterval(TimeInterval(breakMinutes * 60)) }

    public func phase(at now: Date) -> Phase {
        if now < focusEnds { return .working(until: focusEnds) }
        return now < breakEnds ? .onBreak(until: breakEnds) : .over
    }
}

/// A shortcut that works in every app.
public struct HotKey: Hashable, Codable, Sendable {
    /// The key's hardware code, so it stays the same key on any layout.
    public var keyCode: UInt32
    /// Carbon modifier flags.
    public var modifiers: UInt32
    /// How it reads: "⌃⌥N".
    public var label: String

    public init(keyCode: UInt32, modifiers: UInt32, label: String) {
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.label = label
    }

    /// ⌃⌥N
    public static let quickAdd = HotKey(keyCode: 45, modifiers: 0x1000 | 0x0800, label: "⌃⌥N")
}

public enum AppearanceMode: String, CaseIterable, Codable, Sendable { case system, light, dark }
