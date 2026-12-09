import AppKit
import XCTest
@testable import Arras

final class SetupAutomationTests: XCTestCase {
    private var suiteName: String!
    private var defaults: UserDefaults!
    private var calendar: Calendar!

    override func setUp() {
        super.setUp()
        suiteName = "com.yashashwi.arras.setupAutomationTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
        calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        suiteName = nil
        calendar = nil
        super.tearDown()
    }

    // MARK: - Helpers

    private func makeUTCDate(
        _ year: Int,
        _ month: Int,
        _ day: Int,
        hour: Int,
        minute: Int = 0,
        second: Int = 0
    ) -> Date {
        calendar.date(from: DateComponents(
            year: year,
            month: month,
            day: day,
            hour: hour,
            minute: minute,
            second: second
        ))!
    }

    // MARK: - Configuration Codable & Minute Clamping

    func testConfigurationCodableRoundTripAndMinuteClamping() throws {
        let lightID = UUID()
        let darkID = UUID()
        let dayID = UUID()
        let eveID = UUID()

        let original = SetupAutomationConfiguration(
            appearanceRulesEnabled: true,
            lightModeSetupID: lightID,
            darkModeSetupID: darkID,
            timeRulesEnabled: true,
            daytimeSetupID: dayID,
            eveningSetupID: eveID,
            daytimeStartMinutes: 8 * 60 + 15,
            eveningStartMinutes: 20 * 60 + 45
        )

        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(SetupAutomationConfiguration.self, from: data)
        XCTAssertEqual(decoded, original)
        XCTAssertTrue(decoded.hasActiveRule)

        // Direct initializer clamping to 0...1439.
        let clampedInit = SetupAutomationConfiguration(
            daytimeStartMinutes: -120,
            eveningStartMinutes: 2500
        )
        XCTAssertEqual(clampedInit.daytimeStartMinutes, 0)
        XCTAssertEqual(clampedInit.eveningStartMinutes, 1439)

        let boundaryInit = SetupAutomationConfiguration(
            daytimeStartMinutes: 0,
            eveningStartMinutes: 1439
        )
        XCTAssertEqual(boundaryInit.daytimeStartMinutes, 0)
        XCTAssertEqual(boundaryInit.eveningStartMinutes, 1439)

        // Decoding out-of-range JSON values clamps to 0...1439.
        let outOfRangeJSON = Data("""
        {
            "appearanceRulesEnabled": true,
            "daytimeStartMinutes": -45,
            "eveningStartMinutes": 1440
        }
        """.utf8)
        let clampedDecoded = try JSONDecoder().decode(SetupAutomationConfiguration.self, from: outOfRangeJSON)
        XCTAssertEqual(clampedDecoded.daytimeStartMinutes, 0)
        XCTAssertEqual(clampedDecoded.eveningStartMinutes, 1439)
        XCTAssertTrue(clampedDecoded.appearanceRulesEnabled)
        XCTAssertFalse(clampedDecoded.timeRulesEnabled)

        // Backward-compatible empty JSON payload uses safe defaults.
        let emptyDecoded = try JSONDecoder().decode(SetupAutomationConfiguration.self, from: Data("{}".utf8))
        XCTAssertFalse(emptyDecoded.appearanceRulesEnabled)
        XCTAssertFalse(emptyDecoded.timeRulesEnabled)
        XCTAssertEqual(emptyDecoded.daytimeStartMinutes, SetupAutomationConfiguration.defaultDaytimeStartMinutes)
        XCTAssertEqual(emptyDecoded.eveningStartMinutes, SetupAutomationConfiguration.defaultEveningStartMinutes)
    }

    @MainActor
    func testControllerPersistsConfigurationInUserDefaults() {
        let lightID = UUID()
        let dayID = UUID()

        let first = SetupAutomationController(
            defaults: defaults,
            hasProAccessProvider: { false },
            calendar: calendar
        )
        first.configuration = SetupAutomationConfiguration(
            appearanceRulesEnabled: true,
            lightModeSetupID: lightID,
            timeRulesEnabled: true,
            daytimeSetupID: dayID,
            daytimeStartMinutes: 6 * 60 + 30,
            eveningStartMinutes: 21 * 60
        )

        XCTAssertNotNil(defaults.data(forKey: SetupAutomationController.configurationDefaultsKey))

        let reloaded = SetupAutomationController(
            defaults: defaults,
            hasProAccessProvider: { false },
            calendar: calendar
        )
        XCTAssertEqual(reloaded.configuration, first.configuration)
    }

