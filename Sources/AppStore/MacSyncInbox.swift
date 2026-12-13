import AppKit
import SwiftUI

// MARK: - Inbox

/// The Mac's side of iCloud sync. Photos from iPhone and iPad land here rather than on the
/// desktop, because a phone photo has no desktop position; the person chooses which ones
/// to add. Sending a widget to iPhone and iPad puts a copy here, and sync uploads it.
/// Stored in `Synced/` beside `photos.json`.
@MainActor
final class MacSyncInbox: ObservableObject, SyncLibrary {
    @Published private(set) var prints: [SyncedPrint] = []
    @Published var enabled: Bool {
        didSet {
            defaults.set(enabled, forKey: Self.enabledKey)
            if !enabled { engine?.reset() }
        }
    }
    @Published private(set) var status: SyncEngine.Status = .off
    @Published var lastError: String?

    private let manager: PhotoManager
    private let defaults: UserDefaults
    private let engine: SyncEngine?
    private var statusTask: Task<Void, Never>?
    private let index: SyncIndexFile<SyncedPrint>
    private var health: SyncLibraryHealth
    private static let enabledKey = "arras.sync.enabled"

    init(manager: PhotoManager, defaults: UserDefaults = .standard,
         transport: SyncTransport? = ArrasSyncAvailability.makeTransport()) {
        self.manager = manager
        self.defaults = defaults
        engine = transport.map { SyncEngine(transport: $0, defaults: defaults) }
        enabled = defaults.bool(forKey: Self.enabledKey)
        index = SyncIndexFile(url: Self.folder(for: manager).appendingPathComponent("index.json"))
        let loaded = index.load()
        health = loaded.health
        prints = loaded.items
        statusTask = Task { [weak self] in
            guard let engine = self?.engine else { return }
            for await status in engine.$status.values { self?.status = status }
        }
    }

    deinit { statusTask?.cancel() }

    var isBuiltIn: Bool { engine != nil }

    private static var instances: [ObjectIdentifier: MacSyncInbox] = [:]

    /// One inbox per library, shared by the window, Quick Controls and app activation.
    static func shared(for manager: PhotoManager) -> MacSyncInbox {
        if let existing = instances[ObjectIdentifier(manager)] { return existing }
        let inbox = MacSyncInbox(manager: manager)
        instances[ObjectIdentifier(manager)] = inbox
        return inbox
    }

    private var folder: URL { Self.folder(for: manager) }

