import AppKit
import CoreGraphics
import QuartzCore
import XCTest
@testable import Arras

final class GooglyAndFrameTests: XCTestCase {

    // MARK: - Persistence & Backward-Compatible Decoding

    func testLegacyPhotoItemDecodesWithNilAppStoreFeatureDefaults() throws {
        let legacyJSON = """
        {
          "id": "31E63F72-9039-41B6-B6A2-09BC231A835A",
          "filename": "portrait.jpg",
          "frameString": "{{40, 80}, {320, 240}}",
          "widgetWidth": 320,
          "isLocked": false,
          "isVisible": true
        }
        """

        let item = try JSONDecoder().decode(PhotoItem.self, from: Data(legacyJSON.utf8))

        XCTAssertNil(item.googlyEyes)
        XCTAssertNil(item.frameMaterial)
        XCTAssertEqual(item.resolvedFrameMaterial, .none)
        XCTAssertNil(item.hangingFrame)
    }

    func testUnknownFutureFeatureValuesFallBackSafelyOnDecode() throws {
        let futureJSON = """
        {
          "id": "4E165C90-D36C-446E-87A0-18B3D9888720",
          "filename": "cat.jpg",
          "frameString": "{{10, 20}, {300, 300}}",
          "widgetWidth": 300,
          "isLocked": false,
          "isVisible": true,
          "frameMaterial": "futureMarble",
          "googlyEyes": {
            "isEnabled": true,
            "style": "futureLaserEyes",
            "scale": 9.5
          },
          "hangingFrame": {
            "hardware": "futureVelcro",
            "slightlyCrooked": true
          }
        }
        """

        let item = try JSONDecoder().decode(PhotoItem.self, from: Data(futureJSON.utf8))

        XCTAssertEqual(item.resolvedFrameMaterial, .none)
        XCTAssertEqual(item.googlyEyes?.isEnabled, true)
        XCTAssertEqual(item.googlyEyes?.style, .classic)
        XCTAssertEqual(item.googlyEyes?.scale, 1.8)
        XCTAssertEqual(item.googlyEyes?.irisColorHex, GooglyEyesSettings.defaultIrisColorHex)
        XCTAssertEqual(item.hangingFrame?.hardware, HangingHardwareKind.none)
        XCTAssertEqual(item.hangingFrame?.isActive, false)
        XCTAssertEqual(item.hangingFrame?.slightlyCrooked, true)
    }

    func testAppStoreFeatureFieldsRoundTripOnPhotoItem() throws {
        var original = PhotoItem(filename: "family.png", width: 360)
        original.googlyEyes = GooglyEyesSettings(
            isEnabled: true,
            style: .watchEachOther,
            scale: 1.35,
            irisColorHex: "#2A7AE2"
        )
        original.frameMaterial = FrameMaterialStyle.walnut.rawValue
        original.hangingFrame = HangingFrameSettings(
            hardware: .nailAndString,
            slightlyCrooked: true
        )

        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(PhotoItem.self, from: data)

        XCTAssertEqual(decoded.googlyEyes, original.googlyEyes)
        XCTAssertEqual(decoded.frameMaterial, FrameMaterialStyle.walnut.rawValue)
        XCTAssertEqual(decoded.resolvedFrameMaterial, .walnut)
        XCTAssertEqual(decoded.hangingFrame, original.hangingFrame)
    }

    // MARK: - Googly Eyes Engine & Overlay Controller

