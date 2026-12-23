import SwiftUI
import AppKit
import Domain
import Services

@MainActor
@Observable
final class UpcomingModel {
    /// First day of the month on screen.
    var month: EpochDay
    var selectedDay: EpochDay
    var agendas: [EpochDay: DayAgenda] = [:]
    var loads: [EpochDay: DayLoad] = [:]
    var unscheduledWithDeadline: [WorkTask] = []
    /// Backlog tasks with a deadline, on the day they are due.
    var deadlinesByDay: [EpochDay: [WorkTask]] = [:]
    var access: CalendarAccess = .notDetermined
    var isCalendarActive = false
    var calendars: [CalendarInfo] = []
    var isLoading = true

    init(today: EpochDay = EpochDay(0)) {
        month = today
        selectedDay = today
    }

    struct LoadKey: Hashable {
        var dataVersion: Int
        var month: EpochDay
    }

    /// The six weeks shown in the grid, starting on the calendar's first weekday.
    func gridDays(calendar: Calendar) -> [EpochDay] {
        let firstOfMonth = calendar.date(from: month)
        let weekday = calendar.component(.weekday, from: firstOfMonth)
        let leading = (weekday - calendar.firstWeekday + 7) % 7
        let start = month.adding(days: -leading)
        return (0..<42).map { start.adding(days: $0) }
    }

    func reload(_ app: AppModel, debounce: Duration = .milliseconds(120)) async {
        do {
            if !isLoading { try await Task.sleep(for: debounce) }
            let days = gridDays(calendar: app.calendar)
            guard let first = days.first, let last = days.last else { return }
            let service = app.environment.calendar
            let agendas = try await service.agendas(in: first...last)
            let loads = try await app.environment.insights.loads(for: agendas)
            let unscheduled = try await app.environment.queries.unscheduledWithDeadline()
            let access = await service.access()
            let active = await service.isActive()
            let calendars = active ? await service.calendars() : []
            try Task.checkCancellation()
            self.agendas = Dictionary(uniqueKeysWithValues: agendas.map { ($0.day, $0) })
            self.loads = loads
            unscheduledWithDeadline = unscheduled
            deadlinesByDay = Dictionary(grouping: unscheduled) { task in
                app.calendar.epochDay(for: task.dueAt ?? .distantPast)
            }
            self.access = access
            isCalendarActive = active
            self.calendars = calendars
        } catch is CancellationError {
            return
        } catch {
            app.present(error)
        }
        isLoading = false
    }

    /// Moves the grid by whole months, keeping the selection inside it.
    func showMonth(offset: Int, calendar: Calendar) {
        let date = calendar.date(from: month)
        guard let moved = calendar.date(byAdding: .month, value: offset, to: date),
              let start = calendar.dateInterval(of: .month, for: moved)?.start
        else { return }
        month = calendar.epochDay(for: start)
        selectedDay = month
    }

    func showToday(_ today: EpochDay, calendar: Calendar) {
        let date = calendar.date(from: today)
        if let start = calendar.dateInterval(of: .month, for: date)?.start {
            month = calendar.epochDay(for: start)
        }
        selectedDay = today
    }
}

/// Upcoming as a calendar: tasks and calendar events side by side, month by
/// month, with the day's clashes called out and meetings one click away from
/// becoming tasks.
struct UpcomingView: View {
    @Environment(AppModel.self) private var app
    @ViewState private var model: UpcomingModel

    init(model: UpcomingModel? = nil) {
        _model = ViewState(wrappedValue: model ?? UpcomingModel())
    }

