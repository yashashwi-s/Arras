import AppKit
import CryptoKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Model

/// A named set of references that float above other apps together. Boards hold widget IDs
/// rather than copies, so a reference keeps its crop, notes, grid and position wherever it
/// appears. Stored beside `photos.json` in its own file, so the widget library never depends
/// on boards decoding.
struct ReferenceBoard: Identifiable, Codable, Equatable {
    var id = UUID()
    var name: String
    var itemIDs: [UUID]
    var createdAt = Date()

    private enum CodingKeys: String, CodingKey { case id, name, itemIDs, createdAt }

    init(name: String, itemIDs: [UUID]) {
        self.name = name
        self.itemIDs = itemIDs
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "Board"
        itemIDs = try c.decodeIfPresent([UUID].self, forKey: .itemIDs) ?? []
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
    }
}

struct ReferenceBoardLibrary: Codable, Equatable {
    var boards: [ReferenceBoard] = []
    /// The board currently floating above apps, if any. Only one is out at a time.
    var shownBoardID: UUID?

    static let filename = "reference-boards.json"

    private enum CodingKeys: String, CodingKey { case boards, shownBoardID }

    init(boards: [ReferenceBoard] = [], shownBoardID: UUID? = nil) {
        self.boards = boards
        self.shownBoardID = shownBoardID
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        boards = try c.decodeIfPresent([ReferenceBoard].self, forKey: .boards) ?? []
        shownBoardID = try c.decodeIfPresent(UUID.self, forKey: .shownBoardID)
    }

    static func read(in directory: URL) -> ReferenceBoardLibrary {
        let url = directory.appendingPathComponent(filename)
        guard let data = try? Data(contentsOf: url) else { return ReferenceBoardLibrary() }
        if let library = try? JSONDecoder().decode(ReferenceBoardLibrary.self, from: data) { return library }
        // Keep a file that can't be read; the next save would otherwise replace it.
        try? data.write(to: directory.appendingPathComponent(
            "reference-boards.damaged-\(Int(Date().timeIntervalSince1970)).json"), options: .atomic)
        return ReferenceBoardLibrary()
    }

    func write(in directory: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(self).write(to: directory.appendingPathComponent(Self.filename), options: .atomic)
    }

    /// Drops widgets that no longer exist and boards left empty by that.
    mutating func prune(keeping existing: Set<UUID>) -> Bool {
        let before = self
        for index in boards.indices { boards[index].itemIDs.removeAll { !existing.contains($0) } }
        boards.removeAll { $0.itemIDs.isEmpty }
        if let shown = shownBoardID, !boards.contains(where: { $0.id == shown }) { shownBoardID = nil }
        return before != self
    }
}

// MARK: - PureRef Import

/// Pulls the pictures out of a PureRef `.pur` file. PureRef's format is private, but it keeps
/// each reference as an ordinary PNG or JPEG stream, so walking the bytes for complete,
/// decodable images recovers them. Layout, text notes and drawings are not imported.
enum PureRefImport {
    static let fileExtension = "pur"
    /// Anything smaller is a thumbnail or an icon, not a reference.
    static let minimumSide = 32

    static func images(in data: Data) -> [Data] {
        let bytes = [UInt8](data)
        var found: [Data] = []
        var seen = Set<String>()
        var index = 0
        while index < bytes.count - 8 {
            if let end = pngEnd(bytes, from: index) ?? jpegEnd(bytes, from: index) {
                let blob = Data(bytes[index..<end])
                if isUsable(blob), seen.insert(SHA256.hash(data: blob).description).inserted { found.append(blob) }
                index = end
            } else {
                index += 1
            }
        }
        return found
    }

