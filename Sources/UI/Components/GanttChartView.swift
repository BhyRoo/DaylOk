import SwiftUI
import Domain

/// The day as a Gantt chart: one row per task (and per meeting), never packed
/// onto a shared line.
///
/// Each task row shows two bars on the same time axis:
/// - **Plan** — the slot the user chose (outlined, translucent);
/// - **Actual** — the real work, one segment per stretch between Start/Resume
///   and Pause/Complete, so pauses show as gaps and a running task grows
///   towards the "now" line.
///
/// Nothing can be dragged: the actual bar only ever comes from Start, Pause
/// and Complete, so plan versus actual is always honest. The label column
/// shows progress against the plan and, once finished, how much faster or
/// slower it went.
struct GanttChartView: View {
    var rows: [GanttRow]
    var now: Date?
    var calendar: Calendar
    /// The day's working hours; overtime is drawn as a shaded band after the
    /// normal end. The axis widens past them to anything drawn outside.
    var hours: WorkingHours
    var selectedTaskID: TaskID?
    /// Fill all the height it is given: hour lines and the "now" line run to
    /// the bottom, and rows scroll inside when there are more than fit.
    var fillsHeight = false
    var onSelect: (TaskID) -> Void

    private static let rowHeight: CGFloat = 38
    private static let headerHeight: CGFloat = 22
    private static let labelWidth: CGFloat = 250

