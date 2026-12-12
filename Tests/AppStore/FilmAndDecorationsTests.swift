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

    // MARK: - Snow Accumulation, Swept Cursor Brush-Off, UUID Tracking & Melt

    func testSnowAccumulationBuildsDriftAlongFrameTopEdgeAndClampsMaxDepth() throws {
        var field = SnowDriftField()
        field.updateTargets([DecorationTarget(id: UUID(), frame: CGRect(x: 100, y: 200, width: 200, height: 150))])

        XCTAssertFalse(field.collideFlake(x: 50, previousY: 360, nextY: 348, amount: 3.0))
        XCTAssertEqual(field.totalSnow, 0, accuracy: 0.0001)

        XCTAssertTrue(field.collideFlake(x: 180, previousY: 358, nextY: 349, amount: 4.0))
        let drift = try XCTUnwrap(field.drifts.first)
        XCTAssertEqual(drift.binWidth, FrameSnowDrift.defaultBinWidth, accuracy: 0.001)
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
        let id = UUID()
        field.updateTargets([DecorationTarget(id: id, frame: frame)])

        for x in stride(from: CGFloat(105), through: CGFloat(295), by: 6) {
            _ = field.collideFlake(x: x, previousY: 356, nextY: 349, amount: 4.0)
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

        // Nearby layout shift preserves settled snow, then gentle melt decays monotonically to zero.
        field.updateTargets([DecorationTarget(id: id, frame: frame.offsetBy(dx: 20, dy: 10))])
        let afterMove = field.totalSnow
        XCTAssertGreaterThan(afterMove, 10.0)
        field.applyMelt(dt: 1.0)
        XCTAssertLessThan(field.totalSnow, afterMove)
        for _ in 0..<500 { field.applyMelt(dt: 1.0) }
        XCTAssertEqual(field.totalSnow, 0.0, accuracy: 0.0001)
    }

    @MainActor
    func testDecorationTargetUUIDTrackingTranslatesDriftsShedsOnBriskDragAndPreventsGhostDrifts() throws {
        let idA = UUID()
        let idB = UUID()
        let stickerID = UUID()
        let rectA = CGRect(x: 100, y: 180, width: 220, height: 150)
        let rectB = CGRect(x: 420, y: 180, width: 200, height: 140)
        let stickerRect = CGRect(x: 700, y: 180, width: 180, height: 180)

        let view = DesktopDecorationView(frame: CGRect(x: 0, y: 0, width: 1280, height: 800), screenOrigin: .zero)
        let targetA = DecorationTarget(id: idA, frame: rectA, cornerRadius: 12, tiltDegrees: 2)
        let targetB = DecorationTarget(id: idB, frame: rectB, cornerRadius: 8, tiltDegrees: -3)
        let sticker = DecorationTarget(id: stickerID, frame: stickerRect, isCutoutSticker: true)

        view.configure(
            kind: .snow,
            stringLightsMode: .warm,
            intensity: 0.8,
            reduceMotion: false,
            globalTargets: [targetA, targetB, sticker]
        )

        // Cutout sticker must be excluded from rectangular snow ledges.
        XCTAssertEqual(view.activeDriftLayerIDs, Set([idA, idB]))
        XCTAssertFalse(view.activeDriftLayerIDs.contains(stickerID))

        // Seed snow on both A and B.
        view.renderStaticSnapshot()
        let initialSnowA = try XCTUnwrap(view.snowDrifts.drift(for: idA)).totalSnow
        let initialSnowB = try XCTUnwrap(view.snowDrifts.drift(for: idB)).totalSnow
        XCTAssertGreaterThan(initialSnowA, 20)
        XCTAssertGreaterThan(initialSnowB, 20)

        // Gentle glide (<= 6pt) translates A's drift smoothly with zero snow lost and zero ghost drift.
        let gentleRectA = rectA.offsetBy(dx: 4, dy: 2)
        view.updateGlobalTargets([
            DecorationTarget(id: idA, frame: gentleRectA, cornerRadius: 12, tiltDegrees: 2),
            targetB,
            sticker,
        ])
        let gentleDriftA = try XCTUnwrap(view.snowDrifts.drift(for: idA))
        XCTAssertEqual(gentleDriftA.frame, gentleRectA)
        XCTAssertEqual(gentleDriftA.totalSnow, initialSnowA, accuracy: 0.001)
        XCTAssertEqual(view.activeSnowPuffCount, 0)

        // Brisk drag (> 6pt) translates A to a far-away rect (zero drift at old rect!) and sheds snow puffs.
        let farRectA = rectA.offsetBy(dx: 240, dy: 90)
        view.updateGlobalTargets([
            DecorationTarget(id: idA, frame: farRectA, cornerRadius: 12, tiltDegrees: 2),
            targetB,
            sticker,
        ])
        let movedDriftA = try XCTUnwrap(view.snowDrifts.drift(for: idA))
        XCTAssertEqual(movedDriftA.frame, farRectA)
        XCTAssertGreaterThan(movedDriftA.totalSnow, 10)
        XCTAssertLessThan(movedDriftA.totalSnow, initialSnowA)
        XCTAssertGreaterThan(view.activeSnowPuffCount, 0)
        XCTAssertFalse(view.snowDrifts.drifts.contains { $0.frame == rectA || $0.frame == gentleRectA })

        // Removing / hiding target A immediately removes its drift and GPU layer (zero ghost drifts).
        view.updateGlobalTargets([targetB, sticker])
        XCTAssertNil(view.snowDrifts.drift(for: idA))
        XCTAssertEqual(view.activeDriftLayerIDs, Set([idB]))
        XCTAssertEqual(try XCTUnwrap(view.snowDrifts.drift(for: idB)).totalSnow, initialSnowB, accuracy: 0.001)

        // Converting target B into a cutout sticker immediately prunes its ledge too.
        view.updateGlobalTargets([DecorationTarget(id: idB, frame: rectB, isCutoutSticker: true)])
        XCTAssertTrue(view.snowDrifts.drifts.isEmpty)
        XCTAssertTrue(view.activeDriftLayerIDs.isEmpty)
    }

    @MainActor
    func testLiveDragShedsFromMotionAccumulatedPerFrameNotPerMouseEvent() throws {
        let id = UUID()
        let rect = CGRect(x: 200, y: 200, width: 240, height: 160)
        let view = DesktopDecorationView(frame: CGRect(x: 0, y: 0, width: 1280, height: 800), screenOrigin: .zero)
        view.configure(kind: .snow, stringLightsMode: .warm, intensity: 0.8, reduceMotion: false,
                       globalTargets: [DecorationTarget(id: id, frame: rect)])
        view.renderStaticSnapshot()
        let seeded = try XCTUnwrap(view.snowDrifts.drift(for: id)).totalSnow
        view.step(dt: 1.0 / 60.0, elapsed: 1)

        // A high-rate mouse delivers many 3 pt steps inside one frame. Each moves the drift at
        // once, but none sheds on its own.
        var frame = rect
        for _ in 0..<8 {
            frame = frame.offsetBy(dx: 3, dy: 0)
            view.updateGlobalTargets([DecorationTarget(id: id, frame: frame)])
            XCTAssertEqual(try XCTUnwrap(view.snowDrifts.drift(for: id)).frame, frame)
        }
        XCTAssertEqual(view.activeSnowPuffCount, 0)

        // At the frame boundary the 24 pt moved in 1/60 s (1440 pt/s) is a brisk drag.
        view.step(dt: 1.0 / 60.0, elapsed: 1 + 1.0 / 60.0)
        XCTAssertGreaterThan(view.activeSnowPuffCount, 0)
        XCTAssertLessThan(try XCTUnwrap(view.snowDrifts.drift(for: id)).totalSnow, seeded)
    }

    @MainActor
    func testWindowReportsEveryLivePhotoFrameChangeForDecorations() {
        let window = DesktopPhotoWindow()
        var reports = 0
        window.onPhotoFrameChanged = { reports += 1 }
        // Collage management owns the committed-refit callback; the live hook is separate.
        window.onVisualGeometryChanged = {}

        window.setPhotoFrame(NSRect(x: 100, y: 100, width: 300, height: 200))
        XCTAssertEqual(reports, 1)
        window.setPhotoOrigin(NSPoint(x: 140, y: 90))
        XCTAssertEqual(reports, 2)
        window.setPhotoOrigin(NSPoint(x: 140, y: 90))
        XCTAssertEqual(reports, 2, "An unchanged origin is not a move")
        window.setPhotoOriginFollowingParent(NSPoint(x: 160, y: 90))
        XCTAssertEqual(reports, 3)
        XCTAssertEqual(window.photoFrame.origin, NSPoint(x: 160, y: 90))
    }

    @MainActor
    func testTiltedDecorationsPivotAroundTheirOwnPhoto() {
        // Core Animation applies `sublayerTransform` about the middle of the scene. The photo's
        // center must stay put and its top corner must turn around it, wherever the photo is.
        let scene = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let pivot = CGPoint(x: 250, y: 700), corner = CGPoint(x: 350, y: 780)
        let t = CATransform3DGetAffineTransform(
            DesktopDecorationView.tiltTransform(degrees: 10, around: pivot, in: scene))
        func shown(_ p: CGPoint) -> CGPoint {
            let q = CGPoint(x: p.x - scene.midX, y: p.y - scene.midY).applying(t)
            return CGPoint(x: q.x + scene.midX, y: q.y + scene.midY)
        }
        XCTAssertEqual(shown(pivot).x, pivot.x, accuracy: 0.001)
        XCTAssertEqual(shown(pivot).y, pivot.y, accuracy: 0.001)
        let turned = CGPoint(x: 100, y: 80).applying(CGAffineTransform(rotationAngle: 10 * .pi / 180))
        XCTAssertEqual(shown(corner).x, pivot.x + turned.x, accuracy: 0.001)
        XCTAssertEqual(shown(corner).y, pivot.y + turned.y, accuracy: 0.001)
    }

    func testAnchoredDecorationsTranslateWithTheirPhotoInsteadOfRebuilding() throws {
        let idA = UUID()
        let idB = UUID()
        let rectA = CGRect(x: 100, y: 200, width: 240, height: 160)
        let rectB = CGRect(x: 500, y: 200, width: 200, height: 150)
        for kind in [DesktopDecorationKind.stringLights, .diwaliDiyas, .halloweenCobwebs, .christmasBaubles, .ramadanLanterns] {
            let view = DesktopDecorationView(frame: CGRect(x: 0, y: 0, width: 1280, height: 800), screenOrigin: .zero)
            view.configure(kind: kind, stringLightsMode: .twinkle, intensity: 0.8, reduceMotion: false,
                           globalTargets: [DecorationTarget(id: idA, frame: rectA), DecorationTarget(id: idB, frame: rectB)])
            let scene = try XCTUnwrap(view.layer?.sublayers?.first { ($0.sublayers?.count ?? 0) > 0 })
            let before = try XCTUnwrap(scene.sublayers)

            view.updateGlobalTargets([DecorationTarget(id: idA, frame: rectA.offsetBy(dx: 40, dy: -25)),
                                      DecorationTarget(id: idB, frame: rectB)])
            let after = try XCTUnwrap(scene.sublayers)
            XCTAssertEqual(after.count, before.count, "\(kind)")
            XCTAssertTrue(zip(before, after).allSatisfy { $0 === $1 }, "\(kind) rebuilt instead of translating")
            let moved = after.filter { $0.position != CGPoint(x: scene.bounds.midX, y: scene.bounds.midY) }
            XCTAssertFalse(moved.isEmpty, "\(kind)")
            XCTAssertTrue(moved.allSatisfy { $0.position == CGPoint(x: scene.bounds.midX + 40, y: scene.bounds.midY - 25) })

            // A resize changes the decoration's shape, so it is rebuilt.
            view.updateGlobalTargets([DecorationTarget(id: idA, frame: CGRect(x: 100, y: 200, width: 300, height: 200)),
                                      DecorationTarget(id: idB, frame: rectB)])
            XCTAssertFalse(scene.sublayers?.first === before.first, "\(kind)")
        }
    }

    @MainActor
    func testRestingConfettiFollowsItsPhotoWhileFallingConfettiStaysScreenWide() throws {
        let idA = UUID()
        let idB = UUID()
        let rectA = CGRect(x: 100, y: 200, width: 240, height: 160)
        let rectB = CGRect(x: 500, y: 200, width: 200, height: 150)
        let view = DesktopDecorationView(frame: CGRect(x: 0, y: 0, width: 1280, height: 800), screenOrigin: .zero)
        view.configure(kind: .newYearConfetti, stringLightsMode: .warm, intensity: 0.8, reduceMotion: false,
                       globalTargets: [DecorationTarget(id: idA, frame: rectA), DecorationTarget(id: idB, frame: rectB)])
        let scene = try XCTUnwrap(view.layer?.sublayers?.first { ($0.sublayers?.count ?? 0) > 0 })
        let before = try XCTUnwrap(scene.sublayers)
        XCTAssertEqual(before.count, 3, "One falling layer plus one resting group per photo")

        view.updateGlobalTargets([DecorationTarget(id: idA, frame: rectA.offsetBy(dx: 40, dy: -25)),
                                  DecorationTarget(id: idB, frame: rectB)])
        let after = try XCTUnwrap(scene.sublayers)
        XCTAssertTrue(zip(before, after).allSatisfy { $0 === $1 }, "Moving a photo must not restart the falling confetti")
        let center = CGPoint(x: scene.bounds.midX, y: scene.bounds.midY)
        XCTAssertEqual(after.filter { $0.position == CGPoint(x: center.x + 40, y: center.y - 25) }.count, 1)

        // Removing a photo rebuilds only the resting groups; the falling layer keeps running.
        view.updateGlobalTargets([DecorationTarget(id: idB, frame: rectB)])
        let remaining = try XCTUnwrap(scene.sublayers)
        XCTAssertEqual(remaining.count, 2)
        XCTAssertTrue(remaining.first === before.first)
    }

    @MainActor
    func testNewDecorationsAnimateOnlyOnTheRenderServerAndStayStillWithReduceMotion() {
        func animationCount(_ layer: CALayer?) -> Int {
            guard let layer else { return 0 }
            return (layer.animationKeys()?.count ?? 0) + (layer.sublayers ?? []).reduce(0) { $0 + animationCount($1) }
        }
        let targets = [DecorationTarget(id: UUID(), frame: CGRect(x: 120, y: 260, width: 320, height: 220))]
        for kind in [DesktopDecorationKind.fireflies, .newYearConfetti, .christmasBaubles, .ramadanLanterns] {
            let view = DesktopDecorationView(frame: CGRect(x: 0, y: 0, width: 1280, height: 800), screenOrigin: .zero)
            view.configure(kind: kind, stringLightsMode: .warm, intensity: 0.7, reduceMotion: false, globalTargets: targets)
            XCTAssertGreaterThan(animationCount(view.layer), 0, kind.rawValue)
            view.configure(kind: kind, stringLightsMode: .warm, intensity: 0.7, reduceMotion: true, globalTargets: targets)
            XCTAssertGreaterThan(view.sceneSublayerCount, 0, kind.rawValue)
            XCTAssertEqual(animationCount(view.layer), 0, "\(kind.rawValue) must be still with Reduce Motion")
        }
    }

    @MainActor
    func testMonsoonRainStreaksFallAcrossTheWholeDesktop() throws {
        let size = CGSize(width: 1280, height: 800)
        let view = DesktopDecorationView(frame: CGRect(origin: .zero, size: size), screenOrigin: .zero)
        view.configure(kind: .monsoonRain, stringLightsMode: .warm, intensity: 0.6, reduceMotion: false, globalTargets: [])

        func falls(in layer: CALayer?) -> [CABasicAnimation] {
            guard let layer else { return [] }
            let own = (layer.animation(forKey: "monsoonFall") as? CABasicAnimation).map { [$0] } ?? []
            return own + (layer.sublayers ?? []).flatMap { falls(in: $0) }
        }
        let animations = falls(in: view.layer)
        XCTAssertGreaterThanOrEqual(animations.count, 40, "Monsoon rain must draw streaks on the desktop, not only on photos")
        for fall in animations {
            let from = try XCTUnwrap((fall.fromValue as? NSValue)?.pointValue)
            let to = try XCTUnwrap((fall.toValue as? NSValue)?.pointValue)
            // Unflipped layer space: streaks start above the top edge and finish below the bottom.
            XCTAssertGreaterThan(from.y, size.height)
            XCTAssertLessThan(to.y, 0)
            XCTAssertLessThan(to.x, from.x, "Streaks drift left with the sprite's lean")
            XCTAssertEqual(fall.repeatCount, .infinity)
        }
        XCTAssertFalse(view.layer?.sublayers?.contains { $0 is CAEmitterLayer } ?? false)
    }

    @MainActor
    func testSweptCursorBrushOffClearsFastSwipeSegmentsAndSpawnsVelocityPuffs() throws {
        let targetID = UUID()
        let frame = CGRect(x: 100, y: 200, width: 240, height: 150)
        let view = DesktopDecorationView(frame: CGRect(x: 0, y: 0, width: 800, height: 600), screenOrigin: .zero)
        view.configure(
            kind: .snow,
            stringLightsMode: .warm,
            intensity: 0.85,
            reduceMotion: false,
            globalTargets: [DecorationTarget(id: targetID, frame: frame)]
        )
        view.renderStaticSnapshot()
        let beforeTotal = view.snowDrifts.totalSnow
        XCTAssertGreaterThan(beforeTotal, 100)
        XCTAssertEqual(view.activeSnowPuffCount, 0)

        // A single fast swipe spanning 220pt across the top edge must sweep EVERY intermediate bin
        // (including the center at x=220, far outside a point radius at x=330) and spawn puff layers.
        view.brushOff(
            from: CGPoint(x: 110, y: 352),
            to: CGPoint(x: 330, y: 352),
            velocity: CGVector(dx: 920, dy: 240)
        )
        let drift = try XCTUnwrap(view.snowDrifts.drift(for: targetID))
        XCTAssertEqual(drift.depth(atX: 160), 0.0, accuracy: 0.001)
        XCTAssertEqual(drift.depth(atX: 220), 0.0, accuracy: 0.001)
        XCTAssertEqual(drift.depth(atX: 280), 0.0, accuracy: 0.001)
        XCTAssertLessThan(view.snowDrifts.totalSnow, beforeTotal * 0.15)
        XCTAssertGreaterThan(view.activeSnowPuffCount, 0)
    }

    // MARK: - DesktopDecorationsController Lifecycle, GPU DisplayLink & Runtime Policy

    @MainActor
    func testDecorationsControllerPersistsPreferencesAndRespectsProPresenceAndRuntimePolicy() {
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
        XCTAssertFalse(controller.requiresDisplayLink)
        XCTAssertFalse(controller.requiresDisplayLink)
        XCTAssertFalse(controller.hasActiveOverlays || controller.isAnimating || controller.isDisplayLinkRunning || controller.hasMouseMonitor)

        // Render-server GPU decorations require ZERO displayLink across all modes.
        controller.setActiveDecoration(.stringLights)
        for mode in StringLightsMode.allCases {
            controller.stringLightsMode = mode
            XCTAssertFalse(controller.requiresDisplayLink, mode.rawValue)
            XCTAssertEqual(controller.usesRenderServerAnimation, mode == .twinkle || mode == .chase, mode.rawValue)
        }
        for renderServerKind in [DesktopDecorationKind.diwaliDiyas, .holiColourDust, .halloweenCobwebs,
                                   .fireflies, .newYearConfetti, .christmasBaubles, .ramadanLanterns] {
            controller.setActiveDecoration(renderServerKind)
            XCTAssertFalse(controller.requiresDisplayLink, renderServerKind.rawValue)
            XCTAssertTrue(controller.usesRenderServerAnimation, renderServerKind.rawValue)
        }
        // Physics / interactive decorations use VSync displayLink.
        for physicsKind in [DesktopDecorationKind.snow, .springPetals, .autumnLeaves, .monsoonRain] {
            controller.setActiveDecoration(physicsKind)
            XCTAssertTrue(controller.requiresDisplayLink, physicsKind.rawValue)
            XCTAssertEqual(controller.targetPreferredFrameRateRange, DesktopDecorationsController.standardFrameRateRange)
        }

        controller.setActiveDecoration(.stringLights)
        controller.stringLightsMode = .chase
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

        // Presence hiding suppresses overlays; Reduce Motion, sleep, and .critical thermal pause motion.
        controller.setActiveDecoration(.snow)
        controller.setPresenceHidden(true)
        XCTAssertTrue(controller.shouldHideOverlays && controller.shouldPauseMotion)
        controller.setPresenceHidden(false)
        XCTAssertFalse(controller.shouldHideOverlays)

        reduceMotion = true
        XCTAssertFalse(controller.shouldHideOverlays)
        XCTAssertTrue(controller.shouldPauseMotion)
        XCTAssertTrue(controller.isReduceMotionEnabled)
        reduceMotion = false

        // Low Power Mode, <=20% battery, and .serious thermal step down to 20–30 FPS instead of freezing!
        env.isLowPowerModeEnabled = true
        XCTAssertTrue(controller.prefersLowPowerMotion)
        XCTAssertFalse(controller.shouldPauseMotion)
        XCTAssertEqual(controller.targetPreferredFrameRateRange, DesktopDecorationsController.lowPowerFrameRateRange)
        env = RuntimeActivityEnvironment()

        env.isRunningOnLowBattery = true
        XCTAssertTrue(controller.prefersLowPowerMotion)
        XCTAssertFalse(controller.shouldPauseMotion)
        XCTAssertEqual(controller.targetPreferredFrameRateRange, DesktopDecorationsController.lowPowerFrameRateRange)
        env = RuntimeActivityEnvironment()

        env.thermalState = .serious
        XCTAssertTrue(controller.prefersLowPowerMotion)
        XCTAssertFalse(controller.shouldPauseMotion)
        XCTAssertEqual(controller.targetPreferredFrameRateRange, DesktopDecorationsController.lowPowerFrameRateRange)

        env.thermalState = .critical
        XCTAssertTrue(controller.shouldPauseMotion)
        XCTAssertNil(controller.targetPreferredFrameRateRange)
        env = RuntimeActivityEnvironment()

        env.isSleeping = true
        XCTAssertTrue(controller.shouldPauseMotion)
        env = RuntimeActivityEnvironment()

        // Pro expiration immediately hides overlays and keeps runtime idle.
        hasPro = false
        controller.reconcileProAccess()
        XCTAssertTrue(controller.shouldHideOverlays)
        XCTAssertFalse(controller.hasActiveOverlays || controller.isAnimating || controller.isDisplayLinkRunning || controller.hasMouseMonitor)
    }

    @MainActor
    func testSnowUsesSharedPointerMonitorAndDisplayLinkWhileRenderServerEffectsUseZeroDisplayLink() {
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

        // Snow installs one shared pointer observer + VSync displayLink (60 FPS) + overlay panels.
        controller.setActiveDecoration(.snow)
        XCTAssertTrue(controller.hasActiveOverlays && controller.isDisplayLinkRunning && controller.isAnimating && controller.hasMouseMonitor)
        XCTAssertEqual(controller.activePreferredFrameRateRange, DesktopDecorationsController.standardFrameRateRange)
        XCTAssertEqual(DesktopPointerMonitor.shared.observerCount, baseline + 1)

        // Reduce Motion keeps static panels while stopping displayLink and removing pointer tap.
        reduceMotion = true
        controller.reconcileProAccess()
        XCTAssertTrue(controller.hasActiveOverlays)
        XCTAssertFalse(controller.isDisplayLinkRunning || controller.isAnimating || controller.hasMouseMonitor)
        XCTAssertEqual(DesktopPointerMonitor.shared.observerCount, baseline)

        // Render-server effects (String Lights, Diwali Diyas, Holi Dust, Cobwebs) run with ZERO
        // displayLink and ZERO pointer observers.
        reduceMotion = false
        controller.setActiveDecoration(.stringLights)
        controller.stringLightsMode = .warm
        XCTAssertTrue(controller.hasActiveOverlays)
        XCTAssertFalse(controller.isDisplayLinkRunning || controller.isAnimating || controller.hasMouseMonitor)

        controller.stringLightsMode = .twinkle
        XCTAssertFalse(controller.isDisplayLinkRunning)
        XCTAssertTrue(controller.isAnimating)
        XCTAssertFalse(controller.hasMouseMonitor)
        XCTAssertEqual(DesktopPointerMonitor.shared.observerCount, baseline)

        controller.stringLightsMode = .chase
        XCTAssertFalse(controller.isDisplayLinkRunning)
        XCTAssertTrue(controller.isAnimating)

        for renderServerKind in [DesktopDecorationKind.diwaliDiyas, .holiColourDust, .halloweenCobwebs,
                                   .fireflies, .newYearConfetti, .christmasBaubles, .ramadanLanterns] {
            controller.setActiveDecoration(renderServerKind)
            XCTAssertTrue(controller.hasActiveOverlays, renderServerKind.rawValue)
            XCTAssertFalse(controller.isDisplayLinkRunning, "\(renderServerKind.rawValue) should run on render server without displayLink")
            XCTAssertTrue(controller.isAnimating, renderServerKind.rawValue)
            XCTAssertFalse(controller.hasMouseMonitor, renderServerKind.rawValue)
        }

        // Presence hide, Pro expiration, and Off tear down all panels, displayLinks, and observers.
        controller.setActiveDecoration(.snow)
        XCTAssertTrue(controller.isDisplayLinkRunning && controller.hasMouseMonitor)
        controller.setPresenceHidden(true)
        XCTAssertFalse(controller.hasActiveOverlays || controller.isDisplayLinkRunning || controller.isAnimating)
        XCTAssertEqual(DesktopPointerMonitor.shared.observerCount, baseline)

        controller.setPresenceHidden(false)
        hasPro = false
        controller.reconcileProAccess()
        XCTAssertFalse(controller.hasActiveOverlays || controller.isDisplayLinkRunning)
        XCTAssertEqual(DesktopPointerMonitor.shared.observerCount, baseline)

        hasPro = true
        controller.reconcileProAccess()
        controller.setActiveDecoration(.none)
        XCTAssertFalse(controller.hasActiveOverlays || controller.isDisplayLinkRunning || controller.isAnimating)
        XCTAssertEqual(DesktopPointerMonitor.shared.observerCount, baseline)
    }

    @MainActor
    func testLowPowerFrameRateStepDownFullOcclusionPauseAndOccludedTargetSync() {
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

        let targetID = UUID()
        let screenFrame = NSScreen.screens[0].frame
        let initialTarget = DecorationTarget(
            id: targetID,
            frame: CGRect(x: screenFrame.minX + 120, y: screenFrame.minY + 140, width: 220, height: 150)
        )
        controller.updateDecorationTargets([initialTarget])
        controller.setActiveDecoration(.snow)

        XCTAssertTrue(controller.hasActiveOverlays)
        let overlayWindows: [NSWindow] = controller.activeOverlayPanels
        XCTAssertTrue(overlayWindows.allSatisfy { $0 is DesktopDecorationsPanel && $0 is DesktopDecorationsOverlayWindow })
        XCTAssertTrue(controller.isDisplayLinkRunning && controller.hasMouseMonitor)
        XCTAssertEqual(controller.activePreferredFrameRateRange, DesktopDecorationsController.standardFrameRateRange)
        XCTAssertEqual(DesktopPointerMonitor.shared.observerCount, baseline + 1)

        func assertPaused(_ label: String, expectOverlaysKept: Bool = true) {
            XCTAssertTrue(controller.shouldPauseMotion, label)
            XCTAssertFalse(controller.isDisplayLinkRunning, "\(label): displayLink must stop")
            XCTAssertFalse(controller.isAnimating, "\(label): motion must stop")
            XCTAssertFalse(controller.hasMouseMonitor, "\(label): pointer monitor must unsubscribe")
            XCTAssertEqual(DesktopPointerMonitor.shared.observerCount, baseline, "\(label): shared observer count")
            XCTAssertEqual(controller.hasActiveOverlays, expectOverlaysKept, label)
        }

        func assertRunning(_ label: String, expectedRange: CAFrameRateRange) {
            XCTAssertFalse(controller.shouldPauseMotion, label)
            XCTAssertTrue(controller.hasActiveOverlays, label)
            XCTAssertTrue(controller.isDisplayLinkRunning && controller.isAnimating, "\(label): displayLink must run")
            XCTAssertEqual(controller.activePreferredFrameRateRange, expectedRange, label)
            XCTAssertTrue(controller.hasMouseMonitor, "\(label): pointer monitor must be active")
            XCTAssertEqual(DesktopPointerMonitor.shared.observerCount, baseline + 1, label)
        }

        // 1. Low Power Mode, low battery, and .serious thermal step smoothly to 20–30 FPS (NOT frozen).
        env.isLowPowerModeEnabled = true
        controller.reconcileRuntimeActivity()
        assertRunning("Low Power Mode", expectedRange: DesktopDecorationsController.lowPowerFrameRateRange)

        env = RuntimeActivityEnvironment(isRunningOnLowBattery: true)
        controller.reconcileRuntimeActivity()
        assertRunning("Low Battery", expectedRange: DesktopDecorationsController.lowPowerFrameRateRange)

        env = RuntimeActivityEnvironment(thermalState: .serious)
        controller.reconcileRuntimeActivity()
        assertRunning("Thermal .serious", expectedRange: DesktopDecorationsController.lowPowerFrameRateRange)

        env = RuntimeActivityEnvironment(thermalState: .fair)
        controller.reconcileRuntimeActivity()
        assertRunning("Thermal .fair", expectedRange: DesktopDecorationsController.standardFrameRateRange)

        // 2. .critical thermal, sleeping, and Reduce Motion pause completely.
        env = RuntimeActivityEnvironment(thermalState: .critical)
        controller.reconcileRuntimeActivity()
        assertPaused("Thermal .critical")

        env = RuntimeActivityEnvironment(isSleeping: true)
        controller.reconcileRuntimeActivity()
        assertPaused("Sleeping")

        env = RuntimeActivityEnvironment(shouldReduceMotion: true)
        controller.reconcileRuntimeActivity()
        assertPaused("Reduce Motion")

        env = RuntimeActivityEnvironment()
        controller.reconcileRuntimeActivity()
        assertRunning("Nominal resumed", expectedRange: DesktopDecorationsController.standardFrameRateRange)

        // 4. Full display occlusion pauses motion, AND `updateDecorationTargets` is NEVER dropped while occluded!
        let primaryView = controller.activeOverlayPanels[0].decorationView
        primaryView.renderStaticSnapshot()
        XCTAssertTrue(primaryView.activeDriftLayerIDs.contains(targetID))

        panelsOccluded = true
        for panel in controller.activeOverlayPanels {
            NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: panel)
        }
        assertPaused("All panels occluded")
        XCTAssertTrue(primaryView.areLayerAnimationsPaused)

        // Removing the photo while occluded MUST immediately prune its drift (zero ghost drifts on wake).
        controller.updateDecorationTargets([])
        XCTAssertTrue(primaryView.snowDrifts.drifts.isEmpty)
        XCTAssertTrue(primaryView.activeDriftLayerIDs.isEmpty)

        panelsOccluded = false
        for panel in controller.activeOverlayPanels {
            NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: panel)
        }
        assertRunning("Panels visible again", expectedRange: DesktopDecorationsController.standardFrameRateRange)
        XCTAssertFalse(primaryView.areLayerAnimationsPaused)
        XCTAssertTrue(primaryView.activeDriftLayerIDs.isEmpty)

        // 5. Presence suppression tears down panels completely.
        env.isPresenceSuppressed = true
        controller.reconcileRuntimeActivity()
        assertPaused("Presence suppressed", expectOverlaysKept: false)
    }

    @MainActor
    func testApplyScreenCaptureExclusionUpdatesExistingAndNewlyCreatedPanels() {
        guard !NSScreen.screens.isEmpty else { return }
        let env = RuntimeActivityEnvironment()
        let controller = DesktopDecorationsController(
            defaults: defaults, managesWindows: true,
            hasProAccessProvider: { true },
            runtimeEnvironmentProvider: { env },
            panelOcclusionProvider: { _ in false }
        )
        defer { controller.teardown() }

        controller.setActiveDecoration(.snow)
        XCTAssertFalse(controller.activeOverlayPanels.isEmpty)
        for panel in controller.activeOverlayPanels {
            XCTAssertEqual(panel.sharingType, .readOnly)
        }

        controller.applyScreenCaptureExclusion(true)
        XCTAssertTrue(controller.isExcludedFromScreenCapture)
        for panel in controller.activeOverlayPanels {
            XCTAssertEqual(panel.sharingType, .none)
        }

        controller.applyScreenCaptureExclusion(false)
        XCTAssertFalse(controller.isExcludedFromScreenCapture)
        for panel in controller.activeOverlayPanels {
            XCTAssertEqual(panel.sharingType, .readOnly)
        }

        // Exclusion enabled while overlays are off must apply immediately when overlays are later created.
        controller.setActiveDecoration(.none)
        XCTAssertTrue(controller.activeOverlayPanels.isEmpty)
        controller.applyScreenCaptureExclusion(true)
        controller.setActiveDecoration(.stringLights)
        XCTAssertFalse(controller.activeOverlayPanels.isEmpty)
        for panel in controller.activeOverlayPanels {
            XCTAssertEqual(panel.sharingType, .none)
        }
    }

    @MainActor
    func testAllEightDecorationsUsePureLayerHostedGPUPipelineAndPauseResumeCleanly() {
        let size = CGSize(width: 1440, height: 900)
        let safeVisible = CGRect(x: 0, y: 64, width: 1440, height: 798)
        let idA = UUID()
        let idB = UUID()
        let stickerID = UUID()
        let targets = [
            DecorationTarget(id: idA, frame: CGRect(x: 120, y: 240, width: 240, height: 170), cornerRadius: 14, tiltDegrees: 3),
            DecorationTarget(id: idB, frame: CGRect(x: 520, y: 260, width: 220, height: 160), cornerRadius: 10, tiltDegrees: -2),
            DecorationTarget(id: stickerID, frame: CGRect(x: 900, y: 260, width: 180, height: 180), isCutoutSticker: true),
        ]
        let view = DesktopDecorationView(
            frame: CGRect(origin: .zero, size: size),
            screenOrigin: .zero,
            visibleFrame: safeVisible
        )

        // Pure layer-hosted Core Animation view: zero full-screen software backing store, zero async draw.
        XCTAssertNotNil(view.layer)
        XCTAssertNil(view.layer?.contents)
        XCTAssertFalse(view.layer?.drawsAsynchronously ?? true)
        XCTAssertEqual(view.localVisibleFrame, safeVisible)

        for kind in DesktopDecorationKind.allCases where kind != .none {
            let modes: [StringLightsMode] = kind == .stringLights ? StringLightsMode.allCases : [.warm]
            for mode in modes {
                for reduceMotion in [false, true] {
                    view.configure(
                        kind: kind,
                        stringLightsMode: mode,
                        intensity: 0.75,
                        reduceMotion: reduceMotion,
                        globalTargets: targets
                    )
                    XCTAssertGreaterThan(view.sceneSublayerCount, 0, "\(kind.rawValue)-\(mode.rawValue)-rm:\(reduceMotion)")
                    view.step(dt: 1.0 / 60.0, elapsed: 2.0)

                    view.setRenderServerAnimationsPaused(true)
                    XCTAssertTrue(view.areLayerAnimationsPaused)
                    view.setRenderServerAnimationsPaused(false)
                    XCTAssertFalse(view.areLayerAnimationsPaused)
                }
            }
        }

        // Monsoon Rain per-UUID glass droplet containers exclude cutout stickers and preserve unaffected photos on move.
        view.configure(kind: .monsoonRain, stringLightsMode: .warm, intensity: 0.75, reduceMotion: false, globalTargets: targets)
        XCTAssertEqual(view.activeDropletContainerIDs, Set([idA, idB]))
        let movedTargets = [
            DecorationTarget(id: idA, frame: CGRect(x: 200, y: 300, width: 240, height: 170), cornerRadius: 14, tiltDegrees: 3),
            targets[1],
            targets[2],
        ]
        view.updateGlobalTargets(movedTargets)
        XCTAssertEqual(view.activeDropletContainerIDs, Set([idA, idB]))
        view.updateGlobalTargets([targets[1]])
        XCTAssertEqual(view.activeDropletContainerIDs, Set([idB]))

        // Fallback layout when no widgets exist stays cleanly active inside `visibleFrame`.
        for fallbackKind in [DesktopDecorationKind.stringLights, .diwaliDiyas, .halloweenCobwebs, .christmasBaubles, .ramadanLanterns] {
            view.configure(kind: fallbackKind, stringLightsMode: .twinkle, intensity: 0.7, reduceMotion: false, globalTargets: [])
            XCTAssertGreaterThan(view.sceneSublayerCount, 0, "\(fallbackKind.rawValue) fallback")
        }
    }
}
