import AppKit
import CoreImage
import CoreText
import Foundation

// MARK: - Film Lab Engine

/// Analog film rendering, stock framing, and real-time chemical development for Arras Pro Film Lab.
enum FilmLabEngine {
    private static let ciContext = CIContext(options: [.cacheIntermediates: false])

    // MARK: - Stock border geometry

    /// Physical print border insets around the exposed photo aperture for each film stock.
    static func stockBorderInsets(for stock: FilmStockKind, photoSize: CGSize) -> NSEdgeInsets {
        let width = max(40, photoSize.width.isFinite ? photoSize.width : 200)
        let height = max(40, photoSize.height.isFinite ? photoSize.height : 200)
        let shortSide = min(width, height)

        switch stock {
        case .classicInstant:
            let side = clamp(shortSide * 0.085, min: 8, max: 32)
            let bottom = clamp(shortSide * 0.28, min: 24, max: 96)
            return NSEdgeInsets(top: side, left: side, bottom: bottom, right: side)

        case .squareInstant:
            let side = clamp(shortSide * 0.09, min: 9, max: 34)
            let bottom = clamp(shortSide * 0.30, min: 26, max: 100)
            return NSEdgeInsets(top: side, left: side, bottom: bottom, right: side)

        case .wideInstant:
            let top = clamp(shortSide * 0.08, min: 8, max: 28)
            let horizontal = clamp(shortSide * 0.095, min: 10, max: 36)
            let bottom = clamp(shortSide * 0.22, min: 20, max: 76)
            return NSEdgeInsets(top: top, left: horizontal, bottom: bottom, right: horizontal)

        case .halfFramePair:
            let vertical = clamp(shortSide * 0.12, min: 10, max: 34)
            let horizontal = clamp(shortSide * 0.075, min: 8, max: 26)
            return NSEdgeInsets(top: vertical, left: horizontal, bottom: vertical, right: horizontal)

        case .photoBoothStrip:
            let side = clamp(shortSide * 0.08, min: 6, max: 20)
            let bottom = clamp(shortSide * 0.15, min: 12, max: 36)
            return NSEdgeInsets(top: side, left: side, bottom: bottom, right: side)

        case .expiredFilm:
            let side = clamp(shortSide * 0.08, min: 8, max: 28)
            let bottom = clamp(shortSide * 0.22, min: 18, max: 72)
            return NSEdgeInsets(top: side, left: side, bottom: bottom, right: side)
        }
    }

    // MARK: - Frame rendering

    /// Renders the complete analog film print — paper border, multi-frame layout, per-stock
    /// color grade, chemical development emulsion curve, quiet next-morning chin label,
    /// and optional handwritten chin caption.
    static func renderFilmFrame(
        image: NSImage,
        extraImages: [NSImage] = [],
        settings: FilmLabSettings,
        progress: Double,
        outerSize: CGSize,
        seed: UUID
    ) -> NSImage? {
        guard outerSize.width >= 2, outerSize.height >= 2,
              outerSize.width.isFinite, outerSize.height.isFinite else {
            return nil
        }

        let clampedProgress = clamp(progress.isFinite ? progress : 1.0, min: 0.0, max: 1.0)
        let maxSide = max(outerSize.width, outerSize.height)
        let scale: CGFloat = maxSide > 1200 ? 1.0 : 2.0
        let pixelWidth = max(2, Int((outerSize.width * scale).rounded()))
        let pixelHeight = max(2, Int((outerSize.height * scale).rounded()))

        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                  data: nil,
                  width: pixelWidth,
                  height: pixelHeight,
                  bitsPerComponent: 8,
                  bytesPerRow: 0,
                  space: colorSpace,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else {
            return nil
        }

        ctx.scaleBy(x: scale, y: scale)
        ctx.interpolationQuality = .high
        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)

        let outerRect = CGRect(origin: .zero, size: outerSize)
        let insets = stockBorderInsets(for: settings.stock, photoSize: outerSize)
        let innerRect = CGRect(
            x: insets.left,
            y: insets.bottom,
            width: max(2, outerSize.width - insets.left - insets.right),
            height: max(2, outerSize.height - insets.top - insets.bottom)
        )

        drawStockPaperBase(
            in: ctx,
            outerRect: outerRect,
            innerRect: innerRect,
            stock: settings.stock,
            seed: seed
        )

        let imagePool = [image] + extraImages
        let panels = panelDescriptors(
            for: settings.stock,
            innerRect: innerRect,
            imagePool: imagePool
        )

        for (index, panel) in panels.enumerated() {
            drawPhotoAperture(
                in: ctx,
                rect: panel.rect,
                sourceImage: panel.image,
                horizontalSubcrop: panel.horizontalSubcrop,
                stock: settings.stock,
                progress: clampedProgress,
                scale: scale,
                seed: seed,
                panelIndex: index
            )
        }

        if settings.stock == .halfFramePair {
            drawHalfFrameFilmAccents(in: ctx, outerRect: outerRect, innerRect: innerRect, seed: seed)
        }

        let isShowingTomorrowBlank = settings.developSpeed == .tomorrow && clampedProgress < 0.05
        if settings.developSpeed == .tomorrow && clampedProgress <= 0.0001 {
            drawTomorrowChinLabel(
                in: ctx,
                outerRect: outerRect,
                chinHeight: insets.bottom,
                stock: settings.stock
            )
        } else if !isShowingTomorrowBlank,
                  insets.bottom >= 18,
                  let caption = FilmLabSettings.sanitizeCaption(settings.caption) {
            drawChinCaption(
                caption,
                in: ctx,
                outerRect: outerRect,
                chinHeight: insets.bottom,
                stock: settings.stock,
                progress: clampedProgress
            )
        }

        drawOuterPaperHairline(in: ctx, outerRect: outerRect, stock: settings.stock)

