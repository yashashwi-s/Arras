import SwiftUI
import UniformTypeIdentifiers
import PhotosUI

@MainActor
struct ContentView: View {
    @ObservedObject var manager: PhotoManager
    var section: MainWindowView.Tab = .photos
    var navigation: SettingsNavigation? = nil
    var onMenuUpdate: (() -> Void)?
    @State private var selectedPhotosItems: [PhotosPickerItem] = []
    @State private var photosImportsInFlight = 0
    private var isImporting: Bool { photosImportsInFlight > 0 }
    private struct SlideshowSelection: Identifiable { let id: UUID }
    @State private var slideshowSelection: SlideshowSelection?
    @State private var showingStarterExamples = false
    #if ARRAS_APP_STORE
    @State private var showingSyncInbox = false
    #endif
    @State private var editingID: UUID?
    @State private var selecting = false
    @State private var searching = false
    @AppStorage("workspace.showsGrid") private var grid = false
    @State private var picker = false
    @State private var dropTarget = false
    @FocusState private var searchFocused: Bool
    @State private var showingPhotoTools = false
    @State private var addedExample: StarterExample?
    @State private var examplePhotoID: UUID?
    @State private var toolsPhotoID: UUID?
    @State private var searchText = ""
    @State private var listFilter: WidgetListFilter = .all
    #if ARRAS_APP_STORE
    @ObservedObject private var proStore = ArrasProStore.shared

    @State private var inspectorRequest: PhotoManager.FrameInspectorRequest?
    #endif

