import AppKit
import CoreGraphics
import QuartzCore
import Vision

// MARK: - Detected Eye Pair

/// Normalized eye-pair geometry in bottom-left image coordinates (`0...1`),
/// with `leftEyeCenter.x <= rightEyeCenter.x` (viewer-left ordering).
struct DetectedEyePair: Codable, Equatable, Sendable {
    var leftEyeCenter: CGPoint
    var rightEyeCenter: CGPoint
    /// Base eye diameter as a fraction of `min(imageRect.width, imageRect.height)`.
    var baseDiameter: CGFloat
    var isPet: Bool

    static let minimumDiameter: CGFloat = 0.02
    static let maximumDiameter: CGFloat = 0.45
    static let fallbackPreviewPair = DetectedEyePair(
        leftEyeCenter: CGPoint(x: 0.36, y: 0.58),
        rightEyeCenter: CGPoint(x: 0.64, y: 0.58),
        baseDiameter: 0.14
    )

    init(leftEyeCenter: CGPoint, rightEyeCenter: CGPoint, baseDiameter: CGFloat, isPet: Bool = false) {
        let left = Self.clampPoint(leftEyeCenter), right = Self.clampPoint(rightEyeCenter)
        (self.leftEyeCenter, self.rightEyeCenter) = left.x <= right.x ? (left, right) : (right, left)
        self.baseDiameter = Self.clampDiameter(baseDiameter)
        self.isPet = isPet
    }

    enum CodingKeys: String, CodingKey { case leftEyeCenter, rightEyeCenter, baseDiameter, isPet }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            leftEyeCenter: try c.decodeIfPresent(CGPoint.self, forKey: .leftEyeCenter) ?? CGPoint(x: 0.36, y: 0.58),
            rightEyeCenter: try c.decodeIfPresent(CGPoint.self, forKey: .rightEyeCenter) ?? CGPoint(x: 0.64, y: 0.58),
            baseDiameter: try c.decodeIfPresent(CGFloat.self, forKey: .baseDiameter) ?? 0.12,
            isPet: try c.decodeIfPresent(Bool.self, forKey: .isPet) ?? false
        )
    }

    var midpoint: CGPoint { CGPoint(x: (leftEyeCenter.x + rightEyeCenter.x) * 0.5, y: (leftEyeCenter.y + rightEyeCenter.y) * 0.5) }

    func clamped() -> DetectedEyePair {
        DetectedEyePair(leftEyeCenter: leftEyeCenter, rightEyeCenter: rightEyeCenter, baseDiameter: baseDiameter, isPet: isPet)
    }

    static func clampPoint(_ p: CGPoint) -> CGPoint {
        CGPoint(x: AppStoreGraphics.clampFinite(p.x, min: 0, max: 1, fallback: 0.5), y: AppStoreGraphics.clampFinite(p.y, min: 0, max: 1, fallback: 0.5))
    }

    static func clampDiameter(_ d: CGFloat) -> CGFloat {
        AppStoreGraphics.clampFinite(d, min: minimumDiameter, max: maximumDiameter, fallback: 0.12)
    }
}

// MARK: - Vision Face & Pet Detector

