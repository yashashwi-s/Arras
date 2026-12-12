import AppKit
import CoreGraphics
import XCTest
@testable import Arras

// MARK: - Study Tools

final class StudyToolsTests: XCTestCase {
    /// A width × height sRGB image filled by `color(x, y)` with the origin at the top left.
    private func image(width: Int, height: Int, _ color: (Int, Int) -> (UInt8, UInt8, UInt8)) -> CGImage {
        var bytes = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let (r, g, b) = color(x, y)
                let o = (y * width + x) * 4
                bytes[o] = r; bytes[o + 1] = g; bytes[o + 2] = b
            }
        }
        let provider = CGDataProvider(data: Data(bytes) as CFData)!
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    }

    func testLightnessMatchesCIELabAnchors() {
        XCTAssertEqual(StudyMath.lightness(red: 0, green: 0, blue: 0), 0, accuracy: 0.01)
        XCTAssertEqual(StudyMath.lightness(red: 255, green: 255, blue: 255), 100, accuracy: 0.01)
        // sRGB #777777 is the textbook middle grey, L* ≈ 50.
        XCTAssertEqual(StudyMath.lightness(red: 0x77, green: 0x77, blue: 0x77), 50, accuracy: 0.5)
        // Yellow reads far lighter than blue at full saturation.
        XCTAssertGreaterThan(StudyMath.lightness(red: 255, green: 255, blue: 0), StudyMath.lightness(red: 0, green: 0, blue: 255) + 60)
        for l in stride(from: 0.0, through: 100, by: 12.5) {
            let grey = StudyMath.grey(lightness: l)
            XCTAssertEqual(StudyMath.lightness(red: grey, green: grey, blue: grey), l, accuracy: 0.6, "Round trip at L* \(l)")
        }
    }

    func testValueThresholdsSplitEvenlyAndShiftTogether() {
        XCTAssertEqual(StudyMath.valueThresholds(groups: 2, balance: 0), [50])
        XCTAssertEqual(StudyMath.valueThresholds(groups: 4, balance: 0), [25, 50, 75])
        XCTAssertEqual(StudyMath.valueThresholds(groups: 4, balance: 0.1).map { $0.rounded() }, [35, 60, 85])
        XCTAssertEqual(StudyMath.valueThresholds(groups: 9, balance: 0).count, 4, "At most five groups")
        XCTAssertEqual(StudyMath.valueThresholds(groups: 1, balance: 0).count, 1, "At least two groups")
        XCTAssertEqual(StudyMath.valueThresholds(groups: 2, balance: .nan), [50])
        XCTAssertEqual(StudyMath.band(for: 10, thresholds: [33, 66]), 0)
        XCTAssertEqual(StudyMath.band(for: 50, thresholds: [33, 66]), 1)
        XCTAssertEqual(StudyMath.band(for: 90, thresholds: [33, 66]), 2)
        XCTAssertEqual(StudyMath.tone(band: 0, groups: 3), 0)
        XCTAssertEqual(StudyMath.tone(band: 2, groups: 3), 255)
        XCTAssertEqual(StudyMath.tone(band: 1, groups: 3), StudyMath.grey(lightness: 50))
    }

    func testValueStudyFlattensToTheChosenNumberOfGreys() throws {
        // A smooth ramp from black to white.
        let ramp = image(width: 256, height: 8) { x, _ in (UInt8(x), UInt8(x), UInt8(x)) }
        for groups in 2...5 {
            let study = try XCTUnwrap(StudyMath.valueStudy(ramp, groups: groups, balance: 0))
            XCTAssertEqual(study.width, 256)
            let tones = Set(greys(in: study))
            XCTAssertEqual(tones.count, groups, "\(groups) groups")
            XCTAssertTrue(tones.contains(0) && tones.contains(255))
        }
        // Raising the balance makes more of the ramp dark.
        let even = greys(in: try XCTUnwrap(StudyMath.valueStudy(ramp, groups: 2, balance: 0))).filter { $0 == 0 }.count
        let raised = greys(in: try XCTUnwrap(StudyMath.valueStudy(ramp, groups: 2, balance: 0.2))).filter { $0 == 0 }.count
        XCTAssertGreaterThan(raised, even)
    }

    func testValueStudyKeepsLargePicturesBounded() throws {
        let large = image(width: 3000, height: 1500) { _, _ in (200, 100, 50) }
        let study = try XCTUnwrap(StudyMath.valueStudy(large, groups: 3, balance: 0, maxSide: 1400))
        XCTAssertEqual(study.width, 1400)
        XCTAssertEqual(study.height, 700)
    }

    private func greys(in image: CGImage) -> [UInt8] {
        let width = image.width, height = image.height
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let context = CGContext(data: &bytes, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return stride(from: 0, to: bytes.count, by: 4).map { bytes[$0] }
    }

    func testColourPickingReadsFromTheTopLeft() throws {
        // Top half red, bottom half blue.
        let split = image(width: 40, height: 40) { _, y in y < 20 ? (255, 0, 0) : (0, 0, 255) }
        XCTAssertEqual(try XCTUnwrap(StudyMath.color(in: split, at: CGPoint(x: 0.5, y: 0.2))).hex, "#FF0000")
        XCTAssertEqual(try XCTUnwrap(StudyMath.color(in: split, at: CGPoint(x: 0.5, y: 0.8))).hex, "#0000FF")
        XCTAssertNotNil(StudyMath.color(in: split, at: CGPoint(x: 1, y: 1)), "The far corner is inside the picture")
        XCTAssertNil(StudyMath.color(in: split, at: CGPoint(x: 1.2, y: 0.5)))
    }

    func testPaletteCoversDarksAndLightsInValueOrder() {
        let quarters = image(width: 64, height: 64) { x, y in
            switch (x < 32, y < 32) {
            case (true, true): return (20, 20, 30)
            case (false, true): return (230, 220, 200)
            case (true, false): return (200, 40, 40)
            case (false, false): return (40, 120, 200)
            }
        }
        let palette = StudyMath.palette(quarters)
        XCTAssertFalse(palette.isEmpty)
        XCTAssertLessThanOrEqual(palette.count, 6)
        XCTAssertEqual(palette.map(\.lightness), palette.map(\.lightness).sorted())
        XCTAssertLessThan(palette.first!.lightness, 15, "The darkest region is represented")
        XCTAssertGreaterThan(palette.last!.lightness, 80, "The lightest region is represented")
        XCTAssertEqual(Set(palette.map(\.hex)).count, palette.count, "No duplicate swatches")
        XCTAssertEqual(StudyMath.palette(quarters), palette, "The palette is the same every time")
    }

    func testCanvasPointsUndoZoomPanAndMirror() {
        let size = CGSize(width: 200, height: 100)
        let centre = StudyMath.imagePoint(CGPoint(x: 100, y: 50), canvas: size, scale: 1, offset: .zero, mirrored: false)
        XCTAssertEqual(centre.x, 0.5, accuracy: 1e-9); XCTAssertEqual(centre.y, 0.5, accuracy: 1e-9)
        // At 2× the canvas shows the middle half of the picture.
        let zoomed = StudyMath.imagePoint(CGPoint(x: 0, y: 0), canvas: size, scale: 2, offset: .zero, mirrored: false)
        XCTAssertEqual(zoomed.x, 0.25, accuracy: 1e-9); XCTAssertEqual(zoomed.y, 0.25, accuracy: 1e-9)
        // Panning right by 50 points reveals more of the left side.
        let panned = StudyMath.imagePoint(CGPoint(x: 100, y: 50), canvas: size, scale: 2, offset: CGSize(width: 50, height: 0), mirrored: false)
        XCTAssertEqual(panned.x, 0.375, accuracy: 1e-9)
        // Mirrored, the left edge of the canvas is the right edge of the picture.
        let mirrored = StudyMath.imagePoint(CGPoint(x: 0, y: 50), canvas: size, scale: 1, offset: .zero, mirrored: true)
        XCTAssertEqual(mirrored.x, 1, accuracy: 1e-9)
    }

    func testMeasuringUsesSourcePixelsAndScreenAngles() {
        let pixels = CGSize(width: 2000, height: 1000)
        let flat = StudyMath.measure(from: CGPoint(x: 0, y: 0.5), to: CGPoint(x: 0.5, y: 0.5), pixels: pixels, mirrored: false)
        XCTAssertEqual(flat.length, 1000, accuracy: 1e-6)
        XCTAssertEqual(flat.angle, 0, accuracy: 1e-9)
        let rising = StudyMath.measure(from: CGPoint(x: 0, y: 1), to: CGPoint(x: 0.5, y: 0), pixels: pixels, mirrored: false)
        XCTAssertEqual(rising.angle, 45, accuracy: 1e-9, "Up and to the right is positive")
        XCTAssertEqual(StudyMath.measure(from: CGPoint(x: 0, y: 1), to: CGPoint(x: 0.5, y: 0), pixels: pixels, mirrored: true).angle,
                       -45, accuracy: 1e-9, "A mirrored view reports the angle as seen")
        let backwards = StudyMath.measure(from: CGPoint(x: 0.5, y: 0), to: CGPoint(x: 0, y: 1), pixels: pixels, mirrored: false)
        XCTAssertEqual(backwards.angle, 45, accuracy: 1e-9, "A line has no direction")
        XCTAssertEqual(StudyMath.measure(from: CGPoint(x: 0.5, y: 1), to: CGPoint(x: 0.5, y: 0), pixels: pixels, mirrored: false).angle, 90)
    }

    func testSquareGridCellsTakeTheShortSide() {
        let even = StudyMath.gridLines(divisions: 4, square: false, aspect: 2)
        XCTAssertEqual(even.vertical, [0.25, 0.5, 0.75])
        XCTAssertEqual(even.horizontal, [0.25, 0.5, 0.75])
        // A 2:1 landscape picture with 4 square cells down its height has 8 across.
        let square = StudyMath.gridLines(divisions: 4, square: true, aspect: 2)
        XCTAssertEqual(square.horizontal.count, 3)
        XCTAssertEqual(square.vertical.count, 7)
        XCTAssertEqual(square.vertical.first!, 0.125, accuracy: 1e-9)
        let portrait = StudyMath.gridLines(divisions: 3, square: true, aspect: 0.5)
        XCTAssertEqual(portrait.vertical.count, 2)
        XCTAssertEqual(portrait.horizontal.count, 5)
        XCTAssertTrue(StudyMath.gridLines(divisions: 0, square: true, aspect: 1).vertical.isEmpty)
    }

    // MARK: Timed drawing

    func testDrawingClassesBuildUpFromGesturePoses() {
        for drawingClass in DrawingClass.allCases {
            XCTAssertEqual(drawingClass.durations, drawingClass.durations.sorted(), "\(drawingClass) gets longer")
        }
        XCTAssertEqual(DrawingClass.warmUp.durations.reduce(0, +), 10 * 60)
        XCTAssertEqual(DrawingClass.classic.durations.reduce(0, +), 28 * 60)
        XCTAssertEqual(DrawingClass.longStudy.durations.reduce(0, +), 59 * 60)
        XCTAssertEqual(DrawingClass.warmUp.summary, "10 × 30 s, then 5 × 1 min")
    }

    func testSessionsRepeatPhotosWithoutBackToBackDuplicates() {
        var generator = SeededGenerator(seed: 7)
        let slots = DrawingPlanner.slots(photoCount: 3, durations: DrawingClass.classic.durations, using: &generator)
        XCTAssertEqual(slots.map(\.seconds), DrawingClass.classic.durations)
        XCTAssertTrue(slots.allSatisfy { (0..<3).contains($0.photo) })
        for (a, b) in zip(slots, slots.dropFirst()) { XCTAssertNotEqual(a.photo, b.photo) }
        XCTAssertEqual(DrawingPlanner.slots(photoCount: 1, durations: [30, 30], using: &generator).map(\.photo), [0, 0])
        XCTAssertTrue(DrawingPlanner.slots(photoCount: 0, durations: [30], using: &generator).isEmpty)
        let once = DrawingPlanner.slots(photoCount: 5, durations: DrawingPlanner.fixed(photoCount: 5, seconds: 60, limit: 0), using: &generator)
        XCTAssertEqual(Set(once.map(\.photo)), Set(0..<5), "Fixed timing shows each photo once")
    }

    func testFixedSessionsHonourThePhotoLimit() {
        XCTAssertEqual(DrawingPlanner.fixed(photoCount: 12, seconds: 60, limit: 5), Array(repeating: 60, count: 5))
        XCTAssertEqual(DrawingPlanner.fixed(photoCount: 3, seconds: 60, limit: 10).count, 3)
        XCTAssertEqual(DrawingPlanner.fixed(photoCount: 3, seconds: 0, limit: 0), [1, 1, 1])
        XCTAssertEqual(DrawingPlanner.format(30), "30 s")
        XCTAssertEqual(DrawingPlanner.format(600), "10 min")
        XCTAssertEqual(DrawingPlanner.format(90), "1 min 30 s")
        XCTAssertEqual(DrawingPlanner.clock(65), "1:05")
    }
}

