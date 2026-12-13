import AppKit
import StoreKit
import StoreKitTest
import XCTest
@testable import Arras

// MARK: - StoreKit Purchase Flows

/// Real StoreKit 2 purchases against `ArrasStoreKit.storekit` through StoreKit Test, with
/// dialogs turned off: the store's own purchase path runs end to end. Restore and refunds
/// read `Transaction.currentEntitlements`, which StoreKit Test leaves empty in a hosted
/// macOS test; their bookkeeping is covered by `ReferenceTierTests` instead.
@MainActor
final class StoreKitPurchaseFlowTests: XCTestCase {
    private var session: SKTestSession!
    private var suiteName: String!
    private var defaults: UserDefaults!
    private var window: NSWindow!

    override func setUp() async throws {
        try await super.setUp()
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/AppStore/ArrasStoreKit.storekit")
        session = try SKTestSession(contentsOf: url)
        session.resetToDefaultState()
        session.disableDialogs = true
        session.clearTransactions()
        suiteName = "com.yashashwi.arras.storeKitFlowTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
        // Purchases start from a visible sheet or window in the app.
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 200), styleMask: [.titled],
                          backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.makeKeyAndOrderFront(nil)
    }

    override func tearDown() async throws {
        session.clearTransactions()
        session = nil
        window.close()
        window = nil
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        try await super.tearDown()
    }

    private func makeStore() -> ArrasProStore { ArrasProStore(defaults: defaults, localBuildUnlock: false) }

    func testProductsLoadWithConfiguredPrices() async {
        let store = makeStore()
        await store.loadProducts()
        XCTAssertEqual(store.productsByID[ArrasTier.proProductID]?.displayPrice, "$9.99")
        XCTAssertEqual(store.productsByID[ArrasTier.proReferenceProductID]?.displayPrice, "$14.99")
        XCTAssertEqual(store.productsByID[ArrasTier.referenceUpgradeProductID]?.displayPrice, "$4.99")
        XCTAssertEqual(store.productsByID[ArrasTier.proProductID]?.type, .nonConsumable)
    }

    func testBuyingProUnlocksProAndReferenceFollowsTheLaunchDate() async {
        let store = makeStore()
        let outcome = await store.purchasePro()
        XCTAssertEqual(outcome, .purchased)
        XCTAssertTrue(store.hasPurchasedPro)
        XCTAssertTrue(store.hasProAccess)
        // StoreKit Test stamps the purchase with today's date.
        let included = ArrasTier.proIncludesReference(originalPurchaseDate: Date(), isProduction: false)
        XCTAssertEqual(store.proIncludesReference, included)
        XCTAssertEqual(store.hasReferenceAccess, included)
        XCTAssertEqual(store.referenceOfferIsUpgrade, !included)
    }

    func testUpgradeAddsReferenceToPro() async throws {
        let store = makeStore()
        let outcome1 = await store.purchasePro()
        XCTAssertEqual(outcome1, .purchased)
        let outcome2 = await store.purchaseProduct(id: ArrasTier.referenceUpgradeProductID)
        XCTAssertEqual(outcome2, .purchased)
        XCTAssertTrue(store.hasPurchasedUpgrade)
        XCTAssertTrue(store.hasReferenceAccess)
        XCTAssertTrue(store.hasReferenceAccess)
        XCTAssertNil(store.referenceOfferProductID)
    }

    func testBuyingProWithReferenceUnlocksEverything() async {
        let store = makeStore()
        XCTAssertEqual(store.referenceOfferProductID, ArrasTier.proReferenceProductID)
        let outcome3 = await store.purchaseReference()
        XCTAssertEqual(outcome3, .purchased)
        XCTAssertTrue(store.hasProAccess)
        XCTAssertTrue(store.hasReferenceAccess)
        XCTAssertEqual(store.statusMessage?.isEmpty, false)
    }

    func testAskToBuyPurchaseWaitsWithoutUnlocking() async {
        session.askToBuyEnabled = true
        let store = makeStore()
        let outcome7 = await store.purchasePro()
        XCTAssertEqual(outcome7, .pending)
        XCTAssertFalse(store.hasProAccess)
    }
}
