import CloudKit
import XCTest
@testable import Arras

/// iPhone and iPad widgets have fixed shapes, so the photo is cropped to the widget. These
/// cover the crop maths shared by the widgets, the editor and sync.
final class PrintFramingTests: XCTestCase {
    private let landscape = CGSize(width: 4000, height: 3000)
    private let small = CGSize(width: 158, height: 158)
    private let medium = CGSize(width: 338, height: 158)

    // MARK: Layout

    func testCentredCropCoversTheFrameWithTheMiddleOfThePhoto() {
        let rect = PrintCrop().layout(image: landscape, in: small)
        // A 4:3 photo covering a square is as tall as the square and centred.
        XCTAssertEqual(rect.height, 158, accuracy: 0.001)
        XCTAssertEqual(rect.width, 158 * 4 / 3, accuracy: 0.001)
        XCTAssertEqual(rect.midX, 79, accuracy: 0.001)
        XCTAssertEqual(rect.midY, 79, accuracy: 0.001)
        XCTAssertTrue(rect.contains(CGRect(origin: .zero, size: small)))
    }

    func testCropNeverLeavesAnEdgeOfTheFrameEmpty() {
        for crop in [PrintCrop(x: 0, y: 0), PrintCrop(x: 1, y: 1), PrintCrop(x: 0, y: 1, zoom: 3), PrintCrop(x: 0.9, y: 0.1, zoom: 4)] {
            for frame in [small, medium, CGSize(width: 100, height: 300)] {
                let rect = crop.layout(image: landscape, in: frame)
                XCTAssertLessThanOrEqual(rect.minX, 0.0001, "\(crop) in \(frame)")
                XCTAssertLessThanOrEqual(rect.minY, 0.0001, "\(crop) in \(frame)")
                XCTAssertGreaterThanOrEqual(rect.maxX, frame.width - 0.0001, "\(crop) in \(frame)")
                XCTAssertGreaterThanOrEqual(rect.maxY, frame.height - 0.0001, "\(crop) in \(frame)")
            }
        }
    }

    func testLeftEdgeCropShowsThePhotosLeftSide() {
        let rect = PrintCrop(x: 0).layout(image: landscape, in: small)
        XCTAssertEqual(rect.minX, 0, accuracy: 0.001)
    }

    func testZoomScalesAboutTheChosenPoint() {
        let crop = PrintCrop(x: 0.6, y: 0.5)
        let zoomed = crop.zoomed(to: 2, image: landscape, in: small)
        XCTAssertEqual(zoomed.zoom, 2)
        XCTAssertEqual(zoomed.x, 0.6, accuracy: 0.0001)
        let rect = zoomed.layout(image: landscape, in: small)
        XCTAssertEqual(rect.height, 316, accuracy: 0.001)
        // The chosen point of the photo stays in the middle of the frame.
        XCTAssertEqual(rect.minX + 0.6 * rect.width, 79, accuracy: 0.001)
    }

    func testZoomIsLimitedAndOldValuesAreSanitised() {
        XCTAssertEqual(PrintCrop(zoom: 0.2).zoom, 1)
        XCTAssertEqual(PrintCrop(zoom: 40).zoom, PrintCrop.maxZoom)
        XCTAssertEqual(PrintCrop(x: .nan, y: -3, zoom: .infinity), PrintCrop(x: 0.5, y: 0, zoom: 1))
    }

    func testDraggingRightRevealsTheLeftOfThePhotoAndStopsAtTheEdge() {
        let start = PrintCrop()
        let moved = start.dragged(by: CGSize(width: 20, height: 0), image: landscape, in: small)
        XCTAssertLessThan(moved.x, start.x)
        // The photo follows the finger: 20 points of drag move the photo 20 points.
        let before = start.layout(image: landscape, in: small)
        let after = moved.layout(image: landscape, in: small)
        XCTAssertEqual(after.minX - before.minX, 20, accuracy: 0.001)

        let far = start.dragged(by: CGSize(width: 10_000, height: 10_000), image: landscape, in: small)
        let farRect = far.layout(image: landscape, in: small)
        XCTAssertEqual(farRect.minX, 0, accuracy: 0.001)
        // A 4:3 photo at zoom 1 already fills the square's height, so it can't move vertically.
        XCTAssertEqual(far.y, 0.5, accuracy: 0.0001)
    }

    func testEmptyImageFallsBackToTheFrame() {
        XCTAssertEqual(PrintCrop(x: 0.1).layout(image: .zero, in: small), CGRect(origin: .zero, size: small))
    }

    // MARK: Shapes

