import AppKit
import CoreGraphics
import QuartzCore
import XCTest
@testable import Arras

final class SubjectCutoutTests: XCTestCase {

    // MARK: - SubjectEffectSettings Persistence & Clamping

    func testSubjectEffectSettingsCodableRoundTripAndPhotoItemCompatibility() throws {
        let original = SubjectEffectSettings(
            mode: .cutoutSticker,
            stickerOutlineEnabled: true,
            stickerOutlineColorHex: "#FF5A36",
            stickerOutlineWidth: 9.5,
            parallaxStrength: 1.25
        )
        let decoded = try JSONDecoder().decode(SubjectEffectSettings.self, from: JSONEncoder().encode(original))
        XCTAssertEqual(decoded, original)
        XCTAssertTrue(decoded.isActive)
        XCTAssertTrue(decoded.mode.requiresPro)

        var item = PhotoItem(filename: "dog.png", width: 320)
        item.subjectEffect = SubjectEffectSettings(
            mode: .depthParallax,
            stickerOutlineEnabled: false,
            stickerOutlineColorHex: "#112233",
            stickerOutlineWidth: 4,
            parallaxStrength: 0.85
        )
        let decodedItem = try JSONDecoder().decode(PhotoItem.self, from: JSONEncoder().encode(item))
        XCTAssertEqual(decodedItem.subjectEffect, item.subjectEffect)

        let legacyJSON = """
        {
          "id": "81C49F4A-12E2-4B39-A6A7-420A19B1D514",
          "filename": "legacy.jpg",
          "frameString": "{{20, 40}, {300, 200}}",
          "widgetWidth": 300,
          "isLocked": false,
          "isVisible": true
        }
        """
        XCTAssertNil(try JSONDecoder().decode(PhotoItem.self, from: Data(legacyJSON.utf8)).subjectEffect)
    }

    func testSubjectEffectSettingsUnknownModeFallbackAndRangeClamping() throws {
        let highJSON = """
        { "mode": "futureHologram3D", "stickerOutlineEnabled": false, "stickerOutlineColorHex": "#ABCDEF", "stickerOutlineWidth": 99.0, "parallaxStrength": 4.5 }
        """
        let high = try JSONDecoder().decode(SubjectEffectSettings.self, from: Data(highJSON.utf8))
        XCTAssertEqual(high.mode, .none)
        XCTAssertFalse(high.isActive)
        XCTAssertFalse(high.stickerOutlineEnabled)
        XCTAssertEqual(high.stickerOutlineColorHex, "#ABCDEF")
        XCTAssertEqual(high.stickerOutlineWidth, 14.0, accuracy: 0.0001)
        XCTAssertEqual(high.parallaxStrength, 1.5, accuracy: 0.0001)

        let lowJSON = """
        { "mode": "depthParallax", "stickerOutlineWidth": -10.0, "parallaxStrength": 0.01 }
        """
        let low = try JSONDecoder().decode(SubjectEffectSettings.self, from: Data(lowJSON.utf8))
        XCTAssertEqual(low.mode, .depthParallax)
        XCTAssertTrue(low.stickerOutlineEnabled)
        XCTAssertEqual(low.stickerOutlineColorHex, SubjectEffectSettings.defaultOutlineColorHex)
        XCTAssertEqual(low.stickerOutlineWidth, 2.0, accuracy: 0.0001)
        XCTAssertEqual(low.parallaxStrength, 0.25, accuracy: 0.0001)

        let clampedLow = SubjectEffectSettings(mode: .cutoutSticker, stickerOutlineWidth: 0.5, parallaxStrength: -2.0)
        XCTAssertEqual(clampedLow.stickerOutlineWidth, 2.0, accuracy: 0.0001)
        XCTAssertEqual(clampedLow.parallaxStrength, 0.25, accuracy: 0.0001)

        let clampedHigh = SubjectEffectSettings(mode: .cutoutSticker, stickerOutlineWidth: 42.0, parallaxStrength: 9.0)
        XCTAssertEqual(clampedHigh.stickerOutlineWidth, 14.0, accuracy: 0.0001)
        XCTAssertEqual(clampedHigh.parallaxStrength, 1.5, accuracy: 0.0001)

        let nonFinite = SubjectEffectSettings(mode: .cutoutSticker, stickerOutlineWidth: .nan, parallaxStrength: .infinity)
        XCTAssertEqual(nonFinite.stickerOutlineWidth, 6.0, accuracy: 0.0001)
        XCTAssertEqual(nonFinite.parallaxStrength, 1.0, accuracy: 0.0001)
    }

    // MARK: - Deterministic Sticker & Background Rendering

