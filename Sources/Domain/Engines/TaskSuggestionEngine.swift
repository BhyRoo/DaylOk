import Foundation

public struct TaskSuggestion: Hashable, Sendable {
    public var title: String
    public var categoryID: CategoryID?
    public var priority: Priority
    public var estimateMinutes: Int
    public var plannedDay: EpochDay?
    public var startMinutes: Int?
    public var dueDate: Date?
    public var recurrence: RecurrenceRule?
    /// What similar finished tasks really took, when that is known.
    public var actualEstimate: ActualEstimate?
    /// Short, human-readable justification shown under the Quick Add field.
    public var rationale: [String]

    public init(
        title: String,
        categoryID: CategoryID? = nil,
        priority: Priority = .medium,
        estimateMinutes: Int = 30,
        plannedDay: EpochDay? = nil,
        startMinutes: Int? = nil,
        dueDate: Date? = nil,
        recurrence: RecurrenceRule? = nil,
        rationale: [String] = []
    ) {
        self.title = title
        self.categoryID = categoryID
        self.priority = priority
        self.estimateMinutes = estimateMinutes
        self.plannedDay = plannedDay
        self.startMinutes = startMinutes
        self.dueDate = dueDate
        self.recurrence = recurrence
        self.rationale = rationale
    }
}

/// Fills in everything the user did not type.
///
/// Order of authority: what the user explicitly wrote > what their own history
/// shows > keyword heuristics > defaults. A recurrence is only ever *suggested*
/// when history supports it; the engine never invents one from a keyword.
public struct TaskSuggestionEngine: Sendable {
    private let settings: AppSettings
    private let calendar: Calendar
    private let parser: NaturalInputParser

    public init(settings: AppSettings, calendar: Calendar) {
        self.settings = settings
        self.calendar = calendar
        self.parser = NaturalInputParser(calendar: calendar)
    }

    public func suggest(
        input: String,
        history: [WorkTask],
        categories: [TaskCategory],
        recommendations: [RecurrenceRecommendation] = [],
        actualMinutes: [TaskID: Int] = [:],
        now: Date
    ) -> TaskSuggestion {
        let parsed = parser.parse(input, now: now)
        var rationale: [String] = []

        var suggestion = TaskSuggestion(
            title: parsed.title,
            priority: parsed.priority ?? .medium,
            estimateMinutes: parsed.estimateMinutes ?? settings.defaultEstimateMinutes,
            plannedDay: parsed.plannedDay,
            startMinutes: parsed.startMinutes,
            dueDate: parsed.dueDate,
            recurrence: parsed.recurrence
        )

        if let hint = parsed.categoryHint,
           let match = categories.first(where: { $0.name.lowercased().hasPrefix(hint.lowercased()) }) {
            suggestion.categoryID = match.id
            rationale.append("Category #\(match.name) from your input")
        }

        let similar = similarTasks(to: parsed.title, in: history)

        if suggestion.categoryID == nil,
           let categoryID = mode(similar.compactMap(\.categoryID)),
           let category = categories.first(where: { $0.id == categoryID }) {
            suggestion.categoryID = categoryID
            rationale.append("\(category.name) — matches \(similar.count) similar past task(s)")
        }

        if suggestion.categoryID == nil,
           let keywordMatch = categoryByKeyword(parsed.title, categories: categories) {
            suggestion.categoryID = keywordMatch.id
            rationale.append("\(keywordMatch.name) — inferred from the wording")
        }

        if parsed.priority == nil, let historical = mode(similar.map(\.priority)) {
            suggestion.priority = historical
            rationale.append("Priority \(historical.title) — same as similar past work")
        }

        suggestion.actualEstimate = ActualEstimate(similar: similar, actual: actualMinutes)
        if parsed.estimateMinutes == nil {
            if let actual = suggestion.actualEstimate {
                suggestion.estimateMinutes = actual.minutes
                rationale.append("~\(WorkloadPlanner.format(actual.minutes)) — what \(actual.sampleCount) similar tasks really took")
            } else if let median = median(similar.compactMap(\.estimatedMinutes)) {
                suggestion.estimateMinutes = median
                rationale.append("~\(WorkloadPlanner.format(median)) — median of similar past tasks")
            }
        }

        if parsed.recurrence == nil {
            let signature = TitleSignature.make(from: parsed.title)
            if let recommendation = recommendations.first(where: { $0.signature == signature }) {
                suggestion.recurrence = recommendation.rule
                rationale.append("\(recommendation.rule.title) — \(recommendation.evidence)")
            }
        }

        if let recurrence = parsed.recurrence {
            rationale.append("Repeats: \(recurrence.title)")
        }
        if let day = parsed.plannedDay {
            rationale.append("Planned for \(Self.dayLabel(day, calendar: calendar, now: now))")
        }

        suggestion.rationale = rationale
        return suggestion
    }

