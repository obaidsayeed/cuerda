import AppKit

/// When the small window opens, changes and closes. It has no AppKit in it, so it
/// can be tested.
struct PreviewTiming {
    /// How long the pointer rests on an item before its small window opens.
    static let rest: TimeInterval = 0.5
    /// How long the pointer can be off a swinging item without starting the rest again.
    static let slip: TimeInterval = 0.25
    /// How long the small window stays after the pointer leaves the rope and the window.
    static let linger: TimeInterval = 0.3

    /// The item whose small window shows, if any.
    private(set) var shown: UUID?
    private var resting: UUID?
    private var restSince: TimeInterval = 0
    private var slippedAt: TimeInterval?
    private var leftAt: TimeInterval?

    /// One look at the pointer, and the item whose small window must show now.
    /// - `hit`: the item under the pointer, never one under the small window.
    /// - `inside`: whether the pointer is in the small window.
    /// - `nearRope`: whether the pointer is near the hanging rope.
    /// - `blocked`: a press, a drag, a menu or the rope going up stops small windows.
    @discardableResult
    mutating func update(now: TimeInterval, hit: UUID?, inside: Bool, nearRope: Bool, blocked: Bool) -> UUID? {
        if blocked {
            reset()
            return nil
        }

        // Follow the item the pointer rests on, through short slips off a swinging item.
        if let hit {
            if hit != resting {
                resting = hit
                restSince = now
            }
            slippedAt = nil
        } else if resting != nil {
            if let slipped = slippedAt {
                if now - slipped > Self.slip {
                    resting = nil
                    slippedAt = nil
                }
            } else {
                slippedAt = now
            }
        }

        if let current = shown {
            if let hit, hit != current {
                // Moving along the rope changes the small window at once.
                shown = hit
                leftAt = nil
            } else if hit != nil || inside || nearRope {
                leftAt = nil
            } else if let left = leftAt {
                if now - left >= Self.linger {
                    shown = nil
                    leftAt = nil
                }
            } else {
                leftAt = now
            }
        } else if let hit, hit == resting, now - restSince >= Self.rest {
            shown = hit
        }
        return shown
    }

    /// Forgets everything, as when the rope goes up.
    mutating func reset() {
        self = PreviewTiming()
    }
}

/// Where the small window goes. AppKit screen coordinates (y up).
enum PreviewPlacement {
    /// Centred under the item, `gap` below it, inside `visible`, with the notch
    /// pointing at the item. Returns the frame and the notch's distance from the
    /// window's left edge.
    static func place(size: CGSize, under item: CGRect, in visible: CGRect,
                      gap: CGFloat = 8, margin: CGFloat = 8) -> (frame: CGRect, notchX: CGFloat) {
        var x = item.midX - size.width / 2
        x = min(max(x, visible.minX + margin), visible.maxX - margin - size.width)
        let y = max(item.minY - gap - size.height, visible.minY + margin)
        let frame = CGRect(x: x, y: y, width: size.width, height: size.height)
        let notchX = min(max(item.midX - x, 24), size.width - 24)
        return (frame, notchX)
    }
}

/// The words under the picture in the small window.
struct PreviewText: Equatable {
    let name: String
    let detail: String
    let hint: String

    @MainActor
    static func of(_ item: RopeItem) -> PreviewText {
        switch item.kind {
        case .window:
            return PreviewText(name: RopeView.cardTitle(item), detail: "Window of \(appName(item.url))",
                               hint: "Click to show it")
        case .app:
            return PreviewText(name: appName(item.url), detail: appDetail(item.url), hint: "Click to open")
        case .file, .image:
            let name = FileManager.default.displayName(atPath: item.url.path)
            let type = (try? item.url.resourceValues(forKeys: [.localizedTypeDescriptionKey]))?.localizedTypeDescription
            return PreviewText(name: name, detail: type ?? "File", hint: "Click to open")
        }
    }

    /// An app's name, without ".app".
    static func appName(_ url: URL) -> String {
        let name = FileManager.default.displayName(atPath: url.path)
        return name.hasSuffix(".app") ? String(name.dropLast(4)) : name
    }

    /// "App", or how many of its windows are open when it's running.
    @MainActor
    static func appDetail(_ url: URL) -> String {
        guard let app = runningApp(url) else { return "App" }
        switch openWindows(of: app.processIdentifier).count {
        case 0: return "App, open"
        case 1: return "App, 1 window open"
        case let n: return "App, \(n) windows open"
        }
    }

    /// The running copy of the app at `url`, if there is one.
    @MainActor
    static func runningApp(_ url: URL) -> NSRunningApplication? {
        let wanted = url.standardizedFileURL
        return NSWorkspace.shared.runningApplications.first { $0.bundleURL?.standardizedFileURL == wanted }
    }