    func testRenderStickerImageOutlineDisabledVsEnabledWithSyntheticCircularMask() throws {
        let size = 200
        let sourceCG = try makeSolidImage(width: size, height: size, red: 0.16, green: 0.52, blue: 0.88)
        let mask = try makeCircularMask(width: size, height: size, radius: 48, alphaChannel: false)

        let noOutlineSettings = SubjectEffectSettings(mode: .cutoutSticker, stickerOutlineEnabled: false, stickerOutlineColorHex: "#FFFFFF", stickerOutlineWidth: 10)
        let withOutlineSettings = SubjectEffectSettings(mode: .cutoutSticker, stickerOutlineEnabled: true, stickerOutlineColorHex: "#FFFFFF", stickerOutlineWidth: 10)

        let noOutline = try XCTUnwrap(SubjectCutoutEngine.shared.renderStickerImage(
            from: sourceCG,
            mask: mask,
            settings: noOutlineSettings
        ))
        let withOutline = try XCTUnwrap(SubjectCutoutEngine.renderStickerImage(
            from: sourceCG,
            mask: mask,
            settings: withOutlineSettings
        ))

        let noOutlineCG = try XCTUnwrap(AppStoreGraphics.cgImage(from: noOutline))
        let withOutlineCG = try XCTUnwrap(AppStoreGraphics.cgImage(from: withOutline))
        let noPad = Int(SubjectCutoutEngine.stickerPaddingPixels(imageExtent: CGRect(x: 0, y: 0, width: size, height: size), settings: noOutlineSettings, scale: 1.0).padPx)
        let outPad = Int(SubjectCutoutEngine.stickerPaddingPixels(imageExtent: CGRect(x: 0, y: 0, width: size, height: size), settings: withOutlineSettings, scale: 1.0).padPx)

        XCTAssertEqual(noOutlineCG.width, size + noPad * 2)
        XCTAssertEqual(noOutlineCG.height, size + noPad * 2)
        XCTAssertEqual(withOutlineCG.width, size + outPad * 2)
        XCTAssertEqual(withOutlineCG.height, size + outPad * 2)
        XCTAssertEqual(withOutline.size.width, CGFloat(withOutlineCG.width), accuracy: 0.01)
        XCTAssertEqual(withOutline.size.height, CGFloat(withOutlineCG.height), accuracy: 0.01)

        let noBytes = try readRGBABytes(from: noOutlineCG)
        let outBytes = try readRGBABytes(from: withOutlineCG)

        for (x, y) in [(0, 0), (noOutlineCG.width - 1, 0), (0, noOutlineCG.height - 1), (noOutlineCG.width - 1, noOutlineCG.height - 1)] {
            XCTAssertEqual(pixel(in: noBytes, width: noOutlineCG.width, x: x, y: y).a, 0)
        }
        for (x, y) in [(0, 0), (withOutlineCG.width - 1, 0), (0, withOutlineCG.height - 1), (withOutlineCG.width - 1, withOutlineCG.height - 1)] {
            XCTAssertEqual(pixel(in: outBytes, width: withOutlineCG.width, x: x, y: y).a, 0)
        }

        let centerNo = pixel(in: noBytes, width: noOutlineCG.width, x: noOutlineCG.width / 2, y: noOutlineCG.height / 2)
        let centerOut = pixel(in: outBytes, width: withOutlineCG.width, x: withOutlineCG.width / 2, y: withOutlineCG.height / 2)
        XCTAssertEqual(centerNo.a, 255)
        XCTAssertEqual(centerOut.a, 255)
        XCTAssertGreaterThan(Int(centerOut.b), Int(centerOut.r) + 100)

        // 5px outside the 48px subject radius should be opaque white only with outline enabled.
        let rimNo = pixel(in: noBytes, width: noOutlineCG.width, x: noPad + 153, y: noPad + 100)
        let rimOut = pixel(in: outBytes, width: withOutlineCG.width, x: outPad + 153, y: outPad + 100)
        XCTAssertLessThan(rimNo.a, 80)
        XCTAssertGreaterThan(min(rimOut.r, rimOut.g, rimOut.b, rimOut.a), 240)

        XCTAssertGreaterThan(countPixels(in: outBytes, minAlpha: 8), countPixels(in: noBytes, minAlpha: 8))
        XCTAssertGreaterThan(countPixels(in: outBytes, minAlpha: 220), countPixels(in: noBytes, minAlpha: 220))
    }

    func testRenderStickerSupportsAlphaMaskAndBackgroundFillIsOpaque() throws {
        let size = 160
        let sourceCG = try makeSolidImage(width: size, height: size, red: 0.85, green: 0.35, blue: 0.25)
        let alphaMask = try makeCircularMask(width: size, height: size, radius: 36, alphaChannel: true)

        let sticker = try XCTUnwrap(SubjectCutoutEngine.renderStickerImage(
            from: sourceCG,
            mask: alphaMask,
            settings: SubjectEffectSettings(mode: .cutoutSticker, stickerOutlineEnabled: true, stickerOutlineColorHex: "#FDE047", stickerOutlineWidth: 8)
        ))
        let stickerCG = try XCTUnwrap(AppStoreGraphics.cgImage(from: sticker))
        let stickerBytes = try readRGBABytes(from: stickerCG)
        XCTAssertEqual(pixel(in: stickerBytes, width: stickerCG.width, x: 0, y: 0).a, 0)
        XCTAssertEqual(pixel(in: stickerBytes, width: stickerCG.width, x: stickerCG.width / 2, y: stickerCG.height / 2).a, 255)

        let bg = try XCTUnwrap(SubjectCutoutEngine.renderBackgroundImage(from: sourceCG, mask: alphaMask))
        let bgCG = try XCTUnwrap(AppStoreGraphics.cgImage(from: bg))
        XCTAssertEqual(bgCG.width, size)
        XCTAssertEqual(bgCG.height, size)
        let bgBytes = try readRGBABytes(from: bgCG)
        XCTAssertEqual(pixel(in: bgBytes, width: size, x: 0, y: 0).a, 255)
        XCTAssertEqual(pixel(in: bgBytes, width: size, x: size / 2, y: size / 2).a, 255)

        let stats = try XCTUnwrap(SubjectCutoutEngine.analyzeMaskCoverage(alphaMask))
        XCTAssertGreaterThan(stats.coverage, 0.1)
        XCTAssertEqual(stats.boundsNormalized.midX, 0.5, accuracy: 0.04)
        XCTAssertEqual(stats.boundsNormalized.midY, 0.5, accuracy: 0.04)
    }

