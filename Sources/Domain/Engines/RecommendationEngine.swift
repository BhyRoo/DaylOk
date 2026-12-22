import Foundation

/// A recurrence pattern the engine believes it has found in the user's own
/// history. Recommendations are never applied automatically — the user
/// approves each one before it becomes a recurring task.
public struct RecurrenceRecommendation: Identifiable, Hashable, Sendable {
    public var id: String { signature }
    public let signature: String
    public let representativeTitle: String
    public let categoryID: CategoryID?
    public let suggestedPriority: Priority
    public let suggestedEstimateMinutes: Int?
    public let suggestedStartMinutes: Int?
    public let rule: RecurrenceRule
    public let confidence: Double
    public let occurrenceCount: Int
    public let observedDays: [EpochDay]
    public let evidence: String

    public init(
        signature: String,
        representativeTitle: String,
        categoryID: CategoryID?,
        suggestedPriority: Priority,
        suggestedEstimateMinutes: Int?,
        suggestedStartMinutes: Int?,
        rule: RecurrenceRule,
        confidence: Double,
        occurrenceCount: Int,
        observedDays: [EpochDay],
        evidence: String
    ) {
        self.signature = signature
        self.representativeTitle = representativeTitle
        self.categoryID = categoryID
        self.suggestedPriority = suggestedPriority
        self.suggestedEstimateMinutes = suggestedEstimateMinutes
        self.suggestedStartMinutes = suggestedStartMinutes
        self.rule = rule
        self.confidence = confidence
        self.occurrenceCount = occurrenceCount
        self.observedDays = observedDays
        self.evidence = evidence
    }
}

/// Mines historical task records for repeating work.
///
/// The engine only ever proposes a rule it can back with real evidence: a
/// minimum number of occurrences *and* a minimum hit rate against the days the
/// rule would have fired over the observed window.
public struct RecommendationEngine: Sendable {
    private let settings: AppSettings
    private let calendar: Calendar

    public init(settings: AppSettings, calendar: Calendar) {
        self.settings = settings
        self.calendar = calendar
    }

    public func recommendations(
        history: [WorkTask],
        existingTemplates: [RecurrenceTemplate],
        decisions: [String: RecommendationDecision],
        now: Date
    ) -> [RecurrenceRecommendation] {
        let today = calendar.epochDay(for: now)
        let windowStart = today.adding(days: -settings.recommendationWindowDays)
        let takenSignatures = Set(
            existingTemplates
                .filter(\.isActive)
                .map { TitleSignature.make(from: $0.title) }
        )

        let groups = Dictionary(grouping: history.compactMap { task -> (String, WorkTask, EpochDay)? in
            guard let day = observedDay(for: task), day >= windowStart, day <= today else { return nil }
            let signature = task.titleSignature
            guard signature.count >= 3 else { return nil }
            return (signature, task, day)
        }, by: { $0.0 })

        return groups.compactMap { signature, entries -> RecurrenceRecommendation? in
            guard decisions[signature] == nil, !takenSignatures.contains(signature) else { return nil }
            let days = Array(Set(entries.map(\.2))).sorted()
            guard days.count >= settings.recommendationMinimumOccurrences else { return nil }
            guard let candidate = bestPattern(for: days) else { return nil }
            guard candidate.confidence >= settings.recommendationConfidence else { return nil }

            let tasks = entries.map(\.1)
            let representative = tasks.max(by: { $0.createdAt < $1.createdAt }) ?? tasks[0]
            return RecurrenceRecommendation(
                signature: signature,
                representativeTitle: representative.title,
                categoryID: mode(tasks.compactMap(\.categoryID)),
                suggestedPriority: mode(tasks.map(\.priority)) ?? .medium,
                suggestedEstimateMinutes: median(tasks.compactMap(\.estimatedMinutes)),
                suggestedStartMinutes: median(tasks.compactMap(\.scheduledStartMinutes)),
                rule: candidate.rule,
                confidence: candidate.confidence,
                occurrenceCount: days.count,
                observedDays: days,
                evidence: candidate.evidence(count: days.count)
            )
        }
        .sorted { lhs, rhs in
            if lhs.confidence != rhs.confidence { return lhs.confidence > rhs.confidence }
            return lhs.occurrenceCount > rhs.occurrenceCount
        }
    }

    /// The day a task was actually worked: completion wins, then the planned
    /// day, then creation — this is the evidence of "I did this that day".
    private func observedDay(for task: WorkTask) -> EpochDay? {
        if let completedAt = task.completedAt { return calendar.epochDay(for: completedAt) }
        if task.status == .cancelled { return nil }
        if let plannedDay = task.plannedDay { return plannedDay }
        return calendar.epochDay(for: task.createdAt)
    }

