import AppKit
import SwiftUI

/// Native macOS configuration view for Pro Smart Setup Switching:
/// system appearance rules, daytime/evening schedules, and macOS Focus Filters.
struct SetupAutomationView: View {
    static let focusSettingsURL = URL(string: "x-apple.systempreferences:com.apple.Focus-Settings.extension")!

    @ObservedObject var controller: SetupAutomationController
    @ObservedObject var proStore: ArrasProStore
    let setups: [SavedDesktopSetup]
    var onOpenSavedSetups: (() -> Void)? = nil
    var onRequestProUpgrade: (() -> Void)? = nil

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showingUpgradeSheet = false

    private var hasProAccess: Bool { proStore.hasProAccess }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if setups.isEmpty {
                emptySetupsHint
            }

            appearanceSection
            scheduleSection
            focusFilterSection
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.16), value: hasProAccess)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.16), value: controller.configuration.appearanceRulesEnabled)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.16), value: controller.configuration.timeRulesEnabled)
        .sheet(isPresented: $showingUpgradeSheet) {
            ProUpgradeSheet(
                feature: .smartSetups,
                store: proStore,
                onUnlocked: {
                    controller.reconcileProAccess()
                }
            )
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("setup-automation-view")
    }

    // MARK: - Empty State Hint

    private var emptySetupsHint: some View {
        HStack(alignment: .center, spacing: 10) {
            Text("Save at least one setup first to assign automatic rules.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            if let onOpenSavedSetups {
                Button("Manage Saved Setups…", action: onOpenSavedSetups)
                    .controlSize(.small)
                    .accessibilityIdentifier("smart-setups-manage-setups")
                    .accessibilityHint("Opens Saved Setups to save or edit desktop layouts")
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .settingsSectionSurface()
        .accessibilityIdentifier("smart-setups-empty-hint")
    }

    // MARK: - System Appearance Section

    private var appearanceSection: some View {
        sectionCard(title: "System Appearance", systemImage: "circle.lefthalf.filled") {
            Toggle(
                "Switch automatically for Light and Dark appearance",
                isOn: appearanceEnabledBinding
            )
            .accessibilityIdentifier("smart-setups-appearance-toggle")
            .accessibilityHint(
                hasProAccess
                    ? "Automatically switches your desktop setup when macOS changes between Light and Dark appearance"
                    : "Requires Arras Pro. Opens the Pro upgrade sheet."
            )

            VStack(alignment: .leading, spacing: 8) {
                setupPickerRow(
                    label: "Light appearance",
                    selection: setupBinding(for: \.lightModeSetupID),
                    identifier: "smart-setups-light-picker",
                    hint: "Saved setup applied when macOS uses Light appearance"
                )
                setupPickerRow(
                    label: "Dark appearance",
                    selection: setupBinding(for: \.darkModeSetupID),
                    identifier: "smart-setups-dark-picker",
                    hint: "Saved setup applied when macOS uses Dark appearance"
                )
            }
            .opacity(hasProAccess && !controller.configuration.appearanceRulesEnabled ? 0.65 : 1.0)
        }
        .accessibilityIdentifier("smart-setups-appearance-section")
    }

    // MARK: - Daytime & Evening Section

    private var scheduleSection: some View {
        sectionCard(title: "Daytime & Evening", systemImage: "clock") {
            Toggle(
                "Switch on a daytime and evening schedule",
                isOn: timeRulesEnabledBinding
            )
            .accessibilityIdentifier("smart-setups-schedule-toggle")
            .accessibilityHint(
                hasProAccess
                    ? "Automatically switches your desktop setup at the configured daytime and evening start times"
                    : "Requires Arras Pro. Opens the Pro upgrade sheet."
            )

            VStack(alignment: .leading, spacing: 10) {
                scheduleRow(
                    label: "Daytime",
                    timeBinding: minutesBinding(for: \.daytimeStartMinutes),
                    setupBinding: setupBinding(for: \.daytimeSetupID),
                    timeIdentifier: "smart-setups-daytime-time",
                    pickerIdentifier: "smart-setups-daytime-picker"
                )
                scheduleRow(
                    label: "Evening",
                    timeBinding: minutesBinding(for: \.eveningStartMinutes),
                    setupBinding: setupBinding(for: \.eveningSetupID),
                    timeIdentifier: "smart-setups-evening-time",
                    pickerIdentifier: "smart-setups-evening-picker"
                )
            }
            .opacity(hasProAccess && !controller.configuration.timeRulesEnabled ? 0.65 : 1.0)

            if controller.configuration.daytimeStartMinutes == controller.configuration.eveningStartMinutes {
                Text("Choose different start times for daytime and evening so scheduled switches can occur.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Scheduled rules take priority over appearance rules. Focus filters take priority over both.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityIdentifier("smart-setups-schedule-section")
    }

    // MARK: - macOS Focus Filters Section

    private var focusFilterSection: some View {
        sectionCard(title: "macOS Focus Filters", systemImage: "moon.circle") {
            Text("Link any Focus mode (Work, Personal, Sleep) to a saved setup in System Settings → Focus → Focus Filters → Arras.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if hasProAccess, let summary = activeFocusSummary {
                Text(summary)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.primary)
                    .accessibilityIdentifier("smart-setups-active-focus-summary")
            }

            HStack(spacing: 10) {
                Button("Open Focus Settings…") {
                    guard hasProAccess else {
                        requestProUpgrade()
                        return
                    }
                    openFocusSettings()
                }
                .controlSize(.small)
                .accessibilityIdentifier("smart-setups-open-focus-settings")
                .accessibilityLabel(hasProAccess ? "Open Focus Settings" : "Open Focus Settings, Arras Pro")
                .accessibilityHint(
                    hasProAccess
                        ? "Opens Focus in System Settings to configure Arras Focus Filters"
                        : "Requires Arras Pro. Opens the Pro upgrade sheet."
                )

                Spacer(minLength: 0)
            }
        }
        .accessibilityIdentifier("smart-setups-focus-section")
    }

    // MARK: - Shared Row & Card Builders

    private func sectionCard<Content: View>(
        title: String,
        systemImage: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: systemImage)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                if !hasProAccess {
                    ProBadge()
                }
                Spacer(minLength: 0)
            }
            content()
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .settingsSectionSurface()
    }

    private func setupPickerRow(
        label: String,
        selection: Binding<UUID?>,
        identifier: String,
        hint: String
    ) -> some View {
        HStack(spacing: 10) {
            Text(label)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .frame(width: 112, alignment: .leading)
            lockedOrActiveControl(
                accessibilityLabel: "\(label) setup",
                accessibilityHint: hint,
                identifier: identifier
            ) {
                Picker(label, selection: selection) {
                    Text("None").tag(UUID?.none)
                    ForEach(setups) { setup in
                        Text(setup.name).tag(Optional(setup.id))
                    }
                }
                .labelsHidden()
                .controlSize(.small)
                .frame(maxWidth: 220, alignment: .leading)
                .accessibilityLabel("\(label) setup")
                .accessibilityHint(hint)
                .accessibilityIdentifier(identifier)
            }
            Spacer(minLength: 0)
        }
    }

    private func scheduleRow(
        label: String,
        timeBinding: Binding<Date>,
        setupBinding: Binding<UUID?>,
        timeIdentifier: String,
        pickerIdentifier: String
    ) -> some View {
        HStack(spacing: 10) {
            Text(label)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .frame(width: 64, alignment: .leading)

            lockedOrActiveControl(
                accessibilityLabel: "\(label) start time",
                accessibilityHint: "Time of day when the \(label.lowercased()) setup becomes active",
                identifier: timeIdentifier
            ) {
                DatePicker(
                    "\(label) start time",
                    selection: timeBinding,
                    displayedComponents: .hourAndMinute
                )
                .labelsHidden()
                .datePickerStyle(.stepperField)
                .controlSize(.small)
                .accessibilityLabel("\(label) start time")
                .accessibilityHint("Time of day when the \(label.lowercased()) setup becomes active")
                .accessibilityIdentifier(timeIdentifier)
            }

            lockedOrActiveControl(
                accessibilityLabel: "\(label) setup",
                accessibilityHint: "Saved setup applied during \(label.lowercased()) hours",
                identifier: pickerIdentifier
            ) {
                Picker("\(label) setup", selection: setupBinding) {
                    Text("None").tag(UUID?.none)
                    ForEach(setups) { setup in
                        Text(setup.name).tag(Optional(setup.id))
                    }
                }
                .labelsHidden()
                .controlSize(.small)
                .frame(maxWidth: 200, alignment: .leading)
                .accessibilityLabel("\(label) setup")
                .accessibilityHint("Saved setup applied during \(label.lowercased()) hours")
                .accessibilityIdentifier(pickerIdentifier)
            }

            Spacer(minLength: 0)
        }
    }

    /// Keeps Pro controls visible when locked while routing clicks and keyboard activation
    /// straight to the Pro upgrade flow instead of dead dropdown interactions.
    @ViewBuilder
    private func lockedOrActiveControl<Control: View>(
        accessibilityLabel: String,
        accessibilityHint: String,
        identifier: String,
        @ViewBuilder control: () -> Control
    ) -> some View {
        if hasProAccess {
            control()
        } else {
            Button(action: requestProUpgrade) {
                control()
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(accessibilityLabel), Arras Pro")
            .accessibilityHint("Requires Arras Pro. \(accessibilityHint)")
            .accessibilityIdentifier(identifier)
        }
    }

    // MARK: - Bindings & Helpers

    private var appearanceEnabledBinding: Binding<Bool> {
        Binding(
            get: { hasProAccess && controller.configuration.appearanceRulesEnabled },
            set: { newValue in
                guard hasProAccess else {
                    requestProUpgrade()
                    return
                }
                controller.configuration.appearanceRulesEnabled = newValue
            }
        )
    }

    private var timeRulesEnabledBinding: Binding<Bool> {
        Binding(
            get: { hasProAccess && controller.configuration.timeRulesEnabled },
            set: { newValue in
                guard hasProAccess else {
                    requestProUpgrade()
                    return
                }
                controller.configuration.timeRulesEnabled = newValue
            }
        )
    }

    private func setupBinding(
        for keyPath: WritableKeyPath<SetupAutomationConfiguration, UUID?>
    ) -> Binding<UUID?> {
        Binding(
            get: {
                guard let id = controller.configuration[keyPath: keyPath],
                      setups.contains(where: { $0.id == id }) else {
                    return nil
                }
                return id
            },
            set: { newValue in
                guard hasProAccess else {
                    requestProUpgrade()
                    return
                }
                controller.configuration[keyPath: keyPath] = newValue
            }
        )
    }

    private func minutesBinding(
        for keyPath: WritableKeyPath<SetupAutomationConfiguration, Int>
    ) -> Binding<Date> {
        Binding(
            get: { Self.date(forMinutesAfterMidnight: controller.configuration[keyPath: keyPath]) },
            set: { newDate in
                guard hasProAccess else {
                    requestProUpgrade()
                    return
                }
                controller.configuration[keyPath: keyPath] = Self.minutesAfterMidnight(from: newDate)
            }
        )
    }

    private var activeFocusSummary: String? {
        guard controller.isFocusFilterActive else { return nil }
        var parts: [String] = []
        if let setupID = controller.activeFocusSetupID {
            let name = setups.first(where: { $0.id == setupID })?.name ?? "Saved setup"
            parts.append(name)
        }
        if let decoration = controller.activeFocusDecoration {
            parts.append(decoration == .none ? "Decorations off" : decoration.displayName)
        }
        guard !parts.isEmpty else { return nil }
        return "Active Focus filter: \(parts.joined(separator: " · "))"
    }

    private func requestProUpgrade() {
        if let onRequestProUpgrade {
            onRequestProUpgrade()
        } else {
            showingUpgradeSheet = true
        }
    }

    private func openFocusSettings() {
        if !NSWorkspace.shared.open(Self.focusSettingsURL),
           let fallback = URL(string: "x-apple.systempreferences:") {
            NSWorkspace.shared.open(fallback)
        }
    }

    static func date(
        forMinutesAfterMidnight minutes: Int,
        calendar: Calendar = .current,
        referenceDate: Date = Date()
    ) -> Date {
        let clamped = min(1439, max(0, minutes))
        let startOfDay = calendar.startOfDay(for: referenceDate)
        return calendar.date(
            bySettingHour: clamped / 60,
            minute: clamped % 60,
            second: 0,
            of: startOfDay
        ) ?? startOfDay
    }

    static func minutesAfterMidnight(from date: Date, calendar: Calendar = .current) -> Int {
        let components = calendar.dateComponents([.hour, .minute], from: date)
        let total = (components.hour ?? 0) * 60 + (components.minute ?? 0)
        return min(1439, max(0, total))
    }
}
