import AppKit
import SwiftUI
import os

/// Turns failures into something the user can read.
///
/// Errors are never swallowed: they are logged and shown. While the main
/// window is on screen the message is shown as RootView's alert; when the
/// window is closed (DaylOk keeps running in the menu bar) there is no view
/// to host that alert, so a standalone alert is raised instead — otherwise a
/// failed "Pause" from the menu bar would fail silently.
@MainActor
@Observable
public final class ErrorPresenter {
    @ObservationIgnored private let logger = Logger(subsystem: "com.daylok.app", category: "ui")

    /// The message RootView's alert shows. `nil` hides the alert.
    public var message: String?

    public init() {}

    /// Logs `error` and shows it in the main window's alert.
    public func present(_ error: any Error) {
        logger.error("\(String(describing: error), privacy: .public)")
        message = Self.message(for: error)
    }

    /// Logs `error` and shows it in a standalone alert, for when no window
    /// is on screen to host RootView's alert.
    public func presentDetached(_ error: any Error) {
        logger.error("\(String(describing: error), privacy: .public)")
        let text = Self.message(for: error)
        // Deferred so the modal loop never runs inside a SwiftUI update.
        Task { @MainActor in
            NSApp.activate()
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = String(localized: "Something went wrong")
            alert.informativeText = text
            alert.runModal()
        }
    }

    public func dismiss() {
        message = nil
    }

    nonisolated static func message(for error: any Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }
}
