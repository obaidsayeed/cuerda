import AppKit
import Foundation

/// Watches the screenshot folder and reports each new screenshot, oldest first.
@MainActor
final class ScreenshotWatcher {
    var onScreenshot: ((URL) -> Void)?

    private let launch = Date()
    private var seenPaths = Set<String>()
    private var seenMoments = Set<TimeInterval>()
    private var folder: URL?
    private var source: DispatchSourceFileSystemObject?
    private var pendingScan: DispatchWorkItem?
    /// Changes on every start and stop, so a slow `open` from an old start is ignored.
    private var generation = 0

    private static let extensions: Set<String> = ["png", "jpg", "jpeg", "heic", "tiff", "tif", "gif", "bmp", "pdf"]

    func start() {
        stop()
        let folder = Self.screenshotFolder()
        self.folder = folder
        let generation = self.generation
        let path = folder.path
        // The first look inside the Desktop shows a permission prompt, and `open`
        // blocks until it's answered, so it runs off the main thread.
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let fd = open(path, O_EVTONLY)
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.generation == generation, fd >= 0 else {
                        if fd >= 0 { close(fd) }
                        return
                    }
                    self.watch(fd)
                }
            }
        }
    }

    func stop() {
        generation += 1
        pendingScan?.cancel()
        pendingScan = nil
        source?.cancel()
        source = nil
    }

    private func watch(_ fd: Int32) {
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename], queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.scheduleScan() }
        }
        source.setCancelHandler { close(fd) }
        source.resume()
        self.source = source
    }

    /// Scans 0.6 s after the last event.
    private func scheduleScan() {
        pendingScan?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.scan() }
        }
        pendingScan = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
    }

    private func scan() {
        guard let folder else { return }
        let keys: [URLResourceKey] = [.isRegularFileKey, .creationDateKey]
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) else { return }
        let onDesktop = folder.standardizedFileURL.path == Self.desktop.standardizedFileURL.path

        var found: [(url: URL, created: Date)] = []
        for url in files {
            guard Self.extensions.contains(url.pathExtension.lowercased()),
                  let values = try? url.resourceValues(forKeys: Set(keys)),
                  values.isRegularFile == true,
                  let created = values.creationDate, created > launch,
                  !seenPaths.contains(url.path),
                  !seenMoments.contains(created.timeIntervalSinceReferenceDate)
            else { continue }
            if onDesktop && getxattr(url.path, "com.apple.metadata:kMDItemIsScreenCapture", nil, 0, 0, 0) < 0 {
                continue
            }
            found.append((url, created))
        }
        for shot in found.sorted(by: { $0.created < $1.created }) {
            seenPaths.insert(shot.url.path)
            seenMoments.insert(shot.created.timeIntervalSinceReferenceDate)
            onScreenshot?(shot.url)
        }
    }

    private static var desktop: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop", isDirectory: true)
    }

    /// Where macOS saves screenshots: the folder set in the Screenshot app, if it
    /// exists, or the Desktop.
    private static func screenshotFolder() -> URL {
        let domain = "com.apple.screencapture" as CFString
        CFPreferencesAppSynchronize(domain)
        for key in ["location-screenshot", "location"] {
            guard let value = CFPreferencesCopyAppValue(key as CFString, domain) as? String else { continue }
            let path = (value as NSString).expandingTildeInPath
            var isFolder: ObjCBool = false
            if FileManager.default.fileExists(atPath: path, isDirectory: &isFolder), isFolder.boolValue {
                return URL(fileURLWithPath: path, isDirectory: true)
            }
        }
        return desktop
    }
}
