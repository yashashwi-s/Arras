import AppKit
import CoreGraphics
import CoreText
import Foundation
import QuartzCore

// MARK: - Back-of-Photo Notes Renderer

/// Renders archival back-of-photo note cards for Arras Pro's flip-over notes.
enum PhotoBackNoteRenderer {

    // MARK: - Bounded Back-Card Cache

    private final class BackCardCacheKey: NSObject, @unchecked Sendable {
        let note: PhotoBackNote?
        let widthBucket: Int
        let heightBucket: Int
        let cornerRadiusTenths: Int
        let scaleTenths: Int
        let seed: UUID
        private let cachedHash: Int

        init(
            note: PhotoBackNote?,
            widthBucket: Int,
            heightBucket: Int,
            cornerRadiusTenths: Int,
            scaleTenths: Int,
            seed: UUID
        ) {
            self.note = note
            self.widthBucket = widthBucket
            self.heightBucket = heightBucket
            self.cornerRadiusTenths = cornerRadiusTenths
            self.scaleTenths = scaleTenths
            self.seed = seed

            var hasher = Hasher()
            if let note {
                hasher.combine(true)
                hasher.combine(note.text)
                hasher.combine(note.dateLabel)
                hasher.combine(note.locationLabel)
                hasher.combine(note.paperStyle.rawValue)
                hasher.combine(note.useHandwritingFont)
            } else {
                hasher.combine(false)
            }
            hasher.combine(widthBucket)
            hasher.combine(heightBucket)
            hasher.combine(cornerRadiusTenths)
            hasher.combine(scaleTenths)
            hasher.combine(seed)
            self.cachedHash = hasher.finalize()
        }

        override var hash: Int { cachedHash }

        override func isEqual(_ object: Any?) -> Bool {
            guard let other = object as? BackCardCacheKey else { return false }
            return note == other.note
                && widthBucket == other.widthBucket
                && heightBucket == other.heightBucket
                && cornerRadiusTenths == other.cornerRadiusTenths
                && scaleTenths == other.scaleTenths
                && seed == other.seed
        }
    }

    private final class BackCardCache: @unchecked Sendable {
        static let shared = BackCardCache()

        private let cache: NSCache<BackCardCacheKey, NSImage>
        private let memoryPressureSource: DispatchSourceMemoryPressure

        private init() {
            let cache = NSCache<BackCardCacheKey, NSImage>()
            cache.countLimit = 48
            cache.totalCostLimit = 24 * 1024 * 1024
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

        func image(forKey key: BackCardCacheKey) -> NSImage? {
            cache.object(forKey: key)
        }

        func insert(_ image: NSImage, forKey key: BackCardCacheKey, cost: Int) {
            cache.setObject(image, forKey: key, cost: max(1, cost))
        }

        func removeAll() {
            cache.removeAllObjects()
        }
    }

    private static let resolvedHandwritingFontName: String? = {
        for name in ["Bradley Hand", "Noteworthy", "Georgia-Italic"] {
            if NSFont(name: name, size: 12) != nil { return name }
        }
        return nil
    }()

    static func clearCache() {
        BackCardCache.shared.removeAll()
    }

    static func handleMemoryPressure() {
        BackCardCache.shared.removeAll()
    }

    // MARK: - Public API