    var body: some View {
        PageScaffold(
            title: "Upcoming",
            subtitle: monthTitle,
            toolbar: { toolbar }
        ) {
            if !model.isCalendarActive, !model.isLoading {
                ConnectCalendarCard(access: model.access) { await connectCalendar() }
            }

            Card {
                VStack(spacing: 10) {
                    MonthGrid(model: model) { day in select(day) }
                    CalendarLegend(showsEvents: model.isCalendarActive)
                }
            }

            if let overdue = overdueDeadlines, !overdue.isEmpty {
                Card(
                    "Deadlines already passed",
                    subtitle: "Due before this month and still not planned",
                    systemImage: "exclamationmark.bubble"
                ) {
                    TaskList(overdue) { task, _ in
                        Button("Plan") { app.send(.plan(on: app.today), to: task.id) }
                            .controlSize(.small)
                    }
                }
            }
        }
        .modifier(UpcomingSidePanel(model: model))
        .onAppear {
            if model.isLoading, app.router.upcomingDay == nil, model.selectedDay == EpochDay(0) { model.showToday(app.today, calendar: app.calendar) }
        }
        .task(id: UpcomingModel.LoadKey(dataVersion: app.dataVersion, month: model.month)) {
            await model.reload(app)
        }
        // The bell can ask for a day while this page is already open.
        .onChange(of: app.router.upcomingDay, initial: true) {
            guard let day = app.router.upcomingDay else { return }
            model.showToday(day, calendar: app.calendar)
            app.router.upcomingDay = nil
        }
    }

    /// Clicking a day opens its list on the right; clicking it again closes it.
    private func select(_ day: EpochDay) {
        if app.router.isDayPanelOpen, app.selectedTaskID == nil, model.selectedDay == day {
            app.router.isDayPanelOpen = false
        } else {
            model.selectedDay = day
            app.router.isDayPanelOpen = true
            app.selectedTaskID = nil
        }
    }

    /// Deadlines that fall before the grid — nowhere to show them on it.
    private var overdueDeadlines: [WorkTask]? {
        guard let first = model.gridDays(calendar: app.calendar).first else { return nil }
        return model.unscheduledWithDeadline.filter {
            app.calendar.epochDay(for: $0.dueAt ?? .distantPast) < first
        }
    }

    private var monthTitle: String {
        app.calendar.date(from: model.month).formatted(.dateTime.month(.wide).year())
    }

    @ViewBuilder
    private var toolbar: some View {
        HStack(spacing: 8) {
            if model.isCalendarActive {
                CalendarsMenu(calendars: model.calendars)
            }
            ControlGroup {
                Button {
                    model.showMonth(offset: -1, calendar: app.calendar)
                } label: {
                    Label("Previous month", systemImage: "chevron.left")
                }
                Button("Today") { model.showToday(app.today, calendar: app.calendar) }
                Button {
                    model.showMonth(offset: 1, calendar: app.calendar)
                } label: {
                    Label("Next month", systemImage: "chevron.right")
                }
            }
            .controlGroupStyle(.navigation)
            .labelStyle(.iconOnly)
            .fixedSize()
        }
    }

    private func connectCalendar() async {
        do {
            let access = try await app.environment.calendar.requestAccess()
            if access == .granted, !app.settings.calendarSyncEnabled {
                var settings = app.settings
                settings.calendarSyncEnabled = true
                let updated = settings
                _ = await app.perform { try await app.environment.updateSettings(updated) }
            }
            await app.calendarDidChange()
        } catch {
            app.present(error)
        }
    }
}

// MARK: - Month grid

private struct MonthGrid: View {
    @Environment(AppModel.self) private var app
    var model: UpcomingModel
    var onSelect: (EpochDay) -> Void
    /// Narrow columns (side panel open, small window) drop the times.
    @ViewState private var isCompact = false

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 6), count: 7)

    var body: some View {
        let days = model.gridDays(calendar: app.calendar)
        VStack(spacing: 6) {
            LazyVGrid(columns: columns, spacing: 6) {
                ForEach(weekdaySymbols, id: \.self) { symbol in
                    Text(symbol)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                }
            }
            LazyVGrid(columns: columns, spacing: 6) {
                ForEach(days, id: \.self) { day in
                    DayCell(
                        day: day,
                        agenda: model.agendas[day],
                        load: day >= app.today ? model.loads[day] : nil,
                        deadlines: model.deadlinesByDay[day] ?? [],
                        isInMonth: isInMonth(day),
                        isSelected: day == model.selectedDay && app.router.isDayPanelOpen,
                        isToday: day == app.today,
                        isCompact: isCompact
                    )
                    .onTapGesture { onSelect(day) }
                    .modifier(TaskDropTarget(day: day))
                }
            }
        }
        .onGeometryChange(for: Bool.self) { $0.size.width / 7 < 100 } action: { isCompact = $0 }
    }

    private var weekdaySymbols: [String] {
        let symbols = app.calendar.shortWeekdaySymbols
        let first = app.calendar.firstWeekday - 1
        return Array(symbols[first...] + symbols[..<first])
    }

    private func isInMonth(_ day: EpochDay) -> Bool {
        app.calendar.isDate(app.calendar.date(from: day), equalTo: app.calendar.date(from: model.month), toGranularity: .month)
    }
}

