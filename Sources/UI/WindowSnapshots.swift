import AppKit
import SwiftUI
import Domain
import Services

/// Captures the app's own window to PNG files, one per screen.
///
/// There are no Xcode previews on a Command Line Tools install, and screen
/// recording is a privacy-gated API — but an application may always draw its
/// *own* window into a bitmap. That makes this both a way to look at the UI
/// and a genuine end-to-end check that every screen renders with real data.
///
/// Enabled by setting `KYNORA_SNAPSHOT_DIR`; the app seeds demo data into a
/// temporary database, walks the sidebar, and quits.
public enum WindowSnapshots {
    public static var requestedDirectory: URL? {
        ProcessInfo.processInfo.environment["KYNORA_SNAPSHOT_DIR"].map { URL(fileURLWithPath: $0) }
    }

    @MainActor
    public static func run(app: AppModel, directory: URL) async {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        // Let the first layout pass finish before touching the window.
        try? await Task.sleep(for: .milliseconds(1_200))

        // Taller than the normal launch size, so a long page's content isn't
        // cropped by the viewport the way scrolling would be in normal use.
        if let window = NSApp.windows.first(where: { !$0.isSheet && $0.contentView != nil }) {
            var frame = window.frame
            frame.size.height = 1160
            window.setFrame(frame, display: true)
        }

        for destination in Destination.allCases {
            app.destination = destination
            app.selectedTaskID = nil
            try? await Task.sleep(for: .milliseconds(900))
            capture(named: destination.rawValue, into: directory)
            if destination == .backlog {
                for scope in [TaskListScope.scheduled, .done, .all] {
                    app.router.backlogScope = scope
                    try? await Task.sleep(for: .milliseconds(600))
                    capture(named: "backlog-\(scope.rawValue)", into: directory)
                }
                app.router.backlogScope = .backlog
            }
            if destination == .upcoming {
                // Today's list in the side panel, next to the month grid.
                app.router.isDayPanelOpen = true
                try? await Task.sleep(for: .milliseconds(700))
                capture(named: "upcoming-day", into: directory)
                app.router.isDayPanelOpen = false
            }
        }

        // A task with its inspector open, and the review sheet.
        app.destination = .today
        try? await Task.sleep(for: .milliseconds(500))
        if let first = await firstTodayTask(app) {
            app.selectedTaskID = first
            try? await Task.sleep(for: .milliseconds(900))
            capture(named: "task-detail", into: directory)
            app.selectedTaskID = nil
        }

        app.openPlanning()
        try? await Task.sleep(for: .milliseconds(1_200))
        capture(named: "today-planning", into: directory, preferringSheet: true)
        app.planningRequest = nil
        try? await Task.sleep(for: .milliseconds(400))
        app.planningRequest = PlanningRequest(showsGantt: true)
        try? await Task.sleep(for: .milliseconds(1_200))
        capture(named: "today-planning-gantt", into: directory, preferringSheet: true)
        app.planningRequest = nil
        try? await Task.sleep(for: .milliseconds(400))

        // The bell's list and the Settings tabs live in windows of their own.
        if let window = app.mainWindow { write(window, named: "title-bar", into: directory, includingTitleBar: true) }
        app.router.isAttentionPresented = true
        try? await Task.sleep(for: .milliseconds(900))
        capture(named: "reminders", into: directory) { String(describing: type(of: $0)).contains("Popover") }
        app.router.isAttentionPresented = false
        for (tab, name) in [(SettingsTab.general, "settings-general"), (.workday, "settings-workday"), (.reminders, "settings-reminders"), (.screenshots, "settings-screenshots"), (.backup, "settings-backup"), (.data, "settings-data")] {
            app.router.settingsTab = tab
            await captureView(SettingsView().environment(app), named: name, into: directory)
        }
        // The long tabs in full; the window itself scrolls.
        await captureView(
            ScreenshotSettingsView(preferences: .constant(app.settings.screenshots)).environment(app).frame(width: 640, height: 1750),
            named: "settings-screenshots-full", into: directory
        )
        await captureView(
            BackupSettingsView(
                preferences: .constant(app.settings.backup), cloud: .constant(app.settings.cloudBackup),
                workdayEndMinutes: app.settings.workdayEndMinutes, onRestore: { _ in }
            ).environment(app).frame(width: 640, height: 1750),
            named: "settings-backup-full", into: directory
        )
        await captureView(
            ReportScreenshotsCard(range: app.today.value...app.today.value).environment(app).padding().frame(width: 700, height: 300),
            named: "screenshots", into: directory
        )
        let someTasks = (try? await app.environment.queries.list(.backlog).prefix(2).map(\.id)) ?? []
        await captureView(
            BacklogView(selection: Set(someTasks)).environment(app).environment(SidebarCounts()).frame(width: 900, height: 420),
            named: "backlog-select", into: directory
        )
        await captureView(SearchPalette(text: "review").environment(app).tint(Theme.accent), named: "search", into: directory)
        await captureView(WeeklyReviewView().environment(app).tint(Theme.accent).frame(width: 860, height: 900), named: "weekly-review", into: directory)
        await captureView(EraseDataSheet(onErase: { _ in }), named: "erase-data", into: directory)
        await captureView(SetupOfferView().environment(app), named: "setup-offer", into: directory)

        app.isReviewPresented = true
        try? await Task.sleep(for: .milliseconds(1_100))
        capture(named: "daily-review", into: directory, preferringSheet: true)
        app.isReviewPresented = false

        try? await Task.sleep(for: .milliseconds(300))
        app.isQuickAddPresented = true
        try? await Task.sleep(for: .milliseconds(900))
        capture(named: "quick-add", into: directory, preferringSheet: true)

        print("Snapshots written to \(directory.path)")
        NSApp.terminate(nil)
    }