        guard let outputCG = ctx.makeImage() else { return nil }
        return NSImage(cgImage: outputCG, size: outerSize)
    }

    // MARK: - Panel layout

    private struct PanelDescriptor {
        let rect: CGRect
        let image: NSImage
        let horizontalSubcrop: ClosedRange<CGFloat>?
    }

    private static func panelDescriptors(
        for stock: FilmStockKind,
        innerRect: CGRect,
        imagePool: [NSImage]
    ) -> [PanelDescriptor] {
        guard let primary = imagePool.first else { return [] }

        switch stock {
        case .classicInstant, .squareInstant, .wideInstant, .expiredFilm:
            return [PanelDescriptor(rect: innerRect, image: primary, horizontalSubcrop: nil)]

        case .halfFramePair:
            let divider = clamp(innerRect.width * 0.036, min: 4, max: 14)
            let panelWidth = max(2, (innerRect.width - divider) * 0.5)
            let leftRect = CGRect(
                x: innerRect.minX,
                y: innerRect.minY,
                width: panelWidth,
                height: innerRect.height
            )
            let rightRect = CGRect(
                x: innerRect.minX + panelWidth + divider,
                y: innerRect.minY,
                width: panelWidth,
                height: innerRect.height
            )
            if imagePool.count >= 2 {
                return [
                    PanelDescriptor(rect: leftRect, image: imagePool[0], horizontalSubcrop: nil),
                    PanelDescriptor(rect: rightRect, image: imagePool[1], horizontalSubcrop: nil),
                ]
            }
            // When only one photo is present, split wide scenes cleanly across the diptych;
            // pair portrait/square frames side-by-side without awkward distortion.
            let size = primary.size
            let splitAcross = size.height > 0 && (size.width / size.height) >= 1.15
            return [
                PanelDescriptor(rect: leftRect, image: primary, horizontalSubcrop: splitAcross ? 0.0...0.52 : nil),
                PanelDescriptor(rect: rightRect, image: primary, horizontalSubcrop: splitAcross ? 0.48...1.0 : nil),
            ]

        case .photoBoothStrip:
            let panelCount = 4
            let gutter = clamp(innerRect.height * 0.018, min: 3, max: 10)
            let panelHeight = max(2, (innerRect.height - gutter * CGFloat(panelCount - 1)) / CGFloat(panelCount))
            var result: [PanelDescriptor] = []
            result.reserveCapacity(panelCount)
            // Top-to-bottom strip order (panel 0 at top in AppKit bottom-left coordinates).
            for index in 0..<panelCount {
                let y = innerRect.maxY - CGFloat(index + 1) * panelHeight - CGFloat(index) * gutter
                let rect = CGRect(x: innerRect.minX, y: y, width: innerRect.width, height: panelHeight)
                let chosen = imagePool[index % imagePool.count]
                result.append(PanelDescriptor(rect: rect, image: chosen, horizontalSubcrop: nil))
            }
            return result
        }
    }

    // MARK: - Paper & stock borders

    private static func drawStockPaperBase(
        in ctx: CGContext,
        outerRect: CGRect,
        innerRect: CGRect,
        stock: FilmStockKind,
        seed: UUID
    ) {
        ctx.saveGState()
        defer { ctx.restoreGState() }

        let cornerRadius: CGFloat
        let topColor: CGColor
        let bottomColor: CGColor

        switch stock {
        case .classicInstant:
            cornerRadius = 3
            topColor = sRGB(0.972, 0.968, 0.948)
            bottomColor = sRGB(0.935, 0.928, 0.902)
        case .squareInstant:
            cornerRadius = 3
            topColor = sRGB(0.968, 0.968, 0.958)
            bottomColor = sRGB(0.928, 0.928, 0.912)
        case .wideInstant:
            cornerRadius = 3
            topColor = sRGB(0.968, 0.952, 0.916)
            bottomColor = sRGB(0.928, 0.905, 0.858)
        case .halfFramePair:
            cornerRadius = 2.5
            topColor = sRGB(0.948, 0.935, 0.905)
            bottomColor = sRGB(0.915, 0.898, 0.862)
        case .photoBoothStrip:
            cornerRadius = 2
            topColor = sRGB(0.976, 0.972, 0.954)
            bottomColor = sRGB(0.942, 0.935, 0.912)
        case .expiredFilm:
            cornerRadius = 3
            topColor = sRGB(0.935, 0.900, 0.825)
            bottomColor = sRGB(0.875, 0.824, 0.720)
        }

        let clipPath = CGPath(
            roundedRect: outerRect,
            cornerWidth: cornerRadius,
            cornerHeight: cornerRadius,
            transform: nil
        )
        ctx.addPath(clipPath)
        ctx.clip()

        if let gradient = CGGradient(
            colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
            colors: [topColor, bottomColor] as CFArray,
            locations: [0.0, 1.0]
        ) {
            ctx.drawLinearGradient(
                gradient,
                start: CGPoint(x: outerRect.midX, y: outerRect.maxY),
                end: CGPoint(x: outerRect.midX, y: outerRect.minY),
                options: []
            )
        }

        switch stock {
        case .halfFramePair:
            // Warm charcoal 35mm celluloid strip inset inside a crisp cream mount rim.
            let rim = clamp(min(outerRect.width, outerRect.height) * 0.018, min: 2.5, max: 6)
            let stripRect = outerRect.insetBy(dx: rim, dy: rim)
            ctx.setFillColor(sRGB(0.115, 0.110, 0.104))
            ctx.fill(stripRect)

        case .photoBoothStrip:
            // Subtle studio margin rule around the four panels.
            let ruleRect = outerRect.insetBy(dx: 2.5, dy: 2.5)
            ctx.setStrokeColor(sRGB(0.15, 0.14, 0.13, alpha: 0.10))
            ctx.setLineWidth(0.75)
            ctx.stroke(ruleRect)

        case .expiredFilm:
            drawExpiredPaperPatina(in: ctx, outerRect: outerRect, seed: seed)

        case .classicInstant, .squareInstant, .wideInstant:
            // Delicate upper paper sheen typical of coated instant film stock.
            if let sheen = CGGradient(
                colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                colors: [sRGB(1, 1, 1, alpha: 0.20), sRGB(1, 1, 1, alpha: 0.0)] as CFArray,
                locations: [0.0, 1.0]
            ) {
                ctx.drawLinearGradient(
                    sheen,
                    start: CGPoint(x: outerRect.minX, y: outerRect.maxY),
                    end: CGPoint(x: outerRect.maxX, y: outerRect.minY),
                    options: []
                )
            }
        }

        // Subtle recessed inner lip behind the aperture on paper-bordered instant stocks.
        if stock != .halfFramePair && stock != .photoBoothStrip {
            ctx.setFillColor(sRGB(0.08, 0.08, 0.08, alpha: 0.14))
            ctx.fill(innerRect.insetBy(dx: -1.0, dy: -1.0))
        }
    }

    private static func drawExpiredPaperPatina(in ctx: CGContext, outerRect: CGRect, seed: UUID) {
        let bytes = seedBytes(seed)
        let cornerX = (bytes[0] & 1) == 0 ? outerRect.minX : outerRect.maxX
        let cornerY = (bytes[1] & 1) == 0 ? outerRect.minY : outerRect.maxY
        let radius = max(outerRect.width, outerRect.height) * 0.72

        if let patina = CGGradient(
            colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
            colors: [
                sRGB(0.68, 0.44, 0.20, alpha: 0.22),
                sRGB(0.68, 0.44, 0.20, alpha: 0.0),
            ] as CFArray,
            locations: [0.0, 1.0]
        ) {
            ctx.drawRadialGradient(
                patina,
                startCenter: CGPoint(x: cornerX, y: cornerY),
                startRadius: 0,
                endCenter: CGPoint(x: cornerX, y: cornerY),
                endRadius: radius,
                options: []
            )
        }

        // Subtle darkened vintage edge framing.
        ctx.setStrokeColor(sRGB(0.42, 0.30, 0.16, alpha: 0.20))
        ctx.setLineWidth(4)
        ctx.stroke(outerRect)
    }

    private static func drawHalfFrameFilmAccents(
        in ctx: CGContext,
        outerRect: CGRect,
        innerRect: CGRect,
        seed: UUID
    ) {
        ctx.saveGState()
        defer { ctx.restoreGState() }

        let topMargin = max(0, outerRect.maxY - innerRect.maxY)
        let bottomMargin = max(0, innerRect.minY - outerRect.minY)
        let sprocketH = clamp(min(topMargin, bottomMargin) * 0.36, min: 3, max: 8)
        let sprocketW = sprocketH * 1.35
        let spacing = sprocketW * 1.9

        // Sprocket holes along top & bottom 35mm film rebates.
        if sprocketH >= 3, outerRect.width > spacing * 2 {
            ctx.setFillColor(sRGB(0.93, 0.91, 0.87, alpha: 0.86))
            let topY = innerRect.maxY + (topMargin - sprocketH) * 0.52
            let bottomY = outerRect.minY + (bottomMargin - sprocketH) * 0.48
            var x = innerRect.minX + 2
            while x + sprocketW <= innerRect.maxX - 2 {
                let topHole = CGRect(x: x, y: topY, width: sprocketW, height: sprocketH)
                let bottomHole = CGRect(x: x, y: bottomY, width: sprocketW, height: sprocketH)
                let r = min(1.5, sprocketH * 0.28)
                ctx.addPath(CGPath(roundedRect: topHole, cornerWidth: r, cornerHeight: r, transform: nil))
                ctx.addPath(CGPath(roundedRect: bottomHole, cornerWidth: r, cornerHeight: r, transform: nil))
                x += spacing
            }
            ctx.fillPath()
        }

        // Subtle amber frame counter markings on the top rebate if space permits.
        if topMargin >= 16, outerRect.width >= 150 {
            let bytes = seedBytes(seed)
            let frameNumber = 12 + Int(bytes[2] % 22)
            let label = "\(frameNumber)A   \(frameNumber + 1)"
            let fontSize = clamp(topMargin * 0.26, min: 6.5, max: 9.0)
            let font = NSFont.monospacedSystemFont(ofSize: fontSize, weight: .medium)
            let attrs: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: NSColor(srgbRed: 0.90, green: 0.66, blue: 0.30, alpha: 0.65),
            ]
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: label, attributes: attrs))
            let bounds = CTLineGetBoundsWithOptions(line, [])
            ctx.textMatrix = .identity
            ctx.textPosition = CGPoint(
                x: innerRect.midX - bounds.width * 0.5,
                y: innerRect.maxY + 2
            )
            CTLineDraw(line, ctx)
        }
    }

    private static func drawOuterPaperHairline(in ctx: CGContext, outerRect: CGRect, stock: FilmStockKind) {
        let radius: CGFloat = stock == .photoBoothStrip ? 2 : 3
        let inset = outerRect.insetBy(dx: 0.5, dy: 0.5)
        let path = CGPath(roundedRect: inset, cornerWidth: radius, cornerHeight: radius, transform: nil)
        ctx.addPath(path)
        ctx.setStrokeColor(sRGB(0.0, 0.0, 0.0, alpha: 0.12))
        ctx.setLineWidth(1.0)
        ctx.strokePath()
    }

    private static func drawTomorrowChinLabel(
        in ctx: CGContext,
        outerRect: CGRect,
        chinHeight: CGFloat,
        stock: FilmStockKind
    ) {
        guard chinHeight >= 14, outerRect.width >= 110 else { return }
        ctx.saveGState()
        defer { ctx.restoreGState() }

        let fontSize = clamp(min(chinHeight * 0.26, outerRect.width * 0.045), min: 7.5, max: 12.0)
        let textColor: NSColor = (stock == .halfFramePair)
            ? NSColor(srgbRed: 0.86, green: 0.84, blue: 0.78, alpha: 0.78)
            : NSColor(srgbRed: 0.34, green: 0.33, blue: 0.31, alpha: 0.78)

        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: fontSize, weight: .regular),
            .foregroundColor: textColor,
        ]
        let attributed = NSAttributedString(string: "Develops tomorrow morning", attributes: attrs)
        let line = CTLineCreateWithAttributedString(attributed)
        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        let width = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, nil))

        let x = outerRect.midX - width * 0.5
        let y = outerRect.minY + (chinHeight - (ascent + descent)) * 0.5 + descent
        ctx.textMatrix = .identity
        ctx.textPosition = CGPoint(x: x, y: y)
        CTLineDraw(line, ctx)
    }

    private static func drawChinCaption(
        _ caption: String,
        in ctx: CGContext,
        outerRect: CGRect,
        chinHeight: CGFloat,
        stock: FilmStockKind,
        progress: Double
    ) {
        guard chinHeight >= 18, outerRect.width >= 60 else { return }
        ctx.saveGState()
        defer { ctx.restoreGState() }

        let horizontalPadding = clamp(outerRect.width * 0.08, min: 8, max: 24)
        let maxWidth = max(20, outerRect.width - horizontalPadding * 2)
        let progressAlpha = CGFloat(min(1.0, max(0.25, progress)))
        let inkAlpha = 0.80 * progressAlpha
        let textColor: NSColor = (stock == .halfFramePair)
            ? NSColor(srgbRed: 0.88, green: 0.85, blue: 0.79, alpha: inkAlpha)
            : NSColor(srgbRed: 0.25, green: 0.24, blue: 0.22, alpha: inkAlpha)

        let baseFontSize = clamp(min(chinHeight * 0.42, outerRect.width * 0.072), min: 9.5, max: 18.0)
        var chosenSize = baseFontSize
        var rawLine = makeChinCaptionLine(caption, fontSize: chosenSize, color: textColor)
        var lineWidth = CGFloat(CTLineGetTypographicBounds(rawLine, nil, nil, nil))

        if lineWidth > maxWidth, lineWidth > 0 {
            let scaled = max(8.5, (chosenSize * (maxWidth / lineWidth)).rounded(.down))
            if scaled < chosenSize {
                chosenSize = scaled
                rawLine = makeChinCaptionLine(caption, fontSize: chosenSize, color: textColor)
                lineWidth = CGFloat(CTLineGetTypographicBounds(rawLine, nil, nil, nil))
            }
        }

        let drawLine: CTLine
        if lineWidth > maxWidth {
            let ellipsis = makeChinCaptionLine("…", fontSize: chosenSize, color: textColor)
            drawLine = CTLineCreateTruncatedLine(rawLine, Double(maxWidth), .end, ellipsis) ?? rawLine
        } else {
            drawLine = rawLine
        }

        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        let finalWidth = CGFloat(CTLineGetTypographicBounds(drawLine, &ascent, &descent, nil))

        let chinClipRect = CGRect(
            x: outerRect.minX + horizontalPadding * 0.5,
            y: outerRect.minY + 1,
            width: max(1, outerRect.width - horizontalPadding),
            height: max(1, chinHeight - 2)
        )
        ctx.clip(to: chinClipRect)

        let x = outerRect.midX - finalWidth * 0.5
        let y = outerRect.minY + (chinHeight - (ascent + descent)) * 0.5 + descent
        ctx.textMatrix = .identity
        ctx.textPosition = CGPoint(x: x, y: y)
        CTLineDraw(drawLine, ctx)
    }

    private static func makeChinCaptionLine(_ text: String, fontSize: CGFloat, color: NSColor) -> CTLine {
        let font = chinHandwritingFont(size: fontSize)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color,
        ]
        return CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attrs))
    }

    private static func chinHandwritingFont(size: CGFloat) -> NSFont {
        if let bradley = NSFont(name: "Bradley Hand", size: size) {
            return bradley
        }
        if let noteworthy = NSFont(name: "Noteworthy", size: size) {
            return noteworthy
        }
        if let georgiaItalic = NSFont(name: "Georgia-Italic", size: size) {
            return georgiaItalic
        }
        return NSFont.systemFont(ofSize: size, weight: .regular)
    }

    // MARK: - Core Image photo grading & chemical development

    private static func drawPhotoAperture(
        in ctx: CGContext,
        rect: CGRect,
        sourceImage: NSImage,
        horizontalSubcrop: ClosedRange<CGFloat>?,
        stock: FilmStockKind,
        progress: Double,
        scale: CGFloat,
        seed: UUID,
        panelIndex: Int
    ) {
        ctx.saveGState()
        defer { ctx.restoreGState() }

        ctx.clip(to: rect)

        let targetPixels = CGSize(
            width: max(2, (rect.width * scale).rounded()),
            height: max(2, (rect.height * scale).rounded())
        )

        if let processed = renderDevelopedApertureCGImage(
            sourceImage: sourceImage,
            horizontalSubcrop: horizontalSubcrop,
            stock: stock,
            progress: progress,
            targetPixelSize: targetPixels,
            seed: seed,
            panelIndex: panelIndex
        ) {
            ctx.draw(processed, in: rect)
        } else {
            ctx.setFillColor(sRGB(0.08, 0.14, 0.15))
            ctx.fill(rect)
        }

        // Subtle glossy diagonal sheen on unexposed / developing instant emulsion.
        if progress < 0.99 {
            let sheenAlpha = CGFloat((1.0 - progress) * 0.18)
            if let gloss = CGGradient(
                colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                colors: [
                    sRGB(0.76, 0.90, 0.92, alpha: sheenAlpha),
                    sRGB(0.76, 0.90, 0.92, alpha: 0.0),
                    sRGB(0.95, 0.98, 1.0, alpha: sheenAlpha * 0.55),
                ] as CFArray,
                locations: [0.0, 0.52, 1.0]
            ) {
                ctx.drawLinearGradient(
                    gloss,
                    start: CGPoint(x: rect.minX, y: rect.maxY),
                    end: CGPoint(x: rect.maxX, y: rect.minY),
                    options: []
                )
            }
        }

        // Subtle recessed inner aperture edge shadow.
        ctx.setStrokeColor(sRGB(0.0, 0.0, 0.0, alpha: 0.18))
        ctx.setLineWidth(1.0)
        ctx.stroke(rect.insetBy(dx: 0.5, dy: 0.5))
    }

    private static func renderDevelopedApertureCGImage(
        sourceImage: NSImage,
        horizontalSubcrop: ClosedRange<CGFloat>?,
        stock: FilmStockKind,
        progress: Double,
        targetPixelSize: CGSize,
        seed: UUID,
        panelIndex: Int
    ) -> CGImage? {
        let outputExtent = CGRect(origin: .zero, size: targetPixelSize)

        // At progress == 0, render dark glossy unexposed teal-charcoal emulsion directly.
        if progress <= 0.0001 {
            let emulsion = unexposedEmulsionImage(extent: outputExtent)
            return ciContext.createCGImage(emulsion, from: outputExtent)
        }

        guard let sourceCG = extractCGImage(from: sourceImage) else {
            let emulsion = unexposedEmulsionImage(extent: outputExtent)
            return ciContext.createCGImage(emulsion, from: outputExtent)
        }

        var ci = CIImage(cgImage: sourceCG)

        // Optional diptych half subcrop before aspect-fill fitting.
        if let subcrop = horizontalSubcrop {
            let extent = ci.extent
            let cropRect = CGRect(
                x: extent.minX + extent.width * subcrop.lowerBound,
                y: extent.minY,
                width: max(1, extent.width * (subcrop.upperBound - subcrop.lowerBound)),
                height: extent.height
            ).integral.intersection(extent)
            if !cropRect.isEmpty {
                ci = ci.cropped(to: cropRect)
                    .transformed(by: CGAffineTransform(translationX: -cropRect.minX, y: -cropRect.minY))
            }
        }

        ci = aspectFill(ci, into: targetPixelSize)
        ci = applyStockColorGrade(ci, stock: stock, extent: outputExtent, seed: seed, panelIndex: panelIndex)

        if progress < 0.9999 {
            ci = applyChemicalDevelopmentCurve(ci, progress: progress, extent: outputExtent)
        }

        return ciContext.createCGImage(ci.cropped(to: outputExtent), from: outputExtent)
    }

    private static func aspectFill(_ image: CIImage, into targetSize: CGSize) -> CIImage {
        let src = image.extent
        guard src.width > 0, src.height > 0 else { return image }
        let scale = max(targetSize.width / src.width, targetSize.height / src.height)
        let scaled = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let scaledExtent = scaled.extent
        let offsetX = scaledExtent.minX + (scaledExtent.width - targetSize.width) * 0.5
        let offsetY = scaledExtent.minY + (scaledExtent.height - targetSize.height) * 0.5
        let cropRect = CGRect(x: offsetX, y: offsetY, width: targetSize.width, height: targetSize.height)
        return scaled
            .cropped(to: cropRect)
            .transformed(by: CGAffineTransform(translationX: -cropRect.minX, y: -cropRect.minY))
    }

    private static func applyStockColorGrade(
        _ input: CIImage,
        stock: FilmStockKind,
        extent: CGRect,
        seed: UUID,
        panelIndex: Int
    ) -> CIImage {
        var image = input

        switch stock {
        case .classicInstant:
            image = applyTemperatureAndTint(image, targetNeutral: CIVector(x: 6180, y: 4))
            image = image.applyingFilter("CIColorControls", parameters: [
                kCIInputSaturationKey: 0.93,
                kCIInputContrastKey: 1.05,
                kCIInputBrightnessKey: 0.015,
            ])
            image = applySoftVignette(image, intensity: 0.28, radius: 1.5)

        case .squareInstant:
            image = applyTemperatureAndTint(image, targetNeutral: CIVector(x: 6340, y: 2))
            image = image.applyingFilter("CIColorControls", parameters: [
                kCIInputSaturationKey: 0.96,
                kCIInputContrastKey: 1.07,
                kCIInputBrightnessKey: 0.01,
            ])
            image = applySoftVignette(image, intensity: 0.22, radius: 1.6)

        case .wideInstant:
            image = applyTemperatureAndTint(image, targetNeutral: CIVector(x: 6420, y: -2))
            image = image.applyingFilter("CIColorControls", parameters: [
                kCIInputSaturationKey: 0.95,
                kCIInputContrastKey: 1.03,
                kCIInputBrightnessKey: 0.015,
            ])
            image = applySoftVignette(image, intensity: 0.18, radius: 1.7)

        case .halfFramePair:
            image = applyTemperatureAndTint(image, targetNeutral: CIVector(x: 6250, y: 3))
            image = image.applyingFilter("CIColorControls", parameters: [
                kCIInputSaturationKey: 1.02,
                kCIInputContrastKey: 1.08,
                kCIInputBrightnessKey: 0.0,
            ])
            image = applyFineGrain(image, extent: extent, strength: 0.045, seed: seed, panelIndex: panelIndex)
            image = applySoftVignette(image, intensity: 0.24, radius: 1.5)

        case .photoBoothStrip:
            // Slight studio flash contrast with subtly muted vintage tones.
            image = applyTemperatureAndTint(image, targetNeutral: CIVector(x: 6600, y: 2))
            image = image.applyingFilter("CIColorControls", parameters: [
                kCIInputSaturationKey: 0.85,
                kCIInputContrastKey: 1.12,
                kCIInputBrightnessKey: 0.025,
            ])
            image = applyFineGrain(image, extent: extent, strength: 0.035, seed: seed, panelIndex: panelIndex)
            image = applySoftVignette(image, intensity: 0.26, radius: 1.4)

        case .expiredFilm:
            // Lifted blacks & compressed highlights characteristic of expired film stock.
            image = image.applyingFilter("CIToneCurve", parameters: [
                "inputPoint0": CIVector(x: 0.0, y: 0.085),
                "inputPoint1": CIVector(x: 0.25, y: 0.295),
                "inputPoint2": CIVector(x: 0.50, y: 0.530),
                "inputPoint3": CIVector(x: 0.75, y: 0.770),
                "inputPoint4": CIVector(x: 1.0, y: 0.935),
            ])
            image = applyTemperatureAndTint(image, targetNeutral: CIVector(x: 5800, y: 14))
            image = image.applyingFilter("CIColorControls", parameters: [
                kCIInputSaturationKey: 0.78,
                kCIInputContrastKey: 0.92,
                kCIInputBrightnessKey: 0.02,
            ])
            image = applyExpiredLightLeaks(image, extent: extent, seed: seed)
            image = applyFineGrain(image, extent: extent, strength: 0.075, seed: seed, panelIndex: panelIndex)
            image = applySoftVignette(image, intensity: 0.36, radius: 1.35)
        }

        return image.cropped(to: extent)
    }

    private static func applyTemperatureAndTint(_ image: CIImage, targetNeutral: CIVector) -> CIImage {
        image.applyingFilter("CITemperatureAndTint", parameters: [
            "inputNeutral": CIVector(x: 6500, y: 0),
            "inputTargetNeutral": targetNeutral,
        ])
    }

    private static func applySoftVignette(_ image: CIImage, intensity: Double, radius: Double) -> CIImage {
        image.applyingFilter("CIVignette", parameters: [
            kCIInputIntensityKey: intensity,
            kCIInputRadiusKey: radius,
        ])
    }

    private static func applyExpiredLightLeaks(_ image: CIImage, extent: CGRect, seed: UUID) -> CIImage {
        let bytes = seedBytes(seed)
        let amberOnLeft = (bytes[3] & 1) == 0
        let amberYFrac = 0.25 + (CGFloat(bytes[4]) / 255.0) * 0.55
        let magentaYFrac = 0.20 + (CGFloat(bytes[5]) / 255.0) * 0.60

        let amberCenter = CIVector(
            x: amberOnLeft ? extent.minX : extent.maxX,
            y: extent.minY + extent.height * amberYFrac
        )
        let magentaCenter = CIVector(
            x: amberOnLeft ? extent.maxX : extent.minX,
            y: extent.minY + extent.height * magentaYFrac
        )

        let maxDim = max(extent.width, extent.height)
        var result = image

        if let amberLeak = CIFilter(name: "CIRadialGradient", parameters: [
            "inputCenter": amberCenter,
            "inputRadius0": maxDim * 0.04,
            "inputRadius1": maxDim * 0.62,
            "inputColor0": CIColor(red: 0.96, green: 0.48, blue: 0.14, alpha: 0.36),
            "inputColor1": CIColor(red: 0.96, green: 0.48, blue: 0.14, alpha: 0.0),
        ])?.outputImage?.cropped(to: extent) {
            result = amberLeak.applyingFilter("CIScreenBlendMode", parameters: [
                kCIInputBackgroundImageKey: result,
            ])
        }

        if let magentaLeak = CIFilter(name: "CIRadialGradient", parameters: [
            "inputCenter": magentaCenter,
            "inputRadius0": maxDim * 0.02,
            "inputRadius1": maxDim * 0.46,
            "inputColor0": CIColor(red: 0.85, green: 0.20, blue: 0.46, alpha: 0.26),
            "inputColor1": CIColor(red: 0.85, green: 0.20, blue: 0.46, alpha: 0.0),
        ])?.outputImage?.cropped(to: extent) {
            result = magentaLeak.applyingFilter("CIScreenBlendMode", parameters: [
                kCIInputBackgroundImageKey: result,
            ])
        }

        return result.cropped(to: extent)
    }

    private static func applyFineGrain(
        _ image: CIImage,
        extent: CGRect,
        strength: CGFloat,
        seed: UUID,
        panelIndex: Int
    ) -> CIImage {
        guard let noise = CIFilter(name: "CIRandomGenerator")?.outputImage else { return image }
        let bytes = seedBytes(seed)
        let offsetX = CGFloat(Int(bytes[6]) + panelIndex * 37)
        let offsetY = CGFloat(Int(bytes[7]) + panelIndex * 53)
        let shiftedNoise = noise
            .transformed(by: CGAffineTransform(translationX: offsetX, y: offsetY))
            .cropped(to: extent)
            .applyingFilter("CIColorControls", parameters: [
                kCIInputSaturationKey: 0.0,
                kCIInputContrastKey: 1.15,
            ])
            .applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: 1, y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: 0, y: 1, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: 1, w: 0),
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: strength),
            ])
        return shiftedNoise.applyingFilter("CISourceOverCompositing", parameters: [
            kCIInputBackgroundImageKey: image,
        ]).cropped(to: extent)
    }

    private static func unexposedEmulsionImage(extent: CGRect) -> CIImage {
        let base = CIImage(color: CIColor(red: 0.085, green: 0.145, blue: 0.155, alpha: 1.0))
            .cropped(to: extent)
        let center = CIVector(x: extent.midX, y: extent.midY)
        let maxDim = max(extent.width, extent.height)
        guard let softSpot = CIFilter(name: "CIRadialGradient", parameters: [
            "inputCenter": center,
            "inputRadius0": maxDim * 0.08,
            "inputRadius1": maxDim * 0.80,
            "inputColor0": CIColor(red: 0.135, green: 0.215, blue: 0.225, alpha: 0.45),
            "inputColor1": CIColor(red: 0.055, green: 0.095, blue: 0.105, alpha: 0.35),
        ])?.outputImage?.cropped(to: extent) else {
            return base
        }
        return softSpot.applyingFilter("CISourceOverCompositing", parameters: [
            kCIInputBackgroundImageKey: base,
        ]).cropped(to: extent)
    }

    private static func applyChemicalDevelopmentCurve(
        _ graded: CIImage,
        progress: Double,
        extent: CGRect
    ) -> CIImage {
        let t = clamp(progress, min: 0.0, max: 1.0)
        // Luminance and tonal structure emerge first; saturation blooms slightly later.
        let smoothReveal = smoothstep(0.0, 1.0, t)
        let saturationScale = pow(t, 1.45)
        let contrastScale = 0.48 + 0.52 * smoothstep(0.05, 0.95, t)
        let brightnessOffset = -0.26 * pow(1.0 - t, 1.35)

        var emerging = graded.applyingFilter("CIColorControls", parameters: [
            kCIInputSaturationKey: saturationScale,
            kCIInputContrastKey: contrastScale,
            kCIInputBrightnessKey: brightnessOffset,
        ])

        // Gentle emulsion softening that focuses into crisp detail as chemicals finish reacting.
        let blurRadius = pow(1.0 - t, 1.9) * 3.8
        if blurRadius > 0.15 {
            emerging = emerging
                .clampedToExtent()
                .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: blurRadius])
                .cropped(to: extent)
        }

        // Cross-dissolve out of the dark teal-charcoal unexposed emulsion into the emerging image.
        let emulsion = unexposedEmulsionImage(extent: extent)
        var blended = emulsion.applyingFilter("CIDissolveTransition", parameters: [
            kCIInputTargetImageKey: emerging,
            kCIInputTimeKey: smoothReveal,
        ]).cropped(to: extent)

        // Subtle misty cyan-slate developer haze while mid-development, clearing cleanly at 1.0.
        let veilAlpha = CGFloat(sin(t * .pi) * 0.12)
        if veilAlpha > 0.005 {
            let veil = CIImage(color: CIColor(red: 0.16, green: 0.27, blue: 0.28, alpha: veilAlpha))
                .cropped(to: extent)
            blended = veil.applyingFilter("CISourceOverCompositing", parameters: [
                kCIInputBackgroundImageKey: blended,
            ]).cropped(to: extent)
        }

        return blended
    }

    // MARK: - Helpers

    private static func extractCGImage(from image: NSImage) -> CGImage? {
        if let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            return cg
        }
        let width = max(1, Int(image.size.width.rounded()))
        let height = max(1, Int(image.size.height.rounded()))
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                  data: nil,
                  width: width,
                  height: height,
                  bitsPerComponent: 8,
                  bytesPerRow: 0,
                  space: colorSpace,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else {
            return nil
        }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        image.draw(in: CGRect(x: 0, y: 0, width: width, height: height))
        NSGraphicsContext.restoreGraphicsState()
        return ctx.makeImage()
    }

    private static func sRGB(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, alpha: CGFloat = 1.0) -> CGColor {
        CGColor(colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!, components: [r, g, b, alpha])!
    }

    private static func seedBytes(_ id: UUID) -> [UInt8] {
        withUnsafeBytes(of: id.uuid) { Array($0) }
    }

    private static func smoothstep(_ edge0: Double, _ edge1: Double, _ x: Double) -> Double {
        let u = clamp((x - edge0) / max(0.0001, edge1 - edge0), min: 0.0, max: 1.0)
        return u * u * (3.0 - 2.0 * u)
    }

    private static func clamp<T: Comparable>(_ value: T, min lower: T, max upper: T) -> T {
        Swift.min(upper, Swift.max(lower, value))
    }
}

