import AppKit
import ApplicationServices

/// The saved form of a window's card. A window keeps its number only while it is
/// open, and its app keeps its process ID only while it runs.
struct SavedWindow: Codable, Equatable {
    let windowID: CGWindowID
    let pid: pid_t
    let title: String
    let frame: CGRect
}

/// What hangs on one rope, in order, and saving it. A window's card is saved too,
/// and comes back after Cuerda restarts if its window is still open.
@MainActor
final class RopeModel {
    let displayID: String
    private(set) var items: [RopeItem] = []
    /// Runs after every change.
    var onChange: (() -> Void)?

    /// Finds a saved window again, from its card and its app's bundle. Tests replace it.
    static var reattach: (SavedWindow, URL) -> HungWindow? = { WindowControl.reattach($0, appURL: $1) }

    private var key: String { "rope.\(displayID)" }

    /// The saved form of one item. `window` is nil for a file or app, and in ropes
    /// saved by older versions.
    private struct Saved: Codable {
        let id: UUID
        let path: String
        let kind: ItemKind
        let bookmark: Data?
        var window: SavedWindow?
    }

    init(displayID: String) {
        self.displayID = displayID
        load()
    }

    // MARK: Changes

    /// Hangs a file or app at `index`. If it already hangs here, it moves there instead.
    @discardableResult
    func hang(_ url: URL, at index: Int) -> RopeItem {
        let url = url.standardizedFileURL
        if let existing = items.firstIndex(where: { $0.kind != .window && $0.url == url }) {
            // The index counted the item itself, so one past it means one less.
            let item = items.remove(at: existing)
            let target = index > existing ? index - 1 : index
            items.insert(item, at: clampedIndex(target))
            changed()
            return item
        }
        let bookmark = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        let item = RopeItem(id: UUID(), url: url, kind: ItemKind.of(url), bookmark: bookmark, window: nil)
        items.insert(item, at: clampedIndex(index))
        changed()
        return item
    }

    /// Hangs a minimized window's card at `index`.
    @discardableResult
    func hang(_ window: HungWindow, appURL: URL, at index: Int) -> RopeItem {
        let item = RopeItem(id: UUID(), url: appURL, kind: .window, bookmark: nil, window: window)
        items.insert(item, at: clampedIndex(index))
        changed()
        return item
    }

    /// Inserts an item that comes from another rope.
    func insert(_ item: RopeItem, at index: Int) {
        var target = index
        for (i, other) in items.enumerated().reversed() {
            let same = other.id == item.id || (item.kind != .window && other.kind != .window && other.url == item.url)
            if same {
                items.remove(at: i)
                if other.id != item.id { Picture.forget(other.id) }
                if i < target { target -= 1 }
            }
        }
        items.insert(item, at: clampedIndex(target))
        changed()
    }

    /// Moves an item; `index` is counted among the other items.
    func move(_ id: UUID, to index: Int) {
        guard let from = items.firstIndex(where: { $0.id == id }) else { return }
        let item = items.remove(at: from)
        items.insert(item, at: clampedIndex(index))
        changed()
    }

