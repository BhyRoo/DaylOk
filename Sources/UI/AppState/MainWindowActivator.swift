import AppKit

/// Owns the reference to the main window and knows how to bring it forward.
///
/// `openWindow(id:)` alone only reorders Kynora's own windows — it does not
/// activate the app, so the window can "open" invisibly behind whatever app
/// is currently frontmost. This activates the app first and then reuses the
/// live window. When there is no live window, the caller falls back to
/// `openWindow(id:)`, which only a View's environment can do.
@MainActor
public final class MainWindowActivator {
    /// The live main window, captured by `WindowAccessor`.
    public weak var window: NSWindow? {
        didSet { if window != nil { hasAttachedWindow = true } }
    }

    /// True once a main window has existed. Before that (at launch) a missing
    /// window means "not created yet", not "closed by the user".
    public private(set) var hasAttachedWindow = false

    /// Opens the main window after it was closed. Only SwiftUI can do that, so
    /// the scene hands its `openWindow` action over at launch.
    public var openWindow: (() -> Void)?

    public init() {}

    /// Brings the window forward, opening it first if it was closed.
    public func show() {
        bringToFront()
        if !hasVisibleWindow { openWindow?() }
    }

    public var hasVisibleWindow: Bool {
        window?.isVisible ?? false
    }

    /// True when the user closed (or hid) the main window, so nothing on
    /// screen can host an in-window alert.
    public var isWindowClosed: Bool {
        hasAttachedWindow && !hasVisibleWindow
    }

    /// Brings the main window to the front of every app, not just Kynora's
    /// own windows.
    public func bringToFront() {
        NSApp.activate()
        if let window, window.isVisible {
            window.makeKeyAndOrderFront(nil)
        }
    }
}