    /// Renders (or retrieves from the bounded cache) an archival back-note card image.
    /// Defaults to @2x up to 1200pt longest edge and @1x above when `scale` is `nil`.
    @discardableResult
    static func renderBackCard(
        note: PhotoBackNote?,
        outerSize: CGSize,
        cornerRadius: CGFloat,
        seed: UUID,
        scale: CGFloat? = nil
    ) -> NSImage? {
        guard outerSize.width >= 2, outerSize.height >= 2,
              outerSize.width.isFinite, outerSize.height.isFinite else {
            return nil
        }

        let defaultScale: CGFloat = max(outerSize.width, outerSize.height) > 1200 ? 1.0 : 2.0
        let resolvedScale: CGFloat = scale.map {
            AppStoreGraphics.clampFinite($0, min: 1.0, max: 3.0, fallback: defaultScale)
        } ?? defaultScale
        let radius = AppStoreGraphics.clampFinite(
            cornerRadius,
            min: 0,
            max: min(outerSize.width, outerSize.height) * 0.5,
            fallback: 0
        )

        let cacheKey = BackCardCacheKey(
            note: note,
            widthBucket: Int(outerSize.width.rounded()),
            heightBucket: Int(outerSize.height.rounded()),
            cornerRadiusTenths: Int((radius * 10).rounded()),
            scaleTenths: Int((resolvedScale * 10).rounded()),
            seed: seed
        )
        if let cached = BackCardCache.shared.image(forKey: cacheKey) {
            return cached
        }

        let renderedImage = AppStoreGraphics.renderImage(size: outerSize, scale: resolvedScale) { ctx in
            ctx.setAllowsFontSmoothing(true)
            ctx.setShouldSmoothFonts(true)

            let outer = CGRect(origin: .zero, size: outerSize)
            let style = note?.paperStyle ?? .archivalCream
            let palette = PaperPalette.palette(for: style)
            let hasContent = note?.hasContent ?? false
            let layout = CardLayout.make(for: style, in: outer, hasContent: hasContent)

            ctx.saveGState()
            if radius > 0.1 { ctx.addPath(cardPath(rect: outer, radius: radius)); ctx.clip() } else { ctx.clip(to: outer) }
            drawPaperBase(in: ctx, outer: outer, style: style, palette: palette, seed: seed)
            drawPaperDetails(in: ctx, outer: outer, cornerRadius: radius, style: style, palette: palette, layout: layout, hasContent: hasContent)
            if let note, hasContent {
                drawPopulatedNote(note, in: ctx, outer: outer, style: style, palette: palette, layout: layout)
            } else {
                drawEmptyState(in: ctx, outer: outer, palette: palette)
            }
            ctx.restoreGState()

            let hairline = outer.insetBy(dx: 0.5, dy: 0.5)
            if hairline.width > 0, hairline.height > 0 {
                ctx.addPath(cardPath(rect: hairline, radius: max(0, radius - 0.5)))
                ctx.setStrokeColor(palette.hairlineColor); ctx.setLineWidth(1.0); ctx.strokePath()
            }
        }
        guard let rendered = renderedImage else { return nil }

        let cost: Int = {
            if let cg = AppStoreGraphics.cgImage(from: rendered) {
                return cg.bytesPerRow * cg.height
            }
            let pw = max(1, Int((outerSize.width * resolvedScale).rounded()))
            let ph = max(1, Int((outerSize.height * resolvedScale).rounded()))
            return pw * ph * 4
        }()
        BackCardCache.shared.insert(rendered, forKey: cacheKey, cost: cost)
        return rendered
    }

    /// Preferred built-in macOS handwriting font with italic serif fallback.
    static func handwritingFont(size: CGFloat) -> NSFont {
        if let name = resolvedHandwritingFontName, let font = NSFont(name: name, size: size) {
            return font
        }
        if let desc = NSFont.systemFont(ofSize: size).fontDescriptor.withDesign(.serif)?.withSymbolicTraits(.italic),
           let serif = NSFont(descriptor: desc, size: size) {
            return serif
        }
        return NSFontManager.shared.convert(NSFont.systemFont(ofSize: size), toHaveTrait: .italicFontMask)
    }

    // MARK: - Paper Palettes

    private struct PaperPalette {
        let top, bottom, grainLight, grainDark, rule, secondaryRule, hairlineColor: CGColor
        let primaryInk, metadataInk, emptyTitleInk, emptyCaptionInk: NSColor

