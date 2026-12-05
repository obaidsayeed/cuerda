import AppKit
import XCTest
@testable import Cuerda

/// Moving items between ropes, and what happens to their pictures. Each test uses its
/// own rope, saved under its own key, and deletes that key at the end.
@MainActor
final class RopeModelTests: XCTestCase {
    private var ropeIDs: [String] = []
    private let calculator = URL(fileURLWithPath: "/System/Applications/Calculator.app")

    private func makeRope() -> RopeModel {
        let id = "CuerdaTests-\(UUID().uuidString)"
        ropeIDs.append(id)
        return RopeModel(displayID: id)
    }

    override func tearDown() async throws {
        for id in ropeIDs { UserDefaults.standard.removeObject(forKey: "rope.\(id)") }
        ropeIDs = []
        RopeModel.reattach = { WindowControl.reattach($0, appURL: $1) }
    }

    private let textEdit = URL(fileURLWithPath: "/System/Applications/TextEdit.app")

    /// A window card that points at this test process: nothing is moved or shown.
    private func hungWindow(_ id: CGWindowID, title: String = "Notes") -> HungWindow {
        let me = AXUIElementCreateApplication(getpid())
        return HungWindow(element: me, app: me, pid: getpid(), title: title, windowID: id,
                          frame: CGRect(x: 40, y: 60, width: 800, height: 500))
    }

    func testAWindowCardComesBackAfterARestartIfItsWindowIsStillOpen() throws {
        let rope = makeRope()
        let file = rope.hang(calculator, at: 0)
        let card = rope.hang(hungWindow(4242), appURL: textEdit, at: 1)

        var asked: [SavedWindow] = []
        RopeModel.reattach = { saved, appURL in
            asked.append(saved)
            XCTAssertEqual(appURL.path, self.textEdit.path)
            return self.hungWindow(saved.windowID, title: saved.title)
        }
        let restarted = RopeModel(displayID: rope.displayID)

        XCTAssertEqual(restarted.items.map(\.id), [file.id, card.id], "Same items, same order.")
        let window = try XCTUnwrap(restarted.items.last?.window)
        XCTAssertEqual(window.windowID, 4242)
        XCTAssertEqual(window.frame, CGRect(x: 40, y: 60, width: 800, height: 500))
        XCTAssertEqual(asked, [SavedWindow(windowID: 4242, pid: getpid(), title: "Notes",
                                           frame: CGRect(x: 40, y: 60, width: 800, height: 500))])
    }

    func testAWindowCardWhoseWindowClosedDoesNotComeBack() {
        let rope = makeRope()
        let file = rope.hang(calculator, at: 0)
        rope.hang(hungWindow(4243), appURL: textEdit, at: 1)

        RopeModel.reattach = { _, _ in nil }
        let restarted = RopeModel(displayID: rope.displayID)

        XCTAssertEqual(restarted.items.map(\.id), [file.id])
    }

    func testARopeSavedByAnOlderVersionStillLoads() throws {
        let rope = makeRope()
        let id = UUID()
        let old = #"[{"id":"\#(id.uuidString)","path":"\#(calculator.path)","kind":"app"}]"#
        UserDefaults.standard.set(Data(old.utf8), forKey: "rope.\(rope.displayID)")

        let loaded = RopeModel(displayID: rope.displayID)

        XCTAssertEqual(loaded.items.map(\.id), [id])
        XCTAssertEqual(loaded.items.first?.kind, .app)
    }

    func testAnItemMovingToAnotherRopeKeepsItsPicture() throws {
        let from = makeRope(), to = makeRope()
        let item = from.hang(calculator, at: 0)
        defer { Picture.forget(item.id) }
        let picture = NSImage(size: NSSize(width: 40, height: 30))
        Picture.setContent(picture, for: item.id)

        from.remove(item.id, keepingPicture: true)
        to.insert(item, at: 0)

        XCTAssertTrue(from.items.isEmpty)
        XCTAssertEqual(to.items.map(\.id), [item.id])
        XCTAssertTrue(try XCTUnwrap(Picture.content(of: item)) === picture)
    }

    func testAnItemTakenOffForgetsItsPicture() {
        let rope = makeRope()
        let item = rope.hang(calculator, at: 0)
        Picture.setContent(NSImage(size: NSSize(width: 40, height: 30)), for: item.id)

        rope.remove(item.id)

        XCTAssertTrue(rope.items.isEmpty)
        XCTAssertNil(Picture.content(of: item))
    }

    func testAMovedItemReplacesTheSameFileOnTheOtherRopeAndItsPicture() throws {
        let from = makeRope(), to = makeRope()
        let moving = from.hang(calculator, at: 0)
        let already = to.hang(calculator, at: 0)
        defer { Picture.forget(moving.id) }
        Picture.setContent(NSImage(size: NSSize(width: 40, height: 30)), for: already.id)

        from.remove(moving.id, keepingPicture: true)
        to.insert(moving, at: 1)

        XCTAssertEqual(to.items.map(\.id), [moving.id])
        XCTAssertNil(Picture.content(of: already), "The replaced item's picture is let go.")
    }
}
