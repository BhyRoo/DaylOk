import SwiftUI
import Domain
import Services

@MainActor
@Observable
final class TaskDetailModel {
    var task: WorkTask?
    var events: [TaskEvent] = []
    var sessions: [WorkSession] = []
    var notes: [Note] = []
    var reminders: [Reminder] = []
    var attachments: [TaskAttachment] = []
    var checklist: [ChecklistItem] = []
    var projects: [Project] = []
    var noteDraft = ""
    var titleDraft = ""
    var isEditingTitle = false
    var delayDraft = ""
    var isDelayDraftDirty = false
    /// The slider's value while it is being dragged; `nil` when idle. The
    /// value is saved once, when the drag ends, not on every step.
    var progressDraft: Double?
    var isCapturingScreenshot = false

    func load(_ app: AppModel, taskID: TaskID) async {
        do {
            let environment = app.environment
            let task = try await environment.queries.task(id: taskID)
            let events = try await environment.tasks.timeline(taskID)
            let sessions = try await environment.tasks.sessions(for: taskID)
            let notes = try await environment.tasks.notes(for: taskID)
            let reminders = await environment.reminders.pendingReminders(taskID: taskID)
            let attachments = try await environment.tasks.attachments(for: taskID)
            let checklist = try await environment.checklists.items(for: taskID)
            let projects = try await environment.projects.all(includeArchived: true)
            // A newer load (or the panel closing) superseded this one: drop
            // its results rather than overwrite fresher state.
            try Task.checkCancellation()

            self.task = task
            self.events = events
            self.sessions = sessions
            self.notes = notes
            self.reminders = reminders
            self.attachments = attachments
            self.checklist = checklist
            self.projects = projects
            // Never overwrite what the user is in the middle of typing.
            if !isDelayDraftDirty { delayDraft = task?.delayReason ?? "" }
            if !isEditingTitle { titleDraft = task?.title ?? "" }
        } catch is CancellationError {
            return
        } catch {
            app.present(error)
        }
    }

    var totalSeconds: Int {
        sessions.reduce(0) { $0 + $1.seconds(now: Date()) }
    }
}

/// Shows the selected task's details in a panel on the right of a page.
///
/// This is an ordinary side column, deliberately *not* SwiftUI's `.inspector`:
/// on this SDK the inspector column wraps its content in a container that
/// swallows clicks meant for AppKit-backed controls (pickers, sliders, text
/// fields), which left every editable field in the task details dead.
struct TaskDetailPanel: ViewModifier {
    @Environment(AppModel.self) private var app

    func body(content: Content) -> some View {
        HStack(spacing: 0) {
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
            if let id = app.selectedTaskID {
                Divider()
                // `.id` gives every task its own view identity, so its drafts
                // (title, note, delay reason) and loaded state are discarded
                // when the selection changes instead of leaking into the
                // next task.
                TaskDetailView(taskID: id)
                    .id(id)
                    .frame(width: 360)
                    .frame(maxHeight: .infinity)
            }
        }
    }
}

extension View {
    func taskDetailPanel() -> some View { modifier(TaskDetailPanel()) }
}

/// Inspector for one task: edit its fields, log work, read its full history.
struct TaskDetailView: View {
    @Environment(AppModel.self) private var app
    @ViewState private var model = TaskDetailModel()
    @FocusState private var isTitleFocused: Bool
    /// The task this view was created for. Never changes: the panel gives
    /// each task a fresh view via `.id(taskID)`.
    let taskID: TaskID