    @MainActor
    func testGooglyEyesClassicVsProFallbackAndPreviewOverride() {
        let proSettings = GooglyEyesSettings(
            isEnabled: true,
            style: .sleepyBlink,
            scale: 1.45,
            irisColorHex: "#3B82F6"
        )
        let pair = DetectedEyePair.fallbackPreviewPair
        let parentLayer = CALayer()
        let imageRect = CGRect(x: 0, y: 0, width: 300, height: 300)
        let controller = GooglyEyesOverlayController()
        controller.attach(to: parentLayer)
        defer { controller.detach() }

        // Free user: classic works, Pro overrides gracefully fall back to classic defaults.
        controller.configure(settings: proSettings, pairs: [pair], imageRect: imageRect, isPro: false)
        XCTAssertEqual(controller.effectiveSettings?.isEnabled, true)
        XCTAssertEqual(controller.effectiveSettings?.style, .classic)
        XCTAssertEqual(controller.effectiveSettings?.scale, 1.0)
        XCTAssertEqual(controller.effectiveSettings?.irisColorHex, GooglyEyesSettings.defaultIrisColorHex)
        XCTAssertEqual(controller.effectiveSettings?.usesProFeatures, false)
        XCTAssertEqual(controller.renderedEyeCount, 2)
        XCTAssertTrue(controller.isTrackingPointer)

        // Pro preview inside ProUpgradeSheet preserves Pro styles even when !isPro.
        controller.configure(
            settings: proSettings,
            pairs: [pair],
            imageRect: imageRect,
            isPro: false,
            allowProPreview: true
        )
        XCTAssertEqual(controller.effectiveSettings?.style, .sleepyBlink)
        XCTAssertEqual(controller.effectiveSettings?.scale, 1.45)
        XCTAssertEqual(controller.effectiveSettings?.irisColorHex, "#3B82F6")

        // Paid Pro user preserves full Pro style & customization.
        controller.configure(settings: proSettings, pairs: [pair], imageRect: imageRect, isPro: true)
        XCTAssertEqual(controller.effectiveSettings?.style, .sleepyBlink)
        XCTAssertEqual(controller.effectiveSettings?.scale, 1.45)
        XCTAssertEqual(controller.effectiveSettings?.irisColorHex, "#3B82F6")

        // Disabled settings clear eyes and stop pointer tracking.
        var disabled = proSettings
        disabled.isEnabled = false
        controller.configure(settings: disabled, pairs: [pair], imageRect: imageRect, isPro: true)
        XCTAssertNil(controller.effectiveSettings)
        XCTAssertEqual(controller.renderedEyeCount, 0)
        XCTAssertFalse(controller.isTrackingPointer)
    }

    @MainActor
    func testGooglyEyesEyePairCoordinateClamping() {
        // Out-of-bounds + swapped left/right + extreme diameter clamp safely at construction.
        let constructed = DetectedEyePair(
            leftEyeCenter: CGPoint(x: 1.6, y: -0.4),
            rightEyeCenter: CGPoint(x: -0.25, y: 1.9),
            baseDiameter: 4.5,
            isPet: false
        )
        XCTAssertEqual(constructed.leftEyeCenter, CGPoint(x: 0.0, y: 1.0))
        XCTAssertEqual(constructed.rightEyeCenter, CGPoint(x: 1.0, y: 0.0))
        XCTAssertEqual(constructed.baseDiameter, DetectedEyePair.maximumDiameter)
        XCTAssertLessThanOrEqual(constructed.leftEyeCenter.x, constructed.rightEyeCenter.x)

        // Non-finite inputs recover to valid normalized values.
        let nonFinite = DetectedEyePair(
            leftEyeCenter: CGPoint(x: CGFloat.nan, y: CGFloat.infinity),
            rightEyeCenter: CGPoint(x: -CGFloat.infinity, y: CGFloat.nan),
            baseDiameter: CGFloat.nan,
            isPet: true
        )
        XCTAssertTrue(nonFinite.leftEyeCenter.x.isFinite && (0...1).contains(nonFinite.leftEyeCenter.x))
        XCTAssertTrue(nonFinite.leftEyeCenter.y.isFinite && (0...1).contains(nonFinite.leftEyeCenter.y))
        XCTAssertTrue(nonFinite.rightEyeCenter.x.isFinite && (0...1).contains(nonFinite.rightEyeCenter.x))
        XCTAssertTrue(nonFinite.rightEyeCenter.y.isFinite && (0...1).contains(nonFinite.rightEyeCenter.y))
        XCTAssertTrue((DetectedEyePair.minimumDiameter...DetectedEyePair.maximumDiameter).contains(nonFinite.baseDiameter))

        // Post-init mutation is also clamped when configured on the overlay controller.
        var mutated = DetectedEyePair.fallbackPreviewPair
        mutated.leftEyeCenter = CGPoint(x: -0.8, y: 2.3)
        mutated.rightEyeCenter = CGPoint(x: 1.7, y: -0.5)
        mutated.baseDiameter = 0.001

        let parent = CALayer()
        let controller = GooglyEyesOverlayController()
        controller.attach(to: parent)
        defer { controller.detach() }

        let imageRect = CGRect(x: 0, y: 0, width: 240, height: 240)
        controller.configure(
            settings: GooglyEyesSettings(isEnabled: true),
            pairs: [mutated],
            imageRect: imageRect,
            isPro: true
        )

        let clamped = try! XCTUnwrap(controller.clampedPairs.first)
        XCTAssertEqual(clamped.leftEyeCenter, CGPoint(x: 0.0, y: 1.0))
        XCTAssertEqual(clamped.rightEyeCenter, CGPoint(x: 1.0, y: 0.0))
        XCTAssertEqual(clamped.baseDiameter, DetectedEyePair.minimumDiameter)
    }

