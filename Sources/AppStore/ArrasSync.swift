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
protocol SyncTransport {
    func fetchAll() async throws -> [SyncedPrint]
    /// Downloads one image and returns a local file the caller may move.
    func fetchImage(for id: UUID) async throws -> URL
    func save(_ print: SyncedPrint, imageAt url: URL?) async throws
    func delete(_ ids: [UUID]) async throws
    /// Which remote database a pass is talking to. Called once at the start of every pass.
    func openRemote() async throws -> SyncRemote
}

/// The identity of the remote side, used to decide whether the shared history still applies.
struct SyncRemote: Equatable {
    /// The iCloud account, or nil when unknown.
    var account: String?
    /// True when the remote store had to be created this pass: it never existed, or the
    /// person deleted Arras data in iCloud settings.
    var isNew = false
}

extension SyncTransport {
    func openRemote() async throws -> SyncRemote { SyncRemote() }
}

/// The local side of a sync: the iPhone and iPad library, or the Mac's iPhone inbox.
@MainActor
protocol SyncLibrary: AnyObject {
    func syncSnapshot() -> [SyncedPrint]
    func syncImageURL(for id: UUID) -> URL?
    /// Adds or updates a print from another device. `imageURL` is nil when only the details
    /// changed. Returns false when it couldn't be stored, so it isn't recorded as shared.
    @discardableResult
    func applySynced(_ print: SyncedPrint, imageURL: URL?) -> Bool
    func removeSynced(_ id: UUID)
}

// MARK: - Engine

@MainActor
final class SyncEngine: ObservableObject {
    enum Status: Equatable {
        case off
        case idle(lastSync: Date?)
        case syncing
        case unavailable(String)
        case failed(String)
    }

    @Published private(set) var status: Status = .off
    private let transport: SyncTransport
    private let defaults: UserDefaults
    private let stateKey: String
    private var running = false
    private var again = false

