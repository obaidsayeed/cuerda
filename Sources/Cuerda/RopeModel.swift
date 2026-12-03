import AppKit
import ApplicationServices

/// What hangs on one rope, in order, and saving it. Windows are never saved.
@MainActor
final class RopeModel {
    let displayID: String
    private(set) var items: [RopeItem] = []
    /// Runs after every change.
    var onChange: (() -> Void)?

    private var key: String { "rope.\(displayID)" }

    /// The saved form of one file or app.
    private struct Saved: Codable {
        let id: UUID
        let path: String
        let kind: ItemKind
        let bookmark: Data?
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

    func remove(_ id: UUID) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        windowLog.notice("remove: \(self.items[i].kind.rawValue, privacy: .public) '\(self.items[i].window?.title ?? self.items[i].url.lastPathComponent, privacy: .public)'")
        items.remove(at: i)
        Picture.forget(id)
        changed()
    }

    /// Removes every card for one window.
    func removeCards(for element: AXUIElement) {
        let before = items.count
        items.removeAll { item in
            guard let w = item.window, CFEqual(w.element, element) else { return false }
            windowLog.notice("removeCards: removing '\(w.title, privacy: .public)'")
            Picture.forget(item.id)
            return true
        }
        if items.count != before { changed() }
    }

    /// Lets go of windows that are no longer hung and files that are gone. Files that
    /// moved are followed; files on a drive that isn't mounted stay until it's back.
    func prune() {
        let fm = FileManager.default
        let canCheckWindows = WindowControl.isAllowed(ask: false)
        var didChange = false
        var kept: [RopeItem] = []
        for var item in items {
            if item.kind == .window {
                if let w = item.window, canCheckWindows, !WindowControl.isStillHung(w) {
                    windowLog.notice("prune: removing card '\(w.title, privacy: .public)'")
                    Picture.forget(item.id)
                    didChange = true
                } else {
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
        }
    }

    // MARK: Helpers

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
        let saved = items.compactMap { item -> Saved? in
            item.kind == .window ? nil : Saved(id: item.id, path: item.url.path, kind: item.kind, bookmark: item.bookmark)
        }
        if let data = try? JSONEncoder().encode(saved) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }

    private func load() {
        guard let data = UserDefaults.standard.data(forKey: key),
              let saved = try? JSONDecoder().decode([Saved].self, from: data) else { return }
        items = saved.compactMap { s in
            guard s.kind != .window else { return nil }
            return RopeItem(id: s.id, url: URL(fileURLWithPath: s.path), kind: s.kind, bookmark: s.bookmark, window: nil)
        }
    }
}
