import AppKit
import Foundation
import StoreKit

/// Owns Mac App Store monetization state, StoreKit 2 transactions, early-buyer
/// grandfathering, the 14-day Pro trial, and local credit balances.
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

    nonisolated static let proLifetimeProductID = "com.yashashwi.arras.pro.lifetime"
    nonisolated static let proTrialProductID = "com.yashashwi.arras.pro.trial14"
    nonisolated static let credits10ProductID = "com.yashashwi.arras.credits.10"
    nonisolated static let credits25ProductID = "com.yashashwi.arras.credits.25"
    nonisolated static let sharedMonthlyProductID = "com.yashashwi.arras.shared.monthly"
    nonisolated static let sharedYearlyProductID = "com.yashashwi.arras.shared.yearly"
    nonisolated static let sharedFamilyYearlyProductID = "com.yashashwi.arras.shared.family.yearly"

    nonisolated static let allProductIDs: [String] = [
        proLifetimeProductID, proTrialProductID, credits10ProductID, credits25ProductID,
        sharedMonthlyProductID, sharedYearlyProductID, sharedFamilyYearlyProductID
    ]
    nonisolated static let sharedSubscriptionProductIDs: Set<String> = [
        sharedMonthlyProductID, sharedYearlyProductID, sharedFamilyYearlyProductID
    ]

    nonisolated static let freeTransitionVersion = "2.6.0"
    nonisolated static let freeTrialDurationDays = 14
    nonisolated static let earlyBuyerBonusCredits = 4
    nonisolated static let proPurchaseBonusCredits = 4
    nonisolated static let livingPortraitCreditCost = CreditsToolKind.livingPortrait.creditCost
    nonisolated static let fallbackProPrice = "$9.99"
    nonisolated static let earlyBuyerQuietMessage = "Thanks for buying Arras early. Pro is yours."
    nonisolated static let offerCodeRedeemURL = URL(string: "macappstores://apps.apple.com/redeem")!
    nonisolated static let offerCodeRedeemFallbackURL = URL(string: "https://apps.apple.com/redeem")!

    /// UTC instant when Arras transitions to free (2026-12-10T00:00:00Z).
    nonisolated static let freeTransitionCutoffDate: Date = {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        return utc.date(from: DateComponents(year: 2026, month: 12, day: 10))!
    }()

    private enum DefaultsKey {
        static let hasPurchasedPro = "arras.pro.hasPurchasedPro"
        static let hasSharedSubscription = "arras.pro.hasSharedSubscription"
        static let isEarlyBuyer = "arras.pro.isEarlyBuyer"
        static let earlyBuyerCreditsGranted = "arras.pro.earlyBuyerCreditsGranted"
        static let proPurchaseCreditsGranted = "arras.pro.proPurchaseCreditsGranted"
        static let creditsBalance = "arras.pro.creditsBalance"
        static let trialStartDate = "arras.pro.trialStartDate"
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
    @Published private(set) var hasSharedFramesSubscription: Bool
    @Published private(set) var isEarlyBuyer: Bool
    @Published private(set) var creditsBalance: Int
    @Published private(set) var trialStartDate: Date?
    /// Published mirror of `hasProAccess` updated on entitlement changes, expiry timer, and wake.
    @Published private(set) var cachedHasProAccess = false
    @Published private(set) var statusMessage: String?
    @Published private(set) var errorMessage: String?

    private let defaults: UserDefaults
    private let now: () -> Date
    private let calendar: Calendar
    private let openURL: @MainActor (URL) -> Bool
    private var transactionListenerTask: Task<Void, Never>?
    private var trialExpiryTimer: Timer?
    nonisolated(unsafe) private var wakeObserver: NSObjectProtocol?

    init(
        defaults: UserDefaults = .standard, now: @escaping () -> Date = Date.init,
        calendar: Calendar = .current, openURL: @escaping @MainActor (URL) -> Bool = { NSWorkspace.shared.open($0) }
    ) {
        self.defaults = defaults
        self.now = now
        self.calendar = calendar
        self.openURL = openURL
        self.hasPurchasedPro = defaults.bool(forKey: DefaultsKey.hasPurchasedPro)
        self.hasSharedFramesSubscription = defaults.bool(forKey: DefaultsKey.hasSharedSubscription)
        self.isEarlyBuyer = defaults.bool(forKey: DefaultsKey.isEarlyBuyer)
        self.creditsBalance = max(0, defaults.integer(forKey: DefaultsKey.creditsBalance))
        self.trialStartDate = defaults.object(forKey: DefaultsKey.trialStartDate) as? Date
        self.cachedHasProAccess = hasPurchasedPro || isEarlyBuyer || isTrialActive
        scheduleTrialExpiryCheckIfNeeded()
    }

    deinit {
        transactionListenerTask?.cancel()
        trialExpiryTimer?.invalidate()
        if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
    }

    // MARK: - Derived Entitlements & Trial Timer

    var earlyBuyerMessage: String? { isEarlyBuyer ? Self.earlyBuyerQuietMessage : nil }
    var proProduct: Product? { productsByID[Self.proLifetimeProductID] }
    var proDisplayPrice: String { proProduct?.displayPrice ?? Self.fallbackProPrice }
    var hasUsedFreeTrial: Bool { trialStartDate != nil }
    var canStartFreeTrial: Bool { !hasPurchasedPro && !isEarlyBuyer && trialStartDate == nil }
    var hasProAccess: Bool { hasPurchasedPro || isEarlyBuyer || isTrialActive }
    var isTwentyPercentDiscountActive: Bool { Self.isTwentyPercentDiscountActive(at: now(), calendar: calendar) }

    var trialEndDate: Date? {
        guard let start = trialStartDate else { return nil }
        return calendar.date(byAdding: .day, value: Self.freeTrialDurationDays, to: start)
            ?? start.addingTimeInterval(TimeInterval(Self.freeTrialDurationDays) * 86_400)
    }

    var isTrialActive: Bool {
        guard let start = trialStartDate, let end = trialEndDate else { return false }
        let current = now()
        return current >= start && current < end
    }

    var trialDaysRemaining: Int {
        guard isTrialActive, let end = trialEndDate else { return 0 }
        let remaining = end.timeIntervalSince(now())
        guard remaining > 0 else { return 0 }
        return min(Self.freeTrialDurationDays, max(1, Int(ceil(remaining / 86_400.0))))
    }

    func refreshTrialExpirationState() { recomputeProAccess() }

    private func recomputeProAccess() {
        let next = hasProAccess
        if cachedHasProAccess != next { cachedHasProAccess = next }
        scheduleTrialExpiryCheckIfNeeded()
    }

    private func scheduleTrialExpiryCheckIfNeeded() {
        trialExpiryTimer?.invalidate()
        trialExpiryTimer = nil
        guard !hasPurchasedPro && !isEarlyBuyer, isTrialActive, let end = trialEndDate else {
            if let wakeObserver {
                NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
                self.wakeObserver = nil
            }
            return
        }
        let delay = max(1.0, end.timeIntervalSince(now()))
        let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in self?.refreshTrialExpirationState() }
        }
        timer.tolerance = min(60.0, delay * 0.05)
        RunLoop.main.add(timer, forMode: .common)
        trialExpiryTimer = timer

        if wakeObserver == nil {
            wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in self?.refreshTrialExpirationState() }
            }
        }
    }

    nonisolated static func isTwentyPercentDiscountActive(at date: Date = Date(), calendar: Calendar = .current) -> Bool {
        MigrationOfferPolicy.isDiscountActive(now: date, calendar: calendar)
    }

    // MARK: - 14-Day Free Trial

    /// Uses the $0 non-consumable StoreKit 2 IAP (`com.yashashwi.arras.pro.trial14`) when loaded,
    /// falling back to local activation only in unsigned development/test builds.
    @discardableResult
    func startFreeTrialWithStoreKit() async -> Bool {
        guard canStartFreeTrial else { return false }
        if productsByID[Self.proTrialProductID] == nil { await loadProducts() }
        if productsByID[Self.proTrialProductID] != nil {
            return await purchaseProduct(id: Self.proTrialProductID) == .purchased
        }
        return startFreeTrial()
    }

    @discardableResult
    func startFreeTrial() -> Bool {
        guard canStartFreeTrial else { return false }
        recordTrialStartDate(now())
        errorMessage = nil
        statusMessage = "Your 14-day Pro trial is active."
        return true
    }

    private func recordTrialStartDate(_ date: Date) {
        if trialStartDate != date {
            trialStartDate = date
            defaults.set(date, forKey: DefaultsKey.trialStartDate)
        }
        recomputeProAccess()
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

    func recordVerifiedProPurchase(isActive: Bool = true) {
        if hasPurchasedPro != isActive {
            hasPurchasedPro = isActive
            defaults.set(isActive, forKey: DefaultsKey.hasPurchasedPro)
        }
        if isActive { grantProPurchaseStarterCreditsIfEligible() }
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
    }

    func loadProducts() async {
        guard !isLoadingProducts else { return }
        isLoadingProducts = true
        defer { isLoadingProducts = false }
        do {
            let fetched = try await Product.products(for: Self.allProductIDs)
            productsByID = Dictionary(fetched.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
            errorMessage = nil
        } catch {
            errorMessage = "Could not load App Store prices right now."
        }
    }

    @discardableResult
    func purchasePro() async -> PurchaseOutcome { await purchaseProduct(id: Self.proLifetimeProductID) }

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
            switch try await product.purchase() {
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
            statusMessage = isEarlyBuyer ? Self.earlyBuyerQuietMessage
                : (hasPurchasedPro ? "Arras Pro is active on this Mac." : "No previous Pro purchase was found for this Apple Account.")
        } catch {
            errorMessage = "Could not restore purchases right now."
        }
    }

    func refreshEntitlements() async {
        var foundPro = false
        var foundShared = false
        var verifiedTrialDate: Date?
        for await result in Transaction.currentEntitlements {
            guard case .verified(let tx) = result, tx.revocationDate == nil else { continue }
            switch tx.productID {
            case Self.proLifetimeProductID: foundPro = true
            case Self.proTrialProductID:
                verifiedTrialDate = verifiedTrialDate.map { min($0, tx.purchaseDate) } ?? tx.purchaseDate
            case let id where Self.sharedSubscriptionProductIDs.contains(id): foundShared = true
            default: break
            }
        }
        await checkAppTransaction()
        recordVerifiedProPurchase(isActive: foundPro)
        setSharedSubscription(foundShared)
        if let verifiedTrialDate { recordTrialStartDate(verifiedTrialDate) }
        recomputeProAccess()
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
        let active = tx.revocationDate == nil
        switch tx.productID {
        case Self.proLifetimeProductID: recordVerifiedProPurchase(isActive: active)
        case Self.proTrialProductID where active: recordTrialStartDate(tx.purchaseDate)
        case Self.credits10ProductID where active: addCredits(10)
        case Self.credits25ProductID where active: addCredits(25)
        case let id where Self.sharedSubscriptionProductIDs.contains(id): setSharedSubscription(active)
        default: break
        }
    }

    private func successMessage(for productID: String) -> String {
        switch productID {
        case Self.proLifetimeProductID: return "Arras Pro is unlocked."
        case Self.proTrialProductID: return "Your 14-day Pro trial is active."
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
        hasPurchasedPro: Bool = false, isEarlyBuyer: Bool = false,
        trialDaysRemaining: Int? = nil, creditsBalance: Int = 0, now: Date = Date()
    ) -> ArrasProStore {
        let suite = "com.yashashwi.arras.preview.\(UUID().uuidString)"
        let isolated = UserDefaults(suiteName: suite) ?? UserDefaults()
        isolated.removePersistentDomain(forName: suite)
        if hasPurchasedPro {
            isolated.set(true, forKey: DefaultsKey.hasPurchasedPro)
            isolated.set(true, forKey: DefaultsKey.proPurchaseCreditsGranted)
        }
        if isEarlyBuyer {
            isolated.set(true, forKey: DefaultsKey.isEarlyBuyer)
            isolated.set(true, forKey: DefaultsKey.earlyBuyerCreditsGranted)
        }
        if creditsBalance > 0 { isolated.set(creditsBalance, forKey: DefaultsKey.creditsBalance) }
        if let days = trialDaysRemaining, days > 0 {
            let elapsed = freeTrialDurationDays - min(freeTrialDurationDays, days)
            isolated.set(now.addingTimeInterval(-TimeInterval(elapsed) * 86_400), forKey: DefaultsKey.trialStartDate)
        }
        return ArrasProStore(defaults: isolated, now: { now })
    }
}
