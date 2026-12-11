import AppKit
import Foundation

/// Coordinates Pro automatic desktop setup switching driven by system appearance,
/// daytime/evening schedules, and macOS Focus Filters.
/// Strictly gated on Pro access: when unlicensed, observers and timers remain torn down.
@MainActor
final class SetupAutomationController: ObservableObject {
    // MARK: - Singleton & Keys

    static let shared: SetupAutomationController = {
        let controller = SetupAutomationController()
        controller.activateSetupHandler = { id in
            guard let manager = AppDelegate.current?.manager else { return false }
            return (try? manager.activateDesktopSetup(id)) != nil
        }
        controller.restorePreviousSetupHandler = {
            guard let manager = AppDelegate.current?.manager else { return false }
            return (try? manager.activateDesktopSetup(nil)) != nil
        }
        controller.applyDecorationHandler = { DesktopDecorationsController.shared.setActiveDecoration($0) }
        controller.currentDecorationProvider = { DesktopDecorationsController.shared.activeDecoration }
        return controller
    }()

    nonisolated static let configurationDefaultsKey = "arras.pro.setupAutomation"

    // MARK: - Published State & Callbacks

    @Published var configuration: SetupAutomationConfiguration {
        didSet {
            guard configuration != oldValue else { return }
            persistConfiguration()
            if !configuration.hasActiveRule && activeFocusSetupID == nil { lastAutomaticallyAppliedSetupID = nil }
            reconcileObserversAndTimers()
            if hasProAccessProvider() { evaluateAndApply() }
        }
    }

    @Published private(set) var activeFocusSetupID: UUID?
    @Published private(set) var activeFocusDecoration: DesktopDecorationKind?
    @Published private(set) var lastAutomaticallyAppliedSetupID: UUID?

    var activateSetupHandler: (@MainActor (UUID) -> Bool)?
    var applyDecorationHandler: (@MainActor (DesktopDecorationKind) -> Void)?
    var restorePreviousSetupHandler: (@MainActor () -> Bool)?
    var currentDecorationProvider: (@MainActor () -> DesktopDecorationKind)?
    var currentAppearanceProvider: @MainActor () -> SetupAppearanceCondition

    // MARK: - Runtime Inspection & Dependencies

    var hasProAccess: Bool { hasProAccessProvider() }
    var isFocusFilterActive: Bool { activeFocusSetupID != nil || activeFocusDecoration != nil }
    var hasAppearanceObserver: Bool { appearanceObservation != nil }
    var hasScheduledTimeTransition: Bool { transitionTimer != nil }
    var hasWakeObserver: Bool { wakeObserver != nil }
    var hasTimeZoneObserver: Bool { timeZoneObserver != nil }
    var hasSystemClockObserver: Bool { systemClockObserver != nil }
    private(set) var nextScheduledTransitionDate: Date?

    private let defaults: UserDefaults
    private let hasProAccessProvider: @MainActor () -> Bool
    private let now: () -> Date
    private let calendar: Calendar
    private var preFocusSetupID: UUID?
    private var preFocusDecoration: DesktopDecorationKind?

    nonisolated(unsafe) private var appearanceObservation: NSKeyValueObservation?
    nonisolated(unsafe) private var transitionTimer: Timer?
    nonisolated(unsafe) private var wakeObserver: NSObjectProtocol?
    nonisolated(unsafe) private var timeZoneObserver: NSObjectProtocol?
    nonisolated(unsafe) private var systemClockObserver: NSObjectProtocol?

    private nonisolated static let darkAppearanceNames: [NSAppearance.Name] = [
        .darkAqua, .vibrantDark, .accessibilityHighContrastDarkAqua, .accessibilityHighContrastVibrantDark
    ]
    private nonisolated static let allAppearanceNames: [NSAppearance.Name] = darkAppearanceNames + [
        .aqua, .vibrantLight, .accessibilityHighContrastAqua, .accessibilityHighContrastVibrantLight
    ]

    // MARK: - Lifecycle

    init(
        defaults: UserDefaults = .standard,
        hasProAccessProvider: (@MainActor () -> Bool)? = nil,
        currentAppearanceProvider: (@MainActor () -> SetupAppearanceCondition)? = nil,
        now: @escaping () -> Date = Date.init,
        calendar: Calendar = .autoupdatingCurrent
    ) {
        self.defaults = defaults
        self.hasProAccessProvider = hasProAccessProvider ?? { ArrasProStore.shared.hasAccess(to: .feature(.smartSetups)) }
        self.currentAppearanceProvider = currentAppearanceProvider ?? { Self.appearanceCondition(for: NSApp?.effectiveAppearance) }
        self.now = now
        self.calendar = calendar
        self.configuration = Self.loadConfiguration(from: defaults)
        reconcileObserversAndTimers()
    }