    @MainActor
    func testGooglyEyesWobbleRespectsReduceMotionAndDetachCleansUp() {
        let parent = CALayer()
        let controller = GooglyEyesOverlayController()
        controller.attach(to: parent)
        controller.configure(
            settings: GooglyEyesSettings(isEnabled: true, style: .classic),
            pairs: [DetectedEyePair.fallbackPreviewPair],
            imageRect: CGRect(x: 0, y: 0, width: 280, height: 280),
            isPro: true
        )

        XCTAssertFalse(controller.applyImpulse(velocity: CGVector(dx: 400, dy: -200), reduceMotion: true))
        XCTAssertFalse(controller.triggerDropWobble(reduceMotion: true))
        XCTAssertTrue(controller.applyImpulse(velocity: CGVector(dx: 400, dy: -200), reduceMotion: false))
        XCTAssertTrue(controller.triggerDropWobble(reduceMotion: false))

        controller.detach()
        XCTAssertFalse(controller.isAttached)
        XCTAssertFalse(controller.isTrackingPointer)
        XCTAssertEqual(GooglyPointerTracker.shared.activeObserverCount, 0)
        XCTAssertFalse(GooglyPointerTracker.shared.isTracking)
        XCTAssertEqual(controller.renderedEyeCount, 0)
        XCTAssertNil(controller.containerLayer.superlayer)
    }

    func testGooglyEyesPreviewRendersPixelsForAllStylesAndPetEstimatorClamps() throws {
        let pair = DetectedEyePair.fallbackPreviewPair
        let secondPair = DetectedEyePair(
            leftEyeCenter: CGPoint(x: 0.68, y: 0.52),
            rightEyeCenter: CGPoint(x: 0.86, y: 0.52),
            baseDiameter: 0.11,
            isPet: false
        )

        for style in GooglyEyeStyle.allCases {
            let settings = GooglyEyesSettings(
                isEnabled: true,
                style: style,
                scale: 1.15,
                irisColorHex: style == .classic ? "#141414" : "#2563EB"
            )
            let image = try renderContext(width: 200, height: 200) { ctx in
                GooglyEyesOverlayController.renderPreviewEyes(
                    in: ctx,
                    rect: CGRect(x: 0, y: 0, width: 200, height: 200),
                    pairs: [pair, secondPair],
                    settings: settings
                )
            }
            XCTAssertGreaterThan(nonTransparentPixelCount(in: image), 50, "Style \(style) must draw visible eyes")
        }

        let petPair = GooglyEyesFaceDetector.estimatePetEyePair(
            from: CGRect(x: 0.2, y: 0.15, width: 0.5, height: 0.65),
            imageSize: CGSize(width: 800, height: 600)
        )
        XCTAssertTrue(petPair.isPet)
        XCTAssertLessThan(petPair.leftEyeCenter.x, petPair.rightEyeCenter.x)
        XCTAssertGreaterThan(petPair.leftEyeCenter.y, 0.55)
    }

    // MARK: - Frame Material Renderer

