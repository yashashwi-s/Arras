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
          "googlyEyes": { "isEnabled": true, "style": "futureLaserEyes", "scale": 9.5 },
          "hangingFrame": { "hardware": "futureVelcro", "slightlyCrooked": true }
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
        original.googlyEyes = GooglyEyesSettings(isEnabled: true, style: .watchEachOther, scale: 1.35, irisColorHex: "#2A7AE2")
        original.frameMaterial = FrameMaterialStyle.walnut.rawValue
        original.hangingFrame = HangingFrameSettings(hardware: .nailAndString, slightlyCrooked: true)

        let decoded = try JSONDecoder().decode(PhotoItem.self, from: JSONEncoder().encode(original))
        XCTAssertEqual(decoded.googlyEyes, original.googlyEyes)
        XCTAssertEqual(decoded.frameMaterial, FrameMaterialStyle.walnut.rawValue)
        XCTAssertEqual(decoded.resolvedFrameMaterial, .walnut)
        XCTAssertEqual(decoded.hangingFrame, original.hangingFrame)
    }

    // MARK: - Googly Eyes Engine & Overlay Controller

    @MainActor
    func testGooglyEyesClassicVsProFallbackAndPreviewOverride() {
        let proSettings = GooglyEyesSettings(isEnabled: true, style: .sleepyBlink, scale: 1.45, irisColorHex: "#3B82F6")
        let pair = DetectedEyePair.fallbackPreviewPair
        let imageRect = CGRect(x: 0, y: 0, width: 300, height: 300)
        let controller = GooglyEyesOverlayController()
        controller.reduceMotionOverride = false
        controller.attach(to: CALayer())
        defer { controller.detach() }

        // Free user falls back to Classic defaults while keeping tracking active.
        controller.configure(settings: proSettings, pairs: [pair], imageRect: imageRect, isPro: false)
        XCTAssertEqual(controller.effectiveSettings, GooglyEyesSettings(isEnabled: true))
        XCTAssertEqual(controller.effectiveSettings?.usesProFeatures, false)
        XCTAssertEqual(controller.renderedEyeCount, 2)
        XCTAssertTrue(controller.isTrackingPointer)

        // Pro preview preserves Pro overrides even when !isPro.
        controller.configure(settings: proSettings, pairs: [pair], imageRect: imageRect, isPro: false, allowProPreview: true)
        XCTAssertEqual(controller.effectiveSettings, proSettings)

        // Paid Pro user preserves full Pro configuration.
        controller.configure(settings: proSettings, pairs: [pair], imageRect: imageRect, isPro: true)
        XCTAssertEqual(controller.effectiveSettings, proSettings)

        // Disabling clears eyes and unregisters pointer monitoring.
        var disabled = proSettings
        disabled.isEnabled = false
        controller.configure(settings: disabled, pairs: [pair], imageRect: imageRect, isPro: true)
        XCTAssertNil(controller.effectiveSettings)
        XCTAssertEqual(controller.renderedEyeCount, 0)
        XCTAssertFalse(controller.isTrackingPointer)
        XCTAssertEqual(DesktopPointerMonitor.shared.observerCount, 0)
    }

    @MainActor
    func testGooglyEyesEyePairCoordinateClamping() throws {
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

        let nonFinite = DetectedEyePair(
            leftEyeCenter: CGPoint(x: CGFloat.nan, y: CGFloat.infinity),
            rightEyeCenter: CGPoint(x: -CGFloat.infinity, y: CGFloat.nan),
            baseDiameter: CGFloat.nan,
            isPet: true
        )
        for p in [nonFinite.leftEyeCenter, nonFinite.rightEyeCenter] {
            XCTAssertTrue(p.x.isFinite && (0...1).contains(p.x))
            XCTAssertTrue(p.y.isFinite && (0...1).contains(p.y))
        }
        XCTAssertTrue((DetectedEyePair.minimumDiameter...DetectedEyePair.maximumDiameter).contains(nonFinite.baseDiameter))

        // Post-init mutation is re-clamped on configure.
        var mutated = DetectedEyePair.fallbackPreviewPair
        mutated.leftEyeCenter = CGPoint(x: -0.8, y: 2.3)
        mutated.rightEyeCenter = CGPoint(x: 1.7, y: -0.5)
        mutated.baseDiameter = 0.001

        let controller = GooglyEyesOverlayController()
        controller.reduceMotionOverride = false
        controller.attach(to: CALayer())
        defer { controller.detach() }
        controller.configure(settings: GooglyEyesSettings(isEnabled: true), pairs: [mutated], imageRect: CGRect(x: 0, y: 0, width: 240, height: 240), isPro: true)

        let clamped = try XCTUnwrap(controller.clampedPairs.first)
        XCTAssertEqual(clamped.leftEyeCenter, CGPoint(x: 0.0, y: 1.0))
        XCTAssertEqual(clamped.rightEyeCenter, CGPoint(x: 1.0, y: 0.0))
        XCTAssertEqual(clamped.baseDiameter, DetectedEyePair.minimumDiameter)
    }

    @MainActor
    func testGooglyEyesWobblePointerTrackingReduceMotionAndDetachCleanup() {
        let baseline = DesktopPointerMonitor.shared.observerCount
        let controller = GooglyEyesOverlayController()
        controller.reduceMotionOverride = false
        controller.convertScreenPointToLocal = { $0 }
        controller.attach(to: CALayer())
        controller.configure(
            settings: GooglyEyesSettings(isEnabled: true, style: .classic),
            pairs: [DetectedEyePair.fallbackPreviewPair],
            imageRect: CGRect(x: 0, y: 0, width: 280, height: 280),
            isPro: true
        )

        XCTAssertEqual(DesktopPointerMonitor.shared.observerCount, baseline + 1)
        XCTAssertTrue(DesktopPointerMonitor.shared.isMonitoring)

        // Shared pointer monitor drives gaze updates cleanly.
        DesktopPointerMonitor.shared.simulatePointerMove(to: CGPoint(x: 260, y: 240))

        XCTAssertFalse(controller.applyImpulse(velocity: CGVector(dx: 400, dy: -200), reduceMotion: true))
        XCTAssertFalse(controller.triggerDropWobble(reduceMotion: true))
        XCTAssertTrue(controller.applyImpulse(velocity: CGVector(dx: 400, dy: -200), reduceMotion: false))
        XCTAssertTrue(controller.triggerDropWobble(reduceMotion: false))

        // Enabling Reduce Motion immediately releases the shared pointer monitor observer.
        controller.reduceMotionOverride = true
        XCTAssertFalse(controller.isTrackingPointer)
        XCTAssertEqual(DesktopPointerMonitor.shared.observerCount, baseline)

        // Turning Reduce Motion back off re-subscribes; detach tears down to zero observers.
        controller.reduceMotionOverride = false
        XCTAssertEqual(DesktopPointerMonitor.shared.observerCount, baseline + 1)

        controller.detach()
        XCTAssertFalse(controller.isAttached)
        XCTAssertFalse(controller.isTrackingPointer)
        XCTAssertEqual(DesktopPointerMonitor.shared.observerCount, 0)
        XCTAssertFalse(DesktopPointerMonitor.shared.isMonitoring)
        XCTAssertEqual(controller.renderedEyeCount, 0)
        XCTAssertNil(controller.containerLayer.superlayer)
    }

    @MainActor
    func testGooglyEyesKeepFollowingThePointerInLowPowerModeAndOnLowBattery() {
        func decision(_ environment: RuntimeActivityEnvironment, occluded: Bool = false) -> RuntimeActivityDecision {
            RuntimeActivityPolicy.decision(for: RuntimeActivityInput(isOccluded: occluded, environment: environment))
        }
        let savingPower = decision(RuntimeActivityEnvironment(isLowPowerModeEnabled: true, isRunningOnLowBattery: true))
        XCTAssertFalse(savingPower.allowsExpensiveAnimation, "GIFs and videos still pause to save power")
        XCTAssertTrue(savingPower.allowsInteractiveEffects)

        let controller = GooglyEyesOverlayController()
        controller.reduceMotionOverride = false
        controller.convertScreenPointToLocal = { $0 }
        controller.attach(to: CALayer())
        controller.configure(
            settings: GooglyEyesSettings(isEnabled: true, style: .classic),
            pairs: [DetectedEyePair.fallbackPreviewPair],
            imageRect: CGRect(x: 0, y: 0, width: 280, height: 280),
            isPro: true
        )
        controller.setActive(savingPower.allowsInteractiveEffects)
        XCTAssertTrue(controller.isTrackingPointer)
        let committed = controller.committedGazeCount
        DesktopPointerMonitor.shared.simulatePointerMove(to: CGPoint(x: 900, y: 900))
        DesktopPointerMonitor.shared.simulatePointerMove(to: CGPoint(x: -900, y: -900))
        XCTAssertEqual(controller.committedGazeCount, committed + 2)
        controller.detach()

        // Everything that is not about saving power still stops them.
        XCTAssertFalse(decision(RuntimeActivityEnvironment(shouldReduceMotion: true)).allowsInteractiveEffects)
        XCTAssertFalse(decision(RuntimeActivityEnvironment(isSleeping: true)).allowsInteractiveEffects)
        XCTAssertFalse(decision(RuntimeActivityEnvironment(isPresenceSuppressed: true)).allowsInteractiveEffects)
        XCTAssertFalse(decision(RuntimeActivityEnvironment(thermalState: .serious)).allowsInteractiveEffects)
        XCTAssertFalse(decision(RuntimeActivityEnvironment(isRunningOnLowBattery: true), occluded: true).allowsInteractiveEffects)
    }

    @MainActor
    func testGooglyEyesSetActiveSleepyBlinkZeroInfinityDeadbandAndResizeReuse() throws {
        let baselineObservers = DesktopPointerMonitor.shared.observerCount
        let controller = GooglyEyesOverlayController()
        controller.reduceMotionOverride = false
        controller.convertScreenPointToLocal = { $0 }
        controller.attach(to: CALayer())
        defer { controller.detach() }

        let sleepySettings = GooglyEyesSettings(isEnabled: true, style: .sleepyBlink, scale: 1.0, irisColorHex: "#2563EB")
        let pair = DetectedEyePair.fallbackPreviewPair
        controller.configure(settings: sleepySettings, pairs: [pair], imageRect: CGRect(x: 0, y: 0, width: 300, height: 300), isPro: true)

        XCTAssertEqual(DesktopPointerMonitor.shared.observerCount, baselineObservers + 1)
        XCTAssertTrue(GooglyBlinkScheduler.shared.isTimerRunning)
        XCTAssertEqual(GooglyBlinkScheduler.shared.registeredCount, 1)
        XCTAssertEqual(controller.layerRebuildCount, 1)

        // Sleepy blink installs ZERO `.infinity` animations (before and after scheduled one-shot blink).
        assertNoInfiniteAnimations(in: controller.containerLayer)
        GooglyBlinkScheduler.shared.fireBlinkCycleNow()
        assertNoInfiniteAnimations(in: controller.containerLayer)
        let eyelidAnimations = collectAnimations(named: GooglyEyesOverlayController.blinkAnimationKey, in: controller.containerLayer)
        XCTAssertEqual(eyelidAnimations.count, 2)
        for anim in eyelidAnimations {
            XCTAssertEqual(anim.repeatCount, 1)
            XCTAssertTrue(anim.isRemovedOnCompletion)
            XCTAssertEqual(anim.duration, GooglyBlinkScheduler.blinkDuration, accuracy: 0.001)
        }

        // Sub-pixel gaze deadband skips micro-moves (< 0.25 pt pupil delta) and commits macro-moves.
        DesktopPointerMonitor.shared.simulatePointerMove(to: CGPoint(x: 280, y: 260))
        let countAfterMacro = controller.committedGazeCount
        DesktopPointerMonitor.shared.simulatePointerMove(to: CGPoint(x: 280.4, y: 260.3))
        DesktopPointerMonitor.shared.simulatePointerMove(to: CGPoint(x: 280.8, y: 260.1))
        XCTAssertEqual(controller.committedGazeCount, countAfterMacro)
        DesktopPointerMonitor.shared.simulatePointerMove(to: CGPoint(x: 10, y: 20))
        XCTAssertEqual(controller.committedGazeCount, countAfterMacro + 1)

        // Resize within ±10% diameter bucket reuses the exact eye root layers without rebuilding bitmaps.
        let rootLayersBeforeResize = try XCTUnwrap(controller.containerLayer.sublayers)
        XCTAssertEqual(rootLayersBeforeResize.count, 2)
        controller.configure(settings: sleepySettings, pairs: [pair], imageRect: CGRect(x: 0, y: 0, width: 318, height: 318), isPro: true)
        XCTAssertEqual(controller.layerRebuildCount, 1)
        let rootLayersAfterMinorResize = try XCTUnwrap(controller.containerLayer.sublayers)
        XCTAssertEqual(rootLayersAfterMinorResize.count, 2)
        XCTAssertTrue(rootLayersAfterMinorResize[0] === rootLayersBeforeResize[0])
        XCTAssertTrue(rootLayersAfterMinorResize[1] === rootLayersBeforeResize[1])

        // Resize >10% cleanly rebuilds crisp bitmaps.
        controller.configure(settings: sleepySettings, pairs: [pair], imageRect: CGRect(x: 0, y: 0, width: 420, height: 420), isPro: true)
        XCTAssertEqual(controller.layerRebuildCount, 2)

        // setActive(false) drops pointer observer, clears wobble/blink animations, and tears down blink timer.
        XCTAssertTrue(controller.triggerDropWobble(reduceMotion: false))
        controller.setActive(false)
        XCTAssertFalse(controller.isActive)
        XCTAssertFalse(controller.isTrackingPointer)
        XCTAssertEqual(DesktopPointerMonitor.shared.observerCount, baselineObservers)
        XCTAssertEqual(GooglyBlinkScheduler.shared.registeredCount, 0)
        XCTAssertFalse(GooglyBlinkScheduler.shared.isTimerRunning)
        XCTAssertTrue(collectAnimations(named: GooglyEyesOverlayController.wobbleAnimationKey, in: controller.containerLayer).isEmpty)
        XCTAssertFalse(controller.triggerDropWobble(reduceMotion: false))

        // setActive(true) re-subscribes pointer tracking and sleepy blink scheduler cleanly.
        controller.setActive(true)
        XCTAssertTrue(controller.isActive)
        XCTAssertTrue(controller.isTrackingPointer)
        XCTAssertEqual(DesktopPointerMonitor.shared.observerCount, baselineObservers + 1)
        XCTAssertTrue(GooglyBlinkScheduler.shared.isTimerRunning)

        controller.detach()
        XCTAssertEqual(DesktopPointerMonitor.shared.observerCount, 0)
        XCTAssertFalse(GooglyBlinkScheduler.shared.isTimerRunning)
        XCTAssertEqual(GooglyBlinkScheduler.shared.registeredCount, 0)
    }

    @MainActor
    func testDesktopPointerMonitorSynchronousThrottleAndRenderImageScale() throws {
        var delivered: [NSPoint] = []
        let observerID = DesktopPointerMonitor.shared.addObserver { point in
            delivered.append(point)
        }
        defer { DesktopPointerMonitor.shared.removeObserver(observerID) }

        var locationQueries = 0
        func nextLocation(_ x: CGFloat) -> NSPoint {
            locationQueries += 1
            return NSPoint(x: x, y: 100)
        }

        // First event dispatches; rapid high-polling-rate events within 1/60s drop without querying location.
        XCTAssertTrue(DesktopPointerMonitor.shared.dispatchThrottled(at: nextLocation(10), now: 100.0))
        XCTAssertFalse(DesktopPointerMonitor.shared.dispatchThrottled(at: nextLocation(20), now: 100.002))
        XCTAssertFalse(DesktopPointerMonitor.shared.dispatchThrottled(at: nextLocation(30), now: 100.010))
        XCTAssertEqual(delivered.count, 1)
        XCTAssertEqual(locationQueries, 1)

        // Once >= minDispatchInterval elapses, the next event dispatches synchronously.
        XCTAssertTrue(DesktopPointerMonitor.shared.dispatchThrottled(
            at: nextLocation(40),
            now: 100.0 + DesktopPointerMonitor.shared.minDispatchInterval + 0.001
        ))
        XCTAssertEqual(delivered.count, 2)
        XCTAssertEqual(locationQueries, 2)

        // Explicit scale is honored; nil scale caps to 1.0 only above 1600 pt.
        let explicit1x = try XCTUnwrap(AppStoreGraphics.renderImage(size: CGSize(width: 100, height: 80), scale: 1.0) { _ in })
        XCTAssertEqual(AppStoreGraphics.cgImage(from: explicit1x)?.width, 100)

        let explicit2x = try XCTUnwrap(AppStoreGraphics.renderImage(size: CGSize(width: 1700, height: 100), scale: 2.0) { _ in })
        XCTAssertEqual(AppStoreGraphics.cgImage(from: explicit2x)?.width, 3400)

        let cappedLarge = try XCTUnwrap(AppStoreGraphics.renderImage(size: CGSize(width: 1700, height: 100), scale: nil) { _ in })
        XCTAssertEqual(AppStoreGraphics.cgImage(from: cappedLarge)?.width, 1700)
    }

    func testGooglyEyesPreviewRendersPixelsForAllStylesAndPetEstimatorClamps() throws {
        let pair = DetectedEyePair.fallbackPreviewPair
        let secondPair = DetectedEyePair(leftEyeCenter: CGPoint(x: 0.68, y: 0.52), rightEyeCenter: CGPoint(x: 0.86, y: 0.52), baseDiameter: 0.11)

        for style in GooglyEyeStyle.allCases {
            let settings = GooglyEyesSettings(
                isEnabled: true,
                style: style,
                scale: 1.15,
                irisColorHex: style == .classic ? GooglyEyesSettings.defaultIrisColorHex : "#2563EB"
            )
            let image = try renderContext(width: 200, height: 200) { ctx in
                GooglyEyesOverlayController.renderPreviewEyes(in: ctx, rect: CGRect(x: 0, y: 0, width: 200, height: 200), pairs: [pair, secondPair], settings: settings)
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

    func testGooglyFaceDetectorCacheStoresAndClearsCleanly() async throws {
        await GooglyEyesFaceDetector.shared.clearCache()
        let blankCG = try renderContext(width: 32, height: 32) { ctx in
            ctx.setFillColor(AppStoreGraphics.sRGBColor(0.5, 0.5, 0.5))
            ctx.fill(CGRect(x: 0, y: 0, width: 32, height: 32))
        }
        _ = await GooglyEyesFaceDetector.shared.detectEyePairs(in: blankCG, filename: "blank-face-test.png")
        let cached = await GooglyEyesFaceDetector.shared.cachedPairs(for: "blank-face-test.png", imageSize: CGSize(width: 32, height: 32))
        XCTAssertNotNil(cached)
        let countBeforeClear = await GooglyEyesFaceDetector.shared.cachedEntryCount
        XCTAssertEqual(countBeforeClear, 1)

        await GooglyEyesFaceDetector.shared.clearCache()
        let countAfterClear = await GooglyEyesFaceDetector.shared.cachedEntryCount
        XCTAssertEqual(countAfterClear, 0)
    }

    func testPartialOverlapKeepsInteractiveEffectsRunningUntilMostlyHidden() {
        let widget = CGRect(x: 100, y: 100, width: 400, height: 300)
        func coverage(_ covers: [CGRect]) -> (overlapped: Bool, hidden: CGFloat) {
            let windows = covers.enumerated().map { CoverageWindow(id: $0.offset + 10, bounds: $0.element, layer: 0, alpha: 1) }
                + [CoverageWindow(id: 1, bounds: widget, layer: -2, alpha: 1)]
            return (WindowCoveragePolicy.isCovered(windowID: 1, contentBounds: widget, windows: windows),
                    WindowCoveragePolicy.coveredFraction(windowID: 1, contentBounds: widget, windows: windows))
        }

        // A Settings window over one edge: GIF playback pauses, Googly Eyes keep tracking.
        let edge = coverage([CGRect(x: 0, y: 0, width: 160, height: 800)])
        XCTAssertTrue(edge.overlapped)
        XCTAssertLessThan(edge.hidden, WindowCoveragePolicy.mostlyHiddenFraction)

        // Two windows that together hide the widget pause interactive effects as well.
        let tiled = coverage([CGRect(x: 0, y: 0, width: 300, height: 800), CGRect(x: 300, y: 0, width: 600, height: 800)])
        XCTAssertEqual(tiled.hidden, 1, accuracy: 0.0001)

        // Windows behind the widget, or invisible helpers, never count.
        let behind = [CoverageWindow(id: 1, bounds: widget, layer: -2, alpha: 1),
                      CoverageWindow(id: 20, bounds: widget, layer: 0, alpha: 1),
                      CoverageWindow(id: 21, bounds: widget, layer: 0, alpha: 0)]
        XCTAssertEqual(WindowCoveragePolicy.coveredFraction(windowID: 1, contentBounds: widget, windows: behind), 0)
        XCTAssertEqual(coverage([]).hidden, 0)
    }

    func testScreenshotOverlayNeverFreezesInteractiveEffects() {
        let display = CGRect(x: 0, y: 0, width: 1470, height: 956)
        let widget = CGRect(x: 100, y: 100, width: 400, height: 300)
        let photo = CoverageWindow(id: 1, bounds: widget, layer: -2147483602, alpha: 1)
        // Measured Cmd-Shift-4 state: a display-sized `screencapture` window at layer 1498.
        let crosshair = CoverageWindow(id: 9, bounds: display, layer: 1498, alpha: 1, ownerPID: 77, ownerName: "screencapture")
        XCTAssertEqual(WindowCoveragePolicy.coveredFraction(windowID: 1, contentBounds: widget, windows: [crosshair, photo],
                                                            displayBounds: [display]), 0)
        XCTAssertFalse(WindowCoveragePolicy.isCovered(windowID: 1, contentBounds: widget, windows: [crosshair, photo],
                                                      displayBounds: [display]))
        // The floating thumbnail after a capture is UI chrome too.
        let thumbnail = CoverageWindow(id: 10, bounds: widget.insetBy(dx: 20, dy: 20), layer: 1500, alpha: 1, ownerName: "screencaptureui")
        XCTAssertFalse(WindowCoveragePolicy.isCovered(windowID: 1, contentBounds: widget, windows: [thumbnail, photo]))
        // Any other display-sized overlay above the screen-saver level is ignored as well,
        // while an ordinary maximised app window still hides the widget.
        let shield = CoverageWindow(id: 11, bounds: display, layer: 2000, alpha: 1, ownerName: "SomeOverlay")
        XCTAssertEqual(WindowCoveragePolicy.coveredFraction(windowID: 1, contentBounds: widget, windows: [shield, photo],
                                                            displayBounds: [display]), 0)
        let app = CoverageWindow(id: 12, bounds: display, layer: 0, alpha: 1, ownerName: "Safari")
        XCTAssertEqual(WindowCoveragePolicy.coveredFraction(windowID: 1, contentBounds: widget, windows: [app, photo],
                                                            displayBounds: [display]), 1)
    }

    // MARK: - Frame Material Renderer

    func testFrameMaterialRendererProducesImagesAndMasksForAllSixMaterials() throws {
        FrameMaterialRenderer.clearCache()
        let seed = UUID(uuidString: "7B3A9241-5C18-4D72-A19E-3E847C9F6201")!
        let photoSize = CGSize(width: 240, height: 180)
        let scale: CGFloat = 2.0

        let nonePad = FrameMaterialRenderer.framePadding(for: .none, photoSize: photoSize)
        XCTAssertEqual([nonePad.top, nonePad.left, nonePad.bottom, nonePad.right], [0, 0, 0, 0])
        XCTAssertNil(FrameMaterialRenderer.renderMaterialImage(material: .none, outerSize: photoSize, photoRect: CGRect(origin: .zero, size: photoSize), seed: seed, scale: scale))
        XCTAssertNil(FrameMaterialRenderer.outerMaskPath(for: .none, outerRect: CGRect(origin: .zero, size: photoSize), seed: seed))

        let proMaterials = FrameMaterialStyle.allCases.filter { $0 != .none }
        XCTAssertEqual(proMaterials.count, 6)

        for material in proMaterials {
            let pad = FrameMaterialRenderer.framePadding(for: material, photoSize: photoSize)
            XCTAssertGreaterThan(min(pad.top, pad.bottom, pad.left, pad.right), 0, "\(material) padding")

            let outerSize = CGSize(width: photoSize.width + pad.left + pad.right, height: photoSize.height + pad.top + pad.bottom)
            let photoRect = CGRect(x: pad.left, y: pad.bottom, width: photoSize.width, height: photoSize.height)
            let image = try XCTUnwrap(FrameMaterialRenderer.renderMaterialImage(material: material, outerSize: outerSize, photoRect: photoRect, seed: seed, scale: scale))
            XCTAssertEqual(image.width, Int((outerSize.width * scale).rounded()), "\(material) width")
            XCTAssertEqual(image.height, Int((outerSize.height * scale).rounded()), "\(material) height")
            XCTAssertGreaterThan(nonTransparentPixelCount(in: image), 500, "\(material) must paint visible frame border")

            let cached = try XCTUnwrap(FrameMaterialRenderer.renderMaterialImage(material: material, outerSize: outerSize, photoRect: photoRect, seed: seed, scale: scale))
            XCTAssertEqual(cached.width, image.width)
            XCTAssertEqual(cached.height, image.height)
        }

        let outerRect = CGRect(x: 0, y: 0, width: 280, height: 220)
        let stampPath = try XCTUnwrap(FrameMaterialRenderer.outerMaskPath(for: .postageStamp, outerRect: outerRect, seed: seed))
        XCTAssertFalse(stampPath.isEmpty)
        XCTAssertTrue(stampPath.contains(CGPoint(x: outerRect.midX, y: outerRect.midY)))
        XCTAssertTrue(stampPath.contains(CGPoint(x: 0.5, y: 0.5)))
        XCTAssertTrue(outerRect.insetBy(dx: -1, dy: -1).contains(stampPath.boundingBoxOfPath))

        let torn1 = try XCTUnwrap(FrameMaterialRenderer.outerMaskPath(for: .tornPaper, outerRect: outerRect, seed: seed))
        let torn2 = try XCTUnwrap(FrameMaterialRenderer.outerMaskPath(for: .tornPaper, outerRect: outerRect, seed: seed))
        let tornOther = try XCTUnwrap(FrameMaterialRenderer.outerMaskPath(for: .tornPaper, outerRect: outerRect, seed: UUID(uuidString: "11223344-5566-7788-99AA-BBCCDDEEFF00")!))
        XCTAssertFalse(torn1.isEmpty)
        XCTAssertTrue(torn1.contains(CGPoint(x: outerRect.midX, y: outerRect.midY)))
        XCTAssertEqual(torn1.boundingBoxOfPath, torn2.boundingBoxOfPath)
        XCTAssertTrue(outerRect.insetBy(dx: -1, dy: -1).contains(torn1.boundingBoxOfPath))
        XCTAssertNotEqual(torn1, tornOther)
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
            XCTAssertGreaterThan(clearance, 0)
            XCTAssertEqual(clearance, kind.topClearance)
        }

        XCTAssertEqual(controller.effectiveTiltDegrees(baseTilt: 4.0, settings: HangingFrameSettings(hardware: .none, slightlyCrooked: true), widgetID: widgetID), 4.0, accuracy: 0.0001)
        XCTAssertEqual(controller.effectiveTiltDegrees(baseTilt: -3.5, settings: HangingFrameSettings(hardware: .pushpin, slightlyCrooked: false), widgetID: widgetID), -3.5, accuracy: 0.0001)

        let crooked = HangingFrameSettings(hardware: .nailAndString, slightlyCrooked: true)
        let tilt1 = controller.effectiveTiltDegrees(baseTilt: 2.0, settings: crooked, widgetID: widgetID)
        let tilt2 = HangingFrameOverlayController.effectiveTiltDegrees(baseTilt: 2.0, settings: crooked, widgetID: widgetID)
        let offset = HangingFrameSettings.crookedAngleDegrees(for: widgetID)
        XCTAssertEqual(tilt1, tilt2, accuracy: 0.0001)
        XCTAssertEqual(tilt1, 2.0 + offset, accuracy: 0.0001)
        XCTAssertTrue((1.6...3.0).contains(abs(offset)))
    }

    @MainActor
    func testHangingFrameReleaseSwingRespectsReduceMotionAndPreservesVisualFrame() throws {
        let controller = HangingFrameOverlayController()
        let targetLayer = CALayer()
        targetLayer.bounds = CGRect(x: 0, y: 0, width: 240, height: 180)
        targetLayer.anchorPoint = CGPoint(x: 0.5, y: 0.5)
        targetLayer.position = CGPoint(x: 200, y: 150)
        let frameBefore = targetLayer.frame

        XCTAssertFalse(controller.triggerReleaseSwing(on: targetLayer, horizontalVelocity: 420, baseTiltDegrees: 0, reduceMotion: true))
        XCTAssertNil(targetLayer.animation(forKey: HangingFrameOverlayController.swingAnimationKey))

        XCTAssertTrue(controller.triggerReleaseSwing(on: targetLayer, horizontalVelocity: 420, baseTiltDegrees: 0, reduceMotion: false))
        XCTAssertEqual(targetLayer.anchorPoint, CGPoint(x: 0.5, y: 1.0))
        XCTAssertEqual(targetLayer.frame.origin.x, frameBefore.origin.x, accuracy: 0.01)
        XCTAssertEqual(targetLayer.frame.origin.y, frameBefore.origin.y, accuracy: 0.01)
        XCTAssertEqual(targetLayer.frame.width, frameBefore.width, accuracy: 0.01)
        XCTAssertEqual(targetLayer.frame.height, frameBefore.height, accuracy: 0.01)

        let animation = try XCTUnwrap(targetLayer.animation(forKey: HangingFrameOverlayController.swingAnimationKey) as? CAKeyframeAnimation)
        XCTAssertEqual(animation.keyPath, "transform.rotation.z")
        XCTAssertGreaterThan(animation.values?.count ?? 0, 10)
    }

    @MainActor
    func testHangingFrameHardwareRendersForAllFiveKindsAndDetachesCleanly() throws {
        let widgetID = UUID(uuidString: "9C42D518-2D40-4449-838B-278580F5943A")!
        let controller = HangingFrameOverlayController()
        controller.attach(to: CALayer())
        let outerFrame = CGRect(x: 40, y: 40, width: 220, height: 160)

        for kind in HangingHardwareKind.allCases where kind != .none {
            controller.update(settings: HangingFrameSettings(hardware: kind), photoRect: outerFrame, outerFrameRect: outerFrame, widgetID: widgetID, backingScale: 2.0)
            XCTAssertFalse(controller.overlayLayer.isHidden)
            let cgImage = try XCTUnwrap(controller.overlayLayer.contents as! CGImage?, "Expected overlay image for \(kind)")
            XCTAssertGreaterThan(nonTransparentPixelCount(in: cgImage), 40, "\(kind) should render visible hardware")

            let preview = try renderContext(width: 300, height: 260) { ctx in
                HangingFrameOverlayController.drawHardware(in: ctx, kind: kind, outerFrameRect: CGRect(x: 40, y: 30, width: 220, height: 160), widgetID: widgetID)
            }
            XCTAssertGreaterThan(nonTransparentPixelCount(in: preview), 40, "Preview helper for \(kind)")
        }

        controller.update(settings: HangingFrameSettings(hardware: .none), photoRect: outerFrame, outerFrameRect: outerFrame, widgetID: widgetID, backingScale: 2.0)
        XCTAssertTrue(controller.overlayLayer.isHidden)
        XCTAssertNil(controller.overlayLayer.contents)

        controller.detach()
        XCTAssertFalse(controller.isAttached)
        XCTAssertNil(controller.overlayLayer.superlayer)
    }

    // MARK: - Wave A Regression & Upgrade Tests

    @MainActor
    func testDesktopPointerMonitorTrailingFlushAndDragEventFiltering() {
        var nonDragDelivered: [NSPoint] = []
        var dragDelivered: [NSPoint] = []
        let nonDragID = DesktopPointerMonitor.shared.addObserver(includeDragEvents: false) { pt in
            nonDragDelivered.append(pt)
        }
        let dragID = DesktopPointerMonitor.shared.addObserver(includeDragEvents: true) { pt in
            dragDelivered.append(pt)
        }
        defer {
            DesktopPointerMonitor.shared.removeObserver(nonDragID)
            DesktopPointerMonitor.shared.removeObserver(dragID)
        }

        // Drag events deliver ONLY to observers with includeDragEvents == true.
        DesktopPointerMonitor.shared.simulatePointerMove(to: NSPoint(x: 50, y: 60), isDragEvent: true)
        XCTAssertEqual(nonDragDelivered.count, 0)
        XCTAssertEqual(dragDelivered, [NSPoint(x: 50, y: 60)])

        // Non-drag mouse moves deliver to both observers.
        DesktopPointerMonitor.shared.simulatePointerMove(to: NSPoint(x: 80, y: 90), isDragEvent: false)
        XCTAssertEqual(nonDragDelivered, [NSPoint(x: 80, y: 90)])
        XCTAssertEqual(dragDelivered.count, 2)

        // Rapid throttled event marks pending trailing flush, which delivers settled cursor location.
        XCTAssertTrue(DesktopPointerMonitor.shared.dispatchThrottled(at: NSPoint(x: 100, y: 100), isDragEvent: false, now: 500.0))
        XCTAssertFalse(DesktopPointerMonitor.shared.dispatchThrottled(at: NSPoint(x: 200, y: 200), isDragEvent: false, now: 500.004))
        XCTAssertTrue(DesktopPointerMonitor.shared.hasTrailingFlushPending)
        XCTAssertTrue(DesktopPointerMonitor.shared.flushPendingTrailingEvent(at: NSPoint(x: 220, y: 240), now: 500.020))
        XCTAssertFalse(DesktopPointerMonitor.shared.hasTrailingFlushPending)
        XCTAssertEqual(nonDragDelivered.last, NSPoint(x: 220, y: 240))
        XCTAssertEqual(dragDelivered.last, NSPoint(x: 220, y: 240))
    }

    @MainActor
    func testGooglyEyesPetEyeSocketRefinementRenderKeyCacheAndStarterPetLockOn() async throws {
        // Synthetic golden fur patch with a dark circular eyeball offset by (-0.006, +0.005) from initial landmark.
        let syntheticCG = try renderContext(width: 400, height: 400) { ctx in
            ctx.setFillColor(AppStoreGraphics.sRGBColor(0.84, 0.72, 0.50))
            ctx.fill(CGRect(x: 0, y: 0, width: 400, height: 400))
            // True dark eyeball center at normalized (0.50, 0.70) => CG bottom-left (200, 280).
            ctx.setFillColor(AppStoreGraphics.sRGBColor(0.06, 0.05, 0.04))
            ctx.fillEllipse(in: CGRect(x: 194, y: 274, width: 12, height: 12))
        }
        let driftedVisionPoint = CGPoint(x: 0.506, y: 0.695)
        let refined = GooglyEyesFaceDetector.refineDarkEyeCenter(around: driftedVisionPoint, in: syntheticCG)
        XCTAssertEqual(refined.x, 0.50, accuracy: 0.003)
        XCTAssertEqual(refined.y, 0.70, accuracy: 0.003)

        // RenderKey separates cached detections for the same filename & dimensions (e.g., flipped/rotated photo).
        await GooglyEyesFaceDetector.shared.clearCache()
        _ = await GooglyEyesFaceDetector.shared.detectEyePairs(in: syntheticCG, filename: "same.png", renderKey: "v1")
        _ = await GooglyEyesFaceDetector.shared.detectEyePairs(in: syntheticCG, filename: "same.png", renderKey: "v2")
        let entryCount = await GooglyEyesFaceDetector.shared.cachedEntryCount
        XCTAssertEqual(entryCount, 2)

        // Real Apple Vision lock-on against bundled StarterPetPortrait.
        let petImage = StarterArtwork.image(for: .googlyEyes)
        let pairs = await GooglyEyesFaceDetector.shared.detectEyePairs(in: petImage, filename: "starter-pet-lockon.png")
        let petPair = try XCTUnwrap(pairs.first(where: \.isPet))
        // Audited dark eyeball centers on StarterPetPortrait: left ~(0.4554, 0.7540), right ~(0.530, 0.729).
        XCTAssertEqual(petPair.leftEyeCenter.x, 0.4554, accuracy: 0.012)
        XCTAssertEqual(petPair.leftEyeCenter.y, 0.7540, accuracy: 0.012)
        XCTAssertEqual(petPair.rightEyeCenter.x, 0.530, accuracy: 0.012)
        XCTAssertEqual(petPair.rightEyeCenter.y, 0.729, accuracy: 0.012)
        XCTAssertLessThanOrEqual(petPair.baseDiameter, 0.048, "Pet eye diameter should stay natural, not oversized")
    }

    @MainActor
    func testGooglyEyesDeinitCleanupSetActiveReturnToRestTiltRotationAndForceRebuild() throws {
        let baselineObservers = DesktopPointerMonitor.shared.observerCount
        let parent = CALayer()
        let pair = DetectedEyePair.fallbackPreviewPair
        let sleepy = GooglyEyesSettings(isEnabled: true, style: .sleepyBlink, scale: 1.0, irisColorHex: "#000000")

        do {
            let scoped = GooglyEyesOverlayController()
            scoped.reduceMotionOverride = false
            scoped.attach(to: parent)
            scoped.configure(settings: sleepy, pairs: [pair], imageRect: CGRect(x: 0, y: 0, width: 260, height: 260), isPro: true)
            XCTAssertEqual(DesktopPointerMonitor.shared.observerCount, baselineObservers + 1)
            XCTAssertEqual(GooglyBlinkScheduler.shared.registeredCount, 1)
            XCTAssertTrue(GooglyBlinkScheduler.shared.isTimerRunning)
            // Intentionally drop without calling detach() to verify leak-proof deinit cleanup.
        }
        XCTAssertEqual(DesktopPointerMonitor.shared.observerCount, baselineObservers)
        XCTAssertEqual(GooglyBlinkScheduler.shared.registeredCount, 0)
        XCTAssertFalse(GooglyBlinkScheduler.shared.isTimerRunning)

        // setActive(false) returns pupils cleanly to restOffset instead of freezing stuck mid-gaze.
        let controller = GooglyEyesOverlayController()
        controller.reduceMotionOverride = false
        controller.convertScreenPointToLocal = { $0 }
        controller.attach(to: parent)
        defer { controller.detach() }
        controller.configure(settings: GooglyEyesSettings(isEnabled: true, style: .classic), pairs: [pair], imageRect: CGRect(x: 0, y: 0, width: 300, height: 300), isPro: true)
        DesktopPointerMonitor.shared.simulatePointerMove(to: CGPoint(x: 0, y: 300))

        let eyeRoot = try XCTUnwrap(controller.containerLayer.sublayers?.first)
        let interior = try XCTUnwrap(eyeRoot.sublayers?.first)
        let pupilCarrier = try XCTUnwrap(interior.sublayers?.first)
        let mid = interior.bounds.width * 0.5
        XCTAssertGreaterThan(hypot(pupilCarrier.position.x - mid, pupilCarrier.position.y - mid), 1.0)

        controller.setActive(false)
        XCTAssertEqual(pupilCarrier.position.x, mid, accuracy: 0.01)
        XCTAssertEqual(pupilCarrier.position.y, mid, accuracy: 0.01)

        // forceRebuild re-rasterizes crisp bitmaps even on a minor ±6% resize (e.g., mouseUp).
        let rebuildsBefore = controller.layerRebuildCount
        controller.updateLayout(imageRect: CGRect(x: 0, y: 0, width: 318, height: 318), forceRebuild: false)
        XCTAssertEqual(controller.layerRebuildCount, rebuildsBefore)
        controller.updateLayout(imageRect: CGRect(x: 0, y: 0, width: 318, height: 318), forceRebuild: true)
        XCTAssertEqual(controller.layerRebuildCount, rebuildsBefore + 1)

        // activeTiltDegrees rotates screen velocity/gravity accurately into tilted widget coordinates.
        let rotated = GooglyEyesOverlayController.rotateScreenVectorToLocal(CGVector(dx: 0, dy: -100), tiltDegrees: 90)
        XCTAssertEqual(rotated.dx, -100, accuracy: 0.01)
        XCTAssertEqual(rotated.dy, 0, accuracy: 0.01)
    }

    func testFrameMaterialNarrowFilmNegativeMarkingsAndApertureSilhouetteHelpers() throws {
        let seed = UUID(uuidString: "55AA1122-3344-5566-7788-99AABBCCDDEE")!

        // Narrow to wide widths must never overlap markings horizontally or overflow outer bounds.
        for width in [CGFloat(72), 95, 120, 150, 260] {
            let outer = CGRect(x: 0, y: 0, width: width, height: 140)
            let photo = FrameMaterialRenderer.innerPhotoRect(in: outer, material: .filmNegativeStrip)
            let placements = FrameMaterialRenderer.filmNegativeMarkingsLayout(
                outer: outer,
                photo: photo,
                leftIndex: "12A",
                rightIndex: "13A",
                fontSize: 7.5
            )
            for isTop in [true, false] {
                let row = placements.filter { $0.isTop == isTop }.sorted { $0.x < $1.x }
                for item in row {
                    XCTAssertGreaterThanOrEqual(item.x, outer.minX, "width=\(width)")
                    XCTAssertLessThanOrEqual(item.x + item.width, outer.maxX, "width=\(width)")
                }
                for i in 1..<row.count {
                    XCTAssertGreaterThanOrEqual(row[i].x, row[i - 1].x + row[i - 1].width + 5.5, "Overlap at width=\(width)")
                }
            }
            if width <= 115 {
                XCTAssertFalse(placements.contains { $0.text == "ARRAS 400" }, "Tight width \(width) should drop ARRAS 400 to avoid overlap")
            }
        }

        // innerPhotoRect accurately inverts framePadding across all Pro materials.
        let photoSize = CGSize(width: 280, height: 210)
        for material in FrameMaterialStyle.allCases where material != .none {
            let pad = FrameMaterialRenderer.framePadding(for: material, photoSize: photoSize)
            let outer = CGRect(x: 0, y: 0, width: photoSize.width + pad.left + pad.right, height: photoSize.height + pad.top + pad.bottom)
            let inner = FrameMaterialRenderer.innerPhotoRect(in: outer, material: material)
            XCTAssertEqual(inner.minX, pad.left, accuracy: 0.05, material.rawValue)
            XCTAssertEqual(inner.minY, pad.bottom, accuracy: 0.05, material.rawValue)
            XCTAssertEqual(inner.width, photoSize.width, accuracy: 0.1, material.rawValue)
            XCTAssertEqual(inner.height, photoSize.height, accuracy: 0.1, material.rawValue)

            let silhouette = FrameMaterialRenderer.outerSilhouettePath(in: outer, material: material, seed: seed)
            XCTAssertFalse(silhouette.isEmpty, material.rawValue)
            XCTAssertTrue(silhouette.contains(CGPoint(x: outer.midX, y: outer.midY)), material.rawValue)
        }
    }

    @MainActor
    func testHangingFrameTopPinPendulumAnchorZeroClickGuardAndLiveLayoutUpdate() throws {
        let widgetID = UUID(uuidString: "8B12E400-0102-0304-0506-0708090A0B0C")!
        let bounds = CGRect(x: 0, y: 0, width: 240, height: 180)

        // Nail & string and bulldog clip pivot strictly above the top frame edge (y > 1.0) at the hanging pin/eyelet.
        let nailAnchor = HangingFrameOverlayController.pendulumAnchorPoint(for: .nailAndString, layerBounds: bounds, outerFrameRect: bounds)
        XCTAssertEqual(nailAnchor.x, 0.5, accuracy: 0.001)
        XCTAssertGreaterThan(nailAnchor.y, 1.05)

        let clipAnchor = HangingFrameOverlayController.pendulumAnchorPoint(for: .bulldogClip, layerBounds: bounds, outerFrameRect: bounds)
        XCTAssertEqual(clipAnchor.x, 0.5, accuracy: 0.001)
        XCTAssertGreaterThan(clipAnchor.y, 1.05)

        // Plain clicks (zero drag distance or near-zero velocity) must NOT trigger phantom swing.
        let controller = HangingFrameOverlayController()
        let parent = CALayer()
        let targetLayer = CALayer()
        targetLayer.bounds = bounds
        targetLayer.anchorPoint = CGPoint(x: 0.5, y: 0.5)
        targetLayer.position = CGPoint(x: 200, y: 150)
        parent.addSublayer(targetLayer)
        controller.attach(to: targetLayer)
        controller.update(settings: HangingFrameSettings(hardware: .nailAndString), photoRect: bounds, outerFrameRect: bounds, widgetID: widgetID, backingScale: 2.0)

        XCTAssertFalse(controller.triggerReleaseSwing(on: targetLayer, horizontalVelocity: 0, baseTiltDegrees: 0, reduceMotion: false))
        XCTAssertFalse(controller.triggerReleaseSwing(on: targetLayer, horizontalVelocity: 300, baseTiltDegrees: 0, reduceMotion: false, dragDistance: 1.5))

        // Real drag release pivots around the nail head while preserving visual frame with zero jump.
        let frameBefore = targetLayer.frame
        XCTAssertTrue(controller.triggerReleaseSwing(on: targetLayer, horizontalVelocity: 420, baseTiltDegrees: 0, reduceMotion: false, dragDistance: 40))
        XCTAssertEqual(targetLayer.anchorPoint.y, nailAnchor.y, accuracy: 0.001)
        XCTAssertEqual(targetLayer.frame.origin.x, frameBefore.origin.x, accuracy: 0.05)
        XCTAssertEqual(targetLayer.frame.origin.y, frameBefore.origin.y, accuracy: 0.05)

        // updateLayoutOnly repositions overlayLayer without discarding cached hardware CGImage.
        let cachedContents = try XCTUnwrap(controller.overlayLayer.contents as! CGImage?)
        let resized = CGRect(x: 0, y: 0, width: 300, height: 220)
        controller.updateLayoutOnly(photoRect: resized, outerFrameRect: resized)
        XCTAssertEqual(controller.overlayLayer.frame, HangingFrameOverlayController.hardwareFrameRect(for: .nailAndString, photoRect: resized, outerFrameRect: resized))
        XCTAssertTrue((controller.overlayLayer.contents as! CGImage?) === cachedContents)
    }

    // MARK: - Pixel Verification Helpers

    private func renderContext(width: Int, height: Int, draw: (CGContext) -> Void) throws -> CGImage {
        let ctx = try XCTUnwrap(CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: AppStoreGraphics.sRGBColorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        draw(ctx)
        return try XCTUnwrap(ctx.makeImage())
    }

    private func nonTransparentPixelCount(in image: CGImage) -> Int {
        guard let data = image.dataProvider?.data, let ptr = CFDataGetBytePtr(data) else { return 0 }
        let length = CFDataGetLength(data)
        let bpp = max(4, image.bitsPerPixel / 8)
        return stride(from: 3, to: length, by: bpp).reduce(0) { $0 + (ptr[$1] > 8 ? 1 : 0) }
    }

    private func assertNoInfiniteAnimations(in layer: CALayer, file: StaticString = #filePath, line: UInt = #line) {
        for key in layer.animationKeys() ?? [] {
            if let animation = layer.animation(forKey: key) {
                XCTAssertNotEqual(animation.repeatCount, .infinity, "Unexpected infinite animation '\(key)'", file: file, line: line)
                XCTAssertFalse(animation.repeatCount.isInfinite, "Unexpected infinite animation '\(key)'", file: file, line: line)
            }
        }
        for sublayer in layer.sublayers ?? [] {
            assertNoInfiniteAnimations(in: sublayer, file: file, line: line)
        }
    }

    private func collectAnimations(named key: String, in layer: CALayer) -> [CAAnimation] {
        var found: [CAAnimation] = []
        if let anim = layer.animation(forKey: key) { found.append(anim) }
        for sublayer in layer.sublayers ?? [] {
            found.append(contentsOf: collectAnimations(named: key, in: sublayer))
        }
        return found
    }
}