    func testExtractLayersFallbackForTinyImage() async throws {
        await SubjectCutoutEngine.shared.clearCache()
        let tinyCG = try makeSolidImage(width: 12, height: 12, red: 0.5, green: 0.5, blue: 0.5)
        let tinyImage = NSImage(cgImage: tinyCG, size: CGSize(width: 12, height: 12))

        let result = await SubjectCutoutEngine.shared.extractLayers(
            from: tinyImage,
            filename: "tiny.png",
            settings: SubjectEffectSettings(mode: .cutoutSticker)
        )
        XCTAssertFalse(result.hasDetectedSubject)
        XCTAssertEqual(result.subjectBoundsNormalized, .zero)
        XCTAssertEqual(result.cutoutImage.size, tinyImage.size)
        XCTAssertEqual(result.stickerImage.size, tinyImage.size)
        XCTAssertEqual(result.backgroundImage.size, tinyImage.size)
    }

    func testCutoutEngineCacheStaysBoundedAndReusesMaskAcrossOutlineChanges() async throws {
        await SubjectCutoutEngine.shared.clearCache()
        let blankCG = try makeSolidImage(width: 64, height: 64, red: 0.4, green: 0.4, blue: 0.4)
        let blankImage = NSImage(cgImage: blankCG, size: CGSize(width: 64, height: 64))

        for step in 0..<72 {
            let settings = SubjectEffectSettings(
                mode: .cutoutSticker,
                stickerOutlineEnabled: true,
                stickerOutlineColorHex: String(format: "#%06X", step),
                stickerOutlineWidth: 2.0 + CGFloat(step) * 0.1
            )
            _ = await SubjectCutoutEngine.shared.extractLayers(from: blankImage, filename: "cache-bound.png", settings: settings)
        }

        let entryCount = await SubjectCutoutEngine.shared.cachedEntryCount
        let maskCount = await SubjectCutoutEngine.shared.cachedMaskCount
        let totalBytes = await SubjectCutoutEngine.shared.cachedTotalBytes
        XCTAssertGreaterThan(entryCount, 0)
        XCTAssertLessThanOrEqual(entryCount, SubjectCutoutEngine.maxCacheEntries)
        XCTAssertEqual(maskCount, 1)
        XCTAssertGreaterThan(totalBytes, 0)
        XCTAssertLessThanOrEqual(totalBytes, SubjectCutoutEngine.maxCacheBytes + SubjectCutoutEngine.maxMaskCacheBytes)

        // Memory-pressure purge clears both result and Vision mask caches immediately.
        await SubjectCutoutEngine.shared.handleMemoryPressure()
        let clearedEntries = await SubjectCutoutEngine.shared.cachedEntryCount
        let clearedMasks = await SubjectCutoutEngine.shared.cachedMaskCount
        let clearedBytes = await SubjectCutoutEngine.shared.cachedTotalBytes
        XCTAssertEqual(clearedEntries, 0)
        XCTAssertEqual(clearedMasks, 0)
        XCTAssertEqual(clearedBytes, 0)
    }

    func testCutoutEngineByteBudgetEvictsAndTracksExactCosts() async throws {
        // Each 128x128 RGBA8 bitmap is 65,536 bytes; a 160 KB result budget holds at most 2 entries.
        let byteLimit = 160 * 1024
        let engine = SubjectCutoutEngine(maxCacheBytes: byteLimit, maxMaskCacheBytes: 64 * 1024)
        let cg = try makeSolidImage(width: 128, height: 128, red: 0.3, green: 0.4, blue: 0.5)
        let image = NSImage(cgImage: cg, size: CGSize(width: 128, height: 128))
        let expectedSingleCost = cg.bytesPerRow * cg.height

        for step in 0..<6 {
            let settings = SubjectEffectSettings(
                mode: .cutoutSticker,
                stickerOutlineEnabled: true,
                stickerOutlineColorHex: String(format: "#%06X", step + 1),
                stickerOutlineWidth: 4
            )
            let result = await engine.extractLayers(from: image, filename: "budget-\(step).png", settings: settings)
            XCTAssertEqual(SubjectCutoutEngine.estimatedByteCost(of: result), expectedSingleCost)
        }

        let resultBytes = await engine.cachedResultBytes
        let entryCount = await engine.cachedEntryCount
        XCTAssertGreaterThan(entryCount, 0)
        XCTAssertLessThanOrEqual(resultBytes, byteLimit)
        XCTAssertLessThanOrEqual(entryCount, byteLimit / expectedSingleCost)

        await engine.handleMemoryPressure()
        let purgedBytes = await engine.cachedTotalBytes
        let purgedEntries = await engine.cachedEntryCount
        let purgedMasks = await engine.cachedMaskCount
        XCTAssertEqual(purgedBytes, 0)
        XCTAssertEqual(purgedEntries, 0)
        XCTAssertEqual(purgedMasks, 0)
    }