    private static let pngSignature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]

    /// Follows PNG chunk lengths to the end of IEND; nil unless the stream is complete.
    private static func pngEnd(_ b: [UInt8], from start: Int) -> Int? {
        guard start + 8 <= b.count, Array(b[start..<start + 8]) == pngSignature else { return nil }
        var cursor = start + 8
        while cursor + 12 <= b.count {
            let length = Int(b[cursor]) << 24 | Int(b[cursor + 1]) << 16 | Int(b[cursor + 2]) << 8 | Int(b[cursor + 3])
            let type = String(bytes: b[cursor + 4..<cursor + 8], encoding: .ascii)
            let next = cursor + 12 + length
            guard length >= 0, next <= b.count else { return nil }
            if type == "IEND" { return next }
            cursor = next
        }
        return nil
    }

    /// Follows JPEG segments, then the scan data, to the end-of-image marker. Walking the
    /// segments (rather than searching for FF D9) skips EXIF thumbnails nested inside.
    private static func jpegEnd(_ b: [UInt8], from start: Int) -> Int? {
        guard start + 4 <= b.count, b[start] == 0xFF, b[start + 1] == 0xD8, b[start + 2] == 0xFF else { return nil }
        var cursor = start + 2
        while cursor + 2 <= b.count {
            guard b[cursor] == 0xFF else { return nil }
            let marker = b[cursor + 1]
            if marker == 0xFF { cursor += 1; continue }
            // The end marker has no length after it, so it may be the last two bytes.
            if marker == 0xD9 { return cursor + 2 }
            if marker == 0x01 || (0xD0...0xD7).contains(marker) { cursor += 2; continue }
            guard cursor + 4 <= b.count else { return nil }
            let length = Int(b[cursor + 2]) << 8 | Int(b[cursor + 3])
            guard length >= 2 else { return nil }
            cursor += 2 + length
            guard marker == 0xDA else { continue }
            // Entropy-coded data: FF is only meaningful when not followed by 00 or a restart.
            while cursor + 1 < b.count {
                if b[cursor] == 0xFF, b[cursor + 1] != 0x00, !(0xD0...0xD7).contains(b[cursor + 1]) { break }
                cursor += 1
            }
        }
        return nil
    }

    private static func isUsable(_ data: Data) -> Bool {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(source) > 0,
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = props[kCGImagePropertyPixelWidth] as? Int,
              let height = props[kCGImagePropertyPixelHeight] as? Int else { return false }
        return min(width, height) >= minimumSide
    }
}

// MARK: - Controller

@MainActor
final class ReferenceBoardController: ObservableObject {
    @Published private(set) var library: ReferenceBoardLibrary
    @Published var lastError: String?
    @Published private(set) var isImporting = false
    private let manager: PhotoManager

    static let maximumImport = 200

    init(manager: PhotoManager) {
        self.manager = manager
        library = ReferenceBoardLibrary.read(in: manager.storageDir)
        pruneMissing()
    }

    var boards: [ReferenceBoard] { library.boards }
    var shownBoardID: UUID? { library.shownBoardID }

    func board(_ id: UUID?) -> ReferenceBoard? { library.boards.first { $0.id == id } }

    func items(in board: ReferenceBoard) -> [PhotoItem] {
        board.itemIDs.compactMap { id in manager.photos.first { $0.id == id } }
    }

    /// Forgets references that are gone for good. A saved setup, the previous desktop and
    /// recently removed widgets can all bring one back, so those still count.
    func pruneMissing() {
        guard let setups = try? DesktopSetupLibrary.read(in: manager.storageDir) else { return }
        let retained = setups.retainedPhotos.map(\.id)
        if library.prune(keeping: Set(manager.photos.map(\.id)).union(retained)) { save() }
    }

    // MARK: Editing

    @discardableResult
    func createBoard(named name: String, with ids: [UUID]) -> ReferenceBoard? {
        guard !ids.isEmpty else { return nil }
        let board = ReferenceBoard(name: uniqueName(name), itemIDs: ids)
        library.boards.append(board)
        save()
        return board
    }

    func rename(_ id: UUID, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let index = library.boards.firstIndex(where: { $0.id == id }) else { return }
        library.boards[index].name = trimmed
        save()
    }

    func add(_ itemID: UUID, to boardID: UUID) {
        guard let index = library.boards.firstIndex(where: { $0.id == boardID }),
              !library.boards[index].itemIDs.contains(itemID) else { return }
        library.boards[index].itemIDs.append(itemID)
        save()
    }

    func remove(_ itemID: UUID, from boardID: UUID) {
        guard let index = library.boards.firstIndex(where: { $0.id == boardID }) else { return }
        library.boards[index].itemIDs.removeAll { $0 == itemID }
        if library.boards[index].itemIDs.isEmpty { delete(boardID); return }
        save()
    }

