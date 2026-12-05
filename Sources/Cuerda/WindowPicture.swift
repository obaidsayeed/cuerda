import AppKit
import ScreenCaptureKit

/// Takes pictures of windows with ScreenCaptureKit, for the rope and the small window.
/// Needs the Screen Recording permission. Without it there are no pictures, and
/// windows hang as cards with their app's icon, as before.
@MainActor
enum WindowPicture {
    /// The most pixels a picture has across and down: enough for the small window.
    nonisolated static let maxPixels = CGSize(width: 640, height: 400)

    /// Whether Cuerda may take pictures of windows. Asks nothing.
    static var isAllowed: Bool { CGPreflightScreenCaptureAccess() }

    /// Shows macOS's Screen Recording prompt once, after the first window is hung.
    static func askOnce() {
        guard !Settings.askedForScreenRecording, !isAllowed else { return }
        Settings.askedForScreenRecording = true
        windowLog.notice("asking for Screen Recording, for window pictures")
        _ = CGRequestScreenCaptureAccess()
    }

    /// From the menu: shows macOS's prompt if it was never shown, otherwise opens the setting.
    static func askOrOpenSettings() {
        if !Settings.askedForScreenRecording {
            Settings.askedForScreenRecording = true
            _ = CGRequestScreenCaptureAccess()
        } else if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            let opened = NSWorkspace.shared.open(url)
            windowLog.notice("opened Screen Recording settings: \(opened, privacy: .public)")
        }
    }

    /// Takes a picture of one window and calls `done` once, on the main thread, with
    /// it, or with nil: without the permission, when the window isn't on the screen,
    /// on an error, or when it takes longer than `timeout`. A late picture is dropped.
    static func capture(_ id: CGWindowID, timeout: TimeInterval, done: @escaping @MainActor (NSImage?) -> Void) {
        guard isAllowed else {
            done(nil)
            return
        }
        let once = Once(done)
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout) {
            MainActor.assumeIsolated {
                if once.call(nil) { windowLog.notice("window picture \(id, privacy: .public): took too long") }
            }
        }
        SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: true) { content, error in
            guard let window = content?.windows.first(where: { $0.windowID == id }) else {
                let reason = error.map { "\($0)" } ?? "the window isn't on the screen"
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        windowLog.notice("window picture \(id, privacy: .public): \(reason, privacy: .public)")
                        once.call(nil)
                    }
                }
                return
            }
            let filter = SCContentFilter(desktopIndependentWindow: window)
            let scale = CGFloat(filter.pointPixelScale)
            let points = filter.contentRect.size
            let pixels = fitted(CGSize(width: points.width * scale, height: points.height * scale), in: maxPixels)
            let configuration = SCStreamConfiguration()
            configuration.width = Int(pixels.width)
            configuration.height = Int(pixels.height)
            configuration.showsCursor = false
            configuration.ignoreShadowsSingleWindow = true
            configuration.scalesToFit = true
            SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration) { image, error in
                let reason = error.map { "\($0)" } ?? "no image"
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let image else {
                            windowLog.notice("window picture \(id, privacy: .public): \(reason, privacy: .public)")
                            once.call(nil)
                            return
                        }
                        windowLog.notice("window picture \(id, privacy: .public): \(image.width, privacy: .public)x\(image.height, privacy: .public) pixels")
                        once.call(NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height)))
                    }
                }
            }
        }
    }

    /// `size` made smaller, if needed, to fit in `box`, keeping its shape. Never empty.
    nonisolated static func fitted(_ size: CGSize, in box: CGSize) -> CGSize {
        guard size.width > 0, size.height > 0 else { return CGSize(width: 1, height: 1) }
        let scale = min(1, box.width / size.width, box.height / size.height)
        return CGSize(width: max(1, (size.width * scale).rounded()), height: max(1, (size.height * scale).rounded()))
    }
}

/// Runs a closure once: for whichever of a picture or a time limit comes first.
@MainActor
final class Once {
    private var action: (@MainActor (NSImage?) -> Void)?

    init(_ action: @escaping @MainActor (NSImage?) -> Void) {
        self.action = action
    }

    /// Returns whether this call was the one that ran it.
    @discardableResult
    func call(_ image: NSImage?) -> Bool {
        guard let action else { return false }
        self.action = nil
        action(image)
        return true
    }
}
