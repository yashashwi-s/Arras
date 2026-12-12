import CoreGraphics
import Foundation

// MARK: - Crop

/// Which part of a photo shows inside a fixed-shape frame.
///
/// A Mac widget is a window that takes its photo's shape. iPhone and iPad widgets come in
/// set shapes instead, so the frame follows the widget and the photo is cropped to fill it.
/// `x` and `y` are the centre of the visible area as fractions of the photo's width and
/// height; `zoom` multiplies the smallest scale at which the photo covers the frame.
///
/// Values are always re-clamped against the frame being drawn, so one stored crop stays
/// valid for every widget size that shares it and can never leave an edge of the frame empty.
struct PrintCrop: Codable, Equatable {
    static let maxZoom = 4.0

    var x: Double
    var y: Double
    var zoom: Double

    init(x: Double = 0.5, y: Double = 0.5, zoom: Double = 1) {
        self.x = Self.unit(x)
        self.y = Self.unit(y)
        self.zoom = Self.zoomRange(zoom)
    }

    var isCentred: Bool { self == PrintCrop() }

    private enum CodingKeys: String, CodingKey { case x, y, zoom }

    // Synced from other devices: missing or out-of-range values fall back rather than fail.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(x: (try? c.decodeIfPresent(Double.self, forKey: .x)) ?? 0.5,
                  y: (try? c.decodeIfPresent(Double.self, forKey: .y)) ?? 0.5,
                  zoom: (try? c.decodeIfPresent(Double.self, forKey: .zoom)) ?? 1)
    }

    /// Where to draw the photo, in the frame's own coordinates. The rectangle always covers
    /// the frame; anything outside it is clipped.
    func layout(image: CGSize, in frame: CGSize) -> CGRect {
        guard let scale = Self.scale(image: image, frame: frame, zoom: zoom) else {
            return CGRect(origin: .zero, size: frame)
        }
        let size = CGSize(width: image.width * scale, height: image.height * scale)
        let centre = clamped(image: image, in: frame)
        return CGRect(x: frame.width / 2 - centre.x * size.width,
                      y: frame.height / 2 - centre.y * size.height,
                      width: size.width, height: size.height)
    }

    /// The same crop with its centre pulled in just far enough that the photo still covers
    /// the frame.
    func clamped(image: CGSize, in frame: CGSize) -> PrintCrop {
        guard let scale = Self.scale(image: image, frame: frame, zoom: zoom) else { return self }
        let halfWidth = min(0.5, frame.width / (image.width * scale) / 2)
        let halfHeight = min(0.5, frame.height / (image.height * scale) / 2)
        return PrintCrop(x: min(max(x, halfWidth), 1 - halfWidth),
                         y: min(max(y, halfHeight), 1 - halfHeight),
                         zoom: zoom)
    }

    /// The crop after the photo is dragged by `translation` points on a frame of `frame` size.
    /// Dragging right reveals more of the photo's left side, like moving a print under a mat.
    func dragged(by translation: CGSize, image: CGSize, in frame: CGSize) -> PrintCrop {
        let drawn = layout(image: image, in: frame)
        guard drawn.width > 0, drawn.height > 0 else { return self }
        let start = clamped(image: image, in: frame)
        return PrintCrop(x: start.x - translation.width / drawn.width,
                         y: start.y - translation.height / drawn.height,
                         zoom: zoom).clamped(image: image, in: frame)
    }

    /// The crop at a new zoom, keeping the same point of the photo in the middle.
    func zoomed(to newZoom: Double, image: CGSize, in frame: CGSize) -> PrintCrop {
        let start = clamped(image: image, in: frame)
        return PrintCrop(x: start.x, y: start.y, zoom: newZoom).clamped(image: image, in: frame)
    }

    private static func scale(image: CGSize, frame: CGSize, zoom: Double) -> CGFloat? {
        guard image.width > 0, image.height > 0, frame.width > 0, frame.height > 0 else { return nil }
        let cover = max(frame.width / image.width, frame.height / image.height)
        return cover * zoomRange(zoom)
    }

    private static func unit(_ value: Double) -> Double { value.isFinite ? min(max(value, 0), 1) : 0.5 }
    private static func zoomRange(_ value: Double) -> Double { value.isFinite ? min(max(value, 1), maxZoom) : 1 }
}

// MARK: - Framing

/// One crop per widget shape. Small, Large, StandBy and the Lock Screen are close to square;
/// Medium and Extra Large are about twice as wide as they are tall. A crop chosen for one
/// shape would cut the wrong part of the photo in the other, so each keeps its own.
struct PrintFraming: Codable, Equatable {
    enum Shape: String, CaseIterable, Codable, Identifiable {
        case square, wide

        var id: Self { self }
        var title: String { self == .square ? "Square" : "Wide" }
        var sizes: String {
            self == .square ? "Small and Large widgets, StandBy and the Lock Screen"
                : "Medium and Extra Large widgets"
        }

        /// Frames at least 1.4 times wider than tall use the wide crop. Every widget family is
        /// well clear of that line: Small and Large are about 1:1, Medium and XL about 2.1:1.
        static func matching(_ size: CGSize) -> Shape {
            size.height > 0 && size.width / size.height >= 1.4 ? .wide : .square
        }
    }

    var square = PrintCrop()
    var wide = PrintCrop()

    init(square: PrintCrop = PrintCrop(), wide: PrintCrop = PrintCrop()) {
        self.square = square
        self.wide = wide
    }

    subscript(shape: Shape) -> PrintCrop {
        get { shape == .square ? square : wide }
        set { if shape == .square { square = newValue } else { wide = newValue } }
    }

    func crop(for frame: CGSize) -> PrintCrop { self[Shape.matching(frame)] }

    private enum CodingKeys: String, CodingKey { case square, wide }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        square = (try? c.decodeIfPresent(PrintCrop.self, forKey: .square)) ?? PrintCrop()
        wide = (try? c.decodeIfPresent(PrintCrop.self, forKey: .wide)) ?? PrintCrop()
    }

    // MARK: Sync

    /// Compact JSON for CloudKit's `framing` text field. Empty when both crops are centred,
    /// so untouched prints carry nothing extra.
    var syncText: String {
        guard self != PrintFraming(), let data = try? JSONEncoder().encode(self) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    init(syncText: String?) {
        guard let syncText, let data = syncText.data(using: .utf8), !data.isEmpty,
              let decoded = try? JSONDecoder().decode(PrintFraming.self, from: data) else {
            self.init()
            return
        }
        self = decoded
    }
}

// MARK: - Frame geometry

enum PrintFrameGeometry {
    /// Width ÷ height of a frame whose inner photo area has `photoAspect`.
    ///
    /// The artwork measures its mat in hundredths of the frame's shorter side, so the outer
    /// shape depends on which side is shorter. `padding` is the mat on every side and
    /// `bottomExtra` the deeper bottom margin of an instant print, both in those hundredths.
    static func frameAspect(photoAspect: Double, padding: Double, bottomExtra: Double) -> Double {
        guard photoAspect.isFinite, photoAspect > 0 else { return 1 }
        let side = 2 * padding / 100
        let vertical = (2 * padding + bottomExtra) / 100
        // Taller than wide: the width is the unit.
        let portrait = 1 / ((1 - side) / photoAspect + vertical)
        if portrait <= 1 { return portrait }
        // Wider than tall: the height is the unit.
        return photoAspect * (1 - vertical) + side
    }
}
