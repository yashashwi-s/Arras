import ImageIO
import SwiftUI
import UIKit
import UniformTypeIdentifiers

// MARK: - Print

/// One framed photo in the iPhone and iPad library. The image lives in its own file next to
/// `library.json`; only the style and notes are encoded, so the widget extension can read
/// the list cheaply and load just the image it shows.
struct MobilePrint: Identifiable, Codable, Equatable {
    var id = UUID()
    var name: String
    var imageFile: String
    var look: Look = .plain
    var note = ""
    var location = ""
    var corners: CGFloat = 0
    var shadow = true
    /// The photo fills its frame, cropped by `framing`. Off shows the whole photo inside the frame.
    var fill = true
    /// Crop position and zoom for each widget shape.
    var framing = PrintFraming()
    var mat: CGFloat = 0
    var border: CGFloat = 0
    var addedAt = Date()
    /// Last edit, used to decide which device's change wins when syncing.
    var modifiedAt = Date()
    /// Where the print was first added ("iPhone", "iPad" or "Mac").
    var origin = ""
    /// Filled in after decoding; never encoded.
    var image = UIImage()

    var hasBack: Bool {
        !note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !location.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    enum Look: String, CaseIterable, Codable {
        case plain = "Plain", gallery = "Gallery", instant = "Instant", dark = "Dark", brass = "Brass", walnut = "Walnut"
        /// Pro looks. A print keeps its look if Pro is later refunded; only choosing one is gated.
        var isPro: Bool { self == .dark || self == .brass || self == .walnut }
        var paper: Color {
            switch self {
            case .plain: .clear
            case .gallery, .instant: Color(white: 0.99)
            case .dark: Color(white: 0.12)
            case .brass: Color(red: 0.76, green: 0.57, blue: 0.27)
            case .walnut: Color(red: 0.4, green: 0.23, blue: 0.14)
            }
        }
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, imageFile, look, note, location, corners, shadow, fill, framing, mat, border, addedAt, modifiedAt, origin
    }

    @MainActor static var thisDevice: String { UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone" }

    // Every field after `imageFile` is optional on decode so later additions never strand a library.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "Photo"
        imageFile = try c.decode(String.self, forKey: .imageFile)
        look = (try? c.decodeIfPresent(Look.self, forKey: .look)) ?? .plain
        note = try c.decodeIfPresent(String.self, forKey: .note) ?? ""
        location = try c.decodeIfPresent(String.self, forKey: .location) ?? ""
        corners = try c.decodeIfPresent(CGFloat.self, forKey: .corners) ?? 0
        shadow = try c.decodeIfPresent(Bool.self, forKey: .shadow) ?? true
        fill = try c.decodeIfPresent(Bool.self, forKey: .fill) ?? true
        framing = (try? c.decodeIfPresent(PrintFraming.self, forKey: .framing)) ?? PrintFraming()
        mat = try c.decodeIfPresent(CGFloat.self, forKey: .mat) ?? 0
        border = try c.decodeIfPresent(CGFloat.self, forKey: .border) ?? 0
        addedAt = try c.decodeIfPresent(Date.self, forKey: .addedAt) ?? Date()
        modifiedAt = try c.decodeIfPresent(Date.self, forKey: .modifiedAt) ?? addedAt
        origin = try c.decodeIfPresent(String.self, forKey: .origin) ?? ""
    }

    init(name: String, imageFile: String, look: Look = .plain, image: UIImage = UIImage()) {
        self.name = name
        self.imageFile = imageFile
        self.look = look
        self.image = image
    }

    // MARK: Frame geometry

    /// Mat on every side, in hundredths of the frame's shorter side.
    var framePadding: CGFloat { mat + (look == .plain ? 0 : 4) }
    /// The deeper bottom margin of an instant print, in the same hundredths.
    var frameBottomExtra: CGFloat { look == .instant ? 12 : 0 }

    /// What surrounds the photo: the look's paper, or white for a plain print with a mat.
    var matColor: Color { look == .plain && mat > 0 ? .white : look.paper }

    /// The photo window inside a frame of `size`.
    func photoArea(inFrame size: CGSize) -> CGSize {
        let unit = min(size.width, size.height) / 100
        return CGSize(width: max(0, size.width - 2 * unit * framePadding),
                      height: max(0, size.height - unit * (2 * framePadding + frameBottomExtra)))
    }

    /// Width ÷ height of the whole frame when it takes the photo's own shape.
    var photoFrameAspect: CGFloat {
        let aspect = image.size.height > 0 ? image.size.width / image.size.height : 1
        return PrintFrameGeometry.frameAspect(photoAspect: aspect, padding: framePadding, bottomExtra: frameBottomExtra)
    }

    static func == (lhs: MobilePrint, rhs: MobilePrint) -> Bool {
        lhs.id == rhs.id && lhs.name == rhs.name && lhs.look == rhs.look && lhs.note == rhs.note
            && lhs.location == rhs.location && lhs.corners == rhs.corners && lhs.shadow == rhs.shadow
            && lhs.fill == rhs.fill && lhs.framing == rhs.framing && lhs.mat == rhs.mat && lhs.border == rhs.border
            && lhs.imageFile == rhs.imageFile
    }
}

// MARK: - Storage

/// Reads and writes the library in the App Group container shared with the widgets.
/// Falls back to the app's own Application Support folder when the group is unavailable
/// (an unsigned simulator build), so the app still keeps its photos.
enum MobileLibraryStore {
    static let appGroup = "group.com.yashashwi.arras"

