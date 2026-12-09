import AppKit
import CoreGraphics
import CoreText
import Foundation
import QuartzCore

// MARK: - Back-of-Photo Notes Renderer

/// Renders archival back-of-photo note cards for Arras Pro's flip-over notes.
enum PhotoBackNoteRenderer {

    // MARK: - Public API

    /// Renders a crisp archival card image for the back of a desktop photo.
    /// Uses @2x pixel density up to 1200pt on the longest edge and @1x above to keep memory bounded.
    static func renderBackCard(
        note: PhotoBackNote?,
        outerSize: CGSize,
        cornerRadius: CGFloat,
        seed: UUID
    ) -> NSImage? {
        guard outerSize.width >= 2, outerSize.height >= 2,
              outerSize.width.isFinite, outerSize.height.isFinite else {
            return nil
        }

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
        ctx.setAllowsFontSmoothing(true)
        ctx.setShouldSmoothFonts(true)

        let outerRect = CGRect(origin: .zero, size: outerSize)
        let safeRadius = clamp(
            cornerRadius.isFinite ? cornerRadius : 0,
            min: 0,
            max: min(outerSize.width, outerSize.height) * 0.5
        )
        let paperStyle = note?.paperStyle ?? .archivalCream
        let palette = PaperPalette.palette(for: paperStyle)
        let hasContent = note?.hasContent ?? false

        ctx.saveGState()
        clipToCard(in: ctx, rect: outerRect, cornerRadius: safeRadius)

        drawPaperBase(
            in: ctx,
            outerRect: outerRect,
            cornerRadius: safeRadius,
            style: paperStyle,
            palette: palette,
            seed: seed
        )

        let layout = cardLayout(
            for: paperStyle,
            outerRect: outerRect,
            hasContent: hasContent
        )

        drawPaperDetails(
            in: ctx,
            outerRect: outerRect,
            cornerRadius: safeRadius,
            style: paperStyle,
            palette: palette,
            layout: layout,
            hasContent: hasContent
        )

        if let note, hasContent {
            drawPopulatedNote(
                note,
                in: ctx,
                outerRect: outerRect,
                style: paperStyle,
                palette: palette,
                layout: layout
            )
        } else {
            drawEmptyState(
                in: ctx,
                outerRect: outerRect,
                palette: palette
            )
        }

        ctx.restoreGState()

        drawOuterHairline(in: ctx, outerRect: outerRect, cornerRadius: safeRadius, palette: palette)

        guard let outputCG = ctx.makeImage() else { return nil }
        return NSImage(cgImage: outputCG, size: outerSize)
    }

    /// Preferred built-in macOS handwriting font with italic serif fallback.
    static func handwritingFont(size: CGFloat) -> NSFont {
        if let bradley = NSFont(name: "Bradley Hand", size: size) {
            return bradley
        }
        if let noteworthy = NSFont(name: "Noteworthy", size: size) {
            return noteworthy
        }
        if let georgiaItalic = NSFont(name: "Georgia-Italic", size: size) {
            return georgiaItalic
        }
        let serifDescriptor = NSFont.systemFont(ofSize: size)
            .fontDescriptor
            .withDesign(.serif)?
            .withSymbolicTraits(.italic)
        if let serifDescriptor, let italicSerif = NSFont(descriptor: serifDescriptor, size: size) {
            return italicSerif
        }
        return NSFontManager.shared.convert(NSFont.systemFont(ofSize: size), toHaveTrait: .italicFontMask)
    }

    // MARK: - Paper Palettes

    private struct PaperPalette {
        let topColor: CGColor
        let bottomColor: CGColor
        let grainLightColor: CGColor
        let grainDarkColor: CGColor
        let ruleColor: CGColor
        let secondaryRuleColor: CGColor
        let hairlineColor: CGColor
        let primaryInk: NSColor
        let metadataInk: NSColor
        let emptyTitleInk: NSColor
        let emptyCaptionInk: NSColor

