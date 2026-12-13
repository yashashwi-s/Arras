import AppKit
import Foundation
import StoreKit

/// Owns Mac App Store monetization state, StoreKit 2 transactions, early-buyer
/// grandfathering, and local credit balances. Arras Pro has no free trial: free
/// items are previewed live, and Pro unlocks with a single purchase.
@MainActor
final class ArrasProStore: ObservableObject {
    // MARK: - Singleton & Constants

    static let shared: ArrasProStore = {
        let store = ArrasProStore()
        let env = ProcessInfo.processInfo.environment
        if env["ARRAS_UNIT_TESTING"] != "1" && env["XCODE_RUNNING_FOR_PREVIEWS"] != "1" {
            store.startObservingStoreKit()
        }
        return store
    }()

    nonisolated static let proLifetimeProductID = ArrasTier.proProductID
    nonisolated static let proReferenceProductID = ArrasTier.proReferenceProductID
    nonisolated static let referenceUpgradeProductID = ArrasTier.referenceUpgradeProductID
    nonisolated static let credits10ProductID = "com.yashashwi.arras.credits.10"
    nonisolated static let credits25ProductID = "com.yashashwi.arras.credits.25"
    nonisolated static let sharedMonthlyProductID = "com.yashashwi.arras.shared.monthly"
    nonisolated static let sharedYearlyProductID = "com.yashashwi.arras.shared.yearly"
    nonisolated static let sharedFamilyYearlyProductID = "com.yashashwi.arras.shared.family.yearly"

    /// Only what is on sale. Asking the App Store for staged products would be pointless.
    nonisolated static let allProductIDs: [String] = [
        proLifetimeProductID, proReferenceProductID, referenceUpgradeProductID
    ]
    nonisolated static let sharedSubscriptionProductIDs: Set<String> = [
        sharedMonthlyProductID, sharedYearlyProductID, sharedFamilyYearlyProductID
    ]

    nonisolated static let freeTransitionVersion = "2.6.0"
    nonisolated static let earlyBuyerBonusCredits = 4
    nonisolated static let proPurchaseBonusCredits = 4
    nonisolated static let livingPortraitCreditCost = CreditsToolKind.livingPortrait.creditCost
    nonisolated static var fallbackProPrice: String { ArrasTier.fallbackProPrice }
    nonisolated static let earlyBuyerQuietMessage = "Thanks for buying Arras early. Pro is yours."
    nonisolated static let offerCodeRedeemURL = URL(string: "macappstores://apps.apple.com/redeem")!
    nonisolated static let offerCodeRedeemFallbackURL = URL(string: "https://apps.apple.com/redeem")!

    /// See `ArrasTier.paidAppCutoff`.
    nonisolated static let freeTransitionCutoffDate = ArrasTier.paidAppCutoff

    private enum DefaultsKey {
        static let hasPurchasedPro = "arras.pro.hasPurchasedPro"
        static let hasPurchasedReference = "arras.pro.hasPurchasedReference"
        static let hasPurchasedUpgrade = "arras.pro.hasPurchasedReferenceUpgrade"
        static let proIncludesReference = "arras.pro.proIncludesReference"
        static let hasSharedSubscription = "arras.pro.hasSharedSubscription"
        static let isEarlyBuyer = "arras.pro.isEarlyBuyer"
        static let earlyBuyerCreditsGranted = "arras.pro.earlyBuyerCreditsGranted"
        static let proPurchaseCreditsGranted = "arras.pro.proPurchaseCreditsGranted"
        static let creditsBalance = "arras.pro.creditsBalance"
        static let freeItems = "arras.pro.freeItems"
    }

    // MARK: - Types

    enum PurchaseOutcome: Equatable {
        case purchased, pending, cancelled, failed(String)
    }

    enum CreditsError: LocalizedError, Equatable {
        case consentRequired
        case insufficientCredits(required: Int, available: Int)

        var errorDescription: String? {
            switch self {
            case .consentRequired:
                return "Confirm the upload consent before running this Credits tool."
            case .insufficientCredits(let required, let available):
                return "This tool needs \(required) \(required == 1 ? "credit" : "credits"). You currently have \(available)."
            }
        }
    }

    // MARK: - State & Initialization

