import SwiftUI
import Domain
import Services

/// The bell, at the far right of the title bar on every page.
struct AttentionBell: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        @Bindable var router = app.router
        let count = app.attention.unseenCount

        Button {
            router.isAttentionPresented.toggle()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: count > 0 ? "bell.badge" : "bell")
                    .symbolRenderingMode(count > 0 ? .multicolor : .monochrome)
                if count > 0 {
                    Text("\(count)")
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(Theme.danger)
                }
            }
        }
        .help("Reminders")
        .accessibilityLabel(count > 0 ? "Reminders, \(count) new" : "Reminders")
        .popover(isPresented: $router.isAttentionPresented, arrowEdge: .bottom) {
            AttentionList().environment(app)
        }
    }
}

/// Puts the bell at the very end of the title bar. A toolbar item cannot do
/// that: a page's search field always goes after it.
@MainActor
enum BellAccessory {
    private static let identifier = NSUserInterfaceItemIdentifier("attention-bell")

    static func install(in window: NSWindow, app: AppModel) {
        guard !window.titlebarAccessoryViewControllers.contains(where: { $0.view.identifier == identifier }) else { return }
        let host = NSHostingView(rootView: AttentionBell()
            .buttonStyle(.borderless)
            .padding(.horizontal, 12)
            .frame(minWidth: 52, maxHeight: .infinity)
            .environment(app)
            .tint(Theme.accent))
        host.identifier = identifier
        host.frame.size = NSSize(width: 64, height: 28)
        let accessory = NSTitlebarAccessoryViewController()
        accessory.layoutAttribute = .trailing
        accessory.view = host
        window.addTitlebarAccessoryViewController(accessory)
    }
}

/// What needs the user now, grouped: task reminders, then work to plan today.
struct AttentionList: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let attention = app.attention
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Reminders").font(.headline)
                Spacer()
                if !attention.highlighted.isEmpty {
                    Button("Mark all as seen") { attention.markAllSeen() }
                        .buttonStyle(.link)
                        .font(.caption)
                }
            }
            .padding(14)
            Divider()

            if attention.count == 0 {
                ContentUnavailableView(
                    "All caught up",
                    systemImage: "checkmark.circle",
                    description: Text("Task reminders, work to plan today and calendar changes show up here.")
                )
                .frame(height: 190)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        section("Task reminders", .tasks)
                        section("To plan today", .planToday)
                        incoming
                    }
                    .padding(14)
                }
                .frame(maxHeight: 460)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(width: 390)
        .onAppear { attention.opened() }
        .task { await app.environment.calendarInbox.listOpened() }
    }

    @ViewBuilder
    private var incoming: some View {
        let items = app.attention.incoming
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Incoming events").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    if items.count > 1 {
                        Button("Ignore all") { Task { await app.perform { try await app.environment.calendarInbox.dismissAll() } } }
                            .buttonStyle(.link).font(.caption)
                    }
                }
                ForEach(items) { IncomingEventRow(item: $0) }
            }
        }
    }

    @ViewBuilder
    private func section(_ title: LocalizedStringKey, _ section: AttentionItem.Section) -> some View {
        let items = app.attention.items(in: section)
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    .accessibilityAddTraits(.isHeader)
                ForEach(items) { AttentionRow(item: $0) }
            }
        }
    }
}

/// A calendar change: what happened, when, and what can be done about it.
private struct IncomingEventRow: View {
    @Environment(AppModel.self) private var app
    var item: IncomingEvent

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            RoundedRectangle(cornerRadius: 2)
                .fill(Color(hex: item.calendar?.colorHex ?? Theme.Hex.blue))
                .frame(width: 4)
            VStack(alignment: .leading, spacing: 6) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).fontWeight(.medium).lineLimit(2)
                        .strikethrough(item.kind == .cancelled)
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                    if item.hasConflict {
                        Label("Clashes with something else", systemImage: "exclamationmark.triangle.fill")
                            .font(.caption).foregroundStyle(Theme.warning)
                    }
                }
                HStack(spacing: 6) { actions }.controlSize(.small)
            }
            Spacer(minLength: 0)
            if app.attention.highlighted.contains(item.id) {
                Circle().fill(Theme.accent).frame(width: 7, height: 7).padding(.top, 5).accessibilityLabel("New")
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(10)
        .background(Theme.subtleBackground, in: RoundedRectangle(cornerRadius: 8))
    }

    private var title: String {
        if case .newCalendar = item.kind { return String(localized: "New calendar: \(item.calendar?.title ?? "")") }
        return item.event?.title ?? String(localized: "A meeting")
    }

    private var detail: String {
        let calendarName = item.calendar?.title ?? ""
        switch item.kind {
        case .added: return "\(when(item.start)) · \(calendarName)"
        case let .moved(from):
            guard let from else { return String(localized: "Moved to \(when(item.start))") }
            return String(localized: "Moved from \(when(from)) to \(when(item.start))")
        case .cancelled: return String(localized: "Cancelled · was \(when(item.start))")
        case let .newCalendar(count):
            return String(AttributedString(localized: "^[\(count) event](inflect: true) now in Upcoming").characters)
        }
    }

    private func when(_ date: Date) -> String {
        let day = app.dayLabel(app.calendar.epochDay(for: date))
        return item.event?.isAllDay == true ? day : "\(day), \(app.formattedTime(date))"
    }

    @ViewBuilder
    private var actions: some View {
        switch item.kind {
        case .newCalendar:
            Button("Show") { open(app.today) }
            Button("Hide calendar") {
                guard let id = item.calendar?.id else { return }
                var settings = app.settings
                settings.hiddenCalendarIDs.insert(id)
                let updated = settings
                Task {
                    await app.perform { try await app.environment.updateSettings(updated) }
                    dismiss()
                }
            }
            Button("OK", action: dismiss)
        case .cancelled:
            Button("OK", action: dismiss)
        case .added, .moved:
            if item.kind == .added, let event = item.event, event.participation != .declined {
                Button("Add as task") { Task { await app.perform { _ = try await app.environment.tasks.addCalendarEvent(event) } } }
            }
            Button("Show") { open(app.calendar.epochDay(for: item.start)) }
            Button("Ignore", action: dismiss).help("Only leaves this list; the event stays in Upcoming")
        }
    }

    private func open(_ day: EpochDay) {
        app.router.isAttentionPresented = false
        app.showUpcoming(day)
    }

    private func dismiss() {
        let item = item
        Task { await app.perform { try await app.environment.calendarInbox.dismiss(item) } }
    }
}

