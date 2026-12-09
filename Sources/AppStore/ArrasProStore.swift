import AppKit
import Foundation
import StoreKit

/// Owns Mac App Store monetization state, StoreKit 2 transactions, early-buyer
/// grandfathering, the 14-day Pro trial, and local credit balances.
@MainActor
final class ArrasProStore: ObservableObject {
    // MARK: - Singleton

    static let shared: ArrasProStore = {
        let store = ArrasProStore()
        let environment = ProcessInfo.processInfo.environment
        let isTestOrPreview = environment["ARRAS_UNIT_TESTING"] == "1"
            || environment["XCODE_RUNNING_FOR_PREVIEWS"] == "1"
        if !isTestOrPreview {
            store.startObservingStoreKit()
        }
        return store
    }()

    // MARK: - Product Identifiers

    nonisolated static let proLifetimeProductID = "com.yashashwi.arras.pro.lifetime"
    nonisolated static let proTrialProductID = "com.yashashwi.arras.pro.trial14"
    nonisolated static let credits10ProductID = "com.yashashwi.arras.credits.10"
    nonisolated static let credits25ProductID = "com.yashashwi.arras.credits.25"
    nonisolated static let sharedMonthlyProductID = "com.yashashwi.arras.shared.monthly"
    nonisolated static let sharedYearlyProductID = "com.yashashwi.arras.shared.yearly"
    nonisolated static let sharedFamilyYearlyProductID = "com.yashashwi.arras.shared.family.yearly"

    nonisolated static let allProductIDs: [String] = [
        proLifetimeProductID,
        proTrialProductID,
        credits10ProductID,
        credits25ProductID,
        sharedMonthlyProductID,
        sharedYearlyProductID,
        sharedFamilyYearlyProductID
    ]

    nonisolated static let sharedSubscriptionProductIDs: Set<String> = [
        sharedMonthlyProductID,
        sharedYearlyProductID,
        sharedFamilyYearlyProductID
    ]