// MARK: - Shake-to-Develop Detector

/// Detects rapid back-and-forth pointer reversals while dragging a developing film print.
/// Slow dragging or straight repositioning returns `0`; 8–12 crisp shakes fully develop a 1-minute print.
final class FilmShakeDetector {
    /// Minimum points of motion along one axis before a direction flip counts as a shake.
    private let minimumReversalTravel: CGFloat = 12.0
    /// Minimum drag velocity (points/sec) required to distinguish deliberate shaking from slow moving.
    private let minimumShakeSpeed: CGFloat = 220.0
    /// Gaps longer than this reset drag stroke tracking.
    private let maxStepInterval: TimeInterval = 0.45
    /// Brief refractory period so simultaneous X and Y flips in one sample count once.
    private let reversalCooldown: TimeInterval = 0.045

    private var lastPoint: CGPoint?
    private var lastTimestamp: TimeInterval?
    private var lastSignX: Int = 0
    private var lastSignY: Int = 0
    private var travelSinceFlipX: CGFloat = 0
    private var travelSinceFlipY: CGFloat = 0
    private var lastReversalTime: TimeInterval = -.infinity

    init() {}

    /// Clears drag gesture tracking when a drag ends or is cancelled.
    func reset() {
        lastPoint = nil
        lastTimestamp = nil
        lastSignX = 0
        lastSignY = 0
        travelSinceFlipX = 0
        travelSinceFlipY = 0
        lastReversalTime = -.infinity
    }

