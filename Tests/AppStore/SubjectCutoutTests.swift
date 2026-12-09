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

        let noOutline = try XCTUnwrap(SubjectCutoutEngine.shared.renderStickerImage(
            from: sourceCG,
            mask: mask,
            settings: SubjectEffectSettings(mode: .cutoutSticker, stickerOutlineEnabled: false, stickerOutlineColorHex: "#FFFFFF", stickerOutlineWidth: 10)
        ))
        let withOutline = try XCTUnwrap(SubjectCutoutEngine.renderStickerImage(
            from: sourceCG,
            mask: mask,
            settings: SubjectEffectSettings(mode: .cutoutSticker, stickerOutlineEnabled: true, stickerOutlineColorHex: "#FFFFFF", stickerOutlineWidth: 10)
        ))

        XCTAssertEqual(noOutline.size, CGSize(width: size, height: size))
        XCTAssertEqual(withOutline.size, CGSize(width: size, height: size))

        let noOutlineCG = try XCTUnwrap(AppStoreGraphics.cgImage(from: noOutline))
        let withOutlineCG = try XCTUnwrap(AppStoreGraphics.cgImage(from: withOutline))
        XCTAssertEqual([noOutlineCG.width, noOutlineCG.height, withOutlineCG.width, withOutlineCG.height], [size, size, size, size])

        let noBytes = try readRGBABytes(from: noOutlineCG)
        let outBytes = try readRGBABytes(from: withOutlineCG)

        for (x, y) in [(0, 0), (size - 1, 0), (0, size - 1), (size - 1, size - 1)] {
            XCTAssertEqual(pixel(in: noBytes, width: size, x: x, y: y).a, 0)
            XCTAssertEqual(pixel(in: outBytes, width: size, x: x, y: y).a, 0)
        }

        let centerNo = pixel(in: noBytes, width: size, x: size / 2, y: size / 2)
        let centerOut = pixel(in: outBytes, width: size, x: size / 2, y: size / 2)
        XCTAssertEqual(centerNo.a, 255)
        XCTAssertEqual(centerOut.a, 255)
        XCTAssertGreaterThan(Int(centerOut.b), Int(centerOut.r) + 100)

        // 5px outside the 48px subject radius should be opaque white only with outline enabled.
        let rimNo = pixel(in: noBytes, width: size, x: 153, y: 100)
        let rimOut = pixel(in: outBytes, width: size, x: 153, y: 100)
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
        let stickerBytes = try readRGBABytes(from: try XCTUnwrap(AppStoreGraphics.cgImage(from: sticker)))
        XCTAssertEqual(pixel(in: stickerBytes, width: size, x: 0, y: 0).a, 0)
        XCTAssertEqual(pixel(in: stickerBytes, width: size, x: size / 2, y: size / 2).a, 255)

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
        XCTAssertEqual(entryCount, SubjectCutoutEngine.maxCacheEntries)
        XCTAssertEqual(maskCount, 1)

        await SubjectCutoutEngine.shared.clearCache()
        let clearedEntries = await SubjectCutoutEngine.shared.cachedEntryCount
        let clearedMasks = await SubjectCutoutEngine.shared.cachedMaskCount
        XCTAssertEqual(clearedEntries, 0)
        XCTAssertEqual(clearedMasks, 0)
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
}
