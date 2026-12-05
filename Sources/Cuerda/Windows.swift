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

/// A window hung on the rope. It stays there when it's shown again, until its card
/// is taken off or the window closes.
struct HungWindow {
    let element: AXUIElement
    let app: AXUIElement
    let pid: pid_t
    let title: String
    /// The window server's number for the window.
    let windowID: CGWindowID
    /// Where the window was before it was dragged up, at its size then, or where
    /// Cuerda last saw it on the screen at its full size. Tells a set-aside window
    /// from a full-size one, and is where it goes back if Accessibility can't say.
    var frame: CGRect
}

/// What Cuerda can tell about a hung window.
enum WindowState: Equatable {
    /// Closed, or its app has quit. Its card comes off.
    case gone
    /// Minimized into the Dock.
    case minimized
    /// With Stage Manager on: not minimized, but shown at less than half its saved
    /// size, as Stage Manager shows a window it has set aside. A window the user made
    /// that small looks the same, so Cuerda never moves a window in this state.
    case setAside
    /// On the screen at its full size, with this frame.
    case onScreen(CGRect)
    /// The app didn't answer in time, or the window server doesn't know the window.
    case unknown

    /// What reading the window's AXMinimized gave.
    enum Minimized: Equatable {
        case yes, no
        /// The window is gone.
        case invalid
        /// Any other error, such as a busy app.
        case failed
    }

    /// Decides the state from what Accessibility and the window server report.
    /// `bounds` is the window server's frame for the window, if it knows it.
    static func decide(appRunning: Bool, minimized: Minimized, bounds: CGRect?,
                       saved: CGRect, stageManager: Bool) -> WindowState {
        guard appRunning else { return .gone }
        switch minimized {
        case .invalid: return .gone
        case .failed: return .unknown
        case .yes: return .minimized
        case .no:
            guard let bounds else { return .unknown }
            // With Stage Manager on, a minimized window is set aside as a small
            // thumbnail and reported as not minimized.
            if stageManager && isSetAside(bounds, saved: saved) { return .setAside }
            return .onScreen(bounds)
        }
    }

    /// Whether the window is shown at less than half its saved width and height, as
    /// Stage Manager shows a window it has set aside.
    static func isSetAside(_ bounds: CGRect, saved: CGRect) -> Bool {
        bounds.width < saved.width * 0.5 && bounds.height < saved.height * 0.5
    }
}

/// How to show a hung window, from its state.
enum ShowPlan: Equatable {
    /// It's gone: there's nothing to show.
    case nothing
    /// It's on the screen already: only bring it forward, never move it.
    case bringForward
    /// The app didn't answer, or Stage Manager has set the window aside: unminimize
    /// it where it is, without moving it.
    case unminimizeInPlace
    /// Move it to where it was (or under the drop point) and unminimize it.
    case place

    static func decide(_ state: WindowState, hasDropPoint: Bool) -> ShowPlan {
        switch state {
        case .gone: return .nothing
        case .onScreen: return hasDropPoint ? .place : .bringForward
        case .unknown, .setAside: return hasDropPoint ? .place : .unminimizeInPlace
        case .minimized: return .place
        }
    }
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
        // Its size now, not at the press: a tiled window changes size as its drag begins.
        let frame = CGRect(origin: dragged.frame.origin, size: size(of: element) ?? dragged.frame.size)
        let minimized = setBool(element, "AXMinimized", true)
        windowLog.notice("hang: minimize result \(minimized.rawValue, privacy: .public)")
        guard minimized == .success else {
            NSSound.beep()
            return nil
        }
        return HungWindow(element: element, app: app, pid: dragged.pid, title: title,
                          windowID: dragged.id, frame: frame)
    }

    /// Finds a saved card's window again after Cuerda restarts: the same app process,
    /// still running the same app, with a window of the same number. Nil when the
    /// window closed, its app quit, or Cuerda may not use Accessibility. Never moves
    /// or shows the window.
    static func reattach(_ saved: SavedWindow, appURL: URL) -> HungWindow? {
        guard isAllowed(ask: false),
              let running = NSRunningApplication(processIdentifier: saved.pid), !running.isTerminated,
              running.bundleURL?.standardizedFileURL.path == appURL.standardizedFileURL.path
        else { return nil }
        let app = AXUIElementCreateApplication(saved.pid)
        guard let windows = copy(app, "AXWindows") as? [AXUIElement] else { return nil }
        for element in windows {
            var number: CGWindowID = 0
            guard axWindowNumber(element, &number) == .success, number == saved.windowID else { continue }
            let title = copy(element, "AXTitle") as? String ?? saved.title
            return HungWindow(element: element, app: app, pid: saved.pid, title: title,
                              windowID: saved.windowID, frame: saved.frame)
        }
        return nil
    }

    /// Whether Stage Manager is on. It sets windows aside as small thumbnails.
    static var stageManagerIsOn: Bool {
        UserDefaults(suiteName: "com.apple.WindowManager")?.bool(forKey: "GloballyEnabled") ?? false
    }

    /// Whether the window is gone, hidden or on the screen. Only a closed window or a
    /// quit app counts as gone; a busy app or a timeout counts as unknown.
    static func state(of window: HungWindow) -> WindowState {
        let running = NSRunningApplication(processIdentifier: window.pid).map { !$0.isTerminated } ?? false
        guard running else {
            windowLog.notice("state '\(window.title, privacy: .private(mask: .hash))': its app has quit")
            return .gone
        }
        var value: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(window.element, "AXMinimized" as CFString, &value)
        let minimized: WindowState.Minimized
        switch error {
        case .success:
            if let flag = value as? Bool { minimized = flag ? .yes : .no } else { minimized = .failed }
        case .invalidUIElement:
            minimized = .invalid
        default:
            minimized = .failed
        }
        let bounds = windowBounds(window.windowID)
        let state = WindowState.decide(appRunning: true, minimized: minimized, bounds: bounds,
                                       saved: window.frame, stageManager: stageManagerIsOn)
        windowLog.notice("state '\(window.title, privacy: .private(mask: .hash))': error \(error.rawValue, privacy: .public), value \(String(describing: value), privacy: .public), bounds \(bounds.map { "\(Int($0.width))x\(Int($0.height))" } ?? "none", privacy: .public), saved \(Int(window.frame.width), privacy: .public)x\(Int(window.frame.height), privacy: .public), \(String(describing: state), privacy: .public)")
        return state
    }

    /// Puts a window back: under `point` (top-left coordinates) if given, otherwise
    /// where it was. A window that's on the screen already is only brought forward,
    /// never moved. The caller decides whether the card stays. Returns what it did;
    /// `.nothing` means the window is gone.
    @discardableResult
    static func show(_ window: HungWindow, at point: CGPoint?, raise: Bool = true) -> ShowPlan {
        let plan = ShowPlan.decide(state(of: window), hasDropPoint: point != nil)
        windowLog.notice("show '\(window.title, privacy: .private(mask: .hash))': \(String(describing: plan), privacy: .public)")
        switch plan {
        case .nothing:
            return plan
        case .bringForward:
            if raise { self.raise(window) }
            return plan
        case .unminimizeInPlace:
            setBool(window.element, "AXMinimized", false)
            if raise { self.raise(window) }
            return plan
        case .place:
            break
        }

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
            // A minimized window keeps its place: where Cuerda put it before it hung it,
            // or where the user moved it since. The saved frame is only a fallback.
            origin = position(of: window.element) ?? window.frame.origin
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
        return plan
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
