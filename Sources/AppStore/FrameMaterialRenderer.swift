import AppKit
import CoreGraphics
import CoreText

// MARK: - Frame Material Renderer

/// Procedural Core Graphics renderer and bounded `NSCache` for all six Pro `FrameMaterialStyle` materials.
enum FrameMaterialRenderer {

    private static let defaultSilhouetteSeed = UUID(uuidString: "A55A0001-F8A3-4D1E-9C22-4B7E10293847")!

    // MARK: - Bounded Image Cache

    private final class MaterialImageCache: @unchecked Sendable {
        static let shared = MaterialImageCache()

        private final class Entry: @unchecked Sendable {
            let image: CGImage
            init(_ image: CGImage) { self.image = image }
        }

        private let cache: NSCache<NSString, Entry>
        private let memoryPressureSource: DispatchSourceMemoryPressure

        private init() {
            let cache = NSCache<NSString, Entry>()
            cache.countLimit = 48
            cache.totalCostLimit = 64 * 1024 * 1024
            self.cache = cache

            let source = DispatchSource.makeMemoryPressureSource(
                eventMask: [.warning, .critical],
                queue: DispatchQueue.global(qos: .utility)
            )
            self.memoryPressureSource = source
            source.setEventHandler { [weak self] in
                self?.removeAll()
            }
            source.resume()
        }

        func image(forKey key: String) -> CGImage? {
            cache.object(forKey: key as NSString)?.image
        }

        func insert(_ image: CGImage, forKey key: String) {
            let cost = max(1, image.bytesPerRow * image.height)
            cache.setObject(Entry(image), forKey: key as NSString, cost: cost)
        }

        func removeAll() {
            cache.removeAllObjects()
        }
    }

    static func clearCache() {
        MaterialImageCache.shared.removeAll()
    }

    static func handleMemoryPressure() {
        MaterialImageCache.shared.removeAll()
    }

    // MARK: - Frame Padding, Inner Aperture & Silhouette Masks

    static func framePadding(for material: FrameMaterialStyle, photoSize: CGSize) -> NSEdgeInsets {
        let short = max(0, min(photoSize.width, photoSize.height))
        guard short > 0 else { return NSEdgeInsets() }
        func uniform(_ frac: CGFloat, _ lo: CGFloat, _ hi: CGFloat) -> NSEdgeInsets {
            let p = AppStoreGraphics.clamp(short * frac, min: lo, max: hi)
            return NSEdgeInsets(top: p, left: p, bottom: p, right: p)
        }
        switch material {
        case .none:              return NSEdgeInsets()
        case .walnut:            return uniform(0.085, 14, 32)
        case .brass:             return uniform(0.055, 10, 22)
        case .galleryWhite:      return uniform(0.095, 16, 34)
        case .postageStamp:      return uniform(0.082, 14, 28)
        case .tornPaper:         return uniform(0.092, 16, 30)
        case .filmNegativeStrip:
            let v = AppStoreGraphics.clamp(short * 0.13, min: 20, max: 38)
            let h = AppStoreGraphics.clamp(short * 0.045, min: 8, max: 16)
            return NSEdgeInsets(top: v, left: h, bottom: v, right: h)
        }
    }

    /// Exact inner photo aperture inside `outerRect` for a given `FrameMaterialStyle`.
    /// Inverts `framePadding(for:photoSize:)` via damped fixed-point iteration so callers
    /// that only know `outerRect` recover the exact opening used by `DesktopPhotoWindow`.
    static func innerPhotoRect(in outerRect: CGRect, material: FrameMaterialStyle) -> CGRect {
        guard material != .none,
              outerRect.width.isFinite, outerRect.height.isFinite,
              outerRect.width > 2, outerRect.height > 2 else {
            return outerRect
        }
        var p = outerRect.size
        for _ in 0..<12 {
            let pad = framePadding(for: material, photoSize: p)
            let nextW = max(2, outerRect.width - pad.left - pad.right)
            let nextH = max(2, outerRect.height - pad.top - pad.bottom)
            p = CGSize(width: (p.width + nextW) * 0.5, height: (p.height + nextH) * 0.5)
        }
        let pad = framePadding(for: material, photoSize: p)
        let clampedH = min(pad.left + pad.right, max(0, outerRect.width - 2))
        let clampedV = min(pad.top + pad.bottom, max(0, outerRect.height - 2))
        let hScale = (pad.left + pad.right) > 0 ? clampedH / (pad.left + pad.right) : 1
        let vScale = (pad.top + pad.bottom) > 0 ? clampedV / (pad.top + pad.bottom) : 1
        return CGRect(
            x: outerRect.minX + pad.left * hScale,
            y: outerRect.minY + pad.bottom * vScale,
            width: max(2, outerRect.width - clampedH),
            height: max(2, outerRect.height - clampedV)
        )
    }

    /// Inner opening corner radius matching `punchPhotoOpening` (for vignette & Googly Eyes clipping).
    static func innerPhotoCornerRadius(for material: FrameMaterialStyle) -> CGFloat {
        switch material {
        case .filmNegativeStrip: return 2.0
        case .walnut:            return 0.5
        case .none, .brass, .galleryWhite, .postageStamp, .tornPaper: return 0
        }
    }

    /// Custom outer silhouettes for `.postageStamp` and `.tornPaper`; `nil` for rectangular mouldings.
    static func outerMaskPath(for material: FrameMaterialStyle, outerRect: CGRect, seed: UUID) -> CGPath? {
        guard outerRect.width > 4, outerRect.height > 4 else { return nil }
        switch material {
        case .postageStamp: return makePostageStampPath(in: outerRect)
        case .tornPaper:    return makeTornPaperPath(in: outerRect, seed: seed)
        case .none, .walnut, .brass, .galleryWhite, .filmNegativeStrip: return nil
        }
    }

