import AppKit
import CoreGraphics
import CoreImage
import QuartzCore
import Vision

// MARK: - Subject Cutout Result

/// Layered on-device cutout output produced by `SubjectCutoutEngine`.
struct SubjectCutoutResult: @unchecked Sendable {
    /// Subject isolated on a transparent canvas.
    let cutoutImage: NSImage
    /// Die-cut sticker version with optional dilated border and soft silhouette drop shadow.
    let stickerImage: NSImage
    /// Softly filled background layer suitable for 3D depth parallax behind `cutoutImage`.
    let backgroundImage: NSImage
    /// `true` when Apple Vision segmented at least one foreground subject instance.
    let hasDetectedSubject: Bool
    /// Normalized subject bounding box in bottom-left image coordinates (`0...1`), or `.zero`
    /// when no foreground subject was detected.
    let subjectBoundsNormalized: CGRect
}

// MARK: - Subject Cutout Engine

/// On-device Apple Vision subject segmentation, die-cut sticker renderer, and parallax
/// background synthesizer for Arras Pro (App Store edition, macOS 14+).
actor SubjectCutoutEngine {
    static let shared = SubjectCutoutEngine()

    static let maxCacheEntries = 64
    static let minimumDimensionPixels = 32

    private static let ciContext = CIContext(options: [.cacheIntermediates: false])
    private static let sRGBColorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    private static let grayColorSpace = CGColorSpaceCreateDeviceGray()

    private struct CacheKey: Hashable {
        let filename: String
        let pixelWidth: Int
        let pixelHeight: Int
        let outlineEnabled: Bool
        let outlineHex: String
        let outlineWidthTenths: Int
    }

    private struct MaskCacheKey: Hashable {
        let filename: String
        let pixelWidth: Int
        let pixelHeight: Int
    }

    private struct CachedMaskEntry {
        let mask: CGImage?
        let boundsNormalized: CGRect
    }

    private var cache: [CacheKey: SubjectCutoutResult] = [:]
    private var accessOrder: [CacheKey] = []

    /// Secondary bounded mask cache so adjusting sticker outline colour or width does not
    /// re-run Vision inference on the same image.
    private var maskCache: [MaskCacheKey: CachedMaskEntry] = [:]
    private var maskAccessOrder: [MaskCacheKey] = []
    private let maxMaskCacheEntries = 16

    var cachedEntryCount: Int {
        cache.count
    }

    func clearCache() {
        cache.removeAll()
        accessOrder.removeAll()
        maskCache.removeAll()
        maskAccessOrder.removeAll()
    }

    // MARK: - Layer Extraction

    func extractLayers(
        from image: NSImage,
        filename: String,
        settings: SubjectEffectSettings
    ) async -> SubjectCutoutResult {
        guard let cgImage = Self.extractCGImage(from: image),
              cgImage.width >= Self.minimumDimensionPixels,
              cgImage.height >= Self.minimumDimensionPixels else {
            return Self.fallbackResult(for: image)
        }

        let key = Self.makeCacheKey(
            filename: filename,
            pixelWidth: cgImage.width,
            pixelHeight: cgImage.height,
            settings: settings
        )
        if let cached = cache[key] {
            touchCacheKey(key)
            return cached
        }

        let maskKey = MaskCacheKey(
            filename: filename,
            pixelWidth: cgImage.width,
            pixelHeight: cgImage.height
        )
        let maskEntry: CachedMaskEntry
        if let existingMask = maskCache[maskKey] {
            touchMaskCacheKey(maskKey)
            maskEntry = existingMask
        } else {
            let detected = Self.generateForegroundMask(for: cgImage)
            maskEntry = CachedMaskEntry(
                mask: detected?.mask,
                boundsNormalized: detected?.boundsNormalized ?? .zero
            )
            storeMask(maskEntry, for: maskKey)
        }

        guard let mask = maskEntry.mask else {
            let fallback = Self.fallbackResult(for: image)
            store(fallback, for: key)
            return fallback
        }

        let displaySize = Self.resolvedDisplaySize(for: image, cgImage: cgImage)
        let cutout = Self.renderCutoutImage(from: cgImage, mask: mask, displaySize: displaySize) ?? image
        let sticker = Self.renderStickerImage(
            from: cgImage,
            mask: mask,
            settings: settings,
            displaySize: displaySize
        ) ?? cutout
        let background = Self.renderBackgroundImage(
            from: cgImage,
            mask: mask,
            displaySize: displaySize
        ) ?? image

        let result = SubjectCutoutResult(
            cutoutImage: cutout,
            stickerImage: sticker,
            backgroundImage: background,
            hasDetectedSubject: true,
            subjectBoundsNormalized: maskEntry.boundsNormalized
        )
        store(result, for: key)
        return result
    }

    // MARK: - Deterministic Renderers

    /// Pure, deterministic die-cut sticker renderer testable directly with synthetic masks.
    nonisolated func renderStickerImage(
        from cgImage: CGImage,
        mask: CGImage,
        settings: SubjectEffectSettings
    ) -> NSImage? {
        Self.renderStickerImage(from: cgImage, mask: mask, settings: settings)
    }

    /// Pure, deterministic die-cut sticker renderer testable directly with synthetic masks.
    nonisolated static func renderStickerImage(
        from cgImage: CGImage,
        mask: CGImage,
        settings: SubjectEffectSettings
    ) -> NSImage? {
        let pixelSize = CGSize(width: cgImage.width, height: cgImage.height)
        return renderStickerImage(
            from: cgImage,
            mask: mask,
            settings: settings,
            displaySize: pixelSize
        )
    }

    nonisolated static func renderStickerImage(
        from cgImage: CGImage,
        mask: CGImage,
        settings: SubjectEffectSettings,
        displaySize: CGSize
    ) -> NSImage? {
        guard cgImage.width > 0, cgImage.height > 0,
              mask.width > 0, mask.height > 0 else {
            return nil
        }

        let sourceCI = CIImage(cgImage: cgImage)
        let extent = sourceCI.extent
        let maskGrayCI = normalizedGrayscaleMask(from: mask, targetExtent: extent)
        guard let subjectAlphaMask = maskToAlpha(maskGrayCI)?.cropped(to: extent) else {
            return nil
        }

        let clearCanvas = CIImage.clear.cropped(to: extent)
        let cutoutCI = blendWithAlphaMask(
            foreground: sourceCI,
            background: clearCanvas,
            mask: subjectAlphaMask
        ).cropped(to: extent)

        let scale = resolvedBackingScale(pixelWidth: cgImage.width, displayWidth: displaySize.width)
        let clampedOutlineWidth = min(14, max(2, settings.stickerOutlineWidth.isFinite ? settings.stickerOutlineWidth : 6))

        let bodyCI: CIImage
        let shadowSourceAlphaMask: CIImage

        if settings.stickerOutlineEnabled {
            let outlineRadiusPx = clampedOutlineWidth * scale
            let dilatedGray = dilateGrayscaleMask(maskGrayCI, radius: outlineRadiusPx, extent: extent)
            let dilatedAlphaMask = (maskToAlpha(dilatedGray) ?? subjectAlphaMask).cropped(to: extent)

            let outlineColor = (NSColor.fromHex(settings.stickerOutlineColorHex) ?? .white)
                .usingColorSpace(.sRGB) ?? NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
            let outlineFill = CIImage(
                color: CIColor(
                    red: outlineColor.redComponent,
                    green: outlineColor.greenComponent,
                    blue: outlineColor.blueComponent,
                    alpha: 1.0
                )
            ).cropped(to: extent)

            let outlineLayer = blendWithAlphaMask(
                foreground: outlineFill,
                background: clearCanvas,
                mask: dilatedAlphaMask
            ).cropped(to: extent)

            bodyCI = cutoutCI.composited(over: outlineLayer).cropped(to: extent)
            shadowSourceAlphaMask = dilatedAlphaMask
        } else {
            bodyCI = cutoutCI
            shadowSourceAlphaMask = subjectAlphaMask
        }

        let minDim = min(extent.width, extent.height)
        let shadowBlurPx = min(10.0 * scale, max(1.8, minDim * 0.022))
        let shadowOffsetY = shadowBlurPx * 0.65

        let finalCI: CIImage
        if let shadowLayer = makeSilhouetteDropShadow(
            fromAlphaMask: shadowSourceAlphaMask,
            blurRadius: shadowBlurPx,
            offset: CGSize(width: 0, height: -shadowOffsetY),
            opacity: 0.32,
            extent: extent
        ) {
            finalCI = bodyCI.composited(over: shadowLayer).cropped(to: extent)
        } else {
            finalCI = bodyCI
        }

        guard let outputCG = ciContext.createCGImage(
            finalCI,
            from: extent,
            format: .RGBA8,
            colorSpace: sRGBColorSpace
        ) else {
            return nil
        }
        return NSImage(cgImage: outputCG, size: displaySize)
    }

    /// Isolates the foreground subject onto a transparent canvas.
    nonisolated static func renderCutoutImage(
        from cgImage: CGImage,
        mask: CGImage,
        displaySize: CGSize? = nil
    ) -> NSImage? {
        guard cgImage.width > 0, cgImage.height > 0,
              mask.width > 0, mask.height > 0 else {
            return nil
        }

        let sourceCI = CIImage(cgImage: cgImage)
        let extent = sourceCI.extent
        let maskGrayCI = normalizedGrayscaleMask(from: mask, targetExtent: extent)
        guard let alphaMask = maskToAlpha(maskGrayCI)?.cropped(to: extent) else {
            return nil
        }

        let cutoutCI = blendWithAlphaMask(
            foreground: sourceCI,
            background: CIImage.clear.cropped(to: extent),
            mask: alphaMask
        ).cropped(to: extent)

        guard let outputCG = ciContext.createCGImage(
            cutoutCI,
            from: extent,
            format: .RGBA8,
            colorSpace: sRGBColorSpace
        ) else {
            return nil
        }
        let size = displaySize ?? CGSize(width: cgImage.width, height: cgImage.height)
        return NSImage(cgImage: outputCG, size: size)
    }

    /// Synthesizes a softly filled parallax background layer (gentle Gaussian blur + slight
    /// 1.06x edge-expanded fill behind the subject mask) so foreground shifts up to ±10pt
    /// never expose harsh seams or double edges.
    nonisolated static func renderBackgroundImage(
        from cgImage: CGImage,
        mask: CGImage,
        displaySize: CGSize? = nil
    ) -> NSImage? {
        guard cgImage.width > 0, cgImage.height > 0,
              mask.width > 0, mask.height > 0 else {
            return nil
        }

        let sourceCI = CIImage(cgImage: cgImage)
        let extent = sourceCI.extent
        let minDim = min(extent.width, extent.height)

        let maskGrayCI = normalizedGrayscaleMask(from: mask, targetExtent: extent)
        let invertedMaskGray = invertGrayscaleMask(maskGrayCI, extent: extent)
        guard let bgAlphaMask = maskToAlpha(invertedMaskGray)?.cropped(to: extent) else {
            return nil
        }

        // 1. Edge-expanded 1.06x softly blurred base fill guarantees opaque coverage everywhere.
        let centerX = extent.midX
        let centerY = extent.midY
        let expandScale: CGFloat = 1.06
        let expandTransform = CGAffineTransform(translationX: centerX, y: centerY)
            .scaledBy(x: expandScale, y: expandScale)
            .translatedBy(x: -centerX, y: -centerY)
        let baseBlurSigma = min(18.0, max(4.0, minDim * 0.025))
        let expandedBase = sourceCI
            .clampedToExtent()
            .transformed(by: expandTransform)
            .applyingGaussianBlur(sigma: Double(baseBlurSigma))
            .cropped(to: extent)

        // 2. Bleed true background colours smoothly inward behind the subject silhouette using
        // normalized Gaussian convolution so parallax shifts do not reveal a dark/doubled rim.
        let bgOnly = blendWithAlphaMask(
            foreground: sourceCI,
            background: CIImage.clear.cropped(to: extent),
            mask: bgAlphaMask
        ).cropped(to: extent)

        let bleedSigma = min(24.0, max(6.0, minDim * 0.035))
        let blurredBg = bgOnly
            .applyingGaussianBlur(sigma: Double(bleedSigma))
            .cropped(to: extent)
        let inpaintedHole = boostAlpha(
            blurredBg.unpremultiplyingAlpha(),
            multiplier: 4.0
        )
            .premultiplyingAlpha()
            .cropped(to: extent)

        // 3. Re-composite the gently blurred background scene over the filled silhouette hole.
        let combined = bgOnly
            .composited(over: inpaintedHole)
            .composited(over: expandedBase)
            .cropped(to: extent)

        let gentleDOF = min(4.0, max(1.2, minDim * 0.005))
        let finalBG = combined
            .clampedToExtent()
            .applyingGaussianBlur(sigma: Double(gentleDOF))
            .cropped(to: extent)

        guard let outputCG = ciContext.createCGImage(
            finalBG,
            from: extent,
            format: .RGBA8,
            colorSpace: sRGBColorSpace
        ) else {
            return nil
        }
        let size = displaySize ?? CGSize(width: cgImage.width, height: cgImage.height)
        return NSImage(cgImage: outputCG, size: size)
    }

    // MARK: - Vision Foreground Segmentation

    private static func generateForegroundMask(
        for cgImage: CGImage
    ) -> (mask: CGImage, boundsNormalized: CGRect)? {
        let handler = VNImageRequestHandler(cgImage: cgImage, orientation: .up, options: [:])
        let request = VNGenerateForegroundInstanceMaskRequest()

        do {
            try handler.perform([request])
        } catch {
            return nil
        }

        guard let observation = request.results?.first else {
            return nil
        }
        let instances = observation.allInstances
        guard !instances.isEmpty else {
            return nil
        }

        let maskBuffer: CVPixelBuffer
        do {
            maskBuffer = try observation.generateScaledMaskForImage(forInstances: instances, from: handler)
        } catch {
            return nil
        }

        let maskCI = CIImage(cvPixelBuffer: maskBuffer)
        let targetExtent = CGRect(x: 0, y: 0, width: cgImage.width, height: cgImage.height)
        let scaledMaskCI: CIImage
        if maskCI.extent.width > 0, maskCI.extent.height > 0,
           maskCI.extent.size != targetExtent.size {
            let sx = targetExtent.width / maskCI.extent.width
            let sy = targetExtent.height / maskCI.extent.height
            scaledMaskCI = maskCI
                .transformed(by: CGAffineTransform(translationX: -maskCI.extent.origin.x, y: -maskCI.extent.origin.y))
                .transformed(by: CGAffineTransform(scaleX: sx, y: sy))
                .cropped(to: targetExtent)
        } else {
            scaledMaskCI = maskCI.cropped(to: targetExtent)
        }

        guard let maskCG = ciContext.createCGImage(
            scaledMaskCI,
            from: targetExtent,
            format: .L8,
            colorSpace: grayColorSpace
        ) else {
            return nil
        }

        guard let stats = analyzeMaskCoverage(maskCG),
              stats.coverage >= 0.002,
              !stats.boundsNormalized.isEmpty else {
            return nil
        }

        return (maskCG, stats.boundsNormalized)
    }

    /// Computes normalized bottom-left subject bounds and coverage ratio on a grayscale mask.
    nonisolated static func analyzeMaskCoverage(
        _ mask: CGImage,
        threshold: UInt8 = 32
    ) -> (coverage: CGFloat, boundsNormalized: CGRect)? {
        let width = mask.width
        let height = mask.height
        guard width > 0, height > 0 else { return nil }

        // Downsample very large masks to a crisp analysis grid so bounds scanning stays sub-millisecond.
        let maxScanDim = 256
        let scanWidth = min(width, maxScanDim)
        let scanHeight = min(height, maxScanDim)
        let usesAlpha = maskUsesAlphaChannel(mask)

        let bytesPerRow = scanWidth * (usesAlpha ? 4 : 1)
        var buffer = [UInt8](repeating: 0, count: bytesPerRow * scanHeight)

        let bitmapInfo: UInt32 = usesAlpha
            ? CGImageAlphaInfo.premultipliedLast.rawValue
            : CGImageAlphaInfo.none.rawValue
        let space = usesAlpha ? sRGBColorSpace : grayColorSpace

        guard let ctx = CGContext(
            data: &buffer,
            width: scanWidth,
            height: scanHeight,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: space,
            bitmapInfo: bitmapInfo
        ) else {
            return nil
        }
        ctx.interpolationQuality = .low
        ctx.draw(mask, in: CGRect(x: 0, y: 0, width: scanWidth, height: scanHeight))

        var minCol = scanWidth
        var maxCol = -1
        var minRow = scanHeight
        var maxRow = -1
        var activePixels = 0

        let stride = usesAlpha ? 4 : 1
        let channelOffset = usesAlpha ? 3 : 0

        for row in 0..<scanHeight {
            let rowStart = row * bytesPerRow
            for col in 0..<scanWidth {
                if buffer[rowStart + col * stride + channelOffset] >= threshold {
                    activePixels += 1
                    if col < minCol { minCol = col }
                    if col > maxCol { maxCol = col }
                    if row < minRow { minRow = row }
                    if row > maxRow { maxRow = row }
                }
            }
        }

        guard activePixels > 0, maxCol >= minCol, maxRow >= minRow else {
            return (0, .zero)
        }

        let totalPixels = CGFloat(scanWidth * scanHeight)
        let coverage = CGFloat(activePixels) / totalPixels

        // Row 0 is top of bitmap; convert to bottom-left normalized coordinates.
        let normX = CGFloat(minCol) / CGFloat(scanWidth)
        let normWidth = CGFloat(maxCol - minCol + 1) / CGFloat(scanWidth)
        let normY = CGFloat(scanHeight - 1 - maxRow) / CGFloat(scanHeight)
        let normHeight = CGFloat(maxRow - minRow + 1) / CGFloat(scanHeight)

        let bounds = CGRect(
            x: min(1, max(0, normX)),
            y: min(1, max(0, normY)),
            width: min(1, max(0, normWidth)),
            height: min(1, max(0, normHeight))
        )
        return (coverage, bounds)
    }

    // MARK: - Core Image Mask Helpers

    /// Normalizes luminance masks (DeviceGray / opaque B&W) and transparent alpha masks into
    /// an opaque grayscale `CIImage` (`R = G = B = matte, A = 1`) matched to `targetExtent`.
    private nonisolated static func normalizedGrayscaleMask(
        from mask: CGImage,
        targetExtent: CGRect
    ) -> CIImage {
        let usesAlpha = maskUsesAlphaChannel(mask)
        let rawCI = CIImage(cgImage: mask)
        let sourceExtent = rawCI.extent
        guard sourceExtent.width > 0, sourceExtent.height > 0,
              sourceExtent.width.isFinite, sourceExtent.height.isFinite else {
            return CIImage(color: .black).cropped(to: targetExtent)
        }

        let grayCI: CIImage
        if usesAlpha {
            if let matrix = CIFilter(name: "CIColorMatrix") {
                matrix.setValue(rawCI, forKey: kCIInputImageKey)
                matrix.setValue(CIVector(x: 0, y: 0, z: 0, w: 1), forKey: "inputRVector")
                matrix.setValue(CIVector(x: 0, y: 0, z: 0, w: 1), forKey: "inputGVector")
                matrix.setValue(CIVector(x: 0, y: 0, z: 0, w: 1), forKey: "inputBVector")
                matrix.setValue(CIVector(x: 0, y: 0, z: 0, w: 0), forKey: "inputAVector")
                matrix.setValue(CIVector(x: 0, y: 0, z: 0, w: 1), forKey: "inputBiasVector")
                // Non-zero bias expands CIColorMatrix extent to infinite; crop back immediately.
                grayCI = (matrix.outputImage ?? rawCI).cropped(to: sourceExtent)
            } else {
                grayCI = rawCI
            }
        } else {
            if let matrix = CIFilter(name: "CIColorMatrix") {
                matrix.setValue(rawCI, forKey: kCIInputImageKey)
                matrix.setValue(CIVector(x: 0.2126, y: 0.7152, z: 0.0722, w: 0), forKey: "inputRVector")
                matrix.setValue(CIVector(x: 0.2126, y: 0.7152, z: 0.0722, w: 0), forKey: "inputGVector")
                matrix.setValue(CIVector(x: 0.2126, y: 0.7152, z: 0.0722, w: 0), forKey: "inputBVector")
                matrix.setValue(CIVector(x: 0, y: 0, z: 0, w: 0), forKey: "inputAVector")
                matrix.setValue(CIVector(x: 0, y: 0, z: 0, w: 1), forKey: "inputBiasVector")
                grayCI = (matrix.outputImage ?? rawCI).cropped(to: sourceExtent)
            } else {
                grayCI = rawCI
            }
        }

        let sx = targetExtent.width / sourceExtent.width
        let sy = targetExtent.height / sourceExtent.height
        let aligned = grayCI
            .transformed(by: CGAffineTransform(translationX: -sourceExtent.origin.x, y: -sourceExtent.origin.y))
            .transformed(by: CGAffineTransform(scaleX: sx, y: sy))
            .transformed(by: CGAffineTransform(translationX: targetExtent.origin.x, y: targetExtent.origin.y))
            .cropped(to: targetExtent)
        return aligned
    }

    /// Distinguishes transparent alpha masks from opaque black-and-white luminance masks.
    private nonisolated static func maskUsesAlphaChannel(_ mask: CGImage) -> Bool {
        switch mask.alphaInfo {
        case .none, .noneSkipLast, .noneSkipFirst:
            return false
        case .alphaOnly:
            return true
        case .premultipliedLast, .premultipliedFirst, .last, .first:
            let sampleSize = 32
            let bytesPerRow = sampleSize * 4
            var pixels = [UInt8](repeating: 0, count: bytesPerRow * sampleSize)
            guard let ctx = CGContext(
                data: &pixels,
                width: sampleSize,
                height: sampleSize,
                bitsPerComponent: 8,
                bytesPerRow: bytesPerRow,
                space: sRGBColorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else {
                return false
            }
            ctx.interpolationQuality = .low
            ctx.draw(mask, in: CGRect(x: 0, y: 0, width: sampleSize, height: sampleSize))
            var offset = 3
            while offset < pixels.count {
                if pixels[offset] < 250 {
                    return true
                }
                offset += 4
            }
            return false
        @unknown default:
            return false
        }
    }

    private nonisolated static func maskToAlpha(_ grayscaleMask: CIImage) -> CIImage? {
        guard let filter = CIFilter(name: "CIMaskToAlpha") else { return nil }
        filter.setValue(grayscaleMask, forKey: kCIInputImageKey)
        return filter.outputImage
    }

    private nonisolated static func invertGrayscaleMask(
        _ grayscaleMask: CIImage,
        extent: CGRect
    ) -> CIImage {
        guard let filter = CIFilter(name: "CIColorInvert") else {
            return grayscaleMask
        }
        filter.setValue(grayscaleMask, forKey: kCIInputImageKey)
        return (filter.outputImage ?? grayscaleMask).cropped(to: extent)
    }

    private nonisolated static func blendWithAlphaMask(
        foreground: CIImage,
        background: CIImage,
        mask: CIImage
    ) -> CIImage {
        guard let filter = CIFilter(name: "CIBlendWithAlphaMask") else {
            return foreground
        }
        filter.setValue(foreground, forKey: kCIInputImageKey)
        filter.setValue(background, forKey: kCIInputBackgroundImageKey)
        filter.setValue(mask, forKey: kCIInputMaskImageKey)
        return filter.outputImage ?? foreground
    }

    /// Dilates an opaque grayscale mask cleanly using `CIMorphologyMaximum`, falling back to
    /// multi-angle offset compositing if the morphology filter is unavailable.
    private nonisolated static func dilateGrayscaleMask(
        _ grayscaleMask: CIImage,
        radius: CGFloat,
        extent: CGRect
    ) -> CIImage {
        let clampedRadius = max(0, radius)
        guard clampedRadius > 0.25 else { return grayscaleMask }

        // Pad with infinite opaque black so morphology near image borders never pulls undefined pixels.
        let padded = grayscaleMask.composited(over: CIImage(color: .black))
        if let morph = CIFilter(name: "CIMorphologyMaximum") {
            morph.setValue(padded, forKey: kCIInputImageKey)
            morph.setValue(clampedRadius, forKey: kCIInputRadiusKey)
            if let output = morph.outputImage {
                return output.cropped(to: extent)
            }
        }

        // Deterministic 16-angle circular fallback.
        var accumulated = grayscaleMask
        let steps = 16
        for i in 0..<steps {
            let angle = (CGFloat(i) / CGFloat(steps)) * 2.0 * .pi
            let dx = cos(angle) * clampedRadius
            let dy = sin(angle) * clampedRadius
            let shifted = grayscaleMask
                .transformed(by: CGAffineTransform(translationX: dx, y: dy))
                .composited(over: CIImage(color: .black))
                .cropped(to: extent)
            if let lighten = CIFilter(name: "CILightenBlendMode") {
                lighten.setValue(shifted, forKey: kCIInputImageKey)
                lighten.setValue(accumulated, forKey: kCIInputBackgroundImageKey)
                if let merged = lighten.outputImage {
                    accumulated = merged.cropped(to: extent)
                }
            }
        }
        return accumulated
    }

    private nonisolated static func makeSilhouetteDropShadow(
        fromAlphaMask alphaMask: CIImage,
        blurRadius: CGFloat,
        offset: CGSize,
        opacity: CGFloat,
        extent: CGRect
    ) -> CIImage? {
        guard let tint = CIFilter(name: "CIColorMatrix") else { return nil }
        tint.setValue(alphaMask, forKey: kCIInputImageKey)
        tint.setValue(CIVector(x: 0, y: 0, z: 0, w: 0), forKey: "inputRVector")
        tint.setValue(CIVector(x: 0, y: 0, z: 0, w: 0), forKey: "inputGVector")
        tint.setValue(CIVector(x: 0, y: 0, z: 0, w: 0), forKey: "inputBVector")
        tint.setValue(CIVector(x: 0, y: 0, z: 0, w: opacity), forKey: "inputAVector")
        tint.setValue(CIVector(x: 0, y: 0, z: 0, w: 0), forKey: "inputBiasVector")
        guard let darkSilhouette = tint.outputImage else { return nil }

        return darkSilhouette
            .applyingGaussianBlur(sigma: Double(blurRadius))
            .transformed(by: CGAffineTransform(translationX: offset.width, y: offset.height))
            .cropped(to: extent)
    }

    private nonisolated static func boostAlpha(_ image: CIImage, multiplier: CGFloat) -> CIImage {
        guard let matrix = CIFilter(name: "CIColorMatrix") else { return image }
        matrix.setValue(image, forKey: kCIInputImageKey)
        matrix.setValue(CIVector(x: 1, y: 0, z: 0, w: 0), forKey: "inputRVector")
        matrix.setValue(CIVector(x: 0, y: 1, z: 0, w: 0), forKey: "inputGVector")
        matrix.setValue(CIVector(x: 0, y: 0, z: 1, w: 0), forKey: "inputBVector")
        matrix.setValue(CIVector(x: 0, y: 0, z: 0, w: multiplier), forKey: "inputAVector")
        matrix.setValue(CIVector(x: 0, y: 0, z: 0, w: 0), forKey: "inputBiasVector")
        guard let boosted = matrix.outputImage else { return image }
        if let clamp = CIFilter(name: "CIColorClamp") {
            clamp.setValue(boosted, forKey: kCIInputImageKey)
            clamp.setValue(CIVector(x: 0, y: 0, z: 0, w: 0), forKey: "inputMinComponents")
            clamp.setValue(CIVector(x: 1, y: 1, z: 1, w: 1), forKey: "inputMaxComponents")
            return clamp.outputImage ?? boosted
        }
        return boosted
    }

    // MARK: - Cache & Image Helpers

    private static func makeCacheKey(
        filename: String,
        pixelWidth: Int,
        pixelHeight: Int,
        settings: SubjectEffectSettings
    ) -> CacheKey {
        let clampedWidth = min(14, max(2, settings.stickerOutlineWidth.isFinite ? settings.stickerOutlineWidth : 6))
        return CacheKey(
            filename: filename,
            pixelWidth: pixelWidth,
            pixelHeight: pixelHeight,
            outlineEnabled: settings.stickerOutlineEnabled,
            outlineHex: settings.stickerOutlineColorHex
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .uppercased(),
            outlineWidthTenths: Int((clampedWidth * 10.0).rounded())
        )
    }

    private func touchCacheKey(_ key: CacheKey) {
        if let idx = accessOrder.firstIndex(of: key) {
            accessOrder.remove(at: idx)
        }
        accessOrder.append(key)
    }

    private func store(_ result: SubjectCutoutResult, for key: CacheKey) {
        touchCacheKey(key)
        cache[key] = result
        while accessOrder.count > Self.maxCacheEntries {
            let oldest = accessOrder.removeFirst()
            cache.removeValue(forKey: oldest)
        }
    }

    private func touchMaskCacheKey(_ key: MaskCacheKey) {
        if let idx = maskAccessOrder.firstIndex(of: key) {
            maskAccessOrder.remove(at: idx)
        }
        maskAccessOrder.append(key)
    }

    private func storeMask(_ entry: CachedMaskEntry, for key: MaskCacheKey) {
        touchMaskCacheKey(key)
        maskCache[key] = entry
        while maskAccessOrder.count > maxMaskCacheEntries {
            let oldest = maskAccessOrder.removeFirst()
            maskCache.removeValue(forKey: oldest)
        }
    }

    private nonisolated static func extractCGImage(from image: NSImage) -> CGImage? {
        if image.size.width > 0, image.size.height > 0 {
            var proposedRect = NSRect(origin: .zero, size: image.size)
            if let cg = image.cgImage(forProposedRect: &proposedRect, context: nil, hints: nil) {
                return cg
            }
        }
        return image.cgImage(forProposedRect: nil, context: nil, hints: nil)
    }

    private nonisolated static func resolvedDisplaySize(for image: NSImage, cgImage: CGImage) -> CGSize {
        if image.size.width > 0, image.size.height > 0,
           image.size.width.isFinite, image.size.height.isFinite {
            return image.size
        }
        return CGSize(width: cgImage.width, height: cgImage.height)
    }

    private nonisolated static func resolvedBackingScale(pixelWidth: Int, displayWidth: CGFloat) -> CGFloat {
        guard displayWidth > 0, displayWidth.isFinite else { return 1.0 }
        let ratio = CGFloat(pixelWidth) / displayWidth
        guard ratio.isFinite, ratio > 0 else { return 1.0 }
        return min(3.0, max(0.5, ratio))
    }

    private nonisolated static func fallbackResult(for image: NSImage) -> SubjectCutoutResult {
        SubjectCutoutResult(
            cutoutImage: image,
            stickerImage: image,
            backgroundImage: image,
            hasDetectedSubject: false,
            subjectBoundsNormalized: .zero
        )
    }
}

// MARK: - Shared Parallax Pointer Tracker

/// Shared, ref-counted event-driven pointer tracker for 3D depth parallax overlays.
/// Installs global and local `.mouseMoved` monitors ONLY while at least one parallax controller
/// is attached and Reduce Motion is disabled, with zero perpetual timers.
@MainActor
final class SubjectParallaxPointerTracker {
    static let shared = SubjectParallaxPointerTracker()

    private struct Listener {
        let id: UUID
        weak var owner: AnyObject?
        let onPointerMove: @MainActor (NSPoint) -> Void
        let onReduceMotionChange: @MainActor (Bool) -> Void
    }

    private var listeners: [Listener] = []
    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var reduceMotionObserver: NSObjectProtocol?
    private var lastDispatchTimestamp: TimeInterval = 0
    private let minimumInterval: TimeInterval = 1.0 / 60.0

    var isTracking: Bool {
        globalMonitor != nil || localMonitor != nil
    }

    var activeObserverCount: Int {
        pruneDeadListeners()
        return listeners.count
    }

    @discardableResult
    func addObserver(
        owner: AnyObject,
        onPointerMove: @escaping @MainActor (NSPoint) -> Void,
        onReduceMotionChange: @escaping @MainActor (Bool) -> Void = { _ in }
    ) -> UUID {
        pruneDeadListeners()
        let id = UUID()
        listeners.append(
            Listener(
                id: id,
                owner: owner,
                onPointerMove: onPointerMove,
                onReduceMotionChange: onReduceMotionChange
            )
        )
        updateMonitoringState()
        return id
    }

    func removeObserver(_ id: UUID) {
        listeners.removeAll { $0.id == id || $0.owner == nil }
        updateMonitoringState()
    }

    /// Deterministic test helper to drive pointer updates without synthesizing OS events.
    func simulatePointerMove(to screenPoint: NSPoint) {
        dispatch(screenPoint: screenPoint, force: true)
    }

    private func pruneDeadListeners() {
        listeners.removeAll { $0.owner == nil }
    }

    private func updateMonitoringState() {
        pruneDeadListeners()
        let hasListeners = !listeners.isEmpty

        if hasListeners && reduceMotionObserver == nil {
            reduceMotionObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.handleReduceMotionDidChange()
                }
            }
        } else if !hasListeners, let observer = reduceMotionObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
            reduceMotionObserver = nil
        }

        let shouldMonitor = hasListeners && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if shouldMonitor {
            startMonitorsIfNeeded()
        } else {
            stopMonitors()
        }
    }

    private func handleReduceMotionDidChange() {
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        updateMonitoringState()
        let snapshot = listeners
        for listener in snapshot where listener.owner != nil {
            listener.onReduceMotionChange(reduceMotion)
        }
    }

    private func startMonitorsIfNeeded() {
        guard globalMonitor == nil, localMonitor == nil else { return }

        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved) { [weak self] _ in
            let point = NSEvent.mouseLocation
            Task { @MainActor [weak self] in
                self?.dispatch(screenPoint: point, force: false)
            }
        }

        localMonitor = NSEvent.addLocalMonitorForEvents(matching: .mouseMoved) { [weak self] event in
            let point = NSEvent.mouseLocation
            Task { @MainActor [weak self] in
                self?.dispatch(screenPoint: point, force: false)
            }
            return event
        }
    }

    private func stopMonitors() {
        if let globalMonitor {
            NSEvent.removeMonitor(globalMonitor)
            self.globalMonitor = nil
        }
        if let localMonitor {
            NSEvent.removeMonitor(localMonitor)
            self.localMonitor = nil
        }
    }

    private func dispatch(screenPoint: NSPoint, force: Bool) {
        pruneDeadListeners()
        guard !listeners.isEmpty else {
            updateMonitoringState()
            return
        }
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            stopMonitors()
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        if !force && (now - lastDispatchTimestamp) < minimumInterval {
            return
        }
        lastDispatchTimestamp = now
        let snapshot = listeners
        for listener in snapshot where listener.owner != nil {
            listener.onPointerMove(screenPoint)
        }
    }
}

