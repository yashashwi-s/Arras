import CloudKit
import XCTest
@testable import Arras

// MARK: - Fakes

private final class FakeTransport: SyncTransport {
    var records: [UUID: SyncedPrint] = [:]
    var images: [UUID: Data] = [:]
    var imageUploads = 0
    var failNextFetch = false
    var remote = SyncRemote(account: "account-a")
    /// Records whose photo is missing on the server.
    var brokenImages: Set<UUID> = []
    let scratch: URL

    init(scratch: URL) { self.scratch = scratch }

    func fetchAll() async throws -> [SyncedPrint] {
        if failNextFetch { failNextFetch = false; throw URLError(.notConnectedToInternet) }
        return Array(records.values)
    }

    func openRemote() async throws -> SyncRemote { remote }

    func fetchImage(for id: UUID) async throws -> URL {
        if brokenImages.contains(id) { throw CKError(.assetFileNotFound) }
        let url = scratch.appendingPathComponent(UUID().uuidString)
        try XCTUnwrap(images[id]).write(to: url)
        return url
    }

    func save(_ print: SyncedPrint, imageAt url: URL?) async throws {
        records[print.id] = print
        if let url { images[print.id] = try Data(contentsOf: url); imageUploads += 1 }
    }

    func delete(_ ids: [UUID]) async throws {
        for id in ids { records[id] = nil; images[id] = nil }
    }
}

@MainActor
private final class FakeLibrary: SyncLibrary {
    var prints: [UUID: SyncedPrint] = [:]
    var images: [UUID: Data] = [:]
    let scratch: URL

    init(scratch: URL) { self.scratch = scratch }

    func add(_ name: String, at date: Date) -> SyncedPrint {
        let print = SyncedPrint(name: name, addedAt: date, modifiedAt: date, origin: "Mac")
        prints[print.id] = print
        images[print.id] = Data(name.utf8)
        return print
    }

    func syncSnapshot() -> [SyncedPrint] { Array(prints.values) }

    func syncImageURL(for id: UUID) -> URL? {
        guard let data = images[id] else { return nil }
        let url = scratch.appendingPathComponent(UUID().uuidString)
        try? data.write(to: url)
        return url
    }

    /// Simulates a full disk for these prints.
    var refuse: Set<UUID> = []

    func applySynced(_ print: SyncedPrint, imageURL: URL?) -> Bool {
        if refuse.contains(print.id) { return false }
        prints[print.id] = print
        if let imageURL { images[print.id] = try? Data(contentsOf: imageURL) }
        return true
    }

    func removeSynced(_ id: UUID) { prints[id] = nil; images[id] = nil }
}

// MARK: - Plan

