import SwiftUI

// MARK: - Quick Controls

/// The menu bar icon's primary click. It answers "what's on my desktop right now?"
/// and covers the few things people change many times a day; everything else is one
/// click away in the main window. The full status menu stays on right-click.
@MainActor
struct QuickControls: View {
    @ObservedObject var manager: PhotoManager
    let open: (UUID?) -> Void
    let openSettings: () -> Void
    let add: () -> Void
    #if ARRAS_APP_STORE
    let openDecorations: () -> Void
    @ObservedObject private var proStore = ArrasProStore.shared
    @ObservedObject private var decorations = DesktopDecorationsController.shared
    #endif

    @State private var setups: [SavedDesktopSetup] = []
    @State private var switchedFrom: String?
    @State private var problem: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var roots: [PhotoItem] { manager.collageRootItems }
    private var anyVisible: Bool { manager.photos.contains(where: \.isVisible) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header.padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 10)
            if manager.photos.isEmpty {
                empty
            } else {
                DesktopMap(manager: manager, open: { open($0.id) })
                    .padding(.horizontal, 12)
                if let switchedFrom {
                    undoBanner(switchedFrom).padding(.horizontal, 12).padding(.top, 8)
                        .transition(.opacity)
                }
                if !setups.isEmpty { setupStrip.padding(.top, 10) }
                #if ARRAS_APP_STORE
                decorationRow.padding(.horizontal, 14).padding(.top, 10)
                #endif
                Divider().padding(.top, 10)
                widgetList
            }
            Divider()
            footer.padding(.horizontal, 10).padding(.vertical, 7)
        }
        .frame(width: 328)
        .onAppear(perform: loadSetups)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: switchedFrom)
        .alert("Couldn’t switch setups", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
            Button("OK") {}
        } message: { Text(problem ?? "") }
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text("Arras").font(.system(size: 15, weight: .semibold, design: .rounded))
                Text(status).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            if !manager.photos.isEmpty {
                Button {
                    _ = manager.toggleAllVisibility()
                } label: {
                    Image(systemName: anyVisible ? "eye" : "eye.slash")
                        .frame(width: 28, height: 26)
                }
                .buttonStyle(.borderless)
                .help(anyVisible ? "Hide all widgets" : "Show all widgets")
                .accessibilityLabel(anyVisible ? "Hide all widgets" : "Show all widgets")
            }
            Menu {
                Button("Photos or Videos…", systemImage: "photo", action: add)
                Button("Slideshow…", systemImage: "rectangle.stack") { AppDelegate.current?.addSpace() }
                Button("Linked Folder…", systemImage: "folder") { AppDelegate.current?.addFolderSpace() }
                Divider()
                Button("Paste as Widget", systemImage: "doc.on.clipboard") { AppDelegate.current?.pasteAsWidget() }
                    .disabled(!manager.pasteboardHasImage)
                Button("Capture Region…", systemImage: "viewfinder") { AppDelegate.current?.captureRegion() }
            } label: {
                Label("Add", systemImage: "plus")
            } primaryAction: {
                add()
            }
            .menuStyle(.borderedButton)
            .controlSize(.small)
            .fixedSize()
            .help("Add photos. Hold for more sources.")
        }
    }

    private var status: String {
        let total = roots.count
        guard total > 0 else { return "Nothing on your desktop yet" }
        let hidden = roots.filter { !$0.isVisible }.count
        let noun = total == 1 ? "widget" : "widgets"
        if hidden == 0 { return "\(total) \(noun) on your desktop" }
        if hidden == total { return "All \(total) \(noun) hidden" }
        return "\(total - hidden) showing · \(hidden) hidden"
    }

    private var empty: some View {
        VStack(spacing: 10) {
            Image(systemName: "photo.on.rectangle.angled").font(.system(size: 26)).foregroundStyle(.secondary)
            Text("Put a photo on your desktop").font(.headline)
            Text("Drop images on the menu bar icon, or choose some.")
                .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
            Button("Choose Photos…", action: add).buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity).padding(.vertical, 22).padding(.horizontal, 16)
    }

    // MARK: - Setups

    private var setupStrip: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 6) {
                ForEach(setups) { setup in
                    Button { activate(setup) } label: {
                        HStack(spacing: 6) {
                            if let first = setup.photos.first(where: { $0.desktopCollage == nil }),
                               let image = manager.thumbnail(for: first, size: 32) {
                                Image(nsImage: image).resizable().scaledToFill()
                                    .frame(width: 16, height: 16).clipShape(.rect(cornerRadius: 4))
                            } else {
                                Image(systemName: "rectangle.stack").font(.caption)
                            }
                            Text(setup.name).lineLimit(1)
                        }
                        .font(.callout)
                        .padding(.horizontal, 9).frame(height: 26)
                        .background(.quaternary.opacity(0.7), in: Capsule())
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .help("Switch the desktop to \(setup.name)")
                }
            }.padding(.horizontal, 12)
        }
        .scrollIndicators(.never)
    }

    private func undoBanner(_ name: String) -> some View {
        HStack {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            Text("Switched to \(name)").lineLimit(1)
            Spacer()
            Button("Undo") {
                do {
                    try manager.activateDesktopSetup(nil)
                    switchedFrom = nil
                    loadSetups()
                } catch { problem = error.localizedDescription }
            }.buttonStyle(.link)
        }
        .font(.callout)
        .padding(.horizontal, 10).frame(height: 30)
        .background(.quaternary.opacity(0.6), in: .rect(cornerRadius: 8))
    }

    /// Switching is reversible (the previous desktop is kept), so it happens immediately
    /// with an Undo instead of a confirmation that a transient popover would swallow.
    private func activate(_ setup: SavedDesktopSetup) {
        do {
            try manager.activateDesktopSetup(setup.id)
            switchedFrom = setup.name
            loadSetups()
        } catch { problem = error.localizedDescription }
    }

    private func loadSetups() {
        setups = (try? DesktopSetupLibrary.read(in: manager.storageDir).setups.sorted { $0.savedAt > $1.savedAt }) ?? []
    }

    // MARK: - Decoration

    #if ARRAS_APP_STORE
    private var decorationRow: some View {
        HStack(spacing: 8) {
            Image(systemName: "sparkles").foregroundStyle(Color.accentColor).frame(width: 18)
            Text("Decoration")
            Spacer()
            Menu {
                Button("Off") { decorations.setActiveDecoration(.none); manager.syncDesktopDecorationsAndFilmScheduler() }
                Divider()
                ForEach(DesktopDecorationKind.allCases.filter { $0 != .none }) { kind in
                    let unlocked = proStore.hasAccess(to: .decoration(kind))
                    Button {
                        if unlocked {
                            decorations.setActiveDecoration(kind)
                            manager.syncDesktopDecorationsAndFilmScheduler()
                        } else {
                            openDecorations()
                        }
                    } label: {
                        if decorations.activeDecoration == kind {
                            Label(kind.displayName, systemImage: "checkmark")
                        } else if unlocked {
                            Text(kind.displayName)
                        } else {
                            Label(kind.displayName, systemImage: "lock")
                        }
                    }
                }
                Divider()
                Button("All Decorations…", action: openDecorations)
            } label: {
                Text(decorations.activeDecoration.displayName)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
        }
        .font(.callout)
    }
    #endif

    // MARK: - Widgets

    private var widgetList: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(roots) { item in
                    QuickRow(manager: manager, item: item, open: { open(item.id) })
                }
            }.padding(.vertical, 4)
        }
        .frame(height: min(212, CGFloat(roots.count) * 42 + 8))
    }

    // MARK: - Footer

    private var footer: some View {
        HStack(spacing: 2) {
            Button { _ = manager.undoArrangement() } label: {
                Image(systemName: "arrow.uturn.backward").frame(width: 26, height: 24)
            }
            .disabled(!manager.canUndoArrangement).help("Undo arrangement")
            .accessibilityLabel("Undo arrangement")
            Button { _ = manager.redoArrangement() } label: {
                Image(systemName: "arrow.uturn.forward").frame(width: 26, height: 24)
            }
            .disabled(!manager.canRedoArrangement).help("Redo arrangement")
            .accessibilityLabel("Redo arrangement")
            Spacer()
            Button(action: openSettings) {
                Image(systemName: "gearshape").frame(width: 26, height: 24)
            }
            .help("Settings").accessibilityLabel("Settings")
            Button("Open Arras") { open(nil) }
                .buttonStyle(.bordered).controlSize(.small)
        }
        .buttonStyle(.borderless)
    }
}