private struct DayCell: View {
    @Environment(AppModel.self) private var app
    var day: EpochDay
    var agenda: DayAgenda?
    var load: DayLoad?
    var deadlines: [WorkTask] = []
    var isInMonth: Bool
    var isSelected: Bool
    var isToday: Bool
    var isCompact = false

    private let maxRows = 3

    var body: some View {
        let rows = previewRows
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                Text(dayNumber)
                    .font(.callout.weight(isToday ? .bold : .medium))
                    .foregroundStyle(isToday ? Color.white : (isInMonth ? Color.primary : Color.secondary))
                    .frame(minWidth: 22, minHeight: 22)
                    .background(isToday ? Theme.accent : .clear, in: Circle())
                Spacer(minLength: 0)
                if let agenda, !agenda.pendingInvitations.isEmpty {
                    Image(systemName: "envelope.fill")
                        .font(.system(size: 9))
                        .foregroundStyle(Theme.informational)
                }
                if let agenda, !agenda.conflicts.isEmpty {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(Theme.warning)
                }
            }
            ForEach(rows.prefix(maxRows)) { row in
                row.view(compact: isCompact)
            }
            if rows.count > maxRows {
                Text("+\(rows.count - maxRows) more")
                    .lineLimit(1)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            if let load, load.level != .free { LoadBar(load: load) }
        }
        .padding(6)
        .frame(maxWidth: .infinity, minHeight: 92, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(isSelected ? Theme.accent.opacity(0.14) : Theme.subtleBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(isSelected ? Theme.accent.opacity(0.7) : Theme.hairline, lineWidth: isSelected ? 1.5 : 1)
        )
        .opacity(isInMonth ? 1 : 0.55)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
        .accessibilityAddTraits(.isButton)
    }

    private var dayNumber: String {
        String(app.calendar.component(.day, from: app.calendar.date(from: day)))
    }

    /// Events first in time order, then tasks — each drawn in its own style.
    /// Finished work folds into one "N done" line so open work stays visible.
    private var previewRows: [PreviewRow] {
        let due = deadlines.map(PreviewRow.deadline)
        guard let agenda else { return due }
        var rows: [PreviewRow] = agenda.allDayEvents.map { .event($0, time: nil) }
        for entry in agenda.entries {
            switch entry.item {
            case let .event(event):
                if entry.linkedTaskID == nil {
                    rows.append(.event(event, time: app.formattedMinutesOfDay(entry.startMinutes)))
                }
            case let .task(task):
                rows.append(.task(task, time: app.formattedMinutesOfDay(entry.startMinutes), conflict: entry.hasConflict))
            }
        }
        rows += agenda.unscheduledTasks.map { .task($0, time: nil, conflict: false) }
        rows += due
        let done = rows.filter(\.isCompletedTask).count
        let open = rows.filter { !$0.isCompletedTask }
        // What still matters comes first; finished work only fills spare room.
        return open.filter { !$0.isFinished } + open.filter(\.isFinished)
            + (done > 0 ? [.done(count: done)] : [])
    }

