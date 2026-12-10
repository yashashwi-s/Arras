import AppKit
import CoreGraphics
import QuartzCore

// MARK: - Hanging Frame Overlay Controller

/// Renders physical hanging hardware above/overlapping a widget's top edge and drives
/// damped render-server pendulum swing animations pivoted around the true hanging pin.
@MainActor
final class HangingFrameOverlayController {
    static let swingAnimationKey = "hangingFramePendulumSwing"

    let overlayLayer: CALayer = {
        let layer = CALayer()
        layer.masksToBounds = false
        layer.contentsGravity = .resize
        layer.zPosition = 80
        return layer
    }()

    // MARK: - Bounded Hardware Cache

    private final class HardwareImageCache: @unchecked Sendable {
        static let shared = HardwareImageCache()

        private final class Entry: @unchecked Sendable {
            let image: CGImage
            init(_ image: CGImage) { self.image = image }
        }

        private let cache: NSCache<NSString, Entry>
        private let memoryPressureSource: DispatchSourceMemoryPressure

        private init() {
            let cache = NSCache<NSString, Entry>()
            cache.countLimit = 96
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

    nonisolated static func clearCache() {
        HardwareImageCache.shared.removeAll()
    }

    nonisolated static func handleMemoryPressure() {
        HardwareImageCache.shared.removeAll()
    }

    private weak var containerLayer: CALayer?
    private(set) var activeSettings: HangingFrameSettings?
    private var lastOuterFrameRect: CGRect = .zero
    private var lastAttachmentWidthRatio: CGFloat = 1.0
    private var swingToken: UInt64 = 0
    private var savedPreSwingAnchorPoint: CGPoint?
    var isAttached: Bool { overlayLayer.superlayer != nil }

    init() {}

    // MARK: - Attachment Lifecycle

    func attach(to containerLayer: CALayer) {
        if self.containerLayer !== containerLayer {
            overlayLayer.removeFromSuperlayer()
            self.containerLayer = containerLayer
            containerLayer.addSublayer(overlayLayer)
        } else if overlayLayer.superlayer !== containerLayer {
            containerLayer.addSublayer(overlayLayer)
        }
    }

    func detach() {
        swingToken &+= 1
        savedPreSwingAnchorPoint = nil
        overlayLayer.removeAllAnimations()
        overlayLayer.contents = nil
        overlayLayer.isHidden = true
        overlayLayer.removeFromSuperlayer()
        containerLayer = nil
        activeSettings = nil
        lastOuterFrameRect = .zero
    }

    // MARK: - Layout & Hardware Rendering

    nonisolated static func topClearance(for settings: HangingFrameSettings?) -> CGFloat {
        settings?.hardware.topClearance ?? 0
    }

    nonisolated static func effectiveTiltDegrees(baseTilt: Double, settings: HangingFrameSettings?, widgetID: UUID) -> Double {
        let safeBase = baseTilt.isFinite ? baseTilt : 0
        guard let settings, settings.isActive, settings.slightlyCrooked else { return safeBase }
        return safeBase + HangingFrameSettings.crookedAngleDegrees(for: widgetID)
    }

    func effectiveTiltDegrees(baseTilt: Double, settings: HangingFrameSettings?, widgetID: UUID) -> Double {
        Self.effectiveTiltDegrees(baseTilt: baseTilt, settings: settings, widgetID: widgetID)
    }

    /// Computes the horizontal sweep (in points) of bottom corners under maximum top-pinned swing,
    /// allowing `DesktopPhotoWindow` to reserve sufficient canvas margin for tall portrait frames.
    nonisolated static func maxSwingSweepPoints(for frameSize: CGSize, hardware: HangingHardwareKind? = nil) -> CGFloat {
        guard frameSize.width.isFinite, frameSize.height.isFinite,
              frameSize.width > 0, frameSize.height > 0 else { return 0 }
        let maxAngle: CGFloat = (hardware == .washiTape) ? 0.04 : 0.21
        let extraPinHeight: CGFloat = (hardware == .nailAndString)
            ? AppStoreGraphics.clamp(frameSize.width * 0.10, min: 16, max: 25)
            : (hardware == .bulldogClip ? 16.3 : 0)
        let armY = frameSize.height + extraPinHeight
        return ceil(armY * sin(maxAngle) + frameSize.width * 0.5 * (1.0 - cos(maxAngle)))
    }

    /// Computes the true hanging-pin `anchorPoint` in `layerBounds` normalized coordinates
    /// so the wall nail, pushpin, magnet, or clip eyelet stays pinned while the frame swings.
    nonisolated static func pendulumAnchorPoint(
        for hardware: HangingHardwareKind?,
        layerBounds: CGRect,
        outerFrameRect: CGRect? = nil
    ) -> CGPoint {
        guard layerBounds.width.isFinite, layerBounds.height.isFinite,
              layerBounds.width > 1, layerBounds.height > 1 else {
            return CGPoint(x: 0.5, y: 1.0)
        }
        guard let hardware, hardware != .none else {
            return CGPoint(x: 0.5, y: 1.0)
        }
        let frame = (outerFrameRect != nil && outerFrameRect!.height > 1 && outerFrameRect!.width > 1)
            ? outerFrameRect!
            : layerBounds
        let pinX = frame.midX
        let pinY: CGFloat
        switch hardware {
        case .none, .washiTape:
            pinY = frame.maxY
        case .nailAndString:
            pinY = frame.maxY + AppStoreGraphics.clamp(frame.width * 0.10, min: 16, max: 25)
        case .pushpin:
            pinY = frame.maxY - 2.5
        case .fridgeMagnet:
            pinY = frame.maxY - 2.2
        case .bulldogClip:
            pinY = frame.maxY + 16.3
        }
        return CGPoint(
            x: (pinX - layerBounds.minX) / layerBounds.width,
            y: (pinY - layerBounds.minY) / layerBounds.height
        )
    }

    /// Returns the tight bounding rectangle around the physical hanging hardware itself,
    /// avoiding a full widget-sized transparent backing store.
    nonisolated static func hardwareFrameRect(
        for hardware: HangingHardwareKind,
        photoRect: CGRect,
        outerFrameRect: CGRect,
        attachmentWidthRatio: CGFloat = 1.0
    ) -> CGRect {
        _ = photoRect
        guard hardware != .none,
              outerFrameRect.width.isFinite, outerFrameRect.height.isFinite,
              outerFrameRect.minX.isFinite, outerFrameRect.maxY.isFinite,
              outerFrameRect.width > 4, outerFrameRect.height > 4 else {
            return .zero
        }

        let effectiveOuter = effectiveAttachmentRect(for: outerFrameRect, widthRatio: attachmentWidthRatio)
        switch hardware {
        case .none:
            return .zero

        case .pushpin:
            return CGRect(x: effectiveOuter.midX - 20, y: effectiveOuter.maxY - 18, width: 40, height: 36)

        case .fridgeMagnet:
            return CGRect(x: effectiveOuter.midX - 20, y: effectiveOuter.maxY - 24, width: 40, height: 38)

        case .bulldogClip:
            let jawW = AppStoreGraphics.clamp(outerFrameRect.width * 0.14, min: 24, max: 34)
            let halfW = ceil(jawW * 0.5 + 7)
            return CGRect(x: effectiveOuter.midX - halfW, y: effectiveOuter.maxY - 18, width: halfW * 2, height: 44)

        case .washiTape:
            let length = AppStoreGraphics.clamp(effectiveOuter.width * 0.22, min: 24, max: 44)
            let width = AppStoreGraphics.clamp(effectiveOuter.width * 0.055, min: 9.5, max: 13.5)
            let maxAngle: CGFloat = 0.44
            let halfExtentX = (length * 0.5 + 0.5) * cos(0.32) + (width * 0.5) * sin(maxAngle)
            let halfExtentY = (length * 0.5 + 0.5) * sin(maxAngle) + (width * 0.5) * cos(0.32)
            let padX = ceil(max(0, halfExtentX - length * 0.26) + 4.0)
            let top = ceil(halfExtentY - 1.5 + 3.0)
            let bottom = ceil(halfExtentY + 1.5 + 4.5)
            return CGRect(
                x: effectiveOuter.minX - padX,
                y: effectiveOuter.maxY - bottom,
                width: effectiveOuter.width + padX * 2,
                height: bottom + top
            )

        case .nailAndString:
            let nailOffsetY = AppStoreGraphics.clamp(effectiveOuter.width * 0.10, min: 16, max: 25)
            let inset = AppStoreGraphics.clamp(effectiveOuter.width * 0.14, min: 10, max: 28)
            let leftX = min(effectiveOuter.minX + inset - 7, effectiveOuter.midX - 12)
            let rightX = max(effectiveOuter.maxX - inset + 8, effectiveOuter.midX + 12)
            let bottom: CGFloat = 10
            let top = ceil(nailOffsetY + 9)
            return CGRect(
                x: leftX,
                y: effectiveOuter.maxY - bottom,
                width: max(24, rightX - leftX),
                height: bottom + top
            )
        }
    }

    private nonisolated static func effectiveAttachmentRect(for outerFrameRect: CGRect, widthRatio: CGFloat) -> CGRect {
        let ratio = AppStoreGraphics.clampFinite(widthRatio, min: 0.35, max: 1.0, fallback: 1.0)
        guard ratio < 0.999 else { return outerFrameRect }
        let w = max(24, outerFrameRect.width * ratio)
        return CGRect(x: outerFrameRect.midX - w * 0.5, y: outerFrameRect.minY, width: w, height: outerFrameRect.height)
    }

    private nonisolated static func widthBucket(for kind: HangingHardwareKind, outerWidth: CGFloat) -> Int {
        switch kind {
        case .none, .pushpin, .fridgeMagnet:
            return 0
        case .bulldogClip:
            // Jaw width clamps outside 171...244 pt, so reuse one entry across larger/smaller widths.
            let effective = AppStoreGraphics.clamp(outerWidth, min: 171, max: 244)
            return Int((effective / 4.0).rounded()) * 4
        case .nailAndString, .washiTape:
            guard outerWidth >= 32 else { return max(1, Int(outerWidth.rounded())) }
            return Int((outerWidth / 4.0).rounded()) * 4
        }
    }

    private nonisolated static func cachedHardwareImage(
        kind: HangingHardwareKind,
        outerFrameRect: CGRect,
        widgetID: UUID,
        scale: CGFloat
    ) -> CGImage? {
        let bucket = widthBucket(for: kind, outerWidth: outerFrameRect.width)
        let scaleTenths = Int((scale * 10).rounded())
        let cacheKey = "\(kind.rawValue)|\(bucket)|\(scaleTenths)|\(widgetID.uuidString)"
        if let cached = HardwareImageCache.shared.image(forKey: cacheKey) {
            return cached
        }

        let canonicalWidth: CGFloat = bucket > 0 ? max(8, CGFloat(bucket)) : 200
        let canonicalOuter = CGRect(x: 0, y: 0, width: canonicalWidth, height: max(8, outerFrameRect.height))
        let canonicalHardwareRect = hardwareFrameRect(for: kind, photoRect: canonicalOuter, outerFrameRect: canonicalOuter)
        guard canonicalHardwareRect.width > 1, canonicalHardwareRect.height > 1 else { return nil }

        let localOuter = canonicalOuter.offsetBy(dx: -canonicalHardwareRect.minX, dy: -canonicalHardwareRect.minY)
        guard let rendered = renderHardwareImage(
            kind: kind,
            canvasSize: canonicalHardwareRect.size,
            outerFrameRect: localOuter,
            widgetID: widgetID,
            scale: scale
        ) else {
            return nil
        }

        HardwareImageCache.shared.insert(rendered, forKey: cacheKey)
        return rendered
    }

    func update(
        settings: HangingFrameSettings?,
        photoRect: CGRect,
        outerFrameRect: CGRect,
        widgetID: UUID,
        backingScale: CGFloat,
        attachmentWidthRatio: CGFloat = 1.0
    ) {
        guard let settings, settings.isActive, outerFrameRect.width > 4, outerFrameRect.height > 4 else {
            activeSettings = nil
            lastOuterFrameRect = .zero
            withoutActions { overlayLayer.contents = nil; overlayLayer.isHidden = true }
            return
        }

        let effectiveOuter = Self.effectiveAttachmentRect(for: outerFrameRect, widthRatio: attachmentWidthRatio)
        let hardwareRect = Self.hardwareFrameRect(
            for: settings.hardware,
            photoRect: photoRect,
            outerFrameRect: outerFrameRect,
            attachmentWidthRatio: attachmentWidthRatio
        )
        guard hardwareRect.width > 1, hardwareRect.height > 1 else {
            activeSettings = nil
            lastOuterFrameRect = .zero
            withoutActions { overlayLayer.contents = nil; overlayLayer.isHidden = true }
            return
        }

        activeSettings = settings
        lastOuterFrameRect = outerFrameRect
        lastAttachmentWidthRatio = attachmentWidthRatio
        let scale = AppStoreGraphics.clampFinite(backingScale, min: 1.0, max: 3.0, fallback: 2.0)
        let rendered = Self.cachedHardwareImage(
            kind: settings.hardware,
            outerFrameRect: effectiveOuter,
            widgetID: widgetID,
            scale: scale
        )
        withoutActions {
            overlayLayer.isHidden = false
            overlayLayer.frame = hardwareRect
            overlayLayer.contentsScale = scale
            overlayLayer.contents = rendered
        }
    }

    /// Repositions the existing cached hardware layer smoothly during live drag-resize
    /// without re-rendering bitmaps until `mouseUp`.
    func updateLayoutOnly(photoRect: CGRect, outerFrameRect: CGRect, attachmentWidthRatio: CGFloat? = nil) {
        guard let settings = activeSettings, settings.isActive, outerFrameRect.width > 4, outerFrameRect.height > 4 else {
            return
        }
        let ratio = attachmentWidthRatio ?? lastAttachmentWidthRatio
        lastOuterFrameRect = outerFrameRect
        lastAttachmentWidthRatio = ratio
        let hardwareRect = Self.hardwareFrameRect(
            for: settings.hardware,
            photoRect: photoRect,
            outerFrameRect: outerFrameRect,
            attachmentWidthRatio: ratio
        )
        guard hardwareRect.width > 1, hardwareRect.height > 1 else { return }
        withoutActions {
            overlayLayer.isHidden = false
            overlayLayer.frame = hardwareRect
        }
    }

    // MARK: - Pendulum Release Physics

    /// Plays a damped `CAKeyframeAnimation` on `transform.rotation.z` pivoted around the
    /// hardware's true hanging anchor and smoothly restores the layer's original `anchorPoint` on finish.
    @discardableResult
    func triggerReleaseSwing(
        on targetLayer: CALayer,
        horizontalVelocity: CGFloat,
        baseTiltDegrees: Double,
        reduceMotion: Bool = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
        dragDistance: CGFloat? = nil
    ) -> Bool {
        guard !reduceMotion else {
            swingToken &+= 1
            targetLayer.removeAnimation(forKey: Self.swingAnimationKey)
            restoreSavedAnchorIfNeeded(on: targetLayer, rotationRadians: CGFloat((baseTiltDegrees.isFinite ? baseTiltDegrees : 0) * .pi / 180.0))
            return false
        }
        guard horizontalVelocity.isFinite, baseTiltDegrees.isFinite else { return false }
        if let dragDistance, dragDistance < 4.0 { return false }
        if dragDistance == nil && abs(horizontalVelocity) < 8.0 { return false }

        let baseRad = CGFloat(baseTiltDegrees * .pi / 180.0)
        if savedPreSwingAnchorPoint == nil {
            savedPreSwingAnchorPoint = targetLayer.anchorPoint
        }
        let pivotAnchor = Self.pendulumAnchorPoint(
            for: activeSettings?.hardware,
            layerBounds: targetLayer.bounds,
            outerFrameRect: lastOuterFrameRect.height > 1 ? lastOuterFrameRect : nil
        )
        reanchorLayerWithoutJump(targetLayer, to: pivotAnchor, rotationRadians: baseRad)

        let rawAmplitude: CGFloat = abs(horizontalVelocity) < 8
            ? (horizontalVelocity < 0 ? -0.024 : 0.024)
            : AppStoreGraphics.clamp(horizontalVelocity * 0.00048, min: -0.21, max: 0.21)
        // Washi tape fastens both top corners; keep a subtle damped paper settle instead of a wide pendulum arc.
        let amplitude: CGFloat = activeSettings?.hardware == .washiTape ? rawAmplitude * 0.18 : rawAmplitude

        let duration: CFTimeInterval = activeSettings?.hardware == .washiTape ? 0.65 : 1.55
        let samples = 64
        let damping: CGFloat = activeSettings?.hardware == .washiTape ? 5.2 : 3.1
        let omega: CGFloat = 2.0 * .pi * 1.45
        let values: [CGFloat] = (0...samples).map { i in
            let t = (CGFloat(i) / CGFloat(samples)) * CGFloat(duration)
            return baseRad + (i == samples ? 0 : amplitude * exp(-damping * t) * sin(omega * t))
        }

        let swing = CAKeyframeAnimation(keyPath: "transform.rotation.z")
        swing.values = values
        swing.keyTimes = (0...samples).map { NSNumber(value: Double($0) / Double(samples)) }
        swing.duration = duration
        swing.calculationMode = .linear
        swing.isRemovedOnCompletion = true

        swingToken &+= 1
        let token = swingToken

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        targetLayer.removeAnimation(forKey: Self.swingAnimationKey)
        targetLayer.transform = baseRad == 0 ? CATransform3DIdentity : CATransform3DMakeRotation(baseRad, 0, 0, 1)
        CATransaction.setCompletionBlock { [weak self, weak targetLayer] in
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    guard let self, self.swingToken == token, let targetLayer else { return }
                    self.restoreSavedAnchorIfNeeded(on: targetLayer, rotationRadians: baseRad)
                }
            } else {
                Task { @MainActor [weak self, weak targetLayer] in
                    guard let self, self.swingToken == token, let targetLayer else { return }
                    self.restoreSavedAnchorIfNeeded(on: targetLayer, rotationRadians: baseRad)
                }
            }
        }
        targetLayer.add(swing, forKey: Self.swingAnimationKey)
        CATransaction.commit()
        return true
    }