    /// Deletes the board only; its references stay in the library.
    func delete(_ id: UUID) {
        library.boards.removeAll { $0.id == id }
        if library.shownBoardID == id { library.shownBoardID = nil }
        save()
    }

    // MARK: Showing

    /// Floats every reference on the board above other apps and puts the previous board away.
    func show(_ id: UUID) {
        guard let board = board(id) else { return }
        if let previous = self.board(library.shownBoardID), previous.id != id {
            let keep = Set(board.itemIDs)
            manager.setPhotosVisible(Set(previous.itemIDs).subtracting(keep), false)
        }
        for item in items(in: board) where item.depth != .floating && item.collageParentID == nil {
            manager.setDepth(item.id, .floating)
        }
        manager.setPhotosVisible(Set(board.itemIDs), true)
        library.shownBoardID = id
        save()
    }

    /// Hides the board's references. They stay in the library and on the board.
    func putAway(_ id: UUID) {
        guard let board = board(id) else { return }
        manager.setPhotosVisible(Set(board.itemIDs), false)
        if library.shownBoardID == id { library.shownBoardID = nil }
        save()
    }

    // MARK: Importing

    /// Imports images, folders of images and PureRef files as one new board, and returns it.
    func importBoard(from urls: [URL], name: String? = nil) async -> ReferenceBoard? {
        guard !isImporting else { return nil }
        isImporting = true
        defer { isImporting = false }
        lastError = nil

        let (files, pureRefImages, pureRefFailures) = await Task.detached(priority: .userInitiated) {
            Self.collect(urls)
        }.value

        let before = Set(manager.photos.map(\.id))
        if !files.isEmpty { await manager.importPhotos(urls: Array(files.prefix(Self.maximumImport))) }
        if !pureRefImages.isEmpty {
            let room = max(0, Self.maximumImport - files.count)
            await manager.importPhotos(data: Array(pureRefImages.prefix(room)))
        }
        let added = manager.photos.map(\.id).filter { !before.contains($0) }

        guard !added.isEmpty else {
            lastError = pureRefFailures.isEmpty
                ? "None of those files could be added as references."
                : "No pictures were found in \(pureRefFailures.joined(separator: ", "))."
            return nil
        }
        if !pureRefFailures.isEmpty {
            lastError = "No pictures were found in \(pureRefFailures.joined(separator: ", "))."
        }
        let title = name ?? Self.suggestedName(for: urls)
        return createBoard(named: title, with: added)
    }

    nonisolated static func suggestedName(for urls: [URL]) -> String {
        guard urls.count == 1, let url = urls.first else { return "New Board" }
        return url.deletingPathExtension().lastPathComponent
    }

    /// Expands folders (two levels deep) and reads PureRef files off the main actor.
    nonisolated static func collect(_ urls: [URL]) -> (files: [URL], pureRef: [Data], emptyPureRef: [String]) {
        var files: [URL] = []
        var pureRef: [Data] = []
        var empty: [String] = []
        func visit(_ url: URL, depth: Int) {
            guard files.count + pureRef.count < maximumImport else { return }
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
            if values?.isDirectory == true, values?.isPackage != true {
                guard depth < 2, let children = try? FileManager.default.contentsOfDirectory(
                    at: url, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]
                ) else { return }
                for child in children.sorted(by: { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }) {
                    visit(child, depth: depth + 1)
                }
            } else if url.pathExtension.lowercased() == PureRefImport.fileExtension {
                let images = (try? Data(contentsOf: url, options: .mappedIfSafe)).map(PureRefImport.images(in:)) ?? []
                if images.isEmpty { empty.append(url.lastPathComponent) } else { pureRef.append(contentsOf: images) }
            } else if PhotoImportPolicy.isImportable(url), !PhotoImportPolicy.isVideo(url) {
                files.append(url)
            }
        }
        for url in urls { visit(url, depth: 0) }
        return (files, pureRef, empty)
    }

    // MARK: Helpers

    private func uniqueName(_ proposed: String) -> String {
        let base = proposed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "New Board" : proposed
        let names = Set(library.boards.map(\.name))
        guard names.contains(base) else { return base }
        var n = 2
        while names.contains("\(base) \(n)") { n += 1 }
        return "\(base) \(n)"
    }

    private func save() {
        do { try library.write(in: manager.storageDir) }
        catch { lastError = "Reference boards couldn’t be saved: \(error.localizedDescription)" }
    }
}