    @Published private(set) var productsByID: [String: Product] = [:]
    @Published private(set) var isLoadingProducts = false
    @Published private(set) var isPurchasing = false
    @Published private(set) var isRestoring = false
    @Published private(set) var hasPurchasedPro: Bool
    /// Pro with Reference, verified on this Apple Account.
    @Published private(set) var hasPurchasedReference: Bool
    /// The Reference upgrade, which counts only together with Arras Pro.
    @Published private(set) var hasPurchasedUpgrade: Bool
    /// The verified Arras Pro purchase predates Reference, so Reference is included.
    @Published private(set) var proIncludesReference: Bool
    @Published private(set) var hasSharedFramesSubscription: Bool
    @Published private(set) var isEarlyBuyer: Bool
    @Published private(set) var creditsBalance: Int
    /// Published mirror of `hasProAccess`, updated whenever an entitlement changes.
    @Published private(set) var cachedHasProAccess = false
    /// Published mirror of `hasReferenceAccess`.
    @Published private(set) var cachedHasReferenceAccess = false
    /// Pro items currently open to everyone (bundled season default, then the remote list).
    @Published private(set) var freeItems: FreeItemsConfig
    /// Bumped whenever Pro access or the free set changes, so live widgets, decorations and
    /// menus reconcile once for either cause.
    @Published private(set) var entitlementRevision = 0
    @Published private(set) var statusMessage: String?
    @Published private(set) var errorMessage: String?

    private let defaults: UserDefaults
    private let now: () -> Date
    private let calendar: Calendar
    private let openURL: @MainActor (URL) -> Bool
    /// Counts applied transactions, so a refresh can tell that it has become out of date.
    private var transactionCount = 0
    private var transactionListenerTask: Task<Void, Never>?
    private var freeItemsBoundaryTimer: Timer?
    /// Tells the iPhone and iPad app about a verified early purchase (signed builds only).
    private lazy var earlyBuyerBridge = EarlyBuyerBridge(defaults: defaults)
    /// True only in a local validation build of the developer's own copy.
    let isLocalBuildUnlocked: Bool

    /// `./build.sh --app-store` compiles local validation builds with
    /// `ARRAS_LOCAL_PRO_UNLOCK` so the developer's installed copy keeps Pro.
    /// `--app-store-archive` never sets it, so App Store builds always use StoreKit.
    nonisolated static let localBuildProUnlock: Bool = {
        #if ARRAS_LOCAL_PRO_UNLOCK
        return true
        #else
        return false
        #endif
    }()

    init(
        defaults: UserDefaults = .standard, now: @escaping () -> Date = Date.init,
        calendar: Calendar = .current, openURL: @escaping @MainActor (URL) -> Bool = { NSWorkspace.shared.open($0) },
        localBuildUnlock: Bool = ArrasProStore.localBuildProUnlock
    ) {
        self.isLocalBuildUnlocked = localBuildUnlock
        self.defaults = defaults
        self.now = now
        self.calendar = calendar
        self.openURL = openURL
        self.hasPurchasedPro = defaults.bool(forKey: DefaultsKey.hasPurchasedPro)
        self.hasPurchasedReference = defaults.bool(forKey: DefaultsKey.hasPurchasedReference)
        self.hasPurchasedUpgrade = defaults.bool(forKey: DefaultsKey.hasPurchasedUpgrade)
        self.proIncludesReference = defaults.bool(forKey: DefaultsKey.proIncludesReference)
        self.hasSharedFramesSubscription = defaults.bool(forKey: DefaultsKey.hasSharedSubscription)
        self.isEarlyBuyer = defaults.bool(forKey: DefaultsKey.isEarlyBuyer)
        self.creditsBalance = max(0, defaults.integer(forKey: DefaultsKey.creditsBalance))
        self.freeItems = defaults.data(forKey: DefaultsKey.freeItems).flatMap(FreeItemsConfig.decode) ?? .seasonDefault
        let access = ArrasTier.access(owned: Self.ownedProducts(pro: hasPurchasedPro, reference: hasPurchasedReference,
                                                                upgrade: hasPurchasedUpgrade),
                                      proIncludesReference: proIncludesReference,
                                      isEarlyBuyer: isEarlyBuyer, isLocalBuild: localBuildUnlock)
        self.cachedHasProAccess = access.pro
        self.cachedHasReferenceAccess = access.reference
        scheduleFreeItemsBoundary()
    }

