import AppKit
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import Arras

// MARK: - Purchase Tiers

@MainActor
final class ReferenceTierTests: XCTestCase {
    private var suiteName: String!
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        suiteName = "com.yashashwi.arras.referenceTierTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        super.tearDown()
    }

    private func makeStore() -> ArrasProStore { ArrasProStore(defaults: defaults, localBuildUnlock: false) }

    func testTierAccessFromOwnedProducts() {
        XCTAssertEqual(ArrasTier.access(owned: []), .none)
        XCTAssertEqual(ArrasTier.access(owned: [ArrasTier.proProductID]), .init(pro: true, reference: false))
        XCTAssertEqual(ArrasTier.access(owned: [ArrasTier.proReferenceProductID]), .everything)
        XCTAssertEqual(ArrasTier.access(owned: [ArrasTier.proProductID, ArrasTier.referenceUpgradeProductID]), .everything)
        XCTAssertEqual(ArrasTier.access(owned: [ArrasTier.referenceUpgradeProductID]), .none,
                       "The upgrade adds to Pro and unlocks nothing alone")
        XCTAssertEqual(ArrasTier.access(owned: [], isEarlyBuyer: true), .everything, "Past supporters keep everything")
        XCTAssertEqual(ArrasTier.access(owned: [], isLocalBuild: true), .everything)
        XCTAssertEqual(ArrasTier.access(owned: ["com.yashashwi.arras.credits.10"]), .none)
    }

    func testOnlyReferencePricesRiseAfterTheLaunchOffer() {
        let before = ArrasTier.priceRiseDate.addingTimeInterval(-1)
        XCTAssertEqual(ArrasTier.fallbackProPrice, "$9.99")
        XCTAssertEqual(ArrasTier.fallbackReferencePrice(at: before), "$14.99")
        XCTAssertEqual(ArrasTier.fallbackReferencePrice(at: ArrasTier.priceRiseDate), "$19.99")
        XCTAssertEqual(ArrasTier.fallbackUpgradePrice(at: before), "$4.99")
        XCTAssertEqual(ArrasTier.fallbackUpgradePrice(at: ArrasTier.priceRiseDate), "$9.99")
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        XCTAssertEqual(utc.dateComponents([.year, .month, .day, .hour], from: ArrasTier.priceRiseDate),
                       DateComponents(year: 2027, month: 1, day: 5, hour: 0))
    }

    func testBuyingProThenTheUpgradeCostsNoLessThanBothTogether() throws {
        func usd(_ price: String) throws -> Decimal { try XCTUnwrap(Decimal(string: String(price.dropFirst()))) }
        for date in [ArrasTier.priceRiseDate.addingTimeInterval(-1), ArrasTier.priceRiseDate] {
            let separately = try usd(ArrasTier.fallbackProPrice) + usd(ArrasTier.fallbackUpgradePrice(at: date))
            // Two prices ending in .99 add up to one cent less than the next one.
            XCTAssertGreaterThanOrEqual(separately + Decimal(string: "0.01")!, try usd(ArrasTier.fallbackReferencePrice(at: date)))
        }
    }

    func testReferenceOfferIsUpgradeOnlyForProOwners() {
        XCTAssertEqual(ArrasTier.referenceOffer(for: .none, owned: []), ArrasTier.proReferenceProductID)
        XCTAssertEqual(ArrasTier.referenceOffer(for: .init(pro: true, reference: false), owned: [ArrasTier.proProductID]),
                       ArrasTier.referenceUpgradeProductID)
        XCTAssertEqual(ArrasTier.referenceOffer(for: .none, owned: [ArrasTier.referenceUpgradeProductID]),
                       ArrasTier.proProductID, "Someone holding only the upgrade needs Pro, not the full tier")
        // An early buyer already has Reference, so nothing is offered.
        XCTAssertNil(ArrasTier.referenceOffer(for: .everything, owned: []))
    }

    func testStoreRecordsReferencePurchaseAndPersistsIt() {
        let store = makeStore()
        XCTAssertFalse(store.hasProAccess)
        XCTAssertFalse(store.hasReferenceAccess)
        XCTAssertEqual(store.referenceOfferProductID, ArrasTier.proReferenceProductID)
        let revision = store.entitlementRevision

        store.recordVerifiedReferencePurchase()
        XCTAssertTrue(store.hasProAccess, "Pro with Reference includes Pro")
        XCTAssertTrue(store.hasReferenceAccess)
        XCTAssertTrue(store.cachedHasReferenceAccess)
        XCTAssertNil(store.referenceOfferProductID)
        XCTAssertGreaterThan(store.entitlementRevision, revision)

        let relaunched = makeStore()
        XCTAssertTrue(relaunched.hasReferenceAccess)
        XCTAssertTrue(relaunched.hasProAccess)
    }

    func testProOwnerIsOfferedTheUpgrade() {
        let store = makeStore()
        store.recordVerifiedProPurchase()
        XCTAssertTrue(store.hasProAccess)
        XCTAssertFalse(store.hasReferenceAccess)
        XCTAssertTrue(store.referenceOfferIsUpgrade)
        XCTAssertEqual(store.referenceOfferDisplayPrice, ArrasTier.fallbackUpgradePrice)
    }

    func testRefundedProKeepsProThroughReference() {
        let store = makeStore()
        store.recordVerifiedProPurchase()
        store.recordVerifiedReferencePurchase()
        store.recordVerifiedProPurchase(isActive: false)
        XCTAssertTrue(store.hasProAccess)
        store.recordVerifiedReferencePurchase(isActive: false)
        XCTAssertFalse(store.hasProAccess)
        XCTAssertFalse(store.hasReferenceAccess)
    }

    func testRefundedProTakesTheUpgradeWithIt() {
        let store = makeStore()
        store.recordVerifiedProPurchase()
        store.recordVerifiedUpgradePurchase()
        XCTAssertTrue(store.hasReferenceAccess)
        XCTAssertNil(store.referenceOfferProductID)
        XCTAssertTrue(makeStore().hasReferenceAccess, "Persists across launches")
        store.recordVerifiedProPurchase(isActive: false)
        XCTAssertFalse(store.hasProAccess)
        XCTAssertFalse(store.hasReferenceAccess)
        XCTAssertEqual(store.referenceOfferProductID, ArrasTier.proProductID)
        store.recordVerifiedProPurchase()
        XCTAssertTrue(store.hasReferenceAccess, "Buying Pro again brings the upgrade back")
    }

    func testPurchasesWaitForTheAppStorePrice() {
        let store = makeStore()
        XCTAssertFalse(store.canBuy(ArrasTier.proProductID))
        XCTAssertEqual(store.purchaseTitle("Unlock Pro", productID: ArrasTier.proProductID), "Unlock Pro",
                       "No dollar price is shown before the App Store has answered")
    }

    func testStoreKitConfigurationListsBothReferenceProducts() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/AppStore/ArrasStoreKit.storekit")
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let products = try XCTUnwrap(json["products"] as? [[String: Any]])
        let prices = Dictionary(uniqueKeysWithValues: products.compactMap { p -> (String, String)? in
            guard let id = p["productID"] as? String, let price = p["displayPrice"] as? String else { return nil }
            return (id, price)
        })
        XCTAssertEqual(prices[ArrasTier.proProductID], "9.99")
        XCTAssertEqual(prices[ArrasTier.proReferenceProductID], "14.99")
        XCTAssertEqual(prices[ArrasTier.referenceUpgradeProductID], "4.99")
        XCTAssertTrue(ArrasTier.allProductIDs.isSubset(of: Set(ArrasProStore.allProductIDs)))
    }

    // MARK: Arras Pro bought before Reference

    func testProBoughtBeforeReferenceLaunchIncludesReference() {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        XCTAssertEqual(utc.dateComponents([.year, .month, .day, .hour], from: ArrasTier.referenceIncludedBefore),
                       DateComponents(year: 2026, month: 12, day: 18, hour: 0))
        XCTAssertLessThan(ArrasTier.referenceIncludedBefore, ArrasTier.priceRiseDate)

        let cutoff = ArrasTier.referenceIncludedBefore
        XCTAssertTrue(ArrasTier.proIncludesReference(originalPurchaseDate: cutoff.addingTimeInterval(-1), isProduction: true))
        XCTAssertFalse(ArrasTier.proIncludesReference(originalPurchaseDate: cutoff, isProduction: true))
        XCTAssertFalse(ArrasTier.proIncludesReference(originalPurchaseDate: cutoff.addingTimeInterval(-1), isProduction: false),
                       "App Review can buy the upgrade on any date")

        let legacy = ArrasTier.access(owned: [ArrasTier.proProductID], proIncludesReference: true)
        XCTAssertEqual(legacy, .everything)
        XCTAssertNil(ArrasTier.referenceOffer(for: legacy, owned: [ArrasTier.proProductID]), "Nothing to upsell")
        // The flag means nothing without the Pro purchase itself (for example after a refund).
        XCTAssertEqual(ArrasTier.access(owned: [], proIncludesReference: true), .none)
    }

    func testPaidAppCutoffMatchesTheMacAndOnlyCountsProduction() {
        XCTAssertEqual(ArrasTier.paidAppCutoff, ArrasProStore.freeTransitionCutoffDate)
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        XCTAssertEqual(utc.dateComponents([.year, .month, .day, .hour], from: ArrasTier.paidAppCutoff),
                       DateComponents(year: 2026, month: 12, day: 18, hour: 0))
        let before = ArrasTier.paidAppCutoff.addingTimeInterval(-60)
        XCTAssertTrue(ArrasTier.isEarlyBuyer(originalPurchaseDate: before, isProduction: true))
        XCTAssertFalse(ArrasTier.isEarlyBuyer(originalPurchaseDate: before, isProduction: false))
        XCTAssertFalse(ArrasTier.isEarlyBuyer(originalPurchaseDate: ArrasTier.paidAppCutoff, isProduction: true))
    }

    func testStoreRecordsLegacyProAndDropsItOnRefund() {
        let store = makeStore()
        store.recordVerifiedProPurchase(includesReference: true)
        XCTAssertTrue(store.proIncludesReference)
        XCTAssertTrue(store.hasReferenceAccess)
        XCTAssertNil(store.referenceOfferProductID)
        XCTAssertTrue(makeStore().hasReferenceAccess, "Persists across launches")

        store.recordVerifiedProPurchase(isActive: false, includesReference: true)
        XCTAssertFalse(store.proIncludesReference, "A refunded purchase never carries Reference")
        XCTAssertFalse(store.hasProAccess)
        XCTAssertFalse(store.hasReferenceAccess)
    }

    func testProBoughtAfterLaunchIsOfferedTheUpgradeAtItsScheduledPrice() {
        let store = makeStore()
        store.recordVerifiedProPurchase(includesReference: false)
        XCTAssertFalse(store.hasReferenceAccess)
        XCTAssertTrue(store.referenceOfferIsUpgrade)
        XCTAssertEqual(store.referenceOfferDisplayPrice, ArrasTier.fallbackUpgradePrice(at: Date()))
    }
}

