import AppKit
import CoreImage
import CoreText
import Foundation

// MARK: - Film Lab Engine

/// Analog film rendering, stock framing, and real-time chemical development for Arras Pro Film Lab.
enum FilmLabEngine {

    // MARK: - Completed Print & Pre-Graded Aperture Caches

    private final class FilmPrintCacheKey: NSObject, @unchecked Sendable {
        let seed: UUID
        let stock: FilmStockKind
        let caption: String
        let widthBucket: Int
        let heightBucket: Int
        let insetSignature: String
        let scaleTenths: Int
        let extraImageCount: Int
        private let cachedHash: Int

        init(
            seed: UUID,
            stock: FilmStockKind,
            caption: String,
            widthBucket: Int,
            heightBucket: Int,
            insetSignature: String,
            scaleTenths: Int,
            extraImageCount: Int
        ) {
            self.seed = seed
            self.stock = stock
            self.caption = caption
            self.widthBucket = widthBucket
            self.heightBucket = heightBucket
            self.insetSignature = insetSignature
            self.scaleTenths = scaleTenths
            self.extraImageCount = extraImageCount

            var hasher = Hasher()
            hasher.combine(seed)
            hasher.combine(stock.rawValue)
            hasher.combine(caption)
            hasher.combine(widthBucket)
            hasher.combine(heightBucket)
            hasher.combine(insetSignature)
            hasher.combine(scaleTenths)
            hasher.combine(extraImageCount)
            self.cachedHash = hasher.finalize()
        }

        override var hash: Int { cachedHash }

        override func isEqual(_ object: Any?) -> Bool {
            guard let other = object as? FilmPrintCacheKey else { return false }
            return seed == other.seed
                && stock == other.stock
                && caption == other.caption
                && widthBucket == other.widthBucket
                && heightBucket == other.heightBucket
                && insetSignature == other.insetSignature
                && scaleTenths == other.scaleTenths
                && extraImageCount == other.extraImageCount
        }
    }

    private final class CompletedPrintCache: @unchecked Sendable {
        static let shared = CompletedPrintCache()

        private struct WeakImage {
            weak var value: NSImage?
        }

        private final class Entry: @unchecked Sendable {
            let rendered: NSImage
            weak var sourceImage: NSImage?
            let extraImages: [WeakImage]

            init(rendered: NSImage, sourceImage: NSImage, extraImages: [NSImage]) {
                self.rendered = rendered
                self.sourceImage = sourceImage
                self.extraImages = extraImages.map { WeakImage(value: $0) }
            }

            func matches(sourceImage: NSImage, extraImages: [NSImage]) -> Bool {
                guard self.sourceImage === sourceImage,
                      self.extraImages.count == extraImages.count else {
                    return false
                }
                return zip(self.extraImages, extraImages).allSatisfy { $0.value === $1 }
            }
        }

        private let cache: NSCache<FilmPrintCacheKey, Entry>
        private let memoryPressureSource: DispatchSourceMemoryPressure

        private init() {
            let cache = NSCache<FilmPrintCacheKey, Entry>()
            cache.countLimit = 32
            cache.totalCostLimit = 32 * 1024 * 1024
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

        func image(forKey key: FilmPrintCacheKey, sourceImage: NSImage, extraImages: [NSImage]) -> NSImage? {
            guard let entry = cache.object(forKey: key),
                  entry.matches(sourceImage: sourceImage, extraImages: extraImages) else {
                return nil
            }
            return entry.rendered
        }

        func insert(_ rendered: NSImage, forKey key: FilmPrintCacheKey, sourceImage: NSImage, extraImages: [NSImage], cost: Int) {
            cache.setObject(Entry(rendered: rendered, sourceImage: sourceImage, extraImages: extraImages), forKey: key, cost: max(1, cost))
        }

        func removeAll() {
            cache.removeAllObjects()
        }
    }

    /// Caches pre-graded target-sized aperture `CGImage`s so live development ticks only run
    /// the lightweight chemical curve instead of re-running full-res grading/grain/leaks.
    private final class GradedApertureCache: @unchecked Sendable {
        static let shared = GradedApertureCache()

        private final class Entry: @unchecked Sendable {
            let graded: CGImage
            weak var sourceImage: NSImage?
            init(graded: CGImage, sourceImage: NSImage) {
                self.graded = graded
                self.sourceImage = sourceImage
            }
        }

        private let cache: NSCache<NSString, Entry>
        private let memoryPressureSource: DispatchSourceMemoryPressure

        private init() {
            let cache = NSCache<NSString, Entry>()
            cache.countLimit = 32
            cache.totalCostLimit = 16 * 1024 * 1024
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

        func image(forKey key: String, sourceImage: NSImage) -> CGImage? {
            guard let entry = cache.object(forKey: key as NSString),
                  entry.sourceImage === sourceImage else {
                return nil
            }
            return entry.graded
        }

        func insert(_ graded: CGImage, forKey key: String, sourceImage: NSImage) {
            let cost = max(1, graded.bytesPerRow * graded.height)
            cache.setObject(Entry(graded: graded, sourceImage: sourceImage), forKey: key as NSString, cost: cost)
        }

        func removeAll() {
            cache.removeAllObjects()
        }
    }

    static func clearCache() {
        CompletedPrintCache.shared.removeAll()
        GradedApertureCache.shared.removeAll()
    }

    static func handleMemoryPressure() {
        clearCache()
    }

    // MARK: - Stock Border & Aperture Geometry

    static func stockBorderInsets(for stock: FilmStockKind, photoSize: CGSize) -> NSEdgeInsets {
        let short = min(max(40, photoSize.width.isFinite ? photoSize.width : 200),
                        max(40, photoSize.height.isFinite ? photoSize.height : 200))
        func edge(_ frac: CGFloat, _ lo: CGFloat, _ hi: CGFloat) -> CGFloat {
            AppStoreGraphics.clamp(short * frac, min: lo, max: hi)
        }
        let top, side, bottom: CGFloat
        switch stock {
        case .classicInstant:  side = edge(0.085, 8, 32);  top = side;                 bottom = edge(0.28, 24, 96)
        case .squareInstant:   side = edge(0.09, 9, 34);   top = side;                 bottom = edge(0.30, 26, 100)
        case .wideInstant:     side = edge(0.095, 10, 36); top = edge(0.08, 8, 28);    bottom = edge(0.22, 20, 76)
        case .halfFramePair:   side = edge(0.075, 8, 26);  top = edge(0.13, 14, 36);   bottom = edge(0.18, 22, 48)
        case .photoBoothStrip: side = edge(0.08, 6, 20);   top = side;                 bottom = edge(0.16, 16, 38)
        case .expiredFilm:     side = edge(0.08, 8, 28);   top = side;                 bottom = edge(0.22, 18, 72)
        }
        return NSEdgeInsets(top: top, left: side, bottom: bottom, right: side)
    }

