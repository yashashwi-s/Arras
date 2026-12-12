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
    private static let enabledKey = "arras.sync.enabled"

    init(manager: PhotoManager, defaults: UserDefaults = .standard,
         transport: SyncTransport? = ArrasSyncAvailability.makeTransport()) {
        self.manager = manager
        self.defaults = defaults
        engine = transport.map { SyncEngine(transport: $0, defaults: defaults) }
        enabled = defaults.bool(forKey: Self.enabledKey)
        prints = Self.readIndex(in: Self.folder(for: manager))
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

    private static func readIndex(in folder: URL) -> [SyncedPrint] {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent("index.json")) else { return [] }
        return (try? JSONDecoder().decode([SyncedPrint].self, from: data)) ?? []
    }

    private func writeIndex() {
        do {
            try JSONEncoder().encode(prints).write(to: folder.appendingPathComponent("index.json"), options: .atomic)
        } catch {
            lastError = "The iPhone inbox couldn’t be saved: \(error.localizedDescription)"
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

    func syncSnapshot() -> [SyncedPrint] { prints }

    func syncImageURL(for id: UUID) -> URL? {
        let url = imageURL(for: id)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    @discardableResult
    func applySynced(_ print: SyncedPrint, imageURL incoming: URL?) -> Bool {
        let known = prints.contains { $0.id == print.id }
        if let incoming {
            let destination = imageURL(for: print.id)
            try? FileManager.default.removeItem(at: destination)
            do { try FileManager.default.moveItem(at: incoming, to: destination) } catch { return false }
        } else if !known {
            return false
        }
        if let index = prints.firstIndex(where: { $0.id == print.id }) { prints[index] = print }
        else { prints.insert(print, at: 0) }
        writeIndex()
        return true
    }

    func removeSynced(_ id: UUID) {
        prints.removeAll { $0.id == id }
        try? FileManager.default.removeItem(at: imageURL(for: id))
        writeIndex()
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
        do { try jpeg.write(to: imageURL(for: print.id), options: .atomic) } catch { return false }
        prints.insert(print, at: 0)
        writeIndex()
        return true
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

    /// Removes the photo from the inbox; the next sync removes it from every device.
    func removeEverywhere(_ id: UUID) { removeSynced(id) }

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
                Text("Sync between Mac, iPhone and iPad is part of Arras Pro.").foregroundStyle(.secondary)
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
            HStack {
                Text(statusText).font(.caption).foregroundStyle(.secondary)
                Spacer()
                if inbox.enabled && store.hasProAccess {
                    Button("Sync Now") { Task { await inbox.syncNow(allowed: true) } }
                        .disabled(inbox.status == .syncing)
                }
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20).frame(width: 520, height: 420)
        .task { await inbox.syncNow(allowed: store.hasProAccess) }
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