private struct AttentionRow: View {
    @Environment(AppModel.self) private var app
    var item: AttentionItem

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbolName)
                .foregroundStyle(tint)
                .frame(width: 18)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                Button(action: open) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.task?.title ?? String(localized: "Today isn’t planned yet"))
                            .fontWeight(.medium)
                            .lineLimit(2)
                        Text(detail).font(.caption).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                HStack(spacing: 6) { actions }
                    .controlSize(.small)
            }
            if app.attention.highlighted.contains(item.id) {
                Circle().fill(Theme.accent).frame(width: 7, height: 7)
                    .padding(.top, 5)
                    .accessibilityLabel("New")
            }
        }
        .padding(10)
        .background(Theme.subtleBackground, in: RoundedRectangle(cornerRadius: 8))
    }

    @ViewBuilder
    private var actions: some View {
        if let task = item.task, item.kind.section == .tasks {
            ForEach(TaskCommand.actions(for: task), id: \.self) { command in
                Button(command.title(for: task)) {
                    // Behind the list, the running-limit question would be missed.
                    Task {
                        await app.run(command, on: task.id)
                        if app.pendingStart != nil { app.router.isAttentionPresented = false }
                    }
                }
            }
            snoozeButton
            if !task.status.hasStarted {
                Button("Tomorrow") { Task { await app.moveToTomorrow(task.id) } }
                    .help("Move to tomorrow")
            }
        } else {
            Button("Plan", action: open)
            if item.kind == .confirmPlan { snoozeButton }
        }
    }

    @ViewBuilder
    private var snoozeButton: some View {
        if let kind = item.kind.reminderKind {
            Button("Snooze") { Task { await app.snooze(kind, taskID: item.task?.id) } }
                .help("Remind me again in \(formatMinutes(app.settings.snoozeMinutes))")
        }
    }

    /// Reminders open the task; work to plan opens planning on it.
    private func open() {
        app.router.isAttentionPresented = false
        switch item.kind.section {
        case .tasks:
            if let task = item.task { app.show(task) }
        case .planToday:
            guard item.kind == .backlogDueToday, let task = item.task else {
                app.openPlanning(focusing: item.task?.id)
                return
            }
            // Planning it for today opens the sheet on it.
            app.send(.plan(on: app.today), to: task.id)
        }
    }

    private var detail: String {
        let task = item.task
        let start = task?.scheduledStartMinutes.map(app.formattedMinutesOfDay) ?? ""
        let due = task?.dueAt.map { date in
            app.calendar.epochDay(for: date) == app.today
                ? app.formattedTime(date)
                : "\(app.dayLabel(app.calendar.epochDay(for: date))), \(app.formattedTime(date))"
        } ?? ""
        return switch item.kind {
        case .overdue: String(localized: "Overdue since \(due)")
        case .overEstimate: String(localized: "Past its estimate of \(formatMinutes(task?.estimatedMinutes ?? 0))")
        case .leftRunning: String(localized: "Still running after your working day")
        case .missedStart: String(localized: "Planned for \(start), not started")
        case .deadlineSoon: String(localized: "Due \(due)")
        case .startDue: String(localized: "Starts at \(start)")
        case .confirmPlan: String(localized: "Pick what you’ll work on today")
        case .needsTime: String(localized: "Planned today without a time")
        case .backlogDueToday: String(localized: "In the Backlog, due today at \(due)")
        }
    }

    private var symbolName: String {
        switch item.kind {
        case .overdue: "exclamationmark.triangle.fill"
        case .overEstimate: "hourglass.bottomhalf.filled"
        case .leftRunning: "moon.zzz"
        case .missedStart: "clock.badge.exclamationmark"
        case .deadlineSoon: "flag.fill"
        case .startDue: "play.circle"
        case .confirmPlan: "sun.max"
        case .needsTime: "clock"
        case .backlogDueToday: "tray"
        }
    }

    private var tint: Color {
        switch item.kind {
        case .overdue: Theme.danger
        case .overEstimate, .leftRunning, .missedStart, .deadlineSoon: Theme.warning
        case .startDue, .confirmPlan: Theme.accent
        case .needsTime, .backlogDueToday: .secondary
        }
    }
}