/// Runs Apple Vision face-landmark and pet detection off the main actor with a bounded LRU cache.
actor GooglyEyesFaceDetector {
    static let shared = GooglyEyesFaceDetector()
    static let maxCacheEntries = 256

    private struct CacheKey: Hashable {
        let filename: String
        let width, height: Int
    }

    private var cache: [CacheKey: [DetectedEyePair]] = [:]
    private var accessOrder: [CacheKey] = []

    var cachedEntryCount: Int { cache.count }

    func cachedPairs(for filename: String, imageSize: CGSize) -> [DetectedEyePair]? {
        let key = CacheKey(filename: filename, width: max(0, Int(imageSize.width.rounded())), height: max(0, Int(imageSize.height.rounded())))
        guard let hit = cache[key] else { return nil }
        touch(key)
        return hit
    }

    func clearCache() {
        cache.removeAll()
        accessOrder.removeAll()
    }

    func detectEyePairs(in image: NSImage, filename: String) async -> [DetectedEyePair] {
        guard let cgImage = AppStoreGraphics.cgImage(from: image) else { return [] }
        return await detectEyePairs(in: cgImage, filename: filename)
    }

    func detectEyePairs(in cgImage: CGImage, filename: String) async -> [DetectedEyePair] {
        let size = CGSize(width: cgImage.width, height: cgImage.height)
        guard size.width >= 16, size.height >= 16 else { return [] }
        let key = CacheKey(filename: filename, width: cgImage.width, height: cgImage.height)
        if let cached = cache[key] {
            touch(key)
            return cached
        }
        let detected = Self.runVisionDetection(on: cgImage, imageSize: size)
        touch(key)
        cache[key] = detected
        while accessOrder.count > Self.maxCacheEntries { cache.removeValue(forKey: accessOrder.removeFirst()) }
        return detected
    }

    private func touch(_ key: CacheKey) {
        if let idx = accessOrder.firstIndex(of: key) { accessOrder.remove(at: idx) }
        accessOrder.append(key)
    }

    private static func runVisionDetection(on cgImage: CGImage, imageSize: CGSize) -> [DetectedEyePair] {
        let handler = VNImageRequestHandler(cgImage: cgImage, orientation: .up, options: [:])
        var pairs: [DetectedEyePair] = []
        var humanBoxes: [CGRect] = []

        let faceReq = VNDetectFaceLandmarksRequest()
        if (try? handler.perform([faceReq])) != nil {
            for face in faceReq.results ?? [] {
                humanBoxes.append(face.boundingBox)
                if let pair = extractHumanEyePair(from: face, imageSize: imageSize) { pairs.append(pair) }
            }
        }

        let animalReq = VNRecognizeAnimalsRequest()
        var animalBoxes: [CGRect] = []
        if (try? handler.perform([animalReq])) != nil {
            for obs in animalReq.results ?? [] {
                let isPet = obs.labels.contains {
                    let id = $0.identifier.lowercased()
                    return (id == "cat" || id == "dog") && $0.confidence >= 0.35
                }
                if isPet, !humanBoxes.contains(where: { intersectionRatio($0, obs.boundingBox) > 0.55 }) {
                    animalBoxes.append(obs.boundingBox)
                }
            }
        }

        if !animalBoxes.isEmpty {
            let poseReq = VNDetectAnimalBodyPoseRequest()
            let poses = ((try? handler.perform([poseReq])) != nil ? poseReq.results : nil) ?? []
            for box in animalBoxes {
                pairs.append(extractAnimalPoseEyePair(from: poses, inside: box, imageSize: imageSize) ?? estimatePetEyePair(from: box, imageSize: imageSize))
            }
        }

        return pairs.sorted {
            abs($0.midpoint.x - $1.midpoint.x) > 0.005 ? $0.midpoint.x < $1.midpoint.x : $0.midpoint.y > $1.midpoint.y
        }
    }

    private static func extractHumanEyePair(from face: VNFaceObservation, imageSize: CGSize) -> DetectedEyePair? {
        let box = face.boundingBox
        guard box.width > 0.01, box.height > 0.01 else { return nil }
        let left, right: CGPoint
        if let l = centroid(of: face.landmarks?.leftPupil, in: box) ?? centroid(of: face.landmarks?.leftEye, in: box),
           let r = centroid(of: face.landmarks?.rightPupil, in: box) ?? centroid(of: face.landmarks?.rightEye, in: box) {
            (left, right) = (l, r)
        } else {
            left = CGPoint(x: box.minX + box.width * 0.32, y: box.minY + box.height * 0.62)
            right = CGPoint(x: box.minX + box.width * 0.68, y: box.minY + box.height * 0.62)
        }
        return DetectedEyePair(leftEyeCenter: left, rightEyeCenter: right, baseDiameter: eyeDiameter(left: left, right: right, imageSize: imageSize, scaleFactor: 0.44))
    }

    private static func centroid(of region: VNFaceLandmarkRegion2D?, in box: CGRect) -> CGPoint? {
        guard let region, region.pointCount > 0 else { return nil }
        let pts = region.normalizedPoints
        let sum = pts.reduce(CGPoint.zero) { CGPoint(x: $0.x + $1.x, y: $0.y + $1.y) }
        let n = CGFloat(pts.count)
        return DetectedEyePair.clampPoint(CGPoint(x: box.minX + (sum.x / n) * box.width, y: box.minY + (sum.y / n) * box.height))
    }

    private static func extractAnimalPoseEyePair(from poses: [VNAnimalBodyPoseObservation], inside box: CGRect, imageSize: CGSize) -> DetectedEyePair? {
        let expanded = box.insetBy(dx: -0.04, dy: -0.04)
        for pose in poses {
            guard let l = try? pose.recognizedPoint(.leftEye), let r = try? pose.recognizedPoint(.rightEye),
                  l.confidence >= 0.3, r.confidence >= 0.3,
                  expanded.contains(l.location), expanded.contains(r.location),
                  hypot(l.location.x - r.location.x, l.location.y - r.location.y) > 0.015 else { continue }
            return DetectedEyePair(leftEyeCenter: l.location, rightEyeCenter: r.location, baseDiameter: eyeDiameter(left: l.location, right: r.location, imageSize: imageSize, scaleFactor: 0.48), isPet: true)
        }
        return nil
    }

    static func estimatePetEyePair(from box: CGRect, imageSize: CGSize) -> DetectedEyePair {
        let wide = (box.width / max(box.height, 0.001)) > 1.25
        let y = box.minY + box.height * (wide ? 0.74 : 0.71)
        let halfSpan = box.width * (wide ? 0.09 : 0.13)
        let left = CGPoint(x: box.midX - halfSpan, y: y), right = CGPoint(x: box.midX + halfSpan, y: y)
        return DetectedEyePair(leftEyeCenter: left, rightEyeCenter: right, baseDiameter: eyeDiameter(left: left, right: right, imageSize: imageSize, scaleFactor: 0.46), isPet: true)
    }

    private static func eyeDiameter(left: CGPoint, right: CGPoint, imageSize: CGSize, scaleFactor: CGFloat) -> CGFloat {
        let minDim = max(1, min(imageSize.width, imageSize.height))
        let pxDist = hypot((right.x - left.x) * imageSize.width, (right.y - left.y) * imageSize.height)
        return AppStoreGraphics.clamp((pxDist / minDim) * scaleFactor, min: 0.04, max: 0.28)
    }

    private static func intersectionRatio(_ a: CGRect, _ b: CGRect) -> CGFloat {
        let inter = a.intersection(b)
        guard !inter.isNull, !inter.isEmpty else { return 0 }
        let minArea = min(a.width * a.height, b.width * b.height)
        return minArea > 0 ? (inter.width * inter.height) / minArea : 0
    }
}

