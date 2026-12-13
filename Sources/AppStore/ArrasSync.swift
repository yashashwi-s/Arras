import CloudKit
import Foundation

// MARK: - Synced Print

/// The platform-neutral form of a framed photo that travels between Mac, iPhone and iPad
/// through the person's own private iCloud database. The image travels as a separate asset.
struct SyncedPrint: Codable, Equatable, Identifiable {
    var id: UUID
    var name: String
    var look: String
    var note: String
    var location: String
    var corners: Double
    var mat: Double
    var border: Double
    var shadow: Bool
    var fill: Bool
    /// iPhone and iPad crop for each widget shape. The Mac keeps it untouched so a phone's
    /// crop survives a round trip through the Mac inbox.
    var framing: PrintFraming
    var addedAt: Date
    var modifiedAt: Date
    /// "Mac", "iPhone" or "iPad": where the print was first added, shown in the Mac inbox.
    var origin: String

    init(id: UUID = UUID(), name: String, look: String = "Plain", note: String = "", location: String = "",
         corners: Double = 0, mat: Double = 0, border: Double = 0, shadow: Bool = true, fill: Bool = true,
         framing: PrintFraming = PrintFraming(), addedAt: Date = Date(), modifiedAt: Date = Date(), origin: String) {
        self.id = id
        self.name = name
        self.look = look
        self.note = note
        self.location = location
        self.corners = corners
        self.mat = mat
        self.border = border
        self.shadow = shadow
        self.fill = fill
        self.framing = framing
        self.addedAt = addedAt
        self.modifiedAt = modifiedAt
        self.origin = origin
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, look, note, location, corners, mat, border, shadow, fill, framing, addedAt, modifiedAt, origin
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "Photo"
        look = try c.decodeIfPresent(String.self, forKey: .look) ?? "Plain"
        note = try c.decodeIfPresent(String.self, forKey: .note) ?? ""
        location = try c.decodeIfPresent(String.self, forKey: .location) ?? ""
        corners = try c.decodeIfPresent(Double.self, forKey: .corners) ?? 0
        mat = try c.decodeIfPresent(Double.self, forKey: .mat) ?? 0
        border = try c.decodeIfPresent(Double.self, forKey: .border) ?? 0
        shadow = try c.decodeIfPresent(Bool.self, forKey: .shadow) ?? true
        fill = try c.decodeIfPresent(Bool.self, forKey: .fill) ?? true
        framing = (try? c.decodeIfPresent(PrintFraming.self, forKey: .framing)) ?? PrintFraming()
        addedAt = try c.decodeIfPresent(Date.self, forKey: .addedAt) ?? Date()
        modifiedAt = try c.decodeIfPresent(Date.self, forKey: .modifiedAt) ?? addedAt
        origin = try c.decodeIfPresent(String.self, forKey: .origin) ?? "iPhone"
    }
}

// MARK: - Plan

/// Decides what one sync pass does, from the local list, the server list, and the IDs both
/// sides agreed on after the previous pass. Kept pure so every case is unit tested.
///
/// - Present on both sides: the later `modifiedAt` wins; equal times change nothing.
/// - Only local: new here (upload), unless it was synced before, which means another
///   device deleted it (delete here).
/// - Only on the server: new elsewhere (download), unless it was synced before, which
///   means it was deleted here (delete on the server).
enum SyncPlan {
    struct Result: Equatable {
        var upload: [UUID] = []
        var download: [SyncedPrint] = []
        var deleteLocal: [UUID] = []
        var deleteRemote: [UUID] = []

        var isEmpty: Bool { upload.isEmpty && download.isEmpty && deleteLocal.isEmpty && deleteRemote.isEmpty }
    }

    static func make(local: [SyncedPrint], remote: [SyncedPrint], previouslySynced: Set<UUID>) -> Result {
        var result = Result()
        let localByID = Dictionary(local.map { ($0.id, $0) }, uniquingKeysWith: { a, b in a.modifiedAt >= b.modifiedAt ? a : b })
        let remoteByID = Dictionary(remote.map { ($0.id, $0) }, uniquingKeysWith: { a, b in a.modifiedAt >= b.modifiedAt ? a : b })

        for (id, mine) in localByID.sorted(by: { $0.value.addedAt < $1.value.addedAt }) {
            if let theirs = remoteByID[id] {
                if mine.modifiedAt > theirs.modifiedAt { result.upload.append(id) }
                else if theirs.modifiedAt > mine.modifiedAt { result.download.append(theirs) }
            } else if previouslySynced.contains(id) {
                result.deleteLocal.append(id)
            } else {
                result.upload.append(id)
            }
        }
        for (id, theirs) in remoteByID.sorted(by: { $0.value.addedAt < $1.value.addedAt }) where localByID[id] == nil {
            if previouslySynced.contains(id) { result.deleteRemote.append(id) } else { result.download.append(theirs) }
        }
        return result
    }

