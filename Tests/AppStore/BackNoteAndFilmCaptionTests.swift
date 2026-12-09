import AppKit
import QuartzCore
import XCTest
@testable import Arras

final class BackNoteAndFilmCaptionTests: XCTestCase {

    // MARK: - Helpers

    private func makeTestPhoto(width: CGFloat = 140, height: CGFloat = 110) -> NSImage {
        AppStoreGraphics.renderImage(size: CGSize(width: width, height: height), scale: 1.0) { ctx in
            ctx.setFillColor(AppStoreGraphics.sRGBColor(0.82, 0.56, 0.34))
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
            ctx.setFillColor(AppStoreGraphics.sRGBColor(0.94, 0.91, 0.85))
            ctx.fill(CGRect(x: width / 4, y: height / 4, width: width / 2, height: height / 2))
        }!
    }

    private func rgbaBytes(of image: NSImage) -> (width: Int, height: Int, pixels: [UInt8])? {
        guard let cg = AppStoreGraphics.cgImage(from: image), cg.width > 0, cg.height > 0 else { return nil }
        var pixels = [UInt8](repeating: 0, count: cg.width * cg.height * 4)
        guard let ctx = CGContext(
            data: &pixels,
            width: cg.width,
            height: cg.height,
            bitsPerComponent: 8,
            bytesPerRow: cg.width * 4,
            space: AppStoreGraphics.sRGBColorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
        return (cg.width, cg.height, pixels)
    }

    private func averageLuminance(of image: NSImage) -> Double? {
        guard let bmp = rgbaBytes(of: image) else { return nil }
        let count = bmp.width * bmp.height
        guard count > 0 else { return nil }
        var total = 0.0
        for i in stride(from: 0, to: bmp.pixels.count, by: 4) {
            total += (0.2126 * Double(bmp.pixels[i]) + 0.7152 * Double(bmp.pixels[i + 1]) + 0.0722 * Double(bmp.pixels[i + 2])) / 255.0
        }
        return total / Double(count)
    }

    private func bottomChinChangedPixelCount(
        between first: NSImage,
        and second: NSImage,
        bottomHeightFraction: Double,
        channelDeltaThreshold: Int = 12
    ) -> Int? {
        guard let a = rgbaBytes(of: first), let b = rgbaBytes(of: second),
              a.width == b.width, a.height == b.height else { return nil }
        let startRow = max(0, a.height - max(1, Int(Double(a.height) * bottomHeightFraction)))
        var changed = 0
        for y in startRow..<a.height {
            for x in 0..<a.width {
                let i = (y * a.width + x) * 4
                let delta = max(
                    abs(Int(a.pixels[i]) - Int(b.pixels[i])),
                    max(abs(Int(a.pixels[i + 1]) - Int(b.pixels[i + 1])), abs(Int(a.pixels[i + 2]) - Int(b.pixels[i + 2])))
                )
                if delta >= channelDeltaThreshold { changed += 1 }
            }
        }
        return changed
    }

    // MARK: - PhotoBackNote Model & Codable

    func testPhotoBackNoteCodableRoundTripAndUnknownStyleFallback() throws {
        let original = PhotoBackNote(
            text: "Afternoon tea after the coastal walk.",
            dateLabel: "July 14, 2026",
            locationLabel: "Point Reyes, California",
            paperStyle: .postcard,
            useHandwritingFont: false
        )
        let decoded = try JSONDecoder().decode(PhotoBackNote.self, from: try JSONEncoder().encode(original))
        XCTAssertEqual(decoded, original)
        XCTAssertTrue(decoded.hasContent)

        let legacyJSON = #"{"text":"Found in an old shoebox","paperStyle":"futureUnrecognizedPaperStyle"}"#.data(using: .utf8)!
        let fallback = try JSONDecoder().decode(PhotoBackNote.self, from: legacyJSON)
        XCTAssertEqual(fallback.text, "Found in an old shoebox")
        XCTAssertEqual(fallback.dateLabel, "")
        XCTAssertEqual(fallback.locationLabel, "")
        XCTAssertEqual(fallback.paperStyle, .archivalCream)
        XCTAssertTrue(fallback.useHandwritingFont)
    }

    func testPhotoBackNoteStringTruncationLimitsAndEmptyContentCheck() throws {
        let longText = String(repeating: "a", count: 720)
        let longDate = "   " + String(repeating: "9", count: 90) + "   "
        let longLocation = "\n" + String(repeating: "L", count: 110) + "\t"

        let note = PhotoBackNote(text: longText, dateLabel: longDate, locationLabel: longLocation, paperStyle: .linedNotebook, useHandwritingFont: true)
        XCTAssertEqual(note.text.count, 600)
        XCTAssertEqual(note.dateLabel.count, 64)
        XCTAssertEqual(note.locationLabel.count, 80)

        let json = try JSONSerialization.data(withJSONObject: [
            "text": longText, "dateLabel": longDate, "locationLabel": longLocation,
            "paperStyle": "darkSlate", "useHandwritingFont": true,
        ])
        let decoded = try JSONDecoder().decode(PhotoBackNote.self, from: json)
        XCTAssertEqual(decoded.text.count, 600)
        XCTAssertEqual(decoded.dateLabel.count, 64)
        XCTAssertEqual(decoded.locationLabel.count, 80)
        XCTAssertFalse(PhotoBackNote(text: "   \n\t ", dateLabel: "  ", locationLabel: "\n").hasContent)
    }

    // MARK: - PhotoBackNoteRenderer

    func testRenderBackCardProducesValidBitmapsAcrossAllStylesAndEmptyStates() throws {
        let seed = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!
        let cardSize = CGSize(width: 260, height: 200)
        var rendered: [BackNotePaperStyle: NSImage] = [:]

        for style in BackNotePaperStyle.allCases {
            let note = PhotoBackNote(
                text: "Kept this print from the ferry crossing at sunset. Wind was strong on the upper deck.",
                dateLabel: "August 2026",
                locationLabel: "Bainbridge Island",
                paperStyle: style,
                useHandwritingFont: style != .darkSlate
            )
            let image = try XCTUnwrap(PhotoBackNoteRenderer.renderBackCard(note: note, outerSize: cardSize, cornerRadius: 8, seed: seed))
            XCTAssertEqual(image.size, cardSize)
            let cg = try XCTUnwrap(AppStoreGraphics.cgImage(from: image))
            XCTAssertEqual(cg.width, Int(cardSize.width * 2))
            XCTAssertEqual(cg.height, Int(cardSize.height * 2))
            rendered[style] = image
        }

        let creamLuma = try XCTUnwrap(rendered[.archivalCream].flatMap(averageLuminance))
        let slateLuma = try XCTUnwrap(rendered[.darkSlate].flatMap(averageLuminance))
        XCTAssertGreaterThan(creamLuma, 0.80)
        XCTAssertLessThan(slateLuma, 0.25)
        XCTAssertGreaterThan(creamLuma - slateLuma, 0.60)

        let nilCard = try XCTUnwrap(PhotoBackNoteRenderer.renderBackCard(note: nil, outerSize: cardSize, cornerRadius: 6, seed: seed))
        let emptyCard = try XCTUnwrap(PhotoBackNoteRenderer.renderBackCard(note: PhotoBackNote(paperStyle: .postcard), outerSize: cardSize, cornerRadius: 6, seed: seed))
        XCTAssertNotNil(AppStoreGraphics.cgImage(from: nilCard))
        XCTAssertNotNil(AppStoreGraphics.cgImage(from: emptyCard))

        let largeCard = try XCTUnwrap(PhotoBackNoteRenderer.renderBackCard(note: nil, outerSize: CGSize(width: 1280, height: 800), cornerRadius: 0, seed: seed))
        let largeCG = try XCTUnwrap(AppStoreGraphics.cgImage(from: largeCard))
        XCTAssertEqual(largeCG.width, 1280)
        XCTAssertEqual(largeCG.height, 800)

        XCTAssertNil(PhotoBackNoteRenderer.renderBackCard(note: nil, outerSize: .zero, cornerRadius: 4, seed: seed))
    }

    // MARK: - PhotoFlipAnimator

    @MainActor
    func testPhotoFlipAnimatorReduceMotionSwapsImmediatelyWithout3DRotation() {
        let layer = CALayer()
        layer.bounds = CGRect(x: 0, y: 0, width: 200, height: 150)
        var didSwap = false

        PhotoFlipAnimator.performFlip(containerLayer: layer, midpointSwap: { didSwap = true }, reduceMotion: true)

        XCTAssertTrue(didSwap)
        XCTAssertEqual(layer.transform.m34, 0, accuracy: 0.00001)
        XCTAssertNil(layer.animation(forKey: PhotoFlipAnimator.flipAnimationKey))
        let fade = layer.animation(forKey: PhotoFlipAnimator.fadeAnimationKey) as? CABasicAnimation
        XCTAssertEqual(fade?.keyPath, "opacity")
        XCTAssertEqual(fade?.duration ?? 0, PhotoFlipAnimator.reduceMotionFadeDuration, accuracy: 0.001)
    }

    @MainActor
    func testPhotoFlipAnimator3DFlipRunsTwoHalvesAndClearsPerspectiveOnCompletion() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 240, height: 180), styleMask: [.borderless], backing: .buffered, defer: false)
        let hostView = NSView(frame: NSRect(x: 0, y: 0, width: 240, height: 180))
        hostView.wantsLayer = true
        window.contentView = hostView

        let containerLayer = CALayer()
        containerLayer.bounds = CGRect(x: 0, y: 0, width: 200, height: 150)
        containerLayer.position = CGPoint(x: 120, y: 90)
        hostView.layer?.addSublayer(containerLayer)

        let swapExpectation = expectation(description: "Midpoint swap runs during 3D flip")
        PhotoFlipAnimator.performFlip(containerLayer: containerLayer, midpointSwap: { swapExpectation.fulfill() }, reduceMotion: false)

        XCTAssertEqual(containerLayer.transform.m34, PhotoFlipAnimator.perspectiveM34, accuracy: 0.00001)
        let firstHalf = containerLayer.animation(forKey: PhotoFlipAnimator.flipAnimationKey) as? CABasicAnimation
        XCTAssertEqual(firstHalf?.keyPath, "transform.rotation.y")
        XCTAssertEqual(firstHalf?.duration ?? 0, PhotoFlipAnimator.firstHalfDuration, accuracy: 0.001)

        wait(for: [swapExpectation], timeout: 2.0)

        let deadline = Date().addingTimeInterval(1.0)
        while containerLayer.transform.m34 != 0 && Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        }
        XCTAssertEqual(containerLayer.transform.m34, 0, accuracy: 0.00001)
    }

    // MARK: - FilmLabSettings Caption

    func testFilmLabSettingsCaptionSanitizationAndBackwardCompatibleDecode() throws {
        XCTAssertEqual(FilmLabSettings.sanitizeCaption("  Kyoto\r\nautumn   walk\n2026  "), "Kyoto autumn   walk 2026")
        XCTAssertNil(FilmLabSettings.sanitizeCaption(nil))
        XCTAssertNil(FilmLabSettings.sanitizeCaption(""))
        XCTAssertNil(FilmLabSettings.sanitizeCaption("   \n\r\n\t  "))
        XCTAssertEqual(try XCTUnwrap(FilmLabSettings.sanitizeCaption("  " + String(repeating: "x", count: 105) + "\n")).count, 80)

        let settings = FilmLabSettings(stock: .classicInstant, developSpeed: .instant, caption: "  First snow\non the porch  ")
        XCTAssertEqual(settings.caption, "First snow on the porch")
        let roundTripped = try JSONDecoder().decode(FilmLabSettings.self, from: try JSONEncoder().encode(settings))
        XCTAssertEqual(roundTripped.caption, "First snow on the porch")

        let legacyJSON = #"{"stock":"squareInstant","developSpeed":"oneMinute","exposureStartedAt":0,"shakeBoost":0.25,"stripFilenames":[]}"#.data(using: .utf8)!
        let decodedLegacy = try JSONDecoder().decode(FilmLabSettings.self, from: legacyJSON)
        XCTAssertEqual(decodedLegacy.stock, .squareInstant)
        XCTAssertEqual(decodedLegacy.developSpeed, .oneMinute)
        XCTAssertNil(decodedLegacy.caption)
    }

    // MARK: - FilmLabEngine Chin Caption Rendering

    func testRenderFilmFrameDrawsVisibleChinCaptionAndHandlesTomorrowBlankState() throws {
        let photo = makeTestPhoto()
        let seed = UUID(uuidString: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE")!
        let outerSize = CGSize(width: 220, height: 260)

        let uncaptioned = try XCTUnwrap(FilmLabEngine.renderFilmFrame(
            image: photo, settings: FilmLabSettings(stock: .classicInstant, developSpeed: .instant, caption: nil),
            progress: 1.0, outerSize: outerSize, seed: seed
        ))
        let captioned = try XCTUnwrap(FilmLabEngine.renderFilmFrame(
            image: photo, settings: FilmLabSettings(stock: .classicInstant, developSpeed: .instant, caption: "Summer at Lake Como"),
            progress: 1.0, outerSize: outerSize, seed: seed
        ))
        let insets = FilmLabEngine.stockBorderInsets(for: .classicInstant, photoSize: outerSize)
        XCTAssertGreaterThanOrEqual(insets.bottom, 18)

        let chinFraction = Double(insets.bottom / outerSize.height)
        XCTAssertGreaterThan(try XCTUnwrap(bottomChinChangedPixelCount(between: uncaptioned, and: captioned, bottomHeightFraction: chinFraction)), 40)

        // Tomorrow blank state suppresses user caption so "Develops tomorrow morning" stays unobstructed.
        let tomorrowA = try XCTUnwrap(FilmLabEngine.renderFilmFrame(
            image: photo, settings: FilmLabSettings(stock: .classicInstant, developSpeed: .tomorrow, caption: nil),
            progress: 0.0, outerSize: outerSize, seed: seed
        ))
        let tomorrowB = try XCTUnwrap(FilmLabEngine.renderFilmFrame(
            image: photo, settings: FilmLabSettings(stock: .classicInstant, developSpeed: .tomorrow, caption: "Morning surprise"),
            progress: 0.0, outerSize: outerSize, seed: seed
        ))
        XCTAssertEqual(try XCTUnwrap(bottomChinChangedPixelCount(between: tomorrowA, and: tomorrowB, bottomHeightFraction: chinFraction, channelDeltaThreshold: 1)), 0)

        // Mid-development (.oneMinute at progress 0.5) renders cleanly.
        let midFrame = try XCTUnwrap(FilmLabEngine.renderFilmFrame(
            image: photo, settings: FilmLabSettings(stock: .squareInstant, developSpeed: .oneMinute, caption: "Afternoon coffee on the terrace"),
            progress: 0.5, outerSize: outerSize, seed: seed
        ))
        XCTAssertEqual(midFrame.size, outerSize)
    }
}
