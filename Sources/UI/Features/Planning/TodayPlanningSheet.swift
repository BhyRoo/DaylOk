import SwiftUI
import Domain
import Services

@MainActor
@Observable
final class TodayPlanningModel {
    var proposal: TodayPlanProposal?
    var recommendations: [RecurrenceRecommendation] = []
    /// Open tasks on today's plan, in plan order.
    var planned: [WorkTask] = []
    var agenda: DayAgenda?
    var workload: Workload?
    var warnings: [PlanWarning] = []
    var plan: DailyPlan?
    var remainingCapacity: RemainingCapacity?
    var isLoading = true
    var carryOverReason = ""
    var sessions: [TaskID: [WorkSession]] = [:]
    var velocity: Velocity?

    func load(_ app: AppModel, day: EpochDay) async {
        do {
            let environment = app.environment
            let recommendations = try await environment.recurring.recommendations()
            let proposal = try await environment.planning.todayPlanProposal(for: day, recommendations: recommendations)
            let planned = try await environment.planning.tasks(on: day)
                .filter(\.status.isOpen)
                .sorted { $0.planOrder < $1.planOrder }
            let agenda = try await environment.calendar.agendas(in: day...day).first
            let result = try await environment.planning.workload(for: day)
            let plan = try await environment.planning.plan(for: day)
            let remaining = day == app.today ? try await environment.planning.remainingCapacityToday() : nil
            let sessions = try await environment.tasks.sessions(for: planned.map(\.id))
            let velocity = try await environment.planning.velocity(for: day)
            try Task.checkCancellation()

            self.sessions = sessions
            self.velocity = velocity

            self.recommendations = recommendations
            self.proposal = proposal
            self.planned = planned
            self.agenda = agenda
            workload = result.workload
            warnings = result.warnings
            self.plan = plan
            remainingCapacity = remaining
        } catch is CancellationError {
            return
        } catch {
            app.present(error)
        }
        isLoading = false
    }
}

