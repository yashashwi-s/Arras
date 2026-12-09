import AppKit
import Darwin
import Foundation

// MARK: - Library Inspection Models

/// A linked Finder folder or Photos album whose live permission does not transfer across
/// app bundle identities and must be reconnected in the Mac App Store sandbox.
struct ReconnectableSource: Identifiable, Codable, Equatable, Sendable {
    enum Kind: String, Codable, Equatable, Sendable {
        case folder
        case photosAlbum
    }

    let id: UUID
    let name: String
    let kind: Kind
    let detail: String
}

/// Counts and reconnectable sources discovered in an existing Arras library.
struct EditionLibrarySummary: Codable, Equatable, Sendable {
    let widgetCount: Int
    let collageCount: Int
    let slideshowCount: Int
    let totalItems: Int
    let linkedFolders: [ReconnectableSource]
    let photosAlbums: [ReconnectableSource]

    var reconnectableSources: [ReconnectableSource] {
        linkedFolders + photosAlbums
    }

    var needsReconnection: Bool {
        !linkedFolders.isEmpty || !photosAlbums.isEmpty
    }

    var migrationPrompt: String {
        MigrationOfferPolicy.migrationSummaryPrompt(
            widgets: widgetCount,
            collages: collageCount,
            slideshows: slideshowCount
        )
    }

    var removalPrompt: String {
        MigrationOfferPolicy.directRemovalPrompt(totalItems: totalItems)
    }
}

// MARK: - Edition Migration Coordinator

/// Coordinates inspection, backup, handoff notifications, and safe post-migration cleanup
/// between the Direct (`com.yashashwi.tableau`) and Mac App Store (`com.yashashwi.arras.appstore`)
/// editions of Arras.
enum EditionMigrationCoordinator {
    static let migrationCompletedNotification = Notification.Name("com.yashashwi.arras.editionMigrationCompleted")
    static let directRequestedHandoffNotification = Notification.Name("com.yashashwi.arras.directRequestedHandoff")

    private static let totalItemsPayloadPrefix = "totalItems="

    enum MigrationError: LocalizedError {
        case sourceLibraryMissing
        case appBundleMissing
        case invalidBackupDestination

        var errorDescription: String? {
            switch self {
            case .sourceLibraryMissing:
                return "Could not find your previous Arras library folder."
            case .appBundleMissing:
                return "Could not locate the previous Arras application bundle to move to the Trash."
            case .invalidBackupDestination:
                return "Could not choose a safe backup folder in Documents."
            }
        }
    }

    // MARK: - Edition Discovery