        static func palette(for style: BackNotePaperStyle) -> PaperPalette {
            let c = AppStoreGraphics.sRGBColor
            func ink(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat) -> NSColor { NSColor(srgbRed: r, green: g, blue: b, alpha: a) }
            switch style {
            case .archivalCream:
                return PaperPalette(top: c(0.978, 0.963, 0.929, 1), bottom: c(0.958, 0.941, 0.904, 1),
                                    grainLight: c(1.0, 0.992, 0.975, 0.30), grainDark: c(0.58, 0.51, 0.41, 0.045),
                                    rule: c(0.55, 0.49, 0.40, 0.22), secondaryRule: c(0.55, 0.49, 0.40, 0.14), hairlineColor: c(0.18, 0.15, 0.12, 0.13),
                                    primaryInk: ink(0.19, 0.17, 0.15, 0.92), metadataInk: ink(0.42, 0.38, 0.32, 0.80),
                                    emptyTitleInk: ink(0.33, 0.30, 0.26, 0.78), emptyCaptionInk: ink(0.46, 0.42, 0.37, 0.72))
            case .postcard:
                return PaperPalette(top: c(0.980, 0.969, 0.945, 1), bottom: c(0.962, 0.949, 0.919, 1),
                                    grainLight: c(1.0, 0.995, 0.985, 0.26), grainDark: c(0.52, 0.47, 0.40, 0.038),
                                    rule: c(0.46, 0.43, 0.38, 0.24), secondaryRule: c(0.46, 0.43, 0.38, 0.16), hairlineColor: c(0.16, 0.14, 0.12, 0.13),
                                    primaryInk: ink(0.18, 0.17, 0.16, 0.92), metadataInk: ink(0.40, 0.37, 0.33, 0.78),
                                    emptyTitleInk: ink(0.32, 0.30, 0.27, 0.78), emptyCaptionInk: ink(0.45, 0.42, 0.38, 0.72))
            case .linedNotebook:
                return PaperPalette(top: c(0.986, 0.982, 0.969, 1), bottom: c(0.973, 0.969, 0.951, 1),
                                    grainLight: c(1.0, 1.0, 0.99, 0.22), grainDark: c(0.50, 0.48, 0.44, 0.028),
                                    rule: c(0.44, 0.64, 0.82, 0.25), secondaryRule: c(0.81, 0.45, 0.47, 0.23), hairlineColor: c(0.16, 0.16, 0.16, 0.12),
                                    primaryInk: ink(0.16, 0.19, 0.25, 0.92), metadataInk: ink(0.36, 0.40, 0.48, 0.80),
                                    emptyTitleInk: ink(0.30, 0.33, 0.39, 0.78), emptyCaptionInk: ink(0.43, 0.46, 0.52, 0.72))
            case .darkSlate:
                return PaperPalette(top: c(0.137, 0.145, 0.161, 1), bottom: c(0.114, 0.122, 0.137, 1),
                                    grainLight: c(0.94, 0.92, 0.88, 0.032), grainDark: c(0, 0, 0, 0.10),
                                    rule: c(0.94, 0.92, 0.88, 0.11), secondaryRule: c(0.94, 0.92, 0.88, 0.08), hairlineColor: c(1, 1, 1, 0.12),
                                    primaryInk: ink(0.93, 0.91, 0.87, 0.92), metadataInk: ink(0.75, 0.73, 0.69, 0.80),
                                    emptyTitleInk: ink(0.84, 0.82, 0.78, 0.80), emptyCaptionInk: ink(0.68, 0.66, 0.62, 0.72))
            }
        }
    }

    // MARK: - Layout Metrics

    private struct CardLayout {
        let contentRect: CGRect
        let innerRuleInset, notebookPitch: CGFloat
        var notebookMarginX, notebookFirstRuleY, postcardDividerX: CGFloat?
        var postcardStampRect, postcardAddressZone: CGRect?