    // MARK: - Time Window & Next Transition Date

    func testCurrentTimeWindowAndNextTransitionForNormalSchedule() {
        let config = SetupAutomationConfiguration(
            timeRulesEnabled: true,
            daytimeStartMinutes: 7 * 60,
            eveningStartMinutes: 19 * 60
        )

        // Early morning before daytime start.
        let earlyMorning = makeUTCDate(2026, 12, 10, hour: 6, minute: 59, second: 59)
        XCTAssertEqual(
            SetupAutomationController.currentTimeWindow(at: earlyMorning, config: config, calendar: calendar),
            .evening
        )
        XCTAssertEqual(
            SetupAutomationController.nextTransitionDate(after: earlyMorning, config: config, calendar: calendar),
            makeUTCDate(2026, 12, 10, hour: 7, minute: 0, second: 0)
        )

        // Exact daytime boundary belongs to daytime; next transition is evening today.
        let exactDaytime = makeUTCDate(2026, 12, 10, hour: 7, minute: 0, second: 0)
        XCTAssertEqual(
            SetupAutomationController.currentTimeWindow(at: exactDaytime, config: config, calendar: calendar),
            .daytime
        )
        XCTAssertEqual(
            SetupAutomationController.nextTransitionDate(after: exactDaytime, config: config, calendar: calendar),
            makeUTCDate(2026, 12, 10, hour: 19, minute: 0, second: 0)
        )

        // Mid-afternoon.
        let afternoon = makeUTCDate(2026, 12, 10, hour: 14, minute: 30, second: 0)
        XCTAssertEqual(
            SetupAutomationController.currentTimeWindow(at: afternoon, config: config, calendar: calendar),
            .daytime
        )
        XCTAssertEqual(
            SetupAutomationController.nextTransitionDate(after: afternoon, config: config, calendar: calendar),
            makeUTCDate(2026, 12, 10, hour: 19, minute: 0, second: 0)
        )

        // Exact evening boundary belongs to evening; next transition is daytime tomorrow.
        let exactEvening = makeUTCDate(2026, 12, 10, hour: 19, minute: 0, second: 0)
        XCTAssertEqual(
            SetupAutomationController.currentTimeWindow(at: exactEvening, config: config, calendar: calendar),
            .evening
        )
        XCTAssertEqual(
            SetupAutomationController.nextTransitionDate(after: exactEvening, config: config, calendar: calendar),
            makeUTCDate(2026, 12, 11, hour: 7, minute: 0, second: 0)
        )

        // Late night rolls over to next morning.
        let lateNight = makeUTCDate(2026, 12, 10, hour: 23, minute: 45, second: 0)
        XCTAssertEqual(
            SetupAutomationController.currentTimeWindow(at: lateNight, config: config, calendar: calendar),
            .evening
        )
        XCTAssertEqual(
            SetupAutomationController.nextTransitionDate(after: lateNight, config: config, calendar: calendar),
            makeUTCDate(2026, 12, 11, hour: 7, minute: 0, second: 0)
        )
    }

