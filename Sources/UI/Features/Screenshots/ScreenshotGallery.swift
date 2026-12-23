import SwiftUI
import Domain
import Services

/// Periodic screenshots as small tiles, with looking and deleting.
struct ScreenshotGrid: View {
    @Environment(AppModel.self) private var app
    var captures: [ScreenCapture]

    /// A long list stays quick; the rest is one click away.
    private static let firstPage = 24
    @ViewState private var showsAll = false

    private var withImage: [ScreenCapture] { captures.filter { $0.fileName != nil } }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            let shown = showsAll ? withImage : Array(withImage.prefix(Self.firstPage))
            if !shown.isEmpty {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 120, maximum: 150), spacing: 10)], alignment: .leading, spacing: 10) {
                    ForEach(shown) { ScreenshotTile(capture: $0) }
                }
            }
            if withImage.count > shown.count {
                Button("Show all \(withImage.count)") { showsAll = true }.buttonStyle(.link).font(.caption)
            }
            if let summary { Text(summary).font(.caption).foregroundStyle(.secondary) }
        }
    }

    /// Captures without an image are counted, so nothing disappears silently.
    private var summary: String? {
        let unchanged = captures.count(where: \.isUnchanged)
        let deleted = captures.count { !$0.isUnchanged && $0.deletedAt != nil }
        let expired = captures.count - withImage.count - unchanged - deleted
        let parts = [
            unchanged > 0 ? String(localized: "\(unchanged) with an unchanged screen") : nil,
            deleted > 0 ? String(localized: "\(deleted) deleted by you") : nil,
            expired > 0 ? String(localized: "\(expired) removed after their storage time") : nil,
        ].compactMap(\.self)
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

private struct ScreenshotTile: View {
    @Environment(AppModel.self) private var app
    var capture: ScreenCapture
    @ViewState private var image: NSImage?

    private var label: String { "\(app.dayLabel(capture.day)), \(app.formattedTime(capture.takenAt))" }

    var body: some View {
        Button(action: open) {
            VStack(spacing: 4) {
                RoundedRectangle(cornerRadius: 6)
                    .fill(Theme.subtleBackground)
                    .aspectRatio(1.6, contentMode: .fit)
                    .overlay {
                        if let image { Image(nsImage: image).resizable().aspectRatio(contentMode: .fill) }
                        else { Image(systemName: "photo").foregroundStyle(.tertiary) }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                Text(label).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("Open", action: open)
            Button("Show in Finder") {
                if let url = app.environment.screenshots.file(for: capture) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            }
            Divider()
            Button("Delete Screenshot", role: .destructive) {
                let service = app.environment.screenshots, capture = capture
                Task { await app.perform { try await service.delete([capture]) } }
            }
        }
        .help(capture.sentAt == nil ? label : String(localized: "\(label) · sent by email"))
        .accessibilityLabel("Screenshot, \(label)")
        .task(id: capture.id) { image = await app.environment.screenshots.thumbnail(for: capture).flatMap(NSImage.init(data:)) }
    }

    private func open() {
        if let url = app.environment.screenshots.file(for: capture) { NSWorkspace.shared.open(url) }
    }
}

/// A task's own screenshots; nothing at all when it has none.
struct TaskScreenshotsCard: View {
    @Environment(AppModel.self) private var app
    var taskID: TaskID
    @ViewState private var captures: [ScreenCapture] = []

    var body: some View {
        Group {
            if !captures.isEmpty {
                Card("Screenshots", subtitle: "\(captures.count)", systemImage: "camera.metering.center.weighted") {
                    ScreenshotGrid(captures: captures.reversed())
                }
            }
        }
        .task(id: Key(taskID: taskID, version: app.dataVersion)) {
            captures = (try? await app.environment.screenshots.captures(for: taskID)) ?? []
        }
    }

    private struct Key: Hashable { var taskID: TaskID, version: Int }
}

/// Screenshots of a period, per task, on the Reports page.
struct ReportScreenshotsCard: View {
    @Environment(AppModel.self) private var app
    var range: ClosedRange<Int>
    @ViewState private var groups: [(id: String, title: String, captures: [ScreenCapture])] = []

    var body: some View {
        Group {
            if !groups.isEmpty {
                Card("Screenshots", subtitle: "Taken while a task was running", systemImage: "camera.metering.center.weighted") {
                    VStack(alignment: .leading, spacing: 14) {
                        ForEach(groups, id: \.id) { group in
                            VStack(alignment: .leading, spacing: 6) {
                                Text(group.title).font(.callout.weight(.medium))
                                ScreenshotGrid(captures: group.captures)
                            }
                        }
                    }
                }
            }
        }
        .task(id: Key(range: range, version: app.dataVersion)) { await load() }
    }

    private struct Key: Hashable { var range: ClosedRange<Int>, version: Int }

    private func load() async {
        guard app.settings.screenshots.includesInReports,
              let captures = try? await app.environment.screenshots.captures(in: range)
        else { return groups = [] }
        var titles: [TaskID: String] = [:]
        for id in Set(captures.compactMap(\.taskID)) { titles[id] = (try? await app.environment.queries.task(id: id))?.title }
        groups = Dictionary(grouping: captures, by: \.taskID)
            .map { ($0.key?.rawValue ?? "", $0.key.flatMap { titles[$0] } ?? String(localized: "Deleted task"), $0.value) }
            .sorted { ($0.2.first?.takenAt ?? .distantPast) < ($1.2.first?.takenAt ?? .distantPast) }
    }
}