    /// Records a pointer sample during a drag and returns a `shakeBoost` increment in `0...0.125`.
    func recordDragPoint(_ point: CGPoint, timestamp: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Double {
        defer {
            lastPoint = point
            lastTimestamp = timestamp
        }

        guard let previous = lastPoint, let previousTime = lastTimestamp else {
            return 0
        }

        let dt = timestamp - previousTime
        guard dt > 0.001 else { return 0 }
        if dt > maxStepInterval {
            lastSignX = 0
            lastSignY = 0
            travelSinceFlipX = 0
            travelSinceFlipY = 0
            return 0
        }

        let dx = point.x - previous.x
        let dy = point.y - previous.y
        let distance = hypot(dx, dy)
        guard distance >= 4.0 else { return 0 }

        let speed = distance / CGFloat(dt)
        var didReverse = false

        if abs(dx) >= 4.0 {
            let signX = dx > 0 ? 1 : -1
            if lastSignX != 0 && signX != lastSignX {
                if travelSinceFlipX >= minimumReversalTravel && abs(dx) >= minimumReversalTravel * 0.5 && speed >= minimumShakeSpeed {
                    didReverse = true
                }
                travelSinceFlipX = abs(dx)
            } else {
                travelSinceFlipX += abs(dx)
            }
            lastSignX = signX
        }

        if abs(dy) >= 4.0 {
            let signY = dy > 0 ? 1 : -1
            if lastSignY != 0 && signY != lastSignY {
                if travelSinceFlipY >= minimumReversalTravel && abs(dy) >= minimumReversalTravel * 0.5 && speed >= minimumShakeSpeed {
                    didReverse = true
                }
                travelSinceFlipY = abs(dy)
            } else {
                travelSinceFlipY += abs(dy)
            }
            lastSignY = signY
        }

        guard didReverse, (timestamp - lastReversalTime) >= reversalCooldown else {
            return 0
        }

        lastReversalTime = timestamp
        // Scale gently with shake vigor within 0.085...0.115 so 9–12 shakes reach 1.0.
        let vigor = min(1.0, max(0.0, Double((speed - minimumShakeSpeed) / 900.0)))
        return 0.085 + vigor * 0.03
    }
}

// MARK: - Development Scheduler

/// Drives 1-second development updates strictly while visible widgets are actively developing,
/// and uses a single wake timer for `.tomorrow` frames waiting for 7:00 AM.
@MainActor
final class FilmDevelopmentScheduler {
    static let shared = FilmDevelopmentScheduler()

