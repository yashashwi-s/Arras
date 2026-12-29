import AppKit
import Darwin
import Foundation
import SwiftUI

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

/// Coordinates inspection, the folder handoff, completion notifications, and safe
/// post-migration cleanup between the Direct (`com.yashashwi.tableau`) and Mac App Store
/// (`com.yashashwi.arras.appstore`) editions.
///
/// The Direct edition hands its library folder to the Store app by opening the folder
/// *with* that app. Launch Services delivers it to `application(_:open:)` together with a
/// sandbox extension, so the sandboxed app can read the folder without an Open panel. The
/// Store app still shows what it found and copies only after the person confirms.
enum EditionMigrationCoordinator {
    static let migrationCompletedNotification = Notification.Name("com.yashashwi.arras.editionMigrationCompleted")
    private static let totalItemsPayloadPrefix = "totalItems="
    private static let skippedItemsPayloadKey = "skipped="
    private static let sourcePathPayloadKey = "source="

    enum MigrationError: LocalizedError {
        case sourceLibraryMissing, appBundleMissing
        var errorDescription: String? {
            switch self {
            case .sourceLibraryMissing: "Could not find your Arras library folder."
            case .appBundleMissing: "Could not locate the previous Arras application bundle to move to the Trash."
            }
        }
    }

    // MARK: - Discovery & URL Routing

    static func isAppStoreEditionInstalled() -> URL? { NSWorkspace.shared.urlForApplication(withBundleIdentifier: Constants.appStoreBundleIdentifier) }
    /// The first App Store version that accepts a library handed to it. Older ones open and ignore it.
    static let firstHandoffVersion = "2.6.0"

    static func canReceiveLibrary(appStoreVersion version: String?) -> Bool {
        guard let version else { return false }
        return version.compare(firstHandoffVersion, options: .numeric) != .orderedAscending
    }

    /// Reads the version from disk: `Bundle` keeps the old values after the App Store
    /// updates an app in place while this one is running.
    static func appStoreEditionReadyForHandoff(at appURL: URL?) -> URL? {
        guard let appURL,
              let data = try? Data(contentsOf: appURL.appendingPathComponent("Contents/Info.plist")),
              let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              canReceiveLibrary(appStoreVersion: info["CFBundleShortVersionString"] as? String) else { return nil }
        return appURL
    }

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

    // MARK: - Handoff Copy

    /// Where the direct edition puts the copy it hands to the Store app.
    ///
    /// macOS rewrites a delivered path under the home folder to the receiving sandboxed app's
    /// own container whenever the same relative path exists there. The Store app always has
    /// its own `Library/Application Support/PhotoWidget`, so handing over the real library
    /// made it read itself. A folder name the Store app never creates arrives unchanged.
    static func handoffCopyURL(for libraryDirectory: URL) -> URL {
        libraryDirectory.standardizedFileURL.deletingLastPathComponent()
            .appendingPathComponent("Arras Move to App Store", isDirectory: true)
            .appendingPathComponent("PhotoWidget", isDirectory: true)
    }

