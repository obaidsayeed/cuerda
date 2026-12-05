import AppKit
import XCTest
@testable import Cuerda

/// The pictures items show on the rope: their size, and what Quick Look gives.
@MainActor
final class PictureTests: XCTestCase {
    private var folder: URL!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("CuerdaTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
    }

    func testFitKeepsTheShapeInsideTheBox() {
        let box = RopeView.pictureBox
        XCTAssertEqual(RopeView.fit(CGSize(width: 1000, height: 500), in: box), CGSize(width: 108, height: 54))
        XCTAssertEqual(RopeView.fit(CGSize(width: 279, height: 360), in: box), CGSize(width: 62, height: 80))
        XCTAssertEqual(RopeView.fit(CGSize(width: 1440, height: 900), in: RopeView.windowBox), CGSize(width: 128, height: 80))
        XCTAssertNil(RopeView.fit(.zero, in: box))
    }

    func testAWindowPictureIsMadeSmallerToFitButNeverBigger() {
        let box = WindowPicture.maxPixels
        XCTAssertEqual(WindowPicture.fitted(CGSize(width: 2880, height: 1800), in: box), CGSize(width: 640, height: 400))
        XCTAssertEqual(WindowPicture.fitted(CGSize(width: 1000, height: 1600), in: box), CGSize(width: 250, height: 400))
        XCTAssertEqual(WindowPicture.fitted(CGSize(width: 300, height: 200), in: box), CGSize(width: 300, height: 200))
        XCTAssertEqual(WindowPicture.fitted(.zero, in: box), CGSize(width: 1, height: 1))
    }

    func testFitNeverMakesASideThinnerThan8Points() {
        XCTAssertEqual(RopeView.fit(CGSize(width: 10_000, height: 10), in: RopeView.pictureBox), CGSize(width: 108, height: 8))
    }

    func testAPDFShowsItsFirstPage() async throws {
        let pdf = folder.appendingPathComponent("Flights.pdf")
        try makePDF(at: pdf)
        let item = RopeItem(id: UUID(), url: pdf, kind: .file, bookmark: nil, window: nil)
        defer { Picture.forget(item.id) }

        let arrived = expectation(forNotification: Picture.didChange, object: nil) { note in
            note.object as? UUID == item.id
        }
        XCTAssertNil(Picture.content(of: item), "The picture comes later, from Quick Look.")
        await fulfillment(of: [arrived], timeout: 15)

        let picture = try XCTUnwrap(Picture.content(of: item))
        XCTAssertLessThan(picture.size.width, picture.size.height, "A portrait page.")
        XCTAssertLessThanOrEqual(picture.size.width, Picture.largest.width + 0.5)
        XCTAssertLessThanOrEqual(picture.size.height, Picture.largest.height + 0.5)
    }

    func testAFolderKeepsItsIcon() async throws {
        let inner = folder.appendingPathComponent("Trip", isDirectory: true)
        try FileManager.default.createDirectory(at: inner, withIntermediateDirectories: true)
        let item = RopeItem(id: UUID(), url: inner, kind: .file, bookmark: nil, window: nil)
        defer { Picture.forget(item.id) }

        let arrived = expectation(forNotification: Picture.didChange, object: nil) { note in
            note.object as? UUID == item.id
        }
        arrived.isInverted = true
        XCTAssertNil(Picture.content(of: item))
        await fulfillment(of: [arrived], timeout: 4)
        XCTAssertNil(Picture.content(of: item), "Quick Look has no picture of a folder's content.")
        XCTAssertGreaterThan(Picture.icon(of: item).size.width, 0)
    }

    func testAnAppHasNoContentPicture() {
        let item = RopeItem(id: UUID(), url: URL(fileURLWithPath: "/System/Applications/Calculator.app"),
                            kind: .app, bookmark: nil, window: nil)
        defer { Picture.forget(item.id) }
        XCTAssertNil(Picture.content(of: item))
    }

    func testAWindowShowsThePictureItWasGiven() throws {
        let item = RopeItem(id: UUID(), url: URL(fileURLWithPath: "/System/Applications/TextEdit.app"),
                            kind: .window, bookmark: nil, window: nil)
        defer { Picture.forget(item.id) }
        XCTAssertNil(Picture.content(of: item))
        let picture = NSImage(size: NSSize(width: 500, height: 330))
        Picture.setContent(picture, for: item.id)
        XCTAssertTrue(try XCTUnwrap(Picture.content(of: item)) === picture)
        Picture.forget(item.id)
        XCTAssertNil(Picture.content(of: item))
    }

    func testAnImageGetsItsPictureOffTheMainThread() async throws {
        let png = folder.appendingPathComponent("Beach.png")
        try makePNG(at: png, width: 1500, height: 1000)
        let item = RopeItem(id: UUID(), url: png, kind: .image, bookmark: nil, window: nil)
        defer { Picture.forget(item.id) }

        let arrived = expectation(forNotification: Picture.didChange, object: nil) { note in
            note.object as? UUID == item.id
        }
        XCTAssertNil(Picture.content(of: item), "The picture comes later, from another thread.")
        await fulfillment(of: [arrived], timeout: 10)

        let picture = try XCTUnwrap(Picture.content(of: item))
        XCTAssertEqual(picture.size.width, 640, accuracy: 0.5)
        XCTAssertEqual(picture.size.height, 427, accuracy: 1)
    }

    func testAPictureThatArrivesAfterItsItemCameOffIsDropped() async throws {
        let pdf = folder.appendingPathComponent("Old.pdf")
        try makePDF(at: pdf)
        let item = RopeItem(id: UUID(), url: pdf, kind: .file, bookmark: nil, window: nil)

        let arrived = expectation(forNotification: Picture.didChange, object: nil) { note in
            note.object as? UUID == item.id
        }
        arrived.isInverted = true
        XCTAssertNil(Picture.content(of: item))
        Picture.forget(item.id)
        await fulfillment(of: [arrived], timeout: 5)
        XCTAssertNil(Picture.content(of: item), "A late picture must not be kept.")
        Picture.forget(item.id)
    }

    /// A one-colour PNG.
    private func makePNG(at url: URL, width: Int, height: Int) throws {
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                              bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(red: 0.2, green: 0.5, blue: 0.8, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = try XCTUnwrap(context.makeImage())
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
    }

    /// A one-page US Letter PDF with a red bar on it.
    private func makePDF(at url: URL) throws {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let consumer = try XCTUnwrap(CGDataConsumer(data: data as CFMutableData))
        let context = try XCTUnwrap(CGContext(consumer: consumer, mediaBox: &box, nil))
        context.beginPDFPage(nil)
        context.setFillColor(red: 0.9, green: 0.28, blue: 0.25, alpha: 1)
        context.fill(CGRect(x: 72, y: 600, width: 400, height: 90))
        context.endPDFPage()
        context.closePDF()
        try (data as Data).write(to: url)
    }
}