    private var accessibilityText: String {
        let date = app.formattedDate(day, style: .full)
        guard let agenda else {
            return deadlines.isEmpty ? date : "\(date), \(String(localized: "\(deadlines.count) deadlines"))"
        }
        var parts = [date]
        if !agenda.tasks.isEmpty { parts.append(formatTaskCount(agenda.tasks.count)) }
        if !agenda.events.isEmpty { parts.append(String(localized: "\(agenda.events.count) events")) }
        if !agenda.conflicts.isEmpty { parts.append(String(localized: "\(agenda.conflicts.count) conflicts")) }
        if let load, load.level != .free { parts.append(LoadBar(load: load).text) }
        if !deadlines.isEmpty { parts.append(String(localized: "\(deadlines.count) deadlines")) }
        return parts.joined(separator: ", ")
    }
}

/// One line in a day cell. Tasks are filled chips with a checkbox; events
/// are plain text behind a bar in their calendar's colour.
private enum PreviewRow: Identifiable {
    case task(WorkTask, time: String?, conflict: Bool)
    case event(CalendarEvent, time: String?)
    /// A Backlog task due this day that has no day of its own yet.
    case deadline(WorkTask)
    /// Completed tasks, folded into one line.
    case done(count: Int)

    var isFinished: Bool {
        switch self {
        case let .task(task, _, _): !task.status.isOpen
        case let .event(event, _): event.participation == .declined
        case .deadline: false
        case .done: true
        }
    }

    var isCompletedTask: Bool {
        if case let .task(task, _, _) = self { return task.status == .completed }
        return false
    }

    var id: String {
        switch self {
        case let .task(task, _, _): "t-\(task.id.rawValue)"
        case let .event(event, _): "e-\(event.id)"
        case let .deadline(task): "d-\(task.id.rawValue)"
        case .done: "done"
        }
    }

