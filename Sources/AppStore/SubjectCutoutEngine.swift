import AppKit
import CoreGraphics
import CoreImage
import QuartzCore
import Vision

// MARK: - Subject Cutout Result

struct SubjectCutoutResult: @unchecked Sendable {
    let cutoutImage, stickerImage, backgroundImage: NSImage
    let hasDetectedSubject: Bool
    /// Normalized subject bounds in bottom-left image coordinates (`0...1`), or `.zero` if undetected.
    let subjectBoundsNormalized: CGRect
}

// MARK: - Subject Cutout Engine

/// On-device Apple Vision subject segmentation, die-cut sticker renderer, and parallax
/// background synthesizer sharing `AppStoreGraphics` GPU context and color spaces.
actor SubjectCutoutEngine {
    static let shared = SubjectCutoutEngine()
    static let maxCacheEntries = 64
    static let minimumDimensionPixels = 32

    private struct CacheKey: Hashable {
        let filename, outlineHex: String
        let pixelWidth, pixelHeight, outlineWidthTenths: Int
        let outlineEnabled: Bool
    }

    private struct MaskCacheKey: Hashable {
        let filename: String
        let pixelWidth, pixelHeight: Int
    }

    private struct CachedMask {
        let mask: CGImage?
        let boundsNormalized: CGRect
    }

    private struct LRUCache<Key: Hashable, Value> {
        let capacity: Int
        private var storage: [Key: Value] = [:]
        private var order: [Key] = []

        var count: Int { storage.count }

        mutating func value(for key: Key) -> Value? {
            guard let hit = storage[key] else { return nil }
            touch(key)
            return hit
        }

        mutating func insert(_ value: Value, for key: Key) {
            touch(key)
            storage[key] = value
            while order.count > capacity { storage.removeValue(forKey: order.removeFirst()) }
        }

        mutating func removeAll() {
            storage.removeAll()
            order.removeAll()
        }

        private mutating func touch(_ key: Key) {
            if let idx = order.firstIndex(of: key) { order.remove(at: idx) }
            order.append(key)
        }
    }

    private var cache = LRUCache<CacheKey, SubjectCutoutResult>(capacity: maxCacheEntries)
    /// Bounded mask cache so outline color/width tweaks skip re-running Vision inference.
    private var maskCache = LRUCache<MaskCacheKey, CachedMask>(capacity: 16)

    var cachedEntryCount: Int { cache.count }
    var cachedMaskCount: Int { maskCache.count }

    func clearCache() {
        cache.removeAll()
        maskCache.removeAll()
    }

    // MARK: - Layer Extraction

    func extractLayers(from image: NSImage, filename: String, settings: SubjectEffectSettings) async -> SubjectCutoutResult {
        guard let cgImage = AppStoreGraphics.cgImage(from: image) ?? image.cgImage(forProposedRect: nil, context: nil, hints: nil),
              cgImage.width >= Self.minimumDimensionPixels, cgImage.height >= Self.minimumDimensionPixels else {
            return Self.fallbackResult(for: image)
        }

        let outlineWidth = AppStoreGraphics.clampFinite(settings.stickerOutlineWidth, min: 2, max: 14, fallback: 6)
        let key = CacheKey(
            filename: filename,
            outlineHex: settings.stickerOutlineColorHex.trimmingCharacters(in: .whitespacesAndNewlines).uppercased(),
            pixelWidth: cgImage.width,
            pixelHeight: cgImage.height,
            outlineWidthTenths: Int((outlineWidth * 10.0).rounded()),
            outlineEnabled: settings.stickerOutlineEnabled
        )
        if let cached = cache.value(for: key) { return cached }

        let maskKey = MaskCacheKey(filename: filename, pixelWidth: cgImage.width, pixelHeight: cgImage.height)
        let maskEntry: CachedMask
        if let existing = maskCache.value(for: maskKey) {
            maskEntry = existing
        } else {
            let detected = Self.generateForegroundMask(for: cgImage)
            maskEntry = CachedMask(mask: detected?.mask, boundsNormalized: detected?.boundsNormalized ?? .zero)
            maskCache.insert(maskEntry, for: maskKey)
        }

        guard let mask = maskEntry.mask else {
            let fallback = Self.fallbackResult(for: image)
            cache.insert(fallback, for: key)
            return fallback
        }

        let displaySize = (image.size.width > 0 && image.size.height > 0 && image.size.width.isFinite && image.size.height.isFinite)
            ? image.size : CGSize(width: cgImage.width, height: cgImage.height)
        let cutout = Self.renderCutoutImage(from: cgImage, mask: mask, displaySize: displaySize) ?? image
        let sticker = Self.renderStickerImage(from: cgImage, mask: mask, settings: settings, displaySize: displaySize) ?? cutout
        let background = Self.renderBackgroundImage(from: cgImage, mask: mask, displaySize: displaySize) ?? image

        let result = SubjectCutoutResult(
            cutoutImage: cutout,
            stickerImage: sticker,
            backgroundImage: background,
            hasDetectedSubject: true,
            subjectBoundsNormalized: maskEntry.boundsNormalized
        )
        cache.insert(result, for: key)
        return result
    }

    // MARK: - Deterministic Renderers

    nonisolated func renderStickerImage(from cgImage: CGImage, mask: CGImage, settings: SubjectEffectSettings) -> NSImage? {
        Self.renderStickerImage(from: cgImage, mask: mask, settings: settings)
    }

    nonisolated static func renderStickerImage(from cgImage: CGImage, mask: CGImage, settings: SubjectEffectSettings, displaySize: CGSize? = nil) -> NSImage? {
        guard cgImage.width > 0, cgImage.height > 0, mask.width > 0, mask.height > 0 else { return nil }
        let targetSize = displaySize ?? CGSize(width: cgImage.width, height: cgImage.height)
        let sourceCI = CIImage(cgImage: cgImage), extent = sourceCI.extent
        let maskGray = normalizedGrayscaleMask(from: mask, targetExtent: extent)
        let subjectAlpha = maskGray.applyingFilter("CIMaskToAlpha").cropped(to: extent)
        let clear = CIImage.clear.cropped(to: extent)
        let cutout = blendAlpha(sourceCI, over: clear, mask: subjectAlpha).cropped(to: extent)

        let scale = targetSize.width > 0 && targetSize.width.isFinite
            ? AppStoreGraphics.clampFinite(CGFloat(cgImage.width) / targetSize.width, min: 0.5, max: 3.0, fallback: 1.0) : 1.0
        let outlineWidth = AppStoreGraphics.clampFinite(settings.stickerOutlineWidth, min: 2, max: 14, fallback: 6)

        let body, shadowMask: CIImage
        if settings.stickerOutlineEnabled {
            let radiusPx = outlineWidth * scale
            let dilatedGray = radiusPx > 0.25
                ? maskGray.composited(over: CIImage(color: .black)).applyingFilter("CIMorphologyMaximum", parameters: [kCIInputRadiusKey: radiusPx]).cropped(to: extent)
                : maskGray
            let dilatedAlpha = dilatedGray.applyingFilter("CIMaskToAlpha").cropped(to: extent)
            let c = (NSColor.fromHex(settings.stickerOutlineColorHex) ?? .white).usingColorSpace(.sRGB) ?? NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
            let fill = CIImage(color: CIColor(red: c.redComponent, green: c.greenComponent, blue: c.blueComponent, alpha: 1)).cropped(to: extent)
            body = cutout.composited(over: blendAlpha(fill, over: clear, mask: dilatedAlpha).cropped(to: extent)).cropped(to: extent)
            shadowMask = dilatedAlpha
        } else {
            (body, shadowMask) = (cutout, subjectAlpha)
        }

        let blur = min(10.0 * scale, max(1.8, min(extent.width, extent.height) * 0.022))
        let zero = CIVector(x: 0, y: 0, z: 0, w: 0)
        let shadow = colorMatrix(shadowMask, r: zero, g: zero, b: zero, a: CIVector(x: 0, y: 0, z: 0, w: 0.32))
            .applyingGaussianBlur(sigma: Double(blur))
            .transformed(by: CGAffineTransform(translationX: 0, y: -blur * 0.65))
            .cropped(to: extent)
        return renderNSImage(body.composited(over: shadow).cropped(to: extent), extent: extent, displaySize: targetSize)
    }

    nonisolated static func renderCutoutImage(from cgImage: CGImage, mask: CGImage, displaySize: CGSize? = nil) -> NSImage? {
        guard cgImage.width > 0, cgImage.height > 0, mask.width > 0, mask.height > 0 else { return nil }
        let src = CIImage(cgImage: cgImage), ext = src.extent
        let alpha = normalizedGrayscaleMask(from: mask, targetExtent: ext).applyingFilter("CIMaskToAlpha").cropped(to: ext)
        return renderNSImage(blendAlpha(src, over: CIImage.clear.cropped(to: ext), mask: alpha).cropped(to: ext), extent: ext, displaySize: displaySize ?? CGSize(width: cgImage.width, height: cgImage.height))
    }

    /// Synthesizes an opaque softly filled background behind the subject silhouette so
    /// 3D parallax shifts never expose harsh seams or double edges.
    nonisolated static func renderBackgroundImage(from cgImage: CGImage, mask: CGImage, displaySize: CGSize? = nil) -> NSImage? {
        guard cgImage.width > 0, cgImage.height > 0, mask.width > 0, mask.height > 0 else { return nil }
        let src = CIImage(cgImage: cgImage), ext = src.extent, minDim = min(ext.width, ext.height)
        let bgAlpha = normalizedGrayscaleMask(from: mask, targetExtent: ext)
            .applyingFilter("CIColorInvert").cropped(to: ext)
            .applyingFilter("CIMaskToAlpha").cropped(to: ext)

        let expand = CGAffineTransform(translationX: ext.midX, y: ext.midY).scaledBy(x: 1.06, y: 1.06).translatedBy(x: -ext.midX, y: -ext.midY)
        let expandedBase = src.clampedToExtent().transformed(by: expand)
            .applyingGaussianBlur(sigma: Double(AppStoreGraphics.clamp(minDim * 0.025, min: 4, max: 18))).cropped(to: ext)

        let bgOnly = blendAlpha(src, over: CIImage.clear.cropped(to: ext), mask: bgAlpha).cropped(to: ext)
        let blurredBg = bgOnly.applyingGaussianBlur(sigma: Double(AppStoreGraphics.clamp(minDim * 0.035, min: 6, max: 24))).cropped(to: ext)
        let holeFill = colorMatrix(
            blurredBg.unpremultiplyingAlpha(),
            r: CIVector(x: 1, y: 0, z: 0, w: 0),
            g: CIVector(x: 0, y: 1, z: 0, w: 0),
            b: CIVector(x: 0, y: 0, z: 1, w: 0),
            a: CIVector(x: 0, y: 0, z: 0, w: 4)
        )
            .applyingFilter("CIColorClamp", parameters: ["inputMinComponents": CIVector(x: 0, y: 0, z: 0, w: 0), "inputMaxComponents": CIVector(x: 1, y: 1, z: 1, w: 1)])
            .premultiplyingAlpha().cropped(to: ext)

        let finalBG = bgOnly.composited(over: holeFill).composited(over: expandedBase).cropped(to: ext)
            .clampedToExtent()
            .applyingGaussianBlur(sigma: Double(AppStoreGraphics.clamp(minDim * 0.005, min: 1.2, max: 4.0)))
            .cropped(to: ext)
        return renderNSImage(finalBG, extent: ext, displaySize: displaySize ?? CGSize(width: cgImage.width, height: cgImage.height))
    }

    // MARK: - Vision Foreground Segmentation

    private static func generateForegroundMask(for cgImage: CGImage) -> (mask: CGImage, boundsNormalized: CGRect)? {
        let handler = VNImageRequestHandler(cgImage: cgImage, orientation: .up, options: [:])
        let request = VNGenerateForegroundInstanceMaskRequest()
        guard (try? handler.perform([request])) != nil,
              let obs = request.results?.first, !obs.allInstances.isEmpty,
              let buffer = try? obs.generateScaledMaskForImage(forInstances: obs.allInstances, from: handler) else {
            return nil
        }

        let target = CGRect(x: 0, y: 0, width: cgImage.width, height: cgImage.height)
        guard let maskCG = AppStoreGraphics.ciContext.createCGImage(
            alignToExtent(CIImage(cvPixelBuffer: buffer), target: target),
            from: target,
            format: .L8,
            colorSpace: AppStoreGraphics.grayColorSpace
        ), let stats = analyzeMaskCoverage(maskCG), stats.coverage >= 0.002, !stats.boundsNormalized.isEmpty else {
            return nil
        }
        return (maskCG, stats.boundsNormalized)
    }

    /// Computes normalized bottom-left subject bounds and coverage ratio on a grayscale or alpha mask.
    nonisolated static func analyzeMaskCoverage(_ mask: CGImage, threshold: UInt8 = 32) -> (coverage: CGFloat, boundsNormalized: CGRect)? {
        guard mask.width > 0, mask.height > 0 else { return nil }
        let scanW = min(mask.width, 256), scanH = min(mask.height, 256)
        let usesAlpha = maskUsesAlphaChannel(mask)
        let step = usesAlpha ? 4 : 1, bpr = scanW * step
        var buffer = [UInt8](repeating: 0, count: bpr * scanH)

        guard let ctx = CGContext(
            data: &buffer, width: scanW, height: scanH, bitsPerComponent: 8, bytesPerRow: bpr,
            space: usesAlpha ? AppStoreGraphics.sRGBColorSpace : AppStoreGraphics.grayColorSpace,
            bitmapInfo: (usesAlpha ? CGImageAlphaInfo.premultipliedLast : .none).rawValue
        ) else { return nil }
        ctx.interpolationQuality = .low
        ctx.draw(mask, in: CGRect(x: 0, y: 0, width: scanW, height: scanH))

        var minC = scanW, maxC = -1, minR = scanH, maxR = -1, active = 0
        let ch = usesAlpha ? 3 : 0
        for r in 0..<scanH {
            let rowStart = r * bpr
            for c in 0..<scanW where buffer[rowStart + c * step + ch] >= threshold {
                active += 1
                minC = min(minC, c)
                maxC = max(maxC, c)
                minR = min(minR, r)
                maxR = max(maxR, r)
            }
        }
        guard active > 0, maxC >= minC, maxR >= minR else { return (0, .zero) }
        let w = CGFloat(scanW), h = CGFloat(scanH)
        let bounds = CGRect(
            x: AppStoreGraphics.clamp(CGFloat(minC) / w, min: 0, max: 1),
            y: AppStoreGraphics.clamp(CGFloat(scanH - 1 - maxR) / h, min: 0, max: 1),
            width: AppStoreGraphics.clamp(CGFloat(maxC - minC + 1) / w, min: 0, max: 1),
            height: AppStoreGraphics.clamp(CGFloat(maxR - minR + 1) / h, min: 0, max: 1)
        )
        return (CGFloat(active) / (w * h), bounds)
    }

    // MARK: - Core Image Helpers

    private nonisolated static func normalizedGrayscaleMask(from mask: CGImage, targetExtent: CGRect) -> CIImage {
        let raw = CIImage(cgImage: mask), src = raw.extent
        guard src.width > 0, src.height > 0, src.width.isFinite, src.height.isFinite else {
            return CIImage(color: .black).cropped(to: targetExtent)
        }
        let rgb = maskUsesAlphaChannel(mask) ? CIVector(x: 0, y: 0, z: 0, w: 1) : CIVector(x: 0.2126, y: 0.7152, z: 0.0722, w: 0)
        // Non-zero bias makes CIColorMatrix infinite; crop back before scaling.
        let gray = colorMatrix(raw, r: rgb, g: rgb, b: rgb, a: CIVector(x: 0, y: 0, z: 0, w: 0), bias: CIVector(x: 0, y: 0, z: 0, w: 1)).cropped(to: src)
        return alignToExtent(gray, target: targetExtent)
    }

    private nonisolated static func alignToExtent(_ image: CIImage, target: CGRect) -> CIImage {
        let src = image.extent
        guard src.width > 0, src.height > 0, src != target else { return image.cropped(to: target) }
        return image
            .transformed(by: CGAffineTransform(translationX: -src.origin.x, y: -src.origin.y))
            .transformed(by: CGAffineTransform(scaleX: target.width / src.width, y: target.height / src.height))
            .transformed(by: CGAffineTransform(translationX: target.origin.x, y: target.origin.y))
            .cropped(to: target)
    }

    private nonisolated static func maskUsesAlphaChannel(_ mask: CGImage) -> Bool {
        switch mask.alphaInfo {
        case .none, .noneSkipLast, .noneSkipFirst: return false
        case .alphaOnly: return true
        case .premultipliedLast, .premultipliedFirst, .last, .first:
            let n = 32
            var px = [UInt8](repeating: 0, count: n * n * 4)
            guard let ctx = CGContext(data: &px, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4, space: AppStoreGraphics.sRGBColorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.interpolationQuality = .low
            ctx.draw(mask, in: CGRect(x: 0, y: 0, width: n, height: n))
            return stride(from: 3, to: px.count, by: 4).contains { px[$0] < 250 }
        @unknown default: return false
        }
    }

    private nonisolated static func blendAlpha(_ fg: CIImage, over bg: CIImage, mask: CIImage) -> CIImage {
        fg.applyingFilter("CIBlendWithAlphaMask", parameters: [kCIInputBackgroundImageKey: bg, kCIInputMaskImageKey: mask])
    }

    private nonisolated static func colorMatrix(_ img: CIImage, r: CIVector, g: CIVector, b: CIVector, a: CIVector, bias: CIVector = CIVector(x: 0, y: 0, z: 0, w: 0)) -> CIImage {
        img.applyingFilter("CIColorMatrix", parameters: ["inputRVector": r, "inputGVector": g, "inputBVector": b, "inputAVector": a, "inputBiasVector": bias])
    }

    private nonisolated static func renderNSImage(_ image: CIImage, extent: CGRect, displaySize: CGSize) -> NSImage? {
        guard let cg = AppStoreGraphics.ciContext.createCGImage(image, from: extent, format: .RGBA8, colorSpace: AppStoreGraphics.sRGBColorSpace) else { return nil }
        return NSImage(cgImage: cg, size: displaySize)
    }

    private nonisolated static func fallbackResult(for image: NSImage) -> SubjectCutoutResult {
        SubjectCutoutResult(cutoutImage: image, stickerImage: image, backgroundImage: image, hasDetectedSubject: false, subjectBoundsNormalized: .zero)
    }
}

// MARK: - 3D Depth Parallax Overlay Controller

/// Two-layer perspective parallax scene (`m34 = -1/900`), driven solely by
/// `DesktopPointerMonitor.shared` events (zero idle timers) and snapping to `.identity` under Reduce Motion.
@MainActor
final class SubjectParallaxOverlayController {
    nonisolated static let perspectiveM34: CGFloat = -1.0 / 900.0
    nonisolated static let maxForegroundShift: CGFloat = 9.0
    nonisolated static let maxBackgroundShift: CGFloat = 4.0
    nonisolated static let maxTiltDegrees: CGFloat = 3.5

    let containerLayer = CALayer()
    let backgroundLayer = CALayer()
    let foregroundLayer = CALayer()

    var reduceMotionOverride: Bool? { didSet { handleReduceMotionChange() } }
    var windowFrameProvider: (() -> NSRect?)?

    private weak var hostView: NSView?
    private var pointerObserverID: UUID?
    private var reduceMotionObserver: NSObjectProtocol?

    private(set) var parallaxStrength: CGFloat = 1.0
    private(set) var currentFrame: CGRect = .zero

    var isAttached: Bool { containerLayer.superlayer != nil }
    var isTrackingPointer: Bool { pointerObserverID != nil }
    var effectiveReduceMotion: Bool { reduceMotionOverride ?? NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    init() {
        containerLayer.masksToBounds = true
        backgroundLayer.contentsGravity = .resizeAspectFill
        backgroundLayer.zPosition = 0
        foregroundLayer.contentsGravity = .resizeAspect
        foregroundLayer.zPosition = 12
        containerLayer.addSublayer(backgroundLayer)
        containerLayer.addSublayer(foregroundLayer)
    }

    // MARK: - Lifecycle

    func attach(to hostView: NSView, backgroundImage: NSImage, foregroundImage: NSImage, frame: NSRect? = nil, strength: CGFloat = 1.0) {
        hostView.wantsLayer = true
        guard let targetLayer = hostView.layer else { return }
        self.hostView = hostView
        attach(to: targetLayer, backgroundImage: backgroundImage, foregroundImage: foregroundImage, frame: frame ?? hostView.bounds, strength: strength)
    }

    func attach(to parentLayer: CALayer, backgroundImage: NSImage, foregroundImage: NSImage, frame: CGRect, strength: CGFloat = 1.0) {
        if containerLayer.superlayer !== parentLayer {
            containerLayer.removeFromSuperlayer()
            parentLayer.addSublayer(containerLayer)
        }
        if backgroundLayer.superlayer !== containerLayer { containerLayer.addSublayer(backgroundLayer) }
        if foregroundLayer.superlayer !== containerLayer { containerLayer.addSublayer(foregroundLayer) }
        update(backgroundImage: backgroundImage, foregroundImage: foregroundImage, frame: frame, strength: strength)
        updateSubscriptions()
    }

    func update(backgroundImage: NSImage, foregroundImage: NSImage, frame: CGRect, strength: CGFloat = 1.0) {
        parallaxStrength = AppStoreGraphics.clampFinite(strength, min: 0.25, max: 1.5, fallback: 1.0)
        currentFrame = frame
        let scale = hostWindow()?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        let reduced = effectiveReduceMotion

        withoutImplicitActions {
            containerLayer.frame = frame
            containerLayer.contentsScale = scale
            backgroundLayer.contentsScale = scale
            backgroundLayer.contents = AppStoreGraphics.cgImage(from: backgroundImage) ?? backgroundImage
            foregroundLayer.contentsScale = scale
            foregroundLayer.contents = AppStoreGraphics.cgImage(from: foregroundImage) ?? foregroundImage
            layoutSublayers(for: containerLayer.bounds, reduceMotion: reduced)
            if reduced {
                applyIdentityTransforms()
            } else {
                containerLayer.sublayerTransform = Self.perspectiveTransform()
                backgroundLayer.transform = CATransform3DIdentity
                foregroundLayer.transform = CATransform3DIdentity
            }
        }
    }

    func updateFrame(_ frame: CGRect) {
        currentFrame = frame
        withoutImplicitActions {
            containerLayer.frame = frame
            layoutSublayers(for: containerLayer.bounds, reduceMotion: effectiveReduceMotion)
        }
    }

    func detach() {
        withoutImplicitActions {
            applyIdentityTransforms()
            for layer in [containerLayer, backgroundLayer, foregroundLayer] { layer.removeAllAnimations() }
            backgroundLayer.contents = nil
            foregroundLayer.contents = nil
            backgroundLayer.removeFromSuperlayer()
            foregroundLayer.removeFromSuperlayer()
            containerLayer.removeFromSuperlayer()
        }
        hostView = nil
        currentFrame = .zero
        updateSubscriptions()
    }

    // MARK: - Pointer Reaction & Pure Math

    func updateParallax(forScreenPoint screenPoint: NSPoint, windowFrame explicitWindowFrame: NSRect? = nil) {
        guard isAttached else { return }
        if effectiveReduceMotion {
            snapToIdentityImmediately()
            return
        }
        guard let windowFrame = explicitWindowFrame ?? windowFrameProvider?() ?? hostWindow()?.frame else { return }

        let offsets = Self.parallaxOffsets(pointerInScreen: screenPoint, windowFrame: windowFrame, strength: parallaxStrength, reduceMotion: false)
        var tilt = CATransform3DIdentity
        if offsets.tiltX != 0 { tilt = CATransform3DRotate(tilt, offsets.tiltX * .pi / 180.0, 1, 0, 0) }
        if offsets.tiltY != 0 { tilt = CATransform3DRotate(tilt, offsets.tiltY * .pi / 180.0, 0, 1, 0) }

        withoutImplicitActions {
            layoutSublayers(for: containerLayer.bounds, reduceMotion: false)
            containerLayer.sublayerTransform = Self.perspectiveTransform()
            backgroundLayer.transform = CATransform3DTranslate(tilt, offsets.background.x, offsets.background.y, 0)
            foregroundLayer.transform = CATransform3DTranslate(tilt, offsets.foreground.x, offsets.foreground.y, 0)
        }
    }

    func snapToIdentityImmediately() {
        withoutImplicitActions {
            layoutSublayers(for: containerLayer.bounds, reduceMotion: true)
            applyIdentityTransforms()
        }
    }

    /// Computes bounded 3D depth parallax offsets and tilt angles (strictly zero under Reduce Motion).
    nonisolated static func parallaxOffsets(
        pointerInScreen: NSPoint,
        windowFrame: NSRect,
        strength: CGFloat,
        reduceMotion: Bool
    ) -> (foreground: CGPoint, background: CGPoint, tiltX: CGFloat, tiltY: CGFloat) {
        guard !reduceMotion,
              pointerInScreen.x.isFinite, pointerInScreen.y.isFinite,
              windowFrame.origin.x.isFinite, windowFrame.origin.y.isFinite,
              windowFrame.width.isFinite, windowFrame.height.isFinite,
              windowFrame.width > 0, windowFrame.height > 0 else { return (.zero, .zero, 0, 0) }

        let s = AppStoreGraphics.clampFinite(strength, min: 0, max: 1.5, fallback: 1.0)
        guard s > 0 else { return (.zero, .zero, 0, 0) }

        let nx = CGFloat(tanh(Double((pointerInScreen.x - windowFrame.midX) / max(240.0, windowFrame.width * 1.25))))
        let ny = CGFloat(tanh(Double((pointerInScreen.y - windowFrame.midY) / max(240.0, windowFrame.height * 1.25))))
        let fg = maxForegroundShift * s, bg = maxBackgroundShift * s, tilt = min(maxTiltDegrees, maxTiltDegrees * s)
        return (CGPoint(x: nx * fg, y: ny * fg), CGPoint(x: -nx * bg, y: -ny * bg), -ny * tilt, nx * tilt)
    }

    // MARK: - Private Helpers

    private func updateSubscriptions() {
        if isAttached && reduceMotionObserver == nil {
            reduceMotionObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in Task { @MainActor [weak self] in self?.handleReduceMotionChange() } }
        } else if !isAttached, let obs = reduceMotionObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
            reduceMotionObserver = nil
        }

        let shouldTrack = isAttached && !effectiveReduceMotion
        if shouldTrack && pointerObserverID == nil {
            pointerObserverID = DesktopPointerMonitor.shared.addObserver(includeDragEvents: false) { [weak self] pt in
                self?.updateParallax(forScreenPoint: pt)
            }
        } else if !shouldTrack, let id = pointerObserverID {
            DesktopPointerMonitor.shared.removeObserver(id)
            pointerObserverID = nil
        }
    }

    private func handleReduceMotionChange() {
        updateSubscriptions()
        if effectiveReduceMotion { snapToIdentityImmediately() }
    }

    private func layoutSublayers(for bounds: CGRect, reduceMotion: Bool) {
        foregroundLayer.frame = bounds
        guard !reduceMotion, bounds.width > 0, bounds.height > 0 else {
            backgroundLayer.frame = bounds
            return
        }
        let margin = Self.maxBackgroundShift * parallaxStrength + 2.0
        let overscan = max((bounds.width + margin * 2) / bounds.width, (bounds.height + margin * 2) / bounds.height)
        let w = bounds.width * overscan, h = bounds.height * overscan
        backgroundLayer.frame = CGRect(x: bounds.midX - w * 0.5, y: bounds.midY - h * 0.5, width: w, height: h)
    }

    private func applyIdentityTransforms() {
        containerLayer.sublayerTransform = CATransform3DIdentity
        backgroundLayer.transform = CATransform3DIdentity
        foregroundLayer.transform = CATransform3DIdentity
    }

    private func withoutImplicitActions(_ body: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        body()
        CATransaction.commit()
    }

    private nonisolated static func perspectiveTransform() -> CATransform3D {
        var t = CATransform3DIdentity
        t.m34 = perspectiveM34
        return t
    }

    private func hostWindow() -> NSWindow? {
        if let window = hostView?.window { return window }
        var cursor: CALayer? = containerLayer
        while let layer = cursor {
            if let view = layer.delegate as? NSView, let window = view.window { return window }
            cursor = layer.superlayer
        }
        return nil
    }
}
