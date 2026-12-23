import SwiftUI
import Domain
import Services

/// Settings → Backup → Cloud copy.
struct CloudBackupSection: View {
    @Environment(AppModel.self) private var app
    @Binding var preferences: CloudBackupPreferences
    var isLocalBackupOn: Bool

    @ViewState private var places: [CloudBackupService.Place] = []
    @ViewState private var status = AutoBackupService.Status()
    @ViewState private var isWorking = false
    @ViewState private var note: String?
    @ViewState private var hasPassword = false
    @ViewState private var isPasswordShown = false
    @ViewState private var password = ""
    @ViewState private var repeated = ""

    private static let parts: [(CloudBackupPreferences.Part, LocalizedStringKey)] = [
        (.plans, "Daily plans and working hours"), (.notes, "Notes"), (.recurring, "Recurring tasks"),
        (.reminders, "Reminders"), (.habits, "Habits"), (.settings, "Settings"), (.attachments, "Attachment files"),
    ]

    var body: some View {
        Group {
            Section {
                Toggle("Also keep a copy in the cloud", isOn: $preferences.isEnabled)
                if preferences.isEnabled {
                    destinationRow
                    Picker("When", selection: $preferences.schedule) {
                        Text("After every local backup").tag(CloudBackupPreferences.Schedule.withLocal)
                        Text("Every week").tag(CloudBackupPreferences.Schedule.weekly)
                        Text("Only when I ask").tag(CloudBackupPreferences.Schedule.manual)
                    }
                    if preferences.schedule == .withLocal, !isLocalBackupOn {
                        Text("Automatic local backups are off, so this only follows “Back Up Now”.")
                            .font(.caption).foregroundStyle(Theme.warning)
                    }
                }
            } header: {
                Text("Advanced: cloud copy")
            } footer: {
                Text("Kynora puts finished backups in the folder of a cloud app on this Mac, and that app uploads them. Kynora needs no account, and cannot see whether the upload has finished. This is a backup, not a sync between Macs.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            if preferences.isEnabled {
                Section {
                    Picker("Data", selection: Binding(
                        get: { preferences.parts != nil },
                        set: { preferences.parts = $0 ? Set(CloudBackupPreferences.Part.allCases) : nil }
                    )) {
                        Text("Complete").tag(false)
                        Text("Let me choose").tag(true)
                    }
                    if let parts = preferences.parts {
                        LabeledContent("Tasks, categories, projects and work sessions", value: String(localized: "Always"))
                        ForEach(Self.parts, id: \.0) { part, title in
                            Toggle(title, isOn: Binding(
                                get: { parts.contains(part) },
                                set: { if $0 { preferences.parts?.insert(part) } else { preferences.parts?.remove(part) } }
                            ))
                        }
                    }
                    Picker("Period", selection: $preferences.months) {
                        Text("Everything").tag(Int?.none)
                        ForEach([1, 3, 6, 12], id: \.self) { Text("Last ^[\($0) month](inflect: true)").tag(Int?.some($0)) }
                    }
                    if preferences.isPartial {
                        Label("This copy is not complete. Restoring it adds to the data in Kynora instead of replacing it. Open tasks are always included.", systemImage: "info.circle")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Picker("Keep for", selection: $preferences.retentionDays) {
                        ForEach([7, 14, 30, 90, 365], id: \.self) { Text("\($0) days").tag(Int?.some($0)) }
                        Text("Forever").tag(Int?.none)
                    }
                    Picker("Use at most", selection: $preferences.maxMegabytes) {
                        Text("No limit").tag(Int?.none)
                        ForEach([250, 500, 1_000, 5_000], id: \.self) { Text(($0 * 1_000_000).formatted(.byteCount(style: .file))).tag(Int?.some($0)) }
                    }
                }
                Section {
                    Toggle("Protect with a password", isOn: Binding(
                        get: { preferences.isEncrypted },
                        set: { if $0, !hasPassword { isPasswordShown = true } else { preferences.isEncrypted = $0 } }
                    ))
                    if preferences.isEncrypted { Button("Change Password…") { isPasswordShown = true } }
                } footer: {
                    Text("Without the password nobody can open the copy, and neither can you: a forgotten password cannot be recovered.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section {
                    if let failure = status.failure {
                        Label(failure, systemImage: "exclamationmark.triangle.fill").foregroundStyle(Theme.warning)
                    }
                    LabeledContent("Last copy", value: status.lastBackupAt.map {
                        "\(app.dayLabel(app.calendar.epochDay(for: $0))), \(app.formattedTime($0))"
                    } ?? String(localized: "Never"))
                    LabeledContent("Copies", value: "\(status.count) · \(status.bytes.formatted(.byteCount(style: .file)))")
                    HStack {
                        Button("Copy Now") { work(done: nil) { try await $0.copyNow() } }
                        Button("Test Folder") { work(done: String(localized: "The folder works")) { try await $0.testDestination() } }
                        if isWorking { ProgressView().controlSize(.small) }
                        if let note { Text(note).font(.caption).foregroundStyle(.secondary) }
                    }
                    .disabled(isWorking || preferences.folderPath == nil)
                }
            }
        }
        // Cloud folders are only touched once the user turned this on: macOS
        // asks for permission when an app reads them.
        .task(id: Key(version: app.dataVersion, isEnabled: preferences.isEnabled)) {
            guard preferences.isEnabled else { return }
            hasPassword = app.environment.cloudBackup.hasPassword()
            status = await app.environment.cloudBackup.status()
            places = await app.environment.cloudBackup.availablePlaces()
        }
        .sheet(isPresented: $isPasswordShown) { passwordSheet }
    }

    private struct Key: Hashable { var version: Int, isEnabled: Bool }

    private var destinationRow: some View {
        LabeledContent("Folder") {
            VStack(alignment: .trailing, spacing: 4) {
                Menu(places.first { $0.url.path == preferences.folderPath }?.name ?? preferences.folderPath.map { URL(fileURLWithPath: $0).lastPathComponent } ?? String(localized: "Choose…")) {
                    ForEach(places) { place in Button(place.name) { preferences.folderPath = place.url.path } }
                    if !places.isEmpty { Divider() }
                    Button("Other Folder…", action: chooseFolder)
                }
                .fixedSize()
                if let folder = app.environment.cloudBackup.folder {
                    Text(folder.path(percentEncoded: false)).font(.caption).foregroundStyle(.secondary)
                        .lineLimit(2).truncationMode(.middle).textSelection(.enabled)
                }
            }
        }
    }

    private var passwordSheet: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Password for the cloud copy").font(.headline)
            Text("Keep it somewhere safe outside this Mac. Copies made earlier keep their old password.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            SecureField("Password (at least 8 characters)", text: $password)
            SecureField("Repeat password", text: $repeated)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { closePassword() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    do {
                        try app.environment.cloudBackup.setPassword(password)
                        hasPassword = true
                        preferences.isEncrypted = true
                        closePassword()
                    } catch {
                        app.present(error)
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(password.count < 8 || password != repeated)
            }
        }
        .padding(20)
        .frame(width: 380)
    }

    private func closePassword() {
        password = ""
        repeated = ""
        isPasswordShown = false
    }

    private func work(done: String?, _ operation: @escaping @Sendable (CloudBackupService) async throws -> Void) {
        isWorking = true
        note = nil
        let service = app.environment.cloudBackup
        Task {
            if await app.perform({ try await operation(service) }) { note = done }
            status = await service.status()
            isWorking = false
        }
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
}