        static func make(for style: BackNotePaperStyle, in r: CGRect, hasContent: Bool) -> CardLayout {
            let short = min(r.width, r.height)
            let padX = AppStoreGraphics.clamp(r.width * 0.09, min: 12, max: 32)
            let padY = AppStoreGraphics.clamp(r.height * 0.09, min: 12, max: 30)
            let ruleInset = AppStoreGraphics.clamp(short * 0.048, min: 7, max: 16)
            let pitch = AppStoreGraphics.clamp(short * 0.088, min: 15, max: 24)

            switch style {
            case .archivalCream, .darkSlate:
                let extra = AppStoreGraphics.clamp(short * 0.042, min: 6, max: 16)
                let content = r.insetBy(dx: min(max(padX, ruleInset + extra), r.width * 0.25), dy: min(max(padY, ruleInset + extra), r.height * 0.25))
                return CardLayout(contentRect: content, innerRuleInset: ruleInset, notebookPitch: pitch)
            case .linedNotebook:
                let marginX: CGFloat? = r.width >= 110 ? r.minX + AppStoreGraphics.clamp(r.width * 0.125, min: 20, max: 38) : nil
                let firstRuleY = r.maxY - AppStoreGraphics.clamp(r.height * 0.15, min: 22, max: 38)
                let leftX = min(marginX.map { $0 + AppStoreGraphics.clamp(r.width * 0.032, min: 7, max: 14) } ?? padX, r.midX)
                let topPad = AppStoreGraphics.clamp(r.height * 0.045, min: 6, max: 12)
                return CardLayout(contentRect: CGRect(x: leftX, y: r.minY + padY, width: max(8, r.maxX - padX - leftX), height: max(8, r.height - padY - topPad)),
                                  innerRuleInset: ruleInset, notebookPitch: pitch, notebookMarginX: marginX, notebookFirstRuleY: firstRuleY)
            case .postcard:
                let dividerX: CGFloat? = (r.width >= 190 && r.height >= 120) ? (r.minX + r.width * 0.56) : nil
                var stamp: CGRect?, address: CGRect?
                if r.width >= 145 && r.height >= 96 {
                    let sw = AppStoreGraphics.clamp(r.width * 0.145, min: 24, max: 46)
                    let sh = min(r.height * 0.36, AppStoreGraphics.clamp(sw * 1.22, min: 28, max: 56))
                    stamp = CGRect(x: r.maxX - padX - sw, y: r.maxY - padY - sh, width: sw, height: sh)
                }
                if let dividerX, let stamp, r.height >= 125 {
                    let left = dividerX + AppStoreGraphics.clamp(r.width * 0.038, min: 8, max: 16), right = r.maxX - padX
                    let top = stamp.minY - AppStoreGraphics.clamp(r.height * 0.06, min: 8, max: 16)
                    let bottom = r.minY + padY + AppStoreGraphics.clamp(r.height * 0.04, min: 4, max: 12)
                    if right - left >= 40, top - bottom >= 28 { address = CGRect(x: left, y: bottom, width: right - left, height: top - bottom) }
                }
                let content = (dividerX != nil && hasContent)
                    ? CGRect(x: r.minX + padX, y: r.minY + padY,
                             width: max(12, (dividerX! - AppStoreGraphics.clamp(r.width * 0.035, min: 8, max: 14)) - (r.minX + padX)),
                             height: max(12, r.height - padY * 2))
                    : r.insetBy(dx: min(padX, r.width * 0.25), dy: min(padY, r.height * 0.25))
                return CardLayout(contentRect: content, innerRuleInset: ruleInset, notebookPitch: pitch,
                                  postcardDividerX: dividerX, postcardStampRect: stamp, postcardAddressZone: address)
            }
        }
    }

    // MARK: - Paper & Detail Rendering

    private static func cardPath(rect: CGRect, radius: CGFloat) -> CGPath {
        radius > 0.1 ? CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil) : CGPath(rect: rect, transform: nil)
    }

    private static func drawPaperBase(in ctx: CGContext, outer: CGRect, style: BackNotePaperStyle, palette: PaperPalette, seed: UUID) {
        if let grad = CGGradient(colorsSpace: AppStoreGraphics.sRGBColorSpace, colors: [palette.top, palette.bottom] as CFArray, locations: [0, 1]) {
            ctx.drawLinearGradient(grad, start: CGPoint(x: outer.midX, y: outer.maxY), end: CGPoint(x: outer.midX, y: outer.minY), options: [])
        } else {
            ctx.setFillColor(palette.top); ctx.fill(outer)
        }

        ctx.saveGState(); defer { ctx.restoreGState() }
        var rng = DeterministicRNG(uuid: seed)
        let area = outer.width * outer.height
        let density: CGFloat = (style == .archivalCream || style == .darkSlate) ? 1.0 : 0.65
        let halfFlecks = Int(AppStoreGraphics.clamp((area / 280.0) * density, min: 45, max: 420)) / 2

        for color in [palette.grainDark, palette.grainLight] {
            ctx.setFillColor(color)
            for _ in 0..<halfFlecks {
                let s = 0.6 + rng.nextUnit() * 1.15
                ctx.fill(CGRect(x: outer.minX + rng.nextUnit() * outer.width, y: outer.minY + rng.nextUnit() * outer.height, width: s, height: s))
            }
        }
        if style != .linedNotebook {
            ctx.setStrokeColor(palette.grainDark); ctx.setLineWidth(0.6)
            for _ in 0..<Int(AppStoreGraphics.clamp((area / 2400.0) * density, min: 10, max: 56)) {
                let x = outer.minX + rng.nextUnit() * outer.width, y = outer.minY + rng.nextUnit() * outer.height
                let len = 3.0 + rng.nextUnit() * 6.5, angle = rng.nextUnit() * .pi
                ctx.move(to: CGPoint(x: x, y: y)); ctx.addLine(to: CGPoint(x: x + cos(angle) * len, y: y + sin(angle) * len))
            }
            ctx.strokePath()
        }
    }