    @MainActor @ViewBuilder
    func view(compact: Bool) -> some View {
        switch self {
        case let .task(task, time, conflict):
            HStack(spacing: 3) {
                Image(systemName: task.status == .completed ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 8))
                if let time, !compact {
                    Text(time).monospacedDigit().foregroundStyle(.secondary).fixedSize()
                }
                Text(task.title).strikethrough(task.status == .completed)
                    .lineLimit(1)
            }
            .font(.system(size: 10, weight: .medium))
            .padding(.horizontal, 4)
            .padding(.vertical, 1.5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(task.priority.color.opacity(0.18), in: RoundedRectangle(cornerRadius: 4))
            .overlay(
                RoundedRectangle(cornerRadius: 4)
                    .strokeBorder(conflict ? Theme.warning : .clear, lineWidth: 1)
            )
            .opacity(task.status.isOpen ? 1 : 0.6)
            .draggableTask(task)
        case let .event(event, time):
            HStack(spacing: 3) {
                RoundedRectangle(cornerRadius: 1)
                    .fill(Color(hex: event.calendarColorHex))
                    .frame(width: 2.5, height: 11)
                if event.needsResponse {
                    Image(systemName: "envelope").font(.system(size: 8))
                }
                if let time, !compact {
                    Text(time).monospacedDigit().foregroundStyle(.secondary).fixedSize()
                }
                Text(event.title)
                    .strikethrough(event.participation == .declined)
                    .lineLimit(1)
            }
            .font(.system(size: 10))
            .foregroundStyle(event.participation == .declined ? Color.secondary : Color.primary)
            .frame(maxWidth: .infinity, alignment: .leading)
        case let .deadline(task):
            HStack(spacing: 3) {
                Image(systemName: "flag.fill").font(.system(size: 8))
                    .foregroundStyle(Theme.warning)
                Text(task.title).lineLimit(1)
            }
            .font(.system(size: 10, weight: .medium))
            .padding(.horizontal, 4)
            .padding(.vertical, 1.5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(
                RoundedRectangle(cornerRadius: 4)
                    .strokeBorder(Theme.warning.opacity(0.6), style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
            )
            .draggableTask(task)
        case let .done(count):
            HStack(spacing: 3) {
                Image(systemName: "checkmark.circle.fill").font(.system(size: 8))
                Text("\(count) done").lineLimit(1)
            }
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(Theme.success.opacity(0.8))
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// A task dragged onto a day moves there. Past days take nothing, and
/// calendar events cannot be dragged: Kynora only reads the calendar.
private struct TaskDropTarget: ViewModifier {
    @Environment(AppModel.self) private var app
    var day: EpochDay
    @ViewState private var isTargeted = false

    func body(content: Content) -> some View {
        content
            .overlay {
                if isTargeted, day >= app.today {
                    RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.accent, lineWidth: 2)
                }
            }
            .dropDestination(for: String.self) { items, _ in
                let ids = items.compactMap(TaskDrag.taskID)
                guard day >= app.today, !ids.isEmpty else { return false }
                Task { await app.run(BulkAction.plan(on: day), on: Set(ids)) }
                return true
            } isTargeted: { isTargeted = $0 }
    }
}

/// How a task travels in a drag, so other dropped text is never mistaken for one.
enum TaskDrag {
    private static let prefix = "kynora-task:"
    static func payload(_ id: TaskID) -> String { prefix + id.rawValue }
    static func taskID(_ text: String) -> TaskID? {
        text.hasPrefix(prefix) ? TaskID(rawValue: String(text.dropFirst(prefix.count))) : nil
    }
}

extension View {
    /// Open tasks can be dragged to another day.
    @ViewBuilder
    func draggableTask(_ task: WorkTask) -> some View {
        if task.status.isOpen { draggable(TaskDrag.payload(task.id)) } else { self }
    }
}

private struct CalendarLegend: View {
    var showsEvents: Bool

    var body: some View {
        HStack(spacing: 16) {
            Label {
                Text("Task")
            } icon: {
                RoundedRectangle(cornerRadius: 3).fill(Theme.accent.opacity(0.25)).frame(width: 14, height: 9)
            }
            if showsEvents {
                Label {
                    Text("Calendar event")
                } icon: {
                    RoundedRectangle(cornerRadius: 1).fill(Theme.informational).frame(width: 3, height: 11)
                }
                Label("Invitation", systemImage: "envelope")
            }
            Label("Conflict", systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(Theme.warning)
            Label("Deadline, not planned", systemImage: "flag.fill")
            Label {
                Text("Load: room, full, overloaded")
            } icon: {
                HStack(spacing: 2) {
                    ForEach([DayLoad.Level.light, .full, .overloaded], id: \.self) { Capsule().fill($0.color).frame(width: 7, height: 3) }
                }
            }
            Spacer(minLength: 0)
        }
        .lineLimit(1)
        .font(.caption)
        .foregroundStyle(.secondary)
    }
}

// MARK: - Side panel

/// The right-hand column of Upcoming. Clicking a day lists it here; clicking
/// a task in that list swaps in its details, with a way back to the day. The
/// calendar stays fully visible on the left the whole time.
///
/// A plain side column like `TaskDetailPanel`, not `.inspector`, for the same
/// reason: the inspector container swallows clicks on AppKit-backed controls.
private struct UpcomingSidePanel: ViewModifier {
    @Environment(AppModel.self) private var app
    var model: UpcomingModel

    func body(content: Content) -> some View {
        HStack(spacing: 0) {
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
            if app.selectedTaskID != nil || app.router.isDayPanelOpen {
                Divider()
                Group {
                    if let id = app.selectedTaskID {
                        VStack(spacing: 0) {
                            taskHeader
                            Divider()
                            TaskDetailView(taskID: id).id(id)
                        }
                    } else {
                        DayPanel(
                            day: model.selectedDay,
                            agenda: model.agendas[model.selectedDay],
                            deadlines: model.deadlinesByDay[model.selectedDay] ?? [],
                            showsEvents: model.isCalendarActive
                        )
                    }
                }
                .frame(width: 340)
                .frame(maxHeight: .infinity)
                .background(Color(nsColor: .windowBackgroundColor))
                .transition(.move(edge: .trailing))
            }
        }
        .animation(.snappy(duration: 0.2), value: app.router.isDayPanelOpen)
    }

    /// Back to the day the task was opened from, or close the panel.
    private var taskHeader: some View {
        HStack(spacing: 8) {
            if app.router.isDayPanelOpen {
                Button {
                    app.selectedTaskID = nil
                } label: {
                    Label(app.formattedDate(model.selectedDay, style: .medium), systemImage: "chevron.left")
                }
                .buttonStyle(.borderless)
                .help("Back to this day's list")
            }
            Spacer()
            Button {
                app.selectedTaskID = nil
                app.router.isDayPanelOpen = false
            } label: {
                Image(systemName: "xmark")
            }
            .buttonStyle(.borderless)
            .keyboardShortcut(.cancelAction)
            .accessibilityLabel("Close")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }
}

/// Everything on one day: clashes, all-day events, the timed schedule,
/// tasks without a time and deadlines that still need a day.
private struct DayPanel: View {
    @Environment(AppModel.self) private var app
    var day: EpochDay
    var agenda: DayAgenda?
    var deadlines: [WorkTask]
    var showsEvents: Bool

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let agenda {
                        if !agenda.conflicts.isEmpty {
                            ConflictList(conflicts: agenda.conflicts)
                        }

                        if !agenda.allDayEvents.isEmpty {
                            section("All day") {
                                ForEach(agenda.allDayEvents) { event in
                                    EventRow(event: event, timeText: String(localized: "All day"), hasConflict: false, linkedTaskID: nil)
                                }
                            }
                        }

                        if !agenda.entries.isEmpty {
                            section("Schedule") {
                                ForEach(agenda.entries) { entry in
                                    let time = "\(app.formattedMinutesOfDay(entry.startMinutes))–\(app.formattedMinutesOfDay(entry.endMinutes))"
                                    switch entry.item {
                                    case let .event(event):
                                        EventRow(event: event, timeText: time, hasConflict: entry.hasConflict, linkedTaskID: entry.linkedTaskID)
                                    case let .task(task):
                                        AgendaTaskRow(task: task, timeText: time, hasConflict: entry.hasConflict).draggableTask(task)
                                    }
                                }
                            }
                        }

                        if !agenda.unscheduledTasks.isEmpty {
                            section("Tasks without a time") {
                                ForEach(agenda.unscheduledTasks) { task in
                                    AgendaTaskRow(task: task, timeText: nil, hasConflict: false).draggableTask(task)
                                }
                            }
                        }
                    }

                    if !deadlines.isEmpty {
                        section("Due, not planned yet") {
                            ForEach(deadlines) { task in
                                DeadlineRow(task: task, day: day)
                            }
                        }
                    }

                    if isEmpty {
                        EmptyStateView(
                            systemImage: "calendar",
                            title: "Nothing on this day",
                            message: showsEvents
                                ? "No tasks or calendar events. Add a task for this day, or plan one from the Backlog."
                                : "No tasks planned. Add a task for this day, or plan one from the Backlog."
                        )
                        .frame(maxWidth: .infinity)
                    }
                }
                .padding(14)
            }
        }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(app.formattedDate(day, style: .full))
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Text(summary).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            if day >= app.today {
                Button {
                    app.openQuickAdd(on: day)
                } label: {
                    Image(systemName: "plus")
                }
                .buttonStyle(.borderless)
                .help("Add a task on this day")
                .accessibilityLabel("Add a task on this day")
            }
            Button {
                app.router.isDayPanelOpen = false
            } label: {
                Image(systemName: "xmark")
            }
            .buttonStyle(.borderless)
            .keyboardShortcut(.cancelAction)
            .accessibilityLabel("Close")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var isEmpty: Bool { (agenda?.isEmpty ?? true) && deadlines.isEmpty }

    private var summary: String {
        var parts: [String] = [formatTaskCount(agenda?.tasks.count ?? 0)]
        if showsEvents {
            parts.append(String(AttributedString(localized: "^[\(agenda?.events.count ?? 0) event](inflect: true)").characters))
        }
        if let conflicts = agenda?.conflicts.count, conflicts > 0 {
            parts.append(String(AttributedString(localized: "^[\(conflicts) conflict](inflect: true)").characters))
        }
        if !deadlines.isEmpty {
            parts.append(String(AttributedString(localized: "^[\(deadlines.count) deadline](inflect: true)").characters))
        }
        return parts.joined(separator: " · ")
    }

    private func section(_ title: LocalizedStringKey, @ViewBuilder rows: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            sectionHeader(title)
            rows()
        }
    }

    private func sectionHeader(_ title: LocalizedStringKey) -> some View {
        Text(title)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .textCase(.uppercase)
            .accessibilityAddTraits(.isHeader)
    }
}

private struct ConflictList: View {
    var conflicts: [AgendaConflict]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(conflicts) { conflict in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(Theme.warning)
                        .accessibilityHidden(true)
                    Text("“\(conflict.first.title)” and “\(conflict.second.title)” overlap by \(formatMinutes(conflict.overlapMinutes))")
                        .font(.callout)
                    Spacer(minLength: 0)
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.warning.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
    }
}

/// A Backlog task due on this day: plan it here, or open its details.
private struct DeadlineRow: View {
    @Environment(AppModel.self) private var app
    var task: WorkTask
    var day: EpochDay

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "flag.fill")
                .foregroundStyle(Theme.warning)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(task.title).font(.body.weight(.medium))
                HStack(spacing: 6) {
                    PriorityBadge(priority: task.priority, compact: true)
                    if let due = task.dueAt {
                        Text("Due \(app.formattedTime(due))").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            Spacer(minLength: 4)
            Button("Plan") {
                app.send(.plan(on: max(day, app.today)), to: task.id)
            }
            .controlSize(.small)
            .help("Plan it on this day")
        }
        .padding(8)
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(Theme.warning.opacity(0.5), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
        )
        .contentShape(Rectangle())
        .onTapGesture { app.selectedTaskID = task.id }
        .contextMenu { TaskContextMenu(task: task) }
    }
}

/// A meeting or other calendar event: calendar-coloured bar, no checkbox.
private struct EventRow: View {
    @Environment(AppModel.self) private var app
    var event: CalendarEvent
    var timeText: String
    var hasConflict: Bool
    var linkedTaskID: TaskID?

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            RoundedRectangle(cornerRadius: 2)
                .fill(Color(hex: event.calendarColorHex))
                .frame(width: 4)
                .frame(maxHeight: .infinity)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(timeText).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    if hasConflict {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(Theme.warning)
                            .accessibilityLabel("Conflict")
                    }
                }
                Text(event.title)
                    .font(.body.weight(.medium))
                    .strikethrough(event.participation == .declined)
                    .foregroundStyle(event.participation == .declined ? .secondary : .primary)
                HStack(spacing: 6) {
                    Label(event.calendarTitle, systemImage: "calendar")
                    if let location = event.location {
                        Label(location, systemImage: "mappin.and.ellipse").lineLimit(1)
                    }
                    if event.participation != .none {
                        Text(event.participation.title)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(participationColor.opacity(0.15), in: Capsule())
                            .foregroundStyle(participationColor)
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            if let linkedTaskID {
                Button {
                    app.selectedTaskID = linkedTaskID
                } label: {
                    Label("Added", systemImage: "checkmark.circle.fill")
                }
                .buttonStyle(.borderless)
                .foregroundStyle(Theme.success)
                .help("This event is already a task — show it")
            } else if event.participation != .declined {
                Button {
                    Task { await app.perform { _ = try await app.environment.tasks.addCalendarEvent(event) } }
                } label: {
                    Label("Add as task", systemImage: "plus.circle")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("Plan this event as a task so it counts in your day")
            }
        }
        .padding(.vertical, 4)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var participationColor: Color {
        switch event.participation {
        case .pending, .tentative: Theme.informational
        case .accepted: Theme.success
        case .declined, .none: .secondary
        }
    }
}

/// A task in the day agenda: checkbox, priority tint, opens the detail panel.
private struct AgendaTaskRow: View {
    @Environment(AppModel.self) private var app
    var task: WorkTask
    var timeText: String?
    var hasConflict: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            CompletionToggle(
                task: task,
                action: TaskCommand.toggleCompletion(task).map { command in
                    { app.send(command, to: task.id) }
                }
            )
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    if let timeText {
                        Text(timeText).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    if hasConflict {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(Theme.warning)
                            .accessibilityLabel("Conflict")
                    }
                    if task.calendarEventID != nil {
                        Image(systemName: "calendar")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .help("Added from your calendar")
                    }
                }
                Text(task.title)
                    .font(.body.weight(.medium))
                    .strikethrough(task.status == .completed)
                    .foregroundStyle(task.status.isOpen ? .primary : .secondary)
                HStack(spacing: 6) {
                    PriorityBadge(priority: task.priority, compact: true)
                    CategoryChip(category: app.category(task.categoryID), fallbackName: task.categoryNameSnapshot)
                    if let minutes = task.estimatedMinutes {
                        Text(formatMinutes(minutes)).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            Spacer(minLength: 0)
            if task.status.isOpen {
                // Start first; completing only comes once it has started.
                Button {
                    app.send(.startOrPause(task), to: task.id)
                } label: {
                    Image(systemName: task.status == .inProgress ? "pause.circle.fill" : "play.circle")
                        .font(.system(size: 17))
                        .foregroundStyle(task.status == .inProgress ? Theme.warning : Theme.accent)
                }
                .buttonStyle(.plain)
                .help(TaskCommand.startOrPause(task).title(for: task))
                .accessibilityLabel(TaskCommand.startOrPause(task).title(for: task))
            }
        }
        .padding(8)
        .background(task.priority.color.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(app.selectedTaskID == task.id ? Theme.accent : .clear, lineWidth: 1.5)
        )
        .contentShape(Rectangle())
        .onTapGesture { app.selectedTaskID = task.id }
        .contextMenu { TaskContextMenu(task: task) }
    }
}

// MARK: - Calendar connection

private struct ConnectCalendarCard: View {
    @Environment(AppModel.self) private var app
    var access: CalendarAccess
    var connect: () async -> Void

    var body: some View {
        Card {
            HStack(alignment: .center, spacing: 14) {
                Image(systemName: "calendar.badge.plus")
                    .font(.system(size: 26, weight: .light))
                    .foregroundStyle(.tint)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text("See your meetings next to your tasks").font(.headline)
                    Text(message).font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                action
            }
        }
    }

    private var message: String {
        switch access {
        case .notDetermined, .granted:
            String(localized: "Connect your calendars to show meetings and invitations, spot clashes with planned work, and add events as tasks. Kynora only reads them.")
        case .denied:
            String(localized: "Kynora isn't allowed to read your calendars. Turn it on in System Settings → Privacy & Security → Calendars.")
        case .restricted:
            String(localized: "Calendar access isn't available here (it needs the installed Kynora app, and may be blocked by your organisation).")
        }
    }

    @ViewBuilder
    private var action: some View {
        switch access {
        case .notDetermined, .granted:
            Button("Connect Calendar") { Task { await connect() } }
                .buttonStyle(.borderedProminent)
        case .denied:
            Button("Open System Settings") {
                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars") {
                    NSWorkspace.shared.open(url)
                }
            }
        case .restricted:
            EmptyView()
        }
    }
}

private struct CalendarsMenu: View {
    @Environment(AppModel.self) private var app
    var calendars: [CalendarInfo]

    var body: some View {
        Menu {
            ForEach(calendars) { info in
                Toggle(isOn: binding(for: info.id)) {
                    Text(info.sourceTitle.isEmpty ? info.title : "\(info.title) — \(info.sourceTitle)")
                }
            }
            Divider()
            Button("Stop showing calendar events") {
                var settings = app.settings
                settings.calendarSyncEnabled = false
                let updated = settings
                Task { await app.perform { try await app.environment.updateSettings(updated) } }
            }
        } label: {
            Label("Calendars", systemImage: "calendar")
        }
        .fixedSize()
    }

    private func binding(for id: String) -> Binding<Bool> {
        Binding(
            get: { !app.settings.hiddenCalendarIDs.contains(id) },
            set: { visible in
                var settings = app.settings
                if visible { settings.hiddenCalendarIDs.remove(id) } else { settings.hiddenCalendarIDs.insert(id) }
                let updated = settings
                Task { await app.perform { try await app.environment.updateSettings(updated) } }
            }
        )
    }
}