    /// Replaces any earlier copy. On APFS this clones the files, so it is quick and takes no
    /// extra space. The original library is only read.
    static func makeHandoffCopy(of libraryDirectory: URL) throws -> URL {
        let copy = handoffCopyURL(for: libraryDirectory)
        removeHandoffCopy(for: libraryDirectory)
        try FileManager.default.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: true)
        do {
            try FileManager.default.copyItem(at: libraryDirectory.resolvingSymlinksInPath(), to: copy)
        } catch {
            removeHandoffCopy(for: libraryDirectory)
            throw error
        }
        return copy
    }

    static func removeHandoffCopy(for libraryDirectory: URL) {
        try? FileManager.default.removeItem(at: handoffCopyURL(for: libraryDirectory).deletingLastPathComponent())
    }

    // MARK: - Distributed Notifications

    /// Encodes counts in `object` because App Sandbox strips `userInfo` on distributed
    /// notifications: `totalItems=N;skipped=M;source=/path`. The source path comes last
    /// because a path may itself contain `;`. Every running direct edition hears the
    /// notification, so each one acts only when `source` names its own library folder or the
    /// copy it handed over.
    static func encodeCompletedPayload(totalItems: Int, skippedItems: Int = 0, sourcePath: String? = nil) -> String {
        var payload = "\(totalItemsPayloadPrefix)\(max(0, totalItems))"
        if skippedItems > 0 { payload += ";\(skippedItemsPayloadKey)\(skippedItems)" }
        if let sourcePath { payload += ";\(sourcePathPayloadKey)\(sourcePath)" }
        return payload
    }

    static func parseCompletedSourcePath(from notification: Notification) -> String? {
        guard let object = notification.object as? String,
              let range = object.range(of: ";\(sourcePathPayloadKey)") else { return nil }
        let path = String(object[range.upperBound...])
        return path.isEmpty ? nil : path
    }

    static func isSameLibrary(_ path: String, as directory: URL) -> Bool {
        func canonical(_ url: URL) -> String { url.resolvingSymlinksInPath().standardizedFileURL.path }
        return canonical(URL(fileURLWithPath: path, isDirectory: true)) == canonical(directory)
    }

    /// True for the library itself (chosen in the Store app's Open panel) and for the copy
    /// this app handed over.
    static func isLibraryOrHandoffCopy(_ path: String, of directory: URL) -> Bool {
        isSameLibrary(path, as: directory) || isSameLibrary(path, as: handoffCopyURL(for: directory))
    }

    static func parseCompletedTotalItems(from notification: Notification) -> Int? {
        if let object = notification.object as? String {
            let first = object.split(separator: ";").first.map(String.init) ?? object
            let numeric = first.hasPrefix(totalItemsPayloadPrefix) ? String(first.dropFirst(totalItemsPayloadPrefix.count)) : first
            if let parsed = Int(numeric) { return max(0, parsed) }
        }
        return (notification.userInfo?["totalItems"] as? Int).map { max(0, $0) }
    }

    static func parseCompletedSkippedItems(from notification: Notification) -> Int {
        guard let object = notification.object as? String else { return 0 }
        let counts = object.range(of: ";\(sourcePathPayloadKey)").map { String(object[..<$0.lowerBound]) } ?? object
        for part in counts.split(separator: ";") where part.hasPrefix(skippedItemsPayloadKey) {
            return max(0, Int(part.dropFirst(skippedItemsPayloadKey.count)) ?? 0)
        }
        return 0
    }

    static func broadcastMigrationCompleted(totalItems: Int, skippedItems: Int = 0, sourcePath: String,
                                            center: DistributedNotificationCenter = .default(),
                                            defaults: UserDefaults = .standard) {
        defaults.set(true, forKey: MigrationOfferPolicy.movedFromDirectKey)
        center.postNotificationName(migrationCompletedNotification,
                                    object: encodeCompletedPayload(totalItems: totalItems, skippedItems: skippedItems, sourcePath: sourcePath),
                                    userInfo: nil, deliverImmediately: true)
    }

    enum DirectMovePlan: Equatable, Sendable {
        case handOffToAppStoreApp(appURL: URL, hasLibraryManifest: Bool)
        case openAppStoreListing(url: URL, shouldArmPendingHandoff: Bool)
    }

    /// Pure decision rule for moving from Direct to the Mac App Store edition.
    /// Fresh/empty Direct installs without `photos.json` open the App Store listing cleanly
    /// instead of failing with `sourceLibraryMissing`, and never arm a folder handoff for a
    /// nonexistent manifest.
    static func planDirectMoveToAppStore(
        libraryDirectory: URL,
        appStoreAppURL: URL?
    ) -> DirectMovePlan {
        let hasManifest = FileManager.default.fileExists(
            atPath: libraryDirectory.appendingPathComponent("photos.json").path
        )
        if let appStoreAppURL {
            return .handOffToAppStoreApp(appURL: appStoreAppURL, hasLibraryManifest: hasManifest)
        }
        return .openAppStoreListing(url: MigrationOfferPolicy.migrationDestinationURL,
                                    shouldArmPendingHandoff: hasManifest)
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }
}

// MARK: - Shared Modal Sheet / Panel Presenter

/// Reports the content's ideal size so the presenter can resize its window *after* layout.
/// `NSHostingController.sizingOptions = .preferredContentSize` resized the window from
/// inside the layout pass; on a titled panel the resize changed the hosting view's safe
/// area, which requested another constraints pass and AppKit aborted the app ("more
/// Update Constraints in Window passes than there are views"). Reproduced with the
/// direct edition's farewell panel on launch.
private struct SelfSizingModalContent<Content: View>: View {
    let content: Content
    let resize: @MainActor (CGSize) -> Void

    var body: some View {
        content
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGSize.self, of: { $0.size }) { size in
                DispatchQueue.main.async { resize(size) }
            }
    }
}

@MainActor
final class MigrationModalPresenter {
    private var activePanel: NSPanel?
    private var activeSheetWindow: NSWindow?

