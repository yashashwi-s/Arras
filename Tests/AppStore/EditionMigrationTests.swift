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

    // MARK: - Helpers

    private func makeDate(year: Int, month: Int, day: Int, hour: Int, minute: Int, second: Int = 0) -> Date {
        calendar.date(
            from: DateComponents(
                year: year,
                month: month,
                day: day,
                hour: hour,
                minute: minute,
                second: second
            )
        )!
    }

    private func writeLibrary(_ name: String, items: [PhotoItem]) throws -> URL {
        let directory = root.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(items)
        try data.write(to: directory.appendingPathComponent("photos.json"), options: .atomic)
        return directory
    }

    // MARK: - Discount Cutoff & Farewell Copy

    func testDiscountCutoffAndFarewellCopyBeforeAndAfterDecember25() {
        let beforeCutoff = makeDate(year: 2026, month: 12, day: 25, hour: 23, minute: 59, second: 59)
        let afterCutoff = makeDate(year: 2026, month: 12, day: 26, hour: 0, minute: 0, second: 0)

        XCTAssertTrue(MigrationOfferPolicy.isDiscountActive(now: beforeCutoff, calendar: calendar))
        XCTAssertFalse(MigrationOfferPolicy.isDiscountActive(now: afterCutoff, calendar: calendar))

        // Active offer copy on December 25, 2026 23:59
        XCTAssertEqual(
            MigrationOfferPolicy.farewellBody(now: beforeCutoff, calendar: calendar),
            "Arras has moved to the Mac App Store, and it's free there.\nThis version won't get any more updates. Your widgets come with you in one click.\nThank you for using Arras early: 20% off Arras Pro, until December 25 only."
        )
        XCTAssertEqual(
            MigrationOfferPolicy.farewellPrimaryButtonTitle(now: beforeCutoff, calendar: calendar),
            "Move & get 20% off"
        )
        XCTAssertEqual(
            MigrationOfferPolicy.migrationDestinationURL(now: beforeCutoff, calendar: calendar),
            Constants.appStoreMoveCPPURL
        )

        // Post-cutoff copy on December 26, 2026 00:00 — zero mention of any discount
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
        XCTAssertEqual(
            MigrationOfferPolicy.migrationDestinationURL(now: afterCutoff, calendar: calendar),
            Constants.appStoreBaseURL
        )

        // Permanent menu item never mentions an offer
        XCTAssertEqual(MigrationOfferPolicy.moveMenuItemTitle, "Move to App Store…")
        XCTAssertFalse(MigrationOfferPolicy.moveMenuItemTitle.localizedCaseInsensitiveContains("20%"))
    }

    // MARK: - Prompt Formatting

    func testMigrationSummaryPromptFormatting() {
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
    }

    func testDirectRemovalPromptFormatting() {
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

    func testInspectLibraryCountsItemsAndDetectsReconnectableSources() throws {
        var items: [PhotoItem] = []

        // 14 standalone widgets
        for i in 1...14 {
            var widget = PhotoItem(filename: "widget-\(i).png")
            widget.customName = "Widget \(i)"
            items.append(widget)
        }

        // 2 desktop collages
        for i in 1...2 {
            var collage = PhotoItem(filename: "")
            collage.customName = "Collage \(i)"
            collage.desktopCollage = DesktopCollageSettings()
            items.append(collage)
        }

        // 1 slideshow backed by a live Finder folder
        var folderSlideshow = PhotoItem(filename: "slide-1.png")
        folderSlideshow.customName = "Summer Trip"
        folderSlideshow.spaceImageFilenames = ["slide-1.png", "slide-2.png"]
        folderSlideshow.liveFolderSource = LiveFolderSource(
            bookmarkData: Data([0x01, 0x02]),
            sourcePath: "/Users/example/Pictures/Summer Trip",
            displayName: "Summer Trip"
        )
        items.append(folderSlideshow)

        // 1 slideshow backed by a Photos album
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

        XCTAssertEqual(summary.linkedFolders.count, 1)
        XCTAssertEqual(summary.linkedFolders[0].id, folderSlideshow.id)
        XCTAssertEqual(summary.linkedFolders[0].name, "Summer Trip")
        XCTAssertEqual(summary.linkedFolders[0].kind, .folder)
        XCTAssertEqual(summary.linkedFolders[0].detail, "/Users/example/Pictures/Summer Trip")

        XCTAssertEqual(summary.photosAlbums.count, 1)
        XCTAssertEqual(summary.photosAlbums[0].id, photosSlideshow.id)
        XCTAssertEqual(summary.photosAlbums[0].name, "Family Favorites")
        XCTAssertEqual(summary.photosAlbums[0].kind, .photosAlbum)
        XCTAssertEqual(summary.photosAlbums[0].detail, "Album · Favorites")
        XCTAssertTrue(summary.needsReconnection)
    }

    // MARK: - Partial Failure Guard & Full Import

    func testPartialFailureReportsExactItemNameAndLeavesDestinationUntouched() throws {
        var validWidget = PhotoItem(filename: "ok.png")
        validWidget.customName = "Desk Portrait"

        var brokenWidget = PhotoItem(filename: "missing-sunset.png")
        brokenWidget.customName = "Kyoto Sunset"

        let source = try writeLibrary("partial-source", items: [validWidget, brokenWidget])
        try png.write(to: source.appendingPathComponent("ok.png"))
        // Deliberately omit missing-sunset.png

        let destination = try writeLibrary("partial-destination", items: [])
        let originalDestinationManifest = try Data(contentsOf: destination.appendingPathComponent("photos.json"))

        var broadcastCalled = false
        let result = EditionMigrationImporter.importLibrary(
            from: source,
            to: destination,
            stagingParent: root,
            broadcastCompletion: { _ in broadcastCalled = true }
        )

        guard case .failed(let headline, let failures) = result else {
            XCTFail("Expected partial failure when media file is missing, got \(result)")
            return
        }

        XCTAssertEqual(headline, "Some items didn't move. Nothing was removed.")
        XCTAssertEqual(failures.count, 1)
        XCTAssertEqual(failures[0].itemName, "Kyoto Sunset")
        XCTAssertTrue(failures[0].reason.contains("missing-sunset.png"))
        XCTAssertFalse(broadcastCalled, "Completion must not broadcast when any item fails")

        // Destination must remain completely untouched
        XCTAssertEqual(
            try Data(contentsOf: destination.appendingPathComponent("photos.json")),
            originalDestinationManifest
        )
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.appendingPathComponent("ok.png").path))
    }

    func testPartialFailureCollectsMultipleMissingAndCorruptItems() throws {
        var missingItem = PhotoItem(filename: "missing.png")
        missingItem.customName = "Missing Postcard"

        var corruptItem = PhotoItem(filename: "corrupt.png")
        corruptItem.customName = "Damaged Polaroid"

        let source = try writeLibrary("multi-fail-source", items: [missingItem, corruptItem])
        try Data("not-an-image".utf8).write(to: source.appendingPathComponent("corrupt.png"))

        let destination = try writeLibrary("multi-fail-destination", items: [])

        let result = EditionMigrationImporter.importLibrary(
            from: source,
            to: destination,
            stagingParent: root
        )

        guard case .failed(let headline, let failures) = result else {
            XCTFail("Expected failure for missing and corrupt items, got \(result)")
            return
        }

        XCTAssertEqual(headline, "Some items didn't move. Nothing was removed.")
        XCTAssertEqual(failures.map(\.itemName), ["Missing Postcard", "Damaged Polaroid"])
        XCTAssertTrue(SandboxLibraryImport.destinationIsEmpty(destination))
    }

    func testInspectLibraryReturnsNilForMissingOrCorruptManifest() throws {
        let emptyDir = root.appendingPathComponent("no-manifest", isDirectory: true)
        try FileManager.default.createDirectory(at: emptyDir, withIntermediateDirectories: true)
        XCTAssertNil(EditionMigrationCoordinator.inspectLibrary(at: emptyDir))

        let corruptDir = root.appendingPathComponent("corrupt-manifest", isDirectory: true)
        try FileManager.default.createDirectory(at: corruptDir, withIntermediateDirectories: true)
        try Data("{not json".utf8).write(to: corruptDir.appendingPathComponent("photos.json"))
        XCTAssertNil(EditionMigrationCoordinator.inspectLibrary(at: corruptDir))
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
            XCTFail("Expected validated import to succeed, got \(result)")
            return
        }

        XCTAssertEqual(summary.widgetCount, 1)
        XCTAssertEqual(summary.collageCount, 1)
        XCTAssertEqual(summary.slideshowCount, 1)
        XCTAssertEqual(summary.totalItems, 3)
        XCTAssertEqual(summary.linkedFolders.map(\.name), ["Studio Folder"])
        XCTAssertEqual(broadcastedTotal, 3)
        XCTAssertEqual(Set(manager.photos.map(\.id)), Set([widget.id, collage.id, liveFolder.id]))
        XCTAssertEqual(
            manager.photos.first(where: { $0.id == liveFolder.id })?.liveFolderSource?.status,
            .needsRelink
        )
    }

    // MARK: - Handoff Payload & URL Helpers

    func testNotificationPayloadAndMigrationURLParsing() {
        let payload = EditionMigrationCoordinator.encodeCompletedPayload(totalItems: 17)
        let note = Notification(
            name: EditionMigrationCoordinator.migrationCompletedNotification,
            object: payload,
            userInfo: nil
        )
        XCTAssertEqual(EditionMigrationCoordinator.parseCompletedTotalItems(from: note), 17)

        XCTAssertTrue(EditionMigrationCoordinator.isMigrationURL(URL(string: "arras-store://migrate")!))
        XCTAssertFalse(EditionMigrationCoordinator.isMigrationURL(URL(string: "https://tryarras.tech/")!))
        XCTAssertFalse(EditionMigrationCoordinator.isMigrationURL(URL(string: "arras-store://settings")!))

        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        let dec25 = utc.date(from: DateComponents(year: 2026, month: 12, day: 25, hour: 12))!
        let dec26 = utc.date(from: DateComponents(year: 2026, month: 12, day: 26, hour: 0))!
        XCTAssertEqual(MigrationOfferPolicy.activeOfferCode(now: dec25, calendar: utc), MigrationOfferPolicy.earlyUserOfferCode)
        XCTAssertTrue(MigrationOfferPolicy.offerRedeemURL(now: dec25, calendar: utc).absoluteString.contains(MigrationOfferPolicy.earlyUserOfferCode))
        XCTAssertNil(MigrationOfferPolicy.activeOfferCode(now: dec26, calendar: utc))
        XCTAssertFalse(MigrationOfferPolicy.offerRedeemURL(now: dec26, calendar: utc).absoluteString.contains(MigrationOfferPolicy.earlyUserOfferCode))
    }
}