    func testTargetPixelSizeDownsamplingAndModeSpecificComposition() async throws {
        // Downsampling clamps target bounds to 64...1440 px and preserves aspect ratio.
        let largeCG = try makeSolidImage(width: 2000, height: 1000, red: 0.2, green: 0.5, blue: 0.7)
        let fitted = SubjectCutoutEngine.downsampledImage(largeCG, fitting: CGSize(width: 800, height: 800))
        XCTAssertEqual(fitted.width, 800)
        XCTAssertEqual(fitted.height, 400)

        let clampedHigh = SubjectCutoutEngine.downsampledImage(largeCG, fitting: CGSize(width: 4000, height: 4000))
        XCTAssertEqual(clampedHigh.width, 1440)
        XCTAssertEqual(clampedHigh.height, 720)

        let clampedLow = SubjectCutoutEngine.downsampledImage(largeCG, fitting: CGSize(width: 12, height: 12))
        XCTAssertEqual(clampedLow.width, 64)
        XCTAssertEqual(clampedLow.height, 32)

        // Small images are never upscaled.
        let smallCG = try makeSolidImage(width: 120, height: 80, red: 0.5, green: 0.5, blue: 0.5)
        let unchanged = SubjectCutoutEngine.downsampledImage(smallCG, fitting: CGSize(width: 800, height: 800))
        XCTAssertEqual(unchanged.width, 120)
        XCTAssertEqual(unchanged.height, 80)

        // extractLayers respects targetPixelSize and shrinks retained bitmap memory dramatically.
        let engine = SubjectCutoutEngine()
        let largeImage = NSImage(cgImage: largeCG, size: CGSize(width: 400, height: 200))
        let downsampledResult = await engine.extractLayers(
            from: largeImage,
            filename: "large-downsample.png",
            settings: SubjectEffectSettings(mode: .cutoutSticker),
            targetPixelSize: CGSize(width: 400, height: 400)
        )
        let resultCG = try XCTUnwrap(AppStoreGraphics.cgImage(from: downsampledResult.cutoutImage))
        XCTAssertEqual(resultCG.width, 400)
        XCTAssertEqual(resultCG.height, 200)
        XCTAssertEqual(downsampledResult.cutoutImage.size, CGSize(width: 400, height: 200))
        let downsampledBytes = await engine.cachedResultBytes
        XCTAssertLessThan(downsampledBytes, largeCG.bytesPerRow * largeCG.height / 10)

        // Mode-specific rendering skips unused CI pipelines and shares cutoutImage for the unused slot.
        let size = 160
        let sourceCG = try makeSolidImage(width: size, height: size, red: 0.16, green: 0.52, blue: 0.88)
        let mask = try makeCircularMask(width: size, height: size, radius: 42, alphaChannel: false)

        let stickerResult = SubjectCutoutEngine.composeLayers(
            from: sourceCG,
            mask: mask,
            settings: SubjectEffectSettings(mode: .cutoutSticker, stickerOutlineEnabled: true, stickerOutlineColorHex: "#FFFFFF", stickerOutlineWidth: 8)
        )
        XCTAssertTrue(stickerResult.hasDetectedSubject)
        XCTAssertTrue(stickerResult.backgroundImage === stickerResult.cutoutImage)
        XCTAssertFalse(stickerResult.stickerImage === stickerResult.cutoutImage)

        let parallaxResult = SubjectCutoutEngine.composeLayers(
            from: sourceCG,
            mask: mask,
            settings: SubjectEffectSettings(mode: .depthParallax, parallaxStrength: 1.0)
        )
        XCTAssertTrue(parallaxResult.hasDetectedSubject)
        XCTAssertTrue(parallaxResult.stickerImage === parallaxResult.cutoutImage)
        XCTAssertFalse(parallaxResult.backgroundImage === parallaxResult.cutoutImage)

        let parallaxBgCG = try XCTUnwrap(AppStoreGraphics.cgImage(from: parallaxResult.backgroundImage))
        let parallaxBgBytes = try readRGBABytes(from: parallaxBgCG)
        XCTAssertEqual(pixel(in: parallaxBgBytes, width: size, x: 0, y: 0).a, 255)
        XCTAssertEqual(pixel(in: parallaxBgBytes, width: size, x: size / 2, y: size / 2).a, 255)
    }

    // MARK: - Parallax Offset Math

    func testParallaxOffsetsCenteredFarClampedOppositeSignsAndReduceMotion() {
        let frame = NSRect(x: 400, y: 300, width: 320, height: 240)
        let center = NSPoint(x: frame.midX, y: frame.midY)

        let centered = SubjectParallaxOverlayController.parallaxOffsets(pointerInScreen: center, windowFrame: frame, strength: 1.0, reduceMotion: false)
        XCTAssertEqual(centered.foreground.x, 0, accuracy: 0.0001)
        XCTAssertEqual(centered.foreground.y, 0, accuracy: 0.0001)
        XCTAssertEqual(centered.background.x, 0, accuracy: 0.0001)
        XCTAssertEqual(centered.background.y, 0, accuracy: 0.0001)
        XCTAssertEqual(centered.tiltX, 0, accuracy: 0.0001)
        XCTAssertEqual(centered.tiltY, 0, accuracy: 0.0001)

        let upperRight = SubjectParallaxOverlayController.parallaxOffsets(pointerInScreen: NSPoint(x: center.x + 220, y: center.y + 180), windowFrame: frame, strength: 1.0, reduceMotion: false)
        XCTAssertGreaterThan(upperRight.foreground.x, 0)
        XCTAssertGreaterThan(upperRight.foreground.y, 0)
        XCTAssertLessThan(upperRight.background.x, 0)
        XCTAssertLessThan(upperRight.background.y, 0)
        XCTAssertLessThan(upperRight.foreground.x * upperRight.background.x, 0)
        XCTAssertLessThan(upperRight.foreground.y * upperRight.background.y, 0)

        for strength in [CGFloat(0.5), 1.0, 1.5] {
            let farPos = SubjectParallaxOverlayController.parallaxOffsets(pointerInScreen: NSPoint(x: center.x + 50_000, y: center.y + 50_000), windowFrame: frame, strength: strength, reduceMotion: false)
            XCTAssertLessThanOrEqual(abs(farPos.foreground.x), 9.0 * strength + 0.0001)
            XCTAssertLessThanOrEqual(abs(farPos.foreground.y), 9.0 * strength + 0.0001)
            XCTAssertGreaterThan(farPos.foreground.x, 8.9 * strength)
            XCTAssertLessThanOrEqual(abs(farPos.background.x), 4.0 * strength + 0.0001)
            XCTAssertLessThanOrEqual(abs(farPos.background.y), 4.0 * strength + 0.0001)
            XCTAssertLessThan(farPos.background.x, -3.9 * strength)
            XCTAssertLessThanOrEqual(abs(farPos.tiltX), 3.5 + 0.0001)
            XCTAssertLessThanOrEqual(abs(farPos.tiltY), 3.5 + 0.0001)

            let farNeg = SubjectParallaxOverlayController.parallaxOffsets(pointerInScreen: NSPoint(x: center.x - 50_000, y: center.y - 50_000), windowFrame: frame, strength: strength, reduceMotion: false)
            XCTAssertLessThan(farNeg.foreground.x, -8.9 * strength)
            XCTAssertGreaterThan(farNeg.background.x, 3.9 * strength)
            XCTAssertLessThanOrEqual(abs(farNeg.tiltX), 3.5 + 0.0001)
            XCTAssertLessThanOrEqual(abs(farNeg.tiltY), 3.5 + 0.0001)
        }

        let reduced = SubjectParallaxOverlayController.parallaxOffsets(pointerInScreen: NSPoint(x: center.x + 50_000, y: center.y - 50_000), windowFrame: frame, strength: 1.5, reduceMotion: true)
        XCTAssertEqual(reduced.foreground, .zero)
        XCTAssertEqual(reduced.background, .zero)
        XCTAssertEqual(reduced.tiltX, 0)
        XCTAssertEqual(reduced.tiltY, 0)
    }