    deinit {
        transactionListenerTask?.cancel()
        freeItemsBoundaryTimer?.invalidate()
    }

    // MARK: - Per-Item Access & Free Items

    /// Whether `item` is usable: Pro unlocks everything, and the free list opens single items
    /// or whole features to everyone.
    func hasAccess(to item: ProItem) -> Bool {
        hasProAccess || freeItems.includes(item, at: now())
    }

    func isFree(_ item: ProItem) -> Bool { freeItems.includes(item, at: now()) }

    var activeFreeItems: [ProItem] { freeItems.activeItems(at: now()) }

    /// Short badge text for an item that is free right now without Pro, such as
    /// "Free until Jan 8". Nil when the item is not free or Pro already owns it.
    func freeBadgeText(for item: ProItem) -> String? {
        guard !hasProAccess, let until = freeItems.freeUntil(item, at: now()) else { return nil }
        guard let until else { return "Free" }
        let style = Date.FormatStyle.dateTime.month(.abbreviated).day()
        // `until` is exclusive; show the last free day.
        return "Free until \(until.addingTimeInterval(-1).formatted(style))"
    }

    /// Adopts a validated free list (from the remote file) and persists it for offline launches.
    func applyFreeItems(_ config: FreeItemsConfig) {
        guard config != freeItems else { return }
        freeItems = config
        if let data = config.encoded() { defaults.set(data, forKey: DefaultsKey.freeItems) }
        scheduleFreeItemsBoundary()
        entitlementRevision &+= 1
    }

    /// Re-evaluates time-boxed entries (for example Snow ending after the holidays).
    func refreshFreeItemsWindow() {
        scheduleFreeItemsBoundary()
        entitlementRevision &+= 1
    }