    /// Complete outer silhouette path for every `FrameMaterialStyle` (including scalloped `.postageStamp`,
    /// deckled `.tornPaper`, rounded `.filmNegativeStrip`, and sharp rectangular mouldings).
    static func outerSilhouettePath(
        in outerRect: CGRect,
        material: FrameMaterialStyle,
        seed: UUID = defaultSilhouetteSeed
    ) -> CGPath {
        guard outerRect.width > 2, outerRect.height > 2 else {
            return CGPath(rect: outerRect, transform: nil)
        }
        switch material {
        case .postageStamp:
            return makePostageStampPath(in: outerRect) ?? CGPath(rect: outerRect, transform: nil)
        case .tornPaper:
            return makeTornPaperPath(in: outerRect, seed: seed) ?? CGPath(rect: outerRect, transform: nil)
        case .filmNegativeStrip:
            return CGPath(roundedRect: outerRect, cornerWidth: 3, cornerHeight: 3, transform: nil)
        case .none, .walnut, .brass, .galleryWhite:
            return CGPath(rect: outerRect, transform: nil)
        }
    }

    // MARK: - Film Negative Marking Layout

    struct FilmNegativeMarkingPlacement: Equatable {
        let text: String
        let x: CGFloat
        let width: CGFloat
        let alpha: CGFloat
        let isTop: Bool
    }