/// A small deterministic generator for repeatable shuffles.
private struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

// MARK: - Study Window

@MainActor
final class ReferenceStudyWindowTests: XCTestCase {
    func testStudyWindowFloatsOverOtherAppsAndReusesOneWindow() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("study-window-\(UUID().uuidString)")
        defer {
            ReferenceStudyWindow.shared.close()
            try? FileManager.default.removeItem(at: directory)
        }
        let manager = PhotoManager(storageDirectory: directory)
        let first = UUID(), second = UUID()
        ReferenceStudyWindow.shared.show(manager: manager, items: [first, second], selected: first)
        let window = try XCTUnwrap(ReferenceStudyWindow.shared.window)
        XCTAssertEqual(window.level, .floating)
        XCTAssertFalse(window.hidesOnDeactivate, "It must stay beside the drawing app")
        XCTAssertTrue(window.collectionBehavior.contains(.canJoinAllSpaces))
        XCTAssertTrue(window.collectionBehavior.contains(.fullScreenAuxiliary))
        XCTAssertTrue(window.styleMask.contains(.resizable))

        ReferenceStudyWindow.shared.show(manager: manager, items: [first, second], selected: second)
        XCTAssertTrue(ReferenceStudyWindow.shared.window === window, "Opening again refocuses the same window")
        XCTAssertEqual(ReferenceStudyWindow.shared.selectedID, second)

        window.alphaValue = 0.5
        ReferenceStudyWindow.shared.close()
        XCTAssertFalse(ReferenceStudyWindow.shared.isOpen)
        XCTAssertEqual(window.alphaValue, 1, "Reopening starts fully visible")
    }
}
