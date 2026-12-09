import AppKit
import Foundation

/// Coordinates Pro automatic desktop setup switching driven by system appearance,
/// daytime/evening schedules, and macOS Focus Filters.
///
/// Strictly gated on Pro access: when unlicensed, no automatic switching runs and
/// all KVO observations, wake observers, and transition timers stay torn down.
@MainActor
final class SetupAutomationController: ObservableObject {
    // MARK: - Singleton

    static let shared: SetupAutomationController = {
        let controller = SetupAutomationController()
        controller.activateSetupHandler = { setupID in
            guard let manager = AppDelegate.current?.manager else { return false }
            do {
                try manager.activateDesktopSetup(setupID)
                return true
            } catch {
                return false
            }
        }
        controller.restorePreviousSetupHandler = {
            guard let manager = AppDelegate.current?.manager else { return false }
            do {
                try manager.activateDesktopSetup(nil)
                return true
            } catch {
                return false
            }
        }
        controller.applyDecorationHandler = { kind in
            DesktopDecorationsController.shared.setActiveDecoration(kind)
        }
        controller.currentDecorationProvider = {
            DesktopDecorationsController.shared.activeDecoration
        }
        return controller
    }()

    // MARK: - Persistence Keys

    nonisolated static let configurationDefaultsKey = "arras.pro.setupAutomation"

    // MARK: - Published State

    @Published var configuration: SetupAutomationConfiguration {
        didSet {
            guard configuration != oldValue else { return }
            persistConfiguration()
            if !configuration.hasActiveRule && activeFocusSetupID == nil {
                lastAutomaticallyAppliedSetupID = nil
            }
            reconcileObserversAndTimers()
            if hasProAccessProvider() {
                evaluateAndApply()
            }
        }
    }

    @Published private(set) var activeFocusSetupID: UUID?
    @Published private(set) var activeFocusDecoration: DesktopDecorationKind?
    @Published private(set) var lastAutomaticallyAppliedSetupID: UUID?

    // MARK: - Injectable Callbacks

    var activateSetupHandler: (@MainActor (UUID) -> Bool)?
    var applyDecorationHandler: (@MainActor (DesktopDecorationKind) -> Void)?
    var restorePreviousSetupHandler: (@MainActor () -> Bool)?
    var currentDecorationProvider: (@MainActor () -> DesktopDecorationKind)?
    var currentAppearanceProvider: @MainActor () -> SetupAppearanceCondition

    // MARK: - Runtime Inspection

    var hasProAccess: Bool { hasProAccessProvider() }
    var isFocusFilterActive: Bool { activeFocusSetupID != nil || activeFocusDecoration != nil }
    var hasAppearanceObserver: Bool { appearanceObservation != nil }
    var hasScheduledTimeTransition: Bool { transitionTimer != nil }
    var hasWakeObserver: Bool { wakeObserver != nil }
    private(set) var nextScheduledTransitionDate: Date?

    // MARK: - Dependencies & Observers

    private let defaults: UserDefaults
    private let hasProAccessProvider: @MainActor () -> Bool
    private let now: () -> Date
    private let calendar: Calendar

    private var preFocusSetupID: UUID?
    private var preFocusDecoration: DesktopDecorationKind?

    nonisolated(unsafe) private var appearanceObservation: NSKeyValueObservation?
    nonisolated(unsafe) private var transitionTimer: Timer?
    nonisolated(unsafe) private var wakeObserver: NSObjectProtocol?

    // MARK: - Initialization

    init(
        defaults: UserDefaults = .standard,
        hasProAccessProvider: (@MainActor () -> Bool)? = nil,
        currentAppearanceProvider: (@MainActor () -> SetupAppearanceCondition)? = nil,
        now: @escaping () -> Date = Date.init,
        calendar: Calendar = .current
    ) {
        self.defaults = defaults
        self.hasProAccessProvider = hasProAccessProvider ?? { ArrasProStore.shared.hasProAccess }
        self.currentAppearanceProvider = currentAppearanceProvider ?? {
            SetupAutomationController.appearanceCondition(for: NSApp?.effectiveAppearance)
        }
        self.now = now
        self.calendar = calendar
        self.configuration = Self.loadConfiguration(from: defaults)

        reconcileObserversAndTimers()
    }