/// Plan the day in one sheet: pick work from the review buckets on the left,
/// and give each task its time against the day's Gantt — tasks and meetings
/// together — on the right.
///
/// Opens from the Today page, and on its own whenever a task is moved into
/// today, with that task highlighted so its time can be chosen right away.
/// Every change is saved immediately; confirming records that the day is
/// planned, which is what turns the Today page into the workload.
struct TodayPlanningSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @ViewState private var model = TodayPlanningModel()
    @ViewState private var tab: DayTab = .plan
    @ViewState private var pickedTaskID: TaskID?
    var request: PlanningRequest

    private var day: EpochDay { app.today }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            HStack(spacing: 0) {
                candidates
                    .frame(width: 400)
                Divider()
                dayColumn
                    .frame(maxWidth: .infinity)
            }
            Divider()
            footer
        }
        .frame(minWidth: 1100, idealWidth: 1180, minHeight: 720, idealHeight: 780)
        .background(Color(nsColor: .windowBackgroundColor))
        .task(id: app.dataVersion) { await model.load(app, day: day) }
        .onAppear { if request.showsGantt { tab = .gantt } }
    }

    // MARK: - Header & footer

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Plan today").font(.system(size: 22, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                Text(app.formattedDate(day, style: .full)).font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            if let capacity = model.remainingCapacity, capacity.hasWorkdayStarted {
                Label(
                    capacity.hasWorkdayEnded
                        ? String(localized: "The workday has ended")
                        : String(localized: "\(formatMinutes(capacity.remainingMinutes)) left today"),
                    systemImage: capacity.hasWorkdayEnded ? "moon.zzz" : "clock"
                )
                .font(.callout)
                .foregroundStyle(.secondary)
            }
            WorkingHoursButton(day: day, plan: model.plan)
                .padding(.leading, 8)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }

    private var footer: some View {
        HStack(spacing: 10) {
            Image(systemName: "checkmark.icloud")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text("Changes are saved as you go.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            Button("Close") { dismiss() }
                .keyboardShortcut(.cancelAction)
            Button {
                Task {
                    let confirmed = await app.perform {
                        _ = try await app.environment.planning.confirmPlan(day: app.today)
                    }
                    if confirmed {
                        app.destination = .today
                        dismiss()
                    }
                }
            } label: {
                Label(model.plan?.isConfirmed == true ? "Re-confirm plan" : "Confirm plan", systemImage: "checkmark.seal")
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
            .disabled(model.planned.isEmpty && model.plan?.isConfirmed != true)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }

    // MARK: - Left: what could go into today

    private var candidates: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if let proposal = model.proposal {
                    if proposal.suggestionCount == 0 {
                        EmptyStateView(
                            systemImage: "checkmark.circle",
                            title: "Nothing waiting",
                            message: "No carried-over work, deadlines or Backlog items. Capture something with ⌘N."
                        )
                    }
                    bucket(
                        "Carried over & ongoing",
                        subtitle: "Unfinished or still in progress from earlier days",
                        symbol: "arrow.uturn.forward",
                        tasks: proposal.carriedOver,
                        showsCarryOverReason: true
                    )
                    bucket("Due today", subtitle: "Deadlines that land today", symbol: "flag", tasks: proposal.dueToday)
                    bucket("High priority", subtitle: "Critical and high work with no day yet", symbol: "flame", tasks: proposal.highPriority)
                    bucket("Recurring today", subtitle: "From your recurring rules", symbol: "repeat", tasks: proposal.recurringDue)
                    bucket("From your Backlog", subtitle: "Captured, not scheduled yet", symbol: "tray", tasks: proposal.fromBacklog)
                    bucket("Upcoming deadlines", subtitle: "Due within the next seven days", symbol: "calendar.badge.clock", tasks: proposal.upcomingDeadlines)
                    recommendations
                } else if model.isLoading {
                    ProgressView().frame(maxWidth: .infinity).padding(40)
                }
            }
            .padding(16)
        }
        .background(Theme.subtleBackground)
    }

    @ViewBuilder
    private func bucket(
        _ title: LocalizedStringKey,
        subtitle: LocalizedStringKey,
        symbol: String,
        tasks: [WorkTask],
        showsCarryOverReason: Bool = false
    ) -> some View {
        // Recurring copies are already dated today; they still show here so
        // the user decides, but not once they are on the plan.
        let plannedIDs = Set(model.planned.map(\.id))
        let waiting = tasks.filter { !plannedIDs.contains($0.id) }
        if !waiting.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline) {
                    Label(title, systemImage: symbol).font(.headline)
                    Spacer()
                    Button("Add all") { add(waiting.map(\.id)) }
                        .buttonStyle(.link)
                        .font(.caption)
                }
                Text(subtitle).font(.caption).foregroundStyle(.secondary)
                if showsCarryOverReason {
                    TextField("Reason for the delay (optional)", text: Binding(
                        get: { model.carryOverReason },
                        set: { model.carryOverReason = $0 }
                    ))
                    .textFieldStyle(.roundedBorder)
                    .font(.caption)
                }
                VStack(spacing: 6) {
                    ForEach(waiting) { task in
                        CandidateRow(task: task) { add([task.id], focus: task.id) }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var recommendations: some View {
        if !model.recommendations.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Label("Recurring work we noticed", systemImage: "sparkles").font(.headline)
                ForEach(model.recommendations) { recommendation in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(recommendation.representativeTitle).font(.callout.weight(.medium))
                        Text("\(recommendation.rule.title) · \(formatPercent(recommendation.confidence)) confidence")
                            .font(.caption).foregroundStyle(.secondary)
                        HStack {
                            Button("Not now") {
                                Task { await app.perform { try await app.environment.recurring.dismiss(recommendation) } }
                            }
                            Button("Make recurring") {
                                Task { await app.perform { _ = try await app.environment.recurring.accept(recommendation) } }
                            }
                            .buttonStyle(.borderedProminent)
                        }
                        .controlSize(.small)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.cardBackground, in: RoundedRectangle(cornerRadius: 8))
                }
            }
        }
    }

    // MARK: - Right: the day

    /// The two views of the day: the plan (what, when, how long) and the
    /// Gantt (plan against actual, meetings included).
    enum DayTab: String, CaseIterable, Identifiable {
        case plan
        case gantt

        var id: String { rawValue }

        var title: LocalizedStringKey {
            switch self {
            case .plan: "Today's plan"
            case .gantt: "Today's Gantt"
            }
        }

        var symbol: String {
            switch self {
            case .plan: "checklist"
            case .gantt: "chart.bar.doc.horizontal"
            }
        }
    }

    private var dayColumn: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Picker("View", selection: $tab) {
                    ForEach(DayTab.allCases) { tab in
                        Label(tab.title, systemImage: tab.symbol).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                Spacer()
                if let velocity = model.velocity {
                    Text(pointsSummary(velocity))
                        .font(.caption)
                        .foregroundStyle(velocity.days > 0 && Double(velocity.plannedToday) > velocity.pointsPerDay * 1.2 ? Theme.warning : .secondary)
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 14)
            .padding(.bottom, 10)

            if tab == .gantt {
                // The Gantt takes the whole column; its rows scroll inside it.
                VStack(alignment: .leading, spacing: 12) { ganttTab }
                    .frame(maxHeight: .infinity, alignment: .top)
                    .padding(.horizontal, 20)
                    .padding(.bottom, 16)
            } else {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) { planTab }
                    .padding(.horizontal, 20)
                    .padding(.bottom, 20)
                }
                .onChange(of: model.planned.map(\.id)) {
                    if tab == .plan, let focus = highlighted { proxy.scrollTo(focus, anchor: .center) }
                }
                // The plan is rebuilt each time its tab opens (the Gantt
                // replaces it), so scroll to the picked task on appear.
                .onAppear {
                    guard let focus = highlighted else { return }
                    // Wait for the plan rows to exist before scrolling to one.
                    DispatchQueue.main.async { withAnimation { proxy.scrollTo(focus, anchor: .center) } }
                }
            }
            }
        }
    }

    /// The task to highlight: the one this sheet was opened for, or the one
    /// last picked on the Gantt.
    private var highlighted: TaskID? { pickedTaskID ?? request.focusTaskID }

    // MARK: Plan tab

    @ViewBuilder
    private var planTab: some View {
        if let focus = request.focusTaskID,
           let task = model.planned.first(where: { $0.id == focus }),
           task.scheduledStartMinutes == nil {
            Label("“\(task.title)” is on today — pick a time for it below.", systemImage: "hand.point.down")
                .font(.callout.weight(.medium))
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
        }

        if let workload = model.workload {
            VStack(alignment: .leading, spacing: 8) {
                WorkloadMeter(workload: workload)
                let otherWarnings = model.warnings.filter { $0.kind != .scheduleConflict }
                if !otherWarnings.isEmpty { WarningList(warnings: otherWarnings) }
                if let count = model.agenda?.conflicts.count, count > 0 {
                    Button {
                        tab = .gantt
                    } label: {
                        Label(
                            String(AttributedString(localized: "^[\(count) overlap](inflect: true) on today's timeline — see the Gantt").characters),
                            systemImage: "exclamationmark.triangle.fill"
                        )
                    }
                    .buttonStyle(.link)
                    .foregroundStyle(Theme.warning)
                    .font(.caption)
                }
            }
        }

        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("\(model.planned.count) on today").font(.caption).foregroundStyle(.secondary)
                Spacer()
                if !unscheduled.isEmpty {
                    Button("Fit all into free time") { fitAll() }
                        .buttonStyle(.link)
                        .font(.caption)
                        .help("Give every task without a time the next free slot that fits it")
                }
            }
            if model.planned.isEmpty {
                Text("Nothing on today yet. Add work from the left.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 8)
            }
            ForEach(Array(model.planned.enumerated()), id: \.element.id) { index, task in
                PlannedRow(
                    task: task,
                    isFocused: task.id == highlighted,
                    isFirst: index == 0,
                    isLast: index == model.planned.count - 1,
                    suggestions: suggestions(for: task),
                    dayStartMinutes: window.range.lowerBound,
                    hasConflict: hasConflict(task),
                    move: { move(task, by: $0) }
                )
                .id(task.id)
            }
        }
    }

    // MARK: Gantt tab

    @ViewBuilder
    private var ganttTab: some View {
        GanttChartView(
            rows: DayGanttBuilder(calendar: app.calendar, defaultEstimateMinutes: app.settings.defaultEstimateMinutes)
                .rows(
                    day: day,
                    tasks: model.planned,
                    sessions: model.sessions,
                    events: model.agenda?.ganttEvents ?? [],
                    now: app.environment.timeSource.now
                ),
            now: app.environment.timeSource.now,
            calendar: app.calendar,
            hours: app.workingHours(model.plan),
            selectedTaskID: highlighted,
            fillsHeight: true,
            onSelect: { id in
                // Picking a row on the Gantt opens it on the plan, where its
                // time and length are set.
                pickedTaskID = id
                tab = .plan
            }
        )
        if let agenda = model.agenda, !agenda.conflicts.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(agenda.conflicts) { conflict in
                    Label(
                        "“\(conflict.first.title)” and “\(conflict.second.title)” overlap by \(formatMinutes(conflict.overlapMinutes))",
                        systemImage: "exclamationmark.triangle.fill"
                    )
                    .font(.caption)
                    .foregroundStyle(Theme.warning)
                }
            }
        }
        Text("Click a row to set its time on the plan.")
            .font(.caption)
            .foregroundStyle(.secondary)
    }

    /// "13 pt planned · velocity 9.4 pt/day" — a nudge when the plan is far
    /// above what the user usually gets done.
    private func pointsSummary(_ velocity: Velocity) -> String {
        let planned = String(localized: "\(velocity.plannedToday) pt planned")
        guard velocity.days > 0 else { return planned }
        let pace = velocity.pointsPerDay.formatted(.number.precision(.fractionLength(1)))
        return String(localized: "\(planned) · your velocity \(pace) pt/day")
    }

    private var unscheduled: [WorkTask] { model.planned.filter { $0.scheduledStartMinutes == nil } }

    private func hasConflict(_ task: WorkTask) -> Bool {
        model.agenda?.entries.first { $0.id == AgendaItem.task(task).id }?.hasConflict ?? false
    }

    // MARK: - Time suggestions

    /// The working day as a window, starting no earlier than now.
    private var window: (range: Range<Int>, notBefore: Int) {
        let hours = app.workingHours(model.plan)
        let start = hours.startMinutes
        let end = hours.latestEndMinutes
        let now = app.calendar.minutesFromMidnight(app.environment.timeSource.now)
        // Round "now" up to the next quarter hour.
        let notBefore = max(start, ((now + 14) / 15) * 15)
        return (start..<end, notBefore)
    }

    private func suggestions(for task: WorkTask) -> [Int] {
        guard let agenda = model.agenda else { return [] }
        let duration = task.plannedMinutes(default: app.settings.defaultEstimateMinutes)
        let busy = agenda.busyIntervals(excluding: task.id)
        let lower = window.notBefore
        guard lower < window.range.upperBound else { return [] }
        return ScheduleGapFinder.gaps(busy: busy, within: lower..<window.range.upperBound, minimumLength: duration)
            .prefix(6)
            .map(\.lowerBound)
    }

    // MARK: - Actions

    private func add(_ ids: [TaskID], focus: TaskID? = nil) {
        let reason = model.carryOverReason.trimmingCharacters(in: .whitespaces)
        let day = day
        Task {
            await app.perform {
                for id in ids {
                    _ = try await app.environment.planning.addToPlan(id, day: day, reason: reason.isEmpty ? nil : reason)
                }
            }
        }
    }

    /// Places every task without a time into the next free slot that fits,
    /// in plan order, around meetings and already-timed work.
    private func fitAll() {
        guard var busy = model.agenda?.busyIntervals() else { return }
        var placements: [(TaskID, Int)] = []
        for task in unscheduled {
            let duration = task.plannedMinutes(default: app.settings.defaultEstimateMinutes)
            guard let start = ScheduleGapFinder.firstFit(
                duration: duration, busy: busy, within: window.range, notBefore: window.notBefore
            ) else { continue }
            placements.append((task.id, start))
            busy.append((start, start + duration))
        }
        guard !placements.isEmpty else { return }
        let chosen = placements
        Task {
            await app.perform {
                for (id, start) in chosen {
                    try await app.environment.planning.setScheduledStart(id, minutes: start)
                }
            }
        }
    }

    private func move(_ task: WorkTask, by offset: Int) {
        guard let index = model.planned.firstIndex(where: { $0.id == task.id }) else { return }
        var ordered = model.planned
        let target = index + offset
        guard ordered.indices.contains(target) else { return }
        ordered.swapAt(index, target)
        let ids = ordered.map(\.id)
        let day = day
        Task { await app.perform { try await app.environment.planning.reorder(ids, on: day) } }
    }
}

