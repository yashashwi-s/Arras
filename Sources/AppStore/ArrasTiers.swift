import Foundation

// MARK: - Purchase Tiers

/// The one-time purchases shared by the Mac App Store edition and the iPhone and iPad app.
/// Both use the same bundle identifier, so a purchase on one device unlocks the others.
/// Kept free of AppKit and UIKit so both platforms compile the same rules.
enum ArrasTier {
    /// Arras Pro: every Pro feature on Mac and iPhone.
    static let proProductID = "com.yashashwi.arras.pro.lifetime"
    /// Pro with Reference: Pro plus Reference boards, and every paid feature on iPad.
    static let proReferenceProductID = "com.yashashwi.arras.pro.reference"
    /// Adds Reference to an existing Arras Pro purchase. Only offered to Pro owners.
    static let referenceUpgradeProductID = "com.yashashwi.arras.pro.reference.upgrade"

    static let allProductIDs: Set<String> = [proProductID, proReferenceProductID, referenceUpgradeProductID]

    /// Prices shown only when the App Store can't be reached. The real, localized price
    /// always comes from StoreKit. All three rise on 25 December 2026, matching the
    /// schedules in App Store Connect.
    static let priceRiseDate = Date(timeIntervalSince1970: 1_798_156_800) // 2026-12-25T00:00:00Z
    static func fallbackProPrice(at date: Date = Date()) -> String { date < priceRiseDate ? "$9.99" : "$12.99" }
    static func fallbackReferencePrice(at date: Date = Date()) -> String { date < priceRiseDate ? "$14.99" : "$19.99" }
    static func fallbackUpgradePrice(at date: Date = Date()) -> String { date < priceRiseDate ? "$4.99" : "$6.99" }
    static var fallbackProPrice: String { fallbackProPrice() }
    static var fallbackReferencePrice: String { fallbackReferencePrice() }
    static var fallbackUpgradePrice: String { fallbackUpgradePrice() }

    /// Arras Pro bought before Reference went on sale includes Reference: those owners
    /// bought "everything" before the tier existed. StoreKit reports purchase dates but
    /// not the app version a purchase was made in, so the 2.6 launch is a fixed date,
    /// set a few days after the expected release so no earlier buyer misses out.
    static let referenceIncludedBefore = Date(timeIntervalSince1970: 1_797_552_000) // 2026-12-18T00:00:00Z

    /// Whether a verified Arras Pro transaction carries Reference. Family Sharing and
    /// restores keep the original purchase date, so they inherit the same answer. Sandbox
    /// purchases never do, so App Review and TestFlight see all three products as sold.
    static func proIncludesReference(originalPurchaseDate: Date, isProduction: Bool) -> Bool {
        isProduction && originalPurchaseDate < referenceIncludedBefore
    }

    /// Anyone who got the app before this instant (2026-12-18T00:00:00Z) bought it, so 2.6
    /// must not be released before it: earlier free downloads would count as paid ones.
    /// The Mac also accepts any original version older than 2.6, which covers people who pay
    /// between this date and the switch to free. iPhone and iPad have only the date, or the
    /// marker the Mac leaves (`EarlyBuyerBridge`).
    static let paidAppCutoff = referenceIncludedBefore

    /// iPhone and iPad: whether the universal purchase's original date shows a paid Mac
    /// purchase. The iOS app did not exist before the cutoff, so an iOS-only download can
    /// never qualify. Sandbox and TestFlight transactions never count.
    static func isEarlyBuyer(originalPurchaseDate: Date, isProduction: Bool) -> Bool {
        isProduction && originalPurchaseDate < paidAppCutoff
    }

    struct Access: Equatable {
        var pro: Bool
        var reference: Bool

        static let none = Access(pro: false, reference: false)
        static let everything = Access(pro: true, reference: true)
    }

    /// What a set of verified, unrevoked purchases unlocks.
    ///
    /// People who bought Arras before it became free keep everything, Reference included,
    /// and so does Arras Pro bought before Reference existed (`proIncludesReference`).
    /// The upgrade adds to Arras Pro and unlocks nothing alone, for example once the Pro
    /// purchase has been refunded or is no longer shared by a family member.
    static func access(owned: Set<String>, proIncludesReference: Bool = false,
                       isEarlyBuyer: Bool = false, isLocalBuild: Bool = false) -> Access {
        if isEarlyBuyer || isLocalBuild { return .everything }
        let ownsPro = owned.contains(proProductID)
        let reference = owned.contains(proReferenceProductID)
            || (ownsPro && (proIncludesReference || owned.contains(referenceUpgradeProductID)))
        return Access(pro: reference || ownsPro, reference: reference)
    }

    /// iPad needs Pro with Reference: an Arras Pro owner's iPad behaves like a free install
    /// until Reference is added, so the paywall there offers only Reference or the upgrade.
    static func padAccess(_ access: Access) -> Access {
        Access(pro: access.reference, reference: access.reference)
    }

    /// The Reference product a person should be offered: the upgrade when they already own
    /// Pro outright, Pro when they hold only the upgrade, otherwise the full tier. Nil when
    /// Reference is already unlocked.
    static func referenceOffer(for access: Access, owned: Set<String>) -> String? {
        guard !access.reference else { return nil }
        if owned.contains(proProductID) { return referenceUpgradeProductID }
        return owned.contains(referenceUpgradeProductID) ? proProductID : proReferenceProductID
    }

    /// Button title for whichever product `referenceOffer` names.
    static func referenceOfferTitle(_ id: String) -> String {
        switch id {
        case referenceUpgradeProductID: return "Add Reference"
        case proProductID: return "Get Arras Pro"
        default: return "Get Pro with Reference"
        }
    }
}
