import AppKit
import QuartzCore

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

/// One screen's rope: bringing it down, sending it back up, deciding when the strip
/// takes the mouse, and the small window that shows an item the pointer rests on.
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

    private var timing = PreviewTiming()
    private var preview: PreviewPanel?
    /// The item the small window shows now, if it's open.
    private var previewID: UUID?
    /// Where that item was on the screen when the small window was placed under it.
    private var previewItemFrame: CGRect?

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
        timing.reset()
        hidePreview()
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
        hidePreview()
        preview?.close()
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
        // The small window can cover items: nothing under it counts as under the pointer.
        let inPreview = previewID != nil && (preview?.bubbleFrame.contains(mouse) ?? false)

        // The strip is click-through except over items, so drops and clicks land on
        // whatever is under the rest of it.
        let takesMouse: Bool
        if watcher?.isDraggingWindow == true {
            takesMouse = false
        } else if watcher?.isDragging == true {
            takesMouse = onScreen && view.isNearRope(p)
        } else {
            takesMouse = isRevealed && onScreen && !inPreview
                && (view.item(at: p) != nil || view.isPressing || isShowingMenu)
        }
        if panel.ignoresMouseEvents == takesMouse {
            panel.ignoresMouseEvents = !takesMouse
        }

        let dragging = watcher?.isDragging == true
        let hit = isRevealed && !dragging && onScreen && !inPreview ? view.item(at: p) : nil
        view.setHovered(hit?.id)
        updatePreview(hit: hit, inside: inPreview, nearRope: onScreen && view.isNearRope(p),
                      blocked: !isRevealed || !view.isHanging || dragging || view.isPressing || isShowingMenu)

        guard isRevealed else { return }
        let busy = dragging || view.isPressing || isShowingMenu || Date() < holdUntil || previewID != nil
        let inMenuBar = onScreen && mouse.y >= screen.visibleFrame.maxY
        let away = !(onScreen && (view.isOverRope(p) || inMenuBar)) && !inPreview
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

    // MARK: The small window

    /// Opens, changes or closes the small window, from where the pointer is.
    private func updatePreview(hit: RopeItem?, inside: Bool, nearRope: Bool, blocked: Bool) {
        let wanted = timing.update(now: CACurrentMediaTime(), hit: hit?.id, inside: inside,
                                   nearRope: nearRope, blocked: blocked)
        guard let id = wanted, let item = model.items.first(where: { $0.id == id }) else {
            // Nothing to show, or its item came off the rope.
            if wanted != nil { timing.reset() }
            hidePreview()
            return
        }
        if id != previewID { showPreview(item) } else { followItem(id) }
    }

    /// Where an item's body hangs on the screen now, without its swing.
    private func itemFrameOnScreen(_ id: UUID) -> CGRect? {
        guard let body = view.bodyFrame(of: id) else { return nil }
        return panel.convertToScreen(view.convert(body, to: nil))
    }

    private func showPreview(_ item: RopeItem) {
        guard let itemFrame = itemFrameOnScreen(item.id) else { return }
        let preview = self.preview ?? makePreview()
        let place = PreviewPlacement.place(size: PreviewPanel.size, under: itemFrame, in: screen.visibleFrame)
        preview.show(item, notchX: place.notchX)
        preview.setFrame(place.frame, display: true)
        previewItemFrame = itemFrame
        if previewID == nil {
            preview.alphaValue = 0
            preview.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.12
                preview.animator().alphaValue = 1
            }
        }
        previewID = item.id
        coordinator.previewOpened(for: item, in: preview)
    }

    /// Keeps the small window under its item when the item changes size, as when its
    /// picture arrives, or moves along the rope. Small bounces of the rope don't count.
    private func followItem(_ id: UUID) {
        guard let preview, let last = previewItemFrame, let now = itemFrameOnScreen(id) else { return }
        let resized = abs(now.width - last.width) > 0.5 || abs(now.height - last.height) > 0.5
        let moved = abs(now.midX - last.midX) > 2 || abs(now.minY - last.minY) > 6
        guard resized || moved else { return }
        let place = PreviewPlacement.place(size: PreviewPanel.size, under: now, in: screen.visibleFrame)
        preview.moveNotch(to: place.notchX)
        preview.setFrame(place.frame, display: true)
        previewItemFrame = now
    }

    private func hidePreview() {
        guard previewID != nil else { return }
        previewID = nil
        previewItemFrame = nil
        preview?.orderOut(nil)
    }

    private func makePreview() -> PreviewPanel {
        let preview = PreviewPanel()
        preview.content.onClick = { [weak self] in
            // The model's copy, which knows where its window is now.
            guard let self, let id = self.previewID,
                  let item = self.model.items.first(where: { $0.id == id }) else { return }
            self.coordinator.open(item, from: self)
        }
        self.preview = preview
        return preview
    }
}
