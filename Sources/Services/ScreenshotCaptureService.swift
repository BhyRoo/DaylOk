import Foundation
import os

/// Drives the system `screencapture` tool so a task can get a screenshot
/// attached without leaving the app.
///
/// `-i` puts it in interactive mode: the user gets the usual crosshair
/// selection UI (press Space to switch to window capture, Esc to cancel).
/// Capturing the screen this way is subject to the same Screen Recording
/// permission as any other app — macOS prompts for it the first time.
public enum ScreenshotCaptureService {
    private static let logger = Logger(subsystem: "com.daylok.app", category: "screenshot")

    public enum Result: Sendable {
        case captured(Data)
        case cancelled
    }

    public static func captureInteractively() async -> Result {
        let destination = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("daylok-screenshot-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: destination) }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        // -i: interactive selection. -x: no camera-shutter sound.
        process.arguments = ["-i", "-x", destination.path]

        do {
            try process.run()
        } catch {
            logger.error("Could not launch screencapture: \(error.localizedDescription, privacy: .public)")
            return .cancelled
        }

        await withCheckedContinuation { continuation in
            process.terminationHandler = { _ in continuation.resume() }
        }

        guard let data = try? Data(contentsOf: destination), !data.isEmpty else {
            // Pressing Esc produces no file at all — a cancel, not a failure.
            return .cancelled
        }
        return .captured(data)
    }
}
