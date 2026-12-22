import SwiftUI
import Domain

struct PriorityBadge: View {
    var priority: Priority
    var compact: Bool = false

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: priority.symbolName).font(.system(size: 9, weight: .bold))
            if !compact { Text(priority.title).font(.caption2.weight(.semibold)) }
        }
        .foregroundStyle(priority.color)
        .padding(.horizontal, compact ? 4 : 6)
        .padding(.vertical, 2)
        .background(priority.color.opacity(0.14), in: Capsule())
    }
}

struct CategoryChip: View {
    var category: TaskCategory?
    var fallbackName: String?

    var body: some View {
        if let category {
            label(name: category.name, color: Color(hex: category.colorHex), symbol: category.symbolName)
        } else if let fallbackName {
            label(name: fallbackName, color: .secondary, symbol: "archivebox")
        }
    }

    private func label(name: String, color: Color, symbol: String) -> some View {
        HStack(spacing: 3) {
            Image(systemName: symbol).font(.system(size: 9))
            Text(name).font(.caption2)
        }
        .foregroundStyle(color)
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(color.opacity(0.12), in: Capsule())
    }
}

struct HealthDot: View {
    var health: TaskHealth

    var body: some View {
        Circle()
            .fill(health.color)
            .frame(width: 7, height: 7)
            .help(health.label)
            .accessibilityLabel(health.label)
    }
}

/// The single task row used by every list in the app.
struct TaskRow: View {
    @Environment(AppModel.self) private var app

    var task: WorkTask
    var health: TaskHealth
    var actualMinutes: Int?
    var isRunning: Bool = false
    var showsPlannedDay: Bool = false
    /// Show the completion checkbox column.
    var showsCompletion = false
    /// What the checkbox does; `nil` while the task is not started yet.
    var onToggleComplete: (() -> Void)?
    var onStartPause: (() -> Void)?

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            if showsCompletion {
                CompletionToggle(task: task, action: onToggleComplete)
            }

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    if health.isAttentionNeeded { HealthDot(health: health) }
                    Text(task.title)
                        .font(.body.weight(task.priority >= .high ? .semibold : .regular))
                        .strikethrough(task.status == .completed, color: .secondary)
                        .foregroundStyle(task.status == .completed ? .secondary : .primary)
                        .lineLimit(2)
                }

                HStack(spacing: 6) {
                    PriorityBadge(priority: task.priority, compact: true)
                    CategoryChip(
                        category: app.category(task.categoryID),
                        fallbackName: task.categoryNameSnapshot
                    )
                    if let minutes = task.estimatedMinutes {
                        detail("timer", formatMinutes(minutes))
                    }
                    if let actualMinutes, actualMinutes > 0 {
                        detail("stopwatch", formatMinutes(actualMinutes))
                            .foregroundStyle(overrunColor(estimate: task.estimatedMinutes, actual: actualMinutes))
                    }
                    if let start = task.scheduledStartMinutes {
                        detail("clock", app.formattedMinutesOfDay(start))
                    }
                    if let due = task.dueAt {
                        detail("flag", app.formattedTime(due))
                            .foregroundStyle(health == .overdue ? Theme.danger : .secondary)
                    }
                    if showsPlannedDay, let day = task.plannedDay {
                        detail("calendar", app.dayLabel(day))
                    }
                    if task.carriedOverCount > 0 {
                        detail("arrow.uturn.forward", "\(task.carriedOverCount)×")
                            .foregroundStyle(Theme.warning)
                            .help("Carried over \(task.carriedOverCount) time(s)")
                    }
                    if task.recurrence != nil {
                        Image(systemName: "repeat").font(.system(size: 9)).foregroundStyle(.secondary)
                            .accessibilityLabel("Recurring")
                    }
                }
            }

            Spacer(minLength: 4)

            if task.completionPercent > 0, task.status != .completed {
                Text("\(task.completionPercent)%")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            if let onStartPause, task.status.isOpen {
                Button(action: onStartPause) {
                    Image(systemName: isRunning ? "pause.circle.fill" : "play.circle")
                        .font(.system(size: 17))
                        .foregroundStyle(isRunning ? Theme.warning : Color.accentColor)
                }
                .buttonStyle(.plain)
                .help(isRunning ? "Pause work" : "Start working")
                .accessibilityLabel(isRunning ? "Pause work" : "Start working")
            }
        }
        .padding(.vertical, 6)
        .contentShape(Rectangle())
        .accessibilityElement(children: .contain)
    }

    private func detail(_ symbol: String, _ text: String) -> some View {
        HStack(spacing: 2) {
            Image(systemName: symbol).font(.system(size: 9))
            Text(text).font(.caption2)
        }
        .foregroundStyle(.secondary)
    }

    /// Actual time well past the estimate is worth seeing at a glance.
    private func overrunColor(estimate: Int?, actual: Int) -> Color {
        guard let estimate, estimate > 0, actual > estimate + estimate / 4 else { return .secondary }
        return Theme.warning
    }
}

/// The checkbox in front of a task. Work has to be started before it can be
/// completed, so for a task not started yet it is a dashed, inactive circle;
/// once started it completes; once closed it reopens.
struct CompletionToggle: View {
    var task: WorkTask
    var action: (() -> Void)?

    var body: some View {
        if let action {
            Button(action: action) {
                Image(systemName: symbol)
                    .font(.system(size: 16))
                    .foregroundStyle(color)
            }
            .buttonStyle(.plain)
            .help(task.status.isOpen ? "Mark complete" : "Reopen task")
            .accessibilityLabel(task.status.isOpen ? "Mark complete" : "Reopen task")
        } else {
            Image(systemName: "circle.dashed")
                .font(.system(size: 16))
                .foregroundStyle(.tertiary)
                .help("Start this task first — it can be completed once started")
                .accessibilityLabel("Not started")
        }
    }

    private var symbol: String {
        switch task.status {
        case .completed: "checkmark.circle.fill"
        case .cancelled: "xmark.circle.fill"
        default: "circle"
        }
    }

    private var color: Color {
        switch task.status {
        case .completed: Theme.success
        case .inProgress, .paused: Color.accentColor
        default: .secondary
        }
    }
}
