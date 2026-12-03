import AppKit
import ImageIO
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

/// The pictures items are drawn with, cached per item.
@MainActor
enum Picture {
    private static var cache: [UUID: NSImage] = [:]

    /// A thumbnail for images, the Finder icon for everything else.
    static func of(_ item: RopeItem) -> NSImage {
        if let image = cache[item.id] { return image }
        let image = (item.kind == .image ? thumbnail(item.url) : nil) ?? icon(item.url)
        cache[item.id] = image
        return image
    }

    static func forget(_ id: UUID) {
        cache[id] = nil
    }

    static func icon(_ url: URL) -> NSImage {
        let icon = NSWorkspace.shared.icon(forFile: url.path)
        icon.size = NSSize(width: 128, height: 128)
        return icon
    }

    /// An ImageIO thumbnail at most 320 pixels across, made from the image itself
    /// (not an embedded preview) and turned the right way up.
    private static func thumbnail(_ url: URL) -> NSImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 320,
            kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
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
