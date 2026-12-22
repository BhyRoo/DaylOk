import SwiftUI

/// The once-a-second heartbeat behind every live "running for…" timer.
///
/// Only views that read `tick` redraw when it advances. While nothing is
/// running there is no clock on screen, so the loop idles at five seconds
/// instead of waking the CPU every second.
@MainActor
@Observable
public final class RunningClock {
    /// Ticks once a second while a task is running.
    public private(set) var tick = 0
    /// True while a work session is open.
    public private(set) var hasRunningSession = false

    public init() {}

    public func advance() {
        tick &+= 1
    }

    /// Records whether something is running. Only writes on a real change, so
    /// observers (the menu bar icon, the timer loop) are not invalidated by
    /// every mutation elsewhere in the app.
    public func setRunning(_ isRunning: Bool) {
        guard hasRunningSession != isRunning else { return }
        hasRunningSession = isRunning
    }

    /// Drives `tick` until the calling task is cancelled.
    public func run() async {
        while !Task.isCancelled {
            if hasRunningSession {
                try? await Task.sleep(for: .seconds(1))
                if !Task.isCancelled { advance() }
            } else {
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }
}
