import AppKit
import Domain
import ScreenCaptureKit

/// Takes the picture. A protocol so tests never look at a real screen.
public protocol ScreenGrabbing: Sendable {
    func hasPermission() -> Bool
    /// Asks macOS; it shows its dialog only the first time.
    @discardableResult func requestPermission() -> Bool
    /// Locked, asleep or showing the login window.
    func isScreenHidden() -> Bool
    /// One image per screen. Windows of the excluded apps are left out.
    func grab(_ area: ScreenshotPreferences.Area, excluding bundleIDs: Set<String>) async throws -> [CGImage]
}

public struct SystemScreenGrabber: ScreenGrabbing {
    public init() {}

    public func hasPermission() -> Bool { CGPreflightScreenCaptureAccess() }

    public func requestPermission() -> Bool { CGRequestScreenCaptureAccess() }

    public func isScreenHidden() -> Bool {
        if CGDisplayIsAsleep(CGMainDisplayID()) != 0 { return true }
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return true }
        return session["CGSSessionScreenIsLocked"] as? Bool == true || session[kCGSessionOnConsoleKey as String] as? Bool == false
    }

    public func grab(_ area: ScreenshotPreferences.Area, excluding bundleIDs: Set<String>) async throws -> [CGImage] {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        if area == .activeWindow {
            let front = await MainActor.run { NSWorkspace.shared.frontmostApplication?.processIdentifier }
            // Front to back, unlike ScreenCaptureKit's own list.
            let onScreen = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[CFString: Any]] ?? []
            let number = onScreen.first { ($0[kCGWindowOwnerPID] as? pid_t) == front && ($0[kCGWindowLayer] as? Int) == 0 }?[kCGWindowNumber] as? CGWindowID
            guard let number, let window = content.windows.first(where: { $0.windowID == number }), !bundleIDs.contains(window.owningApplication?.bundleIdentifier ?? "") else { return [] }
            return [try await capture(SCContentFilter(desktopIndependentWindow: window))]
        }
        let excluded = content.applications.filter { bundleIDs.contains($0.bundleIdentifier) }
        let main = CGMainDisplayID()
        var images: [CGImage] = []
        for display in content.displays where area == .allScreens || display.displayID == main {
            images.append(try await capture(SCContentFilter(display: display, excludingApplications: excluded, exceptingWindows: [])))
        }
        return images
    }

    private func capture(_ filter: SCContentFilter) async throws -> CGImage {
        let configuration = SCStreamConfiguration()
        configuration.width = max(1, Int(filter.contentRect.width * CGFloat(filter.pointPixelScale)))
        configuration.height = max(1, Int(filter.contentRect.height * CGFloat(filter.pointPixelScale)))
        configuration.showsCursor = false
        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
    }
}

/// Hands out given images; for tests and snapshots.
public struct StaticScreenGrabber: ScreenGrabbing {
    private let isHidden: Bool
    private let image: @Sendable () -> CGImage?

    public init(isHidden: Bool = false, image: @escaping @Sendable () -> CGImage? = { StaticScreenGrabber.sample() }) {
        self.isHidden = isHidden
        self.image = image
    }

    public func hasPermission() -> Bool { true }
    public func requestPermission() -> Bool { true }
    public func isScreenHidden() -> Bool { isHidden }
    public func grab(_ area: ScreenshotPreferences.Area, excluding bundleIDs: Set<String>) async throws -> [CGImage] { image().map { [$0] } ?? [] }

    /// A drawn stand-in for a screen: a window with lines of text.
    public static func sample(width: Int = 2880, height: Int = 1800, seed: Int = 1) -> CGImage? {
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { return nil }
        func fill(_ rect: CGRect, _ red: Double, _ green: Double, _ blue: Double) {
            context.setFillColor(red: red, green: green, blue: blue, alpha: 1)
            context.fill(rect)
        }
        let w = Double(width), h = Double(height)
        fill(CGRect(x: 0, y: 0, width: w, height: h), 0.45, 0.42, 0.92)
        fill(CGRect(x: w * 0.08, y: h * 0.08, width: w * 0.84, height: h * 0.82), 0.97, 0.97, 0.99)
        for line in 0..<24 {
            let length = Double((line * 37 * seed) % 60 + 20) / 100 * w * 0.76
            fill(CGRect(x: w * 0.12, y: h * (0.85 - Double(line) * 0.031), width: length, height: h * 0.012), 0.3, 0.34, 0.45)
        }
        return context.makeImage()
    }
}