final class SyncPlanTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private func print(_ id: UUID = UUID(), modified offset: TimeInterval = 0) -> SyncedPrint {
        SyncedPrint(id: id, name: "P", addedAt: t0, modifiedAt: t0.addingTimeInterval(offset), origin: "iPhone")
    }

    func testNewItemsMoveBothWays() {
        let mine = print(), theirs = print()
        let plan = SyncPlan.make(local: [mine], remote: [theirs], previouslySynced: [])
        XCTAssertEqual(plan.upload, [mine.id])
        XCTAssertEqual(plan.download, [theirs])
        XCTAssertTrue(plan.deleteLocal.isEmpty && plan.deleteRemote.isEmpty)
    }

    func testLaterEditWins() {
        let id = UUID()
        XCTAssertEqual(SyncPlan.make(local: [print(id, modified: 10)], remote: [print(id)], previouslySynced: [id]).upload, [id])
        let newer = print(id, modified: 20)
        XCTAssertEqual(SyncPlan.make(local: [print(id, modified: 10)], remote: [newer], previouslySynced: [id]).download, [newer])
        XCTAssertTrue(SyncPlan.make(local: [print(id)], remote: [print(id)], previouslySynced: [id]).isEmpty)
    }

    func testDeletionsPropagateOnlyForPreviouslySyncedItems() {
        let deletedElsewhere = print(), deletedHere = print()
        let plan = SyncPlan.make(local: [deletedElsewhere], remote: [deletedHere],
                                 previouslySynced: [deletedElsewhere.id, deletedHere.id])
        XCTAssertEqual(plan.deleteLocal, [deletedElsewhere.id])
        XCTAssertEqual(plan.deleteRemote, [deletedHere.id])
        XCTAssertTrue(plan.upload.isEmpty && plan.download.isEmpty)

        let ids = SyncPlan.syncedIDs(after: plan, local: [deletedElsewhere], remote: [deletedHere])
        XCTAssertTrue(ids.isEmpty)
    }

    func testMinimalRecordDecodes() throws {
        let id = UUID()
        let decoded = try JSONDecoder().decode(SyncedPrint.self, from: Data(#"{"id":"\#(id)"}"#.utf8))
        XCTAssertEqual(decoded.id, id)
        XCTAssertEqual(decoded.look, "Plain")
        XCTAssertEqual(decoded.modifiedAt, decoded.addedAt)
    }
}

// MARK: - Engine

@MainActor
final class SyncEngineTests: XCTestCase {
    private var scratch: URL!
    private var suite: String!

    override func setUp() async throws {
        scratch = FileManager.default.temporaryDirectory.appendingPathComponent("ArrasSync-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        suite = "com.yashashwi.arras.syncTests.\(UUID().uuidString)"
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: scratch)
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
    }

    private func engine(_ transport: SyncTransport, device: String) -> SyncEngine {
        SyncEngine(transport: transport, defaults: UserDefaults(suiteName: suite)!, stateKey: "synced.\(device)")
    }

    func testTwoDevicesConvergeAndDeletionsFollow() async throws {
        let cloud = FakeTransport(scratch: scratch)
        let mac = FakeLibrary(scratch: scratch), phone = FakeLibrary(scratch: scratch)
        let macEngine = engine(cloud, device: "mac"), phoneEngine = engine(cloud, device: "phone")
        let now = Date()

        let fromMac = mac.add("Mac photo", at: now)
        let fromPhone = phone.add("Phone photo", at: now)
        await macEngine.sync(mac)
        await phoneEngine.sync(phone)
        await macEngine.sync(mac)

        XCTAssertEqual(Set(mac.prints.keys), [fromMac.id, fromPhone.id])
        XCTAssertEqual(Set(phone.prints.keys), [fromMac.id, fromPhone.id])
        XCTAssertEqual(phone.images[fromMac.id], Data("Mac photo".utf8), "The photo itself arrives, not just its details")
        XCTAssertEqual(cloud.imageUploads, 2)

        // A details-only edit on the phone reaches the Mac without re-uploading the photo.
        var edited = try XCTUnwrap(phone.prints[fromMac.id])
        edited.note = "Goa, 2019"
        edited.modifiedAt = now.addingTimeInterval(5)
        phone.prints[edited.id] = edited
        await phoneEngine.sync(phone)
        await macEngine.sync(mac)
        XCTAssertEqual(mac.prints[fromMac.id]?.note, "Goa, 2019")
        XCTAssertEqual(cloud.imageUploads, 2)

        // Removing on the Mac removes it from the cloud, then from the phone.
        mac.removeSynced(fromPhone.id)
        await macEngine.sync(mac)
        await phoneEngine.sync(phone)
        XCTAssertNil(cloud.records[fromPhone.id])
        XCTAssertNil(phone.prints[fromPhone.id])
        XCTAssertEqual(Set(phone.prints.keys), [fromMac.id])
        if case .idle(let date) = phoneEngine.status { XCTAssertNotNil(date) } else { XCTFail("Expected idle") }
    }

    func testFailedFetchChangesNothingAndReports() async {
        let cloud = FakeTransport(scratch: scratch)
        let phone = FakeLibrary(scratch: scratch)
        let engine = engine(cloud, device: "phone")
        _ = phone.add("Kept", at: Date())
        cloud.failNextFetch = true
        await engine.sync(phone)
        XCTAssertEqual(phone.prints.count, 1)
        XCTAssertTrue(cloud.records.isEmpty)
        if case .failed = engine.status {} else { XCTFail("Expected failure status") }
        XCTAssertTrue(engine.previouslySynced.isEmpty, "A failed pass must not record anything as shared")
    }

    func testResetNeverDeletesOnNextPass() async {
        let cloud = FakeTransport(scratch: scratch)
        let phone = FakeLibrary(scratch: scratch)
        let engine = engine(cloud, device: "phone")
        let kept = phone.add("Kept", at: Date())
        await engine.sync(phone)
        engine.reset()
        cloud.records = [:] // the cloud was cleared while sync was off
        await engine.sync(phone)
        XCTAssertNotNil(phone.prints[kept.id], "Without shared history, a missing record is uploaded, not deleted")
        XCTAssertNotNil(cloud.records[kept.id])
    }

    func testDeletedICloudDataMergesInsteadOfEmptyingTheLibrary() async {
        let cloud = FakeTransport(scratch: scratch)
        let phone = FakeLibrary(scratch: scratch)
        let engine = engine(cloud, device: "phone")
        let kept = phone.add("Kept", at: Date())
        await engine.sync(phone)
        // Arras data deleted in iCloud settings: the zone is gone and gets created again.
        cloud.records = [:]
        cloud.images = [:]
        cloud.remote.isNew = true
        await engine.sync(phone)
        XCTAssertNotNil(phone.prints[kept.id])
        XCTAssertNotNil(cloud.images[kept.id], "The photo is uploaded again")
    }

    func testDeletingTheLastPrintStillReachesOtherDevices() async {
        let cloud = FakeTransport(scratch: scratch)
        let mac = FakeLibrary(scratch: scratch), phone = FakeLibrary(scratch: scratch)
        let macEngine = engine(cloud, device: "mac"), phoneEngine = engine(cloud, device: "phone")
        let only = phone.add("Only", at: Date())
        await phoneEngine.sync(phone)
        await macEngine.sync(mac)
        XCTAssertNotNil(mac.prints[only.id])
        phone.removeSynced(only.id)
        await phoneEngine.sync(phone)
        await macEngine.sync(mac)
        XCTAssertTrue(cloud.records.isEmpty)
        XCTAssertTrue(mac.prints.isEmpty, "An empty but intact store is still trusted")
    }

    func testAnotherICloudAccountMergesInsteadOfDeleting() async {
        let cloud = FakeTransport(scratch: scratch)
        let phone = FakeLibrary(scratch: scratch)
        let engine = engine(cloud, device: "phone")
        let mine = phone.add("Mine", at: Date())
        await engine.sync(phone)
        // Signed in to another Apple Account whose database holds a different print.
        let other = SyncedPrint(name: "Theirs", origin: "iPhone")
        cloud.records = [other.id: other]
        cloud.images = [other.id: Data("Theirs".utf8)]
        cloud.remote = SyncRemote(account: "account-b")
        await engine.sync(phone)
        XCTAssertNotNil(phone.prints[mine.id], "Prints from the previous account are kept")
        XCTAssertNotNil(phone.prints[other.id])
        XCTAssertNotNil(cloud.records[mine.id])
    }

    func testMissingPhotoSkipsOnlyThatPrint() async {
        let cloud = FakeTransport(scratch: scratch)
        let phone = FakeLibrary(scratch: scratch)
        let engine = engine(cloud, device: "phone")
        let good = SyncedPrint(name: "Good", origin: "Mac"), broken = SyncedPrint(name: "Broken", origin: "Mac")
        cloud.records = [good.id: good, broken.id: broken]
        cloud.images = [good.id: Data("Good".utf8)]
        cloud.brokenImages = [broken.id]
        await engine.sync(phone)
        XCTAssertNotNil(phone.prints[good.id])
        XCTAssertNil(phone.prints[broken.id])
        if case .idle = engine.status {} else { XCTFail("One broken record must not fail the pass") }
        XCTAssertFalse(engine.previouslySynced.contains(broken.id), "It is tried again, never read as deleted")
        XCTAssertNotNil(cloud.records[broken.id])

        cloud.brokenImages = []
        cloud.images[broken.id] = Data("Broken".utf8)
        await engine.sync(phone)
        XCTAssertNotNil(phone.prints[broken.id])
    }

    func testPrintThatCouldNotBeStoredIsNeverDeletedEverywhere() async {
        let cloud = FakeTransport(scratch: scratch)
        let phone = FakeLibrary(scratch: scratch)
        let engine = engine(cloud, device: "phone")
        let incoming = SyncedPrint(name: "From Mac", origin: "Mac")
        cloud.records = [incoming.id: incoming]
        cloud.images = [incoming.id: Data("From Mac".utf8)]
        phone.refuse = [incoming.id]
        await engine.sync(phone)
        XCTAssertFalse(engine.previouslySynced.contains(incoming.id))
        await engine.sync(phone)
        XCTAssertNotNil(cloud.records[incoming.id], "A failed local save must not read as a deletion here")
        phone.refuse = []
        await engine.sync(phone)
        XCTAssertNotNil(phone.prints[incoming.id])
    }

    func testNewPrintWithoutItsPhotoIsNotUploaded() async {
        let cloud = FakeTransport(scratch: scratch)
        let phone = FakeLibrary(scratch: scratch)
        let engine = engine(cloud, device: "phone")
        let orphan = phone.add("Orphan", at: Date())
        phone.images[orphan.id] = nil
        await engine.sync(phone)
        XCTAssertTrue(cloud.records.isEmpty, "Other devices could not show it")
        XCTAssertNotNil(phone.prints[orphan.id])
        XCTAssertFalse(engine.previouslySynced.contains(orphan.id))
    }
}

// MARK: - Mac Inbox

@MainActor
final class MacSyncInboxTests: XCTestCase {
    func testSendDownloadAndAddToDesktop() async throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ArrasTests-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let suite = "com.yashashwi.arras.inboxTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let manager = PhotoManager(storageDirectory: root.appendingPathComponent("library"))
        defer {
            manager.windows.values.forEach { $0.hidePhoto() }
            manager.windows.removeAll()
            try? FileManager.default.removeItem(at: root)
            defaults.removePersistentDomain(forName: suite)
        }
        let cloud = FakeTransport(scratch: root)
        let inbox = MacSyncInbox(manager: manager, defaults: defaults, transport: cloud)
        XCTAssertTrue(inbox.isBuiltIn)

        // A widget sent from the Mac becomes an upload with its photo.
        let image = NSImage(size: NSSize(width: 80, height: 60), flipped: false) { rect in
            NSColor.systemTeal.setFill(); rect.fill(); return true
        }
        manager.addPhoto(image)
        let widget = try XCTUnwrap(manager.photos.first)
        XCTAssertTrue(inbox.send(widget))
        inbox.enabled = true
        await inbox.syncNow(allowed: true)
        // Without the iCloud build flag the account check reports unavailable, so drive the engine directly.
        let engine = SyncEngine(transport: cloud, defaults: defaults)
        await engine.sync(inbox)
        XCTAssertEqual(cloud.records.count, 1)
        XCTAssertEqual(cloud.records.values.first?.origin, "Mac")
        XCTAssertNotNil(cloud.images.values.first)

        // A photo added on the phone arrives in the inbox, survives a relaunch and can be added to the desktop.
        let phonePrint = SyncedPrint(name: "Beach", note: "Low tide", location: "Goa", origin: "iPhone")
        let pngURL = root.appendingPathComponent("beach.png")
        let rep = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(image.tiffRepresentation)))
        try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: pngURL)
        try await cloud.save(phonePrint, imageAt: pngURL)
        await engine.sync(inbox)
        XCTAssertEqual(inbox.prints.map(\.name).sorted(), ["Beach", manager.label(for: widget)].sorted())
        XCTAssertEqual(MacSyncInbox(manager: manager, defaults: defaults, transport: cloud).prints.count, 2)

        await inbox.addToDesktop(phonePrint.id, backNotesAllowed: true)
        let added = try XCTUnwrap(manager.photos.first { $0.id != widget.id })
        XCTAssertEqual(manager.label(for: added), "Beach")
        XCTAssertEqual(added.backNote?.text, "Low tide")
        XCTAssertEqual(added.backNote?.locationLabel, "Goa")
    }
}