// MARK: - Googly Eyes Overlay Controller

/// Interactive `CALayer` googly-eye overlay driven by `DesktopPointerMonitor.shared`
/// and render-server `CAKeyframeAnimation` wobble/blink (zero idle timers).
@MainActor
final class GooglyEyesOverlayController {
    private static let blinkAnimationKey = "googlySleepyBlink"
    private static let wobbleAnimationKey = "googlyPupilWobble"

    private enum Palette {
        static let scleraFill = AppStoreGraphics.sRGBColor(0.98, 0.975, 0.96)
        static let scleraStroke = AppStoreGraphics.sRGBColor(0.12, 0.12, 0.12, 0.24)
        static let defaultIris = AppStoreGraphics.sRGBColor(0.08, 0.08, 0.08)
        static let pupilCore = AppStoreGraphics.sRGBColor(0.06, 0.06, 0.06, 0.92)
        static let catchlight = AppStoreGraphics.sRGBColor(1, 1, 1, 0.92)
        static let domeHighlight = AppStoreGraphics.sRGBColor(1, 1, 1, 0.32)
        static let eyelidFill = AppStoreGraphics.sRGBColor(0.91, 0.87, 0.82, 0.96)
        static let eyelidStroke = AppStoreGraphics.sRGBColor(0.15, 0.15, 0.15, 0.55)
        static let rimColors: CFArray = [
            AppStoreGraphics.sRGBColor(0, 0, 0, 0),
            AppStoreGraphics.sRGBColor(0, 0, 0, 0),
            AppStoreGraphics.sRGBColor(0, 0, 0, 0.10)
        ] as CFArray
    }

    private struct EyeLayout {
        let pairIndex: Int
        let center, restOffset: CGPoint
        let diameter, maxTravel: CGFloat
    }

    private struct EyeNode {
        let layout: EyeLayout
        let rootLayer, pupilCarrierLayer: CALayer
        let eyelidLayer: CALayer?
        let interiorMid: CGFloat
    }

    let containerLayer = CALayer()
    var convertScreenPointToLocal: ((CGPoint) -> CGPoint)?
    var reduceMotionOverride: Bool? { didSet { handleReduceMotionChange() } }

    private var pointerObserverID: UUID?
    private var reduceMotionObserver: NSObjectProtocol?
    private var eyeNodes: [EyeNode] = []

    private(set) var effectiveSettings: GooglyEyesSettings?
    private(set) var clampedPairs: [DetectedEyePair] = []
    private(set) var currentImageRect: CGRect = .zero

