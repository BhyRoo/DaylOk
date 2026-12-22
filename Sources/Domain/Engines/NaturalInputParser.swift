import Foundation

/// What the parser was able to pull out of a single line of text.
public struct ParsedQuickInput: Hashable, Sendable {
    public var title: String
    public var priority: Priority?
    public var estimateMinutes: Int?
    public var plannedDay: EpochDay?
    public var startMinutes: Int?
    public var dueDate: Date?
    public var recurrence: RecurrenceRule?
    public var categoryHint: String?

    public init(title: String) { self.title = title }

    public var hasAnyHint: Bool {
        priority != nil || estimateMinutes != nil || plannedDay != nil
            || startMinutes != nil || dueDate != nil || recurrence != nil || categoryHint != nil
    }
}

/// Pulls scheduling intent out of the one line the user types, so capture stays
/// a single keystroke-driven step.
///
/// Recognised, in any order:
/// `!critical !high !medium !low` · `~45m ~1h30m` · `#infrastructure`
/// `today tomorrow next friday` · `monday` (at the end of the line only)
/// `at 15:00 / at 3pm` · `by friday`
/// `every day / every weekday / every monday / every 3 days / weekly / monthly`
///
/// The grammar is a list of `TokenRecognizer`s tried in order at each word;
/// a word none of them claims stays in the title. Adding a hint means adding
/// a recognizer, not another branch in one long loop.
public struct NaturalInputParser: Sendable {
    private let calendar: Calendar
    private let recognizers: [any TokenRecognizer]

    public init(calendar: Calendar) {
        self.init(calendar: calendar, recognizers: Self.defaultRecognizers)
    }

    init(calendar: Calendar, recognizers: [any TokenRecognizer]) {
        self.calendar = calendar
        self.recognizers = recognizers
    }

    static let defaultRecognizers: [any TokenRecognizer] = [
        CategoryRecognizer(),
        PriorityRecognizer(),
        DurationRecognizer(),
        RecurrenceRecognizer(),
        TimeOfDayRecognizer(),
        DeadlineRecognizer(),
        PlannedDayRecognizer(),
    ]

    public func parse(_ input: String, now: Date) -> ParsedQuickInput {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let tokens = trimmed.split(separator: " ", omittingEmptySubsequences: true).map(QuickInputToken.init)
        let context = QuickInputContext(calendar: calendar, now: now)

        // A match that only counts at the end of the line (a bare "monday")
        // is retried as a title word if a title word follows it — so
        // "Prepare monday meeting" keeps its title while "Retro monday" plans.
        var forcedTitle: Set<Int> = []
        while true {
            switch scan(tokens, context: context, forcedTitle: forcedTitle) {
            case let .done(draft, kept):
                return finish(draft, kept: kept, original: trimmed, context: context)
            case let .retry(index):
                forcedTitle.insert(index)
            }
        }
    }

    private enum ScanOutcome {
        case done(QuickInputDraft, kept: [String])
        case retry(asTitleWordAt: Int)
    }

    private func scan(
        _ tokens: [QuickInputToken],
        context: QuickInputContext,
        forcedTitle: Set<Int>
    ) -> ScanOutcome {
        var draft = QuickInputDraft()
        var kept: [String] = []
        var trailingOnlyMatch: Int?
        var index = 0

        tokenLoop: while index < tokens.count {
            if !forcedTitle.contains(index) {
                for recognizer in recognizers {
                    guard let match = recognizer.recognize(tokens[index...], context: context, into: &draft) else {
                        continue
                    }
                    if match.onlyAtEnd, trailingOnlyMatch == nil { trailingOnlyMatch = index }
                    index += max(1, match.consumed)
                    continue tokenLoop
                }
            }
            if let trailingOnlyMatch { return .retry(asTitleWordAt: trailingOnlyMatch) }
            kept.append(tokens[index].text)
            index += 1
        }
        return .done(draft, kept: kept)
    }

