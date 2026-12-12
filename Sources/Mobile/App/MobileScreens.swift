import SwiftUI

struct WidgetStudio: View {
    let photos: [MobilePrint]
    @Binding var chosenID: UUID?
    /// Opens the editor on the crop for a widget shape.
    var adjustCrop: (MobilePrint, PrintFraming.Shape) -> Void = { _, _ in }
    @State private var placement = "Home"
    @State private var format = MobileWidgetSize.medium
    @State private var content = "One photo"
    @State private var lockStyle = "Circle"
    @State private var flip = false

    private var current: MobilePrint? { photos.first { $0.id == chosenID } ?? photos.first }
    private var formats: [MobileWidgetSize] {
        if #available(iOS 27, *) { return MobileWidgetSize.allCases }
        return UIDevice.current.userInterfaceIdiom == .pad ? MobileWidgetSize.allCases : [.small, .medium, .large]
    }

    /// The crop the current preview shows.
    private var previewShape: PrintFraming.Shape { placement == "Home" ? format.shape : .square }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    Picker("Placement", selection: $placement) {
                        ForEach(["Home", "Lock Screen", "StandBy"], id: \.self) { Text($0) }
                    }.pickerStyle(.segmented)
                    if let current {
                        preview(current)
                        if placement == "Home" {
                            Picker("Size", selection: $format) {
                                ForEach(formats) { Text($0.rawValue).tag($0) }
                            }.pickerStyle(.segmented)
                            Picker("Show", selection: $content) {
                                ForEach(["One photo", "Shuffle"], id: \.self) { Text($0) }
                            }.pickerStyle(.segmented)
                        } else if placement == "Lock Screen" {
                            Picker("Lock Screen", selection: $lockStyle) {
                                ForEach(["Circle", "Note"], id: \.self) { Text($0) }
                            }.pickerStyle(.segmented)
                        }
                        Button {
                            adjustCrop(current, previewShape)
                        } label: {
                            Label("Adjust \(previewShape.title) Crop…", systemImage: "crop")
                        }
                        .buttonStyle(.bordered)
                        MobileFilmstrip(photos: photos, selection: $chosenID)
                        Label(howToAdd, systemImage: "hand.tap")
                            .font(.footnote).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        ContentUnavailableView("Add a photo in Library", systemImage: "photo")
                    }
                }.padding(18).frame(maxWidth: 610).frame(maxWidth: .infinity)
            }
            .navigationTitle("Widgets")
            .onChange(of: chosenID) { _, _ in flip = false }
            .onChange(of: placement) { _, _ in flip = false }
        }
    }

    private var howToAdd: String {
        switch placement {
        case "Lock Screen":
            "Touch and hold the Lock Screen, tap Customize, then tap the widget area and choose Arras."
        case "StandBy":
            "Add an Arras widget to your Home Screen. It appears in StandBy when your iPhone is charging on its side."
        default:
            content == "Shuffle"
                ? "Touch and hold the Home Screen, tap Edit, then Add Widget, and choose Arras. Leave Photo empty to shuffle every hour."
                : "Touch and hold the Home Screen, tap Edit, then Add Widget, and choose Arras. Touch and hold the widget to pick this photo."
        }
    }

    private func next(to photo: MobilePrint) -> MobilePrint {
        let index = photos.firstIndex { $0.id == photo.id } ?? 0
        return photos[(index + 1) % photos.count]
    }

    @ViewBuilder private func preview(_ photo: MobilePrint) -> some View {
        ZStack {
            if placement == "StandBy" {
                Color.black
                HStack(spacing: 14) {
                    WidgetPreview(photo: photo, size: .small, width: 150)
                    WidgetPreview(photo: next(to: photo), size: .small, width: 150)
                }.padding(.vertical, 40)
            } else {
                WallpaperBackdrop(image: photo.image)
                if placement == "Lock Screen" {
                    VStack(spacing: 18) {
                        Text(Date.now, style: .time).font(.system(size: 56, weight: .semibold, design: .rounded))
                        switch lockStyle {
                        case "Circle":
                            CroppedPhoto(image: photo.image, framing: photo.framing)
                                .frame(width: 68, height: 68).clipShape(Circle())
                        default:
                            VStack(alignment: .leading, spacing: 2) {
                                Text(photo.location.isEmpty ? photo.name : photo.location).font(.headline)
                                Text(photo.note.isEmpty ? "Write on the back of this photo in Library" : photo.note).lineLimit(2)
                            }
                            .frame(maxWidth: 220, alignment: .leading)
                        }
                    }.foregroundStyle(.white).multilineTextAlignment(.center).padding()
                } else {
                    VStack(spacing: 8) {
                        WidgetPreview(photo: photo, size: format, width: previewWidth, flipped: flip)
                            .onTapGesture { flip.toggle() }
                            .accessibilityAddTraits(.isButton)
                            .accessibilityHint("Turns the photo over")
                        Text("Arras").font(.footnote.weight(.medium)).foregroundStyle(.white)
                        if content == "Shuffle" {
                            HStack(spacing: 28) {
                                Button { flip.toggle() } label: { Label("Flip", systemImage: "arrow.left.arrow.right") }
                                Button { chosenID = next(to: photo).id } label: { Label("Next", systemImage: "forward.end.fill") }
                            }.foregroundStyle(.white)
                        }
                    }.padding(.vertical, 28)
                }
            }
        }.frame(maxWidth: .infinity, minHeight: 254)
            .clipShape(.rect(cornerRadius: 22))
    }

    private var previewWidth: CGFloat {
        switch format {
        case .small: 150
        case .medium: 320
        case .large: 290
        case .extraLarge: 340
        }
    }
}

