import SwiftUI

/// Captures the `NSWindow` hosting a SwiftUI view, so AppKit-level control
/// (precise front-ordering, activation) stays possible where SwiftUI's own
/// APIs are not reliable enough — see `AppModel.mainWindow`.
struct WindowAccessor: NSViewRepresentable {
    var onResolve: (NSWindow?) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        // The view has no window yet at construction time; resolve on the
        // next run loop turn, once it has been inserted into a window.
        DispatchQueue.main.async { onResolve(view.window) }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async { onResolve(nsView.window) }
    }
}
