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
        let firstHalf = containerLayer.animation(forKey: PhotoFlipAnimator.flipAnimationKey) as? CAKeyframeAnimation
        XCTAssertEqual(firstHalf?.keyPath, "transform")
        XCTAssertEqual(firstHalf?.duration ?? 0, PhotoFlipAnimator.firstHalfDuration, accuracy: 0.001)

        // Verify sampled mid-flip CATransform3D preserves true 3D perspective (non-zero m34 and m14).
        let midValue = (firstHalf?.values?[firstHalf!.values!.count / 2] as? NSValue)?.caTransform3DValue
        XCTAssertNotNil(midValue)
        if let midValue {
            XCTAssertNotEqual(midValue.m34, 0, accuracy: 0.00001)
            XCTAssertNotEqual(midValue.m14, 0, accuracy: 0.00001)
        }

        let explicitMid = PhotoFlipAnimator.makePerspectiveFlipTransform(angle: .pi / 4)
        XCTAssertEqual(explicitMid.m34, PhotoFlipAnimator.perspectiveM34 * cos(.pi / 4), accuracy: 0.00001)
        XCTAssertEqual(explicitMid.m14, -PhotoFlipAnimator.perspectiveM34 * sin(.pi / 4), accuracy: 0.00001)

        wait(for: [swapExpectation], timeout: 2.0)

        let deadline = Date().addingTimeInterval(1.0)
        while containerLayer.transform.m34 != 0 && Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        }
        XCTAssertEqual(containerLayer.transform.m34, 0, accuracy: 0.00001)
    }

    @MainActor
    func testPhotoFlipAnimatorReentrantDoubleClickUnwindsCleanlyWithoutSwapDesync() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 240, height: 180), styleMask: [.borderless], backing: .buffered, defer: false)
        let hostView = NSView(frame: NSRect(x: 0, y: 0, width: 240, height: 180))
        hostView.wantsLayer = true
        window.contentView = hostView

        let containerLayer = CALayer()
        containerLayer.bounds = CGRect(x: 0, y: 0, width: 200, height: 150)
        containerLayer.position = CGPoint(x: 120, y: 90)
        hostView.layer?.addSublayer(containerLayer)

        var swapCount = 0
        let doneExpectation = expectation(description: "Reentrant unwind completes cleanly")
        PhotoFlipAnimator.performFlip(containerLayer: containerLayer, midpointSwap: { swapCount += 1 }, reduceMotion: false)
        XCTAssertTrue(PhotoFlipAnimator.isFlipping(containerLayer))

        // Immediate second flip during phase 1 smoothly unwinds back to 0 without running midpointSwap.
        PhotoFlipAnimator.performFlip(containerLayer: containerLayer, midpointSwap: { swapCount += 1 }, reduceMotion: false) {
            doneExpectation.fulfill()
        }

        wait(for: [doneExpectation], timeout: 2.0)
        XCTAssertEqual(swapCount, 0)
        XCTAssertFalse(PhotoFlipAnimator.isFlipping(containerLayer))
        XCTAssertEqual(containerLayer.transform.m34, 0, accuracy: 0.00001)
    }

    func testLinedNotebookParagraphSpacingZeroAndCustomClipPathSilhouette() throws {
        let notebookPara = PhotoBackNoteRenderer.bodyParagraphStyle(for: .linedNotebook, fontSize: 13, notebookPitch: 20)
        XCTAssertEqual(notebookPara.paragraphSpacing, 0, accuracy: 0.0001)
        XCTAssertEqual(notebookPara.paragraphSpacingBefore, 0, accuracy: 0.0001)
        XCTAssertEqual(notebookPara.lineSpacing, 0, accuracy: 0.0001)
        XCTAssertEqual(notebookPara.minimumLineHeight, 20, accuracy: 0.0001)
        XCTAssertEqual(notebookPara.maximumLineHeight, 20, accuracy: 0.0001)

        let archivalPara = PhotoBackNoteRenderer.bodyParagraphStyle(for: .archivalCream, fontSize: 13, notebookPitch: 20)
        XCTAssertGreaterThan(archivalPara.paragraphSpacing, 0)

        // Custom circular clipPath trims corners transparently while keeping center paper opaque.
        let seed = UUID(uuidString: "33333333-4444-5555-6666-777777777777")!
        let size = CGSize(width: 200, height: 200)
        let circlePath = CGPath(ellipseIn: CGRect(origin: .zero, size: size), transform: nil)
        let card = try XCTUnwrap(PhotoBackNoteRenderer.renderBackCard(
            note: PhotoBackNote(text: "Paragraph one.\nParagraph two.", paperStyle: .linedNotebook),
            outerSize: size,
            cornerRadius: 0,
            seed: seed,
            scale: 1.0,
            clipPath: circlePath,
            clipPathKey: "circle"
        ))
        let bmp = try XCTUnwrap(rgbaBytes(of: card))
        XCTAssertEqual(bmp.pixels[3], 0, "Top-left corner outside circle clipPath must be transparent")
        let centerIdx = ((bmp.height / 2) * bmp.width + (bmp.width / 2)) * 4
        XCTAssertEqual(bmp.pixels[centerIdx + 3], 255, "Center inside circle clipPath must be opaque")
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

    // MARK: - Hanging Frame Tight Bounds, Caching, Explicit Scale & Memory Pressure

    private func nonTransparentPixelCount(in image: CGImage) -> Int {
        guard let data = image.dataProvider?.data, let ptr = CFDataGetBytePtr(data) else { return 0 }
        let length = CFDataGetLength(data)
        let bpp = max(4, image.bitsPerPixel / 8)
        return stride(from: 3, to: length, by: bpp).reduce(0) { $0 + (ptr[$1] > 8 ? 1 : 0) }
    }

    @MainActor
    func testHangingHardwareOverlayUsesTightBoundingRectAndReusesCachedImage() throws {
        HangingFrameOverlayController.clearCache()
        let widgetID = UUID(uuidString: "77777777-8888-9999-AAAA-BBBBBBBBBBBB")!
        let largeFrame = CGRect(x: 40, y: 40, width: 600, height: 800)
        let largeArea = largeFrame.width * largeFrame.height
        let container = CALayer()
        let controller = HangingFrameOverlayController()
        let secondController = HangingFrameOverlayController()
        controller.attach(to: container)
        secondController.attach(to: container)
        defer {
            controller.detach()
            secondController.detach()
        }

        for kind in HangingHardwareKind.allCases where kind != .none {
            let expectedRect = HangingFrameOverlayController.hardwareFrameRect(for: kind, photoRect: largeFrame, outerFrameRect: largeFrame)
            controller.update(
                settings: HangingFrameSettings(hardware: kind),
                photoRect: largeFrame,
                outerFrameRect: largeFrame,
                widgetID: widgetID,
                backingScale: 2.0
            )
            XCTAssertFalse(controller.overlayLayer.isHidden, kind.rawValue)
            XCTAssertEqual(controller.overlayLayer.frame, expectedRect, kind.rawValue)

            let overlayArea = controller.overlayLayer.frame.width * controller.overlayLayer.frame.height
            XCTAssertLessThan(overlayArea, largeArea * 0.25, "\(kind.rawValue) overlay area should stay strictly below 25% of a 600x800 widget")

            let firstCG = try XCTUnwrap(controller.overlayLayer.contents as! CGImage?, kind.rawValue)
            XCTAssertGreaterThan(nonTransparentPixelCount(in: firstCG), 40, "\(kind.rawValue) should draw unclipped visible pixels")

            // Identical hardware on a shifted/resized-height frame reuses the exact cached CGImage.
            let shiftedFrame = CGRect(x: 120, y: 80, width: 600, height: 640)
            secondController.update(
                settings: HangingFrameSettings(hardware: kind),
                photoRect: shiftedFrame,
                outerFrameRect: shiftedFrame,
                widgetID: widgetID,
                backingScale: 2.0
            )
            let cachedCG = try XCTUnwrap(secondController.overlayLayer.contents as! CGImage?, kind.rawValue)
            XCTAssertTrue(firstCG === cachedCG, "\(kind.rawValue) should hit the hardware NSCache")
        }

        // Memory pressure clears cached hardware images so the next update renders a fresh bitmap.
        controller.update(
            settings: HangingFrameSettings(hardware: .pushpin),
            photoRect: largeFrame,
            outerFrameRect: largeFrame,
            widgetID: widgetID,
            backingScale: 2.0
        )
        let beforePurge = try XCTUnwrap(controller.overlayLayer.contents as! CGImage?)
        HangingFrameOverlayController.handleMemoryPressure()
        controller.update(
            settings: HangingFrameSettings(hardware: .pushpin),
            photoRect: largeFrame,
            outerFrameRect: largeFrame,
            widgetID: widgetID,
            backingScale: 2.0
        )
        let afterPurge = try XCTUnwrap(controller.overlayLayer.contents as! CGImage?)
        XCTAssertFalse(beforePurge === afterPurge)
    }

    func testBackNoteCacheReusesCardRespectsExplicitScaleAndPurgesOnMemoryPressure() throws {
        PhotoBackNoteRenderer.clearCache()
        let seed = UUID(uuidString: "12345678-1234-1234-1234-123456789ABC")!
        let cardSize = CGSize(width: 260, height: 200)
        let note = PhotoBackNote(
            text: "Fog lifted just before lunch on the ridge.",
            dateLabel: "October 2026",
            locationLabel: "Marin Headlands",
            paperStyle: .archivalCream,
            useHandwritingFont: true
        )

        let first2x = try XCTUnwrap(PhotoBackNoteRenderer.renderBackCard(note: note, outerSize: cardSize, cornerRadius: 8, seed: seed, scale: 2.0))
        let cached2x = try XCTUnwrap(PhotoBackNoteRenderer.renderBackCard(note: note, outerSize: cardSize, cornerRadius: 8, seed: seed, scale: 2.0))
        XCTAssertTrue(first2x === cached2x)
        let cg2x = try XCTUnwrap(AppStoreGraphics.cgImage(from: first2x))
        XCTAssertEqual(cg2x.width, 520)
        XCTAssertEqual(cg2x.height, 400)

        let rendered1x = try XCTUnwrap(PhotoBackNoteRenderer.renderBackCard(note: note, outerSize: cardSize, cornerRadius: 8, seed: seed, scale: 1.0))
        XCTAssertFalse(rendered1x === first2x)
        let cg1x = try XCTUnwrap(AppStoreGraphics.cgImage(from: rendered1x))
        XCTAssertEqual(cg1x.width, 260)
        XCTAssertEqual(cg1x.height, 200)

        var editedNote = note
        editedNote.text = "Sunny afternoon by the harbour."
        let editedCard = try XCTUnwrap(PhotoBackNoteRenderer.renderBackCard(note: editedNote, outerSize: cardSize, cornerRadius: 8, seed: seed, scale: 2.0))
        XCTAssertFalse(editedCard === first2x)

        PhotoBackNoteRenderer.handleMemoryPressure()
        let afterPurge = try XCTUnwrap(PhotoBackNoteRenderer.renderBackCard(note: note, outerSize: cardSize, cornerRadius: 8, seed: seed, scale: 2.0))
        XCTAssertFalse(afterPurge === first2x)
        XCTAssertEqual(try XCTUnwrap(averageLuminance(of: afterPurge)), try XCTUnwrap(averageLuminance(of: first2x)), accuracy: 0.001)
    }

    @MainActor
    func testFilmLabExplicitScaleCompletedPrintCacheMaterialMemoryPressureAndScheduler() throws {
        FilmLabEngine.clearCache()
        FrameMaterialRenderer.clearCache()
        let photo = makeTestPhoto()
        let replacementPhoto = makeTestPhoto(width: 140, height: 110)
        let seed = UUID(uuidString: "DEADBEEF-0000-1111-2222-333344445555")!
        let outerSize = CGSize(width: 220, height: 260)
        let settings = FilmLabSettings(stock: .classicInstant, developSpeed: .instant, caption: "Coast highway")

        let print1x = try XCTUnwrap(FilmLabEngine.renderFilmFrame(image: photo, settings: settings, progress: 1.0, outerSize: outerSize, seed: seed, scale: 1.0))
        let cg1x = try XCTUnwrap(AppStoreGraphics.cgImage(from: print1x))
        XCTAssertEqual(cg1x.width, 220)
        XCTAssertEqual(cg1x.height, 260)

        let print2x = try XCTUnwrap(FilmLabEngine.renderFilmFrame(image: photo, settings: settings, progress: 1.0, outerSize: outerSize, seed: seed, scale: 2.0))
        let cg2x = try XCTUnwrap(AppStoreGraphics.cgImage(from: print2x))
        XCTAssertEqual(cg2x.width, 440)
        XCTAssertEqual(cg2x.height, 520)

        // Completed prints hit cache for identical inputs; swapped photo or partial progress bypasses stale cache.
        let cached2x = try XCTUnwrap(FilmLabEngine.renderFilmFrame(image: photo, settings: settings, progress: 1.0, outerSize: outerSize, seed: seed, scale: 2.0))
        XCTAssertTrue(cached2x === print2x)

        let swappedPrint = try XCTUnwrap(FilmLabEngine.renderFilmFrame(image: replacementPhoto, settings: settings, progress: 1.0, outerSize: outerSize, seed: seed, scale: 2.0))
        XCTAssertFalse(swappedPrint === print2x)

        let developingA = try XCTUnwrap(FilmLabEngine.renderFilmFrame(image: photo, settings: settings, progress: 0.5, outerSize: outerSize, seed: seed, scale: 1.0))
        let developingB = try XCTUnwrap(FilmLabEngine.renderFilmFrame(image: photo, settings: settings, progress: 0.5, outerSize: outerSize, seed: seed, scale: 1.0))
        XCTAssertFalse(developingA === developingB)

        FilmLabEngine.handleMemoryPressure()
        let afterFilmPurge = try XCTUnwrap(FilmLabEngine.renderFilmFrame(image: replacementPhoto, settings: settings, progress: 1.0, outerSize: outerSize, seed: seed, scale: 2.0))
        XCTAssertFalse(afterFilmPurge === swappedPrint)

        // FrameMaterialRenderer caches and drops cached bitmaps on memory pressure.
        let matRect = CGRect(x: 16, y: 16, width: 200, height: 150)
        let matSize = CGSize(width: 232, height: 182)
        let mat1 = try XCTUnwrap(FrameMaterialRenderer.renderMaterialImage(material: .walnut, outerSize: matSize, photoRect: matRect, seed: seed, scale: 2.0))
        let mat2 = try XCTUnwrap(FrameMaterialRenderer.renderMaterialImage(material: .walnut, outerSize: matSize, photoRect: matRect, seed: seed, scale: 2.0))
        XCTAssertTrue(mat1 === mat2)
        FrameMaterialRenderer.handleMemoryPressure()
        let matAfterPurge = try XCTUnwrap(FrameMaterialRenderer.renderMaterialImage(material: .walnut, outerSize: matSize, photoRect: matRect, seed: seed, scale: 2.0))
        XCTAssertFalse(mat1 === matAfterPurge)

        // FilmDevelopmentScheduler skips paused/occluded items cleanly and sets generous 0.25s tolerance.
        let scheduler = FilmDevelopmentScheduler()
        defer { scheduler.stopAll() }
        let now = Date()
        let developingID = UUID()
        let developingSettings = FilmLabSettings(stock: .classicInstant, developSpeed: .oneMinute, exposureStartedAt: now)

        scheduler.sync(items: [(developingID, developingSettings)], pausedIDs: [developingID], now: now)
        XCTAssertFalse(scheduler.isTicking)
        XCTAssertEqual(scheduler.trackedCount, 0)

        scheduler.sync(items: [(developingID, developingSettings)], now: now)
        XCTAssertTrue(scheduler.isTicking)
        XCTAssertEqual(scheduler.trackedCount, 1)
        XCTAssertEqual(scheduler.tickTimerTolerance ?? 0, 0.25, accuracy: 0.001)
    }

    func testFilmLabExactApertureInversionMultiPanelLayoutHalfFrameCaptionAnd120HzShake() throws {
        // Exact aperture inversion prevents double-insetting across all 6 film stocks.
        let photoSizes = [CGSize(width: 320, height: 240), CGSize(width: 200, height: 300), CGSize(width: 260, height: 260)]
        for stock in FilmStockKind.allCases {
            for photoSize in photoSizes {
                let insets = FilmLabEngine.stockBorderInsets(for: stock, photoSize: photoSize)
                let outerSize = CGSize(
                    width: photoSize.width + insets.left + insets.right,
                    height: photoSize.height + insets.top + insets.bottom
                )
                let aperture = FilmLabEngine.photoApertureRect(for: outerSize, stock: stock)
                XCTAssertEqual(aperture.minX, insets.left, accuracy: 0.05, "\(stock.rawValue) \(photoSize)")
                XCTAssertEqual(aperture.minY, insets.bottom, accuracy: 0.05, "\(stock.rawValue) \(photoSize)")
                XCTAssertEqual(aperture.width, photoSize.width, accuracy: 0.1, "\(stock.rawValue) \(photoSize)")
                XCTAssertEqual(aperture.height, photoSize.height, accuracy: 0.1, "\(stock.rawValue) \(photoSize)")
            }
        }

        // Photo booth strip adapts landscape frames to a 2x2 grid while keeping portrait frames as 4 stacked rows.
        let landscapePanels = FilmLabEngine.panelRects(for: CGSize(width: 340, height: 220), stock: .photoBoothStrip)
        XCTAssertEqual(landscapePanels.count, 4)
        XCTAssertGreaterThan(landscapePanels[1].minX, landscapePanels[0].maxX)
        let portraitPanels = FilmLabEngine.panelRects(for: CGSize(width: 120, height: 340), stock: .photoBoothStrip)
        XCTAssertEqual(portraitPanels.count, 4)
        XCTAssertEqual(portraitPanels[0].minX, portraitPanels[1].minX, accuracy: 0.01)

        // Half-frame caption renders cleanly above bottom sprockets without altering the outer sprocket row.
        let photo = makeTestPhoto()
        let seed = UUID(uuidString: "CAFEBABE-1111-2222-3333-444455556666")!
        let hfSize = CGSize(width: 280, height: 220)
        let hfPlain = try XCTUnwrap(FilmLabEngine.renderFilmFrame(
            image: photo, settings: FilmLabSettings(stock: .halfFramePair, developSpeed: .instant, caption: nil),
            progress: 1.0, outerSize: hfSize, seed: seed, scale: 1.0
        ))
        let hfCaptioned = try XCTUnwrap(FilmLabEngine.renderFilmFrame(
            image: photo, settings: FilmLabSettings(stock: .halfFramePair, developSpeed: .instant, caption: "Tokyo 35mm"),
            progress: 1.0, outerSize: hfSize, seed: seed, scale: 1.0
        ))
        XCTAssertGreaterThan(try XCTUnwrap(bottomChinChangedPixelCount(between: hfPlain, and: hfCaptioned, bottomHeightFraction: 0.22)), 20)

        // Googly Eyes opacity curve fades cleanly from 0 at unexposed to 1 at developed.
        XCTAssertEqual(FilmLabEngine.googlyEyesOpacity(forDevelopmentProgress: 0.0), 0.0, accuracy: 0.001)
        XCTAssertEqual(FilmLabEngine.googlyEyesOpacity(forDevelopmentProgress: 0.5), 0.5, accuracy: 0.05)
        XCTAssertEqual(FilmLabEngine.googlyEyesOpacity(forDevelopmentProgress: 1.0), 1.0, accuracy: 0.001)

        // 120Hz trackpad shakes (2.5pt per 8.33ms = 300 pt/s) accumulate cleanly and accelerate development.
        let detector = FilmShakeDetector()
        var t: TimeInterval = 100.0
        var x: CGFloat = 200
        var totalBoost = 0.0
        _ = detector.recordDragPoint(CGPoint(x: x, y: 100), timestamp: t)
        for cycle in 0..<8 {
            let dir: CGFloat = cycle.isMultiple(of: 2) ? 1 : -1
            for _ in 0..<14 {
                t += 1.0 / 120.0
                x += dir * 2.5
                totalBoost += detector.recordDragPoint(CGPoint(x: x, y: 100), timestamp: t)
            }
        }
        XCTAssertGreaterThan(totalBoost, 0.50, "120Hz sub-4pt drag steps must accumulate and trigger shake boost")
    }
}
