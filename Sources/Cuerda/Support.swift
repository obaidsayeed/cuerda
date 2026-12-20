import AppKit

/// A menu item that runs a closure when it's chosen.
final class ClosureItem: NSMenuItem {
    private let handler: @MainActor () -> Void

    init(_ title: String, key: String = "", handler: @escaping @MainActor () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(fire), keyEquivalent: key)
        target = self
    }

    required init(coder: NSCoder) {
        fatalError("ClosureItem is never loaded from a nib")
    }

    @objc func fire() {
        MainActor.assumeIsolated { handler() }
    }
}

extension NSScreen {
    /// The Core Graphics number of this display, if it has one.
    var displayNumber: CGDirectDisplayID? {
        guard let n = deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return nil }
        return CGDirectDisplayID(n.uint32Value)
    }

    /// An ID that stays the same for this display across launches and rearrangements.
    /// Two displays of the same model can share it; the caller makes repeats unique.
    var stableID: String {
        guard let d = displayNumber else { return localizedName }
        return "\(CGDisplayVendorNumber(d))-\(CGDisplayModelNumber(d))-\(CGDisplaySerialNumber(d))"
    }

    /// The height of this screen's menu bar, never less than a sliver we can hover in.
    var menuBarHeight: CGFloat {
        let height = frame.maxY - visibleFrame.maxY
        return height < 1 ? max(NSStatusBar.system.thickness, 4) : height
    }

    /// Whether an AppKit screen point is on this screen, counting its top edge.
    func holds(_ p: NSPoint) -> Bool {
        p.x >= frame.minX && p.x < frame.maxX && p.y >= frame.minY && p.y <= frame.maxY
    }

    /// The screen under an AppKit screen point.
    static func under(_ p: NSPoint) -> NSScreen? {
        screens.first { $0.holds(p) }
    }
}

/// Converts between AppKit screen coordinates (from the bottom left, upward) and the
/// coordinates the window server and Accessibility use (from the top left of the
/// main display, downward).
@MainActor
enum ScreenSpace {
    static var mainMaxY: CGFloat { NSScreen.screens.first?.frame.maxY ?? 0 }

    static func topLeft(_ p: NSPoint) -> CGPoint {
        CGPoint(x: p.x, y: mainMaxY - p.y)
    }

    static func topLeft(_ r: NSRect) -> CGRect {
        CGRect(x: r.minX, y: mainMaxY - r.maxY, width: r.width, height: r.height)
    }
}

/// The few choices Cuerda remembers, in `UserDefaults`.
enum Settings {
    private static var defaults: UserDefaults { .standard }

    /// Whether new screenshots hang on the rope. On by default.
    static var hangsScreenshots: Bool {
        get { defaults.object(forKey: "hangsScreenshots") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "hangsScreenshots") }
    }

    /// Whether the first-launch peek has happened.
    static var hasWelcomed: Bool {
        get { defaults.bool(forKey: "hasWelcomed") }
        set { defaults.set(newValue, forKey: "hasWelcomed") }
    }

    /// Whether macOS's Accessibility prompt has been shown once already.
    static var askedForAccessibility: Bool {
        get { defaults.bool(forKey: "askedForAccessibility") }
        set { defaults.set(newValue, forKey: "askedForAccessibility") }
    }

    /// Whether macOS's Screen Recording prompt has been shown once already.
    static var askedForScreenRecording: Bool {
        get { defaults.bool(forKey: "askedForScreenRecording") }
        set { defaults.set(newValue, forKey: "askedForScreenRecording") }
    }
}

/// Tesela, the app that tiles a window when it is dragged. Both apps see every window
/// drag, so they share it by one rule: while Tesela tiles, the rope stays up.
enum TilingApp {
    static let bundleID = "app.tesela.Tesela"

    /// Whether the rope takes a window drag.
    /// - Tesela does not run: always.
    /// - Tesela runs: only while Tesela does nothing. That is with Option held, or,
    ///   when Tesela is set to tile only with Shift, without Shift.
    static func ropeTakesWindowDrag(teselaRuns: Bool, option: Bool, shift: Bool, teselaNeedsShift: Bool) -> Bool {
        guard teselaRuns else { return true }
        return option || (teselaNeedsShift && !shift)
    }

    static func ropeTakesWindowDrag() -> Bool {
        let runs = !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty
        guard runs else { return true }
        let flags = NSEvent.modifierFlags
        let needsShift = CFPreferencesCopyAppValue("windowDragNeedsShift" as CFString, bundleID as CFString) as? Bool ?? false
        return ropeTakesWindowDrag(teselaRuns: true, option: flags.contains(.option), shift: flags.contains(.shift), teselaNeedsShift: needsShift)
    }
}
