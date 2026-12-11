import AppKit

struct Constants {
    static let appName = "Arras"
    static let appStoreListingName = "Arras: Desktop Photo Widgets"
    static let appStoreSubtitle = "Collages, slideshows & frames"
    static let websiteURL = URL(string: "https://tryarras.tech/")!
    static let developerWebsiteURL = URL(string: "https://yashashwi.me/")!
    static let repositoryURL = URL(string: "https://github.com/yashashwi-s/Arras")!

    static let directBundleIdentifier = "com.yashashwi.tableau"
    static let appStoreBundleIdentifier = "com.yashashwi.arras.appstore"
    static let appStoreMigrationURLScheme = "arras-store"

    /// Custom App Store Product Page URLs (App Store Connect CPP identifiers configured per campaign).
    static let appStoreBaseURL = URL(string: "https://apps.apple.com/app/id6824271927")!
    static let appStoreMoveCPPURL = URL(string: "https://apps.apple.com/app/id6824271927?ppid=move-from-direct&pt=129614402&ct=direct-move&mt=12")!
    static let appStoreRedditCPPURL = URL(string: "https://apps.apple.com/app/id6824271927?ppid=reddit-googly-snow&pt=129614402&ct=reddit&mt=12")!
    static let appStoreWebsiteCPPURL = URL(string: "https://apps.apple.com/app/id6824271927?ppid=website-uncropped&pt=129614402&ct=website&mt=12")!

    #if ARRAS_APP_STORE
    static let appStoreReviewURL = URL(string: "https://apps.apple.com/app/id6824271927?action=write-review")!
    #else
    static let supportPurchaseURL = appStoreMoveCPPURL
    #endif

    /// Keep the SwiftUI root, its tab content, and the AppKit window constraint aligned so the
    /// window cannot be resized below the layout's actual minimum.
    /// The App Store edition has a fourth (Decorations) tab; below this width the
    /// title-bar tabs collapse into an overflow chevron and the wordmark is covered.
    #if ARRAS_APP_STORE
    static let settingsMinimumWidth: CGFloat = 640
    #else
    static let settingsMinimumWidth: CGFloat = 460
    #endif
    static let settingsMinimumHeight: CGFloat = 480

    /// First-open size: wide enough for every tab and the decorations grid, tall
    /// enough that the Photos list and Preferences sections do not open cramped.
    #if ARRAS_APP_STORE
    static let settingsDefaultSize = CGSize(width: 720, height: 720)
    #else
    static let settingsDefaultSize = CGSize(width: 520, height: 640)
    #endif

    /// Sheets attach below the Settings title bar. Their scrollable body must
    /// shrink before their footer runs under the Dock on a short display.
    @MainActor
    static func editorHeight(_ preferred: CGFloat) -> CGFloat {
        let parent = NSApp.keyWindow?.sheetParent ?? NSApp.keyWindow ?? NSApp.mainWindow
        guard let screen = parent?.screen ?? NSScreen.main else { return preferred }
        let top = parent.map { $0.convertToScreen($0.contentLayoutRect).maxY } ?? screen.visibleFrame.maxY
        return editorHeight(preferred, visibleFrame: screen.visibleFrame, parentContentTop: top)
    }

    static func editorHeight(_ preferred: CGFloat, visibleFrame: CGRect, parentContentTop: CGFloat) -> CGFloat {
        let available = min(visibleFrame.height - 140, min(parentContentTop, visibleFrame.maxY) - visibleFrame.minY - 24)
        return min(preferred, max(300, available))
    }

    /// The bundle identifier deliberately still says "tableau". It is what the updater
    /// checks a downloaded build against, and what every UserDefaults key is scoped to —
    /// changing it on a rename would reject the next update and silently reset everyone's
    /// settings. Same reasoning keeps the Application Support directory named PhotoWidget.

    /// Marketing version from the bundle. Read rather than hardcoded so the UI
    /// can never drift from what was actually built.
    static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }
}
