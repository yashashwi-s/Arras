import SwiftUI
import ImageIO

@MainActor
struct WorkspaceThumb: View {
    let manager: PhotoManager
    let item: PhotoItem
    let width: CGFloat
    let height: CGFloat

    var body: some View {
        ZStack {
            Color.secondary.opacity(0.1)
            if item.desktopCollage != nil {
                HStack(spacing: 2) {
                    ForEach(manager.collageMembers(item.id).prefix(3)) { child in
                        if let image = manager.thumbnail(for: child, size: 128) {
                            Color.clear.overlay { Image(nsImage: image).resizable().scaledToFill() }.clipped()
                        }
                    }
                }
                if manager.collageMembers(item.id).isEmpty { Image(systemName: "square.grid.2x2") }
            } else if let image = manager.thumbnail(for: item, size: width > 64 ? 180 : 48) {
                Image(nsImage: image).resizable().scaledToFill()
            } else {
                Image(systemName: "photo").foregroundStyle(.secondary)
            }
        }
        .frame(width: width, height: height)
        .clipShape(.rect(cornerRadius: height > 50 ? 10 : 6))
        .contentShape(Rectangle())
        .accessibilityHidden(true)
    }
}

/// Reads a small copy of a screen's wallpaper off the main thread. Returns nil when the
/// file can't be read (dynamic wallpapers, sandbox limits), and callers fall back to the
/// drawn landscape.
enum DesktopWallpaper {
    static func thumbnail(for screen: NSScreen?) async -> NSImage? {
        guard let screen, let url = NSWorkspace.shared.desktopImageURL(for: screen) else { return nil }
        let result = await Task.detached(priority: .utility) { () -> CGImage? in
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
            let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                            kCGImageSourceCreateThumbnailWithTransform: true,
                                            kCGImageSourceThumbnailMaxPixelSize: 1024]
            return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        }.value
        guard !Task.isCancelled, let result else { return nil }
        return NSImage(cgImage: result, size: .zero)
    }
}

// The system wallpaper is optional. Dynamic wallpapers and sandboxed files can
// be inaccessible, so a drawn landscape keeps the workspace usable offline.
struct DeskBackdrop: View {
    var wallpaper: NSImage? = nil