    func testCurrentTimeWindowAndNextTransitionForInvertedMidnightWrappingSchedule() {
        // Night-shift schedule: daytime runs 20:00 -> 08:00 across midnight; evening runs 08:00 -> 20:00.
        let config = SetupAutomationConfiguration(
            timeRulesEnabled: true,
            daytimeStartMinutes: 20 * 60,
            eveningStartMinutes: 8 * 60
        )

        let midnight = makeUTCDate(2026, 12, 10, hour: 0, minute: 0, second: 0)
        XCTAssertEqual(
            SetupAutomationController.currentTimeWindow(at: midnight, config: config, calendar: calendar),
            .daytime
        )
        XCTAssertEqual(
            SetupAutomationController.nextTransitionDate(after: midnight, config: config, calendar: calendar),
            makeUTCDate(2026, 12, 10, hour: 8, minute: 0, second: 0)
        )

        let beforeEvening = makeUTCDate(2026, 12, 10, hour: 7, minute: 59, second: 59)
        XCTAssertEqual(
            SetupAutomationController.currentTimeWindow(at: beforeEvening, config: config, calendar: calendar),
            .daytime
        )
        XCTAssertEqual(
            SetupAutomationController.nextTransitionDate(after: beforeEvening, config: config, calendar: calendar),
            makeUTCDate(2026, 12, 10, hour: 8, minute: 0, second: 0)
        )

        let exactEvening = makeUTCDate(2026, 12, 10, hour: 8, minute: 0, second: 0)
        XCTAssertEqual(
            SetupAutomationController.currentTimeWindow(at: exactEvening, config: config, calendar: calendar),
            .evening
        )
        XCTAssertEqual(
            SetupAutomationController.nextTransitionDate(after: exactEvening, config: config, calendar: calendar),
            makeUTCDate(2026, 12, 10, hour: 20, minute: 0, second: 0)
        )

        let midday = makeUTCDate(2026, 12, 10, hour: 13, minute: 15, second: 0)
        XCTAssertEqual(
            SetupAutomationController.currentTimeWindow(at: midday, config: config, calendar: calendar),
            .evening
        )
        XCTAssertEqual(
            SetupAutomationController.nextTransitionDate(after: midday, config: config, calendar: calendar),
            makeUTCDate(2026, 12, 10, hour: 20, minute: 0, second: 0)
        )

        let exactDaytime = makeUTCDate(2026, 12, 10, hour: 20, minute: 0, second: 0)
        XCTAssertEqual(
            SetupAutomationController.currentTimeWindow(at: exactDaytime, config: config, calendar: calendar),
            .daytime
        )
        XCTAssertEqual(
            SetupAutomationController.nextTransitionDate(after: exactDaytime, config: config, calendar: calendar),
            makeUTCDate(2026, 12, 11, hour: 8, minute: 0, second: 0)
        )

        let lateEveningWrapped = makeUTCDate(2026, 12, 10, hour: 23, minute: 30, second: 0)
        XCTAssertEqual(
            SetupAutomationController.currentTimeWindow(at: lateEveningWrapped, config: config, calendar: calendar),
            .daytime
        )
        XCTAssertEqual(
            SetupAutomationController.nextTransitionDate(after: lateEveningWrapped, config: config, calendar: calendar),
            makeUTCDate(2026, 12, 11, hour: 8, minute: 0, second: 0)
        )

        // Identical boundaries yield no transition date.
        let equalConfig = SetupAutomationConfiguration(
            timeRulesEnabled: true,
            daytimeStartMinutes: 10 * 60,
            eveningStartMinutes: 10 * 60
        )
        XCTAssertNil(
            SetupAutomationController.nextTransitionDate(after: midday, config: equalConfig, calendar: calendar)
        )
    }

    // MARK: - Precedence (Focus > Time > Appearance)

    @MainActor
    func testResolveTargetSetupIDPrecedence() {
        let focusID = UUID()
        let daytimeID = UUID()
        let eveningID = UUID()
        let lightID = UUID()
        let darkID = UUID()

        let daytimeDate = makeUTCDate(2026, 12, 10, hour: 10, minute: 0)
        let eveningDate = makeUTCDate(2026, 12, 10, hour: 21, minute: 0)

        let controller = SetupAutomationController(
            defaults: defaults,
            hasProAccessProvider: { true },
            currentAppearanceProvider: { .light },
            now: { daytimeDate },
            calendar: calendar
        )
        defer { controller.teardownObserversAndTimers() }

        controller.configuration = SetupAutomationConfiguration(
            appearanceRulesEnabled: true,
            lightModeSetupID: lightID,
            darkModeSetupID: darkID,
            timeRulesEnabled: true,
            daytimeSetupID: daytimeID,
            eveningSetupID: eveningID,
            daytimeStartMinutes: 7 * 60,
            eveningStartMinutes: 19 * 60
        )

        // Time beats appearance when both are enabled and mapped.
        XCTAssertEqual(controller.resolveTargetSetupID(at: daytimeDate, appearance: .light), daytimeID)
        XCTAssertEqual(controller.resolveTargetSetupID(at: eveningDate, appearance: .light), eveningID)

        // Focus beats both time and appearance.
        controller.applyFocusFilter(setupID: focusID, decoration: nil)
        XCTAssertEqual(controller.resolveTargetSetupID(at: daytimeDate, appearance: .light), focusID)
        XCTAssertEqual(controller.resolveTargetSetupID(at: eveningDate, appearance: .dark), focusID)

        // Clearing Focus returns to Time precedence.
        controller.applyFocusFilter(setupID: nil, decoration: nil)
        XCTAssertEqual(controller.resolveTargetSetupID(at: daytimeDate, appearance: .dark), daytimeID)

        // When Time is enabled but unmapped for the current window, fall through to Appearance.
        controller.configuration.daytimeSetupID = nil
        XCTAssertEqual(controller.resolveTargetSetupID(at: daytimeDate, appearance: .light), lightID)
        XCTAssertEqual(controller.resolveTargetSetupID(at: daytimeDate, appearance: .dark), darkID)
        XCTAssertEqual(controller.resolveTargetSetupID(at: eveningDate, appearance: .light), eveningID)

        // When Time is disabled, Appearance wins.
        controller.configuration.daytimeSetupID = daytimeID
        controller.configuration.timeRulesEnabled = false
        XCTAssertEqual(controller.resolveTargetSetupID(at: daytimeDate, appearance: .light), lightID)
        XCTAssertEqual(controller.resolveTargetSetupID(at: daytimeDate, appearance: .dark), darkID)

        // When Appearance is also disabled, resolves to nil.
        controller.configuration.appearanceRulesEnabled = false
        XCTAssertNil(controller.resolveTargetSetupID(at: daytimeDate, appearance: .dark))
    }