    /// The IDs both sides hold once a plan has been carried out.
    static func syncedIDs(after result: Result, local: [SyncedPrint], remote: [SyncedPrint]) -> Set<UUID> {
        var ids = Set(local.map(\.id)).union(remote.map(\.id))
        ids.subtract(result.deleteLocal)
        ids.subtract(result.deleteRemote)
        return ids
    }
}

// MARK: - Transport & Library

/// Where prints are stored remotely. CloudKit in the apps; an in-memory fake in tests.
/// Every call either does all of what it says or throws. A partial result that looked
/// complete would later read as a deletion and cost someone their photos.
protocol SyncTransport {
    func fetchAll() async throws -> [SyncedPrint]
    /// Downloads one image and returns a local file the caller may move.
    func fetchImage(for id: UUID) async throws -> URL
    /// `imageAt` is nil when only the details changed. Throws `SyncConflict` when the server
    /// copy changed or disappeared since it was fetched, and then changes nothing.
    func save(_ print: SyncedPrint, imageAt url: URL?) async throws
    func delete(_ ids: [UUID]) async throws
    /// Which remote database a pass is talking to. Called once at the start of every pass.
    func openRemote() async throws -> SyncRemote
}

/// Another device got there first. The print is left alone and compared again next pass.
struct SyncConflict: Error {}

/// The identity of the remote side, used to decide whether the shared history still applies.
struct SyncRemote: Equatable {
    /// The iCloud account, or nil when unknown.
    var account: String?
    /// Names this particular store. A store that was deleted (Arras data removed in iCloud
    /// settings) and created again has another generation, on every device that looks at it.
    var generation: String?
}

/// Whether the local list can be believed. An empty list that merely failed to load would
/// otherwise read as "the person deleted everything".
enum SyncLibraryHealth: Equatable {
    case ready
    /// The list was lost or replaced: what is here is real, but what is missing proves nothing.
    case rebuilt
    /// The list exists but can't be read right now. Nothing may sync.
    case unreadable
}

/// The local side of a sync: the iPhone and iPad library, or the Mac's iPhone inbox.
@MainActor
protocol SyncLibrary: AnyObject {
    func syncHealth() -> SyncLibraryHealth
    /// A pass that started from a `rebuilt` library has finished merging.
    func syncDidRecover()
    func syncSnapshot() -> [SyncedPrint]
    func syncImageURL(for id: UUID) -> URL?
    /// Adds or updates a print from another device. `imageURL` is nil when only the details
    /// changed. Returns false, leaving the library as it was, when it couldn't be saved.
    @discardableResult
    func applySynced(_ print: SyncedPrint, imageURL: URL?) -> Bool
    /// Returns false, keeping the print and its photo, when the change couldn't be saved.
    @discardableResult
    func removeSynced(_ id: UUID) -> Bool
}

extension SyncLibrary {
    func syncHealth() -> SyncLibraryHealth { .ready }
    func syncDidRecover() {}
}

// MARK: - Index File

/// Loads the JSON list behind a sync library and says whether it can be believed.
///
/// A small marker file beside the index remembers that the list was lost or repaired, across
/// launches, until a sync has merged it again. Without it, the first save after a repair
/// would make the shorter list look like a deliberate one.
struct SyncIndexFile<Item: Codable> {
    let url: URL
    private var marker: URL { url.appendingPathExtension("rebuilt") }

    func load() -> (items: [Item], health: SyncLibraryHealth) {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: url.path) else {
            markRebuilt()
            return ([], .rebuilt)
        }
        guard let data = try? Data(contentsOf: url) else { return ([], .unreadable) }
        if let items = try? JSONDecoder().decode([Item].self, from: data) {
            return (items, fileManager.fileExists(atPath: marker.path) ? .rebuilt : .ready)
        }
        // Damaged: keep the original for recovery and carry on with every entry that reads.
        let copy = url.deletingPathExtension()
            .appendingPathExtension("damaged-\(Int(Date().timeIntervalSince1970)).json")
        try? data.write(to: copy, options: .atomic)
        markRebuilt()
        let readable = (try? JSONDecoder().decode([Readable].self, from: data)) ?? []
        return (readable.compactMap(\.item), .rebuilt)
    }

    func save(_ items: [Item]) throws {
        try JSONEncoder().encode(items).write(to: url, options: .atomic)
    }

    func clearRebuilt() { try? FileManager.default.removeItem(at: marker) }

    private func markRebuilt() { try? Data().write(to: marker) }

    private struct Readable: Decodable {
        let item: Item?
        init(from decoder: Decoder) throws { item = try? Item(from: decoder) }
    }
}