    static func isAppStoreEditionInstalled() -> URL? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: Constants.appStoreBundleIdentifier)
    }

    static func isDirectEditionInstalled() -> URL? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: Constants.directBundleIdentifier)
    }

    /// Best-effort location of the unsandboxed Direct edition library for pre-pointing
    /// the sandboxed `NSOpenPanel`. Uses the real user home directory rather than the
    /// App Sandbox container path.
    static func directLibraryHintURL() -> URL {
        let homeURL: URL
        if let pw = getpwuid(getuid()), let homeDir = pw.pointee.pw_dir {
            homeURL = URL(fileURLWithPath: String(cString: homeDir), isDirectory: true)
        } else {
            homeURL = FileManager.default.homeDirectoryForCurrentUser
        }
        return homeURL
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Application Support", isDirectory: true)
            .appendingPathComponent("PhotoWidget", isDirectory: true)
    }

    static func isMigrationURL(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == Constants.appStoreMigrationURLScheme else {
            return false
        }
        let host = url.host?.lowercased() ?? ""
        let path = url.path.lowercased()
        return host == "migrate" || path == "/migrate" || path.hasPrefix("/migrate/")
    }

    // MARK: - Library Inspection

    static func inspectLibrary(at directory: URL) -> EditionLibrarySummary? {
        let access = directory.startAccessingSecurityScopedResource()
        defer {
            if access {
                directory.stopAccessingSecurityScopedResource()
            }
        }

        let canonicalDirectory = directory.resolvingSymlinksInPath().standardizedFileURL
        let manifestURL = canonicalDirectory.appendingPathComponent("photos.json")

        guard let values = try? manifestURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
              values.isRegularFile == true,
              values.isSymbolicLink != true,
              manifestURL.resolvingSymlinksInPath().deletingLastPathComponent() == canonicalDirectory,
              let data = try? Data(contentsOf: manifestURL),
              let items = try? JSONDecoder().decode([PhotoItem].self, from: data),
              Set(items.map(\.id)).count == items.count else {
            return nil
        }

        return summarize(items: items)
    }

    static func summarize(items: [PhotoItem]) -> EditionLibrarySummary {
        let activeItems = items.filter { !$0.isRetiredCompositionContainer }

        var widgetCount = 0
        var collageCount = 0
        var slideshowCount = 0
        var linkedFolders: [ReconnectableSource] = []
        var photosAlbums: [ReconnectableSource] = []

        for item in activeItems {
            if item.desktopCollage != nil {
                collageCount += 1
            } else if !item.spaceImageFilenames.isEmpty {
                slideshowCount += 1
            } else {
                widgetCount += 1
            }

            if let folder = item.liveFolderSource {
                let name = nonEmpty(item.customName) ?? nonEmpty(folder.displayName) ?? "Linked Folder"
                let detail = nonEmpty(folder.sourcePath)
                    ?? nonEmpty(folder.displayName)
                    ?? "Choose the original folder to resume syncing."
                linkedFolders.append(
                    ReconnectableSource(
                        id: item.id,
                        name: name,
                        kind: .folder,
                        detail: detail
                    )
                )
            }

            if let album = item.photosLibrarySource {
                let name = nonEmpty(item.customName)
                    ?? nonEmpty(album.displayName)
                    ?? album.collectionType.displayName
                let detail: String
                if let albumTitle = nonEmpty(album.displayName), albumTitle != name {
                    detail = "\(album.collectionType.displayName) · \(albumTitle)"
                } else {
                    detail = album.collectionType.displayName
                }
                photosAlbums.append(
                    ReconnectableSource(
                        id: item.id,
                        name: name,
                        kind: .photosAlbum,
                        detail: detail
                    )
                )
            }
        }

        return EditionLibrarySummary(
            widgetCount: widgetCount,
            collageCount: collageCount,
            slideshowCount: slideshowCount,
            totalItems: widgetCount + collageCount + slideshowCount,
            linkedFolders: linkedFolders,
            photosAlbums: photosAlbums
        )
    }

    // MARK: - Distributed Notifications

    /// Encodes the item count in the notification's `object` string because App Sandbox
    /// drops `userInfo` dictionaries sent via `DistributedNotificationCenter`.
    static func encodeCompletedPayload(totalItems: Int) -> String {
        "\(totalItemsPayloadPrefix)\(max(0, totalItems))"
    }

    static func parseCompletedTotalItems(from notification: Notification) -> Int? {
        if let object = notification.object as? String {
            if object.hasPrefix(totalItemsPayloadPrefix),
               let parsed = Int(object.dropFirst(totalItemsPayloadPrefix.count)) {
                return max(0, parsed)
            }
            if let parsed = Int(object) {
                return max(0, parsed)
            }
        }
        if let count = notification.userInfo?["totalItems"] as? Int {
            return max(0, count)
        }
        return nil
    }

    static func broadcastMigrationCompleted(
        totalItems: Int,
        center: DistributedNotificationCenter = .default()
    ) {
        center.postNotificationName(
            migrationCompletedNotification,
            object: encodeCompletedPayload(totalItems: totalItems),
            userInfo: nil,
            deliverImmediately: true
        )
    }

    static func broadcastDirectRequestedHandoff(
        center: DistributedNotificationCenter = .default()
    ) {
        center.postNotificationName(
            directRequestedHandoffNotification,
            object: Constants.directBundleIdentifier,
            userInfo: nil,
            deliverImmediately: true
        )
    }

    // MARK: - Helpers

    private static func nonEmpty(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }
}