        static func palette(for style: BackNotePaperStyle) -> PaperPalette {
            switch style {
            case .archivalCream:
                // Warm museum cardstock centered on #F7F3EA.
                return PaperPalette(
                    topColor: sRGB(0.978, 0.963, 0.929),
                    bottomColor: sRGB(0.958, 0.941, 0.904),
                    grainLightColor: sRGB(1.0, 0.992, 0.975, alpha: 0.30),
                    grainDarkColor: sRGB(0.58, 0.51, 0.41, alpha: 0.045),
                    ruleColor: sRGB(0.55, 0.49, 0.40, alpha: 0.22),
                    secondaryRuleColor: sRGB(0.55, 0.49, 0.40, alpha: 0.14),
                    hairlineColor: sRGB(0.18, 0.15, 0.12, alpha: 0.13),
                    primaryInk: NSColor(srgbRed: 0.19, green: 0.17, blue: 0.15, alpha: 0.92),
                    metadataInk: NSColor(srgbRed: 0.42, green: 0.38, blue: 0.32, alpha: 0.80),
                    emptyTitleInk: NSColor(srgbRed: 0.33, green: 0.30, blue: 0.26, alpha: 0.78),
                    emptyCaptionInk: NSColor(srgbRed: 0.46, green: 0.42, blue: 0.37, alpha: 0.72)
                )

            case .postcard:
                // Classic matte postcard back centered on #F8F5EE.
                return PaperPalette(
                    topColor: sRGB(0.980, 0.969, 0.945),
                    bottomColor: sRGB(0.962, 0.949, 0.919),
                    grainLightColor: sRGB(1.0, 0.995, 0.985, alpha: 0.26),
                    grainDarkColor: sRGB(0.52, 0.47, 0.40, alpha: 0.038),
                    ruleColor: sRGB(0.46, 0.43, 0.38, alpha: 0.24),
                    secondaryRuleColor: sRGB(0.46, 0.43, 0.38, alpha: 0.16),
                    hairlineColor: sRGB(0.16, 0.14, 0.12, alpha: 0.13),
                    primaryInk: NSColor(srgbRed: 0.18, green: 0.17, blue: 0.16, alpha: 0.92),
                    metadataInk: NSColor(srgbRed: 0.40, green: 0.37, blue: 0.33, alpha: 0.78),
                    emptyTitleInk: NSColor(srgbRed: 0.32, green: 0.30, blue: 0.27, alpha: 0.78),
                    emptyCaptionInk: NSColor(srgbRed: 0.45, green: 0.42, blue: 0.38, alpha: 0.72)
                )

            case .linedNotebook:
                // Warm off-white notebook paper centered on #FAF9F5.
                return PaperPalette(
                    topColor: sRGB(0.986, 0.982, 0.969),
                    bottomColor: sRGB(0.973, 0.969, 0.951),
                    grainLightColor: sRGB(1.0, 1.0, 0.99, alpha: 0.22),
                    grainDarkColor: sRGB(0.50, 0.48, 0.44, alpha: 0.028),
                    ruleColor: sRGB(0.44, 0.64, 0.82, alpha: 0.25),
                    secondaryRuleColor: sRGB(0.81, 0.45, 0.47, alpha: 0.23),
                    hairlineColor: sRGB(0.16, 0.16, 0.16, alpha: 0.12),
                    primaryInk: NSColor(srgbRed: 0.16, green: 0.19, blue: 0.25, alpha: 0.92),
                    metadataInk: NSColor(srgbRed: 0.36, green: 0.40, blue: 0.48, alpha: 0.80),
                    emptyTitleInk: NSColor(srgbRed: 0.30, green: 0.33, blue: 0.39, alpha: 0.78),
                    emptyCaptionInk: NSColor(srgbRed: 0.43, green: 0.46, blue: 0.52, alpha: 0.72)
                )

            case .darkSlate:
                // Matte dark archival paper centered on #202226 with soft warm-white ink.
                return PaperPalette(
                    topColor: sRGB(0.137, 0.145, 0.161),
                    bottomColor: sRGB(0.114, 0.122, 0.137),
                    grainLightColor: sRGB(0.94, 0.92, 0.88, alpha: 0.032),
                    grainDarkColor: sRGB(0.0, 0.0, 0.0, alpha: 0.10),
                    ruleColor: sRGB(0.94, 0.92, 0.88, alpha: 0.11),
                    secondaryRuleColor: sRGB(0.94, 0.92, 0.88, alpha: 0.08),
                    hairlineColor: sRGB(1.0, 1.0, 1.0, alpha: 0.12),
                    primaryInk: NSColor(srgbRed: 0.93, green: 0.91, blue: 0.87, alpha: 0.92),
                    metadataInk: NSColor(srgbRed: 0.75, green: 0.73, blue: 0.69, alpha: 0.80),
                    emptyTitleInk: NSColor(srgbRed: 0.84, green: 0.82, blue: 0.78, alpha: 0.80),
                    emptyCaptionInk: NSColor(srgbRed: 0.68, green: 0.66, blue: 0.62, alpha: 0.72)
                )
            }
        }
    }

    // MARK: - Layout Metrics

    private struct CardLayout {
        let contentRect: CGRect
        let innerRuleInset: CGFloat
        let notebookMarginX: CGFloat?
        let notebookFirstRuleY: CGFloat?
        let notebookLinePitch: CGFloat
        let postcardDividerX: CGFloat?
        let postcardStampRect: CGRect?
        let postcardAddressZone: CGRect?
    }