    var body: some View {
        GeometryReader { geo in
            if let wallpaper {
                Image(nsImage: wallpaper).resizable().scaledToFill()
                    .frame(width: geo.size.width, height: geo.size.height).clipped()
            } else {
                Canvas { context, size in
                    let rect = CGRect(origin: .zero, size: size)
                    context.fill(Path(rect), with: .linearGradient(
                        Gradient(colors: [Color(red: 0.4, green: 0.62, blue: 0.78),
                                          Color(red: 0.97, green: 0.83, blue: 0.69)]),
                        startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height * 0.67)))
                    let sun = size.height * 0.19
                    context.fill(Path(ellipseIn: CGRect(x: size.width * 0.74, y: size.height * 0.2,
                                                        width: sun, height: sun)), with: .color(.white.opacity(0.78)))
                    let slopes: [[CGFloat]] = [
                        [0.34,0.48,0.42,0.52,0.46,0.34,0.51,0.59,0.53,0.56,0.42,0.37,0.44],
                        [0.42,0.5,0.62,0.65,0.61,0.57,0.63,0.68,0.7,0.67,0.55,0.49,0.45],
                        [0.59,0.61,0.64,0.73,0.8,0.83,0.78,0.74,0.7,0.62,0.57,0.5,0.52],
                        [0.66,0.69,0.73,0.8,0.85,0.89,0.88,0.86,0.81,0.79,0.75,0.68,0.63]
                    ]
                    for (index, heights) in slopes.enumerated() {
                        var path = Path()
                        path.move(to: CGPoint(x: 0, y: size.height))
                        for (i, y) in heights.enumerated() {
                            path.addLine(to: CGPoint(x: CGFloat(i) / 12 * size.width, y: y * size.height))
                        }
                        path.addLine(to: CGPoint(x: size.width, y: size.height))
                        path.closeSubpath()
                        context.fill(path, with: .color(Color(red: 0.1, green: 0.24, blue: 0.36)
                            .opacity(0.26 + Double(index) * 0.12)))
                    }
                }
            }
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Map Snapping

/// Snaps a dragged frame on the map to the display's edges and centre and to other
/// widgets' edges and centres. Works in screen coordinates; returns the guide lines hit.
enum MapSnap {
    struct Result: Equatable {
        var frame: CGRect
        var guideX: CGFloat?
        var guideY: CGFloat?
    }

    static func snap(_ frame: CGRect, display: CGRect, others: [CGRect], tolerance: CGFloat) -> Result {
        let xs = [display.minX, display.midX, display.maxX] + others.flatMap { [$0.minX, $0.midX, $0.maxX] }
        let ys = [display.minY, display.midY, display.maxY] + others.flatMap { [$0.minY, $0.midY, $0.maxY] }
        let x = nearest([frame.minX, frame.midX, frame.maxX], to: xs, tolerance: tolerance)
        let y = nearest([frame.minY, frame.midY, frame.maxY], to: ys, tolerance: tolerance)
        return Result(frame: frame.offsetBy(dx: x?.shift ?? 0, dy: y?.shift ?? 0), guideX: x?.target, guideY: y?.target)
    }

    private static func nearest(_ edges: [CGFloat], to targets: [CGFloat], tolerance: CGFloat) -> (shift: CGFloat, target: CGFloat)? {
        var best: (shift: CGFloat, target: CGFloat)?
        for edge in edges {
            for target in targets where abs(target - edge) <= tolerance && abs(target - edge) < abs(best?.shift ?? .infinity) {
                best = (target - edge, target)
            }
        }
        return best
    }
}

@MainActor
struct DesktopMap: View {
    @ObservedObject var manager: PhotoManager
    let open: (PhotoItem) -> Void
    var onMenuUpdate: (() -> Void)?
    @State private var displayID = ""
    @State private var wallpaper: NSImage?
    @State private var screens = NSScreen.screens
    @State private var hover: UUID?
    @State private var guides = MapSnap.Result(frame: .zero)

    private var screen: NSScreen? {
        screens.first { DisplayManager.identifier(for: $0) == displayID } ?? NSScreen.main ?? screens.first
    }

    var body: some View {
        let display = screen?.frame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let visible = manager.photos.filter { item in
            manager.visibilityExplanation(for: item) == nil &&
                manager.collageFrame(item).intersects(display)
        }.sorted { $0.stackOrder < $1.stackOrder }
        GeometryReader { geo in
            let scale = min(geo.size.width / display.width, geo.size.height / display.height)
            ZStack {
                DeskBackdrop(wallpaper: wallpaper).blur(radius: 15).scaleEffect(1.2).brightness(-0.18)
                ZStack(alignment: .topLeading) {
                    DeskBackdrop(wallpaper: wallpaper)
                    ForEach(visible) { item in
                        let frame = manager.collageFrame(item)
                        DeskPrint(manager: manager, item: item, display: display, scale: scale,
                                  highlight: hover == item.id || manager.selectedPhotoIDs.contains(item.id),
                                  others: visible.filter { $0.id != item.id }.map { manager.collageFrame($0) },
                                  guides: $guides, open: open, onMenuUpdate: onMenuUpdate)
                            .position(x: (frame.midX - display.minX) * scale,
                                      y: (display.maxY - frame.midY) * scale)
                            .onHover { inside in hover = inside ? item.id : nil }
                            .zIndex(item.desktopCollage == nil ? 1 : 0)
                    }
                    guideLines(display: display, scale: scale)
                    if visible.isEmpty {
                        Text("No visible widgets on this screen")
                            .font(.callout.weight(.medium)).padding(.horizontal, 12).padding(.vertical, 7)
                            .background(.regularMaterial, in: Capsule())
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                .frame(width: display.width * scale, height: display.height * scale)
                .clipped()
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .clipShape(.rect(cornerRadius: 12))
            .overlay(alignment: .bottomTrailing) {
                if screens.count > 1 {
                    Menu {
                        ForEach(screens, id: \.self) { screen in
                            Button(screen.localizedName) { displayID = DisplayManager.identifier(for: screen) }
                        }
                    } label: {
                        Label(screen?.localizedName ?? "Display", systemImage: "display")
                    }.menuStyle(.borderlessButton).fixedSize().padding(6)
                        .background(.regularMaterial, in: .rect(cornerRadius: 7)).padding(8)
                }
            }
        }
        .aspectRatio(display.width / max(1, display.height), contentMode: .fit)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in
            screens = NSScreen.screens
        }
        .task(id: screen.map(DisplayManager.identifier)) {
            wallpaper = nil
            wallpaper = await DesktopWallpaper.thumbnail(for: screen)
        }
    }

    private func guideLines(display: CGRect, scale: CGFloat) -> some View {
        Canvas { context, size in
            var path = Path()
            if let x = guides.guideX {
                let px = (x - display.minX) * scale
                path.move(to: CGPoint(x: px, y: 0)); path.addLine(to: CGPoint(x: px, y: size.height))
            }
            if let y = guides.guideY {
                let py = (display.maxY - y) * scale
                path.move(to: CGPoint(x: 0, y: py)); path.addLine(to: CGPoint(x: size.width, y: py))
            }
            context.stroke(path, with: .color(.yellow), style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

@MainActor
private struct DeskPrint: View {
    let manager: PhotoManager
    let item: PhotoItem
    let display: CGRect
    let scale: CGFloat
    let highlight: Bool
    let others: [CGRect]
    @Binding var guides: MapSnap.Result
    let open: (PhotoItem) -> Void
    let onMenuUpdate: (() -> Void)?
    @GestureState private var offset = CGSize.zero
    @GestureState private var zoom: CGFloat = 1
    /// Snap tolerance in map points, so it feels the same at every display size.
    private static let snapPoints: CGFloat = 5

    var body: some View {
        let frame = manager.collageFrame(item)
        let size = CGSize(width: max(9, frame.width * scale), height: max(9, frame.height * scale))
        let locked = manager.isEffectivelyLocked(item) || !item.depth.isInteractive
        decorated(artwork(size: size), size: size, locked: locked)
            .scaleEffect(zoom)
            .contentShape(Rectangle())
            .offset(offset)
            .gesture(drag(locked: locked))
            .simultaneousGesture(pinch(locked: locked))
            .onTapGesture { open(item) }
            .modifier(MapPrintAccessibility(label: manager.label(for: item), locked: locked, nudge: nudge,
                                            open: { open(item) }, move: move(by:)))
    }

    @ViewBuilder private func artwork(size: CGSize) -> some View {
        if item.desktopCollage != nil {
            RoundedRectangle(cornerRadius: 5).fill(.thinMaterial)
                .overlay { if manager.collageMembers(item.id).isEmpty { Image(systemName: "plus") } }
        } else if let image = manager.thumbnail(for: item, size: 128) {
            let radius = item.cornerRadius * scale
            Image(nsImage: image).resizable().scaledToFill()
                .frame(width: size.width, height: size.height)
                .clipShape(.rect(cornerRadius: radius))
                .contentShape(Rectangle())
                .overlay {
                    RoundedRectangle(cornerRadius: radius)
                        .stroke(Color(nsColor: item.borderColor), lineWidth: item.borderWidth * scale)
                }
                .padding(item.matWidth * scale)
                .background(item.matWidth > 0 ? Color(nsColor: item.matColor) : Color.clear)
                .rotationEffect(.degrees(item.tiltDegrees))
        } else {
            Image(systemName: "photo")
        }
    }

    private func decorated<Content: View>(_ content: Content, size: CGSize, locked: Bool) -> some View {
        content
            .frame(width: size.width, height: size.height)
            .opacity(max(0.25, item.opacity))
            .shadow(color: .black.opacity(0.27), radius: 3, y: 2)
            .overlay {
                if highlight { RoundedRectangle(cornerRadius: 3).stroke(.white, lineWidth: 1.5).padding(-3) }
            }
            .overlay(alignment: .topTrailing) {
                if locked && size.width > 22 && size.height > 18 {
                    Image(systemName: "lock.fill").font(.system(size: 7, weight: .bold)).foregroundStyle(.white)
                        .padding(3).background(.black.opacity(0.5), in: Circle()).padding(2)
                        .accessibilityHidden(true)
                }
            }
    }

    private func drag(locked: Bool) -> some Gesture {
        DragGesture(minimumDistance: 3, coordinateSpace: .global)
            .updating($offset) { value, state, _ in if !locked { state = snapped(value.translation).offset } }
            .onChanged { value in if !locked { guides = snapped(value.translation).result } }
            .onEnded { value in
                guides = MapSnap.Result(frame: .zero)
                move(by: snapped(value.translation).offset)
            }
    }

    private func pinch(locked: Bool) -> some Gesture {
        MagnifyGesture()
            .updating($zoom) { value, state, _ in if !locked && item.desktopCollage == nil { state = value.magnification } }
            .onEnded { value in resize(by: value.magnification) }
    }

    /// Twenty desktop points per VoiceOver move, expressed in map points.
    private var nudge: CGFloat { 20 * scale }

    /// The drag translation after snapping, plus the guides it hit.
    private func snapped(_ translation: CGSize) -> (offset: CGSize, result: MapSnap.Result) {
        guard scale > 0 else { return (translation, MapSnap.Result(frame: .zero)) }
        let frame = manager.collageFrame(item)
        let proposed = frame.offsetBy(dx: translation.width / scale, dy: -translation.height / scale)
        // Command or Option moves freely, and the Snapping preference applies, as on the desktop.
        let flags = NSEvent.modifierFlags
        guard SnapEngine.shared.isEnabled, !flags.contains(.command), !flags.contains(.option) else {
            return (translation, MapSnap.Result(frame: proposed))
        }
        let result = MapSnap.snap(proposed, display: display, others: others, tolerance: Self.snapPoints / scale)
        let offset = CGSize(width: (result.frame.minX - frame.minX) * scale, height: -(result.frame.minY - frame.minY) * scale)
        return (offset, result)
    }

    private func resize(by magnification: CGFloat) {
        guard magnification.isFinite, abs(magnification - 1) > 0.02, item.desktopCollage == nil,
              let live = manager.photos.first(where: { $0.id == item.id }),
              !manager.isEffectivelyLocked(live), live.depth.isInteractive,
              let window = manager.windows[live.id] else { return }
        manager.resize(live.id, to: window.photoFrame.width * magnification)
        onMenuUpdate?()
    }

    private func move(by delta: CGSize) {
        guard let live = manager.photos.first(where: { $0.id == item.id }),
              !manager.isEffectivelyLocked(live), live.depth.isInteractive,
              !manager.hasArrangementInteraction(affecting: [live.id]),
              let window = manager.windows[live.id], scale > 0 else { return }
        var frame = window.photoFrame.offsetBy(dx: delta.width / scale, dy: -delta.height / scale)
        frame.origin.x = min(max(display.minX, frame.minX), max(display.minX, display.maxX - frame.width))
        frame.origin.y = min(max(display.minY, frame.minY), max(display.minY, display.maxY - frame.height))
        if live.desktopCollage != nil {
            manager.moveCollage(live.id, to: frame, finished: true)
        } else {
            window.onCollageDragBegan?(false)
            let target = window.onCollageDragProposed?(frame, NSEvent.modifierFlags.contains(.option)) ?? frame
            window.setPhotoFrame(target)
            if window.onCollageDragEnded?() != true {
                NotificationCenter.default.post(name: .desktopPhotoMoved, object: window)
            }
        }
        onMenuUpdate?()
    }
}

/// VoiceOver for a widget on the map: open it, or move it without dragging.
private struct MapPrintAccessibility: ViewModifier {
    let label: String
    let locked: Bool
    let nudge: CGFloat
    let open: () -> Void
    let move: (CGSize) -> Void

    func body(content: Content) -> some View {
        content
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(label)
            .accessibilityValue(locked ? "Position locked" : "")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { open() }
            .accessibilityAction(named: "Move Left") { move(CGSize(width: -nudge, height: 0)) }
            .accessibilityAction(named: "Move Right") { move(CGSize(width: nudge, height: 0)) }
            .accessibilityAction(named: "Move Up") { move(CGSize(width: 0, height: -nudge)) }
            .accessibilityAction(named: "Move Down") { move(CGSize(width: 0, height: nudge)) }
            .help(label + (locked ? " · Position locked" : " · Drag to move, pinch to resize, click to edit"))
    }
}
