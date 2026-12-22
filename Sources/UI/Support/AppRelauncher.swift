import AppKit

/// Quits Kynora and starts a fresh copy of it.
///
/// Used when a change only takes effect in a new process (switching between
/// the real and the example database). Asking the user to "quit and reopen"
/// isn't reliable here: closing the window leaves Kynora running in the menu
/// bar, so the old process — and the old database — would simply carry on.
enum AppRelauncher {
    @MainActor
    static func relaunch() {
        let bundleURL = Bundle.main.bundleURL
        // `swift run` has no .app bundle to reopen; the best that can be done
        // there is a clean quit.
        guard bundleURL.pathExtension == "app" else {
            NSApp.terminate(nil)
            return
        }

        // The short delay lets this process exit — and close its SQLite
        // handle — before the new one starts, so `open` launches a new
        // instance rather than re-activating this one.
        let launcher = Process()
        launcher.executableURL = URL(fileURLWithPath: "/bin/sh")
        launcher.arguments = ["-c", "sleep 0.8; /usr/bin/open \"$0\"", bundleURL.path]
        do {
            try launcher.run()
        } catch {
            // Without a launcher, quitting would leave the user with no app at
            // all — keep running and let them restart manually instead.
            return
        }
        NSApp.terminate(nil)
    }
}