    static var directory: URL {
        let base = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup)
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let folder = base.appendingPathComponent("Library", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private static var indexURL: URL { directory.appendingPathComponent("library.json") }

    /// Prints without images, newest first as stored.
    static func readIndex() -> [MobilePrint] {
        guard let data = try? Data(contentsOf: indexURL) else { return [] }
        return (try? JSONDecoder().decode([MobilePrint].self, from: data)) ?? []
    }

    static func writeIndex(_ prints: [MobilePrint]) throws {
        let data = try JSONEncoder().encode(prints)
        try data.write(to: indexURL, options: .atomic)
    }

    /// Stores a downsampled JPEG copy and returns its file name.
    static func storeImage(_ data: Data, maxPixel: Int = 2048) -> (file: String, image: UIImage)? {
        guard let cg = downsample(CGImageSourceCreateWithData(data as CFData, nil), maxPixel: maxPixel) else { return nil }
        return storeImage(UIImage(cgImage: cg))
    }

    static func storeImage(_ image: UIImage) -> (file: String, image: UIImage)? {
        guard let jpeg = image.jpegData(compressionQuality: 0.88) else { return nil }
        let file = UUID().uuidString + ".jpg"
        do { try jpeg.write(to: directory.appendingPathComponent(file), options: .atomic) } catch { return nil }
        return (file, image)
    }

    static func removeImage(_ file: String) {
        try? FileManager.default.removeItem(at: directory.appendingPathComponent(file))
    }

    /// Widgets have a tight memory budget, so they always read a small copy.
    static func image(for print: MobilePrint, maxPixel: Int) -> UIImage? {
        let url = directory.appendingPathComponent(print.imageFile)
        return downsample(CGImageSourceCreateWithURL(url as CFURL, nil), maxPixel: maxPixel).map(UIImage.init(cgImage:))
    }

    private static func downsample(_ source: CGImageSource?, maxPixel: Int) -> CGImage? {
        guard let source else { return nil }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                        kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceThumbnailMaxPixelSize: maxPixel]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}

// MARK: - Artwork

/// Draws a print with its look, mat, border and corners; or its back with the note.
/// Used by the app and by every widget size, so a widget matches the library exactly.
struct MobileArtwork: View {
    /// How the frame is shaped.
    enum Shape {
        /// The frame fills the space it is given, like a widget, and the photo is cropped to it.
        case widget
        /// The frame takes the photo's own shape and fits inside the space (library, Photo Frame).
        case photo
        /// The frame *is* the widget: the mat runs to the widget's edges, which the system
        /// rounds, and the photo window's corners are concentric with them. No shadow or
        /// outer corners, so there is never a second border of widget background around it.
        case widgetFace
    }

    let photo: MobilePrint
    var flipped = false
    var showsShadow = true
    var shape: Shape = .widget

    var body: some View {
        switch shape {
        case .widget, .widgetFace: frame
        case .photo: frame.aspectRatio(photo.photoFrameAspect, contentMode: .fit)
        }
    }