// MARK: - 3D Depth Parallax Overlay Controller

/// Renders a two-layer 3D depth parallax scene (`backgroundLayer` + `foregroundLayer`) inside
/// a perspective-enabled container (`m34 = -1.0 / 900.0`), driven by event-only pointer tracking.
@MainActor
final class SubjectParallaxOverlayController {
    nonisolated static let perspectiveM34: CGFloat = -1.0 / 900.0
    nonisolated static let maxForegroundShift: CGFloat = 9.0
    nonisolated static let maxBackgroundShift: CGFloat = 4.0
    nonisolated static let maxTiltDegrees: CGFloat = 3.5

    let containerLayer: CALayer = {
        let layer = CALayer()
        layer.masksToBounds = true
        return layer
    }()

    let backgroundLayer: CALayer = {
        let layer = CALayer()
        layer.contentsGravity = .resizeAspectFill
        layer.zPosition = 0
        return layer
    }()

    let foregroundLayer: CALayer = {
        let layer = CALayer()
        layer.contentsGravity = .resizeAspect
        layer.zPosition = 12
        return layer
    }()

    /// Optional Reduce Motion override for deterministic testing; falls back to the system setting.
    var reduceMotionOverride: Bool?

    /// Optional screen-space frame provider when hosted outside an `NSWindow`.
    var windowFrameProvider: (() -> NSRect?)?