    private static func drawPaperDetails(
        in ctx: CGContext, outer: CGRect, cornerRadius: CGFloat, style: BackNotePaperStyle,
        palette: PaperPalette, layout: CardLayout, hasContent: Bool
    ) {
        ctx.saveGState(); defer { ctx.restoreGState() }
        switch style {
        case .archivalCream, .darkSlate:
            let inset = layout.innerRuleInset
            guard outer.width > inset * 2 + 12, outer.height > inset * 2 + 12 else { return }
            ctx.addPath(cardPath(rect: outer.insetBy(dx: inset, dy: inset), radius: max(0, cornerRadius - inset * 0.55)))
            ctx.setStrokeColor(palette.rule); ctx.setLineWidth(0.75); ctx.strokePath()

        case .postcard:
            let scale: CGFloat = hasContent ? 1.0 : 0.65
            let primary = palette.rule.copy(alpha: palette.rule.alpha * scale) ?? palette.rule
            let secondary = palette.secondaryRule.copy(alpha: palette.secondaryRule.alpha * scale) ?? palette.secondaryRule
            if let x = layout.postcardDividerX {
                let vInset = AppStoreGraphics.clamp(outer.height * 0.11, min: 12, max: 28)
                ctx.setStrokeColor(primary); ctx.setLineWidth(0.75)
                ctx.move(to: CGPoint(x: x, y: outer.minY + vInset)); ctx.addLine(to: CGPoint(x: x, y: outer.maxY - vInset)); ctx.strokePath()
            }
            if let stamp = layout.postcardStampRect {
                ctx.setStrokeColor(primary); ctx.setLineWidth(0.75); ctx.stroke(stamp)
                let inner = stamp.insetBy(dx: 2.5, dy: 2.5)
                if inner.width > 6, inner.height > 6 {
                    ctx.setStrokeColor(secondary); ctx.setLineWidth(0.5); ctx.setLineDash(phase: 0, lengths: [2, 2])
                    ctx.stroke(inner); ctx.setLineDash(phase: 0, lengths: [])
                }
            }
            if let zone = layout.postcardAddressZone {
                let rows = zone.height >= 74 ? 4 : 3, step = zone.height / CGFloat(rows)
                ctx.setStrokeColor(secondary); ctx.setLineWidth(0.75)
                for row in 0..<rows {
                    let y = zone.maxY - CGFloat(row + 1) * step + step * 0.25
                    ctx.move(to: CGPoint(x: zone.minX, y: y)); ctx.addLine(to: CGPoint(x: zone.maxX, y: y))
                }
                ctx.strokePath()
            }

        case .linedNotebook:
            let bottomMargin = AppStoreGraphics.clamp(outer.height * 0.08, min: 10, max: 24)
            var y = layout.notebookFirstRuleY ?? (outer.maxY - 26)
            ctx.setStrokeColor(palette.rule); ctx.setLineWidth(0.75)
            while y >= outer.minY + bottomMargin {
                let alignedY = floor(y) + 0.5
                ctx.move(to: CGPoint(x: outer.minX, y: alignedY)); ctx.addLine(to: CGPoint(x: outer.maxX, y: alignedY))
                y -= layout.notebookPitch
            }
            ctx.strokePath()
            if let marginX = layout.notebookMarginX {
                let x = floor(marginX) + 0.5
                ctx.setStrokeColor(palette.secondaryRule); ctx.setLineWidth(0.8)
                ctx.move(to: CGPoint(x: x, y: outer.minY)); ctx.addLine(to: CGPoint(x: x, y: outer.maxY)); ctx.strokePath()
            }
        }
    }

