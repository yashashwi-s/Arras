import AppKit
import CoreGraphics
import QuartzCore

// MARK: - Hanging Frame Overlay Controller

/// Renders physical hanging hardware (nail and string, washi tape, pushpin, fridge magnet,
/// bulldog clip) above/overlapping a widget's top edge and drives damped pendulum swing
/// animations via render-server Core Animation keyframes.
@MainActor
final class HangingFrameOverlayController {
    static let swingAnimationKey = "hangingFramePendulumSwing"

    let overlayLayer: CALayer = {
        let layer = CALayer()
        layer.masksToBounds = false
        layer.zPosition = 80
        return layer
    }()

    private weak var containerLayer: CALayer?
    private(set) var activeSettings: HangingFrameSettings?

    var isAttached: Bool {
        overlayLayer.superlayer != nil
    }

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
        overlayLayer.removeAllAnimations()
        overlayLayer.contents = nil
        overlayLayer.isHidden = true
        overlayLayer.removeFromSuperlayer()
        containerLayer = nil
        activeSettings = nil
    }

    // MARK: - Layout & Hardware Rendering

    /// Top clearance needed above the outer frame edge so the chosen hanging hardware never clips.
    nonisolated static func topClearance(for settings: HangingFrameSettings?) -> CGFloat {
        settings?.hardware.topClearance ?? 0
    }

    /// Combines the widget's saved tilt angle with the deterministic slight crookedness offset
    /// when `slightlyCrooked` is enabled on an active hanging frame.
    nonisolated static func effectiveTiltDegrees(
        baseTilt: Double,
        settings: HangingFrameSettings?,
        widgetID: UUID
    ) -> Double {
        let safeBase = baseTilt.isFinite ? baseTilt : 0
        guard let settings, settings.isActive, settings.slightlyCrooked else {
            return safeBase
        }
        return safeBase + HangingFrameSettings.crookedAngleDegrees(for: widgetID)
    }

    /// Instance forwarding helper matching `static func effectiveTiltDegrees`.
    func effectiveTiltDegrees(
        baseTilt: Double,
        settings: HangingFrameSettings?,
        widgetID: UUID
    ) -> Double {
        Self.effectiveTiltDegrees(baseTilt: baseTilt, settings: settings, widgetID: widgetID)
    }

    func update(
        settings: HangingFrameSettings?,
        photoRect: CGRect,
        outerFrameRect: CGRect,
        widgetID: UUID,
        backingScale: CGFloat
    ) {
        _ = photoRect
        guard let settings, settings.isActive,
              outerFrameRect.width > 4, outerFrameRect.height > 4 else {
            activeSettings = nil
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            overlayLayer.contents = nil
            overlayLayer.isHidden = true
            CATransaction.commit()
            return
        }

        activeSettings = settings
        let scale = min(3.0, max(1.0, backingScale.isFinite ? backingScale : 2.0))
        let marginX: CGFloat = 18
        let marginBottom: CGFloat = 8
        let marginTop: CGFloat = settings.hardware.topClearance + 10

        let overlayFrame = CGRect(
            x: outerFrameRect.minX - marginX,
            y: outerFrameRect.minY - marginBottom,
            width: outerFrameRect.width + marginX * 2,
            height: outerFrameRect.height + marginBottom + marginTop
        )

        let localOuterFrame = CGRect(
            x: marginX,
            y: marginBottom,
            width: outerFrameRect.width,
            height: outerFrameRect.height
        )

        let rendered = Self.renderHardwareImage(
            kind: settings.hardware,
            canvasSize: overlayFrame.size,
            outerFrameRect: localOuterFrame,
            widgetID: widgetID,
            scale: scale
        )

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        overlayLayer.isHidden = false
        overlayLayer.frame = overlayFrame
        overlayLayer.contentsScale = scale
        overlayLayer.contents = rendered
        CATransaction.commit()
    }

    // MARK: - Pendulum Release Physics

    /// Plays a smooth render-server damped pendulum swing (`CAKeyframeAnimation` on
    /// `transform.rotation.z`) pivoted around the top center anchor `(0.5, 1.0)`.
    /// Uses zero app-side timers and is disabled cleanly when Reduce Motion is enabled.
    @discardableResult
    func triggerReleaseSwing(
        on targetLayer: CALayer,
        horizontalVelocity: CGFloat,
        baseTiltDegrees: Double,
        reduceMotion: Bool = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    ) -> Bool {
        guard !reduceMotion else {
            targetLayer.removeAnimation(forKey: Self.swingAnimationKey)
            return false
        }
        guard horizontalVelocity.isFinite, baseTiltDegrees.isFinite else { return false }

        let baseRad = CGFloat(baseTiltDegrees * .pi / 180.0)
        reanchorLayerToTopCenterWithoutJump(targetLayer, rotationRadians: baseRad)

        // Convert horizontal drag release velocity (pt/s) into a bounded pendulum amplitude.
        // Gentle drops still receive a subtle natural settle sway.
        let maxAmplitude: CGFloat = 0.21 // ~12 degrees
        let amplitude: CGFloat
        if abs(horizontalVelocity) < 8 {
            amplitude = (horizontalVelocity < 0 ? -1.0 : 1.0) * 0.028
        } else {
            let scaled = horizontalVelocity * 0.00048
            amplitude = max(-maxAmplitude, min(maxAmplitude, scaled))
        }

        let duration: CFTimeInterval = 1.55
        let sampleCount = 64
        let damping: CGFloat = 3.1
        let angularFreq: CGFloat = 2.0 * .pi * 1.45

        var values: [CGFloat] = []
        var keyTimes: [NSNumber] = []
        values.reserveCapacity(sampleCount + 1)
        keyTimes.reserveCapacity(sampleCount + 1)

        for i in 0...sampleCount {
            let fraction = CGFloat(i) / CGFloat(sampleCount)
            let t = fraction * CGFloat(duration)
            let sway: CGFloat
            if i == sampleCount {
                sway = 0
            } else {
                sway = amplitude * exp(-damping * t) * sin(angularFreq * t)
            }
            values.append(baseRad + sway)
            keyTimes.append(NSNumber(value: Double(fraction)))
        }

        let swing = CAKeyframeAnimation(keyPath: "transform.rotation.z")
        swing.values = values
        swing.keyTimes = keyTimes
        swing.duration = duration
        swing.calculationMode = .linear
        swing.isRemovedOnCompletion = true

        targetLayer.removeAnimation(forKey: Self.swingAnimationKey)
        targetLayer.add(swing, forKey: Self.swingAnimationKey)
        return true
    }

    /// Shifts `layer.anchorPoint` to `(0.5, 1.0)` while compensating `layer.position` for any
    /// existing rotation so the visual quad never jumps on release.
    private func reanchorLayerToTopCenterWithoutJump(_ layer: CALayer, rotationRadians: CGFloat) {
        let newAnchor = CGPoint(x: 0.5, y: 1.0)
        let oldAnchor = layer.anchorPoint
        guard oldAnchor != newAnchor else { return }

        let bounds = layer.bounds
        let localDx = (newAnchor.x - oldAnchor.x) * bounds.width
        let localDy = (newAnchor.y - oldAnchor.y) * bounds.height

        let c = cos(rotationRadians)
        let s = sin(rotationRadians)
        let worldDx = localDx * c - localDy * s
        let worldDy = localDx * s + localDy * c

        let oldPosition = layer.position
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.anchorPoint = newAnchor
        layer.position = CGPoint(x: oldPosition.x + worldDx, y: oldPosition.y + worldDy)
        layer.transform = rotationRadians == 0
            ? CATransform3DIdentity
            : CATransform3DMakeRotation(rotationRadians, 0, 0, 1)
        CATransaction.commit()
    }

    // MARK: - Static Preview & Core Graphics Hardware Drawing

    nonisolated static func renderHardwareImage(
        kind: HangingHardwareKind,
        canvasSize: CGSize,
        outerFrameRect: CGRect,
        widgetID: UUID,
        scale: CGFloat = 2.0
    ) -> CGImage? {
        guard kind != .none, canvasSize.width > 1, canvasSize.height > 1 else { return nil }
        let safeScale = min(3.0, max(1.0, scale.isFinite ? scale : 2.0))
        let pixelsWide = max(1, Int((canvasSize.width * safeScale).rounded()))
        let pixelsHigh = max(1, Int((canvasSize.height * safeScale).rounded()))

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

        drawHardware(in: ctx, kind: kind, outerFrameRect: outerFrameRect, widgetID: widgetID)
        return ctx.makeImage()
    }

    /// Draws the specified hanging hardware directly into `context` relative to `outerFrameRect`
    /// (standard bottom-left Core Graphics coordinates where `outerFrameRect.maxY` is the top edge).
    /// Used by both desktop overlays and `PhotoAppearancePreview` / `ProUpgradeSheet` live previews.
    nonisolated static func drawHardware(
        in context: CGContext,
        kind: HangingHardwareKind,
        outerFrameRect: CGRect,
        widgetID: UUID
    ) {
        guard kind != .none, outerFrameRect.width > 4, outerFrameRect.height > 4 else { return }

        context.saveGState()
        switch kind {
        case .none:
            break
        case .nailAndString:
            drawNailAndString(in: context, frameRect: outerFrameRect)
        case .washiTape:
            drawWashiTape(in: context, frameRect: outerFrameRect, widgetID: widgetID)
        case .pushpin:
            drawPushpin(in: context, frameRect: outerFrameRect, widgetID: widgetID)
        case .fridgeMagnet:
            drawFridgeMagnet(in: context, frameRect: outerFrameRect, widgetID: widgetID)
        case .bulldogClip:
            drawBulldogClip(in: context, frameRect: outerFrameRect)
        }
        context.restoreGState()
    }

    // MARK: - 1. Nail & String

    private nonisolated static func drawNailAndString(in ctx: CGContext, frameRect: CGRect) {
        let nailHeight = min(25.0, max(16.0, frameRect.width * 0.10))
        let nailCenter = CGPoint(x: frameRect.midX, y: frameRect.maxY + nailHeight)
        let cornerInset = min(28.0, max(10.0, frameRect.width * 0.14))
        let leftAnchor = CGPoint(x: frameRect.minX + cornerInset, y: frameRect.maxY - 0.5)
        let rightAnchor = CGPoint(x: frameRect.maxX - cornerInset, y: frameRect.maxY - 0.5)

        // Wall drop shadow under the twin twine lines.
        ctx.saveGState()
        ctx.setStrokeColor(rgba(0.0, 0.0, 0.0, 0.22))
        ctx.setLineWidth(2.0)
        ctx.setLineCap(.round)
        ctx.setShadow(offset: CGSize(width: 1.5, height: -2.2), blur: 2.5, color: rgba(0, 0, 0, 0.25))
        ctx.move(to: CGPoint(x: leftAnchor.x + 1.0, y: leftAnchor.y - 1.0))
        ctx.addLine(to: CGPoint(x: nailCenter.x + 1.0, y: nailCenter.y - 1.5))
        ctx.addLine(to: CGPoint(x: rightAnchor.x + 1.0, y: rightAnchor.y - 1.0))
        ctx.strokePath()
        ctx.restoreGState()

        // Base taut hemp twine.
        ctx.saveGState()
        ctx.setLineJoin(.round)
        ctx.setLineCap(.round)
        ctx.setStrokeColor(rgba(0.68, 0.57, 0.42, 0.96))
        ctx.setLineWidth(1.9)
        ctx.move(to: leftAnchor)
        ctx.addLine(to: nailCenter)
        ctx.addLine(to: rightAnchor)
        ctx.strokePath()

        // Twisted twine texture dashes.
        ctx.setStrokeColor(rgba(0.45, 0.35, 0.22, 0.72))
        ctx.setLineWidth(1.2)
        ctx.setLineDash(phase: 0, lengths: [2.2, 2.4])
        ctx.move(to: leftAnchor)
        ctx.addLine(to: nailCenter)
        ctx.addLine(to: rightAnchor)
        ctx.strokePath()

        // Highlight fiber catch along lit side of twine.
        ctx.setStrokeColor(rgba(0.90, 0.82, 0.68, 0.60))
        ctx.setLineWidth(0.65)
        ctx.setLineDash(phase: 1.2, lengths: [2.0, 3.0])
        ctx.move(to: CGPoint(x: leftAnchor.x, y: leftAnchor.y + 0.5))
        ctx.addLine(to: CGPoint(x: nailCenter.x, y: nailCenter.y + 0.5))
        ctx.addLine(to: CGPoint(x: rightAnchor.x, y: rightAnchor.y + 0.5))
        ctx.strokePath()
        ctx.restoreGState()

        // Tiny brass eyelet knots where twine meets the top of the frame.
        for pt in [leftAnchor, rightAnchor] {
            let knotRect = CGRect(x: pt.x - 2.2, y: pt.y - 1.5, width: 4.4, height: 3.0)
            ctx.setFillColor(rgba(0.58, 0.46, 0.28, 0.95))
            ctx.fillEllipse(in: knotRect)
        }

        // Dimensional brass nail head at top center.
        let nailRadius: CGFloat = 4.6
        let nailRect = CGRect(
            x: nailCenter.x - nailRadius,
            y: nailCenter.y - nailRadius,
            width: nailRadius * 2,
            height: nailRadius * 2
        )

        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 1.4, height: -2.4), blur: 3.0, color: rgba(0, 0, 0, 0.42))
        ctx.setFillColor(rgba(0.75, 0.58, 0.24, 1.0))
        ctx.fillEllipse(in: nailRect)
        ctx.restoreGState()

        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
        ctx.saveGState()
        ctx.addEllipse(in: nailRect)
        ctx.clip()
        if let grad = CGGradient(
            colorsSpace: colorSpace,
            colors: [
                rgba(1.0, 0.95, 0.72, 1.0),
                rgba(0.82, 0.64, 0.26, 1.0),
                rgba(0.42, 0.30, 0.10, 1.0)
            ] as CFArray,
            locations: [0.0, 0.48, 1.0]
        ) {
            ctx.drawRadialGradient(
                grad,
                startCenter: CGPoint(x: nailCenter.x - 1.6, y: nailCenter.y + 1.8),
                startRadius: 0.4,
                endCenter: nailCenter,
                endRadius: nailRadius,
                options: [.drawsAfterEndLocation]
            )
        }
        ctx.restoreGState()

        ctx.setStrokeColor(rgba(0.32, 0.22, 0.07, 0.65))
        ctx.setLineWidth(0.7)
        ctx.strokeEllipse(in: nailRect)
    }

    // MARK: - 2. Washi Tape

    private nonisolated static func drawWashiTape(in ctx: CGContext, frameRect: CGRect, widgetID: UUID) {
        let bytes = uuidBytes(widgetID)
        let tapeLength = min(44.0, max(24.0, frameRect.width * 0.22))
        let tapeWidth: CGFloat = min(13.5, max(9.5, frameRect.width * 0.055))

        // Deterministic subtle colorway variation between warm cream and muted terracotta.
        let useTerracotta = (bytes[2] & 1) == 1
        let baseColor = useTerracotta
            ? rgba(0.84, 0.58, 0.46, 0.80)
            : rgba(0.93, 0.88, 0.77, 0.84)
        let stripeColor = useTerracotta
            ? rgba(0.97, 0.92, 0.85, 0.26)
            : rgba(0.74, 0.56, 0.44, 0.22)
        let edgeStroke = useTerracotta
            ? rgba(0.62, 0.38, 0.28, 0.28)
            : rgba(0.70, 0.63, 0.50, 0.30)

        let leftAngleJitter = (CGFloat(bytes[3]) / 255.0 - 0.5) * 0.12
        let rightAngleJitter = (CGFloat(bytes[4]) / 255.0 - 0.5) * 0.12

        let strips: [(CGPoint, CGFloat, UInt64)] = [
            (
                CGPoint(x: frameRect.minX + tapeLength * 0.26, y: frameRect.maxY - 1.5),
                0.38 + leftAngleJitter, // angled neatly across top-left corner
                UInt64(bytes[5]) ^ 0x11
            ),
            (
                CGPoint(x: frameRect.maxX - tapeLength * 0.26, y: frameRect.maxY - 1.5),
                -0.38 + rightAngleJitter, // mirrored across top-right corner
                UInt64(bytes[6]) ^ 0x29
            )
        ]

        for (center, angle, stripSeed) in strips {
            ctx.saveGState()
            ctx.translateBy(x: center.x, y: center.y)
            ctx.rotate(by: angle)

            let path = makeSerratedTapePath(length: tapeLength, width: tapeWidth, seed: stripSeed)

            // Soft paper contact shadow.
            ctx.saveGState()
            ctx.setShadow(offset: CGSize(width: 0.6, height: -1.4), blur: 2.2, color: rgba(0, 0, 0, 0.18))
            ctx.setFillColor(baseColor)
            ctx.addPath(path)
            ctx.fillPath()
            ctx.restoreGState()

            // Clip to serrated silhouette for subtle rice-paper fibers & translucent diagonal motif.
            ctx.addPath(path)
            ctx.clip()

            let localBounds = CGRect(x: -tapeLength * 0.5, y: -tapeWidth * 0.5, width: tapeLength, height: tapeWidth)
            ctx.setStrokeColor(stripeColor)
            ctx.setLineWidth(1.4)
            var sx = localBounds.minX - tapeWidth
            while sx < localBounds.maxX + tapeWidth {
                ctx.move(to: CGPoint(x: sx, y: localBounds.minY))
                ctx.addLine(to: CGPoint(x: sx + tapeWidth * 0.9, y: localBounds.maxY))
                sx += 5.5
            }
            ctx.strokePath()

            // Fine horizontal washi paper fibers.
            ctx.setStrokeColor(rgba(1.0, 0.99, 0.95, 0.22))
            ctx.setLineWidth(0.5)
            for row in stride(from: -tapeWidth * 0.36, through: tapeWidth * 0.36, by: 2.4) {
                ctx.move(to: CGPoint(x: localBounds.minX, y: row))
                ctx.addLine(to: CGPoint(x: localBounds.maxX, y: row + 0.3))
            }
            ctx.strokePath()

            ctx.setStrokeColor(edgeStroke)
            ctx.setLineWidth(0.6)
            ctx.addPath(path)
            ctx.strokePath()

            ctx.restoreGState()
        }
    }

    private nonisolated static func makeSerratedTapePath(length: CGFloat, width: CGFloat, seed: UInt64) -> CGPath {
        let halfL = length * 0.5
        let halfW = width * 0.5
        let teeth = 5
        let toothStep = width / CGFloat(teeth)
        let path = CGMutablePath()

        path.move(to: CGPoint(x: -halfL, y: -halfW))
        path.addLine(to: CGPoint(x: halfL, y: -halfW))

        // Right torn serrated edge (bottom -> top).
        for i in 0..<teeth {
            let yMid = -halfW + (CGFloat(i) + 0.5) * toothStep
            let yTop = -halfW + CGFloat(i + 1) * toothStep
            let notch = 1.6 + CGFloat((seed &+ UInt64(i * 7)) % 3) * 0.55
            path.addLine(to: CGPoint(x: halfL - notch, y: yMid))
            path.addLine(to: CGPoint(x: halfL + ((i % 2 == 0) ? 0.4 : -0.4), y: yTop))
        }

        path.addLine(to: CGPoint(x: -halfL, y: halfW))

        // Left torn serrated edge (top -> bottom).
        for i in stride(from: teeth - 1, through: 0, by: -1) {
            let yMid = -halfW + (CGFloat(i) + 0.5) * toothStep
            let yBot = -halfW + CGFloat(i) * toothStep
            let notch = 1.6 + CGFloat((seed &+ UInt64(i * 11 + 3)) % 3) * 0.55
            path.addLine(to: CGPoint(x: -halfL + notch, y: yMid))
            path.addLine(to: CGPoint(x: -halfL + ((i % 2 == 0) ? -0.4 : 0.4), y: yBot))
        }

        path.closeSubpath()
        return path
    }

    // MARK: - 3. Pushpin

    private nonisolated static func drawPushpin(in ctx: CGContext, frameRect: CGRect, widgetID: UUID) {
        let bytes = uuidBytes(widgetID)
        let palettes: [(r: CGFloat, g: CGFloat, b: CGFloat)] = [
            (0.79, 0.28, 0.24), // classic vermilion
            (0.26, 0.43, 0.57), // muted slate blue
            (0.78, 0.58, 0.22), // warm ochre
            (0.30, 0.47, 0.36), // forest sage
            (0.24, 0.25, 0.27)  // matte charcoal
        ]
        let tint = palettes[Int(bytes[0]) % palettes.count]
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

        let pinEntry = CGPoint(x: frameRect.midX, y: frameRect.maxY - 2.5)
        let flangeCenter = CGPoint(x: pinEntry.x, y: pinEntry.y + 4.0)
        let capCenter = CGPoint(x: pinEntry.x - 1.2, y: pinEntry.y + 8.8)

        // Angled metallic needle shadow cast down-right onto the frame edge.
        ctx.saveGState()
        ctx.setStrokeColor(rgba(0, 0, 0, 0.32))
        ctx.setLineWidth(2.4)
        ctx.setLineCap(.round)
        ctx.setShadow(offset: CGSize(width: 0.5, height: -0.5), blur: 2.0, color: rgba(0, 0, 0, 0.25))
        ctx.move(to: pinEntry)
        ctx.addLine(to: CGPoint(x: pinEntry.x + 8.5, y: pinEntry.y - 6.5))
        ctx.strokePath()
        ctx.restoreGState()

        // Tiny metallic needle glint entering the paper/frame.
        ctx.saveGState()
        ctx.setStrokeColor(rgba(0.84, 0.86, 0.90, 0.95))
        ctx.setLineWidth(1.5)
        ctx.setLineCap(.round)
        ctx.move(to: pinEntry)
        ctx.addLine(to: CGPoint(x: pinEntry.x, y: flangeCenter.y - 2.0))
        ctx.strokePath()
        ctx.restoreGState()

        // Lower collar / flange disc with soft ambient occlusion shadow.
        let flangeRadius: CGFloat = 6.2
        let flangeRect = CGRect(
            x: flangeCenter.x - flangeRadius,
            y: flangeCenter.y - flangeRadius,
            width: flangeRadius * 2,
            height: flangeRadius * 2
        )
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 1.8, height: -3.2), blur: 3.6, color: rgba(0, 0, 0, 0.38))
        ctx.setFillColor(rgba(tint.r * 0.78, tint.g * 0.78, tint.b * 0.78, 1.0))
        ctx.fillEllipse(in: flangeRect)
        ctx.restoreGState()

        ctx.saveGState()
        ctx.addEllipse(in: flangeRect)
        ctx.clip()
        if let grad = CGGradient(
            colorsSpace: colorSpace,
            colors: [
                rgba(min(1, tint.r + 0.16), min(1, tint.g + 0.16), min(1, tint.b + 0.16), 1.0),
                rgba(tint.r * 0.86, tint.g * 0.86, tint.b * 0.86, 1.0),
                rgba(tint.r * 0.50, tint.g * 0.50, tint.b * 0.50, 1.0)
            ] as CFArray,
            locations: [0.0, 0.55, 1.0]
        ) {
            ctx.drawRadialGradient(
                grad,
                startCenter: CGPoint(x: flangeCenter.x - 2.0, y: flangeCenter.y + 2.2),
                startRadius: 0.5,
                endCenter: flangeCenter,
                endRadius: flangeRadius,
                options: [.drawsAfterEndLocation]
            )
        }
        ctx.restoreGState()

        // Short tapered waist neck between flange and top head.
        let waistPath = CGMutablePath()
        waistPath.move(to: CGPoint(x: flangeCenter.x - 3.6, y: flangeCenter.y + 1.0))
        waistPath.addLine(to: CGPoint(x: capCenter.x - 3.2, y: capCenter.y - 1.0))
        waistPath.addLine(to: CGPoint(x: capCenter.x + 3.2, y: capCenter.y - 1.0))
        waistPath.addLine(to: CGPoint(x: flangeCenter.x + 3.6, y: flangeCenter.y + 1.0))
        waistPath.closeSubpath()
        ctx.setFillColor(rgba(tint.r * 0.68, tint.g * 0.68, tint.b * 0.68, 1.0))
        ctx.addPath(waistPath)
        ctx.fillPath()

        // Matte domed upper pushpin head.
        let capRadius: CGFloat = 5.4
        let capRect = CGRect(
            x: capCenter.x - capRadius,
            y: capCenter.y - capRadius,
            width: capRadius * 2,
            height: capRadius * 2
        )
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 1.0, height: -1.8), blur: 2.2, color: rgba(0, 0, 0, 0.30))
        ctx.setFillColor(rgba(tint.r, tint.g, tint.b, 1.0))
        ctx.fillEllipse(in: capRect)
        ctx.restoreGState()

        ctx.saveGState()
        ctx.addEllipse(in: capRect)
        ctx.clip()
        if let capGrad = CGGradient(
            colorsSpace: colorSpace,
            colors: [
                rgba(min(1, tint.r + 0.28), min(1, tint.g + 0.28), min(1, tint.b + 0.28), 1.0),
                rgba(tint.r, tint.g, tint.b, 1.0),
                rgba(tint.r * 0.58, tint.g * 0.58, tint.b * 0.58, 1.0)
            ] as CFArray,
            locations: [0.0, 0.52, 1.0]
        ) {
            ctx.drawRadialGradient(
                capGrad,
                startCenter: CGPoint(x: capCenter.x - 2.0, y: capCenter.y + 2.2),
                startRadius: 0.4,
                endCenter: capCenter,
                endRadius: capRadius,
                options: [.drawsAfterEndLocation]
            )
        }
        ctx.restoreGState()

        ctx.setStrokeColor(rgba(0, 0, 0, 0.22))
        ctx.setLineWidth(0.6)
        ctx.strokeEllipse(in: capRect)
    }

    // MARK: - 4. Fridge Magnet

    private nonisolated static func drawFridgeMagnet(in ctx: CGContext, frameRect: CGRect, widgetID: UUID) {
        let bytes = uuidBytes(widgetID)
        let palettes: [(r: CGFloat, g: CGFloat, b: CGFloat)] = [
            (0.92, 0.89, 0.84), // matte warm ceramic cream
            (0.24, 0.39, 0.55), // cobalt enamel
            (0.76, 0.40, 0.30), // terracotta enamel
            (0.35, 0.49, 0.40), // sage enamel
            (0.21, 0.22, 0.24)  // graphite enamel
        ]
        let tint = palettes[Int(bytes[1]) % palettes.count]
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

        let radius: CGFloat = 10.2
        let center = CGPoint(x: frameRect.midX, y: frameRect.maxY - 2.2)
        let discRect = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)

        // Soft directional drop shadow beneath the thick enamel disc.
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 1.6, height: -3.2), blur: 4.5, color: rgba(0, 0, 0, 0.36))
        ctx.setFillColor(rgba(0.62, 0.64, 0.68, 1.0))
        ctx.fillEllipse(in: discRect)
        ctx.restoreGState()

        // Subtle brushed chrome outer bezel ring.
        let innerRect = discRect.insetBy(dx: 1.2, dy: 1.2)
        ctx.saveGState()
        ctx.addEllipse(in: discRect)
        ctx.clip()
        if let rimGrad = CGGradient(
            colorsSpace: colorSpace,
            colors: [
                rgba(0.92, 0.93, 0.95, 1.0),
                rgba(0.60, 0.62, 0.66, 1.0),
                rgba(0.35, 0.37, 0.40, 1.0)
            ] as CFArray,
            locations: [0.0, 0.55, 1.0]
        ) {
            ctx.drawLinearGradient(
                rimGrad,
                start: CGPoint(x: discRect.minX, y: discRect.maxY),
                end: CGPoint(x: discRect.maxX, y: discRect.minY),
                options: []
            )
        }
        ctx.restoreGState()

        // Domed enamel face.
        ctx.saveGState()
        ctx.addEllipse(in: innerRect)
        ctx.clip()
        if let enamelGrad = CGGradient(
            colorsSpace: colorSpace,
            colors: [
                rgba(min(1, tint.r + 0.18), min(1, tint.g + 0.18), min(1, tint.b + 0.18), 1.0),
                rgba(tint.r, tint.g, tint.b, 1.0),
                rgba(tint.r * 0.66, tint.g * 0.66, tint.b * 0.66, 1.0)
            ] as CFArray,
            locations: [0.0, 0.55, 1.0]
        ) {
            ctx.drawRadialGradient(
                enamelGrad,
                startCenter: CGPoint(x: center.x - radius * 0.34, y: center.y + radius * 0.36),
                startRadius: 0.8,
                endCenter: center,
                endRadius: radius,
                options: [.drawsAfterEndLocation]
            )
        }

        // Curved soft directional highlight across upper-left dome.
        let highlightRect = CGRect(
            x: center.x - radius * 0.56,
            y: center.y + radius * 0.16,
            width: radius * 0.92,
            height: radius * 0.54
        )
        ctx.setFillColor(rgba(1.0, 1.0, 1.0, 0.34))
        ctx.fillEllipse(in: highlightRect)
        ctx.restoreGState()

        ctx.setStrokeColor(rgba(0, 0, 0, 0.24))
        ctx.setLineWidth(0.65)
        ctx.strokeEllipse(in: discRect)
    }

    // MARK: - 5. Bulldog Clip

    private nonisolated static func drawBulldogClip(in ctx: CGContext, frameRect: CGRect) {
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
        let midX = frameRect.midX
        let topY = frameRect.maxY

        // 1. Stamped brushed-steel upper handle with round hanging eyelet.
        let handlePath = CGMutablePath()
        handlePath.move(to: CGPoint(x: midX - 9.5, y: topY + 6.0))
        handlePath.addCurve(
            to: CGPoint(x: midX - 6.0, y: topY + 21.5),
            control1: CGPoint(x: midX - 11.5, y: topY + 14.0),
            control2: CGPoint(x: midX - 10.0, y: topY + 21.5)
        )
        handlePath.addLine(to: CGPoint(x: midX + 6.0, y: topY + 21.5))
        handlePath.addCurve(
            to: CGPoint(x: midX + 9.5, y: topY + 6.0),
            control1: CGPoint(x: midX + 10.0, y: topY + 21.5),
            control2: CGPoint(x: midX + 11.5, y: topY + 14.0)
        )
        handlePath.closeSubpath()

        let eyeletRect = CGRect(x: midX - 3.1, y: topY + 13.6, width: 6.2, height: 5.4)
        let handleWithHole = CGMutablePath()
        handleWithHole.addPath(handlePath)
        handleWithHole.addEllipse(in: eyeletRect)

        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 1.2, height: -2.2), blur: 3.0, color: rgba(0, 0, 0, 0.30))
        ctx.setFillColor(rgba(0.74, 0.76, 0.80, 1.0))
        ctx.addPath(handleWithHole)
        ctx.fillPath(using: .evenOdd)
        ctx.restoreGState()

        ctx.saveGState()
        ctx.addPath(handleWithHole)
        ctx.clip(using: .evenOdd)
        if let steelGrad = CGGradient(
            colorsSpace: colorSpace,
            colors: [
                rgba(0.62, 0.65, 0.69, 1.0),
                rgba(0.91, 0.93, 0.95, 1.0),
                rgba(0.70, 0.73, 0.77, 1.0),
                rgba(0.48, 0.50, 0.54, 1.0)
            ] as CFArray,
            locations: [0.0, 0.34, 0.68, 1.0]
        ) {
            ctx.drawLinearGradient(
                steelGrad,
                start: CGPoint(x: midX - 11, y: topY + 21),
                end: CGPoint(x: midX + 11, y: topY + 6),
                options: []
            )
        }
        ctx.restoreGState()

        ctx.setStrokeColor(rgba(0.28, 0.30, 0.34, 0.72))
        ctx.setLineWidth(0.75)
        ctx.addPath(handlePath)
        ctx.strokePath()
        ctx.strokeEllipse(in: eyeletRect)

        // 2. Clamping jaw body gripping over the top center of the frame.
        let jawWidth: CGFloat = min(34.0, max(24.0, frameRect.width * 0.14))
        let halfJaw = jawWidth * 0.5
        let jawTopY = topY + 4.5
        let jawBottomY = topY - 9.5

        let jawPath = CGMutablePath()
        jawPath.move(to: CGPoint(x: midX - halfJaw * 0.72, y: jawTopY))
        jawPath.addLine(to: CGPoint(x: midX + halfJaw * 0.72, y: jawTopY))
        jawPath.addLine(to: CGPoint(x: midX + halfJaw, y: jawBottomY + 2.0))
        jawPath.addQuadCurve(
            to: CGPoint(x: midX + halfJaw - 2.0, y: jawBottomY),
            control: CGPoint(x: midX + halfJaw, y: jawBottomY)
        )
        jawPath.addLine(to: CGPoint(x: midX - halfJaw + 2.0, y: jawBottomY))
        jawPath.addQuadCurve(
            to: CGPoint(x: midX - halfJaw, y: jawBottomY + 2.0),
            control: CGPoint(x: midX - halfJaw, y: jawBottomY)
        )
        jawPath.closeSubpath()

        // Cast shadow onto the frame below the steel jaw.
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0.8, height: -2.8), blur: 3.4, color: rgba(0, 0, 0, 0.38))
        ctx.setFillColor(rgba(0.76, 0.78, 0.82, 1.0))
        ctx.addPath(jawPath)
        ctx.fillPath()
        ctx.restoreGState()

        // Brushed steel gradient across the clamping plate.
        ctx.saveGState()
        ctx.addPath(jawPath)
        ctx.clip()
        if let jawGrad = CGGradient(
            colorsSpace: colorSpace,
            colors: [
                rgba(0.54, 0.57, 0.61, 1.0),
                rgba(0.93, 0.95, 0.97, 1.0),
                rgba(0.76, 0.79, 0.83, 1.0),
                rgba(0.86, 0.88, 0.91, 1.0),
                rgba(0.45, 0.48, 0.52, 1.0)
            ] as CFArray,
            locations: [0.0, 0.24, 0.55, 0.82, 1.0]
        ) {
            ctx.drawLinearGradient(
                jawGrad,
                start: CGPoint(x: midX - halfJaw, y: jawTopY),
                end: CGPoint(x: midX + halfJaw, y: jawBottomY),
                options: []
            )
        }

        // Rolled bottom clamping lip highlight & subtle crease.
        ctx.setFillColor(rgba(1.0, 1.0, 1.0, 0.45))
        ctx.fill(CGRect(x: midX - halfJaw, y: jawBottomY + 1.8, width: jawWidth, height: 1.4))
        ctx.setFillColor(rgba(0.20, 0.22, 0.25, 0.35))
        ctx.fill(CGRect(x: midX - halfJaw, y: jawBottomY, width: jawWidth, height: 1.5))
        ctx.restoreGState()

        ctx.setStrokeColor(rgba(0.26, 0.28, 0.32, 0.75))
        ctx.setLineWidth(0.75)
        ctx.addPath(jawPath)
        ctx.strokePath()

        // 3. Cylindrical spring hinge barrel across the pivot line.
        let barrelRect = CGRect(x: midX - halfJaw * 0.78, y: topY + 2.4, width: jawWidth * 0.78, height: 5.2)
        let barrelPath = CGPath(roundedRect: barrelRect, cornerWidth: 2.4, cornerHeight: 2.4, transform: nil)
        ctx.saveGState()
        ctx.addPath(barrelPath)
        ctx.clip()
        if let barrelGrad = CGGradient(
            colorsSpace: colorSpace,
            colors: [
                rgba(0.32, 0.34, 0.38, 1.0),
                rgba(0.95, 0.96, 0.98, 1.0),
                rgba(0.58, 0.61, 0.66, 1.0),
                rgba(0.24, 0.26, 0.30, 1.0)
            ] as CFArray,
            locations: [0.0, 0.32, 0.66, 1.0]
        ) {
            ctx.drawLinearGradient(
                barrelGrad,
                start: CGPoint(x: barrelRect.midX, y: barrelRect.maxY),
                end: CGPoint(x: barrelRect.midX, y: barrelRect.minY),
                options: []
            )
        }
        ctx.restoreGState()

        ctx.setStrokeColor(rgba(0.22, 0.24, 0.28, 0.80))
        ctx.setLineWidth(0.7)
        ctx.addPath(barrelPath)
        ctx.strokePath()
    }

    // MARK: - Helpers

    private nonisolated static func uuidBytes(_ id: UUID) -> [UInt8] {
        withUnsafeBytes(of: id.uuid) { Array($0) }
    }

    private nonisolated static func rgba(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat) -> CGColor {
        CGColor(srgbRed: r, green: g, blue: b, alpha: a)
    }
}
