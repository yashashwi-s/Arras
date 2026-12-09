import AppKit
import CoreGraphics
import CoreText

// MARK: - Frame Material Renderer

/// Pure Core Graphics procedural renderer for all six Pro `FrameMaterialStyle` materials.
///
/// Renders into a bounded `NSCache` keyed by material, rounded dimensions, seed, and backing
/// scale so resizes stay responsive while keeping idle memory low.
enum FrameMaterialRenderer {

    // MARK: - Bounded Image Cache

    private final class CachedMaterialImage: @unchecked Sendable {
        let image: CGImage
        init(image: CGImage) { self.image = image }
    }

    private static let cache: NSCache<NSString, CachedMaterialImage> = {
        let cache = NSCache<NSString, CachedMaterialImage>()
        cache.countLimit = 48
        cache.totalCostLimit = 64 * 1024 * 1024
        return cache
    }()

    static func clearCache() {
        cache.removeAllObjects()
    }

    // MARK: - Frame Padding

    /// Exact outward padding reserved around the photo for each frame material so
    /// `PhotoCanvas` and `DraggablePhotoView` never crop the photograph.
    static func framePadding(for material: FrameMaterialStyle, photoSize: CGSize) -> NSEdgeInsets {
        let shortSide = max(0, min(photoSize.width, photoSize.height))
        guard shortSide > 0 else {
            return NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0)
        }

        switch material {
        case .none:
            return NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0)

        case .walnut:
            let p = clamp(shortSide * 0.085, min: 14, max: 32)
            return NSEdgeInsets(top: p, left: p, bottom: p, right: p)

        case .brass:
            let p = clamp(shortSide * 0.055, min: 10, max: 22)
            return NSEdgeInsets(top: p, left: p, bottom: p, right: p)

        case .galleryWhite:
            let p = clamp(shortSide * 0.095, min: 16, max: 34)
            return NSEdgeInsets(top: p, left: p, bottom: p, right: p)

        case .filmNegativeStrip:
            // Classic 35mm strip: generous sprocket + frame-number rails top & bottom, slim side bars.
            let vertical = clamp(shortSide * 0.13, min: 20, max: 38)
            let horizontal = clamp(shortSide * 0.045, min: 8, max: 16)
            return NSEdgeInsets(top: vertical, left: horizontal, bottom: vertical, right: horizontal)

        case .postageStamp:
            let p = clamp(shortSide * 0.082, min: 14, max: 28)
            return NSEdgeInsets(top: p, left: p, bottom: p, right: p)