    var body: some View {
        if rows.isEmpty {
            Text("Nothing on the plan yet.")
                .font(.callout)
                .foregroundStyle(.secondary)
        } else {
            if fillsHeight {
                GeometryReader { geometry in
                    VStack(alignment: .leading, spacing: 8) {
                        ScrollView(.vertical) {
                            chart(height: max(contentHeight, geometry.size.height - Self.legendHeight - 8))
                        }
                        .scrollBounceBehavior(.basedOnSize)
                        legend.frame(height: Self.legendHeight)
                    }
                }
                .frame(minHeight: contentHeight + Self.legendHeight + 8)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    chart(height: contentHeight)
                    legend
                }
            }
        }
    }

    private static let legendHeight: CGFloat = 16

    private var contentHeight: CGFloat {
        Self.headerHeight + CGFloat(rows.count) * Self.rowHeight
    }

    private func chart(height: CGFloat) -> some View {
        let range = timeRange
        return HStack(alignment: .top, spacing: 0) {
            labels
                .frame(width: Self.labelWidth)
            Divider()
            GeometryReader { geometry in
                let width = geometry.size.width
                ZStack(alignment: .topLeading) {
                    workingBands(range: range, width: width)
                    grid(range: range, width: width)
                    ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                        bars(row, range: range, width: width)
                            .offset(y: Self.headerHeight + CGFloat(index) * Self.rowHeight)
                    }
                    if let now, let x = x(calendar.minutesFromMidnight(now), range: range, width: width) {
                        Rectangle()
                            .fill(Theme.danger)
                            .frame(width: 1.5)
                            .frame(maxHeight: .infinity)
                            .offset(x: x)
                            .accessibilityHidden(true)
                    }
                }
            }
            .padding(.leading, 6)
        }
        .frame(height: height)
    }

    /// Outside working hours is dimmed; overtime is a soft amber band.
    private func workingBands(range: Range<Int>, width: CGFloat) -> some View {
        ZStack(alignment: .topLeading) {
            if let start = x(range.lowerBound, range: range, width: width),
               let dayStart = x(hours.startMinutes, range: range, width: width), dayStart > start {
                Rectangle().fill(Color.black.opacity(0.18))
                    .frame(width: dayStart - start)
                    .offset(x: start)
            }
            if hours.overtimeMinutes > 0,
               let end = x(hours.endMinutes, range: range, width: width),
               let latest = x(hours.latestEndMinutes, range: range, width: width) {
                Rectangle().fill(Theme.warning.opacity(0.10))
                    .overlay(alignment: .leading) {
                        Rectangle().fill(Theme.warning.opacity(0.5)).frame(width: 1)
                    }
                    .overlay(alignment: .bottomLeading) {
                        Text("Overtime")
                            .font(.system(size: 9, weight: .medium))
                            .lineLimit(1)
                            .fixedSize()
                            .foregroundStyle(Theme.warning)
                            .padding(3)
                    }
                    .frame(width: max(0, latest - end))
                    .offset(x: end)
            }
            if let latest = x(hours.latestEndMinutes, range: range, width: width),
               let upper = x(range.upperBound, range: range, width: width), upper > latest {
                Rectangle().fill(Color.black.opacity(0.18))
                    .frame(width: upper - latest)
                    .offset(x: latest)
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .padding(.top, Self.headerHeight)
        .accessibilityHidden(true)
    }

    // MARK: - Label column

    private var labels: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Task").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                Spacer()
                Text("Actual / plan").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
            }
            .padding(.trailing, 8)
            .frame(height: Self.headerHeight, alignment: .top)
            ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                label(row)
                    .frame(height: Self.rowHeight)
                    .background(rowBackground(row, index: index))
                    .contentShape(Rectangle())
                    .onTapGesture { if let task = row.task { onSelect(task.id) } }
            }
        }
    }

    @ViewBuilder
    private func label(_ row: GanttRow) -> some View {
        switch row.subject {
        case let .task(task):
            HStack(spacing: 6) {
                Image(systemName: statusSymbol(task))
                    .font(.system(size: 11))
                    .foregroundStyle(statusColor(task))
                    .frame(width: 14)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 4) {
                        Text(task.title)
                            .font(.caption.weight(.medium))
                            .strikethrough(task.status == .completed)
                            .lineLimit(1)
                        if row.hasConflict {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 9))
                                .foregroundStyle(Theme.warning)
                                .accessibilityLabel("Overlaps")
                        }
                    }
                    HStack(spacing: 4) {
                        if let points = task.points {
                            Text("\(points) pt")
                                .padding(.horizontal, 4)
                                .background(Color.accentColor.opacity(0.18), in: Capsule())
                        }
                        Text(progressText(row))
                        if let variance = row.varianceMinutes {
                            Text(varianceText(variance))
                                .foregroundStyle(variance <= 0 ? Theme.success : Theme.danger)
                        }
                    }
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                Text("\(formatMinutes(row.actualMinutes)) / \(formatMinutes(row.plannedMinutes))")
                    .font(.system(size: 10).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .padding(.trailing, 8)
            }
            .accessibilityElement(children: .combine)
        case let .event(event):
            HStack(spacing: 6) {
                Image(systemName: event.needsResponse ? "envelope" : "calendar")
                    .font(.system(size: 11))
                    .foregroundStyle(Color(hex: event.calendarColorHex))
                    .frame(width: 14)
                VStack(alignment: .leading, spacing: 1) {
                    Text(event.title).font(.caption).lineLimit(1)
                    Text(event.calendarTitle).font(.system(size: 10)).foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                Text(formatMinutes(row.plannedMinutes))
                    .font(.system(size: 10).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .padding(.trailing, 8)
            }
            .accessibilityElement(children: .combine)
        }
    }

    private func rowBackground(_ row: GanttRow, index: Int) -> some View {
        let isSelected = row.task.map { $0.id == selectedTaskID } ?? false
        return Rectangle().fill(
            isSelected ? Color.accentColor.opacity(0.14) : (index.isMultiple(of: 2) ? Theme.subtleBackground : .clear)
        )
    }

    // MARK: - Bars

    @ViewBuilder
    private func bars(_ row: GanttRow, range: Range<Int>, width: CGFloat) -> some View {
        let tint = tint(row)
        ZStack(alignment: .topLeading) {
            Rectangle()
                .fill(row.task.map { $0.id == selectedTaskID } == true ? Color.accentColor.opacity(0.14) : .clear)
                .frame(width: width, height: Self.rowHeight)
            if let planned = row.planned, let start = x(planned.lowerBound, range: range, width: width),
               let end = x(planned.upperBound, range: range, width: width) {
                let isEvent = row.task == nil
                RoundedRectangle(cornerRadius: 4)
                    .fill(tint.opacity(isEvent ? 0.28 : 0.18))
                    .overlay(
                        RoundedRectangle(cornerRadius: 4)
                            .strokeBorder(
                                row.hasConflict ? Theme.warning : tint.opacity(0.8),
                                style: StrokeStyle(lineWidth: row.hasConflict ? 1.5 : 1, dash: dash(row))
                            )
                    )
                    .frame(width: max(4, end - start), height: isEvent ? 22 : 12)
                    .offset(x: start, y: isEvent ? 8 : 6)
                    .help(planHelp(row, planned))
            }
            ForEach(Array(row.actual.enumerated()), id: \.offset) { _, segment in
                if let start = x(segment.start, range: range, width: width),
                   let end = x(segment.end, range: range, width: width) {
                    RoundedRectangle(cornerRadius: 3)
                        .fill(actualColor(row))
                        .frame(width: max(3, end - start), height: 10)
                        .overlay(alignment: .trailing) {
                            if segment.isRunning {
                                Circle().fill(.white).frame(width: 6, height: 6).padding(.trailing, 2)
                            }
                        }
                        .offset(x: start, y: 22)
                        .help("Worked \(minutesText(segment.start))–\(segment.isRunning ? String(localized: "now") : minutesText(segment.end))")
                }
            }
            if row.isCompleted, let last = row.actual.last, let end = x(last.end, range: range, width: width) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.success)
                    .background(Circle().fill(Color(nsColor: .windowBackgroundColor)))
                    .offset(x: end + 2, y: 20)
                    .accessibilityHidden(true)
            }
        }
        .frame(width: width, height: Self.rowHeight, alignment: .topLeading)
        .contentShape(Rectangle())
        .onTapGesture { if let task = row.task { onSelect(task.id) } }
    }

    private func grid(range: Range<Int>, width: CGFloat) -> some View {
        let step = range.count > 9 * 60 ? 120 : 60
        let hours = stride(from: (range.lowerBound / 60) * 60, through: range.upperBound, by: step)
            // The last line sits on the right edge, where its label would be cut off.
            .filter { $0 >= range.lowerBound && $0 < range.upperBound }
        return ForEach(hours, id: \.self) { minute in
            if let x = x(minute, range: range, width: width) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(String(format: "%02d:00", (minute / 60) % 24))
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .frame(height: Self.headerHeight - 4, alignment: .top)
                    Rectangle().fill(Theme.hairline).frame(width: 1).frame(maxHeight: .infinity)
                }
                .offset(x: x)
            }
        }
    }

    private var legend: some View {
        HStack(spacing: 14) {
            Label {
                Text("Plan")
            } icon: {
                RoundedRectangle(cornerRadius: 3).strokeBorder(Color.accentColor).frame(width: 18, height: 8)
            }
            Label {
                Text("Actual")
            } icon: {
                RoundedRectangle(cornerRadius: 3).fill(Color.accentColor).frame(width: 18, height: 6)
            }
            Label("Faster than plan", systemImage: "checkmark.circle.fill").foregroundStyle(Theme.success)
            Label("Overlap", systemImage: "exclamationmark.triangle.fill").foregroundStyle(Theme.warning)
            Spacer()
        }
        .font(.caption2)
        .foregroundStyle(.secondary)
        .padding(.leading, Self.labelWidth + 6)
    }

    // MARK: - Helpers

    /// Working day (overtime included), widened to anything drawn outside it
    /// and to "now", in whole hours.
    private var timeRange: Range<Int> {
        let workday = hours.window
        var extents = rows.compactMap(\.extent)
        if let now { let minute = calendar.minutesFromMidnight(now); extents.append(minute..<minute + 1) }
        let lower = min(workday.lowerBound, extents.map(\.lowerBound).min() ?? workday.lowerBound)
        let upper = min(24 * 60, max(workday.upperBound, extents.map(\.upperBound).max() ?? workday.upperBound))
        let start = (lower / 60) * 60
        let end = upper % 60 == 0 ? upper : (upper / 60 + 1) * 60
        return start..<max(end, start + 60)
    }

    private func x(_ minute: Int, range: Range<Int>, width: CGFloat) -> CGFloat? {
        guard range.count > 0 else { return nil }
        return CGFloat(minute - range.lowerBound) / CGFloat(range.count) * width
    }

    private func tint(_ row: GanttRow) -> Color {
        switch row.subject {
        case let .task(task): task.priority.color
        case let .event(event): Color(hex: event.calendarColorHex)
        }
    }

    private func actualColor(_ row: GanttRow) -> Color {
        guard let task = row.task else { return .secondary }
        if task.status == .completed {
            return (row.varianceMinutes ?? 0) <= 0 ? Theme.success : Theme.warning
        }
        return row.progress > 1 ? Theme.danger : task.priority.color
    }

    private func dash(_ row: GanttRow) -> [CGFloat] {
        if case let .event(event) = row.subject, event.needsResponse { return [4, 3] }
        return []
    }

    private func statusSymbol(_ task: WorkTask) -> String {
        switch task.status {
        case .completed: "checkmark.circle.fill"
        case .inProgress: "play.circle.fill"
        case .paused: "pause.circle.fill"
        default: "circle"
        }
    }

    private func statusColor(_ task: WorkTask) -> Color {
        switch task.status {
        case .completed: Theme.success
        case .inProgress: Theme.danger
        case .paused: Theme.warning
        default: .secondary
        }
    }

    private func progressText(_ row: GanttRow) -> String {
        guard let task = row.task else { return "" }
        if task.status == .completed { return String(localized: "Done") }
        if row.actualMinutes == 0 { return task.status == .inProgress ? String(localized: "Started") : String(localized: "Not started") }
        return formatPercent(row.progress)
    }

    private func varianceText(_ minutes: Int) -> String {
        minutes == 0
            ? String(localized: "on plan")
            : minutes < 0
                ? String(localized: "\(formatMinutes(-minutes)) faster")
                : String(localized: "\(formatMinutes(minutes)) over")
    }

    private func planHelp(_ row: GanttRow, _ planned: Range<Int>) -> String {
        "\(minutesText(planned.lowerBound))–\(minutesText(planned.upperBound))"
    }

    private func minutesText(_ minutes: Int) -> String {
        String(format: "%02d:%02d", (minutes / 60) % 24, minutes % 60)
    }
}

extension DayAgenda {
    /// Meetings for the Gantt chart. An event already added as a task is
    /// charted as that task, not twice.
    var ganttEvents: [(event: CalendarEvent, start: Int, end: Int)] {
        entries.compactMap { entry in
            guard case let .event(event) = entry.item, entry.linkedTaskID == nil, event.blocksTime else { return nil }
            return (event, entry.startMinutes, entry.endMinutes)
        }
    }
}
