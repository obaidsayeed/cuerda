import AppKit
import ServiceManagement
import os

/// Diagnostics for the window-hanging path. Read with: log stream --predicate 'subsystem == "app.cuerda.Cuerda"'
let windowLog = Logger(subsystem: "app.cuerda.Cuerda", category: "windows")

/// Keeps a rope on every screen and coordinates them: drags, hovering in the menu
/// bar, screenshots, the menu bar item, and hanging windows.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private(set) var controllers: [RopeController] = []
    private(set) var dragWatcher: DragWatcher!
    private var screenshots: ScreenshotWatcher!
    private var statusItem: NSStatusItem!
    private var hoverMonitor: Any?
    private var hoverCheck: DispatchWorkItem?

    // A window drag: the lowest the pointer has been (AppKit y), whether it has
    // risen far enough to hang the window, and the rope showing a gap for it.
    private var lowestY: CGFloat = 0
    private var isArmed = false
    private var windowHover: RopeController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        WindowControl.configure()

        dragWatcher = DragWatcher()
        dragWatcher.onBegan = { [weak self] drag in self?.dragBegan(drag) }
        dragWatcher.onMoved = { [weak self] drag in self?.dragMoved(drag) }
        dragWatcher.onEnded = { [weak self] drag in self?.dragEnded(drag) }

        rebuildScreens()
        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.rebuildScreens() }
        }

        hoverMonitor = NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved) { [weak self] _ in
            MainActor.assumeIsolated { self?.mouseMoved() }
        }

        setUpStatusItem()

        screenshots = ScreenshotWatcher()
        screenshots.onScreenshot = { [weak self] url in self?.hangScreenshot(url) }
        if Settings.hangsScreenshots { screenshots.start() }

        if !Settings.hasWelcomed {
            Settings.hasWelcomed = true
            controllerUnderPointer()?.peek(for: 3)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        for controller in controllers {
            for item in controller.model.items {
                if let window = item.window { WindowControl.show(window, at: nil, raise: false) }
            }
        }
    }

    // MARK: Screens

    /// One rope per screen, keyed by a stable display ID. Existing ropes move to their
    /// screen's new object; ropes for screens that are gone hand their windows on.
    private func rebuildScreens() {
        windowLog.notice("rebuildScreens: \(NSScreen.screens.count, privacy: .public) screens, \(self.controllers.count, privacy: .public) ropes")
        var seen: [String: Int] = [:]
        var wanted: [(id: String, screen: NSScreen)] = []
        for screen in NSScreen.screens {
            let base = screen.stableID
            let count = (seen[base] ?? 0) + 1
            seen[base] = count
            wanted.append((count == 1 ? base : "\(base)-\(count)", screen))
        }

        var kept: [RopeController] = []
        for (id, screen) in wanted {
            if let existing = controllers.first(where: { $0.id == id }) {
                existing.screen = screen
                existing.placePanel()
                kept.append(existing)
            } else {
                kept.append(RopeController(id: id, screen: screen, coordinator: self))
            }
        }

        for gone in controllers where !kept.contains(where: { $0 === gone }) {
            let windows = gone.model.items.filter { $0.kind == .window }
            if let survivor = kept.first {
                for item in windows { survivor.model.insert(item, at: survivor.model.items.count) }
            } else {
                for item in windows {
                    if let window = item.window { WindowControl.show(window, at: nil, raise: false) }
                }
            }
            if windowHover === gone { windowHover = nil }
            gone.close()
        }
        controllers = kept
    }

    private func controller(for screen: NSScreen?) -> RopeController? {
        guard let screen else { return nil }
        return controllers.first { $0.screen == screen }
    }

    private func controllerUnderPointer() -> RopeController? {
        controller(for: NSScreen.under(NSEvent.mouseLocation)) ?? controllers.first
    }

    // MARK: Hovering in the menu bar

    /// Restarts a 0.3 s wait each time the pointer moves in the middle third of a
    /// screen's menu bar.
    private func mouseMoved() {
        hoverCheck?.cancel()
        hoverCheck = nil
        guard hoverTarget() != nil else { return }
        let check = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.hoverRested() }
        }
        hoverCheck = check
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: check)
    }

    private func hoverRested() {
        guard let controller = hoverTarget(), !controller.model.items.isEmpty else { return }
        controller.reveal()
    }

    /// The rope whose menu bar's middle third is under the pointer.
    private func hoverTarget() -> RopeController? {
        let p = NSEvent.mouseLocation
        guard let screen = NSScreen.under(p) else { return nil }
        let f = screen.frame
        let third = f.width / 3
        guard p.x >= f.minX + third, p.x <= f.minX + 2 * third,
              p.y >= f.maxY - screen.menuBarHeight else { return nil }
        return controller(for: screen)
    }

    // MARK: Drags

    /// Called by a rope when it starts dragging one of its items.
    func dragStarted() {
        dragWatcher.beginInternalDrag()
    }

    private func dragBegan(_ drag: DragWatcher.Drag) {
        switch drag {
        case .pasteboard:
            controllerUnderPointer()?.reveal()
        case .window(let w):
            windowLog.notice("window drag began: id \(w.id, privacy: .public) pid \(w.pid, privacy: .public)")
            lowestY = NSEvent.mouseLocation.y
            isArmed = false
            windowHover = nil
        }
    }

    private func dragMoved(_ drag: DragWatcher.Drag) {
        switch drag {
        case .pasteboard:
            // The rope of whichever screen the pointer is on.
            controller(for: NSScreen.under(NSEvent.mouseLocation))?.reveal()
        case .window:
            windowDragMoved()
        }
    }

    private func dragEnded(_ drag: DragWatcher.Drag) {
        defer {
            for controller in controllers { controller.view.setGap(nil) }
            windowHover = nil
            isArmed = false
        }
        guard case .window(let dragged) = drag else { return }
        windowLog.notice("window drag ended: armed \(self.isArmed, privacy: .public) over a rope's band \(self.windowHover != nil, privacy: .public)")
        guard isArmed, let controller = windowHover else { return }
        let p = controller.local(NSEvent.mouseLocation)
        let inZone = controller.view.isInWindowDropZone(p)
        windowLog.notice("release at local (\(Int(p.x), privacy: .public), \(Int(p.y), privacy: .public)), \(controller.view.debugRope(at: p.x), privacy: .public), in drop zone \(inZone, privacy: .public)")
        guard inZone else { return }
        hangWindow(dragged, on: controller, at: controller.view.slotsLeft(of: p.x),
                   landing: controller.view.ropeIndex(nearestX: p.x))
    }

    /// A window hangs only after the pointer has risen 100 pt from its lowest point,
    /// so moving a window that's already near the top never hangs it.
    private func windowDragMoved() {
        let p = NSEvent.mouseLocation
        lowestY = min(lowestY, p.y)
        if p.y - lowestY >= 100 && !isArmed {
            isArmed = true
            windowLog.notice("window drag armed")
        }

        var target: RopeController?
        if isArmed, let screen = NSScreen.under(p), let controller = controller(for: screen) {
            let top = screen.visibleFrame.maxY
            // The top 6 pt belong to macOS's own fill-the-screen tiling.
            if p.y > top - RopeController.stripHeight && p.y <= top - 6 { target = controller }
        }
        for controller in controllers where controller !== target {
            controller.view.setGap(nil)
        }
        windowHover = target
        if let target {
            target.reveal()
            target.view.setGap(target.view.slotsLeft(of: target.local(p).x), isWindow: true)
        }
    }

    private func hangWindow(_ dragged: DraggedWindow, on controller: RopeController, at index: Int, landing: CGFloat) {
        guard let window = WindowControl.hang(dragged) else { return }
        for other in controllers { other.model.removeCards(for: window.element) }
        let appURL = NSRunningApplication(processIdentifier: dragged.pid)?.bundleURL
            ?? URL(fileURLWithPath: "/Applications", isDirectory: true)
        let item = controller.model.hang(window, appURL: appURL, at: index)
        windowLog.notice("hung card '\(window.title, privacy: .public)' on rope \(controller.id, privacy: .public); rope now has \(controller.model.items.count, privacy: .public) items")
        controller.view.setPlace(item.id, landing)
        controller.peek(for: 1.5)
    }

    /// Moves an item dropped on a rope: within that rope, or from another one.
    func moveItem(_ item: RopeItem, from source: RopeView, to destination: RopeView, at index: Int, landing: CGFloat) {
        if source === destination {
            destination.model.move(item.id, to: index)
        } else {
            source.model.remove(item.id)
            destination.model.insert(item, at: index)
        }
        destination.setPlace(item.id, landing)
    }

    // MARK: Opening and putting back

    /// Opens a file or app, or puts a window back, and tucks the rope.
    func open(_ item: RopeItem, from controller: RopeController?) {
        if item.kind == .window {
            showWindow(item, at: nil)
        } else {
            openItem(item)
        }
        controller?.tuck()
    }

    /// Puts a window back, under an AppKit screen point if given, and removes its card.
    func showWindow(_ item: RopeItem, at screenPoint: NSPoint?) {
        guard let window = item.window else { return }
        WindowControl.show(window, at: screenPoint.map { ScreenSpace.topLeft($0) })
        for controller in controllers { controller.model.removeCards(for: window.element) }
    }

    // MARK: Screenshots

    private func hangScreenshot(_ url: URL) {
        guard let controller = controllerUnderPointer() else { return }
        controller.model.hang(url, at: controller.model.items.count)
        controller.peek(for: 2.5)
    }

    // MARK: Menu bar item

    private func setUpStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = Self.statusImage()
        statusItem.button?.toolTip = "Cuerda"
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        statusItem.menu = menu
    }

    /// A rope with two pins, drawn in code as a template image.
    private static func statusImage() -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { _ in
            NSColor.black.set()
            let rope = NSBezierPath()
            rope.move(to: NSPoint(x: 1.5, y: 4.5))
            rope.curve(to: NSPoint(x: 16.5, y: 4.5),
                       controlPoint1: NSPoint(x: 6, y: 10),
                       controlPoint2: NSPoint(x: 12, y: 10))
            rope.lineWidth = 1.6
            rope.lineCapStyle = .round
            rope.stroke()
            NSBezierPath(roundedRect: NSRect(x: 4.4, y: 8.2, width: 3.8, height: 5.6), xRadius: 1, yRadius: 1).fill()
            NSBezierPath(roundedRect: NSRect(x: 9.8, y: 8.4, width: 3.8, height: 5.6), xRadius: 1, yRadius: 1).fill()
            return true
        }
        image.isTemplate = true
        return image
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        for controller in controllers { controller.model.prune() }
        menu.removeAllItems()

        let count = controllers.reduce(0) { $0 + $1.model.items.count }
        let summary = NSMenuItem(title: count == 1 ? "1 thing on your rope" : "\(count) things on your ropes",
                                 action: nil, keyEquivalent: "")
        summary.isEnabled = false
        menu.addItem(summary)
        menu.addItem(.separator())

        menu.addItem(ClosureItem("Show Rope") { [weak self] in
            self?.controllerUnderPointer()?.reveal()
        })

        let screenshotsItem = ClosureItem("Hang New Screenshots") { [weak self] in
            Settings.hangsScreenshots.toggle()
            if Settings.hangsScreenshots { self?.screenshots.start() } else { self?.screenshots.stop() }
        }
        screenshotsItem.state = Settings.hangsScreenshots ? .on : .off
        menu.addItem(screenshotsItem)

        if !WindowControl.isAllowed(ask: false) {
            menu.addItem(ClosureItem("Allow Hanging Windows...") {
                WindowControl.askOrOpenSettings()
            })
        }

        let loginItem = ClosureItem("Open at Login") {
            let service = SMAppService.mainApp
            do {
                if service.status == .enabled {
                    try service.unregister()
                } else {
                    try service.register()
                }
            } catch {
                NSSound.beep()
            }
        }
        loginItem.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(loginItem)

        menu.addItem(.separator())
        menu.addItem(ClosureItem("Quit Cuerda", key: "q") {
            NSApp.terminate(nil)
        })
    }
}
