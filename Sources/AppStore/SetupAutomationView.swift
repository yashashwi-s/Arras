import AppKit
import SwiftUI

/// Native macOS configuration view for Pro Smart Setup Switching.
struct SetupAutomationView: View {
    static let focusSettingsURL = URL(string: "x-apple.systempreferences:com.apple.Focus-Settings.extension")!

    @ObservedObject var controller: SetupAutomationController
    @ObservedObject var proStore: ArrasProStore
    let setups: [SavedDesktopSetup]
    var onOpenSavedSetups: (() -> Void)? = nil
    var onRequestProUpgrade: (() -> Void)? = nil

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showingUpgradeSheet = false

    private var hasProAccess: Bool { proStore.hasAccess(to: .feature(.smartSetups)) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if setups.isEmpty { emptySetupsHint }
            appearanceSection
            scheduleSection
            focusFilterSection
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.16), value: hasProAccess)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.16), value: controller.configuration.appearanceRulesEnabled)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.16), value: controller.configuration.timeRulesEnabled)
        .sheet(isPresented: $showingUpgradeSheet) {
            ProUpgradeSheet(feature: .smartSetups, store: proStore) { controller.reconcileProAccess() }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("setup-automation-view")
    }

    // MARK: - Sections

    private var emptySetupsHint: some View {
        HStack(spacing: 10) {
            Text("Save at least one setup first to assign automatic rules.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            if let onOpenSavedSetups {
                Button("Manage Saved Setups…", action: onOpenSavedSetups)
                    .controlSize(.small)
                    .accessibilityIdentifier("smart-setups-manage-setups")
                    .accessibilityHint("Opens Saved Setups to save or edit desktop layouts")
            }
        }
        .padding(12).frame(maxWidth: .infinity, alignment: .leading).settingsSectionSurface()
        .accessibilityIdentifier("smart-setups-empty-hint")
    }

    private var appearanceSection: some View {
        sectionCard("System Appearance", systemImage: "circle.lefthalf.filled") {
            Toggle("Switch automatically for Light and Dark appearance", isOn: toggleBinding(\.appearanceRulesEnabled))
                .accessibilityIdentifier("smart-setups-appearance-toggle")
                .accessibilityHint(proHint("Automatically switches your desktop setup when macOS changes between Light and Dark appearance"))
            VStack(alignment: .leading, spacing: 8) {
                appearanceRow("Light appearance", keyPath: \.lightModeSetupID, id: "smart-setups-light-picker",
                              hint: "Saved setup applied when macOS uses Light appearance")
                appearanceRow("Dark appearance", keyPath: \.darkModeSetupID, id: "smart-setups-dark-picker",
                              hint: "Saved setup applied when macOS uses Dark appearance")
            }
            .opacity(hasProAccess && !controller.configuration.appearanceRulesEnabled ? 0.65 : 1.0)
        }
        .accessibilityIdentifier("smart-setups-appearance-section")
    }

    private var scheduleSection: some View {
        sectionCard("Daytime & Evening", systemImage: "clock") {
            Toggle("Switch on a daytime and evening schedule", isOn: toggleBinding(\.timeRulesEnabled))
                .accessibilityIdentifier("smart-setups-schedule-toggle")
                .accessibilityHint(proHint("Automatically switches your desktop setup at the configured daytime and evening start times"))
            VStack(alignment: .leading, spacing: 10) {
                scheduleRow("Daytime", minutesKeyPath: \.daytimeStartMinutes, setupKeyPath: \.daytimeSetupID,
                            timeID: "smart-setups-daytime-time", pickerID: "smart-setups-daytime-picker")
                scheduleRow("Evening", minutesKeyPath: \.eveningStartMinutes, setupKeyPath: \.eveningSetupID,
                            timeID: "smart-setups-evening-time", pickerID: "smart-setups-evening-picker")
            }
            .opacity(hasProAccess && !controller.configuration.timeRulesEnabled ? 0.65 : 1.0)
            Text(controller.configuration.daytimeStartMinutes == controller.configuration.eveningStartMinutes
                 ? "Choose different start times for daytime and evening so scheduled switches can occur."
                 : "Scheduled rules take priority over appearance rules. Focus filters take priority over both.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityIdentifier("smart-setups-schedule-section")
    }

    private var focusFilterSection: some View {
        sectionCard("macOS Focus Filters", systemImage: "moon.circle") {
            Text("Link any Focus mode (Work, Personal, Sleep) to a saved setup in System Settings → Focus → Focus Filters → Arras.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if hasProAccess, let summary = activeFocusSummary {
                Text(summary).font(.caption.weight(.medium)).foregroundStyle(.primary)
                    .accessibilityIdentifier("smart-setups-active-focus-summary")
            }
            Button("Open Focus Settings…") {
                guard hasProAccess else { requestProUpgrade(); return }
                openFocusSettings()
            }
            .controlSize(.small)
            .accessibilityIdentifier("smart-setups-open-focus-settings")
            .accessibilityLabel(hasProAccess ? "Open Focus Settings" : "Open Focus Settings, Arras Pro")
            .accessibilityHint(proHint("Opens Focus in System Settings to configure Arras Focus Filters"))
        }
        .accessibilityIdentifier("smart-setups-focus-section")
    }

    // MARK: - Shared Row & Control Builders

    private func sectionCard<Content: View>(_ title: String, systemImage: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: systemImage).font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary).accessibilityHidden(true)
                Text(title).font(.subheadline.weight(.semibold)).accessibilityAddTraits(.isHeader)
                if !hasProAccess { ProBadge() }
                Spacer(minLength: 0)
            }
            content()
        }
        .padding(14).frame(maxWidth: .infinity, alignment: .leading).settingsSectionSurface()
    }

    private func appearanceRow(_ label: String, keyPath: WritableKeyPath<SetupAutomationConfiguration, UUID?>, id: String, hint: String) -> some View {
        HStack(spacing: 10) {
            Text(label).font(.system(size: 12)).foregroundStyle(.secondary).frame(width: 112, alignment: .leading)
            setupPicker(label: label, selection: setupBinding(for: keyPath), maxWidth: 220, id: id, hint: hint)
            Spacer(minLength: 0)
        }
    }

    private func scheduleRow(
        _ label: String, minutesKeyPath: WritableKeyPath<SetupAutomationConfiguration, Int>,
        setupKeyPath: WritableKeyPath<SetupAutomationConfiguration, UUID?>, timeID: String, pickerID: String
    ) -> some View {
        let lower = label.lowercased()
        return HStack(spacing: 10) {
            Text(label).font(.system(size: 12)).foregroundStyle(.secondary).frame(width: 64, alignment: .leading)
            lockedOrActive(label: "\(label) start time", hint: "Time of day when the \(lower) setup becomes active", id: timeID) {
                DatePicker("\(label) start time", selection: minutesBinding(for: minutesKeyPath), displayedComponents: .hourAndMinute)
                    .labelsHidden().datePickerStyle(.stepperField).controlSize(.small)
            }
            setupPicker(label: label, selection: setupBinding(for: setupKeyPath), maxWidth: 200, id: pickerID,
                        hint: "Saved setup applied during \(lower) hours")
            Spacer(minLength: 0)
        }
    }

    private func setupPicker(label: String, selection: Binding<UUID?>, maxWidth: CGFloat, id: String, hint: String) -> some View {
        lockedOrActive(label: "\(label) setup", hint: hint, id: id) {
            Picker("\(label) setup", selection: selection) {
                Text("None").tag(UUID?.none)
                ForEach(setups) { Text($0.name).tag(Optional($0.id)) }
            }
            .labelsHidden().controlSize(.small).frame(maxWidth: maxWidth, alignment: .leading)
        }
    }

    @ViewBuilder
    private func lockedOrActive<Control: View>(label: String, hint: String, id: String, @ViewBuilder control: () -> Control) -> some View {
        if hasProAccess {
            control().accessibilityLabel(label).accessibilityHint(hint).accessibilityIdentifier(id)
        } else {
            Button(action: requestProUpgrade) { control().allowsHitTesting(false).accessibilityHidden(true) }
                .buttonStyle(.plain)
                .accessibilityLabel("\(label), Arras Pro")
                .accessibilityHint("Requires Arras Pro. \(hint)")
                .accessibilityIdentifier(id)
        }
    }

    // MARK: - Bindings & Helpers

    private func proHint(_ unlocked: String) -> String {
        hasProAccess ? unlocked : "Requires Arras Pro. Opens the Pro upgrade sheet."
    }

    private func proBinding<Value>(get: @escaping () -> Value, set: @escaping (Value) -> Void) -> Binding<Value> {
        Binding(get: get) { newValue in guard hasProAccess else { requestProUpgrade(); return }; set(newValue) }
    }

    private func toggleBinding(_ keyPath: WritableKeyPath<SetupAutomationConfiguration, Bool>) -> Binding<Bool> {
        proBinding(get: { hasProAccess && controller.configuration[keyPath: keyPath] }, set: { controller.configuration[keyPath: keyPath] = $0 })
    }

    private func setupBinding(for keyPath: WritableKeyPath<SetupAutomationConfiguration, UUID?>) -> Binding<UUID?> {
        proBinding(
            get: { controller.configuration[keyPath: keyPath].flatMap { id in setups.contains { $0.id == id } ? id : nil } },
            set: { controller.configuration[keyPath: keyPath] = $0 }
        )
    }

    private func minutesBinding(for keyPath: WritableKeyPath<SetupAutomationConfiguration, Int>) -> Binding<Date> {
        proBinding(get: { Self.date(forMinutesAfterMidnight: controller.configuration[keyPath: keyPath]) },
                   set: { controller.configuration[keyPath: keyPath] = Self.minutesAfterMidnight(from: $0) })
    }

    private var activeFocusSummary: String? {
        guard controller.isFocusFilterActive else { return nil }
        let parts: [String] = [
            controller.activeFocusSetupID.map { id in setups.first { $0.id == id }?.name ?? "Saved setup" },
            controller.activeFocusDecoration.map { $0 == .none ? "Decorations off" : $0.displayName }
        ].compactMap { $0 }
        return parts.isEmpty ? nil : "Active Focus filter: \(parts.joined(separator: " · "))"
    }

    private func requestProUpgrade() {
        if let onRequestProUpgrade { onRequestProUpgrade() } else { showingUpgradeSheet = true }
    }

    private func openFocusSettings() {
        if !NSWorkspace.shared.open(Self.focusSettingsURL), let fallback = URL(string: "x-apple.systempreferences:") {
            NSWorkspace.shared.open(fallback)
        }
    }

    static func date(forMinutesAfterMidnight minutes: Int, calendar: Calendar = .current, referenceDate: Date = Date()) -> Date {
        let clamped = AppStoreGraphics.clamp(minutes, min: 0, max: 1439)
        let startOfDay = calendar.startOfDay(for: referenceDate)
        return calendar.date(bySettingHour: clamped / 60, minute: clamped % 60, second: 0, of: startOfDay) ?? startOfDay
    }

    static func minutesAfterMidnight(from date: Date, calendar: Calendar = .current) -> Int {
        let c = calendar.dateComponents([.hour, .minute], from: date)
        return AppStoreGraphics.clamp((c.hour ?? 0) * 60 + (c.minute ?? 0), min: 0, max: 1439)
    }
}