// MARK: - Rows

/// A task that could go into today.
private struct CandidateRow: View {
    @Environment(AppModel.self) private var app
    var task: WorkTask
    var add: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text(task.title).font(.callout.weight(.medium)).lineLimit(2)
                HStack(spacing: 6) {
                    PriorityBadge(priority: task.priority, compact: true)
                    CategoryChip(category: app.category(task.categoryID), fallbackName: task.categoryNameSnapshot)
                    Text(formatMinutes(task.plannedMinutes(default: app.settings.defaultEstimateMinutes)))
                    if let note = origin {
                        Text(note).foregroundStyle(Theme.warning)
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer(minLength: 6)
            Button(action: add) {
                Image(systemName: "plus.circle.fill").font(.system(size: 18))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.tint)
            .help("Add to today")
            .accessibilityLabel("Add \(task.title) to today")
        }
        .padding(10)
        .background(Theme.cardBackground, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.hairline))
    }

    /// Where carried-over or running work comes from.
    private var origin: String? {
        var parts: [String] = []
        if task.status == .inProgress { parts.append(String(localized: "in progress")) }
        if task.status == .paused { parts.append(String(localized: "paused")) }
        if let day = task.plannedDay, day < app.today {
            parts.append(String(localized: "from \(app.dayLabel(day))"))
        }
        if task.carriedOverCount > 0 { parts.append(String(localized: "carried \(task.carriedOverCount)×")) }
        if let due = task.dueAt, task.plannedDay == nil || task.plannedDay != app.today {
            parts.append(String(localized: "due \(app.dayLabel(app.calendar.epochDay(for: due)))"))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

/// A task on today's plan: its time, its length, its place in the order.
private struct PlannedRow: View {
    @Environment(AppModel.self) private var app
    var task: WorkTask
    var isFocused: Bool
    var isFirst: Bool
    var isLast: Bool
    var suggestions: [Int]
    /// Where "Choose a time…" starts when there is no better guess.
    var dayStartMinutes: Int
    var hasConflict: Bool
    var move: (Int) -> Void

    @ViewState private var isPickingTime = false
    @ViewState private var pickedTime = Date()

    private var duration: Int { task.plannedMinutes(default: app.settings.defaultEstimateMinutes) }

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(task.title).font(.body.weight(.medium)).lineLimit(1)
                    if hasConflict {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(Theme.warning)
                            .help("Overlaps something else on today's timeline")
                            .accessibilityLabel("Conflict")
                    }
                }
                HStack(spacing: 6) {
                    PriorityBadge(priority: task.priority, compact: true)
                    CategoryChip(category: app.category(task.categoryID), fallbackName: task.categoryNameSnapshot)
                }
            }
            Spacer(minLength: 8)
            timeMenu
            durationMenu
            pointsMenu
            HStack(spacing: 2) {
                iconButton("chevron.up", help: "Move up") { move(-1) }.disabled(isFirst)
                iconButton("chevron.down", help: "Move down") { move(1) }.disabled(isLast)
                iconButton("minus.circle", help: "Remove from today") { app.send(.removeFromPlan, to: task.id) }
            }
            .foregroundStyle(.secondary)
        }
        .padding(10)
        .background(Theme.cardBackground, in: RoundedRectangle(cornerRadius: 8))
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(isFocused ? Color.accentColor : Theme.hairline, lineWidth: isFocused ? 2 : 1)
        )
    }

    private var timeMenu: some View {
        Menu {
            if !suggestions.isEmpty {
                Section("Free time that fits \(formatMinutes(duration))") {
                    ForEach(suggestions, id: \.self) { start in
                        Button("\(app.formattedMinutesOfDay(start)) – \(app.formattedMinutesOfDay(start + duration))") {
                            setStart(start)
                        }
                    }
                }
            } else {
                Text("No free slot left today for \(formatMinutes(duration))")
            }
            Divider()
            Button("Choose a time…") {
                pickedTime = app.calendar.date(
                    day: app.today,
                    minutesFromMidnight: task.scheduledStartMinutes ?? suggestions.first ?? dayStartMinutes
                )
                isPickingTime = true
            }
            if task.scheduledStartMinutes != nil {
                Button("No set time") { setStart(nil) }
            }
        } label: {
            Label(
                task.scheduledStartMinutes.map { app.formattedMinutesOfDay($0) } ?? String(localized: "Set time"),
                systemImage: "clock"
            )
            .monospacedDigit()
        }
        .fixedSize()
        .popover(isPresented: $isPickingTime) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Start “\(task.title)” at").font(.headline)
                DatePicker("Start", selection: $pickedTime, displayedComponents: .hourAndMinute)
                    .labelsHidden()
                    .datePickerStyle(.stepperField)
                HStack {
                    Spacer()
                    Button("Cancel") { isPickingTime = false }
                    Button("Set") {
                        setStart(app.calendar.minutesFromMidnight(pickedTime))
                        isPickingTime = false
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                }
            }
            .padding(14)
            .frame(width: 260)
        }
    }

    private var durationMenu: some View {
        Menu {
            ForEach([15, 30, 45, 60, 90, 120, 180, 240], id: \.self) { minutes in
                Button(formatMinutes(minutes)) { setEstimate(minutes) }
            }
        } label: {
            Label(formatMinutes(duration), systemImage: "hourglass")
        }
        .fixedSize()
        .help("How long it should take")
    }

    private var pointsMenu: some View {
        Menu {
            ForEach([1, 2, 3, 5, 8, 13], id: \.self) { points in
                Button("\(points) pt") { setPoints(points) }
            }
            if task.points != nil {
                Divider()
                Button("No points") { setPoints(nil) }
            }
        } label: {
            Label(task.points.map { "\($0) pt" } ?? String(localized: "Points"), systemImage: "star")
        }
        .fixedSize()
        .help("Weight of the task in story points — completed points make up your velocity")
    }

    private func setPoints(_ points: Int?) {
        let id = task.id
        Task { await app.perform { _ = try await app.environment.tasks.edit(id, TaskPatch(points: .some(points))) } }
    }

    private func iconButton(_ symbol: String, help: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol) }
            .buttonStyle(.plain)
            .help(help)
            .accessibilityLabel(help)
    }

    private func setStart(_ minutes: Int?) {
        let id = task.id
        Task { await app.perform { try await app.environment.planning.setScheduledStart(id, minutes: minutes) } }
    }

    private func setEstimate(_ minutes: Int) {
        let id = task.id
        Task { await app.perform { try await app.environment.planning.setEstimate(id, minutes: minutes) } }
    }
}