// MARK: - Engine

@MainActor
final class SyncEngine: ObservableObject {
    enum Status: Equatable {
        case off
        case idle(lastSync: Date?)
        case syncing
        /// Signed in to another iCloud account than last time. Nothing moves until the person
        /// agrees, because syncing would copy this library into that account.
        case accountChanged
        case unavailable(String)
        case failed(String)
    }

    @Published private(set) var status: Status = .off
    private let transport: SyncTransport
    private let defaults: UserDefaults
    private let stateKey: String
    private var running = false
    private var again = false
    private var mergeApproved = false
    /// Changes whenever sync is turned off, so a pass that is still waiting on the network
    /// stops instead of moving or deleting anything afterwards.
    private var epoch = 0

    private var dateKey: String { stateKey + ".date" }
    private var accountKey: String { stateKey + ".account" }
    private var generationKey: String { stateKey + ".generation" }

    init(transport: SyncTransport, defaults: UserDefaults = .standard, stateKey: String = "arras.sync.syncedIDs") {
        self.transport = transport
        self.defaults = defaults
        self.stateKey = stateKey
        status = .idle(lastSync: defaults.object(forKey: dateKey) as? Date)
    }

    var previouslySynced: Set<UUID> {
        Set((defaults.stringArray(forKey: stateKey) ?? []).compactMap(UUID.init(uuidString:)))
    }

    /// Runs one pass. A request made while a pass runs schedules exactly one more.
    func sync(_ library: SyncLibrary) async {
        guard !running else { again = true; return }
        running = true
        defer { running = false }
        repeat {
            again = false
            await pass(library)
        } while again
    }

    /// Forgets which prints were shared, so turning sync back on never deletes anything:
    /// everything is treated as new on both sides and merged. Stops a running pass. The
    /// account is remembered, so a different one still asks first.
    func reset() {
        epoch += 1
        again = false
        mergeApproved = false
        defaults.removeObject(forKey: stateKey)
        defaults.removeObject(forKey: dateKey)
        defaults.removeObject(forKey: generationKey)
        status = .off
    }

    /// The person agreed to merge this library with the iCloud account now signed in.
    func approveAccountChange() { mergeApproved = true }

    func markUnavailable(_ reason: String) { status = .unavailable(reason) }

    private struct Stopped: Error {}

