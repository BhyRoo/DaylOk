import SwiftUI
import Domain
import Services

@MainActor
@Observable
final class HabitsModel {
    var active: [HabitProgress] = []
    var archived: [Habit] = []
    var isLoading = true

    func load(_ app: AppModel) async {
        do {
            let all = try await app.environment.habits.progress(includeArchived: true)
            try Task.checkCancellation()
            active = all.filter { $0.habit.archivedAt == nil }
            archived = all.map(\.habit).filter { $0.archivedAt != nil }
        } catch is CancellationError {
            return
        } catch {
            app.present(error)
        }
        isLoading = false
    }
}

/// Habits with a check for each of the last seven days, the streak and the
/// month so far.
struct HabitsView: View {
    @Environment(AppModel.self) private var app
    @ViewState private var model = HabitsModel()
    @ViewState private var editing: Habit?
    @ViewState private var deleting: Habit?

    var body: some View {
        PageScaffold(title: "Habits", subtitle: subtitle, toolbar: {
            Button("New Habit", systemImage: "plus") { editing = Habit(title: "", startDay: app.today) }
        }) {
            if model.active.isEmpty, !model.isLoading {
                Card {
                    EmptyStateView(
                        systemImage: "leaf", title: "Grow a little every day",
                        message: "Habits are small things you repeat. Tick them here and keep the streak going; they never count against your day’s capacity.",
                        actionTitle: "Add a habit", action: { editing = Habit(title: "", startDay: app.today) }
                    )
                }
            }
            if !model.active.isEmpty {
                Card("This week", systemImage: "leaf") {
                    VStack(spacing: 0) {
                        header
                        ForEach(model.active) { progress in
                            Divider().opacity(0.5)
                            row(progress)
                        }
                    }
                }
                Card("This month", subtitle: "How often you did what you planned so far", systemImage: "calendar") {
                    VStack(spacing: 10) {
                        ForEach(model.active) { progress in month(progress) }
                    }
                }
            }
            if !model.archived.isEmpty {
                Card("Archived", systemImage: "archivebox") {
                    ForEach(model.archived) { habit in
                        HStack {
                            Text(habit.title).foregroundStyle(.secondary)
                            Spacer()
                            Button("Restore") { run { try await $0.setArchived(false, habit) } }.controlSize(.small)
                            Button("Delete…", role: .destructive) { deleting = habit }.controlSize(.small)
                        }
                    }
                }
            }
        }
        .task(id: app.dataVersion) { await model.load(app) }
        .sheet(item: $editing) { habit in
            HabitEditor(habit: habit, isNew: !model.active.contains { $0.id == habit.id }).environment(app)
        }
        .alert("Delete “\(deleting?.title ?? "")”?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { habit in
            Button("Delete", role: .destructive) { run { try await $0.delete(habit.id) } }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Its history and streak are deleted too. This cannot be undone.")
        }
    }

    private var subtitle: String {
        let due = model.active.filter(\.statistics.isDueToday)
        guard !due.isEmpty else { return "Track Your Day. Grow Every Day." }
        return String(localized: "\(due.count(where: \.statistics.isDoneToday)) of \(due.count) done today")
    }

    private var days: [EpochDay] { (0..<7).map { app.today.adding(days: $0 - 6) } }

    private var header: some View {
        HStack(spacing: 0) {
            Spacer()
            ForEach(days, id: \.self) { day in
                let date = app.calendar.date(from: day)
                VStack(spacing: 1) {
                    Text(date.formatted(.dateTime.weekday(.abbreviated)))
                    Text("\(app.calendar.component(.day, from: date))").fontWeight(day == app.today ? .bold : .regular)
                }
                .font(.caption)
                .foregroundStyle(day == app.today ? Theme.accent : .secondary)
                .frame(width: 40)
            }
            Text("Streak").font(.caption).foregroundStyle(.secondary).frame(width: 90, alignment: .trailing)
        }
        .padding(.bottom, 6)
    }

