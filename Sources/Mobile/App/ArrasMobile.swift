import PhotosUI
import StoreKit
import SwiftUI
import WidgetKit

@main
struct ArrasMobile: App {
    @StateObject private var library = MobileLibrary()
    @StateObject private var store = MobileStore.shared
    @StateObject private var sync = MobileSyncController()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            MobileWorkspace(library: library, store: store, sync: sync)
                .task {
                    store.start()
                    library.onLocalChange = { [weak sync, weak library, weak store] in
                        guard let sync, let library, let store else { return }
                        sync.syncSoon(library, allowed: store.access.pro)
                    }
                }
                .onChange(of: phase) { _, phase in
                    if phase == .active { Task { await sync.syncNow(library, allowed: store.access.pro) } }
                }
        }
    }
}

// MARK: - Library

/// The iPhone and iPad library. Every change is written to the shared container straight
/// away and the widgets are asked to reload, so the Home Screen never shows a stale photo.
@MainActor
final class MobileLibrary: ObservableObject {
    @Published private(set) var prints: [MobilePrint] = []
    @Published var saveFailed = false
    /// Called after an edit made on this device, so sync can follow it.
    var onLocalChange: (() -> Void)?

    init() {
        prints = MobileLibraryStore.readIndex().map { print in
            var loaded = print
            let url = MobileLibraryStore.directory.appendingPathComponent(print.imageFile)
            loaded.image = UIImage(contentsOfFile: url.path) ?? UIImage()
            return loaded
        }
    }

    /// Imports picked photos and returns the new prints, newest first.
    func add(_ payloads: [Data]) -> [MobilePrint] {
        var added: [MobilePrint] = []
        for data in payloads {
            guard let stored = MobileLibraryStore.storeImage(data) else { continue }
            let name = "Photo \(prints.count + added.count + 1)"
            var print = MobilePrint(name: name, imageFile: stored.file, image: stored.image)
            print.origin = MobilePrint.thisDevice
            added.append(print)
        }
        guard !added.isEmpty else { return [] }
        prints.insert(contentsOf: added, at: 0)
        persist()
        return added
    }

    /// Four prints that each show something different: an instant print with a note on the
    /// back, a full-bleed landscape, a gallery mat, and a Pro wood frame. Every one has
    /// hand-picked square and wide crops, so they look right in every widget size.
    func addExamples() {
        let added = Self.examples.compactMap { example -> MobilePrint? in
            guard let image = UIImage(named: example.asset), let stored = MobileLibraryStore.storeImage(image) else { return nil }
            var print = MobilePrint(name: example.name, imageFile: stored.file, look: example.look, image: stored.image)
            print.framing = example.framing
            print.mat = example.mat
            print.location = example.location
            print.note = example.note
            print.origin = MobilePrint.thisDevice
            return print
        }
        prints.insert(contentsOf: added, at: 0)
        persist()
    }

    struct Example {
        let asset: String
        let name: String
        let look: MobilePrint.Look
        var mat: CGFloat = 0
        let framing: PrintFraming
        let location: String
        let note: String
    }

    static let examples: [Example] = [
        Example(asset: "StarterPetPortrait", name: "Biscuit", look: .instant,
                framing: PrintFraming(square: PrintCrop(x: 0.5, y: 0.5, zoom: 1.35), wide: PrintCrop(x: 0.5, y: 0.42, zoom: 1.2)),
                location: "Home · Spring 2026",
                note: "Ten weeks old. Fell asleep on the doormat before we got the lead off."),
        Example(asset: "StarterCoast", name: "Coast road", look: .plain,
                framing: PrintFraming(square: PrintCrop(x: 0.34, y: 0.5), wide: PrintCrop(x: 0.5, y: 0.56, zoom: 1.1)),
                location: "Along the coast · August",
                note: "We stopped at every bend. This was the one with the lemon stall."),
        Example(asset: "StarterBotanical", name: "In bloom", look: .gallery, mat: 4,
                framing: PrintFraming(square: PrintCrop(x: 0.5, y: 0.4), wide: PrintCrop(x: 0.5, y: 0.34)),
                location: "Kitchen windowsill · May",
                note: "Eucalyptus from the Saturday market. The whole flat smelled of it."),
        Example(asset: "StarterArchitecture", name: "Courtyard", look: .walnut,
                framing: PrintFraming(square: PrintCrop(x: 0.38, y: 0.5), wide: PrintCrop(x: 0.5, y: 0.5)),
                location: "Late afternoon",
                note: "The light came through the arch for about ten minutes."),
    ]