    private func finish(
        _ draft: QuickInputDraft,
        kept: [String],
        original: String,
        context: QuickInputContext
    ) -> ParsedQuickInput {
        var result = draft.result
        if let dueDay = draft.dueDay {
            let endMinutes = result.startMinutes.map { $0 + (result.estimateMinutes ?? 30) } ?? (17 * 60)
            result.dueDate = calendar.date(day: dueDay, minutesFromMidnight: endMinutes)
            if result.plannedDay == nil { result.plannedDay = dueDay }
        }
        let cleaned = kept.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        result.title = cleaned.isEmpty ? original : cleaned
        return result
    }
}

// MARK: - Recognizer protocol

/// One word of the line, as typed and lower-cased.
struct QuickInputToken: Sendable {
    let text: String
    let lower: String

    init(_ word: Substring) {
        text = String(word)
        lower = word.lowercased()
    }
}

/// What the recognizers build up while scanning a line.
struct QuickInputDraft: Sendable {
    var result = ParsedQuickInput(title: "")
    /// "by friday" — turned into `dueDate` once the start time and estimate are known.
    var dueDay: EpochDay?
}

/// How many tokens a recognizer consumed.
struct TokenMatch: Sendable {
    var consumed: Int
    /// The hint only counts when no title word follows it (see `parse`).
    var onlyAtEnd = false

    init(consumed: Int, onlyAtEnd: Bool = false) {
        self.consumed = consumed
        self.onlyAtEnd = onlyAtEnd
    }
}

/// One rule of the quick-capture grammar. Looks at the tokens starting at the
/// current word; on a match it records the hint in `draft` and reports how
/// many tokens it used, otherwise it returns `nil` and leaves `draft` alone.
protocol TokenRecognizer: Sendable {
    func recognize(
        _ tokens: ArraySlice<QuickInputToken>,
        context: QuickInputContext,
        into draft: inout QuickInputDraft
    ) -> TokenMatch?
}

/// Calendar facts every recognizer may need.
struct QuickInputContext {
    let calendar: Calendar
    let now: Date
    let today: EpochDay

    init(calendar: Calendar, now: Date) {
        self.calendar = calendar
        self.now = now
        self.today = calendar.epochDay(for: now)
    }

    var dayOfMonth: Int { calendar.component(.day, from: now) }

    func weekday(of day: EpochDay) -> Weekday {
        let number = calendar.component(.weekday, from: calendar.date(from: day))
        return Weekday(rawValue: number) ?? .monday
    }

    /// The next `weekday` after today; with `skippingCurrentWeek`, the one
    /// after that if it falls within the coming seven days ("next friday").
    func nextDate(of weekday: Weekday, skippingCurrentWeek: Bool) -> EpochDay {
        var cursor = today.adding(days: 1)
        for _ in 0..<14 {
            if self.weekday(of: cursor) == weekday {
                return skippingCurrentWeek && cursor.value - today.value < 7
                    ? cursor.adding(days: 7)
                    : cursor
            }
            cursor = cursor.adding(days: 1)
        }
        return today
    }

    /// "today", "tomorrow", "next friday", "friday"…, and whether the match
    /// is a bare weekday name, which reads as a title word unless it ends the line.
    func relativeDay(_ tokens: ArraySlice<QuickInputToken>) -> (day: EpochDay, consumed: Int, isBareWeekday: Bool)? {
        guard let token = tokens.first?.lower else { return nil }
        switch token {
        case "today": return (today, 1, false)
        case "tomorrow", "tmr", "besok": return (today.adding(days: 1), 1, false)
        case "yesterday": return (today.adding(days: -1), 1, false)
        case "next":
            guard let following = tokens.dropFirst().first?.lower else { return nil }
            if following == "week" { return (today.adding(days: 7), 2, false) }
            if let weekday = Self.weekdayName(following) {
                return (nextDate(of: weekday, skippingCurrentWeek: true), 2, false)
            }
            return nil
        default:
            if let weekday = Self.weekdayName(token) {
                return (nextDate(of: weekday, skippingCurrentWeek: false), 1, true)
            }
            return nil
        }
    }

