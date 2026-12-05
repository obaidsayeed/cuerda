import XCTest
@testable import Cuerda

/// What Cuerda decides about a hung window: whether its card stays, and how a click
/// shows it.
final class WindowStateTests: XCTestCase {
    private let saved = CGRect(x: 100, y: 120, width: 900, height: 600)

    private func state(running: Bool = true, _ minimized: WindowState.Minimized,
                       bounds: CGRect? = CGRect(x: 300, y: 200, width: 900, height: 600),
                       stageManager: Bool = false) -> WindowState {
        WindowState.decide(appRunning: running, minimized: minimized, bounds: bounds,
                           saved: saved, stageManager: stageManager)
    }

    func testAClosedWindowOrAQuitAppIsGone() {
        XCTAssertEqual(state(.invalid), .gone)
        XCTAssertEqual(state(running: false, .no), .gone)
        XCTAssertEqual(state(running: false, .failed), .gone)
    }

    func testABusyAppChangesNothing() {
        XCTAssertEqual(state(.failed), .unknown)
        XCTAssertEqual(state(.no, bounds: nil), .unknown)
    }

    func testAMinimizedWindowIsMinimized() {
        XCTAssertEqual(state(.yes), .minimized)
        XCTAssertEqual(state(.yes, stageManager: true), .minimized)
    }

    func testAWindowBackOnTheScreenKeepsItsCardAndItsNewFrame() {
        let now = CGRect(x: 300, y: 200, width: 900, height: 600)
        XCTAssertEqual(state(.no, bounds: now), .onScreen(now))
    }

    func testStageManagerThumbnailIsSetAside() {
        let thumbnail = CGRect(x: 10, y: 300, width: 160, height: 110)
        XCTAssertEqual(state(.no, bounds: thumbnail, stageManager: true), .setAside)
    }

    /// The user made the window small while it was on the screen. Cuerda can't tell
    /// it from a set-aside window, so a click must not move it.
    func testAWindowMadeSmallIsNeverMovedByAClickOrATakeOff() {
        let small = CGRect(x: 300, y: 200, width: 400, height: 250)
        let read = state(.no, bounds: small, stageManager: true)
        XCTAssertEqual(read, .setAside)
        XCTAssertEqual(ShowPlan.decide(read, hasDropPoint: false), .unminimizeInPlace)
    }

    func testASmallWindowIsOnTheScreenWhenStageManagerIsOff() {
        let small = CGRect(x: 10, y: 300, width: 160, height: 110)
        XCTAssertEqual(state(.no, bounds: small, stageManager: false), .onScreen(small))
    }

    func testSetAsideNeedsBothSidesUnderHalf() {
        XCTAssertTrue(WindowState.isSetAside(CGRect(x: 0, y: 0, width: 449, height: 299), saved: saved))
        XCTAssertFalse(WindowState.isSetAside(CGRect(x: 0, y: 0, width: 449, height: 600), saved: saved))
        XCTAssertFalse(WindowState.isSetAside(CGRect(x: 0, y: 0, width: 900, height: 299), saved: saved))
    }

    func testAClickOnlyBringsForwardAWindowThatIsOnTheScreen() {
        XCTAssertEqual(ShowPlan.decide(.onScreen(saved), hasDropPoint: false), .bringForward)
    }

    func testAClickPutsBackAMinimizedWindow() {
        XCTAssertEqual(ShowPlan.decide(.minimized, hasDropPoint: false), .place)
    }

    func testABusyAppIsNeverMovedByAClick() {
        XCTAssertEqual(ShowPlan.decide(.unknown, hasDropPoint: false), .unminimizeInPlace)
    }

    func testADropAlwaysPlacesTheWindowUnderThePoint() {
        XCTAssertEqual(ShowPlan.decide(.onScreen(saved), hasDropPoint: true), .place)
        XCTAssertEqual(ShowPlan.decide(.minimized, hasDropPoint: true), .place)
        XCTAssertEqual(ShowPlan.decide(.setAside, hasDropPoint: true), .place)
        XCTAssertEqual(ShowPlan.decide(.unknown, hasDropPoint: true), .place)
    }

    func testAGoneWindowIsNotShown() {
        XCTAssertEqual(ShowPlan.decide(.gone, hasDropPoint: false), .nothing)
        XCTAssertEqual(ShowPlan.decide(.gone, hasDropPoint: true), .nothing)
    }
}