    private var frame: some View {
        GeometryReader { geo in
            let unit = min(geo.size.width, geo.size.height) / 100
            ZStack {
                if flipped {
                    VStack {
                        Text(photo.location).font(.caption.weight(.semibold))
                        Spacer()
                        Text(photo.note.isEmpty ? "Nothing written on the back yet" : photo.note)
                            .font(.system(size: max(12, unit * 8), design: .serif)).italic()
                            .multilineTextAlignment(.center).minimumScaleFactor(0.5)
                        Spacer()
                    }
                    .foregroundStyle(.black.opacity(0.8))
                    .padding(10 * unit).frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(red: 1, green: 0.97, blue: 0.9))
                } else {
                    // In the photo's own shape the frame already matches, so the photo is shown whole.
                    let face = shape == .widgetFace
                    let framed = photo.framePadding > 0 || photo.frameBottomExtra > 0
                    CroppedPhoto(image: photo.image, framing: shape == .photo ? PrintFraming() : photo.framing,
                                 fills: photo.fill || shape == .photo, border: unit * photo.border)
                        .clipShape(face && framed ? AnyShape(ContainerRelativeShape()) : AnyShape(Rectangle()))
                        // A hairline where the photo meets the mat reads as the mat's cut edge.
                        .overlay {
                            if face && framed {
                                ContainerRelativeShape().strokeBorder(.black.opacity(0.14), lineWidth: 0.75)
                            }
                        }
                        .padding(.horizontal, unit * photo.framePadding)
                        .padding(.top, unit * photo.framePadding)
                        .padding(.bottom, unit * (photo.framePadding + photo.frameBottomExtra))
                        .background(photo.matColor)
                }
            }
            .clipShape(.rect(cornerRadius: shape == .widgetFace ? 0 : unit * photo.corners))
            .shadow(color: .black.opacity(photo.shadow && showsShadow && shape != .widgetFace ? 0.22 : 0),
                    radius: 4 * unit, y: 2 * unit)
        }
        .accessibilityLabel(photo.name)
    }
}

/// A photo drawn into whatever space it is given: cropped by its framing to cover the space,
/// or shown whole and centred when `fills` is off. The border follows the visible photo.
struct CroppedPhoto: View {
    let image: UIImage
    var framing = PrintFraming()
    var fills = true
    var border: CGFloat = 0

    var body: some View {
        GeometryReader { geo in
            let rect = fills ? framing.crop(for: geo.size).layout(image: image.size, in: geo.size)
                : Self.fitted(image.size, in: geo.size)
            ZStack(alignment: .topLeading) {
                Image(uiImage: image).resizable()
                    .frame(width: rect.width, height: rect.height)
                    .offset(x: rect.minX, y: rect.minY)
                if border > 0 {
                    let visible = rect.intersection(CGRect(origin: .zero, size: geo.size))
                    Rectangle().strokeBorder(.black, lineWidth: border)
                        .frame(width: visible.width, height: visible.height)
                        .offset(x: visible.minX, y: visible.minY)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
            .clipped()
            // Clipping hides the photo's overflow but still lets it take taps meant for the
            // controls around it.
            .contentShape(Rectangle())
        }
    }

    static func fitted(_ image: CGSize, in frame: CGSize) -> CGRect {
        guard image.width > 0, image.height > 0 else { return CGRect(origin: .zero, size: frame) }
        let scale = min(frame.width / image.width, frame.height / image.height)
        let size = CGSize(width: image.width * scale, height: image.height * scale)
        return CGRect(x: (frame.width - size.width) / 2, y: (frame.height - size.height) / 2,
                      width: size.width, height: size.height)
    }
}

// MARK: - Widget face

/// The face of a Home Screen widget, shared by the widget extension and the app's previews
/// so what the person adjusts is exactly what the Home Screen shows. The print fills the
/// whole widget: its mat is the widget's edge.
struct MobileWidgetFace: View {
    let photo: MobilePrint
    var flipped = false

    /// The widget's own background, matching the print so no other colour shows at the
    /// rounded corners or in modes where the system draws the background itself.
    static func background(for photo: MobilePrint?, flipped: Bool = false) -> Color {
        guard let photo else { return Color(uiColor: .secondarySystemBackground) }
        if flipped && photo.hasBack { return Color(red: 1, green: 0.97, blue: 0.9) }
        return photo.look == .plain && photo.mat == 0 ? .black : photo.matColor
    }

    /// The photo window of a widget of `size` points.
    static func photoArea(for photo: MobilePrint, widget size: CGSize) -> CGSize {
        photo.photoArea(inFrame: size)
    }

    var body: some View {
        MobileArtwork(photo: photo, flipped: flipped, shape: .widgetFace)
    }
}