    func present<Content: View>(title: String, parentWindow: NSWindow?, deduplicate: Bool, content: () -> Content) {
        if deduplicate, let visible = [activeSheetWindow, activePanel].compactMap({ $0 }).first(where: \.isVisible) {
            NSApp.activate(ignoringOtherApps: true)
            visible.makeKeyAndOrderFront(nil)
            return
        }
        dismissCurrent()
        weak var hostWindow: NSWindow?
        let controller = NSHostingController(rootView: SelfSizingModalContent(content: content()) { size in
            guard let window = hostWindow, size.width > 1, size.height > 1,
                  window.contentRect(forFrameRect: window.frame).size != size else { return }
            window.setContentSize(size)
        })
        controller.sizingOptions = []
        let initialSize = controller.view.fittingSize
        NSApp.activate(ignoringOtherApps: true)

        if let parentWindow, parentWindow.isVisible {
            let sheet = NSWindow(contentViewController: controller)
            sheet.styleMask = [.titled]
            sheet.isReleasedWhenClosed = false
            sheet.setContentSize(initialSize)
            hostWindow = sheet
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
        panel.setContentSize(initialSize)
        panel.center()
        hostWindow = panel
        activePanel = panel
        panel.makeKeyAndOrderFront(nil)
    }

    func dismissCurrent() {
        if let sheet = activeSheetWindow { sheet.sheetParent?.endSheet(sheet); sheet.orderOut(nil); activeSheetWindow = nil }
        if let panel = activePanel { panel.orderOut(nil); panel.close(); activePanel = nil }
    }
}

// MARK: - Direct Edition Handoff & Safe Removal

#if !ARRAS_APP_STORE
extension EditionMigrationCoordinator {
    static let didShowDirectFarewellKey = "migration.didShowDirectFarewell.2.6.0"
    static let completedToAppStoreKey = "migration.completedToAppStore"
    static let completedToAppStoreCountKey = "migration.completedToAppStoreCount"
    static let completedToAppStoreSkippedKey = "migration.completedToAppStoreSkipped"
    /// Set when Move found no Store app and opened its listing instead. The first launch of
    /// the Store app then receives the library automatically (see `DirectAppStoreLaunchWatcher`).
    static let pendingAppStoreHandoffKey = "migration.pendingAppStoreHandoff"

    enum DirectMoveOutcome: Equatable {
        case handedOffToAppStoreApp
        case openedAppStoreListing(url: URL)
    }

    /// Store bundle identifiers that may receive the handoff. The Debug identifier lets a
    /// development build of the Store app be tested against the Direct app.
    static var appStoreBundleIdentifiers: [String] {
        [Constants.appStoreBundleIdentifier, "\(Constants.appStoreBundleIdentifier).development"]
    }

    /// A move the person never finished leaves its copy behind. The Store app may still be
    /// showing the confirmation step for it, so it is only cleared while that app is closed.
    @MainActor
    static func removeAbandonedHandoffCopy(for libraryDirectory: URL) {
        guard appStoreBundleIdentifiers.allSatisfy({
            NSRunningApplication.runningApplications(withBundleIdentifier: $0).isEmpty
        }) else { return }
        removeHandoffCopy(for: libraryDirectory)
    }

    static func didCompleteMigrationToAppStore(defaults: UserDefaults = .standard) -> Bool { defaults.bool(forKey: completedToAppStoreKey) }
    static func migratedItemCount(defaults: UserDefaults = .standard) -> Int { max(0, defaults.integer(forKey: completedToAppStoreCountKey)) }
    static func skippedItemCount(defaults: UserDefaults = .standard) -> Int { max(0, defaults.integer(forKey: completedToAppStoreSkippedKey)) }
    static func shouldShowDirectFarewellOnLaunch(defaults: UserDefaults = .standard) -> Bool { !defaults.bool(forKey: didShowDirectFarewellKey) }
    static func markDirectFarewellShown(defaults: UserDefaults = .standard) { defaults.set(true, forKey: didShowDirectFarewellKey) }
    static func hasPendingAppStoreHandoff(defaults: UserDefaults = .standard) -> Bool { defaults.bool(forKey: pendingAppStoreHandoffKey) }
    static func setPendingAppStoreHandoff(_ pending: Bool, defaults: UserDefaults = .standard) { defaults.set(pending, forKey: pendingAppStoreHandoffKey) }