// MARK: - Early Buyer Bridge

private final class FakeMarkerStore: EarlyBuyerMarkerStore {
    var exists = false
    var failNext = false
    var saves = 0
    var lookups = 0

    func markerExists() async throws -> Bool {
        lookups += 1
        if failNext { failNext = false; throw URLError(.notConnectedToInternet) }
        return exists
    }

    func saveMarker() async throws {
        if failNext { failNext = false; throw URLError(.notConnectedToInternet) }
        saves += 1
        exists = true
    }
}

@MainActor
final class EarlyBuyerBridgeTests: XCTestCase {
    private var suiteName: String!
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        suiteName = "com.yashashwi.arras.earlyBuyerTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        super.tearDown()
    }

    func testMacPublishesOnceAndRetriesAfterFailure() async {
        let cloud = FakeMarkerStore()
        let bridge = EarlyBuyerBridge(store: cloud, defaults: defaults)
        cloud.failNext = true
        await bridge.publish()
        XCTAssertEqual(cloud.saves, 0)
        await bridge.publish()
        XCTAssertEqual(cloud.saves, 1)
        await EarlyBuyerBridge(store: cloud, defaults: defaults).publish()
        XCTAssertEqual(cloud.saves, 1, "A saved marker is not written again after relaunch")
    }

    func testPhoneFindsMarkerAndKeepsIt() async {
        let cloud = FakeMarkerStore()
        let mac = EarlyBuyerBridge(store: cloud, defaults: UserDefaults(suiteName: suiteName + ".mac")!)
        await mac.publish()
        let phone = EarlyBuyerBridge(store: cloud, defaults: defaults)
        let found = await phone.check()
        XCTAssertTrue(found)
        cloud.exists = false
        let foundAgain = await EarlyBuyerBridge(store: cloud, defaults: defaults).check()
        XCTAssertTrue(foundAgain, "Early-buyer status is permanent once found")
        XCTAssertEqual(cloud.lookups, 1)
        UserDefaults(suiteName: suiteName + ".mac")!.removePersistentDomain(forName: suiteName + ".mac")
    }

    func testPhoneWithoutMarkerLooksAgainDailyOrWhenForced() async {
        let cloud = FakeMarkerStore()
        var now = Date(timeIntervalSince1970: 1_797_000_000)
        let bridge = EarlyBuyerBridge(store: cloud, defaults: defaults, now: { now })
        var found = await bridge.check()
        XCTAssertFalse(found)
        found = await bridge.check()
        XCTAssertEqual(cloud.lookups, 1, "No second lookup within a day")
        found = await bridge.check(force: true)
        XCTAssertEqual(cloud.lookups, 2, "Restore Purchases always looks")
        now = now.addingTimeInterval(EarlyBuyerBridge.recheckInterval + 1)
        cloud.exists = true
        found = await bridge.check()
        XCTAssertTrue(found)
        XCTAssertTrue(bridge.hasFoundMarker)
    }

    func testOfflineLookupRetriesNextTime() async {
        let cloud = FakeMarkerStore()
        cloud.exists = true
        cloud.failNext = true
        let bridge = EarlyBuyerBridge(store: cloud, defaults: defaults)
        var found = await bridge.check()
        XCTAssertFalse(found)
        found = await bridge.check()
        XCTAssertTrue(found, "A failed lookup does not start the daily wait")
    }

    func testBuildsWithoutICloudDoNothing() async {
        let bridge = EarlyBuyerBridge(store: nil, defaults: defaults)
        XCTAssertFalse(bridge.isAvailable)
        await bridge.publish()
        let found = await bridge.check(force: true)
        XCTAssertFalse(found)
    }

    func testRestoreWritesADeletedMarkerAgain() async {
        let cloud = FakeMarkerStore()
        let bridge = EarlyBuyerBridge(store: cloud, defaults: defaults)
        await bridge.publish()
        cloud.exists = false
        await bridge.publish()
        XCTAssertFalse(cloud.exists)
        await bridge.publish(force: true)
        XCTAssertTrue(cloud.exists)
    }
}

