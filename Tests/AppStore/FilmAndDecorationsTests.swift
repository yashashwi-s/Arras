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

    private func makeUTCDate(
        _ year: Int,
        _ month: Int,
        _ day: Int,
        hour: Int,
        minute: Int = 0,
        second: Int = 0
    ) -> Date {
        calendar.date(from: DateComponents(
            year: year,
            month: month,
            day: day,
            hour: hour,
            minute: minute,
            second: second
        ))!
    }

    private func makeTestImage(
        width: Int = 120,
        height: Int = 90,
        red: CGFloat = 0.85,
        green: CGFloat = 0.42,
        blue: CGFloat = 0.25
    ) -> NSImage {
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
        ctx.setFillColor(CGColor(colorSpace: colorSpace, components: [red, green, blue, 1.0])!)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.setFillColor(CGColor(colorSpace: colorSpace, components: [0.95, 0.92, 0.84, 1.0])!)
        ctx.fill(CGRect(x: width / 4, y: height / 4, width: width / 2, height: height / 2))
        let cg = ctx.makeImage()!
        return NSImage(cgImage: cg, size: CGSize(width: width, height: height))
    }

    private func centerPixelLuminance(of image: NSImage) -> Double? {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return nil
        }
        let sampleWidth = 1
        let sampleHeight = 1
        var pixel: [UInt8] = [0, 0, 0, 0]
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                  data: &pixel,
                  width: sampleWidth,
                  height: sampleHeight,
                  bitsPerComponent: 8,
                  bytesPerRow: 4,
                  space: colorSpace,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else {
            return nil
        }
        // Sample the middle of the photo aperture (slightly above vertical center due to bottom chin).
        let cx = cg.width / 2
        let cy = Int(Double(cg.height) * 0.56)
        guard let cropped = cg.cropping(to: CGRect(x: cx, y: cy, width: 1, height: 1)) else {
            return nil
        }
        ctx.draw(cropped, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let r = Double(pixel[0]) / 255.0
        let g = Double(pixel[1]) / 255.0
        let b = Double(pixel[2]) / 255.0
        return 0.2126 * r + 0.7152 * g + 0.0722 * b
    }

    // MARK: - FilmLabSettings developmentProgress

    func testDevelopmentProgressForInstantSpeedIsAlwaysComplete() {
        let start = makeUTCDate(2026, 12, 10, hour: 15, minute: 0)
        let settings = FilmLabSettings(
            stock: .classicInstant,
            developSpeed: .instant,
            exposureStartedAt: start,
            shakeBoost: 0
        )

        XCTAssertEqual(settings.developmentProgress(at: start, calendar: calendar), 1.0, accuracy: 0.0001)
        XCTAssertEqual(
            settings.developmentProgress(at: start.addingTimeInterval(-10), calendar: calendar),
            1.0,
            accuracy: 0.0001
        )
    }

    func testDevelopmentProgressForOneMinuteCombinesElapsedAndShakeBoostClamped() {
        let start = makeUTCDate(2026, 12, 10, hour: 15, minute: 0)
        var settings = FilmLabSettings(
            stock: .squareInstant,
            developSpeed: .oneMinute,
            exposureStartedAt: start,
            shakeBoost: 0
        )

        XCTAssertEqual(settings.developmentProgress(at: start, calendar: calendar), 0.0, accuracy: 0.0001)
        XCTAssertEqual(
            settings.developmentProgress(at: start.addingTimeInterval(30), calendar: calendar),
            0.5,
            accuracy: 0.0001
        )

        settings.shakeBoost = 0.35
        XCTAssertEqual(
            settings.developmentProgress(at: start.addingTimeInterval(15), calendar: calendar),
            0.60,
            accuracy: 0.0001
        )

        // Elapsed + shakeBoost above 1.0 must clamp strictly to 1.0.
        XCTAssertEqual(
            settings.developmentProgress(at: start.addingTimeInterval(50), calendar: calendar),
            1.0,
            accuracy: 0.0001
        )
    }

    func testDevelopmentProgressForTomorrowWaitsUntilSevenAMNextDay() {
        let exposure = makeUTCDate(2026, 12, 10, hour: 21, minute: 30)
        let settings = FilmLabSettings(
            stock: .expiredFilm,
            developSpeed: .tomorrow,
            exposureStartedAt: exposure,
            shakeBoost: 0
        )

        let justBeforeMorning = makeUTCDate(2026, 12, 11, hour: 6, minute: 59, second: 59)
        let morningRevealMidpoint = makeUTCDate(2026, 12, 11, hour: 7, minute: 0, second: 4)
        let afterMorning = makeUTCDate(2026, 12, 11, hour: 7, minute: 0, second: 10)

        XCTAssertEqual(settings.developmentProgress(at: exposure, calendar: calendar), 0.0, accuracy: 0.0001)
        XCTAssertEqual(settings.developmentProgress(at: justBeforeMorning, calendar: calendar), 0.0, accuracy: 0.0001)
        XCTAssertEqual(settings.developmentProgress(at: morningRevealMidpoint, calendar: calendar), 0.5, accuracy: 0.0001)
        XCTAssertEqual(settings.developmentProgress(at: afterMorning, calendar: calendar), 1.0, accuracy: 0.0001)
    }

    // MARK: - FilmShakeDetector

    func testShakeDetectorAcceleratesOnRapidDirectionReversals() {
        let detector = FilmShakeDetector()
        var totalBoost = 0.0
        var time: TimeInterval = 10.0

        // Seed initial point, then perform 11 rapid horizontal back-and-forth reversals.
        _ = detector.recordDragPoint(CGPoint(x: 100, y: 100), timestamp: time)
        for step in 1...12 {
            time += 0.065
            let x: CGFloat = (step % 2 == 1) ? 160 : 100
            totalBoost += detector.recordDragPoint(CGPoint(x: x, y: 100), timestamp: time)
        }

        XCTAssertGreaterThanOrEqual(totalBoost, 0.90, "11 rapid horizontal shakes should nearly or fully develop a 1-minute print")
        XCTAssertLessThanOrEqual(totalBoost, 1.35, "Per-shake boost should remain smooth and bounded")

        // Verify vertical rapid reversals work equally well after reset.
        detector.reset()
        var verticalBoost = 0.0
        time = 20.0
        _ = detector.recordDragPoint(CGPoint(x: 100, y: 100), timestamp: time)
        for step in 1...6 {
            time += 0.06
            let y: CGFloat = (step % 2 == 1) ? 155 : 100
            verticalBoost += detector.recordDragPoint(CGPoint(x: 100, y: y), timestamp: time)
        }
        XCTAssertGreaterThan(verticalBoost, 0.35, "Rapid vertical reversals should accelerate development")
    }

    func testShakeDetectorIgnoresSlowSteadyDraggingAndStraightMoves() {
        let detector = FilmShakeDetector()
        var time: TimeInterval = 1.0

        // Fast straight-line drag without direction reversal: zero shake boost.
        var straightBoost = 0.0
        for step in 0...10 {
            time += 0.03
            straightBoost += detector.recordDragPoint(CGPoint(x: CGFloat(step) * 28, y: 100), timestamp: time)
        }
        XCTAssertEqual(straightBoost, 0.0, accuracy: 0.0001)

        // Slow back-and-forth drag (~60 pt/s, well below shake speed threshold): zero shake boost.
        detector.reset()
        var slowBoost = 0.0
        time = 5.0
        _ = detector.recordDragPoint(CGPoint(x: 100, y: 100), timestamp: time)
        for step in 1...10 {
            time += 0.35
            let x: CGFloat = (step % 2 == 1) ? 120 : 100
            slowBoost += detector.recordDragPoint(CGPoint(x: x, y: 100), timestamp: time)
        }
        XCTAssertEqual(slowBoost, 0.0, accuracy: 0.0001)
    }

    // MARK: - FilmLabEngine Rendering & Insets

    func testStockBorderInsetsArePositiveAndInstantStocksHaveDeeperChin() {
        let photoSize = CGSize(width: 240, height: 240)
        for stock in FilmStockKind.allCases {
            let insets = FilmLabEngine.stockBorderInsets(for: stock, photoSize: photoSize)
            XCTAssertGreaterThan(insets.top, 0, "\(stock.rawValue) top inset should be positive")
            XCTAssertGreaterThan(insets.left, 0, "\(stock.rawValue) left inset should be positive")
            XCTAssertGreaterThan(insets.right, 0, "\(stock.rawValue) right inset should be positive")
            XCTAssertGreaterThan(insets.bottom, 0, "\(stock.rawValue) bottom inset should be positive")
        }

        for instantStock in [FilmStockKind.classicInstant, .squareInstant, .wideInstant, .expiredFilm] {
            let insets = FilmLabEngine.stockBorderInsets(for: instantStock, photoSize: photoSize)
            XCTAssertGreaterThan(
                insets.bottom,
                insets.top * 1.8,
                "\(instantStock.rawValue) should have a distinctly deeper bottom chin"
            )
        }
    }

    func testRenderFilmFrameProducesImagesForAllSixStocksAtZeroAndFullProgress() {
        let primary = makeTestImage(width: 140, height: 110, red: 0.90, green: 0.68, blue: 0.42)
        let secondary = makeTestImage(width: 140, height: 110, red: 0.35, green: 0.65, blue: 0.88)
        let seed = UUID()

        for stock in FilmStockKind.allCases {
            let outerSize: CGSize = stock == .photoBoothStrip
                ? CGSize(width: 120, height: 340)
                : CGSize(width: 200, height: 220)
            let settings = FilmLabSettings(
                stock: stock,
                developSpeed: stock == .expiredFilm ? .tomorrow : .oneMinute,
                exposureStartedAt: Date(),
                shakeBoost: 0
            )
            let extras = (stock == .halfFramePair || stock == .photoBoothStrip) ? [secondary] : []

            let unexposed = FilmLabEngine.renderFilmFrame(
                image: primary,
                extraImages: extras,
                settings: settings,
                progress: 0.0,
                outerSize: outerSize,
                seed: seed
            )
            let mid = FilmLabEngine.renderFilmFrame(
                image: primary,
                extraImages: extras,
                settings: settings,
                progress: 0.5,
                outerSize: outerSize,
                seed: seed
            )
            let developed = FilmLabEngine.renderFilmFrame(
                image: primary,
                extraImages: extras,
                settings: settings,
                progress: 1.0,
                outerSize: outerSize,
                seed: seed
            )

            XCTAssertNotNil(unexposed, "\(stock.rawValue) should render at 0.0 progress")
            XCTAssertNotNil(mid, "\(stock.rawValue) should render at 0.5 progress")
            XCTAssertNotNil(developed, "\(stock.rawValue) should render at 1.0 progress")
            XCTAssertEqual(unexposed?.size, outerSize)
            XCTAssertEqual(developed?.size, outerSize)

            // Verify bright subject develops visibly brighter than dark unexposed emulsion.
            if stock == .classicInstant,
               let darkLuma = unexposed.flatMap(centerPixelLuminance),
               let brightLuma = developed.flatMap(centerPixelLuminance) {
                XCTAssertLessThan(darkLuma, 0.35, "Unexposed instant emulsion should look dark")
                XCTAssertGreaterThan(brightLuma, darkLuma + 0.25, "Developed print should brighten markedly")
            }
        }
    }

    // MARK: - FilmDevelopmentScheduler

    @MainActor
    func testSchedulerTicksOnlyWhileDevelopingAndUsesSingleWakeTimerForTomorrow() {
        let scheduler = FilmDevelopmentScheduler(calendar: calendar)
        defer { scheduler.stopAll() }

        let now = makeUTCDate(2026, 12, 10, hour: 20, minute: 0)
        let instantID = UUID()
        let oneMinuteID = UUID()
        let tomorrowID = UUID()

        // Instant film needs no timer at all.
        scheduler.sync(items: [
            (instantID, FilmLabSettings(stock: .classicInstant, developSpeed: .instant, exposureStartedAt: now)),
        ], now: now)
        XCTAssertFalse(scheduler.isTicking)
        XCTAssertFalse(scheduler.hasScheduledMorningWake)

        // Tomorrow before 7:00 AM schedules one morning wake timer without 1-second ticking.
        scheduler.sync(items: [
            (tomorrowID, FilmLabSettings(stock: .expiredFilm, developSpeed: .tomorrow, exposureStartedAt: now)),
        ], now: now)
        XCTAssertFalse(scheduler.isTicking)
        XCTAssertTrue(scheduler.hasScheduledMorningWake)
        XCTAssertEqual(scheduler.nextMorningWakeDate, makeUTCDate(2026, 12, 11, hour: 7, minute: 0))

        // One-minute developing print starts 1-second ticking, notifies on completion, then stops.
        var tickedIDs: [Set<UUID>] = []
        scheduler.onTick = { ids in tickedIDs.append(ids) }
        scheduler.sync(items: [
            (oneMinuteID, FilmLabSettings(stock: .classicInstant, developSpeed: .oneMinute, exposureStartedAt: now)),
        ], now: now)
        XCTAssertTrue(scheduler.isTicking)
        XCTAssertEqual(scheduler.trackedCount, 1)

        scheduler.evaluateTick(now: now.addingTimeInterval(30))
        XCTAssertTrue(scheduler.isTicking)
        XCTAssertEqual(tickedIDs.last, [oneMinuteID])

        scheduler.evaluateTick(now: now.addingTimeInterval(65))
        XCTAssertEqual(tickedIDs.last, [oneMinuteID], "Final 1.0 completion tick should be delivered")
        XCTAssertFalse(scheduler.isTicking, "Timer must stop once all widgets finish developing")
        XCTAssertEqual(scheduler.trackedCount, 0)
    }

    // MARK: - Snow Accumulation, Cursor Brush-Off, and Melt Decay

    func testSnowAccumulationBuildsDriftAlongFrameTopEdgeAndClampsMaxDepth() throws {
        let frame = CGRect(x: 100, y: 200, width: 200, height: 150)
        var field = SnowDriftField()
        field.updateFrames([frame])

        // Snowflake missing the frame horizontally does not accumulate.
        XCTAssertFalse(field.collideFlake(x: 50, previousY: 360, nextY: 348, amount: 3.0))
        XCTAssertEqual(field.totalSnow, 0, accuracy: 0.0001)

        // Snowflakes hitting the top edge (maxY == 350) accumulate depth and feather to neighbors.
        XCTAssertTrue(field.collideFlake(x: 180, previousY: 358, nextY: 349, amount: 4.0))
        let drift = try XCTUnwrap(field.drifts.first)
        XCTAssertEqual(drift.depth(atX: 180), 4.0, accuracy: 0.001)
        XCTAssertGreaterThan(drift.depth(atX: 170), 1.0, "Neighboring bin should receive soft feathering")
        XCTAssertGreaterThan(drift.depth(atX: 190), 1.0, "Neighboring bin should receive soft feathering")

        // Repeated accumulation clamps smoothly at FrameSnowDrift.maxDepth.
        for _ in 0..<25 {
            _ = field.collideFlake(x: 180, previousY: 375, nextY: 350, amount: 4.0)
        }
        XCTAssertLessThanOrEqual(field.drifts[0].maxSettledDepth, FrameSnowDrift.maxDepth + 0.0001)
        XCTAssertEqual(field.drifts[0].depth(atX: 180), FrameSnowDrift.maxDepth, accuracy: 0.001)
    }

    func testSnowCursorBrushOffClearsSettledSnowAlongFrameTopEdge() {
        let frame = CGRect(x: 100, y: 200, width: 200, height: 150) // top edge y = 350
        var field = SnowDriftField()
        field.updateFrames([frame])

        // Build snow evenly across the top edge.
        for x in stride(from: CGFloat(105), through: CGFloat(295), by: 10) {
            _ = field.collideFlake(x: x, previousY: 356, nextY: 349, amount: 6.0)
        }
        let snowBefore = field.totalSnow
        XCTAssertGreaterThan(snowBefore, 60)

        // Cursor far below the top edge leaves snow completely untouched.
        let distantPuffs = field.brushOff(near: CGPoint(x: 200, y: 230))
        XCTAssertTrue(distantPuffs.isEmpty)
        XCTAssertEqual(field.totalSnow, snowBefore, accuracy: 0.001)

        // Moving cursor over the center of the top edge brushes off that zone and emits puff points.
        let brushedPuffs = field.brushOff(near: CGPoint(x: 200, y: 352), brushRadius: 34)
        XCTAssertFalse(brushedPuffs.isEmpty, "Brushing settled snow should return scatter puff locations")
        XCTAssertLessThan(field.totalSnow, snowBefore)
        XCTAssertEqual(field.drifts[0].depth(atX: 200), 0.0, accuracy: 0.001, "Directly brushed bin should be cleared")
        XCTAssertGreaterThan(field.drifts[0].depth(atX: 110), 2.0, "Unbrushed far edge of frame should retain snow")
    }

    func testSnowMeltDecaysMonotonicallyBackToZero() {
        let frame = CGRect(x: 0, y: 0, width: 120, height: 100)
        var drift = FrameSnowDrift(frame: frame)
        drift.accumulate(atX: 60, amount: 10.0)
        let initialTotal = drift.totalSnow
        XCTAssertGreaterThan(initialTotal, 10.0)

        drift.applyMelt(dt: 1.0)
        let afterOneSecond = drift.totalSnow
        XCTAssertLessThan(afterOneSecond, initialTotal)
        XCTAssertGreaterThan(afterOneSecond, 0)

        // Left alone long enough, settled snow melts cleanly back down to zero.
        for _ in 0..<80 {
            drift.applyMelt(dt: 1.0)
        }
        XCTAssertEqual(drift.totalSnow, 0.0, accuracy: 0.0001)
    }

    // MARK: - DesktopDecorationsController Persistence & Idle Teardown

    @MainActor
    func testDecorationsControllerPersistsPreferencesAndStaysIdleWhenOff() {
        let controller = DesktopDecorationsController(defaults: defaults, managesWindows: false)
        XCTAssertEqual(controller.activeDecoration, .none)
        XCTAssertEqual(controller.stringLightsMode, .warm)
        XCTAssertEqual(controller.intensity, DesktopDecorationsController.defaultIntensity, accuracy: 0.001)
        XCTAssertFalse(controller.hasActiveOverlays)
        XCTAssertFalse(controller.isAnimating)
        XCTAssertFalse(controller.hasMouseMonitor)

        controller.activeDecoration = .stringLights
        controller.stringLightsMode = .chase
        controller.intensity = 1.4 // clamps to 1.0
        XCTAssertEqual(controller.intensity, 1.0, accuracy: 0.001)

        // Fresh controller reading the same UserDefaults restores saved settings.
        let restored = DesktopDecorationsController(defaults: defaults, managesWindows: false)
        XCTAssertEqual(restored.activeDecoration, .stringLights)
        XCTAssertEqual(restored.stringLightsMode, .chase)
        XCTAssertEqual(restored.intensity, 1.0, accuracy: 0.001)

        restored.activeDecoration = .none
        XCTAssertFalse(restored.hasActiveOverlays)
        XCTAssertFalse(restored.isAnimating)
        XCTAssertFalse(restored.hasMouseMonitor)
    }

    @MainActor
    func testDecorationsControllerHidesOverlaysWhenProAccessExpires() {
        var hasPro = true
        let controller = DesktopDecorationsController(
            defaults: defaults,
            managesWindows: false,
            hasProAccessProvider: { hasPro }
        )
        controller.activeDecoration = .snow
        XCTAssertEqual(controller.activeDecoration, .snow)

        hasPro = false
        controller.reconcileProAccess()
        XCTAssertFalse(controller.hasActiveOverlays)
        XCTAssertFalse(controller.isAnimating)
        XCTAssertFalse(controller.hasMouseMonitor)
    }
}
