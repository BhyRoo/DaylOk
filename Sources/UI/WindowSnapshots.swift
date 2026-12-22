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
            frame.size.height = 1500
            window.setFrame(frame, display: true)
        }

        for destination in Destination.allCases {
            app.destination = destination
            app.selectedTaskID = nil
            try? await Task.sleep(for: .milliseconds(900))
            capture(named: destination.rawValue, into: directory)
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

    @MainActor
    private static func capture(named name: String, into directory: URL, preferringSheet: Bool = false) {
        let candidates = NSApp.windows.filter { $0.isVisible && $0.contentView != nil }
        // A sheet is attached to its parent, so it is the later window.
        let window = preferringSheet
            ? (candidates.last(where: { $0.isSheet }) ?? candidates.first)
            : candidates.first(where: { !$0.isSheet })
        guard let window, let view = window.contentView else {
            print("✗ \(name): no window")
            return
        }
        guard let representation = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
            print("✗ \(name): no bitmap")
            return
        }
        view.cacheDisplay(in: view.bounds, to: representation)
        guard let data = representation.representation(using: .png, properties: [:]) else {
            print("✗ \(name): no png")
            return
        }
        try? data.write(to: directory.appendingPathComponent("\(name).png"))
        print("✓ \(name)")
    }
}
