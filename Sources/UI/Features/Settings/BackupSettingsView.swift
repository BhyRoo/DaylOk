import SwiftUI
import Domain
import Services

/// Settings → Backup: the schedule, what is kept, and doing it right now.
struct BackupSettingsView: View {
    @Environment(AppModel.self) private var app
    @Binding var preferences: BackupPreferences
    @Binding var cloud: CloudBackupPreferences
    var workdayEndMinutes: Int
    var onRestore: (URL) -> Void

    @ViewState private var status = AutoBackupService.Status()
    @ViewState private var isWorking = false
    @ViewState private var isCustomRetention = false

    private static let retentionChoices: [(title: LocalizedStringKey, days: Int?)] = [
        ("7 days", 7), ("14 days", 14), ("1 month", 30), ("3 months", 90), ("1 year", 365), ("Forever", nil),
    ]
    private static let customTag = -1
    private static let foreverTag = 0

    var body: some View {
        Form {
            Section {
                Toggle("Back up automatically", isOn: $preferences.isEnabled)
                Picker("How often", selection: $preferences.frequency) {
                    Text("Every day").tag(BackupPreferences.Frequency.daily)
                    Text("Every week").tag(BackupPreferences.Frequency.weekly)
                    Text("Only when I ask").tag(BackupPreferences.Frequency.manual)
                }
                .disabled(!preferences.isEnabled)
                if preferences.frequency != .manual {
                    timeRow.disabled(!preferences.isEnabled)
                }
            } footer: {
                Text("If your Mac is off at that time, the backup is made the next time Kynora opens.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("What to back up") {
                LabeledContent("Tasks, plans, notes and settings", value: String(localized: "Always"))
                Toggle("Attachment files", isOn: $preferences.includesAttachments)
            }

            Section {
                retentionRow
                spaceRow
            } header: {
                Text("How long to keep automatic backups")
            } footer: {
                Text("The newest backup is always kept. Backups you make yourself are never removed.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("Location") {
                LabeledContent("Folder") {
                    Text(app.environment.autoBackup.folder.path(percentEncoded: false))
                        .font(.caption).lineLimit(2).truncationMode(.middle).textSelection(.enabled)
                }
                HStack {
                    Button("Choose…", action: chooseFolder)
                    if preferences.folderPath != nil {
                        Button("Use Default") { preferences.folderPath = nil }
                    }
                    Button("Open Folder", action: openFolder)
                }
            }

            Section("Status") {
                if let failure = status.failure {
                    Label(failure, systemImage: "exclamationmark.triangle.fill").foregroundStyle(Theme.warning)
                }
                LabeledContent("Last backup", value: lastBackupText)
                LabeledContent("Backups", value: "\(status.count) · \(status.bytes.formatted(.byteCount(style: .file)))")
                HStack {
                    Button("Back Up Now", action: backUpNow).disabled(isWorking)
                    Button("Save a Copy…", action: saveCopy).disabled(isWorking)
                    Button("Restore…", action: restore).disabled(isWorking)
                    if isWorking { ProgressView().controlSize(.small) }
                }
            }

            CloudBackupSection(preferences: $cloud, isLocalBackupOn: preferences.isEnabled && preferences.frequency != .manual)
        }
        .formStyle(.grouped)
        .task(id: app.dataVersion) { await reload() }
    }

    // MARK: - Rows

    private var timeRow: some View {
        LabeledContent("Time") {
            HStack {
                if let minutes = preferences.timeMinutes {
                    DatePicker("Time", selection: Binding(
                        get: { app.calendar.date(day: app.today, minutesFromMidnight: minutes) },
                        set: { preferences.timeMinutes = app.calendar.minutesFromMidnight($0) }
                    ), displayedComponents: .hourAndMinute)
                    .labelsHidden()
                }
                Picker("Time", selection: Binding(
                    get: { preferences.timeMinutes == nil },
                    set: { preferences.timeMinutes = $0 ? nil : workdayEndMinutes }
                )) {
                    Text("End of the workday").tag(true)
                    Text("Set time").tag(false)
                }
                .labelsHidden()
                .fixedSize()
            }
        }
    }

    private var isRetentionCustom: Bool {
        isCustomRetention || !Self.retentionChoices.contains { $0.days == preferences.retentionDays }
    }

    private var retentionRow: some View {
        LabeledContent("Keep for") {
            HStack {
                if isRetentionCustom {
                    TextField("Days", value: Binding(
                        get: { preferences.retentionDays ?? 30 },
                        set: { preferences.retentionDays = min(max($0, 1), 3650) }
                    ), format: .number)
                    .labelsHidden().multilineTextAlignment(.trailing).frame(width: 54)
                    Text("days").foregroundStyle(.secondary)
                }
                Picker("Keep for", selection: Binding(
                    get: { isRetentionCustom ? Self.customTag : (preferences.retentionDays ?? Self.foreverTag) },
                    set: { choice in
                        isCustomRetention = choice == Self.customTag
                        if !isCustomRetention { preferences.retentionDays = choice == Self.foreverTag ? nil : choice }
                        else if preferences.retentionDays == nil { preferences.retentionDays = 30 }
                    }
                )) {
                    ForEach(Self.retentionChoices, id: \.days) { choice in
                        Text(choice.title).tag(choice.days ?? Self.foreverTag)
                    }
                    Divider()
                    Text("Custom…").tag(Self.customTag)
                }
                .labelsHidden()
                .fixedSize()
            }
        }
    }

    private var spaceRow: some View {
        Picker("Use at most", selection: $preferences.maxMegabytes) {
            Text("No limit").tag(Int?.none)
            ForEach([250, 500, 1_000, 5_000, 10_000], id: \.self) { megabytes in
                Text((megabytes * 1_000_000).formatted(.byteCount(style: .file))).tag(Int?.some(megabytes))
            }
        }
    }

    private var lastBackupText: String {
        guard let date = status.lastBackupAt else { return String(localized: "Never") }
        return "\(app.dayLabel(app.calendar.epochDay(for: date))), \(app.formattedTime(date))"
    }

    // MARK: - Actions

    private func reload() async {
        status = await app.environment.autoBackup.status()
    }

    private func work(_ operation: @escaping @Sendable () async throws -> Void) {
        isWorking = true
        Task {
            await app.perform(operation)
            isWorking = false
            await reload()
        }
    }

    private func backUpNow() {
        let environment = app.environment
        work { try await environment.backUpNow() }
    }

    private func saveCopy() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Kynora backup.\(BackupPackage.fileExtension)"
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let service = app.environment.autoBackup
        work { try await service.export(to: url) }
    }

    private func restore() {
        let panel = NSOpenPanel()
        panel.message = String(localized: "Choose a Kynora backup. A complete one replaces the data in Kynora now; a partial one is added to it.")
        panel.prompt = String(localized: "Restore")
        // A backup is a folder; older ones are single database files.
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = app.environment.autoBackup.folder
        guard panel.runModal() == .OK, let url = panel.url else { return }
        onRestore(url)
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = String(localized: "Use This Folder")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        preferences.folderPath = url.path(percentEncoded: false)
    }

    private func openFolder() {
        let folder = app.environment.autoBackup.folder
        if preferences.folderPath == nil {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        NSWorkspace.shared.open(folder)
    }
}