    private static func cardLayout(
        for style: BackNotePaperStyle,
        outerRect: CGRect,
        hasContent: Bool
    ) -> CardLayout {
        let shortSide = min(outerRect.width, outerRect.height)
        let basePadX = clamp(outerRect.width * 0.09, min: 12, max: 32)
        let basePadY = clamp(outerRect.height * 0.09, min: 12, max: 30)
        let innerRuleInset = clamp(shortSide * 0.048, min: 7, max: 16)
        let notebookLinePitch = clamp(shortSide * 0.088, min: 15, max: 24)

        switch style {
        case .archivalCream, .darkSlate:
            let contentInsetX = max(basePadX, innerRuleInset + clamp(shortSide * 0.042, min: 6, max: 16))
            let contentInsetY = max(basePadY, innerRuleInset + clamp(shortSide * 0.042, min: 6, max: 16))
            let contentRect = outerRect.insetBy(
                dx: min(contentInsetX, outerRect.width * 0.25),
                dy: min(contentInsetY, outerRect.height * 0.25)
            )
            return CardLayout(
                contentRect: contentRect,
                innerRuleInset: innerRuleInset,
                notebookMarginX: nil,
                notebookFirstRuleY: nil,
                notebookLinePitch: notebookLinePitch,
                postcardDividerX: nil,
                postcardStampRect: nil,
                postcardAddressZone: nil
            )

        case .linedNotebook:
            let marginX: CGFloat? = outerRect.width >= 110
                ? outerRect.minX + clamp(outerRect.width * 0.125, min: 20, max: 38)
                : nil
            let headerZoneHeight = clamp(outerRect.height * 0.15, min: 22, max: 38)
            let firstRuleY = outerRect.maxY - headerZoneHeight
            let leftX = marginX.map { $0 + clamp(outerRect.width * 0.032, min: 7, max: 14) } ?? basePadX
            let rightX = outerRect.maxX - basePadX
            let topPad = clamp(outerRect.height * 0.045, min: 6, max: 12)
            let contentRect = CGRect(
                x: min(leftX, outerRect.midX),
                y: outerRect.minY + basePadY,
                width: max(8, rightX - min(leftX, outerRect.midX)),
                height: max(8, outerRect.height - basePadY - topPad)
            )
            return CardLayout(
                contentRect: contentRect,
                innerRuleInset: innerRuleInset,
                notebookMarginX: marginX,
                notebookFirstRuleY: firstRuleY,
                notebookLinePitch: notebookLinePitch,
                postcardDividerX: nil,
                postcardStampRect: nil,
                postcardAddressZone: nil
            )

        case .postcard:
            let showSplit = outerRect.width >= 190 && outerRect.height >= 120
            let showStamp = outerRect.width >= 145 && outerRect.height >= 96
            let dividerX: CGFloat? = showSplit ? (outerRect.minX + outerRect.width * 0.56) : nil

            let stampRect: CGRect?
            if showStamp {
                let stampWidth = clamp(outerRect.width * 0.145, min: 24, max: 46)
                let stampHeight = min(outerRect.height * 0.36, clamp(stampWidth * 1.22, min: 28, max: 56))
                stampRect = CGRect(
                    x: outerRect.maxX - basePadX - stampWidth,
                    y: outerRect.maxY - basePadY - stampHeight,
                    width: stampWidth,
                    height: stampHeight
                )
            } else {
                stampRect = nil
            }

            let addressZone: CGRect?
            if let dividerX, let stampRect, outerRect.height >= 125 {
                let gap = clamp(outerRect.width * 0.038, min: 8, max: 16)
                let addrLeft = dividerX + gap
                let addrRight = outerRect.maxX - basePadX
                let addrTop = stampRect.minY - clamp(outerRect.height * 0.06, min: 8, max: 16)
                let addrBottom = outerRect.minY + basePadY + clamp(outerRect.height * 0.04, min: 4, max: 12)
                if addrRight - addrLeft >= 40, addrTop - addrBottom >= 28 {
                    addressZone = CGRect(
                        x: addrLeft,
                        y: addrBottom,
                        width: addrRight - addrLeft,
                        height: addrTop - addrBottom
                    )
                } else {
                    addressZone = nil
                }
            } else {
                addressZone = nil
            }

            let contentRect: CGRect
            if let dividerX, hasContent {
                let gap = clamp(outerRect.width * 0.035, min: 8, max: 14)
                let width = max(12, (dividerX - gap) - (outerRect.minX + basePadX))
                contentRect = CGRect(
                    x: outerRect.minX + basePadX,
                    y: outerRect.minY + basePadY,
                    width: width,
                    height: max(12, outerRect.height - basePadY * 2)
                )
            } else {
                contentRect = outerRect.insetBy(
                    dx: min(basePadX, outerRect.width * 0.25),
                    dy: min(basePadY, outerRect.height * 0.25)
                )
            }

            return CardLayout(
                contentRect: contentRect,
                innerRuleInset: innerRuleInset,
                notebookMarginX: nil,
                notebookFirstRuleY: nil,
                notebookLinePitch: notebookLinePitch,
                postcardDividerX: dividerX,
                postcardStampRect: stampRect,
                postcardAddressZone: addressZone
            )
        }
    }

    // MARK: - Paper Rendering

    private static func clipToCard(in ctx: CGContext, rect: CGRect, cornerRadius: CGFloat) {
        if cornerRadius > 0.1 {
            let path = CGPath(
                roundedRect: rect,
                cornerWidth: cornerRadius,
                cornerHeight: cornerRadius,
                transform: nil
            )
            ctx.addPath(path)
            ctx.clip()
        } else {
            ctx.clip(to: rect)
        }
    }

