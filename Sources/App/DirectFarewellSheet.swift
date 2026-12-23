#if !ARRAS_APP_STORE
import AppKit
import SwiftUI

// MARK: - Shared Sheet Chrome

private struct DirectMigrationSheetLayout<Body: View, Footer: View>: View {
    let title: String
    let contentSpacing: CGFloat
    let errorMessage: String?
    let errorID: String
    @ViewBuilder let content: () -> Body
    @ViewBuilder let footer: () -> Footer
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 16) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable().interpolation(.high).frame(width: 52, height: 52).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: contentSpacing) {
                    Text(title).font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
                    content()
                    if let errorMessage {
                        Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                            .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier(errorID)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(20)
            Divider()
            HStack(spacing: 10) { Spacer(); footer() }.padding(.horizontal, 20).padding(.vertical, 14)
        }
        .frame(width: 460)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: errorMessage)
    }
}

// MARK: - Direct Top-of-Window Migration Banner

/// Prominent top banner shown in the final Direct (GitHub 2.6.0) Settings window.
struct DirectMigrationBannerView: View {
    @ObservedObject var manager: PhotoManager
    var now: () -> Date = Date.init
    var calendar: Calendar = .current

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var calendarDayRevision = 0
    @State private var isMoving = false
    @State private var copiedOfferCode = false
    @State private var errorMessage: String?
    @State private var waitingForInstall = false

    var body: some View {
        let _ = calendarDayRevision
        let currentDate = now()
        let discountActive = MigrationOfferPolicy.isDiscountActive(now: currentDate, calendar: calendar)
        let offerCode = MigrationOfferPolicy.activeOfferCode(now: currentDate, calendar: calendar)

        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable().interpolation(.high)
                    .frame(width: 40, height: 40)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 4) {
                    Text("Arras has moved to the Mac App Store")
                        .font(.title3.weight(.semibold))
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier("direct-banner-title")

                    Text("Arras is now free on the Mac App Store. This GitHub version won’t get new features or updates. Move to the App Store edition to keep getting them. Your widgets come with you in one click.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("direct-banner-body")
                }
            }

