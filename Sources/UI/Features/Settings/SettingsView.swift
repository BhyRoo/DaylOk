import SwiftUI
import UniformTypeIdentifiers
import Domain
import Services

/// Preferences window. Every value here is read by the planning, reminder and
/// recommendation engines — none of those rules are hardcoded.
public struct SettingsView: View {
    @Environment(AppModel.self) private var app
    @ViewState private var draft = AppSettings.default
    @ViewState private var isLoaded = false
    @ViewState private var launchAtLogin = false
    @ViewState private var loginItemStatus: LoginItemService.Status = .disabled
    @ViewState private var loginItemError: String?
    @ViewState private var databaseMode: DatabaseMode = .real
    @ViewState private var isRestoreConfirmationShown = false

    public init() {}

    public var body: some View {
        TabView {
            generalTab.tabItem { Label("General", systemImage: "gearshape") }
            workdayTab.tabItem { Label("Workday", systemImage: "clock") }
            notificationsTab.tabItem { Label("Reminders", systemImage: "bell") }
            categoriesTab.tabItem { Label("Categories", systemImage: "folder") }
            dataTab.tabItem { Label("Data", systemImage: "externaldrive") }
        }
        .frame(width: 560, height: 430)
        .alert("Backup restored", isPresented: $isRestoreConfirmationShown) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Your data, settings and reminders now match the backup.")
        }
        .task {
            guard !isLoaded else { return }
            draft = app.settings
            isLoaded = true
            loginItemStatus = LoginItemService.status
            launchAtLogin = loginItemStatus != .disabled
            databaseMode = DatabaseMode.current
        }
    }

    /// Switching which database is active only takes effect in a fresh
    /// process — the whole `AppEnvironment` (every repository, every cached
    /// view model) is built once around one open database.
    ///
    /// This relaunches immediately rather than asking the user to "quit and
    /// reopen": Kynora deliberately keeps running in the menu bar when its
    /// window closes, so a user who just closes the window never actually
    /// quits — and would keep seeing the old database indefinitely.
    private func switchDatabase(to mode: DatabaseMode) {
        do {
            try mode.activate()
            databaseMode = mode
            AppRelauncher.relaunch()
        } catch {
            app.present(error)
        }
    }

    // MARK: - Tabs

    private var generalTab: some View {
        Form {
            Section("Menu bar") {
                Toggle("Show Kynora in the menu bar", isOn: binding(\.showsMenuBarExtra))
                Toggle("Keep running when the window is closed", isOn: binding(\.keepsRunningWhenWindowClosed))
                Text(
                    draft.keepsRunningWhenWindowClosed
                        ? "Closing the window leaves Kynora running — reopen it from the menu bar or the Dock icon."
                        : "Closing the window quits Kynora, like an ordinary app."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Section("Login") {
                Toggle("Open Kynora at login", isOn: Binding(
                    get: { launchAtLogin },
                    set: { setLaunchAtLogin($0) }
                ))
                if let loginItemError {
                    Text(loginItemError).font(.caption).foregroundStyle(.red)
                } else if loginItemStatus == .requiresApproval {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("macOS needs you to approve this in System Settings.")
                            .font(.caption).foregroundStyle(.orange)
                        Button("Open System Settings…") { LoginItemService.openSystemSettings() }
                            .controlSize(.small)
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    private func setLaunchAtLogin(_ enabled: Bool) {
        do {
            try LoginItemService.setEnabled(enabled)
            loginItemError = nil
        } catch {
            loginItemError = error.localizedDescription
        }
        loginItemStatus = LoginItemService.status
        launchAtLogin = loginItemStatus != .disabled
    }

    private var workdayTab: some View {
        Form {
            Section("Working hours") {
                timePicker("Day starts", minutes: binding(\.workdayStartMinutes))
                timePicker("Day ends", minutes: binding(\.workdayEndMinutes))
                LabeledContent("Daily capacity", value: formatMinutes(draft.dailyCapacityMinutes))
            }
            Section("Working days") {
                HStack(spacing: 4) {
                    ForEach(Weekday.allCases, id: \.self) { weekday in
                        Toggle(weekday.shortName, isOn: Binding(
                            get: { draft.workingWeekdays.contains(weekday) },
                            set: { isOn in
                                var copy = draft
                                if isOn { copy.workingWeekdays.insert(weekday) }
                                else { copy.workingWeekdays.remove(weekday) }
                                apply(copy)
                            }
                        ))
                        .toggleStyle(.button)
                        .controlSize(.small)
                    }
                }
            }
            Section("Planning limits") {
                Picker("Default estimate", selection: binding(\.defaultEstimateMinutes)) {
                    ForEach([10, 15, 20, 30, 45, 60], id: \.self) { Text(formatMinutes($0)).tag($0) }
                }
                Stepper("At most \(draft.maxCriticalTasksPerDay) critical tasks a day",
                        value: binding(\.maxCriticalTasksPerDay), in: 1...10)
                Stepper("At most \(draft.maxHighPriorityTasksPerDay) high-priority tasks a day",
                        value: binding(\.maxHighPriorityTasksPerDay), in: 1...20)
                Stepper("Work on at most \(draft.maxRunningTasks) tasks at once",
                        value: binding(\.maxRunningTasks), in: AppSettings.runningTaskLimitRange)
            }
            Section("Recurring suggestions") {
                Stepper("Need at least \(draft.recommendationMinimumOccurrences) occurrences",
                        value: binding(\.recommendationMinimumOccurrences), in: 2...10)
                HStack {
                    Text("Minimum confidence")
                    Slider(value: binding(\.recommendationConfidence), in: 0.3...0.95, step: 0.05)
                    Text(formatPercent(draft.recommendationConfidence)).monospacedDigit().frame(width: 44)
                }
                Picker("Generate occurrences", selection: binding(\.recurringGenerationHorizonDays)) {
                    Text("7 days ahead").tag(7)
                    Text("14 days ahead").tag(14)
                    Text("30 days ahead").tag(30)
                }
            }
        }
        .formStyle(.grouped)
    }

    private var notificationsTab: some View {
        Form {
            Section {
                Toggle("Enable notifications", isOn: binding(\.notificationsEnabled))
                permissionRow
            }
            Section("What to notify about") {
                Toggle("Task start reminders", isOn: binding(\.taskStartRemindersEnabled))
                Toggle("Deadline reminders", isOn: binding(\.deadlineRemindersEnabled))
                Toggle("Overdue alerts", isOn: binding(\.overdueRemindersEnabled))
                Picker("Deadline lead time", selection: binding(\.deadlineLeadMinutes)) {
                    ForEach([10, 15, 30, 60, 120], id: \.self) { Text(formatMinutes($0)).tag($0) }
                }
                Text("Critical work is warned four times earlier than this, high priority twice.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .disabled(!draft.notificationsEnabled)

            Section("Daily routine") {
                Toggle("Morning planning reminder", isOn: binding(\.morningPlanningReminderEnabled))
                timePicker("Morning reminder at", minutes: binding(\.morningPlanningMinutes))
                Toggle("End-of-day review reminder", isOn: binding(\.dailyReviewReminderEnabled))
                timePicker("Review reminder at", minutes: binding(\.dailyReviewMinutes))
            }
            .disabled(!draft.notificationsEnabled)
        }
        .formStyle(.grouped)
    }

    @ViewBuilder
    private var permissionRow: some View {
        switch app.notificationPermission {
        case .authorised:
            Label("macOS notifications are allowed", systemImage: "checkmark.circle.fill")
                .foregroundStyle(Theme.success)
                .font(.caption)
        case .denied:
            VStack(alignment: .leading, spacing: 4) {
                Label("Notifications are blocked in System Settings", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(Theme.warning)
                    .font(.caption)
                Button("Open System Settings") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.notifications") {
                        NSWorkspace.shared.open(url)
                    }
                }
                .controlSize(.small)
            }
        case .notDetermined:
            Button("Allow notifications…") {
                Task { await app.requestNotificationPermission() }
            }
            .controlSize(.small)
        case .unavailable:
            Label("Notifications are unavailable in this build", systemImage: "bell.slash")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var categoriesTab: some View {
        CategorySettingsView()
    }

    private var dataTab: some View {
        Form {
            Section("Backup") {
                LabeledContent("Database", value: app.environment.databaseURL.path)
                    .font(.caption)
                HStack {
                    Button("Back up now…") { backup() }
                    Button("Restore from backup…") { restore() }
                }
            }
            Section("Portable archive") {
                Text("A JSON archive holds every task, session, note and recurring rule — useful for moving between machines.")
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    Button("Export archive…") { exportArchive() }
                    Button("Import archive…") { importArchive() }
                }
            }
            Section("Sample data") {
                if databaseMode == .example {
                    Label("You're viewing example data — a separate database from your own.", systemImage: "eye")
                        .font(.caption).foregroundStyle(.orange)
                    Text("Nothing here touches your real records. Reload to get a fresh set of dates, or switch back any time.")
                        .font(.caption).foregroundStyle(.secondary)
                    HStack {
                        Button("Reload sample data") {
                            Task {
                                await app.perform { try await DemoData().seed(into: app.environment) }
                                await app.reloadCategories()
                            }
                        }
                        Button("Return to my data") { switchDatabase(to: .real) }
                            .buttonStyle(.borderedProminent)
                    }
                } else {
                    Text("Opens a completely separate, disposable database filled with a few weeks of realistic sample work — so you can see how planning, recurrence and reports behave without touching your own records at all.")
                        .font(.caption).foregroundStyle(.secondary)
                    Button("Try example data…") { switchDatabase(to: .example) }
                }
            }
            Section {
                Text("All data stays on this Mac. There is no account and nothing is uploaded.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - Helpers

    private func binding<Value>(_ keyPath: WritableKeyPath<AppSettings, Value>) -> Binding<Value> {
        Binding(
            get: { draft[keyPath: keyPath] },
            set: { value in
                var copy = draft
                copy[keyPath: keyPath] = value
                apply(copy)
            }
        )
    }

    private func apply(_ settings: AppSettings) {
        draft = settings
        Task { await app.perform { try await app.environment.updateSettings(settings) } }
    }

    private func timePicker(_ title: LocalizedStringKey, minutes: Binding<Int>) -> some View {
        DatePicker(
            title,
            selection: Binding(
                get: { app.calendar.date(day: app.today, minutesFromMidnight: minutes.wrappedValue) },
                set: { minutes.wrappedValue = app.calendar.minutesFromMidnight($0) }
            ),
            displayedComponents: .hourAndMinute
        )
    }

    private func backup() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Kynora-backup.sqlite"
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await app.perform { try await app.environment.backup.backup(to: url) } }
    }

    private func restore() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            // Only report success when the restore actually went through —
            // `perform` has already surfaced the error otherwise.
            let restored = await app.perform { try await app.environment.restoreBackup(from: url) }
            if restored {
                await app.reloadCategories()
                draft = app.settings
                isRestoreConfirmationShown = true
            }
        }
    }

    private func exportArchive() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Kynora-archive.json"
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            await app.perform {
                let data = try await app.environment.backup.exportArchive()
                try data.write(to: url, options: .atomic)
            }
        }
    }

    private func importArchive() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            let imported = await app.perform {
                let data = try Data(contentsOf: url)
                try await app.environment.importArchive(data)
            }
            if imported {
                await app.reloadCategories()
                draft = app.settings
            }
        }
    }
}

/// Category management: create, rename, recolour, merge and delete.
struct CategorySettingsView: View {
    @Environment(AppModel.self) private var app
    @ViewState private var newName = ""
    @ViewState private var newColor = Theme.Hex.blue
    @ViewState private var usage: [CategoryID: Int] = [:]
    @ViewState private var mergeSource: CategoryID?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                TextField("New category", text: $newName)
                    .textFieldStyle(.roundedBorder)
                Picker("Colour", selection: $newColor) {
                    ForEach(Theme.categoryPalette, id: \.hex) { swatch in
                        Circle().fill(Color(hex: swatch.hex)).frame(width: 12, height: 12)
                            .accessibilityLabel(Text(swatch.name))
                            .tag(swatch.hex)
                    }
                }
                .labelsHidden()
                .frame(width: 60)
                Button("Add") {
                    let name = newName
                    let color = newColor
                    newName = ""
                    Task {
                        await app.perform {
                            _ = try await app.environment.categoriesService.create(
                                name: name, colorHex: color, symbolName: "folder"
                            )
                        }
                        await app.reloadCategories()
                    }
                }
                .disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty)
            }

            List {
                ForEach(app.categories) { category in
                    HStack(spacing: 8) {
                        Circle().fill(Color(hex: category.colorHex)).frame(width: 10, height: 10)
                            .accessibilityHidden(true)
                        Text(category.name)
                        Spacer()
                        Text(formatTaskCount(usage[category.id] ?? 0))
                            .font(.caption).foregroundStyle(.secondary)
                        Menu {
                            Menu("Merge into") {
                                ForEach(app.categories.filter { $0.id != category.id }) { target in
                                    Button(target.name) { merge(category.id, into: target.id) }
                                }
                            }
                            Button("Delete", role: .destructive) { delete(category.id) }
                        } label: {
                            Image(systemName: "ellipsis.circle")
                        }
                        .accessibilityLabel("Actions for \(category.name)")
                        .help("Merge or delete this category")
                        .menuStyle(.borderlessButton)
                        .frame(width: 24)
                    }
                }
            }
            .listStyle(.inset)

            Text("Deleting a category never deletes its tasks — they keep the name for the record and become uncategorised.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(16)
        .task(id: app.dataVersion) { await loadUsage() }
    }

    private func loadUsage() async {
        var counts: [CategoryID: Int] = [:]
        for category in app.categories {
            counts[category.id] = (try? await app.environment.categoriesService.usageCount(category.id)) ?? 0
        }
        usage = counts
    }

    private func delete(_ id: CategoryID) {
        Task {
            await app.perform { try await app.environment.categoriesService.delete(id) }
            await app.reloadCategories()
        }
    }

    private func merge(_ source: CategoryID, into destination: CategoryID) {
        Task {
            await app.perform { try await app.environment.categoriesService.merge(source, into: destination) }
            await app.reloadCategories()
        }
    }
}