    /// Exact inner photo aperture rectangle inside an outer Film Lab frame of `frameSize`.
    /// When `photoSize` is nil, inverts `stockBorderInsets(for:photoSize:)` so callers passing
    /// an already-padded outer frame never suffer double-insetting or Googly Eyes misalignment.
    static func photoApertureRect(
        for frameSize: CGSize,
        stock: FilmStockKind,
        photoSize: CGSize? = nil
    ) -> CGRect {
        guard frameSize.width > 2, frameSize.height > 2,
              frameSize.width.isFinite, frameSize.height.isFinite else {
            return .zero
        }
        let resolvedPhoto = photoSize ?? inferredPhotoSize(fromOuterSize: frameSize, stock: stock)
        let insets = stockBorderInsets(for: stock, photoSize: resolvedPhoto)
        let clampedH = min(insets.left + insets.right, max(0, frameSize.width - 2))
        let clampedV = min(insets.top + insets.bottom, max(0, frameSize.height - 2))
        let hScale = (insets.left + insets.right) > 0 ? clampedH / (insets.left + insets.right) : 1
        let vScale = (insets.top + insets.bottom) > 0 ? clampedV / (insets.top + insets.bottom) : 1
        let left = insets.left * hScale
        let bottom = insets.bottom * vScale
        return CGRect(
            x: left,
            y: bottom,
            width: max(2, frameSize.width - clampedH),
            height: max(2, frameSize.height - clampedV)
        )
    }

    /// Returns the individual photo panel rectangles inside `frameSize` for single- and multi-panel stocks.
    static func panelRects(
        for frameSize: CGSize,
        stock: FilmStockKind,
        photoSize: CGSize? = nil
    ) -> [CGRect] {
        let innerRect = photoApertureRect(for: frameSize, stock: stock, photoSize: photoSize)
        guard innerRect.width > 2, innerRect.height > 2 else { return [] }
        return panelGeometries(for: stock, innerRect: innerRect)
    }

    /// Each print panel that shows the primary photo, with the rectangle the whole primary
    /// image occupies once aspect-filled (and split, for a wide half-frame diptych) into it.
    /// Mirrors `panels(for:innerRect:pool:)` so overlays such as Googly Eyes land on the
    /// subject in every booth frame instead of across the gutters.
    static func primaryImageFrames(
        for outerSize: CGSize, stock: FilmStockKind, imageSize: CGSize, extraImageCount: Int = 0
    ) -> [(panel: CGRect, imageFrame: CGRect)] {
        guard imageSize.width > 0, imageSize.height > 0 else { return [] }
        let rects = panelRects(for: outerSize, stock: stock)
        let poolCount = 1 + max(0, extraImageCount)
        func fill(_ rect: CGRect, range: ClosedRange<CGFloat>) -> CGRect {
            let subWidth = imageSize.width * (range.upperBound - range.lowerBound)
            let scale = max(rect.width / subWidth, rect.height / imageSize.height)
            let drawnSubWidth = subWidth * scale
            let subMinX = rect.midX - drawnSubWidth / 2
            return CGRect(x: subMinX - range.lowerBound * imageSize.width * scale,
                          y: rect.midY - imageSize.height * scale / 2,
                          width: imageSize.width * scale, height: imageSize.height * scale)
        }
        switch stock {
        case .classicInstant, .squareInstant, .wideInstant, .expiredFilm:
            return rects.map { ($0, fill($0, range: 0...1)) }
        case .halfFramePair:
            guard rects.count == 2 else { return [] }
            if poolCount >= 2 { return [(rects[0], fill(rects[0], range: 0...1))] }
            let split = (imageSize.width / imageSize.height) >= 1.15
            return split
                ? [(rects[0], fill(rects[0], range: 0.0...0.52)), (rects[1], fill(rects[1], range: 0.48...1.0))]
                : rects.map { ($0, fill($0, range: 0...1)) }
        case .photoBoothStrip:
            return rects.enumerated().filter { $0.offset % poolCount == 0 }.map { ($0.element, fill($0.element, range: 0...1)) }
        }
    }

    /// Maps chemical development progress (`0...1`) to an overlay opacity so Googly Eyes fade in
    /// naturally as the face emerges from unexposed dark emulsion.
    static func googlyEyesOpacity(forDevelopmentProgress progress: Double) -> Float {
        let clamped = AppStoreGraphics.clamp(progress.isFinite ? progress : 1.0, min: 0.0, max: 1.0)
        return Float(smoothstep(0.15, 0.85, clamped))
    }

    /// Monotonically solves `photoSize + stockBorderInsets(photoSize) == outerSize` via damped fixed-point iteration.
    private static func inferredPhotoSize(fromOuterSize outerSize: CGSize, stock: FilmStockKind) -> CGSize {
        var p = outerSize
        for _ in 0..<12 {
            let ins = stockBorderInsets(for: stock, photoSize: p)
            let nextW = max(2, outerSize.width - ins.left - ins.right)
            let nextH = max(2, outerSize.height - ins.top - ins.bottom)
            p = CGSize(width: (p.width + nextW) * 0.5, height: (p.height + nextH) * 0.5)
        }
        return p
    }

    // MARK: - Frame Rendering

