import Foundation
#if ARRAS_CLOUD_SYNC
import CloudKit
#endif

// MARK: - Early Buyer Bridge

/// Carries "bought Arras for Mac before it became free" to iPhone and iPad.
///
/// Only the Mac can prove an early purchase: its verified `AppTransaction` shows the paid
/// download, and the iPhone and iPad app has no such history. Once the Mac has verified it,
/// it leaves a one-record marker in the person's own private iCloud database, and the
/// iPhone and iPad app looks for it. Only apps signed by this developer can write to the
/// container, and the developer cannot read anyone's private database.
protocol EarlyBuyerMarkerStore {
    func markerExists() async throws -> Bool
    func saveMarker() async throws
}

@MainActor
final class EarlyBuyerBridge {
    /// A device without a marker looks again at most this often, or when the person
    /// chooses Restore Purchases.
    static let recheckInterval: TimeInterval = 24 * 60 * 60

    private enum Key {
        static let saved = "arras.earlyBuyer.markerSaved"
        static let found = "arras.earlyBuyer.markerFound"
        static let lastCheck = "arras.earlyBuyer.lastCheck"
    }

    private let store: EarlyBuyerMarkerStore?
    private let defaults: UserDefaults
    private let now: () -> Date
    private var isPublishing = false

    init(store: EarlyBuyerMarkerStore? = EarlyBuyerBridge.makeCloudStore(), defaults: UserDefaults = .standard,
         now: @escaping () -> Date = Date.init) {
        self.store = store
        self.defaults = defaults
        self.now = now
    }

    /// Whether this build can reach iCloud at all.
    var isAvailable: Bool { store != nil }

    /// A marker found earlier. Early-buyer status is permanent, so it is never cleared.
    var hasFoundMarker: Bool { defaults.bool(forKey: Key.found) }

    /// Mac: saves the marker once after an early purchase has been verified. A failed save
    /// (offline, no iCloud account) is retried on the next call. `force` writes it again for
    /// Restore Purchases, in case it was deleted from iCloud or the account changed.
    func publish(force: Bool = false) async {
        guard let store, !isPublishing, force || !defaults.bool(forKey: Key.saved) else { return }
        isPublishing = true
        defer { isPublishing = false }
        do {
            try await store.saveMarker()
            defaults.set(true, forKey: Key.saved)
        } catch {
            // Nothing to show: the Mac keeps everything regardless, and the next launch retries.
        }
    }

    /// iPhone and iPad: true once a marker has been found on this Apple Account.
    @discardableResult
    func check(force: Bool = false) async -> Bool {
        if hasFoundMarker { return true }
        guard let store else { return false }
        if !force, let last = defaults.object(forKey: Key.lastCheck) as? Date,
           now().timeIntervalSince(last) < Self.recheckInterval {
            return false
        }
        do {
            let found = try await store.markerExists()
            defaults.set(now(), forKey: Key.lastCheck)
            if found { defaults.set(true, forKey: Key.found) }
            return found
        } catch {
            // Offline or signed out: look again next time rather than waiting a day.
            return false
        }
    }

    nonisolated static func makeCloudStore() -> EarlyBuyerMarkerStore? {
        #if ARRAS_CLOUD_SYNC
        return CloudKitEarlyBuyerMarkerStore()
        #else
        return nil
        #endif
    }
}

#if ARRAS_CLOUD_SYNC
/// One `Entitlement` record named `early-buyer` in the default zone of the private database.
final class CloudKitEarlyBuyerMarkerStore: EarlyBuyerMarkerStore {
    static let recordType = "Entitlement"
    private let database: CKDatabase
    private let recordID = CKRecord.ID(recordName: "early-buyer")

    init(container: CKContainer = CKContainer(identifier: CloudKitSyncTransport.containerIdentifier)) {
        database = container.privateCloudDatabase
    }

    func markerExists() async throws -> Bool {
        do {
            _ = try await database.record(for: recordID)
            return true
        } catch let error as CKError where error.code == .unknownItem {
            return false
        }
    }

    func saveMarker() async throws {
        let record = CKRecord(recordType: Self.recordType, recordID: recordID)
        record["grantedAt"] = Date()
        record["source"] = "Mac"
        let result = try await database.modifyRecords(saving: [record], deleting: [], savePolicy: .allKeys)
        try CloudKitSyncTransport.requireSuccess(result.saveResults, for: [recordID])
    }
}
#endif
