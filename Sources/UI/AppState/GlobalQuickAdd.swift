import AppKit
import Carbon.HIToolbox
import SwiftUI
import Domain

/// One keyboard shortcut that works in every app. Uses the system's hot-key
/// service, which needs no permission and never sees other keystrokes.
@MainActor
final class HotKeyCenter {
    static let shared = HotKeyCenter()

    private var reference: EventHotKeyRef?
    private var isHandlerInstalled = false
    private var action: (() -> Void)?
    private(set) var current: HotKey?

    /// Returns `false` when another app already owns the shortcut.
    @discardableResult
    func register(_ hotKey: HotKey?, action: @escaping () -> Void) -> Bool {
        self.action = action
        // Already ours, or already off. One that was refused is tried again.
        guard hotKey != current || (hotKey != nil && reference == nil) else { return true }
        if let reference { UnregisterEventHotKey(reference) }
        reference = nil
        current = hotKey
        guard let hotKey else { return true }
        installHandler()
        let id = EventHotKeyID(signature: OSType(0x4B59_4E4F), id: 1) // "KYNO"
        let status = RegisterEventHotKey(
            hotKey.keyCode, hotKey.modifiers, id, GetApplicationEventTarget(), 0, &reference
        )
        return status == noErr
    }

    private func installHandler() {
        guard !isHandlerInstalled else { return }
        isHandlerInstalled = true
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
            // Carbon calls back on the main thread.
            MainActor.assumeIsolated { HotKeyCenter.shared.action?() }
            return noErr
        }, 1, &type, nil, nil)
    }
}

extension HotKey {
    /// The shortcut in a key press; `nil` without ⌘, ⌃ or ⌥, which would take
    /// a plain letter away from every app.
    @MainActor
    init?(event: NSEvent) {
        let flags = event.modifierFlags
        var modifiers = 0, label = ""
        if flags.contains(.control) { modifiers |= controlKey; label += "⌃" }
        if flags.contains(.option) { modifiers |= optionKey; label += "⌥" }
        if flags.contains(.shift) { modifiers |= shiftKey; label += "⇧" }
        if flags.contains(.command) { modifiers |= cmdKey; label += "⌘" }
        guard modifiers & (controlKey | optionKey | cmdKey) != 0 else { return nil }
        let names: [Int: String] = [
            kVK_Space: "Space", kVK_Return: "↩", kVK_Tab: "⇥", kVK_LeftArrow: "←", kVK_RightArrow: "→",
            kVK_UpArrow: "↑", kVK_DownArrow: "↓", kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5",
            kVK_F6: "F6", kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12",
        ]
        guard let key = names[Int(event.keyCode)] ?? event.charactersIgnoringModifiers?.uppercased(), !key.isEmpty else { return nil }
        self.init(keyCode: UInt32(event.keyCode), modifiers: UInt32(modifiers), label: label + key)
    }
}

/// Quick Add in a small window above whatever app is in front.
@MainActor
final class QuickAddPanel: NSObject, NSWindowDelegate {
    private var panel: NSPanel?

    func toggle(app: AppModel) {
        if panel != nil { close(); return }
        let panel = KeyPanel(
            contentRect: NSRect(x: 0, y: 0, width: 560, height: 420),
            styleMask: [.titled, .closable, .fullSizeContentView, .nonactivatingPanel], backing: .buffered, defer: false
        )
        panel.title = String(localized: "Quick Add")
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.delegate = self
        let host = NSHostingController(rootView: QuickAddView(onClose: { [weak self] in self?.close() }).environment(app).tint(Theme.accent))
        host.sizingOptions = .preferredContentSize
        panel.contentViewController = host
        self.panel = panel
        panel.layoutIfNeeded()
        if let screen = NSScreen.main?.visibleFrame {
            panel.setFrameTopLeftPoint(NSPoint(x: screen.midX - panel.frame.width / 2, y: screen.maxY - screen.height * 0.18))
        }
        // Takes the keyboard without bringing Kynora's other windows along.
        panel.makeKeyAndOrderFront(nil)
    }

    func close() {
        let closing = panel
        panel = nil
        closing?.close()
    }

    func windowWillClose(_ notification: Notification) { panel = nil }

    private final class KeyPanel: NSPanel {
        override var canBecomeKey: Bool { true }
    }
}

/// Click, then press the new shortcut.
struct HotKeyRecorder: View {
    @Binding var hotKey: HotKey?
    @ViewState private var isRecording = false
    @ViewState private var monitor: Any?

    var body: some View {
        HStack(spacing: 6) {
            Button {
                isRecording ? stop() : start()
            } label: {
                Text(isRecording ? "Press a shortcut…" : (hotKey?.label ?? String(localized: "None")))
                    .frame(minWidth: 110)
            }
            if hotKey != nil, !isRecording {
                Button {
                    hotKey = nil
                } label: {
                    Image(systemName: "xmark.circle.fill")
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .help("Turn the shortcut off")
                .accessibilityLabel("Turn the shortcut off")
            }
        }
        .onDisappear(perform: stop)
    }

    private func start() {
        isRecording = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == UInt16(kVK_Escape) {
                stop()
            } else if let pressed = HotKey(event: event) {
                hotKey = pressed
                stop()
            } else {
                NSSound.beep()
            }
            return nil
        }
    }

    private func stop() {
        isRecording = false
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}