    static func markCompletedMigrationToAppStore(totalItems: Int, skippedItems: Int = 0, defaults: UserDefaults = .standard) {
        defaults.set(true, forKey: completedToAppStoreKey)
        defaults.set(max(0, totalItems), forKey: completedToAppStoreCountKey)
        defaults.set(max(0, skippedItems), forKey: completedToAppStoreSkippedKey)
        defaults.set(false, forKey: pendingAppStoreHandoffKey)
    }

    /// Disables Launch at Login first, moves the old Direct bundle to Trash, and optionally moves
    /// the old Application Support library folder to Trash (where it stays recoverable).
    static func trashOldDirectEdition(bundleURL: URL = Bundle.main.bundleURL, libraryDirectory: URL,
                                      deleteLibraryData: Bool, disableLaunchAtLogin: () -> Void) throws {
        disableLaunchAtLogin()
        let fm = FileManager.default
        guard fm.fileExists(atPath: bundleURL.path) else { throw MigrationError.appBundleMissing }
        try fm.trashItem(at: bundleURL, resultingItemURL: nil)
        if deleteLibraryData, fm.fileExists(atPath: libraryDirectory.path) { try fm.trashItem(at: libraryDirectory, resultingItemURL: nil) }
    }

    /// Opens a copy of the library folder with the Store app, which shows its import sheet on
    /// the confirmation step. See `handoffCopyURL(for:)` for why it is never the original.
    @MainActor
    static func handOffLibrary(_ libraryDirectory: URL, to appURL: URL) async throws {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: libraryDirectory.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw MigrationError.sourceLibraryMissing
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        configuration.promptsUserIfNeeded = false
        let copy = try await Task.detached(priority: .userInitiated) { try makeHandoffCopy(of: libraryDirectory) }.value
        _ = try await NSWorkspace.shared.open([copy], withApplicationAt: appURL, configuration: configuration)
    }

    /// Hands the library to the installed Store app, or opens its App Store listing (also when
    /// the installed one is too old to receive it and needs its update first) and remembers to hand the library over as soon as the newly installed app first launches.
    /// On fresh/empty Direct installs without `photos.json`, opens the Store app or listing
    /// cleanly without failing.
    @MainActor
    static func performDirectMoveToAppStore(
        libraryDirectory: URL,
        defaults: UserDefaults = .standard,
        installedAppStoreEdition: () -> URL? = { appStoreEditionReadyForHandoff(at: isAppStoreEditionInstalled()) },
        handOff: (URL, URL) async throws -> Void = { try await handOffLibrary($0, to: $1) },
        openURL: (URL) -> Bool = { NSWorkspace.shared.open($0) }
    ) async throws -> DirectMoveOutcome {
        switch planDirectMoveToAppStore(
            libraryDirectory: libraryDirectory,
            appStoreAppURL: installedAppStoreEdition()
        ) {
        case .handOffToAppStoreApp(let appURL, let hasManifest):
            if hasManifest {
                try await handOff(libraryDirectory, appURL)
            } else {
                let configuration = NSWorkspace.OpenConfiguration()
                configuration.activates = true
                _ = try await NSWorkspace.shared.openApplication(at: appURL, configuration: configuration)
            }
            setPendingAppStoreHandoff(false, defaults: defaults)
            return .handedOffToAppStoreApp
        case .openAppStoreListing(let destinationURL, let shouldArmPendingHandoff):
            setPendingAppStoreHandoff(shouldArmPendingHandoff, defaults: defaults)
            _ = openURL(destinationURL)
            return .openedAppStoreListing(url: destinationURL)
        }
    }
}

// MARK: - Direct Edition Store-Launch Watcher

/// After Move opened the App Store listing, waits for the Store app's first launch and hands
/// it the library, so a person who installs it from the listing never sees an Open panel.
@MainActor
final class DirectAppStoreLaunchWatcher {
    private var observation: NSKeyValueObservation?
    private let libraryDirectory: URL

    /// `didLaunchApplicationNotification` is never posted for LSUIElement apps, and the Store
    /// app is one, so this observes the list of running apps instead.
    init(libraryDirectory: URL) {
        self.libraryDirectory = libraryDirectory
        observation = NSWorkspace.shared.observe(\.runningApplications, options: [.new]) { [weak self] _, change in
            let launched = (change.newValue ?? []).map { ($0.bundleIdentifier, $0.bundleURL) }
            Task { @MainActor in
                for (bundleID, bundleURL) in launched { self?.storeAppLaunched(bundleID: bundleID, bundleURL: bundleURL) }
            }
        }
    }

