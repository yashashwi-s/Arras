import StoreKit
import SwiftUI

// MARK: - Store

/// StoreKit 2 purchases for iPhone and iPad. The products are the same ones the Mac App
/// Store edition sells (one bundle identifier), so buying on any device unlocks the others.
/// On iPad, every Pro feature needs Pro with Reference; see `ArrasTier.padAccess`.
@MainActor
final class MobileStore: ObservableObject {
    static let shared = MobileStore()

    enum Outcome: Equatable { case purchased, pending, cancelled, failed }

    @Published private(set) var productsByID: [String: Product] = [:]
    @Published private(set) var owned: Set<String>
    /// The verified Arras Pro purchase predates Reference, so Reference is included.
    @Published private(set) var proIncludesReference: Bool
    /// This Apple Account bought Arras for Mac before it became free; see `EarlyBuyerBridge`.
    @Published private(set) var isEarlyBuyer: Bool
    @Published private(set) var isLoadingProducts = false
    @Published private(set) var isPurchasing = false
    @Published private(set) var isRestoring = false
    @Published var message: String?

    private let defaults: UserDefaults
    private var updates: Task<Void, Never>?
    private let earlyBuyer: EarlyBuyerBridge
    private static let ownedKey = "arras.mobile.ownedProducts"
    private static let proIncludesReferenceKey = "arras.mobile.proIncludesReference"
    private static let earlyBuyerKey = "arras.mobile.isEarlyBuyer"
    /// Counts applied transactions, so a refresh can tell that it has become out of date.
    private var transactionCount = 0

    let isPad: Bool
    /// The purchase that unlocks the paid features on this device.
    var tierName: String { isPad ? "Arras Pro with Reference" : "Arras Pro" }

    init(defaults: UserDefaults = .standard, isPad: Bool = UIDevice.current.userInterfaceIdiom == .pad,
         earlyBuyer: EarlyBuyerBridge? = nil) {
        self.defaults = defaults
        self.isPad = isPad
        let bridge = earlyBuyer ?? EarlyBuyerBridge(defaults: defaults)
        self.earlyBuyer = bridge
        isEarlyBuyer = bridge.hasFoundMarker || defaults.bool(forKey: Self.earlyBuyerKey)
        // The last verified set, so features don't flicker off while StoreKit answers.
        owned = Set(defaults.stringArray(forKey: Self.ownedKey) ?? [])
        proIncludesReference = defaults.bool(forKey: Self.proIncludesReferenceKey)
        #if DEBUG
        // Debug-only override for checking both paywall states in the Simulator:
        // -ArrasMobileAccess pro | reference | legacy-pro | early
        switch defaults.string(forKey: "ArrasMobileAccess") {
        case "pro": owned = [ArrasTier.proProductID]
        case "reference": owned = [ArrasTier.proReferenceProductID]
        case "legacy-pro": owned = [ArrasTier.proProductID]; proIncludesReference = true
        case "early": owned = []; isEarlyBuyer = true
        default: break
        }
        #endif
    }

    // MARK: Access

    /// What this device may use. iPad needs the Reference tier for everything Pro.
    var access: ArrasTier.Access {
        isPad ? ArrasTier.padAccess(purchasedAccess) : purchasedAccess
    }

    /// What the purchases unlock before the iPad rule is applied.
    var purchasedAccess: ArrasTier.Access {
        ArrasTier.access(owned: owned, proIncludesReference: proIncludesReference, isEarlyBuyer: isEarlyBuyer)
    }

    var ownsProPurchase: Bool { owned.contains(ArrasTier.proProductID) }
    var referenceOfferID: String? { ArrasTier.referenceOffer(for: purchasedAccess, owned: owned) }

    /// The App Store's own price, or nil until it has answered. Purchases wait for it, so
    /// nobody sees a price in a currency they won't be charged in.
    func price(_ id: String) -> String? { productsByID[id]?.displayPrice }

    // MARK: StoreKit

    func start() {
        guard updates == nil else { return }
        updates = Task { [weak self] in
            for await update in Transaction.updates {
                guard case .verified(let tx) = update else { continue }
                self?.apply(tx)
                await tx.finish()
                await self?.refresh()
            }
        }
        Task { await refresh(); await loadProducts() }
    }

