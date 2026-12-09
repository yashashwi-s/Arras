import AppKit
import Darwin
import Foundation

// MARK: - Library Inspection Models

/// A linked Finder folder or Photos album whose live permission does not transfer across
/// app bundle identities and must be reconnected in the Mac App Store sandbox.
struct ReconnectableSource: Identifiable, Codable, Equatable, Sendable {
    enum Kind: String, Codable, Equatable, Sendable { case folder, photosAlbum }
    let id: UUID
    let name: String
    let kind: Kind
    let detail: String
}

struct EditionLibrarySummary: Codable, Equatable, Sendable {
    let widgetCount, collageCount, slideshowCount, totalItems: Int
    let linkedFolders, photosAlbums: [ReconnectableSource]

    var reconnectableSources: [ReconnectableSource] { linkedFolders + photosAlbums }
    var needsReconnection: Bool { !linkedFolders.isEmpty || !photosAlbums.isEmpty }
    var migrationPrompt: String {
        MigrationOfferPolicy.migrationSummaryPrompt(widgets: widgetCount, collages: collageCount, slideshows: slideshowCount)
    }
    var removalPrompt: String { MigrationOfferPolicy.directRemovalPrompt(totalItems: totalItems) }
}

// MARK: - Edition Migration Coordinator

/// Coordinates inspection, backup, handoff notifications, and safe post-migration cleanup
/// between the Direct (`com.yashashwi.tableau`) and Mac App Store (`com.yashashwi.arras.appstore`) editions.
enum EditionMigrationCoordinator {
    static let migrationCompletedNotification = Notification.Name("com.yashashwi.arras.editionMigrationCompleted")
    static let directRequestedHandoffNotification = Notification.Name("com.yashashwi.arras.directRequestedHandoff")
    private static let totalItemsPayloadPrefix = "totalItems="

    enum MigrationError: LocalizedError {
        case sourceLibraryMissing, appBundleMissing, invalidBackupDestination
        var errorDescription: String? {
            switch self {
            case .sourceLibraryMissing: "Could not find your previous Arras library folder."
            case .appBundleMissing: "Could not locate the previous Arras application bundle to move to the Trash."
            case .invalidBackupDestination: "Could not choose a safe backup folder in Documents."
            }
        }
    }

    // MARK: - Discovery & URL Routing

    static func isAppStoreEditionInstalled() -> URL? { NSWorkspace.shared.urlForApplication(withBundleIdentifier: Constants.appStoreBundleIdentifier) }
    static func isDirectEditionInstalled() -> URL? { NSWorkspace.shared.urlForApplication(withBundleIdentifier: Constants.directBundleIdentifier) }

    /// Best-effort path to the unsandboxed Direct library using the real home directory outside the sandbox container.
    static func directLibraryHintURL() -> URL {
        let home: URL = if let pw = getpwuid(getuid()), let dir = pw.pointee.pw_dir {
            URL(fileURLWithPath: String(cString: dir), isDirectory: true)
        } else {
            FileManager.default.homeDirectoryForCurrentUser
        }
        return home.appendingPathComponent("Library/Application Support/PhotoWidget", isDirectory: true)
    }

    static func isMigrationURL(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == Constants.appStoreMigrationURLScheme else { return false }
        let host = url.host?.lowercased() ?? "", path = url.path.lowercased()
        return host == "migrate" || path == "/migrate" || path.hasPrefix("/migrate/")
    }

    // MARK: - Library Inspection & File Safety

    static func withSecurityScopedAccess<T>(to url: URL, _ body: () throws -> T) rethrows -> T {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        return try body()
    }

    static func safeRegularFile(_ name: String, in canonicalDirectory: URL) -> URL? {
        guard !name.isEmpty, !name.hasPrefix("."), !name.contains("\0"), name == (name as NSString).lastPathComponent else { return nil }
        let fileURL = canonicalDirectory.appendingPathComponent(name)
        guard let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
              values.isRegularFile == true, values.isSymbolicLink != true,
              fileURL.resolvingSymlinksInPath().deletingLastPathComponent() == canonicalDirectory else { return nil }
        return fileURL
    }

    static func inspectLibrary(at directory: URL) -> EditionLibrarySummary? {
        withSecurityScopedAccess(to: directory) {
            let canonical = directory.resolvingSymlinksInPath().standardizedFileURL
            guard let manifestURL = safeRegularFile("photos.json", in: canonical),
                  let data = try? Data(contentsOf: manifestURL),
                  let items = try? JSONDecoder().decode([PhotoItem].self, from: data),
                  Set(items.map(\.id)).count == items.count else { return nil }
            return summarize(items: items)
        }
    }

