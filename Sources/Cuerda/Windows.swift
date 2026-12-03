import AppKit
import ApplicationServices
import CoreGraphics

// Window positions in this file are measured the way the window server and
// Accessibility measure them: from the top left of the main display, downward.

/// The private call that gives an Accessibility window its window-server number.
/// Declared the way Rectangle declares it.
@_silgen_name("_AXUIElementGetWindow") @discardableResult
func axWindowNumber(_ element: AXUIElement, _ number: inout CGWindowID) -> AXError

/// Reads one window's bounds from the window server.
func windowBounds(_ id: CGWindowID) -> CGRect? {
    guard let list = CGWindowListCopyWindowInfo(.optionIncludingWindow, id) as? [[String: Any]] else { return nil }
    for info in list {
        guard (info[kCGWindowNumber as String] as? NSNumber)?.uint32Value == id,
              let bounds = info[kCGWindowBounds as String] as? NSDictionary
        else { continue }
        return CGRect(dictionaryRepresentation: bounds as CFDictionary)
    }
    return nil
}

/// A window someone pressed on, so we can tell when its title bar is dragged.
/// Needs no permission: it only reads the window server's list.
struct DraggedWindow {
    let id: CGWindowID
    let pid: pid_t
    /// Where the window was at the press.
    let frame: CGRect
    private var last: CGRect

    init(id: CGWindowID, pid: pid_t, frame: CGRect) {
        self.id = id
        self.pid = pid
        self.frame = frame
        self.last = frame
    }

    /// The frontmost ordinary window under a point, unless it's one of Cuerda's own.
    @MainActor
    static func under(_ point: CGPoint) -> DraggedWindow? {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else { return nil }
        for info in list {
            guard (info[kCGWindowLayer as String] as? NSNumber)?.intValue == 0,
                  ((info[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 0) > 0,
                  let boundsInfo = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsInfo as CFDictionary),
                  bounds.contains(point)
            else { continue }
            let pid = pid_t((info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value ?? 0)
            if pid == ProcessInfo.processInfo.processIdentifier { return nil }
            guard let number = (info[kCGWindowNumber as String] as? NSNumber)?.uint32Value else { return nil }
            return DraggedWindow(id: number, pid: pid, frame: bounds)
        }
        return nil
    }

    /// Whether the window is being dragged: its size matches the last sample, its
    /// origin changed, and it's more than 3 pt from where it was at the press.
    /// Comparing with the last sample means resizing never counts, while a tiled
    /// window, which changes size once as its drag begins, still does.
    mutating func hasMoved() -> Bool {
        guard let now = windowBounds(id) else { return false }
        defer { last = now }
        let sameSize = abs(now.width - last.width) < 0.5 && abs(now.height - last.height) < 0.5
        let originChanged = now.origin != last.origin
        let distance = hypot(now.minX - frame.minX, now.minY - frame.minY)
        return sameSize && originChanged && distance > 3
    }
}

/// A window minimized onto the rope.
struct HungWindow {
    let element: AXUIElement
    let app: AXUIElement
    let pid: pid_t
    let title: String
    /// The window server's number for the window.
    let windowID: CGWindowID
    /// Where the window was before it was dragged up.
    let frame: CGRect
}

/// Hangs windows and puts them back, through Accessibility.
@MainActor
enum WindowControl {
    static func configure() {
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 0.5)
    }

    static func isAllowed(ask: Bool) -> Bool {
        AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": ask] as CFDictionary)
    }

    /// The first time, shows macOS's prompt; after that, opens the setting.
    static func askOrOpenSettings() {
        if !Settings.askedForAccessibility {
            Settings.askedForAccessibility = true
            _ = isAllowed(ask: true)
        } else if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            let opened = NSWorkspace.shared.open(url)
            windowLog.notice("opened Accessibility settings: \(opened, privacy: .public)")
        }
    }

    /// Minimizes a dragged window and returns what the card needs, or nil if it can't.
    static func hang(_ dragged: DraggedWindow) -> HungWindow? {
        guard isAllowed(ask: false) else {
            windowLog.notice("hang: Accessibility not allowed")
            askOrOpenSettings()
            return nil
        }
        let app = AXUIElementCreateApplication(dragged.pid)
        guard let element = findWindow(dragged, in: app) else {
            windowLog.notice("hang: no Accessibility window found for id \(dragged.id, privacy: .public)")
            NSSound.beep()
            return nil
        }
        let title = copy(element, "AXTitle") as? String ?? ""
        // Back to where it was before the drag, so that's where it returns from the Dock.
        setPosition(element, dragged.frame.origin)
        let minimized = setBool(element, "AXMinimized", true)
        windowLog.notice("hang: minimize result \(minimized.rawValue, privacy: .public)")
        guard minimized == .success else {
            NSSound.beep()
            return nil
        }
        return HungWindow(element: element, app: app, pid: dragged.pid, title: title,
                          windowID: dragged.id, frame: dragged.frame)
    }

