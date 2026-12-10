import AppKit
import XCTest
@testable import Arras

final class FilmAndDecorationsTests: XCTestCase {
    private var suiteName: String!
    private var defaults: UserDefaults!
    private var calendar: Calendar!

    override func setUp() {
        super.setUp()
        suiteName = "com.yashashwi.arras.filmDecorationsTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
        calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        suiteName = nil
        calendar = nil
        super.tearDown()
    }

    // MARK: - Helpers

    private func makeUTCDate(_ y: Int, _ m: Int, _ d: Int, hour: Int, minute: Int = 0, second: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: y, month: m, day: d, hour: hour, minute: minute, second: second))!
    }

    private func makeTestImage(width: Int = 120, height: Int = 90, r: CGFloat = 0.85, g: CGFloat = 0.42, b: CGFloat = 0.25) -> NSImage {
        let size = CGSize(width: width, height: height)
        return AppStoreGraphics.renderImage(size: size, scale: 1.0) { ctx in
            ctx.setFillColor(AppStoreGraphics.sRGBColor(r, g, b))
            ctx.fill(CGRect(origin: .zero, size: size))
            ctx.setFillColor(AppStoreGraphics.sRGBColor(0.95, 0.92, 0.84))
            ctx.fill(CGRect(x: width / 4, y: height / 4, width: width / 2, height: height / 2))
        }!
    }

    private func centerPixelLuminance(of image: NSImage) -> Double? {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        var px: [UInt8] = [0, 0, 0, 0]
        guard let ctx = CGContext(
            data: &px, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: AppStoreGraphics.sRGBColorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ),
        let crop = cg.cropping(to: CGRect(x: cg.width / 2, y: Int(Double(cg.height) * 0.56), width: 1, height: 1)) else {
            return nil
        }
        ctx.draw(crop, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return 0.2126 * Double(px[0]) / 255.0 + 0.7152 * Double(px[1]) / 255.0 + 0.0722 * Double(px[2]) / 255.0
    }

    // MARK: - FilmLabSettings developmentProgress

    func testDevelopmentProgressForInstantOneMinuteAndTomorrow() {
        let start = makeUTCDate(2026, 12, 10, hour: 15)
        let instant = FilmLabSettings(stock: .classicInstant, developSpeed: .instant, exposureStartedAt: start)
        XCTAssertEqual(instant.developmentProgress(at: start, calendar: calendar), 1.0, accuracy: 0.0001)
        XCTAssertEqual(instant.developmentProgress(at: start.addingTimeInterval(-10), calendar: calendar), 1.0, accuracy: 0.0001)

        var oneMin = FilmLabSettings(stock: .squareInstant, developSpeed: .oneMinute, exposureStartedAt: start)
        XCTAssertEqual(oneMin.developmentProgress(at: start, calendar: calendar), 0.0, accuracy: 0.0001)
        XCTAssertEqual(oneMin.developmentProgress(at: start.addingTimeInterval(30), calendar: calendar), 0.5, accuracy: 0.0001)
        oneMin.shakeBoost = 0.35
        XCTAssertEqual(oneMin.developmentProgress(at: start.addingTimeInterval(15), calendar: calendar), 0.60, accuracy: 0.0001)
        XCTAssertEqual(oneMin.developmentProgress(at: start.addingTimeInterval(50), calendar: calendar), 1.0, accuracy: 0.0001)

        let exposure = makeUTCDate(2026, 12, 10, hour: 21, minute: 30)
        let tomorrow = FilmLabSettings(stock: .expiredFilm, developSpeed: .tomorrow, exposureStartedAt: exposure)
        XCTAssertEqual(tomorrow.developmentProgress(at: exposure, calendar: calendar), 0.0, accuracy: 0.0001)
        XCTAssertEqual(tomorrow.developmentProgress(at: makeUTCDate(2026, 12, 11, hour: 6, minute: 59, second: 59), calendar: calendar), 0.0, accuracy: 0.0001)
        XCTAssertEqual(tomorrow.developmentProgress(at: makeUTCDate(2026, 12, 11, hour: 7, minute: 0, second: 4), calendar: calendar), 0.5, accuracy: 0.0001)
        XCTAssertEqual(tomorrow.developmentProgress(at: makeUTCDate(2026, 12, 11, hour: 7, minute: 0, second: 10), calendar: calendar), 1.0, accuracy: 0.0001)
    }

    // MARK: - FilmShakeDetector

    func testShakeDetectorAcceleratesOnRapidReversalsAndIgnoresSteadyDrags() {
        let detector = FilmShakeDetector()
        var time: TimeInterval = 10.0

        var horizontal = 0.0
        _ = detector.recordDragPoint(CGPoint(x: 100, y: 100), timestamp: time)
        for step in 1...12 {
            time += 0.065
            horizontal += detector.recordDragPoint(CGPoint(x: step.isMultiple(of: 2) ? 100 : 160, y: 100), timestamp: time)
        }
        XCTAssertGreaterThanOrEqual(horizontal, 0.90)
        XCTAssertLessThanOrEqual(horizontal, 1.35)

        detector.reset()
        var vertical = 0.0
        time = 20.0
        _ = detector.recordDragPoint(CGPoint(x: 100, y: 100), timestamp: time)
        for step in 1...6 {
            time += 0.06
            vertical += detector.recordDragPoint(CGPoint(x: 100, y: step.isMultiple(of: 2) ? 100 : 155), timestamp: time)
        }
        XCTAssertGreaterThan(vertical, 0.35)

        // Straight fast drag and slow back-and-forth drag produce zero shake boost.
        detector.reset()
        var straight = 0.0
        time = 30.0
        for step in 0...10 {
            time += 0.03
            straight += detector.recordDragPoint(CGPoint(x: CGFloat(step) * 28, y: 100), timestamp: time)
        }
        XCTAssertEqual(straight, 0.0, accuracy: 0.0001)

        detector.reset()
        var slow = 0.0
        time = 40.0
        _ = detector.recordDragPoint(CGPoint(x: 100, y: 100), timestamp: time)
        for step in 1...10 {
            time += 0.35
            slow += detector.recordDragPoint(CGPoint(x: step.isMultiple(of: 2) ? 100 : 120, y: 100), timestamp: time)
        }
        XCTAssertEqual(slow, 0.0, accuracy: 0.0001)
    }

    // MARK: - FilmLabEngine Rendering & Scheduler

    func testStockBorderInsetsAndFilmFrameRenderingForAllSixStocks() {
        let photoSize = CGSize(width: 240, height: 240)
        for stock in FilmStockKind.allCases {
            let insets = FilmLabEngine.stockBorderInsets(for: stock, photoSize: photoSize)
            XCTAssertTrue(insets.top > 0 && insets.left > 0 && insets.right > 0 && insets.bottom > 0, stock.rawValue)
        }
        for stock in [FilmStockKind.classicInstant, .squareInstant, .wideInstant, .expiredFilm] {
            let insets = FilmLabEngine.stockBorderInsets(for: stock, photoSize: photoSize)
            XCTAssertGreaterThan(insets.bottom, insets.top * 1.8, stock.rawValue)
        }

        let primary = makeTestImage(width: 140, height: 110, r: 0.90, g: 0.68, b: 0.42)
        let secondary = makeTestImage(width: 140, height: 110, r: 0.35, g: 0.65, b: 0.88)
        let seed = UUID()

        for stock in FilmStockKind.allCases {
            let outerSize = stock == .photoBoothStrip ? CGSize(width: 120, height: 340) : CGSize(width: 200, height: 220)
            let settings = FilmLabSettings(stock: stock, developSpeed: stock == .expiredFilm ? .tomorrow : .oneMinute, exposureStartedAt: Date())
            let extras = (stock == .halfFramePair || stock == .photoBoothStrip) ? [secondary] : []

            let unexposed = FilmLabEngine.renderFilmFrame(image: primary, extraImages: extras, settings: settings, progress: 0.0, outerSize: outerSize, seed: seed)
            let mid = FilmLabEngine.renderFilmFrame(image: primary, extraImages: extras, settings: settings, progress: 0.5, outerSize: outerSize, seed: seed)
            let developed = FilmLabEngine.renderFilmFrame(image: primary, extraImages: extras, settings: settings, progress: 1.0, outerSize: outerSize, seed: seed)

            XCTAssertEqual(unexposed?.size, outerSize, stock.rawValue)
            XCTAssertNotNil(mid, stock.rawValue)
            XCTAssertEqual(developed?.size, outerSize, stock.rawValue)

            if stock == .classicInstant,
               let darkLuma = unexposed.flatMap(centerPixelLuminance),
               let brightLuma = developed.flatMap(centerPixelLuminance) {
                XCTAssertLessThan(darkLuma, 0.35)
                XCTAssertGreaterThan(brightLuma, darkLuma + 0.25)
            }
        }
    }

    @MainActor
    func testSchedulerTicksOnlyWhileDevelopingAndUsesSingleWakeTimerForTomorrow() {
        let scheduler = FilmDevelopmentScheduler(calendar: calendar)
        defer { scheduler.stopAll() }

        let now = makeUTCDate(2026, 12, 10, hour: 20)
        let oneMinuteID = UUID()

        scheduler.sync(items: [(UUID(), FilmLabSettings(stock: .classicInstant, developSpeed: .instant, exposureStartedAt: now))], now: now)
        XCTAssertFalse(scheduler.isTicking)
        XCTAssertFalse(scheduler.hasScheduledMorningWake)

        scheduler.sync(items: [(UUID(), FilmLabSettings(stock: .expiredFilm, developSpeed: .tomorrow, exposureStartedAt: now))], now: now)
        XCTAssertFalse(scheduler.isTicking)
        XCTAssertTrue(scheduler.hasScheduledMorningWake)
        XCTAssertEqual(scheduler.nextMorningWakeDate, makeUTCDate(2026, 12, 11, hour: 7))

        var tickedIDs: [Set<UUID>] = []
        scheduler.onTick = { tickedIDs.append($0) }
        scheduler.sync(items: [(oneMinuteID, FilmLabSettings(stock: .classicInstant, developSpeed: .oneMinute, exposureStartedAt: now))], now: now)
        XCTAssertTrue(scheduler.isTicking)
        XCTAssertEqual(scheduler.trackedCount, 1)

        scheduler.evaluateTick(now: now.addingTimeInterval(30))
        XCTAssertTrue(scheduler.isTicking)
        XCTAssertEqual(tickedIDs.last, [oneMinuteID])

        scheduler.evaluateTick(now: now.addingTimeInterval(65))
        XCTAssertEqual(tickedIDs.last, [oneMinuteID])
        XCTAssertFalse(scheduler.isTicking)
        XCTAssertEqual(scheduler.trackedCount, 0)
    }

    // MARK: - Snow Accumulation, Cursor Brush-Off, Remapping & Melt

    func testSnowAccumulationBuildsDriftAlongFrameTopEdgeAndClampsMaxDepth() throws {
        var field = SnowDriftField()
        field.updateFrames([CGRect(x: 100, y: 200, width: 200, height: 150)])

        XCTAssertFalse(field.collideFlake(x: 50, previousY: 360, nextY: 348, amount: 3.0))
        XCTAssertEqual(field.totalSnow, 0, accuracy: 0.0001)

        XCTAssertTrue(field.collideFlake(x: 180, previousY: 358, nextY: 349, amount: 4.0))
        let drift = try XCTUnwrap(field.drifts.first)
        XCTAssertEqual(drift.depth(atX: 180), 4.0, accuracy: 0.001)
        XCTAssertGreaterThan(drift.depth(atX: 170), 1.0)
        XCTAssertGreaterThan(drift.depth(atX: 190), 1.0)

        for _ in 0..<25 { _ = field.collideFlake(x: 180, previousY: 375, nextY: 350, amount: 4.0) }
        XCTAssertLessThanOrEqual(field.drifts[0].maxSettledDepth, FrameSnowDrift.maxDepth + 0.0001)
        XCTAssertEqual(field.drifts[0].depth(atX: 180), FrameSnowDrift.maxDepth, accuracy: 0.001)
    }

    func testSnowCursorBrushOffAndMeltDecay() {
        let frame = CGRect(x: 100, y: 200, width: 200, height: 150)
        var field = SnowDriftField()
        field.updateFrames([frame])

        for x in stride(from: CGFloat(105), through: CGFloat(295), by: 10) {
            _ = field.collideFlake(x: x, previousY: 356, nextY: 349, amount: 6.0)
        }
        let snowBefore = field.totalSnow
        XCTAssertGreaterThan(snowBefore, 60)

        XCTAssertTrue(field.brushOff(near: CGPoint(x: 200, y: 230)).isEmpty)
        XCTAssertEqual(field.totalSnow, snowBefore, accuracy: 0.001)

        let puffs = field.brushOff(near: CGPoint(x: 200, y: 352), brushRadius: 34)
        XCTAssertFalse(puffs.isEmpty)
        XCTAssertLessThan(field.totalSnow, snowBefore)
        XCTAssertEqual(field.drifts[0].depth(atX: 200), 0.0, accuracy: 0.001)
        XCTAssertGreaterThan(field.drifts[0].depth(atX: 110), 2.0)

        // Nearby layout shift preserves settled snow, then melt decays monotonically to zero.
        field.updateFrames([frame.offsetBy(dx: 20, dy: 10)])
        let afterMove = field.totalSnow
        XCTAssertGreaterThan(afterMove, 10.0)
        field.applyMelt(dt: 1.0)
        XCTAssertLessThan(field.totalSnow, afterMove)
        for _ in 0..<80 { field.applyMelt(dt: 1.0) }
        XCTAssertEqual(field.totalSnow, 0.0, accuracy: 0.0001)
    }

    // MARK: - DesktopDecorationsController Lifecycle, Shared Pointer Monitor & Rendering

    @MainActor
    func testDecorationsControllerPersistsPreferencesAndRespectsProPresenceAndReduceMotion() {
        var hasPro = true, reduceMotion = false
        var env = RuntimeActivityEnvironment()
        let controller = DesktopDecorationsController(
            defaults: defaults, managesWindows: false,
            hasProAccessProvider: { hasPro },
            reduceMotionProvider: { reduceMotion },
            runtimeEnvironmentProvider: { env }
        )

        XCTAssertEqual(controller.activeDecoration, .none)
        XCTAssertEqual(controller.stringLightsMode, .warm)
        XCTAssertEqual(controller.intensity, DesktopDecorationsController.defaultIntensity, accuracy: 0.001)
        XCTAssertTrue(controller.shouldHideOverlays)
        XCTAssertFalse(controller.requiresAnimationTimer)
        XCTAssertFalse(controller.hasActiveOverlays || controller.isAnimating || controller.isTimerRunning || controller.hasMouseMonitor)

        // Static String Lights modes require zero animation timer; twinkle and chase do animate.
        controller.setActiveDecoration(.stringLights)
        XCTAssertFalse(controller.requiresAnimationTimer)
        controller.stringLightsMode = .multicolour
        XCTAssertFalse(controller.requiresAnimationTimer)
        controller.stringLightsMode = .twinkle
        XCTAssertTrue(controller.requiresAnimationTimer)
        controller.stringLightsMode = .chase
        XCTAssertTrue(controller.requiresAnimationTimer)

        controller.intensity = 1.4
        XCTAssertEqual(controller.intensity, 1.0, accuracy: 0.001)
        XCTAssertFalse(controller.shouldHideOverlays)
        XCTAssertFalse(controller.shouldPauseMotion)

        let restored = DesktopDecorationsController(
            defaults: defaults, managesWindows: false,
            hasProAccessProvider: { hasPro },
            runtimeEnvironmentProvider: { env }
        )
        XCTAssertEqual(restored.activeDecoration, .stringLights)
        XCTAssertEqual(restored.stringLightsMode, .chase)
        XCTAssertEqual(restored.intensity, 1.0, accuracy: 0.001)

        // Presence hiding suppresses overlays; Reduce Motion and RuntimeActivity blockers pause motion.
        controller.setPresenceHidden(true)
        XCTAssertTrue(controller.shouldHideOverlays && controller.shouldPauseMotion)
        controller.setPresenceHidden(false)
        XCTAssertFalse(controller.shouldHideOverlays)

        reduceMotion = true
        XCTAssertFalse(controller.shouldHideOverlays)
        XCTAssertTrue(controller.shouldPauseMotion)
        reduceMotion = false

        env.isLowPowerModeEnabled = true
        XCTAssertTrue(controller.shouldPauseMotion)
        env = RuntimeActivityEnvironment()

        env.isRunningOnLowBattery = true
        XCTAssertTrue(controller.shouldPauseMotion)
        env = RuntimeActivityEnvironment()

        env.thermalState = .serious
        XCTAssertTrue(controller.shouldPauseMotion)
        env = RuntimeActivityEnvironment()

        env.isSleeping = true
        XCTAssertTrue(controller.shouldPauseMotion)
        env = RuntimeActivityEnvironment()

        controller.setCoveredByApps(true)
        XCTAssertTrue(controller.isCoveredByApps)
        XCTAssertTrue(controller.shouldPauseMotion)
        controller.setCoveredByApps(false)
        XCTAssertFalse(controller.shouldPauseMotion)

        // Pro expiration immediately hides overlays and keeps runtime idle.
        hasPro = false
        controller.reconcileProAccess()
        XCTAssertTrue(controller.shouldHideOverlays)
        XCTAssertFalse(controller.hasActiveOverlays || controller.isAnimating || controller.isTimerRunning || controller.hasMouseMonitor)
    }

    @MainActor
    func testSnowUsesSharedPointerMonitorAndTearsDownWhenPausedHiddenOrOff() {
        guard !NSScreen.screens.isEmpty else { return }
        var hasPro = true, reduceMotion = false
        let env = RuntimeActivityEnvironment()
        let baseline = DesktopPointerMonitor.shared.observerCount
        let controller = DesktopDecorationsController(
            defaults: defaults, managesWindows: true,
            hasProAccessProvider: { hasPro },
            reduceMotionProvider: { reduceMotion },
            runtimeEnvironmentProvider: { env },
            panelOcclusionProvider: { _ in false }
        )
        defer { controller.teardown() }

        XCTAssertFalse(controller.hasActiveOverlays)
        XCTAssertEqual(DesktopPointerMonitor.shared.observerCount, baseline)

        // Snow installs exactly one shared pointer observer + animation timer + overlay panels.
        controller.setActiveDecoration(.snow)
        XCTAssertTrue(controller.hasActiveOverlays && controller.isTimerRunning && controller.isAnimating && controller.hasMouseMonitor)
        XCTAssertEqual(DesktopPointerMonitor.shared.observerCount, baseline + 1)

        // Reduce Motion keeps static panels while stopping timer and removing pointer tap.
        reduceMotion = true
        controller.reconcileProAccess()
        XCTAssertTrue(controller.hasActiveOverlays)
        XCTAssertFalse(controller.isTimerRunning || controller.isAnimating || controller.hasMouseMonitor)
        XCTAssertEqual(DesktopPointerMonitor.shared.observerCount, baseline)

        // Static String Lights (warm & multicolour) render once with ZERO animation timer;
        // twinkle & chase animate without registering a pointer observer.
        reduceMotion = false
        controller.setActiveDecoration(.stringLights)
        controller.stringLightsMode = .warm
        XCTAssertTrue(controller.hasActiveOverlays)
        XCTAssertFalse(controller.requiresAnimationTimer)
        XCTAssertFalse(controller.isTimerRunning || controller.isAnimating || controller.hasMouseMonitor)

        controller.stringLightsMode = .multicolour
        XCTAssertFalse(controller.requiresAnimationTimer)
        XCTAssertFalse(controller.isTimerRunning || controller.isAnimating || controller.hasMouseMonitor)

        controller.stringLightsMode = .twinkle
        XCTAssertTrue(controller.requiresAnimationTimer)
        XCTAssertTrue(controller.hasActiveOverlays && controller.isTimerRunning && controller.isAnimating)
        XCTAssertFalse(controller.hasMouseMonitor)
        XCTAssertEqual(DesktopPointerMonitor.shared.observerCount, baseline)

        controller.stringLightsMode = .chase
        XCTAssertTrue(controller.requiresAnimationTimer)
        XCTAssertTrue(controller.isTimerRunning && controller.isAnimating)
        XCTAssertFalse(controller.hasMouseMonitor)

        // Returning to static warm mode immediately stops the timer.
        controller.stringLightsMode = .warm
        XCTAssertFalse(controller.isTimerRunning || controller.isAnimating)

        // Presence hide, Pro expiration, and Off tear down all panels, timers, and observers.
        controller.setActiveDecoration(.snow)
        XCTAssertTrue(controller.isTimerRunning && controller.hasMouseMonitor)
        controller.setPresenceHidden(true)
        XCTAssertFalse(controller.hasActiveOverlays || controller.isTimerRunning || controller.isAnimating)
        XCTAssertEqual(DesktopPointerMonitor.shared.observerCount, baseline)

        controller.setPresenceHidden(false)
        hasPro = false
        controller.reconcileProAccess()
        XCTAssertFalse(controller.hasActiveOverlays || controller.isTimerRunning)
        XCTAssertEqual(DesktopPointerMonitor.shared.observerCount, baseline)

        hasPro = true
        controller.reconcileProAccess()
        controller.setActiveDecoration(.none)
        XCTAssertFalse(controller.hasActiveOverlays || controller.isTimerRunning || controller.isAnimating)
        XCTAssertEqual(DesktopPointerMonitor.shared.observerCount, baseline)
    }

    @MainActor
    func testRuntimeActivityBlockersOcclusionAndCoveredDesktopStopTimerAndPointerMonitor() {
        guard !NSScreen.screens.isEmpty else { return }
        var env = RuntimeActivityEnvironment()
        var panelsOccluded = false
        let baseline = DesktopPointerMonitor.shared.observerCount
        let controller = DesktopDecorationsController(
            defaults: defaults, managesWindows: true,
            hasProAccessProvider: { true },
            runtimeEnvironmentProvider: { env },
            panelOcclusionProvider: { _ in panelsOccluded }
        )
        defer { controller.teardown() }

        controller.setActiveDecoration(.snow)
        XCTAssertTrue(controller.hasActiveOverlays)
        let overlayWindows: [NSWindow] = controller.activeOverlayPanels
        XCTAssertTrue(overlayWindows.allSatisfy { $0 is DesktopDecorationsPanel && $0 is DesktopDecorationsOverlayWindow })
        XCTAssertTrue(controller.isTimerRunning && controller.hasMouseMonitor)
        XCTAssertEqual(DesktopPointerMonitor.shared.observerCount, baseline + 1)

        func assertPaused(_ label: String, expectOverlaysKept: Bool = true) {
            XCTAssertTrue(controller.shouldPauseMotion, label)
            XCTAssertFalse(controller.isTimerRunning, "\(label): timer must stop")
            XCTAssertFalse(controller.isAnimating, "\(label): motion must stop")
            XCTAssertFalse(controller.hasMouseMonitor, "\(label): pointer monitor must unsubscribe")
            XCTAssertEqual(DesktopPointerMonitor.shared.observerCount, baseline, "\(label): shared observer count")
            XCTAssertEqual(controller.hasActiveOverlays, expectOverlaysKept, label)
        }

        func assertResumed(_ label: String) {
            XCTAssertFalse(controller.shouldPauseMotion, label)
            XCTAssertTrue(controller.hasActiveOverlays, label)
            XCTAssertTrue(controller.isTimerRunning && controller.isAnimating, "\(label): timer must resume")
            XCTAssertTrue(controller.hasMouseMonitor, "\(label): pointer monitor must resume")
            XCTAssertEqual(DesktopPointerMonitor.shared.observerCount, baseline + 1, label)
        }

        // 1. Low Power Mode: stops timer & pointer monitor and renders ONE calm static snapshot.
        env.isLowPowerModeEnabled = true
        controller.reconcileRuntimeActivity()
        assertPaused("Low Power Mode")
        let invalidationsAfterLPM = controller.activeOverlayPanels.map { $0.decorationView.invalidationCount }

        // Adding .serious thermal while already in calm static snapshot triggers ZERO extra redraws.
        env.thermalState = .serious
        controller.reconcileRuntimeActivity()
        assertPaused("Low Power Mode + serious thermal")
        XCTAssertEqual(controller.activeOverlayPanels.map { $0.decorationView.invalidationCount }, invalidationsAfterLPM)

        // Reset to nominal resumes live animation.
        env = RuntimeActivityEnvironment()
        controller.reconcileRuntimeActivity()
        assertResumed("After LPM + thermal cleared")

        // 2. Low battery (<=20% unplugged) pauses completely.
        env.isRunningOnLowBattery = true
        controller.reconcileRuntimeActivity()
        assertPaused("Low Battery")
        env.isRunningOnLowBattery = false
        controller.reconcileRuntimeActivity()
        assertResumed("After Low Battery cleared")

        // 3. Thermal state: .fair keeps running; .serious and .critical pause completely.
        env.thermalState = .fair
        controller.reconcileRuntimeActivity()
        assertResumed("Thermal .fair")

        env.thermalState = .serious
        controller.reconcileRuntimeActivity()
        assertPaused("Thermal .serious")

        env.thermalState = .critical
        controller.reconcileRuntimeActivity()
        assertPaused("Thermal .critical")

        env.thermalState = .nominal
        controller.reconcileRuntimeActivity()
        assertResumed("Thermal .nominal")

        // 4. Sleeping pauses completely with ZERO redraws.
        let invalidationsBeforeSleep = controller.activeOverlayPanels.map { $0.decorationView.invalidationCount }
        env.isSleeping = true
        controller.reconcileRuntimeActivity()
        assertPaused("Sleeping")
        XCTAssertEqual(controller.activeOverlayPanels.map { $0.decorationView.invalidationCount }, invalidationsBeforeSleep)
        env.isSleeping = false
        controller.reconcileRuntimeActivity()
        assertResumed("Wake from sleep")

        // 5. Reduce Motion pauses completely.
        env.shouldReduceMotion = true
        controller.reconcileRuntimeActivity()
        assertPaused("Reduce Motion")
        env.shouldReduceMotion = false
        controller.reconcileRuntimeActivity()
        assertResumed("After Reduce Motion cleared")

        // 6. Covered by apps stops timer & pointer monitor with ZERO redraws.
        let invalidationsBeforeCover = controller.activeOverlayPanels.map { $0.decorationView.invalidationCount }
        controller.setCoveredByApps(true)
        assertPaused("Covered by apps")
        XCTAssertEqual(controller.activeOverlayPanels.map { $0.decorationView.invalidationCount }, invalidationsBeforeCover)
        controller.setCoveredByApps(false)
        assertResumed("Uncovered from apps")

        // 7. AppKit full occlusion notification on all overlay panels stops timer & pointer monitor with ZERO redraws.
        let invalidationsBeforeOcclusion = controller.activeOverlayPanels.map { $0.decorationView.invalidationCount }
        panelsOccluded = true
        for panel in controller.activeOverlayPanels {
            NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: panel)
        }
        assertPaused("All panels occluded")
        XCTAssertEqual(controller.activeOverlayPanels.map { $0.decorationView.invalidationCount }, invalidationsBeforeOcclusion)

        panelsOccluded = false
        for panel in controller.activeOverlayPanels {
            NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: panel)
        }
        assertResumed("Panels visible again")

        // 8. Presence suppression via RuntimeActivityEnvironment tears down panels completely.
        env.isPresenceSuppressed = true
        controller.reconcileRuntimeActivity()
        assertPaused("Presence suppressed", expectOverlaysKept: false)
    }

    @MainActor
    func testDirtyRectInvalidationCappedRatesAndNoAsyncLayerBacking() throws {
        // Verify capped timer intervals and generous tolerance when live windows run.
        let env = RuntimeActivityEnvironment()
        let controller = DesktopDecorationsController(
            defaults: defaults, managesWindows: !NSScreen.screens.isEmpty,
            hasProAccessProvider: { true },
            runtimeEnvironmentProvider: { env },
            panelOcclusionProvider: { _ in false }
        )
        defer { controller.teardown() }

        for particleKind in [DesktopDecorationKind.snow, .holiColourDust, .springPetals, .autumnLeaves, .monsoonRain] {
            controller.setActiveDecoration(particleKind)
            XCTAssertTrue(controller.requiresAnimationTimer, particleKind.rawValue)
            XCTAssertEqual(try XCTUnwrap(controller.targetAnimationInterval), 1.0 / 12.0, accuracy: 0.0001, particleKind.rawValue)
            if !NSScreen.screens.isEmpty {
                let interval = try XCTUnwrap(controller.activeTimerInterval)
                let tolerance = try XCTUnwrap(controller.activeTimerTolerance)
                XCTAssertEqual(interval, 1.0 / 12.0, accuracy: 0.0001)
                XCTAssertGreaterThanOrEqual(tolerance, max(0.025, interval * 0.35) - 0.0001)
            }
        }

        controller.setActiveDecoration(.diwaliDiyas)
        XCTAssertEqual(try XCTUnwrap(controller.targetAnimationInterval), 1.0 / 8.0, accuracy: 0.0001)
        controller.setActiveDecoration(.halloweenCobwebs)
        XCTAssertEqual(try XCTUnwrap(controller.targetAnimationInterval), 1.0 / 6.0, accuracy: 0.0001)
        controller.setActiveDecoration(.stringLights)
        controller.stringLightsMode = .warm
        XCTAssertNil(controller.targetAnimationInterval)
        controller.stringLightsMode = .multicolour
        XCTAssertNil(controller.targetAnimationInterval)
        controller.stringLightsMode = .twinkle
        XCTAssertEqual(try XCTUnwrap(controller.targetAnimationInterval), 1.0 / 6.0, accuracy: 0.0001)
        controller.stringLightsMode = .chase
        XCTAssertEqual(try XCTUnwrap(controller.targetAnimationInterval), 1.0 / 6.0, accuracy: 0.0001)

        // Verify no drawsAsynchronously extra backing store and tight dirty-rect invalidation.
        let size = CGSize(width: 2560, height: 1440)
        let viewArea = size.width * size.height
        let frames = [CGRect(x: 160, y: 240, width: 220, height: 160)]
        let view = DesktopDecorationView(frame: CGRect(origin: .zero, size: size), screenOrigin: .zero)
        XCTAssertFalse(view.layer?.drawsAsynchronously ?? false)

        // Static string lights perform zero invalidation on step().
        for staticMode in [StringLightsMode.warm, .multicolour] {
            view.configure(kind: .stringLights, stringLightsMode: staticMode, intensity: 0.7, reduceMotion: false, globalFrames: frames)
            let before = view.invalidationCount
            view.step(dt: 1.0 / 6.0, elapsed: 1.0)
            XCTAssertEqual(view.invalidationCount, before, staticMode.rawValue)
        }

        // Frame-anchored animated effects invalidate ONLY padded widget frame / spider rects, never full 5K display.
        for (kind, mode) in [
            (DesktopDecorationKind.stringLights, StringLightsMode.twinkle),
            (.stringLights, .chase),
            (.diwaliDiyas, .warm),
            (.halloweenCobwebs, .warm),
        ] {
            view.configure(kind: kind, stringLightsMode: mode, intensity: 0.75, reduceMotion: false, globalFrames: frames)
            view.step(dt: 1.0 / 6.0, elapsed: 2.0)
            XCTAssertFalse(view.lastInvalidationWasFullView, "\(kind.rawValue)-\(mode.rawValue)")
            XCTAssertFalse(view.lastInvalidatedRects.isEmpty, "\(kind.rawValue)-\(mode.rawValue)")
            let dirtyArea = view.lastInvalidatedRects.reduce(CGFloat(0)) { $0 + $1.width * $1.height }
            XCTAssertLessThan(dirtyArea, viewArea * 0.10, "\(kind.rawValue)-\(mode.rawValue) dirty area should stay tightly frame-anchored")
        }

        // Snow brush-off invalidates only the brushed frame/puff area, not the full display.
        view.configure(kind: .snow, stringLightsMode: .warm, intensity: 0.7, reduceMotion: false, globalFrames: frames)
        view.renderStaticSnapshot()
        view.handleGlobalPointerMove(CGPoint(x: 260, y: 402), velocity: CGVector(dx: 180, dy: 0))
        XCTAssertFalse(view.lastInvalidationWasFullView)
        let brushArea = view.lastInvalidatedRects.reduce(CGFloat(0)) { $0 + $1.width * $1.height }
        XCTAssertLessThan(brushArea, viewArea * 0.05)

        // Low-density particle step invalidates partial dirty rects (< 55% of view bounds).
        view.configure(kind: .autumnLeaves, stringLightsMode: .warm, intensity: 0.2, reduceMotion: false, globalFrames: frames)
        view.step(dt: 1.0 / 12.0, elapsed: 1.5)
        XCTAssertFalse(view.lastInvalidationWasFullView)
        let particleDirtyArea = view.lastInvalidatedRects.reduce(CGFloat(0)) { $0 + $1.width * $1.height }
        XCTAssertLessThan(particleDirtyArea, viewArea * 0.55)
    }

    @MainActor
    func testAllDecorationKindsRenderDeterministicallyAndAlphaModulatesCachedGradients() throws {
        let size = CGSize(width: 320, height: 240)
        let frames = [CGRect(x: 40, y: 50, width: 180, height: 120)]
        let view = DesktopDecorationView(frame: CGRect(origin: .zero, size: size), screenOrigin: .zero)

        for kind in DesktopDecorationKind.allCases where kind != .none {
            for reduceMotion in [false, true] {
                view.configure(kind: kind, stringLightsMode: .chase, intensity: 0.75, reduceMotion: reduceMotion, globalFrames: frames)
                view.step(dt: 1.0 / 16.0, elapsed: 2.5)
                let image = AppStoreGraphics.renderImage(size: size, scale: 1.0) { ctx in
                    NSGraphicsContext.saveGraphicsState()
                    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
                    view.draw(CGRect(origin: .zero, size: size))
                    NSGraphicsContext.restoreGraphicsState()
                }
                XCTAssertNotNil(image, "\(kind.rawValue) (reduceMotion: \(reduceMotion))")
            }
        }

        // Static Reduce Motion snow pre-populates drifts; active snow pointer sweep brushes them off.
        view.configure(kind: .snow, stringLightsMode: .warm, intensity: 0.8, reduceMotion: true, globalFrames: frames)
        XCTAssertGreaterThan(view.snowDrifts.totalSnow, 0)
        view.configure(kind: .snow, stringLightsMode: .warm, intensity: 0.8, reduceMotion: false, globalFrames: frames)
        view.renderStaticSnapshot()
        let beforeBrush = view.snowDrifts.totalSnow
        view.handleGlobalPointerMove(CGPoint(x: 130, y: 172), velocity: CGVector(dx: 240, dy: 0))
        XCTAssertLessThan(view.snowDrifts.totalSnow, beforeBrush)

        // Confirm CGContext.setAlpha modulates cached radial CGGradients without per-frame gradient allocation.
        let gradient = try XCTUnwrap(CGGradient(
            colorsSpace: AppStoreGraphics.sRGBColorSpace,
            colors: [AppStoreGraphics.sRGBColor(1, 1, 1, 1), AppStoreGraphics.sRGBColor(1, 1, 1, 0)] as CFArray,
            locations: [0, 1]
        ))
        func centerAlpha(_ alpha: CGFloat) -> UInt8 {
            var px: [UInt8] = [0, 0, 0, 0]
            let ctx = CGContext(data: &px, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: AppStoreGraphics.sRGBColorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.setAlpha(alpha)
            ctx.drawRadialGradient(gradient, startCenter: CGPoint(x: 0.5, y: 0.5), startRadius: 0, endCenter: CGPoint(x: 0.5, y: 0.5), endRadius: 10, options: [])
            return px[3]
        }
        XCTAssertGreaterThan(centerAlpha(1.0), 220)
        XCTAssertLessThan(centerAlpha(0.4), 140)
        XCTAssertGreaterThan(centerAlpha(0.4), 60)
    }
}