    static func renderFilmFrame(
        image: NSImage,
        extraImages: [NSImage] = [],
        settings: FilmLabSettings,
        progress: Double,
        outerSize: CGSize,
        seed: UUID,
        scale: CGFloat? = nil,
        apertureInsets: NSEdgeInsets? = nil
    ) -> NSImage? {
        guard outerSize.width >= 2, outerSize.height >= 2,
              outerSize.width.isFinite, outerSize.height.isFinite else { return nil }

        let clampedProgress = AppStoreGraphics.clamp(progress.isFinite ? progress : 1.0, min: 0.0, max: 1.0)
        let defaultScale: CGFloat = max(outerSize.width, outerSize.height) > 1200 ? 1.0 : 2.0
        let resolvedScale: CGFloat = scale.map {
            AppStoreGraphics.clampFinite($0, min: 1.0, max: 3.0, fallback: defaultScale)
        } ?? defaultScale

        let innerRect: CGRect
        let resolvedInsets: NSEdgeInsets
        if let apertureInsets {
            let left = max(0, apertureInsets.left.isFinite ? apertureInsets.left : 0)
            let right = max(0, apertureInsets.right.isFinite ? apertureInsets.right : 0)
            let top = max(0, apertureInsets.top.isFinite ? apertureInsets.top : 0)
            let bottom = max(0, apertureInsets.bottom.isFinite ? apertureInsets.bottom : 0)
            resolvedInsets = NSEdgeInsets(top: top, left: left, bottom: bottom, right: right)
            innerRect = CGRect(
                x: left,
                y: bottom,
                width: max(2, outerSize.width - left - right),
                height: max(2, outerSize.height - top - bottom)
            )
        } else {
            innerRect = photoApertureRect(for: outerSize, stock: settings.stock)
            resolvedInsets = NSEdgeInsets(
                top: max(0, outerSize.height - innerRect.maxY),
                left: max(0, innerRect.minX),
                bottom: max(0, innerRect.minY),
                right: max(0, outerSize.width - innerRect.maxX)
            )
        }

        let insetSignature = "\(Int((resolvedInsets.top * 10).rounded())),\(Int((resolvedInsets.left * 10).rounded())),\(Int((resolvedInsets.bottom * 10).rounded())),\(Int((resolvedInsets.right * 10).rounded()))"
        let sanitizedCaption = FilmLabSettings.sanitizeCaption(settings.caption)
        let cacheKey: FilmPrintCacheKey? = clampedProgress >= 1.0
            ? FilmPrintCacheKey(
                seed: seed,
                stock: settings.stock,
                caption: sanitizedCaption ?? "",
                widthBucket: Int(outerSize.width.rounded()),
                heightBucket: Int(outerSize.height.rounded()),
                insetSignature: insetSignature,
                scaleTenths: Int((resolvedScale * 10).rounded()),
                extraImageCount: extraImages.count
            )
            : nil

        if let cacheKey,
           let cached = CompletedPrintCache.shared.image(forKey: cacheKey, sourceImage: image, extraImages: extraImages) {
            return cached
        }

        let renderedImage = AppStoreGraphics.renderImage(size: outerSize, scale: resolvedScale) { ctx in
            let outerRect = CGRect(origin: .zero, size: outerSize)

            drawStockPaperBase(in: ctx, outerRect: outerRect, innerRect: innerRect, stock: settings.stock, seed: seed)

            for (index, panel) in panels(for: settings.stock, innerRect: innerRect, pool: [image] + extraImages).enumerated() {
                drawPhotoAperture(in: ctx, panel: panel, stock: settings.stock, progress: clampedProgress, scale: resolvedScale, seed: seed, panelIndex: index)
            }

            var chinBand = CGRect(x: outerRect.minX, y: outerRect.minY, width: outerRect.width, height: resolvedInsets.bottom)
            if settings.stock == .halfFramePair {
                chinBand = drawHalfFrameFilmAccents(in: ctx, outerRect: outerRect, innerRect: innerRect, seed: seed)
            }

            let isTomorrowBlank = settings.developSpeed == .tomorrow && clampedProgress < 0.05
            if settings.developSpeed == .tomorrow && clampedProgress <= 0.0001 {
                drawTomorrowChinLabel(in: ctx, outerRect: outerRect, chinBand: chinBand, stock: settings.stock)
            } else if !isTomorrowBlank, chinBand.height >= 12, let caption = sanitizedCaption {
                drawChinCaption(caption, in: ctx, outerRect: outerRect, chinBand: chinBand, stock: settings.stock, progress: clampedProgress)
            }

            let radius: CGFloat = settings.stock == .photoBoothStrip ? 2 : 3
            ctx.addPath(CGPath(roundedRect: outerRect.insetBy(dx: 0.5, dy: 0.5), cornerWidth: radius, cornerHeight: radius, transform: nil))
            ctx.setStrokeColor(AppStoreGraphics.sRGBColor(0, 0, 0, 0.12))
            ctx.setLineWidth(1.0)
            ctx.strokePath()
        }
        guard let rendered = renderedImage else { return nil }

        if let cacheKey {
            let cost: Int = {
                if let cg = AppStoreGraphics.cgImage(from: rendered) {
                    return cg.bytesPerRow * cg.height
                }
                let pw = max(1, Int((outerSize.width * resolvedScale).rounded()))
                let ph = max(1, Int((outerSize.height * resolvedScale).rounded()))
                return pw * ph * 4
            }()
            CompletedPrintCache.shared.insert(rendered, forKey: cacheKey, sourceImage: image, extraImages: extraImages, cost: cost)
        }
        return rendered
    }

    // MARK: - Panel Layout

    private typealias Panel = (rect: CGRect, image: NSImage, subcrop: ClosedRange<CGFloat>?)

    private static func panelGeometries(for stock: FilmStockKind, innerRect: CGRect) -> [CGRect] {
        switch stock {
        case .classicInstant, .squareInstant, .wideInstant, .expiredFilm:
            return [innerRect]
        case .halfFramePair:
            let divider = AppStoreGraphics.clamp(innerRect.width * 0.036, min: 4, max: 14)
            let w = max(2, (innerRect.width - divider) * 0.5)
            return [
                CGRect(x: innerRect.minX, y: innerRect.minY, width: w, height: innerRect.height),
                CGRect(x: innerRect.minX + w + divider, y: innerRect.minY, width: w, height: innerRect.height),
            ]
        case .photoBoothStrip:
            // Landscape photo-booth widgets use a clean 2x2 booth grid instead of 4 squashed slivers.
            if innerRect.width > innerRect.height * 1.15 {
                let gutterX = AppStoreGraphics.clamp(innerRect.width * 0.022, min: 3, max: 10)
                let gutterY = AppStoreGraphics.clamp(innerRect.height * 0.028, min: 3, max: 10)
                let w = max(2, (innerRect.width - gutterX) * 0.5)
                let h = max(2, (innerRect.height - gutterY) * 0.5)
                let topY = innerRect.maxY - h
                let botY = innerRect.minY
                return [
                    CGRect(x: innerRect.minX, y: topY, width: w, height: h),
                    CGRect(x: innerRect.minX + w + gutterX, y: topY, width: w, height: h),
                    CGRect(x: innerRect.minX, y: botY, width: w, height: h),
                    CGRect(x: innerRect.minX + w + gutterX, y: botY, width: w, height: h),
                ]
            }
            let gutter = AppStoreGraphics.clamp(innerRect.height * 0.018, min: 3, max: 10)
            let h = max(2, (innerRect.height - gutter * 3) / 4)
            return (0..<4).map { i in
                let y = innerRect.maxY - CGFloat(i + 1) * h - CGFloat(i) * gutter
                return CGRect(x: innerRect.minX, y: y, width: innerRect.width, height: h)
            }
        }
    }

    private static func panels(for stock: FilmStockKind, innerRect: CGRect, pool: [NSImage]) -> [Panel] {
        guard let primary = pool.first else { return [] }
        let rects = panelGeometries(for: stock, innerRect: innerRect)
        switch stock {
        case .classicInstant, .squareInstant, .wideInstant, .expiredFilm:
            return rects.map { ($0, primary, nil) }
        case .halfFramePair:
            guard rects.count == 2 else { return [] }
            if pool.count >= 2 { return [(rects[0], pool[0], nil), (rects[1], pool[1], nil)] }
            // Split wide single photos across the diptych; pair portrait/square frames side by side.
            let split = primary.size.height > 0 && (primary.size.width / primary.size.height) >= 1.15
            return [(rects[0], primary, split ? 0.0...0.52 : nil), (rects[1], primary, split ? 0.48...1.0 : nil)]
        case .photoBoothStrip:
            return rects.enumerated().map { idx, rect in
                (rect, pool[idx % pool.count], nil)
            }
        }
    }

    // MARK: - Paper & Stock Borders

