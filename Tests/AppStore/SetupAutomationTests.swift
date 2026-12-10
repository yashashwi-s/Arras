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

    private func makeUTCDate(_ year: Int, _ month: Int, _ day: Int, hour: Int, minute: Int = 0, second: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute, second: second))!
    }

    @MainActor
    private func makeController(
        hasPro: @escaping @MainActor () -> Bool = { true },
        appearance: @escaping @MainActor () -> SetupAppearanceCondition = { .light },
        now: @escaping () -> Date = Date.init
    ) -> SetupAutomationController {
        SetupAutomationController(
            defaults: defaults,
            hasProAccessProvider: hasPro,
            currentAppearanceProvider: appearance,
            now: now,
            calendar: calendar
        )
    }

    private func assertSchedule(
        _ config: SetupAutomationConfiguration,
        cases: [(date: Date, expectedWindow: SetupTimeWindowKind, expectedNext: Date)],
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        for sample in cases {
            XCTAssertEqual(
                SetupAutomationController.currentTimeWindow(at: sample.date, config: config, calendar: calendar),
                sample.expectedWindow,
                file: file, line: line
            )
            XCTAssertEqual(
                SetupAutomationController.nextTransitionDate(after: sample.date, config: config, calendar: calendar),
                sample.expectedNext,
                file: file, line: line
            )
        }
    }

    // MARK: - Configuration Codable & Persistence

    func testConfigurationCodableRoundTripAndMinuteClamping() throws {
        let original = SetupAutomationConfiguration(
            appearanceRulesEnabled: true,
            lightModeSetupID: UUID(),
            darkModeSetupID: UUID(),
            timeRulesEnabled: true,
            daytimeSetupID: UUID(),
            eveningSetupID: UUID(),
            daytimeStartMinutes: 8 * 60 + 15,
            eveningStartMinutes: 20 * 60 + 45
        )
        let decoded = try JSONDecoder().decode(SetupAutomationConfiguration.self, from: JSONEncoder().encode(original))
        XCTAssertEqual(decoded, original)
        XCTAssertTrue(decoded.hasActiveRule)

        let clampedInit = SetupAutomationConfiguration(daytimeStartMinutes: -120, eveningStartMinutes: 2500)
        XCTAssertEqual(clampedInit.daytimeStartMinutes, 0)
        XCTAssertEqual(clampedInit.eveningStartMinutes, 1439)

        let outOfRangeJSON = Data(#"{"appearanceRulesEnabled":true,"daytimeStartMinutes":-45,"eveningStartMinutes":1440}"#.utf8)
        let clampedDecoded = try JSONDecoder().decode(SetupAutomationConfiguration.self, from: outOfRangeJSON)
        XCTAssertEqual(clampedDecoded.daytimeStartMinutes, 0)
        XCTAssertEqual(clampedDecoded.eveningStartMinutes, 1439)
        XCTAssertTrue(clampedDecoded.appearanceRulesEnabled)
        XCTAssertFalse(clampedDecoded.timeRulesEnabled)

        let emptyDecoded = try JSONDecoder().decode(SetupAutomationConfiguration.self, from: Data("{}".utf8))
        XCTAssertFalse(emptyDecoded.appearanceRulesEnabled)
        XCTAssertFalse(emptyDecoded.timeRulesEnabled)
        XCTAssertEqual(emptyDecoded.daytimeStartMinutes, SetupAutomationConfiguration.defaultDaytimeStartMinutes)
        XCTAssertEqual(emptyDecoded.eveningStartMinutes, SetupAutomationConfiguration.defaultEveningStartMinutes)
    }

    @MainActor
    func testControllerPersistsConfigurationInUserDefaults() {
        let first = makeController(hasPro: { false })
        first.configuration = SetupAutomationConfiguration(
            appearanceRulesEnabled: true,
            lightModeSetupID: UUID(),
            timeRulesEnabled: true,
            daytimeSetupID: UUID(),
            daytimeStartMinutes: 6 * 60 + 30,
            eveningStartMinutes: 21 * 60
        )
        XCTAssertNotNil(defaults.data(forKey: SetupAutomationController.configurationDefaultsKey))
        XCTAssertEqual(makeController(hasPro: { false }).configuration, first.configuration)
    }

    // MARK: - Time Window & Next Transition Date

    func testTimeWindowAndNextTransitionNormalAndMidnightWrapping() {
        let normal = SetupAutomationConfiguration(timeRulesEnabled: true, daytimeStartMinutes: 7 * 60, eveningStartMinutes: 19 * 60)
        assertSchedule(normal, cases: [
            (makeUTCDate(2026, 12, 10, hour: 6, minute: 59, second: 59), .evening, makeUTCDate(2026, 12, 10, hour: 7)),
            (makeUTCDate(2026, 12, 10, hour: 7, minute: 0), .daytime, makeUTCDate(2026, 12, 10, hour: 19)),
            (makeUTCDate(2026, 12, 10, hour: 14, minute: 30), .daytime, makeUTCDate(2026, 12, 10, hour: 19)),
            (makeUTCDate(2026, 12, 10, hour: 19, minute: 0), .evening, makeUTCDate(2026, 12, 11, hour: 7)),
            (makeUTCDate(2026, 12, 10, hour: 23, minute: 45), .evening, makeUTCDate(2026, 12, 11, hour: 7))
        ])

        // Night-shift schedule: daytime wraps 20:00 -> 08:00 across midnight.
        let inverted = SetupAutomationConfiguration(timeRulesEnabled: true, daytimeStartMinutes: 20 * 60, eveningStartMinutes: 8 * 60)
        assertSchedule(inverted, cases: [
            (makeUTCDate(2026, 12, 10, hour: 0, minute: 0), .daytime, makeUTCDate(2026, 12, 10, hour: 8)),
            (makeUTCDate(2026, 12, 10, hour: 7, minute: 59, second: 59), .daytime, makeUTCDate(2026, 12, 10, hour: 8)),
            (makeUTCDate(2026, 12, 10, hour: 8, minute: 0), .evening, makeUTCDate(2026, 12, 10, hour: 20)),
            (makeUTCDate(2026, 12, 10, hour: 13, minute: 15), .evening, makeUTCDate(2026, 12, 10, hour: 20)),
            (makeUTCDate(2026, 12, 10, hour: 20, minute: 0), .daytime, makeUTCDate(2026, 12, 11, hour: 8)),
            (makeUTCDate(2026, 12, 10, hour: 23, minute: 30), .daytime, makeUTCDate(2026, 12, 11, hour: 8))
        ])

        let equal = SetupAutomationConfiguration(timeRulesEnabled: true, daytimeStartMinutes: 10 * 60, eveningStartMinutes: 10 * 60)
        XCTAssertNil(SetupAutomationController.nextTransitionDate(after: makeUTCDate(2026, 12, 10, hour: 13), config: equal, calendar: calendar))
    }

    // MARK: - Precedence (Focus > Time > Appearance)

    @MainActor
    func testResolveTargetSetupIDPrecedence() {
        let (focusID, daytimeID, eveningID, lightID, darkID) = (UUID(), UUID(), UUID(), UUID(), UUID())
        let daytimeDate = makeUTCDate(2026, 12, 10, hour: 10)
        let eveningDate = makeUTCDate(2026, 12, 10, hour: 21)

        let controller = makeController(now: { daytimeDate })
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

        XCTAssertEqual(controller.resolveTargetSetupID(at: daytimeDate, appearance: .light), daytimeID)
        XCTAssertEqual(controller.resolveTargetSetupID(at: eveningDate, appearance: .light), eveningID)

        controller.applyFocusFilter(setupID: focusID, decoration: nil)
        XCTAssertEqual(controller.resolveTargetSetupID(at: daytimeDate, appearance: .light), focusID)
        XCTAssertEqual(controller.resolveTargetSetupID(at: eveningDate, appearance: .dark), focusID)

        controller.applyFocusFilter(setupID: nil, decoration: nil)
        XCTAssertEqual(controller.resolveTargetSetupID(at: daytimeDate, appearance: .dark), daytimeID)

        // Unmapped time window falls through to Appearance.
        controller.configuration.daytimeSetupID = nil
        XCTAssertEqual(controller.resolveTargetSetupID(at: daytimeDate, appearance: .light), lightID)
        XCTAssertEqual(controller.resolveTargetSetupID(at: daytimeDate, appearance: .dark), darkID)
        XCTAssertEqual(controller.resolveTargetSetupID(at: eveningDate, appearance: .light), eveningID)

        controller.configuration.daytimeSetupID = daytimeID
        controller.configuration.timeRulesEnabled = false
        XCTAssertEqual(controller.resolveTargetSetupID(at: daytimeDate, appearance: .light), lightID)
        XCTAssertEqual(controller.resolveTargetSetupID(at: daytimeDate, appearance: .dark), darkID)

        controller.configuration.appearanceRulesEnabled = false
        XCTAssertNil(controller.resolveTargetSetupID(at: daytimeDate, appearance: .dark))
    }

    // MARK: - Pro Gating, Deduplication & Focus Suspension

    @MainActor
    func testProGatingBlocksAutomationUntilUnlockedAndDeduplicatesActivations() {
        let (lightID, darkID, focusID) = (UUID(), UUID(), UUID())
        var hasPro = false
        var currentAppearance: SetupAppearanceCondition = .light
        var activatedIDs: [UUID] = []
        var appliedDecorations: [DesktopDecorationKind] = []

        let controller = makeController(
            hasPro: { hasPro },
            appearance: { currentAppearance },
            now: { self.makeUTCDate(2026, 12, 10, hour: 11) }
        )
        defer { controller.teardownObserversAndTimers() }

        controller.activateSetupHandler = { activatedIDs.append($0); return true }
        controller.applyDecorationHandler = { appliedDecorations.append($0) }
        controller.configuration = SetupAutomationConfiguration(
            appearanceRulesEnabled: true,
            lightModeSetupID: lightID,
            darkModeSetupID: darkID,
            timeRulesEnabled: true,
            eveningSetupID: darkID
        )

        XCTAssertFalse(controller.hasAppearanceObserver)
        XCTAssertFalse(controller.hasScheduledTimeTransition)
        XCTAssertFalse(controller.hasWakeObserver)
        XCTAssertFalse(controller.evaluateAndApply())
        controller.applyFocusFilter(setupID: focusID, decoration: .snow)
        XCTAssertNil(controller.activeFocusSetupID)
        XCTAssertNil(controller.activeFocusDecoration)
        XCTAssertTrue(activatedIDs.isEmpty)
        XCTAssertTrue(appliedDecorations.isEmpty)

        hasPro = true
        controller.reconcileProAccess()
        XCTAssertTrue(controller.hasScheduledTimeTransition)
        XCTAssertTrue(controller.hasWakeObserver)
        XCTAssertEqual(activatedIDs, [lightID])
        XCTAssertFalse(controller.evaluateAndApply())

        currentAppearance = .dark
        XCTAssertTrue(controller.evaluateAndApply())
        XCTAssertFalse(controller.evaluateAndApply())
        XCTAssertEqual(activatedIDs, [lightID, darkID])

        hasPro = false
        controller.reconcileProAccess()
        XCTAssertFalse(controller.hasAppearanceObserver)
        XCTAssertFalse(controller.hasScheduledTimeTransition)
        XCTAssertFalse(controller.hasWakeObserver)
        XCTAssertFalse(controller.hasTimeZoneObserver)
        XCTAssertFalse(controller.hasSystemClockObserver)
        currentAppearance = .light
        XCTAssertFalse(controller.evaluateAndApply())
        XCTAssertEqual(activatedIDs, [lightID, darkID])
    }

    @MainActor
    func testTimeZoneAndSystemClockObserversLifecycleAndRecalculation() {
        let (daytimeID, eveningID, lightID) = (UUID(), UUID(), UUID())
        var hasPro = false
        var currentDate = makeUTCDate(2026, 12, 10, hour: 10)
        var activatedIDs: [UUID] = []

        let controller = makeController(
            hasPro: { hasPro },
            now: { currentDate }
        )
        defer { controller.teardownObserversAndTimers() }
        controller.activateSetupHandler = { activatedIDs.append($0); return true }

        // Non-Pro keeps timezone and system clock observers torn down even if time rules are configured.
        controller.configuration = SetupAutomationConfiguration(
            appearanceRulesEnabled: true,
            lightModeSetupID: lightID,
            timeRulesEnabled: true,
            daytimeSetupID: daytimeID,
            eveningSetupID: eveningID,
            daytimeStartMinutes: 7 * 60,
            eveningStartMinutes: 19 * 60
        )
        XCTAssertFalse(controller.hasTimeZoneObserver)
        XCTAssertFalse(controller.hasSystemClockObserver)
        XCTAssertFalse(controller.hasScheduledTimeTransition)

        // Unlocking Pro installs timezone/clock observers and schedules the next boundary.
        hasPro = true
        controller.reconcileProAccess()
        XCTAssertTrue(controller.hasTimeZoneObserver)
        XCTAssertTrue(controller.hasSystemClockObserver)
        XCTAssertTrue(controller.hasScheduledTimeTransition)
        XCTAssertEqual(controller.nextScheduledTransitionDate, makeUTCDate(2026, 12, 10, hour: 19))
        XCTAssertEqual(activatedIDs, [daytimeID])

        // System clock change across evening boundary immediately re-evaluates and reschedules.
        currentDate = makeUTCDate(2026, 12, 10, hour: 20, minute: 15)
        NotificationCenter.default.post(name: .NSSystemClockDidChange, object: nil)
        XCTAssertEqual(activatedIDs, [daytimeID, eveningID])
        XCTAssertEqual(controller.nextScheduledTransitionDate, makeUTCDate(2026, 12, 11, hour: 7))

        // Timezone change into daytime immediately re-evaluates and reschedules.
        currentDate = makeUTCDate(2026, 12, 11, hour: 8, minute: 30)
        NotificationCenter.default.post(name: .NSSystemTimeZoneDidChange, object: nil)
        XCTAssertEqual(activatedIDs, [daytimeID, eveningID, daytimeID])
        XCTAssertEqual(controller.nextScheduledTransitionDate, makeUTCDate(2026, 12, 11, hour: 19))

        // Disabling time rules tears down timezone/clock observers while leaving appearance rules intact.
        controller.configuration.timeRulesEnabled = false
        XCTAssertFalse(controller.hasTimeZoneObserver)
        XCTAssertFalse(controller.hasSystemClockObserver)
        XCTAssertFalse(controller.hasWakeObserver)
        XCTAssertFalse(controller.hasScheduledTimeTransition)
        let countBeforeDisabledNotification = activatedIDs.count
        currentDate = makeUTCDate(2026, 12, 11, hour: 21)
        NotificationCenter.default.post(name: .NSSystemClockDidChange, object: nil)
        NotificationCenter.default.post(name: .NSSystemTimeZoneDidChange, object: nil)
        XCTAssertEqual(activatedIDs.count, countBeforeDisabledNotification)

        // Re-enabling time rules restores observers; losing Pro access tears them down cleanly.
        controller.configuration.timeRulesEnabled = true
        XCTAssertTrue(controller.hasTimeZoneObserver)
        XCTAssertTrue(controller.hasSystemClockObserver)

        hasPro = false
        controller.reconcileProAccess()
        XCTAssertFalse(controller.hasTimeZoneObserver)
        XCTAssertFalse(controller.hasSystemClockObserver)
        XCTAssertFalse(controller.hasWakeObserver)
        XCTAssertFalse(controller.hasScheduledTimeTransition)
    }

    @MainActor
    func testFocusFilterSuspendsLowerPrioritySwitchesAndRestoresOnClear() {
        let (lightID, darkID, focusID) = (UUID(), UUID(), UUID())
        var currentAppearance: SetupAppearanceCondition = .light
        var currentDecoration: DesktopDecorationKind = .stringLights
        var activatedIDs: [UUID] = []
        var appliedDecorations: [DesktopDecorationKind] = []

        let controller = makeController(
            appearance: { currentAppearance },
            now: { self.makeUTCDate(2026, 12, 10, hour: 12) }
        )
        defer { controller.teardownObserversAndTimers() }

        controller.activateSetupHandler = { activatedIDs.append($0); return true }
        controller.currentDecorationProvider = { currentDecoration }
        controller.applyDecorationHandler = { currentDecoration = $0; appliedDecorations.append($0) }
        controller.configuration = SetupAutomationConfiguration(
            appearanceRulesEnabled: true,
            lightModeSetupID: lightID,
            darkModeSetupID: darkID
        )
        XCTAssertEqual(activatedIDs, [lightID])

        controller.applyFocusFilter(setupID: focusID, decoration: .snow)
        XCTAssertEqual(controller.activeFocusSetupID, focusID)
        XCTAssertEqual(controller.activeFocusDecoration, .snow)
        XCTAssertEqual(activatedIDs, [lightID, focusID])
        XCTAssertEqual(appliedDecorations, [.snow])

        currentAppearance = .dark
        XCTAssertFalse(controller.evaluateAndApply())
        XCTAssertEqual(activatedIDs, [lightID, focusID])

        controller.applyFocusFilter(setupID: nil, decoration: nil)
        XCTAssertNil(controller.activeFocusSetupID)
        XCTAssertNil(controller.activeFocusDecoration)
        XCTAssertEqual(appliedDecorations, [.snow, .stringLights])
        XCTAssertEqual(activatedIDs, [lightID, focusID, darkID])
    }

    @MainActor
    func testFailedActivationRetriesAndFocusRestoresPreviousSetupWithoutRules() {
        let lightID = UUID()
        var shouldSucceed = false
        var attempts = 0
        var restoreCalls = 0

        let controller = makeController()
        defer { controller.teardownObserversAndTimers() }

        controller.activateSetupHandler = { _ in attempts += 1; return shouldSucceed }
        controller.restorePreviousSetupHandler = { restoreCalls += 1; return true }
        controller.configuration = SetupAutomationConfiguration(appearanceRulesEnabled: true, lightModeSetupID: lightID)
        XCTAssertEqual(attempts, 1)
        XCTAssertNil(controller.lastAutomaticallyAppliedSetupID)

        shouldSucceed = true
        XCTAssertTrue(controller.evaluateAndApply())
        XCTAssertFalse(controller.evaluateAndApply())
        XCTAssertEqual(attempts, 2)
        XCTAssertEqual(controller.lastAutomaticallyAppliedSetupID, lightID)

        // Focus restore when no automation rules are active.
        controller.configuration = SetupAutomationConfiguration()
        let focusID = UUID()
        controller.applyFocusFilter(setupID: focusID, decoration: nil)
        XCTAssertEqual(restoreCalls, 0)
        controller.applyFocusFilter(setupID: nil, decoration: nil)
        XCTAssertEqual(restoreCalls, 1)
        XCTAssertNil(controller.lastAutomaticallyAppliedSetupID)
    }

    // MARK: - Appearance Mapping, Focus Intent Types & View Helpers

    func testAppearanceMappingFocusTypesAndTimeHelpers() throws {
        XCTAssertEqual(SetupAutomationController.appearanceCondition(for: NSAppearance(named: .darkAqua)), .dark)
        XCTAssertEqual(SetupAutomationController.appearanceCondition(for: NSAppearance(named: .vibrantDark)), .dark)
        XCTAssertEqual(SetupAutomationController.appearanceCondition(for: NSAppearance(named: .aqua)), .light)
        XCTAssertEqual(SetupAutomationController.appearanceCondition(for: nil), .light)

        XCTAssertEqual(ArrasFocusDecorationOption.allCases.count, DesktopDecorationKind.allCases.count)
        for kind in DesktopDecorationKind.allCases {
            let option = ArrasFocusDecorationOption(decorationKind: kind)
            XCTAssertEqual(option.decorationKind, kind)
            XCTAssertEqual(option.displayTitle, kind.displayName)
            XCTAssertNotNil(ArrasFocusDecorationOption.caseDisplayRepresentations[option])
        }

        let work = ArrasSavedSetupEntity(id: UUID(), name: "Work", photoCount: 3)
        let cases: [(ArrasSavedSetupEntity?, ArrasFocusDecorationOption?, String)] = [
            (nil, nil, "Keep current desktop"),
            (work, nil, "Work"),
            (nil, .snow, "Decoration: Snow"),
            (work, .autumnLeaves, "Work · Autumn leaves"),
            (work, .off, "Work · Decorations off"),
            (nil, .off, "Decorations off")
        ]
        for (setup, decoration, expected) in cases {
            let filter = ArrasFocusFilter()
            filter.setup = setup
            filter.decoration = decoration
            XCTAssertEqual(filter.summarySubtitle, expected)
        }

        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("arras-focus-query-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        var collage = PhotoItem(filename: "")
        collage.desktopCollage = DesktopCollageSettings()
        let setup = SavedDesktopSetup(name: "Studio", photos: [PhotoItem(filename: "a.jpg"), PhotoItem(filename: "b.jpg"), collage])
        var library = DesktopSetupLibrary()
        library.setups = [setup]
        try library.write(in: tempDir)

        let entities = ArrasSavedSetupQuery.loadEntities(in: tempDir)
        XCTAssertEqual(entities.count, 1)
        XCTAssertEqual(entities.first?.id, setup.id)
        XCTAssertEqual(entities.first?.name, "Studio")
        XCTAssertEqual(entities.first?.photoCount, 2)

        let reference = makeUTCDate(2026, 12, 10, hour: 12)
        let morning = SetupAutomationView.date(forMinutesAfterMidnight: 7 * 60 + 45, calendar: calendar, referenceDate: reference)
        XCTAssertEqual(SetupAutomationView.minutesAfterMidnight(from: morning, calendar: calendar), 7 * 60 + 45)
    }
}