    // MARK: - Parallax Overlay Controller Lifecycle

    @MainActor
    func testParallaxOverlayControllerRefCountsSharedPointerMonitorAndRespectsReduceMotion() throws {
        let initialCount = DesktopPointerMonitor.shared.observerCount
        let bgImage = NSImage(cgImage: try makeSolidImage(width: 120, height: 120, red: 0.2, green: 0.3, blue: 0.4), size: CGSize(width: 120, height: 120))
        let fgImage = NSImage(cgImage: try makeSolidImage(width: 120, height: 120, red: 0.9, green: 0.5, blue: 0.2), size: CGSize(width: 120, height: 120))

        let hostA = NSView(frame: NSRect(x: 0, y: 0, width: 240, height: 180))
        let hostB = NSView(frame: NSRect(x: 0, y: 0, width: 240, height: 180))
        let simulatedFrame = NSRect(x: 200, y: 200, width: 240, height: 180)

        let controllerA = SubjectParallaxOverlayController()
        controllerA.reduceMotionOverride = false
        controllerA.windowFrameProvider = { simulatedFrame }
        controllerA.attach(to: hostA, backgroundImage: bgImage, foregroundImage: fgImage, strength: 1.0)
        defer { controllerA.detach() }

        XCTAssertTrue(controllerA.isAttached)
        XCTAssertTrue(controllerA.isTrackingPointer)
        XCTAssertEqual(DesktopPointerMonitor.shared.observerCount, initialCount + 1)
        XCTAssertEqual(controllerA.containerLayer.sublayerTransform.m34, -1.0 / 900.0, accuracy: 0.000001)

        // Shared pointer monitor drives non-identity transforms.
        DesktopPointerMonitor.shared.simulatePointerMove(to: NSPoint(x: 900, y: 700))
        XCTAssertFalse(CATransform3DEqualToTransform(controllerA.foregroundLayer.transform, CATransform3DIdentity))
        XCTAssertFalse(CATransform3DEqualToTransform(controllerA.backgroundLayer.transform, CATransform3DIdentity))
        XCTAssertEqual(controllerA.containerLayer.sublayerTransform.m34, -1.0 / 900.0, accuracy: 0.000001)

        // Second attached controller shares the single DesktopPointerMonitor.
        let controllerB = SubjectParallaxOverlayController()
        controllerB.reduceMotionOverride = false
        controllerB.attach(to: hostB, backgroundImage: bgImage, foregroundImage: fgImage, strength: 1.2)
        defer { controllerB.detach() }
        XCTAssertEqual(DesktopPointerMonitor.shared.observerCount, initialCount + 2)

        // Enabling Reduce Motion snaps all layers strictly to `.identity` and drops its monitor observer.
        controllerA.reduceMotionOverride = true
        XCTAssertFalse(controllerA.isTrackingPointer)
        XCTAssertEqual(DesktopPointerMonitor.shared.observerCount, initialCount + 1)
        XCTAssertTrue(CATransform3DEqualToTransform(controllerA.foregroundLayer.transform, CATransform3DIdentity))
        XCTAssertTrue(CATransform3DEqualToTransform(controllerA.backgroundLayer.transform, CATransform3DIdentity))
        XCTAssertTrue(CATransform3DEqualToTransform(controllerA.containerLayer.sublayerTransform, CATransform3DIdentity))

        // Detaching clears contents/layers and tears down DesktopPointerMonitor cleanly to 0.
        controllerA.detach()
        XCTAssertFalse(controllerA.isAttached)
        XCTAssertNil(controllerA.containerLayer.superlayer)
        XCTAssertNil(controllerA.backgroundLayer.contents)
        XCTAssertNil(controllerA.foregroundLayer.contents)

        controllerB.detach()
        XCTAssertFalse(controllerB.isAttached)
        XCTAssertFalse(controllerB.isTrackingPointer)
        XCTAssertEqual(DesktopPointerMonitor.shared.observerCount, 0)
        XCTAssertFalse(DesktopPointerMonitor.shared.isMonitoring)
    }