    var body: some View {
        Group {
            if manager.libraryRecoveryRequired {
                ScrollView {
                    VStack(spacing: 14) {
                        Image(systemName: "exclamationmark.triangle").font(.system(size: 28))
                            .foregroundStyle(.orange)
                        Text("Your library couldn’t be opened").font(.headline)
                        Text("Your existing files have not been overwritten. Restore a valid Arras backup, or open the library folder for help repairing it. Changes are paused until the library is recovered.")
                            .font(.subheadline).foregroundStyle(.secondary)
                            .multilineTextAlignment(.center).frame(maxWidth: 420)
                        Button("Restore Backup…") {
                            LayoutArchiveImportFlow.chooseBackup(manager: manager, onMenuUpdate: onMenuUpdate)
                        }
                        .accessibilityIdentifier("restore-damaged-library")
                        Button("Show Library Folder") { NSWorkspace.shared.open(manager.storageDir) }
                    }
                    .padding(24).frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityElement(children: .contain)
                }
            } else if let editingID, let item = manager.photos.first(where: { $0.id == editingID }) {
                WorkspaceEditor(manager: manager, item: item, onMenuUpdate: onMenuUpdate,
                                back: { self.editingID = nil },
                                slideshow: { slideshowSelection = SlideshowSelection(id: $0) },
                                tools: { toolsPhotoID = item.id; showingPhotoTools = true })
                    .id(item.id)
            } else {
                workspace
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onChange(of: section) { _, _ in
            editingID = nil
            searching = false
            searchText = ""
            listFilter = .all
            selecting = false
        }
        .onChange(of: navigation?.homeRequest, initial: true) { _, _ in
            guard let navigation else { return }
            editingID = navigation.requestedEditor
            navigation.requestedEditor = nil
        }
        .onChange(of: manager.photos.map(\.id)) { _, ids in
            if let editingID, !ids.contains(editingID) { self.editingID = nil }
        }
        .photosPicker(isPresented: $picker, selection: $selectedPhotosItems,
                      maxSelectionCount: 20, matching: .any(of: [.images, .videos]))
        .onChange(of: manager.photos.isEmpty) { _, isEmpty in
            if isEmpty { addedExample = nil }
        }
        .onChange(of: selectedPhotosItems) { _, newItems in
            handlePhotosSelection(newItems)
        }
        // Keep presentation outside lazy rows: editing media can recycle their view hosts.
        .sheet(item: $slideshowSelection) { selection in
            SlideshowEditor(itemID: selection.id, manager: manager) { onMenuUpdate?() }
        }
        .sheet(isPresented: $showingPhotoTools) {
            PhotoToolsView(manager: manager, initialPhotoID: toolsPhotoID, onChange: onMenuUpdate)
                .onDisappear { toolsPhotoID = nil }
        }
        #if ARRAS_APP_STORE
        .sheet(isPresented: $showingSyncInbox) {
            MacSyncInboxView(inbox: .shared(for: manager), store: .shared)
        }
        #endif
        .sheet(isPresented: $showingStarterExamples) {
            StarterExamplesView(manager: manager) { example, firstPhotoID in
                addedExample = example
                examplePhotoID = firstPhotoID
                searchText = ""
                listFilter = .all
                onMenuUpdate?()
            }
        }
        #if ARRAS_APP_STORE
        .onAppear {
            scheduleConsumePendingInspectorRequest()
        }
        .onChange(of: manager.pendingFrameInspectorRequest) { _, request in
            if request != nil {
                scheduleConsumePendingInspectorRequest()
            }
        }
        .onChange(of: manager.photos.map(\.id)) { _, ids in
            if let active = inspectorRequest, !ids.contains(active.photoID) {
                inspectorRequest = nil
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .openArrasFrameInspector)) { notification in
            guard AppDelegate.current?.handlesFrameInspectorNotifications != true else { return }
            let photoID = (notification.userInfo?["photoID"] as? UUID) ?? (notification.object as? UUID)
            let tab = (notification.userInfo?["tab"] as? FrameInspectorTab)
                ?? (notification.userInfo?["tab"] as? String).flatMap(FrameInspectorTab.init(rawValue:))
            guard let photoID,
                  !manager.libraryRecoveryRequired,
                  let item = manager.photos.first(where: { $0.id == photoID && $0.desktopCollage == nil }) else {
                return
            }
            manager.pendingFrameInspectorRequest = PhotoManager.FrameInspectorRequest(
                photoID: photoID,
                tab: tab ?? manager.defaultFrameInspectorTab(for: item)
            )
        }
        .sheet(item: $inspectorRequest, onDismiss: {
            inspectorRequest = nil
            onMenuUpdate?()
        }) { request in
            if let item = manager.photos.first(where: { $0.id == request.photoID && $0.desktopCollage == nil }) {
                FrameInspector(item: item, manager: manager, initialTab: request.tab)
                    .id(request.id)
            }
        }
        #endif
    }

    #if ARRAS_APP_STORE
    private func scheduleConsumePendingInspectorRequest() {
        guard manager.pendingFrameInspectorRequest != nil else { return }
        DispatchQueue.main.async {
            consumePendingInspectorRequest()
        }
    }

    private func consumePendingInspectorRequest() {
        guard let request = manager.pendingFrameInspectorRequest else { return }
        manager.pendingFrameInspectorRequest = nil
        guard !manager.libraryRecoveryRequired,
              manager.photos.contains(where: { $0.id == request.photoID && $0.desktopCollage == nil }) else {
            return
        }
        presentInspectorRequest(request)
    }

    private func presentInspectorRequest(_ request: PhotoManager.FrameInspectorRequest) {
        let hadOtherSheet = showingPhotoTools || showingStarterExamples || slideshowSelection != nil
        if hadOtherSheet {
            showingPhotoTools = false
            showingStarterExamples = false
            slideshowSelection = nil
            DispatchQueue.main.async {
                inspectorRequest = request
            }
        } else {
            inspectorRequest = request
        }
    }
    #endif

    // MARK: - Workspace

    private var roots: [PhotoItem] {
        manager.filteredWidgetRoots(query: searchText, filter: listFilter)
    }

    private var workspace: some View {
        VStack(spacing: 0) {
            header
            if manager.photos.isEmpty {
                welcome
            } else if section == .reference {
                ReferenceDesk(manager: manager, onMenuUpdate: onMenuUpdate)
            } else {
                if searching { searchControls }
                ScrollView {
                    VStack(spacing: 0) {
                        listHeader
                        let filtered = roots
                        if filtered.isEmpty {
                            ContentUnavailableView("No matches", systemImage: "magnifyingglass",
                                                   description: Text("Try a different name or filter."))
                            Button("Show all") { searchText = ""; listFilter = .all }
                        } else if grid {
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 118), spacing: 12)], spacing: 14) {
                                ForEach(filtered) { item in tile(item) }
                            }
                        } else {
                            LazyVStack(spacing: 0) {
                                ForEach(filtered) { item in
                                    row(item)
                                    if item.id != filtered.last?.id { Divider().padding(.leading, 54) }
                                }
                            }
                        }
                        if !searching && filtered.count < 4 { dropHint.padding(.top, 14) }
                        notices
                    }
                    .padding(.horizontal, 17).padding(.bottom, 14)
                }
            }
            if manager.removedWidgetCount > 0 {
                Divider()
                HStack {
                    Text("\(manager.removedWidgetCount) removed · recoverable until the next removal")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Restore") {
                        do { try manager.restoreRemovedWidgets(); onMenuUpdate?() }
                        catch { AppDialog.inform(title: "Couldn’t Restore Widgets", message: error.localizedDescription, style: .warning) }
                    }.controlSize(.small)
                }.padding(.horizontal, 16).padding(.vertical, 8)
            }
        }
        .overlay {
            if dropTarget {
                RoundedRectangle(cornerRadius: 13).strokeBorder(Color.accentColor, lineWidth: 3).padding(6)
                    .allowsHitTesting(false)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            let files = urls.filter(\.isFileURL)
            guard !files.isEmpty else { return false }
            Task { @MainActor in
                let result = await manager.importPhotos(urls: files)
                onMenuUpdate?()
                ImportBatchPresenter.present(result, title: "Finder Import")
            }
            return true
        } isTargeted: { dropTarget = $0 }
    }

    /// With only a few widgets the list leaves the window mostly empty; that space
    /// becomes the place to drop the next photo.
    private var dropHint: some View {
        HStack(spacing: 10) {
            Image(systemName: "photo.badge.plus").font(.system(size: 18)).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 1) {
                Text("Drop photos or videos here").fontWeight(.medium)
                Text("Or drag images onto the menu bar icon.").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(.horizontal, 14).frame(height: 62)
        .background {
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(Color.secondary.opacity(dropTarget ? 0 : 0.35), style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var notices: some View {
        if let example = addedExample {
            HStack {
                VStack(alignment: .leading) {
                    Text(example.title).fontWeight(.medium)
                    Text(example.steps.first ?? example.detail).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Edit") { editingID = examplePhotoID; addedExample = nil }
                    .disabled(examplePhotoID == nil)
                Button { addedExample = nil } label: { Image(systemName: "xmark") }
                    .accessibilityLabel("Dismiss example guide")
            }.controlSize(.small).padding(.vertical, 8)
        }
        #if ARRAS_APP_STORE
        if let message = proStore.earlyBuyerMessage {
            Text(message).font(.caption).foregroundStyle(.secondary).padding(.top, 8)
        }
        #else
        DirectMigrationBannerView(manager: manager).padding(.top, 8)
        #endif
    }

    private var header: some View {
        HStack(spacing: 12) {
            Text(section.rawValue).font(.system(size: 19, weight: .semibold))
            Spacer()
            if isImporting { ProgressView().controlSize(.small) }
            if !manager.photos.isEmpty, section != .reference {
                if manager.canUndoArrangement || manager.canRedoArrangement {
                    Button { _ = manager.undoArrangement(); onMenuUpdate?() } label: {
                        Image(systemName: "arrow.uturn.backward")
                    }.disabled(!manager.canUndoArrangement).help("Undo arrangement")
                    Button { _ = manager.redoArrangement(); onMenuUpdate?() } label: {
                        Image(systemName: "arrow.uturn.forward")
                    }.disabled(!manager.canRedoArrangement).help("Redo arrangement")
                }
                Button {
                    searching.toggle()
                    if searching { searchFocused = true } else { searchText = ""; listFilter = .all }
                } label: { Image(systemName: searching ? "xmark.circle.fill" : "magnifyingglass") }
                    .help("Find widgets").keyboardShortcut("f")
                let visible = manager.photos.contains(where: \.isVisible)
                Button {
                    _ = manager.toggleAllVisibility()
                    onMenuUpdate?()
                } label: { Image(systemName: visible ? "eye" : "eye.slash") }
                    .help(visible ? "Hide all widgets" : "Show all widgets")
            }
            Menu {
                Button("Photos or Videos…", systemImage: "photo") { pickFile() }.keyboardShortcut("n")
                Button("Photo Library…", systemImage: "photo.on.rectangle") { picker = true }
                Divider()
                Button("Create Slideshow…", systemImage: "rectangle.stack") { pickSpace() }
                Button("Create Collage", systemImage: "square.grid.2x2") {
                    if let id = manager.addDesktopCollage() { editingID = id }
                    onMenuUpdate?()
                }
                Menu("More Sources") {
                    Button("Photos Collection…") {
                        PhotosLibraryCollectionPicker.present(manager: manager, onMenuUpdate: onMenuUpdate)
                    }
                    Button("Link a Folder…") { AppDelegate.current?.addFolderSpace() }
                    Button("Paste as Widget") { AppDelegate.current?.pasteAsWidget() }
                    Button("Capture Region…") { AppDelegate.current?.captureRegion() }
                    Button("Add PDF Page…") { AppDelegate.current?.addPDFPage() }
                }
                #if ARRAS_APP_STORE
                if ArrasSyncAvailability.isBuiltIn {
                    Button("From iPhone & iPad…", systemImage: "iphone") { showingSyncInbox = true }
                }
                #endif
                Divider()
                Button("Try an Example…", systemImage: "sparkles") { showingStarterExamples = true }
                Button("Photo Tools…", systemImage: "slider.horizontal.3") { showingPhotoTools = true }
            } label: { Label("Add", systemImage: "plus") }
            .menuStyle(.borderlessButton).fixedSize()
            .foregroundStyle(.white).tint(.white)
            .padding(.horizontal, 11).padding(.vertical, 6)
            .background(Color.accentColor, in: .rect(cornerRadius: 9))
            .accessibilityLabel("Add photo")
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 18).frame(height: 51)
    }

    private var searchControls: some View {
        HStack {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Find a photo or collage", text: $searchText)
                .textFieldStyle(.plain).focused($searchFocused)
            Picker("Show", selection: $listFilter) {
                ForEach(WidgetListFilter.allCases) { Text($0.rawValue).tag($0) }
            }.labelsHidden().fixedSize()
        }.padding(8).background(.quaternary.opacity(0.55), in: .rect(cornerRadius: 9))
            .padding(.horizontal, 17)
    }

    private var listHeader: some View {
        HStack(spacing: 10) {
            Text("\(roots.count) widget\(roots.count == 1 ? "" : "s")").fontWeight(.semibold)
            Spacer()
            if !manager.selectedPhotoIDs.isEmpty { selectionToolbar }
            Button(selecting ? "Done" : "Select") {
                selecting.toggle()
                if !selecting { manager.clearPhotoSelection() }
            }.buttonStyle(.link)
            Picker("View", selection: $grid) {
                Image(systemName: "list.bullet").tag(false).accessibilityLabel("List")
                Image(systemName: "square.grid.2x2").tag(true).accessibilityLabel("Grid")
            }.pickerStyle(.segmented).labelsHidden().frame(width: 66)
        }.frame(height: 41)
    }

    private func open(_ item: PhotoItem) {
        let flags = NSEvent.modifierFlags
        if selecting || flags.contains(.command) || flags.contains(.shift) {
            manager.selectPhoto(item.id, modifiers: selecting ? .command : WidgetSelectionModifiers(eventFlags: flags))
        } else {
            editingID = item.id
        }
    }

    private func summary(_ item: PhotoItem) -> String {
        var parts: [String] = []
        if item.desktopCollage != nil { parts.append("Collage · \(manager.collageMembers(item.id).count) photos") }
        else if item.photosLibrarySource != nil { parts.append("Photos collection") }
        else if item.liveFolderSource != nil { parts.append("Linked folder") }
        else if !item.spaceImageFilenames.isEmpty { parts.append("Slideshow · \(item.spaceImageFilenames.count) photos") }
        else { parts.append(item.media.kind == .still ? "Photo" : item.media.kind.displayName) }
        if let why = manager.visibilityExplanation(for: item) { parts.append(why) }
        if item.isLocked { parts.append("Locked") }
        return parts.joined(separator: " · ")
    }

    private func row(_ item: PhotoItem) -> some View {
        HStack(spacing: 12) {
            Button { open(item) } label: {
                HStack(spacing: 11) {
                    if selecting { checkmark(item) }
                    WorkspaceThumb(manager: manager, item: item, width: 43, height: 34)
                        .opacity(item.isVisible ? 1 : 0.45)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(manager.label(for: item)).fontWeight(.medium)
                        Text(summary(item)).font(.caption).foregroundStyle(.secondary)
                    }.lineLimit(1)
                    Spacer(minLength: 0)
                }.frame(height: 48).contentShape(Rectangle())
            }
            if item.isLocked {
                Button { manager.toggleLock(item.id); onMenuUpdate?() } label: { Image(systemName: "lock") }
                    .help("Unlock position")
            }
            Button { _ = manager.toggleVisibility(item.id); onMenuUpdate?() } label: {
                Image(systemName: item.isVisible ? "eye" : "eye.slash").frame(width: 23, height: 26)
            }.help(item.isVisible ? "Hide widget" : "Show widget")
            Menu { actions(item) } label: { Image(systemName: "ellipsis").frame(width: 21, height: 26) }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("More actions")
        }
        .buttonStyle(.plain)
        .background(manager.selectedPhotoIDs.contains(item.id) ? Color.accentColor.opacity(0.1) : Color.clear,
                    in: .rect(cornerRadius: 7))
        .contextMenu { actions(item) }
    }

    private func tile(_ item: PhotoItem) -> some View {
        Button { open(item) } label: {
            VStack(alignment: .leading, spacing: 5) {
                GeometryReader { geo in
                    WorkspaceThumb(manager: manager, item: item, width: geo.size.width, height: 94)
                        .opacity(item.isVisible ? 1 : 0.45)
                        .overlay(alignment: .topTrailing) {
                            if selecting || manager.selectedPhotoIDs.contains(item.id) {
                                checkmark(item).padding(6).background(.regularMaterial, in: Circle()).padding(6)
                            }
                        }
                        .overlay(alignment: .bottomLeading) {
                            HStack(spacing: 4) {
                                if !item.isVisible { Image(systemName: "eye.slash") }
                                if item.isLocked { Image(systemName: "lock.fill") }
                            }
                            .font(.caption2.weight(.semibold)).foregroundStyle(.white)
                            .padding(.horizontal, 6).padding(.vertical, 4)
                            .background(.black.opacity(0.55), in: Capsule())
                            .padding(6)
                            .opacity(item.isVisible && !item.isLocked ? 0 : 1)
                            .accessibilityHidden(true)
                        }
                }.frame(height: 94)
                Text(manager.label(for: item)).font(.callout.weight(.medium)).lineLimit(1)
                    .foregroundStyle(item.isVisible ? .primary : .secondary)
            }.contentShape(Rectangle())
        }
        .buttonStyle(.plain).contextMenu { actions(item) }
        .accessibilityLabel(manager.label(for: item))
        .accessibilityValue(summary(item))
    }

    private func checkmark(_ item: PhotoItem) -> some View {
        Image(systemName: manager.selectedPhotoIDs.contains(item.id) ? "checkmark.circle.fill" : "circle")
            .foregroundStyle(Color.accentColor)
    }

    @ViewBuilder private func actions(_ item: PhotoItem) -> some View {
        Button("Edit Widget") { editingID = item.id }
        if item.desktopCollage == nil {
            #if ARRAS_APP_STORE
            Button("Effects…") { manager.requestFrameInspector(for: item.id, tab: .effects) }
            Button("Flip Over") { manager.toggleBackNoteFlip(item.id) }
            #endif
            if item.collageParentID != nil {
                Button("Remove from Collage") {
                    if manager.removeFromCollage(item.id) { onMenuUpdate?() }
                    else { AppDialog.inform(title: "Couldn’t Remove from Collage", message: "Your changes couldn’t be saved.") }
                }
            }
            Button("Copy Appearance") { _ = manager.copyAppearance(of: item.id) }
            Button("Paste Appearance") { _ = manager.pasteAppearance(to: [item.id]); onMenuUpdate?() }
                .disabled(!manager.canPasteAppearance(to: [item.id]))
            Button("Duplicate") { manager.duplicatePhoto(item.id); onMenuUpdate?() }
        }
        Button(item.isLocked ? "Unlock Position" : "Lock Position") { manager.toggleLock(item.id); onMenuUpdate?() }
        Button(item.isVisible ? "Hide" : "Show") { _ = manager.toggleVisibility(item.id); onMenuUpdate?() }
        Divider()
        Button("Remove…", role: .destructive) {
            if RemovalConfirmation.confirm(count: 1, origin: .settings) {
                manager.removePhoto(item.id)
                onMenuUpdate?()
            }
        }
    }

    private var welcome: some View {
        ScrollView {
            VStack(spacing: 13) {
                ZStack {
                    ForEach(Array([StarterExample.polaroid, .minimal, .rotatingSpace].enumerated()), id: \.offset) { i, example in
                        Image(nsImage: StarterArtwork.image(for: example)).resizable().scaledToFill()
                            .frame(width: 96, height: 102).clipped().padding(5).padding(.bottom, 12)
                            .background(.white).shadow(color: .black.opacity(0.22), radius: 7, y: 5)
                            .rotationEffect(.degrees(Double(i-1)*12))
                            .offset(x: CGFloat(i-1)*77, y: i == 1 ? -10 : 6).zIndex(i == 1 ? 2 : 1)
                    }
                }.frame(height: 172)
                Text("Choose your first photo").font(.title2.weight(.semibold))
                Text("Drop photos or videos here, or choose them from your Mac.").foregroundStyle(.secondary)
                HStack {
                    Button("Choose Files…", action: pickFile).buttonStyle(.borderedProminent)
                    Button("Photo Library…") { picker = true }
                }.controlSize(.large)
                Button("Try an example") { showingStarterExamples = true }.buttonStyle(.link)
                notices
            }.padding(20).frame(maxWidth: .infinity)
        }
    }

    private var selectionToolbar: some View {
        HStack(spacing: 6) {
            Menu {
                Button("Select All") { manager.selectAllPhotos() }
                    .accessibilityLabel("Select all photos")
                Button("Clear Selection") { manager.clearPhotoSelection() }
                    .accessibilityLabel("Clear photo selection")
                Divider()
                if let hint = manager.selectionArrangementHint {
                    Text(hint).font(.caption)
                }
                Menu("Align") {
                    ForEach(WidgetAlignment.allCases) { alignment in
                        Button(alignment.displayName) {
                            manager.alignSelected(alignment)
                            onMenuUpdate?()
                        }
                    }
                }
                .disabled(!manager.canAlignSelection)
                Menu("Distribute") {
                    ForEach(WidgetDistribution.allCases) { distribution in
                        Button(distribution.displayName) {
                            manager.distributeSelected(distribution)
                            onMenuUpdate?()
                        }
                        .disabled(!manager.canDistributeSelection(distribution))
                    }
                }
                .disabled(!WidgetDistribution.allCases.contains { manager.canDistributeSelection($0) })
                Button("Duplicate") {
                    _ = manager.duplicateSelectedPhotos()
                    onMenuUpdate?()
                }
                .disabled(manager.selectedAvailableWidgetCount == 0)
                Divider()
                Button("Remove Selected…", role: .destructive) {
                    let ids = manager.selectedPhotoIDs
                    if RemovalConfirmation.confirm(count: ids.count, origin: .settings) {
                        manager.removePhotos(ids)
                        onMenuUpdate?()
                    }
                }
                Divider()
                Button("Copy Appearance") { _ = manager.copySelectedStyle() }
                    .disabled(!manager.photos.contains { manager.selectedPhotoIDs.contains($0.id) && $0.desktopCollage == nil })
                Button("Paste Appearance") {
                    _ = manager.pasteSelectedStyle()
                    onMenuUpdate?()
                }
                .disabled(!manager.canPasteSelectedAppearance)
            } label: {
                Label("\(manager.selectedPhotoIDs.count) selected", systemImage: "checkmark.circle.fill")
                    .font(.system(size: 11, weight: .medium))
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .accessibilityLabel("Selection actions")
            .accessibilityValue("\(manager.selectedPhotoIDs.count) selected")
            .accessibilityIdentifier("photo-selection-actions")
            .help("Align, distribute, duplicate, or copy a style. Arrow keys nudge selected widgets.")

            Button { manager.clearPhotoSelection() } label: {
                Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Clear photo selection")
            .help("Clear selection")
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("photo-selection-toolbar")
    }

    private func pickFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = PhotoManager.importableTypes
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.prompt = "Add"
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK else { return }
        let urls = panel.urls
        Task { @MainActor in
            let result = await manager.importPhotos(urls: urls)
            onMenuUpdate?()
            ImportBatchPresenter.present(result, title: "Finder Import")
        }
    }

    private func pickSpace() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = PhotoManager.importableTypes
        panel.prompt = "Create Slideshow"
        panel.message = "Choose multiple images to display as a slideshow"

        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK else { return }
        let urls = panel.urls
        Task { @MainActor in
            let result = await manager.addSpace(urls: urls)
            onMenuUpdate?()
            ImportBatchPresenter.present(result, title: "Slideshow Import")
        }
    }

    // MARK: - Layout Export/Import

    /// Fetches every picked asset concurrently, then imports the whole batch in one go.
    ///
    /// This used to hop each item's completion onto the main actor and do the decode, the JPEG
    /// re-encode, the window creation, a full rewrite of photos.json *and* a status-menu
    /// rebuild there — per photo. PhotoKit was fetching in parallel and then feeding a fully
    /// serialised main-actor pipeline. Failures were also swallowed silently: pick twenty,
    /// get seventeen, with nothing said about the other three.
    private func handlePhotosSelection(_ items: [PhotosPickerItem]) {
        guard !items.isEmpty else { return }
        selectedPhotosItems = []
        photosImportsInFlight += 1
        let generation = manager.desktopGeneration
        manager.beginMediaImport()

        Task { @MainActor in
            defer { photosImportsInFlight -= 1; manager.endMediaImport() }

            let loaded: [(Int, Data?)] = await withTaskGroup(of: (Int, Data?).self) { group in
                for (index, pickerItem) in items.enumerated() {
                    group.addTask {
                        (index, try? await pickerItem.loadTransferable(type: Data.self))
                    }
                }
                var collected: [(Int, Data?)] = []
                for await payload in group { collected.append(payload) }
                return collected.sorted { $0.0 < $1.0 }
            }

            guard !Task.isCancelled, manager.desktopGeneration == generation else { return }
            // Keep failed iCloud downloads in the same result as successful payloads. Empty
            // data is deliberately passed through the decoder so the batch remains one-for-one.
            let payloads = loaded.map { $0.1 ?? Data() }
            let names = items.indices.map { "Photos item \($0 + 1)" }
            let result = await manager.importPhotos(data: payloads, sourceNames: names)
            onMenuUpdate?()
            ImportBatchPresenter.present(result, title: "Photos Import")
        }
    }
}