    private func pass(_ library: SyncLibrary) async {
        let started = epoch
        /// Call after every wait: the person may have turned sync off in the meantime.
        func proceed() throws { if epoch != started { throw Stopped() } }

        status = .syncing
        do {
            let remoteSide = try await transport.openRemote()
            try proceed()
            let lastAccount = defaults.string(forKey: accountKey)
            if let lastAccount, remoteSide.account != lastAccount, !mergeApproved {
                status = .accountChanged
                return
            }
            let remote = try await transport.fetchAll()
            try proceed()

            let health = library.syncHealth()
            guard health != .unreadable else {
                status = .failed("Arras couldn’t read its photo list, so nothing was synced. Reopen Arras to try again.")
                return
            }
            let local = library.syncSnapshot()
            let history = Self.trustedHistory(
                previouslySynced, remote: remoteSide, lastAccount: lastAccount,
                lastGeneration: defaults.string(forKey: generationKey), health: health)
            let plan = SyncPlan.make(local: local, remote: remote, previouslySynced: history)
            let localIDs = Set(local.map(\.id)), remoteIDs = Set(remote.map(\.id))

            // Prints that couldn't move this pass. They stay out of the shared history, so the
            // next pass tries again instead of reading their absence as a deletion.
            var skipped: Set<UUID> = []
            // Local deletions that couldn't be saved stay in the history to be tried again.
            var stillHere: Set<UUID> = []
            func current(_ id: UUID) -> SyncedPrint? { library.syncSnapshot().first { $0.id == id } }

            for id in plan.deleteLocal where !library.removeSynced(id) { stillHere.insert(id) }
            if !plan.deleteRemote.isEmpty {
                try await transport.delete(plan.deleteRemote)
                try proceed()
            }
            // Downloads come first, so full iCloud storage stops only what this device sends.
            // A shared print whose photo file went missing here gets it back.
            let damaged = remote.filter {
                localIDs.contains($0.id) && !plan.deleteLocal.contains($0.id) && library.syncImageURL(for: $0.id) == nil
            }
            let downloading = Set(plan.download.map(\.id))
            for print in plan.download + damaged.filter({ !downloading.contains($0.id) }) {
                let known = localIDs.contains(print.id)
                var image: URL?
                if !known || library.syncImageURL(for: print.id) == nil {
                    // One record without a usable photo must not stop every other print.
                    do { image = try await transport.fetchImage(for: print.id) } catch where Self.isMissingImage(error) {
                        if !known { skipped.insert(print.id); continue }
                    }
                    do { try proceed() } catch {
                        if let image { try? FileManager.default.removeItem(at: image) }
                        throw error
                    }
                }
                var incoming = print
                if known {
                    // Removed here while waiting: the history still lists it, so the next pass
                    // deletes it on the server. Edited here while waiting: keep the newer edit.
                    guard let mine = current(print.id) else {
                        if let image { try? FileManager.default.removeItem(at: image) }
                        continue
                    }
                    if mine.modifiedAt >= print.modifiedAt {
                        guard image != nil else { continue }
                        incoming = mine
                    }
                }
                if !library.applySynced(incoming, imageURL: image), !known { skipped.insert(print.id) }
            }
            for id in plan.upload {
                let isNew = !remoteIDs.contains(id)
                // Removed here while the pass was waiting: a shared print is deleted from the
                // server next pass, and a new one simply never goes up.
                guard let print = current(id) else {
                    if isNew { skipped.insert(id) }
                    continue
                }
                // Details-only edits skip re-uploading the photo. A new print is never sent
                // without its photo: other devices could not show it.
                let image = isNew ? library.syncImageURL(for: id) : nil
                if isNew && image == nil { skipped.insert(id); continue }
                do { try await transport.save(print, imageAt: image) } catch is SyncConflict {
                    if isNew { skipped.insert(id) }
                }
                try proceed()
            }

            var ids = SyncPlan.syncedIDs(after: plan, local: local, remote: remote)
            ids.subtract(skipped)
            ids.formUnion(stillHere)
            defaults.set(ids.map(\.uuidString).sorted(), forKey: stateKey)
            if let account = remoteSide.account { defaults.set(account, forKey: accountKey) }
            if let generation = remoteSide.generation { defaults.set(generation, forKey: generationKey) }
            mergeApproved = false
            library.syncDidRecover()
            let now = Date()
            defaults.set(now, forKey: dateKey)
            status = .idle(lastSync: now)
        } catch is Stopped {
            // Turned off while waiting. `reset` already set the status and cleared the history.
        } catch {
            if epoch == started { status = .failed(Self.describe(error)) }
        }
    }

    /// The shared history is only evidence of a deletion while both sides are the ones it
    /// describes. With another iCloud account, a store that was deleted and created again, or
    /// a local list that was lost, every shared print would look deleted and a library would
    /// be emptied; in those cases the pass merges instead. The generation is stored only
    /// after a complete pass, so an interrupted re-upload keeps merging until it finishes.
    nonisolated static func trustedHistory(_ history: Set<UUID>, remote: SyncRemote, lastAccount: String?,
                                           lastGeneration: String?, health: SyncLibraryHealth = .ready) -> Set<UUID> {
        guard health == .ready, remote.account == lastAccount,
              remote.generation == lastGeneration else { return [] }
        return history
    }

    nonisolated static func isMissingImage(_ error: Error) -> Bool {
        guard let ck = error as? CKError else { return false }
        return ck.code == .assetFileNotFound || ck.code == .unknownItem || ck.code == .assetNotAvailable
    }

    nonisolated static func describe(_ error: Error) -> String {
        if let ck = error as? CKError {
            switch ck.code {
            case .notAuthenticated: return "Sign in to iCloud to sync."
            case .networkUnavailable, .networkFailure: return "You’re offline. Arras will sync when you’re back online."
            case .quotaExceeded: return "Your iCloud storage is full. Your photos are still on this device."
            default: break
            }
        }
        return "Sync didn’t finish. It will try again shortly."
    }
}

// MARK: - CloudKit