    @MainActor
    func testParallaxSetActiveAndSubPixelDeadband() throws {
        let initialCount = DesktopPointerMonitor.shared.observerCount
        let bgImage = NSImage(cgImage: try makeSolidImage(width: 120, height: 120, red: 0.2, green: 0.3, blue: 0.4), size: CGSize(width: 120, height: 120))
        let fgImage = NSImage(cgImage: try makeSolidImage(width: 120, height: 120, red: 0.9, green: 0.5, blue: 0.2), size: CGSize(width: 120, height: 120))
        let host = NSView(frame: NSRect(x: 0, y: 0, width: 240, height: 180))
        let simulatedFrame = NSRect(x: 200, y: 200, width: 240, height: 180)

        let controller = SubjectParallaxOverlayController()
        controller.reduceMotionOverride = false
        controller.windowFrameProvider = { simulatedFrame }
        controller.attach(to: host, backgroundImage: bgImage, foregroundImage: fgImage, strength: 1.0)
        defer { controller.detach() }

        XCTAssertTrue(controller.isActive)
        XCTAssertTrue(controller.isTrackingPointer)
        XCTAssertEqual(DesktopPointerMonitor.shared.observerCount, initialCount + 1)
        XCTAssertEqual(controller.committedTransformCount, 0)

        // Large pointer move commits transform once.
        DesktopPointerMonitor.shared.simulatePointerMove(to: NSPoint(x: 820, y: 650))
        XCTAssertEqual(controller.committedTransformCount, 1)
        let frozenFG = controller.foregroundLayer.transform
        let frozenBG = controller.backgroundLayer.transform
        XCTAssertFalse(CATransform3DEqualToTransform(frozenFG, CATransform3DIdentity))

        // Tiny pointer micro-moves inside deadband (< 0.1 pt foreground shift & < 0.05 deg tilt) skip CATransaction.
        DesktopPointerMonitor.shared.simulatePointerMove(to: NSPoint(x: 820.5, y: 650.5))
        DesktopPointerMonitor.shared.simulatePointerMove(to: NSPoint(x: 821.0, y: 650.2))
        XCTAssertEqual(controller.committedTransformCount, 1)
        XCTAssertTrue(CATransform3DEqualToTransform(controller.foregroundLayer.transform, frozenFG))

        // setActive(false) immediately unsubscribes from DesktopPointerMonitor and freezes pose.
        controller.setActive(false)
        XCTAssertFalse(controller.isActive)
        XCTAssertFalse(controller.isTrackingPointer)
        XCTAssertEqual(DesktopPointerMonitor.shared.observerCount, initialCount)
        XCTAssertTrue(CATransform3DEqualToTransform(controller.foregroundLayer.transform, frozenFG))
        XCTAssertTrue(CATransform3DEqualToTransform(controller.backgroundLayer.transform, frozenBG))

        // Direct pointer updates while inactive are ignored and keep pose frozen.
        controller.updateParallax(forScreenPoint: NSPoint(x: 0, y: 0))
        XCTAssertEqual(controller.committedTransformCount, 1)
        XCTAssertTrue(CATransform3DEqualToTransform(controller.foregroundLayer.transform, frozenFG))

        // setActive(true) re-subscribes and resumes tracking cleanly.
        controller.setActive(true)
        XCTAssertTrue(controller.isActive)
        XCTAssertTrue(controller.isTrackingPointer)
        XCTAssertEqual(DesktopPointerMonitor.shared.observerCount, initialCount + 1)

        DesktopPointerMonitor.shared.simulatePointerMove(to: NSPoint(x: 20, y: 40))
        XCTAssertEqual(controller.committedTransformCount, 2)
        XCTAssertFalse(CATransform3DEqualToTransform(controller.foregroundLayer.transform, frozenFG))

        controller.detach()
        XCTAssertEqual(DesktopPointerMonitor.shared.observerCount, 0)
    }

    // MARK: - Wave A Unclipped Sticker Margins, Alpha Hit-Test & Parallax Lifecycle Tests

    func testUnclippedStickerOutlineAtAllPhotoEdgesExpandedFrameAndHitTest() throws {
        let size = 120
        let sourceCG = try makeSolidImage(width: size, height: size, red: 0.22, green: 0.48, blue: 0.85)
        // Subject touches ALL 4 edges of the photo (portrait reaching frame borders).
        let fullEdgeMask = try makeSolidImage(width: size, height: size, red: 1, green: 1, blue: 1)
        let settings = SubjectEffectSettings(
            mode: .cutoutSticker,
            stickerOutlineEnabled: true,
            stickerOutlineColorHex: "#FFFFFF",
            stickerOutlineWidth: 10
        )

        let rendered = try XCTUnwrap(SubjectCutoutEngine.renderStickerImageWithPadding(
            from: sourceCG,
            mask: fullEdgeMask,
            settings: settings
        ))
        let cg = try XCTUnwrap(AppStoreGraphics.cgImage(from: rendered.image))
        let pad = Int(SubjectCutoutEngine.stickerPaddingPixels(imageExtent: CGRect(x: 0, y: 0, width: size, height: size), settings: settings, scale: 1.0).padPx)
        XCTAssertGreaterThan(pad, 10)
        XCTAssertEqual(cg.width, size + pad * 2)
        XCTAssertEqual(cg.height, size + pad * 2)
        XCTAssertEqual(rendered.paddingNormalized.left, CGFloat(pad) / CGFloat(size), accuracy: 0.0001)
        XCTAssertEqual(rendered.paddingNormalized.top, CGFloat(pad) / CGFloat(size), accuracy: 0.0001)

        // Verify white outline extends cleanly OUTSIDE original photo edge into expanded margin on all 4 sides.
        let bytes = try readRGBABytes(from: cg)
        let leftMargin = pixel(in: bytes, width: cg.width, x: pad - 5, y: cg.height / 2)
        let rightMargin = pixel(in: bytes, width: cg.width, x: pad + size + 4, y: cg.height / 2)
        let topMargin = pixel(in: bytes, width: cg.width, x: cg.width / 2, y: pad - 5)
        let bottomMargin = pixel(in: bytes, width: cg.width, x: cg.width / 2, y: pad + size + 4)
        for sample in [leftMargin, rightMargin, topMargin, bottomMargin] {
            XCTAssertGreaterThan(min(sample.r, sample.g, sample.b, sample.a), 235, "Outline must extend unclipped into margin")
        }

        // Compose layers and verify expandedStickerFrame & alpha hit-testing.
        let circularMask = try makeCircularMask(width: size, height: size, radius: 36, alphaChannel: false)
        let result = SubjectCutoutEngine.composeLayers(from: sourceCG, mask: circularMask, settings: settings)
        let photoRect = CGRect(x: 50, y: 60, width: 240, height: 240)
        let expanded = result.expandedStickerFrame(around: photoRect)
        XCTAssertEqual(expanded.midX, photoRect.midX, accuracy: 0.01)
        XCTAssertEqual(expanded.midY, photoRect.midY, accuracy: 0.01)
        XCTAssertGreaterThan(expanded.width, photoRect.width + 20)
        XCTAssertTrue(result.containsSubject(atNormalizedPoint: CGPoint(x: 0.5, y: 0.5)))
        XCTAssertFalse(result.containsSubject(atNormalizedPoint: CGPoint(x: 0.02, y: 0.02)))

        // Sticker expansion points helper matches ceil(outline + blur * 3).
        XCTAssertEqual(SubjectCutoutEngine.stickerContentExpansionPoints(outlineWidth: 8, shadowBlur: 6), 26, accuracy: 0.001)
    }