    /// An app's ordinary windows on the screen, frontmost first, from the window
    /// server's list. Needs no permission.
    static func openWindows(of pid: pid_t) -> [CGWindowID] {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else { return [] }
        return list.compactMap { info in
            guard (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == pid,
                  (info[kCGWindowLayer as String] as? NSNumber)?.intValue == 0,
                  ((info[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 0) > 0
            else { return nil }
            return (info[kCGWindowNumber as String] as? NSNumber)?.uint32Value
        }
    }
}

/// The small window under an item: a picture of what is in it, its name, and what a
/// click does. It never takes the keyboard. A click on it opens the item, as a
/// click on the item does.
final class PreviewPanel: NSPanel {
    static let size = CGSize(width: 300,
                             height: PreviewContentView.notch + 8 + PreviewContentView.pictureHeight + 44)

    let content: PreviewContentView
    private let effect = NSVisualEffectView()

    init() {
        let frame = CGRect(origin: .zero, size: Self.size)
        content = PreviewContentView(frame: frame)
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        // Above the rope's strip.
        level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        hidesOnDeactivate = false
        isMovable = false
        isReleasedWhenClosed = false

        let container = NSView(frame: frame)
        effect.frame = container.bounds
        effect.autoresizingMask = [.width, .height]
        effect.material = .popover
        effect.blendingMode = .behindWindow
        effect.state = .active
        container.addSubview(effect)
        content.frame = container.bounds
        content.autoresizingMask = [.width, .height]
        container.addSubview(content)
        contentView = container
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    /// Shows an item, with the notch `notchX` points from the left edge.
    func show(_ item: RopeItem, notchX: CGFloat) {
        content.show(item, notchX: notchX)
        effect.maskImage = PreviewContentView.bubbleImage(size: Self.size, notchX: notchX)
        invalidateShadow()
    }

    /// Points the notch at `notchX` again, as when the item moves. Keeps what it shows.
    func moveNotch(to notchX: CGFloat) {
        guard abs(notchX - content.notchX) > 0.5 else { return }
        content.notchX = notchX
        effect.maskImage = PreviewContentView.bubbleImage(size: Self.size, notchX: notchX)
        invalidateShadow()
    }

    /// The bubble, in screen coordinates: the frame without the clear band beside the
    /// notch. A click in that band goes through to the rope under it.
    var bubbleFrame: NSRect {
        var bubble = frame
        bubble.size.height -= PreviewContentView.notch
        return bubble
    }
}

/// Draws the small window's picture and words, and takes its clicks.
final class PreviewContentView: NSView {
    static let notch: CGFloat = 8
    static let pictureHeight: CGFloat = 180

    private(set) var item: RopeItem?
    private var text = PreviewText(name: "", detail: "", hint: "")
    fileprivate var notchX: CGFloat = 150 {
        didSet { needsDisplay = true }
    }
    private var pressed = false
    var onClick: (() -> Void)?

    /// A picture of an open app's front window, when Cuerda may take one.
    var appWindow: NSImage? {
        didSet { needsDisplay = true }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        NotificationCenter.default.addObserver(self, selector: #selector(pictureChanged(_:)),
                                               name: Picture.didChange, object: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("PreviewContentView is never loaded from a nib")
    }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func show(_ item: RopeItem, notchX: CGFloat) {
        self.item = item
        text = PreviewText.of(item)
        self.notchX = notchX
        appWindow = nil
        pressed = false
        needsDisplay = true
    }

    @objc private func pictureChanged(_ note: Notification) {
        if let id = note.object as? UUID, id == item?.id { needsDisplay = true }
    }

    private var pictureArea: CGRect {
        CGRect(x: 8, y: Self.notch + 8, width: bounds.width - 16, height: Self.pictureHeight)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let item else { return }
        let area = pictureArea
        let well = NSBezierPath(roundedRect: area, xRadius: 7, yRadius: 7)
        NSColor.quaternaryLabelColor.setFill()
        well.fill()

        NSGraphicsContext.saveGraphicsState()
        well.addClip()
        drawPicture(of: item, in: area.insetBy(dx: 6, dy: 6))
        NSGraphicsContext.restoreGraphicsState()
        if pressed {
            NSColor.black.withAlphaComponent(0.08).setFill()
            well.fill()
        }

        drawWords(top: area.maxY + 6)

        NSColor.separatorColor.setStroke()
        let edge = Self.bubblePath(size: bounds.size, notchX: notchX, inset: 0.25)
        edge.lineWidth = 0.5
        edge.stroke()
    }

    private func drawPicture(of item: RopeItem, in box: CGRect) {
        func centred(_ size: CGSize) -> CGRect {
            CGRect(x: box.midX - size.width / 2, y: box.midY - size.height / 2, width: size.width, height: size.height)
        }
        if let picture = appWindow {
            let size = RopeView.fit(picture.size, in: box.size) ?? box.size
            RopeView.drawWindowPicture(picture, in: centred(size), radius: 6, shadow: true)
        } else if let picture = Picture.content(of: item) {
            let size = RopeView.fit(picture.size, in: box.size) ?? box.size
            RopeView.drawBody(of: item, in: centred(size), cornerScale: 2)
        } else if item.kind == .window {
            // The card, half as big again: its icon and title are laid out for its own size.
            let scale: CGFloat = 1.5
            let size = RopeView.cardSize
            let frame = centred(CGSize(width: size.width * scale, height: size.height * scale))
            guard let context = NSGraphicsContext.current?.cgContext else { return }
            context.saveGState()
            context.translateBy(x: frame.minX, y: frame.minY)
            context.scaleBy(x: scale, y: scale)
            RopeView.drawCard(title: RopeView.cardTitle(item), icon: Picture.icon(of: item),
                              in: CGRect(origin: .zero, size: size), shadow: true)
            context.restoreGState()
        } else {
            RopeView.drawIcon(Picture.icon(of: item), in: centred(CGSize(width: 96, height: 96)))
        }
    }

    private func drawWords(top: CGFloat) {
        let tail = NSMutableParagraphStyle()
        tail.lineBreakMode = .byTruncatingTail

        let hint = NSAttributedString(string: text.hint, attributes: [
            .font: NSFont.systemFont(ofSize: 11.5, weight: .semibold),
            .foregroundColor: NSColor.controlAccentColor,
        ])
        let hintSize = hint.size()
        let hintRect = CGRect(x: bounds.width - 12 - hintSize.width, y: top + (32 - hintSize.height) / 2,
                              width: hintSize.width, height: hintSize.height)
        hint.draw(in: hintRect)

        let width = max(hintRect.minX - 10 - 12, 40)
        let name = NSAttributedString(string: text.name, attributes: [
            .font: NSFont.systemFont(ofSize: 12.5, weight: .semibold),
            .foregroundColor: NSColor.labelColor,
            .paragraphStyle: tail,
        ])
        name.draw(with: CGRect(x: 12, y: top, width: width, height: 16),
                  options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        let detail = NSAttributedString(string: text.detail, attributes: [
            .font: NSFont.systemFont(ofSize: 11.5),
            .foregroundColor: NSColor.secondaryLabelColor,
            .paragraphStyle: tail,
        ])
        detail.draw(with: CGRect(x: 12, y: top + 16, width: width, height: 15),
                    options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }

    // MARK: Clicks

    override func mouseDown(with event: NSEvent) {
        pressed = true
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        if inside != pressed {
            pressed = inside
            needsDisplay = true
        }
    }

    override func mouseUp(with event: NSEvent) {
        let wasPressed = pressed
        pressed = false
        needsDisplay = true
        if wasPressed && bounds.contains(convert(event.locationInWindow, from: nil)) { onClick?() }
    }

    // MARK: Shape

    /// The outline: a rounded rectangle with a notch on top at `notchX`. Flipped
    /// coordinates.
    static func bubblePath(size: CGSize, notchX: CGFloat, inset: CGFloat = 0) -> NSBezierPath {
        let left = inset, right = size.width - inset, top = notch + inset, bottom = size.height - inset
        let radius: CGFloat = 12, half: CGFloat = 9
        let path = NSBezierPath()
        path.move(to: CGPoint(x: left + radius, y: top))
        path.line(to: CGPoint(x: notchX - half, y: top))
        path.line(to: CGPoint(x: notchX, y: inset))
        path.line(to: CGPoint(x: notchX + half, y: top))
        path.line(to: CGPoint(x: right - radius, y: top))
        path.appendArc(from: CGPoint(x: right, y: top), to: CGPoint(x: right, y: top + radius), radius: radius)
        path.line(to: CGPoint(x: right, y: bottom - radius))
        path.appendArc(from: CGPoint(x: right, y: bottom), to: CGPoint(x: right - radius, y: bottom), radius: radius)
        path.line(to: CGPoint(x: left + radius, y: bottom))
        path.appendArc(from: CGPoint(x: left, y: bottom), to: CGPoint(x: left, y: bottom - radius), radius: radius)
        path.line(to: CGPoint(x: left, y: top + radius))
        path.appendArc(from: CGPoint(x: left, y: top), to: CGPoint(x: left + radius, y: top), radius: radius)
        path.close()
        return path
    }

    /// The outline as a mask for the blurred background.
    static func bubbleImage(size: CGSize, notchX: CGFloat) -> NSImage {
        NSImage(size: size, flipped: true) { _ in
            NSColor.black.setFill()
            bubblePath(size: size, notchX: notchX).fill()
            return true
        }
    }
}