/// Stores prints in a custom zone of the person's private iCloud database. Data counts
/// against their own iCloud storage and is never visible to the developer.
///
/// CloudKit's batch calls return normally even when single records failed, so every
/// per-record result is checked here.
///
/// The container must be registered for the bundle identifier and listed in the app's
/// entitlements before this is constructed; `ArrasSyncAvailability` guards that.
final class CloudKitSyncTransport: SyncTransport {
    static let containerIdentifier = "iCloud.com.yashashwi.arras"
    static let recordType = "Print"
    /// Names the zone's generation. It reuses the `Entitlement` type and its `source` text
    /// field, which the production schema already has, and its name is not a UUID, so it is
    /// never mistaken for a print.
    static let generationRecordName = "zone-generation"
    private static let generationField = "source"
    private let container: CKContainer
    private let database: CKDatabase
    private let zoneID = CKRecordZone.ID(zoneName: "Arras", ownerName: CKCurrentUserDefaultName)

    init(container: CKContainer = CKContainer(identifier: CloudKitSyncTransport.containerIdentifier)) {
        self.container = container
        database = container.privateCloudDatabase
    }

    /// The account is the container-scoped user record name: stable for one Apple Account,
    /// different for another. The zone and its generation are looked up every pass, so
    /// deleting Arras data in iCloud settings while the app runs is noticed.
    func openRemote() async throws -> SyncRemote {
        let account = try await container.userRecordID().recordName
        do {
            _ = try await database.recordZone(for: zoneID)
        } catch let error as CKError where error.code == .zoneNotFound || error.code == .userDeletedZone {
            let result = try await database.modifyRecordZones(saving: [CKRecordZone(zoneID: zoneID)], deleting: [])
            try Self.requireSuccess(result.saveResults, for: [zoneID])
        }
        return SyncRemote(account: account, generation: try await generation())
    }

    private func generation() async throws -> String {
        let id = CKRecord.ID(recordName: Self.generationRecordName, zoneID: zoneID)
        if let existing = try await storedGeneration(id) { return existing }
        let record = CKRecord(recordType: "Entitlement", recordID: id)
        let value = UUID().uuidString
        record[Self.generationField] = value
        do {
            try await modify(saving: [record])
            return value
        } catch is SyncConflict {
            // Another device named it first.
            guard let theirs = try await storedGeneration(id) else { throw CKError(.serviceUnavailable) }
            return theirs
        }
    }

    private func storedGeneration(_ id: CKRecord.ID) async throws -> String? {
        do {
            return try await database.record(for: id)[Self.generationField] as? String
        } catch let error as CKError where error.code == .unknownItem {
            return nil
        }
    }

    private func recordID(_ id: UUID) -> CKRecord.ID { CKRecord.ID(recordName: id.uuidString, zoneID: zoneID) }

    func fetchAll() async throws -> [SyncedPrint] {
        var prints: [CKRecord.ID: SyncedPrint] = [:]
        var token: CKServerChangeToken?
        var more = true
        while more {
            let changes = try await database.recordZoneChanges(
                inZoneWith: zoneID, since: token, desiredKeys: Self.detailKeys, resultsLimit: nil)
            for (id, result) in changes.modificationResultsByID {
                // A record that failed to arrive is not a record that is gone.
                let record = try result.get().record
                guard record.recordType == Self.recordType else { continue }
                guard let print = Self.print(from: record) else { continue }
                prints[id] = print
            }
            for deletion in changes.deletions { prints[deletion.recordID] = nil }
            token = changes.changeToken
            more = changes.moreComing
        }
        return Array(prints.values)
    }

    func fetchImage(for id: UUID) async throws -> URL {
        let record = try await database.record(for: recordID(id))
        guard let asset = record["image"] as? CKAsset, let file = asset.fileURL else { throw CKError(.assetFileNotFound) }
        // CloudKit may delete its cached asset at any time; copy it out before returning.
        let copy = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jpg")
        try FileManager.default.copyItem(at: file, to: copy)
        return copy
    }

    func save(_ print: SyncedPrint, imageAt url: URL?) async throws {
        let record: CKRecord
        if let url {
            record = CKRecord(recordType: Self.recordType, recordID: recordID(print.id))
            record["image"] = CKAsset(fileURL: url)
        } else {
            do {
                record = try await database.record(for: recordID(print.id))
            } catch let error as CKError where error.code == .unknownItem {
                // Deleted on another device since it was fetched. Saving now would bring back
                // a record without its photo.
                throw SyncConflict()
            }
            if let theirs = record["modifiedAt"] as? Date, theirs > print.modifiedAt { throw SyncConflict() }
        }
        Self.write(print, to: record)
        try await modify(saving: [record])
    }