    private static func drawStockPaperBase(in ctx: CGContext, outerRect: CGRect, innerRect: CGRect, stock: FilmStockKind, seed: UUID) {
        ctx.saveGState()
        defer { ctx.restoreGState() }

        let c = AppStoreGraphics.sRGBColor
        let spec: (r: CGFloat, top: CGColor, bottom: CGColor) = switch stock {
        case .classicInstant:  (3, c(0.972, 0.968, 0.948, 1), c(0.935, 0.928, 0.902, 1))
        case .squareInstant:   (3, c(0.968, 0.968, 0.958, 1), c(0.928, 0.928, 0.912, 1))
        case .wideInstant:     (3, c(0.968, 0.952, 0.916, 1), c(0.928, 0.905, 0.858, 1))
        case .halfFramePair:   (2.5, c(0.948, 0.935, 0.905, 1), c(0.915, 0.898, 0.862, 1))
        case .photoBoothStrip: (2, c(0.976, 0.972, 0.954, 1), c(0.942, 0.935, 0.912, 1))
        case .expiredFilm:     (3, c(0.935, 0.900, 0.825, 1), c(0.875, 0.824, 0.720, 1))
        }

        ctx.addPath(CGPath(roundedRect: outerRect, cornerWidth: spec.r, cornerHeight: spec.r, transform: nil))
        ctx.clip()
        drawLinearGradient(in: ctx, colors: [spec.top, spec.bottom], locations: [0, 1],
                           start: CGPoint(x: outerRect.midX, y: outerRect.maxY),
                           end: CGPoint(x: outerRect.midX, y: outerRect.minY))

        switch stock {
        case .halfFramePair:
            let rim = AppStoreGraphics.clamp(min(outerRect.width, outerRect.height) * 0.018, min: 2.5, max: 6)
            ctx.setFillColor(c(0.115, 0.110, 0.104, 1))
            ctx.fill(outerRect.insetBy(dx: rim, dy: rim))
        case .photoBoothStrip:
            ctx.setStrokeColor(c(0.15, 0.14, 0.13, 0.10))
            ctx.setLineWidth(0.75)
            ctx.stroke(outerRect.insetBy(dx: 2.5, dy: 2.5))
        case .expiredFilm:
            var rng = DeterministicRNG(uuid: seed)
            let center = CGPoint(x: (rng.nextUInt64() & 1) == 0 ? outerRect.minX : outerRect.maxX,
                                 y: (rng.nextUInt64() & 1) == 0 ? outerRect.minY : outerRect.maxY)
            if let patina = CGGradient(colorsSpace: AppStoreGraphics.sRGBColorSpace,
                                       colors: [c(0.68, 0.44, 0.20, 0.22), c(0.68, 0.44, 0.20, 0)] as CFArray,
                                       locations: [0, 1]) {
                ctx.drawRadialGradient(patina, startCenter: center, startRadius: 0,
                                       endCenter: center, endRadius: max(outerRect.width, outerRect.height) * 0.72, options: [])
            }
            ctx.setStrokeColor(c(0.42, 0.30, 0.16, 0.20))
            ctx.setLineWidth(4)
            ctx.stroke(outerRect)
        case .classicInstant, .squareInstant, .wideInstant:
            drawLinearGradient(in: ctx, colors: [c(1, 1, 1, 0.20), c(1, 1, 1, 0)], locations: [0, 1],
                               start: CGPoint(x: outerRect.minX, y: outerRect.maxY),
                               end: CGPoint(x: outerRect.maxX, y: outerRect.minY))
        }

        if stock != .halfFramePair && stock != .photoBoothStrip {
            ctx.setFillColor(c(0.08, 0.08, 0.08, 0.14))
            ctx.fill(innerRect.insetBy(dx: -1.0, dy: -1.0))
        }
    }

    /// Draws 35mm sprockets near the outer film edges and returns the unobstructed lower caption band
    /// between the bottom sprocket row and `innerRect.minY`.
    private static func drawHalfFrameFilmAccents(in ctx: CGContext, outerRect: CGRect, innerRect: CGRect, seed: UUID) -> CGRect {
        ctx.saveGState()
        defer { ctx.restoreGState() }

        let rim = AppStoreGraphics.clamp(min(outerRect.width, outerRect.height) * 0.018, min: 2.5, max: 6)
        let topMargin = max(0, outerRect.maxY - innerRect.maxY)
        let bottomMargin = max(0, innerRect.minY - outerRect.minY)
        let sprocketH = AppStoreGraphics.clamp(min(topMargin, bottomMargin) * 0.28, min: 3, max: 6.5)
        let sprocketW = sprocketH * 1.35, spacing = sprocketW * 1.9
        let topY = max(innerRect.maxY + 1.5, outerRect.maxY - rim - sprocketH - 2.0)
        let bottomY = min(innerRect.minY - sprocketH - 1.5, outerRect.minY + rim + 2.0)

        if sprocketH >= 3, outerRect.width > spacing * 2 {
            ctx.setFillColor(AppStoreGraphics.sRGBColor(0.93, 0.91, 0.87, 0.86))
            let r = min(1.5, sprocketH * 0.28)
            var x = innerRect.minX + 2
            while x + sprocketW <= innerRect.maxX - 2 {
                ctx.addPath(CGPath(roundedRect: CGRect(x: x, y: topY, width: sprocketW, height: sprocketH), cornerWidth: r, cornerHeight: r, transform: nil))
                ctx.addPath(CGPath(roundedRect: CGRect(x: x, y: bottomY, width: sprocketW, height: sprocketH), cornerWidth: r, cornerHeight: r, transform: nil))
                x += spacing
            }
            ctx.fillPath()
        }

        let topLabelSpace = topY - innerRect.maxY - 2.0
        if topLabelSpace >= 7.5, outerRect.width >= 130 {
            var rng = DeterministicRNG(uuid: seed)
            let n = 12 + Int(rng.nextUInt64() % 22)
            let fontSize = AppStoreGraphics.clamp(topLabelSpace * 0.72, min: 6.0, max: 8.5)
            let font = NSFont.monospacedSystemFont(ofSize: fontSize, weight: .medium)
            let line = CTLineCreateWithAttributedString(NSAttributedString(
                string: "\(n)A   \(n + 1)",
                attributes: [.font: font, .foregroundColor: NSColor(srgbRed: 0.90, green: 0.66, blue: 0.30, alpha: 0.72)]
            ))
            var ascent: CGFloat = 0, descent: CGFloat = 0
            let lineWidth = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, nil))
            let baselineY = innerRect.maxY + 1.0 + (topLabelSpace - (ascent + descent)) * 0.5 + descent
            ctx.textMatrix = .identity
            ctx.textPosition = CGPoint(x: innerRect.midX - lineWidth * 0.5, y: baselineY)
            CTLineDraw(line, ctx)
        }

        let captionMinY = bottomY + sprocketH + 1.5
        let captionHeight = max(0, innerRect.minY - captionMinY - 1.5)
        return CGRect(x: outerRect.minX, y: captionMinY, width: outerRect.width, height: captionHeight)
    }

    // MARK: - Chin Typography