    deinit {
        appearanceObservation?.invalidate()
        transitionTimer?.invalidate()
        if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
        if let timeZoneObserver { NotificationCenter.default.removeObserver(timeZoneObserver) }
        if let systemClockObserver { NotificationCenter.default.removeObserver(systemClockObserver) }
    }

    func reconcileProAccess() {
        guard hasProAccessProvider() else {
            teardownObserversAndTimers()
            activeFocusSetupID = nil
            activeFocusDecoration = nil
            preFocusSetupID = nil
            preFocusDecoration = nil
            lastAutomaticallyAppliedSetupID = nil
            return
        }
        reconcileObserversAndTimers()
        evaluateAndApply()
    }

    func teardownObserversAndTimers() {
        stopAppearanceObserver()
        stopTimeTransitionMonitoring()
    }

    func noteManualSetupActivation(_ setupID: UUID?) {
        lastAutomaticallyAppliedSetupID = setupID
    }

    // MARK: - Rule Evaluation & Precedence

    /// Precedence: macOS Focus Filter > Daytime/Evening schedule > System Appearance.
    func resolveTargetSetupID(at date: Date? = nil, appearance: SetupAppearanceCondition? = nil) -> UUID? {
        if let activeFocusSetupID { return activeFocusSetupID }
        if configuration.timeRulesEnabled {
            let window = Self.currentTimeWindow(at: date ?? now(), config: configuration, calendar: calendar)
            if let timeTarget = window == .daytime ? configuration.daytimeSetupID : configuration.eveningSetupID { return timeTarget }
        }
        if configuration.appearanceRulesEnabled {
            let resolved = appearance ?? currentAppearanceProvider()
            return resolved == .light ? configuration.lightModeSetupID : configuration.darkModeSetupID
        }
        return nil
    }

    @discardableResult
    func evaluateAndApply() -> Bool {
        guard hasProAccessProvider(), let targetID = resolveTargetSetupID() else { return false }
        return applySetupIfNeeded(targetID)
    }

    // MARK: - Focus Filter Override

    func applyFocusFilter(setupID: UUID?, decoration: DesktopDecorationKind?) {
        guard hasProAccessProvider() else { return }

        let hadFocusSetup = activeFocusSetupID != nil
        let priorSetupID = preFocusSetupID
        let priorDecoration = preFocusDecoration
        let clearingAll = setupID == nil && decoration == nil

        if setupID == nil { activeFocusSetupID = nil; preFocusSetupID = nil }
        if decoration == nil { activeFocusDecoration = nil; preFocusDecoration = nil }

        if let decoration {
            if activeFocusDecoration == nil && preFocusDecoration == nil { preFocusDecoration = currentDecorationProvider?() }
            activeFocusDecoration = decoration
            applyDecorationHandler?(decoration)
        } else if let priorDecoration {
            applyDecorationHandler?(priorDecoration)
        }

        if let setupID {
            if !hadFocusSetup && preFocusSetupID == nil { preFocusSetupID = lastAutomaticallyAppliedSetupID }
            activeFocusSetupID = setupID
            _ = applySetupIfNeeded(setupID)
        } else if hadFocusSetup || clearingAll {
            if let ruleTarget = resolveTargetSetupID() {
                _ = applySetupIfNeeded(ruleTarget)
            } else if let priorSetupID {
                _ = applySetupIfNeeded(priorSetupID)
            } else if hadFocusSetup, restorePreviousSetupHandler?() == true {
                lastAutomaticallyAppliedSetupID = nil
            }
        }
    }

    @discardableResult
    private func applySetupIfNeeded(_ targetID: UUID) -> Bool {
        guard targetID != lastAutomaticallyAppliedSetupID, activateSetupHandler?(targetID) == true else { return false }
        lastAutomaticallyAppliedSetupID = targetID
        return true
    }

    // MARK: - Pure Time-of-Day & Appearance Helpers

    /// Handles both normal (`daytime < evening`) and midnight-wrapping (`daytime > evening`) schedules.
    nonisolated static func currentTimeWindow(
        at date: Date, config: SetupAutomationConfiguration, calendar: Calendar = .current
    ) -> SetupTimeWindowKind {
        let dayStart = AppStoreGraphics.clamp(config.daytimeStartMinutes, min: 0, max: 1439)
        let eveStart = AppStoreGraphics.clamp(config.eveningStartMinutes, min: 0, max: 1439)
        if dayStart == eveStart { return .daytime }

        let c = calendar.dateComponents([.hour, .minute], from: date)
        let minutes = (c.hour ?? 0) * 60 + (c.minute ?? 0)
        let isDaytime = dayStart < eveStart ? (minutes >= dayStart && minutes < eveStart) : (minutes >= dayStart || minutes < eveStart)
        return isDaytime ? .daytime : .evening
    }