    private static func drawPaperBase(
        in ctx: CGContext,
        outerRect: CGRect,
        cornerRadius: CGFloat,
        style: BackNotePaperStyle,
        palette: PaperPalette,
        seed: UUID
    ) {
        _ = cornerRadius
        if let gradient = CGGradient(
            colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
            colors: [palette.topColor, palette.bottomColor] as CFArray,
            locations: [0.0, 1.0]
        ) {
            ctx.drawLinearGradient(
                gradient,
                start: CGPoint(x: outerRect.midX, y: outerRect.maxY),
                end: CGPoint(x: outerRect.midX, y: outerRect.minY),
                options: []
            )
        } else {
            ctx.setFillColor(palette.topColor)
            ctx.fill(outerRect)
        }

        drawOrganicPaperGrain(in: ctx, outerRect: outerRect, style: style, palette: palette, seed: seed)
    }

    private static func drawOrganicPaperGrain(
        in ctx: CGContext,
        outerRect: CGRect,
        style: BackNotePaperStyle,
        palette: PaperPalette,
        seed: UUID
    ) {
        ctx.saveGState()
        defer { ctx.restoreGState() }

        var rng = SeededGenerator(seed: seed)
        let area = outerRect.width * outerRect.height
        let densityFactor: CGFloat = (style == .archivalCream || style == .darkSlate) ? 1.0 : 0.65
        let fleckCount = Int(clamp((area / 280.0) * densityFactor, min: 45, max: 420))

        // Tiny tactile paper pores / mineral flecks.
        for index in 0..<fleckCount {
            let x = outerRect.minX + rng.nextUnit() * outerRect.width
            let y = outerRect.minY + rng.nextUnit() * outerRect.height
            let size = 0.6 + rng.nextUnit() * 1.15
            ctx.setFillColor((index & 1) == 0 ? palette.grainDarkColor : palette.grainLightColor)
            ctx.fill(CGRect(x: x, y: y, width: size, height: size))
        }

        // Subtle short cotton rag fibers on museum cardstock and matte slate.
        if style == .archivalCream || style == .darkSlate || style == .postcard {
            let fiberCount = Int(clamp((area / 2400.0) * densityFactor, min: 10, max: 56))
            ctx.setStrokeColor(palette.grainDarkColor)
            ctx.setLineWidth(0.6)
            for _ in 0..<fiberCount {
                let x = outerRect.minX + rng.nextUnit() * outerRect.width
                let y = outerRect.minY + rng.nextUnit() * outerRect.height
                let length = 3.0 + rng.nextUnit() * 6.5
                let angle = rng.nextUnit() * .pi
                let dx = cos(angle) * length
                let dy = sin(angle) * length
                ctx.move(to: CGPoint(x: x, y: y))
                ctx.addLine(to: CGPoint(x: x + dx, y: y + dy))
            }
            ctx.strokePath()
        }
    }