    func testFrameMaterialRendererProducesImagesAndMasksForAllSixMaterials() throws {
        FrameMaterialRenderer.clearCache()
        let seed = UUID(uuidString: "7B3A9241-5C18-4D72-A19E-3E847C9F6201")!
        let photoSize = CGSize(width: 240, height: 180)
        let scale: CGFloat = 2.0

        // `.none` requires zero padding and renders no material image or mask path.
        let nonePad = FrameMaterialRenderer.framePadding(for: .none, photoSize: photoSize)
        XCTAssertEqual(nonePad.top, 0)
        XCTAssertEqual(nonePad.left, 0)
        XCTAssertEqual(nonePad.bottom, 0)
        XCTAssertEqual(nonePad.right, 0)
        XCTAssertNil(
            FrameMaterialRenderer.renderMaterialImage(
                material: .none,
                outerSize: photoSize,
                photoRect: CGRect(origin: .zero, size: photoSize),
                seed: seed,
                scale: scale
            )
        )
        XCTAssertNil(
            FrameMaterialRenderer.outerMaskPath(
                for: .none,
                outerRect: CGRect(origin: .zero, size: photoSize),
                seed: seed
            )
        )

        let proMaterials = FrameMaterialStyle.allCases.filter { $0 != .none }
        XCTAssertEqual(proMaterials.count, 6)

        for material in proMaterials {
            let pad = FrameMaterialRenderer.framePadding(for: material, photoSize: photoSize)
            XCTAssertGreaterThan(pad.top, 0, "\(material) top padding")
            XCTAssertGreaterThan(pad.bottom, 0, "\(material) bottom padding")
            XCTAssertGreaterThan(pad.left, 0, "\(material) left padding")
            XCTAssertGreaterThan(pad.right, 0, "\(material) right padding")

            let outerSize = CGSize(
                width: photoSize.width + pad.left + pad.right,
                height: photoSize.height + pad.top + pad.bottom
            )
            let photoRect = CGRect(x: pad.left, y: pad.bottom, width: photoSize.width, height: photoSize.height)

            let image = try XCTUnwrap(
                FrameMaterialRenderer.renderMaterialImage(
                    material: material,
                    outerSize: outerSize,
                    photoRect: photoRect,
                    seed: seed,
                    scale: scale
                ),
                "Expected rendered CGImage for \(material)"
            )
            XCTAssertEqual(image.width, Int((outerSize.width * scale).rounded()), "\(material) width")
            XCTAssertEqual(image.height, Int((outerSize.height * scale).rounded()), "\(material) height")
            XCTAssertGreaterThan(nonTransparentPixelCount(in: image), 500, "\(material) must paint visible frame border")

            // Repeat call hits cache cleanly.
            let cached = try XCTUnwrap(
                FrameMaterialRenderer.renderMaterialImage(
                    material: material,
                    outerSize: outerSize,
                    photoRect: photoRect,
                    seed: seed,
                    scale: scale
                )
            )
            XCTAssertEqual(cached.width, image.width)
            XCTAssertEqual(cached.height, image.height)
        }

        // Custom silhouette mask paths for `.postageStamp` and `.tornPaper`.
        let outerRect = CGRect(x: 0, y: 0, width: 280, height: 220)
        let stampPath = try XCTUnwrap(
            FrameMaterialRenderer.outerMaskPath(for: .postageStamp, outerRect: outerRect, seed: seed)
        )
        XCTAssertFalse(stampPath.isEmpty)
        XCTAssertTrue(stampPath.contains(CGPoint(x: outerRect.midX, y: outerRect.midY)))
        XCTAssertTrue(outerRect.insetBy(dx: -1, dy: -1).contains(stampPath.boundingBoxOfPath))
        // Corner tooth lies inside the stamp silhouette while mid-edge perforations notch inward.
        XCTAssertTrue(stampPath.contains(CGPoint(x: 0.5, y: 0.5)))

        let tornPath1 = try XCTUnwrap(
            FrameMaterialRenderer.outerMaskPath(for: .tornPaper, outerRect: outerRect, seed: seed)
        )
        let tornPath2 = try XCTUnwrap(
            FrameMaterialRenderer.outerMaskPath(for: .tornPaper, outerRect: outerRect, seed: seed)
        )
        XCTAssertFalse(tornPath1.isEmpty)
        XCTAssertTrue(tornPath1.contains(CGPoint(x: outerRect.midX, y: outerRect.midY)))
        XCTAssertEqual(tornPath1.boundingBoxOfPath, tornPath2.boundingBoxOfPath, "Torn paper silhouette must be deterministic per UUID")
        XCTAssertTrue(outerRect.insetBy(dx: -1, dy: -1).contains(tornPath1.boundingBoxOfPath))

        // Verify different UUID seeds produce distinct torn-paper contours.
        let otherSeed = UUID(uuidString: "11223344-5566-7788-99AA-BBCCDDEEFF00")!
        let tornPathOther = try XCTUnwrap(
            FrameMaterialRenderer.outerMaskPath(for: .tornPaper, outerRect: outerRect, seed: otherSeed)
        )
        XCTAssertNotEqual(tornPath1, tornPathOther)
    }