    private static func drawTomorrowChinLabel(in ctx: CGContext, outerRect: CGRect, chinBand: CGRect, stock: FilmStockKind) {
        guard chinBand.height >= 11, outerRect.width >= 100 else { return }
        let size = AppStoreGraphics.clamp(min(chinBand.height * 0.42, outerRect.width * 0.045), min: 7.0, max: 12.0)
        let color = stock == .halfFramePair
            ? NSColor(srgbRed: 0.86, green: 0.84, blue: 0.78, alpha: 0.78)
            : NSColor(srgbRed: 0.34, green: 0.33, blue: 0.31, alpha: 0.78)
        let line = CTLineCreateWithAttributedString(NSAttributedString(
            string: "Develops tomorrow morning",
            attributes: [.font: NSFont.systemFont(ofSize: size, weight: .regular), .foregroundColor: color]
        ))
        drawCenteredChinLine(line, in: ctx, band: chinBand)
    }

    private static func drawChinCaption(_ caption: String, in ctx: CGContext, outerRect: CGRect, chinBand: CGRect, stock: FilmStockKind, progress: Double) {
        guard chinBand.height >= 12, outerRect.width >= 56 else { return }
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.setAllowsFontSmoothing(true)
        ctx.setShouldSmoothFonts(true)

        let hPad = AppStoreGraphics.clamp(outerRect.width * 0.08, min: 8, max: 24)
        let maxWidth = max(20, outerRect.width - hPad * 2)
        let alpha = 0.84 * CGFloat(AppStoreGraphics.clamp(progress, min: 0.25, max: 1.0))
        let color = stock == .halfFramePair
            ? NSColor(srgbRed: 0.90, green: 0.87, blue: 0.81, alpha: alpha)
            : NSColor(srgbRed: 0.25, green: 0.24, blue: 0.22, alpha: alpha)
        func makeLine(_ text: String, size: CGFloat) -> CTLine {
            CTLineCreateWithAttributedString(NSAttributedString(
                string: text, attributes: [.font: PhotoBackNoteRenderer.handwritingFont(size: size), .foregroundColor: color]
            ))
        }

        let maxFontForBand = stock == .halfFramePair ? chinBand.height * 0.68 : chinBand.height * 0.44
        var fontSize = AppStoreGraphics.clamp(min(maxFontForBand, outerRect.width * 0.072), min: 8.0, max: 18.0)
        var raw = makeLine(caption, size: fontSize)
        var width = CGFloat(CTLineGetTypographicBounds(raw, nil, nil, nil))
        if width > maxWidth, width > 0 {
            let scaled = max(7.5, (fontSize * (maxWidth / width)).rounded(.down))
            if scaled < fontSize {
                fontSize = scaled
                raw = makeLine(caption, size: fontSize)
                width = CGFloat(CTLineGetTypographicBounds(raw, nil, nil, nil))
            }
        }
        let drawLine = width > maxWidth
            ? (CTLineCreateTruncatedLine(raw, Double(maxWidth), .end, makeLine("…", size: fontSize)) ?? raw)
            : raw

        ctx.clip(to: CGRect(x: chinBand.minX + hPad * 0.5, y: chinBand.minY, width: max(1, chinBand.width - hPad), height: max(1, chinBand.height)))
        drawCenteredChinLine(drawLine, in: ctx, band: chinBand)
    }