    static func weekdayName(_ token: String) -> Weekday? {
        switch token {
        case "monday", "mon": .monday
        case "tuesday", "tue", "tues": .tuesday
        case "wednesday", "wed": .wednesday
        case "thursday", "thu", "thur", "thurs": .thursday
        case "friday", "fri": .friday
        case "saturday", "sat": .saturday
        case "sunday", "sun": .sunday
        default: nil
        }
    }
}

// MARK: - Recognizers

/// `#infrastructure`
struct CategoryRecognizer: TokenRecognizer {
    func recognize(_ tokens: ArraySlice<QuickInputToken>, context: QuickInputContext, into draft: inout QuickInputDraft) -> TokenMatch? {
        guard let token = tokens.first, token.lower.hasPrefix("#"), token.lower.count > 1 else { return nil }
        draft.result.categoryHint = String(token.text.dropFirst())
        return TokenMatch(consumed: 1)
    }
}

/// `!critical !high !medium !low`, `!c !h !m !l`, `!!! !! !`
struct PriorityRecognizer: TokenRecognizer {
    func recognize(_ tokens: ArraySlice<QuickInputToken>, context: QuickInputContext, into draft: inout QuickInputDraft) -> TokenMatch? {
        guard let token = tokens.first, let priority = Self.priority(for: token.lower) else { return nil }
        draft.result.priority = priority
        return TokenMatch(consumed: 1)
    }

    static func priority(for token: String) -> Priority? {
        switch token {
        case "!critical", "!c", "!!!": .critical
        case "!high", "!h", "!!": .high
        case "!medium", "!m": .medium
        case "!low", "!l", "!": .low
        default: nil
        }
    }
}

/// `~45m`, `~1h30m`, or a bare `2h` / `20min`.
struct DurationRecognizer: TokenRecognizer {
    func recognize(_ tokens: ArraySlice<QuickInputToken>, context: QuickInputContext, into draft: inout QuickInputDraft) -> TokenMatch? {
        guard let token = tokens.first, let minutes = Self.minutes(from: token.lower) else { return nil }
        draft.result.estimateMinutes = minutes
        return TokenMatch(consumed: 1)
    }

    static func minutes(from token: String) -> Int? {
        var text = Substring(token)
        if text.hasPrefix("~") { text = text.dropFirst() }
        guard let first = text.first, first.isNumber else { return nil }

        var minutes = 0
        var matched = false
        while !text.isEmpty {
            let digits = text.prefix(while: \.isNumber)
            guard let value = Int(digits) else { return nil }
            text = text.dropFirst(digits.count)
            if text.hasPrefix("h") {
                minutes += value * 60
                text = text.dropFirst()
            } else if text.hasPrefix("min") {
                minutes += value
                text = text.dropFirst(3)
            } else if text.hasPrefix("m") {
                minutes += value
                text = text.dropFirst()
            } else {
                return nil
            }
            matched = true
        }
        guard matched, minutes > 0 else { return nil }
        return minutes
    }
}

/// `every day / every weekday / every week / every month / every monday /
/// every 3 days|weeks|months` and the single words `daily weekdays weekly monthly`.
struct RecurrenceRecognizer: TokenRecognizer {
    func recognize(_ tokens: ArraySlice<QuickInputToken>, context: QuickInputContext, into draft: inout QuickInputDraft) -> TokenMatch? {
        guard let token = tokens.first?.lower else { return nil }
        let weekly = RecurrenceRule.weekly(interval: 1, days: [context.weekday(of: context.today)])
        let monthly = RecurrenceRule.monthly(interval: 1, dayOfMonth: context.dayOfMonth)

        let single: RecurrenceRule? = switch token {
        case "daily": .daily(interval: 1)
        case "weekdays": .weekdays
        case "weekly": weekly
        case "monthly": monthly
        default: nil
        }
        if let single {
            draft.result.recurrence = single
            return TokenMatch(consumed: 1)
        }

        guard token == "every", let next = tokens.dropFirst().first?.lower else { return nil }
        let afterNext = tokens.dropFirst(2).first?.lower
        let phrase: (RecurrenceRule, Int)? = if next == "day" {
            (.daily(interval: 1), 1)
        } else if next == "weekday" || next == "weekdays" {
            (.weekdays, 1)
        } else if next == "week" {
            (weekly, 1)
        } else if next == "month" {
            (monthly, 1)
        } else if let weekday = QuickInputContext.weekdayName(next) {
            (.weekly(interval: 1, days: [weekday]), 1)
        } else if let count = Int(next), count > 0, let afterNext {
            if afterNext.hasPrefix("day") {
                (.everyNDays(count), 2)
            } else if afterNext.hasPrefix("week") {
                (.everyNDays(count * 7), 2)
            } else if afterNext.hasPrefix("month") {
                (.monthly(interval: count, dayOfMonth: context.dayOfMonth), 2)
            } else {
                nil
            }
        } else {
            nil
        }
        guard let (rule, consumed) = phrase else { return nil }
        draft.result.recurrence = rule
        return TokenMatch(consumed: 1 + consumed)
    }
}