// MARK: - Reference Boards

@MainActor
final class ReferenceBoardTests: XCTestCase {
    private func image(width: Int, height: Int, type: UTType, red: CGFloat = 0.8) throws -> Data {
        let space = CGColorSpaceCreateDeviceRGB()
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: red, green: 0.3, blue: 0.2, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(CGColor(red: 0.1, green: 0.5, blue: 0.9, alpha: 1))
        context.fillEllipse(in: CGRect(x: width / 4, y: height / 4, width: width / 2, height: height / 2))
        let cg = try XCTUnwrap(context.makeImage())
        let data = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, cg, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return data as Data
    }

    private func junk(_ count: Int) -> Data { Data((0..<count).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 7) }) }

    func testPureRefExtractsEmbeddedPNGAndJPEG() throws {
        let png = try image(width: 120, height: 80, type: .png)
        let jpeg = try image(width: 90, height: 140, type: .jpeg, red: 0.2)
        var file = Data("PureRef\0\u{2}".utf8)
        file += junk(301) + png + junk(97) + jpeg + junk(55)
        file += png.prefix(png.count / 2) // a truncated copy must be ignored
        let found = PureRefImport.images(in: file)
        XCTAssertEqual(found.count, 2)
        XCTAssertEqual(found.first, png)
        XCTAssertEqual(found.last, jpeg)
    }

    func testPureRefSkipsDuplicatesAndIcons() throws {
        let png = try image(width: 64, height: 64, type: .png)
        let icon = try image(width: 16, height: 16, type: .png)
        let found = PureRefImport.images(in: junk(40) + png + junk(12) + png + icon + junk(9))
        XCTAssertEqual(found, [png])
        let jpeg = try image(width: 64, height: 64, type: .jpeg)
        XCTAssertEqual(PureRefImport.images(in: junk(40) + jpeg), [jpeg], "A picture may be the last thing in the file")
        XCTAssertTrue(PureRefImport.images(in: junk(5000)).isEmpty)
    }

    func testBoardLibraryDecodesMinimalFileAndPrunes() throws {
        let keep = UUID(), gone = UUID(), boardID = UUID()
        let json = """
        {"boards":[{"id":"\(boardID)","itemIDs":["\(keep)","\(gone)"]},{"id":"\(UUID())","itemIDs":["\(gone)"]}],
         "shownBoardID":"\(boardID)"}
        """
        var library = try JSONDecoder().decode(ReferenceBoardLibrary.self, from: Data(json.utf8))
        XCTAssertEqual(library.boards.first?.name, "Board")
        XCTAssertTrue(library.prune(keeping: [keep]))
        XCTAssertEqual(library.boards.count, 1, "A board left empty is removed")
        XCTAssertEqual(library.boards.first?.itemIDs, [keep])
        XCTAssertEqual(library.shownBoardID, boardID)
        XCTAssertFalse(library.prune(keeping: [keep]))
        XCTAssertTrue(library.prune(keeping: []))
        XCTAssertNil(library.shownBoardID)

        XCTAssertEqual(try JSONDecoder().decode(ReferenceBoardLibrary.self, from: Data("{}".utf8)), ReferenceBoardLibrary())
    }

    func testCollectExpandsFoldersAndReadsPureRefFiles() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ArrasBoards-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let nested = root.appendingPathComponent("Folder/Inner", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try image(width: 50, height: 50, type: .png).write(to: root.appendingPathComponent("Folder/a.png"))
        try image(width: 50, height: 50, type: .jpeg).write(to: nested.appendingPathComponent("b.jpg"))
        try Data("notes".utf8).write(to: root.appendingPathComponent("Folder/readme.txt"))
        try (junk(20) + image(width: 70, height: 40, type: .png) + junk(20)).write(to: root.appendingPathComponent("board.pur"))
        try junk(200).write(to: root.appendingPathComponent("empty.pur"))

        let result = ReferenceBoardController.collect([root.appendingPathComponent("Folder"),
                                                       root.appendingPathComponent("board.pur"),
                                                       root.appendingPathComponent("empty.pur")])
        XCTAssertEqual(result.files.map(\.lastPathComponent).sorted(), ["a.png", "b.jpg"])
        XCTAssertEqual(result.pureRef.count, 1)
        XCTAssertEqual(result.emptyPureRef, ["empty.pur"])
        XCTAssertEqual(ReferenceBoardController.suggestedName(for: [root.appendingPathComponent("board.pur")]), "board")
    }

    func testImportBoardCreatesBoardAndShowFloatsIt() async throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ArrasTests-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let sources = root.appendingPathComponent("sources", isDirectory: true)
        try FileManager.default.createDirectory(at: sources, withIntermediateDirectories: true)
        let manager = PhotoManager(storageDirectory: root.appendingPathComponent("library"))
        defer {
            manager.windows.values.forEach { $0.hidePhoto() }
            manager.windows.removeAll()
            try? FileManager.default.removeItem(at: root)
        }
        try image(width: 60, height: 40, type: .png).write(to: sources.appendingPathComponent("one.png"))
        try (junk(10) + image(width: 40, height: 60, type: .jpeg) + junk(10)).write(to: sources.appendingPathComponent("two.pur"))

        let controller = ReferenceBoardController(manager: manager)
        let imported = await controller.importBoard(from: [sources])
        let board = try XCTUnwrap(imported)
        XCTAssertEqual(board.name, "sources")
        XCTAssertEqual(board.itemIDs.count, 2)
        XCTAssertEqual(manager.photos.count, 2)

        controller.show(board.id)
        XCTAssertEqual(controller.shownBoardID, board.id)
        XCTAssertTrue(controller.items(in: board).allSatisfy { $0.depth == .floating && $0.isVisible })

        controller.putAway(board.id)
        XCTAssertNil(controller.shownBoardID)
        XCTAssertTrue(controller.items(in: board).allSatisfy { !$0.isVisible })

        let reloaded = ReferenceBoardLibrary.read(in: manager.storageDir)
        XCTAssertEqual(reloaded.boards.map(\.id), [board.id])

        // Another setup is on the desktop for now; the board comes back with its own setup.
        let photos = manager.photos
        let setup = try manager.saveDesktopSetup(named: "Drawing")
        for photo in photos { manager.removePhoto(photo.id) }
        XCTAssertTrue(manager.photos.isEmpty)
        controller.pruneMissing()
        XCTAssertEqual(controller.board(board.id)?.itemIDs.count, 2)
        try manager.activateDesktopSetup(setup)
        let restored = try XCTUnwrap(controller.board(board.id))
        XCTAssertEqual(controller.items(in: restored).count, 2)

        controller.delete(board.id)
        XCTAssertTrue(controller.boards.isEmpty)
        XCTAssertEqual(manager.photos.count, 2, "Deleting a board keeps its references")
    }
}

