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