    private static func drawCenteredChinLine(_ line: CTLine, in ctx: CGContext, band: CGRect) {
        var ascent: CGFloat = 0, descent: CGFloat = 0
        let width = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, nil))
        ctx.textMatrix = .identity
        ctx.textPosition = CGPoint(x: band.midX - width * 0.5, y: band.minY + (band.height - (ascent + descent)) * 0.5 + descent)
        CTLineDraw(line, ctx)
    }

    // MARK: - Core Image Stock Grading & Chemical Development

    private struct StockGrade {
        let temp, tint: CGFloat
        let sat, con, bri, vigI, vigR: Double
        let grain: CGFloat
        let expired: Bool
    }

    private static func grade(for stock: FilmStockKind) -> StockGrade {
        switch stock {
        case .classicInstant:  return StockGrade(temp: 6180, tint: 4,  sat: 0.93, con: 1.05, bri: 0.015, vigI: 0.28, vigR: 1.5,  grain: 0,     expired: false)
        case .squareInstant:   return StockGrade(temp: 6340, tint: 2,  sat: 0.96, con: 1.07, bri: 0.01,  vigI: 0.22, vigR: 1.6,  grain: 0,     expired: false)
        case .wideInstant:     return StockGrade(temp: 6420, tint: -2, sat: 0.95, con: 1.03, bri: 0.015, vigI: 0.18, vigR: 1.7,  grain: 0,     expired: false)
        case .halfFramePair:   return StockGrade(temp: 6250, tint: 3,  sat: 1.02, con: 1.08, bri: 0.0,   vigI: 0.24, vigR: 1.5,  grain: 0.045, expired: false)
        case .photoBoothStrip: return StockGrade(temp: 6600, tint: 2,  sat: 0.85, con: 1.12, bri: 0.025, vigI: 0.26, vigR: 1.4,  grain: 0.035, expired: false)
        case .expiredFilm:     return StockGrade(temp: 5800, tint: 14, sat: 0.78, con: 0.92, bri: 0.02,  vigI: 0.36, vigR: 1.35, grain: 0.075, expired: true)
        }
    }

    private static func drawPhotoAperture(
        in ctx: CGContext, panel: Panel, stock: FilmStockKind, progress: Double,
        scale: CGFloat, seed: UUID, panelIndex: Int
    ) {
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.clip(to: panel.rect)

        let targetSize = CGSize(width: max(2, (panel.rect.width * scale).rounded()), height: max(2, (panel.rect.height * scale).rounded()))
        if let cg = renderDevelopedAperture(panel: panel, stock: stock, progress: progress, targetSize: targetSize, seed: seed, panelIndex: panelIndex) {
            ctx.draw(cg, in: panel.rect)
        } else {
            ctx.setFillColor(AppStoreGraphics.sRGBColor(0.08, 0.14, 0.15))
            ctx.fill(panel.rect)
        }

        if progress < 0.99 {
            let a = CGFloat((1.0 - progress) * 0.18), c = AppStoreGraphics.sRGBColor
            drawLinearGradient(in: ctx, colors: [c(0.76, 0.90, 0.92, a), c(0.76, 0.90, 0.92, 0), c(0.95, 0.98, 1, a * 0.55)],
                               locations: [0, 0.52, 1],
                               start: CGPoint(x: panel.rect.minX, y: panel.rect.maxY),
                               end: CGPoint(x: panel.rect.maxX, y: panel.rect.minY))
        }
        ctx.setStrokeColor(AppStoreGraphics.sRGBColor(0, 0, 0, 0.18))
        ctx.setLineWidth(1.0)
        ctx.stroke(panel.rect.insetBy(dx: 0.5, dy: 0.5))
    }

    private static func renderDevelopedAperture(
        panel: Panel, stock: FilmStockKind, progress: Double, targetSize: CGSize, seed: UUID, panelIndex: Int
    ) -> CGImage? {
        let extent = CGRect(origin: .zero, size: targetSize)
        guard progress > 0.0001 else {
            return AppStoreGraphics.ciContext.createCGImage(unexposedEmulsion(extent: extent), from: extent)
        }

        let subKey: String
        if let sub = panel.subcrop {
            subKey = "\(Int((sub.lowerBound * 100).rounded()))-\(Int((sub.upperBound * 100).rounded()))"
        } else {
            subKey = "full"
        }
        let gradedKey = "\(seed.uuidString)|\(stock.rawValue)|\(panelIndex)|\(Int(targetSize.width))x\(Int(targetSize.height))|\(subKey)"

        let gradedCG: CGImage
        if let cached = GradedApertureCache.shared.image(forKey: gradedKey, sourceImage: panel.image) {
            gradedCG = cached
        } else {
            guard let sourceCG = extractCGImage(from: panel.image) else {
                return AppStoreGraphics.ciContext.createCGImage(unexposedEmulsion(extent: extent), from: extent)
            }
            var ci = CIImage(cgImage: sourceCG)
            if let sub = panel.subcrop {
                let src = ci.extent
                let crop = CGRect(x: src.minX + src.width * sub.lowerBound, y: src.minY,
                                  width: max(1, src.width * (sub.upperBound - sub.lowerBound)), height: src.height).integral.intersection(src)
                if !crop.isEmpty { ci = ci.cropped(to: crop).transformed(by: CGAffineTransform(translationX: -crop.minX, y: -crop.minY)) }
            }

            // Aspect-fill into target aperture pixel dimensions.
            let src = ci.extent
            if src.width > 0, src.height > 0 {
                let s = max(targetSize.width / src.width, targetSize.height / src.height)
                let scaled = ci.transformed(by: CGAffineTransform(scaleX: s, y: s))
                let e = scaled.extent
                let crop = CGRect(x: e.minX + (e.width - targetSize.width) * 0.5, y: e.minY + (e.height - targetSize.height) * 0.5,
                                  width: targetSize.width, height: targetSize.height)
                ci = scaled.cropped(to: crop).transformed(by: CGAffineTransform(translationX: -crop.minX, y: -crop.minY))
            }

            ci = applyStockColorGrade(ci, stock: stock, extent: extent, seed: seed, panelIndex: panelIndex)
            guard let renderedGraded = AppStoreGraphics.ciContext.createCGImage(ci.cropped(to: extent), from: extent) else {
                return nil
            }
            GradedApertureCache.shared.insert(renderedGraded, forKey: gradedKey, sourceImage: panel.image)
            gradedCG = renderedGraded
        }

        if progress >= 0.9999 {
            return gradedCG
        }
        let emerging = applyChemicalDevelopmentCurve(CIImage(cgImage: gradedCG), progress: progress, extent: extent)
        return AppStoreGraphics.ciContext.createCGImage(emerging.cropped(to: extent), from: extent)
    }

    private static func applyStockColorGrade(_ input: CIImage, stock: FilmStockKind, extent: CGRect, seed: UUID, panelIndex: Int) -> CIImage {
        let g = grade(for: stock)
        var image = input
        if g.expired {
            image = image.applyingFilter("CIToneCurve", parameters: [
                "inputPoint0": CIVector(x: 0, y: 0.085), "inputPoint1": CIVector(x: 0.25, y: 0.295),
                "inputPoint2": CIVector(x: 0.50, y: 0.530), "inputPoint3": CIVector(x: 0.75, y: 0.770),
                "inputPoint4": CIVector(x: 1, y: 0.935),
            ])
        }
        image = image
            .applyingFilter("CITemperatureAndTint", parameters: ["inputNeutral": CIVector(x: 6500, y: 0), "inputTargetNeutral": CIVector(x: g.temp, y: g.tint)])
            .applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: g.sat, kCIInputContrastKey: g.con, kCIInputBrightnessKey: g.bri])

        if g.expired { image = applyExpiredLightLeaks(image, extent: extent, seed: seed) }
        if g.grain > 0, let noise = CIFilter(name: "CIRandomGenerator")?.outputImage {
            var rng = DeterministicRNG(uuid: seed)
            let dx = CGFloat(Int(rng.nextUInt64() & 0xFF) + panelIndex * 37)
            let dy = CGFloat(Int(rng.nextUInt64() & 0xFF) + panelIndex * 53)
            let grain = noise.transformed(by: CGAffineTransform(translationX: dx, y: dy)).cropped(to: extent)
                .applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 0.0, kCIInputContrastKey: 1.15])
                .applyingFilter("CIColorMatrix", parameters: [
                    "inputRVector": CIVector(x: 1, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: 1, z: 0, w: 0),
                    "inputBVector": CIVector(x: 0, y: 0, z: 1, w: 0), "inputAVector": CIVector(x: 0, y: 0, z: 0, w: g.grain),
                ])
            image = grain.applyingFilter("CISourceOverCompositing", parameters: [kCIInputBackgroundImageKey: image]).cropped(to: extent)
        }
        return image.applyingFilter("CIVignette", parameters: [kCIInputIntensityKey: g.vigI, kCIInputRadiusKey: g.vigR]).cropped(to: extent)
    }

    private static func applyExpiredLightLeaks(_ image: CIImage, extent: CGRect, seed: UUID) -> CIImage {
        var rng = DeterministicRNG(uuid: seed)
        let amberLeft = (rng.nextUInt64() & 1) == 0, maxDim = max(extent.width, extent.height)
        let leaks: [(CIVector, CGFloat, CGFloat, CGFloat, CGFloat, CGFloat, CGFloat)] = [
            (CIVector(x: amberLeft ? extent.minX : extent.maxX, y: extent.minY + extent.height * rng.nextRange(0.25...0.80)), maxDim * 0.04, maxDim * 0.62, 0.96, 0.48, 0.14, 0.36),
            (CIVector(x: amberLeft ? extent.maxX : extent.minX, y: extent.minY + extent.height * rng.nextRange(0.20...0.80)), maxDim * 0.02, maxDim * 0.46, 0.85, 0.20, 0.46, 0.26),
        ]
        var result = image
        for (center, r0, r1, r, g, b, a) in leaks {
            if let grad = CIFilter(name: "CIRadialGradient", parameters: [
                "inputCenter": center, "inputRadius0": r0, "inputRadius1": r1,
                "inputColor0": CIColor(red: r, green: g, blue: b, alpha: a), "inputColor1": CIColor(red: r, green: g, blue: b, alpha: 0),
            ])?.outputImage?.cropped(to: extent) {
                result = grad.applyingFilter("CIScreenBlendMode", parameters: [kCIInputBackgroundImageKey: result])
            }
        }
        return result.cropped(to: extent)
    }

    private static func unexposedEmulsion(extent: CGRect) -> CIImage {
        let base = CIImage(color: CIColor(red: 0.085, green: 0.145, blue: 0.155, alpha: 1)).cropped(to: extent)
        let maxDim = max(extent.width, extent.height)
        guard let spot = CIFilter(name: "CIRadialGradient", parameters: [
            "inputCenter": CIVector(x: extent.midX, y: extent.midY), "inputRadius0": maxDim * 0.08, "inputRadius1": maxDim * 0.80,
            "inputColor0": CIColor(red: 0.135, green: 0.215, blue: 0.225, alpha: 0.45),
            "inputColor1": CIColor(red: 0.055, green: 0.095, blue: 0.105, alpha: 0.35),
        ])?.outputImage?.cropped(to: extent) else { return base }
        return spot.applyingFilter("CISourceOverCompositing", parameters: [kCIInputBackgroundImageKey: base]).cropped(to: extent)
    }

    private static func applyChemicalDevelopmentCurve(_ graded: CIImage, progress: Double, extent: CGRect) -> CIImage {
        let t = AppStoreGraphics.clamp(progress, min: 0.0, max: 1.0)
        let eased = smoothstep(0.0, 1.0, t)
        // Luminance emerges first; saturation blooms smoothly as developer clears.
        var emerging = graded.applyingFilter("CIColorControls", parameters: [
            kCIInputSaturationKey: pow(eased, 1.35),
            kCIInputContrastKey: 0.50 + 0.50 * smoothstep(0.04, 0.94, t),
            kCIInputBrightnessKey: -0.24 * pow(1.0 - t, 1.35),
        ])
        let blur = pow(1.0 - t, 1.85) * 3.4
        if blur > 0.15 {
            emerging = emerging.clampedToExtent().applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: blur]).cropped(to: extent)
        }
        var blended = unexposedEmulsion(extent: extent).applyingFilter("CIDissolveTransition", parameters: [
            kCIInputTargetImageKey: emerging, kCIInputTimeKey: eased,
        ]).cropped(to: extent)
        let veilAlpha = CGFloat(sin(t * .pi) * 0.11)
        if veilAlpha > 0.005 {
            let veil = CIImage(color: CIColor(red: 0.16, green: 0.27, blue: 0.28, alpha: veilAlpha)).cropped(to: extent)
            blended = veil.applyingFilter("CISourceOverCompositing", parameters: [kCIInputBackgroundImageKey: blended]).cropped(to: extent)
        }
        return blended
    }

    // MARK: - Helpers

    private static func drawLinearGradient(in ctx: CGContext, colors: [CGColor], locations: [CGFloat], start: CGPoint, end: CGPoint) {
        guard let grad = CGGradient(colorsSpace: AppStoreGraphics.sRGBColorSpace, colors: colors as CFArray, locations: locations) else { return }
        ctx.drawLinearGradient(grad, start: start, end: end, options: [])
    }

    private static func extractCGImage(from image: NSImage) -> CGImage? {
        if let cg = AppStoreGraphics.cgImage(from: image) { return cg }
        guard let ctx = AppStoreGraphics.makeBitmapContext(size: image.size, scale: 1.0) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        image.draw(in: CGRect(origin: .zero, size: image.size))
        NSGraphicsContext.restoreGraphicsState()
        return ctx.makeImage()
    }

    private static func smoothstep(_ e0: Double, _ e1: Double, _ x: Double) -> Double {
        let u = AppStoreGraphics.clamp((x - e0) / max(0.0001, e1 - e0), min: 0.0, max: 1.0)
        return u * u * (3.0 - 2.0 * u)
    }
}