    deinit {
        appearanceObservation?.invalidate()
        transitionTimer?.invalidate()
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
        }
    }

    // MARK: - Pro Access Lifecycle

    /// Starts or tears down all automation observers and timers when Pro access changes.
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

    /// Stops all appearance observations, wake observers, and scheduled transition timers.
    func teardownObserversAndTimers() {
        stopAppearanceObserver()
        stopTimeTransitionMonitoring()
    }

    /// Records a manual setup switch so automation does not redundantly re-activate the same setup.
    func noteManualSetupActivation(_ setupID: UUID?) {
        lastAutomaticallyAppliedSetupID = setupID
    }

    // MARK: - Rule Evaluation & Precedence

    /// Resolves the setup ID that should currently be active.
    ///
    /// Precedence order:
    /// 1. Active macOS Focus Filter override
    /// 2. Daytime / Evening time-of-day rule (when enabled and mapped for the current window)
    /// 3. System Appearance rule (when enabled and mapped for the current appearance)
    func resolveTargetSetupID(
        at date: Date? = nil,
        appearance: SetupAppearanceCondition? = nil
    ) -> UUID? {
        if let activeFocusSetupID {
            return activeFocusSetupID
        }

        let resolvedDate = date ?? now()
        if configuration.timeRulesEnabled {
            let window = Self.currentTimeWindow(
                at: resolvedDate,
                config: configuration,
                calendar: calendar
            )
            switch window {
            case .daytime:
                if let daytimeSetupID = configuration.daytimeSetupID {
                    return daytimeSetupID
                }
            case .evening:
                if let eveningSetupID = configuration.eveningSetupID {
                    return eveningSetupID
                }
            }
        }

        let resolvedAppearance = appearance ?? currentAppearanceProvider()
        if configuration.appearanceRulesEnabled {
            switch resolvedAppearance {
            case .light:
                if let lightModeSetupID = configuration.lightModeSetupID {
                    return lightModeSetupID
                }
            case .dark:
                if let darkModeSetupID = configuration.darkModeSetupID {
                    return darkModeSetupID
                }
            }
        }

        return nil
    }

    /// Evaluates active automation rules and applies the resolved setup if it differs from the
    /// last automatically applied setup. Never runs when Pro access is unavailable.
    @discardableResult
    func evaluateAndApply() -> Bool {
        guard hasProAccessProvider() else { return false }
        guard let targetID = resolveTargetSetupID() else { return false }
        return applySetupIfNeeded(targetID)
    }

    // MARK: - Focus Filter Override

    /// Applies or clears a macOS Focus Filter override.
    ///
    /// When Pro access is inactive, calls are ignored. While a Focus setup override is active,
    /// lower-priority appearance and time-of-day switches are suspended. Passing `nil` for both
    /// parameters clears the Focus override and re-evaluates automation rules (or restores the
    /// prior setup cleanly).
    func applyFocusFilter(setupID: UUID?, decoration: DesktopDecorationKind?) {
        guard hasProAccessProvider() else { return }

        if setupID == nil && decoration == nil {
            clearFocusFilterAndRestore()
            return
        }

        if let setupID {
            if activeFocusSetupID == nil && preFocusSetupID == nil {
                preFocusSetupID = lastAutomaticallyAppliedSetupID
            }
            activeFocusSetupID = setupID
            _ = applySetupIfNeeded(setupID)
        } else if activeFocusSetupID != nil {
            let priorSetupID = preFocusSetupID
            activeFocusSetupID = nil
            preFocusSetupID = nil
            restoreSetupAfterFocusCleared(priorSetupID: priorSetupID, hadFocusSetup: true)
        }

        if let decoration {
            if activeFocusDecoration == nil && preFocusDecoration == nil {
                preFocusDecoration = currentDecorationProvider?()
            }
            activeFocusDecoration = decoration
            applyDecorationHandler?(decoration)
        } else if activeFocusDecoration != nil {
            let priorDecoration = preFocusDecoration
            activeFocusDecoration = nil
            preFocusDecoration = nil
            if let priorDecoration {
                applyDecorationHandler?(priorDecoration)
            }
        }
    }

    private func clearFocusFilterAndRestore() {
        let hadFocusSetup = activeFocusSetupID != nil
        let priorSetupID = preFocusSetupID
        let priorDecoration = preFocusDecoration

        activeFocusSetupID = nil
        activeFocusDecoration = nil
        preFocusSetupID = nil
        preFocusDecoration = nil

        if let priorDecoration {
            applyDecorationHandler?(priorDecoration)
        }

        restoreSetupAfterFocusCleared(priorSetupID: priorSetupID, hadFocusSetup: hadFocusSetup)
    }

    private func restoreSetupAfterFocusCleared(priorSetupID: UUID?, hadFocusSetup: Bool) {
        if let ruleTarget = resolveTargetSetupID() {
            _ = applySetupIfNeeded(ruleTarget)
        } else if let priorSetupID {
            _ = applySetupIfNeeded(priorSetupID)
        } else if hadFocusSetup, restorePreviousSetupHandler?() == true {
            lastAutomaticallyAppliedSetupID = nil
        }
    }

    @discardableResult
    private func applySetupIfNeeded(_ targetID: UUID) -> Bool {
        guard targetID != lastAutomaticallyAppliedSetupID else { return false }
        guard activateSetupHandler?(targetID) == true else { return false }
        lastAutomaticallyAppliedSetupID = targetID
        return true
    }

    // MARK: - Pure Time-of-Day Helpers

    /// Returns whether `date` falls inside the configured daytime or evening window.
    /// Handles both normal (`daytimeStartMinutes < eveningStartMinutes`) and
    /// midnight-wrapping (`daytimeStartMinutes > eveningStartMinutes`) schedules.
    nonisolated static func currentTimeWindow(
        at date: Date,
        config: SetupAutomationConfiguration,
        calendar: Calendar = .current
    ) -> SetupTimeWindowKind {
        let dayStart = min(1439, max(0, config.daytimeStartMinutes))
        let eveStart = min(1439, max(0, config.eveningStartMinutes))
        if dayStart == eveStart {
            return .daytime
        }

        let components = calendar.dateComponents([.hour, .minute], from: date)
        let minutes = (components.hour ?? 0) * 60 + (components.minute ?? 0)

        if dayStart < eveStart {
            return (minutes >= dayStart && minutes < eveStart) ? .daytime : .evening
        } else {
            return (minutes >= dayStart || minutes < eveStart) ? .daytime : .evening
        }
    }

    /// Returns the next strictly future transition date (`> date`) between daytime and evening,
    /// or `nil` when both boundaries fall on the same minute.
    nonisolated static func nextTransitionDate(
        after date: Date,
        config: SetupAutomationConfiguration,
        calendar: Calendar = .current
    ) -> Date? {
        let dayStart = min(1439, max(0, config.daytimeStartMinutes))
        let eveStart = min(1439, max(0, config.eveningStartMinutes))
        guard dayStart != eveStart else { return nil }

        let daytimeComponents = DateComponents(
            hour: dayStart / 60,
            minute: dayStart % 60,
            second: 0
        )
        let eveningComponents = DateComponents(
            hour: eveStart / 60,
            minute: eveStart % 60,
            second: 0
        )

        let nextDaytime = calendar.nextDate(
            after: date,
            matching: daytimeComponents,
            matchingPolicy: .nextTime
        )
        let nextEvening = calendar.nextDate(
            after: date,
            matching: eveningComponents,
            matchingPolicy: .nextTime
        )

        return [nextDaytime, nextEvening].compactMap { $0 }.min()
    }

    /// Maps an AppKit appearance onto Arras's light or dark automation condition.
    nonisolated static func appearanceCondition(for appearance: NSAppearance?) -> SetupAppearanceCondition {
        guard let appearance else { return .light }
        let darkNames: [NSAppearance.Name] = [
            .darkAqua,
            .vibrantDark,
            .accessibilityHighContrastDarkAqua,
            .accessibilityHighContrastVibrantDark
        ]
        let lightNames: [NSAppearance.Name] = [
            .aqua,
            .vibrantLight,
            .accessibilityHighContrastAqua,
            .accessibilityHighContrastVibrantLight
        ]

        if let best = appearance.bestMatch(from: darkNames + lightNames) {
            return darkNames.contains(best) ? .dark : .light
        }
        return (appearance.name == .darkAqua || appearance.name == .vibrantDark) ? .dark : .light
    }

    // MARK: - Observers & Single-Shot Timer

    private func reconcileObserversAndTimers() {
        guard hasProAccessProvider() else {
            teardownObserversAndTimers()
            return
        }

        if configuration.appearanceRulesEnabled {
            startAppearanceObserver()
        } else {
            stopAppearanceObserver()
        }

        if configuration.timeRulesEnabled {
            startTimeTransitionMonitoring()
        } else {
            stopTimeTransitionMonitoring()
        }
    }

    private func startAppearanceObserver() {
        guard appearanceObservation == nil, let app = NSApp else { return }
        appearanceObservation = app.observe(\.effectiveAppearance, options: [.new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in
                self?.evaluateAndApply()
            }
        }
    }

    private func stopAppearanceObserver() {
        appearanceObservation?.invalidate()
        appearanceObservation = nil
    }

    private func startTimeTransitionMonitoring() {
        if wakeObserver == nil {
            wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didWakeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.handleTimeBoundaryOrWake()
                }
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
    }

    private func scheduleNextTimeTransitionTimer() {
        transitionTimer?.invalidate()
        transitionTimer = nil
        nextScheduledTransitionDate = nil

        guard hasProAccessProvider(), configuration.timeRulesEnabled else { return }

        let current = now()
        guard let nextDate = Self.nextTransitionDate(
            after: current,
            config: configuration,
            calendar: calendar
        ) else {
            return
        }

        let delay = max(1.0, nextDate.timeIntervalSince(current))
        let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleTimeBoundaryOrWake()
            }
        }
        timer.tolerance = min(30.0, delay * 0.02)
        RunLoop.main.add(timer, forMode: .common)
        transitionTimer = timer
        nextScheduledTransitionDate = nextDate
    }

    private func handleTimeBoundaryOrWake() {
        guard hasProAccessProvider(), configuration.timeRulesEnabled else {
            stopTimeTransitionMonitoring()
            return
        }
        evaluateAndApply()
        scheduleNextTimeTransitionTimer()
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
