import SwiftUI
import Domain
import Services

/// Settings → Data: remove leftover sample tasks, or start over.
struct EraseDataSection: View {
    @Environment(AppModel.self) private var app
    /// Settings may have been reset; the caller shows the new ones.
    var onErased: () -> Void

    @ViewState private var sampleCount = 0
    @ViewState private var isConfirmingSample = false
    @ViewState private var isErasePresented = false
    @ViewState private var isWorking = false
    @ViewState private var safetyCopy: URL?

    var body: some View {
        Section("Clean up") {
            if sampleCount > 0 {
                LabeledContent {
                    Button("Remove Sample Tasks…") { isConfirmingSample = true }
                } label: {
                    Text("\(formatTaskCount(sampleCount)) from the sample data")
                    Text("An older version put them among your own.")
                }
            }
            LabeledContent {
                Button("Reset…", role: .destructive) { isErasePresented = true }
            } label: {
                Text("Start over")
                Text("Erase your tasks, or everything. A backup is made first.")
            }
            if isWorking { ProgressView().controlSize(.small) }
            if let safetyCopy {
                LabeledContent {
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([safetyCopy]) }
                } label: {
                    Label("Done. Your old data is in a backup.", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(Theme.success)
                }
            }
        }
        .disabled(isWorking)
        .task(id: app.dataVersion) {
            sampleCount = (try? await DemoData.taskCount(in: app.environment)) ?? 0
        }
        .confirmationDialog("Remove \(formatTaskCount(sampleCount)) from the sample data?", isPresented: $isConfirmingSample) {
            Button("Remove", role: .destructive) {
                let environment = app.environment
                run { try await environment.removeSampleData() }
            }
        } message: {
            Text("Your own tasks stay. A backup is made first.")
        }
        .sheet(isPresented: $isErasePresented) {
            EraseDataSheet { scope in
                let environment = app.environment
                run { try await environment.eraseData(scope) }
            }
        }
    }

    private func run(_ operation: @escaping @Sendable () async throws -> URL) {
        isWorking = true
        safetyCopy = nil
        Task {
            safetyCopy = await app.eraseData(operation)
            isWorking = false
            onErased()
        }
    }
}

/// Chooses how much to erase and says exactly what that means.
struct EraseDataSheet: View {
    @Environment(\.dismiss) private var dismiss
    var onErase: (EraseScope) -> Void
    @ViewState private var scope = EraseScope.work

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Reset Kynora").font(.title2.weight(.semibold))
            Picker("What to erase", selection: $scope) {
                Text("Tasks and history only").tag(EraseScope.work)
                Text("Everything (factory reset)").tag(EraseScope.everything)
            }
            .pickerStyle(.radioGroup)
            .labelsHidden()

            VStack(alignment: .leading, spacing: 6) {
                Label("Erased: tasks (Backlog, Upcoming and Trash too), work sessions, plans, notes, recurring rules and attachments.", systemImage: "trash")
                if scope == .everything {
                    Label("Also erased: your categories and all settings, including reminders and backup.", systemImage: "gearshape")
                } else {
                    Label("Kept: your categories and settings.", systemImage: "checkmark.circle")
                }
                Label("Not touched: calendar events and your existing backups.", systemImage: "calendar")
                Label("A complete backup is made first. If it fails, nothing is erased.", systemImage: "externaldrive.badge.checkmark")
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)

            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(scope == .everything ? "Erase Everything" : "Erase Tasks", role: .destructive) {
                    dismiss()
                    onErase(scope)
                }
            }
        }
        .padding(24)
        .frame(width: 480)
    }
}
