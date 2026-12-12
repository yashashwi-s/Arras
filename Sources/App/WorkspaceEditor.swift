import SwiftUI

// MARK: - Workspace Editor

/// Editing one widget happens in place, in the main window: the photo stays in view at the
/// top and every control sits in one of the tabs below it. Sheets are kept only for edits
/// that need an explicit Apply (crop and rotate rewrite the stored image) or that manage
/// several photos (slideshow contents, Photo Tools).
@MainActor
struct WorkspaceEditor: View {
    @ObservedObject var manager: PhotoManager
    let item: PhotoItem
    let onMenuUpdate: (() -> Void)?
    let back: () -> Void
    let slideshow: (UUID) -> Void
    let tools: () -> Void

    private enum Panel: String, CaseIterable {
        case style = "Style"
        #if ARRAS_APP_STORE
        case effects = "Effects"
        #endif
        case position = "Position"
        case media = "Photo"
        case behaviour = "Behavior"
    }
    @State private var panel = Panel.style
    @State private var name = ""
    @State private var rename = false
    @State private var cropping = false
    @State private var wallpaper: NSImage?
    #if ARRAS_APP_STORE
    @State private var effect: EffectCategory
    #endif
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var id: UUID { item.id }

    init(manager: PhotoManager, item: PhotoItem, onMenuUpdate: (() -> Void)?,
         back: @escaping () -> Void, slideshow: @escaping (UUID) -> Void, tools: @escaping () -> Void) {
        self.manager = manager
        self.item = item
        self.onMenuUpdate = onMenuUpdate
        self.back = back
        self.slideshow = slideshow
        self.tools = tools
        #if ARRAS_APP_STORE
        _effect = State(initialValue: EffectCategory.firstActive(in: item) ?? .googlyEyes)
        #endif
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            if item.desktopCollage != nil {
                collage
            } else {
                preview
                if let why = manager.visibilityExplanation(for: item) {
                    Label(why, systemImage: "info.circle").font(.caption).foregroundStyle(.secondary)
                        .padding(.top, 6)
                }
                Picker("Edit", selection: $panel) {
                    ForEach(Panel.allCases, id: \.self) { page in
                        Text(page == .media && !item.spaceImageFilenames.isEmpty ? "Slideshow" : page.rawValue)
                            .tag(page)
                    }
                }
                .labelsHidden().pickerStyle(.segmented).padding(.vertical, 10)
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        switch panel {
                        case .style: style
                        #if ARRAS_APP_STORE
                        case .effects: effects
                        #endif
                        case .position: position
                        case .media: media
                        case .behaviour:
                            PhotoRowView(item: item, manager: manager, onMenuUpdate: onMenuUpdate,
                                         onEditSlideshow: slideshow, controlsOnly: true)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.bottom, 16)
                }
                .id(panel)
            }
        }
        .padding(.horizontal, 17)
        .task(id: screenID) { wallpaper = await DesktopWallpaper.thumbnail(for: screen) }
        .alert("Rename widget", isPresented: $rename) {
            TextField("Name", text: $name)
            Button("Cancel", role: .cancel) {}
            Button("Save") {
                manager.renamePhoto(id, to: name.trimmingCharacters(in: .whitespacesAndNewlines))
                onMenuUpdate?()
            }
        }
        .sheet(isPresented: $cropping, onDismiss: { onMenuUpdate?() }) {
            ReferenceInspector(item: item, manager: manager)
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 10) {
            Button(action: back) {
                Image(systemName: "chevron.left").frame(width: 22, height: 26).contentShape(Rectangle())
            }
            .keyboardShortcut(.escape, modifiers: [])
            .help("Back to Desktop").accessibilityLabel("Back")
            Button {
                name = manager.label(for: item)
                rename = true
            } label: {
                HStack(spacing: 6) {
                    Text(manager.label(for: item)).font(.title3.weight(.semibold)).lineLimit(1)
                    Image(systemName: "pencil").font(.caption).foregroundStyle(.secondary)
                }
            }
            .help("Rename").accessibilityLabel("Rename \(manager.label(for: item))")
            Spacer()
            Button { _ = manager.toggleVisibility(id); onMenuUpdate?() } label: {
                Image(systemName: item.isVisible ? "eye" : "eye.slash").frame(width: 26, height: 26)
            }
            .help(item.isVisible ? "Hide widget" : "Show widget")
            .accessibilityLabel(item.isVisible ? "Hide widget" : "Show widget")
            Button("Done", action: back).buttonStyle(.borderedProminent).controlSize(.small)
        }
        .buttonStyle(.plain)
        .frame(height: 51)
    }

    // MARK: - Preview

    /// The widget drawn on the wallpaper of the screen it's on, so a look can be judged
    /// against what's actually behind it.
    private var preview: some View {
        ZStack {
            DeskBackdrop(wallpaper: wallpaper)
            rendered(item, size: CGSize(width: 232, height: 140))
                .shadow(color: .black.opacity(0.22), radius: 6, y: 3)
            #if ARRAS_APP_STORE
            if item.backNote?.hasContent == true {
                VStack {
                    Spacer()
                    HStack {
                        Spacer()
                        Button { manager.toggleBackNoteFlip(id) } label: {
                            Label("Flip Over", systemImage: "rectangle.portrait.rotate")
                        }
                        .controlSize(.small)
                        .disabled(!item.isVisible)
                        .help("Turn the widget over on the desktop to show its back note")
                    }
                }.padding(10)
            }
            #endif
        }
        .frame(height: 158)
        .clipShape(.rect(cornerRadius: 12))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Preview of \(manager.label(for: item))")
    }

    private var screen: NSScreen? {
        let frame = manager.collageFrame(item)
        let center = CGPoint(x: frame.midX, y: frame.midY)
        return NSScreen.screens.first { $0.frame.contains(center) } ?? NSScreen.main
    }

    private var screenID: String { screen.map(DisplayManager.identifier) ?? "" }

    @ViewBuilder private func rendered(_ photo: PhotoItem, size: CGSize) -> some View {
        if let thumb = manager.thumbnail(for: photo, size: 256),
           let image = PhotoAppearancePreview.image(photo: photo, thumbnail: thumb, size: size) {
            Image(nsImage: image).resizable().frame(width: size.width, height: size.height)
        } else {
            Image(systemName: "photo").font(.title).foregroundStyle(.secondary)
        }
    }

    // MARK: - Style

    private var style: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 6) {
                ForEach(StylePreset.allCases, id: \.rawValue) { preset in
                    let active = item.stylePreset == preset.rawValue
                    Button {
                        manager.applyPreset(id, preset)
                        onMenuUpdate?()
                    } label: {
                        VStack(spacing: 5) {
                            rendered(preset.applying(to: item), size: CGSize(width: 56, height: 44))
                                .frame(maxWidth: .infinity, minHeight: 56)
                                .background(.quaternary.opacity(0.6), in: .rect(cornerRadius: 8))
                                .overlay {
                                    RoundedRectangle(cornerRadius: 8)
                                        .strokeBorder(active ? Color.accentColor : .clear, lineWidth: 2)
                                }
                            Text(preset.displayName).font(.caption).lineLimit(1).minimumScaleFactor(0.85)
                                .foregroundStyle(active ? Color.accentColor : .primary)
                        }
                    }
                    .buttonStyle(.plain).help(preset.detail)
                    .accessibilityLabel(preset.displayName)
                    .accessibilityAddTraits(active ? [.isSelected] : [])
                }
            }
            Text(item.stylePreset.flatMap(StylePreset.init(rawValue:))?.detail ?? "Custom look")
                .font(.caption).foregroundStyle(.secondary)
            Divider()
            FrameInspector(item: item, manager: manager, embed: .adjust)
        }
    }

    // MARK: - Effects

    #if ARRAS_APP_STORE
    private var effects: some View {
        VStack(alignment: .leading, spacing: 12) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 3), spacing: 6) {
                ForEach(EffectCategory.allCases) { category in
                    effectChip(category)
                }
            }
            FrameInspector(item: item, manager: manager, embed: .effect(effect))
                .id(effect)
        }
    }

    private func effectChip(_ category: EffectCategory) -> some View {
        let selected = effect == category
        let on = isActive(category)
        return Button {
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.15)) { effect = category }
        } label: {
            HStack(spacing: 7) {
                Image(systemName: symbol(category)).font(.system(size: 13, weight: .medium)).frame(width: 16)
                Text(category.title).lineLimit(1).minimumScaleFactor(0.8)
                Spacer(minLength: 0)
                if on {
                    Circle().fill(selected ? Color.white : Color.accentColor).frame(width: 6, height: 6)
                        .accessibilityHidden(true)
                }
            }
            .font(.callout.weight(selected ? .semibold : .regular))
            .foregroundStyle(selected ? Color.white : .primary)
            .padding(.horizontal, 10).frame(height: 32)
            .background(selected ? Color.accentColor : Color.primary.opacity(0.06), in: .rect(cornerRadius: 8))
            .contentShape(.rect(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(category.title)
        .accessibilityValue(on ? "On" : "Off")
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }

    private func isActive(_ category: EffectCategory) -> Bool {
        switch category {
        case .googlyEyes: item.googlyEyes?.isEnabled == true
        case .subjectCutout: item.subjectEffect?.isActive == true
        case .filmLab: item.filmLab != nil
        case .frameMaterial: item.resolvedFrameMaterial != .none
        case .hangingFrame: item.hangingFrame?.isActive == true
        case .backNote: item.backNote?.hasContent == true
        }
    }

    private func symbol(_ category: EffectCategory) -> String {
        switch category {
        case .googlyEyes: "eyes"
        case .subjectCutout: "person.crop.square"
        case .filmLab: "film"
        case .frameMaterial: "square.dashed.inset.filled"
        case .hangingFrame: "pin"
        case .backNote: "note.text"
        }
    }
    #endif

    // MARK: - Position

    private var position: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("Layer", selection: Binding(get: { item.depth }, set: { manager.setDepth(id, $0); onMenuUpdate?() })) {
                ForEach(WidgetDepth.allCases, id: \.rawValue) { Text($0.displayName).tag($0) }
            }.disabled(item.collageParentID != nil)
            if item.collageParentID != nil {
                Text("The collage controls this layer.").font(.caption).foregroundStyle(.secondary)
            } else if let caveat = item.depth.caveat {
                Text(caveat).font(.caption).foregroundStyle(.secondary)
            }
            WorkspaceSlider(label: "Width", value: item.widgetWidth,
                            limits: min(48, item.widgetWidth)...max(900, item.widgetWidth)) {
                manager.resize(id, to: $0)
                onMenuUpdate?()
            }.disabled(manager.isEffectivelyLocked(item))
            WorkspaceSlider(label: "Opacity", value: item.opacity * 100, limits: 10...100, suffix: "%") {
                _ = manager.setOpacity(id, $0 / 100)
                onMenuUpdate?()
            }
            Divider()
            Toggle("Lock position", isOn: Binding(get: { manager.isEffectivelyLocked(item) },
                                                  set: { _ in manager.toggleLock(id); onMenuUpdate?() }))
                .disabled(!item.depth.isInteractive)
            Toggle("Only show in this Space", isOn: Binding(get: { item.isSpaceBound },
                                                           set: { manager.setSpaceBound(id, $0); onMenuUpdate?() }))
                .disabled(item.collageParentID != nil)
            Toggle("Reveal on hover", isOn: Binding(get: { item.revealOnHover },
                                                     set: { manager.setRevealOnHover(id, $0); onMenuUpdate?() }))
                .disabled(!item.depth.isInteractive)
            Text("Drag the widget on your desktop to move it. Arrow keys nudge selected widgets.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .toggleStyle(.switch).controlSize(.small)
    }

    // MARK: - Photo

    private var media: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !item.spaceImageFilenames.isEmpty {
                HStack {
                    Button { _ = manager.prevFolderImage(id) } label: { Image(systemName: "backward.end.fill") }
                        .help("Previous photo").accessibilityLabel("Previous photo")
                    Text("\(item.folderImageIndex + 1) of \(item.spaceImageFilenames.count)").monospacedDigit()
                    Button { _ = manager.nextFolderImage(id) } label: { Image(systemName: "forward.end.fill") }
                        .help("Next photo").accessibilityLabel("Next photo")
                    Spacer()
                    if item.allowsManualMediaEditing {
                        Button("Edit Slideshow…") { slideshow(id) }
                    }
                }
                Text("Timing, order and fit are in Behavior.").font(.caption).foregroundStyle(.secondary)
                Divider()
            }
            mediaAction("Crop & Rotate…", "crop.rotate",
                        "Straighten, flip or crop. The original file is kept.") { cropping = true }
            mediaAction("Photo Tools…", "wand.and.stars",
                        "Remove backgrounds and make quick fixes.", action: tools)
            mediaAction("Show in Finder", "folder",
                        "The copy Arras keeps in its library.") { manager.revealStoredMedia(id) }
            #if ARRAS_APP_STORE
            if ArrasSyncAvailability.isBuiltIn, ArrasProStore.shared.hasProAccess,
               item.media.kind == .still, item.desktopCollage == nil {
                mediaAction("Send to iPhone & iPad", "iphone.and.arrow.forward",
                            "Adds this photo and its note to Arras on your other devices.") {
                    let inbox = MacSyncInbox.shared(for: manager)
                    if inbox.send(item) { Task { await inbox.syncNow(allowed: true) } }
                }
            }
            #endif
        }
    }

    private func mediaAction(_ title: String, _ icon: String, _ detail: String,
                             action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 11) {
                Image(systemName: icon).font(.system(size: 15)).foregroundStyle(Color.accentColor).frame(width: 22)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).fontWeight(.medium)
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 12).frame(height: 48)
            .background(Color.primary.opacity(0.045), in: .rect(cornerRadius: 9))
            .contentShape(.rect(cornerRadius: 9))
        }
        .buttonStyle(.plain)
    }

    // MARK: - Collage

    private var collage: some View {
        ScrollView {
            VStack(spacing: 14) {
                if manager.collageMembers(id).isEmpty {
                    ContentUnavailableView("Empty collage", systemImage: "square.grid.2x2",
                                           description: Text("Drag desktop photos onto the collage to add them."))
                }
                Button("Edit Layout & Labels…") { manager.requestCollageEditor(id) }
                    .buttonStyle(.borderedProminent)
                DesktopCollageRow(item: item, manager: manager, onMenuUpdate: onMenuUpdate, onEditSlideshow: slideshow)
            }
        }
    }
}

/// Stages locally so the existing persistence and undo path sees one change per drag.
private struct WorkspaceSlider: View {
    let label: String
    let value: Double
    let limits: ClosedRange<Double>
    var suffix = " pt"
    let apply: (Double) -> Void
    @State private var draft: Double?

    var body: some View {
        HStack {
            Text(label).frame(width: 64, alignment: .leading)
            Slider(value: Binding(get: { draft ?? value }, set: { draft = $0 }),
                   in: limits, step: 1) { editing in
                if !editing, let draft {
                    apply(draft)
                    self.draft = nil
                }
            }.accessibilityLabel(label)
            Text("\(Int((draft ?? value).rounded()))\(suffix)").monospacedDigit()
                .frame(width: 56, alignment: .trailing).foregroundStyle(.secondary)
        }
    }
}