    @MainActor
    func testParallaxDeinitCleansUpPointerObserverNotifiesForegroundOffsetAndPreservesPoseOnRelayout() throws {
        let baseline = DesktopPointerMonitor.shared.observerCount
        let bgImage = NSImage(cgImage: try makeSolidImage(width: 120, height: 120, red: 0.2, green: 0.3, blue: 0.4), size: CGSize(width: 120, height: 120))
        let fgImage = NSImage(cgImage: try makeSolidImage(width: 120, height: 120, red: 0.9, green: 0.5, blue: 0.2), size: CGSize(width: 120, height: 120))
        let host = NSView(frame: NSRect(x: 0, y: 0, width: 240, height: 180))

        // Deallocation without explicit detach() must release DesktopPointerMonitor observer immediately.
        do {
            let scoped = SubjectParallaxOverlayController()
            scoped.reduceMotionOverride = false
            scoped.attach(to: host, backgroundImage: bgImage, foregroundImage: fgImage, strength: 1.0)
            XCTAssertEqual(DesktopPointerMonitor.shared.observerCount, baseline + 1)
        }
        XCTAssertEqual(DesktopPointerMonitor.shared.observerCount, baseline)

        let controller = SubjectParallaxOverlayController()
        controller.reduceMotionOverride = false
        controller.windowFrameProvider = { NSRect(x: 200, y: 200, width: 240, height: 180) }
        var reportedOffsets: [CGPoint] = []
        controller.onForegroundOffsetChanged = { reportedOffsets.append($0) }
        controller.attach(to: host, backgroundImage: bgImage, foregroundImage: fgImage, strength: 1.0)
        defer { controller.detach() }

        // Matched contentsGravity & unclipped foregroundLayer so Googly Eyes follow smoothly.
        XCTAssertEqual(controller.backgroundLayer.contentsGravity, controller.foregroundLayer.contentsGravity)
        XCTAssertFalse(controller.foregroundLayer.masksToBounds)

        DesktopPointerMonitor.shared.simulatePointerMove(to: NSPoint(x: 760, y: 620))
        let shiftedTransform = controller.foregroundLayer.transform
        XCTAssertFalse(CATransform3DEqualToTransform(shiftedTransform, CATransform3DIdentity))
        XCTAssertEqual(reportedOffsets.count, 1)
        XCTAssertGreaterThan(hypot(reportedOffsets[0].x, reportedOffsets[0].y), 1.0)

        // Calling update() (as during relayout) preserves current parallax pose instead of snapping flat.
        controller.update(backgroundImage: bgImage, foregroundImage: fgImage, frame: host.bounds, strength: 1.0)
        XCTAssertTrue(CATransform3DEqualToTransform(controller.foregroundLayer.transform, shiftedTransform))

        controller.snapToIdentityImmediately()
        XCTAssertEqual(reportedOffsets.last, .zero)
    }

    // MARK: - Synthetic Image & Pixel Helpers