// MARK: - Shake-to-Develop Detector

/// Detects rapid back-and-forth pointer reversals while dragging a developing film print,
/// accumulating sub-threshold 120Hz trackpad/mouse steps cleanly across samples.
final class FilmShakeDetector {
    private static let minSampleDistance: CGFloat = 4.0
    private static let minReversalTravel: CGFloat = 12.0
    private static let minReverseConfirmTravel: CGFloat = 6.0
    private static let minShakeSpeed: CGFloat = 220.0
    private static let maxStepInterval: TimeInterval = 0.45
    private static let reversalCooldown: TimeInterval = 0.045

    private struct AxisTracker {
        var sign = 0
        var travel: CGFloat = 0
        var pendingReverseTravel: CGFloat = 0
        var pendingReversePeakSpeed: CGFloat = 0

        mutating func reset() {
            sign = 0
            travel = 0
            pendingReverseTravel = 0
            pendingReversePeakSpeed = 0
        }

        mutating func record(delta: CGFloat, speed: CGFloat) -> (reversed: Bool, speed: CGFloat) {
            let absDelta = abs(delta)
            guard absDelta >= 2.5 else { return (false, 0) }
            let nextSign = delta > 0 ? 1 : -1

            if sign == 0 {
                sign = nextSign
                travel = absDelta
                return (false, 0)
            }

            if nextSign == sign {
                travel += absDelta
                pendingReverseTravel = 0
                pendingReversePeakSpeed = 0
                return (false, 0)
            }

            // Moving opposite to the prior established stroke: accumulate across high-rate samples.
            pendingReverseTravel += absDelta
            pendingReversePeakSpeed = max(pendingReversePeakSpeed, speed)
            guard pendingReverseTravel >= FilmShakeDetector.minReverseConfirmTravel else {
                return (false, 0)
            }

            let effectiveSpeed = max(speed, pendingReversePeakSpeed)
            let reversed = travel >= FilmShakeDetector.minReversalTravel
                && effectiveSpeed >= FilmShakeDetector.minShakeSpeed
            sign = nextSign
            travel = pendingReverseTravel
            pendingReverseTravel = 0
            pendingReversePeakSpeed = 0
            return (reversed, effectiveSpeed)
        }
    }

    private var lastPoint: CGPoint?
    private var lastTimestamp: TimeInterval?
    private var xAxis = AxisTracker(), yAxis = AxisTracker()
    private var lastReversalTime: TimeInterval = -.infinity

    init() {}

    func reset() {
        lastPoint = nil; lastTimestamp = nil
        xAxis.reset(); yAxis.reset()
        lastReversalTime = -.infinity
    }

    func recordDragPoint(_ point: CGPoint, timestamp: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Double {
        guard point.x.isFinite, point.y.isFinite, timestamp.isFinite else { return 0 }
        guard let prev = lastPoint, let prevTime = lastTimestamp else {
            lastPoint = point
            lastTimestamp = timestamp
            return 0
        }
        let dt = timestamp - prevTime
        guard dt > 0.001 else { return 0 }
        if dt > Self.maxStepInterval {
            xAxis.reset()
            yAxis.reset()
            lastPoint = point
            lastTimestamp = timestamp
            return 0
        }

        let dx = point.x - prev.x, dy = point.y - prev.y
        let distance = hypot(dx, dy)
        // Hold `lastPoint`/`lastTimestamp` until movement accumulates >= 4pt so 120Hz trackpads work reliably.
        guard distance >= Self.minSampleDistance else { return 0 }

        lastPoint = point
        lastTimestamp = timestamp

        let speed = distance / CGFloat(dt)
        let resX = xAxis.record(delta: dx, speed: speed)
        let resY = yAxis.record(delta: dy, speed: speed)
        guard (resX.reversed || resY.reversed), (timestamp - lastReversalTime) >= Self.reversalCooldown else { return 0 }

        lastReversalTime = timestamp
        let peakSpeed = max(resX.reversed ? resX.speed : 0, resY.reversed ? resY.speed : 0)
        // Scale gently within 0.085...0.115 so 9–12 crisp shakes fully develop a 1-minute print.
        let vigor = AppStoreGraphics.clamp(Double((peakSpeed - Self.minShakeSpeed) / 900.0), min: 0.0, max: 1.0)
        return 0.085 + vigor * 0.03
    }
}

// MARK: - Development Scheduler

/// Drives smooth development updates strictly while visible widgets are actively developing,
/// and uses a single wake timer for `.tomorrow` frames waiting for 7:00 AM.
@MainActor
final class FilmDevelopmentScheduler {
    static let shared = FilmDevelopmentScheduler()

