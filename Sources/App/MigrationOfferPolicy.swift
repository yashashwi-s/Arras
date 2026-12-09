import Foundation

// MARK: - Migration Offer Policy

/// Governs the Direct-to-Mac-App-Store transition copy, the December 25, 2026
/// 20%-discount cutoff, and destination URLs across both distributions.
enum MigrationOfferPolicy {
    static let discountCutoffComponents = (year: 2026, month: 12, day: 25)
    static let moveMenuItemTitle = "Move to App Store…"
    static let partialFailureHeadline = "Some items didn't move. Nothing was removed."

    /// Single Mac App Store offer code for early direct-edition users (20% off Arras Pro,
    /// configured in App Store Connect to expire at the end of December 25, 2026).
    static let earlyUserOfferCode = "ARRASEARLY20"

    /// Local handoff URL handled by the Mac App Store edition to open its import sheet directly.
    static let appStoreMigrateURL = URL(string: "\(Constants.appStoreMigrationURLScheme)://migrate")!

    // MARK: - Discount Cutoff

    /// Returns `true` through the end of December 25, 2026 in the given calendar,
    /// and `false` from December 26, 2026 onward.
    static func isDiscountActive(now: Date = Date(), calendar: Calendar = .current) -> Bool {
        let components = calendar.dateComponents([.year, .month, .day], from: now)
        guard let year = components.year,
              let month = components.month,
              let day = components.day else {
            return false
        }
        return (year, month, day) <= (
            discountCutoffComponents.year,
            discountCutoffComponents.month,
            discountCutoffComponents.day
        )
    }

    /// Returns the offer code strictly while the discount is active, and `nil` from December 26, 2026 onward.
    static func activeOfferCode(now: Date = Date(), calendar: Calendar = .current) -> String? {
        isDiscountActive(now: now, calendar: calendar) ? earlyUserOfferCode : nil
    }

    /// Opens the Mac App Store code redemption page, pre-filling the offer code while active.
    static func offerRedeemURL(now: Date = Date(), calendar: Calendar = .current) -> URL {
        if let code = activeOfferCode(now: now, calendar: calendar),
           let url = URL(string: "macappstores://apps.apple.com/redeem?code=\(code)") {
            return url
        }
        return URL(string: "macappstores://apps.apple.com/redeem")!
    }

    // MARK: - Direct Farewell Copy

    static func farewellBody(now: Date = Date(), calendar: Calendar = .current) -> String {
        let base = """
        Arras has moved to the Mac App Store, and it's free there.
        This version won't get any more updates. Your widgets come with you in one click.
        """
        guard isDiscountActive(now: now, calendar: calendar) else {
            return base
        }
        return base + "\nThank you for using Arras early: 20% off Arras Pro, until December 25 only."
    }

    static func farewellPrimaryButtonTitle(now: Date = Date(), calendar: Calendar = .current) -> String {
        isDiscountActive(now: now, calendar: calendar)
            ? "Move & get 20% off"
            : "Move to App Store version"
    }

    /// Returns the custom App Store product page while the early-user discount is active,
    /// and the clean App Store listing URL once the offer expires on December 26, 2026.
    static func migrationDestinationURL(now: Date = Date(), calendar: Calendar = .current) -> URL {
        isDiscountActive(now: now, calendar: calendar)
            ? Constants.appStoreMoveCPPURL
            : Constants.appStoreBaseURL
    }

    // MARK: - Migration Prompts

    static func migrationSummaryPrompt(widgets: Int, collages: Int, slideshows: Int) -> String {
        var parts: [String] = []
        let safeWidgets = max(0, widgets)
        let safeCollages = max(0, collages)
        let safeSlideshows = max(0, slideshows)

        if safeWidgets > 0 {
            parts.append("\(safeWidgets) \(safeWidgets == 1 ? "widget" : "widgets")")
        }
        if safeCollages > 0 {
            parts.append("\(safeCollages) \(safeCollages == 1 ? "collage" : "collages")")
        }
        if safeSlideshows > 0 {
            parts.append("\(safeSlideshows) \(safeSlideshows == 1 ? "slideshow" : "slideshows")")
        }

        let summary: String
        switch parts.count {
        case 0:
            summary = "your library"
        case 1:
            summary = parts[0]
        case 2:
            summary = "\(parts[0]) and \(parts[1])"
        default:
            summary = parts.dropLast().joined(separator: ", ") + " and " + parts[parts.count - 1]
        }

        return "Bring over \(summary) from your previous Arras?"
    }

    static func directRemovalPrompt(totalItems: Int) -> String {
        let count = max(0, totalItems)
        guard count > 0 else {
            return "Your library is now in Arras from the App Store. Remove the old version? A backup of your old library is saved in Documents."
        }
        let verb = count == 1 ? "item is" : "items are"
        return "All \(count) \(verb) now in Arras from the App Store. Remove the old version? A backup of your old library is saved in Documents."
    }
}
