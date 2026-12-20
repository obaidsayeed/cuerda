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
    private var stopSignal: DispatchSourceSignal?

    // A window drag: the lowest the pointer has been (AppKit y), whether it has
    // risen far enough to hang the window, and the rope showing a gap for it.
    private var lowestY: CGFloat = 0
    private var isArmed = false
    private var windowHover: RopeController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        WindowControl.configure()
        // Shows whether this copy has its permissions, for example after an update.
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "unknown"
        windowLog.notice("launch: version \(version, privacy: .public), accessibility \(WindowControl.isAllowed(ask: false), privacy: .public), screen recording \(WindowPicture.isAllowed, privacy: .public)")

        // A stop from outside, such as `pkill` in install.sh, quits like Quit does:
        // hidden windows go back on the screen, and their cards stay saved.
        signal(SIGTERM, SIG_IGN)
        let stop = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        stop.setEventHandler {
            MainActor.assumeIsolated {
                windowLog.notice("SIGTERM: quitting")
                NSApp.terminate(nil)
            }
        }
        stop.resume()
        stopSignal = stop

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
        // Hidden windows go back where they were. Windows on the screen stay as they are.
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
        // A rope that is about to get a window's card keeps its gap until the card hangs.
        var hanging: RopeController?
        defer {
            for controller in controllers where controller !== hanging { controller.view.setGap(nil) }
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
        hanging = controller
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
        // With Tesela running, a plain drag is for Tesela and the rope stays up. Like
        // Tesela, this reads the keys at each move, and the last move decides the
        // release, so only one of the two apps takes the window.
        if isArmed, TilingApp.ropeTakesWindowDrag(), let screen = NSScreen.under(p), let controller = controller(for: screen) {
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

    /// Takes the window's picture first, because a minimized window can't be pictured,
    /// then minimizes it and hangs its card. Waits at most 0.8 s for the picture;
    /// without one, the card shows the app's icon and the title.
    private func hangWindow(_ dragged: DraggedWindow, on controller: RopeController, at index: Int, landing: CGFloat) {
        guard WindowControl.isAllowed(ask: false) else {
            controller.view.setGap(nil)
            _ = WindowControl.hang(dragged) // Asks for Accessibility.
            return
        }
        WindowPicture.capture(dragged.id, timeout: 0.8) { [weak self] picture in
            self?.finishHanging(dragged, picture: picture, on: controller, at: index, landing: landing)
        }
    }

    private func finishHanging(_ dragged: DraggedWindow, picture: NSImage?, on controller: RopeController,
                               at index: Int, landing: CGFloat) {
        controller.view.setGap(nil)
        guard let window = WindowControl.hang(dragged) else { return }
        for other in controllers { other.model.removeCards(for: window.element) }
        // The rope's screen may have gone while the picture was taken.
        let rope = controllers.contains { $0 === controller } ? controller : controllerUnderPointer()
        guard let rope else { return }
        let appURL = NSRunningApplication(processIdentifier: dragged.pid)?.bundleURL
            ?? URL(fileURLWithPath: "/Applications", isDirectory: true)
        let item = rope.model.hang(window, appURL: appURL, at: index)
        if let picture { Picture.setContent(picture, for: item.id) }
        windowLog.notice("hung card '\(window.title, privacy: .private(mask: .hash))' on rope \(rope.id, privacy: .public), with a picture \(picture != nil, privacy: .public); rope now has \(rope.model.items.count, privacy: .public) items")
        rope.view.setPlace(item.id, landing)
        rope.peek(for: 1.5)
        if picture == nil { WindowPicture.askOnce() }
    }

    /// Moves an item dropped on a rope: within that rope, or from another one.
    func moveItem(_ item: RopeItem, from source: RopeView, to destination: RopeView, at index: Int, landing: CGFloat) {
        if source === destination {
            destination.model.move(item.id, to: index)
        } else {
            source.model.remove(item.id, keepingPicture: true)
            destination.model.insert(item, at: index)
        }
        destination.setPlace(item.id, landing)
    }

    // MARK: Opening and putting back

    /// Opens a file or app, or brings a window back to the screen, and tucks the rope.
    /// The item stays on the rope.
    func open(_ item: RopeItem, from controller: RopeController?) {
        if let window = item.window {
            if WindowControl.show(window, at: nil) == .nothing {
                // The window closed, or its app quit, since the rope last looked.
                NSSound.beep()
                for rope in controllers { rope.model.removeCards(for: window.element) }
            }
        } else {
            openItem(item)
        }
        controller?.tuck()
    }

    /// Puts a window back on the screen and takes its card off every rope: under an
    /// AppKit screen point if given, as when the card is dragged off the rope.
    func putBack(_ item: RopeItem, at screenPoint: NSPoint?, raise: Bool, reason: String) {
        guard let window = item.window else { return }
        windowLog.notice("putBack '\(window.title, privacy: .private(mask: .hash))': \(reason, privacy: .public)")
        WindowControl.show(window, at: screenPoint.map { ScreenSpace.topLeft($0) }, raise: raise)
        for controller in controllers { controller.model.removeCards(for: window.element) }
    }

    /// Takes an item off the rope, from its menu. A hidden window goes back where it
    /// was, without coming to the front; a file or app is not touched.
    func takeOff(_ item: RopeItem, from model: RopeModel) {
        if item.kind == .window {
            putBack(item, at: nil, raise: false, reason: "taken off the rope from its menu")
        } else {
            model.remove(item.id)
        }
    }

    // MARK: The small window

    /// Called when a rope's small window opens or changes to another item. For an app
    /// that is open, it shows a picture of the app's front window, if Cuerda may take one.
    func previewOpened(for item: RopeItem, in preview: PreviewPanel) {
        guard item.kind == .app, WindowPicture.isAllowed,
              let app = PreviewText.runningApp(item.url),
              let front = PreviewText.openWindows(of: app.processIdentifier).first else { return }
        WindowPicture.capture(front, timeout: 2) { [weak preview] picture in
            // The small window may have closed or moved on to another item.
            guard let preview, let picture, preview.isVisible, preview.content.item?.id == item.id else { return }
            preview.content.appWindow = picture
        }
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

        if !WindowPicture.isAllowed {
            menu.addItem(ClosureItem("Allow Window Pictures...") {
                WindowPicture.askOrOpenSettings()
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
