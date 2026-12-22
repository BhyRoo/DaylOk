import SwiftUI
import Domain

/// A single day's schedule as a Gantt-style timeline.
///
/// Time runs left to right; tasks that overlap in time are packed into
/// separate lanes (rows) rather than drawn on top of each other, so a
/// scheduling conflict is visible at a glance — two blocks sharing the same
/// stretch of time, side by side, both outlined to call out the clash.
/// Tasks with no scheduled start time don't appear here; they belong in the
/// plain list beneath it.
struct DayTimelineView: View {
    var tasks: [WorkTask]
    var now: Date?
    var defaultEstimateMinutes: Int
    var health: (WorkTask) -> TaskHealth
    var selectedTaskID: TaskID?
    var onSelect: (TaskID) -> Void
    /// The calendar the schedule is expressed in, used to place the "now"
    /// line. Defaults to the system calendar for existing call sites.
    var calendar: Calendar = .autoupdatingCurrent

    private static let laneHeight: CGFloat = 46
    private static let laneGap: CGFloat = 6
    private static let headerHeight: CGFloat = 20
    private static let minimumBlockWidth: CGFloat = 46

    private struct Block: Identifiable {
        let task: WorkTask
        let start: Int
        let end: Int
        var lane: Int
        var hasConflict: Bool
        var id: TaskID { task.id }
    }

    var body: some View {
        let scheduled = tasks
            .filter { $0.scheduledStartMinutes != nil }
            .sorted { ($0.scheduledStartMinutes ?? 0) < ($1.scheduledStartMinutes ?? 0) }

        if scheduled.isEmpty {
            Text("Nothing has a scheduled time today.")
                .font(.callout)
                .foregroundStyle(.secondary)
        } else {
            let blocks = pack(scheduled)
            let range = timeRange(for: blocks)
            let laneCount = (blocks.map(\.lane).max() ?? 0) + 1
            let height = Self.headerHeight + CGFloat(laneCount) * Self.laneHeight
                + CGFloat(max(0, laneCount - 1)) * Self.laneGap

            GeometryReader { geometry in
                let width = geometry.size.width
                ZStack(alignment: .topLeading) {
                    hourGrid(range: range, width: width)
                    ForEach(blocks) { block in
                        blockView(block, range: range, width: width)
                    }
                    if let now, let x = xOffset(forMinutes: minutes(of: now), range: range, width: width) {
                        Rectangle()
                            .fill(Theme.danger)
                            .frame(width: 1.5)
                            .frame(maxHeight: .infinity)
                            .offset(x: x)
                            .accessibilityHidden(true)
                    }
                }
            }
            .frame(height: height)

            if tasks.count > scheduled.count {
                Text("\(tasks.count - scheduled.count) more without a set time — see the list below.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - Layout

    private func hourGrid(range: ClosedRange<Int>, width: CGFloat) -> some View {
        let step = (range.upperBound - range.lowerBound) > 8 * 60 ? 120 : 60
        let hourStarts = stride(
            from: (range.lowerBound / step) * step,
            through: range.upperBound,
            by: step
        ).filter(range.contains)

        return ForEach(hourStarts, id: \.self) { minute in
            if let x = xOffset(forMinutes: minute, range: range, width: width) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(hourLabel(minute))
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                    Rectangle()
                        .fill(Theme.hairline)
                        .frame(width: 1)
                        .frame(maxHeight: .infinity)
                }
                .offset(x: x)
            }
        }
    }

    private func blockView(_ block: Block, range: ClosedRange<Int>, width: CGFloat) -> some View {
        let x = xOffset(forMinutes: block.start, range: range, width: width) ?? 0
        let span = CGFloat(block.end - block.start) / CGFloat(range.upperBound - range.lowerBound)
        let blockWidth = max(Self.minimumBlockWidth, span * width)
        let y = Self.headerHeight + CGFloat(block.lane) * (Self.laneHeight + Self.laneGap)
        let isSelected = block.id == selectedTaskID
        let isDone = block.task.status == .completed

        return VStack(alignment: .leading, spacing: 1) {
            Text(block.task.title)
                .font(.caption.weight(.medium))
                .lineLimit(1)
            Text(formatMinutes(block.end - block.start))
                .font(.caption2)
                .opacity(0.8)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .frame(width: blockWidth, height: Self.laneHeight, alignment: .topLeading)
        .foregroundStyle(.white)
        .background(blockColor(block, isDone: isDone))
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .strokeBorder(
                    block.hasConflict ? Color.white : (isSelected ? Color.white : .clear),
                    style: StrokeStyle(lineWidth: block.hasConflict ? 2 : 1.5, dash: block.hasConflict ? [4, 3] : [])
                )
        )
        .overlay(alignment: .topTrailing) {
            // A border colour alone can disappear against an equally red
            // critical-priority block, so a conflict also gets its own badge —
            // visible regardless of what's underneath it.
            if block.hasConflict {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 9))
                    .foregroundStyle(.white)
                    .padding(3)
                    .background(Theme.danger, in: Circle())
                    .offset(x: 5, y: -5)
                    .accessibilityLabel("Overlaps another scheduled task")
            }
        }
        .opacity(isDone ? 0.55 : 1)
        .offset(x: x, y: y)
        .contentShape(Rectangle())
        .onTapGesture { onSelect(block.id) }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { onSelect(block.id) }
        .help(block.hasConflict ? "\(block.task.title) — overlaps another scheduled task" : block.task.title)
    }

