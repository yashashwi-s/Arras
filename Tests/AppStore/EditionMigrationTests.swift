import AppKit
import XCTest
@testable import Arras

final class EditionMigrationTests: XCTestCase {
    private var root: URL!
    private var calendar: Calendar!
    private let png = Data(
        base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
    )!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ArrasEditionMigrationTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    }

    override func tearDownWithError() throws {
        if let root, FileManager.default.fileExists(atPath: root.path) {
            try FileManager.default.removeItem(at: root)
        }
    }

    private func makeDate(_ year: Int, _ month: Int, _ day: Int, hour: Int, minute: Int = 0, second: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute, second: second))!
    }

    private func writeLibrary(_ name: String, items: [PhotoItem]) throws -> URL {
        let dir = root.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try JSONEncoder().encode(items).write(to: dir.appendingPathComponent("photos.json"), options: .atomic)
        return dir
    }

    // MARK: - Discount Cutoff & Farewell Copy

    func testDiscountCutoffAndFarewellCopyBeforeAndAfterJanuary4() {
        let beforeCutoff = makeDate(2027, 1, 4, hour: 23, minute: 59, second: 59)
        let afterCutoff = makeDate(2027, 1, 5, hour: 0, minute: 0, second: 0)

        XCTAssertTrue(MigrationOfferPolicy.isDiscountActive(now: beforeCutoff, calendar: calendar))
        XCTAssertFalse(MigrationOfferPolicy.isDiscountActive(now: afterCutoff, calendar: calendar))

        XCTAssertEqual(
            MigrationOfferPolicy.farewellBody(now: beforeCutoff, calendar: calendar),
            "Arras has moved to the Mac App Store, and it's free there.\nThis version won't get any more updates. Your widgets come with you in one click.\nThank you for using Arras early: 20% off Arras Pro, until January 4 only."
        )
        XCTAssertEqual(MigrationOfferPolicy.farewellPrimaryButtonTitle(now: beforeCutoff, calendar: calendar), "Move & get 20% off")
        XCTAssertEqual(MigrationOfferPolicy.activeOfferCode(now: beforeCutoff, calendar: calendar), "ARRASEARLY20")
        XCTAssertTrue(MigrationOfferPolicy.offerRedeemURL(now: beforeCutoff, calendar: calendar).absoluteString.contains("ARRASEARLY20"))

        let expiredBody = MigrationOfferPolicy.farewellBody(now: afterCutoff, calendar: calendar)
        let expiredButton = MigrationOfferPolicy.farewellPrimaryButtonTitle(now: afterCutoff, calendar: calendar)
        XCTAssertEqual(
            expiredBody,
            "Arras has moved to the Mac App Store, and it's free there.\nThis version won't get any more updates. Your widgets come with you in one click."
        )
        XCTAssertEqual(expiredButton, "Move to App Store version")
        XCTAssertFalse(expiredBody.localizedCaseInsensitiveContains("20%"))
        XCTAssertFalse(expiredBody.localizedCaseInsensitiveContains("January 4"))
        XCTAssertFalse(expiredBody.localizedCaseInsensitiveContains("discount"))
        XCTAssertFalse(expiredButton.localizedCaseInsensitiveContains("20%"))
        // Moves stay countable in App Analytics, also after the offer has ended.
        XCTAssertTrue(MigrationOfferPolicy.migrationDestinationURL.absoluteString.contains("ct=direct-move"))
        // The date people read has to be the date the offer really ends.
        let cutoff = MigrationOfferPolicy.discountCutoffComponents
        let shown = DateFormatter()
        shown.locale = Locale(identifier: "en_US_POSIX"); shown.timeZone = calendar.timeZone; shown.dateFormat = "MMMM d"
        XCTAssertEqual(MigrationOfferPolicy.discountDeadlineText,
                       shown.string(from: makeDate(cutoff.year, cutoff.month, cutoff.day, hour: 12)))
        XCTAssertNil(MigrationOfferPolicy.activeOfferCode(now: afterCutoff, calendar: calendar))
        XCTAssertFalse(MigrationOfferPolicy.offerRedeemURL(now: afterCutoff, calendar: calendar).absoluteString.contains("ARRASEARLY20"))

        XCTAssertEqual(MigrationOfferPolicy.moveMenuItemTitle, "Move to App Store…")
        XCTAssertFalse(MigrationOfferPolicy.moveMenuItemTitle.localizedCaseInsensitiveContains("20%"))
    }

    // MARK: - Prompt Formatting

    func testMigrationSummaryAndRemovalPromptFormatting() {
        XCTAssertEqual(
            MigrationOfferPolicy.migrationSummaryPrompt(widgets: 14, collages: 2, slideshows: 1),
            "Bring over 14 widgets, 2 collages and 1 slideshow from your previous Arras?"
        )
        XCTAssertEqual(
            MigrationOfferPolicy.migrationSummaryPrompt(widgets: 1, collages: 0, slideshows: 0),
            "Bring over 1 widget from your previous Arras?"
        )
        XCTAssertEqual(
            MigrationOfferPolicy.migrationSummaryPrompt(widgets: 0, collages: 1, slideshows: 3),
            "Bring over 1 collage and 3 slideshows from your previous Arras?"
        )
        XCTAssertEqual(
            MigrationOfferPolicy.migrationSummaryPrompt(widgets: 2, collages: 1, slideshows: 0),
            "Bring over 2 widgets and 1 collage from your previous Arras?"
        )
        XCTAssertEqual(
            MigrationOfferPolicy.migrationSummaryPrompt(widgets: 0, collages: 0, slideshows: 0),
            "Bring over your library from your previous Arras?"
        )

        XCTAssertEqual(
            MigrationOfferPolicy.directRemovalPrompt(totalItems: 17),
            "All 17 items are now in Arras from the App Store. Remove the old version?"
        )
        XCTAssertEqual(
            MigrationOfferPolicy.directRemovalPrompt(totalItems: 1),
            "Your widget is now in Arras from the App Store. Remove the old version?"
        )
        XCTAssertEqual(
            MigrationOfferPolicy.directRemovalPrompt(totalItems: 16, skippedItems: 1),
            "16 items are now in Arras from the App Store. 1 item couldn't be read and is still here, so you may want to keep this version for now."
        )
        XCTAssertFalse(MigrationOfferPolicy.directRemovalPrompt(totalItems: 3).contains("Documents"))
    }

    // MARK: - Library Inspection

    func testInspectLibraryCountsItemsDetectsSourcesAndRejectsInvalidManifests() throws {
        var items: [PhotoItem] = (1...14).map { i in
            var item = PhotoItem(filename: "widget-\(i).png")
            item.customName = "Widget \(i)"
            return item
        }
        for i in 1...2 {
            var collage = PhotoItem(filename: "")
            collage.customName = "Collage \(i)"
            collage.desktopCollage = DesktopCollageSettings()
            items.append(collage)
        }

        var folderSlideshow = PhotoItem(filename: "slide-1.png")
        folderSlideshow.customName = "Summer Trip"
        folderSlideshow.spaceImageFilenames = ["slide-1.png", "slide-2.png"]
        folderSlideshow.liveFolderSource = LiveFolderSource(
            bookmarkData: Data([0x01, 0x02]),
            sourcePath: "/Users/example/Pictures/Summer Trip",
            displayName: "Summer Trip"
        )
        items.append(folderSlideshow)

        var photosSlideshow = PhotoItem(filename: "album-1.png")
        photosSlideshow.customName = "Family Favorites"
        photosSlideshow.spaceImageFilenames = ["album-1.png"]
        photosSlideshow.photosLibrarySource = PhotosLibrarySource(
            localIdentifier: "album-local-id-42",
            collectionType: .userAlbum,
            displayName: "Favorites"
        )
        items.append(photosSlideshow)

        let sourceDir = try writeLibrary("inspect-source", items: items)
        let summary = try XCTUnwrap(EditionMigrationCoordinator.inspectLibrary(at: sourceDir))
        XCTAssertEqual(summary.widgetCount, 14)
        XCTAssertEqual(summary.collageCount, 2)
        XCTAssertEqual(summary.slideshowCount, 2)
        XCTAssertEqual(summary.totalItems, 18)
        XCTAssertEqual(summary.linkedFolders, [
            ReconnectableSource(id: folderSlideshow.id, name: "Summer Trip", kind: .folder, detail: "/Users/example/Pictures/Summer Trip")
        ])
        XCTAssertEqual(summary.photosAlbums, [
            ReconnectableSource(id: photosSlideshow.id, name: "Family Favorites", kind: .photosAlbum, detail: "Album · Favorites")
        ])
        XCTAssertTrue(summary.needsReconnection)

        let emptyDir = root.appendingPathComponent("no-manifest", isDirectory: true)
        try FileManager.default.createDirectory(at: emptyDir, withIntermediateDirectories: true)
        XCTAssertNil(EditionMigrationCoordinator.inspectLibrary(at: emptyDir))

        let corruptDir = root.appendingPathComponent("corrupt-manifest", isDirectory: true)
        try FileManager.default.createDirectory(at: corruptDir, withIntermediateDirectories: true)
        try Data("{not json".utf8).write(to: corruptDir.appendingPathComponent("photos.json"))
        XCTAssertNil(EditionMigrationCoordinator.inspectLibrary(at: corruptDir))
    }

    // MARK: - Partial Import & Full Import

    func testUnreadableItemsAreSkippedAndListedWhileTheRestImports() throws {
        var validWidget = PhotoItem(filename: "ok.png")
        validWidget.customName = "Desk Portrait"
        var brokenWidget = PhotoItem(filename: "missing-sunset.png")
        brokenWidget.customName = "Kyoto Sunset"
        var brokenCollage = PhotoItem(filename: "")
        brokenCollage.customName = "Broken Board"
        brokenCollage.desktopCollage = DesktopCollageSettings()
        brokenCollage.spaceImageFilenames = ["missing-backdrop.png"]
        var collageMember = PhotoItem(filename: "ok.png")
        collageMember.collageParentID = brokenCollage.id

        let source = try writeLibrary("partial-source", items: [validWidget, brokenWidget, brokenCollage, collageMember])
        try png.write(to: source.appendingPathComponent("ok.png"))
        let sourceManifest = try Data(contentsOf: source.appendingPathComponent("photos.json"))

        let destination = root.appendingPathComponent("partial-destination", isDirectory: true)
        var broadcast: (total: Int, skipped: Int)?
        let result = EditionMigrationImporter.importLibrary(
            from: source, to: destination, stagingParent: root,
            broadcastCompletion: { broadcast = ($0, $1) }
        )

        guard case .succeeded(let summary, let skipped) = result else {
            return XCTFail("Expected the readable widget to import, got \(result)")
        }
        XCTAssertEqual(summary.totalItems, 1)
        XCTAssertEqual(skipped.map(\.itemName), ["Kyoto Sunset", "Broken Board"])
        XCTAssertTrue(skipped[0].reason.contains("missing-sunset.png"))
        XCTAssertEqual(broadcast?.total, 1)
        XCTAssertEqual(broadcast?.skipped, 2)

        let imported = try JSONDecoder().decode([PhotoItem].self, from: Data(contentsOf: destination.appendingPathComponent("photos.json")))
        XCTAssertEqual(imported.map(\.id), [validWidget.id], "Broken items and members of a broken collage stay behind")
        XCTAssertEqual(try Data(contentsOf: source.appendingPathComponent("photos.json")), sourceManifest, "The previous library is never modified")
    }

    func testLibraryWithNothingReadableFailsAndLeavesDestinationUntouched() throws {
        var missingItem = PhotoItem(filename: "missing.png")
        missingItem.customName = "Missing Postcard"
        var corruptItem = PhotoItem(filename: "corrupt.png")
        corruptItem.customName = "Damaged Polaroid"
        let source = try writeLibrary("all-broken-source", items: [missingItem, corruptItem])
        try Data("not-an-image".utf8).write(to: source.appendingPathComponent("corrupt.png"))
        let destination = try writeLibrary("all-broken-dest", items: [])

        var broadcastCalled = false
        guard case .failed(let headline, let failures) = EditionMigrationImporter.importLibrary(
            from: source, to: destination, stagingParent: root, broadcastCompletion: { _, _ in broadcastCalled = true }
        ) else {
            return XCTFail("A library with no readable items must not report success")
        }
        XCTAssertEqual(headline, MigrationOfferPolicy.importFailureHeadline)
        XCTAssertEqual(failures.map(\.itemName), ["Missing Postcard", "Damaged Polaroid"])
        XCTAssertFalse(broadcastCalled)
        XCTAssertTrue(SandboxLibraryImport.destinationIsEmpty(destination))
    }

    @MainActor
    func testFullValidatedImportCommitsBroadcastsAndPreservesReconnectableSources() async throws {
        var widget = PhotoItem(filename: "desk.png")
        widget.customName = "Desk Note"
        widget.isVisible = false

        var collage = PhotoItem(filename: "")
        collage.customName = "Weekend Board"
        collage.desktopCollage = DesktopCollageSettings()

        var liveFolder = PhotoItem(filename: "slide.png")
        liveFolder.customName = "Studio Folder"
        liveFolder.isVisible = false
        liveFolder.spaceImageFilenames = ["slide.png"]
        liveFolder.liveFolderSource = LiveFolderSource(
            bookmarkData: Data([1, 2, 3]),
            sourcePath: "/Users/example/Pictures/Studio",
            displayName: "Studio"
        )

        let source = try writeLibrary("full-source", items: [widget, collage, liveFolder])
        try png.write(to: source.appendingPathComponent("desk.png"))
        try png.write(to: source.appendingPathComponent("slide.png"))

        let manager = PhotoManager(storageDirectory: root.appendingPathComponent("store-destination"))
        XCTAssertTrue(manager.canImportExistingLibrary)

        var broadcastedTotal: Int?
        let result = await EditionMigrationImporter.importLibrary(
            from: source,
            into: manager,
            broadcastCompletion: { total, _ in broadcastedTotal = total }
        )

        guard case .succeeded(let summary, let skipped) = result else {
            return XCTFail("Expected validated import to succeed, got \(result)")
        }
        XCTAssertEqual(summary.widgetCount, 1)
        XCTAssertEqual(summary.collageCount, 1)
        XCTAssertEqual(summary.slideshowCount, 1)
        XCTAssertEqual(summary.totalItems, 3)
        XCTAssertTrue(skipped.isEmpty)
        XCTAssertEqual(summary.linkedFolders.map(\.name), ["Studio Folder"])
        XCTAssertEqual(broadcastedTotal, 3)
        XCTAssertEqual(Set(manager.photos.map(\.id)), Set([widget.id, collage.id, liveFolder.id]))
        XCTAssertEqual(manager.photos.first(where: { $0.id == liveFolder.id })?.liveFolderSource?.status, .needsRelink)
    }

    @MainActor
    func testPreviousLibraryCanBeAddedToANonEmptyDesktopWithoutReplacingIt() throws {
        var existing = PhotoItem(filename: "existing.png")
        existing.customName = "Already Here"
        existing.isVisible = false
        let destination = try writeLibrary("occupied-destination", items: [existing])
        try png.write(to: destination.appendingPathComponent("existing.png"))
        let manager = PhotoManager(storageDirectory: destination)
        XCTAssertEqual(manager.photos.map(\.id), [existing.id])
        XCTAssertFalse(manager.canImportExistingLibrary, "A folder copy must never replace a desktop with widgets")

        var previous = PhotoItem(filename: "previous.png")
        previous.customName = "From Direct"
        previous.isVisible = false
        let source = try writeLibrary("previous-source", items: [previous])
        try png.write(to: source.appendingPathComponent("previous.png"))

        guard case .ready(let archive, let summary, _) = EditionMigrationImporter.packageLibraryForMerge(
            from: source, temporaryParent: root, version: "2.6.0"
        ) else { return XCTFail("Expected the previous library to package for merging") }
        XCTAssertEqual(summary.totalItems, 1)

        XCTAssertEqual(try manager.importLayout(from: archive, mode: .merge), 1)
        XCTAssertEqual(manager.photos.count, 2)
        XCTAssertTrue(manager.photos.contains { $0.id == existing.id }, "Existing widgets stay")
        XCTAssertEqual(manager.photos.filter { $0.customName == "From Direct" }.count, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.appendingPathComponent("previous.png").path),
                      "The previous library is never modified")
    }

    func testInvalidPreviousLibraryIsNotPackagedForMerge() throws {
        let source = try writeLibrary("broken-source", items: [PhotoItem(filename: "missing.png")])
        guard case .failed(_, let failures) = EditionMigrationImporter.packageLibraryForMerge(
            from: source, temporaryParent: root, version: "2.6.0"
        ) else { return XCTFail("A library with missing media must not be offered for merge") }
        XCTAssertFalse(failures.isEmpty)
    }

    // MARK: - Handoff Payload, URL & Dismissal Persistence

    func testNotificationPayloadMigrationURLAndStartEmptyDismissal() {
        let payload = EditionMigrationCoordinator.encodeCompletedPayload(totalItems: 17)
        let note = Notification(name: EditionMigrationCoordinator.migrationCompletedNotification, object: payload, userInfo: nil)
        XCTAssertEqual(EditionMigrationCoordinator.parseCompletedTotalItems(from: note), 17)
        XCTAssertEqual(EditionMigrationCoordinator.parseCompletedSkippedItems(from: note), 0)
        let partial = Notification(name: EditionMigrationCoordinator.migrationCompletedNotification,
                                   object: EditionMigrationCoordinator.encodeCompletedPayload(totalItems: 15, skippedItems: 2), userInfo: nil)
        XCTAssertEqual(EditionMigrationCoordinator.parseCompletedTotalItems(from: partial), 15)
        XCTAssertEqual(EditionMigrationCoordinator.parseCompletedSkippedItems(from: partial), 2)
        XCTAssertNil(EditionMigrationCoordinator.parseCompletedSourcePath(from: partial))

        let library = "/Users/someone/Library/Application Support/PhotoWidget;odd"
        let sourced = Notification(name: EditionMigrationCoordinator.migrationCompletedNotification,
                                   object: EditionMigrationCoordinator.encodeCompletedPayload(totalItems: 4, skippedItems: 1, sourcePath: library), userInfo: nil)
        XCTAssertEqual(EditionMigrationCoordinator.parseCompletedTotalItems(from: sourced), 4)
        XCTAssertEqual(EditionMigrationCoordinator.parseCompletedSkippedItems(from: sourced), 1)
        XCTAssertEqual(EditionMigrationCoordinator.parseCompletedSourcePath(from: sourced), library)
        XCTAssertTrue(EditionMigrationCoordinator.isSameLibrary(library + "/", as: URL(fileURLWithPath: library, isDirectory: true)))
        XCTAssertFalse(EditionMigrationCoordinator.isSameLibrary("/private/tmp/scratch-library", as: URL(fileURLWithPath: library, isDirectory: true)))

        let folder = root.appendingPathComponent("Handed Off Library", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        XCTAssertTrue(EditionMigrationCoordinator.isHandedOffLibraryFolder(folder))
        XCTAssertFalse(EditionMigrationCoordinator.isHandedOffLibraryFolder(root.appendingPathComponent("backup.arras")))
        XCTAssertFalse(EditionMigrationCoordinator.isHandedOffLibraryFolder(URL(string: "arras-store://migrate")!))

        XCTAssertTrue(EditionMigrationCoordinator.isMigrationURL(URL(string: "arras-store://migrate")!))
        XCTAssertFalse(EditionMigrationCoordinator.isMigrationURL(URL(string: "https://tryarras.tech/")!))
        XCTAssertFalse(EditionMigrationCoordinator.isMigrationURL(URL(string: "arras-store://settings")!))

        let suiteName = "com.yashashwi.arras.migrationDismissal.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        XCTAssertTrue(EditionMigrationCoordinator.shouldOfferFirstLaunchMigration(defaults: defaults))
        EditionMigrationCoordinator.markFirstLaunchMigrationDismissed(defaults: defaults)
        XCTAssertFalse(EditionMigrationCoordinator.shouldOfferFirstLaunchMigration(defaults: defaults))
    }

    // MARK: - Planning a Move From the Direct Edition

    func testDirectMovePlanHandlesEmptyAndPopulatedLibraries() throws {
        let listing = MigrationOfferPolicy.migrationDestinationURL
        let storeApp = URL(fileURLWithPath: "/Applications/Arras.app")
        let empty = root.appendingPathComponent("empty-direct-library", isDirectory: true)
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        let populated = try writeLibrary("populated-direct-library", items: [PhotoItem(filename: "a.png")])
        typealias Plan = EditionMigrationCoordinator.DirectMovePlan
        func plan(_ library: URL, _ app: URL?) -> Plan {
            EditionMigrationCoordinator.planDirectMoveToAppStore(libraryDirectory: library, appStoreAppURL: app)
        }

        XCTAssertEqual(plan(empty, nil), .openAppStoreListing(url: listing, shouldArmPendingHandoff: false))
        XCTAssertEqual(plan(empty, storeApp), .handOffToAppStoreApp(appURL: storeApp, hasLibraryManifest: false))
        XCTAssertEqual(plan(populated, nil), .openAppStoreListing(url: listing, shouldArmPendingHandoff: true))
        XCTAssertEqual(plan(populated, storeApp), .handOffToAppStoreApp(appURL: storeApp, hasLibraryManifest: true))
    }

    /// macOS redirects `Library/Application Support/PhotoWidget` to the Store app's own
    /// container, so the direct edition must hand over a copy under another name.
    func testHandoffUsesACopyOutsideTheStoreAppsOwnLibraryPath() throws {
        let library = try writeLibrary("Application Support/PhotoWidget", items: [PhotoItem(filename: "a.png"), PhotoItem(filename: "b.png")])
        let original = try Data(contentsOf: library.appendingPathComponent("photos.json"))
        let expected = root.appendingPathComponent("Application Support/Arras Move to App Store/PhotoWidget", isDirectory: true)

        let copy = try EditionMigrationCoordinator.makeHandoffCopy(of: library)
        XCTAssertEqual(copy.path, expected.path)
        XCTAssertFalse(EditionMigrationCoordinator.isSameLibrary(copy.path, as: library))
        XCTAssertTrue(EditionMigrationCoordinator.isHandedOffLibraryFolder(copy))
        XCTAssertEqual(EditionMigrationCoordinator.inspectLibrary(at: copy)?.widgetCount, 2)

        // The completion notice names whichever folder was imported; both mean this library.
        XCTAssertTrue(EditionMigrationCoordinator.isLibraryOrHandoffCopy(copy.path, of: library))
        XCTAssertTrue(EditionMigrationCoordinator.isLibraryOrHandoffCopy(library.path, of: library))
        XCTAssertFalse(EditionMigrationCoordinator.isLibraryOrHandoffCopy(root.appendingPathComponent("Other/PhotoWidget").path, of: library))

        // A later move replaces the earlier copy instead of failing or merging with it.
        try Data().write(to: copy.appendingPathComponent("stale.png"))
        _ = try EditionMigrationCoordinator.makeHandoffCopy(of: library)
        XCTAssertFalse(FileManager.default.fileExists(atPath: copy.appendingPathComponent("stale.png").path))

        EditionMigrationCoordinator.removeHandoffCopy(for: library)
        XCTAssertFalse(FileManager.default.fileExists(atPath: expected.deletingLastPathComponent().path))
        XCTAssertEqual(try Data(contentsOf: library.appendingPathComponent("photos.json")), original)
        XCTAssertThrowsError(try EditionMigrationCoordinator.makeHandoffCopy(of: root.appendingPathComponent("missing")))
    }

    func testOnlyAppStoreVersionsThatAcceptALibraryReceiveOne() throws {
        for (version, ready) in [("2.5.3", false), ("2.5.10", false), ("2.6.0", true), ("2.6.1", true), ("2.10.0", true), ("3.0", true)] {
            XCTAssertEqual(EditionMigrationCoordinator.canReceiveLibrary(appStoreVersion: version), ready, version)
        }
        XCTAssertFalse(EditionMigrationCoordinator.canReceiveLibrary(appStoreVersion: nil))
        XCTAssertNil(EditionMigrationCoordinator.appStoreEditionReadyForHandoff(at: nil))

        // The App Store updates an app in place, so the version has to be read again each time.
        let app = root.appendingPathComponent("Arras.app", isDirectory: true)
        let contents = app.appendingPathComponent("Contents", isDirectory: true)
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        func install(_ version: String) throws {
            let info = try PropertyListSerialization.data(fromPropertyList: ["CFBundleShortVersionString": version], format: .xml, options: 0)
            try info.write(to: contents.appendingPathComponent("Info.plist"), options: .atomic)
        }
        XCTAssertNil(EditionMigrationCoordinator.appStoreEditionReadyForHandoff(at: app))
        try install("2.5.3")
        XCTAssertNil(EditionMigrationCoordinator.appStoreEditionReadyForHandoff(at: app))
        try install("2.6.0")
        XCTAssertEqual(EditionMigrationCoordinator.appStoreEditionReadyForHandoff(at: app), app)
    }
}