    // MARK: - Pro Gating, Deduplication & Focus Suspension

    @MainActor
    func testProGatingBlocksAutomationUntilUnlockedAndDeduplicatesActivations() {
        let lightID = UUID()
        let darkID = UUID()
        let focusID = UUID()

        var hasPro = false
        var currentAppearance: SetupAppearanceCondition = .light
        let currentDate = makeUTCDate(2026, 12, 10, hour: 11, minute: 0)

        var activatedIDs: [UUID] = []
        var appliedDecorations: [DesktopDecorationKind] = []

        let controller = SetupAutomationController(
            defaults: defaults,
            hasProAccessProvider: { hasPro },
            currentAppearanceProvider: { currentAppearance },
            now: { currentDate },
            calendar: calendar
        )
        defer { controller.teardownObserversAndTimers() }

        controller.activateSetupHandler = { id in
            activatedIDs.append(id)
            return true
        }
        controller.applyDecorationHandler = { kind in
            appliedDecorations.append(kind)
        }

        controller.configuration = SetupAutomationConfiguration(
            appearanceRulesEnabled: true,
            lightModeSetupID: lightID,
            darkModeSetupID: darkID,
            timeRulesEnabled: true,
            daytimeSetupID: nil,
            eveningSetupID: darkID,
            daytimeStartMinutes: 7 * 60,
            eveningStartMinutes: 19 * 60
        )

        // While unlicensed: no observers, no timers, evaluateAndApply and Focus filter are ignored.
        XCTAssertFalse(controller.hasAppearanceObserver)
        XCTAssertFalse(controller.hasScheduledTimeTransition)
        XCTAssertFalse(controller.hasWakeObserver)
        XCTAssertFalse(controller.evaluateAndApply())
        controller.applyFocusFilter(setupID: focusID, decoration: .snow)
        XCTAssertNil(controller.activeFocusSetupID)
        XCTAssertNil(controller.activeFocusDecoration)
        XCTAssertTrue(activatedIDs.isEmpty)
        XCTAssertTrue(appliedDecorations.isEmpty)

        // Unlock Pro: observers/timers start and light setup applies exactly once.
        hasPro = true
        controller.reconcileProAccess()
        XCTAssertTrue(controller.hasScheduledTimeTransition)
        XCTAssertTrue(controller.hasWakeObserver)
        XCTAssertEqual(activatedIDs, [lightID])
        XCTAssertEqual(controller.lastAutomaticallyAppliedSetupID, lightID)

        // Repeated evaluations for the same target do not trigger duplicate activations.
        XCTAssertFalse(controller.evaluateAndApply())
        XCTAssertFalse(controller.evaluateAndApply())
        XCTAssertEqual(activatedIDs, [lightID])

        // Switching to Dark appearance activates darkID once.
        currentAppearance = .dark
        XCTAssertTrue(controller.evaluateAndApply())
        XCTAssertEqual(activatedIDs, [lightID, darkID])
        XCTAssertFalse(controller.evaluateAndApply())
        XCTAssertEqual(activatedIDs, [lightID, darkID])

        // Revoking Pro stops observers/timers and prevents further switches.
        hasPro = false
        controller.reconcileProAccess()
        XCTAssertFalse(controller.hasAppearanceObserver)
        XCTAssertFalse(controller.hasScheduledTimeTransition)
        XCTAssertFalse(controller.hasWakeObserver)

        currentAppearance = .light
        XCTAssertFalse(controller.evaluateAndApply())
        XCTAssertEqual(activatedIDs, [lightID, darkID])
    }