    /// Computes non-overlapping, bounds-clipped film-negative edge markings for any widget width.
    static func filmNegativeMarkingsLayout(
        outer: CGRect,
        photo: CGRect,
        leftIndex: String,
        rightIndex: String,
        fontSize: CGFloat
    ) -> [FilmNegativeMarkingPlacement] {
        let leftBound = max(outer.minX + 5, photo.minX + 4)
        let rightBound = min(outer.maxX - 5, photo.maxX - 4)
        let availableWidth = rightBound - leftBound
        guard availableWidth >= 14 else { return [] }

        let font = NSFont.monospacedSystemFont(ofSize: fontSize, weight: .semibold)
        func measure(_ text: String) -> CGFloat {
            let line = CTLineCreateWithAttributedString(NSAttributedString(
                string: text,
                attributes: [.font: font, .kern: 0.6]
            ))
            return ceil(CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)))
        }

        let gap: CGFloat = 6
        var placements: [FilmNegativeMarkingPlacement] = []

        // Top rail: left "▸ 12A", optional right "13A ▸", optional center "ARRAS 400".
        let topLeftText = "▸ \(leftIndex)"
        let topLeftW = measure(topLeftText)
        let topRightText = "\(rightIndex) ▸"
        let topRightW = measure(topRightText)
        let brandText = "ARRAS 400"
        let brandW = measure(brandText)

        var topLeftEnd = leftBound
        if leftBound + topLeftW <= rightBound {
            placements.append(FilmNegativeMarkingPlacement(text: topLeftText, x: leftBound, width: topLeftW, alpha: 0.84, isTop: true))
            topLeftEnd = leftBound + topLeftW
        }

        var topRightStart = rightBound
        let candidateTopRightX = rightBound - topRightW
        if candidateTopRightX >= topLeftEnd + gap && candidateTopRightX >= leftBound {
            placements.append(FilmNegativeMarkingPlacement(text: topRightText, x: candidateTopRightX, width: topRightW, alpha: 0.84, isTop: true))
            topRightStart = candidateTopRightX
        }

        let brandX = outer.midX - brandW * 0.5
        if brandX >= topLeftEnd + gap && (brandX + brandW) <= (topRightStart - gap) {
            placements.append(FilmNegativeMarkingPlacement(text: brandText, x: brandX, width: brandW, alpha: 0.59, isTop: true))
        }

        // Bottom rail: left "12A", optional right "13A".
        let botLeftX = leftBound + 2
        let botLeftW = measure(leftIndex)
        let botRightW = measure(rightIndex)
        var botLeftEnd = leftBound
        if botLeftX + botLeftW <= rightBound {
            placements.append(FilmNegativeMarkingPlacement(text: leftIndex, x: botLeftX, width: botLeftW, alpha: 0.66, isTop: false))
            botLeftEnd = botLeftX + botLeftW
        }
        let candidateBotRightX = rightBound - 2 - botRightW
        if candidateBotRightX >= botLeftEnd + gap && candidateBotRightX >= leftBound {
            placements.append(FilmNegativeMarkingPlacement(text: rightIndex, x: candidateBotRightX, width: botRightW, alpha: 0.66, isTop: false))
        }

        return placements
    }

    // MARK: - Material Rendering

    static func renderMaterialImage(
        material: FrameMaterialStyle, outerSize: CGSize, photoRect: CGRect, seed: UUID, scale: CGFloat
    ) -> CGImage? {
        guard material != .none,
              outerSize.width.isFinite, outerSize.height.isFinite,
              outerSize.width > 2, outerSize.height > 2 else { return nil }

        let safeScale = AppStoreGraphics.clampFinite(scale, min: 1.0, max: 3.0, fallback: 2.0)
        let key = "\(material.rawValue)|\(Int(outerSize.width.rounded()))x\(Int(outerSize.height.rounded()))|\(Int(photoRect.minX.rounded())),\(Int(photoRect.minY.rounded())),\(Int(photoRect.width.rounded()))x\(Int(photoRect.height.rounded()))|\(seed.uuidString)|\(Int((safeScale * 10).rounded()))"
        if let cached = MaterialImageCache.shared.image(forKey: key) { return cached }
        guard let ctx = AppStoreGraphics.makeBitmapContext(size: outerSize, scale: safeScale) else { return nil }

        let outer = CGRect(origin: .zero, size: outerSize)
        let photo = photoRect.intersection(outer)
        var rng = DeterministicRNG(uuid: seed)

        switch material {
        case .none:              return nil
        case .walnut:            drawWalnutFrame(in: ctx, outer: outer, photo: photo, rng: &rng)
        case .brass:             drawBrassFrame(in: ctx, outer: outer, photo: photo, rng: &rng)
        case .galleryWhite:      drawGalleryWhiteFrame(in: ctx, outer: outer, photo: photo, rng: &rng)
        case .filmNegativeStrip: drawFilmNegativeFrame(in: ctx, outer: outer, photo: photo, seed: seed, rng: &rng)
        case .postageStamp:      drawPostageStampFrame(in: ctx, outer: outer, photo: photo, rng: &rng)
        case .tornPaper:         drawTornPaperFrame(in: ctx, outer: outer, photo: photo, seed: seed, rng: &rng)
        }

        guard let rendered = ctx.makeImage() else { return nil }
        MaterialImageCache.shared.insert(rendered, forKey: key)
        return rendered
    }

    // MARK: - 1. Walnut

    private static func drawWalnutFrame(in ctx: CGContext, outer: CGRect, photo: CGRect, rng: inout DeterministicRNG) {
        let c = AppStoreGraphics.sRGBColor
        let lit = [c(0.24, 0.14, 0.08, 1), c(0.41, 0.25, 0.14, 1), c(0.32, 0.19, 0.10, 1), c(0.18, 0.10, 0.05, 1)]
        let shaded = [c(0.18, 0.10, 0.05, 1), c(0.34, 0.20, 0.11, 1), c(0.27, 0.15, 0.08, 1), c(0.14, 0.07, 0.04, 1)]

        for (index, rail) in miterRails(outer: outer, inner: photo).enumerated() {
            withClipped(rail.path, in: ctx) {
                fillLinearGradient(in: ctx, colors: rail.isLit ? lit : shaded, locations: [0, 0.28, 0.78, 1],
                                   start: rail.profileStart, end: rail.profileEnd, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
                drawWoodGrain(in: ctx, bounds: rail.bounds, horizontal: rail.isHorizontal, phaseOffset: CGFloat(index) * 1.73, rng: &rng)
            }
        }

        drawMiterSeams(in: ctx, outer: outer, inner: photo, darkAlpha: 0.48, highlightAlpha: 0.10)
        drawBevelBorder(in: ctx, rect: outer.insetBy(dx: 0.5, dy: 0.5), topLeft: c(0.62, 0.42, 0.26, 0.45), bottomRight: c(0.08, 0.04, 0.02, 0.65), width: 1.0)
        punchPhotoOpening(in: ctx, photoRect: photo, cornerRadius: 0.5)
        drawInnerRabbetShadow(in: ctx, photoRect: photo, lipColor: c(0.14, 0.08, 0.04, 0.85), shadowDepth: 3.5)
    }

    private static func drawWoodGrain(in ctx: CGContext, bounds: CGRect, horizontal: Bool, phaseOffset: CGFloat, rng: inout DeterministicRNG) {
        let spanAcross = horizontal ? bounds.height : bounds.width
        let spanAlong = horizontal ? bounds.width : bounds.height
        guard spanAcross > 1, spanAlong > 1 else { return }

        let fibers = max(14, Int(spanAcross * 1.15)), steps = max(16, Int(spanAlong / 9))
        for i in 0..<fibers {
            let tAcross = (CGFloat(i) + rng.nextRange(-0.35...0.35)) / CGFloat(fibers)
            let highlight = rng.nextUnit() > 0.78
            let alpha = highlight ? rng.nextRange(0.07...0.16) : rng.nextRange(0.14...0.34)
            let f1 = rng.nextRange(0.012...0.032), f2 = rng.nextRange(0.04...0.085)
            let a1 = rng.nextRange(0.8...2.8), a2 = rng.nextRange(0.25...0.9)
            let phase = phaseOffset + rng.nextRange(0...(2 * .pi))

            ctx.beginPath()
            for s in 0...steps {
                let along = (CGFloat(s) / CGFloat(steps)) * spanAlong
                let across = tAcross * spanAcross + sin(along * f1 + phase) * a1 + sin(along * f2 + phase * 1.7) * a2
                let pt = horizontal ? CGPoint(x: bounds.minX + along, y: bounds.minY + across) : CGPoint(x: bounds.minX + across, y: bounds.minY + along)
                if s == 0 { ctx.move(to: pt) } else { ctx.addLine(to: pt) }
            }
            ctx.setStrokeColor(highlight ? AppStoreGraphics.sRGBColor(0.65, 0.44, 0.25, alpha) : AppStoreGraphics.sRGBColor(0.11, 0.05, 0.02, alpha))
            ctx.setLineWidth(rng.nextRange(0.45...1.35))
            ctx.strokePath()
        }

        ctx.setFillColor(AppStoreGraphics.sRGBColor(0.09, 0.04, 0.02, 0.28))
        for _ in 0..<max(18, Int((spanAlong * spanAcross) / 140)) {
            let along = rng.nextRange(0...spanAlong), across = rng.nextRange(0...spanAcross), len = rng.nextRange(3...11)
            ctx.fill(horizontal
                ? CGRect(x: bounds.minX + along, y: bounds.minY + across, width: len, height: 0.65)
                : CGRect(x: bounds.minX + across, y: bounds.minY + along, width: 0.65, height: len))
        }
    }

    // MARK: - 2. Brass

    private static func drawBrassFrame(in ctx: CGContext, outer: CGRect, photo: CGRect, rng: inout DeterministicRNG) {
        let c = AppStoreGraphics.sRGBColor
        let lit = [c(0.62, 0.48, 0.20, 1), c(0.95, 0.85, 0.54, 1), c(0.82, 0.67, 0.32, 1), c(0.90, 0.78, 0.44, 1), c(0.49, 0.36, 0.14, 1)]
        let shaded = [c(0.46, 0.34, 0.13, 1), c(0.80, 0.65, 0.31, 1), c(0.68, 0.52, 0.22, 1), c(0.76, 0.62, 0.29, 1), c(0.38, 0.27, 0.10, 1)]
        let sheen = [c(1.0, 0.96, 0.80, 0.18), c(1.0, 0.96, 0.80, 0), c(0.24, 0.16, 0.04, 0.14)]

        for rail in miterRails(outer: outer, inner: photo) {
            withClipped(rail.path, in: ctx) {
                fillLinearGradient(in: ctx, colors: rail.isLit ? lit : shaded, locations: [0, 0.24, 0.54, 0.84, 1],
                                   start: rail.profileStart, end: rail.profileEnd, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
                let b = rail.bounds
                fillLinearGradient(in: ctx, colors: sheen, locations: [0, 0.48, 1],
                                   start: rail.isHorizontal ? CGPoint(x: b.minX, y: b.midY) : CGPoint(x: b.midX, y: b.maxY),
                                   end: rail.isHorizontal ? CGPoint(x: b.maxX, y: b.midY) : CGPoint(x: b.midX, y: b.minY))

                let across = rail.isHorizontal ? b.height : b.width, along = rail.isHorizontal ? b.width : b.height
                ctx.setLineWidth(0.5)
                for _ in 0..<max(24, Int(across * 2.4)) {
                    let pos = rng.nextRange(0...across), s0 = rng.nextRange(0...0.25) * along, s1 = rng.nextRange(0.75...1.0) * along
                    ctx.setStrokeColor(rng.nextUnit() > 0.45
                        ? c(1.0, 0.96, 0.80, rng.nextRange(0.06...0.16))
                        : c(0.28, 0.19, 0.05, rng.nextRange(0.06...0.15)))
                    ctx.move(to: rail.isHorizontal ? CGPoint(x: b.minX + s0, y: b.minY + pos) : CGPoint(x: b.minX + pos, y: b.minY + s0))
                    ctx.addLine(to: rail.isHorizontal ? CGPoint(x: b.minX + s1, y: b.minY + pos) : CGPoint(x: b.minX + pos, y: b.minY + s1))
                    ctx.strokePath()
                }
            }
        }

        drawMiterSeams(in: ctx, outer: outer, inner: photo, darkAlpha: 0.36, highlightAlpha: 0.24)
        drawBevelBorder(in: ctx, rect: outer.insetBy(dx: 0.5, dy: 0.5), topLeft: c(1.0, 0.96, 0.78, 0.78), bottomRight: c(0.32, 0.22, 0.07, 0.70), width: 1.0)
        punchPhotoOpening(in: ctx, photoRect: photo, cornerRadius: 0)
        drawBevelBorder(in: ctx, rect: photo.insetBy(dx: -0.75, dy: -0.75), topLeft: c(0.30, 0.20, 0.06, 0.72), bottomRight: c(0.98, 0.90, 0.62, 0.72), width: 1.2)
        drawInnerRabbetShadow(in: ctx, photoRect: photo, lipColor: c(0.24, 0.16, 0.05, 0.65), shadowDepth: 2.5)
    }

    // MARK: - 3. Gallery White

    private static func drawGalleryWhiteFrame(in ctx: CGContext, outer: CGRect, photo: CGRect, rng: inout DeterministicRNG) {
        let c = AppStoreGraphics.sRGBColor
        fillLinearGradient(in: ctx, colors: [c(0.985, 0.980, 0.968, 1), c(0.955, 0.949, 0.935, 1), c(0.915, 0.908, 0.892, 1)],
                           locations: [0, 0.52, 1], start: CGPoint(x: outer.minX, y: outer.maxY), end: CGPoint(x: outer.maxX, y: outer.minY))

        fillMiterPlanes(in: ctx, outer: outer, inner: photo, colors: (
            top: c(1, 1, 1, 0.20), left: c(1, 0.995, 0.985, 0.12), right: c(0.70, 0.68, 0.64, 0.10), bottom: c(0.62, 0.60, 0.56, 0.15)
        ))
        drawPaperSpeckles(in: ctx, rect: outer, density: 0.0022, warmTone: false, rng: &rng)
        drawMiterSeams(in: ctx, outer: outer, inner: photo, darkAlpha: 0.07, highlightAlpha: 0.35)
        drawBevelBorder(in: ctx, rect: outer.insetBy(dx: 0.5, dy: 0.5), topLeft: c(1, 1, 1, 0.92), bottomRight: c(0.75, 0.73, 0.69, 0.85), width: 1.0)

        let depth = AppStoreGraphics.clamp((photo.minX - outer.minX) * 0.18, min: 2.5, max: 4.5)
        fillMiterPlanes(in: ctx, outer: photo.insetBy(dx: -depth, dy: -depth), inner: photo, colors: (
            top: c(0.70, 0.68, 0.65, 0.95), left: c(0.78, 0.76, 0.73, 0.95), right: c(0.95, 0.94, 0.92, 0.95), bottom: c(0.99, 0.985, 0.975, 0.98)
        ))
        punchPhotoOpening(in: ctx, photoRect: photo, cornerRadius: 0)
        drawInnerRabbetShadow(in: ctx, photoRect: photo, lipColor: c(0.55, 0.53, 0.50, 0.45), shadowDepth: 4.0)
    }

    // MARK: - 4. Film-Negative Strip

    private static func drawFilmNegativeFrame(in ctx: CGContext, outer: CGRect, photo: CGRect, seed: UUID, rng: inout DeterministicRNG) {
        let c = AppStoreGraphics.sRGBColor
        let basePath = CGPath(roundedRect: outer, cornerWidth: 3, cornerHeight: 3, transform: nil)

        withClipped(basePath, in: ctx) {
            fillLinearGradient(in: ctx, colors: [c(0.115, 0.105, 0.096, 0.96), c(0.095, 0.088, 0.082, 0.95), c(0.125, 0.112, 0.100, 0.96)],
                               locations: [0, 0.5, 1], start: CGPoint(x: outer.minX, y: outer.maxY), end: CGPoint(x: outer.maxX, y: outer.minY))
            ctx.setFillColor(c(1.0, 0.95, 0.88, 0.05))
            ctx.fill(CGRect(x: outer.minX, y: outer.maxY - 2, width: outer.width, height: 2))

            for _ in 0..<max(25, Int((outer.width * outer.height) / 900)) {
                ctx.setFillColor(c(0.95, 0.82, 0.64, rng.nextRange(0.02...0.06)))
                ctx.fill(CGRect(x: rng.nextRange(outer.minX...outer.maxX), y: rng.nextRange(outer.minY...outer.maxY), width: 1, height: 1))
            }

            let railH = min(max(0, outer.maxY - photo.maxY), max(0, photo.minY - outer.minY))
            if railH >= 14 {
                let holeH = AppStoreGraphics.clamp(railH * 0.44, min: 7, max: 14), holeW = holeH * 0.72
                let pitch = max(holeW * 2.15, AppStoreGraphics.clamp(outer.width / 11, min: 17, max: 28))
                let count = max(3, Int(((outer.width - 14) / pitch).rounded(.down)))
                let startX = outer.midX - (CGFloat(count - 1) * pitch + holeW) * 0.5
                let topY = outer.maxY - railH * 0.34 - holeH * 0.5, botY = outer.minY + railH * 0.34 - holeH * 0.5
                let r = AppStoreGraphics.clamp(holeW * 0.24, min: 1.4, max: 2.8)

                for i in 0..<count {
                    for y in [topY, botY] {
                        let hole = CGPath(roundedRect: CGRect(x: startX + CGFloat(i) * pitch, y: y, width: holeW, height: holeH), cornerWidth: r, cornerHeight: r, transform: nil)
                        ctx.saveGState()
                        ctx.setBlendMode(.clear)
                        ctx.addPath(hole)
                        ctx.fillPath()
                        ctx.restoreGState()
                        ctx.setStrokeColor(c(1.0, 0.92, 0.80, 0.14))
                        ctx.setLineWidth(0.6)
                        ctx.addPath(hole)
                        ctx.strokePath()
                    }
                }

                var labelRNG = DeterministicRNG(uuid: seed)
                let frameNum = 12 + Int(labelRNG.nextUInt64() % 24)
                let lIdx = "\(frameNum)A", rIdx = "\(frameNum + 1)A"
                let fontSize = AppStoreGraphics.clamp(railH * 0.25, min: 6, max: 8.5)
                let topLY = photo.maxY + max(1.5, (topY - photo.maxY - fontSize) * 0.45)
                let botLY = botY + holeH + max(1.0, (photo.minY - (botY + holeH) - fontSize) * 0.35)
                let font = NSFont.monospacedSystemFont(ofSize: fontSize, weight: .semibold)
                let markings = filmNegativeMarkingsLayout(
                    outer: outer,
                    photo: photo,
                    leftIndex: lIdx,
                    rightIndex: rIdx,
                    fontSize: fontSize
                )

                ctx.saveGState()
                ctx.clip(to: outer.insetBy(dx: 3, dy: 0))
                for item in markings {
                    let line = CTLineCreateWithAttributedString(NSAttributedString(
                        string: item.text,
                        attributes: [
                            .font: font,
                            .foregroundColor: NSColor(srgbRed: 0.89, green: 0.58, blue: 0.21, alpha: item.alpha),
                            .kern: 0.6,
                        ]
                    ))
                    ctx.textMatrix = .identity
                    ctx.textPosition = CGPoint(x: item.x, y: item.isTop ? topLY : botLY)
                    CTLineDraw(line, ctx)
                }
                ctx.restoreGState()
            }

            ctx.setStrokeColor(c(1.0, 0.94, 0.86, 0.12))
            ctx.setLineWidth(0.8)
            ctx.addPath(CGPath(roundedRect: outer.insetBy(dx: 0.4, dy: 0.4), cornerWidth: 2.6, cornerHeight: 2.6, transform: nil))
            ctx.strokePath()
        }

        punchPhotoOpening(in: ctx, photoRect: photo, cornerRadius: 2.0)
        ctx.setStrokeColor(c(0, 0, 0, 0.55))
        ctx.setLineWidth(1.0)
        ctx.addPath(CGPath(roundedRect: photo.insetBy(dx: -0.5, dy: -0.5), cornerWidth: 2.2, cornerHeight: 2.2, transform: nil))
        ctx.strokePath()
    }

    // MARK: - 5. Postage Stamp

    private static func drawPostageStampFrame(in ctx: CGContext, outer: CGRect, photo: CGRect, rng: inout DeterministicRNG) {
        guard let stampPath = makePostageStampPath(in: outer) else { return }
        let c = AppStoreGraphics.sRGBColor

        withClipped(stampPath, in: ctx) {
            fillLinearGradient(in: ctx, colors: [c(0.972, 0.952, 0.902, 1), c(0.948, 0.922, 0.862, 1), c(0.925, 0.896, 0.832, 1)],
                               locations: [0, 0.55, 1], start: CGPoint(x: outer.minX, y: outer.maxY), end: CGPoint(x: outer.maxX, y: outer.minY))
            drawPaperSpeckles(in: ctx, rect: outer, density: 0.0045, warmTone: true, rng: &rng)
            ctx.setStrokeColor(c(0.68, 0.62, 0.52, 0.45))
            ctx.setLineWidth(1.1)
            ctx.addPath(stampPath)
            ctx.strokePath()

            let mx = max(2, (photo.minX - outer.minX) * 0.36), my = max(2, (photo.minY - outer.minY) * 0.36)
            let hairline = photo.insetBy(dx: -mx, dy: -my)
            if hairline.width > 4, hairline.height > 4 {
                ctx.setStrokeColor(c(0.66, 0.60, 0.50, 0.62)); ctx.setLineWidth(0.75); ctx.stroke(hairline)
                ctx.setStrokeColor(c(0.72, 0.66, 0.56, 0.38)); ctx.setLineWidth(0.5)
                ctx.stroke(photo.insetBy(dx: -max(1.5, mx * 0.45), dy: -max(1.5, my * 0.45)))
            }
        }
        punchPhotoOpening(in: ctx, photoRect: photo, cornerRadius: 0)
        drawInnerRabbetShadow(in: ctx, photoRect: photo, lipColor: c(0.60, 0.55, 0.46, 0.45), shadowDepth: 1.8)
    }

    private static func makePostageStampPath(in rect: CGRect) -> CGPath? {
        guard rect.width > 8, rect.height > 8 else { return nil }
        let pitch = AppStoreGraphics.clamp(min(rect.width, rect.height) * 0.048, min: 8.5, max: 14.5)
        let hCount = max(4, Int((rect.width / pitch).rounded())), vCount = max(4, Int((rect.height / pitch).rounded()))
        let radius = min(rect.width / CGFloat(hCount), rect.height / CGFloat(vCount)) * 0.33

        // Counter-clockwise perimeter so `clockwise: true` arcs notch strictly inward.
        let corners = [CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY),
                       CGPoint(x: rect.maxX, y: rect.maxY), CGPoint(x: rect.minX, y: rect.maxY)]
        let edges: [(Int, CGVector, CGFloat, CGFloat)] = [
            (hCount, CGVector(dx: 1, dy: 0), .pi, 0),
            (vCount, CGVector(dx: 0, dy: 1), -.pi * 0.5, .pi * 0.5),
            (hCount, CGVector(dx: -1, dy: 0), 0, -.pi),
            (vCount, CGVector(dx: 0, dy: -1), .pi * 0.5, -.pi * 0.5),
        ]
        let path = CGMutablePath()
        path.move(to: corners[0])
        for (idx, (count, dir, a0, a1)) in edges.enumerated() {
            let s = corners[idx], e = corners[(idx + 1) % 4]
            let stepX = (e.x - s.x) / CGFloat(count), stepY = (e.y - s.y) / CGFloat(count)
            for i in 0..<count {
                let cx = s.x + (CGFloat(i) + 0.5) * stepX, cy = s.y + (CGFloat(i) + 0.5) * stepY
                path.addLine(to: CGPoint(x: cx - dir.dx * radius, y: cy - dir.dy * radius))
                path.addArc(center: CGPoint(x: cx, y: cy), radius: radius, startAngle: a0, endAngle: a1, clockwise: true)
            }
            path.addLine(to: e)
        }
        path.closeSubpath()
        return path
    }

    // MARK: - 6. Torn Paper

    private static func drawTornPaperFrame(in ctx: CGContext, outer: CGRect, photo: CGRect, seed: UUID, rng: inout DeterministicRNG) {
        guard let deckled = makeTornPaperPath(in: outer, seed: seed) else { return }
        let c = AppStoreGraphics.sRGBColor

        withClipped(deckled, in: ctx) {
            fillLinearGradient(in: ctx, colors: [c(0.968, 0.946, 0.902, 1), c(0.942, 0.916, 0.865, 1), c(0.916, 0.885, 0.828, 1)],
                               locations: [0, 0.55, 1], start: CGPoint(x: outer.minX, y: outer.maxY), end: CGPoint(x: outer.maxX, y: outer.minY))
            drawPaperSpeckles(in: ctx, rect: outer, density: 0.0055, warmTone: true, rng: &rng)
            drawCottonFibers(in: ctx, rect: outer, rng: &rng)
            for (color, width) in [(c(0.76, 0.70, 0.60, 0.34), CGFloat(3.2)), (c(1.0, 0.99, 0.96, 0.78), CGFloat(1.5))] {
                ctx.setStrokeColor(color); ctx.setLineWidth(width); ctx.addPath(deckled); ctx.strokePath()
            }
        }
        punchPhotoOpening(in: ctx, photoRect: photo, cornerRadius: 0)
        drawInnerRabbetShadow(in: ctx, photoRect: photo, lipColor: c(0.62, 0.56, 0.47, 0.36), shadowDepth: 2.0)
    }

    private static func makeTornPaperPath(in rect: CGRect, seed: UUID) -> CGPath? {
        guard rect.width > 8, rect.height > 8 else { return nil }
        let short = min(rect.width, rect.height)
        let maxDeckle = AppStoreGraphics.clamp(short * 0.032, min: 2.2, max: 7.5)
        let step = AppStoreGraphics.clamp(short * 0.018, min: 3.0, max: 5.5)

        var rng = DeterministicRNG(uuid: seed)
        _ = rng.nextUInt64() // Decorrelate silhouette contour from interior speckle RNG stream.
        var points: [CGPoint] = []
        let edges: [(CGPoint, CGPoint, CGVector)] = [
            (CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY), CGVector(dx: 0, dy: 1)),
            (CGPoint(x: rect.maxX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.maxY), CGVector(dx: -1, dy: 0)),
            (CGPoint(x: rect.maxX, y: rect.maxY), CGPoint(x: rect.minX, y: rect.maxY), CGVector(dx: 0, dy: -1)),
            (CGPoint(x: rect.minX, y: rect.maxY), CGPoint(x: rect.minX, y: rect.minY), CGVector(dx: 1, dy: 0)),
        ]
        for (start, end, normal) in edges {
            let segments = max(6, Int((hypot(end.x - start.x, end.y - start.y) / step).rounded()))
            let pA = rng.nextRange(0...(2 * .pi)), pB = rng.nextRange(0...(2 * .pi))
            let fA = rng.nextRange(1.5...3.2), fB = rng.nextRange(5.5...10.5)
            var jitter: CGFloat = 0
            for i in 0..<segments {
                let t = CGFloat(i) / CGFloat(segments)
                let corner = min(1.0, min(t, 1.0 - t) * 7.0)
                let wave = (sin(t * .pi * 2 * fA + pA) * 0.5 + 0.5) * 0.45 + (sin(t * .pi * 2 * fB + pB) * 0.5 + 0.5) * 0.25
                jitter = jitter * 0.45 + rng.nextUnit() * 0.55
                let inset = AppStoreGraphics.clamp((wave + jitter * 0.42) * maxDeckle * (0.25 + 0.75 * corner), min: 0.2, max: maxDeckle)
                points.append(CGPoint(x: start.x + (end.x - start.x) * t + normal.dx * inset,
                                      y: start.y + (end.y - start.y) * t + normal.dy * inset))
            }
        }
        guard !points.isEmpty else { return nil }
        let path = CGMutablePath()
        path.addLines(between: points)
        path.closeSubpath()
        return path
    }

    // MARK: - Shared Geometry & Texture Helpers

    private enum RailEdge { case top, bottom, left, right }

    private struct MiterRail {
        let edge: RailEdge
        let path: CGPath
        let bounds: CGRect
        let profileStart, profileEnd: CGPoint
        var isLit: Bool { edge == .top || edge == .left }
        var isHorizontal: Bool { edge == .top || edge == .bottom }
    }

    private static func miterRails(outer o: CGRect, inner i: CGRect) -> [MiterRail] {
        func quad(_ pts: [CGPoint]) -> CGPath { let p = CGMutablePath(); p.addLines(between: pts); p.closeSubpath(); return p }
        let oBL = CGPoint(x: o.minX, y: o.minY), oBR = CGPoint(x: o.maxX, y: o.minY)
        let oTR = CGPoint(x: o.maxX, y: o.maxY), oTL = CGPoint(x: o.minX, y: o.maxY)
        let iBL = CGPoint(x: i.minX, y: i.minY), iBR = CGPoint(x: i.maxX, y: i.minY)
        let iTR = CGPoint(x: i.maxX, y: i.maxY), iTL = CGPoint(x: i.minX, y: i.maxY)
        return [
            MiterRail(edge: .top, path: quad([oTL, oTR, iTR, iTL]), bounds: CGRect(x: o.minX, y: i.maxY, width: o.width, height: max(0, o.maxY - i.maxY)),
                      profileStart: CGPoint(x: o.midX, y: o.maxY), profileEnd: CGPoint(x: o.midX, y: i.maxY)),
            MiterRail(edge: .bottom, path: quad([oBL, oBR, iBR, iBL]), bounds: CGRect(x: o.minX, y: o.minY, width: o.width, height: max(0, i.minY - o.minY)),
                      profileStart: CGPoint(x: o.midX, y: o.minY), profileEnd: CGPoint(x: o.midX, y: i.minY)),
            MiterRail(edge: .left, path: quad([oBL, oTL, iTL, iBL]), bounds: CGRect(x: o.minX, y: o.minY, width: max(0, i.minX - o.minX), height: o.height),
                      profileStart: CGPoint(x: o.minX, y: o.midY), profileEnd: CGPoint(x: i.minX, y: o.midY)),
            MiterRail(edge: .right, path: quad([oBR, oTR, iTR, iBR]), bounds: CGRect(x: i.maxX, y: o.minY, width: max(0, o.maxX - i.maxX), height: o.height),
                      profileStart: CGPoint(x: o.maxX, y: o.midY), profileEnd: CGPoint(x: i.maxX, y: o.midY)),
        ]
    }

    private static func fillMiterPlanes(in ctx: CGContext, outer: CGRect, inner: CGRect, colors: (top: CGColor, left: CGColor, right: CGColor, bottom: CGColor)) {
        for rail in miterRails(outer: outer, inner: inner) {
            withClipped(rail.path, in: ctx) {
                switch rail.edge {
                case .top:    ctx.setFillColor(colors.top)
                case .left:   ctx.setFillColor(colors.left)
                case .right:  ctx.setFillColor(colors.right)
                case .bottom: ctx.setFillColor(colors.bottom)
                }
                ctx.fill(rail.bounds)
            }
        }
    }

    private static func withClipped(_ path: CGPath, in ctx: CGContext, body: () -> Void) {
        ctx.saveGState(); ctx.addPath(path); ctx.clip(); body(); ctx.restoreGState()
    }

    private static func fillLinearGradient(
        in ctx: CGContext, colors: [CGColor], locations: [CGFloat], start: CGPoint, end: CGPoint, options: CGGradientDrawingOptions = []
    ) {
        guard let grad = CGGradient(colorsSpace: AppStoreGraphics.sRGBColorSpace, colors: colors as CFArray, locations: locations) else { return }
        ctx.drawLinearGradient(grad, start: start, end: end, options: options)
    }

    private static func drawMiterSeams(in ctx: CGContext, outer o: CGRect, inner i: CGRect, darkAlpha: CGFloat, highlightAlpha: CGFloat) {
        let pairs = [(CGPoint(x: o.minX, y: o.minY), CGPoint(x: i.minX, y: i.minY)), (CGPoint(x: o.maxX, y: o.minY), CGPoint(x: i.maxX, y: i.minY)),
                     (CGPoint(x: o.maxX, y: o.maxY), CGPoint(x: i.maxX, y: i.maxY)), (CGPoint(x: o.minX, y: o.maxY), CGPoint(x: i.minX, y: i.maxY))]
        ctx.saveGState()
        defer { ctx.restoreGState() }
        for (color, width, off) in [(AppStoreGraphics.sRGBColor(0, 0, 0, darkAlpha), CGFloat(0.75), CGFloat(0)),
                                    (AppStoreGraphics.sRGBColor(1, 0.97, 0.92, highlightAlpha), CGFloat(0.5), CGFloat(0.6))] {
            ctx.setLineWidth(width); ctx.setStrokeColor(color)
            for (a, b) in pairs { ctx.move(to: CGPoint(x: a.x + off, y: a.y + off)); ctx.addLine(to: CGPoint(x: b.x + off, y: b.y + off)) }
            ctx.strokePath()
        }
    }

    private static func drawBevelBorder(in ctx: CGContext, rect: CGRect, topLeft: CGColor, bottomRight: CGColor, width: CGFloat) {
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.setLineWidth(width); ctx.setLineCap(.square)
        ctx.setStrokeColor(topLeft)
        ctx.addLines(between: [CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.minX, y: rect.maxY), CGPoint(x: rect.maxX, y: rect.maxY)])
        ctx.strokePath()
        ctx.setStrokeColor(bottomRight)
        ctx.addLines(between: [CGPoint(x: rect.maxX, y: rect.maxY), CGPoint(x: rect.maxX, y: rect.minY), CGPoint(x: rect.minX, y: rect.minY)])
        ctx.strokePath()
    }

    private static func punchPhotoOpening(in ctx: CGContext, photoRect: CGRect, cornerRadius: CGFloat) {
        guard photoRect.width > 0, photoRect.height > 0 else { return }
        ctx.saveGState(); ctx.setBlendMode(.clear)
        if cornerRadius > 0 {
            ctx.addPath(CGPath(roundedRect: photoRect, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil))
            ctx.fillPath()
        } else {
            ctx.fill(photoRect)
        }
        ctx.restoreGState()
    }

    private static func drawInnerRabbetShadow(in ctx: CGContext, photoRect: CGRect, lipColor: CGColor, shadowDepth: CGFloat) {
        guard photoRect.width > 2, photoRect.height > 2 else { return }
        ctx.saveGState(); ctx.clip(to: photoRect)
        let colors = [AppStoreGraphics.sRGBColor(0, 0, 0, 0.24), AppStoreGraphics.sRGBColor(0, 0, 0, 0)]
        fillLinearGradient(in: ctx, colors: colors, locations: [0, 1],
                           start: CGPoint(x: photoRect.midX, y: photoRect.maxY), end: CGPoint(x: photoRect.midX, y: photoRect.maxY - shadowDepth))
        fillLinearGradient(in: ctx, colors: colors, locations: [0, 1],
                           start: CGPoint(x: photoRect.minX, y: photoRect.midY), end: CGPoint(x: photoRect.minX + shadowDepth * 0.85, y: photoRect.midY))
        ctx.restoreGState()
        ctx.saveGState(); ctx.setStrokeColor(lipColor); ctx.setLineWidth(0.75); ctx.stroke(photoRect.insetBy(dx: -0.35, dy: -0.35)); ctx.restoreGState()
    }

    private static func drawPaperSpeckles(in ctx: CGContext, rect: CGRect, density: CGFloat, warmTone: Bool, rng: inout DeterministicRNG) {
        let c = AppStoreGraphics.sRGBColor
        for _ in 0..<min(1400, max(40, Int(rect.width * rect.height * density))) {
            let size = rng.nextRange(0.6...1.6), dark = rng.nextUnit() > 0.38
            ctx.setFillColor(warmTone
                ? (dark ? c(0.62, 0.54, 0.42, rng.nextRange(0.04...0.11)) : c(1.0, 0.99, 0.96, rng.nextRange(0.08...0.18)))
                : (dark ? c(0.45, 0.43, 0.40, rng.nextRange(0.02...0.055)) : c(1, 1, 1, rng.nextRange(0.05...0.12))))
            ctx.fill(CGRect(x: rng.nextRange(rect.minX...rect.maxX), y: rng.nextRange(rect.minY...rect.maxY), width: size, height: size))
        }
    }

    private static func drawCottonFibers(in ctx: CGContext, rect: CGRect, rng: inout DeterministicRNG) {
        let c = AppStoreGraphics.sRGBColor
        ctx.saveGState(); ctx.setLineWidth(0.55)
        for _ in 0..<min(220, max(32, Int((rect.width * rect.height) / 550))) {
            let x = rng.nextRange(rect.minX...rect.maxX), y = rng.nextRange(rect.minY...rect.maxY)
            let angle = rng.nextRange(0...(2 * .pi)), len = rng.nextRange(3...9)
            ctx.setStrokeColor(rng.nextUnit() > 0.5 ? c(1.0, 0.99, 0.95, rng.nextRange(0.14...0.28)) : c(0.68, 0.61, 0.50, rng.nextRange(0.06...0.14)))
            ctx.move(to: CGPoint(x: x, y: y)); ctx.addLine(to: CGPoint(x: x + cos(angle) * len, y: y + sin(angle) * len)); ctx.strokePath()
        }
        ctx.restoreGState()
    }
}