    private weak var hostView: NSView?
    private weak var parentLayer: CALayer?
    private var pointerObserverID: UUID?

    private(set) var parallaxStrength: CGFloat = 1.0
    private(set) var currentFrame: CGRect = .zero

    var isAttached: Bool {
        containerLayer.superlayer != nil
    }

    var isTrackingPointer: Bool {
        pointerObserverID != nil
    }

    var effectiveReduceMotion: Bool {
        reduceMotionOverride ?? NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    init() {
        containerLayer.addSublayer(backgroundLayer)
        containerLayer.addSublayer(foregroundLayer)
    }

    // MARK: - Attachment Lifecycle

    /// Attaches the parallax container to a host `NSView`, configuring its background and
    /// foreground layers and subscribing to shared pointer tracking.
    func attach(
        to hostView: NSView,
        backgroundImage: NSImage,
        foregroundImage: NSImage,
        frame: NSRect? = nil,
        strength: CGFloat = 1.0
    ) {
        hostView.wantsLayer = true
        guard let targetLayer = hostView.layer else { return }
        self.hostView = hostView
        let targetFrame = frame ?? hostView.bounds
        attach(
            to: targetLayer,
            backgroundImage: backgroundImage,
            foregroundImage: foregroundImage,
            frame: targetFrame,
            strength: strength
        )
    }

    /// Attaches the parallax container directly to a parent `CALayer`.
    func attach(
        to parentLayer: CALayer,
        backgroundImage: NSImage,
        foregroundImage: NSImage,
        frame: CGRect,
        strength: CGFloat = 1.0
    ) {
        if self.parentLayer !== parentLayer {
            containerLayer.removeFromSuperlayer()
            self.parentLayer = parentLayer
            parentLayer.addSublayer(containerLayer)
        } else if containerLayer.superlayer !== parentLayer {
            parentLayer.addSublayer(containerLayer)
        }

        if backgroundLayer.superlayer !== containerLayer {
            containerLayer.addSublayer(backgroundLayer)
        }
        if foregroundLayer.superlayer !== containerLayer {
            containerLayer.addSublayer(foregroundLayer)
        }

        update(
            backgroundImage: backgroundImage,
            foregroundImage: foregroundImage,
            frame: frame,
            strength: strength
        )
        subscribeToPointerTrackerIfNeeded()
    }

    /// Updates imagery, layout frame, and depth strength while attached.
    func update(
        backgroundImage: NSImage,
        foregroundImage: NSImage,
        frame: CGRect,
        strength: CGFloat = 1.0
    ) {
        parallaxStrength = Self.clampedStrength(strength)
        currentFrame = frame
        let backingScale = resolveBackingScale()

        CATransaction.begin()
        CATransaction.setDisableActions(true)

        containerLayer.frame = frame
        containerLayer.contentsScale = backingScale

        backgroundLayer.contentsScale = backingScale
        backgroundLayer.contents = Self.layerContents(for: backgroundImage)

        foregroundLayer.contentsScale = backingScale
        foregroundLayer.contents = Self.layerContents(for: foregroundImage)

        layoutSublayers(for: containerLayer.bounds, reduceMotion: effectiveReduceMotion)

        if effectiveReduceMotion {
            applyIdentityTransforms()
        } else {
            containerLayer.sublayerTransform = Self.makePerspectiveTransform()
            backgroundLayer.transform = CATransform3DIdentity
            foregroundLayer.transform = CATransform3DIdentity
        }

        CATransaction.commit()
    }

    /// Updates container and sublayer geometry after widget resize.
    func updateFrame(_ frame: CGRect) {
        currentFrame = frame
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        containerLayer.frame = frame
        layoutSublayers(for: containerLayer.bounds, reduceMotion: effectiveReduceMotion)
        CATransaction.commit()
    }

    /// Tears down layers and unregisters from the shared pointer tracker immediately.
    func detach() {
        if let id = pointerObserverID {
            SubjectParallaxPointerTracker.shared.removeObserver(id)
            pointerObserverID = nil
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        applyIdentityTransforms()
        containerLayer.removeAllAnimations()
        backgroundLayer.removeAllAnimations()
        foregroundLayer.removeAllAnimations()
        backgroundLayer.contents = nil
        foregroundLayer.contents = nil
        backgroundLayer.removeFromSuperlayer()
        foregroundLayer.removeFromSuperlayer()
        containerLayer.removeFromSuperlayer()
        CATransaction.commit()

        hostView = nil
        parentLayer = nil
        currentFrame = .zero
    }

    // MARK: - Pointer Reaction

    func updateParallax(
        forScreenPoint screenPoint: NSPoint,
        windowFrame explicitWindowFrame: NSRect? = nil
    ) {
        guard isAttached else { return }

        let reduceMotion = effectiveReduceMotion
        if reduceMotion {
            snapToIdentityImmediately()
            return
        }

        guard let windowFrame = explicitWindowFrame ?? resolveWindowFrame() else {
            return
        }

        let offsets = Self.parallaxOffsets(
            pointerInScreen: screenPoint,
            windowFrame: windowFrame,
            strength: parallaxStrength,
            reduceMotion: false
        )

        let tiltTransform = Self.makeTiltTransform(
            tiltXDegrees: offsets.tiltX,
            tiltYDegrees: offsets.tiltY
        )

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layoutSublayers(for: containerLayer.bounds, reduceMotion: false)
        containerLayer.sublayerTransform = Self.makePerspectiveTransform()
        backgroundLayer.transform = CATransform3DTranslate(
            tiltTransform,
            offsets.background.x,
            offsets.background.y,
            0
        )
        foregroundLayer.transform = CATransform3DTranslate(
            tiltTransform,
            offsets.foreground.x,
            offsets.foreground.y,
            0
        )
        CATransaction.commit()
    }

    func snapToIdentityImmediately() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layoutSublayers(for: containerLayer.bounds, reduceMotion: true)
        applyIdentityTransforms()
        CATransaction.commit()
    }

    // MARK: - Pure Parallax Offset Math

    /// Computes smooth, bounded 3D depth parallax offsets and tilt angles for a pointer position
    /// relative to a widget window frame.
    ///
    /// - Foreground shifts toward the pointer up to `±9pt * strength`.
    /// - Background shifts opposite to the pointer up to `±4pt * strength`.
    /// - Perspective tilt (`tiltX`, `tiltY`) is smoothly clamped to `±3.5°`.
    /// - When `reduceMotion` is `true`, returns strictly zero offsets and zero tilt.
    nonisolated static func parallaxOffsets(
        pointerInScreen: NSPoint,
        windowFrame: NSRect,
        strength: CGFloat,
        reduceMotion: Bool
    ) -> (foreground: CGPoint, background: CGPoint, tiltX: CGFloat, tiltY: CGFloat) {
        guard !reduceMotion else {
            return (.zero, .zero, 0, 0)
        }
        guard pointerInScreen.x.isFinite,
              pointerInScreen.y.isFinite,
              windowFrame.origin.x.isFinite,
              windowFrame.origin.y.isFinite,
              windowFrame.width.isFinite,
              windowFrame.height.isFinite,
              windowFrame.width > 0,
              windowFrame.height > 0 else {
            return (.zero, .zero, 0, 0)
        }

        let effectiveStrength: CGFloat
        if strength.isFinite {
            effectiveStrength = min(1.5, max(0.0, strength))
        } else {
            effectiveStrength = 1.0
        }
        guard effectiveStrength > 0 else {
            return (.zero, .zero, 0, 0)
        }

        let dx = pointerInScreen.x - windowFrame.midX
        let dy = pointerInScreen.y - windowFrame.midY

        let reachX = max(240.0, windowFrame.width * 1.25)
        let reachY = max(240.0, windowFrame.height * 1.25)
        let nx = CGFloat(tanh(Double(dx / reachX)))
        let ny = CGFloat(tanh(Double(dy / reachY)))

        let fgAmplitude = maxForegroundShift * effectiveStrength
        let bgAmplitude = maxBackgroundShift * effectiveStrength
        let tiltAmplitude = min(maxTiltDegrees, maxTiltDegrees * effectiveStrength)

        let foreground = CGPoint(x: nx * fgAmplitude, y: ny * fgAmplitude)
        let background = CGPoint(x: -nx * bgAmplitude, y: -ny * bgAmplitude)
        let tiltX = -ny * tiltAmplitude
        let tiltY = nx * tiltAmplitude

        return (foreground, background, tiltX, tiltY)
    }

    // MARK: - Private Helpers

    private func subscribeToPointerTrackerIfNeeded() {
        guard isAttached, pointerObserverID == nil else { return }
        pointerObserverID = SubjectParallaxPointerTracker.shared.addObserver(
            owner: self,
            onPointerMove: { [weak self] point in
                self?.updateParallax(forScreenPoint: point)
            },
            onReduceMotionChange: { [weak self] reduceMotion in
                guard let self else { return }
                if reduceMotion || self.effectiveReduceMotion {
                    self.snapToIdentityImmediately()
                }
            }
        )
    }

    private func layoutSublayers(for bounds: CGRect, reduceMotion: Bool) {
        foregroundLayer.frame = bounds

        if reduceMotion || bounds.width <= 0 || bounds.height <= 0 {
            backgroundLayer.frame = bounds
            return
        }

        // Proportionally overscan the background layer inside the clipping container so
        // opposite shifts up to ±6pt (4pt * 1.5) never reveal empty borders.
        let requiredMargin = Self.maxBackgroundShift * parallaxStrength + 2.0
        let scaleX = (bounds.width + requiredMargin * 2.0) / bounds.width
        let scaleY = (bounds.height + requiredMargin * 2.0) / bounds.height
        let overscan = max(scaleX, scaleY)
        let overscannedWidth = bounds.width * overscan
        let overscannedHeight = bounds.height * overscan
        backgroundLayer.frame = CGRect(
            x: bounds.midX - overscannedWidth * 0.5,
            y: bounds.midY - overscannedHeight * 0.5,
            width: overscannedWidth,
            height: overscannedHeight
        )
    }

    private func applyIdentityTransforms() {
        containerLayer.sublayerTransform = CATransform3DIdentity
        backgroundLayer.transform = CATransform3DIdentity
        foregroundLayer.transform = CATransform3DIdentity
    }

    private nonisolated static func makePerspectiveTransform() -> CATransform3D {
        var transform = CATransform3DIdentity
        transform.m34 = perspectiveM34
        return transform
    }

    private nonisolated static func makeTiltTransform(
        tiltXDegrees: CGFloat,
        tiltYDegrees: CGFloat
    ) -> CATransform3D {
        var transform = CATransform3DIdentity
        if tiltXDegrees != 0 {
            transform = CATransform3DRotate(transform, tiltXDegrees * .pi / 180.0, 1, 0, 0)
        }
        if tiltYDegrees != 0 {
            transform = CATransform3DRotate(transform, tiltYDegrees * .pi / 180.0, 0, 1, 0)
        }
        return transform
    }

    private nonisolated static func clampedStrength(_ value: CGFloat) -> CGFloat {
        guard value.isFinite else { return 1.0 }
        return min(1.5, max(0.25, value))
    }

    private nonisolated static func layerContents(for image: NSImage) -> Any {
        if image.size.width > 0, image.size.height > 0 {
            var proposed = NSRect(origin: .zero, size: image.size)
            if let cg = image.cgImage(forProposedRect: &proposed, context: nil, hints: nil) {
                return cg
            }
        }
        return image.cgImage(forProposedRect: nil, context: nil, hints: nil) ?? image
    }

    private func resolveWindowFrame() -> NSRect? {
        if let provided = windowFrameProvider?() {
            return provided
        }
        if let window = hostView?.window {
            return window.frame
        }
        var cursor: CALayer? = containerLayer
        while let layer = cursor {
            if let view = layer.delegate as? NSView, let window = view.window {
                return window.frame
            }
            cursor = layer.superlayer
        }
        return nil
    }

    private func resolveBackingScale() -> CGFloat {
        if let scale = hostView?.window?.backingScaleFactor, scale > 0 {
            return scale
        }
        var cursor: CALayer? = containerLayer
        while let layer = cursor {
            if let view = layer.delegate as? NSView, let scale = view.window?.backingScaleFactor, scale > 0 {
                return scale
            }
            cursor = layer.superlayer
        }
        return NSScreen.main?.backingScaleFactor ?? 2.0
    }
}