            if discountActive, let offerCode {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Arras Pro is a one-time purchase that adds seasonal decorations, Film Lab, hanging frames, frame materials, cutout stickers, 3D depth, and back-of-photo notes. Early users get 20% off until \(MigrationOfferPolicy.discountDeadlineText) only.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("direct-banner-pro-discount")

                    HStack(spacing: 8) {
                        Text("Offer code:")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text(offerCode)
                            .font(.system(.caption, design: .monospaced).weight(.semibold))
                            .textSelection(.enabled)
                            .accessibilityIdentifier("direct-banner-offer-code")
                        Button(copiedOfferCode ? "Copied" : "Copy") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(offerCode, forType: .string)
                            copiedOfferCode = true
                        }
                        .controlSize(.mini)
                        .accessibilityIdentifier("direct-banner-copy-code")

                        Spacer(minLength: 8)

                        Button("Redeem 20% Off…") {
                            MigrationTelemetry.recordMoveClicked(source: .banner)
                            NSWorkspace.shared.open(MigrationOfferPolicy.offerRedeemURL(now: now(), calendar: calendar))
                        }
                        .buttonStyle(.link)
                        .font(.caption.weight(.medium))
                        .accessibilityIdentifier("direct-banner-discount-link")
                        .accessibilityHint("Opens the App Store with the offer code filled in")
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 7))
                }
            }

            HStack(spacing: 10) {
                Button(action: startMove) {
                    HStack(spacing: 6) {
                        if isMoving { ProgressView().controlSize(.small) }
                        Text(isMoving ? "Opening…" : MigrationOfferPolicy.farewellPrimaryButtonTitle(now: currentDate, calendar: calendar))
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)
                .disabled(isMoving)
                .accessibilityIdentifier("direct-banner-move-button")

                if !discountActive {
                    Button("Open App Store Page") {
                        MigrationTelemetry.recordMoveClicked(source: .banner)
                        NSWorkspace.shared.open(MigrationOfferPolicy.migrationDestinationURL)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.regular)
                    .accessibilityIdentifier("direct-banner-store-link")
                }

                Spacer(minLength: 0)
            }

            if waitingForInstall {
                Label(MigrationOfferPolicy.waitingForInstallMessage, systemImage: "arrow.down.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("direct-banner-waiting")
            }

            if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("direct-banner-error")
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .settingsSectionSurface()
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 6)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: isMoving)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: errorMessage)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: waitingForInstall)
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
            calendarDayRevision &+= 1
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("direct-migration-banner")
    }

    private func startMove() {
        guard !isMoving else { return }
        isMoving = true
        errorMessage = nil
        MigrationTelemetry.recordMoveClicked(source: .banner)
        let sourceDirectory = manager.storageDir

        Task { @MainActor in
            defer { isMoving = false }
            do {
                let outcome = try await EditionMigrationCoordinator.performDirectMoveToAppStore(
                    libraryDirectory: sourceDirectory
                )
                waitingForInstall = outcome != .handedOffToAppStoreApp
                EditionMigrationCoordinator.markDirectFarewellShown()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}

// MARK: - Direct Farewell Sheet

/// One-time first-launch sheet for the final Direct edition (2.6.0).
struct DirectFarewellSheet: View {
    let libraryDirectory: URL
    var source: MigrationTelemetry.Source = .farewell
    var now: () -> Date = Date.init
    var calendar: Calendar = .current
    var onMoveCompleted: ((EditionMigrationCoordinator.DirectMoveOutcome) -> Void)? = nil
    var onDismiss: (() -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var calendarDayRevision = 0
    @State private var isMoving = false
    @State private var errorMessage: String?
    @State private var copiedOfferCode = false
    @State private var waitingForInstall = false

    init(libraryDirectory: URL, source: MigrationTelemetry.Source = .farewell, now: @escaping () -> Date = Date.init, calendar: Calendar = .current,
         onMoveCompleted: ((EditionMigrationCoordinator.DirectMoveOutcome) -> Void)? = nil, onDismiss: (() -> Void)? = nil) {
        self.libraryDirectory = libraryDirectory; self.source = source; self.now = now; self.calendar = calendar
        self.onMoveCompleted = onMoveCompleted; self.onDismiss = onDismiss
    }

    @MainActor
    init(manager: PhotoManager, source: MigrationTelemetry.Source = .farewell, now: @escaping () -> Date = Date.init, calendar: Calendar = .current,
         onMoveCompleted: ((EditionMigrationCoordinator.DirectMoveOutcome) -> Void)? = nil, onDismiss: (() -> Void)? = nil) {
        self.init(libraryDirectory: manager.storageDir, source: source, now: now, calendar: calendar,
                  onMoveCompleted: onMoveCompleted, onDismiss: onDismiss)
    }

    var body: some View {
        let _ = calendarDayRevision
        let currentDate = now()
        DirectMigrationSheetLayout(
            title: "Move to the Mac App Store", contentSpacing: 10,
            errorMessage: errorMessage, errorID: "direct-farewell-error"
        ) {
            Text(MigrationOfferPolicy.farewellBody(now: currentDate, calendar: calendar))
                .font(.body).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("direct-farewell-body")

            if let offerCode = MigrationOfferPolicy.activeOfferCode(now: currentDate, calendar: calendar) {
                HStack(spacing: 8) {
                    Text("Offer code:").font(.caption).foregroundStyle(.secondary)
                    Text(offerCode).font(.system(.caption, design: .monospaced).weight(.semibold))
                        .textSelection(.enabled).accessibilityIdentifier("direct-farewell-offer-code")
                    Button(copiedOfferCode ? "Copied" : "Copy Code") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(offerCode, forType: .string)
                        copiedOfferCode = true
                    }
                    .controlSize(.small).accessibilityIdentifier("direct-farewell-copy-code-button")
                    Spacer(minLength: 0)
                    Button("Redeem…") {
                        MigrationTelemetry.recordMoveClicked(source: source)
                        NSWorkspace.shared.open(MigrationOfferPolicy.offerRedeemURL(now: now(), calendar: calendar))
                    }
                    .buttonStyle(.link).font(.caption.weight(.medium))
                    .accessibilityIdentifier("direct-farewell-redeem-button")
                    .accessibilityHint("Opens the App Store with the offer code filled in")
                }
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
            }

            if waitingForInstall {
                Label(MigrationOfferPolicy.waitingForInstallMessage, systemImage: "arrow.down.circle")
                    .font(.callout).fixedSize(horizontal: false, vertical: true)
                    .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 7))
                    .accessibilityIdentifier("direct-farewell-waiting")
            } else {
                Text("You can also move anytime from “\(MigrationOfferPolicy.moveMenuItemTitle)” in the menu bar.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("direct-farewell-menu-reminder")
            }
        } footer: {
            if waitingForInstall {
                Button("Done") { onDismiss?(); dismiss() }
                    .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("direct-farewell-done-button")
            } else {
                Button("Not Now") {
                    EditionMigrationCoordinator.markDirectFarewellShown()
                    onDismiss?()
                    dismiss()
                }
                .keyboardShortcut(.cancelAction).disabled(isMoving)
                .accessibilityIdentifier("direct-farewell-not-now-button")
                .accessibilityHint("Dismisses this notice. Move to App Store remains in the menu bar.")

                Button(action: startMove) {
                    HStack(spacing: 6) {
                        if isMoving { ProgressView().controlSize(.small) }
                        Text(isMoving ? "Opening…" : MigrationOfferPolicy.farewellPrimaryButtonTitle(now: currentDate, calendar: calendar))
                    }
                }
                .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(isMoving)
                .accessibilityIdentifier("direct-farewell-move-button")
                .accessibilityHint("Opens Arras from the Mac App Store and sends it your widgets. Nothing here is changed.")
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: isMoving)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: waitingForInstall)
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
            calendarDayRevision &+= 1
        }
        .accessibilityIdentifier("direct-farewell-sheet")
    }

    private func startMove() {
        guard !isMoving else { return }
        isMoving = true
        errorMessage = nil
        MigrationTelemetry.recordMoveClicked(source: source)
        let sourceDirectory = libraryDirectory

        Task { @MainActor in
            defer { isMoving = false }
            do {
                let outcome = try await EditionMigrationCoordinator.performDirectMoveToAppStore(
                    libraryDirectory: sourceDirectory
                )
                EditionMigrationCoordinator.markDirectFarewellShown()
                onMoveCompleted?(outcome)
                if outcome == .handedOffToAppStoreApp {
                    onDismiss?()
                    dismiss()
                } else {
                    // Stay open to explain that the widgets follow automatically once the
                    // App Store version is installed and opened.
                    waitingForInstall = true
                }
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}

// MARK: - Direct Post-Migration Removal Sheet

/// Shown after the Mac App Store edition reports a completed import. When some items could
/// not be read there, the prompt says so and recommends keeping this version.
struct DirectPostMigrationRemovalSheet: View {
    let totalItems: Int
    let skippedItems: Int
    let libraryDirectory: URL
    var bundleURL: URL = Bundle.main.bundleURL
    var disableLaunchAtLogin: () -> Void
    var onRemoved: (() -> Void)? = nil
    /// Runs once the library itself is in the Trash, so quitting doesn't save it back.
    var onLibraryTrashed: () -> Void = {}
    var onKeep: (() -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @State private var deleteLibraryData = false
    @State private var isRemoving = false
    @State private var errorMessage: String?

    init(totalItems: Int, skippedItems: Int = 0, libraryDirectory: URL, bundleURL: URL = Bundle.main.bundleURL,
         disableLaunchAtLogin: @escaping () -> Void, onRemoved: (() -> Void)? = nil, onKeep: (() -> Void)? = nil) {
        self.totalItems = totalItems; self.skippedItems = skippedItems
        self.libraryDirectory = libraryDirectory; self.bundleURL = bundleURL
        self.disableLaunchAtLogin = disableLaunchAtLogin
        self.onRemoved = onRemoved; self.onKeep = onKeep
    }

    @MainActor
    init(totalItems: Int, skippedItems: Int = 0, manager: PhotoManager, bundleURL: URL = Bundle.main.bundleURL,
         onRemoved: (() -> Void)? = nil, onKeep: (() -> Void)? = nil) {
        self.init(totalItems: totalItems, skippedItems: skippedItems, libraryDirectory: manager.storageDir, bundleURL: bundleURL,
                  disableLaunchAtLogin: { manager.setLaunchAtLogin(false) }, onRemoved: onRemoved, onKeep: onKeep)
        onLibraryTrashed = { manager.libraryWasRemoved = true }
    }

    var body: some View {
        DirectMigrationSheetLayout(
            title: skippedItems > 0 ? "Some Items Stayed Here" : "Remove Old Version?", contentSpacing: 12,
            errorMessage: errorMessage, errorID: "direct-removal-error"
        ) {
            Text(MigrationOfferPolicy.directRemovalPrompt(totalItems: totalItems, skippedItems: skippedItems))
                .font(.body).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("direct-removal-prompt")

            // Skipped items exist only in the old library, so never offer to trash it then.
            if skippedItems == 0 {
                VStack(alignment: .leading, spacing: 4) {
                    Toggle("Also move the old library to the Trash", isOn: $deleteLibraryData)
                        .toggleStyle(.checkbox).disabled(isRemoving)
                        .accessibilityIdentifier("direct-removal-delete-library-toggle")
                    Text("Arras from the App Store keeps its own copy. You can restore the old folder from the Trash until you empty it.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                .padding(12).frame(maxWidth: .infinity, alignment: .leading).settingsSectionSurface()
            }
        } footer: {
            Button("Keep it", role: .cancel) {
                disableLaunchAtLogin()
                dismiss()
                if let onKeep { onKeep() } else { NSApp.terminate(nil) }
            }
            .keyboardShortcut(.cancelAction).disabled(isRemoving)
            .accessibilityIdentifier("direct-removal-keep-button")
            .accessibilityHint("Leaves the previous version of Arras installed and quits it.")

            // Return must never accept an irreversible action by default.
            Button("Remove old version", role: .destructive, action: removeOldVersion)
                .buttonStyle(.bordered).disabled(isRemoving)
                .accessibilityIdentifier("direct-removal-confirm-button")
                .accessibilityHint("Turns off Launch at Login and moves the previous Arras app to the Trash.")
        }
        .accessibilityIdentifier("direct-post-migration-removal-sheet")
    }

    private func removeOldVersion() {
        guard !isRemoving else { return }
        isRemoving = true
        errorMessage = nil
        do {
            try EditionMigrationCoordinator.trashOldDirectEdition(
                bundleURL: bundleURL, libraryDirectory: libraryDirectory,
                deleteLibraryData: deleteLibraryData && skippedItems == 0, disableLaunchAtLogin: disableLaunchAtLogin
            )
            if deleteLibraryData && skippedItems == 0 { onLibraryTrashed() }
            dismiss()
            if let onRemoved { onRemoved() } else { NSApp.terminate(nil) }
        } catch {
            isRemoving = false
            errorMessage = error.localizedDescription
        }
    }
}

// MARK: - AppKit Sheet & Window Presenter

@MainActor
enum DirectMigrationPresenter {
    private static let modal = MigrationModalPresenter()

    static func presentFarewell(manager: PhotoManager, source: MigrationTelemetry.Source = .farewell, parentWindow: NSWindow? = nil, now: @escaping () -> Date = Date.init,
                                onMoveCompleted: ((EditionMigrationCoordinator.DirectMoveOutcome) -> Void)? = nil) {
        present("Move to the Mac App Store", on: parentWindow) {
            DirectFarewellSheet(manager: manager, source: source, now: now, onMoveCompleted: onMoveCompleted, onDismiss: dismissCurrent)
        }
    }

    static func presentPostMigrationRemoval(totalItems: Int, skippedItems: Int = 0, manager: PhotoManager,
                                            parentWindow: NSWindow? = nil, onRemoved: (() -> Void)? = nil) {
        present("Remove Old Version", on: parentWindow) {
            DirectPostMigrationRemovalSheet(
                totalItems: totalItems, skippedItems: skippedItems, manager: manager,
                onRemoved: { dismissCurrent(); if let onRemoved { onRemoved() } else { NSApp.terminate(nil) } },
                // Widgets already moved, so the old app has nothing left to show: quit it.
                onKeep: { dismissCurrent(); NSApp.terminate(nil) }
            )
        }
    }

    static func dismissCurrent() { modal.dismissCurrent() }

    private static func present<V: View>(_ title: String, on parentWindow: NSWindow?, _ makeView: () -> V) {
        modal.present(title: title, parentWindow: parentWindow, deduplicate: false, content: makeView)
    }
}
#endif