    private static func drawPaperDetails(
        in ctx: CGContext,
        outerRect: CGRect,
        cornerRadius: CGFloat,
        style: BackNotePaperStyle,
        palette: PaperPalette,
        layout: CardLayout,
        hasContent: Bool
    ) {
        ctx.saveGState()
        defer { ctx.restoreGState() }

        switch style {
        case .archivalCream, .darkSlate:
            let inset = layout.innerRuleInset
            guard outerRect.width > inset * 2 + 12, outerRect.height > inset * 2 + 12 else { return }
            let ruleRect = outerRect.insetBy(dx: inset, dy: inset)
            let innerRadius = max(0, cornerRadius - inset * 0.55)
            let path = innerRadius > 0.5
                ? CGPath(roundedRect: ruleRect, cornerWidth: innerRadius, cornerHeight: innerRadius, transform: nil)
                : CGPath(rect: ruleRect, transform: nil)
            ctx.addPath(path)
            ctx.setStrokeColor(palette.ruleColor)
            ctx.setLineWidth(0.75)
            ctx.strokePath()

        case .postcard:
            let alphaScale: CGFloat = hasContent ? 1.0 : 0.65
            if let dividerX = layout.postcardDividerX {
                let vInset = clamp(outerRect.height * 0.11, min: 12, max: 28)
                ctx.setStrokeColor(palette.ruleColor.copy(alpha: palette.ruleColor.alpha * alphaScale) ?? palette.ruleColor)
                ctx.setLineWidth(0.75)
                ctx.move(to: CGPoint(x: dividerX, y: outerRect.minY + vInset))
                ctx.addLine(to: CGPoint(x: dividerX, y: outerRect.maxY - vInset))
                ctx.strokePath()
            }

            if let stampRect = layout.postcardStampRect {
                let stampStroke = palette.ruleColor.copy(alpha: palette.ruleColor.alpha * alphaScale) ?? palette.ruleColor
                let innerStampStroke = palette.secondaryRuleColor.copy(alpha: palette.secondaryRuleColor.alpha * alphaScale) ?? palette.secondaryRuleColor

                ctx.setStrokeColor(stampStroke)
                ctx.setLineWidth(0.75)
                ctx.stroke(stampRect)

                let innerBox = stampRect.insetBy(dx: 2.5, dy: 2.5)
                if innerBox.width > 6, innerBox.height > 6 {
                    ctx.setStrokeColor(innerStampStroke)
                    ctx.setLineWidth(0.5)
                    ctx.setLineDash(phase: 0, lengths: [2.0, 2.0])
                    ctx.stroke(innerBox)
                    ctx.setLineDash(phase: 0, lengths: [])
                }
            }

            if let addressZone = layout.postcardAddressZone {
                let lineCount = addressZone.height >= 74 ? 4 : 3
                let step = addressZone.height / CGFloat(lineCount)
                let lineStroke = palette.secondaryRuleColor.copy(alpha: palette.secondaryRuleColor.alpha * alphaScale) ?? palette.secondaryRuleColor
                ctx.setStrokeColor(lineStroke)
                ctx.setLineWidth(0.75)
                for row in 0..<lineCount {
                    let y = addressZone.maxY - CGFloat(row + 1) * step + step * 0.25
                    ctx.move(to: CGPoint(x: addressZone.minX, y: y))
                    ctx.addLine(to: CGPoint(x: addressZone.maxX, y: y))
                }
                ctx.strokePath()
            }

        case .linedNotebook:
            let pitch = layout.notebookLinePitch
            let bottomMargin = clamp(outerRect.height * 0.08, min: 10, max: 24)
            let firstRuleY = layout.notebookFirstRuleY ?? (outerRect.maxY - clamp(outerRect.height * 0.15, min: 22, max: 38))

            ctx.setStrokeColor(palette.ruleColor)
            ctx.setLineWidth(0.75)
            var y = firstRuleY
            while y >= outerRect.minY + bottomMargin {
                let alignedY = floor(y) + 0.5
                ctx.move(to: CGPoint(x: outerRect.minX, y: alignedY))
                ctx.addLine(to: CGPoint(x: outerRect.maxX, y: alignedY))
                y -= pitch
            }
            ctx.strokePath()

            if let marginX = layout.notebookMarginX {
                let alignedX = floor(marginX) + 0.5
                ctx.setStrokeColor(palette.secondaryRuleColor)
                ctx.setLineWidth(0.8)
                ctx.move(to: CGPoint(x: alignedX, y: outerRect.minY))
                ctx.addLine(to: CGPoint(x: alignedX, y: outerRect.maxY))
                ctx.strokePath()
            }
        }
    }

    private static func drawOuterHairline(
        in ctx: CGContext,
        outerRect: CGRect,
        cornerRadius: CGFloat,
        palette: PaperPalette
    ) {
        let insetRect = outerRect.insetBy(dx: 0.5, dy: 0.5)
        guard insetRect.width > 0, insetRect.height > 0 else { return }
        let radius = max(0, cornerRadius - 0.5)
        let path = radius > 0.1
            ? CGPath(roundedRect: insetRect, cornerWidth: radius, cornerHeight: radius, transform: nil)
            : CGPath(rect: insetRect, transform: nil)
        ctx.addPath(path)
        ctx.setStrokeColor(palette.hairlineColor)
        ctx.setLineWidth(1.0)
        ctx.strokePath()
    }

    // MARK: - Typography & Content Drawing