    /// Returns the next strictly future transition (`> date`), or `nil` when both boundaries match.
    nonisolated static func nextTransitionDate(
        after date: Date, config: SetupAutomationConfiguration, calendar: Calendar = .current
    ) -> Date? {
        let dayStart = AppStoreGraphics.clamp(config.daytimeStartMinutes, min: 0, max: 1439)
        let eveStart = AppStoreGraphics.clamp(config.eveningStartMinutes, min: 0, max: 1439)
        guard dayStart != eveStart else { return nil }
        return [dayStart, eveStart]
            .compactMap { calendar.nextDate(after: date, matching: DateComponents(hour: $0 / 60, minute: $0 % 60, second: 0), matchingPolicy: .nextTime) }
            .min()
    }

    nonisolated static func appearanceCondition(for appearance: NSAppearance?) -> SetupAppearanceCondition {
        guard let appearance else { return .light }
        if let best = appearance.bestMatch(from: allAppearanceNames) {
            return darkAppearanceNames.contains(best) ? .dark : .light
        }
        return (appearance.name == .darkAqua || appearance.name == .vibrantDark) ? .dark : .light
    }

    // MARK: - Observers & Single-Shot Timer (Zero Polling)

    private func reconcileObserversAndTimers() {
        guard hasProAccessProvider() else { teardownObserversAndTimers(); return }
        configuration.appearanceRulesEnabled ? startAppearanceObserver() : stopAppearanceObserver()
        configuration.timeRulesEnabled ? startTimeTransitionMonitoring() : stopTimeTransitionMonitoring()
    }

    private func startAppearanceObserver() {
        guard appearanceObservation == nil, let app = NSApp else { return }
        appearanceObservation = app.observe(\.effectiveAppearance, options: [.new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in self?.evaluateAndApply() }
        }
    }

    private func stopAppearanceObserver() {
        appearanceObservation?.invalidate()
        appearanceObservation = nil
    }

    private func startTimeTransitionMonitoring() {
        if wakeObserver == nil {
            wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didWakeNotification, object: nil, queue: nil
            ) { [weak self] _ in
                Self.runOnMain { self?.handleTimeBoundaryOrWake() }
            }
        }
        if timeZoneObserver == nil {
            timeZoneObserver = NotificationCenter.default.addObserver(
                forName: .NSSystemTimeZoneDidChange, object: nil, queue: nil
            ) { [weak self] _ in
                Self.runOnMain { self?.handleTimeBoundaryOrWake() }
            }
        }
        if systemClockObserver == nil {
            systemClockObserver = NotificationCenter.default.addObserver(
                forName: .NSSystemClockDidChange, object: nil, queue: nil
            ) { [weak self] _ in
                Self.runOnMain { self?.handleTimeBoundaryOrWake() }
            }
        }
        scheduleNextTimeTransitionTimer()
    }

    private func stopTimeTransitionMonitoring() {
        transitionTimer?.invalidate()
        transitionTimer = nil
        nextScheduledTransitionDate = nil
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
            self.wakeObserver = nil
        }
        if let timeZoneObserver {
            NotificationCenter.default.removeObserver(timeZoneObserver)
            self.timeZoneObserver = nil
        }
        if let systemClockObserver {
            NotificationCenter.default.removeObserver(systemClockObserver)
            self.systemClockObserver = nil
        }
    }

    private func scheduleNextTimeTransitionTimer() {
        transitionTimer?.invalidate()
        transitionTimer = nil
        nextScheduledTransitionDate = nil

        guard hasProAccessProvider(), configuration.timeRulesEnabled else { return }
        let current = now()
        guard let nextDate = Self.nextTransitionDate(after: current, config: configuration, calendar: calendar) else { return }

        let delay = max(1.0, nextDate.timeIntervalSince(current))
        let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            Self.runOnMain { self?.handleTimeBoundaryOrWake() }
        }
        timer.tolerance = min(30.0, delay * 0.02)
        RunLoop.main.add(timer, forMode: .common)
        transitionTimer = timer
        nextScheduledTransitionDate = nextDate
    }

    private func handleTimeBoundaryOrWake() {
        guard hasProAccessProvider(), configuration.timeRulesEnabled else { stopTimeTransitionMonitoring(); return }
        evaluateAndApply()
        scheduleNextTimeTransitionTimer()
    }

    private nonisolated static func runOnMain(_ work: @escaping @MainActor () -> Void) {
        if Thread.isMainThread {
            MainActor.assumeIsolated(work)
        } else {
            Task { @MainActor in work() }
        }
    }

    // MARK: - Persistence

    private static func loadConfiguration(from defaults: UserDefaults) -> SetupAutomationConfiguration {
        guard let data = defaults.data(forKey: configurationDefaultsKey),
              let decoded = try? JSONDecoder().decode(SetupAutomationConfiguration.self, from: data) else {
            return SetupAutomationConfiguration()
        }
        return decoded
    }

    private func persistConfiguration() {
        guard let data = try? JSONEncoder().encode(configuration) else { return }
        defaults.set(data, forKey: Self.configurationDefaultsKey)
    }
}
