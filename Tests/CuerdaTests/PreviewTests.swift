import AppKit
import XCTest
@testable import Cuerda

/// When the small window opens, changes and closes. The rope checks the pointer 30
/// times a second, so these tests do too.
final class PreviewTimingTests: XCTestCase {
    private let a = UUID()
    private let b = UUID()
    private var timing = PreviewTiming()
    private var now: TimeInterval = 100

    /// Runs the timing for `seconds` and returns what it shows at the end.
    @discardableResult
    private func run(_ seconds: TimeInterval, hit: UUID?, inside: Bool = false, nearRope: Bool = true,
                     blocked: Bool = false) -> UUID? {
        var shown: UUID?
        for _ in 0..<Int((seconds * 30).rounded()) {
            now += 1.0 / 30
            shown = timing.update(now: now, hit: hit, inside: inside, nearRope: nearRope, blocked: blocked)
        }
        return shown
    }

    func testOpensAfterAHalfSecondRest() {
        XCTAssertNil(run(0.4, hit: a))
        XCTAssertEqual(run(0.15, hit: a), a)
    }

    func testASwingingItemThatSlipsFromThePointerStillOpens() {
        // The rope still bounces: the item leaves the pointer for a tenth of a second, twice.
        XCTAssertNil(run(0.2, hit: a))
        XCTAssertNil(run(0.1, hit: nil))
        XCTAssertNil(run(0.1, hit: a))
        XCTAssertNil(run(0.1, hit: nil))
        XCTAssertEqual(run(0.1, hit: a), a)
    }

    func testALongSlipStartsTheRestAgain() {
        XCTAssertNil(run(0.4, hit: a))
        XCTAssertNil(run(0.4, hit: nil))
        XCTAssertNil(run(0.4, hit: a))
        XCTAssertEqual(run(0.15, hit: a), a)
    }

    func testMovingToAnotherItemBeforeItOpensStartsANewRest() {
        XCTAssertNil(run(0.4, hit: a))
        XCTAssertNil(run(0.4, hit: b))
        XCTAssertEqual(run(0.15, hit: b), b)
    }

    func testMovingAlongTheRopeChangesTheWindowAtOnce() {
        XCTAssertEqual(run(0.6, hit: a), a)
        XCTAssertEqual(run(1.0 / 30, hit: b), b)
    }

    func testStaysWhileThePointerIsInTheWindowOrNearTheRope() {
        XCTAssertEqual(run(0.6, hit: a), a)
        XCTAssertEqual(run(2, hit: nil, inside: true, nearRope: false), a)
        XCTAssertEqual(run(2, hit: nil, inside: false, nearRope: true), a)
    }

    func testClosesSoonAfterThePointerLeavesTheRopeAndTheWindow() {
        XCTAssertEqual(run(0.6, hit: a), a)
        XCTAssertEqual(run(0.2, hit: nil, nearRope: false), a)
        XCTAssertNil(run(0.2, hit: nil, nearRope: false))
    }

    func testAPressADragOrAMenuClosesItAndNeedsANewRest() {
        XCTAssertEqual(run(0.6, hit: a), a)
        XCTAssertNil(run(1.0 / 30, hit: a, blocked: true))
        XCTAssertNil(run(0.4, hit: a))
        XCTAssertEqual(run(0.15, hit: a), a)
    }

    func testNeverOpensWithoutAnItemUnderThePointer() {
        XCTAssertNil(run(2, hit: nil, inside: true, nearRope: true))
    }
}

/// Where the small window goes on the screen.
final class PreviewPlacementTests: XCTestCase {
    private let size = CGSize(width: 300, height: 240)
    private let visible = CGRect(x: 0, y: 0, width: 1440, height: 875)

    func testCentredUnderTheItem() {
        let item = CGRect(x: 500, y: 600, width: 64, height: 80)
        let place = PreviewPlacement.place(size: size, under: item, in: visible)
        XCTAssertEqual(place.frame.midX, item.midX, accuracy: 0.001)
        XCTAssertEqual(place.frame.maxY, item.minY - 8, accuracy: 0.001)
        XCTAssertEqual(place.notchX, size.width / 2, accuracy: 0.001)
    }

