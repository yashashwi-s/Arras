import Foundation

// MARK: - Review Prompt Rule

/// When the iPhone and iPad app may ask for an App Store rating: only after someone has
/// settled in (Arras opened on three different days and an Arras widget placed), at most
/// once per version and every 90 days. Apple limits the request further. Kept free of
/// UIKit so the Mac tests cover it; the app supplies the facts.
enum ReviewPromptRule {
    static let minimumActiveDays = 3
    static let cooldownDays = 90
    /// Older days don't matter once the minimum is met, so the list stays short.
    private static let rememberedDays = 30

    struct State: Codable, Equatable {
        var activeDays: [String] = []
        var lastVersion: String?
        var lastAsked: Date?
    }

    static func dayKey(_ date: Date, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    /// The state with `date` counted as a day Arras was used.
    static func recording(_ date: Date, in state: State, calendar: Calendar = .current) -> State {
        var next = state
        let key = dayKey(date, calendar: calendar)
        if !next.activeDays.contains(key) {
            next.activeDays = Array((next.activeDays + [key]).sorted().suffix(rememberedDays))
        }
        return next
    }

    static func shouldAsk(_ state: State, hasPlacedWidget: Bool, version: String, now: Date,
                          calendar: Calendar = .current) -> Bool {
        guard hasPlacedWidget, state.activeDays.count >= minimumActiveDays, state.lastVersion != version else {
            return false
        }
        if let last = state.lastAsked,
           (calendar.dateComponents([.day], from: last, to: now).day ?? 0) < cooldownDays {
            return false
        }
        return true
    }

    static func asked(_ state: State, version: String, now: Date) -> State {
        var next = state
        next.lastVersion = version
        next.lastAsked = now
        return next
    }
}