        case .tornPaper:
            let p = clamp(shortSide * 0.092, min: 16, max: 30)
            return NSEdgeInsets(top: p, left: p, bottom: p, right: p)
        }
    }

    // MARK: - Outer Silhouette Mask Paths

    /// Returns custom outer silhouette paths for `.postageStamp` (perforated scallops) and
    /// `.tornPaper` (deterministic hand-torn deckled edge) so shadows and clipping match the
    /// true physical silhouette. Returns `nil` for rectangular moulding materials.
    static func outerMaskPath(for material: FrameMaterialStyle, outerRect: CGRect, seed: UUID) -> CGPath? {
        guard outerRect.width > 4, outerRect.height > 4 else { return nil }
        switch material {
        case .postageStamp:
            return makePostageStampPath(in: outerRect)
        case .tornPaper:
            return makeTornPaperPath(in: outerRect, seed: seed)
        case .none, .walnut, .brass, .galleryWhite, .filmNegativeStrip:
            return nil
        }
    }

    // MARK: - Procedural Material Rendering

    /// Renders a tactile procedural frame surround image with a transparent opening at `photoRect`.
    /// Results are cached by material, rounded geometry, seed, and backing scale.
    static func renderMaterialImage(
        material: FrameMaterialStyle,
        outerSize: CGSize,
        photoRect: CGRect,
        seed: UUID,
        scale: CGFloat
    ) -> CGImage? {
        guard material != .none,
              outerSize.width.isFinite, outerSize.height.isFinite,
              outerSize.width > 2, outerSize.height > 2 else {
            return nil
        }

        let safeScale = clamp(scale.isFinite ? scale : 2.0, min: 1.0, max: 3.0)
        let pixelsWide = max(1, Int((outerSize.width * safeScale).rounded()))
        let pixelsHigh = max(1, Int((outerSize.height * safeScale).rounded()))

        let cacheKey = makeCacheKey(
            material: material,
            outerSize: outerSize,
            photoRect: photoRect,
            seed: seed,
            scale: safeScale
        )
        if let cached = cache.object(forKey: cacheKey) {
            return cached.image
        }

        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                  data: nil,
                  width: pixelsWide,
                  height: pixelsHigh,
                  bitsPerComponent: 8,
                  bytesPerRow: 0,
                  space: colorSpace,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else {
            return nil
        }

        ctx.scaleBy(x: safeScale, y: safeScale)
        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)

        let outerRect = CGRect(origin: .zero, size: outerSize)
        let clampedPhoto = photoRect.intersection(outerRect)
        var rng = SeededGenerator(uuid: seed)

        switch material {
        case .none:
            return nil
        case .walnut:
            drawWalnutFrame(in: ctx, outerRect: outerRect, photoRect: clampedPhoto, rng: &rng)
        case .brass:
            drawBrassFrame(in: ctx, outerRect: outerRect, photoRect: clampedPhoto, rng: &rng)
        case .galleryWhite:
            drawGalleryWhiteFrame(in: ctx, outerRect: outerRect, photoRect: clampedPhoto, rng: &rng)
        case .filmNegativeStrip:
            drawFilmNegativeFrame(in: ctx, outerRect: outerRect, photoRect: clampedPhoto, seed: seed, rng: &rng)
        case .postageStamp:
            drawPostageStampFrame(in: ctx, outerRect: outerRect, photoRect: clampedPhoto, seed: seed, rng: &rng)
        case .tornPaper:
            drawTornPaperFrame(in: ctx, outerRect: outerRect, photoRect: clampedPhoto, seed: seed, rng: &rng)
        }

        guard let rendered = ctx.makeImage() else { return nil }
        let cost = pixelsWide * pixelsHigh * 4
        cache.setObject(CachedMaterialImage(image: rendered), forKey: cacheKey, cost: cost)
        return rendered
    }

    private static func makeCacheKey(
        material: FrameMaterialStyle,
        outerSize: CGSize,
        photoRect: CGRect,
        seed: UUID,
        scale: CGFloat
    ) -> NSString {
        let w = Int(outerSize.width.rounded())
        let h = Int(outerSize.height.rounded())
        let px = Int(photoRect.origin.x.rounded())
        let py = Int(photoRect.origin.y.rounded())
        let pw = Int(photoRect.size.width.rounded())
        let ph = Int(photoRect.size.height.rounded())
        let sc = Int((scale * 10).rounded())
        return "\(material.rawValue)|\(w)x\(h)|\(px),\(py),\(pw)x\(ph)|\(seed.uuidString)|\(sc)" as NSString
    }

    // MARK: - 1. Walnut (Mitered Dark Hardwood)

    private static func drawWalnutFrame(
        in ctx: CGContext,
        outerRect: CGRect,
        photoRect: CGRect,
        rng: inout SeededGenerator
    ) {
        let rails = miterRails(outer: outerRect, inner: photoRect)
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

        for (railIndex, rail) in rails.enumerated() {
            ctx.saveGState()
            ctx.addPath(rail.path)
            ctx.clip()

            // Base moulding contour gradient across the rail width.
            let isLitRail = rail.edge == .top || rail.edge == .left
            let baseColors: [CGColor] = isLitRail
                ? [
                    rgba(0.24, 0.14, 0.08, 1.0),
                    rgba(0.41, 0.25, 0.14, 1.0),
                    rgba(0.32, 0.19, 0.10, 1.0),
                    rgba(0.18, 0.10, 0.05, 1.0)
                ]
                : [
                    rgba(0.18, 0.10, 0.05, 1.0),
                    rgba(0.34, 0.20, 0.11, 1.0),
                    rgba(0.27, 0.15, 0.08, 1.0),
                    rgba(0.14, 0.07, 0.04, 1.0)
                ]
            if let grad = CGGradient(colorsSpace: colorSpace, colors: baseColors as CFArray, locations: [0, 0.28, 0.78, 1]) {
                ctx.drawLinearGradient(grad, start: rail.profileStart, end: rail.profileEnd, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
            }

            // Layered dark espresso and warm honey wood-grain fibers along the rail axis.
            drawWoodGrain(
                in: ctx,
                bounds: rail.bounds,
                horizontal: rail.edge == .top || rail.edge == .bottom,
                phaseOffset: CGFloat(railIndex) * 1.73,
                rng: &rng
            )

            ctx.restoreGState()
        }

        // Crisp 45-degree miter seams at all four corners.
        drawMiterSeams(in: ctx, outer: outerRect, inner: photoRect, darkAlpha: 0.48, highlightAlpha: 0.10)

        // Subtle outer bevel rim.
        drawBevelBorder(
            in: ctx,
            rect: outerRect.insetBy(dx: 0.5, dy: 0.5),
            topLeftColor: rgba(0.62, 0.42, 0.26, 0.45),
            bottomRightColor: rgba(0.08, 0.04, 0.02, 0.65),
            lineWidth: 1.0
        )

        // Clear the photo opening and paint a refined dark rabbet edge around it.
        punchPhotoOpening(in: ctx, photoRect: photoRect, cornerRadius: 0.5)
        drawInnerRabbetShadow(in: ctx, photoRect: photoRect, lipColor: rgba(0.14, 0.08, 0.04, 0.85), shadowDepth: 3.5)
    }

    private static func drawWoodGrain(
        in ctx: CGContext,
        bounds: CGRect,
        horizontal: Bool,
        phaseOffset: CGFloat,
        rng: inout SeededGenerator
    ) {
        let spanAcross = horizontal ? bounds.height : bounds.width
        let spanAlong = horizontal ? bounds.width : bounds.height
        guard spanAcross > 1, spanAlong > 1 else { return }

        let fiberCount = max(14, Int(spanAcross * 1.15))
        let steps = max(16, Int(spanAlong / 9))

        for i in 0..<fiberCount {
            let tAcross = (CGFloat(i) + rng.nextCGFloat(in: -0.35...0.35)) / CGFloat(fiberCount)
            let isHighlight = rng.nextUnit() > 0.78
            let alpha = isHighlight
                ? rng.nextCGFloat(in: 0.07...0.16)
                : rng.nextCGFloat(in: 0.14...0.34)
            let color = isHighlight
                ? rgba(0.65, 0.44, 0.25, alpha)
                : rgba(0.11, 0.05, 0.02, alpha)
            let freq1 = rng.nextCGFloat(in: 0.012...0.032)
            let freq2 = rng.nextCGFloat(in: 0.04...0.085)
            let amp1 = rng.nextCGFloat(in: 0.8...2.8)
            let amp2 = rng.nextCGFloat(in: 0.25...0.9)
            let phase = phaseOffset + rng.nextCGFloat(in: 0...(2 * .pi))

            ctx.beginPath()
            for s in 0...steps {
                let frac = CGFloat(s) / CGFloat(steps)
                let along = frac * spanAlong
                let wave = sin(along * freq1 + phase) * amp1 + sin(along * freq2 + phase * 1.7) * amp2
                let across = tAcross * spanAcross + wave
                let pt = horizontal
                    ? CGPoint(x: bounds.minX + along, y: bounds.minY + across)
                    : CGPoint(x: bounds.minX + across, y: bounds.minY + along)
                if s == 0 {
                    ctx.move(to: pt)
                } else {
                    ctx.addLine(to: pt)
                }
            }
            ctx.setStrokeColor(color)
            ctx.setLineWidth(rng.nextCGFloat(in: 0.45...1.35))
            ctx.strokePath()
        }

        // Fine dark open-grain walnut pores.
        let poreCount = max(18, Int((spanAlong * spanAcross) / 140))
        ctx.setFillColor(rgba(0.09, 0.04, 0.02, 0.28))
        for _ in 0..<poreCount {
            let along = rng.nextCGFloat(in: 0...spanAlong)
            let across = rng.nextCGFloat(in: 0...spanAcross)
            let len = rng.nextCGFloat(in: 3.0...11.0)
            let rect = horizontal
                ? CGRect(x: bounds.minX + along, y: bounds.minY + across, width: len, height: 0.65)
                : CGRect(x: bounds.minX + across, y: bounds.minY + along, width: 0.65, height: len)
            ctx.fill(rect)
        }
    }

    // MARK: - 2. Brass (Brushed Metallic Moulding)

    private static func drawBrassFrame(
        in ctx: CGContext,
        outerRect: CGRect,
        photoRect: CGRect,
        rng: inout SeededGenerator
    ) {
        let rails = miterRails(outer: outerRect, inner: photoRect)
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

        for rail in rails {
            ctx.saveGState()
            ctx.addPath(rail.path)
            ctx.clip()

            let isLitRail = rail.edge == .top || rail.edge == .left
            let metalColors: [CGColor] = isLitRail
                ? [
                    rgba(0.62, 0.48, 0.20, 1.0),
                    rgba(0.95, 0.85, 0.54, 1.0),
                    rgba(0.82, 0.67, 0.32, 1.0),
                    rgba(0.90, 0.78, 0.44, 1.0),
                    rgba(0.49, 0.36, 0.14, 1.0)
                ]
                : [
                    rgba(0.46, 0.34, 0.13, 1.0),
                    rgba(0.80, 0.65, 0.31, 1.0),
                    rgba(0.68, 0.52, 0.22, 1.0),
                    rgba(0.76, 0.62, 0.29, 1.0),
                    rgba(0.38, 0.27, 0.10, 1.0)
                ]
            if let grad = CGGradient(
                colorsSpace: colorSpace,
                colors: metalColors as CFArray,
                locations: [0.0, 0.24, 0.54, 0.84, 1.0]
            ) {
                ctx.drawLinearGradient(
                    grad,
                    start: rail.profileStart,
                    end: rail.profileEnd,
                    options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
                )
            }

            // Subtle longitudinal sheen sweep so brass catches gallery light across its length.
            let sheenStart = rail.edge == .top || rail.edge == .bottom
                ? CGPoint(x: rail.bounds.minX, y: rail.bounds.midY)
                : CGPoint(x: rail.bounds.midX, y: rail.bounds.maxY)
            let sheenEnd = rail.edge == .top || rail.edge == .bottom
                ? CGPoint(x: rail.bounds.maxX, y: rail.bounds.midY)
                : CGPoint(x: rail.bounds.midX, y: rail.bounds.minY)
            if let sheen = CGGradient(
                colorsSpace: colorSpace,
                colors: [
                    rgba(1.0, 0.96, 0.80, 0.18),
                    rgba(1.0, 0.96, 0.80, 0.0),
                    rgba(0.24, 0.16, 0.04, 0.14)
                ] as CFArray,
                locations: [0.0, 0.48, 1.0]
            ) {
                ctx.drawLinearGradient(sheen, start: sheenStart, end: sheenEnd, options: [])
            }

            // Fine horizontal/longitudinal metallic brush texture.
            let horizontal = rail.edge == .top || rail.edge == .bottom
            let acrossSpan = horizontal ? rail.bounds.height : rail.bounds.width
            let alongSpan = horizontal ? rail.bounds.width : rail.bounds.height
            let lineCount = max(24, Int(acrossSpan * 2.4))
            for _ in 0..<lineCount {
                let pos = rng.nextCGFloat(in: 0...acrossSpan)
                let startFrac = rng.nextCGFloat(in: 0...0.25)
                let endFrac = rng.nextCGFloat(in: 0.75...1.0)
                let bright = rng.nextUnit() > 0.45
                ctx.setStrokeColor(
                    bright
                        ? rgba(1.0, 0.96, 0.80, rng.nextCGFloat(in: 0.06...0.16))
                        : rgba(0.28, 0.19, 0.05, rng.nextCGFloat(in: 0.06...0.15))
                )
                ctx.setLineWidth(0.5)
                if horizontal {
                    ctx.move(to: CGPoint(x: rail.bounds.minX + alongSpan * startFrac, y: rail.bounds.minY + pos))
                    ctx.addLine(to: CGPoint(x: rail.bounds.minX + alongSpan * endFrac, y: rail.bounds.minY + pos))
                } else {
                    ctx.move(to: CGPoint(x: rail.bounds.minX + pos, y: rail.bounds.minY + alongSpan * startFrac))
                    ctx.addLine(to: CGPoint(x: rail.bounds.minX + pos, y: rail.bounds.minY + alongSpan * endFrac))
                }
                ctx.strokePath()
            }

            ctx.restoreGState()
        }

        drawMiterSeams(in: ctx, outer: outerRect, inner: photoRect, darkAlpha: 0.36, highlightAlpha: 0.24)

        // Crisp outer chamfer highlight.
        drawBevelBorder(
            in: ctx,
            rect: outerRect.insetBy(dx: 0.5, dy: 0.5),
            topLeftColor: rgba(1.0, 0.96, 0.78, 0.78),
            bottomRightColor: rgba(0.32, 0.22, 0.07, 0.70),
            lineWidth: 1.0
        )

        punchPhotoOpening(in: ctx, photoRect: photoRect, cornerRadius: 0)
        // Crisp inner metallic lip + recessed rabbet groove.
        drawBevelBorder(
            in: ctx,
            rect: photoRect.insetBy(dx: -0.75, dy: -0.75),
            topLeftColor: rgba(0.30, 0.20, 0.06, 0.72),
            bottomRightColor: rgba(0.98, 0.90, 0.62, 0.72),
            lineWidth: 1.2
        )
        drawInnerRabbetShadow(in: ctx, photoRect: photoRect, lipColor: rgba(0.24, 0.16, 0.05, 0.65), shadowDepth: 2.5)
    }

    // MARK: - 3. Gallery White (Deep Architectural Matte Box Frame)

    private static func drawGalleryWhiteFrame(
        in ctx: CGContext,
        outerRect: CGRect,
        photoRect: CGRect,
        rng: inout SeededGenerator
    ) {
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

        // Soft top-left to bottom-right museum illumination across the matte white surround.
        if let grad = CGGradient(
            colorsSpace: colorSpace,
            colors: [
                rgba(0.985, 0.980, 0.968, 1.0),
                rgba(0.955, 0.949, 0.935, 1.0),
                rgba(0.915, 0.908, 0.892, 1.0)
            ] as CFArray,
            locations: [0.0, 0.52, 1.0]
        ) {
            ctx.drawLinearGradient(
                grad,
                start: CGPoint(x: outerRect.minX, y: outerRect.maxY),
                end: CGPoint(x: outerRect.maxX, y: outerRect.minY),
                options: []
            )
        }

        // Subtle mitered plane separation so the architectural moulding reads as four deep rails.
        let rails = miterRails(outer: outerRect, inner: photoRect)
        for rail in rails {
            ctx.saveGState()
            ctx.addPath(rail.path)
            ctx.clip()
            let tint: CGColor
            switch rail.edge {
            case .top:    tint = rgba(1.0, 1.0, 1.0, 0.20)
            case .left:   tint = rgba(1.0, 0.995, 0.985, 0.12)
            case .right:  tint = rgba(0.70, 0.68, 0.64, 0.10)
            case .bottom: tint = rgba(0.62, 0.60, 0.56, 0.15)
            }
            ctx.setFillColor(tint)
            ctx.fill(rail.bounds)
            ctx.restoreGState()
        }

        // Subtle matte gesso micro-grain.
        drawPaperSpeckles(in: ctx, rect: outerRect, density: 0.0022, warmTone: false, rng: &rng)

        drawMiterSeams(in: ctx, outer: outerRect, inner: photoRect, darkAlpha: 0.07, highlightAlpha: 0.35)

        // Crisp architectural outer edge.
        drawBevelBorder(
            in: ctx,
            rect: outerRect.insetBy(dx: 0.5, dy: 0.5),
            topLeftColor: rgba(1.0, 1.0, 1.0, 0.92),
            bottomRightColor: rgba(0.75, 0.73, 0.69, 0.85),
            lineWidth: 1.0
        )

        // Deep inner box bevel wall framing the recessed artwork.
        let bevelDepth: CGFloat = min(4.5, max(2.5, (photoRect.minX - outerRect.minX) * 0.18))
        let bevelOuter = photoRect.insetBy(dx: -bevelDepth, dy: -bevelDepth)
        let innerRails = miterRails(outer: bevelOuter, inner: photoRect)
        for rail in innerRails {
            ctx.saveGState()
            ctx.addPath(rail.path)
            ctx.clip()
            let wallColor: CGColor
            switch rail.edge {
            case .top:    wallColor = rgba(0.70, 0.68, 0.65, 0.95)
            case .left:   wallColor = rgba(0.78, 0.76, 0.73, 0.95)
            case .right:  wallColor = rgba(0.95, 0.94, 0.92, 0.95)
            case .bottom: wallColor = rgba(0.99, 0.985, 0.975, 0.98)
            }
            ctx.setFillColor(wallColor)
            ctx.fill(rail.bounds)
            ctx.restoreGState()
        }

        punchPhotoOpening(in: ctx, photoRect: photoRect, cornerRadius: 0)
        drawInnerRabbetShadow(in: ctx, photoRect: photoRect, lipColor: rgba(0.55, 0.53, 0.50, 0.45), shadowDepth: 4.0)
    }

    // MARK: - 4. Film-Negative Strip (35mm Celluloid + Sprockets + Amber Indices)

    private static func drawFilmNegativeFrame(
        in ctx: CGContext,
        outerRect: CGRect,
        photoRect: CGRect,
        seed: UUID,
        rng: inout SeededGenerator
    ) {
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

        // Translucent dark celluloid base (#1A1816 with warm amber-charcoal sheen).
        let basePath = CGPath(roundedRect: outerRect, cornerWidth: 3.0, cornerHeight: 3.0, transform: nil)
        ctx.saveGState()
        ctx.addPath(basePath)
        ctx.clip()

        if let grad = CGGradient(
            colorsSpace: colorSpace,
            colors: [
                rgba(0.115, 0.105, 0.096, 0.96),
                rgba(0.095, 0.088, 0.082, 0.95),
                rgba(0.125, 0.112, 0.100, 0.96)
            ] as CFArray,
            locations: [0.0, 0.5, 1.0]
        ) {
            ctx.drawLinearGradient(
                grad,
                start: CGPoint(x: outerRect.minX, y: outerRect.maxY),
                end: CGPoint(x: outerRect.maxX, y: outerRect.minY),
                options: []
            )
        }

        // Subtle acetate specular sheen stripe along the top edge.
        ctx.setFillColor(rgba(1.0, 0.95, 0.88, 0.05))
        ctx.fill(CGRect(x: outerRect.minX, y: outerRect.maxY - 2.0, width: outerRect.width, height: 2.0))

        // Tiny dust/emulsion speckles for tactile realism.
        let grainCount = max(25, Int((outerRect.width * outerRect.height) / 900))
        for _ in 0..<grainCount {
            let x = rng.nextCGFloat(in: outerRect.minX...outerRect.maxX)
            let y = rng.nextCGFloat(in: outerRect.minY...outerRect.maxY)
            ctx.setFillColor(rgba(0.95, 0.82, 0.64, rng.nextCGFloat(in: 0.02...0.06)))
            ctx.fill(CGRect(x: x, y: y, width: 1.0, height: 1.0))
        }

        // Authentic rounded sprocket perforations along top & bottom rails (punched transparent).
        let topRailHeight = max(0, outerRect.maxY - photoRect.maxY)
        let bottomRailHeight = max(0, photoRect.minY - outerRect.minY)
        let railHeight = min(topRailHeight, bottomRailHeight)

        if railHeight >= 14 {
            let holeHeight = clamp(railHeight * 0.44, min: 7.0, max: 14.0)
            let holeWidth = holeHeight * 0.72
            let pitch = max(holeWidth * 2.15, clamp(outerRect.width / 11.0, min: 17.0, max: 28.0))
            let holeCount = max(3, Int(((outerRect.width - 14) / pitch).rounded(.down)))
            let totalSpan = CGFloat(holeCount - 1) * pitch + holeWidth
            let startX = outerRect.midX - totalSpan * 0.5
            let topHoleY = outerRect.maxY - railHeight * 0.34 - holeHeight * 0.5
            let bottomHoleY = outerRect.minY + railHeight * 0.34 - holeHeight * 0.5
            let cornerR = clamp(holeWidth * 0.24, min: 1.4, max: 2.8)

            for i in 0..<holeCount {
                let x = startX + CGFloat(i) * pitch
                let rects = [
                    CGRect(x: x, y: topHoleY, width: holeWidth, height: holeHeight),
                    CGRect(x: x, y: bottomHoleY, width: holeWidth, height: holeHeight)
                ]
                for rect in rects {
                    let sprocketPath = CGPath(roundedRect: rect, cornerWidth: cornerR, cornerHeight: cornerR, transform: nil)
                    // Punch clean transparent perforation through the celluloid strip.
                    ctx.saveGState()
                    ctx.setBlendMode(.clear)
                    ctx.addPath(sprocketPath)
                    ctx.fillPath()
                    ctx.restoreGState()

                    // Subtle rim sheen around each punched perforation.
                    ctx.setStrokeColor(rgba(1.0, 0.92, 0.80, 0.14))
                    ctx.setLineWidth(0.6)
                    ctx.addPath(sprocketPath)
                    ctx.strokePath()
                }
            }

            // Kodak-inspired warm amber frame index markings along the rebate margins.
            let seedBytes = withUnsafeBytes(of: seed.uuid) { Array($0) }
            let baseFrameNumber = 12 + Int(seedBytes[0] % 24) // 12...35
            let leftIndexText = "\(baseFrameNumber)A"
            let rightIndexText = "\(baseFrameNumber + 1)A"
            let fontSize = clamp(railHeight * 0.25, min: 6.0, max: 8.5)
            let amberColor = NSColor(red: 0.89, green: 0.58, blue: 0.21, alpha: 0.84)

            let topLabelY = photoRect.maxY + max(1.5, (topHoleY - photoRect.maxY - fontSize) * 0.45)
            let bottomLabelY = bottomHoleY + holeHeight + max(1.0, (photoRect.minY - (bottomHoleY + holeHeight) - fontSize) * 0.35)

            drawCoreTextLabel(
                "▸ \(leftIndexText)",
                at: CGPoint(x: photoRect.minX + 6, y: topLabelY),
                fontSize: fontSize,
                color: amberColor,
                in: ctx
            )
            drawCoreTextLabel(
                "ARRAS 400",
                at: CGPoint(x: outerRect.midX - 22, y: topLabelY),
                fontSize: fontSize,
                color: amberColor.withAlphaComponent(0.70),
                in: ctx
            )
            drawCoreTextLabel(
                "\(rightIndexText) ▸",
                at: CGPoint(x: max(photoRect.minX + 40, photoRect.maxX - 28), y: topLabelY),
                fontSize: fontSize,
                color: amberColor,
                in: ctx
            )
            drawCoreTextLabel(
                "\(leftIndexText)",
                at: CGPoint(x: photoRect.minX + 8, y: bottomLabelY),
                fontSize: fontSize,
                color: amberColor.withAlphaComponent(0.78),
                in: ctx
            )
            drawCoreTextLabel(
                "\(rightIndexText)",
                at: CGPoint(x: max(photoRect.minX + 36, photoRect.maxX - 22), y: bottomLabelY),
                fontSize: fontSize,
                color: amberColor.withAlphaComponent(0.78),
                in: ctx
            )
        }

        // Subtle outer celluloid rim stroke.
        ctx.setStrokeColor(rgba(1.0, 0.94, 0.86, 0.12))
        ctx.setLineWidth(0.8)
        ctx.addPath(CGPath(roundedRect: outerRect.insetBy(dx: 0.4, dy: 0.4), cornerWidth: 2.6, cornerHeight: 2.6, transform: nil))
        ctx.strokePath()

        ctx.restoreGState()

        // Film gate opening with delicate rounded aperture corners.
        punchPhotoOpening(in: ctx, photoRect: photoRect, cornerRadius: 2.0)
        ctx.setStrokeColor(rgba(0.0, 0.0, 0.0, 0.55))
        ctx.setLineWidth(1.0)
        ctx.addPath(CGPath(roundedRect: photoRect.insetBy(dx: -0.5, dy: -0.5), cornerWidth: 2.2, cornerHeight: 2.2, transform: nil))
        ctx.strokePath()
    }

    private static func drawCoreTextLabel(
        _ string: String,
        at origin: CGPoint,
        fontSize: CGFloat,
        color: NSColor,
        in ctx: CGContext
    ) {
        let font = NSFont.monospacedSystemFont(ofSize: fontSize, weight: .semibold)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color,
            .kern: 0.6
        ]
        let attrString = NSAttributedString(string: string, attributes: attrs)
        let line = CTLineCreateWithAttributedString(attrString)
        ctx.saveGState()
        ctx.textMatrix = .identity
        ctx.textPosition = origin
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }

    // MARK: - 5. Postage Stamp (Scalloped Perforated Gummed Paper)

    private static func drawPostageStampFrame(
        in ctx: CGContext,
        outerRect: CGRect,
        photoRect: CGRect,
        seed: UUID,
        rng: inout SeededGenerator
    ) {
        guard let stampPath = makePostageStampPath(in: outerRect) else { return }
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

        ctx.saveGState()
        ctx.addPath(stampPath)
        ctx.clip()

        // Warm cream vintage gummed-paper base.
        if let grad = CGGradient(
            colorsSpace: colorSpace,
            colors: [
                rgba(0.972, 0.952, 0.902, 1.0),
                rgba(0.948, 0.922, 0.862, 1.0),
                rgba(0.925, 0.896, 0.832, 1.0)
            ] as CFArray,
            locations: [0.0, 0.55, 1.0]
        ) {
            ctx.drawLinearGradient(
                grad,
                start: CGPoint(x: outerRect.minX, y: outerRect.maxY),
                end: CGPoint(x: outerRect.maxX, y: outerRect.minY),
                options: []
            )
        }

        // Tactile paper fibers & subtle speckles.
        drawPaperSpeckles(in: ctx, rect: outerRect, density: 0.0045, warmTone: true, rng: &rng)

        // Crisp subtle rim around each die-cut perforation tooth.
        ctx.setStrokeColor(rgba(0.68, 0.62, 0.52, 0.45))
        ctx.setLineWidth(1.1)
        ctx.addPath(stampPath)
        ctx.strokePath()

        // Classic engraved philatelic inner hairline border between perforations and photo.
        let marginX = max(2, (photoRect.minX - outerRect.minX) * 0.36)
        let marginY = max(2, (photoRect.minY - outerRect.minY) * 0.36)
        let hairlineRect = photoRect.insetBy(dx: -marginX, dy: -marginY)
        if hairlineRect.width > 4, hairlineRect.height > 4 {
            ctx.setStrokeColor(rgba(0.66, 0.60, 0.50, 0.62))
            ctx.setLineWidth(0.75)
            ctx.stroke(hairlineRect)

            let innerRule = photoRect.insetBy(dx: -max(1.5, marginX * 0.45), dy: -max(1.5, marginY * 0.45))
            ctx.setStrokeColor(rgba(0.72, 0.66, 0.56, 0.38))
            ctx.setLineWidth(0.5)
            ctx.stroke(innerRule)
        }

        ctx.restoreGState()

        punchPhotoOpening(in: ctx, photoRect: photoRect, cornerRadius: 0)
        drawInnerRabbetShadow(in: ctx, photoRect: photoRect, lipColor: rgba(0.60, 0.55, 0.46, 0.45), shadowDepth: 1.8)
    }

    /// Generates an exact scalloped perforated postage-stamp `CGPath` with semicircular inward
    /// notches evenly distributed along all four sides.
    private static func makePostageStampPath(in outerRect: CGRect) -> CGPath? {
        guard outerRect.width > 8, outerRect.height > 8 else { return nil }
        let shortSide = min(outerRect.width, outerRect.height)
        let targetPitch = clamp(shortSide * 0.048, min: 8.5, max: 14.5)

        let hCount = max(4, Int((outerRect.width / targetPitch).rounded()))
        let vCount = max(4, Int((outerRect.height / targetPitch).rounded()))
        let hPitch = outerRect.width / CGFloat(hCount)
        let vPitch = outerRect.height / CGFloat(vCount)
        let radius = min(hPitch, vPitch) * 0.33

        let path = CGMutablePath()
        // Trace counter-clockwise in standard bottom-left Core Graphics coordinates so every
        // `clockwise: true` semicircle curves strictly inward, punching notches into the edge.
        path.move(to: CGPoint(x: outerRect.minX, y: outerRect.minY))

        // Bottom edge (left -> right): inward curve goes upward (+y).
        for i in 0..<hCount {
            let cx = outerRect.minX + (CGFloat(i) + 0.5) * hPitch
            path.addLine(to: CGPoint(x: cx - radius, y: outerRect.minY))
            path.addArc(
                center: CGPoint(x: cx, y: outerRect.minY),
                radius: radius,
                startAngle: .pi,
                endAngle: 0,
                clockwise: true
            )
        }
        path.addLine(to: CGPoint(x: outerRect.maxX, y: outerRect.minY))

        // Right edge (bottom -> top): inward curve goes leftward (-x).
        for i in 0..<vCount {
            let cy = outerRect.minY + (CGFloat(i) + 0.5) * vPitch
            path.addLine(to: CGPoint(x: outerRect.maxX, y: cy - radius))
            path.addArc(
                center: CGPoint(x: outerRect.maxX, y: cy),
                radius: radius,
                startAngle: -.pi * 0.5,
                endAngle: .pi * 0.5,
                clockwise: true
            )
        }
        path.addLine(to: CGPoint(x: outerRect.maxX, y: outerRect.maxY))

        // Top edge (right -> left): inward curve goes downward (-y).
        for i in stride(from: hCount - 1, through: 0, by: -1) {
            let cx = outerRect.minX + (CGFloat(i) + 0.5) * hPitch
            path.addLine(to: CGPoint(x: cx + radius, y: outerRect.maxY))
            path.addArc(
                center: CGPoint(x: cx, y: outerRect.maxY),
                radius: radius,
                startAngle: 0,
                endAngle: -.pi,
                clockwise: true
            )
        }
        path.addLine(to: CGPoint(x: outerRect.minX, y: outerRect.maxY))

        // Left edge (top -> bottom): inward curve goes rightward (+x).
        for i in stride(from: vCount - 1, through: 0, by: -1) {
            let cy = outerRect.minY + (CGFloat(i) + 0.5) * vPitch
            path.addLine(to: CGPoint(x: outerRect.minX, y: cy + radius))
            path.addArc(
                center: CGPoint(x: outerRect.minX, y: cy),
                radius: radius,
                startAngle: .pi * 0.5,
                endAngle: -.pi * 0.5,
                clockwise: true
            )
        }

        path.closeSubpath()
        return path
    }

    // MARK: - 6. Torn Paper (Deterministic Deckled Cotton Paper)

    private static func drawTornPaperFrame(
        in ctx: CGContext,
        outerRect: CGRect,
        photoRect: CGRect,
        seed: UUID,
        rng: inout SeededGenerator
    ) {
        guard let deckledPath = makeTornPaperPath(in: outerRect, seed: seed) else { return }
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

        ctx.saveGState()
        ctx.addPath(deckledPath)
        ctx.clip()

        // Warm handmade cotton rag paper base.
        if let grad = CGGradient(
            colorsSpace: colorSpace,
            colors: [
                rgba(0.968, 0.946, 0.902, 1.0),
                rgba(0.942, 0.916, 0.865, 1.0),
                rgba(0.916, 0.885, 0.828, 1.0)
            ] as CFArray,
            locations: [0.0, 0.55, 1.0]
        ) {
            ctx.drawLinearGradient(
                grad,
                start: CGPoint(x: outerRect.minX, y: outerRect.maxY),
                end: CGPoint(x: outerRect.maxX, y: outerRect.minY),
                options: []
            )
        }

        // Delicate cross-laid cotton paper fibers & mineral flecks.
        drawPaperSpeckles(in: ctx, rect: outerRect, density: 0.0055, warmTone: true, rng: &rng)
        drawCottonFibers(in: ctx, rect: outerRect, rng: &rng)

        // Feathered fibrous deckle-edge highlight mimicking thinned hand-torn rag borders.
        ctx.setStrokeColor(rgba(0.76, 0.70, 0.60, 0.34))
        ctx.setLineWidth(3.2)
        ctx.addPath(deckledPath)
        ctx.strokePath()

        ctx.setStrokeColor(rgba(1.0, 0.99, 0.96, 0.78))
        ctx.setLineWidth(1.5)
        ctx.addPath(deckledPath)
        ctx.strokePath()

        ctx.restoreGState()

        punchPhotoOpening(in: ctx, photoRect: photoRect, cornerRadius: 0)
        drawInnerRabbetShadow(in: ctx, photoRect: photoRect, lipColor: rgba(0.62, 0.56, 0.47, 0.36), shadowDepth: 2.0)
    }

    /// Generates an organic, deterministic deckled hand-torn paper `CGPath` strictly contained
    /// inside `outerRect` so the torn border never encroaches on the photograph.
    private static func makeTornPaperPath(in outerRect: CGRect, seed: UUID) -> CGPath? {
        guard outerRect.width > 8, outerRect.height > 8 else { return nil }
        let shortSide = min(outerRect.width, outerRect.height)
        let maxDeckle = clamp(shortSide * 0.032, min: 2.2, max: 7.5)
        let step: CGFloat = clamp(shortSide * 0.018, min: 3.0, max: 5.5)

        var rng = SeededGenerator(uuid: seed, salt: 0x544F_524E)
        let path = CGMutablePath()
        var points: [CGPoint] = []

        func appendEdge(from start: CGPoint, to end: CGPoint, inwardNormal: CGVector) {
            let length = hypot(end.x - start.x, end.y - start.y)
            let segments = max(6, Int((length / step).rounded()))
            let phaseA = rng.nextCGFloat(in: 0...(2 * .pi))
            let phaseB = rng.nextCGFloat(in: 0...(2 * .pi))
            let freqA = rng.nextCGFloat(in: 1.5...3.2)
            let freqB = rng.nextCGFloat(in: 5.5...10.5)

            var runningJitter: CGFloat = 0
            for i in 0..<segments {
                let t = CGFloat(i) / CGFloat(segments)
                // Taper slightly near corners so adjacent torn edges join organically.
                let cornerFactor = min(1.0, min(t, 1.0 - t) * 7.0)
                let wave = (sin(t * .pi * 2 * freqA + phaseA) * 0.5 + 0.5) * 0.45
                    + (sin(t * .pi * 2 * freqB + phaseB) * 0.5 + 0.5) * 0.25
                runningJitter = runningJitter * 0.45 + rng.nextCGFloat(in: 0...1) * 0.55
                let inset = clamp((wave + runningJitter * 0.42) * maxDeckle * (0.25 + 0.75 * cornerFactor), min: 0.2, max: maxDeckle)

                let baseX = start.x + (end.x - start.x) * t
                let baseY = start.y + (end.y - start.y) * t
                points.append(CGPoint(
                    x: baseX + inwardNormal.dx * inset,
                    y: baseY + inwardNormal.dy * inset
                ))
            }
        }

        // Bottom, right, top, left edges in counter-clockwise order.
        appendEdge(
            from: CGPoint(x: outerRect.minX, y: outerRect.minY),
            to: CGPoint(x: outerRect.maxX, y: outerRect.minY),
            inwardNormal: CGVector(dx: 0, dy: 1)
        )
        appendEdge(
            from: CGPoint(x: outerRect.maxX, y: outerRect.minY),
            to: CGPoint(x: outerRect.maxX, y: outerRect.maxY),
            inwardNormal: CGVector(dx: -1, dy: 0)
        )
        appendEdge(
            from: CGPoint(x: outerRect.maxX, y: outerRect.maxY),
            to: CGPoint(x: outerRect.minX, y: outerRect.maxY),
            inwardNormal: CGVector(dx: 0, dy: -1)
        )
        appendEdge(
            from: CGPoint(x: outerRect.minX, y: outerRect.maxY),
            to: CGPoint(x: outerRect.minX, y: outerRect.minY),
            inwardNormal: CGVector(dx: 1, dy: 0)
        )

        guard let first = points.first else { return nil }
        path.move(to: first)
        for pt in points.dropFirst() {
            path.addLine(to: pt)
        }
        path.closeSubpath()
        return path
    }

    // MARK: - Shared Geometry & Texture Helpers

    private enum RailEdge { case top, bottom, left, right }

    private struct MiterRail {
        let edge: RailEdge
        let path: CGPath
        let bounds: CGRect
        let profileStart: CGPoint
        let profileEnd: CGPoint
    }

    private static func miterRails(outer: CGRect, inner: CGRect) -> [MiterRail] {
        let oBL = CGPoint(x: outer.minX, y: outer.minY)
        let oBR = CGPoint(x: outer.maxX, y: outer.minY)
        let oTR = CGPoint(x: outer.maxX, y: outer.maxY)
        let oTL = CGPoint(x: outer.minX, y: outer.maxY)

        let iBL = CGPoint(x: inner.minX, y: inner.minY)
        let iBR = CGPoint(x: inner.maxX, y: inner.minY)
        let iTR = CGPoint(x: inner.maxX, y: inner.maxY)
        let iTL = CGPoint(x: inner.minX, y: inner.maxY)

        func quad(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint, _ d: CGPoint) -> CGPath {
            let p = CGMutablePath()
            p.move(to: a)
            p.addLine(to: b)
            p.addLine(to: c)
            p.addLine(to: d)
            p.closeSubpath()
            return p
        }

        return [
            MiterRail(
                edge: .top,
                path: quad(oTL, oTR, iTR, iTL),
                bounds: CGRect(x: outer.minX, y: inner.maxY, width: outer.width, height: max(0, outer.maxY - inner.maxY)),
                profileStart: CGPoint(x: outer.midX, y: outer.maxY),
                profileEnd: CGPoint(x: outer.midX, y: inner.maxY)
            ),
            MiterRail(
                edge: .bottom,
                path: quad(oBL, oBR, iBR, iBL),
                bounds: CGRect(x: outer.minX, y: outer.minY, width: outer.width, height: max(0, inner.minY - outer.minY)),
                profileStart: CGPoint(x: outer.midX, y: outer.minY),
                profileEnd: CGPoint(x: outer.midX, y: inner.minY)
            ),
            MiterRail(
                edge: .left,
                path: quad(oBL, oTL, iTL, iBL),
                bounds: CGRect(x: outer.minX, y: outer.minY, width: max(0, inner.minX - outer.minX), height: outer.height),
                profileStart: CGPoint(x: outer.minX, y: outer.midY),
                profileEnd: CGPoint(x: inner.minX, y: outer.midY)
            ),
            MiterRail(
                edge: .right,
                path: quad(oBR, oTR, iTR, iBR),
                bounds: CGRect(x: inner.maxX, y: outer.minY, width: max(0, outer.maxX - inner.maxX), height: outer.height),
                profileStart: CGPoint(x: outer.maxX, y: outer.midY),
                profileEnd: CGPoint(x: inner.maxX, y: outer.midY)
            )
        ]
    }

    private static func drawMiterSeams(
        in ctx: CGContext,
        outer: CGRect,
        inner: CGRect,
        darkAlpha: CGFloat,
        highlightAlpha: CGFloat
    ) {
        let pairs: [(CGPoint, CGPoint)] = [
            (CGPoint(x: outer.minX, y: outer.minY), CGPoint(x: inner.minX, y: inner.minY)),
            (CGPoint(x: outer.maxX, y: outer.minY), CGPoint(x: inner.maxX, y: inner.minY)),
            (CGPoint(x: outer.maxX, y: outer.maxY), CGPoint(x: inner.maxX, y: inner.maxY)),
            (CGPoint(x: outer.minX, y: outer.maxY), CGPoint(x: inner.minX, y: inner.maxY))
        ]
        ctx.saveGState()
        ctx.setLineWidth(0.75)
        ctx.setStrokeColor(rgba(0, 0, 0, darkAlpha))
        for (a, b) in pairs {
            ctx.move(to: a)
            ctx.addLine(to: b)
        }
        ctx.strokePath()

        ctx.setLineWidth(0.5)
        ctx.setStrokeColor(rgba(1, 0.97, 0.92, highlightAlpha))
        for (a, b) in pairs {
            ctx.move(to: CGPoint(x: a.x + 0.6, y: a.y + 0.6))
            ctx.addLine(to: CGPoint(x: b.x + 0.6, y: b.y + 0.6))
        }
        ctx.strokePath()
        ctx.restoreGState()
    }

    private static func drawBevelBorder(
        in ctx: CGContext,
        rect: CGRect,
        topLeftColor: CGColor,
        bottomRightColor: CGColor,
        lineWidth: CGFloat
    ) {
        ctx.saveGState()
        ctx.setLineWidth(lineWidth)
        ctx.setLineCap(.square)

        // Top and left edges (lit).
        ctx.setStrokeColor(topLeftColor)
        ctx.move(to: CGPoint(x: rect.minX, y: rect.minY))
        ctx.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        ctx.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        ctx.strokePath()

        // Bottom and right edges (shaded).
        ctx.setStrokeColor(bottomRightColor)
        ctx.move(to: CGPoint(x: rect.maxX, y: rect.maxY))
        ctx.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        ctx.addLine(to: CGPoint(x: rect.minX, y: rect.minY))
        ctx.strokePath()

        ctx.restoreGState()
    }

    private static func punchPhotoOpening(in ctx: CGContext, photoRect: CGRect, cornerRadius: CGFloat) {
        guard photoRect.width > 0, photoRect.height > 0 else { return }
        ctx.saveGState()
        ctx.setBlendMode(.clear)
        if cornerRadius > 0 {
            let path = CGPath(roundedRect: photoRect, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)
            ctx.addPath(path)
            ctx.fillPath()
        } else {
            ctx.fill(photoRect)
        }
        ctx.restoreGState()
    }

    private static func drawInnerRabbetShadow(
        in ctx: CGContext,
        photoRect: CGRect,
        lipColor: CGColor,
        shadowDepth: CGFloat
    ) {
        guard photoRect.width > 2, photoRect.height > 2 else { return }
        ctx.saveGState()
        ctx.clip(to: photoRect)

        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
        let shadowColors = [rgba(0, 0, 0, 0.24), rgba(0, 0, 0, 0.0)] as CFArray
        if let grad = CGGradient(colorsSpace: colorSpace, colors: shadowColors, locations: [0, 1]) {
            // Top inner shadow cast by upper moulding lip.
            ctx.drawLinearGradient(
                grad,
                start: CGPoint(x: photoRect.midX, y: photoRect.maxY),
                end: CGPoint(x: photoRect.midX, y: photoRect.maxY - shadowDepth),
                options: []
            )
            // Left inner shadow.
            ctx.drawLinearGradient(
                grad,
                start: CGPoint(x: photoRect.minX, y: photoRect.midY),
                end: CGPoint(x: photoRect.minX + shadowDepth * 0.85, y: photoRect.midY),
                options: []
            )
        }
        ctx.restoreGState()

        ctx.saveGState()
        ctx.setStrokeColor(lipColor)
        ctx.setLineWidth(0.75)
        ctx.stroke(photoRect.insetBy(dx: -0.35, dy: -0.35))
        ctx.restoreGState()
    }

    private static func drawPaperSpeckles(
        in ctx: CGContext,
        rect: CGRect,
        density: CGFloat,
        warmTone: Bool,
        rng: inout SeededGenerator
    ) {
        let count = min(1400, max(40, Int(rect.width * rect.height * density)))
        for _ in 0..<count {
            let x = rng.nextCGFloat(in: rect.minX...rect.maxX)
            let y = rng.nextCGFloat(in: rect.minY...rect.maxY)
            let size = rng.nextCGFloat(in: 0.6...1.6)
            let dark = rng.nextUnit() > 0.38
            if warmTone {
                ctx.setFillColor(
                    dark
                        ? rgba(0.62, 0.54, 0.42, rng.nextCGFloat(in: 0.04...0.11))
                        : rgba(1.0, 0.99, 0.96, rng.nextCGFloat(in: 0.08...0.18))
                )
            } else {
                ctx.setFillColor(
                    dark
                        ? rgba(0.45, 0.43, 0.40, rng.nextCGFloat(in: 0.02...0.055))
                        : rgba(1.0, 1.0, 1.0, rng.nextCGFloat(in: 0.05...0.12))
                )
            }
            ctx.fill(CGRect(x: x, y: y, width: size, height: size))
        }
    }

    private static func drawCottonFibers(in ctx: CGContext, rect: CGRect, rng: inout SeededGenerator) {
        let count = min(220, max(32, Int((rect.width * rect.height) / 550)))
        ctx.saveGState()
        ctx.setLineWidth(0.55)
        for _ in 0..<count {
            let x = rng.nextCGFloat(in: rect.minX...rect.maxX)
            let y = rng.nextCGFloat(in: rect.minY...rect.maxY)
            let angle = rng.nextCGFloat(in: 0...(2 * .pi))
            let len = rng.nextCGFloat(in: 3.0...9.0)
            let bright = rng.nextUnit() > 0.5
            ctx.setStrokeColor(
                bright
                    ? rgba(1.0, 0.99, 0.95, rng.nextCGFloat(in: 0.14...0.28))
                    : rgba(0.68, 0.61, 0.50, rng.nextCGFloat(in: 0.06...0.14))
            )
            ctx.move(to: CGPoint(x: x, y: y))
            ctx.addLine(to: CGPoint(x: x + cos(angle) * len, y: y + sin(angle) * len))
            ctx.strokePath()
        }
        ctx.restoreGState()
    }

    private static func rgba(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat) -> CGColor {
        CGColor(srgbRed: r, green: g, blue: b, alpha: a)
    }

    private static func clamp(_ value: CGFloat, min minValue: CGFloat, max maxValue: CGFloat) -> CGFloat {
        Swift.min(maxValue, Swift.max(minValue, value))
    }

    // MARK: - Deterministic Seeded PRNG (SplitMix64)

    private struct SeededGenerator {
        private var state: UInt64

        init(uuid: UUID, salt: UInt64 = 0) {
            let (low, high) = withUnsafeBytes(of: uuid.uuid) { raw -> (UInt64, UInt64) in
                var lo: UInt64 = 0
                var hi: UInt64 = 0
                for i in 0..<8 {
                    lo |= UInt64(raw[i]) << (UInt64(i) * 8)
                    hi |= UInt64(raw[i + 8]) << (UInt64(i) * 8)
                }
                return (lo, hi)
            }
            state = low ^ (high &* 0x9E37_79B9_7F4A_7C15) ^ salt
            if state == 0 { state = 0xD1B5_4A32_D192_ED03 }
        }

        mutating func nextUInt64() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }

        mutating func nextUnit() -> Double {
            Double(nextUInt64() >> 11) / Double(1 << 53)
        }

        mutating func nextCGFloat(in range: ClosedRange<CGFloat>) -> CGFloat {
            range.lowerBound + CGFloat(nextUnit()) * (range.upperBound - range.lowerBound)
        }
    }
}
