import SwiftUI
import UniformTypeIdentifiers

/// App-wide behavior and recovery, separate from individual photo editing.
struct PreferencesView: View {
    @ObservedObject var manager: PhotoManager
    @ObservedObject var navigation: SettingsNavigation
    var onMenuUpdate: (() -> Void)?

    @ObservedObject private var hotKeys = HotKeyManager.shared
    @ObservedObject private var menuBar = MenuBarCustomization.shared
    #if ARRAS_APP_STORE
    @ObservedObject private var proStore = ArrasProStore.shared
    @ObservedObject private var decorations = DesktopDecorationsController.shared
    @ObservedObject private var setupAutomation = SetupAutomationController.shared
    @State private var savedSetupsList: [SavedDesktopSetup] = []
    @State private var pendingDecorationPreview: DesktopDecorationKind?
    @State private var showingProSheet = false
    @State private var showingCreditsSheet = false
    @State private var showingSharedFramesSheet = false
    #endif

    @AppStorage(RemovalConfirmation.skipSettingsKey, store: RemovalConfirmation.preferenceStore) private var skipRemovalConfirmation = false

    @State private var showingSetups = false
    @State private var isPresented = false
    @State private var repositoryStars: Int?
    @State private var starsFocusRequest = UUID()

    private struct StarsRefreshID: Hashable {
        let tab: MainWindowView.Tab
        let focus: UUID
    }

    @State private var snapEnabled = SnapEngine.shared.isEnabled
    @State private var snapOtherApps = SnapEngine.shared.includesOtherApps

