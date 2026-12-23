import SwiftUI
import Domain
import Services

/// Shown once: two things that are off until the user says yes.
struct SetupOfferView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openSettings) private var openSettings
    @ViewState private var opensAtLogin = LoginItemService.status != .disabled
    @ViewState private var loginMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Get more out of Kynora").font(.title2.weight(.semibold))
                Text("Both are optional, and you can change them in Settings at any time.")
                    .foregroundStyle(.secondary)
            }

            offer(
                symbolName: "power",
                title: "Open Kynora when your Mac starts",
                detail: loginMessage ?? String(localized: "It waits quietly in the menu bar, so no reminder is missed."),
                isOn: opensAtLogin
            ) {
                Button("Turn On", action: enableLogin)
            }

            offer(
                symbolName: "externaldrive.badge.checkmark",
                title: "Back up automatically",
                detail: String(localized: "A daily copy on this Mac, attachments included, kept for a month."),
                isOn: app.settings.backup.isEnabled
            ) {
                Button("Turn On", action: enableBackup)
                Button("Set Up First…") {
                    app.router.settingsTab = .backup
                    dismiss()
                    openSettings()
                }
            }

            HStack {
                Spacer()
                Button(opensAtLogin && app.settings.backup.isEnabled ? "Done" : "Not Now") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(24)
        .frame(width: 500)
    }

    private func offer(
        symbolName: String,
        title: LocalizedStringKey,
        detail: String,
        isOn: Bool,
        @ViewBuilder buttons: () -> some View
    ) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: symbolName)
                .font(.title2)
                .foregroundStyle(Theme.accent)
                .frame(width: 30)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).fontWeight(.medium)
                    Text(detail).font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if isOn {
                    Label("On", systemImage: "checkmark.circle.fill").foregroundStyle(Theme.success)
                } else {
                    HStack { buttons() }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .background(Theme.subtleBackground, in: RoundedRectangle(cornerRadius: Theme.Metrics.cardCorner))
    }

    private func enableLogin() {
        do {
            try LoginItemService.setEnabled(true)
        } catch {
            loginMessage = error.localizedDescription
        }
        opensAtLogin = LoginItemService.status != .disabled
        if LoginItemService.status == .requiresApproval {
            loginMessage = String(localized: "Allow Kynora in System Settings → General → Login Items to finish.")
            LoginItemService.openSystemSettings()
        }
    }

    private func enableBackup() {
        var settings = app.settings
        settings.backup.isEnabled = true
        let updated = settings
        Task {
            await app.perform { try await app.environment.updateSettings(updated) }
            await app.environment.runAutomaticBackupIfDue()
        }
    }
}