    func loadProducts() async {
        guard !isLoadingProducts else { return }
        isLoadingProducts = true
        defer { isLoadingProducts = false }
        guard let products = try? await Product.products(for: ArrasTier.allProductIDs) else { return }
        productsByID = Dictionary(products.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
    }

    /// Unlocks a verified purchase straight away; `refresh` then confirms the full picture.
    private func apply(_ tx: StoreKit.Transaction) {
        guard ArrasTier.allProductIDs.contains(tx.productID) else { return }
        transactionCount += 1
        guard tx.revocationDate == nil else { return }
        owned.insert(tx.productID)
        if tx.productID == ArrasTier.proProductID { proIncludesReference = Self.includesReference(tx) }
    }

    private static func includesReference(_ tx: StoreKit.Transaction) -> Bool {
        ArrasTier.proIncludesReference(originalPurchaseDate: tx.originalPurchaseDate,
                                       isProduction: tx.environment == .production)
    }

    /// Reads everything this Apple Account owns. A purchase that completes while this waits
    /// is newer than what was read, so the read is repeated rather than applied.
    func refresh(forceEarlyBuyerCheck: Bool = false) async {
        let started = transactionCount
        var found = Set<String>()
        var includesReference = false
        for await result in Transaction.currentEntitlements {
            guard case .verified(let tx) = result, tx.revocationDate == nil,
                  ArrasTier.allProductIDs.contains(tx.productID) else { continue }
            found.insert(tx.productID)
            if tx.productID == ArrasTier.proProductID {
                includesReference = Self.includesReference(tx)
            }
        }
        #if DEBUG
        if defaults.string(forKey: "ArrasMobileAccess") != nil { return }
        #endif
        guard transactionCount == started else { return await refresh(forceEarlyBuyerCheck: forceEarlyBuyerCheck) }
        owned = found
        proIncludesReference = includesReference
        defaults.set(Array(found).sorted(), forKey: Self.ownedKey)
        defaults.set(includesReference, forKey: Self.proIncludesReferenceKey)

        // Kept once proven: a later launch may be offline or unable to reach iCloud.
        guard !isEarlyBuyer else { return }
        let paidOnMac = await Self.appTransactionShowsEarlyPurchase()
        guard paidOnMac ? true : await earlyBuyer.check(force: forceEarlyBuyerCheck) else { return }
        isEarlyBuyer = true
        defaults.set(true, forKey: Self.earlyBuyerKey)
    }

    /// Anchors StoreKit's confirmation to the active scene where the API exists, so an
    /// iPad with several windows shows it in the one the person tapped.
    private static func purchase(_ product: Product) async throws -> Product.PurchaseResult {
        if #available(iOS 18.2, *), let scene = UIApplication.shared.connectedScenes
            .first(where: { $0.activationState == .foregroundActive }) {
            return try await product.purchase(confirmIn: scene)
        }
        return try await product.purchase()
    }

    /// A universal purchase made while Arras was a paid Mac app can report that date here.
    private static func appTransactionShowsEarlyPurchase() async -> Bool {
        guard case .verified(let app) = try? await AppTransaction.shared else { return false }
        return ArrasTier.isEarlyBuyer(originalPurchaseDate: app.originalPurchaseDate,
                                      isProduction: app.environment == .production)
    }

    @discardableResult
    func purchase(_ id: String) async -> Outcome {
        guard !isPurchasing else { return .cancelled }
        isPurchasing = true
        message = nil
        defer { isPurchasing = false }
        if productsByID[id] == nil { await loadProducts() }
        guard let product = productsByID[id] else {
            message = "The App Store isn’t available right now. Try again later."
            return .failed
        }
        do {
            switch try await Self.purchase(product) {
            case .success(.verified(let tx)):
                apply(tx)
                await tx.finish()
                await refresh()
                return .purchased
            case .success(.unverified):
                message = "Apple couldn’t verify this purchase."
                return .failed
            case .pending:
                message = "The purchase is waiting for approval."
                return .pending
            case .userCancelled: return .cancelled
            @unknown default: return .failed
            }
        } catch {
            message = "The purchase couldn’t be completed."
            return .failed
        }
    }

    func restore() async {
        guard !isRestoring else { return }
        isRestoring = true
        defer { isRestoring = false }
        do {
            try await AppStore.sync()
            await refresh(forceEarlyBuyerCheck: true)
            message = owned.isEmpty && !isEarlyBuyer ? "No Arras purchases were found for this Apple Account." : nil
        } catch {
            message = "Purchases couldn’t be restored right now."
        }
    }
}

// MARK: - Paywall

/// What a purchase unlocks. Each tier has its own page: Arras Pro, and Pro with Reference
/// for artists. iPad shows only the Reference page, because iPad needs that tier.
struct MobilePaywall: View {
    @ObservedObject var store: MobileStore
    @Environment(\.dismiss) private var dismiss
    @State private var page: Page = .pro

    enum Page: String, CaseIterable, Identifiable {
        case pro = "Arras Pro"
        case reference = "Pro with Reference"
        var id: String { rawValue }
    }

    private var shownPage: Page { store.isPad ? .reference : page }

