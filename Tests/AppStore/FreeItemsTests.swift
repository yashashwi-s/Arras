import XCTest
@testable import Arras

/// Free-this-season items, the remote list that changes them without an update, and the
/// App Store double-click flip default.
@MainActor
final class FreeItemsTests: XCTestCase {
    private var suiteName: String!
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        suiteName = "com.yashashwi.arras.freeItemsTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        suiteName = nil
        super.tearDown()
    }

    private func utc(_ year: Int, _ month: Int, _ day: Int) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar.date(from: DateComponents(year: year, month: month, day: day))!
    }

    private func makeStore(now: Date) -> ArrasProStore {
        ArrasProStore(defaults: defaults, now: { now }, openURL: { _ in true }, localBuildUnlock: false)
    }

    private func config(_ json: String) -> FreeItemsConfig? {
        FreeItemsConfig.decode(Data(json.utf8))
    }

    // MARK: - Identifiers & Config

    func testEveryItemIdentifierRoundTripsAndOffOptionsAreNeverListed() {
        var items: [ProItem] = ArrasProFeature.allCases.map { .feature($0) }
        items += DesktopDecorationKind.allCases.filter { $0 != .none }.map { .decoration($0) }
        items += FrameMaterialStyle.allCases.filter { $0 != .none }.map { .frameMaterial($0) }
        items += HangingHardwareKind.allCases.filter { $0 != .none }.map { .hangingHardware($0) }
        items += FilmStockKind.allCases.map { .filmStock($0) }
        items += GooglyEyeStyle.allCases.filter { $0 != .classic }.map { .googlyStyle($0) }
        items += SubjectEffectMode.allCases.filter { $0 != .none }.map { .subjectEffect($0) }
        for item in items {
            XCTAssertEqual(ProItem(identifier: item.identifier), item, item.identifier)
        }
        XCTAssertNil(ProItem(identifier: "decoration.none"))
        XCTAssertNil(ProItem(identifier: "decoration.fireworks"))
        XCTAssertNil(ProItem(identifier: "nonsense"))
    }

    func testBundledDefaultMatchesTheRepositoryFile() throws {
        let repoRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        guard let data = try? Data(contentsOf: repoRoot.appendingPathComponent("free-items.json")) else {
            throw XCTSkip("The sandboxed test host cannot read the checkout.")
        }
        XCTAssertEqual(FreeItemsConfig.decode(data), .seasonDefault)
    }

    func testDateWindowsAreHalfOpenAndReportTheNextBoundary() throws {
        let list = try XCTUnwrap(config("""
        {"version":1,"free":[
          {"item":"decoration.snow","from":"2026-12-01T00:00:00Z","until":"2027-01-08T00:00:00Z"},
          {"item":"frameMaterial.walnut"},
          {"item":"decoration.fireworks"}
        ]}
        """))
        XCTAssertFalse(list.includes(.decoration(.snow), at: utc(2026, 11, 30)))
        XCTAssertTrue(list.includes(.decoration(.snow), at: utc(2026, 12, 1)))
        XCTAssertTrue(list.includes(.decoration(.snow), at: utc(2027, 1, 7)))
        XCTAssertFalse(list.includes(.decoration(.snow), at: utc(2027, 1, 8)))
        XCTAssertTrue(list.includes(.frameMaterial(.walnut), at: utc(2030, 1, 1)))
        XCTAssertFalse(list.includes(.frameMaterial(.brass), at: utc(2027, 1, 1)))

        XCTAssertEqual(list.nextBoundary(after: utc(2026, 11, 1)), utc(2026, 12, 1))
        XCTAssertEqual(list.nextBoundary(after: utc(2026, 12, 2)), utc(2027, 1, 8))
        XCTAssertNil(list.nextBoundary(after: utc(2027, 2, 1)))

        XCTAssertEqual(list.freeUntil(.decoration(.snow), at: utc(2026, 12, 20)), .some(utc(2027, 1, 8)))
        XCTAssertEqual(list.freeUntil(.frameMaterial(.walnut), at: utc(2026, 12, 20)), .some(nil))
        XCTAssertNil(list.freeUntil(.decoration(.springPetals), at: utc(2026, 12, 20)))
        // The unknown future decoration is ignored rather than rejecting the list.
        XCTAssertEqual(list.activeItems(at: utc(2026, 12, 20)), [.decoration(.snow), .frameMaterial(.walnut)])
    }

    func testAWholeFeatureEntryFreesEveryItemInIt() throws {
        let list = try XCTUnwrap(config(#"{"version":1,"free":[{"item":"feature.filmLab"}]}"#))
        for stock in FilmStockKind.allCases {
            XCTAssertTrue(list.includes(.filmStock(stock), at: Date()))
        }
        XCTAssertFalse(list.includes(.decoration(.snow), at: Date()))
    }

    func testMalformedOrFutureVersionListsAreRejected() {
        XCTAssertNil(config(#"{"version":2,"free":[]}"#))
        XCTAssertNil(config(#"{"free":[]}"#))
        XCTAssertNil(config("not json"))
        let tooMany = (0...FreeItemsConfig.maximumEntries).map { _ in #"{"item":"decoration.snow"}"# }.joined(separator: ",")
        XCTAssertNil(config(#"{"version":1,"free":[\#(tooMany)]}"#))
    }

    // MARK: - Store Access

    func testFreeItemsAreUsableWithoutProAndExpireOnTime() {
        let inSeason = makeStore(now: utc(2026, 12, 20))
        XCTAssertFalse(inSeason.hasProAccess)
        XCTAssertTrue(inSeason.hasAccess(to: .decoration(.snow)))
        XCTAssertTrue(inSeason.hasAccess(to: .frameMaterial(.galleryWhite)))
        XCTAssertTrue(inSeason.hasAccess(to: .filmStock(.classicInstant)))
        XCTAssertTrue(inSeason.hasAccess(to: .hangingHardware(.washiTape)))
        XCTAssertFalse(inSeason.hasAccess(to: .decoration(.stringLights)))
        XCTAssertFalse(inSeason.hasAccess(to: .frameMaterial(.brass)))
        XCTAssertFalse(inSeason.hasAccess(to: .subjectEffect(.cutoutSticker)))
        XCTAssertNotNil(inSeason.freeBadgeText(for: .decoration(.snow)))
        XCTAssertEqual(inSeason.freeBadgeText(for: .frameMaterial(.walnut)), "Free")
        XCTAssertNil(inSeason.freeBadgeText(for: .frameMaterial(.brass)))

        let afterSeason = makeStore(now: utc(2027, 1, 8))
        XCTAssertFalse(afterSeason.hasAccess(to: .decoration(.snow)))
        XCTAssertTrue(afterSeason.hasAccess(to: .frameMaterial(.walnut)))
    }

    func testProOwnersSeeNoFreeBadgesAndAccessEverything() {
        let store = ArrasProStore(defaults: defaults, now: { self.utc(2026, 12, 20) }, openURL: { _ in true }, localBuildUnlock: true)
        XCTAssertTrue(store.hasAccess(to: .decoration(.monsoonRain)))
        XCTAssertNil(store.freeBadgeText(for: .decoration(.snow)))
    }

    func testARemoteListReplacesTheFreeSetPersistsAndBumpsTheRevision() throws {
        let store = makeStore(now: utc(2026, 12, 20))
        let revision = store.entitlementRevision
        let remote = try XCTUnwrap(config(#"{"version":1,"free":[{"item":"decoration.springPetals"}]}"#))
        store.applyFreeItems(remote)

        XCTAssertGreaterThan(store.entitlementRevision, revision)
        XCTAssertTrue(store.hasAccess(to: .decoration(.springPetals)))
        XCTAssertFalse(store.hasAccess(to: .decoration(.snow)))

        let relaunched = makeStore(now: utc(2026, 12, 21))
        XCTAssertTrue(relaunched.hasAccess(to: .decoration(.springPetals)), "The last good list must survive offline launches")
    }

    func testRemoteLoadAcceptsOnlyBoundedSuccessfulResponses() async {
        let good = Data(#"{"version":1,"free":[{"item":"decoration.snow"}]}"#.utf8)
        let ok = await FreeItemsRemote.load { request in
            XCTAssertEqual(request.url, FreeItemsRemote.url)
            XCTAssertFalse(request.httpShouldHandleCookies)
            return (200, good)
        }
        XCTAssertEqual(ok?.free.map(\.item), ["decoration.snow"])

        let notFound = await FreeItemsRemote.load { _ in (404, good) }
        XCTAssertNil(notFound)
        let oversized = await FreeItemsRemote.load { _ in (200, Data(count: FreeItemsRemote.maximumResponseBytes + 1)) }
        XCTAssertNil(oversized)
        let failed = await FreeItemsRemote.load { _ in throw URLError(.notConnectedToInternet) }
        XCTAssertNil(failed)
    }

    func testStarterExamplesFollowTheExactItemsTheyApply() {
        let store = makeStore(now: utc(2026, 12, 20))
        XCTAssertFalse(StarterExample.instantFilmNote.requiresProPreview(access: store.hasAccess(to:)),
                       "The classic instant stock is free this season")
        XCTAssertTrue(StarterExample.hangingFrame.requiresProPreview(access: store.hasAccess(to:)),
                      "The pushpin is still Pro")
        XCTAssertTrue(StarterExample.stickerCutout.requiresProPreview(access: store.hasAccess(to:)))
        XCTAssertFalse(StarterExample.minimal.requiresProPreview(access: store.hasAccess(to:)))
    }

    // MARK: - Double-click Flip

    func testNewStillPhotosFlipOnDoubleClickAndFlipPersists() throws {
        XCTAssertEqual(WidgetClickAction.newWidgetDefault(isVideo: false), .flip)
        XCTAssertEqual(WidgetClickAction.newWidgetDefault(isVideo: true), .advance)
        XCTAssertEqual(WidgetClickAction(persistedValue: "flip"), .flip)
        XCTAssertEqual(WidgetClickAction.flip.displayName, "Flip Over")

        var item = PhotoItem(filename: "a.png")
        item.clickAction = .flip
        let decoded = try JSONDecoder().decode(PhotoItem.self, from: JSONEncoder().encode(item))
        XCTAssertEqual(decoded.clickAction, .flip)
    }

    // MARK: - Sticker Back Silhouette

    func testStickerSilhouetteKeepsTheBodyAndDropsTheSoftShadow() throws {
        let size = 40
        let ctx = try XCTUnwrap(CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 0.32))
        ctx.fill(CGRect(x: 0, y: 0, width: size, height: size))
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 10, y: 10, width: 20, height: 20))
        let sticker = try XCTUnwrap(ctx.makeImage())

        let mask = try XCTUnwrap(SubjectCutoutEngine.stickerSilhouetteMask(from: sticker))
        let bytes = try XCTUnwrap(mask.dataProvider?.data as Data?)
        func alpha(_ x: Int, _ y: Int) -> UInt8 { bytes[(size - 1 - y) * mask.bytesPerRow + x * 4 + 3] }
        XCTAssertEqual(alpha(20, 20), 255, "The sticker body is opaque")
        XCTAssertEqual(alpha(2, 2), 0, "The 32% drop shadow is not part of the die-cut shape")
    }
}