    static func summarize(items: [PhotoItem]) -> EditionLibrarySummary {
        var widgets = 0, collages = 0, slideshows = 0
        var linkedFolders: [ReconnectableSource] = [], photosAlbums: [ReconnectableSource] = []

        for item in items where !item.isRetiredCompositionContainer {
            if item.desktopCollage != nil { collages += 1 }
            else if !item.spaceImageFilenames.isEmpty { slideshows += 1 }
            else { widgets += 1 }

            if let folder = item.liveFolderSource {
                let name = nonEmpty(item.customName) ?? nonEmpty(folder.displayName) ?? "Linked Folder"
                let detail = nonEmpty(folder.sourcePath) ?? nonEmpty(folder.displayName) ?? "Choose the original folder to resume syncing."
                linkedFolders.append(ReconnectableSource(id: item.id, name: name, kind: .folder, detail: detail))
            }
            if let album = item.photosLibrarySource {
                let name = nonEmpty(item.customName) ?? nonEmpty(album.displayName) ?? album.collectionType.displayName
                let detail = nonEmpty(album.displayName).flatMap { $0 != name ? "\(album.collectionType.displayName) · \($0)" : nil }
                    ?? album.collectionType.displayName
                photosAlbums.append(ReconnectableSource(id: item.id, name: name, kind: .photosAlbum, detail: detail))
            }
        }
        return EditionLibrarySummary(
            widgetCount: widgets, collageCount: collages, slideshowCount: slideshows,
            totalItems: widgets + collages + slideshows, linkedFolders: linkedFolders, photosAlbums: photosAlbums
        )
    }

    // MARK: - Distributed Notifications

    /// Encodes item count in `object` because App Sandbox strips `userInfo` on distributed notifications.
    static func encodeCompletedPayload(totalItems: Int) -> String { "\(totalItemsPayloadPrefix)\(max(0, totalItems))" }

    static func parseCompletedTotalItems(from notification: Notification) -> Int? {
        if let object = notification.object as? String {
            let numeric = object.hasPrefix(totalItemsPayloadPrefix) ? String(object.dropFirst(totalItemsPayloadPrefix.count)) : object
            if let parsed = Int(numeric) { return max(0, parsed) }
        }
        return (notification.userInfo?["totalItems"] as? Int).map { max(0, $0) }
    }

    static func broadcastMigrationCompleted(totalItems: Int, center: DistributedNotificationCenter = .default()) {
        center.postNotificationName(migrationCompletedNotification, object: encodeCompletedPayload(totalItems: totalItems), userInfo: nil, deliverImmediately: true)
    }

    static func broadcastDirectRequestedHandoff(center: DistributedNotificationCenter = .default()) {
        center.postNotificationName(directRequestedHandoffNotification, object: Constants.directBundleIdentifier, userInfo: nil, deliverImmediately: true)
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }
}

// MARK: - Shared Modal Sheet / Panel Presenter

@MainActor
final class MigrationModalPresenter {
    private var activePanel: NSPanel?
    private var activeSheetWindow: NSWindow?