// MARK: - Board Bar

/// The board picker shown at the top of the Reference tab in the App Store edition.
struct ReferenceBoardBar: View {
    @ObservedObject var controller: ReferenceBoardController
    @ObservedObject var store: ArrasProStore
    @Binding var selection: UUID?
    @State private var renaming: ReferenceBoard?
    @State private var newName = ""
    @State private var deleting: ReferenceBoard?
    @State private var offeringReference = false

    var body: some View {
        HStack(spacing: 8) {
            Picker("Board", selection: $selection) {
                Text("All References").tag(UUID?.none)
                if !controller.boards.isEmpty { Divider() }
                ForEach(controller.boards) { board in
                    Text("\(board.name) (\(controller.items(in: board).count))").tag(UUID?.some(board.id))
                }
            }
            .labelsHidden().fixedSize()
            .accessibilityLabel("Reference board")

            if let board = controller.board(selection) {
                if controller.shownBoardID == board.id {
                    Button { controller.putAway(board.id) } label: { Label("Put Away", systemImage: "eye.slash") }
                        .help("Hide this board’s references")
                } else {
                    Button { gated { controller.show(board.id) } } label: { Label("Float Board", systemImage: "macwindow.on.rectangle") }
                        .help("Float every reference on this board above other apps")
                }
                Menu {
                    Button("Rename…") { newName = board.name; renaming = board }
                    Button("Delete Board…", role: .destructive) { deleting = board }
                } label: { Image(systemName: "ellipsis.circle") }
                    .menuStyle(.borderlessButton).fixedSize()
                    .accessibilityLabel("Board options")
            }
            Spacer()
            if controller.isImporting { ProgressView().controlSize(.small) }
            Button { gated(importBoard) } label: { Label("New Board…", systemImage: "plus.rectangle.on.rectangle") }
                .help("Make a board from images, a folder or a PureRef file")
                .disabled(controller.isImporting)
        }
        .controlSize(.small)
        .alert("Rename Board", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $newName)
            Button("Rename") { if let board = renaming { controller.rename(board.id, to: newName) } }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog("Delete this board?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            presenting: deleting) { board in
            Button("Delete \(board.name)", role: .destructive) {
                controller.delete(board.id)
                if selection == board.id { selection = nil }
            }
        } message: { _ in
            Text("Its references stay in your library.")
        }
        .alert("Reference Boards", isPresented: Binding(get: { controller.lastError != nil }, set: { if !$0 { controller.lastError = nil } })) {
            Button("OK") {}
        } message: {
            Text(controller.lastError ?? "")
        }
        .sheet(isPresented: $offeringReference) { ReferenceUpgradeSheet(store: store) }
    }

    private func gated(_ action: @escaping () -> Void) {
        if store.hasReferenceAccess { action() } else { offeringReference = true }
    }

    private func importBoard() {
        let panel = NSOpenPanel()
        panel.title = "New Reference Board"
        panel.message = "Choose images, a folder of images, or a PureRef file."
        panel.prompt = "Make Board"
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        var types = PhotoManager.importableTypes
        if let pur = UTType(filenameExtension: PureRefImport.fileExtension) { types.append(pur) }
        types.append(.folder)
        panel.allowedContentTypes = types
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        let urls = panel.urls
        Task { @MainActor in
            let scoped = urls.filter { $0.startAccessingSecurityScopedResource() }
            defer { scoped.forEach { $0.stopAccessingSecurityScopedResource() } }
            if let board = await controller.importBoard(from: urls) { selection = board.id }
        }
    }
}

// MARK: - Reference Upgrade

