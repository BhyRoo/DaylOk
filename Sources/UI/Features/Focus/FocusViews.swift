import SwiftUI
import Domain

/// "Focus" with 25 or 50 minutes (or the length set in Settings).
struct FocusMenu: View {
    @Environment(AppModel.self) private var app
    var task: WorkTask

    var body: some View {
        if app.focus.session?.taskID == task.id {
            Button("End Focus", systemImage: "stop.circle") { Task { await app.focus.stop(app: app) } }
        } else {
            Menu {
                ForEach(Array(Set([25, 50, app.settings.focusMinutes])).sorted(), id: \.self) { minutes in
                    Button("\(minutes) minutes") { Task { await app.focus.start(task, minutes: minutes, app: app) } }
                }
            } label: {
                Label("Focus", systemImage: "timer")
            }
            .fixedSize()
            .help("Work for a set time, then take a break. The time is logged on the task.")
        }
    }
}

/// The countdown of the focus session, or of the break after it.
struct FocusBanner: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        if let session = app.focus.session {
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                content(session, phase: session.phase(at: app.environment.timeSource.now))
            }
        }
    }

    @ViewBuilder
    private func content(_ session: FocusSession, phase: FocusSession.Phase) -> some View {
        switch phase {
        case let .working(until): banner(session, symbol: "timer", title: "Focus", until: until, total: session.focusMinutes, tint: Theme.accent)
        case let .onBreak(until): banner(session, symbol: "cup.and.saucer.fill", title: "Break", until: until, total: session.breakMinutes, tint: Theme.success)
        case .over: EmptyView()
        }
    }

    private func banner(
        _ session: FocusSession, symbol: String, title: LocalizedStringKey, until: Date, total: Int, tint: Color
    ) -> some View {
        let left = max(0, Int(until.timeIntervalSince(app.environment.timeSource.now).rounded(.up)))
        return Card {
            HStack(spacing: 14) {
                Image(systemName: symbol).font(.system(size: 20)).foregroundStyle(tint).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(title).font(.headline)
                        Text(session.title).foregroundStyle(.secondary).lineLimit(1)
                    }
                    ProgressView(value: 1 - Double(left) / Double(max(1, total * 60))).tint(tint)
                }
                Text(formatDuration(seconds: left)).font(.system(size: 22, weight: .medium, design: .rounded)).monospacedDigit()
                Button("End") { Task { await app.focus.stop(app: app) } }
            }
        }
    }
}