// MARK: - Desktop Map

final class MapSnapTests: XCTestCase {
    private let display = CGRect(x: 0, y: 0, width: 1440, height: 900)

    func testSnapsToDisplayEdgeAndCentre() {
        let result = MapSnap.snap(CGRect(x: 6, y: 393, width: 200, height: 100), display: display, others: [], tolerance: 10)
        XCTAssertEqual(result.frame.origin, CGPoint(x: 0, y: 400), "Left edge to 0, vertical center to 450")
        XCTAssertEqual(result.guideX, 0)
        XCTAssertEqual(result.guideY, 450)
    }

    func testSnapsToAnotherWidgetAndPrefersTheClosest() {
        let other = CGRect(x: 500, y: 100, width: 300, height: 200)
        // Right edge 497 is 3 from the other widget's left edge; nothing else is near.
        let result = MapSnap.snap(CGRect(x: 297, y: 610, width: 200, height: 120), display: display, others: [other], tolerance: 8)
        XCTAssertEqual(result.frame.minX, 300)
        XCTAssertEqual(result.guideX, 500)
        XCTAssertNil(result.guideY)
    }

    func testOutsideToleranceLeavesFrameAlone() {
        let frame = CGRect(x: 120, y: 610, width: 200, height: 120)
        let result = MapSnap.snap(frame, display: display, others: [], tolerance: 4)
        XCTAssertEqual(result, MapSnap.Result(frame: frame, guideX: nil, guideY: nil))
    }
}

