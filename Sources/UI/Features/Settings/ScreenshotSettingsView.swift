import SwiftUI
import UniformTypeIdentifiers
import Domain
import Services

/// Settings → Screenshots. Everything is off until the owner of this Mac
/// turns it on and confirms what that means.
struct ScreenshotSettingsView: View {
    @Environment(AppModel.self) private var app
    @Binding var preferences: ScreenshotPreferences

    @ViewState private var isConsentShown = false
    @ViewState private var isDeleteAllShown = false
    @ViewState private var isWorking = false
    @ViewState private var sample: (image: NSImage, bytes: Int)?
    @ViewState private var usage: (count: Int, bytes: Int) = (0, 0)
    @ViewState private var note: String?

    var body: some View {
        Form {
            Section {
                Toggle("Take screenshots while a task is running", isOn: Binding(
                    get: { preferences.isEnabled },
                    set: { if $0 { isConsentShown = true } else { preferences.isEnabled = false } }
                ))
                stateRow
                HStack {
                    Button("Take a Sample", action: takeSample).disabled(isWorking)
                    if isWorking { ProgressView().controlSize(.small) }
                    if let sample {
                        Text("\(sample.bytes.formatted(.byteCount(style: .file)))").font(.caption).foregroundStyle(.secondary)
                    }
                }
                if let sample {
                    Image(nsImage: sample.image).resizable().aspectRatio(contentMode: .fit)
                        .frame(maxHeight: 170).clipShape(RoundedRectangle(cornerRadius: 6))
                        .accessibilityLabel("Sample screenshot")
                }
            } footer: {
                caption("The menu bar icon always shows when Kynora is recording. Nothing is taken while no task is running, the screen is locked, or you are on a focus break.")
            }

            Section("When") {
                MinutesPicker(title: "Every", minutes: Binding(
                    get: { preferences.intervalMinutes },
                    set: { preferences.intervalMinutes = max(ScreenshotPreferences.minimumInterval, $0) }
                ), presets: [10, 20, 30])
                Toggle("Only during working hours", isOn: $preferences.onlyWorkingHours)
                Toggle("Also during overtime", isOn: $preferences.includesOvertime).disabled(!preferences.onlyWorkingHours)
            }

            Section {
                Picker("Capture", selection: $preferences.area) {
                    Text("Main screen").tag(ScreenshotPreferences.Area.mainScreen)
                    Text("All screens").tag(ScreenshotPreferences.Area.allScreens)
                    Text("Active window only").tag(ScreenshotPreferences.Area.activeWindow)
                }
                ForEach(preferences.excludedApps) { excluded in
                    HStack {
                        Text(excluded.name)
                        Spacer()
                        Button("Remove", systemImage: "minus.circle") { preferences.excludedApps.removeAll { $0 == excluded } }
                            .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary)
                    }
                }
                Button("Leave Out an App…", action: excludeApp)
            } header: {
                Text("What")
            } footer: {
                caption("Leave out your password manager, bank and private chats: their windows never appear in a screenshot.")
            }

            Section {
                Picker("Quality", selection: $preferences.quality) {
                    Text("Economy (1280 px)").tag(ScreenshotPreferences.Quality.economy)
                    Text("Standard (1600 px)").tag(ScreenshotPreferences.Quality.standard)
                    Text("Sharp (2048 px)").tag(ScreenshotPreferences.Quality.sharp)
                }
                Picker("Use at most", selection: $preferences.maxMegabytes) {
                    ForEach([100, 250, 500, 1_000, 2_000], id: \.self) { Text(($0 * 1_000_000).formatted(.byteCount(style: .file))).tag($0) }
                }
                Picker("Keep for", selection: $preferences.retentionDays) {
                    ForEach([7, 14, 30, 60, 90], id: \.self) { Text("\($0) days").tag($0) }
                }
                LabeledContent("In use", value: "\(usage.count) · \(usage.bytes.formatted(.byteCount(style: .file)))")
                HStack {
                    Button("Open Folder", action: openFolder)
                    Button("Delete All…", role: .destructive) { isDeleteAllShown = true }.disabled(usage.count == 0)
                }
            } header: {
                Text("Storage")
            } footer: {
                caption("Images are made small, up to about 150 KB each. A screen that did not change is not stored again. The oldest go first.")
            }

            Section("Tell me") {
                Toggle("Notification for every screenshot", isOn: $preferences.notifies)
                Toggle("With sound", isOn: $preferences.notifiesWithSound).disabled(!preferences.notifies)
                Toggle("Include in reports and Excel", isOn: $preferences.includesInReports)
            }

            emailSection
        }
        .formStyle(.grouped)
        .task(id: app.dataVersion) { await reload() }
        .alert("Record your screen?", isPresented: $isConsentShown) {
            Button("Turn On") {
                preferences.isEnabled = true
                Task {
                    _ = app.environment.screenshots.requestPermission()
                    await app.refreshScreenshotState()
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("While a task is running, Kynora takes a screenshot every \(preferences.intervalMinutes) minutes and keeps it on this Mac. Anything on the screen can be in it. Only turn this on for yourself, on your own Mac or with permission. You can pause it from the menu bar, delete images, and leave apps out.")
        }
        .confirmationDialog("Delete all screenshots?", isPresented: $isDeleteAllShown) {
            Button("Delete All", role: .destructive) {
                let service = app.environment.screenshots
                Task { await app.perform { try await service.deleteAll() } }
            }
        } message: {
            Text("The images are removed for good. Reports still say that they were deleted.")
        }
    }

    // MARK: - Email

    @ViewBuilder
    private var emailSection: some View {
        Section {
            Toggle("Email a progress summary", isOn: $preferences.email.isEnabled)
            Group {
                TextField("Send to", text: $preferences.email.recipient, prompt: Text("name@company.com"))
                if !preferences.email.recipient.isEmpty, !preferences.email.isRecipientValid {
                    Text("Enter one valid email address.").font(.caption).foregroundStyle(Theme.warning)
                }
                TextField("Send from", text: $preferences.email.sender, prompt: Text("Mail’s default account"))
                Picker("How often", selection: $preferences.email.schedule) {
                    Text("At the end of the workday").tag(ScreenshotPreferences.Email.Schedule.daily)
                    Text("Every hour").tag(ScreenshotPreferences.Email.Schedule.hourly)
                }
                Toggle("Let me check it before sending", isOn: $preferences.email.reviewsBeforeSending)
                Toggle("Attach the screenshots", isOn: $preferences.email.attachesScreenshots)
                HStack {
                    Button("Send a Test Email", action: sendTest).disabled(isWorking || !preferences.email.isRecipientValid)
                    if let note { Text(note).font(.caption).foregroundStyle(.secondary) }
                }
            }
            .disabled(!preferences.email.isEnabled)
        } header: {
            Text("Email")
        } footer: {
            caption("Sent through the Mail app and its accounts; Kynora never sees a password. Time without a running task is described in words, for example “No task running: 10:20–11:00”.")
        }
        .disabled(!preferences.isEnabled)
    }

    // MARK: - Rows

    @ViewBuilder
    private var stateRow: some View {
        switch app.screenshotState {
        case .off: EmptyView()
        case .needsPermission:
            VStack(alignment: .leading, spacing: 4) {
                Label("macOS does not allow Kynora to record the screen yet", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(Theme.warning)
                Button("Open System Settings") {
                    _ = app.environment.screenshots.requestPermission()
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                        NSWorkspace.shared.open(url)
                    }
                }
                .controlSize(.small)
                Text("After allowing it, macOS may ask you to reopen Kynora.").font(.caption).foregroundStyle(.secondary)
            }
        case let .paused(until):
            Label("Paused until \(app.formattedTime(until))", systemImage: "pause.circle").font(.caption).foregroundStyle(.secondary)
        case .waiting:
            Label("On, waiting for a running task in working hours", systemImage: "clock").font(.caption).foregroundStyle(.secondary)
        case .recording:
            Label("Recording", systemImage: "record.circle").font(.caption).foregroundStyle(Theme.danger)
        }
    }

    private func caption(_ text: LocalizedStringKey) -> some View {
        Text(text).font(.caption).foregroundStyle(.secondary)
    }

    // MARK: - Actions

    private func reload() async {
        await app.refreshScreenshotState()
        usage = (try? await app.environment.screenshots.usage()) ?? (0, 0)
    }

    private func takeSample() {
        isWorking = true
        Task {
            defer { isWorking = false }
            _ = app.environment.screenshots.requestPermission()
            do {
                let taken = try await app.environment.screenshots.takeSample()
                sample = NSImage(contentsOf: taken.file).map { ($0, taken.bytes) }
            } catch {
                app.present(error)
            }
        }
    }

    private func sendTest() {
        isWorking = true
        note = nil
        Task {
            defer { isWorking = false }
            do {
                try await app.environment.screenshots.sendTestMail()
                note = preferences.email.reviewsBeforeSending ? String(localized: "Opened in Mail") : String(localized: "Handed to Mail")
            } catch {
                app.present(error)
            }
        }
    }

    private func excludeApp() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowsMultipleSelection = true
        panel.prompt = String(localized: "Leave Out")
        guard panel.runModal() == .OK else { return }
        var apps = preferences.excludedApps
        for url in panel.urls {
            guard let id = Bundle(url: url)?.bundleIdentifier, !apps.contains(where: { $0.bundleID == id }) else { continue }
            apps.append(.init(bundleID: id, name: url.deletingPathExtension().lastPathComponent))
        }
        preferences.excludedApps = apps
    }

    private func openFolder() {
        let folder = app.environment.screenshots.folder
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        NSWorkspace.shared.open(folder)
    }
}