    func update(_ print: MobilePrint) {
        guard let index = prints.firstIndex(where: { $0.id == print.id }) else { return }
        var updated = print
        updated.image = prints[index].image
        guard updated != prints[index] else { return }
        updated.modifiedAt = Date()
        prints[index] = updated
        persist()
    }

    func remove(_ id: UUID) {
        guard let index = prints.firstIndex(where: { $0.id == id }) else { return }
        let removed = prints.remove(at: index)
        persist()
        MobileLibraryStore.removeImage(removed.imageFile)
    }

    private func persist(local: Bool = true) {
        do {
            try MobileLibraryStore.writeIndex(prints)
            WidgetCenter.shared.reloadAllTimelines()
            if local { onLocalChange?() }
        } catch {
            saveFailed = true
        }
    }

    // MARK: Sync

    func syncSnapshot() -> [SyncedPrint] {
        prints.map { p in
            SyncedPrint(id: p.id, name: p.name, look: p.look.rawValue, note: p.note, location: p.location,
                        corners: Double(p.corners), mat: Double(p.mat), border: Double(p.border),
                        shadow: p.shadow, fill: p.fill, framing: p.framing, addedAt: p.addedAt, modifiedAt: p.modifiedAt,
                        origin: p.origin.isEmpty ? MobilePrint.thisDevice : p.origin)
        }
    }

    func syncImageURL(for id: UUID) -> URL? {
        guard let print = prints.first(where: { $0.id == id }) else { return nil }
        let url = MobileLibraryStore.directory.appendingPathComponent(print.imageFile)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    @discardableResult
    func applySynced(_ synced: SyncedPrint, imageURL: URL?) -> Bool {
        let index = prints.firstIndex { $0.id == synced.id }
        var print: MobilePrint
        if let index {
            print = prints[index]
        } else {
            guard let imageURL, let data = try? Data(contentsOf: imageURL),
                  let stored = MobileLibraryStore.storeImage(data) else {
                if let imageURL { try? FileManager.default.removeItem(at: imageURL) }
                return false
            }
            print = MobilePrint(name: synced.name, imageFile: stored.file, image: stored.image)
            print.id = synced.id
        }
        if let imageURL { try? FileManager.default.removeItem(at: imageURL) }
        print.name = synced.name
        print.look = MobilePrint.Look(rawValue: synced.look) ?? .plain
        print.note = synced.note
        print.location = synced.location
        print.corners = CGFloat(synced.corners)
        print.mat = CGFloat(synced.mat)
        print.border = CGFloat(synced.border)
        print.shadow = synced.shadow
        print.fill = synced.fill
        print.framing = synced.framing
        print.addedAt = synced.addedAt
        print.modifiedAt = synced.modifiedAt
        print.origin = synced.origin
        if let index { prints[index] = print } else {
            // Newest first, like photos added on this device.
            let position = prints.firstIndex { $0.addedAt < synced.addedAt } ?? prints.endIndex
            prints.insert(print, at: position)
        }
        persist(local: false)
        return true
    }

    func removeSynced(_ id: UUID) {
        guard let index = prints.firstIndex(where: { $0.id == id }) else { return }
        let removed = prints.remove(at: index)
        persist(local: false)
        MobileLibraryStore.removeImage(removed.imageFile)
    }
}

extension MobileLibrary: SyncLibrary {}

// MARK: - Workspace

private struct MobileWorkspace: View {
    @ObservedObject var library: MobileLibrary
    @ObservedObject var store: MobileStore
    @ObservedObject var sync: MobileSyncController
    @Environment(\.requestReview) private var requestReview
    @State private var paywall = false
    @State private var settings = false
    @State private var picking: [PhotosPickerItem] = []
    @State private var editing: EditRequest?
    @State private var removing: MobilePrint?
    @State private var importing = false
    @State private var failed = false
    @State private var practice = false
    @State private var chosenID: UUID?
    @State private var tab = 0
    private var photos: [MobilePrint] { library.prints }
    private var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }
    private var chosen: MobilePrint? { photos.first { $0.id == chosenID } ?? photos.first }