/// Offers Pro with Reference, or the upgrade to people who already own Arras Pro.
struct ReferenceUpgradeSheet: View {
    @ObservedObject var store: ArrasProStore
    @Environment(\.dismiss) private var dismiss
    @State private var busy = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 8) {
                Text("Arras Pro with Reference").font(.headline).accessibilityAddTraits(.isHeader)
                Spacer()
            }
            // The list scrolls so the sheet fits small displays; the price and buttons stay put.
            ScrollView {
                ReferenceOfferSummary(store: store).padding(.trailing, 6)
            }
            .frame(height: min(470, Constants.editorHeight(470)))
            PriceLoadingRow(store: store)
            if let error = store.errorMessage {
                Label(error, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.secondary)
            } else if let status = store.statusMessage {
                Text(status).font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Button("Restore Purchases") {
                    busy = true
                    Task { await store.restorePurchases(); busy = false }
                }
                .disabled(busy || store.isPurchasing)
                Spacer()
                Button(store.hasReferenceAccess ? "Done" : "Not Now") { dismiss() }.keyboardShortcut(.cancelAction)
                if !store.hasReferenceAccess {
                    Button {
                        busy = true
                        Task {
                            if await store.purchaseReference() == .purchased { dismiss() }
                            busy = false
                        }
                    } label: {
                        Text(store.referenceOfferTitle)
                    }
                    .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                    .disabled(busy || store.isPurchasing || !store.canBuy(store.referenceOfferProductID))
                }
            }
        }
        .padding(20).frame(width: 500)
        .task {
            guard ProcessInfo.processInfo.environment["ARRAS_UNIT_TESTING"] != "1" else { return }
            await store.loadProducts()
        }
    }
}

/// What the Reference tier adds, shared by the Reference sheet and the Pro sheet.
struct ReferenceOfferSummary: View {
    @ObservedObject var store: ArrasProStore

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("For artists and designers").font(.subheadline.weight(.semibold)).accessibilityAddTraits(.isHeader)
                Text("Everything in Arras Pro, plus the tools for working from references on Mac and iPad.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            group("Artist tools") {
                row("macwindow.on.rectangle", "Study Window", "A large floating window with every study tool, beside the app you draw or paint in.")
                row("circle.lefthalf.filled", "Values, color and proportion", "Three to five value groups, a color picker that reads hex and value, square and diagonal grids, and lengths measured against a unit such as a head.")
                row("timer", "Drawing classes", "Sessions that build from 30-second gestures to long poses, with grayscale, mirror and a chime.")
                row("rectangle.stack", "Reference boards", "Keep references in named boards and float a whole board above the app you draw or design in.")
                row("square.and.arrow.down", "PureRef import", "Bring the pictures from a .pur file, or a folder, into a new board.")
            }
            Text("Grid, grayscale, notan, squint, palette, measuring, timed drawing, crop and notes stay free for everyone.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            group("Arras on iPad") {
                row("ipad.landscape", "Everything on iPad", "Reference with the same study tools, Photo Frame, every Pro look and iCloud sync, with this one purchase.")
            }
            group("Everything in Arras Pro") {
                row("star.square.on.square", "On Mac and iPhone", "Decorations, Film Lab, hanging frames, frame materials, Googly Eyes styles, cutout stickers, back-of-photo notes, setup switching, Pro looks and Photo Frame on iPhone, and iCloud sync.")
            }
            Text(caption).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var caption: String {
        if store.proIncludesReference {
            return "Included with your Arras Pro, because you bought it before Reference was added."
        }
        if store.hasReferenceAccess { return "Reference is unlocked for this Apple Account." }
        if store.referenceOfferIsUpgrade {
            return "You already own Arras Pro, so you only pay to add Reference. The upgrade works together with your Arras Pro purchase. One-time purchase, no subscription."
        }
        if store.referenceOfferProductID == ArrasTier.proProductID {
            return "You have the Reference upgrade. It works together with Arras Pro, which isn’t on this Apple Account."
        }
        return "One-time purchase, no subscription. Works on Mac, iPhone and iPad with the same Apple Account."
    }

    private func group(_ title: String, @ViewBuilder _ rows: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title.uppercased()).font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader)
            rows()
        }
    }

    private func row(_ icon: String, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon).foregroundStyle(Color.accentColor).frame(width: 18).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 12, weight: .semibold))
                Text(detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }
}