    func present(title: String, parentWindow: NSWindow?, deduplicate: Bool, makeController: () -> NSViewController) {
        if deduplicate, let visible = [activeSheetWindow, activePanel].compactMap({ $0 }).first(where: \.isVisible) {
            NSApp.activate(ignoringOtherApps: true)
            visible.makeKeyAndOrderFront(nil)
            return
        }
        dismissCurrent()
        let controller = makeController()
        NSApp.activate(ignoringOtherApps: true)

        if let parentWindow, parentWindow.isVisible {
            let sheet = NSWindow(contentViewController: controller)
            sheet.styleMask = [.titled]
            sheet.isReleasedWhenClosed = false
            activeSheetWindow = sheet
            parentWindow.beginSheet(sheet) { [weak self] _ in
                Task { @MainActor in if self?.activeSheetWindow === sheet { self?.activeSheetWindow = nil } }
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
        panel.makeKeyAndOrderFront(nil)
    }

    func dismissCurrent() {
        if let sheet = activeSheetWindow { sheet.sheetParent?.endSheet(sheet); sheet.orderOut(nil); activeSheetWindow = nil }
        if let panel = activePanel { panel.orderOut(nil); panel.close(); activePanel = nil }
    }
}

// MARK: - Direct Edition Backup, Handoff & Safe Removal

#if !ARRAS_APP_STORE
extension EditionMigrationCoordinator {
    static let didShowDirectFarewellKey = "migration.didShowDirectFarewell.2.6.0"
    static let completedToAppStoreKey = "migration.completedToAppStore"
    static let completedToAppStoreCountKey = "migration.completedToAppStoreCount"

    enum DirectMoveOutcome: Equatable {
        case openedAppStoreApp(backupURL: URL)
        case openedAppStoreListing(url: URL, backupURL: URL)
    }

    @MainActor static var sessionDocumentsBackupURL: URL?

    static func didCompleteMigrationToAppStore(defaults: UserDefaults = .standard) -> Bool { defaults.bool(forKey: completedToAppStoreKey) }
    static func migratedItemCount(defaults: UserDefaults = .standard) -> Int { max(0, defaults.integer(forKey: completedToAppStoreCountKey)) }
    static func shouldShowDirectFarewellOnLaunch(defaults: UserDefaults = .standard) -> Bool { !defaults.bool(forKey: didShowDirectFarewellKey) }
    static func markDirectFarewellShown(defaults: UserDefaults = .standard) { defaults.set(true, forKey: didShowDirectFarewellKey) }

    static func markCompletedMigrationToAppStore(totalItems: Int, defaults: UserDefaults = .standard) {
        defaults.set(true, forKey: completedToAppStoreKey)
        defaults.set(max(0, totalItems), forKey: completedToAppStoreCountKey)
    }

    /// Copies the Direct library into `~/Documents/Arras Backup (Previous Version)/` via an atomic staging folder.
    static func createDocumentsBackup(from libraryDirectory: URL, documentsDirectory: URL? = nil, now: Date = Date()) throws -> URL {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: libraryDirectory.path, isDirectory: &isDir), isDir.boolValue else { throw MigrationError.sourceLibraryMissing }
        guard let documentsRoot = documentsDirectory ?? fm.urls(for: .documentDirectory, in: .userDomainMask).first else { throw MigrationError.invalidBackupDestination }

        try fm.createDirectory(at: documentsRoot, withIntermediateDirectories: true)
        let destinationURL = uniqueBackupURL(in: documentsRoot, now: now, fm: fm)
        let canonicalSource = libraryDirectory.resolvingSymlinksInPath().standardizedFileURL
        let canonicalDest = destinationURL.resolvingSymlinksInPath().standardizedFileURL
        guard canonicalDest != canonicalSource, !canonicalDest.path.hasPrefix(canonicalSource.path + "/") else { throw MigrationError.invalidBackupDestination }

        let stagingURL = documentsRoot.appendingPathComponent(".ArrasBackup-staging-\(UUID().uuidString)", isDirectory: true)
        defer { if fm.fileExists(atPath: stagingURL.path) { try? fm.removeItem(at: stagingURL) } }
        try fm.copyItem(at: libraryDirectory, to: stagingURL)
        try fm.moveItem(at: stagingURL, to: destinationURL)
        return destinationURL
    }

    @MainActor
    static func ensureSessionDocumentsBackup(from libraryDirectory: URL, documentsDirectory: URL? = nil, now: Date = Date()) async throws -> URL {
        if let existing = sessionDocumentsBackupURL, FileManager.default.fileExists(atPath: existing.path) { return existing }
        let created = try await Task.detached(priority: .userInitiated) {
            try createDocumentsBackup(from: libraryDirectory, documentsDirectory: documentsDirectory, now: now)
        }.value
        sessionDocumentsBackupURL = created
        return created
    }

    /// Disables Launch at Login first, moves the old Direct bundle to Trash, and optionally moves
    /// the old Application Support library folder to Trash. The Documents backup is never touched.
    static func trashOldDirectEdition(bundleURL: URL = Bundle.main.bundleURL, libraryDirectory: URL,
                                      deleteLibraryData: Bool, disableLaunchAtLogin: () -> Void) throws {
        disableLaunchAtLogin()
        let fm = FileManager.default
        guard fm.fileExists(atPath: bundleURL.path) else { throw MigrationError.appBundleMissing }
        try fm.trashItem(at: bundleURL, resultingItemURL: nil)
        if deleteLibraryData, fm.fileExists(atPath: libraryDirectory.path) { try fm.trashItem(at: libraryDirectory, resultingItemURL: nil) }
    }

    @MainActor
    static func performDirectMoveToAppStore(
        libraryDirectory: URL, documentsDirectory: URL? = nil, now: Date = Date(), calendar: Calendar = .current,
        isAppStoreInstalled: () -> URL? = { isAppStoreEditionInstalled() },
        openURL: (URL) -> Bool = { NSWorkspace.shared.open($0) }
    ) async throws -> DirectMoveOutcome {
        let backupURL = try await ensureSessionDocumentsBackup(from: libraryDirectory, documentsDirectory: documentsDirectory, now: now)
        broadcastDirectRequestedHandoff()
        if isAppStoreInstalled() != nil {
            _ = openURL(MigrationOfferPolicy.appStoreMigrateURL)
            return .openedAppStoreApp(backupURL: backupURL)
        }
        let destinationURL = MigrationOfferPolicy.migrationDestinationURL(now: now, calendar: calendar)
        _ = openURL(destinationURL)
        return .openedAppStoreListing(url: destinationURL, backupURL: backupURL)
    }

    private static func uniqueBackupURL(in root: URL, now: Date, fm: FileManager) -> URL {
        let base = "Arras Backup (Previous Version)"
        let initial = root.appendingPathComponent(base, isDirectory: true)
        if !fm.fileExists(atPath: initial.path) { return initial }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH-mm-ss"
        let stamped = "\(base) \(formatter.string(from: now))"
        var suffix = 1
        while true {
            let candidate = root.appendingPathComponent(suffix == 1 ? stamped : "\(stamped)-\(suffix)", isDirectory: true)
            if !fm.fileExists(atPath: candidate.path) { return candidate }
            suffix += 1
        }
    }
}

// MARK: - Direct Edition Completion Observer

@MainActor
final class DirectMigrationObserver {
    private var token: NSObjectProtocol?
    private let center: DistributedNotificationCenter