    var body: some View {
        TabView(selection: $tab) {
            libraryTab.tabItem { Label("Library", systemImage: "photo.on.rectangle") }.tag(0)
            WidgetStudio(photos: photos, chosenID: $chosenID) { print, shape in
                editing = EditRequest(print: print, shape: shape)
            }
                .tabItem { Label("Widgets", systemImage: "square.grid.2x2") }.tag(1)
            PhotoFrameSetup(photos: photos, unlocked: store.access.pro, tierName: store.tierName) { paywall = true }
                .tabItem { Label("Frame", systemImage: "play.rectangle") }.tag(2)
            if isPad {
                referenceTab.tabItem { Label("Reference", systemImage: "pencil.and.ruler") }.tag(3)
            }
        }
        .sheet(item: $editing) { request in
            PrintEditor(photo: request.print, store: store, shape: request.shape) { library.update($0) }
        }
        .sheet(isPresented: $paywall) { MobilePaywall(store: store) }
        // A rating request waits a moment after launch and never covers an open sheet.
        .task {
            try? await Task.sleep(for: .seconds(4))
            guard editing == nil, !paywall, !settings, !importing else { return }
            await MobileReviewPrompt.evaluate(requestReview)
        }
        .sheet(isPresented: $settings) { MobileSettings(store: store, sync: sync, library: library) }
        .confirmationDialog("Remove this photo?", isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }
        ), presenting: removing) { print in
            Button("Remove \(print.name)", role: .destructive) { library.remove(print.id) }
        } message: { _ in
            Text("It’s also removed from any Arras widget showing it.")
        }
        .onChange(of: picking) { _, items in importPicked(items) }
        // A tap on a widget opens its photo on the crop that widget uses.
        .onOpenURL { url in openFromWidget(url) }
        .alert("Some photos couldn’t be opened", isPresented: $failed) { Button("OK") {} }
        .alert("Arras couldn’t save your library", isPresented: $library.saveFailed) {
            Button("OK") {}
        } message: {
            Text("Check that your iPhone has free space, then try again.")
        }
    }

    private func openFromWidget(_ url: URL) {
        guard url.scheme == "arras-widget" else { return }
        tab = 0
        guard url.host == "edit",
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              let id = items.first(where: { $0.name == "print" })?.value.flatMap(UUID.init(uuidString:)),
              let print = photos.first(where: { $0.id == id }) else { return }
        let shape = items.first { $0.name == "shape" }?.value.flatMap(PrintFraming.Shape.init(rawValue:)) ?? .square
        chosenID = id
        editing = EditRequest(print: print, shape: shape)
    }

    private func importPicked(_ items: [PhotosPickerItem]) {
        guard !items.isEmpty else { return }
        importing = true
        Task { @MainActor in
            defer { importing = false; picking = [] }
            var payloads: [Data] = []
            for item in items {
                if let data = try? await item.loadTransferable(type: Data.self) { payloads.append(data) }
            }
            let added = library.add(payloads)
            chosenID = added.first?.id ?? chosenID
            if added.count != items.count { failed = true }
            else if let first = added.first, added.count == 1 { editing = EditRequest(print: first) }
        }
    }

    // MARK: Library tab

    private var libraryTab: some View {
        NavigationStack {
            Group {
                if photos.isEmpty {
                    emptyLibrary
                } else {
                    ScrollView {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: isPad ? 200 : 144), spacing: 16)], spacing: 22) {
                            ForEach(photos) { photo in card(photo) }
                        }
                        .padding(.horizontal, 18).padding(.vertical, 12)
                    }
                }
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("Library")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { settings = true } label: { Label("Settings", systemImage: "gearshape") }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    if importing { ProgressView() }
                    else {
                        PhotosPicker(selection: $picking, maxSelectionCount: 12, matching: .images) {
                            Label("Add photos", systemImage: "plus")
                        }
                    }
                }
            }
        }
    }

    private func card(_ photo: MobilePrint) -> some View {
        Button {
            chosenID = photo.id
            editing = EditRequest(print: photo)
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                Color(uiColor: .secondarySystemGroupedBackground)
                    .aspectRatio(0.94, contentMode: .fit)
                    .overlay {
                        MobileArtwork(photo: photo, shape: .photo).padding(16)
                            .rotationEffect(.degrees(photo.look == .instant ? -4 : 0))
                    }
                    .clipShape(.rect(cornerRadius: 18))
                    .accessibilityHidden(true)
                Text(photo.name).font(.subheadline.weight(.semibold)).lineLimit(1)
            }
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("Edit", systemImage: "slider.horizontal.3") { editing = EditRequest(print: photo) }
            Button("See as Widget", systemImage: "square.grid.2x2") { chosenID = photo.id; tab = 1 }
            ShareLink(item: Image(uiImage: photo.image), preview: SharePreview(photo.name, image: Image(uiImage: photo.image))) {
                Label("Share…", systemImage: "square.and.arrow.up")
            }
            Divider()
            Button("Remove…", systemImage: "trash", role: .destructive) { removing = photo }
        }
    }

    private var emptyLibrary: some View {
        VStack(spacing: 14) {
            Image(systemName: "photo.stack").font(.system(size: 44)).foregroundStyle(.secondary)
            Text("Frame your favorite photos").font(.title3.weight(.semibold))
            Text("Choose photos, give each one a frame, then add Arras widgets to your Home Screen, Lock Screen or StandBy.")
                .multilineTextAlignment(.center).foregroundStyle(.secondary).frame(maxWidth: 340)
            PhotosPicker(selection: $picking, maxSelectionCount: 12, matching: .images) {
                Text("Choose Photos").frame(minWidth: 180)
            }
            .buttonStyle(.borderedProminent).controlSize(.large)
            Button("Add Example Photos") { library.addExamples() }
        }
        .padding(24).frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: Reference tab (iPad)

    @ViewBuilder private var referenceTab: some View {
        if store.access.reference { referenceDesk } else { referenceLocked }
    }

    private var referenceLocked: some View {
        NavigationStack {
            VStack(spacing: 14) {
                Image(systemName: "pencil.and.ruler").font(.system(size: 44)).foregroundStyle(.secondary)
                Text("Reference on iPad").font(.title3.weight(.semibold))
                Text(store.ownsProPurchase
                     ? "You own Arras Pro. Add Reference to draw from your photos with value studies, color picking, grids, proportion measuring and drawing classes."
                     : "Draw from your photos with value studies, color picking, grids, proportion measuring and drawing classes. Included in Arras Pro with Reference.")
                    .multilineTextAlignment(.center).foregroundStyle(.secondary).frame(maxWidth: 420)
                Button(store.ownsProPurchase ? "Add Reference" : "See Pro with Reference") { paywall = true }
                    .buttonStyle(.borderedProminent).controlSize(.large)
            }
            .padding(24).frame(maxWidth: .infinity, maxHeight: .infinity)
            .navigationTitle("Reference").navigationBarTitleDisplayMode(.inline)
        }
    }

    private var referenceDesk: some View {
        NavigationStack {
            GeometryReader { geo in
                ScrollView {
                    if let chosen {
                        VStack(spacing: 14) {
                            let upright = chosen.image.studyUpright
                            StudyCanvas(image: Image(uiImage: upright),
                                        aspect: upright.size.width / max(1, upright.size.height),
                                        height: max(232, geo.size.height - 300), source: upright.cgImage)
                                .id(chosen.id)
                            MobileFilmstrip(photos: photos, selection: $chosenID)
                            if !chosen.note.isEmpty {
                                Text(chosen.note).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    } else {
                        ContentUnavailableView("Add photos to the library", systemImage: "photo",
                                               description: Text("References come from your Arras library."))
                    }
                }.padding(.horizontal, 18)
            }
            .navigationTitle("Reference").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                Button { practice = true } label: { Label("Timed Drawing", systemImage: "timer") }
                    .disabled(photos.isEmpty)
            }
            // Full screen, so the pose is large enough to draw from (and in Split View it fills
            // only Arras's side).
            .fullScreenCover(isPresented: $practice) {
                DrawingSession(count: photos.count) { index in
                    if photos.indices.contains(index) {
                        Image(uiImage: photos[index].image).resizable().scaledToFit()
                    }
                }
            }
        }
    }
}

// MARK: - Study images

extension UIImage {
    /// The picture redrawn upright. The study tools read `cgImage`, which ignores EXIF
    /// orientation, so a sideways phone photo would otherwise be measured and sampled rotated.
    var studyUpright: UIImage {
        guard imageOrientation != .up, size.width > 0, size.height > 0 else { return self }
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = scale
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in draw(in: CGRect(origin: .zero, size: size)) }
    }
}

