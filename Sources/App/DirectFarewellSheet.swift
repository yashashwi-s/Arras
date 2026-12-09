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

// MARK: - Direct Farewell Sheet

/// One-time first-launch sheet for the final Direct edition (2.6.0).
struct DirectFarewellSheet: View {
    let libraryDirectory: URL
    var source: MigrationTelemetry.Source = .farewell
    var now: Date = Date()
    var calendar: Calendar = .current
    var onMoveCompleted: ((EditionMigrationCoordinator.DirectMoveOutcome) -> Void)? = nil
    var onDismiss: (() -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isMoving = false
    @State private var errorMessage: String?
    @State private var copiedOfferCode = false

    init(libraryDirectory: URL, source: MigrationTelemetry.Source = .farewell, now: Date = Date(), calendar: Calendar = .current,
         onMoveCompleted: ((EditionMigrationCoordinator.DirectMoveOutcome) -> Void)? = nil, onDismiss: (() -> Void)? = nil) {
        self.libraryDirectory = libraryDirectory; self.source = source; self.now = now; self.calendar = calendar
        self.onMoveCompleted = onMoveCompleted; self.onDismiss = onDismiss
    }

    @MainActor
    init(manager: PhotoManager, source: MigrationTelemetry.Source = .farewell, now: Date = Date(), calendar: Calendar = .current,
         onMoveCompleted: ((EditionMigrationCoordinator.DirectMoveOutcome) -> Void)? = nil, onDismiss: (() -> Void)? = nil) {
        self.init(libraryDirectory: manager.storageDir, source: source, now: now, calendar: calendar,
                  onMoveCompleted: onMoveCompleted, onDismiss: onDismiss)
    }

    var body: some View {
        DirectMigrationSheetLayout(
            title: "Move to the Mac App Store", contentSpacing: 10,
            errorMessage: errorMessage, errorID: "direct-farewell-error"
        ) {
            Text(MigrationOfferPolicy.farewellBody(now: now, calendar: calendar))
                .font(.body).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("direct-farewell-body")

            if let offerCode = MigrationOfferPolicy.activeOfferCode(now: now, calendar: calendar) {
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
                }
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
            }

            Text("You can also move anytime from “\(MigrationOfferPolicy.moveMenuItemTitle)” in the menu bar.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("direct-farewell-menu-reminder")
        } footer: {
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
                    Text(isMoving ? "Backing Up…" : MigrationOfferPolicy.farewellPrimaryButtonTitle(now: now, calendar: calendar))
                }
            }
            .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(isMoving)
            .accessibilityIdentifier("direct-farewell-move-button")
            .accessibilityHint("Saves a backup of your library in Documents and opens the Mac App Store version.")
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: isMoving)
        .accessibilityIdentifier("direct-farewell-sheet")
    }

    private func startMove() {
        guard !isMoving else { return }
        isMoving = true
        errorMessage = nil
        MigrationTelemetry.recordMoveClicked(source: source)
        let (sourceDirectory, evaluationDate, evaluationCalendar) = (libraryDirectory, now, calendar)

        Task { @MainActor in
            defer { isMoving = false }
            do {
                let outcome = try await EditionMigrationCoordinator.performDirectMoveToAppStore(
                    libraryDirectory: sourceDirectory, now: evaluationDate, calendar: evaluationCalendar
                )
                EditionMigrationCoordinator.markDirectFarewellShown()
                onMoveCompleted?(outcome)
                onDismiss?()
                dismiss()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}

// MARK: - Direct Post-Migration Removal Sheet

/// Shown only after the Mac App Store edition confirms 100% of items imported cleanly.
struct DirectPostMigrationRemovalSheet: View {
    let totalItems: Int
    let libraryDirectory: URL
    var bundleURL: URL = Bundle.main.bundleURL
    var backupURL: URL? = nil
    var disableLaunchAtLogin: () -> Void
    var onRemoved: (() -> Void)? = nil
    var onKeep: (() -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @State private var deleteLibraryData = false
    @State private var isRemoving = false
    @State private var errorMessage: String?

    init(totalItems: Int, libraryDirectory: URL, bundleURL: URL = Bundle.main.bundleURL, backupURL: URL? = nil,
         disableLaunchAtLogin: @escaping () -> Void, onRemoved: (() -> Void)? = nil, onKeep: (() -> Void)? = nil) {
        self.totalItems = totalItems; self.libraryDirectory = libraryDirectory; self.bundleURL = bundleURL
        self.backupURL = backupURL; self.disableLaunchAtLogin = disableLaunchAtLogin
        self.onRemoved = onRemoved; self.onKeep = onKeep
    }

    @MainActor
    init(totalItems: Int, manager: PhotoManager, bundleURL: URL = Bundle.main.bundleURL, backupURL: URL? = nil,
         onRemoved: (() -> Void)? = nil, onKeep: (() -> Void)? = nil) {
        self.init(totalItems: totalItems, libraryDirectory: manager.storageDir, bundleURL: bundleURL, backupURL: backupURL,
                  disableLaunchAtLogin: { manager.setLaunchAtLogin(false) }, onRemoved: onRemoved, onKeep: onKeep)
    }

    var body: some View {
        DirectMigrationSheetLayout(
            title: "Remove Old Version?", contentSpacing: 12,
            errorMessage: errorMessage, errorID: "direct-removal-error"
        ) {
            Text(MigrationOfferPolicy.directRemovalPrompt(totalItems: totalItems))
                .font(.body).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("direct-removal-prompt")

            if let backupURL {
                Button("Show Backup in Finder") { NSWorkspace.shared.activateFileViewerSelecting([backupURL]) }
                    .buttonStyle(.link).controlSize(.small)
                    .accessibilityHint("Opens the Documents backup folder in Finder.")
            }

            VStack(alignment: .leading, spacing: 4) {
                Toggle("Delete old library data", isOn: $deleteLibraryData)
                    .toggleStyle(.checkbox).disabled(isRemoving)
                    .accessibilityIdentifier("direct-removal-delete-library-toggle")
                Text("Moves your previous library folder to the Trash. Your backup in Documents stays untouched.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .padding(12).frame(maxWidth: .infinity, alignment: .leading).settingsSectionSurface()
        } footer: {
            Button("Keep it", role: .cancel) {
                disableLaunchAtLogin()
                onKeep?()
                dismiss()
            }
            .keyboardShortcut(.cancelAction).disabled(isRemoving)
            .accessibilityIdentifier("direct-removal-keep-button")
            .accessibilityHint("Leaves the previous version of Arras installed.")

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
                deleteLibraryData: deleteLibraryData, disableLaunchAtLogin: disableLaunchAtLogin
            )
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

    static func presentFarewell(manager: PhotoManager, source: MigrationTelemetry.Source = .farewell, parentWindow: NSWindow? = nil, now: Date = Date(),
                                onMoveCompleted: ((EditionMigrationCoordinator.DirectMoveOutcome) -> Void)? = nil) {
        present("Move to the Mac App Store", on: parentWindow) {
            DirectFarewellSheet(manager: manager, source: source, now: now, onMoveCompleted: onMoveCompleted, onDismiss: dismissCurrent)
        }
    }

    static func presentPostMigrationRemoval(totalItems: Int, manager: PhotoManager, backupURL: URL? = nil,
                                            parentWindow: NSWindow? = nil, onRemoved: (() -> Void)? = nil) {
        present("Remove Old Version", on: parentWindow) {
            DirectPostMigrationRemovalSheet(
                totalItems: totalItems, manager: manager, backupURL: backupURL,
                onRemoved: { dismissCurrent(); if let onRemoved { onRemoved() } else { NSApp.terminate(nil) } },
                onKeep: dismissCurrent
            )
        }
    }

    static func dismissCurrent() { modal.dismissCurrent() }

    private static func present<V: View>(_ title: String, on parentWindow: NSWindow?, _ makeView: () -> V) {
        modal.present(title: title, parentWindow: parentWindow, deduplicate: false) {
            let controller = NSHostingController(rootView: makeView())
            controller.sizingOptions = .preferredContentSize
            return controller
        }
    }
}
#endif