    func testStaysOnTheScreenAndStillPointsAtTheItem() {
        let left = PreviewPlacement.place(size: size, under: CGRect(x: 10, y: 600, width: 108, height: 68), in: visible)
        XCTAssertEqual(left.frame.minX, 8, accuracy: 0.001)
        XCTAssertEqual(left.notchX, 64 - 8, accuracy: 0.001)

        let right = PreviewPlacement.place(size: size, under: CGRect(x: 1400, y: 600, width: 40, height: 40), in: visible)
        XCTAssertEqual(right.frame.maxX, 1432, accuracy: 0.001)
        XCTAssertEqual(right.notchX, size.width - 24, accuracy: 0.001, "The notch stays clear of the round corner.")
    }

    func testNeverGoesBelowTheScreen() {
        let place = PreviewPlacement.place(size: size, under: CGRect(x: 500, y: 100, width: 64, height: 80), in: visible)
        XCTAssertEqual(place.frame.minY, 8, accuracy: 0.001)
    }

    func testTheOutlineFillsTheWindowWithTheNotchOnTop() {
        let bounds = PreviewContentView.bubblePath(size: size, notchX: 150).bounds
        XCTAssertEqual(bounds.minX, 0, accuracy: 0.5)
        XCTAssertEqual(bounds.minY, 0, accuracy: 0.5)
        XCTAssertEqual(bounds.maxX, size.width, accuracy: 0.5)
        XCTAssertEqual(bounds.maxY, size.height, accuracy: 0.5)
    }
}

/// The words under the picture.
@MainActor
final class PreviewTextTests: XCTestCase {
    func testAWindowSaysWhichAppItIsFrom() {
        let item = RopeItem(id: UUID(), url: URL(fileURLWithPath: "/System/Applications/TextEdit.app"),
                            kind: .window, bookmark: nil, window: nil)
        let text = PreviewText.of(item)
        XCTAssertEqual(text.detail, "Window of TextEdit")
        XCTAssertEqual(text.hint, "Click to show it")
    }

    func testAnAppThatIsNotRunningIsJustAnApp() {
        let item = RopeItem(id: UUID(), url: URL(fileURLWithPath: "/Applications/Not Here.app"),
                            kind: .app, bookmark: nil, window: nil)
        let text = PreviewText.of(item)
        XCTAssertEqual(text.name, "Not Here")
        XCTAssertEqual(text.detail, "App")
        XCTAssertEqual(text.hint, "Click to open")
    }

    func testAFileGivesItsNameAndType() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("CuerdaTests-\(UUID().uuidString).txt")
        try "Lisbon trip".write(to: url, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url) }
        let text = PreviewText.of(RopeItem(id: UUID(), url: url, kind: .file, bookmark: nil, window: nil))
        XCTAssertEqual(text.name, url.lastPathComponent)
        XCTAssertFalse(text.detail.isEmpty)
        XCTAssertNotEqual(text.detail, "File", "macOS names the type, such as \"Plain Text Document\".")
        XCTAssertEqual(text.hint, "Click to open")
    }
}

/// Taking a window's picture calls back once: with the picture, or with nil when the
/// time limit comes first.
@MainActor
final class OnceTests: XCTestCase {
    func testThePictureWinsWhenItComesFirst() {
        var calls: [NSImage?] = []
        let picture = NSImage(size: NSSize(width: 4, height: 4))
        let once = Once { calls.append($0) }
        XCTAssertTrue(once.call(picture))
        XCTAssertFalse(once.call(nil))
        XCTAssertEqual(calls.count, 1)
        XCTAssertTrue(calls.first! === picture)
    }

    func testTheTimeLimitWinsWhenItComesFirst() {
        var calls: [NSImage?] = []
        let once = Once { calls.append($0) }
        XCTAssertTrue(once.call(nil))
        XCTAssertFalse(once.call(NSImage(size: NSSize(width: 4, height: 4))))
        XCTAssertEqual(calls.count, 1)
        XCTAssertNil(calls.first!)
    }
}
