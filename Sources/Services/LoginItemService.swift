import Foundation
import ServiceManagement

/// Thin wrapper over `SMAppService` so the Settings screen can offer
/// "Open Kynora at login" without knowing the underlying API shape.
///
/// Kynora is a regular, non-sandboxed app bundle, so it registers *itself* as
/// a login item — no separate helper target is needed (that limitation only
/// applied to the older `SMLoginItemSetEnabled` API).
public enum LoginItemService: Sendable {
    public enum Status: Sendable, Equatable {
        /// Registered and will launch at login.
        case enabled
        /// Not registered.
        case disabled
        /// Registered, but the user must approve it in System Settings
        /// before it will actually run — surfaced in the UI so the toggle
        /// doesn't silently lie about what will happen.
        case requiresApproval
    }

    public static var status: Status {
        switch SMAppService.mainApp.status {
        case .enabled: .enabled
        case .requiresApproval: .requiresApproval
        case .notRegistered, .notFound: .disabled
        @unknown default: .disabled
        }
    }

    public static func setEnabled(_ enabled: Bool) throws {
        if enabled {
            try SMAppService.mainApp.register()
        } else {
            try SMAppService.mainApp.unregister()
        }
    }

    /// Deep-links to the Login Items pane, for when the user needs to
    /// approve Kynora after registering it.
    public static func openSystemSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }
}
