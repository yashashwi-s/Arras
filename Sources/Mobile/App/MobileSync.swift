import Combine
import SwiftUI

// MARK: - Sync Controller

/// Turns iCloud sync on and off and decides when a pass runs: when the app becomes active
/// and shortly after a local edit. Sync is part of Arras Pro (on iPad, Pro with Reference).
@MainActor
final class MobileSyncController: ObservableObject {
    @Published var enabled: Bool {
        didSet {
            defaults.set(enabled, forKey: Self.enabledKey)
            // Forget shared history when turned off, so turning it back on merges instead of deleting.
            if !enabled { engine?.reset() }
        }
    }
    @Published private(set) var status: SyncEngine.Status = .off

    private let engine: SyncEngine?
    private let defaults: UserDefaults
    private var pending: Task<Void, Never>?
    private var forward: AnyCancellable?
    private static let enabledKey = "arras.sync.enabled"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        engine = ArrasSyncAvailability.makeTransport().map { SyncEngine(transport: $0, defaults: defaults) }
        enabled = defaults.bool(forKey: Self.enabledKey)
        forward = engine?.$status.sink { [weak self] in self?.status = $0 }
    }

    /// False in builds without the iCloud container; the Settings screen then hides sync.
    var isBuiltIn: Bool { engine != nil }

    /// Waits briefly so a burst of edits becomes one pass.
    func syncSoon(_ library: SyncLibrary, allowed: Bool) {
        pending?.cancel()
        pending = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            await self?.syncNow(library, allowed: allowed)
        }
    }

    func syncNow(_ library: SyncLibrary, allowed: Bool) async {
        guard enabled, allowed, let engine else { return }
        if let problem = await ArrasSyncAvailability.accountProblem() {
            engine.markUnavailable(problem)
            return
        }
        await engine.sync(library)
    }

    var statusText: String {
        switch status {
        case .off: return "Off"
        case .syncing: return "Syncing…"
        case .idle(let date?): return "Up to date · \(date.formatted(.relative(presentation: .named)))"
        case .idle(nil): return "Waiting to sync"
        case .unavailable(let reason), .failed(let reason): return reason
        }
    }
}

// MARK: - Settings

struct MobileSettings: View {
    @ObservedObject var store: MobileStore
    @ObservedObject var sync: MobileSyncController
    @ObservedObject var library: MobileLibrary
    @Environment(\.dismiss) private var dismiss
    @State private var paywall = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack {
                        Text(store.isPad ? "Arras Pro with Reference" : "Arras Pro")
                        Spacer()
                        Text(store.access.pro ? "Unlocked" : "Not purchased").foregroundStyle(.secondary)
                    }
                    if !store.access.pro || (!store.isPad && !store.access.reference) {
                        Button(store.access.pro ? "Add Reference…" : "Upgrade…") { paywall = true }
                    }
                    Button("Restore Purchases") { Task { await store.restore() } }
                        .disabled(store.isRestoring)
                } header: {
                    Text("Purchases")
                } footer: {
                    if let message = store.message {
                        Text(message)
                    } else if store.isEarlyBuyer {
                        Text("Everything is included because you bought Arras for Mac before it became free.")
                    } else if store.proIncludesReference {
                        Text("Reference is included because you bought Arras Pro before it was added.")
                    }
                }

                if sync.isBuiltIn {
                    Section {
                        Toggle("Sync with iCloud", isOn: $sync.enabled)
                            .disabled(!store.access.pro)
                        if sync.enabled && store.access.pro {
                            LabeledContent("Status", value: sync.statusText)
                            Button("Sync Now") { Task { await sync.syncNow(library, allowed: true) } }
                                .disabled(sync.status == .syncing)
                        }
                    } header: {
                        Text("iCloud")
                    } footer: {
                        Text(store.access.pro
                             ? "Photos, frames and notes stay in your own iCloud and appear on your other devices signed in to the same Apple Account."
                             : "Sync is part of \(store.isPad ? "Arras Pro with Reference" : "Arras Pro").")
                    }
                }

                Section("About") {
                    LabeledContent("Version", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")
                    Link("Privacy", destination: URL(string: "https://tryarras.tech/security")!)
                }
            }
            .navigationTitle("Settings").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .sheet(isPresented: $paywall) { MobilePaywall(store: store) }
        }
    }
}