    @AppStorage("backup.includeSettings") private var includeSettingsInBackup = false
    @AppStorage("backup.archivalQuality") private var archivalQuality = false
    @AppStorage("backup.applySettingsOnImport") private var applySettingsOnImport = false

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Make Arras work your way").font(.title3.weight(.semibold))
                        caption("These settings apply across your desktops. Edit individual photos from the Photos tab.")
                    }
                    general
                    #if ARRAS_APP_STORE
                    decorationsSection.id("decorations")
                    smartSetupsSection.id("smart-setups")
                    proSection.id("arras-pro")
                    #endif
                    positioning
                    shortcut
                    #if ARRAS_APP_STORE
                    updates.id("updates")
                    #else
                    updates.id("updates")
                        .accessibilityIdentifier("settings-updates")
                    #endif
                    backup
                    menuBarSection
                    HStack {
                        #if ARRAS_APP_STORE
                        Text("\(Constants.appName) \(Constants.version) · Mac App Store").foregroundStyle(.secondary)
                            .accessibilityIdentifier("preferences-version")
                        #else
                        Text("\(Constants.appName) \(Constants.version) · GitHub (Final)").foregroundStyle(.secondary)
                            .accessibilityIdentifier("preferences-version")
                        #endif
                        Spacer()
                        Link(destination: Constants.repositoryURL) {
                            HStack(spacing: 6) {
                                Label("Star on GitHub", systemImage: "star")
                                if let repositoryStars {
                                    Text(repositoryStars.formatted()).monospacedDigit()
                                }
                            }
                        }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .accessibilityLabel(repositoryStars.map { "Star on GitHub, \($0) stars" } ?? "Star on GitHub")
                            .accessibilityHint("Opens the Arras repository in your browser")
                    }
                    .font(.system(size: 11))
                }
                .padding(20)
            }
            .onAppear {
                isPresented = true
                #if ARRAS_APP_STORE
                reloadSavedSetups()
                #endif
                revealRequestedSection(using: proxy)
            }
            .onDisappear { isPresented = false }
            .task(id: StarsRefreshID(tab: navigation.selection, focus: starsFocusRequest)) {
                // Hosted view tests must not create third-party network traffic.
                guard navigation.selection == .preferences, !PhotoManager.isUnitTestHost else { return }
                let count = await RepositoryStarsStore.shared.count()
                guard !Task.isCancelled else { return }
                repositoryStars = count
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { note in
                // The managed Settings window is retained when closed. Focus
                // also refreshes its cached count when it reopens on this tab.
                guard navigation.selection == .preferences,
                      let window = note.object as? NSWindow,
                      window === AppDelegate.current?.settingsWindow else { return }
                starsFocusRequest = UUID()
            }
            .onChange(of: navigation.updatesRequest) { _, _ in
                if isPresented { revealRequestedSection(using: proxy) }
            }
            #if ARRAS_APP_STORE
            .onChange(of: navigation.decorationsRequest) { _, _ in
                if isPresented { revealRequestedSection(using: proxy) }
            }
            .onChange(of: navigation.proRequest) { _, _ in
                if isPresented { revealRequestedSection(using: proxy) }
            }
            #endif
        }
        .disclosureGroupStyle(FullRowDisclosureStyle())
        .sheet(isPresented: $showingSetups) {
            SavedSetupsView(manager: manager, onChange: {
                #if ARRAS_APP_STORE
                reloadSavedSetups()
                #endif
                onMenuUpdate?()
            })
        }
        #if ARRAS_APP_STORE
        .sheet(item: $pendingDecorationPreview) { lockedKind in
            ProUpgradeSheet(
                feature: .decorations,
                store: proStore,
                onUnlocked: {
                    decorations.setActiveDecoration(lockedKind)
                    decorations.reconcileProAccess()
                    manager.syncDesktopDecorationsAndFilmScheduler()
                    onMenuUpdate?()
                }
            ) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(lockedKind.displayName)
                        .font(.subheadline.weight(.semibold))
                    Text(lockedKind.detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    ProFeatureDefaultPreview(feature: .decorations)
                }
            }
        }
        .sheet(isPresented: $showingProSheet) {
            ProUpgradeSheet(
                feature: .decorations,
                store: proStore,
                onUnlocked: {
                    decorations.reconcileProAccess()
                    setupAutomation.reconcileProAccess()
                    manager.refreshAllLiveAppearancesForProAccessChange()
                    onMenuUpdate?()
                }
            )
        }
        .sheet(isPresented: $showingCreditsSheet) {
            CreditsConsentSheet(store: proStore)
        }
        .sheet(isPresented: $showingSharedFramesSheet) {
            SharedFramesView(proStore: proStore, showsDismissFooter: true)
        }
        #endif
    }

    private func revealRequestedSection(using proxy: ScrollViewProxy) {
        if navigation.updatesRequest != nil {
            proxy.scrollTo("updates", anchor: .top)
            navigation.updatesRequest = nil
            return
        }
        #if ARRAS_APP_STORE
        if navigation.decorationsRequest != nil {
            proxy.scrollTo("decorations", anchor: .top)
            navigation.decorationsRequest = nil
            return
        }
        if navigation.proRequest != nil {
            proxy.scrollTo("arras-pro", anchor: .top)
            navigation.proRequest = nil
        }
        #endif
    }

    // MARK: - General

    private var general: some View {
        section("Everyday behavior", icon: "gearshape") {
            Toggle("Launch at Login", isOn: Binding(
                get: { manager.launchAtLogin },
                set: { manager.setLaunchAtLogin($0); onMenuUpdate?() }
            ))
            .accessibilityHint("Starts \(Constants.appName) automatically when you log in")

            Toggle("Confirm removal in Settings", isOn: Binding(
                get: { !skipRemovalConfirmation }, set: { skipRemovalConfirmation = !$0 }
            ))
            .help("Menu-bar removal always asks for confirmation.")

        }
    }

    #if ARRAS_APP_STORE
    private var decorationsSection: some View {
        section("Desktop decorations", icon: "sparkles") {
            DesktopDecorationsView(
                controller: decorations,
                hasProAccess: proStore.hasProAccess,
                onRequestProPreview: { lockedKind in
                    pendingDecorationPreview = lockedKind
                }
            )
        }
    }

    private var smartSetupsSection: some View {
        section("Smart setup switching", icon: "rectangle.stack.badge.play") {
            SetupAutomationView(
                controller: setupAutomation,
                proStore: proStore,
                setups: savedSetupsList,
                onOpenSavedSetups: { showingSetups = true }
            )
        }
    }

    private func reloadSavedSetups() {
        savedSetupsList = (try? DesktopSetupLibrary.read(in: manager.storageDir).setups) ?? []
    }

    private var proSection: some View {
        section("Arras Pro", icon: "star.square.on.square") {
            if proStore.isEarlyBuyer {
                Text(ArrasProStore.earlyBuyerQuietMessage)
                    .font(.subheadline.weight(.medium))
                caption("Includes \(proStore.creditsBalance) credits for upcoming AI features.")
            } else if proStore.hasPurchasedPro {
                Text("Arras Pro is unlocked on this Mac.")
                    .font(.subheadline.weight(.medium))
                if proStore.creditsBalance > 0 {
                    caption("Includes \(proStore.creditsBalance) starter credits for upcoming AI tools.")
                }
            } else if proStore.isTrialActive {
                Text("Free trial active — \(proStore.trialDaysRemaining) \(proStore.trialDaysRemaining == 1 ? "day" : "days") remaining.")
                    .font(.subheadline.weight(.medium))
                HStack(spacing: 8) {
                    Button("Unlock Pro, \(proStore.proDisplayPrice)") {
                        showingProSheet = true
                    }
                    .controlSize(.small)
                    if proStore.isTwentyPercentDiscountActive {
                        Button("Redeem Offer Code…") {
                            _ = proStore.presentOfferCodeRedeemSheet()
                        }
                        .controlSize(.small)
                    }
                }
            } else {
                caption("Seasonal decorations, Film Lab, hanging frames, frame materials, Googly Eyes styles, cutout stickers & 3D depth, back-of-photo notes, and smart setup switching. One-time purchase (\(proStore.proDisplayPrice)) with a 14-day free trial and 4 starter credits.")
                HStack(spacing: 8) {
                    if proStore.canStartFreeTrial {
                        Button("Try Pro free for 14 days") {
                            Task { @MainActor in
                                if await proStore.startFreeTrialWithStoreKit() {
                                    decorations.reconcileProAccess()
                                    setupAutomation.reconcileProAccess()
                                    manager.refreshAllLiveAppearancesForProAccessChange()
                                    onMenuUpdate?()
                                }
                            }
                        }
                        .controlSize(.small)
                    }
                    Button("Unlock Pro, \(proStore.proDisplayPrice)") {
                        showingProSheet = true
                    }
                    .controlSize(.small)
                    Button("Restore Purchases") {
                        Task { await proStore.restorePurchases() }
                    }
                    .controlSize(.small)
                }
                if proStore.isTwentyPercentDiscountActive {
                    Button("Redeem Offer Code…") {
                        _ = proStore.presentOfferCodeRedeemSheet()
                    }
                    .buttonStyle(.link)
                    .font(.caption)
                }
            }

            Divider().padding(.vertical, 2)

            DisclosureGroup("Upcoming in later releases") {
                VStack(alignment: .leading, spacing: 8) {
                    caption("AI rescue & motion Credits (Living Portrait, Restore & Colorize, Smart Edge Uncrop, Clean Distraction) and Shared Frames are planned for later releases. You can review their privacy and sharing controls here.")
                    HStack(spacing: 8) {
                        Button("AI Credits & Tools…") {
                            showingCreditsSheet = true
                        }
                        .controlSize(.small)
                        Button("Shared Frames…") {
                            showingSharedFramesSheet = true
                        }
                        .controlSize(.small)
                    }
                }
                .padding(.top, 4)
            }
        }
    }
    #endif

    private var positioning: some View {
        section("Moving & aligning", icon: "arrow.up.left.and.arrow.down.right") {
            Toggle("Snap photos and collages into alignment", isOn: $snapEnabled)
                .onChange(of: snapEnabled) { _, value in SnapEngine.shared.isEnabled = value }
                .accessibilityHint("Aligns photos to screen edges and other photos while you drag")

            Toggle("Also snap to other apps' windows", isOn: $snapOtherApps)
                .onChange(of: snapOtherApps) { _, value in SnapEngine.shared.includesOtherApps = value }
                .disabled(!snapEnabled)
                .accessibilityHint("Aligns photos to other applications' windows and to the system's desktop widgets")
            caption("Hold Command while dragging to ignore snapping. Hold Shift to move along one axis.")
            if snapOtherApps && snapEnabled {
                caption("Uses window positions, never window contents.")
            }
        }
    }

    // MARK: - Shortcut

    private var shortcut: some View {
        section("Desktop shortcut", icon: "keyboard") {
            VStack(alignment: .leading, spacing: 10) {
                Toggle("Show / hide all widgets", isOn: Binding(
                    get: { hotKeys.isEnabled },
                    set: { hotKeys.isEnabled = $0; onMenuUpdate?() }
                ))

                HStack {
                    Text("Shortcut").foregroundStyle(.secondary)
                    Spacer()
                    ShortcutRecorder(
                        shortcut: Binding(
                            get: { hotKeys.shortcut },
                            set: { hotKeys.shortcut = $0; onMenuUpdate?() }
                        ),
                        isEnabled: hotKeys.isEnabled
                    )
                }

                if hotKeys.isEnabled && !hotKeys.isRegistered {
                    Label("In use by another app", systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(.orange)
                        .labelStyle(.titleAndIcon)
                }
            }
            caption("Temporarily clear your desktop, then bring your photos and collages back with the same shortcut.")
        }
    }

    // MARK: - Menu bar

    private var menuBarSection: some View {
        section("Menu bar", icon: "menubar.rectangle") {
            caption("Quick access to clipboard images, screen capture, PDF pages and slideshows.")
            VStack(alignment: .leading, spacing: 12) {
                Text("Show in the Arras menu").font(.subheadline.weight(.medium))
                caption("Turn on a command here, then open Arras in the menu bar. Photo import commands appear under Add.")

                ForEach(MenuBarCustomization.Item.allCases) { item in
                    Toggle(isOn: Binding(
                        get: { menuBar.isVisible(item) },
                        set: { menuBar.setVisible(item, $0); onMenuUpdate?() }
                    )) {
                        VStack(alignment: .leading, spacing: 0) {
                            Text(item.title)
                            Text(item.detail)
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }

    // MARK: - Updates

    private var updates: some View {
        section("Updates", icon: "arrow.triangle.2.circlepath") {
            #if ARRAS_APP_STORE
            caption("Updates are provided by the Mac App Store. Manage automatic updates in App Store settings.")
            Button("Check for Updates") { AppStoreUpdates.checkForUpdates() }
                .controlSize(.small)
                .accessibilityIdentifier("settings-update-action")
                .accessibilityHint("Opens the Updates page in the Mac App Store")
            #else
            Text("This is the final direct-download release of Arras.")
                .font(.subheadline.weight(.medium))
            caption("It keeps working on this Mac without limits, and new features ship free on the Mac App Store.")
            Button(MigrationOfferPolicy.farewellPrimaryButtonTitle()) {
                DirectMigrationPresenter.presentFarewell(
                    manager: manager,
                    parentWindow: AppDelegate.current?.settingsWindow
                )
            }
            .controlSize(.small)
            .accessibilityIdentifier("settings-update-action")
            #endif
        }
    }

    // MARK: - Backup & transfer

    private var backup: some View {
        section("Setups & backup", icon: "externaldrive") {
            caption("Saved Setups keeps different arrangements on this Mac. A backup packages your current desktop and stored media for recovery or another Mac.")
            Button("Saved Setups…", systemImage: "rectangle.stack") { showingSetups = true }
            HStack(spacing: 8) {
                Button("Export Backup…") { exportBackup() }
                Button("Import Backup…") { importBackup() }
            }
            Divider().padding(.vertical, 2)
            #if ARRAS_APP_STORE
            VStack(alignment: .leading, spacing: 8) {
                Text("Moving from the direct-download app?").font(.subheadline.weight(.medium))
                caption("Import its library to bring over photos, saved setups and custom fonts. Your original library stays untouched. Linked folders need to be selected again.")
                HStack(spacing: 8) {
                    Button("Import Existing Arras Library…") {
                        EditionMigrationPresenter.present(
                            manager: manager,
                            parentWindow: AppDelegate.current?.settingsWindow,
                            openedFromHandoff: false,
                            onMenuUpdate: onMenuUpdate
                        )
                    }
                    .disabled(!manager.canImportExistingLibrary)
                    .accessibilityIdentifier("import-existing-library")
                }
                if !manager.canImportExistingLibrary {
                    caption("This desktop already has saved content. Use Import Backup to merge an exported .arras layout.")
                }
            }
            Divider().padding(.vertical, 2)
            #endif
            DisclosureGroup("Backup options") {
                VStack(alignment: .leading, spacing: 10) {
                    Toggle("Include app settings when exporting", isOn: $includeSettingsInBackup)
                    Toggle("Apply app settings when importing", isOn: $applySettingsOnImport)
                    #if ARRAS_APP_STORE
                    caption("Settings can include your shortcut, login behavior and privacy choices. Leave these off to transfer only the desktop.")
                    #else
                    caption("Settings can include your shortcut, login behavior, updates and privacy choices. Leave these off to transfer only the desktop.")
                    #endif
                    Toggle("Archive-quality export", isOn: $archivalQuality)
                    caption("Preserves Arras’s stored files exactly and records their quality. It cannot recover originals that were resized before storage.")
                }
            }
        }
    }

    private func exportBackup() {
        let groups: Set<ExportedPreferences.Group> =
            includeSettingsInBackup ? Set(ExportedPreferences.Group.allCases) : []

        let panel = NSSavePanel()
        panel.allowedContentTypes = [BackupFormat.exportType]
        panel.nameFieldStringValue = "Arras Backup.\(BackupFormat.currentExtension)"
        panel.prompt = "Export"
        panel.message = "Where should the backup go?"
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }

        let quality = archivalQuality
        Task { @MainActor in
            do {
                let report = try await manager.exportLayoutInBackground(to: url, preferenceGroups: groups,
                                                                        archivalQuality: quality)
                LayoutArchiveExportFlow.present(report)
            } catch {
                LayoutArchiveExportFlow.present(error: error, title: "Couldn't Export Backup")
            }
        }
    }

    private func importBackup() {
        let panel = NSOpenPanel()
        // Both, so backups written before the rename still open.
        panel.allowedContentTypes = BackupFormat.importTypes
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.prompt = "Import"
        panel.message = "Choose an Arras backup"
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        LayoutArchiveImportFlow.present(
            url: url,
            manager: manager,
            applySettings: applySettingsOnImport,
            onMenuUpdate: onMenuUpdate,
            onPreferencesApplied: {
                snapEnabled = SnapEngine.shared.isEnabled
                snapOtherApps = SnapEngine.shared.includesOtherApps
            }
        )
    }

    // MARK: - Building blocks

    private func section<Content: View>(_ title: String, icon: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(title, systemImage: icon)
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .settingsSectionSurface()
        .toggleStyle(.checkbox)
        .font(.system(size: 12))
    }

    private func caption(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}