    /// Whether the window is still minimized. Only a window that's gone counts as
    /// not hung; a busy app or a timeout means it's still there. With Stage Manager
    /// on, a minimized window is set aside as a small thumbnail and reported as not
    /// minimized, so a thumbnail-sized window also counts as hung.
    static func isStillHung(_ window: HungWindow) -> Bool {
        var value: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(window.element, "AXMinimized" as CFString, &value)
        windowLog.notice("isStillHung '\(window.title, privacy: .public)': error \(error.rawValue, privacy: .public), value \(String(describing: value), privacy: .public)")
        switch error {
        case .success: return (value as? Bool) ?? true || isSetAside(window)
        case .invalidUIElement: return false
        default: return true
        }
    }

    /// Whether the window server shows the window at less than half its original
    /// width and height, as Stage Manager shows a window it has set aside.
    private static func isSetAside(_ window: HungWindow) -> Bool {
        guard let bounds = windowBounds(window.windowID) else { return false }
        let setAside = bounds.width < window.frame.width * 0.5 && bounds.height < window.frame.height * 0.5
        windowLog.notice("isSetAside '\(window.title, privacy: .public)': bounds \(Int(bounds.width), privacy: .public)x\(Int(bounds.height), privacy: .public), original \(Int(window.frame.width), privacy: .public)x\(Int(window.frame.height), privacy: .public), set aside \(setAside, privacy: .public)")
        return setAside
    }

    /// Puts a window back: under `point` (top-left coordinates) if given, otherwise
    /// where it was. The caller removes the card.
    static func show(_ window: HungWindow, at point: CGPoint?, raise: Bool = true) {
        let size = self.size(of: window.element) ?? window.frame.size
        var origin: CGPoint
        if let point {
            origin = CGPoint(x: point.x - size.width / 2, y: point.y - 14)
            let screen = NSScreen.screens.first { ScreenSpace.topLeft($0.frame).contains(point) } ?? NSScreen.screens.first
            if let screen {
                let visible = ScreenSpace.topLeft(screen.visibleFrame)
                origin.x = min(max(origin.x, visible.minX), max(visible.minX, visible.maxX - size.width))
                origin.y = min(max(origin.y, visible.minY), visible.maxY - 60)
            }
        } else {
            origin = window.frame.origin
            let frame = CGRect(origin: origin, size: size)
            let onAScreen = NSScreen.screens.contains { ScreenSpace.topLeft($0.frame).intersects(frame) }
            if !onAScreen, let main = NSScreen.screens.first {
                let f = ScreenSpace.topLeft(main.frame)
                origin = CGPoint(x: f.midX - size.width / 2, y: f.midY - size.height / 2)
            }
        }

        setPosition(window.element, origin)
        if setBool(window.element, "AXMinimized", false) != .success {
            NSSound.beep()
        }
        if raise { self.raise(window) }

        // Some apps place the window again as it comes out of the Dock.
        let target = origin
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
            MainActor.assumeIsolated {
                guard let now = position(of: window.element) else { return }
                if abs(now.x - target.x) > 2 || abs(now.y - target.y) > 2 {
                    setPosition(window.element, target)
                    if raise { self.raise(window) }
                }
            }
        }
    }

    /// Brings the window forward. Activation requests don't work from a background
    /// app, so this asks Accessibility instead.
    private static func raise(_ window: HungWindow) {
        AXUIElementPerformAction(window.element, "AXRaise" as CFString)
        setBool(window.element, "AXMain", true)
        setBool(window.app, "AXFrontmost", true)
    }

    // MARK: Accessibility helpers

    /// The app's Accessibility window for a dragged window: by window number, or failing
    /// that by frame, within 2 pt.
    private static func findWindow(_ dragged: DraggedWindow, in app: AXUIElement) -> AXUIElement? {
        guard let windows = copy(app, "AXWindows") as? [AXUIElement] else { return nil }
        for window in windows {
            var number: CGWindowID = 0
            if axWindowNumber(window, &number) == .success, number == dragged.id {
                return window
            }
        }
        let frame = windowBounds(dragged.id) ?? dragged.frame
        for window in windows {
            guard let p = position(of: window), let s = size(of: window) else { continue }
            if abs(p.x - frame.minX) <= 2, abs(p.y - frame.minY) <= 2,
               abs(s.width - frame.width) <= 2, abs(s.height - frame.height) <= 2 {
                return window
            }
        }
        return nil
    }

    private static func copy(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value
    }

    private static func position(of element: AXUIElement) -> CGPoint? {
        guard let value = copy(element, "AXPosition"), CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var point = CGPoint.zero
        return AXValueGetValue(value as! AXValue, .cgPoint, &point) ? point : nil
    }

    private static func size(of element: AXUIElement) -> CGSize? {
        guard let value = copy(element, "AXSize"), CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var size = CGSize.zero
        return AXValueGetValue(value as! AXValue, .cgSize, &size) ? size : nil
    }

    private static func setPosition(_ element: AXUIElement, _ point: CGPoint) {
        var point = point
        guard let value = AXValueCreate(.cgPoint, &point) else { return }
        AXUIElementSetAttributeValue(element, "AXPosition" as CFString, value)
    }

    @discardableResult
    private static func setBool(_ element: AXUIElement, _ attribute: String, _ on: Bool) -> AXError {
        AXUIElementSetAttributeValue(element, attribute as CFString, (on ? kCFBooleanTrue : kCFBooleanFalse) as CFTypeRef)
    }
}