struct PhotoFrameSetup: View {
    let photos: [MobilePrint]
    var unlocked = true
    var tierName = "Arras Pro"
    var showPaywall: () -> Void = {}
    @State private var seconds = 30
    @State private var clock = true
    @State private var shuffle = false
    /// The photos to play, carried in the presented item so the player never sees a stale,
    /// empty list (setting a separate state and a Bool together raced the presentation).
    @State private var session: FrameSession?

    var body: some View {
        NavigationStack {
            Form {
                if let first = photos.first {
                    Section {
                        MobileArtwork(photo: first, shape: .photo).frame(height: 220).padding(14)
                            .frame(maxWidth: .infinity)
                    }
                    Section("Slideshow") {
                        Picker("Change photo", selection: $seconds) {
                            Text("Every 5 seconds").tag(5)
                            Text("Every 30 seconds").tag(30)
                            Text("Every minute").tag(60)
                            Text("Every 5 minutes").tag(300)
                        }
                        Toggle("Shuffle", isOn: $shuffle)
                        Toggle("Show clock", isOn: $clock)
                    }
                    Section {
                        Button {
                            guard unlocked else { showPaywall(); return }
                            session = FrameSession(photos: shuffle ? photos.shuffled() : photos)
                        } label: {
                            Label(photos.count == 1 ? "Play 1 photo" : "Play \(photos.count) photos", systemImage: unlocked ? "play.fill" : "lock.fill")
                                .frame(maxWidth: .infinity)
                        }
                    } footer: {
                        if !unlocked { Text("Photo Frame is part of \(tierName).") }
                    }
                } else {
                    ContentUnavailableView("Add photos in Library", systemImage: "photo")
                }
            }
            .navigationTitle("Photo Frame")
            .fullScreenCover(item: $session) { session in
                FramePlayer(photos: session.photos, clock: clock, interval: seconds)
            }
        }
    }
}

private struct FrameSession: Identifiable {
    let id = UUID()
    let photos: [MobilePrint]
}

private struct FramePlayer: View {
    let photos: [MobilePrint]
    let clock: Bool
    let interval: Int
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var phase
    @State private var step = 0
    @State private var playing = true
    @State private var flipped = false
    @State private var controls = true

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if !photos.isEmpty {
                // A full-screen frame shows each photo whole, in its own shape.
                MobileArtwork(photo: photos[step % photos.count], flipped: flipped, shape: .photo)
                    .padding(16)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .id(step).transition(.opacity)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.35), value: step)
                    .contentShape(Rectangle()).onTapGesture { controls.toggle() }
            }
            VStack {
                HStack {
                    if clock {
                        TimelineView(.everyMinute) { time in
                            Text(time.date, style: .time).font(.title.weight(.medium)).shadow(radius: 4)
                        }
                    }
                    Spacer()
                    // Always reachable, even with nothing to show.
                    if controls || photos.isEmpty { Button("Done") { dismiss() }.buttonStyle(.bordered) }
                }
                Spacer()
                if controls && !photos.isEmpty {
                    HStack(spacing: 24) {
                        Button { step += photos.count - 1; flipped = false } label: {
                            Image(systemName: "backward.end.fill")
                        }.accessibilityLabel("Previous")
                        Button { playing.toggle() } label: {
                            Image(systemName: playing ? "pause.fill" : "play.fill")
                        }.accessibilityLabel(playing ? "Pause" : "Play")
                        Button { step += 1; flipped = false } label: {
                            Image(systemName: "forward.end.fill")
                        }.accessibilityLabel("Next")
                        Button { flipped.toggle() } label: {
                            Image(systemName: "arrow.left.arrow.right")
                        }.accessibilityLabel("Flip")
                    }.font(.title3).padding().background(.ultraThinMaterial, in: Capsule())
                }
            }.padding(20).foregroundStyle(.white).preferredColorScheme(.dark)
        }
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        // A photo frame is left running on a desk, so auto-lock waits while photos change.
        .keepsScreenAwake(playing)
        .task(id: "\(playing)-\(phase)-\(step)-\(flipped)") {
            guard playing, phase == .active, !flipped, photos.count > 1 else { return }
            do { try await Task.sleep(for: .seconds(interval)); step += 1 } catch {}
        }
    }
}

// MARK: - Wallpaper

/// A blurred, darkened copy of the photo standing in for the Home Screen wallpaper, so a
/// widget preview's own edges and background are visible.
struct WallpaperBackdrop: View {
    let image: UIImage

