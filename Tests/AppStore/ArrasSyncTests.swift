import CloudKit
import XCTest
@testable import Arras

// MARK: - Fakes

private final class FakeTransport: SyncTransport {
    var records: [UUID: SyncedPrint] = [:]
    var images: [UUID: Data] = [:]
    var imageUploads = 0
    var failNextFetch = false
    var remote = SyncRemote(account: "account-a", generation: "zone-1")
    /// Saves left before the server refuses, like full iCloud storage.
    var savesLeft = Int.max
    /// Runs in the middle of every save, like an edit made while the network is busy.
    var duringSave: (() async -> Void)?
    var duringDownload: (() async -> Void)?

    /// Arras data deleted in iCloud settings: the next device to look creates an empty zone.
    func wipe(generation: String) {
        records = [:]
        images = [:]
        remote.generation = generation
    }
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
        await duringDownload?()
        if brokenImages.contains(id) { throw CKError(.assetFileNotFound) }
        let url = scratch.appendingPathComponent(UUID().uuidString)
        try XCTUnwrap(images[id]).write(to: url)
        return url
    }

    func save(_ print: SyncedPrint, imageAt url: URL?) async throws {
        await duringSave?()
        guard savesLeft > 0 else { throw CKError(.quotaExceeded) }
        savesLeft -= 1
        if url == nil {
            guard let theirs = records[print.id], theirs.modifiedAt <= print.modifiedAt else { throw SyncConflict() }
        }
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

    var refuseRemovals = false
    func removeSynced(_ id: UUID) -> Bool {
        if refuseRemovals { return false }
        prints[id] = nil
        images[id] = nil
        return true
    }

    var health = SyncLibraryHealth.ready
    func syncHealth() -> SyncLibraryHealth { health }
    func syncDidRecover() { health = .ready }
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
        cloud.wipe(generation: "zone-2")
        await engine.sync(phone)
        XCTAssertNotNil(phone.prints[kept.id])
        XCTAssertNotNil(cloud.images[kept.id], "The photo is uploaded again")
    }

    /// The 2.6 audit: re-uploading stopped part-way and the next pass emptied both libraries.
    func testInterruptedReuploadNeverDeletesOnAnyDevice() async {
        let cloud = FakeTransport(scratch: scratch)
        let mac = FakeLibrary(scratch: scratch), phone = FakeLibrary(scratch: scratch)
        let macEngine = engine(cloud, device: "mac"), phoneEngine = engine(cloud, device: "phone")
        for n in 0..<10 { _ = phone.add("Photo \(n)", at: Date()) }
        await phoneEngine.sync(phone)
        await macEngine.sync(mac)
        XCTAssertEqual(mac.prints.count, 10)

        cloud.wipe(generation: "zone-2")
        cloud.savesLeft = 3
        await phoneEngine.sync(phone)
        XCTAssertEqual(phoneEngine.status, .failed("Your iCloud storage is full. Your photos are still on this device."))
        await macEngine.sync(mac)
        await phoneEngine.sync(phone)
        await macEngine.sync(mac)
        XCTAssertEqual(phone.prints.count, 10)
        XCTAssertEqual(mac.prints.count, 10)
        XCTAssertEqual(phone.images.count, 10)

        cloud.savesLeft = .max
        await phoneEngine.sync(phone)
        await macEngine.sync(mac)
        XCTAssertEqual(cloud.images.count, 10, "Everything is back once there is room")
        // Deletions work again afterwards.
        let gone = phone.prints.keys.first!
        _ = phone.removeSynced(gone)
        await phoneEngine.sync(phone)
        await macEngine.sync(mac)
        XCTAssertNil(mac.prints[gone])
        XCTAssertEqual(mac.prints.count, 9)
    }

    func testFullICloudStorageKeepsNewPhotos() async {
        let cloud = FakeTransport(scratch: scratch)
        let phone = FakeLibrary(scratch: scratch)
        let engine = engine(cloud, device: "phone")
        for n in 0..<5 { _ = phone.add("Photo \(n)", at: Date()) }
        cloud.savesLeft = 0
        for _ in 0..<3 { await engine.sync(phone) }
        XCTAssertEqual(phone.prints.count, 5)
        XCTAssertTrue(engine.previouslySynced.isEmpty)

        let fromMac = SyncedPrint(name: "From Mac", origin: "Mac")
        cloud.records[fromMac.id] = fromMac
        cloud.images[fromMac.id] = Data("From Mac".utf8)
        await engine.sync(phone)
        XCTAssertNotNil(phone.prints[fromMac.id], "Photos from other devices still arrive")
    }

    func testPerRecordFailuresAreNeverReadAsSuccess() {
        let full: [Int: Result<String, Error>] = [1: .success("saved"), 2: .failure(CKError(.quotaExceeded))]
        XCTAssertThrowsError(try CloudKitSyncTransport.requireSuccess(full, for: [1, 2])) {
            XCTAssertEqual(($0 as? CKError)?.code, .quotaExceeded)
        }
        XCTAssertNoThrow(try CloudKitSyncTransport.requireSuccess(full, for: [1]))
        XCTAssertThrowsError(try CloudKitSyncTransport.requireSuccess(full, for: [3]), "No answer is not success")
    }

    func testLostLocalListMergesAndAnUnreadableOneStopsSync() async {
        let cloud = FakeTransport(scratch: scratch)
        let phone = FakeLibrary(scratch: scratch)
        let engine = engine(cloud, device: "phone")
        for n in 0..<3 { _ = phone.add("Photo \(n)", at: Date()) }
        await engine.sync(phone)

        phone.prints = [:]
        phone.health = .unreadable
        await engine.sync(phone)
        XCTAssertEqual(cloud.records.count, 3, "Nothing is deleted while the list can’t be read")
        if case .failed = engine.status {} else { XCTFail("The person is told") }

        phone.health = .rebuilt
        await engine.sync(phone)
        XCTAssertEqual(cloud.records.count, 3)
        XCTAssertEqual(phone.prints.count, 3, "Photos come back from iCloud")
        XCTAssertEqual(phone.health, .ready)
    }

    func testTurningSyncOffStopsARunningPass() async {
        let cloud = FakeTransport(scratch: scratch)
        let phone = FakeLibrary(scratch: scratch)
        let engine = engine(cloud, device: "phone")
        for n in 0..<4 { _ = phone.add("Photo \(n)", at: Date()) }
        cloud.duringSave = { @MainActor in engine.reset() }
        await engine.sync(phone)
        XCTAssertEqual(cloud.records.count, 1, "The save already on its way finishes, and nothing follows")
        XCTAssertEqual(engine.status, .off)
        XCTAssertTrue(engine.previouslySynced.isEmpty, "A stopped pass records nothing")
    }

    func testEditMadeDuringAPassIsKept() async throws {
        let cloud = FakeTransport(scratch: scratch)
        let phone = FakeLibrary(scratch: scratch)
        let engine = engine(cloud, device: "phone")
        let now = Date()
        let shared = phone.add("Shared", at: now)
        await engine.sync(phone)
        var theirs = shared
        theirs.note = "From the Mac"
        theirs.modifiedAt = now.addingTimeInterval(5)
        cloud.records[shared.id] = theirs
        // Another photo's download gives the edit below a moment to happen.
        let other = SyncedPrint(name: "Other", addedAt: now.addingTimeInterval(-60), origin: "Mac")
        cloud.records[other.id] = other
        cloud.images[other.id] = Data("Other".utf8)
        cloud.duringDownload = { @MainActor in
            var mine = shared
            mine.note = "Typed just now"
            mine.modifiedAt = now.addingTimeInterval(10)
            phone.prints[shared.id] = mine
        }
        await engine.sync(phone)
        XCTAssertEqual(phone.prints[shared.id]?.note, "Typed just now")
        cloud.duringDownload = nil
        await engine.sync(phone)
        XCTAssertEqual(cloud.records[shared.id]?.note, "Typed just now")
    }

    func testMissingPhotoFileIsDownloadedAgain() async {
        let cloud = FakeTransport(scratch: scratch)
        let phone = FakeLibrary(scratch: scratch)
        let engine = engine(cloud, device: "phone")
        let print = phone.add("Photo", at: Date())
        await engine.sync(phone)
        phone.images[print.id] = nil
        await engine.sync(phone)
        XCTAssertEqual(phone.images[print.id], Data("Photo".utf8))
    }

    func testDeletionThatCouldNotBeSavedIsTriedAgain() async {
        let cloud = FakeTransport(scratch: scratch)
        let phone = FakeLibrary(scratch: scratch)
        let engine = engine(cloud, device: "phone")
        let print = phone.add("Photo", at: Date())
        await engine.sync(phone)
        cloud.records = [:]
        phone.refuseRemovals = true
        await engine.sync(phone)
        XCTAssertTrue(cloud.records.isEmpty, "A photo deleted elsewhere is not uploaded again")
        phone.refuseRemovals = false
        await engine.sync(phone)
        XCTAssertNil(phone.prints[print.id])
        XCTAssertTrue(cloud.records.isEmpty)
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

    func testAnotherICloudAccountAsksBeforeMerging() async {
        let cloud = FakeTransport(scratch: scratch)
        let phone = FakeLibrary(scratch: scratch)
        let engine = engine(cloud, device: "phone")
        let mine = phone.add("Mine", at: Date())
        await engine.sync(phone)
        // Signed in to another Apple Account whose database holds a different print.
        let other = SyncedPrint(name: "Theirs", origin: "iPhone")
        cloud.records = [other.id: other]
        cloud.images = [other.id: Data("Theirs".utf8)]
        cloud.remote = SyncRemote(account: "account-b", generation: "zone-b")
        await engine.sync(phone)
        XCTAssertEqual(engine.status, .accountChanged)
        XCTAssertNil(cloud.records[mine.id], "Nothing goes to the new account without being asked")
        XCTAssertNil(phone.prints[other.id])
        // Turning sync off and on again is not an answer to that question.
        engine.reset()
        await engine.sync(phone)
        XCTAssertEqual(engine.status, .accountChanged)

        engine.approveAccountChange()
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

// MARK: - Index File

final class SyncIndexFileTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("ArrasIndex-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    func testMissingListStaysUntrustedUntilASyncHasMergedIt() throws {
        let file = SyncIndexFile<SyncedPrint>(url: folder.appendingPathComponent("index.json"))
        XCTAssertEqual(file.load().health, .rebuilt)
        try file.save([SyncedPrint(name: "New", origin: "Mac")])
        XCTAssertEqual(file.load().health, .rebuilt, "Saving does not make up for what was lost")
        file.clearRebuilt()
        XCTAssertEqual(file.load().health, .ready)
        try file.save([])
        XCTAssertEqual(file.load().health, .ready, "A library emptied on purpose is believed")
    }

    func testDamagedListKeepsWhatReadsAndACopyOfTheOriginal() throws {
        let url = folder.appendingPathComponent("index.json")
        let good = UUID()
        let json = Data(#"[{"id":"\#(good)","name":"Kept"},{"name":"No identifier"}]"#.utf8)
        try json.write(to: url)
        let loaded = SyncIndexFile<SyncedPrint>(url: url).load()
        XCTAssertEqual(loaded.items.map(\.id), [good])
        XCTAssertEqual(loaded.health, .rebuilt)
        let copy = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .first { $0.lastPathComponent.contains("damaged") })
        XCTAssertEqual(try Data(contentsOf: copy), json)
    }

    func testListThatCannotBeReadIsReportedAsUnreadable() throws {
        let url = folder.appendingPathComponent("index.json")
        // A directory in its place exists but has no contents to read.
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        XCTAssertEqual(SyncIndexFile<SyncedPrint>(url: url).load().health, .unreadable)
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

    func testFailedSaveIsReportedAndUndone() throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ArrasTests-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let suite = "com.yashashwi.arras.inboxTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let manager = PhotoManager(storageDirectory: root.appendingPathComponent("library"))
        defer {
            try? FileManager.default.removeItem(at: root)
            defaults.removePersistentDomain(forName: suite)
        }
        let inbox = MacSyncInbox(manager: manager, defaults: defaults, transport: FakeTransport(scratch: root))
        let print = SyncedPrint(name: "Beach", origin: "iPhone")
        func photo() throws -> URL {
            let url = root.appendingPathComponent(UUID().uuidString)
            try Data("jpeg".utf8).write(to: url)
            return url
        }
        XCTAssertTrue(inbox.applySynced(print, imageURL: try photo()))

        // The list can't be replaced: a folder that isn't empty sits where it belongs.
        let list = root.appendingPathComponent("library/Synced/index.json")
        try FileManager.default.removeItem(at: list)
        try FileManager.default.createDirectory(at: list.appendingPathComponent("blocked"), withIntermediateDirectories: true)
        let second = SyncedPrint(name: "Second", origin: "iPhone")
        XCTAssertFalse(inbox.applySynced(second, imageURL: try photo()))
        XCTAssertFalse(inbox.removeSynced(print.id))
        XCTAssertEqual(inbox.prints.map(\.id), [print.id], "Memory matches what a relaunch would show")
        XCTAssertNotNil(inbox.syncImageURL(for: print.id), "The photo is not deleted before the list is saved")
        XCTAssertNil(inbox.syncImageURL(for: second.id))
        XCTAssertNotNil(inbox.lastError)
    }
}
