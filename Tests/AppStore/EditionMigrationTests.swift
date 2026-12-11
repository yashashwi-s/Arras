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

    func testDiscountCutoffAndFarewellCopyBeforeAndAfterDecember25() {
        let beforeCutoff = makeDate(2026, 12, 25, hour: 23, minute: 59, second: 59)
        let afterCutoff = makeDate(2026, 12, 26, hour: 0, minute: 0, second: 0)

        XCTAssertTrue(MigrationOfferPolicy.isDiscountActive(now: beforeCutoff, calendar: calendar))
        XCTAssertFalse(MigrationOfferPolicy.isDiscountActive(now: afterCutoff, calendar: calendar))

        XCTAssertEqual(
            MigrationOfferPolicy.farewellBody(now: beforeCutoff, calendar: calendar),
            "Arras has moved to the Mac App Store, and it's free there.\nThis version won't get any more updates. Your widgets come with you in one click.\nThank you for using Arras early: 20% off Arras Pro, until December 25 only."
        )
        XCTAssertEqual(MigrationOfferPolicy.farewellPrimaryButtonTitle(now: beforeCutoff, calendar: calendar), "Move & get 20% off")
        XCTAssertEqual(MigrationOfferPolicy.migrationDestinationURL(now: beforeCutoff, calendar: calendar), Constants.appStoreMoveCPPURL)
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
        XCTAssertFalse(expiredBody.localizedCaseInsensitiveContains("December 25"))
        XCTAssertFalse(expiredBody.localizedCaseInsensitiveContains("discount"))
        XCTAssertFalse(expiredButton.localizedCaseInsensitiveContains("20%"))
        XCTAssertEqual(MigrationOfferPolicy.migrationDestinationURL(now: afterCutoff, calendar: calendar), Constants.appStoreBaseURL)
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
            "All 17 items are now in Arras from the App Store. Remove the old version? A backup of your old library is saved in Documents."
        )
        XCTAssertEqual(
            MigrationOfferPolicy.directRemovalPrompt(totalItems: 1),
            "All 1 item is now in Arras from the App Store. Remove the old version? A backup of your old library is saved in Documents."
        )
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

    // MARK: - Partial Failure Guard & Full Import

    func testPartialFailureReportsExactItemsAndLeavesDestinationUntouched() throws {
        var validWidget = PhotoItem(filename: "ok.png")
        validWidget.customName = "Desk Portrait"
        var brokenWidget = PhotoItem(filename: "missing-sunset.png")
        brokenWidget.customName = "Kyoto Sunset"

        let source = try writeLibrary("partial-source", items: [validWidget, brokenWidget])
        try png.write(to: source.appendingPathComponent("ok.png"))

        let destination = try writeLibrary("partial-destination", items: [])
        let originalManifest = try Data(contentsOf: destination.appendingPathComponent("photos.json"))

        var broadcastCalled = false
        let result = EditionMigrationImporter.importLibrary(
            from: source,
            to: destination,
            stagingParent: root,
            broadcastCompletion: { _ in broadcastCalled = true }
        )

        guard case .failed(let headline, let failures) = result else {
            return XCTFail("Expected partial failure, got \(result)")
        }
        XCTAssertEqual(headline, "Some items didn't move. Nothing was removed.")
        XCTAssertEqual(failures.map(\.itemName), ["Kyoto Sunset"])
        XCTAssertTrue(failures[0].reason.contains("missing-sunset.png"))
        XCTAssertFalse(broadcastCalled)
        XCTAssertEqual(try Data(contentsOf: destination.appendingPathComponent("photos.json")), originalManifest)
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.appendingPathComponent("ok.png").path))

        // Multiple missing + corrupt files all reported together.
        var missingItem = PhotoItem(filename: "missing.png")
        missingItem.customName = "Missing Postcard"
        var corruptItem = PhotoItem(filename: "corrupt.png")
        corruptItem.customName = "Damaged Polaroid"
        let multiSource = try writeLibrary("multi-fail-source", items: [missingItem, corruptItem])
        try Data("not-an-image".utf8).write(to: multiSource.appendingPathComponent("corrupt.png"))
        let multiDest = try writeLibrary("multi-fail-dest", items: [])

        guard case .failed(let multiHeadline, let multiFailures) = EditionMigrationImporter.importLibrary(
            from: multiSource,
            to: multiDest,
            stagingParent: root
        ) else {
            return XCTFail("Expected failure for missing and corrupt items")
        }
        XCTAssertEqual(multiHeadline, "Some items didn't move. Nothing was removed.")
        XCTAssertEqual(multiFailures.map(\.itemName), ["Missing Postcard", "Damaged Polaroid"])
        XCTAssertTrue(SandboxLibraryImport.destinationIsEmpty(multiDest))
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
            broadcastCompletion: { broadcastedTotal = $0 }
        )

        guard case .succeeded(let summary) = result else {
            return XCTFail("Expected validated import to succeed, got \(result)")
        }
        XCTAssertEqual(summary.widgetCount, 1)
        XCTAssertEqual(summary.collageCount, 1)
        XCTAssertEqual(summary.slideshowCount, 1)
        XCTAssertEqual(summary.totalItems, 3)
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

        guard case .ready(let archive, let summary) = EditionMigrationImporter.packageLibraryForMerge(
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
}