    var body: some View {
        ScrollView {
            if let task = model.task {
                let isLocked = !task.status.isOpen
                VStack(alignment: .leading, spacing: 18) {
                    header(task)
                    if isLocked { lockedNotice(task) }
                    Group {
                        attributes(task)
                        ChecklistCard(taskID: taskID, items: model.checklist)
                        progress(task)
                        workLog(task)
                        attachmentsSection(task)
                        TaskScreenshotsCard(taskID: taskID)
                    }
                    // Finished work is a record: read it, but reopen it to change it.
                    .disabled(isLocked)
                    timeline
                }
                .padding(16)
            } else {
                ProgressView().padding(40)
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        // Runs on appear and again after every mutation anywhere in the app.
        .task(id: app.dataVersion) { await model.load(app, taskID: taskID) }
        .onChange(of: isTitleFocused) { _, focused in
            model.isEditingTitle = focused
            if !focused { commitTitle() }
        }
        // Switching to another task destroys this view before focus-loss is
        // reported; save the title being typed for *this* task first.
        .onDisappear { commitTitle() }
    }

    // MARK: - Sections

    private func header(_ task: WorkTask) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Spacer()
                Button {
                    app.selectedTaskID = nil
                } label: {
                    Image(systemName: "xmark")
                }
                .buttonStyle(.borderless)
                .keyboardShortcut(.cancelAction)
                .help("Close task details")
                .accessibilityLabel("Close task details")
            }
            if task.status.isOpen {
                // Edited as a local draft and saved on Return or when focus
                // leaves the field — saving every keystroke made the field
                // fight the reload that follows each save.
                TextField("Title", text: Binding(
                    get: { model.titleDraft },
                    set: { model.titleDraft = $0 }
                ))
                .focused($isTitleFocused)
                .onSubmit { commitTitle() }
                .textFieldStyle(.plain)
                .font(.title3.weight(.semibold))
                .lineLimit(3)
            } else {
                Text(task.title)
                    .font(.title3.weight(.semibold))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 6) {
                PriorityBadge(priority: task.priority)
                CategoryChip(category: app.category(task.categoryID), fallbackName: task.categoryNameSnapshot)
                statusChip(task)
            }

            HStack(spacing: 8) {
                ForEach(TaskCommand.actions(for: task), id: \.self) { command in
                    if command == .complete || (command == .start && !task.status.hasStarted) {
                        commandButton(command, for: task).buttonStyle(.borderedProminent)
                    } else {
                        commandButton(command, for: task).buttonStyle(.bordered)
                    }
                }
                if task.status.isOpen { FocusMenu(task: task) }
                Spacer()
                Button {
                    app.send(.moveToTrash, to: task.id)
                } label: {
                    Image(systemName: TaskCommand.moveToTrash.symbolName)
                }
                .buttonStyle(.borderless)
                .help("Move to Trash")
                .accessibilityLabel("Move to Trash")
            }
        }
    }

    private func statusChip(_ task: WorkTask) -> some View {
        let scheduler = TaskScheduler(timeSource: app.environment.timeSource, settings: app.settings)
        let health = scheduler.health(of: task)
        let label = health.isAttentionNeeded ? health.label : task.status.title
        let color = health.isAttentionNeeded ? health.color : Color.secondary
        return HStack(spacing: 3) {
            Image(systemName: task.status.symbolName).font(.system(size: 9))
            Text(label).font(.caption2.weight(.medium))
        }
        .foregroundStyle(color)
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(color.opacity(0.14), in: Capsule())
    }

    private func attributes(_ task: WorkTask) -> some View {
        Card("Details", systemImage: "slider.horizontal.3") {
            VStack(alignment: .leading, spacing: 10) {
                labeledPicker("Priority", selection: Binding(
                    get: { task.priority },
                    set: { value in
                        model.task?.priority = value
                        send(.changePriority(value))
                    }
                )) {
                    ForEach(Priority.allCases.reversed(), id: \.self) { Text($0.title).tag($0) }
                }

                labeledPicker("Category", selection: Binding(
                    get: { task.categoryID },
                    set: { value in update(task) { $0.categoryID = value } }
                )) {
                    Text("None").tag(CategoryID?.none)
                    ForEach(app.categories) { Text($0.name).tag(CategoryID?.some($0.id)) }
                }

                if !model.projects.isEmpty {
                    labeledPicker("Project", selection: Binding(
                        get: { task.projectID },
                        set: { value in update(task) { $0.projectID = value } }
                    )) {
                        Text("None").tag(ProjectID?.none)
                        ForEach(model.projects.filter { $0.archivedAt == nil || $0.id == task.projectID }) {
                            Text($0.title).tag(ProjectID?.some($0.id))
                        }
                    }
                }

                labeledPicker("Estimate", selection: Binding(
                    get: { task.estimatedMinutes ?? app.settings.defaultEstimateMinutes },
                    set: { value in update(task) { $0.estimatedMinutes = value } }
                )) {
                    ForEach(Set([5, 10, 15, 20, 30, 45, 60, 90, 120, 180, 240, 480, task.estimatedMinutes ?? 30]).sorted(), id: \.self) {
                        Text(formatMinutes($0)).tag($0)
                    }
                }

                labeledPicker("Points", selection: Binding(
                    get: { task.points },
                    set: { value in update(task) { $0.points = value } }
                )) {
                    Text("None").tag(Int?.none)
                    ForEach([1, 2, 3, 5, 8, 13, 21], id: \.self) { Text("\($0) pt").tag(Int?.some($0)) }
                }
                .help("Weight in story points — completed points make up your velocity")

                HStack {
                    Text("Planned").font(.caption).foregroundStyle(.secondary).frame(width: 70, alignment: .leading)
                    DatePicker(
                        "",
                        selection: Binding(
                            get: { app.calendar.date(from: task.plannedDay ?? app.today) },
                            set: { value in
                                let day = app.calendar.epochDay(for: value)
                                model.task?.plannedDay = day
                                send(.plan(on: day))
                            }
                        ),
                        displayedComponents: .date
                    )
                    .labelsHidden()
                    .datePickerStyle(.compact)
                }

                HStack {
                    Text("Deadline").font(.caption).foregroundStyle(.secondary).frame(width: 70, alignment: .leading)
                    DatePicker(
                        "",
                        selection: Binding(
                            get: { task.dueAt ?? app.calendar.date(day: task.plannedDay ?? app.today, minutesFromMidnight: app.settings.workdayEndMinutes) },
                            set: { value in update(task) { $0.dueAt = value } }
                        ),
                        displayedComponents: [.date, .hourAndMinute]
                    )
                    .labelsHidden()
                    if task.dueAt != nil {
                        Button {
                            update(task) { $0.dueAt = nil }
                        } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary)
                        }
                        .buttonStyle(.plain)
                        .help("Remove deadline")
                        .accessibilityLabel("Remove deadline")
                    }
                }

                if !model.reminders.isEmpty {
                    VStack(alignment: .leading, spacing: 3) {
                        SectionLabel(text: "Reminders")
                        ForEach(model.reminders) { reminder in
                            HStack(spacing: 4) {
                                Image(systemName: "bell").font(.system(size: 9))
                                Text("\(reminder.kind.title) · \(app.formattedTime(reminder.fireAt))")
                                    .font(.caption2)
                            }
                            .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }

    private func progress(_ task: WorkTask) -> some View {
        Card("Progress", systemImage: "chart.bar") {
            let percent = model.progressDraft.map(Int.init) ?? task.completionPercent
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("\(percent)%")
                        .font(.title3.weight(.semibold).monospacedDigit())
                    Spacer()
                    Text("\(formatMinutes(model.totalSeconds / 60)) logged")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if model.checklist.percentDone != nil {
                    ProgressView(value: Double(percent), total: 100)
                    Text("Follows the checklist.").font(.caption).foregroundStyle(.secondary)
                } else { Slider(
                    value: Binding(
                        get: { model.progressDraft ?? Double(task.completionPercent) },
                        set: { value in
                            if model.progressDraft != nil {
                                // Mid-drag: only move the thumb.
                                model.progressDraft = value
                            } else {
                                // Keyboard or accessibility adjustment: no
                                // drag to wait for, save right away.
                                commitProgress(Int(value))
                            }
                        }
                    ),
                    in: 0...100,
                    step: 10,
                    onEditingChanged: { editing in
                        if editing {
                            model.progressDraft = Double(task.completionPercent)
                        } else if let value = model.progressDraft {
                            model.progressDraft = nil
                            commitProgress(Int(value))
                        }
                    }
                )
                .accessibilityLabel("Progress")
                .accessibilityValue("\(percent) percent")
                }

                if task.carriedOverCount > 0 || !model.delayDraft.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        SectionLabel(text: "Delay reason")
                        HStack {
                            TextField("Why did this slip?", text: Binding(
                                get: { model.delayDraft },
                                set: {
                                    model.delayDraft = $0
                                    model.isDelayDraftDirty = true
                                }
                            ))
                            .textFieldStyle(.roundedBorder)
                            .font(.caption)
                            Button("Save") {
                                let reason = model.delayDraft
                                let taskID = task.id
                                model.isDelayDraftDirty = false
                                act { try await app.environment.tasks.recordDelay(taskID, reason: reason) }
                            }
                            .controlSize(.small)
                            .disabled(model.delayDraft.trimmingCharacters(in: .whitespaces).isEmpty)
                        }
                    }
                }
            }
        }
    }

    private func workLog(_ task: WorkTask) -> some View {
        Card("Work notes", systemImage: "note.text") {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    TextField("Add a progress note…", text: Binding(
                        get: { model.noteDraft },
                        set: { model.noteDraft = $0 }
                    ))
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { addNote(task) }
                    Button("Add") { addNote(task) }
                        .controlSize(.small)
                        .disabled(model.noteDraft.trimmingCharacters(in: .whitespaces).isEmpty)
                }

                if model.notes.isEmpty {
                    Text("No notes yet.").font(.caption).foregroundStyle(.secondary)
                } else {
                    ForEach(model.notes.reversed()) { note in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(note.body).font(.callout).fixedSize(horizontal: false, vertical: true)
                            Text(app.formattedTime(note.createdAt))
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                        .background(Theme.subtleBackground, in: RoundedRectangle(cornerRadius: 6))
                    }
                }

                if !model.sessions.isEmpty {
                    SectionLabel(text: "Work sessions", count: model.sessions.count)
                    ForEach(model.sessions.reversed()) { session in
                        HStack {
                            Image(systemName: session.isRunning ? "record.circle" : "clock")
                                .font(.system(size: 9))
                                .foregroundStyle(session.isRunning ? Theme.danger : .secondary)
                            Text(app.formattedTime(session.startedAt))
                            if let end = session.endedAt {
                                Text("→ \(app.formattedTime(end))")
                            }
                            Spacer()
                            Text(formatMinutes(session.seconds(now: Date()) / 60)).monospacedDigit()
                        }
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func attachmentsSection(_ task: WorkTask) -> some View {
        Card(
            "Attachments",
            subtitle: model.attachments.isEmpty ? nil : "^[\(model.attachments.count) file](inflect: true)",
            systemImage: "paperclip"
        ) {
            if model.attachments.isEmpty {
                Text("No files yet. Attach a document or grab a screenshot of what you're looking at.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 96, maximum: 120), spacing: 10)], spacing: 10) {
                    ForEach(model.attachments) { attachment in
                        attachmentTile(attachment)
                    }
                }
            }
        } accessory: {
            HStack(spacing: 14) {
                if model.isCapturingScreenshot {
                    ProgressView().controlSize(.small)
                } else {
                    Button {
                        captureScreenshot(task)
                    } label: {
                        Image(systemName: "camera.viewfinder")
                    }
                    .buttonStyle(.plain)
                    .help("Capture a screenshot and attach it")
                    .accessibilityLabel("Capture a screenshot and attach it")
                }
                Button {
                    addFiles(task)
                } label: {
                    Image(systemName: "paperclip")
                }
                .buttonStyle(.plain)
                .help("Attach a file")
                .accessibilityLabel("Attach a file")
            }
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(.secondary)
        }
    }

    private func attachmentTile(_ attachment: TaskAttachment) -> some View {
        let url = app.environment.attachments.url(for: attachment)
        return VStack(spacing: 4) {
            Group {
                if attachment.isPreviewable, let image = NSImage(contentsOf: url) {
                    Image(nsImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                } else {
                    Image(systemName: attachment.kind.symbolName)
                        .font(.system(size: 26))
                        .foregroundStyle(.secondary)
                }
            }
            .frame(width: 88, height: 64)
            .background(Theme.subtleBackground, in: RoundedRectangle(cornerRadius: 6))
            .clipShape(RoundedRectangle(cornerRadius: 6))

            Text(attachment.displayName)
                .font(.caption2)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(width: 88)
            Text(attachment.formattedSize)
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { NSWorkspace.shared.open(url) }
        .contextMenu {
            Button("Open") { NSWorkspace.shared.open(url) }
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            Divider()
            Button("Delete", role: .destructive) { deleteAttachment(attachment) }
        }
        .help(attachment.displayName)
    }

    private func addFiles(_ task: WorkTask) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.prompt = "Attach"
        guard panel.runModal() == .OK else { return }
        let urls = panel.urls
        act {
            for url in urls {
                try await app.environment.tasks.addAttachment(task.id, fileURL: url)
            }
        }
    }

    private func captureScreenshot(_ task: WorkTask) {
        model.isCapturingScreenshot = true
        Task {
            defer { model.isCapturingScreenshot = false }
            let result = await ScreenshotCaptureService.captureInteractively()
            guard case let .captured(data) = result else { return }
            let formatter = DateFormatter()
            formatter.calendar = app.calendar
            formatter.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
            let name = "Screenshot \(formatter.string(from: app.environment.timeSource.now)).png"
            await app.perform {
                try await app.environment.tasks.addAttachment(task.id, data: data, displayName: name, kind: .screenshot)
            }
        }
    }

    private func deleteAttachment(_ attachment: TaskAttachment) {
        act { try await app.environment.tasks.removeAttachment(attachment) }
    }

    private var timeline: some View {
        Card("History", systemImage: "clock.arrow.circlepath") {
            if model.events.isEmpty {
                Text("No activity recorded.").font(.caption).foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(model.events.reversed()) { event in
                        HStack(alignment: .top, spacing: 8) {
                            Circle().fill(Theme.accent.opacity(0.5)).frame(width: 5, height: 5).padding(.top, 5)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(eventLabel(event)).font(.caption.weight(.medium))
                                if let detail = event.detail, !detail.isEmpty {
                                    Text(detail).font(.caption2).foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                Text(timestamp(event.at)).font(.caption2).foregroundStyle(.tertiary)
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: - Helpers

    private func labeledPicker<Value: Hashable, Content: View>(
        _ title: LocalizedStringKey,
        selection: Binding<Value>,
        @ViewBuilder content: () -> Content
    ) -> some View {
        HStack {
            Text(title).font(.caption).foregroundStyle(.secondary).frame(width: 70, alignment: .leading)
            Picker(title, selection: selection) { content() }
                .labelsHidden()
        }
    }

    private func eventLabel(_ event: TaskEvent) -> String {
        switch event.kind {
        case .created: "Created"
        case .statusChanged: event.toStatus.map { "Moved to \($0.title)" } ?? "Status changed"
        case .rescheduled: "Rescheduled"
        case .carriedOver: "Carried over"
        case .sessionStarted: "Started working"
        case .sessionStopped: "Stopped working"
        case .progressNote: "Progress note"
        case .delayRecorded: "Delay recorded"
        case .priorityChanged: "Priority changed"
        case .reminderFired: "Reminder delivered"
        case .generatedFromTemplate: "Generated from a recurring rule"
        case .movedToTrash: "Moved to Trash"
        case .restoredFromTrash: "Restored from Trash"
        }
    }

    private func timestamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.calendar = app.calendar
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }

    /// Saves the title draft to the task this view was created for. Uses the
    /// captured `taskID`, never "whatever is selected now", so a draft can
    /// only ever land on the task it was typed into.
    private func commitTitle() {
        guard let task = model.task, task.id == taskID, task.status.isOpen else { return }
        let title = model.titleDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else {
            model.titleDraft = task.title
            return
        }
        guard title != task.title else { return }
        update(task) { $0.title = title }
    }

    private func commitProgress(_ percent: Int) {
        guard model.task?.completionPercent != percent else { return }
        model.task?.completionPercent = percent
        let taskID = taskID
        act { try await app.environment.tasks.setProgress(taskID, percent: percent) }
    }

    private func commandButton(_ command: TaskCommand, for task: WorkTask) -> some View {
        Button {
            app.send(command, to: task.id)
        } label: {
            Label(command.title(for: task), systemImage: command.symbolName)
        }
    }

    /// Runs a task command for this task, rolling optimistic edits back if
    /// it fails.
    private func send(_ command: TaskCommand) {
        let taskID = taskID
        Task {
            let succeeded = await app.run(command, on: taskID)
            if !succeeded { await model.load(app, taskID: taskID) }
        }
    }

    private func lockedNotice(_ task: WorkTask) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "lock.fill").font(.system(size: 11)).padding(.top, 2)
            Text("This task is \(task.status.title.lowercased()), so its details are read-only. Reopen it to make changes.")
                .font(.caption)
                .fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(.secondary)
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.subtleBackground, in: RoundedRectangle(cornerRadius: 8))
    }

    private func addNote(_ task: WorkTask) {
        let body = model.noteDraft
        guard !body.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        model.noteDraft = ""
        act { try await app.environment.tasks.addProgressNote(task.id, body: body) }
    }

    private func update(_ task: WorkTask, _ transform: @escaping (inout WorkTask) -> Void) {
        // Edit the freshest copy, and show the change at once instead of
        // waiting for the save-and-reload round trip.
        let original = model.task?.id == task.id ? (model.task ?? task) : task
        var copy = original
        transform(&copy)
        model.task = copy
        // Send only the fields this edit changed, so a slower save can never
        // overwrite a status change (complete, cancel…) made in the meantime.
        let patch = TaskPatch(from: original, to: copy)
        guard !patch.isEmpty else { return }
        let id = task.id
        act { _ = try await app.environment.tasks.edit(id, patch) }
    }

    /// Runs a mutation. Edits are shown optimistically before they are
    /// saved; if the save fails, the panel reloads the stored task so it never
    /// keeps showing a value that was not written.
    private func act(_ operation: @escaping @Sendable () async throws -> Void) {
        let taskID = taskID
        Task {
            let succeeded = await app.perform(operation)
            if !succeeded { await model.load(app, taskID: taskID) }
        }
    }
}