// MARK: - Direct Edition Backup, Handoff & Safe Removal

#if !ARRAS_APP_STORE
extension EditionMigrationCoordinator {
    static let didShowDirectFarewellKey = "migration.didShowDirectFarewell.2.6.0"
    static let completedToAppStoreKey = "migration.completedToAppStore"
    static let completedToAppStoreCountKey = "migration.completedToAppStoreCount"

    static func didCompleteMigrationToAppStore(defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: completedToAppStoreKey)
    }

    static func migratedItemCount(defaults: UserDefaults = .standard) -> Int {
        max(0, defaults.integer(forKey: completedToAppStoreCountKey))
    }

    static func markCompletedMigrationToAppStore(totalItems: Int, defaults: UserDefaults = .standard) {
        defaults.set(true, forKey: completedToAppStoreKey)
        defaults.set(max(0, totalItems), forKey: completedToAppStoreCountKey)
    }

    enum DirectMoveOutcome: Equatable {
        case openedAppStoreApp(backupURL: URL)
        case openedAppStoreListing(url: URL, backupURL: URL)
    }

    /// Remembers the backup created during this session so a subsequent completion
    /// notification reuses it rather than creating a second copy in Documents.
    @MainActor
    static var sessionDocumentsBackupURL: URL?

    static func shouldShowDirectFarewellOnLaunch(defaults: UserDefaults = .standard) -> Bool {
        !defaults.bool(forKey: didShowDirectFarewellKey)
    }

    static func markDirectFarewellShown(defaults: UserDefaults = .standard) {
        defaults.set(true, forKey: didShowDirectFarewellKey)
    }

    /// Copies the Direct edition library into `~/Documents/Arras Backup (Previous Version)/`,
    /// appending a timestamp (and numeric suffix if needed) so an existing backup is never overwritten.
    static func createDocumentsBackup(
        from libraryDirectory: URL,
        documentsDirectory: URL? = nil,
        now: Date = Date()
    ) throws -> URL {
        let fileManager = FileManager.default
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: libraryDirectory.path, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            throw MigrationError.sourceLibraryMissing
        }

        guard let documentsRoot = documentsDirectory
            ?? fileManager.urls(for: .documentDirectory, in: .userDomainMask).first else {
            throw MigrationError.invalidBackupDestination
        }

        try fileManager.createDirectory(at: documentsRoot, withIntermediateDirectories: true)

        let destinationURL = uniqueBackupURL(in: documentsRoot, now: now, fileManager: fileManager)
        let canonicalSource = libraryDirectory.resolvingSymlinksInPath().standardizedFileURL
        let canonicalDestination = destinationURL.resolvingSymlinksInPath().standardizedFileURL
        guard canonicalDestination != canonicalSource,
              !canonicalDestination.path.hasPrefix(canonicalSource.path + "/") else {
            throw MigrationError.invalidBackupDestination
        }

        // Stage alongside the final folder so an interrupted copy never leaves a partial backup.
        let stagingURL = documentsRoot.appendingPathComponent(
            ".ArrasBackup-staging-\(UUID().uuidString)",
            isDirectory: true
        )
        defer {
            if fileManager.fileExists(atPath: stagingURL.path) {
                try? fileManager.removeItem(at: stagingURL)
            }
        }

        try fileManager.copyItem(at: libraryDirectory, to: stagingURL)
        try fileManager.moveItem(at: stagingURL, to: destinationURL)
        return destinationURL
    }

    /// Turns off Launch at Login first, moves the old Direct app bundle to the Trash,
    /// and optionally moves the old Application Support library folder to the Trash.
    /// The backup in Documents is never touched.
    static func trashOldDirectEdition(
        bundleURL: URL = Bundle.main.bundleURL,
        libraryDirectory: URL,
        deleteLibraryData: Bool,
        disableLaunchAtLogin: () -> Void
    ) throws {
        disableLaunchAtLogin()

        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: bundleURL.path) else {
            throw MigrationError.appBundleMissing
        }
        try fileManager.trashItem(at: bundleURL, resultingItemURL: nil)

        if deleteLibraryData, fileManager.fileExists(atPath: libraryDirectory.path) {
            try fileManager.trashItem(at: libraryDirectory, resultingItemURL: nil)
        }
    }

    /// Performs the Direct edition's one-click move: backs up the library to Documents,
    /// notifies any running App Store edition, and opens either `arras-store://migrate`
    /// (if installed) or the Mac App Store product page.
    @MainActor
    static func performDirectMoveToAppStore(
        libraryDirectory: URL,
        documentsDirectory: URL? = nil,
        now: Date = Date(),
        calendar: Calendar = .current,
        isAppStoreInstalled: () -> URL? = { isAppStoreEditionInstalled() },
        openURL: (URL) -> Bool = { NSWorkspace.shared.open($0) }
    ) async throws -> DirectMoveOutcome {
        let backupURL: URL
        if let existing = sessionDocumentsBackupURL,
           FileManager.default.fileExists(atPath: existing.path) {
            backupURL = existing
        } else {
            backupURL = try await Task.detached(priority: .userInitiated) {
                try createDocumentsBackup(
                    from: libraryDirectory,
                    documentsDirectory: documentsDirectory,
                    now: now
                )
            }.value
            sessionDocumentsBackupURL = backupURL
        }

        broadcastDirectRequestedHandoff()

        if isAppStoreInstalled() != nil {
            _ = openURL(MigrationOfferPolicy.appStoreMigrateURL)
            return .openedAppStoreApp(backupURL: backupURL)
        }

        let destinationURL = MigrationOfferPolicy.migrationDestinationURL(now: now, calendar: calendar)
        _ = openURL(destinationURL)
        return .openedAppStoreListing(url: destinationURL, backupURL: backupURL)
    }

    private static func uniqueBackupURL(
        in documentsRoot: URL,
        now: Date,
        fileManager: FileManager
    ) -> URL {
        let baseName = "Arras Backup (Previous Version)"
        let initial = documentsRoot.appendingPathComponent(baseName, isDirectory: true)
        if !fileManager.fileExists(atPath: initial.path) {
            return initial
        }

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH-mm-ss"
        let stampedBase = "\(baseName) \(formatter.string(from: now))"
        let stamped = documentsRoot.appendingPathComponent(stampedBase, isDirectory: true)
        if !fileManager.fileExists(atPath: stamped.path) {
            return stamped
        }

        var suffix = 2
        while true {
            let candidate = documentsRoot.appendingPathComponent("\(stampedBase)-\(suffix)", isDirectory: true)
            if !fileManager.fileExists(atPath: candidate.path) {
                return candidate
            }
            suffix += 1
        }
    }
}