    private func restoreSavedAnchorIfNeeded(on layer: CALayer, rotationRadians: CGFloat) {
        guard let originalAnchor = savedPreSwingAnchorPoint else { return }
        savedPreSwingAnchorPoint = nil
        reanchorLayerWithoutJump(layer, to: originalAnchor, rotationRadians: rotationRadians)
    }

    private func reanchorLayerWithoutJump(_ layer: CALayer, to newAnchor: CGPoint, rotationRadians: CGFloat) {
        let oldAnchor = layer.anchorPoint
        guard abs(oldAnchor.x - newAnchor.x) > 0.0001 || abs(oldAnchor.y - newAnchor.y) > 0.0001 else {
            withoutActions {
                layer.transform = rotationRadians == 0 ? CATransform3DIdentity : CATransform3DMakeRotation(rotationRadians, 0, 0, 1)
            }
            return
        }
        let dx = (newAnchor.x - oldAnchor.x) * layer.bounds.width
        let dy = (newAnchor.y - oldAnchor.y) * layer.bounds.height
        let c = cos(rotationRadians), s = sin(rotationRadians)
        withoutActions {
            layer.anchorPoint = newAnchor
            layer.position = CGPoint(x: layer.position.x + dx * c - dy * s, y: layer.position.y + dx * s + dy * c)
            layer.transform = rotationRadians == 0 ? CATransform3DIdentity : CATransform3DMakeRotation(rotationRadians, 0, 0, 1)
        }
    }