    init(manager: PhotoManager, center: DistributedNotificationCenter = .default(), requireRunningAppStoreHost: Bool? = nil,
         onMigrationCompleted: @escaping @MainActor (_ totalItems: Int, _ backupURL: URL?) -> Void) {
        let shouldRequireHost = requireRunningAppStoreHost ?? !PhotoManager.isUnitTestHost
        self.center = center
        token = center.addObserver(forName: EditionMigrationCoordinator.migrationCompletedNotification, object: nil, queue: .main) { [weak manager] note in
            let payloadCount = EditionMigrationCoordinator.parseCompletedTotalItems(from: note)
            Task { @MainActor in
                guard let manager else { return }
                if shouldRequireHost {
                    let ids = [Constants.appStoreBundleIdentifier, "\(Constants.appStoreBundleIdentifier).development"]
                    guard ids.contains(where: { !NSRunningApplication.runningApplications(withBundleIdentifier: $0).isEmpty }) else { return }
                }
                let totalItems = payloadCount ?? EditionMigrationCoordinator.summarize(items: manager.photos).totalItems
                EditionMigrationCoordinator.markCompletedMigrationToAppStore(totalItems: totalItems)
                manager.setLaunchAtLogin(false)
                manager.hideAllDesktopWindowsForMigration()
                let backupURL = try? await EditionMigrationCoordinator.ensureSessionDocumentsBackup(from: manager.storageDir)
                onMigrationCompleted(totalItems, backupURL)
            }
        }
    }

    func stop() { if let token { center.removeObserver(token); self.token = nil } }
    deinit { if let token { center.removeObserver(token) } }
}

@MainActor
extension PhotoManager {
    /// Hides desktop widgets, captions, timers, and watchers in memory without mutating `photos.json`.
    func hideAllDesktopWindowsForMigration() {
        photosLibraryObserver?.cancelPendingSync()
        stopAllLiveFolderWatchers()
        cancelCollageInteractions(endAppearancePreviews: true)
        windows.values.forEach { $0.hidePhoto() }; windows.removeAll()
        collageLabelWindows.values.forEach { $0.close() }; collageLabelWindows.removeAll()
        rotationTimers.values.forEach { $0.cancel() }; rotationTimers.removeAll()
    }
}
#endif

// MARK: - App Store Edition Handoff Listener

#if ARRAS_APP_STORE
extension EditionMigrationCoordinator {
    static let didDismissFirstLaunchOfferKey = "migration.didDismissAppStoreFirstLaunchOffer"
    static func shouldOfferFirstLaunchMigration(defaults: UserDefaults = .standard) -> Bool { !defaults.bool(forKey: didDismissFirstLaunchOfferKey) }
    static func markFirstLaunchMigrationDismissed(defaults: UserDefaults = .standard) { defaults.set(true, forKey: didDismissFirstLaunchOfferKey) }

    @MainActor
    static func observeDirectHandoffRequest(center: DistributedNotificationCenter = .default(), handler: @escaping @MainActor () -> Void) -> NSObjectProtocol {
        center.addObserver(forName: directRequestedHandoffNotification, object: nil, queue: .main) { _ in Task { @MainActor in handler() } }
    }
}
#endif
