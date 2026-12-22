import Foundation
import Domain

enum TestSupport {
    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Berlin") ?? .gmt
        calendar.firstWeekday = 2
        return calendar
    }()

    static func date(_ string: String) -> Date {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = string.count > 10 ? "yyyy-MM-dd HH:mm" : "yyyy-MM-dd"
        guard let date = formatter.date(from: string) else {
            fatalError("Unparseable fixture date: \(string)")
        }
        return date
    }
}

/// A clock the tests drive by hand, so multi-hour journeys run instantly and
/// deterministically.
final class MutableClock: TimeSource, @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date
    let calendar: Calendar

    init(now: Date, calendar: Calendar) {
        self.current = now
        self.calendar = calendar
    }

    var now: Date { lock.withLock { current } }

    func advance(minutes: Int) {
        lock.withLock { current = current.addingTimeInterval(TimeInterval(minutes * 60)) }
    }

    func set(_ string: String) {
        lock.withLock { current = TestSupport.date(string) }
    }
}