    private func withoutActions(_ body: () -> Void) {
        CATransaction.begin(); CATransaction.setDisableActions(true); body(); CATransaction.commit()
    }

    // MARK: - Core Graphics Hardware Rendering

    nonisolated static func renderHardwareImage(
        kind: HangingHardwareKind, canvasSize: CGSize, outerFrameRect: CGRect, widgetID: UUID, scale: CGFloat = 2.0
    ) -> CGImage? {
        guard kind != .none, canvasSize.width > 1, canvasSize.height > 1 else { return nil }
        let safeScale = AppStoreGraphics.clampFinite(scale, min: 1.0, max: 3.0, fallback: 2.0)
        guard let ctx = AppStoreGraphics.makeBitmapContext(size: canvasSize, scale: safeScale) else { return nil }
        drawHardware(in: ctx, kind: kind, outerFrameRect: outerFrameRect, widgetID: widgetID)
        return ctx.makeImage()
    }

    nonisolated static func drawHardware(in context: CGContext, kind: HangingHardwareKind, outerFrameRect: CGRect, widgetID: UUID) {
        guard kind != .none, outerFrameRect.width > 4, outerFrameRect.height > 4 else { return }
        context.saveGState()
        defer { context.restoreGState() }
        switch kind {
        case .none:          break
        case .nailAndString: drawNailAndString(in: context, frameRect: outerFrameRect)
        case .washiTape:     drawWashiTape(in: context, frameRect: outerFrameRect, widgetID: widgetID)
        case .pushpin:       drawPushpin(in: context, frameRect: outerFrameRect, widgetID: widgetID)
        case .fridgeMagnet:  drawFridgeMagnet(in: context, frameRect: outerFrameRect, widgetID: widgetID)
        case .bulldogClip:   drawBulldogClip(in: context, frameRect: outerFrameRect)
        }
    }

