import SwiftUI
import Domain

/// Today's working hours as a toolbar button — "09:00–17:00 · +1h overtime" —
/// that opens a small editor: start late (the day shifts with it), end
/// earlier or later, and allow up to two hours of overtime. The change only
/// applies to that one day; the settings keep the usual hours.
struct WorkingHoursButton: View {
    @Environment(AppModel.self) private var app
    var day: EpochDay
    var plan: DailyPlan?

    @ViewState private var isEditing = false

    var body: some View {
        let hours = app.workingHours(plan)
        Button {
            isEditing = true
        } label: {
            Label(summary(hours), systemImage: plan?.hasCustomHours == true ? "clock.badge.checkmark" : "clock")
        }
        .help("Working hours for this day")
        .popover(isPresented: $isEditing, arrowEdge: .bottom) {
            WorkingHoursEditor(day: day, initial: hours, isCustom: plan?.hasCustomHours == true) {
                isEditing = false
            }
            .environment(app)
        }
    }

    private func summary(_ hours: WorkingHours) -> String {
        let range = "\(app.formattedMinutesOfDay(hours.startMinutes))–\(app.formattedMinutesOfDay(hours.endMinutes))"
        guard hours.overtimeMinutes > 0 else { return range }
        return String(localized: "\(range) · +\(formatMinutes(hours.overtimeMinutes)) overtime")
    }
}

private struct WorkingHoursEditor: View {
    @Environment(AppModel.self) private var app
    var day: EpochDay
    var isCustom: Bool
    var close: () -> Void

    @ViewState private var draft: WorkingHours

    init(day: EpochDay, initial: WorkingHours, isCustom: Bool, close: @escaping () -> Void) {
        self.day = day
        self.isCustom = isCustom
        self.close = close
        _draft = ViewState(wrappedValue: initial)
    }

    /// Quarter hours from 05:00 to 23:45.
    private static let times = Array(stride(from: 5 * 60, to: 24 * 60, by: 15))
    private static let overtimeChoices = [0, 30, 60, 90, 120]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Working hours").font(.headline)
                Text(app.formattedDate(day, style: .full)).font(.caption).foregroundStyle(.secondary)
            }

            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                GridRow {
                    Text("Start").foregroundStyle(.secondary)
                    Picker("Start", selection: Binding(
                        get: { draft.startMinutes },
                        // Starting late moves the whole day, so its length stays.
                        set: { draft = draft.shifted(toStart: $0) }
                    )) {
                        ForEach(Self.times, id: \.self) { Text(app.formattedMinutesOfDay($0)).tag($0) }
                    }
                    .labelsHidden()
                    .frame(width: 110)
                }
                GridRow {
                    Text("End").foregroundStyle(.secondary)
                    Picker("End", selection: Binding(
                        get: { draft.endMinutes },
                        set: { draft = WorkingHours(startMinutes: draft.startMinutes, endMinutes: $0, overtimeMinutes: draft.overtimeMinutes) }
                    )) {
                        ForEach(Self.times.filter { $0 > draft.startMinutes }, id: \.self) {
                            Text(app.formattedMinutesOfDay($0)).tag($0)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 110)
                }
                GridRow {
                    Text("Overtime").foregroundStyle(.secondary)
                    Picker("Overtime", selection: Binding(
                        get: { draft.overtimeMinutes },
                        set: { draft = WorkingHours(startMinutes: draft.startMinutes, endMinutes: draft.endMinutes, overtimeMinutes: $0) }
                    )) {
                        ForEach(Self.overtimeChoices, id: \.self) { minutes in
                            Text(minutes == 0 ? String(localized: "None") : formatMinutes(minutes)).tag(minutes)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }
            }

            Text(footnote)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack {
                if isCustom {
                    Button("Use usual hours") { save(nil) }
                        .help("Back to the hours in Settings")
                }
                Spacer()
                Button("Cancel", role: .cancel) { close() }
                    .keyboardShortcut(.cancelAction)
                Button("Apply") { save(draft) }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
        .frame(width: 380)
    }

    private var footnote: String {
        let capacity = formatMinutes(draft.capacityMinutes)
        guard draft.overtimeMinutes > 0 else {
            return String(localized: "\(capacity) of working time. Only this day changes; the usual hours stay in Settings.")
        }
        let latest = app.formattedMinutesOfDay(draft.latestEndMinutes)
        return String(localized: "\(capacity) of working time, up to \(latest) with overtime. Only this day changes; the usual hours stay in Settings.")
    }

    private func save(_ hours: WorkingHours?) {
        let day = day
        Task {
            await app.perform { _ = try await app.environment.planning.setWorkingHours(hours, for: day) }
            close()
        }
    }
}