    func delete(_ ids: [UUID]) async throws {
        // CloudKit accepts at most 400 records in one request.
        for start in stride(from: 0, to: ids.count, by: 400) {
            let batch = ids[start..<min(start + 400, ids.count)].map(recordID)
            let result = try await database.modifyRecords(saving: [], deleting: batch)
            for id in batch {
                guard let outcome = result.deleteResults[id] else { throw CKError(.internalError) }
                // Already gone is what was asked for.
                do { try outcome.get() } catch let error as CKError where error.code == .unknownItem {}
            }
        }
    }

    /// Saves records only if the server still has the version they were built from.
    private func modify(saving records: [CKRecord]) async throws {
        do {
            let result = try await database.modifyRecords(saving: records, deleting: [], savePolicy: .ifServerRecordUnchanged)
            try Self.requireSuccess(result.saveResults, for: records.map(\.recordID))
        } catch let error as CKError where error.code == .serverRecordChanged {
            throw SyncConflict()
        }
    }

    /// CloudKit reports failures per item without throwing. A missing result counts as one.
    static func requireSuccess<ID: Hashable, Value>(_ results: [ID: Result<Value, Error>], for ids: [ID]) throws {
        for id in ids {
            guard let result = results[id] else { throw CKError(.internalError) }
            _ = try result.get()
        }
    }

    private static let detailKeys = ["name", "look", "note", "location", "corners", "mat", "border",
                                     "shadow", "fill", "framing", "addedAt", "modifiedAt", "origin"]

    static func write(_ print: SyncedPrint, to record: CKRecord) {
        record["name"] = print.name
        record["look"] = print.look
        record["note"] = print.note
        record["location"] = print.location
        record["corners"] = print.corners
        record["mat"] = print.mat
        record["border"] = print.border
        record["shadow"] = print.shadow ? 1 : 0
        record["fill"] = print.fill ? 1 : 0
        record["framing"] = print.framing.syncText
        record["addedAt"] = print.addedAt
        record["modifiedAt"] = print.modifiedAt
        record["origin"] = print.origin
    }

    static func print(from record: CKRecord) -> SyncedPrint? {
        guard let id = UUID(uuidString: record.recordID.recordName) else { return nil }
        let added = record["addedAt"] as? Date ?? record.creationDate ?? Date()
        return SyncedPrint(
            id: id, name: record["name"] as? String ?? "Photo", look: record["look"] as? String ?? "Plain",
            note: record["note"] as? String ?? "", location: record["location"] as? String ?? "",
            corners: record["corners"] as? Double ?? 0, mat: record["mat"] as? Double ?? 0,
            border: record["border"] as? Double ?? 0, shadow: (record["shadow"] as? Int ?? 1) != 0,
            fill: (record["fill"] as? Int ?? 1) != 0,
            framing: PrintFraming(syncText: record["framing"] as? String), addedAt: added,
            modifiedAt: record["modifiedAt"] as? Date ?? record.modificationDate ?? added,
            origin: record["origin"] as? String ?? "iPhone")
    }
}

// MARK: - Availability

/// Sync turns on only in builds compiled with `ARRAS_CLOUD_SYNC`, which is set together
/// with the iCloud entitlements once the container is registered. Constructing a
/// `CKContainer` without those entitlements terminates the app, so every caller asks here.
enum ArrasSyncAvailability {
    static var isBuiltIn: Bool {
        #if ARRAS_CLOUD_SYNC
        return true
        #else
        return false
        #endif
    }

    static func makeTransport() -> SyncTransport? {
        #if ARRAS_CLOUD_SYNC
        return CloudKitSyncTransport()
        #else
        return nil
        #endif
    }

    /// Nil when iCloud is ready, otherwise a short reason to show.
    static func accountProblem() async -> String? {
        #if ARRAS_CLOUD_SYNC
        switch try? await CKContainer(identifier: CloudKitSyncTransport.containerIdentifier).accountStatus() {
        case .available: return nil
        case .noAccount: return "Sign in to iCloud in Settings to sync."
        case .restricted: return "iCloud is restricted on this device."
        case .temporarilyUnavailable: return "iCloud is temporarily unavailable."
        default: return "iCloud couldn’t be reached."
        }
        #else
        return "Sync isn’t available in this build."
        #endif
    }
}