    var body: some View {
        Color.black.overlay {
            Image(uiImage: image).resizable().scaledToFill()
                .blur(radius: 32).scaleEffect(1.4).brightness(-0.25)
        }
        .clipped()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

// MARK: - Widget sizes

/// Home Screen widget sizes at the point dimensions of a 6.1-inch iPhone (iPad XL is
/// proportionally the same), so previews show the real insets, mat and crop.
enum MobileWidgetSize: String, CaseIterable, Identifiable {
    case small = "Small", medium = "Medium", large = "Large", extraLarge = "XL"

    var id: Self { self }

    var points: CGSize {
        switch self {
        case .small: CGSize(width: 158, height: 158)
        case .medium: CGSize(width: 338, height: 158)
        case .large: CGSize(width: 338, height: 354)
        case .extraLarge: CGSize(width: 715, height: 338)
        }
    }

    var shape: PrintFraming.Shape { PrintFraming.Shape.matching(points) }

    /// The size that previews a shape in the editor.
    static func representing(_ shape: PrintFraming.Shape) -> MobileWidgetSize { shape == .square ? .small : .medium }
}

// MARK: - Widget preview

/// A Home Screen widget drawn at its real point size and scaled to `width`.
struct WidgetPreview: View {
    let photo: MobilePrint
    let size: MobileWidgetSize
    let width: CGFloat
    var flipped = false

    private var scale: CGFloat { width / size.points.width }

    var body: some View {
        MobileWidgetFace(photo: photo, flipped: flipped)
            .frame(width: size.points.width, height: size.points.height)
            .background(MobileWidgetFace.background(for: photo, flipped: flipped))
            // Gives ContainerRelativeShape the widget's corners, as WidgetKit does on the Home Screen.
            .containerShape(.rect(cornerRadius: 22, style: .continuous))
            .clipShape(.rect(cornerRadius: 22, style: .continuous))
            .scaleEffect(scale, anchor: .topLeading)
            .frame(width: size.points.width * scale, height: size.points.height * scale, alignment: .topLeading)
    }
}

// MARK: - Crop preview

/// The widget preview with the photo under the person's finger: drag to choose what shows,
/// pinch to zoom. VoiceOver gets named move actions and swipe up/down for zoom.
struct CropPreview: View {
    @Binding var photo: MobilePrint
    let size: MobileWidgetSize
    let width: CGFloat
    var flipped = false
    @State private var dragStart: PrintCrop?
    @State private var zoomStart: PrintCrop?

    private var shape: PrintFraming.Shape { size.shape }
    private var area: CGSize { MobileWidgetFace.photoArea(for: photo, widget: size.points) }
    private var editable: Bool { photo.fill && !flipped }
    private var crop: PrintCrop { photo.framing[shape] }

    var body: some View {
        WidgetPreview(photo: photo, size: size, width: width, flipped: flipped)
            .contentShape(Rectangle())
            .gesture(drag, including: editable ? .all : .none)
            .simultaneousGesture(pinch, including: editable ? .all : .none)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(shape.title) widget preview of \(photo.name)")
            .accessibilityValue(editable ? String(format: "Zoom %.1f times", crop.zoom) : "")
            .accessibilityHint(editable ? "Swipe up or down to zoom. Use actions to move the photo." : "")
            .accessibilityAdjustableAction { direction in
                guard editable else { return }
                let step = direction == .increment ? 0.25 : -0.25
                photo.framing[shape] = crop.zoomed(to: crop.zoom + step, image: photo.image.size, in: area)
            }
            .accessibilityAction(named: "Show more of the left") { move(dx: 1, dy: 0) }
            .accessibilityAction(named: "Show more of the right") { move(dx: -1, dy: 0) }
            .accessibilityAction(named: "Show more of the top") { move(dx: 0, dy: 1) }
            .accessibilityAction(named: "Show more of the bottom") { move(dx: 0, dy: -1) }
    }

    /// Moves a tenth of the photo window per action.
    private func move(dx: CGFloat, dy: CGFloat) {
        guard editable else { return }
        photo.framing[shape] = crop.dragged(by: CGSize(width: dx * area.width / 10, height: dy * area.height / 10),
                                            image: photo.image.size, in: area)
    }

    private var drag: some Gesture {
        DragGesture(minimumDistance: 1)
            .onChanged { value in
                let start = dragStart ?? crop
                dragStart = start
                // The preview is scaled; the crop maths works in the widget's real points.
                let scale = width / size.points.width
                let moved = CGSize(width: value.translation.width / scale, height: value.translation.height / scale)
                photo.framing[shape] = start.dragged(by: moved, image: photo.image.size, in: area)
            }
            .onEnded { _ in dragStart = nil }
    }

    private var pinch: some Gesture {
        MagnifyGesture()
            .onChanged { value in
                let start = zoomStart ?? crop
                zoomStart = start
                photo.framing[shape] = start.zoomed(to: start.zoom * value.magnification, image: photo.image.size, in: area)
            }
            .onEnded { _ in zoomStart = nil }
    }
}