// MARK: - Edit request

/// Which print to edit and the widget shape to open on. Carried in the sheet's item so the
/// editor never sees a stale shape.
private struct EditRequest: Identifiable {
    let print: MobilePrint
    var shape = PrintFraming.Shape.square
    var id: UUID { print.id }
}

// MARK: - Filmstrip

struct MobileFilmstrip: View {
    let photos: [MobilePrint]
    @Binding var selection: UUID?

    var body: some View {
        ScrollView(.horizontal) {
            LazyHStack(spacing: 10) {
                ForEach(photos) { photo in
                    let selected = photo.id == (photos.first { $0.id == selection } ?? photos.first)?.id
                    Button { selection = photo.id } label: {
                        Image(uiImage: photo.image).resizable().scaledToFill()
                            .frame(width: 70, height: 62).clipShape(.rect(cornerRadius: 10))
                            .contentShape(Rectangle())
                            .overlay {
                                if selected {
                                    RoundedRectangle(cornerRadius: 12).stroke(Color.accentColor, lineWidth: 2).padding(-3)
                                }
                            }
                    }
                    .accessibilityLabel(photo.name)
                    .accessibilityAddTraits(selected ? [.isSelected] : [])
                }
            }.padding(4)
        }.scrollIndicators(.hidden)
    }
}