// MARK: - Direct Edition Completion Observer

/// Listens for confirmed full import by the Mac App Store edition. The moment confirmation
/// arrives, hides all Direct desktop windows immediately to prevent duplicate widgets, ensures
/// a Documents backup exists, and notifies the app to present the removal confirmation sheet.
@MainActor
final class DirectMigrationObserver {
    private var token: NSObjectProtocol?
    private let center: DistributedNotificationCenter

    init(
        manager: PhotoManager,
        center: DistributedNotificationCenter = .default(),
        requireRunningAppStoreHost: Bool? = nil,
        onMigrationCompleted: @escaping @MainActor (_ totalItems: Int, _ backupURL: URL?) -> Void
    ) {
        let shouldRequireHost = requireRunningAppStoreHost ?? !PhotoManager.isUnitTestHost
        self.center = center
        token = center.addObserver(
            forName: EditionMigrationCoordinator.migrationCompletedNotification,
            object: nil,
            queue: .main
        ) { [weak manager] notification in
            let payloadCount = EditionMigrationCoordinator.parseCompletedTotalItems(from: notification)
            Task { @MainActor in
                guard let manager else { return }
                if shouldRequireHost {
                    let storeRunning = !NSRunningApplication.runningApplications(
                        withBundleIdentifier: Constants.appStoreBundleIdentifier
                    ).isEmpty || !NSRunningApplication.runningApplications(
                        withBundleIdentifier: "\(Constants.appStoreBundleIdentifier).development"
                    ).isEmpty
                    guard storeRunning else { return }
                }
                let localSummary = EditionMigrationCoordinator.summarize(items: manager.photos)
                let totalItems = payloadCount ?? localSummary.totalItems

                EditionMigrationCoordinator.markCompletedMigrationToAppStore(totalItems: totalItems)
                manager.setLaunchAtLogin(false)
                manager.hideAllDesktopWindowsForMigration()

                let backupURL: URL?
                if let existing = EditionMigrationCoordinator.sessionDocumentsBackupURL,
                   FileManager.default.fileExists(atPath: existing.path) {
                    backupURL = existing
                } else {
                    let storageDir = manager.storageDir
                    let created = try? await Task.detached(priority: .userInitiated) {
                        try EditionMigrationCoordinator.createDocumentsBackup(from: storageDir)
                    }.value
                    if let created {
                        EditionMigrationCoordinator.sessionDocumentsBackupURL = created
                    }
                    backupURL = created
                }

                onMigrationCompleted(totalItems, backupURL)
            }
        }
    }

