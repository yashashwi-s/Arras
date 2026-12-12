import AppKit
import SwiftUI

// MARK: - Study Window

/// A floating, resizable window with the full study tools, for keeping a reference beside the
/// app you draw or paint in. It is a tool window like Settings: `PhotoManager` still owns every
/// desktop widget, and this window only reads thumbnails. One study window exists at a time.
@MainActor
final class ReferenceStudyWindow: NSObject, NSWindowDelegate {
    static let shared = ReferenceStudyWindow()

    private var panel: NSPanel?
    private var model: ReferenceStudyModel?

    var isOpen: Bool { panel?.isVisible == true }
    /// The open panel, for tests.
    var window: NSWindow? { panel }
    var selectedID: UUID? { model?.selected }

    /// Opens or refocuses the window on `selected`, stepping through `items` with the arrows.
    func show(manager: PhotoManager, items: [UUID], selected: UUID) {
        if let model, model.manager === manager {
            model.itemIDs = items
            model.selected = selected
        } else {
            panel?.close()
            panel = nil
            let model = ReferenceStudyModel(manager: manager, itemIDs: items, selected: selected)
            self.model = model
            panel = makePanel(model: model)
        }
        panel?.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    func close() { panel?.close() }

    private func makePanel(model: ReferenceStudyModel) -> NSPanel {
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 560, height: 680),
                            styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView],
                            backing: .buffered, defer: false)
        panel.title = "Reference Study"
        panel.titlebarAppearsTransparent = true
        panel.isFloatingPanel = true
        panel.level = .floating
        // Stay visible over a drawing app, in every Space and beside full-screen apps.
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isReleasedWhenClosed = false
        panel.minSize = NSSize(width: 380, height: 460)
        panel.delegate = self
        panel.contentView = NSHostingView(rootView: ReferenceStudyView(model: model, manager: model.manager,
                                                                      onOpacity: { [weak panel] in panel?.alphaValue = $0 }))
        if !panel.setFrameUsingName("ArrasReferenceStudyWindow") { panel.center() }
        panel.setFrameAutosaveName("ArrasReferenceStudyWindow")
        return panel
    }

    func windowWillClose(_ notification: Notification) {
        // Opacity is per session: a reopened window always starts fully visible.
        panel?.alphaValue = 1
        model?.opacity = 1
    }
}

@MainActor
final class ReferenceStudyModel: ObservableObject {
    let manager: PhotoManager
    @Published var itemIDs: [UUID]
    @Published var selected: UUID
    @Published var opacity = 1.0

    init(manager: PhotoManager, itemIDs: [UUID], selected: UUID) {
        self.manager = manager
        self.itemIDs = itemIDs
        self.selected = selected
    }
}

struct ReferenceStudyView: View {
    @ObservedObject var model: ReferenceStudyModel
    @ObservedObject var manager: PhotoManager
    @ObservedObject private var store = ArrasProStore.shared
    let onOpacity: (Double) -> Void
    @State private var offeringReference = false
    @State private var practice = false

    private var items: [PhotoItem] {
        model.itemIDs.compactMap { id in manager.photos.first { $0.id == id && $0.desktopCollage == nil } }
    }
    private var current: PhotoItem? { items.first { $0.id == model.selected } ?? items.first }
    private var position: Int? { current.flatMap { item in items.firstIndex { $0.id == item.id } } }

    var body: some View {
        VStack(spacing: 10) {
            header
            if let item = current, let photo = manager.studyImage(for: item, maxPixel: 2400) {
                StudyCanvas(image: Image(nsImage: photo), aspect: photo.size.width / max(1, photo.size.height),
                            source: photo.cgImage(forProposedRect: nil, context: nil, hints: nil),
                            fullTools: store.hasReferenceAccess, onUpgrade: { offeringReference = true })
                    .id(item.id)
                if !item.reference.note.isEmpty {
                    Text(item.reference.note).font(.callout).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading).lineLimit(3).textSelection(.enabled)
                }
            } else {
                ContentUnavailableView("This reference is no longer in your library", systemImage: "photo")
                    .frame(maxHeight: .infinity)
            }
        }
        .padding(.horizontal, 14).padding(.bottom, 14).padding(.top, 30)
        .frame(minWidth: 380, minHeight: 460)
        .controlSize(.small)
        .sheet(isPresented: $offeringReference) { ReferenceUpgradeSheet(store: store) }
        .sheet(isPresented: $practice) {
            DrawingSession(count: items.count, fullTools: store.hasReferenceAccess,
                           onUpgrade: { practice = false; offeringReference = true }) { index in
                if items.indices.contains(index), let photo = manager.studyImage(for: items[index], maxPixel: 1400) {
                    Image(nsImage: photo).resizable().scaledToFit()
                }
            }.frame(width: 520, height: 520)
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Button { step(-1) } label: { Image(systemName: "chevron.left") }
                .keyboardShortcut(.leftArrow, modifiers: [.command])
                .disabled((position ?? 0) == 0).help("Previous reference (⌘←)")
                .accessibilityLabel("Previous reference")
            Button { step(1) } label: { Image(systemName: "chevron.right") }
                .keyboardShortcut(.rightArrow, modifiers: [.command])
                .disabled((position ?? 0) >= items.count - 1).help("Next reference (⌘→)")
                .accessibilityLabel("Next reference")
            VStack(alignment: .leading, spacing: 1) {
                Text(current.map { manager.label(for: $0) } ?? "Reference").fontWeight(.semibold).lineLimit(1)
                if let position, items.count > 1 {
                    Text("\(position + 1) of \(items.count)").font(.caption).foregroundStyle(.secondary).monospacedDigit()
                }
            }
            Spacer()
            Image(systemName: "circle.lefthalf.filled").foregroundStyle(.secondary).accessibilityHidden(true)
            Slider(value: Binding(get: { model.opacity }, set: { model.opacity = $0; onOpacity($0) }), in: 0.35...1)
                .frame(width: 90)
                .accessibilityLabel("Window opacity")
                .help("See through to the app behind")
            Button { practice = true } label: { Image(systemName: "timer") }
                .disabled(items.isEmpty)
                .help("Timed drawing with these references")
                .accessibilityLabel("Timed drawing")
        }
        .buttonStyle(.borderless)
    }

    private func step(_ delta: Int) {
        guard let position else { return }
        let next = position + delta
        guard items.indices.contains(next) else { return }
        model.selected = items[next].id
    }
}
