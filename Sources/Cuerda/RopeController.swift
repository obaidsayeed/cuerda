import AppKit

/// The see-through strip along the top of one screen that holds the rope.
final class RopePanel: NSPanel {
    init(view: NSView) {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        hidesOnDeactivate = false
        isMovable = false
        isReleasedWhenClosed = false
        ignoresMouseEvents = true
        contentView = view
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// One screen's rope: bringing it down, sending it back up, and deciding when the
/// strip takes the mouse.
@MainActor
final class RopeController {
    static let stripHeight: CGFloat = 290

    let id: String
    var screen: NSScreen
    let model: RopeModel
    let view: RopeView
    let panel: RopePanel
    unowned let coordinator: AppDelegate

    private(set) var isRevealed = false
    var isShowingMenu = false
    private var holdUntil = Date.distantPast
    private var awaySince: Date?
    private var trackingTimer: Timer?

    init(id: String, screen: NSScreen, coordinator: AppDelegate) {
        self.id = id
        self.screen = screen
        self.coordinator = coordinator
        model = RopeModel(displayID: id)
        view = RopeView(model: model)
        panel = RopePanel(view: view)
        view.controller = self
        model.onChange = { [weak self] in self?.view.modelChanged() }
        placePanel()
    }

    /// The full width of the visible frame, just under the menu bar.
    func placePanel() {
        let visible = screen.visibleFrame
        let frame = NSRect(x: visible.minX, y: visible.maxY - Self.stripHeight, width: visible.width, height: Self.stripHeight)
        if panel.frame != frame { panel.setFrame(frame, display: false) }
    }

    /// A screen point in the view's coordinates.
    func local(_ screenPoint: NSPoint) -> NSPoint {
        view.convert(panel.convertPoint(fromScreen: screenPoint), from: nil)
    }

    // MARK: Down and up

    func reveal() {
        guard !isRevealed else { return }
        isRevealed = true
        awaySince = nil
        holdUntil = max(holdUntil, Date().addingTimeInterval(1))
        model.prune()
        placePanel()
        panel.orderFrontRegardless()
        view.setHanging(true)
        startTracking()
    }

    /// Brings the rope down and keeps it there for at least `seconds`.
    func peek(for seconds: TimeInterval) {
        holdUntil = max(holdUntil, Date().addingTimeInterval(seconds))
        reveal()
    }

    func tuck() {
        isRevealed = false
        awaySince = nil
        panel.ignoresMouseEvents = true
        view.setHovered(nil)
        view.setHanging(false)
    }

    /// Called by the view once the rope is all the way up.
    func didTuck() {
        trackingTimer?.invalidate()
        trackingTimer = nil
        panel.orderOut(nil)
    }

    func close() {
        trackingTimer?.invalidate()
        trackingTimer = nil
        view.sleep()
        panel.orderOut(nil)
        panel.close()
    }

    // MARK: Tracking

    private func startTracking() {
        guard trackingTimer == nil else { return }
        let timer = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.track() }
        }
        RunLoop.main.add(timer, forMode: .common)
        trackingTimer = timer
    }

    private func track() {
        let mouse = NSEvent.mouseLocation
        let onScreen = screen.holds(mouse)
        let p = local(mouse)
        let watcher = coordinator.dragWatcher

        // The strip is click-through except over items, so drops and clicks land on
        // whatever is under the rest of it.
        let takesMouse: Bool
        if watcher?.isDraggingWindow == true {
            takesMouse = false
        } else if watcher?.isDragging == true {
            takesMouse = onScreen && view.isNearRope(p)
        } else {
            takesMouse = isRevealed && onScreen && (view.item(at: p) != nil || view.isPressing || isShowingMenu)
        }
        if panel.ignoresMouseEvents == takesMouse {
            panel.ignoresMouseEvents = !takesMouse
        }

        let dragging = watcher?.isDragging == true
        view.setHovered(isRevealed && !dragging && onScreen ? view.item(at: p)?.id : nil)

        guard isRevealed else { return }
        let busy = dragging || view.isPressing || isShowingMenu || Date() < holdUntil
        let inMenuBar = onScreen && mouse.y >= screen.visibleFrame.maxY
        let away = !(onScreen && (view.isOverRope(p) || inMenuBar))
        guard away && !busy else {
            awaySince = nil
            return
        }
        let now = Date()
        if let since = awaySince {
            if now.timeIntervalSince(since) >= 0.7 { tuck() }
        } else {
            awaySince = now
        }
    }
}
