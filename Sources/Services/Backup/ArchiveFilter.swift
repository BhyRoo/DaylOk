import Foundation
import Domain
import Persistence

extension BackupService.Archive {
    /// Only the chosen parts and months. Work that is still open stays,
    /// however old it is.
    func limited(to preferences: CloudBackupPreferences, today: EpochDay, calendar: Calendar) -> Self {
        var copy = self
        let first = preferences.months.flatMap { calendar.date(byAdding: .month, value: -$0, to: calendar.date(from: today)) }
        if let first {
            let firstDay = calendar.epochDay(for: first)
            copy.tasks = tasks.filter { task in
                (task.status.isOpen && !task.isTrashed) || max(task.createdAt, task.updatedAt) >= first || (task.plannedDay ?? firstDay.adding(days: -1)) >= firstDay
            }
            copy.notes = notes.filter { $0.day >= firstDay }
            copy.plans = plans.filter { $0.day >= firstDay }
            copy.habitChecks = habitChecks.filter { $0.day >= firstDay }
        }
        let kept = Set(copy.tasks.map(\.id))
        copy.sessions = sessions.filter { kept.contains($0.taskID) }
        copy.events = events.filter { kept.contains($0.taskID) }
        copy.checklist = checklist.filter { kept.contains($0.taskID) }
        copy.attachments = preferences.includes(.attachments) ? attachments.filter { kept.contains($0.taskID) } : []
        copy.reminders = preferences.includes(.reminders) ? reminders.filter { $0.taskID.map(kept.contains) ?? true } : []
        if !preferences.includes(.plans) { copy.plans = [] }
        if !preferences.includes(.notes) { copy.notes = [] }
        if !preferences.includes(.recurring) { copy.templates = []; copy.decisions = [] }
        if !preferences.includes(.habits) { copy.habits = []; copy.habitChecks = [] }
        if !preferences.includes(.settings) { copy.settings = nil }
        return copy
    }
}