// MARK: - Menu Bar Icon

final class StatusItemClickTests: XCTestCase {
    func testClickTogglesQuickControls() {
        XCTAssertEqual(StatusItemClick.route(eventType: .leftMouseUp, modifiers: [], recoveryRequired: false,
                                             quickControlsShown: false), .openQuickControls)
        XCTAssertEqual(StatusItemClick.route(eventType: .leftMouseUp, modifiers: [], recoveryRequired: false,
                                             quickControlsShown: true), .closeQuickControls)
    }

    func testRightClickAndControlClickOpenTheMenu() {
        XCTAssertEqual(StatusItemClick.route(eventType: .rightMouseUp, modifiers: [], recoveryRequired: false,
                                             quickControlsShown: false), .menu)
        XCTAssertEqual(StatusItemClick.route(eventType: .leftMouseUp, modifiers: .control, recoveryRequired: false,
                                             quickControlsShown: true), .menu, "Control-click wins over closing")
        // VoiceOver's press has no mouse event; it opens Quick Controls like a click.
        XCTAssertEqual(StatusItemClick.route(eventType: nil, modifiers: [], recoveryRequired: false,
                                             quickControlsShown: false), .openQuickControls)
    }

    func testDamagedLibraryAlwaysShowsTheMenu() {
        XCTAssertEqual(StatusItemClick.route(eventType: .leftMouseUp, modifiers: [], recoveryRequired: true,
                                             quickControlsShown: false), .menu)
    }
}
