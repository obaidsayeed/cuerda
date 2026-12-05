import AppKit
import QuartzCore

extension NSPasteboard.PasteboardType {
    /// A window card being dragged between ropes; the string is the item's ID.
    static let cuerdaWindow = NSPasteboard.PasteboardType("app.cuerda.window")
}

/// One rope: draws and animates it, and is the drag source and drop target for what
/// hangs on it.
final class RopeView: NSView, NSDraggingSource {
    /// What a drag over the rope carries.
    private enum Cargo {
        case ropeItem(RopeItem, RopeView)
        case files([URL])
        case promisedFiles
        case nothing
    }

    /// How far an item hangs below its anchor, for the swing.
    private struct Swing {
        var angle: CGFloat = 0
        var speed: CGFloat = 0
        var lastX: CGFloat?
        var velocity: CGFloat?
    }

    static let pendulum: CGFloat = 46
    static let iconSize = CGSize(width: 62, height: 62)
    /// A window without a picture: a card with its app's icon and its title.
    static let cardSize = CGSize(width: 116, height: 92)
    /// The box that pictures of images and file pages fit in.
    static let pictureBox = CGSize(width: 108, height: 80)
    /// The box that pictures of windows fit in. About as big as a card.
    static let windowBox = CGSize(width: 128, height: 92)

    let model: RopeModel
    weak var controller: RopeController?

    private var physics = RopePhysics()
    /// 0 is tucked away above the screen, 1 is hanging.
    private(set) var drop: CGFloat = 0
    private var dropGoal: CGFloat = 0
    /// Each item's fractional place along the rope.
    private var places: [UUID: CGFloat] = [:]
    private var swings: [UUID: Swing] = [:]

    private var hovered: UUID?
    private var pressed: UUID?
    private var pressPoint = NSPoint.zero
    private var didDrag = false
    /// The item this view is dragging off, while the drag lasts.
    private(set) var draggedItem: RopeItem?

    /// While a drop would be accepted: how many slots are left of the pointer.
    private var dropIndex: Int?
    private var gapIsWindow = false
    private var cargoCache: (sequence: Int, cargo: Cargo)?

    private var timer: Timer?
    private var lastTick: CFTimeInterval = 0
    private var stillTicks = 0