    func testEveryWidgetFamilyUsesTheMatchingCrop() {
        XCTAssertEqual(PrintFraming.Shape.matching(small), .square)
        XCTAssertEqual(PrintFraming.Shape.matching(CGSize(width: 338, height: 354)), .square)
        XCTAssertEqual(PrintFraming.Shape.matching(medium), .wide)
        XCTAssertEqual(PrintFraming.Shape.matching(CGSize(width: 715, height: 338)), .wide)
        // A framed look's photo window inside a medium widget is still clearly wide.
        XCTAssertEqual(PrintFraming.Shape.matching(CGSize(width: 338 - 24 - 21, height: 158 - 24 - 21)), .wide)
        XCTAssertEqual(PrintFraming.Shape.matching(.zero), .square)

        var framing = PrintFraming()
        framing[.wide] = PrintCrop(x: 0.2)
        XCTAssertEqual(framing.crop(for: medium).x, 0.2)
        XCTAssertEqual(framing.crop(for: small).x, 0.5)
    }

    // MARK: Frame geometry

    func testPhotoShapedFrameKeepsThePhotoWindowInProportion() {
        // No mat: the frame is the photo.
        XCTAssertEqual(PrintFrameGeometry.frameAspect(photoAspect: 1.5, padding: 0, bottomExtra: 0), 1.5, accuracy: 0.0001)
        XCTAssertEqual(PrintFrameGeometry.frameAspect(photoAspect: 0.75, padding: 0, bottomExtra: 0), 0.75, accuracy: 0.0001)
        // Gallery mat (4 hundredths each side) and an instant print's deeper bottom margin.
        for (aspect, padding, extra) in [(1.5, 4.0, 0.0), (0.75, 4.0, 12.0), (1.0, 19.0, 12.0), (2.2, 10.0, 0.0)] {
            let frameAspect = PrintFrameGeometry.frameAspect(photoAspect: aspect, padding: padding, bottomExtra: extra)
            let frame = frameAspect >= 1 ? CGSize(width: frameAspect * 100, height: 100) : CGSize(width: 100, height: 100 / frameAspect)
            let unit = min(frame.width, frame.height) / 100
            let window = CGSize(width: frame.width - 2 * padding * unit, height: frame.height - (2 * padding + extra) * unit)
            XCTAssertEqual(window.width / window.height, aspect, accuracy: 0.0001, "\(aspect) \(padding) \(extra)")
        }
    }

    // MARK: Persistence and sync

    func testFramingDecodesWithMissingOrDamagedFields() throws {
        let decoded = try JSONDecoder().decode(PrintFraming.self, from: Data(#"{"wide":{"x":0.25,"zoom":"big"}}"#.utf8))
        XCTAssertEqual(decoded.square, PrintCrop())
        XCTAssertEqual(decoded.wide, PrintCrop(x: 0.25))
        XCTAssertEqual(PrintFraming(syncText: nil), PrintFraming())
        XCTAssertEqual(PrintFraming(syncText: "not json"), PrintFraming())
    }

    func testSyncTextRoundTripsAndIsEmptyWhenUntouched() {
        XCTAssertEqual(PrintFraming().syncText, "")
        let framing = PrintFraming(square: PrintCrop(x: 0.3, y: 0.7, zoom: 2), wide: PrintCrop(y: 0.1))
        XCTAssertEqual(PrintFraming(syncText: framing.syncText), framing)
    }

    func testSyncedPrintFromBeforeFramingStillDecodes() throws {
        let json = #"{"id":"\#(UUID().uuidString)","name":"Beach","origin":"iPhone"}"#
        let print = try JSONDecoder().decode(SyncedPrint.self, from: Data(json.utf8))
        XCTAssertEqual(print.framing, PrintFraming())
        // New behaviour on iPhone and iPad: the photo fills the widget unless asked otherwise.
        XCTAssertTrue(print.fill)
    }

    func testCloudKitRecordCarriesTheFraming() throws {
        let framing = PrintFraming(square: PrintCrop(x: 0.2, zoom: 1.5), wide: PrintCrop(y: 0.8))
        let print = SyncedPrint(name: "Beach", fill: false, framing: framing, origin: "iPhone")
        let record = CKRecord(recordType: CloudKitSyncTransport.recordType, recordID: CKRecord.ID(recordName: print.id.uuidString))
        CloudKitSyncTransport.write(print, to: record)
        let read = try XCTUnwrap(CloudKitSyncTransport.print(from: record))
        XCTAssertEqual(read.framing, framing)
        XCTAssertFalse(read.fill)

        // A record written before framing existed (no `framing` or `fill`) reads as a centred, filled crop.
        let bare = CKRecord(recordType: CloudKitSyncTransport.recordType, recordID: CKRecord.ID(recordName: UUID().uuidString))
        let old = try XCTUnwrap(CloudKitSyncTransport.print(from: bare))
        XCTAssertEqual(old.framing, PrintFraming())
        XCTAssertTrue(old.fill)
    }

    func testMacInboxKeepsAPhonesCropThroughARoundTrip() throws {
        let framing = PrintFraming(square: PrintCrop(x: 0.1, zoom: 3))
        let print = SyncedPrint(name: "Beach", framing: framing, origin: "iPhone")
        let data = try JSONEncoder().encode([print])
        XCTAssertEqual(try JSONDecoder().decode([SyncedPrint].self, from: data).first?.framing, framing)
    }
}