    var onTick: ((Set<UUID>) -> Void)?
    private let calendar: Calendar
    private var trackedItems: [UUID: FilmLabSettings] = [:]
    private var lastDeliveredProgress: [UUID: Double] = [:]
    nonisolated(unsafe) private var tickTimer: Timer?
    private var tickTimerUsesFastReveal: Bool = false
    nonisolated(unsafe) private var wakeTimer: Timer?
    private(set) var nextMorningWakeDate: Date?
    nonisolated(unsafe) private var wakeObservers: [NSObjectProtocol] = []

    var isTicking: Bool { tickTimer != nil }
    var tickTimerTolerance: TimeInterval? { tickTimer?.tolerance }
    var hasScheduledMorningWake: Bool { wakeTimer != nil }
    var trackedCount: Int { trackedItems.count }

    init(calendar: Calendar = .current) {
        self.calendar = calendar
        let center = NSWorkspace.shared.notificationCenter
        wakeObservers = [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification].map { name in
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Self.runOnMain {
                    guard let self, !self.trackedItems.isEmpty else { return }
                    self.evaluateTick(now: Date())
                }
            }
        }
    }

    deinit {
        tickTimer?.invalidate()
        wakeTimer?.invalidate()
        let center = NSWorkspace.shared.notificationCenter
        for token in wakeObservers { center.removeObserver(token) }
    }

    func sync(items: [(id: UUID, settings: FilmLabSettings)], pausedIDs: Set<UUID> = [], now: Date = Date()) {
        var nextTracked: [UUID: FilmLabSettings] = [:], nextLast: [UUID: Double] = [:]
        for entry in items where !pausedIDs.contains(entry.id) {
            let p = entry.settings.developmentProgress(at: now, calendar: calendar)
            if p < 1.0 {
                nextTracked[entry.id] = entry.settings
                nextLast[entry.id] = lastDeliveredProgress[entry.id] ?? p
            }
        }
        trackedItems = nextTracked
        lastDeliveredProgress = nextLast
        reconcileTimers(now: now)
    }

    func register(id: UUID, settings: FilmLabSettings, now: Date = Date()) {
        let p = settings.developmentProgress(at: now, calendar: calendar)
        if p >= 1.0 {
            trackedItems.removeValue(forKey: id)
            lastDeliveredProgress.removeValue(forKey: id)
        } else {
            trackedItems[id] = settings
            lastDeliveredProgress[id] = p
        }
        reconcileTimers(now: now)
    }

    func unregister(id: UUID) {
        trackedItems.removeValue(forKey: id)
        lastDeliveredProgress.removeValue(forKey: id)
        reconcileTimers(now: Date())
    }

    func stopAll() {
        trackedItems.removeAll()
        lastDeliveredProgress.removeAll()
        invalidateTimers()
    }

    func evaluateTick(now: Date = Date()) {
        guard !trackedItems.isEmpty else { invalidateTimers(); return }
        var updatedIDs = Set<UUID>()
        var completedIDs: [UUID] = []

        for (id, settings) in trackedItems {
            let p = settings.developmentProgress(at: now, calendar: calendar)
            let prev = lastDeliveredProgress[id] ?? -1.0
            if (p > 0.0 && p < 1.0) || (p >= 1.0 && prev < 1.0) || (p > 0.0 && prev <= 0.0) {
                updatedIDs.insert(id)
                lastDeliveredProgress[id] = p
            }
            if p >= 1.0 { completedIDs.append(id) }
        }
        for id in completedIDs {
            trackedItems.removeValue(forKey: id)
            lastDeliveredProgress.removeValue(forKey: id)
        }
        if !updatedIDs.isEmpty { onTick?(updatedIDs) }
        reconcileTimers(now: now)
    }

    // MARK: - Timer Management

    private func reconcileTimers(now: Date) {
        guard !trackedItems.isEmpty else { invalidateTimers(); return }
        var needsTick = false
        var needsFastReveal = false
        var earliestWake: Date?

        for settings in trackedItems.values where settings.developmentProgress(at: now, calendar: calendar) < 1.0 {
            switch settings.developSpeed {
            case .instant: continue
            case .oneMinute: needsTick = true
            case .tomorrow:
                let ready = FilmLabSettings.nextMorningDate(after: settings.exposureStartedAt, calendar: calendar)
                if now >= ready {
                    needsTick = true
                    needsFastReveal = true
                } else if earliestWake.map({ ready < $0 }) ?? true {
                    earliestWake = ready
                }
            }
        }

        if needsTick {
            if tickTimer == nil || tickTimerUsesFastReveal != needsFastReveal {
                tickTimer?.invalidate()
                tickTimerUsesFastReveal = needsFastReveal
                // 8s morning reveal runs smoothly at ~6fps; 60s prints step cleanly at 2fps with generous 0.25s tolerance.
                let interval: TimeInterval = needsFastReveal ? 0.16 : 0.5
                let tolerance: TimeInterval = needsFastReveal ? 0.04 : 0.25
                tickTimer = makeTimer(interval: interval, tolerance: tolerance, repeats: true) { $0.evaluateTick(now: Date()) }
            }
        } else {
            tickTimer?.invalidate()
            tickTimer = nil
            tickTimerUsesFastReveal = false
        }

        if let wakeDate = earliestWake {
            if nextMorningWakeDate != wakeDate || wakeTimer == nil {
                wakeTimer?.invalidate()
                nextMorningWakeDate = wakeDate
                wakeTimer = makeTimer(interval: max(0.5, wakeDate.timeIntervalSince(now)), tolerance: 1.0, repeats: false) {
                    $0.nextMorningWakeDate = nil
                    $0.wakeTimer = nil
                    $0.evaluateTick(now: Date())
                }
            }
        } else {
            wakeTimer?.invalidate(); wakeTimer = nil; nextMorningWakeDate = nil
        }
    }

    private func makeTimer(interval: TimeInterval, tolerance: TimeInterval, repeats: Bool, action: @escaping @MainActor (FilmDevelopmentScheduler) -> Void) -> Timer {
        let timer = Timer(timeInterval: interval, repeats: repeats) { [weak self] _ in
            Self.runOnMain {
                if let self { action(self) }
            }
        }
        timer.tolerance = tolerance
        RunLoop.main.add(timer, forMode: .common)
        return timer
    }

    private nonisolated static func runOnMain(_ work: @escaping @MainActor () -> Void) {
        if Thread.isMainThread {
            MainActor.assumeIsolated(work)
        } else {
            Task { @MainActor in work() }
        }
    }

    private func invalidateTimers() {
        tickTimer?.invalidate(); tickTimer = nil
        tickTimerUsesFastReveal = false
        wakeTimer?.invalidate(); wakeTimer = nil
        nextMorningWakeDate = nil
    }
}