    var isAttached: Bool { containerLayer.superlayer != nil }
    var isTrackingPointer: Bool { pointerObserverID != nil }
    var renderedEyeCount: Int { eyeNodes.count }
    var effectiveReduceMotion: Bool { reduceMotionOverride ?? NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    init() {
        containerLayer.masksToBounds = false
        containerLayer.zPosition = 50
    }

    // MARK: - Free vs Pro Resolution & Lifecycle

    nonisolated static func resolvedSettings(_ settings: GooglyEyesSettings?, isPro: Bool, allowProPreview: Bool = false) -> GooglyEyesSettings? {
        guard let settings, settings.isEnabled else { return nil }
        return (isPro || allowProPreview)
            ? GooglyEyesSettings(isEnabled: true, style: settings.style, scale: settings.scale, irisColorHex: settings.irisColorHex)
            : GooglyEyesSettings(isEnabled: true)
    }

    func attach(to parentLayer: CALayer) {
        if containerLayer.superlayer !== parentLayer {
            containerLayer.removeFromSuperlayer()
            parentLayer.addSublayer(containerLayer)
        }
        updateSubscriptions()
    }

    func detach() {
        clearEyeLayers()
        containerLayer.removeAllAnimations()
        containerLayer.removeFromSuperlayer()
        effectiveSettings = nil
        clampedPairs = []
        updateSubscriptions()
    }

    func configure(settings: GooglyEyesSettings?, pairs: [DetectedEyePair], imageRect: CGRect, isPro: Bool, allowProPreview: Bool = false) {
        currentImageRect = imageRect
        guard let resolved = Self.resolvedSettings(settings, isPro: isPro, allowProPreview: allowProPreview),
              !pairs.isEmpty, imageRect.width > 4, imageRect.height > 4 else {
            effectiveSettings = nil
            clampedPairs = []
            clearEyeLayers()
            containerLayer.isHidden = true
            updateSubscriptions()
            return
        }

        effectiveSettings = resolved
        clampedPairs = pairs.map { $0.clamped() }
        let scale = hostViewAndWindow()?.1.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        let irisColor = NSColor.fromHex(resolved.irisColorHex)?.cgColor ?? Palette.defaultIris
        let customIris = resolved.irisColorHex.uppercased() != GooglyEyesSettings.defaultIrisColorHex

        withoutImplicitActions {
            containerLayer.isHidden = false
            containerLayer.frame = imageRect
            clearEyeLayers()
            for layout in Self.resolvedEyeLayouts(pairs: clampedPairs, settings: resolved, size: imageRect.size, minDiameter: 8) {
                let node = buildEyeNode(layout: layout, style: resolved.style, irisColor: irisColor, customIris: customIris, scale: scale, reduced: effectiveReduceMotion)
                containerLayer.addSublayer(node.rootLayer)
                eyeNodes.append(node)
            }
        }
        updateSubscriptions()
        if !effectiveReduceMotion { updateGaze(forScreenPoint: NSEvent.mouseLocation) }
    }

    // MARK: - Drag & Drop Wobble

    @discardableResult
    func applyImpulse(velocity: CGVector, reduceMotion: Bool? = nil) -> Bool {
        guard !(reduceMotion ?? effectiveReduceMotion), !eyeNodes.isEmpty, velocity.dx.isFinite, velocity.dy.isFinite else { return false }
        let speed = hypot(velocity.dx, velocity.dy)
        guard speed > 1 else { return false }
        let dx = velocity.dx / speed, dy = velocity.dy / speed, strength = min(1.0, speed / 900.0)
        for (i, node) in eyeNodes.enumerated() {
            let amp = node.layout.maxTravel * (0.35 + 0.65 * strength)
            let sign: CGFloat = i.isMultiple(of: 2) ? 1 : -1
            installWobble(on: node.pupilCarrierLayer, ampX: -dx * amp - dy * amp * 0.18 * sign, ampY: -dy * amp + dx * amp * 0.18 * sign, duration: 0.68)
        }
        return true
    }

    @discardableResult
    func triggerDropWobble(reduceMotion: Bool? = nil) -> Bool {
        guard !(reduceMotion ?? effectiveReduceMotion), !eyeNodes.isEmpty else { return false }
        for (i, node) in eyeNodes.enumerated() {
            let sign: CGFloat = i.isMultiple(of: 2) ? 1 : -1
            installWobble(on: node.pupilCarrierLayer, ampX: node.layout.maxTravel * 0.42 * sign, ampY: -node.layout.maxTravel * 0.78, duration: 0.72)
        }
        return true
    }

    private func installWobble(on layer: CALayer, ampX: CGFloat, ampY: CGFloat, duration: CFTimeInterval) {
        let steps = 36
        let keyTimes = (0...steps).map { NSNumber(value: Double($0) / Double(steps)) }
        func axisAnim(_ keyPath: String, amp: CGFloat, freq: CGFloat) -> CAKeyframeAnimation {
            let anim = CAKeyframeAnimation(keyPath: keyPath)
            anim.values = (0...steps).map { i -> CGFloat in
                let t = (CGFloat(i) / CGFloat(steps)) * CGFloat(duration)
                return i == steps ? 0 : amp * exp(-5.4 * t) * sin(2 * .pi * freq * t)
            }
            anim.keyTimes = keyTimes
            anim.isAdditive = true
            return anim
        }
        let group = CAAnimationGroup()
        group.animations = [axisAnim("transform.translation.x", amp: ampX, freq: 3.1), axisAnim("transform.translation.y", amp: ampY, freq: 3.6)]
        group.duration = duration
        group.isRemovedOnCompletion = true
        layer.add(group, forKey: Self.wobbleAnimationKey)
    }

    // MARK: - Pointer Tracking & Gaze

    private var hasActiveOverlay: Bool { isAttached && effectiveSettings != nil && !eyeNodes.isEmpty }

    private func updateSubscriptions() {
        if hasActiveOverlay && reduceMotionObserver == nil {
            reduceMotionObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in Task { @MainActor [weak self] in self?.handleReduceMotionChange() } }
        } else if !hasActiveOverlay, let obs = reduceMotionObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
            reduceMotionObserver = nil
        }