    private static func drawPopulatedNote(
        _ note: PhotoBackNote,
        in ctx: CGContext,
        outerRect: CGRect,
        style: BackNotePaperStyle,
        palette: PaperPalette,
        layout: CardLayout
    ) {
        let shortSide = min(outerRect.width, outerRect.height)
        let contentRect = layout.contentRect
        guard contentRect.width >= 16, contentRect.height >= 16 else { return }

        let datePart = note.dateLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        let locationPart = note.locationLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        let metadataText = [datePart, locationPart].filter { !$0.isEmpty }.joined(separator: " · ")
        let bodyText = note.text.trimmingCharacters(in: .whitespacesAndNewlines)

        var bodyTopY = (style == .linedNotebook ? layout.notebookFirstRuleY.map { $0 - 2 } : nil) ?? contentRect.maxY

        // 1. Header metadata row in small uppercase tracking ink.
        if !metadataText.isEmpty {
            let metaFontSize = clamp(shortSide * 0.042, min: 8.5, max: 11.5)
            let metaFont = NSFont.systemFont(ofSize: metaFontSize, weight: .medium)
            let metaAttrs: [NSAttributedString.Key: Any] = [
                .font: metaFont,
                .foregroundColor: palette.metadataInk,
                .kern: max(0.8, metaFontSize * 0.11),
            ]
            let attributedMeta = NSAttributedString(
                string: metadataText.localizedUppercase,
                attributes: metaAttrs
            )
            let rawLine = CTLineCreateWithAttributedString(attributedMeta)
            let ellipsisToken = CTLineCreateWithAttributedString(
                NSAttributedString(string: "…", attributes: metaAttrs)
            )
            let drawnLine = CTLineCreateTruncatedLine(
                rawLine,
                Double(contentRect.width),
                .end,
                ellipsisToken
            ) ?? rawLine

            var ascent: CGFloat = 0
            var descent: CGFloat = 0
            _ = CTLineGetTypographicBounds(drawnLine, &ascent, &descent, nil)

            let baselineY: CGFloat
            if style == .linedNotebook, let firstRuleY = layout.notebookFirstRuleY {
                // Rest metadata cleanly in the top notebook header margin above the first rule.
                baselineY = max(firstRuleY + descent + 4, (outerRect.maxY + firstRuleY) * 0.5 - (ascent - descent) * 0.5)
            } else {
                baselineY = contentRect.maxY - ascent
            }

            ctx.saveGState()
            ctx.clip(to: contentRect)
            ctx.textMatrix = .identity
            ctx.textPosition = CGPoint(x: contentRect.minX, y: baselineY)
            CTLineDraw(drawnLine, ctx)
            ctx.restoreGState()

            if style != .linedNotebook {
                let headerBottomY = baselineY - descent
                let separatorGap = clamp(shortSide * 0.028, min: 5, max: 9)
                let separatorY = headerBottomY - separatorGap

                if !bodyText.isEmpty && separatorY > contentRect.minY + 12 {
                    ctx.saveGState()
                    ctx.setStrokeColor(palette.secondaryRuleColor)
                    ctx.setLineWidth(0.65)
                    let alignedY = floor(separatorY) + 0.5
                    ctx.move(to: CGPoint(x: contentRect.minX, y: alignedY))
                    ctx.addLine(to: CGPoint(x: contentRect.maxX, y: alignedY))
                    ctx.strokePath()
                    ctx.restoreGState()
                }

                bodyTopY = separatorY - clamp(shortSide * 0.036, min: 6, max: 12)
            }
        }

        // 2. Body note rendered via Core Text CTFramesetter with safe clipping and graceful fitting.
        guard !bodyText.isEmpty else { return }

        let bodyRect = CGRect(
            x: contentRect.minX,
            y: contentRect.minY,
            width: contentRect.width,
            height: bodyTopY - contentRect.minY
        )
        guard bodyRect.width >= 16, bodyRect.height >= 12 else { return }

        var baseBodySize: CGFloat = note.useHandwritingFont
            ? clamp(shortSide * 0.066, min: 11.5, max: 18.5)
            : clamp(shortSide * 0.052, min: 10.5, max: 15.5)
        if style == .linedNotebook {
            // Keep line height aligned to the horizontal notebook rules.
            baseBodySize = min(baseBodySize, max(10.0, layout.notebookLinePitch * 0.76))
        }

        let attributedBody = makeFittedBodyAttributedString(
            text: bodyText,
            baseSize: baseBodySize,
            useHandwriting: note.useHandwritingFont,
            style: style,
            notebookPitch: layout.notebookLinePitch,
            inkColor: palette.primaryInk,
            targetRect: bodyRect
        )

        let framesetter = CTFramesetterCreateWithAttributedString(attributedBody)
        let framePath = CGPath(rect: bodyRect, transform: nil)
        let frame = CTFramesetterCreateFrame(
            framesetter,
            CFRange(location: 0, length: 0),
            framePath,
            nil
        )

        ctx.saveGState()
        ctx.clip(to: bodyRect)
        ctx.textMatrix = .identity
        CTFrameDraw(frame, ctx)
        ctx.restoreGState()
    }

    private static func makeFittedBodyAttributedString(
        text: String,
        baseSize: CGFloat,
        useHandwriting: Bool,
        style: BackNotePaperStyle,
        notebookPitch: CGFloat,
        inkColor: NSColor,
        targetRect: CGRect
    ) -> NSAttributedString {
        let minSize: CGFloat = useHandwriting ? 10.0 : 9.5
        let candidateFactors: [CGFloat] = [1.0, 0.88, 0.78]

        var chosen = buildBodyAttributedString(
            text: text,
            fontSize: baseSize,
            useHandwriting: useHandwriting,
            style: style,
            notebookPitch: notebookPitch,
            inkColor: inkColor
        )

        for factor in candidateFactors {
            let candidateSize = max(minSize, (baseSize * factor).rounded(.toNearestOrAwayFromZero))
            let candidate = buildBodyAttributedString(
                text: text,
                fontSize: candidateSize,
                useHandwriting: useHandwriting,
                style: style,
                notebookPitch: notebookPitch,
                inkColor: inkColor
            )
            chosen = candidate

            let framesetter = CTFramesetterCreateWithAttributedString(candidate)
            let suggested = CTFramesetterSuggestFrameSizeWithConstraints(
                framesetter,
                CFRange(location: 0, length: 0),
                nil,
                CGSize(width: targetRect.width, height: CGFloat.greatestFiniteMagnitude),
                nil
            )
            if suggested.height <= targetRect.height + 1.0 {
                break
            }
        }

        return chosen
    }