    var body: some View {
        NavigationStack {
            List {
                if !store.isPad {
                    Section {
                        Picker("Plan", selection: $page) {
                            ForEach(Page.allCases) { Text($0.rawValue).tag($0) }
                        }
                        .pickerStyle(.segmented).labelsHidden()
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets())
                    }
                }
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(shownPage.rawValue).font(.title2.weight(.semibold))
                        Text(intro).foregroundStyle(.secondary)
                    }.padding(.vertical, 4)
                }
                switch shownPage {
                case .pro: proFeatures
                case .reference: referenceFeatures
                }
                Section {
                    purchaseRows
                    Button("Restore Purchases") { Task { await store.restore() } }
                        .disabled(store.isRestoring || store.isPurchasing)
                } footer: {
                    Text(store.message ?? scope)
                }
            }
            .navigationTitle("Upgrade").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
            .task { await store.loadProducts() }
            .onAppear { if store.purchasedAccess.pro && !store.purchasedAccess.reference { page = .reference } }
        }
    }

    @ViewBuilder
    private var proFeatures: some View {
        Section("Included") {
            feature("square.on.square", "Dark, Brass and Walnut frames", "Pro looks for photos and widgets.")
            feature("play.rectangle", "Photo Frame", "A full-screen slideshow with a clock, for a docked iPhone.")
            feature("icloud", "iCloud sync", "Photos, looks and notes on iPhone and Mac, in your private iCloud.")
            feature("desktopcomputer", "Arras Pro on Mac", "Decorations, Film Lab, hanging frames and more in Arras for Mac.")
        }
    }

    @ViewBuilder
    private var referenceFeatures: some View {
        Section("Artist tools") {
            feature("pencil.and.ruler", "Reference on iPad", "Value studies, color picking, grids, proportion measuring and drawing classes, beside your drawing app in Split View.")
            feature("rectangle.stack", "Reference boards on Mac", "Float a whole board of references above the app you work in.")
            feature("square.and.arrow.down", "PureRef import on Mac", "Bring the pictures from a .pur file into a board.")
        }
        Section("Arras on iPad") {
            feature("ipad.landscape", "Everything on iPad", "Reference tools, Photo Frame, every Pro look and iCloud sync.")
        }
        Section("Everything in Arras Pro") {
            feature("star.square.on.square", "On iPhone and Mac", "Pro looks, Photo Frame, iCloud sync and every Arras Pro feature on Mac.")
        }
    }

    private var scope: String {
        switch shownPage {
        case .pro: return "One-time purchase. No subscription. Works on iPhone and Mac with the same Apple Account. Paid features on iPad need Pro with Reference."
        case .reference: return "One-time purchase. No subscription. Works on iPhone, iPad and Mac with the same Apple Account."
        }
    }

    @ViewBuilder
    private var purchaseRows: some View {
        let access = store.purchasedAccess
        switch shownPage {
        case .pro:
            if access.pro {
                Label("Arras Pro is unlocked", systemImage: "checkmark.seal.fill")
            } else {
                buy(ArrasTier.proProductID, "Unlock Arras Pro", prominent: true)
            }
        case .reference:
            if let id = store.referenceOfferID {
                buy(id, ArrasTier.referenceOfferTitle(id), prominent: true)
            } else {
                Label(store.proIncludesReference ? "Included with your Arras Pro" : "Unlocked for this Apple Account",
                      systemImage: "checkmark.seal.fill")
            }
        }
    }

    private var intro: String {
        switch shownPage {
        case .pro:
            return store.access.pro ? "Arras Pro is unlocked." : "Every frame, Photo Frame and iCloud sync."
        case .reference:
            if store.referenceOfferID == ArrasTier.proProductID {
                return "You have the Reference upgrade. It works together with Arras Pro, which isn’t on this Apple Account."
            }
            if store.isPad && store.ownsProPurchase && store.referenceOfferID != nil {
                return "You own Arras Pro. On iPad, paid features need Reference too, so you only pay to add it. The upgrade works together with your Arras Pro purchase."
            }
            return "For artists: everything in Arras Pro, plus Reference on iPad and boards on Mac."
        }
    }

    @ViewBuilder
    private func buy(_ id: String, _ title: String, prominent: Bool) -> some View {
        Button {
            Task { if await store.purchase(id) == .purchased { dismiss() } }
        } label: {
            HStack {
                Text(title).fontWeight(prominent ? .semibold : .regular)
                Spacer()
                if store.isPurchasing || (store.isLoadingProducts && store.price(id) == nil) { ProgressView() }
                else if let price = store.price(id) { Text(price).monospacedDigit() }
            }
        }
        .disabled(store.isPurchasing || store.price(id) == nil)
        if store.price(id) == nil && !store.isLoadingProducts {
            Text("The App Store can’t be reached, so nothing can be bought right now.")
                .font(.footnote).foregroundStyle(.secondary)
            Button("Try Again") { Task { await store.loadProducts() } }
        }
    }

    private func feature(_ icon: String, _ title: String, _ detail: String) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(detail).font(.footnote).foregroundStyle(.secondary)
            }
        } icon: { Image(systemName: icon).foregroundStyle(.tint) }
    }
}
