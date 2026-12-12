import SwiftUI

@MainActor
struct ReferenceDesk: View {
    @ObservedObject var manager: PhotoManager
    let onMenuUpdate: (() -> Void)?
    @State private var selected: UUID?
    @State private var inspecting = false
    @State private var practice = false
    #if ARRAS_APP_STORE
    @StateObject private var boards: ReferenceBoardController
    @ObservedObject private var store = ArrasProStore.shared
    @State private var boardID: UUID?
    @State private var offeringReference = false
    #endif

    init(manager: PhotoManager, onMenuUpdate: (() -> Void)?) {
        self.manager = manager
        self.onMenuUpdate = onMenuUpdate
        #if ARRAS_APP_STORE
        _boards = StateObject(wrappedValue: ReferenceBoardController(manager: manager))
        #endif
    }

    private var photos: [PhotoItem] {
        #if ARRAS_APP_STORE
        if let board = boards.board(boardID) { return boards.items(in: board).filter { $0.desktopCollage == nil } }
        #endif
        return manager.photos.filter { $0.desktopCollage == nil }
    }
    private var current: PhotoItem? { photos.first { $0.id == selected } ?? photos.first }

    /// Reference-tier study tools: unlocked by the purchase in the App Store edition. The free
    /// direct edition keeps the original tools and never shows locked ones.
    private var fullTools: Bool {
        #if ARRAS_APP_STORE
        return store.hasReferenceAccess
        #else
        return false
        #endif
    }

    private var onUpgrade: (() -> Void)? {
        #if ARRAS_APP_STORE
        return { offeringReference = true }
        #else
        return nil
        #endif
    }

    var body: some View {
        VStack(spacing: 0) {
            #if ARRAS_APP_STORE
            ReferenceBoardBar(controller: boards, store: store, selection: $boardID)
                .padding(.horizontal, 17).padding(.bottom, 10)
                .onChange(of: manager.photos.map(\.id)) { _, _ in boards.pruneMissing() }
                .onChange(of: boardID) { _, _ in selected = nil }
            #endif
            desk
        }
        #if ARRAS_APP_STORE
        .sheet(isPresented: $offeringReference) { ReferenceUpgradeSheet(store: store) }
        #endif
    }

    private var desk: some View {
        Group {
            if let item = current {
                VStack(spacing: 10) {
                    header(item)
                    if let photo = manager.studyImage(for: item, maxPixel: 1600) {
                        StudyCanvas(image: Image(nsImage: photo), aspect: photo.size.width / max(1, photo.size.height),
                                    source: photo.cgImage(forProposedRect: nil, context: nil, hints: nil),
                                    fullTools: fullTools, onUpgrade: onUpgrade)
                            .id(item.id)
                    } else {
                        ContentUnavailableView("No preview", systemImage: "photo").frame(maxHeight: .infinity)
                    }
                    if !item.reference.note.isEmpty {
                        Text(item.reference.note).font(.callout).frame(maxWidth: .infinity, alignment: .leading)
                            .foregroundStyle(.secondary).lineLimit(2).textSelection(.enabled)
                            .help(item.reference.note)
                    }
                    ScrollView(.horizontal) {
                        LazyHStack(spacing: 7) {
                            ForEach(photos) { candidate in
                                Button { selected = candidate.id } label: {
                                    WorkspaceThumb(manager: manager, item: candidate, width: 60, height: 45)
                                        .overlay {
                                            if item.id == candidate.id {
                                                RoundedRectangle(cornerRadius: 7).stroke(Color.accentColor, lineWidth: 2).padding(-2)
                                            }
                                        }
                                }.buttonStyle(.plain).accessibilityLabel(manager.label(for: candidate))
                                #if ARRAS_APP_STORE
                                .contextMenu { boardMenu(for: candidate) }
                                #endif
                            }
                        }.padding(3)
                    }
                    .frame(height: 54)
                }.padding(.horizontal, 17).padding(.bottom, 14)
                .sheet(isPresented: $practice) {
                    DrawingSession(count: photos.count, fullTools: fullTools,
                                   onUpgrade: onUpgrade.map { offer in { practice = false; offer() } }) { index in
                        if photos.indices.contains(index),
                           let photo = manager.studyImage(for: photos[index], maxPixel: 1400) {
                            Image(nsImage: photo).resizable().scaledToFit()
                        }
                    }.frame(width: 520, height: Constants.editorHeight(520))
                }
                .sheet(isPresented: $inspecting, onDismiss: { onMenuUpdate?() }) {
                    ReferenceInspector(item: item, manager: manager).id(item.id)
                }
            } else {
                ContentUnavailableView("Add a reference", systemImage: "pencil.and.ruler",
                                       description: Text(emptyDescription))
                    .frame(maxHeight: .infinity)
            }
        }
    }

    private func header(_ item: PhotoItem) -> some View {
        HStack(spacing: 8) {
            Text(manager.label(for: item)).fontWeight(.semibold).lineLimit(1)
            Spacer(minLength: 4)
            #if ARRAS_APP_STORE
            Button {
                guard fullTools else { offeringReference = true; return }
                ReferenceStudyWindow.shared.show(manager: manager, items: photos.map(\.id), selected: item.id)
            } label: {
                Label("Study Window", systemImage: fullTools ? "macwindow.on.rectangle" : "lock.fill")
            }
            .help(fullTools ? "Open this reference in a large floating window with every study tool"
                            : "The Study Window is included in Arras Pro with Reference")
            #endif
            Button { practice = true } label: { Label("Timed Drawing", systemImage: "timer") }
                .help("Draw each reference against a timer")
            Menu {
                Button("Crop & Notes…") { inspecting = true }
                Button(item.depth == .floating ? "Put on Desktop" : "Float Above Apps") {
                    manager.setDepth(item.id, item.depth == .floating ? .onDesktop : .floating)
                    onMenuUpdate?()
                }.disabled(item.collageParentID != nil)
                if let url = item.reference.webURL {
                    Divider()
                    Link("Open Source", destination: url)
                }
            } label: { Image(systemName: "ellipsis.circle") }
                .menuStyle(.borderlessButton).fixedSize()
                .accessibilityLabel("Reference options")
        }
        .controlSize(.small)
    }

    private var emptyDescription: String {
        #if ARRAS_APP_STORE
        return "Choose a photo from Add, or make a board from images, a folder or a PureRef file."
        #else
        return "Choose a photo from Add to begin a study."
        #endif
    }

    #if ARRAS_APP_STORE
    @ViewBuilder private func boardMenu(for item: PhotoItem) -> some View {
        if let board = boards.board(boardID) {
            Button("Remove from \(board.name)") { boards.remove(item.id, from: board.id) }
        }
        let others = boards.boards.filter { $0.id != boardID && !$0.itemIDs.contains(item.id) }
        if !others.isEmpty {
            Menu("Add to Board") {
                ForEach(others) { board in
                    Button(board.name) { boards.add(item.id, to: board.id) }
                }
            }
        }
        if store.hasReferenceAccess {
            Button("New Board with This Reference") {
                if let board = boards.createBoard(named: manager.label(for: item), with: [item.id]) { boardID = board.id }
            }
        }
    }
    #endif
}