    private static func buildBodyAttributedString(
        text: String,
        fontSize: CGFloat,
        useHandwriting: Bool,
        style: BackNotePaperStyle,
        notebookPitch: CGFloat,
        inkColor: NSColor
    ) -> NSAttributedString {
        let font = useHandwriting
            ? handwritingFont(size: fontSize)
            : NSFont.systemFont(ofSize: fontSize, weight: .regular)

        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .left
        paragraph.lineBreakMode = .byWordWrapping
        if style == .linedNotebook {
            // Match line advance to the ruled pitch so lines sit cleanly along the paper rules.
            let targetPitch = max(fontSize * 1.25, notebookPitch)
            paragraph.minimumLineHeight = targetPitch
            paragraph.maximumLineHeight = targetPitch
        } else {
            paragraph.lineSpacing = fontSize * 0.28
        }
        paragraph.paragraphSpacing = fontSize * 0.45

        return NSAttributedString(
            string: text,
            attributes: [
                .font: font,
                .foregroundColor: inkColor,
                .paragraphStyle: paragraph,
            ]
        )
    }

    private static func drawEmptyState(
        in ctx: CGContext,
        outerRect: CGRect,
        palette: PaperPalette
    ) {
        let shortSide = min(outerRect.width, outerRect.height)
        let padX = clamp(outerRect.width * 0.12, min: 12, max: 36)
        let padY = clamp(outerRect.height * 0.12, min: 12, max: 32)
        let bounds = outerRect.insetBy(
            dx: min(padX, outerRect.width * 0.25),
            dy: min(padY, outerRect.height * 0.25)
        )
        guard bounds.width >= 20, bounds.height >= 16 else { return }

        let titleSize = clamp(shortSide * 0.056, min: 10.0, max: 14.0)
        let captionSize = clamp(shortSide * 0.045, min: 8.5, max: 11.5)

        let titleParagraph = NSMutableParagraphStyle()
        titleParagraph.alignment = .center
        titleParagraph.lineBreakMode = .byWordWrapping
        titleParagraph.paragraphSpacing = clamp(shortSide * 0.025, min: 4, max: 8)

        let captionParagraph = NSMutableParagraphStyle()
        captionParagraph.alignment = .center
        captionParagraph.lineBreakMode = .byWordWrapping
        captionParagraph.lineSpacing = 2.0

        let combined = NSMutableAttributedString(
            string: "No note on the back yet.",
            attributes: [
                .font: NSFont.systemFont(ofSize: titleSize, weight: .medium),
                .foregroundColor: palette.emptyTitleInk,
                .paragraphStyle: titleParagraph,
            ]
        )
        combined.append(
            NSAttributedString(
                string: "\nOpen Frame Inspector to add a date, place or memory.",
                attributes: [
                    .font: NSFont.systemFont(ofSize: captionSize, weight: .regular),
                    .foregroundColor: palette.emptyCaptionInk,
                    .paragraphStyle: captionParagraph,
                ]
            )
        )

        let framesetter = CTFramesetterCreateWithAttributedString(combined)
        let suggested = CTFramesetterSuggestFrameSizeWithConstraints(
            framesetter,
            CFRange(location: 0, length: 0),
            nil,
            CGSize(width: bounds.width, height: bounds.height),
            nil
        )

        let drawHeight = min(bounds.height, ceil(suggested.height) + 4)
        let centeredRect = CGRect(
            x: bounds.minX,
            y: bounds.midY - drawHeight * 0.5,
            width: bounds.width,
            height: drawHeight
        )

        let frame = CTFramesetterCreateFrame(
            framesetter,
            CFRange(location: 0, length: 0),
            CGPath(rect: centeredRect, transform: nil),
            nil
        )

        ctx.saveGState()
        ctx.clip(to: bounds)
        ctx.textMatrix = .identity
        CTFrameDraw(frame, ctx)
        ctx.restoreGState()
    }

    // MARK: - Helpers

    private struct SeededGenerator {
        private var state: UInt64

        init(seed: UUID) {
            let bytes = withUnsafeBytes(of: seed.uuid) { Array($0) }
            var acc: UInt64 = 0x9E3779B97F4A7C15
            for byte in bytes {
                acc = (acc ^ UInt64(byte)) &* 0x100000001B3
            }
            state = acc == 0 ? 0xD1B54A32D192ED03 : acc
        }

        mutating func nextUInt64() -> UInt64 {
            state &+= 0x9E3779B97F4A7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
            z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
            return z ^ (z >> 31)
        }

        mutating func nextUnit() -> CGFloat {
            CGFloat(nextUInt64() & 0xFFFFFF) / CGFloat(0xFFFFFF)
        }
    }

    private static func sRGB(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, alpha: CGFloat = 1.0) -> CGColor {
        CGColor(colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!, components: [r, g, b, alpha])!
    }

    private static func clamp<T: Comparable>(_ value: T, min lower: T, max upper: T) -> T {
        Swift.min(upper, Swift.max(lower, value))
    }
}

// MARK: - 3D Photo Flip Animator