// MARK: - Editor

private struct PrintEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State var photo: MobilePrint
    /// The print as it was opened, so a swipe down can't silently discard edits.
    private let original: MobilePrint
    @ObservedObject var store: MobileStore
    @State var shape: PrintFraming.Shape
    let save: (MobilePrint) -> Void
    @State private var tab = Tab.crop
    @State private var paywall = false

    enum Tab: String, CaseIterable { case crop = "Crop", style = "Style", adjust = "Adjust", back = "Back" }

    init(photo: MobilePrint, store: MobileStore, shape: PrintFraming.Shape = .square, save: @escaping (MobilePrint) -> Void) {
        _photo = State(initialValue: photo)
        original = photo
        self.store = store
        _shape = State(initialValue: shape)
        self.save = save
    }

    private var previewSize: MobileWidgetSize { .representing(shape) }
    private var area: CGSize { MobileWidgetFace.photoArea(for: photo, widget: previewSize.points) }

    var body: some View {
        NavigationStack {
            GeometryReader { geo in
                let squareSide = min(230, max(150, geo.size.height * 0.3))
                // The backdrop is the padded content width; keep an 18 pt margin inside it too.
                let wideWidth = min(min(geo.size.width, 560) - 72, 400, squareSide * 2.14)
                VStack(spacing: 14) {
                    CropPreview(photo: $photo, size: previewSize,
                                width: shape == .square ? squareSide : wideWidth, flipped: tab == .back)
                        .frame(maxWidth: .infinity).frame(height: squareSide + 36)
                        .background { WallpaperBackdrop(image: photo.image) }
                        .clipShape(.rect(cornerRadius: 22, style: .continuous))
                        .animation(.easeInOut(duration: 0.2), value: shape)
                    Picker("Widget shape", selection: $shape) {
                        ForEach(PrintFraming.Shape.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented).frame(maxWidth: 260)
                    Picker("Edit", selection: $tab) {
                        ForEach(Tab.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }.pickerStyle(.segmented)
                    ScrollView {
                        VStack(alignment: .leading, spacing: 16) {
                            switch tab {
                            case .crop: cropControls
                            case .style: looks
                            case .adjust:
                                TextField("Name", text: $photo.name).textFieldStyle(.roundedBorder)
                                Toggle("Shadow", isOn: $photo.shadow)
                                adjustable("Mat", $photo.mat, 15)
                                adjustable("Border", $photo.border, 5)
                                adjustable("Corners", $photo.corners, 50)
                            case .back:
                                Text("Written on the back. Use the turn-over button on a widget showing this photo to read it.")
                                    .font(.footnote).foregroundStyle(.secondary)
                                TextField("Place and year", text: $photo.location).textFieldStyle(.roundedBorder)
                                TextField("Write a memory", text: $photo.note, axis: .vertical)
                                    .lineLimit(3...7).textFieldStyle(.roundedBorder)
                            }
                        }.padding(4)
                    }
                }.padding(18).frame(maxWidth: 560).frame(maxWidth: .infinity)
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle(photo.name).navigationBarTitleDisplayMode(.inline)
            .sheet(isPresented: $paywall) { MobilePaywall(store: store) }
            .interactiveDismissDisabled(photo != original)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { save(photo); dismiss() }
                        .disabled(photo.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }

    // MARK: Crop

    @ViewBuilder private var cropControls: some View {
        Text("Used by \(shape.sizes).").font(.footnote).foregroundStyle(.secondary)
        Toggle("Show whole photo", isOn: Binding(get: { !photo.fill }, set: { photo.fill = !$0 }))
        if photo.fill {
            Label("Drag the photo to choose what shows. Pinch to zoom.", systemImage: "hand.draw")
                .font(.footnote).foregroundStyle(.secondary)
            HStack {
                Text("Zoom").frame(width: 70, alignment: .leading)
                Slider(value: zoom, in: 1...PrintCrop.maxZoom).accessibilityLabel("Zoom")
                Text(String(format: "%.1f×", photo.framing[shape].zoom)).monospacedDigit().frame(width: 44, alignment: .trailing)
            }
            HStack {
                Button("Reset \(shape.title) Crop") { photo.framing[shape] = PrintCrop() }
                    .disabled(photo.framing[shape].isCentred)
                Spacer()
                Button("Use for \(other.title) Too") {
                    photo.framing[other] = photo.framing[shape]
                        .clamped(image: photo.image.size, in: MobileWidgetFace.photoArea(
                            for: photo, widget: MobileWidgetSize.representing(other).points))
                }
                .disabled(photo.framing[other] == photo.framing[shape])
            }
            .buttonStyle(.bordered)
        } else {
            Text("The frame keeps the widget’s shape and the whole photo sits inside it.")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    private var other: PrintFraming.Shape { shape == .square ? .wide : .square }

    private var zoom: Binding<Double> {
        Binding(get: { photo.framing[shape].zoom },
                set: { photo.framing[shape] = photo.framing[shape].zoomed(to: $0, image: photo.image.size, in: area) })
    }

    // MARK: Style

    private var looks: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 3), spacing: 14) {
            ForEach(MobilePrint.Look.allCases, id: \.self) { look in
                let locked = look.isPro && !store.access.pro
                Button {
                    if locked { paywall = true } else { photo.look = look }
                } label: {
                    VStack {
                        MobileArtwork(photo: sample(look)).aspectRatio(1, contentMode: .fit).frame(height: 74).padding(9)
                            .overlay {
                                if photo.look == look {
                                    RoundedRectangle(cornerRadius: 10).strokeBorder(Color.accentColor, lineWidth: 2)
                                }
                            }
                            .overlay(alignment: .topTrailing) {
                                if locked {
                                    Image(systemName: "lock.fill").font(.caption2)
                                        .padding(5).background(.thinMaterial, in: Circle())
                                }
                            }
                        Text(look.rawValue).font(.caption.weight(.medium))
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(look.rawValue)
                .accessibilityHint(locked ? "Needs \(store.tierName)" : "")
                .accessibilityAddTraits(photo.look == look ? [.isSelected] : [])
            }
        }
    }

    private func sample(_ look: MobilePrint.Look) -> MobilePrint {
        var copy = photo
        copy.look = look
        return copy
    }

    private func adjustable(_ label: String, _ value: Binding<CGFloat>, _ max: CGFloat) -> some View {
        HStack {
            Text(label).frame(width: 70, alignment: .leading)
            Slider(value: value, in: 0...max, step: 1).accessibilityLabel(label)
            Text("\(Int(value.wrappedValue))").monospacedDigit()
        }
    }
}
