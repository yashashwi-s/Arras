#if !ARRAS_APP_STORE
import AppKit
import SwiftUI

// MARK: - Direct Farewell Sheet

/// One-time first-launch sheet for the final Direct edition (2.6.0).
/// Explains the move to the free Mac App Store edition and performs a one-click
/// backup and handoff while letting users defer without locking any features.
struct DirectFarewellSheet: View {
    let libraryDirectory: URL
    var now: Date = Date()
    var calendar: Calendar = .current
    var onMoveCompleted: ((EditionMigrationCoordinator.DirectMoveOutcome) -> Void)? = nil
    var onDismiss: (() -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var isMoving = false
    @State private var errorMessage: String?
    @State private var copiedOfferCode = false

    init(
        libraryDirectory: URL,
        now: Date = Date(),
        calendar: Calendar = .current,
        onMoveCompleted: ((EditionMigrationCoordinator.DirectMoveOutcome) -> Void)? = nil,
        onDismiss: (() -> Void)? = nil
    ) {
        self.libraryDirectory = libraryDirectory
        self.now = now
        self.calendar = calendar
        self.onMoveCompleted = onMoveCompleted
        self.onDismiss = onDismiss
    }

    @MainActor
    init(
        manager: PhotoManager,
        now: Date = Date(),
        calendar: Calendar = .current,
        onMoveCompleted: ((EditionMigrationCoordinator.DirectMoveOutcome) -> Void)? = nil,
        onDismiss: (() -> Void)? = nil
    ) {
        self.init(
            libraryDirectory: manager.storageDir,
            now: now,
            calendar: calendar,
            onMoveCompleted: onMoveCompleted,
            onDismiss: onDismiss
        )
    }

    private var bodyText: String {
        MigrationOfferPolicy.farewellBody(now: now, calendar: calendar)
    }

    private var primaryButtonTitle: String {
        MigrationOfferPolicy.farewellPrimaryButtonTitle(now: now, calendar: calendar)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 16) {
                appIconView

                VStack(alignment: .leading, spacing: 10) {
                    Text("Move to the Mac App Store")
                        .font(.title3.weight(.semibold))
                        .accessibilityAddTraits(.isHeader)

                    Text(bodyText)
                        .font(.body)
                        .lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("direct-farewell-body")

                    if let offerCode = MigrationOfferPolicy.activeOfferCode(now: now, calendar: calendar) {
                        HStack(spacing: 8) {
                            Text("Offer code:")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text(offerCode)
                                .font(.system(.caption, design: .monospaced).weight(.semibold))
                                .textSelection(.enabled)
                                .accessibilityIdentifier("direct-farewell-offer-code")
                            Button(copiedOfferCode ? "Copied" : "Copy Code") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(offerCode, forType: .string)
                                copiedOfferCode = true
                            }
                            .controlSize(.small)
                            .accessibilityIdentifier("direct-farewell-copy-code-button")
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                    }

                    Text("You can also move anytime from “\(MigrationOfferPolicy.moveMenuItemTitle)” in the menu bar.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("direct-farewell-menu-reminder")

                    if let errorMessage {
                        Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("direct-farewell-error")
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(20)

            Divider()

            HStack(spacing: 10) {
                Spacer()

                Button("Not Now") {
                    dismissSheet()
                }
                .keyboardShortcut(.cancelAction)
                .disabled(isMoving)
                .accessibilityIdentifier("direct-farewell-not-now-button")
                .accessibilityHint("Dismisses this notice. Move to App Store remains in the menu bar.")

                Button {
                    startMove()
                } label: {
                    HStack(spacing: 6) {
                        if isMoving {
                            ProgressView()
                                .controlSize(.small)
                        }
                        Text(isMoving ? "Backing Up…" : primaryButtonTitle)
                    }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(isMoving)
                .accessibilityIdentifier("direct-farewell-move-button")
                .accessibilityHint("Saves a backup of your library in Documents and opens the Mac App Store version.")
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
        }
        .frame(width: 460)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: isMoving)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: errorMessage)
        .accessibilityIdentifier("direct-farewell-sheet")
    }

    private var appIconView: some View {
        Image(nsImage: NSApp.applicationIconImage)
            .resizable()
            .interpolation(.high)
            .frame(width: 52, height: 52)
            .accessibilityHidden(true)
    }

    private func startMove() {
        guard !isMoving else { return }
        isMoving = true
        errorMessage = nil

        let sourceDirectory = libraryDirectory
        let evaluationDate = now
        let evaluationCalendar = calendar

        Task { @MainActor in
            defer { isMoving = false }
            do {
                let outcome = try await EditionMigrationCoordinator.performDirectMoveToAppStore(
                    libraryDirectory: sourceDirectory,
                    now: evaluationDate,
                    calendar: evaluationCalendar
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

    private func dismissSheet() {
        EditionMigrationCoordinator.markDirectFarewellShown()
        onDismiss?()
        dismiss()
    }
}

// MARK: - Direct Post-Migration Removal Sheet

/// Shown ONLY after the Mac App Store edition confirms 100% of items imported cleanly.
/// Offers safe removal of the old Direct bundle (and optionally its Application Support folder)
/// while keeping the Documents backup untouched.
struct DirectPostMigrationRemovalSheet: View {
    let totalItems: Int
    let libraryDirectory: URL
    var bundleURL: URL = Bundle.main.bundleURL
    var backupURL: URL? = nil
    var disableLaunchAtLogin: () -> Void
    var onRemoved: (() -> Void)? = nil
    var onKeep: (() -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var deleteLibraryData = false
    @State private var isRemoving = false
    @State private var errorMessage: String?

    init(
        totalItems: Int,
        libraryDirectory: URL,
        bundleURL: URL = Bundle.main.bundleURL,
        backupURL: URL? = nil,
        disableLaunchAtLogin: @escaping () -> Void,
        onRemoved: (() -> Void)? = nil,
        onKeep: (() -> Void)? = nil
    ) {
        self.totalItems = totalItems
        self.libraryDirectory = libraryDirectory
        self.bundleURL = bundleURL
        self.backupURL = backupURL
        self.disableLaunchAtLogin = disableLaunchAtLogin
        self.onRemoved = onRemoved
        self.onKeep = onKeep
    }

    @MainActor
    init(
        totalItems: Int,
        manager: PhotoManager,
        bundleURL: URL = Bundle.main.bundleURL,
        backupURL: URL? = nil,
        onRemoved: (() -> Void)? = nil,
        onKeep: (() -> Void)? = nil
    ) {
        self.init(
            totalItems: totalItems,
            libraryDirectory: manager.storageDir,
            bundleURL: bundleURL,
            backupURL: backupURL,
            disableLaunchAtLogin: { manager.setLaunchAtLogin(false) },
            onRemoved: onRemoved,
            onKeep: onKeep
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 16) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 52, height: 52)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 12) {
                    Text("Remove Old Version?")
                        .font(.title3.weight(.semibold))
                        .accessibilityAddTraits(.isHeader)

                    Text(MigrationOfferPolicy.directRemovalPrompt(totalItems: totalItems))
                        .font(.body)
                        .lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("direct-removal-prompt")

                    if let backupURL {
                        Button("Show Backup in Finder") {
                            NSWorkspace.shared.activateFileViewerSelecting([backupURL])
                        }
                        .buttonStyle(.link)
                        .controlSize(.small)
                        .accessibilityHint("Opens the Documents backup folder in Finder.")
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Toggle("Delete old library data", isOn: $deleteLibraryData)
                            .toggleStyle(.checkbox)
                            .disabled(isRemoving)
                            .accessibilityIdentifier("direct-removal-delete-library-toggle")

                        Text("Moves your previous library folder to the Trash. Your backup in Documents stays untouched.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .settingsSectionSurface()

                    if let errorMessage {
                        Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("direct-removal-error")
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(20)

            Divider()

            HStack(spacing: 10) {
                Spacer()

                Button("Keep it", role: .cancel) {
                    keepOldVersion()
                }
                .keyboardShortcut(.cancelAction)
                .disabled(isRemoving)
                .accessibilityIdentifier("direct-removal-keep-button")
                .accessibilityHint("Leaves the previous version of Arras installed.")

                // Return must never accept an irreversible action by default (see ARCHITECTURE.md).
                Button("Remove old version", role: .destructive) {
                    removeOldVersion()
                }
                .buttonStyle(.bordered)
                .disabled(isRemoving)
                .accessibilityIdentifier("direct-removal-confirm-button")
                .accessibilityHint("Turns off Launch at Login and moves the previous Arras app to the Trash.")
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
        }
        .frame(width: 460)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: errorMessage)
        .accessibilityIdentifier("direct-post-migration-removal-sheet")
    }

    private func keepOldVersion() {
        // Prevent the old copy from relaunching duplicate desktop widgets at the next login.
        disableLaunchAtLogin()
        onKeep?()
        dismiss()
    }

    private func removeOldVersion() {
        guard !isRemoving else { return }
        isRemoving = true
        errorMessage = nil

        do {
            try EditionMigrationCoordinator.trashOldDirectEdition(
                bundleURL: bundleURL,
                libraryDirectory: libraryDirectory,
                deleteLibraryData: deleteLibraryData,
                disableLaunchAtLogin: disableLaunchAtLogin
            )
            if let onRemoved {
                onRemoved()
                dismiss()
            } else {
                dismiss()
                NSApp.terminate(nil)
            }
        } catch {
            isRemoving = false
            errorMessage = error.localizedDescription
        }
    }
}

// MARK: - AppKit Sheet & Window Presenter

/// Presents Direct migration sheets either attached to the Settings window or as a
/// focused standalone panel when Settings is closed (Arras runs as a menu bar app).
@MainActor
enum DirectMigrationPresenter {
    private static var activePanel: NSPanel?
    private static var activeSheetWindow: NSWindow?

    static func presentFarewell(
        manager: PhotoManager,
        parentWindow: NSWindow? = nil,
        now: Date = Date(),
        onMoveCompleted: ((EditionMigrationCoordinator.DirectMoveOutcome) -> Void)? = nil
    ) {
        dismissCurrent()
        let content = DirectFarewellSheet(
            manager: manager,
            now: now,
            onMoveCompleted: onMoveCompleted,
            onDismiss: { dismissCurrent() }
        )
        present(rootView: content, title: "Move to the Mac App Store", parentWindow: parentWindow)
    }

    static func presentPostMigrationRemoval(
        totalItems: Int,
        manager: PhotoManager,
        backupURL: URL? = nil,
        parentWindow: NSWindow? = nil,
        onRemoved: (() -> Void)? = nil
    ) {
        dismissCurrent()
        let content = DirectPostMigrationRemovalSheet(
            totalItems: totalItems,
            manager: manager,
            backupURL: backupURL,
            onRemoved: {
                dismissCurrent()
                if let onRemoved {
                    onRemoved()
                } else {
                    NSApp.terminate(nil)
                }
            },
            onKeep: { dismissCurrent() }
        )
        present(rootView: content, title: "Remove Old Version", parentWindow: parentWindow)
    }

    static func dismissCurrent() {
        if let sheet = activeSheetWindow {
            sheet.sheetParent?.endSheet(sheet)
            sheet.orderOut(nil)
            activeSheetWindow = nil
        }
        if let panel = activePanel {
            panel.orderOut(nil)
            panel.close()
            activePanel = nil
        }
    }

    private static func present<Content: View>(
        rootView: Content,
        title: String,
        parentWindow: NSWindow?
    ) {
        let controller = NSHostingController(rootView: rootView)
        controller.sizingOptions = .preferredContentSize

        if let parentWindow, parentWindow.isVisible {
            let sheet = NSWindow(contentViewController: controller)
            sheet.styleMask = [.titled]
            sheet.isReleasedWhenClosed = false
            activeSheetWindow = sheet
            NSApp.activate(ignoringOtherApps: true)
            parentWindow.beginSheet(sheet) { _ in
                Task { @MainActor in
                    if activeSheetWindow === sheet {
                        activeSheetWindow = nil
                    }
                }
            }
            return
        }

        let panel = NSPanel(contentViewController: controller)
        panel.title = title
        panel.styleMask = [.titled, .closable]
        panel.isReleasedWhenClosed = false
        panel.isFloatingPanel = false
        panel.hidesOnDeactivate = false
        panel.level = .normal
        panel.center()
        activePanel = panel
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
    }
}
#endif