/// Drives flip-over transitions between a desktop photo's front image and back note card.
@MainActor
enum PhotoFlipAnimator {
    static let flipAnimationKey = "photoBackNoteFlip3D"
    static let fadeAnimationKey = "photoBackNoteFlipFade"
    static let perspectiveM34: CGFloat = -1.0 / 900.0
    static let firstHalfDuration: CFTimeInterval = 0.17
    static let secondHalfDuration: CFTimeInterval = 0.19
    static let reduceMotionFadeDuration: CFTimeInterval = 0.12

    private struct ActiveFlip {
        let token: UInt64
        let baseTransform: CATransform3D
    }

    private static var nextToken: UInt64 = 0
    private static var activeFlips: [ObjectIdentifier: ActiveFlip] = [:]

    /// Animates a flip on `containerLayer` and invokes `midpointSwap` at the edge-on midpoint
    /// (or immediately with a gentle opacity fade when `reduceMotion` is enabled).
    static func performFlip(
        containerLayer: CALayer,
        midpointSwap: @escaping @MainActor () -> Void,
        reduceMotion: Bool = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    ) {
        let layerID = ObjectIdentifier(containerLayer)
        nextToken &+= 1
        let token = nextToken

        // Preserve any non-perspective base transform (e.g. saved frame tilt) across rapid re-flips.
        let baseTransform: CATransform3D
        if let existing = activeFlips[layerID] {
            baseTransform = existing.baseTransform
        } else {
            var clean = containerLayer.transform
            clean.m34 = 0
            baseTransform = clean
        }

        if reduceMotion {
            activeFlips.removeValue(forKey: layerID)

            CATransaction.begin()
            CATransaction.setDisableActions(true)
            containerLayer.removeAnimation(forKey: flipAnimationKey)
            containerLayer.removeAnimation(forKey: fadeAnimationKey)
            containerLayer.transform = baseTransform
            midpointSwap()
            CATransaction.commit()

            let targetOpacity = containerLayer.opacity
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = Float(max(0.0, targetOpacity * 0.25))
            fade.toValue = targetOpacity
            fade.duration = reduceMotionFadeDuration
            fade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            fade.isRemovedOnCompletion = true
            containerLayer.add(fade, forKey: fadeAnimationKey)
            return
        }

        activeFlips[layerID] = ActiveFlip(token: token, baseTransform: baseTransform)

        var perspectiveTransform = baseTransform
        perspectiveTransform.m34 = perspectiveM34

        // First half: rotate 0 -> pi/2 with easeIn and hold at edge-on until swap.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        containerLayer.removeAnimation(forKey: fadeAnimationKey)
        containerLayer.removeAnimation(forKey: flipAnimationKey)
        containerLayer.transform = perspectiveTransform

        CATransaction.setCompletionBlock { [weak containerLayer] in
            let runSecondHalf: @MainActor () -> Void = {
                guard activeFlips[layerID]?.token == token else { return }
                guard let containerLayer else {
                    activeFlips.removeValue(forKey: layerID)
                    return
                }

                // Atomic midpoint swap + second half (-pi/2 -> 0, easeOut).
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                containerLayer.removeAnimation(forKey: flipAnimationKey)
                midpointSwap()
                containerLayer.transform = perspectiveTransform

                CATransaction.setCompletionBlock { [weak containerLayer] in
                    let finishFlip: @MainActor () -> Void = {
                        guard activeFlips[layerID]?.token == token else { return }
                        activeFlips.removeValue(forKey: layerID)
                        guard let containerLayer else { return }

                        CATransaction.begin()
                        CATransaction.setDisableActions(true)
                        containerLayer.removeAnimation(forKey: flipAnimationKey)
                        containerLayer.transform = baseTransform
                        CATransaction.commit()
                    }
                    if Thread.isMainThread {
                        MainActor.assumeIsolated(finishFlip)
                    } else {
                        Task { @MainActor in finishFlip() }
                    }
                }

                let secondHalf = CABasicAnimation(keyPath: "transform.rotation.y")
                secondHalf.fromValue = -CGFloat.pi / 2
                secondHalf.toValue = CGFloat(0)
                secondHalf.duration = secondHalfDuration
                secondHalf.timingFunction = CAMediaTimingFunction(name: .easeOut)
                secondHalf.isRemovedOnCompletion = true
                containerLayer.add(secondHalf, forKey: flipAnimationKey)
                CATransaction.commit()
            }

            if Thread.isMainThread {
                MainActor.assumeIsolated(runSecondHalf)
            } else {
                Task { @MainActor in runSecondHalf() }
            }
        }

        let firstHalf = CABasicAnimation(keyPath: "transform.rotation.y")
        firstHalf.fromValue = CGFloat(0)
        firstHalf.toValue = CGFloat.pi / 2
        firstHalf.duration = firstHalfDuration
        firstHalf.timingFunction = CAMediaTimingFunction(name: .easeIn)
        firstHalf.fillMode = .forwards
        firstHalf.isRemovedOnCompletion = false
        containerLayer.add(firstHalf, forKey: flipAnimationKey)
        CATransaction.commit()
    }
}