    /// Called at Direct startup too: the Store app may have been installed while this app
    /// was not running. Handing off launches it and opens the confirmation sheet.
    func handOffIfPending() {
        guard EditionMigrationCoordinator.hasPendingAppStoreHandoff(),
              !EditionMigrationCoordinator.didCompleteMigrationToAppStore(),
              let appURL = EditionMigrationCoordinator.appStoreEditionReadyForHandoff(
                at: EditionMigrationCoordinator.isAppStoreEditionInstalled()) else { return }
        handOff(to: appURL)
    }

    private func storeAppLaunched(bundleID: String?, bundleURL: URL?) {
        // An older Store app leaves the handoff pending until it has been updated.
        guard let bundleID,
              EditionMigrationCoordinator.appStoreBundleIdentifiers.contains(bundleID),
              EditionMigrationCoordinator.hasPendingAppStoreHandoff(),
              !EditionMigrationCoordinator.didCompleteMigrationToAppStore(),
              let appURL = EditionMigrationCoordinator.appStoreEditionReadyForHandoff(at: bundleURL) else { return }
        handOff(to: appURL)
    }

    private func handOff(to appURL: URL) {
        // Clear first so a second launch notification cannot open a second sheet.
        EditionMigrationCoordinator.setPendingAppStoreHandoff(false)
        let library = libraryDirectory
        Task { @MainActor in
            do { try await EditionMigrationCoordinator.handOffLibrary(library, to: appURL) }
            catch { EditionMigrationCoordinator.setPendingAppStoreHandoff(true) }
        }
    }

    func stop() { observation?.invalidate(); observation = nil }
}

// MARK: - Direct Edition Completion Observer

@MainActor
final class DirectMigrationObserver {
    private var token: NSObjectProtocol?
    private let center: DistributedNotificationCenter

    init(manager: PhotoManager, center: DistributedNotificationCenter = .default(), requireRunningAppStoreHost: Bool? = nil,
         onMigrationCompleted: @escaping @MainActor (_ totalItems: Int, _ skippedItems: Int) -> Void) {
        let shouldRequireHost = requireRunningAppStoreHost ?? !PhotoManager.isUnitTestHost
        self.center = center
        token = center.addObserver(forName: EditionMigrationCoordinator.migrationCompletedNotification, object: nil, queue: .main) { [weak manager] note in
            let payloadCount = EditionMigrationCoordinator.parseCompletedTotalItems(from: note)
            let skipped = EditionMigrationCoordinator.parseCompletedSkippedItems(from: note)
            let sourcePath = EditionMigrationCoordinator.parseCompletedSourcePath(from: note)
            Task { @MainActor in
                // Another library was imported (a test library, a second Mac account's copy):
                // this app's widgets did not move, so it must not hide them or offer removal.
                guard let manager, let sourcePath,
                      EditionMigrationCoordinator.isLibraryOrHandoffCopy(sourcePath, of: manager.storageDir) else { return }
                if shouldRequireHost {
                    guard EditionMigrationCoordinator.appStoreBundleIdentifiers.contains(where: {
                        !NSRunningApplication.runningApplications(withBundleIdentifier: $0).isEmpty
                    }) else { return }
                }
                let totalItems = payloadCount ?? EditionMigrationCoordinator.summarize(items: manager.photos).totalItems
                EditionMigrationCoordinator.markCompletedMigrationToAppStore(totalItems: totalItems, skippedItems: skipped)
                EditionMigrationCoordinator.removeHandoffCopy(for: manager.storageDir)
                manager.setLaunchAtLogin(false)
                manager.hideAllDesktopWindowsForMigration()
                onMigrationCompleted(totalItems, skipped)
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

// MARK: - App Store Edition First-Launch Offer

#if ARRAS_APP_STORE
extension EditionMigrationCoordinator {
    static let didDismissFirstLaunchOfferKey = "migration.didDismissAppStoreFirstLaunchOffer"
    static func shouldOfferFirstLaunchMigration(defaults: UserDefaults = .standard) -> Bool { !defaults.bool(forKey: didDismissFirstLaunchOfferKey) }
    static func markFirstLaunchMigrationDismissed(defaults: UserDefaults = .standard) { defaults.set(true, forKey: didDismissFirstLaunchOfferKey) }

    /// A folder delivered through `application(_:open:)` rather than an `.arras` file or URL.
    static func isHandedOffLibraryFolder(_ url: URL) -> Bool {
        guard url.isFileURL, !BackupFormat.isArchiveURL(url) else { return false }
        return (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true || url.hasDirectoryPath
    }

    static func isDirectEditionRunning() -> Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: Constants.directBundleIdentifier).isEmpty
    }
}
#endif