    private func row(_ progress: HabitProgress) -> some View {
        let habit = progress.habit
        let color = Color(hex: habit.colorHex)
        return HStack(spacing: 0) {
            Image(systemName: habit.symbolName).foregroundStyle(color).frame(width: 24).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(habit.title).fontWeight(.medium).lineLimit(1)
                Text(habit.schedule.title).font(.caption).foregroundStyle(.secondary)
            }
            .padding(.leading, 8)
            Spacer(minLength: 8)
            ForEach(days, id: \.self) { day in
                let isDone = progress.checkedDays.contains(day)
                Button {
                    run { try await $0.setChecked(!isDone, habit.id, on: day) }
                } label: {
                    Image(systemName: isDone ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 20))
                        .foregroundStyle(isDone ? color : Color.secondary.opacity(day == app.today ? 0.8 : 0.35))
                        .frame(width: 40, height: 34)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(habit.title), \(app.formattedDate(day))")
                .accessibilityValue(isDone ? "Done" : "Not done")
            }
            VStack(alignment: .trailing, spacing: 1) {
                Label(habit.schedule.streakText(progress.statistics.currentStreak), systemImage: "flame.fill")
                    .foregroundStyle(progress.statistics.currentStreak > 0 ? Theme.warning : .secondary)
                Text("Best \(progress.statistics.longestStreak)").foregroundStyle(.secondary)
            }
            .font(.caption)
            .frame(width: 90, alignment: .trailing)
        }
        .padding(.vertical, 8)
        .contentShape(Rectangle())
        .contextMenu {
            Button("Edit…") { editing = habit }
            Button("Archive") { run { try await $0.setArchived(true, habit) } }
            Divider()
            Button("Delete…", role: .destructive) { deleting = habit }
        }
    }

    private func month(_ progress: HabitProgress) -> some View {
        HStack(spacing: 12) {
            Text(progress.habit.title).lineLimit(1).frame(width: 180, alignment: .leading)
            ProgressView(value: progress.statistics.monthRate).tint(Color(hex: progress.habit.colorHex))
            Text("\(progress.statistics.doneThisMonth) of \(progress.statistics.expectedThisMonth)")
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary).frame(width: 70, alignment: .trailing)
            Button("Edit") { editing = progress.habit }.controlSize(.small)
        }
        .accessibilityElement(children: .contain)
    }

    private func run(_ operation: @escaping @Sendable (HabitService) async throws -> Void) {
        let service = app.environment.habits
        Task { await app.perform { try await operation(service) } }
    }
}

extension Habit.Schedule {
    var title: String {
        switch self {
        case let .days(days) where days.count == 7: String(localized: "Every day")
        case let .days(days) where days == Weekday.workdays: String(localized: "Weekdays")
        case let .days(days): days.sorted().map(\.shortName).joined(separator: ", ")
        case let .weekly(times): times == 1 ? String(localized: "Once a week") : String(localized: "\(times) times a week")
        }
    }

    func streakText(_ count: Int) -> String {
        if case .weekly = self { return String(AttributedString(localized: "^[\(count) week](inflect: true)").characters) }
        return String(AttributedString(localized: "^[\(count) day](inflect: true)").characters)
    }
}

struct HabitEditor: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @ViewState var habit: Habit
    var isNew: Bool

    private static let symbols = ["leaf", "book", "figure.run", "drop", "bed.double", "brain.head.profile", "pencil", "heart", "fork.knife", "music.note", "globe", "star"]

    init(habit: Habit, isNew: Bool) {
        _habit = ViewState(wrappedValue: habit)
        self.isNew = isNew
    }

    private var days: Set<Weekday> {
        if case let .days(days) = habit.schedule { return days }
        return Set(Weekday.allCases)
    }

    private var isWeekly: Bool {
        if case .weekly = habit.schedule { return true }
        return false
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                TextField("Name", text: $habit.title, prompt: Text("Read 20 pages"))
                Picker("How often", selection: Binding(
                    get: { isWeekly }, set: { habit.schedule = $0 ? .weekly(times: 3) : .days(Set(Weekday.allCases)) }
                )) {
                    Text("On chosen days").tag(false)
                    Text("Times a week").tag(true)
                }
                if case let .weekly(times) = habit.schedule {
                    Stepper("^[\(times) time](inflect: true) a week", value: Binding(
                        get: { times }, set: { habit.schedule = .weekly(times: $0) }
                    ), in: 1...7)
                } else {
                    LabeledContent("Days") {
                        HStack(spacing: 4) {
                            ForEach(Weekday.allCases, id: \.self) { day in
                                Toggle(day.shortName, isOn: Binding(
                                    get: { days.contains(day) },
                                    set: { habit.schedule = .days($0 ? days.union([day]) : days.subtracting([day])) }
                                ))
                                .toggleStyle(.button)
                                .controlSize(.small)
                            }
                        }
                    }
                }
                LabeledContent("Icon") {
                    HStack(spacing: 4) {
                        ForEach(Self.symbols, id: \.self) { symbol in
                            Button {
                                habit.symbolName = symbol
                            } label: {
                                Image(systemName: symbol).frame(width: 22, height: 22)
                                    .background(habit.symbolName == symbol ? Theme.accent.opacity(0.25) : .clear, in: RoundedRectangle(cornerRadius: 5))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(symbol)
                        }
                    }
                }
                LabeledContent("Colour") { ColorChoice(hex: $habit.colorHex) }
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(isNew ? "Add Habit" : "Save") {
                    let habit = habit
                    Task { if await app.perform({ try await app.environment.habits.save(habit) }) { dismiss() } }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(habit.title.trimmingCharacters(in: .whitespaces).isEmpty || days.isEmpty)
            }
            .padding(14)
        }
        .frame(width: 540, height: 360)
    }
}

/// The category palette as a row of dots.
struct ColorChoice: View {
    @Binding var hex: String

    var body: some View {
        HStack(spacing: 6) {
            ForEach(Theme.categoryPalette, id: \.hex) { entry in
                Button { hex = entry.hex } label: {
                    Circle().fill(Color(hex: entry.hex)).frame(width: 16, height: 16)
                        .overlay(Circle().strokeBorder(.primary, lineWidth: hex == entry.hex ? 2 : 0))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(entry.name)
                .accessibilityAddTraits(hex == entry.hex ? .isSelected : [])
            }
        }
    }
}