    @MainActor
    func testFocusFilterSuspendsLowerPrioritySwitchesAndRestoresOnClear() {
        let lightID = UUID()
        let darkID = UUID()
        let focusID = UUID()

        var currentAppearance: SetupAppearanceCondition = .light
        var currentDecoration: DesktopDecorationKind = .stringLights
        var activatedIDs: [UUID] = []
        var appliedDecorations: [DesktopDecorationKind] = []

        let controller = SetupAutomationController(
            defaults: defaults,
            hasProAccessProvider: { true },
            currentAppearanceProvider: { currentAppearance },
            now: { self.makeUTCDate(2026, 12, 10, hour: 12, minute: 0) },
            calendar: calendar
        )
        defer { controller.teardownObserversAndTimers() }

        controller.activateSetupHandler = { id in
            activatedIDs.append(id)
            return true
        }
        controller.currentDecorationProvider = { currentDecoration }
        controller.applyDecorationHandler = { kind in
            currentDecoration = kind
            appliedDecorations.append(kind)
        }

        controller.configuration = SetupAutomationConfiguration(
            appearanceRulesEnabled: true,
            lightModeSetupID: lightID,
            darkModeSetupID: darkID
        )
        XCTAssertEqual(activatedIDs, [lightID])

        // Apply Focus filter: switches immediately and suspends appearance switches.
        controller.applyFocusFilter(setupID: focusID, decoration: .snow)
        XCTAssertEqual(controller.activeFocusSetupID, focusID)
        XCTAssertEqual(controller.activeFocusDecoration, .snow)
        XCTAssertEqual(activatedIDs, [lightID, focusID])
        XCTAssertEqual(appliedDecorations, [.snow])

        // Appearance changes to dark while Focus is active: ignored until Focus ends.
        currentAppearance = .dark
        XCTAssertFalse(controller.evaluateAndApply())
        XCTAssertEqual(activatedIDs, [lightID, focusID])

        // Focus ends: clears override, restores prior decoration, and applies the current dark rule.
        controller.applyFocusFilter(setupID: nil, decoration: nil)
        XCTAssertNil(controller.activeFocusSetupID)
        XCTAssertNil(controller.activeFocusDecoration)
        XCTAssertEqual(appliedDecorations, [.snow, .stringLights])
        XCTAssertEqual(activatedIDs, [lightID, focusID, darkID])
    }

    @MainActor
    func testFailedActivationDoesNotSuppressRetry() {
        let lightID = UUID()
        var shouldSucceed = false
        var attempts = 0

        let controller = SetupAutomationController(
            defaults: defaults,
            hasProAccessProvider: { true },
            currentAppearanceProvider: { .light },
            calendar: calendar
        )
        defer { controller.teardownObserversAndTimers() }

        controller.activateSetupHandler = { _ in
            attempts += 1
            return shouldSucceed
        }
        controller.configuration = SetupAutomationConfiguration(
            appearanceRulesEnabled: true,
            lightModeSetupID: lightID
        )
        XCTAssertEqual(attempts, 1)
        XCTAssertNil(controller.lastAutomaticallyAppliedSetupID)

        shouldSucceed = true
        XCTAssertTrue(controller.evaluateAndApply())
        XCTAssertEqual(attempts, 2)
        XCTAssertEqual(controller.lastAutomaticallyAppliedSetupID, lightID)

        XCTAssertFalse(controller.evaluateAndApply())
        XCTAssertEqual(attempts, 2)
    }

    // MARK: - Focus Filter Types & Appearance Mapping

    func testAppearanceConditionMapping() {
        XCTAssertEqual(
            SetupAutomationController.appearanceCondition(for: NSAppearance(named: .darkAqua)),
            .dark
        )
        XCTAssertEqual(
            SetupAutomationController.appearanceCondition(for: NSAppearance(named: .vibrantDark)),
            .dark
        )
        XCTAssertEqual(
            SetupAutomationController.appearanceCondition(for: NSAppearance(named: .aqua)),
            .light
        )
        XCTAssertEqual(
            SetupAutomationController.appearanceCondition(for: nil),
            .light
        )
    }