    @MainActor
    private static func firstTodayTask(_ app: AppModel) async -> TaskID? {
        try? await app.environment.planning.tasks(on: app.today).first?.id
    }

    /// Draws a view in a window of its own.
    @MainActor
    private static func captureView(_ view: some View, named name: String, into directory: URL) async {
        let window = NSWindow(contentViewController: NSHostingController(rootView: view))
        window.isReleasedWhenClosed = false
        window.orderFront(nil)
        try? await Task.sleep(for: .milliseconds(900))
        write(window, named: name, into: directory)
        window.close()
    }

    @MainActor
    private static func capture(named name: String, into directory: URL, matching: (NSWindow) -> Bool) {
        guard let window = NSApp.windows.first(where: { $0.isVisible && matching($0) }) else {
            print("✗ \(name): no window")
            return
        }
        write(window, named: name, into: directory)
    }

    @MainActor
    private static func capture(named name: String, into directory: URL, preferringSheet: Bool = false) {
        let candidates = NSApp.windows.filter { $0.isVisible && $0.contentView != nil }
        // A sheet is attached to its parent, so it is the later window.
        let window = preferringSheet
            ? (candidates.last(where: { $0.isSheet }) ?? candidates.first)
            : candidates.first(where: { !$0.isSheet })
        guard let window else {
            print("✗ \(name): no window")
            return
        }
        write(window, named: name, into: directory)
    }

    @MainActor
    private static func write(
        _ window: NSWindow, named name: String, into directory: URL, includingTitleBar: Bool = false
    ) {
        // The frame view (title bar included) when asked for, over the window's
        // own background: views without one would come out white on white.
        guard let content = window.contentView else { return }
        let view = includingTitleBar ? content.superview ?? content : content
        guard let representation = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
            print("✗ \(name): no bitmap")
            return
        }
        view.cacheDisplay(in: view.bounds, to: representation)
        let image = NSImage(size: view.bounds.size, flipped: false) { rect in
            view.effectiveAppearance.performAsCurrentDrawingAppearance {
                NSColor.windowBackgroundColor.setFill()
                rect.fill()
            }
            return representation.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
        guard let flattened = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: representation.pixelsWide, pixelsHigh: representation.pixelsHigh,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ) else { return }
        flattened.size = view.bounds.size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: flattened)
        image.draw(in: NSRect(origin: .zero, size: view.bounds.size))
        NSGraphicsContext.restoreGraphicsState()
        guard let data = flattened.representation(using: .png, properties: [:]) else {
            print("✗ \(name): no png")
            return
        }
        try? data.write(to: directory.appendingPathComponent("\(name).png"))
        print("✓ \(name)")
    }
}