    init(model: RopeModel) {
        self.model = model
        super.init(frame: .zero)
        let promises = NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) }
        registerForDraggedTypes([.fileURL, .cuerdaWindow] + promises)
        NotificationCenter.default.addObserver(self, selector: #selector(pictureChanged(_:)),
                                               name: Picture.didChange, object: nil)
    }

    /// A picture arrived later, so an item of this rope may change its size.
    @objc private func pictureChanged(_ note: Notification) {
        guard let id = note.object as? UUID, model.items.contains(where: { $0.id == id }) else { return }
        wake()
    }

    required init?(coder: NSCoder) {
        fatalError("RopeView is never loaded from a nib")
    }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // MARK: State the controller reads and sets

    var isHanging: Bool { drop > 0.6 }
    var isPressing: Bool { pressed != nil }

    func setHanging(_ hanging: Bool) {
        dropGoal = hanging ? 1 : 0
        wake()
    }

    func setHovered(_ id: UUID?) {
        guard id != hovered else { return }
        hovered = id
        needsDisplay = true
    }

    /// Opens a gap for a drop at `index`, or closes it with nil.
    func setGap(_ index: Int?, isWindow: Bool = false) {
        guard index != dropIndex || isWindow != gapIsWindow else { return }
        dropIndex = index
        gapIsWindow = index == nil ? false : isWindow
        wake()
    }

    /// Starts an item at a place along the rope, such as where it was dropped.
    func setPlace(_ id: UUID, _ place: CGFloat) {
        places[id] = place
        wake()
    }

    func modelChanged() {
        let ids = Set(model.items.map(\.id))
        places = places.filter { ids.contains($0.key) }
        swings = swings.filter { ids.contains($0.key) }
        if let h = hovered, !ids.contains(h) { hovered = nil }
        if let p = pressed, !ids.contains(p) { pressed = nil }
        wake()
    }

    /// The rope index nearest an x position.
    func ropeIndex(nearestX x: CGFloat) -> CGFloat {
        CGFloat(physics.index(nearestX: x))
    }

    /// The number of slots, without a gap, left of an x position.
    func slotsLeft(of x: CGFloat) -> Int {
        let n = model.items.count
        return (0..<n).filter { physics.point(at: Self.slot($0, of: n)).x < x }.count
    }

    // MARK: Geometry

    /// Slot `k` of `n`, as a fractional rope index.
    private static func slot(_ k: Int, of n: Int) -> CGFloat {
        min(max(CGFloat(k + 1) / CGFloat(n + 1) * 40, 1), 39)
    }

    /// Where each item belongs now, with a gap if a drop is pending.
    private func targets() -> [CGFloat] {
        let n = model.items.count
        let total = dropIndex == nil ? n : n + 1
        return (0..<n).map { k in
            let shifted = dropIndex.map { k >= $0 ? k + 1 : k } ?? k
            return Self.slot(shifted, of: total)
        }
    }

    private func place(of item: RopeItem, target: CGFloat) -> CGFloat {
        places[item.id] ?? target
    }

    private func ropeY(at x: CGFloat) -> CGFloat {
        physics.points[physics.index(nearestX: x)].y
    }

    /// How big an item hangs: its picture fitted in its box, or its icon or card.
    private func bodySize(_ item: RopeItem) -> CGSize {
        switch item.kind {
        case .window:
            guard let picture = Picture.content(of: item) else { return Self.cardSize }
            return Self.fit(picture.size, in: Self.windowBox) ?? Self.cardSize
        case .image, .file:
            guard let picture = Picture.content(of: item) else { return Self.iconSize }
            return Self.fit(picture.size, in: Self.pictureBox) ?? Self.iconSize
        case .app:
            return Self.iconSize
        }
    }

    /// `size` scaled to fit in `box` with its shape kept, in whole points, at least
    /// 8 pt a side; nil for an empty size.
    static func fit(_ size: CGSize, in box: CGSize) -> CGSize? {
        guard size.width > 0, size.height > 0 else { return nil }
        let scale = min(box.width / size.width, box.height / size.height)
        return CGSize(width: max(8, (size.width * scale).rounded()), height: max(8, (size.height * scale).rounded()))
    }

    private static func clickArea(anchor: CGPoint, size: CGSize) -> CGRect {
        CGRect(x: anchor.x - size.width / 2 - 8, y: anchor.y - 6, width: size.width + 16, height: size.height + 26)
    }

    /// Where an item's body hangs now, without its swing, in this view's coordinates.
    func bodyFrame(of id: UUID) -> CGRect? {
        let items = model.items
        guard let k = items.firstIndex(where: { $0.id == id }) else { return nil }
        let anchor = physics.point(at: place(of: items[k], target: targets()[k]))
        let size = bodySize(items[k])
        return CGRect(x: anchor.x - size.width / 2, y: anchor.y + 14 - 2, width: size.width, height: size.height)
    }

    /// The item under a point, topmost first.
    func item(at p: NSPoint) -> RopeItem? {
        let items = model.items
        let goals = targets()
        for (k, item) in items.enumerated().reversed() {
            let anchor = physics.point(at: place(of: item, target: goals[k]))
            if Self.clickArea(anchor: anchor, size: bodySize(item)).contains(p) { return item }
        }
        return nil
    }

    /// Over an item, or close to the rope between its ends.
    func isOverRope(_ p: NSPoint) -> Bool {
        if item(at: p) != nil { return true }
        return abs(p.y - ropeY(at: p.x)) <= 30 && p.x >= physics.left.x - 20 && p.x <= physics.right.x + 20
    }

    /// Close enough to the hanging rope for a drop.
    func isNearRope(_ p: NSPoint) -> Bool {
        guard isHanging, bounds.contains(p) else { return false }
        if item(at: p) != nil { return true }
        let y = ropeY(at: p.x)
        return p.y >= y - 60 && p.y <= y + 140
    }

    /// A short description of the rope at an x position, for diagnostics.
    func debugRope(at x: CGFloat) -> String {
        "rope y \(Int(ropeY(at: x))), ends \(Int(physics.left.x))...\(Int(physics.right.x)), drop \(String(format: "%.2f", drop))"
    }

    /// Close enough to the hanging rope to hang a window there.
    func isInWindowDropZone(_ p: NSPoint) -> Bool {
        guard isHanging else { return false }
        return p.x >= physics.left.x - 30 && p.x <= physics.right.x + 30 && p.y >= 0 && p.y < ropeY(at: p.x) + 60
    }

    // MARK: Animation

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        placeEnds()
        physics.reset()
        wake()
    }

    /// The ends fall from above the screen as `drop` goes from 0 to 1.
    private func placeEnds() {
        let eased = 1 - pow(1 - drop, 3)
        let y = -320 + (14 + 320) * eased
        physics.left = CGPoint(x: 40, y: y)
        physics.right = CGPoint(x: max(bounds.width - 40, 80), y: y)
    }

    /// Starts the 60 Hz animation if it isn't running.
    func wake() {
        stillTicks = 0
        needsDisplay = true
        guard timer == nil else { return }
        lastTick = CACurrentMediaTime()
        let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// Stops the animation. Also used when the rope's screen goes away.
    func sleep() {
        timer?.invalidate()
        timer = nil
    }

    private func tick() {
        let now = CACurrentMediaTime()
        let dt = CGFloat(min(max(now - lastTick, 1.0 / 240.0), 1.0 / 30.0))
        lastTick = now

        if drop < dropGoal {
            drop = min(dropGoal, drop + 4.5 * dt)
        } else if drop > dropGoal {
            drop = max(dropGoal, drop - 6 * dt)
        }
        placeEnds()

        // Ease every item toward its slot, and weigh the rope down where it hangs.
        let items = model.items
        let goals = targets()
        var settled = true
        var weights = [CGFloat](repeating: 0, count: RopePhysics.count)
        for (k, item) in items.enumerated() {
            var place = place(of: item, target: goals[k])
            place += (goals[k] - place) * min(1, dt * 10)
            places[item.id] = place
            if abs(goals[k] - place) >= 0.01 { settled = false }

            let weight: CGFloat
            switch item.kind {
            case .image: weight = 2.4
            case .window: weight = 2.1
            case .app, .file: weight = 1.8
            }
            let i = min(max(Int(place.rounded()), 0), RopePhysics.count - 1)
            weights[i] += weight
            if i > 0 { weights[i - 1] += weight / 2 }
            if i < RopePhysics.count - 1 { weights[i + 1] += weight / 2 }
        }
        physics.weights = weights

        var motion = physics.step(dt: dt / 2)
        motion = max(motion, physics.step(dt: dt / 2))

        // Each item swings like a pendulum from its moving anchor.
        let g: CGFloat = 2400
        for item in items {
            guard let place = places[item.id] else { continue }
            let anchor = physics.point(at: place)
            var swing = swings[item.id] ?? Swing()
            let velocity = (anchor.x - (swing.lastX ?? anchor.x)) / dt
            let acceleration = min(max((velocity - (swing.velocity ?? velocity)) / dt, -30_000), 30_000)
            swing.lastX = anchor.x
            swing.velocity = velocity
            let angular = -(g / Self.pendulum) * sin(swing.angle) - 2.6 * swing.speed
                - (acceleration / Self.pendulum) * cos(swing.angle)
            swing.speed += angular * dt
            swing.angle = min(max(swing.angle + swing.speed * dt, -0.8), 0.8)
            motion += abs(swing.speed) * 0.02
            swings[item.id] = swing
        }

        needsDisplay = true

        if dropGoal == 0 && drop <= 0 {
            sleep()
            controller?.didTuck()
            return
        }
        if motion < 0.02 && drop == dropGoal && settled {
            stillTicks += 1
            if stillTicks >= 45 { sleep() }
        } else {
            stillTicks = 0
        }
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        NSColor.clear.set()
        dirtyRect.fill(using: .copy)
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }

        drawRope(ctx)

        let items = model.items
        let goals = targets()
        if let gap = dropIndex {
            drawGap(ctx, at: physics.point(at: Self.slot(gap, of: items.count + 1)))
        }
        for (k, item) in items.enumerated() {
            drawItem(item, place: place(of: item, target: goals[k]), ctx)
        }
    }

    private func drawRope(_ ctx: CGContext) {
        let pts = physics.points
        let path = CGMutablePath()
        path.move(to: pts[0])
        for i in 0..<(pts.count - 1) {
            let p0 = pts[max(i - 1, 0)], p1 = pts[i], p2 = pts[i + 1], p3 = pts[min(i + 2, pts.count - 1)]
            let c1 = CGPoint(x: p1.x + (p2.x - p0.x) / 6, y: p1.y + (p2.y - p0.y) / 6)
            let c2 = CGPoint(x: p2.x - (p3.x - p1.x) / 6, y: p2.y - (p3.y - p1.y) / 6)
            path.addCurve(to: p2, control1: c1, control2: c2)
        }

        ctx.saveGState()
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)

        if dropIndex != nil {
            ctx.addPath(path)
            ctx.setStrokeColor(NSColor.controlAccentColor.withAlphaComponent(0.45).cgColor)
            ctx.setLineWidth(12)
            ctx.strokePath()
        }

        NSGraphicsContext.saveGraphicsState()
        Self.shadow(alpha: 0.30, blur: 3, offset: NSSize(width: 0, height: -2)).set()
        ctx.addPath(path)
        ctx.setStrokeColor(CGColor(red: 0.55, green: 0.40, blue: 0.24, alpha: 1))
        ctx.setLineWidth(5)
        ctx.strokePath()
        NSGraphicsContext.restoreGraphicsState()

        ctx.addPath(path)
        ctx.setStrokeColor(CGColor(red: 0.87, green: 0.73, blue: 0.51, alpha: 1))
        ctx.setLineWidth(3)
        ctx.setLineDash(phase: 0, lengths: [4, 3])
        ctx.strokePath()
        ctx.restoreGState()
    }

    /// Draws one item hanging from its anchor and returns its click area.
    @discardableResult
    private func drawItem(_ item: RopeItem, place: CGFloat, _ ctx: CGContext) -> CGRect {
        let anchor = physics.point(at: place)
        let size = bodySize(item)
        let angle = swings[item.id]?.angle ?? 0
        let scale: CGFloat = pressed == item.id ? 0.95 : (hovered == item.id ? 1.06 : 1)

        NSGraphicsContext.saveGraphicsState()
        ctx.translateBy(x: anchor.x, y: anchor.y)
        // A positive angle swings right, in downward coordinates.
        ctx.rotate(by: -angle)
        ctx.scaleBy(x: scale, y: scale)

        let body = CGRect(x: -size.width / 2, y: 14 - 2, width: size.width, height: size.height)
        Self.drawBody(of: item, in: body, cornerScale: 1)
        Self.drawPin()
        NSGraphicsContext.restoreGraphicsState()

        return Self.clickArea(anchor: anchor, size: size)
    }

    /// The empty pin and dashed outline where a drop would land.
    private func drawGap(_ ctx: CGContext, at anchor: CGPoint) {
        let size = gapIsWindow ? Self.cardSize : Self.iconSize
        let radius: CGFloat = gapIsWindow ? 9 : 14
        let rect = CGRect(x: anchor.x - size.width / 2, y: anchor.y + 14 - 2, width: size.width, height: size.height)
        let path = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
        NSColor.controlAccentColor.withAlphaComponent(0.18).setFill()
        path.fill()
        path.setLineDash([6, 4], count: 2, phase: 0)
        path.lineWidth = 2
        NSColor.controlAccentColor.withAlphaComponent(0.8).setStroke()
        path.stroke()

        NSGraphicsContext.saveGraphicsState()
        ctx.translateBy(x: anchor.x, y: anchor.y)
        Self.drawPin()
        NSGraphicsContext.restoreGraphicsState()
    }

    /// The clothespin, at the anchor.
    private static func drawPin() {
        let pin = NSBezierPath(roundedRect: CGRect(x: -4, y: -6, width: 8, height: 22), xRadius: 2.5, yRadius: 2.5)
        NSColor(calibratedRed: 0.94, green: 0.82, blue: 0.61, alpha: 1).setFill()
        pin.fill()
        pin.lineWidth = 0.8
        NSColor(calibratedRed: 0.66, green: 0.50, blue: 0.31, alpha: 1).setStroke()
        pin.stroke()
    }

    private static func shadow(alpha: CGFloat, blur: CGFloat, offset: NSSize) -> NSShadow {
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(alpha)
        shadow.shadowBlurRadius = blur
        shadow.shadowOffset = offset
        return shadow
    }

    private static func withShadow(alpha: CGFloat, blur: CGFloat, offset: NSSize, _ draw: () -> Void) {
        NSGraphicsContext.saveGraphicsState()
        shadow(alpha: alpha, blur: blur, offset: offset).set()
        draw()
        NSGraphicsContext.restoreGraphicsState()
    }

    /// Draws what an item looks like, in `r`: a picture of what is in it, or else its
    /// icon or card. The small window draws the same, bigger, with `cornerScale` 2.
    /// Expects a flipped context.
    static func drawBody(of item: RopeItem, in r: CGRect, cornerScale: CGFloat) {
        let content = Picture.content(of: item)
        switch item.kind {
        case .app:
            drawIcon(Picture.icon(of: item), in: r)
        case .file:
            if let content { drawPage(content, in: r) } else { drawIcon(Picture.icon(of: item), in: r) }
        case .image:
            if let content { drawPhoto(content, in: r) } else { drawIcon(Picture.icon(of: item), in: r) }
        case .window:
            if let content {
                drawWindowPicture(content, in: r, radius: 3.5 * cornerScale, shadow: true)
            } else {
                drawCard(title: cardTitle(item), icon: Picture.icon(of: item), in: r, shadow: true)
            }
        }
    }

    private static func drawImage(_ image: NSImage, in r: CGRect) {
        image.draw(in: r, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true,
                   hints: [.interpolation: NSNumber(value: NSImageInterpolation.high.rawValue)])
    }

    /// An app's or file's icon, with a shadow.
    static func drawIcon(_ icon: NSImage, in r: CGRect) {
        withShadow(alpha: 0.32, blur: 7, offset: NSSize(width: 0, height: -4)) {
            drawImage(icon, in: r)
        }
    }

    /// An image, in a white frame like a photo print.
    static func drawPhoto(_ picture: NSImage, in r: CGRect) {
        let frame = NSBezierPath(roundedRect: r.insetBy(dx: -4, dy: -4), xRadius: 5, yRadius: 5)
        withShadow(alpha: 0.32, blur: 7, offset: NSSize(width: 0, height: -4)) {
            NSColor.white.setFill()
            frame.fill()
        }
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(roundedRect: r, xRadius: 2, yRadius: 2).addClip()
        drawImage(picture, in: r)
        NSGraphicsContext.restoreGraphicsState()
    }

    /// A file's first page, like a sheet of paper: white, with a thin edge and a shadow.
    static func drawPage(_ picture: NSImage, in r: CGRect) {
        withShadow(alpha: 0.32, blur: 7, offset: NSSize(width: 0, height: -4)) {
            NSColor.white.setFill()
            NSBezierPath(rect: r).fill()
        }
        drawImage(picture, in: r)
        NSColor.black.withAlphaComponent(0.2).setStroke()
        let edge = NSBezierPath(rect: r.insetBy(dx: 0.25, dy: 0.25))
        edge.lineWidth = 0.5
        edge.stroke()
    }

    /// A picture of a window, with round corners, a thin edge and, if asked, a shadow.
    static func drawWindowPicture(_ picture: NSImage, in r: CGRect, radius: CGFloat, shadow: Bool) {
        let shape = NSBezierPath(roundedRect: r, xRadius: radius, yRadius: radius)
        if shadow {
            withShadow(alpha: 0.32, blur: 7, offset: NSSize(width: 0, height: -4)) {
                NSColor.white.setFill()
                shape.fill()
            }
        }
        NSGraphicsContext.saveGraphicsState()
        shape.addClip()
        drawImage(picture, in: r)
        NSGraphicsContext.restoreGraphicsState()
        NSColor.black.withAlphaComponent(0.28).setStroke()
        let edge = NSBezierPath(roundedRect: r.insetBy(dx: 0.25, dy: 0.25), xRadius: max(radius - 0.25, 0),
                                yRadius: max(radius - 0.25, 0))
        edge.lineWidth = 0.5
        edge.stroke()
    }

    /// The window's title, or its app's name if it has none.
    static func cardTitle(_ item: RopeItem) -> String {
        if let title = item.window?.title, !title.isEmpty { return title }
        let name = FileManager.default.displayName(atPath: item.url.path)
        return name.hasSuffix(".app") ? String(name.dropLast(4)) : name
    }

    /// A small picture of a window: title bar, app icon and title. Expects a flipped context.
    static func drawCard(title: String, icon: NSImage, in r: CGRect, shadow: Bool) {
        let body = NSBezierPath(roundedRect: r, xRadius: 9, yRadius: 9)
        if shadow {
            withShadow(alpha: 0.32, blur: 7, offset: NSSize(width: 0, height: -4)) {
                NSColor.white.setFill()
                body.fill()
            }
        }

        NSGraphicsContext.saveGraphicsState()
        body.addClip()
        NSColor(white: 0.985, alpha: 1).setFill()
        body.fill()
        NSColor(white: 0.9, alpha: 1).setFill()
        NSBezierPath(rect: CGRect(x: r.minX, y: r.minY, width: r.width, height: 16)).fill()
        let dots: [(CGFloat, NSColor)] = [
            (8, NSColor(calibratedRed: 1, green: 0.37, blue: 0.34, alpha: 1)),
            (18, NSColor(calibratedRed: 1, green: 0.74, blue: 0.18, alpha: 1)),
            (28, NSColor(calibratedRed: 0.16, green: 0.78, blue: 0.25, alpha: 1)),
        ]
        for (x, color) in dots {
            color.setFill()
            NSBezierPath(ovalIn: CGRect(x: r.minX + x, y: r.minY + 5, width: 6, height: 6)).fill()
        }
        NSGraphicsContext.restoreGraphicsState()

        icon.draw(in: CGRect(x: r.midX - 17, y: r.minY + 20, width: 34, height: 34),
                  from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)

        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.lineBreakMode = .byWordWrapping
        let text = NSAttributedString(string: title, attributes: [
            .font: NSFont.systemFont(ofSize: 10, weight: .medium),
            .foregroundColor: NSColor(white: 0.2, alpha: 1),
            .paragraphStyle: paragraph,
        ])
        text.draw(with: CGRect(x: r.minX + 6, y: r.minY + 57, width: r.width - 12, height: 28),
                  options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])

        NSColor.black.withAlphaComponent(0.14).setStroke()
        let border = NSBezierPath(roundedRect: r.insetBy(dx: 0.5, dy: 0.5), xRadius: 8.5, yRadius: 8.5)
        border.lineWidth = 1
        border.stroke()
    }

    // MARK: Clicks

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        pressed = item(at: p)?.id
        pressPoint = p
        didDrag = false
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard let id = pressed, !didDrag else { return }
        let p = convert(event.locationInWindow, from: nil)
        guard hypot(p.x - pressPoint.x, p.y - pressPoint.y) > 4,
              let item = model.items.first(where: { $0.id == id }) else { return }
        startDrag(item, event: event)
    }

    override func mouseUp(with event: NSEvent) {
        defer {
            pressed = nil
            needsDisplay = true
        }
        guard let id = pressed, !didDrag else { return }
        let p = convert(event.locationInWindow, from: nil)
        guard let item = item(at: p), item.id == id else { return }
        controller?.coordinator.open(item, from: controller)
    }

    override func rightMouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        guard let item = item(at: p), let controller else { return }
        let coordinator = controller.coordinator
        let model = self.model
        let menu = NSMenu()
        menu.autoenablesItems = false
        if item.kind == .window {
            menu.addItem(ClosureItem("Show Window") { [weak controller] in
                coordinator.open(item, from: controller)
            })
        } else {
            menu.addItem(ClosureItem("Open") { [weak controller] in
                coordinator.open(item, from: controller)
            })
            menu.addItem(ClosureItem("Show in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([item.url])
            })
        }
        menu.addItem(.separator())
        menu.addItem(ClosureItem("Take Off the Rope") {
            coordinator.takeOff(item, from: model)
        })
        controller.isShowingMenu = true
        NSMenu.popUpContextMenu(menu, with: event, for: self)
        controller.isShowingMenu = false
    }

    // MARK: Dragging off the rope

    private func startDrag(_ item: RopeItem, event: NSEvent) {
        didDrag = true
        pressed = nil

        let writer = NSPasteboardItem()
        if item.kind == .window {
            writer.setString(item.id.uuidString, forType: .cuerdaWindow)
        } else {
            writer.setString(item.url.absoluteString, forType: .fileURL)
        }

        let anchor = physics.point(at: places[item.id] ?? 0)
        let size = bodySize(item)
        let frame = CGRect(x: anchor.x - size.width / 2, y: anchor.y + 14 - 2, width: size.width, height: size.height)
        let content = Picture.content(of: item)
        let icon = Picture.icon(of: item)
        let image: NSImage
        switch item.kind {
        case .window:
            let title = Self.cardTitle(item)
            image = NSImage(size: size, flipped: true) { rect in
                if let content {
                    RopeView.drawWindowPicture(content, in: rect, radius: 3.5, shadow: false)
                } else {
                    RopeView.drawCard(title: title, icon: icon, in: rect, shadow: false)
                }
                return true
            }
        case .file, .image:
            image = content ?? icon
        case .app:
            image = icon
        }

        let dragging = NSDraggingItem(pasteboardWriter: writer)
        dragging.setDraggingFrame(frame, contents: image)
        draggedItem = item
        let session = beginDraggingSession(with: [dragging], event: event, source: self)
        session.animatesToStartingPositionsOnCancelOrFail = item.kind != .window
        controller?.coordinator.dragStarted()
        needsDisplay = true
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        if context == .withinApplication { return .move }
        switch draggedItem?.kind {
        case .app: return .link
        case .file, .image: return [.copy, .link]
        case .window, .none: return []
        }
    }

    /// Without this, Option turns an app's alias into a copy, which isn't offered, and the drop fails.
    func ignoreModifierKeys(for session: NSDraggingSession) -> Bool { true }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        guard let dragged = draggedItem else { return }
        draggedItem = nil
        // A `.move` means another rope already has it.
        guard !operation.contains(.move) else { return }
        guard let item = model.items.first(where: { $0.id == dragged.id }) else { return }

        if operation.isEmpty {
            // A file or app flies back. A window let go anywhere but a rope goes back
            // on screen there, unless the drag was cancelled with Escape or let go
            // near its own rope.
            guard item.kind == .window else { return }
            if let event = NSApp.currentEvent, event.type == .keyDown, event.keyCode == 53 { return }
            if let window {
                let local = convert(window.convertPoint(fromScreen: screenPoint), from: nil)
                if isNearRope(local) { return }
            }
            controller?.coordinator.putBack(item, at: screenPoint, raise: true, reason: "dragged off the rope")
            return
        }
        if !NSEvent.modifierFlags.contains(.option) {
            model.remove(item.id)
        }
    }

    // MARK: Dropping onto the rope

    private func cargo(_ info: NSDraggingInfo) -> Cargo {
        if let cache = cargoCache, cache.sequence == info.draggingSequenceNumber { return cache.cargo }
        let cargo: Cargo
        let pasteboard = info.draggingPasteboard
        if let source = info.draggingSource as? RopeView, let item = source.draggedItem {
            cargo = .ropeItem(item, source)
        } else if let urls = pasteboard.readObjects(forClasses: [NSURL.self],
                                                    options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            cargo = .files(urls)
        } else if pasteboard.canReadObject(forClasses: [NSFilePromiseReceiver.self], options: nil) {
            cargo = .promisedFiles
        } else {
            cargo = .nothing
        }
        cargoCache = (info.draggingSequenceNumber, cargo)
        return cargo
    }

    /// The operation to offer, always within what the source allows: macOS refuses a
    /// drop with an operation the source doesn't allow.
    private func operation(for cargo: Cargo, mask: NSDragOperation) -> NSDragOperation {
        func first(_ choices: [NSDragOperation]) -> NSDragOperation {
            choices.first { mask.contains($0) } ?? []
        }
        switch cargo {
        case .ropeItem: return first([.move])
        case .files: return first([.link, .copy, .generic])
        case .promisedFiles: return first([.copy, .generic])
        case .nothing: return []
        }
    }

    private func updateDrop(_ info: NSDraggingInfo) -> NSDragOperation {
        let p = convert(info.draggingLocation, from: nil)
        guard isNearRope(p) else {
            setGap(nil)
            return []
        }
        let cargo = cargo(info)
        let op = operation(for: cargo, mask: info.draggingSourceOperationMask)
        if op.isEmpty {
            setGap(nil)
        } else {
            var isWindow = false
            if case .ropeItem(let item, _) = cargo { isWindow = item.kind == .window }
            setGap(slotsLeft(of: p.x), isWindow: isWindow)
        }
        return op
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        updateDrop(sender)
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        updateDrop(sender)
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        setGap(nil)
    }

    override func draggingEnded(_ sender: NSDraggingInfo) {
        setGap(nil)
        cargoCache = nil
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        defer { setGap(nil) }
        let p = convert(sender.draggingLocation, from: nil)
        let cargo = cargo(sender)
        guard isNearRope(p), !operation(for: cargo, mask: sender.draggingSourceOperationMask).isEmpty else { return false }
        let index = slotsLeft(of: p.x)
        let landing = ropeIndex(nearestX: p.x)

        switch cargo {
        case .ropeItem(let item, let source):
            guard let coordinator = controller?.coordinator else { return false }
            var target = index
            // On the same rope the index is counted among the other items.
            if source === self, let current = model.items.firstIndex(where: { $0.id == item.id }), current < index {
                target -= 1
            }
            coordinator.moveItem(item, from: source, to: self, at: target, landing: landing)
        case .files(let urls):
            for (offset, url) in urls.enumerated() {
                let item = model.hang(Keeper.keep(url), at: index + offset)
                setPlace(item.id, landing)
            }
        case .promisedFiles:
            guard let receivers = sender.draggingPasteboard.readObjects(
                forClasses: [NSFilePromiseReceiver.self], options: nil) as? [NSFilePromiseReceiver] else { return false }
            let folder = Keeper.newDropFolder()
            let counter = Counter()
            for receiver in receivers {
                receiver.receivePromisedFiles(atDestination: folder, options: [:], operationQueue: .main) { [weak self] url, error in
                    MainActor.assumeIsolated {
                        guard let self, error == nil else { return }
                        let item = self.model.hang(url, at: index + counter.value)
                        counter.value += 1
                        self.setPlace(item.id, landing)
                    }
                }
            }
        case .nothing:
            return false
        }
        return true
    }
}

/// A count shared by the callbacks of one drop's promised files.
private final class Counter {
    var value = 0
}