    /// Invoked when one or more tracked widgets advance development (including their final 1.0 tick).
    var onTick: ((Set<UUID>) -> Void)?

    private let calendar: Calendar
    private var trackedItems: [UUID: FilmLabSettings] = [:]
    private var lastDeliveredProgress: [UUID: Double] = [:]
    private var tickTimer: Timer?
    private var wakeTimer: Timer?
    private(set) var nextMorningWakeDate: Date?
    nonisolated(unsafe) private var wakeObservers: [NSObjectProtocol] = []

    var isTicking: Bool { tickTimer != nil }
    var hasScheduledMorningWake: Bool { wakeTimer != nil }
    var trackedCount: Int { trackedItems.count }

    init(calendar: Calendar = .current) {
        self.calendar = calendar
        let workspaceCenter = NSWorkspace.shared.notificationCenter
        wakeObservers.append(workspaceCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in self?.handleSystemWake() }
        })
        wakeObservers.append(workspaceCenter.addObserver(
            forName: NSWorkspace.screensDidWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in self?.handleSystemWake() }
        })
    }

    deinit {
        let workspaceCenter = NSWorkspace.shared.notificationCenter
        for token in wakeObservers {
            workspaceCenter.removeObserver(token)
        }
    }

    /// Replaces the set of visible developing widgets and reconciles timers immediately.
    func sync(items: [(id: UUID, settings: FilmLabSettings)], now: Date = Date()) {
        var nextTracked: [UUID: FilmLabSettings] = [:]
        var nextLast: [UUID: Double] = [:]
        for entry in items {
            let progress = entry.settings.developmentProgress(at: now, calendar: calendar)
            if progress < 1.0 {
                nextTracked[entry.id] = entry.settings
                nextLast[entry.id] = lastDeliveredProgress[entry.id] ?? progress
            }
        }
        trackedItems = nextTracked
        lastDeliveredProgress = nextLast
        reconcileTimers(now: now)
    }

    /// Registers or updates one visible widget's film settings.
    func register(id: UUID, settings: FilmLabSettings, now: Date = Date()) {
        let progress = settings.developmentProgress(at: now, calendar: calendar)
        if progress >= 1.0 {
            trackedItems.removeValue(forKey: id)
            lastDeliveredProgress.removeValue(forKey: id)
        } else {
            trackedItems[id] = settings
            lastDeliveredProgress[id] = progress
        }
        reconcileTimers(now: now)
    }

    /// Removes a widget (hidden, deleted, or switched off Film Lab).
    func unregister(id: UUID) {
        trackedItems.removeValue(forKey: id)
        lastDeliveredProgress.removeValue(forKey: id)
        reconcileTimers(now: Date())
    }

    /// Stops all timers and clears tracked widgets immediately.
    func stopAll() {
        trackedItems.removeAll()
        lastDeliveredProgress.removeAll()
        invalidateTimers()
    }

    /// Advances development evaluation at `now` (called by timers or directly in unit tests).
    func evaluateTick(now: Date = Date()) {
        guard !trackedItems.isEmpty else {
            invalidateTimers()
            return
        }

        var updatedIDs = Set<UUID>()
        var completedIDs: [UUID] = []

        for (id, settings) in trackedItems {
            let progress = settings.developmentProgress(at: now, calendar: calendar)
            let previous = lastDeliveredProgress[id] ?? -1.0

            let activelyDeveloping = progress > 0.0 && progress < 1.0
            let justFinished = progress >= 1.0 && previous < 1.0
            let progressedFromZero = progress > 0.0 && previous <= 0.0

            if activelyDeveloping || justFinished || progressedFromZero {
                updatedIDs.insert(id)
                lastDeliveredProgress[id] = progress
            }
            if progress >= 1.0 {
                completedIDs.append(id)
            }
        }

        for id in completedIDs {
            trackedItems.removeValue(forKey: id)
            lastDeliveredProgress.removeValue(forKey: id)
        }

        if !updatedIDs.isEmpty {
            onTick?(updatedIDs)
        }

        reconcileTimers(now: now)
    }

    // MARK: - Timer management

    private func handleSystemWake() {
        guard !trackedItems.isEmpty else { return }
        evaluateTick(now: Date())
    }

    private func reconcileTimers(now: Date) {
        guard !trackedItems.isEmpty else {
            invalidateTimers()
            return
        }

        var needsOneSecondTick = false
        var earliestWake: Date?

        for (_, settings) in trackedItems {
            let progress = settings.developmentProgress(at: now, calendar: calendar)
            guard progress < 1.0 else { continue }

            switch settings.developSpeed {
            case .instant:
                continue
            case .oneMinute:
                needsOneSecondTick = true
            case .tomorrow:
                let readyDate = FilmLabSettings.nextMorningDate(after: settings.exposureStartedAt, calendar: calendar)
                if now >= readyDate {
                    // Morning has arrived: tick through the 8-second reveal.
                    needsOneSecondTick = true
                } else if earliestWake == nil || readyDate < earliestWake! {
                    earliestWake = readyDate
                }
            }
        }

        if needsOneSecondTick {
            if tickTimer == nil {
                let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
                    Task { @MainActor [weak self] in
                        self?.evaluateTick(now: Date())
                    }
                }
                timer.tolerance = 0.2
                RunLoop.main.add(timer, forMode: .common)
                tickTimer = timer
            }
        } else {
            tickTimer?.invalidate()
            tickTimer = nil
        }

        if let wakeDate = earliestWake {
            if nextMorningWakeDate != wakeDate || wakeTimer == nil {
                wakeTimer?.invalidate()
                nextMorningWakeDate = wakeDate
                let interval = max(0.5, wakeDate.timeIntervalSince(now))
                let timer = Timer(timeInterval: interval, repeats: false) { [weak self] _ in
                    Task { @MainActor [weak self] in
                        self?.nextMorningWakeDate = nil
                        self?.wakeTimer = nil
                        self?.evaluateTick(now: Date())
                    }
                }
                timer.tolerance = 1.0
                RunLoop.main.add(timer, forMode: .common)
                wakeTimer = timer
            }
        } else {
            wakeTimer?.invalidate()
            wakeTimer = nil
            nextMorningWakeDate = nil
        }
    }

    private func invalidateTimers() {
        tickTimer?.invalidate()
        tickTimer = nil
        wakeTimer?.invalidate()
        wakeTimer = nil
        nextMorningWakeDate = nil
    }
}