    // MARK: - Hanging Frame Overlay & Swing Physics

    @MainActor
    func testHangingFrameTopClearanceAndDeterministicCrookedTilt() {
        let widgetID = UUID(uuidString: "A12E6C19-9B83-42C6-B9D4-84A2F0E37112")!
        let controller = HangingFrameOverlayController()

        XCTAssertEqual(HangingFrameOverlayController.topClearance(for: nil), 0)
        XCTAssertEqual(HangingFrameOverlayController.topClearance(for: HangingFrameSettings(hardware: .none)), 0)

        for kind in HangingHardwareKind.allCases where kind != .none {
            let clearance = HangingFrameOverlayController.topClearance(for: HangingFrameSettings(hardware: kind))
            XCTAssertGreaterThan(clearance, 0, "\(kind) must reserve top clearance")
            XCTAssertEqual(clearance, kind.topClearance)
        }

        // Inactive hardware ignores slightlyCrooked.
        XCTAssertEqual(
            controller.effectiveTiltDegrees(
                baseTilt: 4.0,
                settings: HangingFrameSettings(hardware: .none, slightlyCrooked: true),
                widgetID: widgetID
            ),
            4.0,
            accuracy: 0.0001
        )

        // Active hardware with slightlyCrooked == false preserves baseTilt.
        XCTAssertEqual(
            controller.effectiveTiltDegrees(
                baseTilt: -3.5,
                settings: HangingFrameSettings(hardware: .pushpin, slightlyCrooked: false),
                widgetID: widgetID
            ),
            -3.5,
            accuracy: 0.0001
        )

        // Active hardware with slightlyCrooked == true adds deterministic offset in 1.6...3.0 degrees.
        let crookedSettings = HangingFrameSettings(hardware: .nailAndString, slightlyCrooked: true)
        let tilt1 = controller.effectiveTiltDegrees(baseTilt: 2.0, settings: crookedSettings, widgetID: widgetID)
        let tilt2 = HangingFrameOverlayController.effectiveTiltDegrees(baseTilt: 2.0, settings: crookedSettings, widgetID: widgetID)
        let expectedOffset = HangingFrameSettings.crookedAngleDegrees(for: widgetID)

        XCTAssertEqual(tilt1, tilt2, accuracy: 0.0001)
        XCTAssertEqual(tilt1, 2.0 + expectedOffset, accuracy: 0.0001)
        XCTAssertGreaterThanOrEqual(abs(expectedOffset), 1.6)
        XCTAssertLessThanOrEqual(abs(expectedOffset), 3.0)
    }