    // MARK: - Typography & Content Drawing

    private static func drawPopulatedNote(
        _ note: PhotoBackNote, in ctx: CGContext, outer: CGRect, style: BackNotePaperStyle, palette: PaperPalette, layout: CardLayout
    ) {
        let short = min(outer.width, outer.height), content = layout.contentRect
        guard content.width >= 16, content.height >= 16 else { return }

        let metadata = [note.dateLabel, note.locationLabel].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.joined(separator: " · ")
        let bodyText = note.text.trimmingCharacters(in: .whitespacesAndNewlines)
        var bodyTopY = (style == .linedNotebook ? layout.notebookFirstRuleY.map { $0 - 2 } : nil) ?? content.maxY

        if !metadata.isEmpty {
            let metaSize = AppStoreGraphics.clamp(short * 0.042, min: 8.5, max: 11.5)
            let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: metaSize, weight: .medium),
                                                        .foregroundColor: palette.metadataInk, .kern: max(0.8, metaSize * 0.11)]
            let raw = CTLineCreateWithAttributedString(NSAttributedString(string: metadata.localizedUppercase, attributes: attrs))
            let ellipsis = CTLineCreateWithAttributedString(NSAttributedString(string: "…", attributes: attrs))
            let line = CTLineCreateTruncatedLine(raw, Double(content.width), .end, ellipsis) ?? raw
            var ascent: CGFloat = 0, descent: CGFloat = 0
            _ = CTLineGetTypographicBounds(line, &ascent, &descent, nil)

            let baselineY = (style == .linedNotebook && layout.notebookFirstRuleY != nil)
                ? max(layout.notebookFirstRuleY! + descent + 4, (outer.maxY + layout.notebookFirstRuleY!) * 0.5 - (ascent - descent) * 0.5)
                : content.maxY - ascent

            ctx.saveGState(); ctx.clip(to: content); ctx.textMatrix = .identity
            ctx.textPosition = CGPoint(x: content.minX, y: baselineY); CTLineDraw(line, ctx); ctx.restoreGState()