    func stop() {
        if let token {
            center.removeObserver(token)
            self.token = nil
        }
    }

    deinit {
        if let token {
            center.removeObserver(token)
        }
    }
}

@MainActor
extension PhotoManager {
    /// Hides every desktop widget window, caption, rotation timer, and live watcher in memory
    /// without mutating `photos.json`, so widgets are not duplicated once the App Store edition
    /// takes over.
    func hideAllDesktopWindowsForMigration() {
        photosLibraryObserver?.cancelPendingSync()
        stopAllLiveFolderWatchers()
        cancelCollageInteractions(endAppearancePreviews: true)
        for window in windows.values {
            window.hidePhoto()
        }
        windows.removeAll()
        for window in collageLabelWindows.values {
            window.close()
        }
        collageLabelWindows.removeAll()
        for timer in rotationTimers.values {
            timer.cancel()
        }
        rotationTimers.removeAll()
    }
}
#endif

// MARK: - App Store Edition Handoff Listener

#if ARRAS_APP_STORE
extension EditionMigrationCoordinator {
    static let didDismissFirstLaunchOfferKey = "migration.didDismissAppStoreFirstLaunchOffer"

    static func shouldOfferFirstLaunchMigration(defaults: UserDefaults = .standard) -> Bool {
        !defaults.bool(forKey: didDismissFirstLaunchOfferKey)
    }

    static func markFirstLaunchMigrationDismissed(defaults: UserDefaults = .standard) {
        defaults.set(true, forKey: didDismissFirstLaunchOfferKey)
    }

    /// Observes handoff requests posted when the Direct edition triggers one-click migration.
    @MainActor
    static func observeDirectHandoffRequest(
        center: DistributedNotificationCenter = .default(),
        handler: @escaping @MainActor () -> Void
    ) -> NSObjectProtocol {
        center.addObserver(
            forName: directRequestedHandoffNotification,
            object: nil,
            queue: .main
        ) { _ in
            Task { @MainActor in
                handler()
            }
        }
    }
}
#endif
