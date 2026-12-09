import AppKit
import QuartzCore
import XCTest
@testable import Arras

final class BackNoteAndFilmCaptionTests: XCTestCase {

    // MARK: - Helpers

    private func makeTestPhoto(width: Int = 140, height: Int = 110) -> NSImage {
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        ctx.setFillColor(CGColor(colorSpace: colorSpace, components: [0.82, 0.56, 0.34, 1.0])!)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.setFillColor(CGColor(colorSpace: colorSpace, components: [0.94, 0.91, 0.85, 1.0])!)
        ctx.fill(CGRect(x: width / 4, y: height / 4, width: width / 2, height: height / 2))
        return NSImage(cgImage: ctx.makeImage()!, size: CGSize(width: width, height: height))
    }

    /// Reads raw RGBA bytes from an `NSImage` rendered into an sRGB bitmap.
    private func rgbaBytes(of image: NSImage) -> (width: Int, height: Int, pixels: [UInt8])? {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return nil
        }
        let width = cg.width
        let height = cg.height
        guard width > 0, height > 0 else { return nil }
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                  data: &pixels,
                  width: width,
                  height: height,
                  bitsPerComponent: 8,
                  bytesPerRow: width * 4,
                  space: colorSpace,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else {
            return nil
        }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
        return (width, height, pixels)
    }

    private func averageLuminance(of image: NSImage) -> Double? {
        guard let bitmap = rgbaBytes(of: image) else { return nil }
        let pixelCount = bitmap.width * bitmap.height
        guard pixelCount > 0 else { return nil }
        var total = 0.0
        for idx in stride(from: 0, to: bitmap.pixels.count, by: 4) {
            let r = Double(bitmap.pixels[idx]) / 255.0
            let g = Double(bitmap.pixels[idx + 1]) / 255.0
            let b = Double(bitmap.pixels[idx + 2]) / 255.0
            total += 0.2126 * r + 0.7152 * g + 0.0722 * b
        }
        return total / Double(pixelCount)
    }

    /// Counts visibly different pixels in the bottom band (fraction of total image height from bottom edge).
    private func bottomChinChangedPixelCount(
        between first: NSImage,
        and second: NSImage,
        bottomHeightFraction: Double,
        channelDeltaThreshold: Int = 12
    ) -> Int? {
        guard let a = rgbaBytes(of: first),
              let b = rgbaBytes(of: second),
              a.width == b.width,
              a.height == b.height else {
            return nil
        }
        // In CGContext memory layout (row 0 = top), the bottom chin lives in the last rows.
        let chinRows = max(1, Int(Double(a.height) * bottomHeightFraction))
        let startRow = max(0, a.height - chinRows)
        var changed = 0
        for y in startRow..<a.height {
            for x in 0..<a.width {
                let offset = (y * a.width + x) * 4
                let dr = abs(Int(a.pixels[offset]) - Int(b.pixels[offset]))
                let dg = abs(Int(a.pixels[offset + 1]) - Int(b.pixels[offset + 1]))
                let db = abs(Int(a.pixels[offset + 2]) - Int(b.pixels[offset + 2]))
                if max(dr, max(dg, db)) >= channelDeltaThreshold {
                    changed += 1
                }
            }
        }
        return changed
    }

    // MARK: - PhotoBackNote Model & Codable Tests

    func testPhotoBackNoteCodableRoundTripAndUnknownStyleFallback() throws {
        let original = PhotoBackNote(
            text: "Afternoon tea after the coastal walk.",
            dateLabel: "July 14, 2026",
            locationLabel: "Point Reyes, California",
            paperStyle: .postcard,
            useHandwritingFont: false
        )

        let encoded = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(PhotoBackNote.self, from: encoded)
        XCTAssertEqual(decoded, original)
        XCTAssertTrue(decoded.hasContent)

        // Unknown paper style string falls back cleanly to .archivalCream; missing fields use safe defaults.
        let legacyJSON = """
        {
            "text": "Found in an old shoebox",
            "paperStyle": "futureUnrecognizedPaperStyle"
        }
        """.data(using: .utf8)!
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

        let note = PhotoBackNote(
            text: longText,
            dateLabel: longDate,
            locationLabel: longLocation,
            paperStyle: .linedNotebook,
            useHandwritingFont: true
        )
        XCTAssertEqual(note.text.count, 600)
        XCTAssertEqual(note.dateLabel.count, 64)
        XCTAssertEqual(note.locationLabel.count, 80)

        // Decoding overlong JSON fields enforces the same bounds.
        let overlongJSON = try JSONSerialization.data(withJSONObject: [
            "text": longText,
            "dateLabel": longDate,
            "locationLabel": longLocation,
            "paperStyle": "darkSlate",
            "useHandwritingFont": true,
        ])
        let decoded = try JSONDecoder().decode(PhotoBackNote.self, from: overlongJSON)
        XCTAssertEqual(decoded.text.count, 600)
        XCTAssertEqual(decoded.dateLabel.count, 64)
        XCTAssertEqual(decoded.locationLabel.count, 80)

        let whitespaceOnly = PhotoBackNote(text: "   \n\t ", dateLabel: "  ", locationLabel: "\n")
        XCTAssertFalse(whitespaceOnly.hasContent)
    }

    // MARK: - PhotoBackNoteRenderer Tests

    func testRenderBackCardProducesValidBitmapsAcrossAllStylesAndEmptyStates() throws {
        let seed = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!
        let cardSize = CGSize(width: 260, height: 200)

        var renderedByStyle: [BackNotePaperStyle: NSImage] = [:]

        for style in BackNotePaperStyle.allCases {
            let note = PhotoBackNote(
                text: "Kept this print from the ferry crossing at sunset. Wind was strong on the upper deck.",
                dateLabel: "August 2026",
                locationLabel: "Bainbridge Island",
                paperStyle: style,
                useHandwritingFont: style != .darkSlate
            )
            let image = try XCTUnwrap(
                PhotoBackNoteRenderer.renderBackCard(
                    note: note,
                    outerSize: cardSize,
                    cornerRadius: 8,
                    seed: seed
                ),
                "\(style.rawValue) should render a valid back card"
            )
            XCTAssertEqual(image.size, cardSize)
            let cg = try XCTUnwrap(image.cgImage(forProposedRect: nil, context: nil, hints: nil))
            // Below 1200pt renders crisp @2x backing pixels.
            XCTAssertEqual(cg.width, Int(cardSize.width * 2))
            XCTAssertEqual(cg.height, Int(cardSize.height * 2))
            renderedByStyle[style] = image
        }

        // Archival cream and dark slate must be visually distinct in luminance.
        let creamLuma = try XCTUnwrap(renderedByStyle[.archivalCream].flatMap(averageLuminance))
        let slateLuma = try XCTUnwrap(renderedByStyle[.darkSlate].flatMap(averageLuminance))
        XCTAssertGreaterThan(creamLuma, 0.80, "Archival cream card should be bright warm paper")
        XCTAssertLessThan(slateLuma, 0.25, "Dark slate card should be deep matte slate")
        XCTAssertGreaterThan(creamLuma - slateLuma, 0.60)

        // Nil note and empty note both render valid empty-state cards.
        let nilCard = try XCTUnwrap(
            PhotoBackNoteRenderer.renderBackCard(note: nil, outerSize: cardSize, cornerRadius: 6, seed: seed)
        )
        let emptyCard = try XCTUnwrap(
            PhotoBackNoteRenderer.renderBackCard(
                note: PhotoBackNote(paperStyle: .postcard),
                outerSize: cardSize,
                cornerRadius: 6,
                seed: seed
            )
        )
        XCTAssertNotNil(nilCard.cgImage(forProposedRect: nil, context: nil, hints: nil))
        XCTAssertNotNil(emptyCard.cgImage(forProposedRect: nil, context: nil, hints: nil))

        // Cards larger than 1200pt switch cleanly to @1x pixel scale.
        let largeSize = CGSize(width: 1280, height: 800)
        let largeCard = try XCTUnwrap(
            PhotoBackNoteRenderer.renderBackCard(note: nil, outerSize: largeSize, cornerRadius: 0, seed: seed)
        )
        let largeCG = try XCTUnwrap(largeCard.cgImage(forProposedRect: nil, context: nil, hints: nil))
        XCTAssertEqual(largeCG.width, 1280)
        XCTAssertEqual(largeCG.height, 800)

        // Degenerate sizes return nil safely.
        XCTAssertNil(PhotoBackNoteRenderer.renderBackCard(note: nil, outerSize: .zero, cornerRadius: 4, seed: seed))
    }

    // MARK: - PhotoFlipAnimator Tests

    @MainActor
    func testPhotoFlipAnimatorReduceMotionSwapsImmediatelyWithout3DRotation() {
        let layer = CALayer()
        layer.bounds = CGRect(x: 0, y: 0, width: 200, height: 150)
        var didSwap = false

        PhotoFlipAnimator.performFlip(
            containerLayer: layer,
            midpointSwap: { didSwap = true },
            reduceMotion: true
        )

        XCTAssertTrue(didSwap, "Reduce Motion flip must invoke midpointSwap immediately")
        XCTAssertEqual(layer.transform.m34, 0, accuracy: 0.00001)
        XCTAssertNil(layer.animation(forKey: PhotoFlipAnimator.flipAnimationKey))
        let fade = layer.animation(forKey: PhotoFlipAnimator.fadeAnimationKey) as? CABasicAnimation
        XCTAssertNotNil(fade)
        XCTAssertEqual(fade?.keyPath, "opacity")
        XCTAssertEqual(fade?.duration ?? 0, PhotoFlipAnimator.reduceMotionFadeDuration, accuracy: 0.001)
    }

    @MainActor
    func testPhotoFlipAnimator3DFlipRunsTwoHalvesAndClearsPerspectiveOnCompletion() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 240, height: 180),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        let hostView = NSView(frame: NSRect(x: 0, y: 0, width: 240, height: 180))
        hostView.wantsLayer = true
        window.contentView = hostView

        let containerLayer = CALayer()
        containerLayer.bounds = CGRect(x: 0, y: 0, width: 200, height: 150)
        containerLayer.position = CGPoint(x: 120, y: 90)
        hostView.layer?.addSublayer(containerLayer)

        let swapExpectation = expectation(description: "Midpoint swap runs during 3D flip")
        PhotoFlipAnimator.performFlip(
            containerLayer: containerLayer,
            midpointSwap: {
                swapExpectation.fulfill()
            },
            reduceMotion: false
        )

        XCTAssertEqual(containerLayer.transform.m34, PhotoFlipAnimator.perspectiveM34, accuracy: 0.00001)
        let firstHalf = containerLayer.animation(forKey: PhotoFlipAnimator.flipAnimationKey) as? CABasicAnimation
        XCTAssertEqual(firstHalf?.keyPath, "transform.rotation.y")
        XCTAssertEqual(firstHalf?.duration ?? 0, PhotoFlipAnimator.firstHalfDuration, accuracy: 0.001)

        wait(for: [swapExpectation], timeout: 2.0)

        // Allow second half (0.19s) to complete and verify perspective clears back to 0.
        let deadline = Date().addingTimeInterval(1.0)
        while containerLayer.transform.m34 != 0 && Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        }
        XCTAssertEqual(containerLayer.transform.m34, 0, accuracy: 0.00001)
    }

    // MARK: - FilmLabSettings Caption Tests

    func testFilmLabSettingsCaptionSanitizationAndBackwardCompatibleDecode() throws {
        // Trims surrounding whitespace and collapses newlines.
        let cleaned = FilmLabSettings.sanitizeCaption("  Kyoto\r\nautumn   walk\n2026  ")
        XCTAssertEqual(cleaned, "Kyoto autumn   walk 2026")

        // Empty or whitespace-only captions become nil.
        XCTAssertNil(FilmLabSettings.sanitizeCaption(nil))
        XCTAssertNil(FilmLabSettings.sanitizeCaption(""))
        XCTAssertNil(FilmLabSettings.sanitizeCaption("   \n\r\n\t  "))

        // Captions longer than 80 characters are capped cleanly at 80.
        let longCaption = "  " + String(repeating: "x", count: 105) + "\n"
        let capped = try XCTUnwrap(FilmLabSettings.sanitizeCaption(longCaption))
        XCTAssertEqual(capped.count, 80)

        let settings = FilmLabSettings(
            stock: .classicInstant,
            developSpeed: .instant,
            caption: "  First snow\non the porch  "
        )
        XCTAssertEqual(settings.caption, "First snow on the porch")

        // Round-trip preserves sanitized caption.
        let encoded = try JSONEncoder().encode(settings)
        let roundTripped = try JSONDecoder().decode(FilmLabSettings.self, from: encoded)
        XCTAssertEqual(roundTripped.caption, "First snow on the porch")

        // Backward-compatible decode when "caption" key is absent decodes as nil.
        let legacyJSON = """
        {
            "stock": "squareInstant",
            "developSpeed": "oneMinute",
            "exposureStartedAt": 0,
            "shakeBoost": 0.25,
            "stripFilenames": []
        }
        """.data(using: .utf8)!
        let decodedLegacy = try JSONDecoder().decode(FilmLabSettings.self, from: legacyJSON)
        XCTAssertEqual(decodedLegacy.stock, .squareInstant)
        XCTAssertEqual(decodedLegacy.developSpeed, .oneMinute)
        XCTAssertNil(decodedLegacy.caption)
    }

    // MARK: - FilmLabEngine Chin Caption Rendering Tests

    func testRenderFilmFrameDrawsVisibleChinCaptionAndHandlesTomorrowBlankState() throws {
        let photo = makeTestPhoto()
        let seed = UUID(uuidString: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE")!
        let outerSize = CGSize(width: 220, height: 260)

        let uncaptionedSettings = FilmLabSettings(
            stock: .classicInstant,
            developSpeed: .instant,
            caption: nil
        )
        let captionedSettings = FilmLabSettings(
            stock: .classicInstant,
            developSpeed: .instant,
            caption: "Summer at Lake Como"
        )

        let uncaptionedImage = try XCTUnwrap(
            FilmLabEngine.renderFilmFrame(
                image: photo,
                settings: uncaptionedSettings,
                progress: 1.0,
                outerSize: outerSize,
                seed: seed
            )
        )
        let captionedImage = try XCTUnwrap(
            FilmLabEngine.renderFilmFrame(
                image: photo,
                settings: captionedSettings,
                progress: 1.0,
                outerSize: outerSize,
                seed: seed
            )
        )

        let insets = FilmLabEngine.stockBorderInsets(for: .classicInstant, photoSize: outerSize)
        XCTAssertGreaterThanOrEqual(insets.bottom, 18)

        let changedChinPixels = try XCTUnwrap(
            bottomChinChangedPixelCount(
                between: uncaptionedImage,
                and: captionedImage,
                bottomHeightFraction: Double(insets.bottom / outerSize.height)
            )
        )
        XCTAssertGreaterThan(
            changedChinPixels,
            40,
            "Handwritten chin caption should visibly alter pixels in the bottom film chin"
        )

        // At developSpeed == .tomorrow and progress == 0.0, render cleanly without crashing
        // and keep the "Develops tomorrow morning" blank chin unobstructed by user caption.
        let tomorrowUncaptioned = FilmLabSettings(
            stock: .classicInstant,
            developSpeed: .tomorrow,
            caption: nil
        )
        let tomorrowCaptioned = FilmLabSettings(
            stock: .classicInstant,
            developSpeed: .tomorrow,
            caption: "Morning surprise"
        )
        let tomorrowBlankA = try XCTUnwrap(
            FilmLabEngine.renderFilmFrame(
                image: photo,
                settings: tomorrowUncaptioned,
                progress: 0.0,
                outerSize: outerSize,
                seed: seed
            )
        )
        let tomorrowBlankB = try XCTUnwrap(
            FilmLabEngine.renderFilmFrame(
                image: photo,
                settings: tomorrowCaptioned,
                progress: 0.0,
                outerSize: outerSize,
                seed: seed
            )
        )
        let tomorrowDiff = try XCTUnwrap(
            bottomChinChangedPixelCount(
                between: tomorrowBlankA,
                and: tomorrowBlankB,
                bottomHeightFraction: Double(insets.bottom / outerSize.height),
                channelDeltaThreshold: 1
            )
        )
        XCTAssertEqual(
            tomorrowDiff,
            0,
            "User caption should stay suppressed while showing the Develops tomorrow morning state"
        )

        // Mid-development (.oneMinute at progress = 0.5) renders cleanly with soft modulated ink.
        let developingCaptioned = FilmLabSettings(
            stock: .squareInstant,
            developSpeed: .oneMinute,
            caption: "Afternoon coffee on the terrace"
        )
        let midFrame = try XCTUnwrap(
            FilmLabEngine.renderFilmFrame(
                image: photo,
                settings: developingCaptioned,
                progress: 0.5,
                outerSize: outerSize,
                seed: seed
            )
        )
        XCTAssertEqual(midFrame.size, outerSize)
    }
}