            if style != .linedNotebook {
                let sepY = baselineY - descent - AppStoreGraphics.clamp(short * 0.028, min: 5, max: 9)
                if !bodyText.isEmpty && sepY > content.minY + 12 {
                    ctx.saveGState(); ctx.setStrokeColor(palette.secondaryRule); ctx.setLineWidth(0.65)
                    let y = floor(sepY) + 0.5
                    ctx.move(to: CGPoint(x: content.minX, y: y)); ctx.addLine(to: CGPoint(x: content.maxX, y: y)); ctx.strokePath(); ctx.restoreGState()
                }
                bodyTopY = sepY - AppStoreGraphics.clamp(short * 0.036, min: 6, max: 12)
            }
        }

        guard !bodyText.isEmpty else { return }
        let bodyRect = CGRect(x: content.minX, y: content.minY, width: content.width, height: bodyTopY - content.minY)
        guard bodyRect.width >= 16, bodyRect.height >= 12 else { return }

        var baseSize = note.useHandwritingFont
            ? AppStoreGraphics.clamp(short * 0.066, min: 11.5, max: 18.5)
            : AppStoreGraphics.clamp(short * 0.052, min: 10.5, max: 15.5)
        if style == .linedNotebook { baseSize = min(baseSize, max(10.0, layout.notebookPitch * 0.76)) }

        let framesetter = makeFittedBodyFramesetter(text: bodyText, baseSize: baseSize, useHandwriting: note.useHandwritingFont,
                                                    style: style, pitch: layout.notebookPitch, ink: palette.primaryInk, target: bodyRect)
        drawTextFrame(framesetter, in: bodyRect, clipRect: bodyRect, ctx: ctx)
    }

    private static func makeFittedBodyFramesetter(
        text: String, baseSize: CGFloat, useHandwriting: Bool, style: BackNotePaperStyle, pitch: CGFloat, ink: NSColor, target: CGRect
    ) -> CTFramesetter {
        let minSize: CGFloat = useHandwriting ? 10.0 : 9.5
        var lastFramesetter: CTFramesetter!
        for factor in [CGFloat(1.0), 0.88, 0.78] {
            let size = max(minSize, (baseSize * factor).rounded(.toNearestOrAwayFromZero))
            let para = NSMutableParagraphStyle()
            para.alignment = .left; para.lineBreakMode = .byWordWrapping; para.paragraphSpacing = size * 0.45
            if style == .linedNotebook {
                let linePitch = max(size * 1.25, pitch)
                para.minimumLineHeight = linePitch; para.maximumLineHeight = linePitch
            } else {
                para.lineSpacing = size * 0.28
            }
            let font = useHandwriting ? handwritingFont(size: size) : NSFont.systemFont(ofSize: size, weight: .regular)
            let fs = CTFramesetterCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: ink, .paragraphStyle: para]))
            lastFramesetter = fs
            let suggested = CTFramesetterSuggestFrameSizeWithConstraints(fs, CFRange(location: 0, length: 0), nil, CGSize(width: target.width, height: .greatestFiniteMagnitude), nil)
            if suggested.height <= target.height + 1.0 { return fs }
        }
        return lastFramesetter
    }

    private static func drawEmptyState(in ctx: CGContext, outer: CGRect, palette: PaperPalette) {
        let short = min(outer.width, outer.height)
        let bounds = outer.insetBy(dx: min(AppStoreGraphics.clamp(outer.width * 0.12, min: 12, max: 36), outer.width * 0.25),
                                   dy: min(AppStoreGraphics.clamp(outer.height * 0.12, min: 12, max: 32), outer.height * 0.25))
        guard bounds.width >= 20, bounds.height >= 16 else { return }

        let titlePara = NSMutableParagraphStyle()
        titlePara.alignment = .center; titlePara.lineBreakMode = .byWordWrapping
        titlePara.paragraphSpacing = AppStoreGraphics.clamp(short * 0.025, min: 4, max: 8)
        let captionPara = NSMutableParagraphStyle()
        captionPara.alignment = .center; captionPara.lineBreakMode = .byWordWrapping; captionPara.lineSpacing = 2.0

        let combined = NSMutableAttributedString(string: "No note on the back yet.", attributes: [
            .font: NSFont.systemFont(ofSize: AppStoreGraphics.clamp(short * 0.056, min: 10, max: 14), weight: .medium),
            .foregroundColor: palette.emptyTitleInk, .paragraphStyle: titlePara,
        ])
        combined.append(NSAttributedString(string: "\nOpen Frame Inspector to add a date, place or memory.", attributes: [
            .font: NSFont.systemFont(ofSize: AppStoreGraphics.clamp(short * 0.045, min: 8.5, max: 11.5), weight: .regular),
            .foregroundColor: palette.emptyCaptionInk, .paragraphStyle: captionPara,
        ]))

        let fs = CTFramesetterCreateWithAttributedString(combined)
        let drawH = min(bounds.height, ceil(CTFramesetterSuggestFrameSizeWithConstraints(fs, CFRange(location: 0, length: 0), nil, bounds.size, nil).height) + 4)
        drawTextFrame(fs, in: CGRect(x: bounds.minX, y: bounds.midY - drawH * 0.5, width: bounds.width, height: drawH), clipRect: bounds, ctx: ctx)
    }

    private static func drawTextFrame(_ fs: CTFramesetter, in rect: CGRect, clipRect: CGRect, ctx: CGContext) {
        let frame = CTFramesetterCreateFrame(fs, CFRange(location: 0, length: 0), CGPath(rect: rect, transform: nil), nil)
        ctx.saveGState(); ctx.clip(to: clipRect); ctx.textMatrix = .identity; CTFrameDraw(frame, ctx); ctx.restoreGState()
    }
}

// MARK: - 3D Photo Flip Animator