/// `at 15:00`, `at 3pm`, `@ 9:30`, `@14:00`
struct TimeOfDayRecognizer: TokenRecognizer {
    func recognize(_ tokens: ArraySlice<QuickInputToken>, context: QuickInputContext, into draft: inout QuickInputDraft) -> TokenMatch? {
        guard let token = tokens.first?.lower else { return nil }
        if token == "at" || token == "@" {
            guard let next = tokens.dropFirst().first?.lower, let minutes = Self.minutes(next) else { return nil }
            draft.result.startMinutes = minutes
            return TokenMatch(consumed: 2)
        }
        if token.hasPrefix("@"), let minutes = Self.minutes(String(token.dropFirst())) {
            draft.result.startMinutes = minutes
            return TokenMatch(consumed: 1)
        }
        return nil
    }

    /// Minutes from midnight for `15:00`, `9`, `3pm`, `12:30am`. With am/pm
    /// the hour must be 1–12, so `13pm` and `0am` are rejected.
    static func minutes(_ token: String) -> Int? {
        var text = Substring(token.lowercased())
        let meridiem: String? = if text.hasSuffix("pm") { "pm" } else if text.hasSuffix("am") { "am" } else { nil }
        if meridiem != nil { text = text.dropLast(2) }

        let parts = text.split(separator: ":", omittingEmptySubsequences: false)
        guard (1...2).contains(parts.count), let hourPart = parts.first, (1...2).contains(hourPart.count),
              hourPart.allSatisfy(\.isNumber), var hour = Int(hourPart) else { return nil }
        var minute = 0
        if parts.count == 2 {
            let minutePart = parts[1]
            guard minutePart.count == 2, minutePart.allSatisfy(\.isNumber),
                  let parsed = Int(minutePart), (0...59).contains(parsed) else { return nil }
            minute = parsed
        }
        switch meridiem {
        case "pm":
            guard (1...12).contains(hour) else { return nil }
            if hour < 12 { hour += 12 }
        case "am":
            guard (1...12).contains(hour) else { return nil }
            if hour == 12 { hour = 0 }
        default:
            guard (0...23).contains(hour) else { return nil }
        }
        return hour * 60 + minute
    }
}

/// `by friday`, `due tomorrow`, `by next monday`
struct DeadlineRecognizer: TokenRecognizer {
    func recognize(_ tokens: ArraySlice<QuickInputToken>, context: QuickInputContext, into draft: inout QuickInputDraft) -> TokenMatch? {
        guard let token = tokens.first?.lower, token == "by" || token == "due",
              let day = context.relativeDay(tokens.dropFirst()) else { return nil }
        draft.dueDay = day.day
        return TokenMatch(consumed: 1 + day.consumed)
    }
}

/// `today`, `tomorrow`, `next friday` anywhere; a bare `friday` only at the
/// end of the line, so "Prepare monday meeting notes" keeps its title.
struct PlannedDayRecognizer: TokenRecognizer {
    func recognize(_ tokens: ArraySlice<QuickInputToken>, context: QuickInputContext, into draft: inout QuickInputDraft) -> TokenMatch? {
        guard let day = context.relativeDay(tokens) else { return nil }
        draft.result.plannedDay = day.day
        return TokenMatch(consumed: day.consumed, onlyAtEnd: day.isBareWeekday)
    }
}