    private func blockColor(_ block: Block, isDone: Bool) -> Color {
        if isDone { return .secondary }
        let taskHealth = health(block.task)
        return taskHealth.isAttentionNeeded ? taskHealth.color : block.task.priority.color
    }

    // MARK: - Geometry helpers

    private func xOffset(forMinutes minute: Int, range: ClosedRange<Int>, width: CGFloat) -> CGFloat? {
        let span = range.upperBound - range.lowerBound
        guard span > 0 else { return nil }
        let fraction = Double(minute - range.lowerBound) / Double(span)
        return CGFloat(fraction) * width
    }

    private func minutes(of date: Date) -> Int {
        let components = calendar.dateComponents([.hour, .minute], from: date)
        return (components.hour ?? 0) * 60 + (components.minute ?? 0)
    }

    private func hourLabel(_ minute: Int) -> String {
        let hour = minute / 60
        return String(format: "%02d:00", hour % 24)
    }

    /// The plotted span: the working day, widened to fit anything scheduled
    /// outside it, rounded out to whole hours so the grid lines land cleanly.
    private func timeRange(for blocks: [Block]) -> ClosedRange<Int> {
        let earliest = blocks.map(\.start).min() ?? 8 * 60
        let latest = blocks.map(\.end).max() ?? 17 * 60
        let lower = (min(earliest, 8 * 60) / 60) * 60
        let upperRaw = max(latest, 17 * 60)
        let upper = upperRaw % 60 == 0 ? upperRaw : ((upperRaw / 60) + 1) * 60
        return lower...max(upper, lower + 60)
    }

    private func pack(_ scheduled: [WorkTask]) -> [Block] {
        let spans: [(task: WorkTask, start: Int, end: Int)] = scheduled.map { task in
            let start = task.scheduledStartMinutes ?? 0
            let minutes = task.plannedMinutes(default: defaultEstimateMinutes)
            return (task, start, start + max(5, minutes))
        }
        let tasksByID = Dictionary(uniqueKeysWithValues: spans.map { ($0.task.id, $0.task) })

        // The actual lane/conflict math is pure, UI-agnostic domain logic —
        // see `ScheduleLanePacker` — so it can be tested without SwiftUI.
        let placements = ScheduleLanePacker.pack(spans.map { (id: $0.task.id, start: $0.start, end: $0.end) })
        let spansByID = Dictionary(uniqueKeysWithValues: spans.map { ($0.task.id, $0) })

        return placements.compactMap { placement in
            guard let task = tasksByID[placement.id], let span = spansByID[placement.id] else { return nil }
            return Block(task: task, start: span.start, end: span.end, lane: placement.lane, hasConflict: placement.hasConflict)
        }
    }
}