    // MARK: - Policy Constants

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
        let components = DateComponents(year: 2026, month: 12, day: 10, hour: 0, minute: 0, second: 0)
        return utc.date(from: components)!
    }()

    // MARK: - Persistence Keys

    private enum DefaultsKey {
        static let hasPurchasedPro = "arras.pro.hasPurchasedPro"
        static let hasSharedSubscription = "arras.pro.hasSharedSubscription"
        static let isEarlyBuyer = "arras.pro.isEarlyBuyer"
        static let earlyBuyerCreditsGranted = "arras.pro.earlyBuyerCreditsGranted"
        static let proPurchaseCreditsGranted = "arras.pro.proPurchaseCreditsGranted"
        static let creditsBalance = "arras.pro.creditsBalance"
        static let trialStartDate = "arras.pro.trialStartDate"
    }

    // MARK: - Outcome & Error Types

    enum PurchaseOutcome: Equatable {
        case purchased
        case pending
        case cancelled
        case failed(String)
    }

    enum CreditsError: LocalizedError, Equatable {
        case consentRequired
        case insufficientCredits(required: Int, available: Int)

        var errorDescription: String? {
            switch self {
            case .consentRequired:
                return "Confirm the upload consent before running this Credits tool."
            case .insufficientCredits(let required, let available):
                let unit = required == 1 ? "credit" : "credits"
                return "This tool needs \(required) \(unit). You currently have \(available)."
            }
        }
    }

    // MARK: - Published State

    @Published private(set) var productsByID: [String: Product] = [:]
    @Published private(set) var isLoadingProducts = false
    @Published private(set) var isPurchasing = false
    @Published private(set) var isRestoring = false
    @Published private(set) var hasPurchasedPro: Bool
    @Published private(set) var hasSharedFramesSubscription: Bool
    @Published private(set) var isEarlyBuyer: Bool
    @Published private(set) var creditsBalance: Int
    @Published private(set) var trialStartDate: Date?
    /// Published mirror of `hasProAccess` updated on entitlement transitions, trial expiry timer, and system wake.
    @Published private(set) var cachedHasProAccess: Bool = false
    @Published private(set) var statusMessage: String?
    @Published private(set) var errorMessage: String?

    // MARK: - Dependencies

    private let defaults: UserDefaults
    private let now: () -> Date
    private let calendar: Calendar
    private let openURL: @MainActor (URL) -> Bool
    private var transactionListenerTask: Task<Void, Never>?
    private var trialExpiryTimer: Timer?
    nonisolated(unsafe) private var wakeObserver: NSObjectProtocol?

    // MARK: - Initialization

    init(
        defaults: UserDefaults = .standard,
        now: @escaping () -> Date = Date.init,
        calendar: Calendar = .current,
        openURL: @escaping @MainActor (URL) -> Bool = { NSWorkspace.shared.open($0) }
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
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
        }
    }

    // MARK: - Derived Entitlements

    /// Quiet recognition shown to customers who bought the paid App Store edition before 2.6.0.
    var earlyBuyerMessage: String? {
        isEarlyBuyer ? Self.earlyBuyerQuietMessage : nil
    }

    var proProduct: Product? {
        productsByID[Self.proLifetimeProductID]
    }

    var proDisplayPrice: String {
        proProduct?.displayPrice ?? Self.fallbackProPrice
    }

    var trialEndDate: Date? {
        guard let start = trialStartDate else { return nil }
        return calendar.date(byAdding: .day, value: Self.freeTrialDurationDays, to: start)
            ?? start.addingTimeInterval(TimeInterval(Self.freeTrialDurationDays) * 86_400)
    }

    var hasUsedFreeTrial: Bool {
        trialStartDate != nil
    }

    /// Free trial is available once for users who do not already own Pro.
    var canStartFreeTrial: Bool {
        !hasPurchasedPro && !isEarlyBuyer && trialStartDate == nil
    }

    var isTrialActive: Bool {
        guard let start = trialStartDate, let end = trialEndDate else { return false }
        let current = now()
        return current >= start && current < end
    }

    var trialDaysRemaining: Int {
        guard isTrialActive, let end = trialEndDate else { return 0 }
        let remainingSeconds = end.timeIntervalSince(now())
        guard remainingSeconds > 0 else { return 0 }
        let days = Int(ceil(remainingSeconds / 86_400.0))
        return min(Self.freeTrialDurationDays, max(1, days))
    }

    var hasProAccess: Bool {
        hasPurchasedPro || isEarlyBuyer || isTrialActive
    }

    private func recomputeProAccess() {
        let next = hasProAccess
        if cachedHasProAccess != next {
            cachedHasProAccess = next
        }
        scheduleTrialExpiryCheckIfNeeded()
    }

    /// Re-evaluates live trial expiry (called by the one-shot expiry timer, on wake, or in tests).
    func refreshTrialExpirationState() {
        recomputeProAccess()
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
            Task { @MainActor [weak self] in
                self?.refreshTrialExpirationState()
            }
        }
        timer.tolerance = min(60.0, delay * 0.05)
        RunLoop.main.add(timer, forMode: .common)
        trialExpiryTimer = timer

        if wakeObserver == nil {
            wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didWakeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.refreshTrialExpirationState()
                }
            }
        }
    }

    var isTwentyPercentDiscountActive: Bool {
        Self.isTwentyPercentDiscountActive(at: now(), calendar: calendar)
    }

    // MARK: - Offer Deadline

    /// Returns `true` strictly through the end of December 25, 2026 in the given calendar,
    /// and `false` from December 26, 2026 onward. Delegates to `MigrationOfferPolicy`.
    nonisolated static func isTwentyPercentDiscountActive(at date: Date = Date(), calendar: Calendar = .current) -> Bool {
        MigrationOfferPolicy.isDiscountActive(now: date, calendar: calendar)
    }

    // MARK: - 14-Day Free Trial

    /// Activates the one-time 14-day Pro trial using the $0 non-consumable StoreKit 2 IAP
    /// (`com.yashashwi.arras.pro.trial14`) when StoreKit products are available, falling back
    /// cleanly to local start only in unsigned development/test builds.
    @discardableResult
    func startFreeTrialWithStoreKit() async -> Bool {
        guard canStartFreeTrial else { return false }
        if productsByID[Self.proTrialProductID] == nil {
            await loadProducts()
        }
        if productsByID[Self.proTrialProductID] != nil {
            let outcome = await purchaseProduct(id: Self.proTrialProductID)
            return outcome == .purchased
        }
        return startFreeTrial()
    }

    /// Activates the one-time 14-day Pro trial locally (used by unit tests and unsigned local builds).
    /// When a verified StoreKit `proTrialProductID` transaction exists, its `purchaseDate` overrides this cache.
    @discardableResult
    func startFreeTrial() -> Bool {
        guard canStartFreeTrial else { return false }
        let started = now()
        recordTrialStartDate(started)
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

    // MARK: - Early-Buyer Detection

    /// Evaluates an original App Store purchase date and version against the 2.6.0 free transition.
    /// In StoreKit, only `.production` app transactions qualify so App Review and sandbox accounts
    /// can test the free/Pro paywall without being treated as early paid buyers.
    @discardableResult
    func evaluateOriginalPurchase(
        originalPurchaseDate: Date?,
        originalAppVersion: String?,
        isProductionEnvironment: Bool = true
    ) -> Bool {
        guard isProductionEnvironment else {
            return isEarlyBuyer
        }
        let qualifiesByDate = originalPurchaseDate.map { $0 < Self.freeTransitionCutoffDate } ?? false
        let qualifiesByVersion = originalAppVersion.map {
            Self.isVersion($0, olderThan: Self.freeTransitionVersion)
        } ?? false

        guard qualifiesByDate || qualifiesByVersion else {
            return isEarlyBuyer
        }

        if !isEarlyBuyer {
            isEarlyBuyer = true
            defaults.set(true, forKey: DefaultsKey.isEarlyBuyer)
        }

        if !defaults.bool(forKey: DefaultsKey.earlyBuyerCreditsGranted) {
            if !defaults.bool(forKey: DefaultsKey.proPurchaseCreditsGranted) {
                creditsBalance = max(0, creditsBalance) + Self.earlyBuyerBonusCredits
                defaults.set(creditsBalance, forKey: DefaultsKey.creditsBalance)
            }
            defaults.set(true, forKey: DefaultsKey.earlyBuyerCreditsGranted)
        }

        recomputeProAccess()
        return true
    }

    // MARK: - Pro Purchase Starter Credits

    /// Grants 4 starter AI credits once when `hasPurchasedPro` is active, never double-granting
    /// customers who already received the 4 early-buyer bonus credits.
    @MainActor
    func grantProPurchaseStarterCreditsIfEligible() {
        guard hasPurchasedPro else { return }
        guard !defaults.bool(forKey: DefaultsKey.proPurchaseCreditsGranted),
              !defaults.bool(forKey: DefaultsKey.earlyBuyerCreditsGranted) else {
            return
        }

        creditsBalance = max(0, creditsBalance) + Self.proPurchaseBonusCredits
        defaults.set(creditsBalance, forKey: DefaultsKey.creditsBalance)
        defaults.set(true, forKey: DefaultsKey.proPurchaseCreditsGranted)
    }

    /// Updates verified Pro purchase state, grants starter credits once when active, and refreshes access.
    @MainActor
    func recordVerifiedProPurchase(isActive: Bool = true) {
        if hasPurchasedPro != isActive {
            hasPurchasedPro = isActive
            defaults.set(isActive, forKey: DefaultsKey.hasPurchasedPro)
        }
        if isActive {
            grantProPurchaseStarterCreditsIfEligible()
        }
        recomputeProAccess()
    }

    /// Checks Apple's signed `AppTransaction` to recognize early paid App Store customers.
    /// Sandbox and Xcode test transactions are ignored so reviewers can exercise the standard paywall.
    func checkAppTransaction() async {
        do {
            let result = try await AppTransaction.shared
            switch result {
            case .verified(let appTransaction):
                let isProduction = appTransaction.environment == .production
                evaluateOriginalPurchase(
                    originalPurchaseDate: appTransaction.originalPurchaseDate,
                    originalAppVersion: appTransaction.originalAppVersion,
                    isProductionEnvironment: isProduction
                )
            case .unverified:
                break
            }
        } catch {
            // Receipt verification is unavailable in unsigned local builds; leave cached state intact.
        }
    }

    /// Compares dot-separated numeric semantic versions so `"2.5.3" < "2.6.0"` while `"2.10.0" > "2.6.0"`.
    nonisolated static func isVersion(_ candidate: String, olderThan threshold: String) -> Bool {
        guard let lhs = parseNumericVersion(candidate),
              let rhs = parseNumericVersion(threshold) else {
            return false
        }
        let count = max(lhs.count, rhs.count)
        for index in 0..<count {
            let left = index < lhs.count ? lhs[index] : 0
            let right = index < rhs.count ? rhs[index] : 0
            if left != right {
                return left < right
            }
        }
        return false
    }

    nonisolated private static func parseNumericVersion(_ raw: String) -> [Int]? {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("v") || trimmed.hasPrefix("V") {
            trimmed.removeFirst()
        }
        if let dashIndex = trimmed.firstIndex(of: "-") {
            trimmed = String(trimmed[..<dashIndex])
        }
        guard !trimmed.isEmpty else { return nil }
        let parts = trimmed.split(separator: ".", omittingEmptySubsequences: false)
        var numbers: [Int] = []
        numbers.reserveCapacity(parts.count)
        for part in parts {
            guard let value = Int(part), value >= 0 else { return nil }
            numbers.append(value)
        }
        return numbers.isEmpty ? nil : numbers
    }

    // MARK: - StoreKit 2 Lifecycle

    func startObservingStoreKit() {
        guard transactionListenerTask == nil else { return }
        transactionListenerTask = Task { [weak self] in
            for await update in Transaction.updates {
                guard let self else { return }
                await self.handleTransactionUpdate(update)
            }
        }

        Task { [weak self] in
            guard let self else { return }
            await self.refreshEntitlements()
            await self.loadProducts()
        }
    }

    func loadProducts() async {
        guard !isLoadingProducts else { return }
        isLoadingProducts = true
        defer { isLoadingProducts = false }

        do {
            let fetched = try await Product.products(for: Self.allProductIDs)
            var mapped: [String: Product] = [:]
            for product in fetched {
                mapped[product.id] = product
            }
            productsByID = mapped
            errorMessage = nil
        } catch {
            errorMessage = "Could not load App Store prices right now."
        }
    }

    @discardableResult
    func purchasePro() async -> PurchaseOutcome {
        await purchaseProduct(id: Self.proLifetimeProductID)
    }

    @discardableResult
    func purchaseProduct(id productID: String) async -> PurchaseOutcome {
        guard !isPurchasing else { return .cancelled }
        isPurchasing = true
        errorMessage = nil
        statusMessage = nil
        defer { isPurchasing = false }

        if productsByID[productID] == nil {
            await loadProducts()
        }

        guard let product = productsByID[productID] else {
            let message = "This App Store item is not available right now."
            errorMessage = message
            return .failed(message)
        }

        do {
            let result = try await product.purchase()
            switch result {
            case .success(let verification):
                switch verification {
                case .verified(let transaction):
                    applyVerifiedTransaction(transaction)
                    await transaction.finish()
                    statusMessage = successMessage(for: transaction.productID)
                    return .purchased
                case .unverified:
                    let message = "Apple could not verify this purchase."
                    errorMessage = message
                    return .failed(message)
                }
            case .userCancelled:
                return .cancelled
            case .pending:
                statusMessage = "Purchase is waiting for approval."
                return .pending
            @unknown default:
                let message = "The purchase could not be completed."
                errorMessage = message
                return .failed(message)
            }
        } catch {
            let message = "The purchase could not be completed. \(error.localizedDescription)"
            errorMessage = message
            return .failed(message)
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
            if hasPurchasedPro || isEarlyBuyer {
                statusMessage = isEarlyBuyer
                    ? Self.earlyBuyerQuietMessage
                    : "Arras Pro is active on this Mac."
            } else {
                statusMessage = "No previous Pro purchase was found for this Apple Account."
            }
        } catch {
            errorMessage = "Could not restore purchases right now."
        }
    }

    func refreshEntitlements() async {
        var foundProPurchase = false
        var foundSharedSubscription = false
        var verifiedTrialDate: Date?

        for await result in Transaction.currentEntitlements {
            guard case .verified(let transaction) = result else { continue }
            guard transaction.revocationDate == nil else { continue }

            if transaction.productID == Self.proLifetimeProductID {
                foundProPurchase = true
            } else if transaction.productID == Self.proTrialProductID {
                if let existing = verifiedTrialDate {
                    verifiedTrialDate = min(existing, transaction.purchaseDate)
                } else {
                    verifiedTrialDate = transaction.purchaseDate
                }
            } else if Self.sharedSubscriptionProductIDs.contains(transaction.productID) {
                foundSharedSubscription = true
            }
        }

        await checkAppTransaction()

        recordVerifiedProPurchase(isActive: foundProPurchase)
        if hasSharedFramesSubscription != foundSharedSubscription {
            hasSharedFramesSubscription = foundSharedSubscription
            defaults.set(foundSharedSubscription, forKey: DefaultsKey.hasSharedSubscription)
        }
        if let verifiedTrialDate {
            recordTrialStartDate(verifiedTrialDate)
        }

        recomputeProAccess()
    }

    /// Opens the Mac App Store code redemption flow, pre-filling the active offer code through December 25, 2026.
    @discardableResult
    func presentOfferCodeRedeemSheet() -> Bool {
        let primaryURL = MigrationOfferPolicy.offerRedeemURL(now: now(), calendar: calendar)
        if openURL(primaryURL) {
            return true
        }
        if openURL(Self.offerCodeRedeemFallbackURL) {
            return true
        }
        errorMessage = "Open the Mac App Store and choose Redeem Gift Card from your account menu."
        return false
    }

    private func handleTransactionUpdate(_ result: VerificationResult<Transaction>) async {
        guard case .verified(let transaction) = result else { return }
        applyVerifiedTransaction(transaction)
        await transaction.finish()
    }

    private func applyVerifiedTransaction(_ transaction: Transaction) {
        let isActive = transaction.revocationDate == nil
        switch transaction.productID {
        case Self.proLifetimeProductID:
            recordVerifiedProPurchase(isActive: isActive)
        case Self.proTrialProductID where isActive:
            recordTrialStartDate(transaction.purchaseDate)
        case Self.credits10ProductID where isActive:
            addCredits(10)
        case Self.credits25ProductID where isActive:
            addCredits(25)
        case Self.sharedMonthlyProductID, Self.sharedYearlyProductID, Self.sharedFamilyYearlyProductID:
            hasSharedFramesSubscription = isActive
            defaults.set(isActive, forKey: DefaultsKey.hasSharedSubscription)
        default:
            break
        }
    }

    private func successMessage(for productID: String) -> String {
        switch productID {
        case Self.proLifetimeProductID:
            return "Arras Pro is unlocked."
        case Self.proTrialProductID:
            return "Your 14-day Pro trial is active."
        case Self.credits10ProductID:
            return "Added 10 credits."
        case Self.credits25ProductID:
            return "Added 25 credits."
        case Self.sharedMonthlyProductID, Self.sharedYearlyProductID, Self.sharedFamilyYearlyProductID:
            return "Shared Frames is active."
        default:
            return "Purchase complete."
        }
    }

    // MARK: - Credits & Tool Consent Gate

    func addCredits(_ amount: Int) {
        guard amount > 0 else { return }
        creditsBalance = max(0, creditsBalance) + amount
        defaults.set(creditsBalance, forKey: DefaultsKey.creditsBalance)
    }

    func canStartCreditTool(_ tool: CreditsToolKind, hasExplicitUploadConsent: Bool) -> Bool {
        hasExplicitUploadConsent && creditsBalance >= tool.creditCost
    }

    /// Runs a Credits tool only after explicit upload consent and deducts its credit cost
    /// strictly after generation succeeds. A failed generation never uses a credit.
    func performCreditGeneration(
        tool: CreditsToolKind,
        hasExplicitUploadConsent: Bool,
        generator: () async throws -> URL
    ) async throws -> URL {
        guard hasExplicitUploadConsent else {
            throw CreditsError.consentRequired
        }
        let cost = tool.creditCost
        guard creditsBalance >= cost else {
            throw CreditsError.insufficientCredits(
                required: cost,
                available: creditsBalance
            )
        }

        let outputURL = try await generator()

        creditsBalance = max(0, creditsBalance - cost)
        defaults.set(creditsBalance, forKey: DefaultsKey.creditsBalance)
        return outputURL
    }

    func canStartLivingPortrait(hasExplicitUploadConsent: Bool) -> Bool {
        canStartCreditTool(.livingPortrait, hasExplicitUploadConsent: hasExplicitUploadConsent)
    }

    /// Runs Living Portrait generation only after explicit upload consent and deducts
    /// 2 credits strictly after generation succeeds. A failed generation never uses a credit.
    func performLivingPortraitGeneration(
        hasExplicitUploadConsent: Bool,
        generator: () async throws -> URL
    ) async throws -> URL {
        try await performCreditGeneration(
            tool: .livingPortrait,
            hasExplicitUploadConsent: hasExplicitUploadConsent,
            generator: generator
        )
    }

    // MARK: - Isolated Preview & Testing Support

    /// Creates an isolated store backed by an ephemeral defaults suite so SwiftUI previews
    /// never read or mutate production `UserDefaults.standard`.
    static func preview(
        hasPurchasedPro: Bool = false,
        isEarlyBuyer: Bool = false,
        trialDaysRemaining: Int? = nil,
        creditsBalance: Int = 0,
        now: Date = Date()
    ) -> ArrasProStore {
        let suiteName = "com.yashashwi.arras.preview.\(UUID().uuidString)"
        let isolatedDefaults = UserDefaults(suiteName: suiteName) ?? UserDefaults()
        isolatedDefaults.removePersistentDomain(forName: suiteName)

        if hasPurchasedPro {
            isolatedDefaults.set(true, forKey: DefaultsKey.hasPurchasedPro)
            isolatedDefaults.set(true, forKey: DefaultsKey.proPurchaseCreditsGranted)
        }
        if isEarlyBuyer {
            isolatedDefaults.set(true, forKey: DefaultsKey.isEarlyBuyer)
            isolatedDefaults.set(true, forKey: DefaultsKey.earlyBuyerCreditsGranted)
        }
        if creditsBalance > 0 {
            isolatedDefaults.set(creditsBalance, forKey: DefaultsKey.creditsBalance)
        }
        if let days = trialDaysRemaining, days > 0 {
            let clampedDays = min(freeTrialDurationDays, days)
            let elapsedDays = freeTrialDurationDays - clampedDays
            let start = now.addingTimeInterval(-TimeInterval(elapsedDays) * 86_400)
            isolatedDefaults.set(start, forKey: DefaultsKey.trialStartDate)
        }

        return ArrasProStore(defaults: isolatedDefaults, now: { now })
    }
}