    func testFocusDecorationOptionsCoverAllDesktopDecorationKinds() {
        XCTAssertEqual(ArrasFocusDecorationOption.allCases.count, DesktopDecorationKind.allCases.count)
        for kind in DesktopDecorationKind.allCases {
            let option = ArrasFocusDecorationOption(decorationKind: kind)
            XCTAssertEqual(option.decorationKind, kind)
            XCTAssertEqual(option.displayTitle, kind.displayName)
            XCTAssertNotNil(ArrasFocusDecorationOption.caseDisplayRepresentations[option])
        }
    }

    func testFocusFilterDisplaySummary() {
        let workEntity = ArrasSavedSetupEntity(id: UUID(), name: "Work", photoCount: 3)

        let emptyFilter = ArrasFocusFilter()
        emptyFilter.setup = nil
        emptyFilter.decoration = nil
        XCTAssertEqual(emptyFilter.summarySubtitle, "Keep current desktop")

        let setupOnlyFilter = ArrasFocusFilter()
        setupOnlyFilter.setup = workEntity
        setupOnlyFilter.decoration = nil
        XCTAssertEqual(setupOnlyFilter.summarySubtitle, "Work")

        let decorationOnlyFilter = ArrasFocusFilter()
        decorationOnlyFilter.setup = nil
        decorationOnlyFilter.decoration = .snow
        XCTAssertEqual(decorationOnlyFilter.summarySubtitle, "Decoration: Snow")

        let combinedFilter = ArrasFocusFilter()
        combinedFilter.setup = workEntity
        combinedFilter.decoration = .autumnLeaves
        XCTAssertEqual(combinedFilter.summarySubtitle, "Work · Autumn leaves")

        let decorationsOffFilter = ArrasFocusFilter()
        decorationsOffFilter.setup = workEntity
        decorationsOffFilter.decoration = .off
        XCTAssertEqual(decorationsOffFilter.summarySubtitle, "Work · Decorations off")

        let decorationsOffOnlyFilter = ArrasFocusFilter()
        decorationsOffOnlyFilter.setup = nil
        decorationsOffOnlyFilter.decoration = .off
        XCTAssertEqual(decorationsOffOnlyFilter.summarySubtitle, "Decorations off")
    }

    @MainActor
    func testFocusFilterRestoresPreviousSetupWhenNoAutomationRulesAreEnabled() {
        let focusID = UUID()
        var activatedIDs: [UUID] = []
        var restoreCalls = 0

        let controller = SetupAutomationController(
            defaults: defaults,
            hasProAccessProvider: { true },
            calendar: calendar
        )
        defer { controller.teardownObserversAndTimers() }

        controller.activateSetupHandler = { id in
            activatedIDs.append(id)
            return true
        }
        controller.restorePreviousSetupHandler = {
            restoreCalls += 1
            return true
        }

        controller.applyFocusFilter(setupID: focusID, decoration: nil)
        XCTAssertEqual(activatedIDs, [focusID])
        XCTAssertEqual(restoreCalls, 0)

        controller.applyFocusFilter(setupID: nil, decoration: nil)
        XCTAssertEqual(restoreCalls, 1)
        XCTAssertNil(controller.lastAutomaticallyAppliedSetupID)
    }

    func testSavedSetupQueryReadsSetupsFromStorageDirectory() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("arras-focus-query-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let photo1 = PhotoItem(filename: "a.jpg")
        let photo2 = PhotoItem(filename: "b.jpg")
        var collage = PhotoItem(filename: "")
        collage.desktopCollage = DesktopCollageSettings()
        let setup = SavedDesktopSetup(name: "Studio", photos: [photo1, photo2, collage])

        var library = DesktopSetupLibrary()
        library.setups = [setup]
        try library.write(in: tempDir)

        let entities = ArrasSavedSetupQuery.loadEntities(in: tempDir)
        XCTAssertEqual(entities.count, 1)
        XCTAssertEqual(entities.first?.id, setup.id)
        XCTAssertEqual(entities.first?.name, "Studio")
        XCTAssertEqual(entities.first?.photoCount, 2)
    }

    func testTimePickerMinuteConversionHelpers() {
        let reference = makeUTCDate(2026, 12, 10, hour: 12, minute: 0)
        let morning = SetupAutomationView.date(
            forMinutesAfterMidnight: 7 * 60 + 45,
            calendar: calendar,
            referenceDate: reference
        )
        XCTAssertEqual(
            SetupAutomationView.minutesAfterMidnight(from: morning, calendar: calendar),
            7 * 60 + 45
        )
    }
}