    init(transport: SyncTransport, defaults: UserDefaults = .standard, stateKey: String = "arras.sync.syncedIDs") {
        self.transport = transport
        self.defaults = defaults
        self.stateKey = stateKey
        status = .idle(lastSync: defaults.object(forKey: stateKey + ".date") as? Date)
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
    /// everything is treated as new on both sides and merged.
    func reset() {
        defaults.removeObject(forKey: stateKey)
        defaults.removeObject(forKey: stateKey + ".date")
        defaults.removeObject(forKey: stateKey + ".account")
        status = .off
    }

    func markUnavailable(_ reason: String) { status = .unavailable(reason) }

    private func pass(_ library: SyncLibrary) async {
        status = .syncing
        do {
            let remoteSide = try await transport.openRemote()
            let remote = try await transport.fetchAll()
            let local = library.syncSnapshot()
            let history = Self.trustedHistory(previouslySynced, remote: remoteSide,
                                              lastAccount: defaults.string(forKey: stateKey + ".account"))
            let plan = SyncPlan.make(local: local, remote: remote, previouslySynced: history)

            for id in plan.deleteLocal { library.removeSynced(id) }
            if !plan.deleteRemote.isEmpty { try await transport.delete(plan.deleteRemote) }
            // Prints that couldn't move this pass. They stay out of the shared history, so the
            // next pass tries again instead of reading their absence as a deletion.
            var skipped: Set<UUID> = []
            for id in plan.upload {
                guard let print = local.first(where: { $0.id == id }) else { continue }
                let isNew = !remote.contains { $0.id == id }
                // Details-only edits skip re-uploading the photo. A new print is never sent
                // without its photo: other devices could not show it.
                let image = isNew ? library.syncImageURL(for: id) : nil
                if isNew && image == nil { skipped.insert(id); continue }
                try await transport.save(print, imageAt: image)
            }
            for print in plan.download {
                let known = local.contains { $0.id == print.id }
                var image: URL?
                if !known {
                    // One record without a usable photo must not stop every other print.
                    do { image = try await transport.fetchImage(for: print.id) } catch where Self.isMissingImage(error) {
                        skipped.insert(print.id)
                        continue
                    }
                }
                if !library.applySynced(print, imageURL: image) { skipped.insert(print.id) }
            }

            var ids = SyncPlan.syncedIDs(after: plan, local: local, remote: remote)
            ids.subtract(skipped)
            defaults.set(ids.map(\.uuidString).sorted(), forKey: stateKey)
            if let account = remoteSide.account { defaults.set(account, forKey: stateKey + ".account") }
            let now = Date()
            defaults.set(now, forKey: stateKey + ".date")
            status = .idle(lastSync: now)
        } catch {
            status = .failed(Self.describe(error))
        }
    }

    /// The shared history is only evidence of a deletion while it describes the same
    /// database. With another iCloud account, or a store that was just created (Arras data
    /// deleted in iCloud settings), every previously shared print would look deleted and
    /// each device would empty its library; in those cases the pass merges instead.
    nonisolated static func trustedHistory(_ history: Set<UUID>, remote: SyncRemote,
                                           lastAccount: String?) -> Set<UUID> {
        if remote.isNew { return [] }
        if let account = remote.account, let lastAccount, account != lastAccount { return [] }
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
            case .quotaExceeded: return "Your iCloud storage is full."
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
/// The container must be registered for the bundle identifier and listed in the app's
/// entitlements before this is constructed; `ArrasSyncAvailability` guards that.
final class CloudKitSyncTransport: SyncTransport {
    static let containerIdentifier = "iCloud.com.yashashwi.arras"
    static let recordType = "Print"
    private let container: CKContainer
    private let database: CKDatabase
    private let zoneID = CKRecordZone.ID(zoneName: "Arras", ownerName: CKCurrentUserDefaultName)
    private var zoneReady = false

    init(container: CKContainer = CKContainer(identifier: CloudKitSyncTransport.containerIdentifier)) {
        self.container = container
        database = container.privateCloudDatabase
    }

    /// The account is the container-scoped user record name: stable for one Apple Account,
    /// different for another. The zone is looked up every pass, so deleting Arras data in
    /// iCloud settings while the app runs is noticed.
    func openRemote() async throws -> SyncRemote {
        let account = try await container.userRecordID().recordName
        do {
            _ = try await database.recordZone(for: zoneID)
            zoneReady = true
            return SyncRemote(account: account)
        } catch let error as CKError where error.code == .zoneNotFound || error.code == .userDeletedZone {
            zoneReady = false
            try await ensureZone()
            return SyncRemote(account: account, isNew: true)
        }
    }

    private func ensureZone() async throws {
        guard !zoneReady else { return }
        _ = try await database.modifyRecordZones(saving: [CKRecordZone(zoneID: zoneID)], deleting: [])
        zoneReady = true
    }

    private func recordID(_ id: UUID) -> CKRecord.ID { CKRecord.ID(recordName: id.uuidString, zoneID: zoneID) }

    func fetchAll() async throws -> [SyncedPrint] {
        try await ensureZone()
        var prints: [SyncedPrint] = []
        var token: CKServerChangeToken?
        var more = true
        while more {
            let changes = try await database.recordZoneChanges(
                inZoneWith: zoneID, since: token, desiredKeys: Self.detailKeys, resultsLimit: nil)
            for (_, result) in changes.modificationResultsByID {
                if case .success(let modification) = result, let print = Self.print(from: modification.record) {
                    prints.append(print)
                }
            }
            token = changes.changeToken
            more = changes.moreComing
        }
        return prints
    }

    func fetchImage(for id: UUID) async throws -> URL {
        try await ensureZone()
        let record = try await database.record(for: recordID(id))
        guard let asset = record["image"] as? CKAsset, let file = asset.fileURL else { throw CKError(.assetFileNotFound) }
        // CloudKit may delete its cached asset at any time; copy it out before returning.
        let copy = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jpg")
        try FileManager.default.copyItem(at: file, to: copy)
        return copy
    }

    func save(_ print: SyncedPrint, imageAt url: URL?) async throws {
        try await ensureZone()
        let record: CKRecord
        if url == nil {
            // Only a record that truly doesn't exist starts fresh. Any other failure (offline,
            // throttled) must fail the pass, or the save below would replace the server record
            // with one that has no image.
            do {
                record = try await database.record(for: recordID(print.id))
            } catch let error as CKError where error.code == .unknownItem {
                record = CKRecord(recordType: Self.recordType, recordID: recordID(print.id))
            }
        } else {
            record = CKRecord(recordType: Self.recordType, recordID: recordID(print.id))
        }
        Self.write(print, to: record)
        if let url { record["image"] = CKAsset(fileURL: url) }
        _ = try await database.modifyRecords(saving: [record], deleting: [], savePolicy: .allKeys)
    }

    func delete(_ ids: [UUID]) async throws {
        guard !ids.isEmpty else { return }
        try await ensureZone()
        _ = try await database.modifyRecords(saving: [], deleting: ids.map(recordID))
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