    @MainActor
    func testHangingFrameReleaseSwingRespectsReduceMotionAndPreservesVisualFrame() throws {
        let controller = HangingFrameOverlayController()
        let targetLayer = CALayer()
        targetLayer.bounds = CGRect(x: 0, y: 0, width: 240, height: 180)
        targetLayer.anchorPoint = CGPoint(x: 0.5, y: 0.5)
        targetLayer.position = CGPoint(x: 200, y: 150)

        let frameBefore = targetLayer.frame

        // Reduce Motion disables swing completely.
        let didSwingReduced = controller.triggerReleaseSwing(
            on: targetLayer,
            horizontalVelocity: 420,
            baseTiltDegrees: 0,
            reduceMotion: true
        )
        XCTAssertFalse(didSwingReduced)
        XCTAssertNil(targetLayer.animation(forKey: HangingFrameOverlayController.swingAnimationKey))

        // Normal motion installs damped pendulum keyframe animation pivoted at top center without jumping.
        let didSwingNormal = controller.triggerReleaseSwing(
            on: targetLayer,
            horizontalVelocity: 420,
            baseTiltDegrees: 0,
            reduceMotion: false
        )
        XCTAssertTrue(didSwingNormal)
        XCTAssertEqual(targetLayer.anchorPoint, CGPoint(x: 0.5, y: 1.0))
        XCTAssertEqual(targetLayer.frame.origin.x, frameBefore.origin.x, accuracy: 0.01)
        XCTAssertEqual(targetLayer.frame.origin.y, frameBefore.origin.y, accuracy: 0.01)
        XCTAssertEqual(targetLayer.frame.width, frameBefore.width, accuracy: 0.01)
        XCTAssertEqual(targetLayer.frame.height, frameBefore.height, accuracy: 0.01)

        let animation = try XCTUnwrap(
            targetLayer.animation(forKey: HangingFrameOverlayController.swingAnimationKey) as? CAKeyframeAnimation
        )
        XCTAssertEqual(animation.keyPath, "transform.rotation.z")
        XCTAssertGreaterThan(animation.values?.count ?? 0, 10)
    }

    @MainActor
    func testHangingFrameHardwareRendersForAllFiveKindsAndDetachesCleanly() throws {
        let widgetID = UUID(uuidString: "9C42D518-2D40-4449-838B-278580F5943A")!
        let parent = CALayer()
        let controller = HangingFrameOverlayController()
        controller.attach(to: parent)

        let outerFrame = CGRect(x: 40, y: 40, width: 220, height: 160)
        for kind in HangingHardwareKind.allCases where kind != .none {
            controller.update(
                settings: HangingFrameSettings(hardware: kind),
                photoRect: outerFrame,
                outerFrameRect: outerFrame,
                widgetID: widgetID,
                backingScale: 2.0
            )
            XCTAssertFalse(controller.overlayLayer.isHidden)
            let cgImage = try XCTUnwrap(controller.overlayLayer.contents as! CGImage?, "Expected overlay image for \(kind)")
            XCTAssertGreaterThan(nonTransparentPixelCount(in: cgImage), 40, "\(kind) should render visible hardware")

            // Direct preview helper also renders visible hardware.
            let preview = try renderContext(width: 300, height: 260) { ctx in
                HangingFrameOverlayController.drawHardware(
                    in: ctx,
                    kind: kind,
                    outerFrameRect: CGRect(x: 40, y: 30, width: 220, height: 160),
                    widgetID: widgetID
                )
            }
            XCTAssertGreaterThan(nonTransparentPixelCount(in: preview), 40, "Preview helper for \(kind)")
        }

        // Clearing to `.none` hides and releases contents.
        controller.update(
            settings: HangingFrameSettings(hardware: .none),
            photoRect: outerFrame,
            outerFrameRect: outerFrame,
            widgetID: widgetID,
            backingScale: 2.0
        )
        XCTAssertTrue(controller.overlayLayer.isHidden)
        XCTAssertNil(controller.overlayLayer.contents)

        controller.detach()
        XCTAssertFalse(controller.isAttached)
        XCTAssertNil(controller.overlayLayer.superlayer)
    }

    // MARK: - Pixel Verification Helpers

    private func renderContext(width: Int, height: Int, draw: (CGContext) -> Void) throws -> CGImage {
        let colorSpace = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let ctx = try XCTUnwrap(
            CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
        )
        draw(ctx)
        return try XCTUnwrap(ctx.makeImage())
    }

    private func nonTransparentPixelCount(in image: CGImage) -> Int {
        guard let data = image.dataProvider?.data,
              let ptr = CFDataGetBytePtr(data) else {
            return 0
        }
        let byteCount = CFDataGetLength(data)
        let bytesPerPixel = max(4, image.bitsPerPixel / 8)
        var visible = 0
        var offset = 3
        while offset < byteCount {
            if ptr[offset] > 8 {
                visible += 1
            }
            offset += bytesPerPixel
        }
        return visible
    }
}