/// Drives 3D Y-flip (or Reduce Motion crossfade) between a photo's front image and back note card.
@MainActor
enum PhotoFlipAnimator {
    static let flipAnimationKey = "photoBackNoteFlip3D"
    static let fadeAnimationKey = "photoBackNoteFlipFade"
    static let perspectiveM34: CGFloat = -1.0 / 900.0
    static let firstHalfDuration: CFTimeInterval = 0.17
    static let secondHalfDuration: CFTimeInterval = 0.19
    static let reduceMotionFadeDuration: CFTimeInterval = 0.12

    private static var nextToken: UInt64 = 0
    private static var activeFlips: [ObjectIdentifier: (token: UInt64, baseTransform: CATransform3D)] = [:]

    static func performFlip(
        containerLayer: CALayer,
        midpointSwap: @escaping @MainActor () -> Void,
        reduceMotion: Bool = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    ) {
        let layerID = ObjectIdentifier(containerLayer)
        nextToken &+= 1
        let token = nextToken
        let baseTransform: CATransform3D = activeFlips[layerID]?.baseTransform ?? {
            var clean = containerLayer.transform; clean.m34 = 0; return clean
        }()

        if reduceMotion {
            activeFlips.removeValue(forKey: layerID)
            withoutActions {
                containerLayer.removeAnimation(forKey: flipAnimationKey)
                containerLayer.removeAnimation(forKey: fadeAnimationKey)
                containerLayer.transform = baseTransform
                midpointSwap()
            }
            let targetOpacity = containerLayer.opacity
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = Float(max(0, targetOpacity * 0.25))
            fade.toValue = targetOpacity
            fade.duration = reduceMotionFadeDuration
            fade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            fade.isRemovedOnCompletion = true
            containerLayer.add(fade, forKey: fadeAnimationKey)
            return
        }

        activeFlips[layerID] = (token, baseTransform)
        var perspective = baseTransform
        perspective.m34 = perspectiveM34

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        containerLayer.removeAnimation(forKey: fadeAnimationKey)
        containerLayer.removeAnimation(forKey: flipAnimationKey)
        containerLayer.transform = perspective
        CATransaction.setCompletionBlock { [weak containerLayer] in
            runOnMain {
                guard activeFlips[layerID]?.token == token else { return }
                guard let containerLayer else { activeFlips.removeValue(forKey: layerID); return }

                CATransaction.begin()
                CATransaction.setDisableActions(true)
                containerLayer.removeAnimation(forKey: flipAnimationKey)
                midpointSwap()
                containerLayer.transform = perspective
                CATransaction.setCompletionBlock { [weak containerLayer] in
                    runOnMain {
                        guard activeFlips[layerID]?.token == token else { return }
                        activeFlips.removeValue(forKey: layerID)
                        guard let containerLayer else { return }
                        withoutActions {
                            containerLayer.removeAnimation(forKey: flipAnimationKey)
                            containerLayer.transform = baseTransform
                        }
                    }
                }
                containerLayer.add(makeRotation(from: -.pi / 2, to: 0, duration: secondHalfDuration, timing: .easeOut, hold: false), forKey: flipAnimationKey)
                CATransaction.commit()
            }
        }
        containerLayer.add(makeRotation(from: 0, to: .pi / 2, duration: firstHalfDuration, timing: .easeIn, hold: true), forKey: flipAnimationKey)
        CATransaction.commit()
    }

    private static func withoutActions(_ body: () -> Void) {
        CATransaction.begin(); CATransaction.setDisableActions(true); body(); CATransaction.commit()
    }

    private static func makeRotation(from: CGFloat, to: CGFloat, duration: CFTimeInterval, timing: CAMediaTimingFunctionName, hold: Bool) -> CABasicAnimation {
        let anim = CABasicAnimation(keyPath: "transform.rotation.y")
        anim.fromValue = from; anim.toValue = to; anim.duration = duration
        anim.timingFunction = CAMediaTimingFunction(name: timing)
        anim.isRemovedOnCompletion = !hold
        if hold { anim.fillMode = .forwards }
        return anim
    }

    private nonisolated static func runOnMain(_ work: @escaping @MainActor () -> Void) {
        if Thread.isMainThread { MainActor.assumeIsolated(work) } else { Task { @MainActor in work() } }
    }
}