        let shouldTrack = hasActiveOverlay && !effectiveReduceMotion
        if shouldTrack && pointerObserverID == nil {
            pointerObserverID = DesktopPointerMonitor.shared.addObserver(includeDragEvents: true) { [weak self] pt in
                self?.updateGaze(forScreenPoint: pt)
            }
        } else if !shouldTrack, let id = pointerObserverID {
            DesktopPointerMonitor.shared.removeObserver(id)
            pointerObserverID = nil
        }
    }

    private func handleReduceMotionChange() {
        updateSubscriptions()
        guard !eyeNodes.isEmpty else { return }
        let reduced = effectiveReduceMotion
        withoutImplicitActions {
            for node in eyeNodes {
                if reduced {
                    node.pupilCarrierLayer.removeAnimation(forKey: Self.wobbleAnimationKey)
                    node.eyelidLayer?.removeAnimation(forKey: Self.blinkAnimationKey)
                    node.pupilCarrierLayer.position = CGPoint(x: node.interiorMid + node.layout.restOffset.x, y: node.interiorMid + node.layout.restOffset.y)
                } else if effectiveSettings?.style == .sleepyBlink, let lid = node.eyelidLayer, lid.animation(forKey: Self.blinkAnimationKey) == nil {
                    lid.add(makeSleepyBlinkAnimation(pairIndex: node.layout.pairIndex), forKey: Self.blinkAnimationKey)
                }
            }
        }
    }

    func updateGaze(forScreenPoint screenPoint: CGPoint) {
        guard let settings = effectiveSettings, !eyeNodes.isEmpty, !effectiveReduceMotion else { return }
        let localPointer = resolveLocalPoint(fromScreenPoint: screenPoint)
        withoutImplicitActions {
            for node in eyeNodes {
                let offset = Self.pupilOffset(for: settings.style, eyeCenter: node.layout.center, maxTravel: node.layout.maxTravel, restOffset: node.layout.restOffset, pointerInContainer: localPointer)
                node.pupilCarrierLayer.position = CGPoint(x: node.interiorMid + offset.x, y: node.interiorMid + offset.y)
            }
        }
    }

    private func hostViewAndWindow() -> (NSView, NSWindow)? {
        var cursor: CALayer? = containerLayer
        while let layer = cursor {
            if let view = layer.delegate as? NSView, let window = view.window { return (view, window) }
            cursor = layer.superlayer
        }
        return nil
    }

    private func resolveLocalPoint(fromScreenPoint screenPoint: CGPoint) -> CGPoint? {
        if let custom = convertScreenPointToLocal { return custom(screenPoint) }
        guard let (view, window) = hostViewAndWindow() else { return nil }
        let viewPoint = view.convert(window.convertPoint(fromScreen: screenPoint), from: nil)
        return view.layer?.convert(viewPoint, to: containerLayer)
            ?? CGPoint(x: viewPoint.x - containerLayer.frame.origin.x, y: viewPoint.y - containerLayer.frame.origin.y)
    }

    // MARK: - Layer Construction

    private func clearEyeLayers() {
        for node in eyeNodes {
            node.pupilCarrierLayer.removeAllAnimations()
            node.eyelidLayer?.removeAllAnimations()
            node.rootLayer.removeFromSuperlayer()
        }
        eyeNodes.removeAll()
    }

    private func buildEyeNode(layout: EyeLayout, style: GooglyEyeStyle, irisColor: CGColor, customIris: Bool, scale: CGFloat, reduced: Bool) -> EyeNode {
        let d = layout.diameter
        let bounds = CGRect(origin: .zero, size: CGSize(width: d, height: d))

        let root = CALayer()
        root.bounds = bounds
        root.position = layout.center
        root.contentsScale = scale
        root.shadowColor = AppStoreGraphics.sRGBColor(0, 0, 0)
        root.shadowOpacity = 0.26
        root.shadowRadius = max(1.2, d * 0.08)
        root.shadowOffset = CGSize(width: 0, height: -max(0.8, d * 0.04))
        root.shadowPath = CGPath(ellipseIn: bounds, transform: nil)
        root.contents = Self.renderLayerImage(size: bounds.size, scale: scale) { Self.drawEyeSocket(in: $0, eyeRect: bounds, drawShadow: false) }

        // Circular cornerRadius clip avoids an offscreen CAShapeLayer mask pass per eye.
        let innerFrame = bounds.insetBy(dx: d * 0.03, dy: d * 0.03)
        let interiorMid = innerFrame.width * 0.5
        let interior = CALayer()
        interior.frame = innerFrame
        interior.cornerRadius = interiorMid
        interior.masksToBounds = true
        interior.contentsScale = scale
        root.addSublayer(interior)

        let pd = d * 0.46
        let pupilBounds = CGRect(origin: .zero, size: CGSize(width: pd, height: pd))
        let pupilCarrier = CALayer()
        pupilCarrier.bounds = pupilBounds
        pupilCarrier.position = CGPoint(x: interiorMid + layout.restOffset.x, y: interiorMid + layout.restOffset.y)
        pupilCarrier.contentsScale = scale
        pupilCarrier.contents = Self.renderLayerImage(size: pupilBounds.size, scale: scale) {
            Self.drawEyePupil(in: $0, pupilRect: pupilBounds, irisColor: irisColor, customIris: customIris)
        }
        interior.addSublayer(pupilCarrier)

        let sheen = CAShapeLayer()
        sheen.frame = CGRect(origin: .zero, size: innerFrame.size)
        sheen.path = CGPath(ellipseIn: CGRect(x: d * 0.17, y: d * 0.61, width: d * 0.44, height: d * 0.22), transform: nil)
        sheen.fillColor = Palette.domeHighlight
        sheen.contentsScale = scale
        interior.addSublayer(sheen)

        var eyelid: CALayer?
        if style == .sleepyBlink {
            let lid = CAShapeLayer()
            lid.anchorPoint = CGPoint(x: 0.5, y: 1.0)
            lid.bounds = CGRect(origin: .zero, size: innerFrame.size)
            lid.position = CGPoint(x: interiorMid, y: innerFrame.height)
            lid.path = CGPath(rect: CGRect(x: -2, y: 0, width: innerFrame.width + 4, height: innerFrame.height), transform: nil)
            lid.fillColor = Palette.eyelidFill
            lid.strokeColor = Palette.eyelidStroke
            lid.lineWidth = max(1.0, d * 0.05)
            lid.contentsScale = scale
            lid.transform = CATransform3DMakeScale(1, 0.40, 1)
            interior.addSublayer(lid)
            eyelid = lid
            if !reduced { lid.add(makeSleepyBlinkAnimation(pairIndex: layout.pairIndex), forKey: Self.blinkAnimationKey) }
        }
        return EyeNode(layout: layout, rootLayer: root, pupilCarrierLayer: pupilCarrier, eyelidLayer: eyelid, interiorMid: interiorMid)
    }

    private func makeSleepyBlinkAnimation(pairIndex: Int) -> CAKeyframeAnimation {
        let anim = CAKeyframeAnimation(keyPath: "transform.scale.y")
        anim.values = [0.40, 0.40, 1.02, 0.38, 0.40]
        anim.keyTimes = [0.0, 0.88, 0.93, 0.98, 1.0]
        anim.duration = 4.6 + Double(pairIndex % 3) * 0.7
        anim.repeatCount = .infinity
        anim.isRemovedOnCompletion = false
        anim.timingFunctions = [.linear, .easeIn, .easeOut, .easeInEaseOut].map { CAMediaTimingFunction(name: $0) }
        anim.timeOffset = Double(pairIndex) * 1.15
        return anim
    }

    private func withoutImplicitActions(_ body: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        body()
        CATransaction.commit()
    }

    // MARK: - Geometry & Gaze Math

    private nonisolated static func eyePoint(for normalized: CGPoint, in size: CGSize) -> CGPoint {
        let p = DetectedEyePair.clampPoint(normalized)
        return CGPoint(x: p.x * size.width, y: p.y * size.height)
    }

    private nonisolated static func resolvedEyeLayouts(pairs: [DetectedEyePair], settings: GooglyEyesSettings, size: CGSize, minDiameter: CGFloat) -> [EyeLayout] {
        let minDim = min(size.width, size.height)
        return pairs.enumerated().flatMap { idx, pair -> [EyeLayout] in
            let left = eyePoint(for: pair.leftEyeCenter, in: size), right = eyePoint(for: pair.rightEyeCenter, in: size)
            let dist = hypot(right.x - left.x, right.y - left.y)
            let d = max(minDiameter, min(dist > 4 ? dist * 0.94 : minDim * 0.36, pair.baseDiameter * minDim * settings.scale))
            let maxTravel = d * 0.22
            let rest = restPupilOffsets(style: settings.style, pairIndex: idx, allPairs: pairs, imageSize: size, maxTravel: maxTravel)
            return [
                EyeLayout(pairIndex: idx, center: left, restOffset: rest.left, diameter: d, maxTravel: maxTravel),
                EyeLayout(pairIndex: idx, center: right, restOffset: rest.right, diameter: d, maxTravel: maxTravel)
            ]
        }
    }

    private nonisolated static func restPupilOffsets(style: GooglyEyeStyle, pairIndex: Int, allPairs: [DetectedEyePair], imageSize: CGSize, maxTravel: CGFloat) -> (left: CGPoint, right: CGPoint) {
        let pair = allPairs[pairIndex]
        let l = eyePoint(for: pair.leftEyeCenter, in: imageSize), r = eyePoint(for: pair.rightEyeCenter, in: imageSize)
        let len = max(0.001, hypot(r.x - l.x, r.y - l.y))
        let ux = (r.x - l.x) / len, uy = (r.y - l.y) / len

        switch style {
        case .classic: return (.zero, .zero)
        case .sleepyBlink:
            let droop = CGPoint(x: 0, y: -maxTravel * 0.25)
            return (droop, droop)
        case .crossEyed:
            let inward = maxTravel * 0.88
            return (CGPoint(x: ux * inward, y: uy * inward - maxTravel * 0.12), CGPoint(x: -ux * inward, y: -uy * inward - maxTravel * 0.12))
        case .watchEachOther:
            if allPairs.count >= 2 {
                let myMid = eyePoint(for: pair.midpoint, in: imageSize)
                if let target = allPairs.enumerated()
                    .filter({ $0.offset != pairIndex })
                    .map({ eyePoint(for: $0.element.midpoint, in: imageSize) })
                    .min(by: { hypot($0.x - myMid.x, $0.y - myMid.y) < hypot($1.x - myMid.x, $1.y - myMid.y) }) {
                    let dx = target.x - myMid.x, dy = target.y - myMid.y
                    let d = max(0.001, hypot(dx, dy))
                    let off = CGPoint(x: (dx / d) * maxTravel * 0.90, y: (dy / d) * maxTravel * 0.90)
                    return (off, off)
                }
            }
            let toward = maxTravel * 0.92
            return (CGPoint(x: ux * toward, y: uy * toward), CGPoint(x: -ux * toward, y: -uy * toward))
        }
    }

    private nonisolated static func pupilOffset(for style: GooglyEyeStyle, eyeCenter: CGPoint, maxTravel: CGFloat, restOffset: CGPoint, pointerInContainer: CGPoint?) -> CGPoint {
        guard let ptr = pointerInContainer else { return restOffset }
        let dx = ptr.x - eyeCenter.x, dy = ptr.y - eyeCenter.y, dist = hypot(dx, dy)
        let tracked: CGPoint
        if dist > 0.001 {
            let pull = maxTravel * CGFloat(tanh(Double(dist / max(24, maxTravel * 8.0))))
            tracked = CGPoint(x: (dx / dist) * pull, y: (dy / dist) * pull)
        } else {
            tracked = .zero
        }
        switch style {
        case .classic: return tracked
        case .sleepyBlink: return CGPoint(x: tracked.x * 0.72, y: tracked.y * 0.65 - maxTravel * 0.18)
        case .crossEyed: return clampVector(CGPoint(x: restOffset.x + tracked.x * 0.22, y: restOffset.y + tracked.y * 0.22), maxRadius: maxTravel)
        case .watchEachOther: return clampVector(CGPoint(x: restOffset.x + tracked.x * 0.14, y: restOffset.y + tracked.y * 0.14), maxRadius: maxTravel)
        }
    }

    private nonisolated static func clampVector(_ point: CGPoint, maxRadius: CGFloat) -> CGPoint {
        let len = hypot(point.x, point.y)
        guard len > maxRadius, len > 0.0001 else { return point }
        let s = maxRadius / len
        return CGPoint(x: point.x * s, y: point.y * s)
    }

    // MARK: - Shared Eye Drawing & Preview Renderer

    nonisolated static func renderPreviewEyes(in context: CGContext, rect: CGRect, pairs: [DetectedEyePair], settings: GooglyEyesSettings, gazeTarget: CGPoint? = nil) {
        guard settings.isEnabled, !pairs.isEmpty, rect.width > 4, rect.height > 4 else { return }
        let irisColor = NSColor.fromHex(settings.irisColorHex)?.cgColor ?? Palette.defaultIris
        let customIris = settings.irisColorHex.uppercased() != GooglyEyesSettings.defaultIrisColorHex
        let previewPointer = gazeTarget ?? CGPoint(x: rect.width * 0.85, y: rect.height * 0.78)

        context.saveGState()
        context.translateBy(x: rect.origin.x, y: rect.origin.y)
        for layout in resolvedEyeLayouts(pairs: pairs.map { $0.clamped() }, settings: settings, size: rect.size, minDiameter: 7) {
            let d = layout.diameter, r = d * 0.5
            let eyeRect = CGRect(x: layout.center.x - r, y: layout.center.y - r, width: d, height: d)
            let offset = pupilOffset(for: settings.style, eyeCenter: layout.center, maxTravel: layout.maxTravel, restOffset: layout.restOffset, pointerInContainer: previewPointer)

            context.saveGState()
            drawEyeSocket(in: context, eyeRect: eyeRect, drawShadow: true)
            context.addEllipse(in: eyeRect.insetBy(dx: d * 0.03, dy: d * 0.03))
            context.clip()
            let pd = d * 0.46
            drawEyePupil(in: context, pupilRect: CGRect(x: layout.center.x + offset.x - pd * 0.5, y: layout.center.y + offset.y - pd * 0.5, width: pd, height: pd), irisColor: irisColor, customIris: customIris)
            context.setFillColor(Palette.domeHighlight)
            context.fillEllipse(in: CGRect(x: eyeRect.minX + d * 0.20, y: eyeRect.minY + d * 0.64, width: d * 0.44, height: d * 0.22))
            if settings.style == .sleepyBlink {
                let lidH = d * 0.40
                let lidRect = CGRect(x: eyeRect.minX - 2, y: eyeRect.maxY - lidH, width: d + 4, height: lidH + 2)
                context.setFillColor(Palette.eyelidFill)
                context.fill(lidRect)
                context.setStrokeColor(Palette.eyelidStroke)
                context.setLineWidth(max(1.0, d * 0.05))
                context.move(to: CGPoint(x: eyeRect.minX - 2, y: lidRect.minY))
                context.addLine(to: CGPoint(x: eyeRect.maxX + 2, y: lidRect.minY))
                context.strokePath()
            }
            context.restoreGState()
        }
        context.restoreGState()
    }

    private nonisolated static func renderLayerImage(size: CGSize, scale: CGFloat, draw: (CGContext) -> Void) -> CGImage? {
        guard let ctx = AppStoreGraphics.makeBitmapContext(size: size, scale: scale) else { return nil }
        draw(ctx)
        return ctx.makeImage()
    }

    private nonisolated static func drawEyeSocket(in ctx: CGContext, eyeRect: CGRect, drawShadow: Bool) {
        let d = eyeRect.width, r = d * 0.5, center = CGPoint(x: eyeRect.midX, y: eyeRect.midY)
        ctx.saveGState()
        if drawShadow {
            ctx.setShadow(offset: CGSize(width: 0, height: -max(0.8, d * 0.04)), blur: max(1.2, d * 0.1), color: AppStoreGraphics.sRGBColor(0, 0, 0, 0.28))
        }
        ctx.setFillColor(Palette.scleraFill)
        ctx.fillEllipse(in: eyeRect)
        ctx.restoreGState()

        ctx.setStrokeColor(Palette.scleraStroke)
        ctx.setLineWidth(max(0.7, d * 0.032))
        ctx.strokeEllipse(in: eyeRect.insetBy(dx: max(0.35, d * 0.016), dy: max(0.35, d * 0.016)))

        ctx.saveGState()
        ctx.addEllipse(in: eyeRect.insetBy(dx: d * 0.03, dy: d * 0.03))
        ctx.clip()
        if let grad = CGGradient(colorsSpace: AppStoreGraphics.sRGBColorSpace, colors: Palette.rimColors, locations: [0, 0.72, 1]) {
            ctx.drawRadialGradient(grad, startCenter: CGPoint(x: center.x - r * 0.08, y: center.y + r * 0.08), startRadius: 0, endCenter: center, endRadius: r, options: [.drawsAfterEndLocation])
        }
        ctx.restoreGState()
    }

    private nonisolated static func drawEyePupil(in ctx: CGContext, pupilRect: CGRect, irisColor: CGColor, customIris: Bool) {
        let pd = pupilRect.width
        ctx.setFillColor(irisColor)
        ctx.fillEllipse(in: pupilRect)
        if customIris {
            ctx.setFillColor(Palette.pupilCore)
            ctx.fillEllipse(in: pupilRect.insetBy(dx: pd * 0.22, dy: pd * 0.22))
        }
        ctx.setFillColor(Palette.catchlight)
        let pSpec = max(1.4, pd * 0.28), sSpec = max(0.9, pd * 0.13)
        ctx.fillEllipse(in: CGRect(x: pupilRect.minX + pd * 0.22, y: pupilRect.minY + pd * 0.56, width: pSpec, height: pSpec))
        ctx.fillEllipse(in: CGRect(x: pupilRect.minX + pd * 0.58, y: pupilRect.minY + pd * 0.24, width: sSpec, height: sSpec))
    }
}