    private func scheduleFreeItemsBoundary() {
        freeItemsBoundaryTimer?.invalidate()
        freeItemsBoundaryTimer = nil
        guard let boundary = freeItems.nextBoundary(after: now()) else { return }
        let delay = max(1, boundary.timeIntervalSince(now()))
        let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in self?.refreshFreeItemsWindow() }
        }
        timer.tolerance = min(60, delay * 0.05)
        RunLoop.main.add(timer, forMode: .common)
        freeItemsBoundaryTimer = timer
    }

    // MARK: - Derived Entitlements

    var earlyBuyerMessage: String? { isEarlyBuyer ? Self.earlyBuyerQuietMessage : nil }
    var proProduct: Product? { productsByID[Self.proLifetimeProductID] }
    var proDisplayPrice: String { proProduct?.displayPrice ?? Self.fallbackProPrice }
    var access: ArrasTier.Access {
        ArrasTier.access(owned: ownedProducts,
                         proIncludesReference: proIncludesReference,
                         isEarlyBuyer: isEarlyBuyer, isLocalBuild: isLocalBuildUnlocked)
    }
    var hasProAccess: Bool { access.pro }
    /// Reference boards and PureRef import on Mac; Reference and every Pro feature on iPad.
    var hasReferenceAccess: Bool { access.reference }

    private var ownedProducts: Set<String> {
        Self.ownedProducts(pro: hasPurchasedPro, reference: hasPurchasedReference, upgrade: hasPurchasedUpgrade)
    }

    /// The Reference product to offer (`ArrasTier.referenceOffer`). Nil once it is unlocked.
    var referenceOfferProductID: String? {
        ArrasTier.referenceOffer(for: access, owned: ownedProducts)
    }
    var referenceOfferIsUpgrade: Bool { referenceOfferProductID == Self.referenceUpgradeProductID }
    var referenceOfferDisplayPrice: String {
        if referenceOfferIsUpgrade {
            return productsByID[Self.referenceUpgradeProductID]?.displayPrice ?? ArrasTier.fallbackUpgradePrice
        }
        if referenceOfferProductID == Self.proLifetimeProductID { return proDisplayPrice }
        return productsByID[Self.proReferenceProductID]?.displayPrice ?? ArrasTier.fallbackReferencePrice
    }

    /// The label of a purchase button, with the price only once the App Store has given it.
    /// The fallback prices are US dollars and may be wrong for the person reading them.
    func purchaseTitle(_ title: String, productID: String) -> String {
        productsByID[productID].map { "\(title), \($0.displayPrice)" } ?? title
    }
    var referenceOfferTitle: String {
        guard let id = referenceOfferProductID else { return "" }
        return purchaseTitle(ArrasTier.referenceOfferTitle(id), productID: id)
    }
    func canBuy(_ productID: String?) -> Bool { productID.map { productsByID[$0] != nil } ?? false }

    nonisolated private static func ownedProducts(pro: Bool, reference: Bool, upgrade: Bool) -> Set<String> {
        var owned = Set<String>()
        if pro { owned.insert(proLifetimeProductID) }
        if reference { owned.insert(proReferenceProductID) }
        if upgrade { owned.insert(referenceUpgradeProductID) }
        return owned
    }
    /// Only for people who brought a library over from the direct edition; nobody else was
    /// promised the code.
    var isTwentyPercentDiscountActive: Bool {
        defaults.bool(forKey: MigrationOfferPolicy.movedFromDirectKey)
            && Self.isTwentyPercentDiscountActive(at: now(), calendar: calendar)
    }

    private func recomputeProAccess() {
        let next = access
        if cachedHasProAccess != next.pro || cachedHasReferenceAccess != next.reference {
            cachedHasProAccess = next.pro
            cachedHasReferenceAccess = next.reference
            entitlementRevision &+= 1
        }
    }

    nonisolated static func isTwentyPercentDiscountActive(at date: Date = Date(), calendar: Calendar = .current) -> Bool {
        MigrationOfferPolicy.isDiscountActive(now: date, calendar: calendar)
    }

    // MARK: - Early-Buyer Grandfathering & Starter Credits

    /// Only `.production` app transactions qualify so App Review and sandbox accounts test the paywall.
    @discardableResult
    func evaluateOriginalPurchase(
        originalPurchaseDate: Date?, originalAppVersion: String?, isProductionEnvironment: Bool = true
    ) -> Bool {
        guard isProductionEnvironment else { return isEarlyBuyer }
        let byDate = originalPurchaseDate.map { $0 < Self.freeTransitionCutoffDate } ?? false
        let byVersion = originalAppVersion.map { Self.isVersion($0, olderThan: Self.freeTransitionVersion) } ?? false
        guard byDate || byVersion else { return isEarlyBuyer }

        if !isEarlyBuyer {
            isEarlyBuyer = true
            defaults.set(true, forKey: DefaultsKey.isEarlyBuyer)
        }
        grantStarterCreditsOnce(flagKey: DefaultsKey.earlyBuyerCreditsGranted, peerFlagKey: DefaultsKey.proPurchaseCreditsGranted, amount: Self.earlyBuyerBonusCredits)
        recomputeProAccess()
        return true
    }

    /// Grants 4 starter AI credits once on verified Pro ownership, never double-granting early buyers.
    func grantProPurchaseStarterCreditsIfEligible() {
        guard hasPurchasedPro else { return }
        grantStarterCreditsOnce(flagKey: DefaultsKey.proPurchaseCreditsGranted, peerFlagKey: DefaultsKey.earlyBuyerCreditsGranted, amount: Self.proPurchaseBonusCredits)
    }

    /// `includesReference` is the verified purchase date's answer from
    /// `ArrasTier.proIncludesReference`; a revoked purchase never carries Reference.
    func recordVerifiedProPurchase(isActive: Bool = true, includesReference: Bool = false) {
        if hasPurchasedPro != isActive {
            hasPurchasedPro = isActive
            defaults.set(isActive, forKey: DefaultsKey.hasPurchasedPro)
        }
        let carriesReference = isActive && includesReference
        if proIncludesReference != carriesReference {
            proIncludesReference = carriesReference
            defaults.set(carriesReference, forKey: DefaultsKey.proIncludesReference)
        }
        if isActive { grantProPurchaseStarterCreditsIfEligible() }
        recomputeProAccess()
    }

    func recordVerifiedReferencePurchase(isActive: Bool = true) {
        if hasPurchasedReference != isActive {
            hasPurchasedReference = isActive
            defaults.set(isActive, forKey: DefaultsKey.hasPurchasedReference)
        }
        recomputeProAccess()
    }

    func recordVerifiedUpgradePurchase(isActive: Bool = true) {
        if hasPurchasedUpgrade != isActive {
            hasPurchasedUpgrade = isActive
            defaults.set(isActive, forKey: DefaultsKey.hasPurchasedUpgrade)
        }
        recomputeProAccess()
    }

    private func grantStarterCreditsOnce(flagKey: String, peerFlagKey: String, amount: Int) {
        guard !defaults.bool(forKey: flagKey) else { return }
        if !defaults.bool(forKey: peerFlagKey) { addCredits(amount) }
        defaults.set(true, forKey: flagKey)
    }

    func checkAppTransaction() async {
        guard case .verified(let appTx) = try? await AppTransaction.shared else { return }
        evaluateOriginalPurchase(
            originalPurchaseDate: appTx.originalPurchaseDate,
            originalAppVersion: appTx.originalAppVersion,
            isProductionEnvironment: appTx.environment == .production
        )
    }

    nonisolated static func isVersion(_ candidate: String, olderThan threshold: String) -> Bool {
        guard let lhs = parseNumericVersion(candidate), let rhs = parseNumericVersion(threshold) else { return false }
        for i in 0..<max(lhs.count, rhs.count) {
            let l = i < lhs.count ? lhs[i] : 0
            let r = i < rhs.count ? rhs[i] : 0
            if l != r { return l < r }
        }
        return false
    }

    nonisolated private static func parseNumericVersion(_ raw: String) -> [Int]? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.first == "v" || s.first == "V" { s.removeFirst() }
        if let dash = s.firstIndex(of: "-") { s = String(s[..<dash]) }
        guard !s.isEmpty else { return nil }
        let parts = s.split(separator: ".", omittingEmptySubsequences: false)
        let nums = parts.compactMap { Int($0) }.filter { $0 >= 0 }
        return nums.count == parts.count ? nums : nil
    }

    // MARK: - StoreKit 2 Lifecycle

    func startObservingStoreKit() {
        guard transactionListenerTask == nil else { return }
        transactionListenerTask = Task { [weak self] in
            for await update in Transaction.updates {
                guard let self, case .verified(let tx) = update else { continue }
                self.applyVerifiedTransaction(tx)
                await tx.finish()
            }
        }
        Task { [weak self] in
            await self?.refreshEntitlements()
            await self?.loadProducts()
        }
        FreeItemsRemote.shared.start(store: self)
    }

    func loadProducts() async {
        guard !isLoadingProducts else { return }
        isLoadingProducts = true
        defer { isLoadingProducts = false }
        do {
            let fetched = try await Product.products(for: Self.allProductIDs)
            productsByID = Dictionary(fetched.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
            // An empty answer is not an error to StoreKit, but there is nothing to buy.
            errorMessage = fetched.isEmpty ? "Could not load App Store prices right now." : nil
        } catch {
            errorMessage = "Could not load App Store prices right now."
        }
    }

    @discardableResult
    func purchasePro() async -> PurchaseOutcome { await purchaseProduct(id: Self.proLifetimeProductID) }

    /// Buys whichever Reference product `referenceOfferProductID` names.
    @discardableResult
    func purchaseReference() async -> PurchaseOutcome {
        guard let id = referenceOfferProductID else { return .purchased }
        return await purchaseProduct(id: id)
    }

    /// StoreKit on recent macOS rejects a purchase with `invalidPresentationContext` when
    /// it cannot find a window to attach its confirmation to, which happens easily in a
    /// menu bar app. Anchor it to the window the person is looking at.
    private static func purchase(_ product: Product) async throws -> Product.PurchaseResult {
        if #available(macOS 15.2, *), let window = purchaseWindow() {
            return try await product.purchase(confirmIn: window)
        }
        return try await product.purchase()
    }

    private static func purchaseWindow() -> NSWindow? {
        NSApp.keyWindow ?? NSApp.mainWindow
            ?? NSApp.windows.first { $0.isVisible && $0.canBecomeKey && !$0.isMiniaturized }
    }

    @discardableResult
    func purchaseProduct(id productID: String) async -> PurchaseOutcome {
        guard !isPurchasing else { return .cancelled }
        isPurchasing = true
        errorMessage = nil
        statusMessage = nil
        defer { isPurchasing = false }

        if productsByID[productID] == nil { await loadProducts() }
        guard let product = productsByID[productID] else { return failPurchase("This App Store item is not available right now.") }
        do {
            switch try await Self.purchase(product) {
            case .success(.verified(let tx)):
                applyVerifiedTransaction(tx)
                await tx.finish()
                statusMessage = successMessage(for: tx.productID)
                return .purchased
            case .success(.unverified): return failPurchase("Apple could not verify this purchase.")
            case .userCancelled: return .cancelled
            case .pending:
                statusMessage = "Purchase is waiting for approval."
                return .pending
            @unknown default: return failPurchase("The purchase could not be completed.")
            }
        } catch {
            return failPurchase("The purchase could not be completed. \(error.localizedDescription)")
        }
    }

    func restorePurchases() async {
        guard !isRestoring else { return }
        isRestoring = true
        errorMessage = nil
        statusMessage = nil
        defer { isRestoring = false }
        do {
            try await AppStore.sync()
            await refreshEntitlements()
            if isEarlyBuyer { await earlyBuyerBridge.publish(force: true) }
            statusMessage = isEarlyBuyer ? Self.earlyBuyerQuietMessage
                : hasPurchasedReference || (hasPurchasedPro && hasPurchasedUpgrade) ? "Arras Pro with Reference is active on this Mac."
                : proIncludesReference ? "Arras Pro is active on this Mac, with Reference included."
                : hasPurchasedPro ? "Arras Pro is active on this Mac."
                : hasPurchasedUpgrade ? "Your Reference upgrade was found. It needs Arras Pro, which isn’t on this Apple Account."
                : "No previous Pro purchase was found for this Apple Account."
        } catch {
            errorMessage = "Could not restore purchases right now."
        }
    }

    /// Reads everything this Apple Account owns. A purchase that completes while this waits
    /// is newer than what was read, so the read is repeated rather than applied.
    func refreshEntitlements() async {
        let started = transactionCount
        var foundPro = false
        var foundUpgrade = false
        var foundProIncludesReference = false
        var foundReference = false
        var foundShared = false
        for await result in Transaction.currentEntitlements {
            guard case .verified(let tx) = result, tx.revocationDate == nil else { continue }
            switch tx.productID {
            case Self.proLifetimeProductID:
                foundPro = true
                foundProIncludesReference = Self.includesReference(tx)
            case Self.proReferenceProductID: foundReference = true
            case Self.referenceUpgradeProductID: foundUpgrade = true
            case let id where Self.sharedSubscriptionProductIDs.contains(id): foundShared = true
            default: break
            }
        }
        guard transactionCount == started else { return await refreshEntitlements() }
        recordVerifiedProPurchase(isActive: foundPro, includesReference: foundProIncludesReference)
        recordVerifiedReferencePurchase(isActive: foundReference)
        recordVerifiedUpgradePurchase(isActive: foundUpgrade)
        setSharedSubscription(foundShared)
        recomputeProAccess()
        await checkAppTransaction()
        if isEarlyBuyer { await earlyBuyerBridge.publish() }
    }

    nonisolated private static func includesReference(_ tx: Transaction) -> Bool {
        ArrasTier.proIncludesReference(originalPurchaseDate: tx.originalPurchaseDate,
                                       isProduction: tx.environment == .production)
    }

    @discardableResult
    func presentOfferCodeRedeemSheet() -> Bool {
        let primaryURL = MigrationOfferPolicy.offerRedeemURL(now: now(), calendar: calendar)
        if openURL(primaryURL) || openURL(Self.offerCodeRedeemFallbackURL) { return true }
        errorMessage = "Open the Mac App Store and choose Redeem Gift Card from your account menu."
        return false
    }

    private func failPurchase(_ message: String) -> PurchaseOutcome {
        errorMessage = message
        return .failed(message)
    }

    private func setSharedSubscription(_ active: Bool) {
        guard hasSharedFramesSubscription != active else { return }
        hasSharedFramesSubscription = active
        defaults.set(active, forKey: DefaultsKey.hasSharedSubscription)
    }

    private func applyVerifiedTransaction(_ tx: Transaction) {
        transactionCount += 1
        let active = tx.revocationDate == nil
        switch tx.productID {
        case Self.proLifetimeProductID:
            recordVerifiedProPurchase(isActive: active,
                                      includesReference: Self.includesReference(tx))
        case Self.proReferenceProductID: recordVerifiedReferencePurchase(isActive: active)
        case Self.referenceUpgradeProductID: recordVerifiedUpgradePurchase(isActive: active)
        case Self.credits10ProductID where active: addCredits(10)
        case Self.credits25ProductID where active: addCredits(25)
        case let id where Self.sharedSubscriptionProductIDs.contains(id): setSharedSubscription(active)
        default: break
        }
        // A revocation can leave access that another purchase still grants (a family member's
        // copy of the same product, for example); StoreKit has the full answer.
        if !active { Task { await self.refreshEntitlements() } }
    }

    private func successMessage(for productID: String) -> String {
        switch productID {
        case Self.proLifetimeProductID: return "Arras Pro is unlocked."
        case Self.proReferenceProductID, Self.referenceUpgradeProductID: return "Arras Pro with Reference is unlocked."
        case Self.credits10ProductID: return "Added 10 credits."
        case Self.credits25ProductID: return "Added 25 credits."
        case let id where Self.sharedSubscriptionProductIDs.contains(id): return "Shared Frames is active."
        default: return "Purchase complete."
        }
    }

    // MARK: - Credits & Consent Gate

    func addCredits(_ amount: Int) {
        guard amount > 0 else { return }
        creditsBalance = max(0, creditsBalance) + amount
        defaults.set(creditsBalance, forKey: DefaultsKey.creditsBalance)
    }

    func canStartCreditTool(_ tool: CreditsToolKind, hasExplicitUploadConsent: Bool) -> Bool {
        hasExplicitUploadConsent && creditsBalance >= tool.creditCost
    }

    /// Deducts credits strictly after `generator` succeeds; failures never deduct credits.
    func performCreditGeneration(
        tool: CreditsToolKind, hasExplicitUploadConsent: Bool, generator: () async throws -> URL
    ) async throws -> URL {
        guard hasExplicitUploadConsent else { throw CreditsError.consentRequired }
        let cost = tool.creditCost
        guard creditsBalance >= cost else { throw CreditsError.insufficientCredits(required: cost, available: creditsBalance) }
        let outputURL = try await generator()
        creditsBalance = max(0, creditsBalance - cost)
        defaults.set(creditsBalance, forKey: DefaultsKey.creditsBalance)
        return outputURL
    }

    func canStartLivingPortrait(hasExplicitUploadConsent: Bool) -> Bool {
        canStartCreditTool(.livingPortrait, hasExplicitUploadConsent: hasExplicitUploadConsent)
    }

    func performLivingPortraitGeneration(hasExplicitUploadConsent: Bool, generator: () async throws -> URL) async throws -> URL {
        try await performCreditGeneration(tool: .livingPortrait, hasExplicitUploadConsent: hasExplicitUploadConsent, generator: generator)
    }

    // MARK: - Preview Support

    static func preview(
        hasPurchasedPro: Bool = false, hasPurchasedReference: Bool = false, proIncludesReference: Bool = false,
        isEarlyBuyer: Bool = false,
        creditsBalance: Int = 0, now: Date = Date()
    ) -> ArrasProStore {
        let suite = "com.yashashwi.arras.preview.\(UUID().uuidString)"
        let isolated = UserDefaults(suiteName: suite) ?? UserDefaults()
        isolated.removePersistentDomain(forName: suite)
        if hasPurchasedPro {
            isolated.set(true, forKey: DefaultsKey.hasPurchasedPro)
            isolated.set(true, forKey: DefaultsKey.proPurchaseCreditsGranted)
        }
        if hasPurchasedReference { isolated.set(true, forKey: DefaultsKey.hasPurchasedReference) }
        if proIncludesReference { isolated.set(true, forKey: DefaultsKey.proIncludesReference) }
        if isEarlyBuyer {
            isolated.set(true, forKey: DefaultsKey.isEarlyBuyer)
            isolated.set(true, forKey: DefaultsKey.earlyBuyerCreditsGranted)
        }
        if creditsBalance > 0 { isolated.set(creditsBalance, forKey: DefaultsKey.creditsBalance) }
        return ArrasProStore(defaults: isolated, now: { now }, localBuildUnlock: false)
    }
}
