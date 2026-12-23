import Foundation

// MARK: - Migration Offer Policy

/// Governs the Direct-to-Mac-App-Store transition copy, the January 4, 2027
/// 20%-discount cutoff, and destination URLs across both distributions.
enum MigrationOfferPolicy {
    static let discountCutoffComponents = (year: 2027, month: 1, day: 4)
    /// The cutoff as shown to people. Keep in step with `discountCutoffComponents`.
    static let discountDeadlineText = "January 4"
    static let moveMenuItemTitle = "Move to App Store…"
    static let waitingForInstallMessage = "Get or update Arras on the App Store page that just opened. When you open it, your widgets are sent to it automatically. Keep this app running until then."

    /// Single Mac App Store offer code for early direct-edition users (20% off Arras Pro,
    /// configured in App Store Connect to expire at the end of January 4, 2027).
    static let earlyUserOfferCode = "ARRASEARLY20"
    static let appStoreAdamID = "6824271927"

    /// Set in the App Store edition once a direct library has been brought over on this Mac.
    static let movedFromDirectKey = "arras.migration.movedFromDirect"

    /// Local handoff URL handled by the Mac App Store edition to open its import sheet directly.
    static let appStoreMigrateURL = URL(string: "\(Constants.appStoreMigrationURLScheme)://migrate")!

    // MARK: - Discount Cutoff

    /// Returns `true` through the end of January 4, 2027 in the given calendar,
    /// and `false` from January 5, 2027 onward.
    static func isDiscountActive(now: Date = Date(), calendar: Calendar = .current) -> Bool {
        // The offer ends on a Gregorian date, whatever calendar the person uses.
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        let components = gregorian.dateComponents([.year, .month, .day], from: now)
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

    /// Returns the offer code strictly while the discount is active, and `nil` from January 5, 2027 onward.
    static func activeOfferCode(now: Date = Date(), calendar: Calendar = .current) -> String? {
        isDiscountActive(now: now, calendar: calendar) ? earlyUserOfferCode : nil
    }

    /// Opens the App Store offer-code page, pre-filling the offer code while active. A custom
    /// code can't be typed into the App Store's own redeem screen, so it needs this link.
    static func offerRedeemURL(now: Date = Date(), calendar: Calendar = .current) -> URL {
        if let code = activeOfferCode(now: now, calendar: calendar),
           let url = URL(string: "https://apps.apple.com/redeem?ctx=offercodes&id=\(appStoreAdamID)&code=\(code)") {
            return url
        }
        return URL(string: "https://apps.apple.com/redeem?ctx=offercodes&id=\(appStoreAdamID)")!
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
        return base + "\nThank you for using Arras early: 20% off Arras Pro, until \(discountDeadlineText) only."
    }

    static func farewellPrimaryButtonTitle(now: Date = Date(), calendar: Calendar = .current) -> String {
        isDiscountActive(now: now, calendar: calendar)
            ? "Move & get 20% off"
            : "Move to App Store version"
    }

    /// The listing opened by every move. Its campaign token (`ct=direct-move`) lets App
    /// Analytics count downloads that came from the direct edition, also after the offer ends.
    static let migrationDestinationURL = Constants.appStoreMoveCPPURL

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

    static func directRemovalPrompt(totalItems: Int, skippedItems: Int = 0) -> String {
        let count = max(0, totalItems), skipped = max(0, skippedItems)
        guard skipped == 0 else {
            let moved = count == 1 ? "1 item is" : "\(count) items are"
            let left = skipped == 1 ? "1 item couldn't be read and is" : "\(skipped) items couldn't be read and are"
            return "\(moved) now in Arras from the App Store. \(left) still here, so you may want to keep this version for now."
        }
        guard count > 0 else {
            return "Your library is now in Arras from the App Store. Remove the old version?"
        }
        guard count > 1 else { return "Your widget is now in Arras from the App Store. Remove the old version?" }
        return "All \(count) items are now in Arras from the App Store. Remove the old version?"
    }

    // MARK: - Store Import Results

    static let importFailureHeadline = "Your previous library couldn't be read. Nothing was changed."

    static func skippedItemsSummary(count: Int) -> String {
        count == 1
            ? "1 item couldn't be read, so it was left in your previous Arras."
            : "\(count) items couldn't be read, so they were left in your previous Arras."
    }
}
