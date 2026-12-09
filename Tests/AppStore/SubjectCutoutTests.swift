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

        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(SubjectEffectSettings.self, from: data)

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
        let itemData = try JSONEncoder().encode(item)
        let decodedItem = try JSONDecoder().decode(PhotoItem.self, from: itemData)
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
        let legacyItem = try JSONDecoder().decode(PhotoItem.self, from: Data(legacyJSON.utf8))
        XCTAssertNil(legacyItem.subjectEffect)
    }

    func testSubjectEffectSettingsUnknownModeFallbackAndRangeClamping() throws {
        let unknownHighJSON = """
        {
          "mode": "futureHologram3D",
          "stickerOutlineEnabled": false,
          "stickerOutlineColorHex": "#ABCDEF",
          "stickerOutlineWidth": 99.0,
          "parallaxStrength": 4.5
        }
        """
        let decodedHigh = try JSONDecoder().decode(SubjectEffectSettings.self, from: Data(unknownHighJSON.utf8))
        XCTAssertEqual(decodedHigh.mode, .none)
        XCTAssertFalse(decodedHigh.isActive)
        XCTAssertFalse(decodedHigh.stickerOutlineEnabled)
        XCTAssertEqual(decodedHigh.stickerOutlineColorHex, "#ABCDEF")
        XCTAssertEqual(decodedHigh.stickerOutlineWidth, 14.0, accuracy: 0.0001)
        XCTAssertEqual(decodedHigh.parallaxStrength, 1.5, accuracy: 0.0001)

        let lowJSON = """
        {
          "mode": "depthParallax",
          "stickerOutlineWidth": -10.0,
          "parallaxStrength": 0.01
        }
        """
        let decodedLow = try JSONDecoder().decode(SubjectEffectSettings.self, from: Data(lowJSON.utf8))
        XCTAssertEqual(decodedLow.mode, .depthParallax)
        XCTAssertTrue(decodedLow.stickerOutlineEnabled)
        XCTAssertEqual(decodedLow.stickerOutlineColorHex, SubjectEffectSettings.defaultOutlineColorHex)
        XCTAssertEqual(decodedLow.stickerOutlineWidth, 2.0, accuracy: 0.0001)
        XCTAssertEqual(decodedLow.parallaxStrength, 0.25, accuracy: 0.0001)

        // Direct initializer clamping (including non-finite inputs).
        let clampedLow = SubjectEffectSettings(
            mode: .cutoutSticker,
            stickerOutlineWidth: 0.5,
            parallaxStrength: -2.0
        )
        XCTAssertEqual(clampedLow.stickerOutlineWidth, 2.0, accuracy: 0.0001)
        XCTAssertEqual(clampedLow.parallaxStrength, 0.25, accuracy: 0.0001)

        let clampedHigh = SubjectEffectSettings(
            mode: .cutoutSticker,
            stickerOutlineWidth: 42.0,
            parallaxStrength: 9.0
        )
        XCTAssertEqual(clampedHigh.stickerOutlineWidth, 14.0, accuracy: 0.0001)
        XCTAssertEqual(clampedHigh.parallaxStrength, 1.5, accuracy: 0.0001)

        let nonFinite = SubjectEffectSettings(
            mode: .cutoutSticker,
            stickerOutlineWidth: .nan,
            parallaxStrength: .infinity
        )
        XCTAssertEqual(nonFinite.stickerOutlineWidth, 6.0, accuracy: 0.0001)
        XCTAssertEqual(nonFinite.parallaxStrength, 1.0, accuracy: 0.0001)
    }

    // MARK: - Deterministic Sticker & Background Rendering

    func testRenderStickerImageOutlineDisabledVsEnabledWithSyntheticCircularMask() throws {
        let width = 200
        let height = 200
        let sourceCG = try makeSolidImage(
            width: width,
            height: height,
            red: 0.16,
            green: 0.52,
            blue: 0.88
        )
        let circularMask = try makeCircularGrayscaleMask(
            width: width,
            height: height,
            radius: 48
        )

        let noOutlineSettings = SubjectEffectSettings(
            mode: .cutoutSticker,
            stickerOutlineEnabled: false,
            stickerOutlineColorHex: "#FFFFFF",
            stickerOutlineWidth: 10
        )
        let withOutlineSettings = SubjectEffectSettings(
            mode: .cutoutSticker,
            stickerOutlineEnabled: true,
            stickerOutlineColorHex: "#FFFFFF",
            stickerOutlineWidth: 10
        )

        let noOutlineNS = try XCTUnwrap(
            SubjectCutoutEngine.shared.renderStickerImage(
                from: sourceCG,
                mask: circularMask,
                settings: noOutlineSettings
            )
        )
        let withOutlineNS = try XCTUnwrap(
            SubjectCutoutEngine.renderStickerImage(
                from: sourceCG,
                mask: circularMask,
                settings: withOutlineSettings
            )
        )

        XCTAssertEqual(noOutlineNS.size, CGSize(width: width, height: height))
        XCTAssertEqual(withOutlineNS.size, CGSize(width: width, height: height))

        let noOutlineCG = try XCTUnwrap(cgImage(from: noOutlineNS))
        let withOutlineCG = try XCTUnwrap(cgImage(from: withOutlineNS))
        XCTAssertEqual(noOutlineCG.width, width)
        XCTAssertEqual(noOutlineCG.height, height)
        XCTAssertEqual(withOutlineCG.width, width)
        XCTAssertEqual(withOutlineCG.height, height)

        let noOutlinePixels = try readRGBABytes(from: noOutlineCG)
        let withOutlinePixels = try readRGBABytes(from: withOutlineCG)

        // All four corners outside the silhouette must remain completely transparent.
        let corners = [(0, 0), (width - 1, 0), (0, height - 1), (width - 1, height - 1)]
        for (x, y) in corners {
            XCTAssertEqual(pixel(in: noOutlinePixels, width: width, x: x, y: y).a, 0, "Corner (\(x),\(y)) without outline")
            XCTAssertEqual(pixel(in: withOutlinePixels, width: width, x: x, y: y).a, 0, "Corner (\(x),\(y)) with outline")
        }

        // Subject center must remain opaque and preserve the source subject colour.
        let centerNoOutline = pixel(in: noOutlinePixels, width: width, x: width / 2, y: height / 2)
        let centerWithOutline = pixel(in: withOutlinePixels, width: width, x: width / 2, y: height / 2)
        XCTAssertEqual(centerNoOutline.a, 255)
        XCTAssertEqual(centerWithOutline.a, 255)
        XCTAssertGreaterThan(Int(centerWithOutline.b), Int(centerWithOutline.r) + 100)

        // Die-cut outline ring (5px outside the 48px subject radius, at x = 100 + 53, y = 100)
        // should be opaque white when outline is enabled and not opaque when disabled.
        let rimNoOutline = pixel(in: noOutlinePixels, width: width, x: 153, y: 100)
        let rimWithOutline = pixel(in: withOutlinePixels, width: width, x: 153, y: 100)
        XCTAssertLessThan(rimNoOutline.a, 80)
        XCTAssertGreaterThan(rimWithOutline.a, 240)
        XCTAssertGreaterThan(rimWithOutline.r, 240)
        XCTAssertGreaterThan(rimWithOutline.g, 240)
        XCTAssertGreaterThan(rimWithOutline.b, 240)

        // Enabling die-cut outline strictly increases both total visible and opaque alpha coverage.
        let visibleNoOutline = countPixels(in: noOutlinePixels, minAlpha: 8)
        let visibleWithOutline = countPixels(in: withOutlinePixels, minAlpha: 8)
        let opaqueNoOutline = countPixels(in: noOutlinePixels, minAlpha: 220)
        let opaqueWithOutline = countPixels(in: withOutlinePixels, minAlpha: 220)

        XCTAssertGreaterThan(visibleWithOutline, visibleNoOutline)
        XCTAssertGreaterThan(opaqueWithOutline, opaqueNoOutline)
    }

    func testRenderStickerSupportsAlphaMaskAndBackgroundFillIsOpaque() throws {
        let width = 160
        let height = 160
        let sourceCG = try makeSolidImage(width: width, height: height, red: 0.85, green: 0.35, blue: 0.25)
        let alphaMask = try makeCircularAlphaMask(width: width, height: height, radius: 36)

        let settings = SubjectEffectSettings(
            mode: .cutoutSticker,
            stickerOutlineEnabled: true,
            stickerOutlineColorHex: "#FDE047",
            stickerOutlineWidth: 8
        )
        let sticker = try XCTUnwrap(
            SubjectCutoutEngine.renderStickerImage(from: sourceCG, mask: alphaMask, settings: settings)
        )
        let stickerCG = try XCTUnwrap(cgImage(from: sticker))
        let stickerBytes = try readRGBABytes(from: stickerCG)

        XCTAssertEqual(pixel(in: stickerBytes, width: width, x: 0, y: 0).a, 0)
        XCTAssertEqual(pixel(in: stickerBytes, width: width, x: width / 2, y: height / 2).a, 255)

        // Background layer for parallax must fill the canvas opaquely with matching dimensions.
        let bg = try XCTUnwrap(SubjectCutoutEngine.renderBackgroundImage(from: sourceCG, mask: alphaMask))
        let bgCG = try XCTUnwrap(cgImage(from: bg))
        XCTAssertEqual(bgCG.width, width)
        XCTAssertEqual(bgCG.height, height)
        let bgBytes = try readRGBABytes(from: bgCG)
        XCTAssertEqual(pixel(in: bgBytes, width: width, x: 0, y: 0).a, 255)
        XCTAssertEqual(pixel(in: bgBytes, width: width, x: width / 2, y: height / 2).a, 255)

        // Normalized mask bounds should surround the centered circle accurately.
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

    func testCutoutEngineCacheStaysBoundedAtSixtyFourEntries() async throws {
        await SubjectCutoutEngine.shared.clearCache()
        let blankCG = try makeSolidImage(width: 64, height: 64, red: 0.4, green: 0.4, blue: 0.4)
        let blankImage = NSImage(cgImage: blankCG, size: CGSize(width: 64, height: 64))

        for step in 0..<72 {
            let width = 2.0 + CGFloat(step) * 0.1
            let settings = SubjectEffectSettings(
                mode: .cutoutSticker,
                stickerOutlineEnabled: true,
                stickerOutlineColorHex: String(format: "#%06X", step),
                stickerOutlineWidth: width
            )
            _ = await SubjectCutoutEngine.shared.extractLayers(
                from: blankImage,
                filename: "cache-bound.png",
                settings: settings
            )
        }

        let count = await SubjectCutoutEngine.shared.cachedEntryCount
        XCTAssertEqual(count, SubjectCutoutEngine.maxCacheEntries)
        await SubjectCutoutEngine.shared.clearCache()
        let clearedCount = await SubjectCutoutEngine.shared.cachedEntryCount
        XCTAssertEqual(clearedCount, 0)
    }

    // MARK: - Parallax Offset Math

    func testParallaxOffsetsCenteredFarClampedOppositeSignsAndReduceMotion() {
        let windowFrame = NSRect(x: 400, y: 300, width: 320, height: 240)
        let center = NSPoint(x: windowFrame.midX, y: windowFrame.midY)

        // Centered pointer produces strictly zero offsets and zero tilt.
        let centered = SubjectParallaxOverlayController.parallaxOffsets(
            pointerInScreen: center,
            windowFrame: windowFrame,
            strength: 1.0,
            reduceMotion: false
        )
        XCTAssertEqual(centered.foreground.x, 0, accuracy: 0.0001)
        XCTAssertEqual(centered.foreground.y, 0, accuracy: 0.0001)
        XCTAssertEqual(centered.background.x, 0, accuracy: 0.0001)
        XCTAssertEqual(centered.background.y, 0, accuracy: 0.0001)
        XCTAssertEqual(centered.tiltX, 0, accuracy: 0.0001)
        XCTAssertEqual(centered.tiltY, 0, accuracy: 0.0001)

        // Off-center pointer yields opposite foreground vs background signs.
        let upperRight = SubjectParallaxOverlayController.parallaxOffsets(
            pointerInScreen: NSPoint(x: center.x + 220, y: center.y + 180),
            windowFrame: windowFrame,
            strength: 1.0,
            reduceMotion: false
        )
        XCTAssertGreaterThan(upperRight.foreground.x, 0)
        XCTAssertGreaterThan(upperRight.foreground.y, 0)
        XCTAssertLessThan(upperRight.background.x, 0)
        XCTAssertLessThan(upperRight.background.y, 0)
        XCTAssertLessThan(upperRight.foreground.x * upperRight.background.x, 0)
        XCTAssertLessThan(upperRight.foreground.y * upperRight.background.y, 0)

        // Extremely far pointer clamps smoothly within max bounds across strengths.
        for strength in [CGFloat(0.5), CGFloat(1.0), CGFloat(1.5)] {
            let farPositive = SubjectParallaxOverlayController.parallaxOffsets(
                pointerInScreen: NSPoint(x: center.x + 50_000, y: center.y + 50_000),
                windowFrame: windowFrame,
                strength: strength,
                reduceMotion: false
            )
            XCTAssertLessThanOrEqual(abs(farPositive.foreground.x), 9.0 * strength + 0.0001)
            XCTAssertLessThanOrEqual(abs(farPositive.foreground.y), 9.0 * strength + 0.0001)
            XCTAssertGreaterThan(farPositive.foreground.x, 8.9 * strength)
            XCTAssertLessThanOrEqual(abs(farPositive.background.x), 4.0 * strength + 0.0001)
            XCTAssertLessThanOrEqual(abs(farPositive.background.y), 4.0 * strength + 0.0001)
            XCTAssertLessThan(farPositive.background.x, -3.9 * strength)
            XCTAssertLessThanOrEqual(abs(farPositive.tiltX), 3.5 + 0.0001)
            XCTAssertLessThanOrEqual(abs(farPositive.tiltY), 3.5 + 0.0001)

            let farNegative = SubjectParallaxOverlayController.parallaxOffsets(
                pointerInScreen: NSPoint(x: center.x - 50_000, y: center.y - 50_000),
                windowFrame: windowFrame,
                strength: strength,
                reduceMotion: false
            )
            XCTAssertLessThan(farNegative.foreground.x, -8.9 * strength)
            XCTAssertGreaterThan(farNegative.background.x, 3.9 * strength)
            XCTAssertLessThanOrEqual(abs(farNegative.tiltX), 3.5 + 0.0001)
            XCTAssertLessThanOrEqual(abs(farNegative.tiltY), 3.5 + 0.0001)
        }

        // Reduce Motion strictly zeroes all offsets and tilt even for extreme pointer coordinates.
        let reduced = SubjectParallaxOverlayController.parallaxOffsets(
            pointerInScreen: NSPoint(x: center.x + 50_000, y: center.y - 50_000),
            windowFrame: windowFrame,
            strength: 1.5,
            reduceMotion: true
        )
        XCTAssertEqual(reduced.foreground, .zero)
        XCTAssertEqual(reduced.background, .zero)
        XCTAssertEqual(reduced.tiltX, 0)
        XCTAssertEqual(reduced.tiltY, 0)
    }

    // MARK: - Parallax Overlay Controller Lifecycle

    @MainActor
    func testParallaxOverlayControllerAttachDetachRefCountsPointerTrackerAndRespectsReduceMotion() throws {
        let initialCount = SubjectParallaxPointerTracker.shared.activeObserverCount

        let bgCG = try makeSolidImage(width: 120, height: 120, red: 0.2, green: 0.3, blue: 0.4)
        let fgCG = try makeSolidImage(width: 120, height: 120, red: 0.9, green: 0.5, blue: 0.2)
        let bgImage = NSImage(cgImage: bgCG, size: CGSize(width: 120, height: 120))
        let fgImage = NSImage(cgImage: fgCG, size: CGSize(width: 120, height: 120))

        let hostViewA = NSView(frame: NSRect(x: 0, y: 0, width: 240, height: 180))
        let hostViewB = NSView(frame: NSRect(x: 0, y: 0, width: 240, height: 180))
        let simulatedWindowFrame = NSRect(x: 200, y: 200, width: 240, height: 180)

        let controllerA = SubjectParallaxOverlayController()
        controllerA.reduceMotionOverride = false
        controllerA.windowFrameProvider = { simulatedWindowFrame }
        controllerA.attach(
            to: hostViewA,
            backgroundImage: bgImage,
            foregroundImage: fgImage,
            strength: 1.0
        )

        XCTAssertTrue(controllerA.isAttached)
        XCTAssertTrue(controllerA.isTrackingPointer)
        XCTAssertEqual(SubjectParallaxPointerTracker.shared.activeObserverCount, initialCount + 1)
        XCTAssertEqual(controllerA.containerLayer.sublayerTransform.m34, -1.0 / 900.0, accuracy: 0.000001)

        // Drive parallax transform when Reduce Motion is off.
        controllerA.updateParallax(forScreenPoint: NSPoint(x: 900, y: 700))
        XCTAssertFalse(CATransform3DEqualToTransform(controllerA.foregroundLayer.transform, CATransform3DIdentity))
        XCTAssertFalse(CATransform3DEqualToTransform(controllerA.backgroundLayer.transform, CATransform3DIdentity))
        XCTAssertEqual(controllerA.containerLayer.sublayerTransform.m34, -1.0 / 900.0, accuracy: 0.000001)

        // Enabling Reduce Motion snaps all layers strictly to `.identity`.
        controllerA.reduceMotionOverride = true
        controllerA.updateParallax(forScreenPoint: NSPoint(x: 900, y: 700))
        XCTAssertTrue(CATransform3DEqualToTransform(controllerA.foregroundLayer.transform, CATransform3DIdentity))
        XCTAssertTrue(CATransform3DEqualToTransform(controllerA.backgroundLayer.transform, CATransform3DIdentity))
        XCTAssertTrue(CATransform3DEqualToTransform(controllerA.containerLayer.sublayerTransform, CATransform3DIdentity))

        // Second attached controller increments observer count.
        let controllerB = SubjectParallaxOverlayController()
        controllerB.reduceMotionOverride = false
        controllerB.attach(
            to: hostViewB,
            backgroundImage: bgImage,
            foregroundImage: fgImage,
            strength: 1.2
        )
        XCTAssertEqual(SubjectParallaxPointerTracker.shared.activeObserverCount, initialCount + 2)

        // Detaching one decrements count; detaching both returns count to baseline (0) and stops monitors.
        controllerA.detach()
        XCTAssertFalse(controllerA.isAttached)
        XCTAssertFalse(controllerA.isTrackingPointer)
        XCTAssertNil(controllerA.containerLayer.superlayer)
        XCTAssertNil(controllerA.backgroundLayer.contents)
        XCTAssertNil(controllerA.foregroundLayer.contents)
        XCTAssertEqual(SubjectParallaxPointerTracker.shared.activeObserverCount, initialCount + 1)

        controllerB.detach()
        XCTAssertFalse(controllerB.isAttached)
        XCTAssertFalse(controllerB.isTrackingPointer)
        XCTAssertEqual(SubjectParallaxPointerTracker.shared.activeObserverCount, initialCount)
        if initialCount == 0 {
            XCTAssertFalse(SubjectParallaxPointerTracker.shared.isTracking)
        }
    }

    // MARK: - Synthetic Image & Pixel Helpers

    private func makeSolidImage(
        width: Int,
        height: Int,
        red: CGFloat,
        green: CGFloat,
        blue: CGFloat
    ) throws -> CGImage {
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let ctx = try XCTUnwrap(
            CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
        )
        ctx.setFillColor(red: red, green: green, blue: blue, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return try XCTUnwrap(ctx.makeImage())
    }

    private func makeCircularGrayscaleMask(
        width: Int,
        height: Int,
        radius: CGFloat
    ) throws -> CGImage {
        let space = CGColorSpaceCreateDeviceGray()
        let ctx = try XCTUnwrap(
            CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: space,
                bitmapInfo: CGImageAlphaInfo.none.rawValue
            )
        )
        ctx.setFillColor(gray: 0.0, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.setFillColor(gray: 1.0, alpha: 1.0)
        let circleRect = CGRect(
            x: CGFloat(width) * 0.5 - radius,
            y: CGFloat(height) * 0.5 - radius,
            width: radius * 2.0,
            height: radius * 2.0
        )
        ctx.fillEllipse(in: circleRect)
        return try XCTUnwrap(ctx.makeImage())
    }

    private func makeCircularAlphaMask(
        width: Int,
        height: Int,
        radius: CGFloat
    ) throws -> CGImage {
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let ctx = try XCTUnwrap(
            CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
        )
        ctx.clear(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        let circleRect = CGRect(
            x: CGFloat(width) * 0.5 - radius,
            y: CGFloat(height) * 0.5 - radius,
            width: radius * 2.0,
            height: radius * 2.0
        )
        ctx.fillEllipse(in: circleRect)
        return try XCTUnwrap(ctx.makeImage())
    }

    private func cgImage(from image: NSImage) -> CGImage? {
        var rect = NSRect(origin: .zero, size: image.size)
        return image.cgImage(forProposedRect: &rect, context: nil, hints: nil)
    }

    private func readRGBABytes(from image: CGImage) throws -> [UInt8] {
        let width = image.width
        let height = image.height
        let bytesPerRow = width * 4
        var bytes = [UInt8](repeating: 0, count: bytesPerRow * height)
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let ctx = try XCTUnwrap(
            CGContext(
                data: &bytes,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: bytesPerRow,
                space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
        )
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return bytes
    }

    private func pixel(
        in bytes: [UInt8],
        width: Int,
        x: Int,
        y: Int
    ) -> (r: UInt8, g: UInt8, b: UInt8, a: UInt8) {
        let offset = (y * width + x) * 4
        return (bytes[offset], bytes[offset + 1], bytes[offset + 2], bytes[offset + 3])
    }

    private func countPixels(in bytes: [UInt8], minAlpha: UInt8) -> Int {
        var count = 0
        var offset = 3
        while offset < bytes.count {
            if bytes[offset] >= minAlpha {
                count += 1
            }
            offset += 4
        }
        return count
    }
}