    // MARK: - Pattern candidates

    private struct Candidate {
        let rule: RecurrenceRule
        let confidence: Double
        let describe: (Int) -> String

        func evidence(count: Int) -> String { describe(count) }
    }

    private func bestPattern(for days: [EpochDay]) -> Candidate? {
        guard let first = days.first, let last = days.last, first < last else { return nil }
        let span = (first.value...last.value)
        let observed = Set(days.map(\.value))

        var candidates: [Candidate] = []

        // Every day.
        let totalDays = span.count
        let dailyConfidence = Double(observed.count) / Double(totalDays)
        candidates.append(
            Candidate(rule: .daily(interval: 1), confidence: dailyConfidence) { count in
                "Recorded on \(count) of the last \(totalDays) days."
            }
        )

        // Every weekday.
        let weekdaySlots = span.filter { Weekday.workdays.contains(weekday(of: EpochDay($0))) }
        if !weekdaySlots.isEmpty {
            let hits = weekdaySlots.filter(observed.contains).count
            let weekendHits = observed.filter { !Weekday.workdays.contains(weekday(of: EpochDay($0))) }.count
            // A weekday rule only makes sense if the work mostly avoids weekends.
            let penalty = Double(weekendHits) / Double(max(1, observed.count))
            let confidence = (Double(hits) / Double(weekdaySlots.count)) * (1 - penalty)
            candidates.append(
                Candidate(rule: .weekdays, confidence: confidence) { _ in
                    "Recorded on \(hits) of \(weekdaySlots.count) weekdays in the observed window."
                }
            )
        }

        // Weekly on specific weekdays.
        let byWeekday = Dictionary(grouping: days, by: { weekday(of: $0) })
        let strongWeekdays = byWeekday.filter { $0.value.count >= settings.recommendationMinimumOccurrences }
        if !strongWeekdays.isEmpty {
            let selected = Set(strongWeekdays.keys)
            let slots = span.filter { selected.contains(weekday(of: EpochDay($0))) }
            if !slots.isEmpty {
                let hits = slots.filter(observed.contains).count
                let confidence = Double(hits) / Double(slots.count)
                let names = selected.sorted().map(\.shortName).joined(separator: ", ")
                candidates.append(
                    Candidate(rule: .weekly(interval: 1, days: selected), confidence: confidence) { _ in
                        "Recorded \(hits) time(s) on \(names) in the observed window."
                    }
                )
            }
        }

        // Monthly on a day of the month.
        let byDayOfMonth = Dictionary(grouping: days, by: { dayOfMonth(of: $0) })
        if let (dom, matches) = byDayOfMonth.max(by: { $0.value.count < $1.value.count }),
           matches.count >= max(2, settings.recommendationMinimumOccurrences - 1) {
            let monthsSpanned = max(1, monthDistance(from: first, to: last) + 1)
            let confidence = min(1, Double(matches.count) / Double(monthsSpanned))
            candidates.append(
                Candidate(rule: .monthly(interval: 1, dayOfMonth: dom), confidence: confidence) { _ in
                    "Recorded on day \(dom) of \(matches.count) of the last \(monthsSpanned) month(s)."
                }
            )
        }

        // Regular custom interval (e.g. every 3 days). This needs more evidence
        // than the named rules: two gaps can line up by chance, so at least
        // three consecutive intervals must agree before it is even a candidate.
        if days.count >= 4 {
            let gaps = zip(days.dropFirst(), days).map { $0.value - $1.value }
            if let medianGap = median(gaps), medianGap > 1 {
                let consistent = gaps.count(where: { abs($0 - medianGap) <= 1 })
                let confidence = Double(consistent) / Double(gaps.count)
                candidates.append(
                    Candidate(rule: .everyNDays(medianGap), confidence: confidence * 0.95) { _ in
                        "Repeated about every \(medianGap) days (\(consistent) of \(gaps.count) intervals matched)."
                    }
                )
            }
        }

        return candidates.max(by: { $0.confidence < $1.confidence })
    }

    // MARK: - Small helpers

    private func weekday(of day: EpochDay) -> Weekday {
        let number = calendar.component(.weekday, from: calendar.date(from: day))
        return Weekday(rawValue: number) ?? .monday
    }

    private func dayOfMonth(of day: EpochDay) -> Int {
        calendar.component(.day, from: calendar.date(from: day))
    }

    private func monthDistance(from: EpochDay, to: EpochDay) -> Int {
        let components = calendar.dateComponents(
            [.month],
            from: calendar.date(from: from),
            to: calendar.date(from: to)
        )
        return components.month ?? 0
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
