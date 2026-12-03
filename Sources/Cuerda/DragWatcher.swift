import AppKit

/// Notices drags anywhere on the Mac: files (from the drag pasteboard) and windows
/// (from the window server). Needs no permission.
@MainActor
final class DragWatcher {
    enum Drag {
        case pasteboard
        case window(DraggedWindow)
    }

    var onBegan: ((Drag) -> Void)?
    /// Runs on every tick of a drag.
    var onMoved: ((Drag) -> Void)?
    /// Runs at release.
    var onEnded: ((Drag) -> Void)?

    private(set) var current: Drag?
    var isDragging: Bool { current != nil }
    var isDraggingWindow: Bool {
        if case .window = current { return true }
        return false
    }

    private var pressedWindow: DraggedWindow?
    /// The drag pasteboard's change count when no drag was under way. Taken at launch
    /// and after every release, never at the press: the monitor may hear about a quick
    /// drag only after it has begun.
    private var baseline: Int
    private var timer: Timer?
    private var monitor: Any?

    private static let promiseTypes = Set(NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) })

    init() {
        baseline = NSPasteboard(name: .drag).changeCount
        monitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
            MainActor.assumeIsolated { self?.pressed(event) }
        }
    }

    /// Called by `RopeView` when one of Cuerda's own ropes starts a drag, which global
    /// monitors don't see.
    func beginInternalDrag() {
        if current == nil { begin(.pasteboard) }
        startTimer()
    }

    private func pressed(_ event: NSEvent) {
        // For events outside the app, this is in screen coordinates.
        pressedWindow = DraggedWindow.under(ScreenSpace.topLeft(event.locationInWindow))
        startTimer()
    }

    private func startTimer() {
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func tick() {
        if current == nil {
            let pasteboard = NSPasteboard(name: .drag)
            if pasteboard.changeCount != baseline, let types = pasteboard.types,
               types.contains(.fileURL) || types.contains(where: { Self.promiseTypes.contains($0) }) {
                begin(.pasteboard)
            } else if var window = pressedWindow {
                let moved = window.hasMoved()
                pressedWindow = window
                if moved { begin(.window(window)) }
            }
        }
        if let current { onMoved?(current) }
        if NSEvent.pressedMouseButtons & 1 == 0 { released() }
    }

    private func begin(_ drag: Drag) {
        current = drag
        onBegan?(drag)
    }

    private func released() {
        timer?.invalidate()
        timer = nil
        pressedWindow = nil
        baseline = NSPasteboard(name: .drag).changeCount
        if let drag = current {
            current = nil
            onEnded?(drag)
        }
    }
}
