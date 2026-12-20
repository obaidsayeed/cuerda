import XCTest
@testable import Cuerda

/// Who takes a window drag when Tesela, the tiling app, also runs.
final class TilingAppTests: XCTestCase {
    private func takes(tesela: Bool, option: Bool = false, shift: Bool = false, needsShift: Bool = false) -> Bool {
        TilingApp.ropeTakesWindowDrag(teselaRuns: tesela, option: option, shift: shift, teselaNeedsShift: needsShift)
    }

    func testWithoutTeselaTheRopeAlwaysTakesTheWindow() {
        XCTAssertTrue(takes(tesela: false))
        XCTAssertTrue(takes(tesela: false, option: true))
        XCTAssertTrue(takes(tesela: false, shift: true, needsShift: true))
    }

    func testWithTeselaAPlainDragIsForTesela() {
        XCTAssertFalse(takes(tesela: true))
        XCTAssertFalse(takes(tesela: true, shift: true))
    }

    func testWithTeselaOptionGivesTheWindowToTheRope() {
        XCTAssertTrue(takes(tesela: true, option: true))
        XCTAssertTrue(takes(tesela: true, option: true, shift: true, needsShift: true))
    }

    func testWhenTeselaTilesOnlyWithShiftTheRopeTakesADragWithoutShift() {
        XCTAssertTrue(takes(tesela: true, needsShift: true))
        XCTAssertFalse(takes(tesela: true, shift: true, needsShift: true))
    }
}
