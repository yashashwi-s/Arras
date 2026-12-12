import StoreKit
import SwiftUI
import WidgetKit

// MARK: - Review Prompt

/// Records a day of use and, when `ReviewPromptRule` allows, asks for an App Store rating.
/// A placed widget is read from WidgetKit, so nobody is asked before Arras has done its job.
@MainActor
enum MobileReviewPrompt {
    private static let key = "arras.review.state"

    static func evaluate(_ requestReview: RequestReviewAction, defaults: UserDefaults = .standard,
                         now: Date = Date()) async {
        let saved = defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(ReviewPromptRule.State.self, from: $0) }
        var state = ReviewPromptRule.recording(now, in: saved ?? ReviewPromptRule.State())
        defer { if let data = try? JSONEncoder().encode(state) { defaults.set(data, forKey: key) } }

        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        guard ReviewPromptRule.shouldAsk(state, hasPlacedWidget: await hasPlacedWidget(), version: version, now: now) else {
            return
        }
        requestReview()
        state = ReviewPromptRule.asked(state, version: version, now: now)
    }

    /// The completion-handler form, because the async one needs iOS 18.
    private static func hasPlacedWidget() async -> Bool {
        await withCheckedContinuation { continuation in
            WidgetCenter.shared.getCurrentConfigurations { result in
                continuation.resume(returning: !((try? result.get()) ?? []).isEmpty)
            }
        }
    }
}