    // MARK: - 1. Nail & String

    private nonisolated static func drawNailAndString(in ctx: CGContext, frameRect: CGRect) {
        let c = AppStoreGraphics.sRGBColor
        let nailCenter = CGPoint(x: frameRect.midX, y: frameRect.maxY + AppStoreGraphics.clamp(frameRect.width * 0.10, min: 16, max: 25))
        let inset = AppStoreGraphics.clamp(frameRect.width * 0.14, min: 10, max: 28)
        let left = CGPoint(x: frameRect.minX + inset, y: frameRect.maxY - 0.5)
        let right = CGPoint(x: frameRect.maxX - inset, y: frameRect.maxY - 0.5)
        let twine = [left, nailCenter, right]

        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 1.5, height: -2.2), blur: 2.5, color: c(0, 0, 0, 0.25))
        strokePolyline(in: ctx, points: [CGPoint(x: left.x + 1, y: left.y - 1), CGPoint(x: nailCenter.x + 1, y: nailCenter.y - 1.5), CGPoint(x: right.x + 1, y: right.y - 1)],
                       color: c(0, 0, 0, 0.22), width: 2.0)
        ctx.restoreGState()

        strokePolyline(in: ctx, points: twine, color: c(0.68, 0.57, 0.42, 0.96), width: 1.9)
        strokePolyline(in: ctx, points: twine, color: c(0.45, 0.35, 0.22, 0.72), width: 1.2, dash: (0, [2.2, 2.4]))
        strokePolyline(in: ctx, points: twine.map { CGPoint(x: $0.x, y: $0.y + 0.5) }, color: c(0.90, 0.82, 0.68, 0.60), width: 0.65, dash: (1.2, [2.0, 3.0]))

        ctx.setFillColor(c(0.58, 0.46, 0.28, 0.95))
        for pt in [left, right] { ctx.fillEllipse(in: CGRect(x: pt.x - 2.2, y: pt.y - 1.5, width: 4.4, height: 3.0)) }

        drawShadedDisc(in: ctx, center: nailCenter, radius: 4.6, baseColor: c(0.75, 0.58, 0.24, 1),
                       colors: [c(1.0, 0.95, 0.72, 1), c(0.82, 0.64, 0.26, 1), c(0.42, 0.30, 0.10, 1)], locations: [0, 0.48, 1],
                       highlightOffset: CGPoint(x: -1.6, y: 1.8), shadow: (CGSize(width: 1.4, height: -2.4), 3.0, c(0, 0, 0, 0.42)),
                       stroke: (c(0.32, 0.22, 0.07, 0.65), 0.7))
    }

    // MARK: - 2. Washi Tape

    private nonisolated static func drawWashiTape(in ctx: CGContext, frameRect: CGRect, widgetID: UUID) {
        let c = AppStoreGraphics.sRGBColor
        var rng = DeterministicRNG(uuid: widgetID)
        let length = AppStoreGraphics.clamp(frameRect.width * 0.22, min: 24, max: 44)
        let width = AppStoreGraphics.clamp(frameRect.width * 0.055, min: 9.5, max: 13.5)

        let terracotta = (rng.nextUInt64() & 1) == 1
        let baseColor = terracotta ? c(0.84, 0.58, 0.46, 0.80) : c(0.93, 0.88, 0.77, 0.84)
        let stripeColor = terracotta ? c(0.97, 0.92, 0.85, 0.26) : c(0.74, 0.56, 0.44, 0.22)
        let edgeStroke = terracotta ? c(0.62, 0.38, 0.28, 0.28) : c(0.70, 0.63, 0.50, 0.30)
        let strips: [(CGPoint, CGFloat, UInt64)] = [
            (CGPoint(x: frameRect.minX + length * 0.26, y: frameRect.maxY - 1.5), 0.38 + rng.nextRange(-0.06...0.06), rng.nextUInt64()),
            (CGPoint(x: frameRect.maxX - length * 0.26, y: frameRect.maxY - 1.5), -0.38 + rng.nextRange(-0.06...0.06), rng.nextUInt64()),
        ]

        for (center, angle, stripSeed) in strips {
            ctx.saveGState()
            ctx.translateBy(x: center.x, y: center.y); ctx.rotate(by: angle)
            let path = makeSerratedTapePath(length: length, width: width, seed: stripSeed)
            fillShadowedPath(in: ctx, path: path, fill: baseColor, shadow: (CGSize(width: 0.6, height: -1.4), 2.2, c(0, 0, 0, 0.18)))

            ctx.addPath(path); ctx.clip()
            let b = CGRect(x: -length * 0.5, y: -width * 0.5, width: length, height: width)
            ctx.setStrokeColor(stripeColor); ctx.setLineWidth(1.4)
            for sx in stride(from: b.minX - width, to: b.maxX + width, by: 5.5) {
                ctx.move(to: CGPoint(x: sx, y: b.minY)); ctx.addLine(to: CGPoint(x: sx + width * 0.9, y: b.maxY))
            }
            ctx.strokePath()

            ctx.setStrokeColor(c(1.0, 0.99, 0.95, 0.22)); ctx.setLineWidth(0.5)
            for row in stride(from: -width * 0.36, through: width * 0.36, by: 2.4) {
                ctx.move(to: CGPoint(x: b.minX, y: row)); ctx.addLine(to: CGPoint(x: b.maxX, y: row + 0.3))
            }
            ctx.strokePath()
            ctx.setStrokeColor(edgeStroke); ctx.setLineWidth(0.6); ctx.addPath(path); ctx.strokePath()
            ctx.restoreGState()
        }
    }

    private nonisolated static func makeSerratedTapePath(length: CGFloat, width: CGFloat, seed: UInt64) -> CGPath {
        let halfL = length * 0.5, halfW = width * 0.5, teeth = 5, step = width / CGFloat(teeth)
        let path = CGMutablePath()
        path.move(to: CGPoint(x: -halfL, y: -halfW)); path.addLine(to: CGPoint(x: halfL, y: -halfW))
        for i in 0..<teeth {
            let notch = 1.6 + CGFloat((seed &+ UInt64(i * 7)) % 3) * 0.55
            path.addLine(to: CGPoint(x: halfL - notch, y: -halfW + (CGFloat(i) + 0.5) * step))
            path.addLine(to: CGPoint(x: halfL + (i % 2 == 0 ? 0.4 : -0.4), y: -halfW + CGFloat(i + 1) * step))
        }
        path.addLine(to: CGPoint(x: -halfL, y: halfW))
        for i in stride(from: teeth - 1, through: 0, by: -1) {
            let notch = 1.6 + CGFloat((seed &+ UInt64(i * 11 + 3)) % 3) * 0.55
            path.addLine(to: CGPoint(x: -halfL + notch, y: -halfW + (CGFloat(i) + 0.5) * step))
            path.addLine(to: CGPoint(x: -halfL + (i % 2 == 0 ? -0.4 : 0.4), y: -halfW + CGFloat(i) * step))
        }
        path.closeSubpath()
        return path
    }

    // MARK: - 3. Pushpin

    private nonisolated static func drawPushpin(in ctx: CGContext, frameRect: CGRect, widgetID: UUID) {
        let c = AppStoreGraphics.sRGBColor
        let palettes: [(CGFloat, CGFloat, CGFloat)] = [
            (0.79, 0.28, 0.24), (0.26, 0.43, 0.57), (0.78, 0.58, 0.22), (0.30, 0.47, 0.36), (0.24, 0.25, 0.27),
        ]
        var rng = DeterministicRNG(uuid: widgetID)
        let t = palettes[Int(rng.nextUInt64() % UInt64(palettes.count))]
        let entry = CGPoint(x: frameRect.midX, y: frameRect.maxY - 2.5)
        let flange = CGPoint(x: entry.x, y: entry.y + 4.0)
        let cap = CGPoint(x: entry.x - 1.2, y: entry.y + 8.8)

        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0.5, height: -0.5), blur: 2.0, color: c(0, 0, 0, 0.25))
        strokePolyline(in: ctx, points: [entry, CGPoint(x: entry.x + 8.5, y: entry.y - 6.5)], color: c(0, 0, 0, 0.32), width: 2.4)
        ctx.restoreGState()
        strokePolyline(in: ctx, points: [entry, CGPoint(x: entry.x, y: flange.y - 2)], color: c(0.84, 0.86, 0.90, 0.95), width: 1.5)

        drawShadedDisc(in: ctx, center: flange, radius: 6.2, baseColor: c(t.0 * 0.78, t.1 * 0.78, t.2 * 0.78, 1),
                       colors: tintedStops(t, lift: 0.16, mid: 0.86, shade: 0.50), locations: [0, 0.55, 1],
                       highlightOffset: CGPoint(x: -2.0, y: 2.2), shadow: (CGSize(width: 1.8, height: -3.2), 3.6, c(0, 0, 0, 0.38)))

        let waist = CGMutablePath()
        waist.addLines(between: [CGPoint(x: flange.x - 3.6, y: flange.y + 1), CGPoint(x: cap.x - 3.2, y: cap.y - 1),
                                 CGPoint(x: cap.x + 3.2, y: cap.y - 1), CGPoint(x: flange.x + 3.6, y: flange.y + 1)])
        waist.closeSubpath()
        ctx.setFillColor(c(t.0 * 0.68, t.1 * 0.68, t.2 * 0.68, 1)); ctx.addPath(waist); ctx.fillPath()

        drawShadedDisc(in: ctx, center: cap, radius: 5.4, baseColor: c(t.0, t.1, t.2, 1),
                       colors: tintedStops(t, lift: 0.28, mid: 1.0, shade: 0.58), locations: [0, 0.52, 1],
                       highlightOffset: CGPoint(x: -2.0, y: 2.2), shadow: (CGSize(width: 1.0, height: -1.8), 2.2, c(0, 0, 0, 0.30)),
                       stroke: (c(0, 0, 0, 0.22), 0.6))
    }

    // MARK: - 4. Fridge Magnet

    private nonisolated static func drawFridgeMagnet(in ctx: CGContext, frameRect: CGRect, widgetID: UUID) {
        let c = AppStoreGraphics.sRGBColor
        let palettes: [(CGFloat, CGFloat, CGFloat)] = [
            (0.92, 0.89, 0.84), (0.24, 0.39, 0.55), (0.76, 0.40, 0.30), (0.35, 0.49, 0.40), (0.21, 0.22, 0.24),
        ]
        var rng = DeterministicRNG(uuid: widgetID)
        let t = palettes[Int(rng.nextUInt64() % UInt64(palettes.count))]
        let r: CGFloat = 10.2, center = CGPoint(x: frameRect.midX, y: frameRect.maxY - 2.2)
        let discRect = CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)

        fillShadowedPath(in: ctx, path: CGPath(ellipseIn: discRect, transform: nil),
                         fill: c(0.62, 0.64, 0.68, 1), shadow: (CGSize(width: 1.6, height: -3.2), 4.5, c(0, 0, 0, 0.36)))

        ctx.saveGState(); ctx.addEllipse(in: discRect); ctx.clip()
        drawLinearGradient(in: ctx, colors: [c(0.92, 0.93, 0.95, 1), c(0.60, 0.62, 0.66, 1), c(0.35, 0.37, 0.40, 1)],
                           locations: [0, 0.55, 1], start: CGPoint(x: discRect.minX, y: discRect.maxY), end: CGPoint(x: discRect.maxX, y: discRect.minY))
        ctx.restoreGState()

        drawShadedDisc(in: ctx, center: center, radius: r - 1.2, baseColor: nil,
                       colors: tintedStops(t, lift: 0.18, mid: 1.0, shade: 0.66), locations: [0, 0.55, 1],
                       highlightOffset: CGPoint(x: -r * 0.34, y: r * 0.36), startRadius: 0.8)

        ctx.saveGState(); ctx.addEllipse(in: discRect.insetBy(dx: 1.2, dy: 1.2)); ctx.clip()
        ctx.setFillColor(c(1, 1, 1, 0.34))
        ctx.fillEllipse(in: CGRect(x: center.x - r * 0.56, y: center.y + r * 0.16, width: r * 0.92, height: r * 0.54))
        ctx.restoreGState()
        ctx.setStrokeColor(c(0, 0, 0, 0.24)); ctx.setLineWidth(0.65); ctx.strokeEllipse(in: discRect)
    }

    // MARK: - 5. Bulldog Clip

    private nonisolated static func drawBulldogClip(in ctx: CGContext, frameRect: CGRect) {
        let c = AppStoreGraphics.sRGBColor
        let midX = frameRect.midX, topY = frameRect.maxY

        // 1. Stamped brushed-steel upper handle with hanging eyelet.
        let handle = CGMutablePath()
        handle.move(to: CGPoint(x: midX - 9.5, y: topY + 6))
        handle.addCurve(to: CGPoint(x: midX - 6, y: topY + 21.5), control1: CGPoint(x: midX - 11.5, y: topY + 14), control2: CGPoint(x: midX - 10, y: topY + 21.5))
        handle.addLine(to: CGPoint(x: midX + 6, y: topY + 21.5))
        handle.addCurve(to: CGPoint(x: midX + 9.5, y: topY + 6), control1: CGPoint(x: midX + 10, y: topY + 21.5), control2: CGPoint(x: midX + 11.5, y: topY + 14))
        handle.closeSubpath()
        let eyelet = CGRect(x: midX - 3.1, y: topY + 13.6, width: 6.2, height: 5.4)
        let handleWithHole = CGMutablePath(); handleWithHole.addPath(handle); handleWithHole.addEllipse(in: eyelet)

        fillShadowedPath(in: ctx, path: handleWithHole, fill: c(0.74, 0.76, 0.80, 1),
                         shadow: (CGSize(width: 1.2, height: -2.2), 3.0, c(0, 0, 0, 0.30)), evenOdd: true)
        ctx.saveGState(); ctx.addPath(handleWithHole); ctx.clip(using: .evenOdd)
        drawLinearGradient(in: ctx, colors: [c(0.62, 0.65, 0.69, 1), c(0.91, 0.93, 0.95, 1), c(0.70, 0.73, 0.77, 1), c(0.48, 0.50, 0.54, 1)],
                           locations: [0, 0.34, 0.68, 1], start: CGPoint(x: midX - 11, y: topY + 21), end: CGPoint(x: midX + 11, y: topY + 6))
        ctx.restoreGState()
        ctx.setStrokeColor(c(0.28, 0.30, 0.34, 0.72)); ctx.setLineWidth(0.75); ctx.addPath(handle); ctx.strokePath(); ctx.strokeEllipse(in: eyelet)

        // 2. Clamping jaw body.
        let jawW = AppStoreGraphics.clamp(frameRect.width * 0.14, min: 24, max: 34)
        let halfJ = jawW * 0.5, jawTop = topY + 4.5, jawBot = topY - 9.5
        let jaw = CGMutablePath()
        jaw.move(to: CGPoint(x: midX - halfJ * 0.72, y: jawTop))
        jaw.addLine(to: CGPoint(x: midX + halfJ * 0.72, y: jawTop))
        jaw.addLine(to: CGPoint(x: midX + halfJ, y: jawBot + 2))
        jaw.addQuadCurve(to: CGPoint(x: midX + halfJ - 2, y: jawBot), control: CGPoint(x: midX + halfJ, y: jawBot))
        jaw.addLine(to: CGPoint(x: midX - halfJ + 2, y: jawBot))
        jaw.addQuadCurve(to: CGPoint(x: midX - halfJ, y: jawBot + 2), control: CGPoint(x: midX - halfJ, y: jawBot))
        jaw.closeSubpath()

        fillShadowedPath(in: ctx, path: jaw, fill: c(0.76, 0.78, 0.82, 1), shadow: (CGSize(width: 0.8, height: -2.8), 3.4, c(0, 0, 0, 0.38)))
        ctx.saveGState(); ctx.addPath(jaw); ctx.clip()
        drawLinearGradient(in: ctx, colors: [c(0.54, 0.57, 0.61, 1), c(0.93, 0.95, 0.97, 1), c(0.76, 0.79, 0.83, 1), c(0.86, 0.88, 0.91, 1), c(0.45, 0.48, 0.52, 1)],
                           locations: [0, 0.24, 0.55, 0.82, 1], start: CGPoint(x: midX - halfJ, y: jawTop), end: CGPoint(x: midX + halfJ, y: jawBot))
        ctx.setFillColor(c(1, 1, 1, 0.45)); ctx.fill(CGRect(x: midX - halfJ, y: jawBot + 1.8, width: jawW, height: 1.4))
        ctx.setFillColor(c(0.20, 0.22, 0.25, 0.35)); ctx.fill(CGRect(x: midX - halfJ, y: jawBot, width: jawW, height: 1.5))
        ctx.restoreGState()
        ctx.setStrokeColor(c(0.26, 0.28, 0.32, 0.75)); ctx.setLineWidth(0.75); ctx.addPath(jaw); ctx.strokePath()

        // 3. Cylindrical spring hinge barrel.
        let barrelRect = CGRect(x: midX - halfJ * 0.78, y: topY + 2.4, width: jawW * 0.78, height: 5.2)
        let barrel = CGPath(roundedRect: barrelRect, cornerWidth: 2.4, cornerHeight: 2.4, transform: nil)
        ctx.saveGState(); ctx.addPath(barrel); ctx.clip()
        drawLinearGradient(in: ctx, colors: [c(0.32, 0.34, 0.38, 1), c(0.95, 0.96, 0.98, 1), c(0.58, 0.61, 0.66, 1), c(0.24, 0.26, 0.30, 1)],
                           locations: [0, 0.32, 0.66, 1], start: CGPoint(x: barrelRect.midX, y: barrelRect.maxY), end: CGPoint(x: barrelRect.midX, y: barrelRect.minY))
        ctx.restoreGState()
        ctx.setStrokeColor(c(0.22, 0.24, 0.28, 0.80)); ctx.setLineWidth(0.7); ctx.addPath(barrel); ctx.strokePath()
    }

    // MARK: - Drawing Primitives

    private nonisolated static func tintedStops(_ t: (CGFloat, CGFloat, CGFloat), lift: CGFloat, mid: CGFloat, shade: CGFloat) -> [CGColor] {
        let c = AppStoreGraphics.sRGBColor
        return [c(min(1, t.0 + lift), min(1, t.1 + lift), min(1, t.2 + lift), 1),
                c(t.0 * mid, t.1 * mid, t.2 * mid, 1),
                c(t.0 * shade, t.1 * shade, t.2 * shade, 1)]
    }

    private nonisolated static func strokePolyline(
        in ctx: CGContext, points: [CGPoint], color: CGColor, width: CGFloat, dash: (CGFloat, [CGFloat])? = nil
    ) {
        guard !points.isEmpty else { return }
        ctx.saveGState()
        ctx.setStrokeColor(color); ctx.setLineWidth(width); ctx.setLineCap(.round); ctx.setLineJoin(.round)
        if let dash { ctx.setLineDash(phase: dash.0, lengths: dash.1) }
        ctx.addLines(between: points)
        ctx.strokePath()
        ctx.restoreGState()
    }

    private nonisolated static func fillShadowedPath(
        in ctx: CGContext, path: CGPath, fill: CGColor, shadow: (CGSize, CGFloat, CGColor), evenOdd: Bool = false
    ) {
        ctx.saveGState()
        ctx.setShadow(offset: shadow.0, blur: shadow.1, color: shadow.2)
        ctx.setFillColor(fill); ctx.addPath(path)
        ctx.fillPath(using: evenOdd ? .evenOdd : .winding)
        ctx.restoreGState()
    }

    private nonisolated static func drawLinearGradient(in ctx: CGContext, colors: [CGColor], locations: [CGFloat], start: CGPoint, end: CGPoint) {
        guard let grad = CGGradient(colorsSpace: AppStoreGraphics.sRGBColorSpace, colors: colors as CFArray, locations: locations) else { return }
        ctx.drawLinearGradient(grad, start: start, end: end, options: [])
    }

    private nonisolated static func drawShadedDisc(
        in ctx: CGContext, center: CGPoint, radius: CGFloat, baseColor: CGColor?, colors: [CGColor], locations: [CGFloat],
        highlightOffset: CGPoint, startRadius: CGFloat = 0.4, shadow: (CGSize, CGFloat, CGColor)? = nil, stroke: (CGColor, CGFloat)? = nil
    ) {
        let rect = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
        if let baseColor, let shadow {
            fillShadowedPath(in: ctx, path: CGPath(ellipseIn: rect, transform: nil), fill: baseColor, shadow: shadow)
        }
        ctx.saveGState(); ctx.addEllipse(in: rect); ctx.clip()
        if let grad = CGGradient(colorsSpace: AppStoreGraphics.sRGBColorSpace, colors: colors as CFArray, locations: locations) {
            ctx.drawRadialGradient(grad, startCenter: CGPoint(x: center.x + highlightOffset.x, y: center.y + highlightOffset.y),
                                   startRadius: startRadius, endCenter: center, endRadius: radius, options: [.drawsAfterEndLocation])
        }
        ctx.restoreGState()
        if let stroke { ctx.setStrokeColor(stroke.0); ctx.setLineWidth(stroke.1); ctx.strokeEllipse(in: rect) }
    }
}