    private func makeSolidImage(width: Int, height: Int, red: CGFloat, green: CGFloat, blue: CGFloat) throws -> CGImage {
        let ctx = try XCTUnwrap(CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: AppStoreGraphics.sRGBColorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        ctx.setFillColor(red: red, green: green, blue: blue, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return try XCTUnwrap(ctx.makeImage())
    }

    private func makeCircularMask(width: Int, height: Int, radius: CGFloat, alphaChannel: Bool) throws -> CGImage {
        let ctx = try XCTUnwrap(CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: alphaChannel ? AppStoreGraphics.sRGBColorSpace : AppStoreGraphics.grayColorSpace,
            bitmapInfo: (alphaChannel ? CGImageAlphaInfo.premultipliedLast : .none).rawValue
        ))
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        if alphaChannel {
            ctx.clear(bounds)
            ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        } else {
            ctx.setFillColor(gray: 0, alpha: 1)
            ctx.fill(bounds)
            ctx.setFillColor(gray: 1, alpha: 1)
        }
        ctx.fillEllipse(in: CGRect(x: CGFloat(width) * 0.5 - radius, y: CGFloat(height) * 0.5 - radius, width: radius * 2, height: radius * 2))
        return try XCTUnwrap(ctx.makeImage())
    }

    private func readRGBABytes(from image: CGImage) throws -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let ctx = try XCTUnwrap(CGContext(
            data: &bytes,
            width: image.width,
            height: image.height,
            bitsPerComponent: 8,
            bytesPerRow: image.width * 4,
            space: AppStoreGraphics.sRGBColorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return bytes
    }

    private func pixel(in bytes: [UInt8], width: Int, x: Int, y: Int) -> (r: UInt8, g: UInt8, b: UInt8, a: UInt8) {
        let i = (y * width + x) * 4
        return (bytes[i], bytes[i + 1], bytes[i + 2], bytes[i + 3])
    }

    private func countPixels(in bytes: [UInt8], minAlpha: UInt8) -> Int {
        stride(from: 3, to: bytes.count, by: 4).reduce(0) { $0 + (bytes[$1] >= minAlpha ? 1 : 0) }
    }

    // MARK: - Effect Coherence

    func testDepthPlateFillsTheSubjectHoleWithBackgroundNotSubjectColour() throws {
        // Mid-grey backdrop with a white subject: the old fill bled the subject (and overflowed
        // to white), which showed as a glow around the shifting 3D foreground.
        let size = 200
        let space = CGColorSpaceCreateDeviceRGB()
        let photo = try XCTUnwrap(CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                                            space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        photo.setFillColor(CGColor(red: 0.45, green: 0.45, blue: 0.45, alpha: 1))
        photo.fill(CGRect(x: 0, y: 0, width: size, height: size))
        photo.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        photo.fill(CGRect(x: 60, y: 60, width: 80, height: 80))
        let mask = try XCTUnwrap(CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                                           space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
        mask.setFillColor(gray: 0, alpha: 1)
        mask.fill(CGRect(x: 0, y: 0, width: size, height: size))
        mask.setFillColor(gray: 1, alpha: 1)
        mask.fill(CGRect(x: 60, y: 60, width: 80, height: 80))

        let plate = try XCTUnwrap(SubjectCutoutEngine.renderBackgroundImage(
            from: try XCTUnwrap(photo.makeImage()), mask: try XCTUnwrap(mask.makeImage())))
        let rep = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(plate.tiffRepresentation)))
        // Compare with the plate's own backdrop so the result does not depend on the display
        // profile that Device RGB resolves to on this Mac.
        func red(_ x: Int, _ y: Int) throws -> CGFloat {
            try XCTUnwrap(rep.colorAt(x: x * rep.pixelsWide / size, y: y * rep.pixelsHigh / size)?.usingColorSpace(.sRGB)).redComponent
        }
        let backdrop = try red(12, 12)
        XCTAssertLessThan(backdrop, 0.8, "The backdrop sample must be the grey, not the subject")
        for point in [(100, 100), (64, 100), (136, 100), (100, 64)] {
            XCTAssertEqual(try red(point.0, point.1), backdrop, accuracy: 0.06, "Hole at \(point) must take the backdrop colour")
        }
    }

    func testCroppedSlotsMoveEyesOntoTheVisibleSubjectAndDropCroppedOnes() {
        let pair = DetectedEyePair(leftEyeCenter: CGPoint(x: 0.40, y: 0.60), rightEyeCenter: CGPoint(x: 0.55, y: 0.60), baseDiameter: 0.10)
        // A wide 400x200 image aspect-filled into a 200x200 slot shows its middle half.
        let slot = CGRect(x: 0, y: 0, width: 200, height: 200)
        let image = CGRect(x: -100, y: 0, width: 400, height: 200)
        let centred = DetectedEyePair.remapped([pair], imageFrame: image, visibleRect: slot)
        XCTAssertEqual(centred.count, 1)
        XCTAssertEqual(centred[0].leftEyeCenter.x, 0.30, accuracy: 0.001)
        XCTAssertEqual(centred[0].rightEyeCenter.x, 0.60, accuracy: 0.001)
        XCTAssertEqual(centred[0].leftEyeCenter.y, 0.60, accuracy: 0.001)
        XCTAssertEqual(centred[0].baseDiameter, 0.10, accuracy: 0.001, "Diameter stays relative to the slot's short side")
        // A focal point that crops the subject out drops the eyes instead of drawing them over a neighbour.
        let croppedOut = CGRect(x: -200, y: 0, width: 400, height: 200)
        XCTAssertTrue(DetectedEyePair.remapped([pair], imageFrame: croppedOut, visibleRect: slot).isEmpty)
        // An uncropped slot keeps the original pairs exactly.
        XCTAssertEqual(DetectedEyePair.remapped([pair], imageFrame: slot, visibleRect: slot), [pair])
    }

    func testPhotoBoothEyesLandInsideEveryPanelNotTheGutters() {
        let outer = CGSize(width: 520, height: 420)
        let frames = FilmLabEngine.primaryImageFrames(for: outer, stock: .photoBoothStrip, imageSize: CGSize(width: 1200, height: 900))
        XCTAssertEqual(frames.count, 4)
        let print = CGRect(origin: .zero, size: outer)
        let pair = DetectedEyePair(leftEyeCenter: CGPoint(x: 0.45, y: 0.70), rightEyeCenter: CGPoint(x: 0.55, y: 0.70), baseDiameter: 0.08)
        let placed = frames.flatMap { DetectedEyePair.remapped([pair], imageFrame: $0.imageFrame, visibleRect: $0.panel, container: print) }
        XCTAssertEqual(placed.count, 4, "One pair per booth frame")
        for (eyes, frame) in zip(placed, frames) {
            let left = CGPoint(x: eyes.leftEyeCenter.x * outer.width, y: eyes.leftEyeCenter.y * outer.height)
            XCTAssertTrue(frame.panel.contains(left), "Eyes must sit inside their own panel")
        }
        // With extra strip photos only the panels showing the primary photo get its eyes.
        XCTAssertEqual(FilmLabEngine.primaryImageFrames(for: outer, stock: .photoBoothStrip,
                                                        imageSize: CGSize(width: 1200, height: 900), extraImageCount: 1).count, 2)
    }
}