    private static func folder(for manager: PhotoManager) -> URL {
        let url = manager.storageDir.appendingPathComponent("Synced", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Saves `updated` first and shows it only once it is on disk, so memory never claims
    /// something a relaunch would lose.
    private func commit(_ updated: [SyncedPrint]) -> Bool {
        guard syncHealth() != .unreadable else {
            lastError = "Arras couldn’t read the list of photos from your iPhone and iPad. Reopen Arras to try again."
            return false
        }
        do {
            _ = folder // Recreated if it went away while the app was open.
            try index.save(updated)
            prints = updated
            return true
        } catch {
            lastError = "Photos from your iPhone and iPad couldn’t be saved: \(error.localizedDescription)"
            return false
        }
    }

    func imageURL(for id: UUID) -> URL { folder.appendingPathComponent(id.uuidString + ".jpg") }

    func thumbnail(for id: UUID) -> NSImage? { NSImage(contentsOf: imageURL(for: id)) }

    // MARK: Syncing

    func syncNow(allowed: Bool) async {
        guard enabled, allowed, let engine else { return }
        if let problem = await ArrasSyncAvailability.accountProblem() { engine.markUnavailable(problem); return }
        await engine.sync(self)
    }

    /// Agrees to copy this Mac's shared photos into the iCloud account now signed in.
    func mergeWithCurrentAccount() async {
        engine?.approveAccountChange()
        await syncNow(allowed: true)
    }

    func syncHealth() -> SyncLibraryHealth {
        if health == .unreadable {
            let loaded = index.load()
            health = loaded.health
            if health != .unreadable { prints = loaded.items }
        }
        return health
    }

    func syncDidRecover() {
        guard health == .rebuilt else { return }
        health = .ready
        index.clearRebuilt()
    }

    func syncSnapshot() -> [SyncedPrint] { prints }

    func syncImageURL(for id: UUID) -> URL? {
        let url = imageURL(for: id)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    @discardableResult
    func applySynced(_ print: SyncedPrint, imageURL incoming: URL?) -> Bool {
        let position = prints.firstIndex { $0.id == print.id }
        let destination = imageURL(for: print.id)
        if let incoming {
            try? FileManager.default.removeItem(at: destination)
            do { try FileManager.default.moveItem(at: incoming, to: destination) } catch { return false }
        } else if position == nil {
            return false
        }
        var updated = prints
        if let position { updated[position] = print } else { updated.insert(print, at: 0) }
        guard commit(updated) else {
            if position == nil { try? FileManager.default.removeItem(at: destination) }
            return false
        }
        return true
    }

    @discardableResult
    func removeSynced(_ id: UUID) -> Bool {
        guard commit(prints.filter { $0.id != id }) else { return false }
        // Only after the list is saved: a listed photo must always have its file.
        try? FileManager.default.removeItem(at: imageURL(for: id))
        return true
    }

    // MARK: Actions

    /// Copies a still widget's photo, name and back note into the inbox for the next sync.
    @discardableResult
    func send(_ item: PhotoItem) -> Bool {
        guard item.media.kind == .still, item.desktopCollage == nil else { return false }
        let source = manager.storageDir.appendingPathComponent(item.filename)
        guard let image = NSImage(contentsOf: source), let jpeg = Self.jpeg(image) else { return false }
        let note = item.backNote
        let print = SyncedPrint(name: manager.label(for: item), note: note?.text ?? "",
                                location: [note?.locationLabel, note?.dateLabel].compactMap { $0 }.filter { !$0.isEmpty }
                                    .joined(separator: ", "),
                                origin: "Mac")
        let file = imageURL(for: print.id)
        do { try jpeg.write(to: file, options: .atomic) } catch {
            lastError = "That photo couldn’t be copied: \(error.localizedDescription)"
            return false
        }
        guard commit([print] + prints) else {
            try? FileManager.default.removeItem(at: file)
            return false
        }
        return true
    }

    /// Sends a widget's photo and says so when it can't go anywhere yet.
    func sendAndSync(_ item: PhotoItem) {
        guard send(item) else {
            AppDialog.inform(title: "Couldn’t Send This Photo",
                             message: lastError ?? "Only still photos can be sent to iPhone and iPad.")
            lastError = nil
            return
        }
        guard enabled else {
            let alert = AppDialog.make(
                title: "Turn On iCloud Sync?",
                message: "The photo is ready to send. Arras uses your private iCloud to bring it to Arras on your iPhone and iPad.",
                actions: [.init(title: "Turn On Sync"), .init(title: "Not Now", role: .cancel)])
            if alert.runModal() == .alertFirstButtonReturn {
                enabled = true
                Task { await syncNow(allowed: true) }
            }
            return
        }
        Task { await syncNow(allowed: true) }
    }

    /// Adds an inbox photo to the desktop as a widget, carrying its name and note across.
    func addToDesktop(_ id: UUID, backNotesAllowed: Bool) async {
        guard let print = prints.first(where: { $0.id == id }) else { return }
        let before = Set(manager.photos.map(\.id))
        await manager.importPhotos(urls: [imageURL(for: id)])
        guard let added = manager.photos.first(where: { !before.contains($0.id) }) else {
            lastError = "That photo couldn’t be added to the desktop."
            return
        }
        manager.renamePhoto(added.id, to: print.name)
        if backNotesAllowed, !print.note.isEmpty || !print.location.isEmpty {
            manager.setBackNote(added.id, PhotoBackNote(text: print.note, locationLabel: print.location))
        }
    }

    /// Removes the photo from the inbox and, right away when possible, from every device.
    func removeEverywhere(_ id: UUID) {
        guard removeSynced(id) else { return }
        Task { await syncNow(allowed: true) }
    }

    private static func jpeg(_ image: NSImage, maxPixel: CGFloat = 2048) -> Data? {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let scale = min(1, maxPixel / CGFloat(max(cg.width, cg.height)))
        let rep: NSBitmapImageRep
        if scale < 1 {
            let size = NSSize(width: CGFloat(cg.width) * scale, height: CGFloat(cg.height) * scale)
            guard let resized = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height),
                                                 bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                 colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: resized)
            NSImage(cgImage: cg, size: size).draw(in: NSRect(origin: .zero, size: size))
            NSGraphicsContext.restoreGraphicsState()
            rep = resized
        } else {
            rep = NSBitmapImageRep(cgImage: cg)
        }
        return rep.representation(using: .jpeg, properties: [.compressionFactor: 0.88])
    }
}

// MARK: - Inbox View

/// "iPhone & iPad" sheet: photos synced from other devices, ready to add to the desktop.
struct MacSyncInboxView: View {
    @ObservedObject var inbox: MacSyncInbox
    @ObservedObject var store: ArrasProStore
    @Environment(\.dismiss) private var dismiss
    @State private var removing: SyncedPrint?
    @State private var upgrading = false
    @State private var merging = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("iPhone & iPad").font(.headline)
                Spacer()
                if store.hasProAccess {
                    Toggle("Sync with iCloud", isOn: $inbox.enabled).toggleStyle(.switch).controlSize(.small)
                }
            }
            if !store.hasProAccess {
                Text("Sync between Mac and iPhone is part of Arras Pro. Syncing with iPad needs Arras Pro with Reference.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Button("Unlock Pro…") { upgrading = true }
            } else if !inbox.enabled {
                Text("Turn on sync to see photos from Arras on your iPhone and iPad, and to send widgets to them.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else if inbox.prints.isEmpty {
                ContentUnavailableView("Nothing here yet", systemImage: "iphone",
                                       description: Text("Photos you add in Arras on iPhone or iPad appear here."))
                    .frame(maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), spacing: 12)], spacing: 12) {
                        ForEach(inbox.prints) { print in tile(print) }
                    }
                }
            }
            if let error = inbox.lastError {
                Label(error, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Text(statusText).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                if inbox.enabled && store.hasProAccess && inbox.status == .accountChanged {
                    Button("Merge Photos…") { merging = true }
                } else if inbox.enabled && store.hasProAccess {
                    Button("Sync Now") { Task { await inbox.syncNow(allowed: true) } }
                        .disabled(inbox.status == .syncing)
                }
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20).frame(width: 520, height: 420)
        .task { await inbox.syncNow(allowed: store.hasProAccess) }
        .onChange(of: inbox.enabled) { _, on in
            if on { Task { await inbox.syncNow(allowed: store.hasProAccess) } }
        }
        .confirmationDialog("Merge with this iCloud account?", isPresented: $merging) {
            Button("Merge Photos") { Task { await inbox.mergeWithCurrentAccount() } }
        } message: {
            Text("The photos shared from this Mac are copied to the iCloud account you’re signed in to now, and its photos appear here. To keep them apart, turn off Sync with iCloud instead.")
        }
        .confirmationDialog("Remove from all devices?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                            presenting: removing) { print in
            Button("Remove \(print.name)", role: .destructive) { inbox.removeEverywhere(print.id) }
        } message: { _ in
            Text("It’s removed from Arras on your iPhone and iPad too. Widgets already on this desktop stay.")
        }
        .sheet(isPresented: $upgrading) { ProUpgradeSheet(feature: .backNotes, store: store) }
    }

    private var statusText: String {
        switch inbox.status {
        case .off: return inbox.enabled ? "Waiting to sync" : "Sync is off"
        case .syncing: return "Syncing…"
        case .idle(let date?): return "Up to date · \(date.formatted(.relative(presentation: .named)))"
        case .idle(nil): return "Waiting to sync"
        case .accountChanged: return "Paused: this Mac is signed in to a different iCloud account."
        case .unavailable(let reason), .failed(let reason): return reason
        }
    }

    private func tile(_ print: SyncedPrint) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Group {
                if let image = inbox.thumbnail(for: print.id) {
                    Image(nsImage: image).resizable().scaledToFill()
                } else {
                    Color.secondary.opacity(0.15)
                }
            }
            .frame(height: 96).frame(maxWidth: .infinity).clipShape(.rect(cornerRadius: 8))
            .contentShape(Rectangle())
            Text(print.name).font(.caption.weight(.semibold)).lineLimit(1)
            Text("From \(print.origin)").font(.caption2).foregroundStyle(.secondary)
        }
        .contextMenu {
            Button("Add to Desktop") {
                Task { await inbox.addToDesktop(print.id, backNotesAllowed: store.hasAccess(to: .feature(.backNotes))) }
            }
            Button("Remove from All Devices…", role: .destructive) { removing = print }
        }
        .onTapGesture(count: 2) {
            Task { await inbox.addToDesktop(print.id, backNotesAllowed: store.hasAccess(to: .feature(.backNotes))) }
        }
        .help("Double-click to add to the desktop")
    }
}