    /// Takes an item off this rope. An item moving to another rope keeps its picture:
    /// a minimized window can't be pictured again.
    func remove(_ id: UUID, keepingPicture: Bool = false) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        windowLog.notice("remove: \(self.items[i].kind.rawValue, privacy: .public) '\(self.items[i].window?.title ?? self.items[i].url.lastPathComponent, privacy: .private(mask: .hash))'\(keepingPicture ? " (moving to another rope)" : "", privacy: .public)")
        items.remove(at: i)
        if !keepingPicture { Picture.forget(id) }
        changed()
    }

    /// Removes every card for one window.
    func removeCards(for element: AXUIElement) {
        let before = items.count
        items.removeAll { item in
            guard let w = item.window, CFEqual(w.element, element) else { return false }
            windowLog.notice("removeCards: removing '\(w.title, privacy: .private(mask: .hash))'")
            Picture.forget(item.id)
            return true
        }
        if items.count != before { changed() }
    }

    /// Lets go of windows that are closed and files that are gone. A window that is
    /// back on the screen keeps its card, and Cuerda notes where it is now. Files that
    /// moved are followed; files on a drive that isn't mounted stay until it's back.
    func prune() {
        let fm = FileManager.default
        let canCheckWindows = WindowControl.isAllowed(ask: false)
        var didChange = false
        var framesMoved = false
        var kept: [RopeItem] = []
        for var item in items {
            if item.kind == .window {
                guard let w = item.window, canCheckWindows else {
                    kept.append(item)
                    continue
                }
                switch WindowControl.state(of: w) {
                case .gone:
                    windowLog.notice("prune: removing card '\(w.title, privacy: .private(mask: .hash))': the window closed or its app quit")
                    Picture.forget(item.id)
                    didChange = true
                case .onScreen(let frame):
                    if frame != w.frame {
                        item.window?.frame = frame
                        framesMoved = true
                    }
                    // Its picture wasn't ready in time when it was hung: take it now.
                    if Picture.content(of: item) == nil { takePicture(of: item.id, window: w.windowID) }
                    kept.append(item)
                case .minimized, .setAside, .unknown:
                    kept.append(item)
                }
                continue
            }
            if fm.fileExists(atPath: item.url.path) {
                kept.append(item)
                continue
            }
            if let moved = follow(item.bookmark) {
                item.url = moved
                Picture.forget(item.id)
                kept.append(item)
                didChange = true
                continue
            }
            if isOnUnmountedVolume(item.url) {
                kept.append(item)
                continue
            }
            Picture.forget(item.id)
            didChange = true
        }
        windowLog.notice("prune: \(self.items.count, privacy: .public) items before, \(kept.count, privacy: .public) after, windows checked \(canCheckWindows, privacy: .public)")
        if didChange {
            items = kept
            changed()
        } else if framesMoved {
            // Only where windows go back to changed: nothing to redraw.
            items = kept
            save()
        }
    }

    // MARK: Helpers

    /// Takes a picture of a card's window, while the window is on the screen.
    private func takePicture(of id: UUID, window: CGWindowID) {
        WindowPicture.capture(window, timeout: 2) { [weak self] picture in
            // The card may have come off, or got a picture, while this one was taken.
            guard let self, let picture, let item = self.items.first(where: { $0.id == id }),
                  Picture.content(of: item) == nil
            else { return }
            Picture.setContent(picture, for: id)
        }
    }

    private func clampedIndex(_ index: Int) -> Int {
        min(max(index, 0), items.count)
    }

    private func follow(_ bookmark: Data?) -> URL? {
        guard let bookmark else { return nil }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting],
                                 relativeTo: nil, bookmarkDataIsStale: &stale),
              FileManager.default.fileExists(atPath: url.path)
        else { return nil }
        return url.standardizedFileURL
    }

    /// Whether the path is on `/Volumes/<name>` and that volume isn't mounted now.
    private func isOnUnmountedVolume(_ url: URL) -> Bool {
        let parts = url.path.split(separator: "/", omittingEmptySubsequences: true)
        guard parts.count >= 2, parts[0] == "Volumes" else { return false }
        return !FileManager.default.fileExists(atPath: "/Volumes/\(parts[1])")
    }

    private func changed() {
        save()
        onChange?()
    }

    private func save() {
        let saved = items.map { item in
            Saved(id: item.id, path: item.url.path, kind: item.kind, bookmark: item.bookmark,
                  window: item.window.map { SavedWindow(windowID: $0.windowID, pid: $0.pid, title: $0.title, frame: $0.frame) })
        }
        if let data = try? JSONEncoder().encode(saved) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }

    /// Files and apps come back as they were saved; prune checks them later. A window's
    /// card comes back only if its window is still open.
    private func load() {
        guard let data = UserDefaults.standard.data(forKey: key),
              let saved = try? JSONDecoder().decode([Saved].self, from: data) else { return }
        var windowsBack = 0, windowsGone = 0
        items = saved.compactMap { s in
            let url = URL(fileURLWithPath: s.path)
            guard s.kind == .window else {
                return RopeItem(id: s.id, url: url, kind: s.kind, bookmark: s.bookmark, window: nil)
            }
            guard let card = s.window, let window = Self.reattach(card, url) else {
                windowsGone += 1
                return nil
            }
            windowsBack += 1
            return RopeItem(id: s.id, url: url, kind: .window, bookmark: nil, window: window)
        }
        if windowsBack + windowsGone > 0 {
            windowLog.notice("load: \(windowsBack, privacy: .public) window cards back on rope \(self.displayID, privacy: .public), \(windowsGone, privacy: .public) gone")
        }
    }
}
