import AppKit
import ImageIO
import QuickLookThumbnailing
import UniformTypeIdentifiers

/// What kind of thing hangs on the rope. It decides the weight and how it's drawn.
enum ItemKind: String, Codable {
    case app, image, file, window

    /// The kind of a file, from its type. `window` is only for hung windows.
    static func of(_ url: URL) -> ItemKind {
        if url.pathExtension.lowercased() == "app" { return .app }
        let type = (try? url.resourceValues(forKeys: [.contentTypeKey]))?.contentType
            ?? UTType(filenameExtension: url.pathExtension)
        if let type {
            if type.conforms(to: .applicationBundle) { return .app }
            if type.conforms(to: .image) { return .image }
        }
        return .file
    }
}

/// One thing hanging on a rope. It only points at a file, an app or a window.
struct RopeItem {
    let id: UUID
    /// The file or app; for a window, its app's bundle.
    var url: URL
    var kind: ItemKind
    /// Lets the item follow its file when the file moves.
    var bookmark: Data?
    var window: HungWindow?
}

/// The pictures items are drawn with, cached per item: an icon, and a small picture
/// of what is in the item. They are kept in memory only; Cuerda saves no pictures.
@MainActor
enum Picture {
    private static var icons: [UUID: NSImage] = [:]
    private static var contents: [UUID: NSImage] = [:]
    /// Items whose content picture has been made, is being made, or can't be made.
    private static var asked: Set<UUID> = []

    /// Posted when a content picture arrives later, such as a file's Quick Look
    /// picture or a window's. The object is the item's `UUID`.
    static let didChange = Notification.Name("app.cuerda.Cuerda.pictureDidChange")

    /// The biggest a picture is shown, in the small window, in points.
    static let largest = CGSize(width: 272, height: 180)

    /// The Finder icon of the item's file or app. For a window, its app's icon.
    static func icon(of item: RopeItem) -> NSImage {
        if let image = icons[item.id] { return image }
        let image = icon(item.url)
        icons[item.id] = image
        return image
    }

    /// A small picture of what is in the item, or nil while there is none: an image's
    /// thumbnail, a file's first page from Quick Look, or a window as it was when it
    /// was hung. An app has none, and neither has a file Quick Look can't draw.
    static func content(of item: RopeItem) -> NSImage? {
        if let image = contents[item.id] { return image }
        guard !asked.contains(item.id) else { return nil }
        asked.insert(item.id)
        switch item.kind {
        case .image:
            requestThumbnail(id: item.id, url: item.url)
            return nil
        case .file:
            requestQuickLook(id: item.id, url: item.url)
            return nil
        case .app, .window:
            return nil
        }
    }

    /// Sets an item's content picture, such as a window's, taken as it was hung.
    static func setContent(_ image: NSImage, for id: UUID) {
        contents[id] = image
        asked.insert(id)
        NotificationCenter.default.post(name: didChange, object: id)
    }

    static func forget(_ id: UUID) {
        icons[id] = nil
        contents[id] = nil
        asked.remove(id)
    }

    static func icon(_ url: URL) -> NSImage {
        let icon = NSWorkspace.shared.icon(forFile: url.path)
        icon.size = NSSize(width: 128, height: 128)
        return icon
    }

    /// Reads images one at a time, off the main thread, so a big image, or macOS's
    /// prompt for folder access, never stops the rope.
    private static let imageQueue = DispatchQueue(label: "app.cuerda.Cuerda.pictures", qos: .userInitiated)

    /// Makes an image's thumbnail off the main thread, and sets it when it's ready.
    private static func requestThumbnail(id: UUID, url: URL) {
        imageQueue.async {
            let cg = thumbnail(url)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    // The item may have come off the rope while the picture was made.
                    guard let cg, asked.contains(id), contents[id] == nil else { return }
                    setContent(NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height)), for: id)
                }
            }
        }
    }

    /// An ImageIO thumbnail at most 640 pixels across, big enough for the small
    /// window, made from the image itself (not an embedded preview) and turned the
    /// right way up.
    nonisolated static func thumbnail(_ url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 640,
            kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    /// Asks Quick Look for a picture of the file's content, never its icon. Folders,
    /// archives and other files Quick Look can't draw keep their icon.
    private static func requestQuickLook(id: UUID, url: URL) {
        let scale = NSScreen.screens.map(\.backingScaleFactor).max() ?? 2
        let request = QLThumbnailGenerator.Request(fileAt: url, size: largest, scale: scale,
                                                   representationTypes: .thumbnail)
        QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { representation, _ in
            let cg = representation?.cgImage
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    // The item may have come off the rope while the picture was made.
                    guard let cg, asked.contains(id), contents[id] == nil else { return }
                    let size = NSSize(width: CGFloat(cg.width) / scale, height: CGFloat(cg.height) / scale)
                    setContent(NSImage(cgImage: cg, size: size), for: id)
                }
            }
        }
    }
}

/// Opens a file or app from the rope. Windows are put back by `WindowControl` instead.
@MainActor
func openItem(_ item: RopeItem) {
    if item.kind == .app {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.openApplication(at: item.url, configuration: configuration, completionHandler: nil)
    } else {
        NSWorkspace.shared.open(item.url)
    }
}

/// Keeps copies of files that would otherwise vanish: ones in temporary folders,
/// and promised files. Lives in `~/Library/Application Support/Cuerda/Kept`.
enum Keeper {
    static var folder: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return support.appendingPathComponent("Cuerda/Kept", isDirectory: true)
    }

    /// Returns a copy for a file in a temporary folder (such as the floating screenshot
    /// thumbnail's), or the file itself for anything else. The original is never touched.
    static func keep(_ url: URL) -> URL {
        let path = url.standardizedFileURL.path
        let temporary = path.hasPrefix("/var/folders/") || path.hasPrefix("/private/var/folders/")
            || path.contains("/TemporaryItems/")
        guard temporary else { return url }
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            let copy = freeName(for: url.lastPathComponent, in: folder)
            try fm.copyItem(at: url, to: copy)
            return copy
        } catch {
            return url
        }
    }

    /// A new, empty folder for one drop's promised files.
    static func newDropFolder() -> URL {
        let drop = folder.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: drop, withIntermediateDirectories: true)
        return drop
    }

    /// `Name.png`, or `Name 2.png`, `Name 3.png` and so on if that's taken.
    private static func freeName(for name: String, in folder: URL) -> URL {
        let base = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        var n = 1
        while true {
            let candidate = n == 1 ? base : "\(base) \(n)"
            let file = ext.isEmpty ? candidate : "\(candidate).\(ext)"
            let url = folder.appendingPathComponent(file)
            if !FileManager.default.fileExists(atPath: url.path) { return url }
            n += 1
        }
    }
}