    /// Past tasks whose wording overlaps the new title. Exact signature matches
    /// are returned on their own — they are the strongest evidence available.
    public func similarTasks(to title: String, in history: [WorkTask], limit: Int = 20) -> [WorkTask] {
        let signature = TitleSignature.make(from: title)
        guard !signature.isEmpty else { return [] }

        let exact = history.filter { $0.titleSignature == signature }
        if !exact.isEmpty { return Array(exact.prefix(limit)) }

        let tokens = Set(signature.split(separator: " ").map(String.init))
        guard !tokens.isEmpty else { return [] }

        return history
            .map { task -> (WorkTask, Double) in
                let other = Set(task.titleSignature.split(separator: " ").map(String.init))
                guard !other.isEmpty else { return (task, 0) }
                let intersection = Double(tokens.intersection(other).count)
                let union = Double(tokens.union(other).count)
                return (task, union > 0 ? intersection / union : 0)
            }
            .filter { $0.1 >= 0.5 }
            .sorted { $0.1 > $1.1 }
            .prefix(limit)
            .map(\.0)
    }

    private func categoryByKeyword(_ title: String, categories: [TaskCategory]) -> TaskCategory? {
        let words = Self.words(in: title)
        let wordSet = Set(words)
        let keywordMap: [(category: String, keywords: [String])] = [
            ("Infrastructure", ["postgres", "postgresql", "mysql", "database", "replication", "server",
                                "cluster", "storage", "network", "vpn", "firewall", "dns", "backup", "disk"]),
            ("DevOps", ["deploy", "deployment", "pipeline", "ci", "cd", "docker", "kubernetes", "k8s",
                        "helm", "terraform", "ansible", "release", "rollout"]),
            ("Monitoring", ["monitor", "monitoring", "alert", "grafana", "prometheus", "health check",
                            "healthcheck", "uptime", "metric", "log review"]),
            ("Development", ["implement", "develop", "code", "refactor", "api", "feature", "bug fix",
                             "unit test", "endpoint", "migration script", "pull request", "review pr"]),
            ("Troubleshooting", ["investigate", "debug", "incident", "outage", "error", "failure",
                                 "troubleshoot", "root cause", "rca"]),
            ("Meeting", ["meeting", "standup", "stand-up", "sync", "call", "discussion", "1:1",
                         "retro", "sprint planning", "demo"]),
            ("Documentation", ["document", "documentation", "readme", "write up", "sop", "runbook", "wiki"]),
            ("Research", ["research", "explore", "evaluate", "compare", "poc", "spike", "study", "benchmark"]),
            ("Maintenance", ["update", "upgrade", "patch", "cleanup", "clean up", "maintenance", "rotate",
                             "vacuum", "archive"]),
            ("Administration", ["report", "timesheet", "invoice", "approval", "admin", "procurement",
                                "onboarding", "access request"]),
        ]

        // Keywords match whole words only — "ci" must not fire on "speCIfic",
        // nor "call" on "recall" — with a plain "-s" plural allowed ("alerts").
        // Multi-word keywords ("health check", "stand-up", "1:1") match as a
        // run of consecutive words.
        func matches(_ keyword: String) -> Bool {
            let keywordWords = Self.words(in: keyword)
            if keywordWords.count == 1, let word = keywordWords.first {
                return wordSet.contains(word) || wordSet.contains(word + "s")
            }
            guard !keywordWords.isEmpty, words.count >= keywordWords.count,
                  keywordWords.allSatisfy(wordSet.contains) else { return false }
            return (0...(words.count - keywordWords.count)).contains { start in
                words[start..<(start + keywordWords.count)].elementsEqual(keywordWords)
            }
        }

        for entry in keywordMap where entry.keywords.contains(where: matches) {
            if let category = categories.first(where: { $0.name.caseInsensitiveCompare(entry.category) == .orderedSame }) {
                return category
            }
        }
        return nil
    }

    /// Lower-cased words of `text`, split at anything that is not a letter or digit.
    static func words(in text: String) -> [String] {
        text.lowercased()
            .split { !$0.isLetter && !$0.isNumber }
            .map(String.init)
    }

    public static func dayLabel(_ day: EpochDay, calendar: Calendar, now: Date) -> String {
        let today = calendar.epochDay(for: now)
        switch day.value - today.value {
        case 0: return "today"
        case 1: return "tomorrow"
        case -1: return "yesterday"
        default:
            let formatter = DateFormatter()
            formatter.calendar = calendar
            formatter.dateFormat = "EEE d MMM"
            return formatter.string(from: calendar.date(from: day))
        }
    }

    private func mode<T: Hashable>(_ values: [T]) -> T? {
        guard !values.isEmpty else { return nil }
        let counts = values.reduce(into: [T: Int]()) { $0[$1, default: 0] += 1 }
        return counts.max(by: { $0.value < $1.value })?.key
    }

    private func median(_ values: [Int]) -> Int? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        return sorted[sorted.count / 2]
    }
}