/// One widget: open it, step a slideshow, or hide it without leaving the panel.
@MainActor
private struct QuickRow: View {
    @ObservedObject var manager: PhotoManager
    let item: PhotoItem
    let open: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 10) {
            Button(action: open) {
                HStack(spacing: 10) {
                    WorkspaceThumb(manager: manager, item: item, width: 36, height: 28)
                        .opacity(item.isVisible ? 1 : 0.45)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(manager.label(for: item)).lineLimit(1)
                            .foregroundStyle(item.isVisible ? .primary : .secondary)
                        if let detail { Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                    }
                    Spacer(minLength: 0)
                }.contentShape(Rectangle())
            }
            .help("Edit \(manager.label(for: item))")
            if !item.spaceImageFilenames.isEmpty {
                Button { _ = manager.nextFolderImage(item.id) } label: {
                    Image(systemName: "forward.fill").font(.caption).frame(width: 24, height: 24)
                }
                .help("Next photo").accessibilityLabel("Next photo in \(manager.label(for: item))")
            }
            if manager.isEffectivelyLocked(item) {
                Image(systemName: "lock.fill").font(.caption2).foregroundStyle(.secondary)
                    .help("Position locked").accessibilityLabel("Position locked")
            }
            Button { _ = manager.toggleVisibility(item.id) } label: {
                Image(systemName: item.isVisible ? "eye" : "eye.slash").frame(width: 24, height: 24)
            }
            .help(item.isVisible ? "Hide" : "Show")
            .accessibilityLabel(item.isVisible ? "Hide \(manager.label(for: item))" : "Show \(manager.label(for: item))")
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 12).frame(height: 42)
        .background(hovering ? Color.primary.opacity(0.06) : .clear, in: .rect(cornerRadius: 7))
        .padding(.horizontal, 4)
        .onHover { hovering = $0 }
    }

    private var detail: String? {
        if item.desktopCollage != nil { return "Collage · \(manager.collageMembers(item.id).count) photos" }
        if !item.spaceImageFilenames.isEmpty {
            return "\(item.folderImageIndex + 1) of \(item.spaceImageFilenames.count)"
        }
        return manager.visibilityExplanation(for: item)
    }
}
