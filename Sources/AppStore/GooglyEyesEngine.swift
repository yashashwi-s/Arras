import AppKit
import CoreGraphics
import QuartzCore
import Vision

// MARK: - Detected Eye Pair

/// Normalized eye-pair geometry in image coordinates (`0...1`, bottom-left origin matching
/// AppKit and Vision). `leftEyeCenter` is always the viewer's left eye (`x <= rightEyeCenter.x`)
/// so inward styles like `.crossEyed` and `.watchEachOther` behave consistently regardless of
/// Vision's anatomical left/right ordering.
struct DetectedEyePair: Codable, Equatable, Sendable {
    var leftEyeCenter: CGPoint
    var rightEyeCenter: CGPoint
    /// Base eye diameter expressed as a fraction of `min(imageRect.width, imageRect.height)`.
    var baseDiameter: CGFloat
    var isPet: Bool

    static let minimumDiameter: CGFloat = 0.02
    static let maximumDiameter: CGFloat = 0.45

    /// Sensible default pair used only when rendering synthetic preview swatches without a face.
    static let fallbackPreviewPair = DetectedEyePair(
        leftEyeCenter: CGPoint(x: 0.36, y: 0.58),
        rightEyeCenter: CGPoint(x: 0.64, y: 0.58),
        baseDiameter: 0.14,
        isPet: false
    )

    init(
        leftEyeCenter: CGPoint,
        rightEyeCenter: CGPoint,
        baseDiameter: CGFloat,
        isPet: Bool = false
    ) {
        let clampedLeft = Self.clampPoint(leftEyeCenter)
        let clampedRight = Self.clampPoint(rightEyeCenter)
        if clampedLeft.x <= clampedRight.x {
            self.leftEyeCenter = clampedLeft
            self.rightEyeCenter = clampedRight
        } else {
            self.leftEyeCenter = clampedRight
            self.rightEyeCenter = clampedLeft
        }
        self.baseDiameter = Self.clampDiameter(baseDiameter)
        self.isPet = isPet
    }

    enum CodingKeys: String, CodingKey {
        case leftEyeCenter, rightEyeCenter, baseDiameter, isPet
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let rawLeft = try c.decodeIfPresent(CGPoint.self, forKey: .leftEyeCenter) ?? CGPoint(x: 0.36, y: 0.58)
        let rawRight = try c.decodeIfPresent(CGPoint.self, forKey: .rightEyeCenter) ?? CGPoint(x: 0.64, y: 0.58)
        let rawDiameter = try c.decodeIfPresent(CGFloat.self, forKey: .baseDiameter) ?? 0.12
        let pet = try c.decodeIfPresent(Bool.self, forKey: .isPet) ?? false
        self.init(
            leftEyeCenter: rawLeft,
            rightEyeCenter: rawRight,
            baseDiameter: rawDiameter,
            isPet: pet
        )
    }

    /// Returns a normalized copy with finite coordinates clamped to `0...1` and viewer-left ordering.
    func clamped() -> DetectedEyePair {
        DetectedEyePair(
            leftEyeCenter: leftEyeCenter,
            rightEyeCenter: rightEyeCenter,
            baseDiameter: baseDiameter,
            isPet: isPet
        )
    }

    var midpoint: CGPoint {
        CGPoint(
            x: (leftEyeCenter.x + rightEyeCenter.x) * 0.5,
            y: (leftEyeCenter.y + rightEyeCenter.y) * 0.5
        )
    }

    static func clampPoint(_ point: CGPoint) -> CGPoint {
        let x = point.x.isFinite ? min(1, max(0, point.x)) : 0.5
        let y = point.y.isFinite ? min(1, max(0, point.y)) : 0.5
        return CGPoint(x: x, y: y)
    }

    static func clampDiameter(_ diameter: CGFloat) -> CGFloat {
        guard diameter.isFinite else { return 0.12 }
        return min(maximumDiameter, max(minimumDiameter, diameter))
    }
}

// MARK: - Vision Face & Pet Detector

/// Runs Apple Vision face-landmark and pet detection off the main actor, caching normalized
/// `[DetectedEyePair]` results per `(filename, imageSize)` with a bounded capacity.
actor GooglyEyesFaceDetector {
    static let shared = GooglyEyesFaceDetector()

    private struct CacheKey: Hashable {
        let filename: String
        let width: Int
        let height: Int
    }

    private var cache: [CacheKey: [DetectedEyePair]] = [:]
    private var insertionOrder: [CacheKey] = []
    private let maxCacheEntries = 256

    func cachedPairs(for filename: String, imageSize: CGSize) -> [DetectedEyePair]? {
        let key = makeCacheKey(filename: filename, imageSize: imageSize)
        return cache[key]
    }

    func clearCache() {
        cache.removeAll()
        insertionOrder.removeAll()
    }

    func detectEyePairs(in image: NSImage, filename: String) async -> [DetectedEyePair] {
        var proposedRect = NSRect(origin: .zero, size: image.size)
        guard let cgImage = image.cgImage(forProposedRect: &proposedRect, context: nil, hints: nil) else {
            return []
        }
        return await detectEyePairs(in: cgImage, filename: filename)
    }

    func detectEyePairs(in cgImage: CGImage, filename: String) async -> [DetectedEyePair] {
        let imageSize = CGSize(width: cgImage.width, height: cgImage.height)
        guard imageSize.width >= 16, imageSize.height >= 16 else { return [] }

        let key = makeCacheKey(filename: filename, imageSize: imageSize)
        if let cached = cache[key] {
            return cached
        }

        let detected = Self.runVisionDetection(on: cgImage, imageSize: imageSize)
        store(detected, for: key)
        return detected
    }

    private func makeCacheKey(filename: String, imageSize: CGSize) -> CacheKey {
        CacheKey(
            filename: filename,
            width: max(0, Int(imageSize.width.rounded())),
            height: max(0, Int(imageSize.height.rounded()))
        )
    }

    private func store(_ pairs: [DetectedEyePair], for key: CacheKey) {
        if cache[key] == nil {
            insertionOrder.append(key)
        }
        cache[key] = pairs
        while insertionOrder.count > maxCacheEntries {
            let oldest = insertionOrder.removeFirst()
            cache.removeValue(forKey: oldest)
        }
    }

    private static func runVisionDetection(on cgImage: CGImage, imageSize: CGSize) -> [DetectedEyePair] {
        let handler = VNImageRequestHandler(cgImage: cgImage, orientation: .up, options: [:])
        var pairs: [DetectedEyePair] = []
        var humanFaceBoxes: [CGRect] = []

        // 1. Human faces with eye landmarks.
        let faceRequest = VNDetectFaceLandmarksRequest()
        do {
            try handler.perform([faceRequest])
            let faces = faceRequest.results ?? []
            for face in faces {
                humanFaceBoxes.append(face.boundingBox)
                if let pair = extractHumanEyePair(from: face, imageSize: imageSize) {
                    pairs.append(pair)
                }
            }
        } catch {
            // Gracefully skip human landmark detection if Vision fails on synthetic/tiny imagery.
        }

        // 2. Pet detection (cats and dogs).
        let animalRequest = VNRecognizeAnimalsRequest()
        var recognizedAnimals: [VNRecognizedObjectObservation] = []
        do {
            try handler.perform([animalRequest])
            recognizedAnimals = (animalRequest.results ?? []).filter { observation in
                observation.labels.contains { label in
                    let id = label.identifier.lowercased()
                    return (id == "cat" || id == "dog") && label.confidence >= 0.35
                }
            }
        } catch {
            recognizedAnimals = []
        }

        if !recognizedAnimals.isEmpty {
            // Attempt animal body-pose eye landmarks on macOS 14+; fall back to upper-head estimation.
            let poseObservations = detectAnimalPoses(using: handler)
            for animal in recognizedAnimals {
                let bbox = animal.boundingBox
                let overlapsHuman = humanFaceBoxes.contains { humanBox in
                    intersectionRatio(humanBox, bbox) > 0.55
                }
                if overlapsHuman { continue }

                if let posePair = extractAnimalPoseEyePair(
                    from: poseObservations,
                    inside: bbox,
                    imageSize: imageSize
                ) {
                    pairs.append(posePair)
                } else {
                    pairs.append(estimatePetEyePair(from: bbox, imageSize: imageSize))
                }
            }
        }

        // Deterministic left-to-right ordering so multi-face styles like `.watchEachOther` are stable.
        return pairs.sorted { lhs, rhs in
            if abs(lhs.midpoint.x - rhs.midpoint.x) > 0.005 {
                return lhs.midpoint.x < rhs.midpoint.x
            }
            return lhs.midpoint.y > rhs.midpoint.y
        }
    }

    private static func extractHumanEyePair(
        from face: VNFaceObservation,
        imageSize: CGSize
    ) -> DetectedEyePair? {
        let bbox = face.boundingBox
        guard bbox.width > 0.01, bbox.height > 0.01 else { return nil }

        let leftLandmarkPoint = centroid(of: face.landmarks?.leftPupil, in: bbox)
            ?? centroid(of: face.landmarks?.leftEye, in: bbox)
        let rightLandmarkPoint = centroid(of: face.landmarks?.rightPupil, in: bbox)
            ?? centroid(of: face.landmarks?.rightEye, in: bbox)

        let leftCenter: CGPoint
        let rightCenter: CGPoint
        if let l = leftLandmarkPoint, let r = rightLandmarkPoint {
            leftCenter = l
            rightCenter = r
        } else {
            // Fallback to natural eye proportions inside the face bounding box.
            leftCenter = CGPoint(x: bbox.minX + bbox.width * 0.32, y: bbox.minY + bbox.height * 0.62)
            rightCenter = CGPoint(x: bbox.minX + bbox.width * 0.68, y: bbox.minY + bbox.height * 0.62)
        }

        let diameter = computedEyeDiameter(
            left: leftCenter,
            right: rightCenter,
            imageSize: imageSize,
            scaleFactor: 0.44
        )
        return DetectedEyePair(
            leftEyeCenter: leftCenter,
            rightEyeCenter: rightCenter,
            baseDiameter: diameter,
            isPet: false
        )
    }

    private static func centroid(
        of region: VNFaceLandmarkRegion2D?,
        in faceBoundingBox: CGRect
    ) -> CGPoint? {
        guard let region, region.pointCount > 0 else { return nil }
        let points = region.normalizedPoints
        var sumX: CGFloat = 0
        var sumY: CGFloat = 0
        for p in points {
            sumX += p.x
            sumY += p.y
        }
        let count = CGFloat(points.count)
        let normX = faceBoundingBox.origin.x + (sumX / count) * faceBoundingBox.size.width
        let normY = faceBoundingBox.origin.y + (sumY / count) * faceBoundingBox.size.height
        return DetectedEyePair.clampPoint(CGPoint(x: normX, y: normY))
    }

    private static func detectAnimalPoses(using handler: VNImageRequestHandler) -> [VNAnimalBodyPoseObservation] {
        let poseRequest = VNDetectAnimalBodyPoseRequest()
        do {
            try handler.perform([poseRequest])
            return poseRequest.results ?? []
        } catch {
            return []
        }
    }

    private static func extractAnimalPoseEyePair(
        from poses: [VNAnimalBodyPoseObservation],
        inside animalBox: CGRect,
        imageSize: CGSize
    ) -> DetectedEyePair? {
        let expandedBox = animalBox.insetBy(dx: -0.04, dy: -0.04)
        for pose in poses {
            guard let left = try? pose.recognizedPoint(.leftEye),
                  let right = try? pose.recognizedPoint(.rightEye),
                  left.confidence >= 0.3,
                  right.confidence >= 0.3 else {
                continue
            }
            let leftPt = left.location
            let rightPt = right.location
            guard expandedBox.contains(leftPt), expandedBox.contains(rightPt) else { continue }
            let dist = hypot(leftPt.x - rightPt.x, leftPt.y - rightPt.y)
            guard dist > 0.015 else { continue }
            let diameter = computedEyeDiameter(
                left: leftPt,
                right: rightPt,
                imageSize: imageSize,
                scaleFactor: 0.48
            )
            return DetectedEyePair(
                leftEyeCenter: leftPt,
                rightEyeCenter: rightPt,
                baseDiameter: diameter,
                isPet: true
            )
        }
        return nil
    }

    /// Estimates a natural cat/dog eye pair from the upper head region of an animal bounding box
    /// whenever animal eye landmarks are unavailable.
    static func estimatePetEyePair(from boundingBox: CGRect, imageSize: CGSize) -> DetectedEyePair {
        let aspect = boundingBox.width / max(boundingBox.height, 0.001)
        let eyeY = boundingBox.minY + boundingBox.height * (aspect > 1.25 ? 0.74 : 0.71)
        let halfSpanFraction: CGFloat = aspect > 1.25 ? 0.09 : 0.13
        let leftCenter = CGPoint(
            x: boundingBox.midX - boundingBox.width * halfSpanFraction,
            y: eyeY
        )
        let rightCenter = CGPoint(
            x: boundingBox.midX + boundingBox.width * halfSpanFraction,
            y: eyeY
        )
        let diameter = computedEyeDiameter(
            left: leftCenter,
            right: rightCenter,
            imageSize: imageSize,
            scaleFactor: 0.46
        )
        return DetectedEyePair(
            leftEyeCenter: leftCenter,
            rightEyeCenter: rightCenter,
            baseDiameter: diameter,
            isPet: true
        )
    }

    private static func computedEyeDiameter(
        left: CGPoint,
        right: CGPoint,
        imageSize: CGSize,
        scaleFactor: CGFloat
    ) -> CGFloat {
        let minDim = max(1, min(imageSize.width, imageSize.height))
        let dx = (right.x - left.x) * imageSize.width
        let dy = (right.y - left.y) * imageSize.height
        let pixelDist = hypot(dx, dy)
        let normDist = pixelDist / minDim
        return min(0.28, max(0.04, normDist * scaleFactor))
    }

    private static func intersectionRatio(_ a: CGRect, _ b: CGRect) -> CGFloat {
        let inter = a.intersection(b)
        guard !inter.isNull, !inter.isEmpty else { return 0 }
        let minArea = min(a.width * a.height, b.width * b.height)
        guard minArea > 0 else { return 0 }
        return (inter.width * inter.height) / minArea
    }
}

// MARK: - Shared Screen Pointer Tracker

/// Lightweight event-driven screen pointer observer. Installs global and local mouse-moved
/// monitors ONLY while at least one visible googly-eye overlay is attached and Reduce Motion
/// is disabled. Removes all monitors immediately once the last observer detaches.
@MainActor
final class GooglyPointerTracker {
    static let shared = GooglyPointerTracker()

    private struct Listener {
        let id: UUID
        weak var owner: AnyObject?
        let handler: @MainActor (CGPoint) -> Void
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
    func addObserver(owner: AnyObject, handler: @escaping @MainActor (CGPoint) -> Void) -> UUID {
        pruneDeadListeners()
        let id = UUID()
        listeners.append(Listener(id: id, owner: owner, handler: handler))
        updateMonitoringState()
        return id
    }

    func removeObserver(_ id: UUID) {
        listeners.removeAll { $0.id == id || $0.owner == nil }
        updateMonitoringState()
    }

    /// Test helper for driving gaze updates deterministically without synthetic OS events.
    func simulatePointerMove(to screenPoint: CGPoint) {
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
                    self?.updateMonitoringState()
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

    private func startMonitorsIfNeeded() {
        guard globalMonitor == nil, localMonitor == nil else { return }
        let mask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .rightMouseDragged]

        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] _ in
            let point = NSEvent.mouseLocation
            Task { @MainActor [weak self] in
                self?.dispatch(screenPoint: point, force: false)
            }
        }

        localMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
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

    private func dispatch(screenPoint: CGPoint, force: Bool) {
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
            listener.handler(screenPoint)
        }
    }
}

// MARK: - Googly Eyes Overlay Controller

/// Manages a transparent `CALayer` overlay rendering interactive googly eyes over detected
/// faces and pets on a widget's image layer.
@MainActor
final class GooglyEyesOverlayController {
    private static let blinkAnimationKey = "googlySleepyBlink"
    private static let wobbleAnimationKey = "googlyPupilWobble"

    private struct EyeNode {
        let pairIndex: Int
        let isRightEye: Bool
        let rootLayer: CALayer
        let pupilCarrierLayer: CALayer
        let eyelidLayer: CAShapeLayer?
        let centerInContainer: CGPoint
        let diameter: CGFloat
        let maxPupilTravel: CGFloat
        let restOffset: CGPoint
    }

    let containerLayer: CALayer = {
        let layer = CALayer()
        layer.masksToBounds = false
        layer.zPosition = 50
        return layer
    }()

    /// Optional custom screen-to-container coordinate converter when hosted outside an `NSView`.
    var convertScreenPointToLocal: ((CGPoint) -> CGPoint)?

    private weak var parentLayer: CALayer?
    private var pointerObserverID: UUID?
    private var eyeNodes: [EyeNode] = []

    private(set) var effectiveSettings: GooglyEyesSettings?
    private(set) var clampedPairs: [DetectedEyePair] = []
    private(set) var currentImageRect: CGRect = .zero

    var isAttached: Bool {
        containerLayer.superlayer != nil
    }

    var isTrackingPointer: Bool {
        pointerObserverID != nil
    }

    var renderedEyeCount: Int {
        eyeNodes.count
    }

    init() {}

    // MARK: - Free vs Pro Resolution

    /// Resolves effective settings for rendering. Free Classic style always works when enabled;
    /// Pro styles, custom scale, and custom iris tint fall back cleanly to Classic unless
    /// `isPro` or `allowProPreview` is true.
    nonisolated static func resolvedSettings(
        _ settings: GooglyEyesSettings?,
        isPro: Bool,
        allowProPreview: Bool = false
    ) -> GooglyEyesSettings? {
        guard let settings, settings.isEnabled else { return nil }
        if isPro || allowProPreview {
            return GooglyEyesSettings(
                isEnabled: true,
                style: settings.style,
                scale: settings.scale,
                irisColorHex: settings.irisColorHex
            )
        }
        return GooglyEyesSettings(
            isEnabled: true,
            style: .classic,
            scale: 1.0,
            irisColorHex: GooglyEyesSettings.defaultIrisColorHex
        )
    }

    // MARK: - Attachment Lifecycle

    func attach(to parentLayer: CALayer) {
        if self.parentLayer !== parentLayer {
            containerLayer.removeFromSuperlayer()
            self.parentLayer = parentLayer
            parentLayer.addSublayer(containerLayer)
        } else if containerLayer.superlayer !== parentLayer {
            parentLayer.addSublayer(containerLayer)
        }
        updatePointerSubscription()
    }

    func detach() {
        if let pointerObserverID {
            GooglyPointerTracker.shared.removeObserver(pointerObserverID)
            self.pointerObserverID = nil
        }
        clearEyeLayers()
        containerLayer.removeAllAnimations()
        containerLayer.removeFromSuperlayer()
        parentLayer = nil
        effectiveSettings = nil
        clampedPairs = []
    }

    // MARK: - Configuration

    func configure(
        settings: GooglyEyesSettings?,
        pairs: [DetectedEyePair],
        imageRect: CGRect,
        isPro: Bool,
        allowProPreview: Bool = false
    ) {
        currentImageRect = imageRect
        guard let resolved = Self.resolvedSettings(
            settings,
            isPro: isPro,
            allowProPreview: allowProPreview
        ), !pairs.isEmpty, imageRect.width > 4, imageRect.height > 4 else {
            effectiveSettings = nil
            clampedPairs = []
            clearEyeLayers()
            containerLayer.isHidden = true
            updatePointerSubscription()
            return
        }

        effectiveSettings = resolved
        clampedPairs = pairs.map { $0.clamped() }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        containerLayer.isHidden = false
        containerLayer.frame = imageRect
        rebuildEyeLayers(settings: resolved, pairs: clampedPairs, imageRect: imageRect)
        CATransaction.commit()

        updatePointerSubscription()
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            updateGaze(forScreenPoint: NSEvent.mouseLocation)
        }
    }

    // MARK: - Drag & Drop Wobble Physics

    /// Applies a short render-server damped spring wobble to all pupils in response to drag velocity.
    /// Disabled automatically when Reduce Motion is enabled.
    @discardableResult
    func applyImpulse(
        velocity: CGVector,
        reduceMotion: Bool = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    ) -> Bool {
        guard !reduceMotion, !eyeNodes.isEmpty else { return false }
        guard velocity.dx.isFinite, velocity.dy.isFinite else { return false }
        let speed = hypot(velocity.dx, velocity.dy)
        guard speed > 1 else { return false }

        let dirX = velocity.dx / speed
        let dirY = velocity.dy / speed
        let normalizedStrength = min(1.0, speed / 900.0)

        for (index, node) in eyeNodes.enumerated() {
            let amplitude = node.maxPupilTravel * (0.35 + 0.65 * normalizedStrength)
            // Tiny per-eye orthogonal jitter gives classic loose-plastic googly-eye feel.
            let orthoSign: CGFloat = (index % 2 == 0) ? 1.0 : -1.0
            let ampX = -dirX * amplitude + (-dirY) * amplitude * 0.18 * orthoSign
            let ampY = -dirY * amplitude + dirX * amplitude * 0.18 * orthoSign
            installWobbleAnimation(on: node.pupilCarrierLayer, ampX: ampX, ampY: ampY, duration: 0.68)
        }
        return true
    }

    /// Triggers a lively vertical-and-sideways spring settle when a widget is dropped.
    /// Disabled automatically when Reduce Motion is enabled.
    @discardableResult
    func triggerDropWobble(
        reduceMotion: Bool = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    ) -> Bool {
        guard !reduceMotion, !eyeNodes.isEmpty else { return false }
        for (index, node) in eyeNodes.enumerated() {
            let sign: CGFloat = (index % 2 == 0) ? 1.0 : -1.0
            let ampX = node.maxPupilTravel * 0.42 * sign
            let ampY = -node.maxPupilTravel * 0.78
            installWobbleAnimation(on: node.pupilCarrierLayer, ampX: ampX, ampY: ampY, duration: 0.72)
        }
        return true
    }

    private func installWobbleAnimation(on layer: CALayer, ampX: CGFloat, ampY: CGFloat, duration: CFTimeInterval) {
        let sampleCount = 36
        var xValues: [CGFloat] = []
        var yValues: [CGFloat] = []
        var keyTimes: [NSNumber] = []
        xValues.reserveCapacity(sampleCount + 1)
        yValues.reserveCapacity(sampleCount + 1)
        keyTimes.reserveCapacity(sampleCount + 1)

        let damping: CGFloat = 5.4
        let frequencyX: CGFloat = 2.0 * .pi * 3.1
        let frequencyY: CGFloat = 2.0 * .pi * 3.6

        for i in 0...sampleCount {
            let progress = CGFloat(i) / CGFloat(sampleCount)
            let t = progress * CGFloat(duration)
            let envelope = i == sampleCount ? 0 : exp(-damping * t)
            let dx = ampX * envelope * sin(frequencyX * t)
            let dy = ampY * envelope * sin(frequencyY * t)
            xValues.append(dx)
            yValues.append(dy)
            keyTimes.append(NSNumber(value: Double(progress)))
        }

        let animX = CAKeyframeAnimation(keyPath: "transform.translation.x")
        animX.values = xValues
        animX.keyTimes = keyTimes
        animX.isAdditive = true

        let animY = CAKeyframeAnimation(keyPath: "transform.translation.y")
        animY.values = yValues
        animY.keyTimes = keyTimes
        animY.isAdditive = true

        let group = CAAnimationGroup()
        group.animations = [animX, animY]
        group.duration = duration
        group.isRemovedOnCompletion = true
        layer.add(group, forKey: Self.wobbleAnimationKey)
    }

    // MARK: - Pointer Tracking & Gaze

    private func updatePointerSubscription() {
        let shouldTrack = isAttached && effectiveSettings != nil && !eyeNodes.isEmpty
        if shouldTrack && pointerObserverID == nil {
            pointerObserverID = GooglyPointerTracker.shared.addObserver(owner: self) { [weak self] point in
                self?.updateGaze(forScreenPoint: point)
            }
        } else if !shouldTrack, let id = pointerObserverID {
            GooglyPointerTracker.shared.removeObserver(id)
            pointerObserverID = nil
        }
    }

    func updateGaze(forScreenPoint screenPoint: CGPoint) {
        guard let settings = effectiveSettings, !eyeNodes.isEmpty else { return }
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }

        let localPointer = resolveLocalPoint(fromScreenPoint: screenPoint)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for node in eyeNodes {
            let offset = Self.pupilOffset(
                for: settings.style,
                eyeCenter: node.centerInContainer,
                maxTravel: node.maxPupilTravel,
                restOffset: node.restOffset,
                pointerInContainer: localPointer
            )
            node.pupilCarrierLayer.position = CGPoint(
                x: node.diameter * 0.5 + offset.x,
                y: node.diameter * 0.5 + offset.y
            )
        }
        CATransaction.commit()
    }

    private func resolveLocalPoint(fromScreenPoint screenPoint: CGPoint) -> CGPoint? {
        if let custom = convertScreenPointToLocal {
            return custom(screenPoint)
        }
        // Walk up the superlayer chain to locate the owning NSView/NSWindow so tilted
        // widgets transform the screen pointer cleanly into containerLayer coordinates.
        var cursor: CALayer? = containerLayer
        while let layer = cursor {
            if let view = layer.delegate as? NSView, let window = view.window {
                let winPoint = window.convertPoint(fromScreen: screenPoint)
                let viewPoint = view.convert(winPoint, from: nil)
                if let viewLayer = view.layer {
                    return viewLayer.convert(viewPoint, to: containerLayer)
                }
                return CGPoint(
                    x: viewPoint.x - containerLayer.frame.origin.x,
                    y: viewPoint.y - containerLayer.frame.origin.y
                )
            }
            cursor = layer.superlayer
        }
        return nil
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

    private func rebuildEyeLayers(
        settings: GooglyEyesSettings,
        pairs: [DetectedEyePair],
        imageRect: CGRect
    ) {
        clearEyeLayers()

        let minDim = min(imageRect.width, imageRect.height)
        let backingScale = resolveBackingScale()
        let irisColor = NSColor.fromHex(settings.irisColorHex) ?? NSColor(red: 0.08, green: 0.08, blue: 0.08, alpha: 1)
        let usesCustomIris = settings.irisColorHex.uppercased() != GooglyEyesSettings.defaultIrisColorHex
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

        for (pairIndex, pair) in pairs.enumerated() {
            let leftCenter = Self.eyePoint(for: pair.leftEyeCenter, in: imageRect.size)
            let rightCenter = Self.eyePoint(for: pair.rightEyeCenter, in: imageRect.size)
            let rawDiameter = pair.baseDiameter * minDim * settings.scale
            let eyeDistance = hypot(rightCenter.x - leftCenter.x, rightCenter.y - leftCenter.y)
            // Keep eyes expressive while preventing harsh overlap when scaled up.
            let maxSafeDiameter = eyeDistance > 4 ? eyeDistance * 0.94 : minDim * 0.36
            let diameter = max(8, min(maxSafeDiameter, rawDiameter))
            let maxTravel = diameter * 0.22

            let restOffsets = Self.restPupilOffsets(
                style: settings.style,
                pairIndex: pairIndex,
                allPairs: pairs,
                imageSize: imageRect.size,
                maxTravel: maxTravel
            )

            let specs: [(Bool, CGPoint, CGPoint)] = [
                (false, leftCenter, restOffsets.left),
                (true, rightCenter, restOffsets.right)
            ]

            for (isRight, center, restOffset) in specs {
                let node = buildSingleEyeNode(
                    pairIndex: pairIndex,
                    isRightEye: isRight,
                    center: center,
                    diameter: diameter,
                    maxTravel: maxTravel,
                    restOffset: restOffset,
                    style: settings.style,
                    irisColor: irisColor,
                    usesCustomIris: usesCustomIris,
                    backingScale: backingScale,
                    reduceMotion: reduceMotion
                )
                containerLayer.addSublayer(node.rootLayer)
                eyeNodes.append(node)
            }
        }
    }

    private func buildSingleEyeNode(
        pairIndex: Int,
        isRightEye: Bool,
        center: CGPoint,
        diameter: CGFloat,
        maxTravel: CGFloat,
        restOffset: CGPoint,
        style: GooglyEyeStyle,
        irisColor: NSColor,
        usesCustomIris: Bool,
        backingScale: CGFloat,
        reduceMotion: Bool
    ) -> EyeNode {
        let radius = diameter * 0.5
        let localBounds = CGRect(origin: .zero, size: CGSize(width: diameter, height: diameter))
        let circlePath = CGPath(ellipseIn: localBounds, transform: nil)

        let root = CALayer()
        root.bounds = localBounds
        root.position = center
        root.contentsScale = backingScale

        // 1. Matte sclera disc with subtle rim stroke and physical drop shadow.
        let sclera = CAShapeLayer()
        sclera.frame = localBounds
        sclera.path = circlePath
        sclera.fillColor = NSColor(red: 0.98, green: 0.975, blue: 0.96, alpha: 1).cgColor
        sclera.strokeColor = NSColor(white: 0.12, alpha: 0.24).cgColor
        sclera.lineWidth = max(0.75, diameter * 0.032)
        sclera.shadowColor = NSColor.black.cgColor
        sclera.shadowOpacity = 0.26
        sclera.shadowRadius = max(1.2, diameter * 0.08)
        sclera.shadowOffset = CGSize(width: 0, height: -max(0.8, diameter * 0.04))
        sclera.shadowPath = circlePath
        sclera.contentsScale = backingScale
        root.addSublayer(sclera)

        // 2. Interior clipping dome so the pupil and eyelid stay cleanly inside the sclera.
        let innerBounds = localBounds.insetBy(dx: diameter * 0.03, dy: diameter * 0.03)
        let interior = CALayer()
        interior.frame = localBounds
        interior.contentsScale = backingScale
        let clipMask = CAShapeLayer()
        clipMask.frame = localBounds
        clipMask.path = CGPath(ellipseIn: innerBounds, transform: nil)
        clipMask.fillColor = NSColor.black.cgColor
        interior.mask = clipMask
        root.addSublayer(interior)

        // Subtle inner rim shading simulating a clear plastic googly-eye dome.
        let rimShade = CAGradientLayer()
        rimShade.frame = localBounds
        rimShade.type = .radial
        rimShade.startPoint = CGPoint(x: 0.45, y: 0.55)
        rimShade.endPoint = CGPoint(x: 1.0, y: 1.0)
        rimShade.colors = [
            NSColor.clear.cgColor,
            NSColor.clear.cgColor,
            NSColor(white: 0.0, alpha: 0.10).cgColor
        ]
        rimShade.locations = [0.0, 0.72, 1.0]
        interior.addSublayer(rimShade)

        // 3. Movable iris + pupil + glossy specular catchlights.
        let pupilDiameter = diameter * 0.46
        let pupilBounds = CGRect(origin: .zero, size: CGSize(width: pupilDiameter, height: pupilDiameter))
        let pupilCarrier = CALayer()
        pupilCarrier.bounds = pupilBounds
        pupilCarrier.position = CGPoint(x: radius + restOffset.x, y: radius + restOffset.y)
        pupilCarrier.contentsScale = backingScale

        let irisLayer = CAShapeLayer()
        irisLayer.frame = pupilBounds
        irisLayer.path = CGPath(ellipseIn: pupilBounds, transform: nil)
        irisLayer.fillColor = irisColor.cgColor
        irisLayer.contentsScale = backingScale
        pupilCarrier.addSublayer(irisLayer)

        if usesCustomIris {
            let coreInset = pupilDiameter * 0.22
            let coreRect = pupilBounds.insetBy(dx: coreInset, dy: coreInset)
            let coreLayer = CAShapeLayer()
            coreLayer.frame = pupilBounds
            coreLayer.path = CGPath(ellipseIn: coreRect, transform: nil)
            coreLayer.fillColor = NSColor(white: 0.06, alpha: 0.92).cgColor
            coreLayer.contentsScale = backingScale
            pupilCarrier.addSublayer(coreLayer)
        }

        // Crisp upper-left glossy specular dot + secondary micro catchlight.
        let primarySpecSize = max(1.6, pupilDiameter * 0.28)
        let primarySpecRect = CGRect(
            x: pupilDiameter * 0.22,
            y: pupilDiameter * 0.56,
            width: primarySpecSize,
            height: primarySpecSize
        )
        let specLayer = CAShapeLayer()
        specLayer.frame = pupilBounds
        let specPath = CGMutablePath()
        specPath.addEllipse(in: primarySpecRect)
        let secondarySpecSize = max(1.0, pupilDiameter * 0.13)
        specPath.addEllipse(in: CGRect(
            x: pupilDiameter * 0.58,
            y: pupilDiameter * 0.24,
            width: secondarySpecSize,
            height: secondarySpecSize
        ))
        specLayer.path = specPath
        specLayer.fillColor = NSColor.white.withAlphaComponent(0.92).cgColor
        specLayer.contentsScale = backingScale
        pupilCarrier.addSublayer(specLayer)
        interior.addSublayer(pupilCarrier)

        // Subtle plastic dome highlight crescent over the upper edge.
        let domeHighlight = CAShapeLayer()
        domeHighlight.frame = localBounds
        let highlightRect = CGRect(
            x: diameter * 0.20,
            y: diameter * 0.64,
            width: diameter * 0.44,
            height: diameter * 0.22
        )
        domeHighlight.path = CGPath(ellipseIn: highlightRect, transform: nil)
        domeHighlight.fillColor = NSColor.white.withAlphaComponent(0.32).cgColor
        domeHighlight.contentsScale = backingScale
        interior.addSublayer(domeHighlight)

        // 4. Upper eyelid for `.sleepyBlink` with render-server periodic blink.
        var eyelid: CAShapeLayer?
        if style == .sleepyBlink {
            let lid = CAShapeLayer()
            lid.anchorPoint = CGPoint(x: 0.5, y: 1.0)
            lid.bounds = localBounds
            lid.position = CGPoint(x: radius, y: diameter)
            let lidRect = CGRect(x: -2, y: 0, width: diameter + 4, height: diameter)
            lid.path = CGPath(rect: lidRect, transform: nil)
            lid.fillColor = NSColor(red: 0.91, green: 0.87, blue: 0.82, alpha: 0.96).cgColor
            lid.strokeColor = NSColor(white: 0.15, alpha: 0.55).cgColor
            lid.lineWidth = max(1.0, diameter * 0.05)
            lid.contentsScale = backingScale
            // Rest half-lidded at 40% closure.
            lid.transform = CATransform3DMakeScale(1.0, 0.40, 1.0)
            interior.addSublayer(lid)
            eyelid = lid

            if !reduceMotion {
                let blink = makeSleepyBlinkAnimation(pairIndex: pairIndex)
                lid.add(blink, forKey: Self.blinkAnimationKey)
            }
        }

        return EyeNode(
            pairIndex: pairIndex,
            isRightEye: isRightEye,
            rootLayer: root,
            pupilCarrierLayer: pupilCarrier,
            eyelidLayer: eyelid,
            centerInContainer: center,
            diameter: diameter,
            maxPupilTravel: maxTravel,
            restOffset: restOffset
        )
    }

    private func makeSleepyBlinkAnimation(pairIndex: Int) -> CAKeyframeAnimation {
        let anim = CAKeyframeAnimation(keyPath: "transform.scale.y")
        anim.values = [0.40, 0.40, 1.02, 0.38, 0.40]
        anim.keyTimes = [0.0, 0.88, 0.93, 0.98, 1.0]
        anim.duration = 4.6 + Double(pairIndex % 3) * 0.7
        anim.repeatCount = .infinity
        anim.isRemovedOnCompletion = false
        anim.timingFunctions = [
            CAMediaTimingFunction(name: .linear),
            CAMediaTimingFunction(name: .easeIn),
            CAMediaTimingFunction(name: .easeOut),
            CAMediaTimingFunction(name: .easeInEaseOut)
        ]
        // Stagger multi-face blinks slightly so faces don't blink in unison.
        anim.timeOffset = Double(pairIndex) * 1.15
        return anim
    }

    private func resolveBackingScale() -> CGFloat {
        var cursor: CALayer? = containerLayer
        while let layer = cursor {
            if let view = layer.delegate as? NSView, let scale = view.window?.backingScaleFactor, scale > 0 {
                return scale
            }
            cursor = layer.superlayer
        }
        return NSScreen.main?.backingScaleFactor ?? 2.0
    }

    // MARK: - Geometry & Gaze Math

    private nonisolated static func eyePoint(for normalized: CGPoint, in size: CGSize) -> CGPoint {
        let clamped = DetectedEyePair.clampPoint(normalized)
        return CGPoint(x: clamped.x * size.width, y: clamped.y * size.height)
    }

    private nonisolated static func restPupilOffsets(
        style: GooglyEyeStyle,
        pairIndex: Int,
        allPairs: [DetectedEyePair],
        imageSize: CGSize,
        maxTravel: CGFloat
    ) -> (left: CGPoint, right: CGPoint) {
        let pair = allPairs[pairIndex]
        let leftPt = eyePoint(for: pair.leftEyeCenter, in: imageSize)
        let rightPt = eyePoint(for: pair.rightEyeCenter, in: imageSize)
        let axisDx = rightPt.x - leftPt.x
        let axisDy = rightPt.y - leftPt.y
        let axisLen = max(0.001, hypot(axisDx, axisDy))
        let unitX = axisDx / axisLen
        let unitY = axisDy / axisLen

        switch style {
        case .classic:
            return (.zero, .zero)

        case .sleepyBlink:
            let droop = CGPoint(x: 0, y: -maxTravel * 0.25)
            return (droop, droop)

        case .crossEyed:
            // Both pupils converge inward toward the nose bridge.
            let inward = maxTravel * 0.88
            let leftOffset = CGPoint(x: unitX * inward, y: unitY * inward - maxTravel * 0.12)
            let rightOffset = CGPoint(x: -unitX * inward, y: -unitY * inward - maxTravel * 0.12)
            return (leftOffset, rightOffset)

        case .watchEachOther:
            if allPairs.count >= 2 {
                // Multi-face: each face watches its nearest neighbor face.
                let myMid = eyePoint(for: pair.midpoint, in: imageSize)
                var nearestMid: CGPoint?
                var nearestDist = CGFloat.greatestFiniteMagnitude
                for (otherIndex, other) in allPairs.enumerated() where otherIndex != pairIndex {
                    let otherMid = eyePoint(for: other.midpoint, in: imageSize)
                    let dist = hypot(otherMid.x - myMid.x, otherMid.y - myMid.y)
                    if dist < nearestDist {
                        nearestDist = dist
                        nearestMid = otherMid
                    }
                }
                if let target = nearestMid {
                    let dx = target.x - myMid.x
                    let dy = target.y - myMid.y
                    let len = max(0.001, hypot(dx, dy))
                    let offset = CGPoint(x: (dx / len) * maxTravel * 0.90, y: (dy / len) * maxTravel * 0.90)
                    return (offset, offset)
                }
            }
            // Single face: left eye looks right at right eye, right eye looks left at left eye.
            let toward = maxTravel * 0.92
            return (
                CGPoint(x: unitX * toward, y: unitY * toward),
                CGPoint(x: -unitX * toward, y: -unitY * toward)
            )
        }
    }

    private nonisolated static func pupilOffset(
        for style: GooglyEyeStyle,
        eyeCenter: CGPoint,
        maxTravel: CGFloat,
        restOffset: CGPoint,
        pointerInContainer: CGPoint?
    ) -> CGPoint {
        guard let pointer = pointerInContainer else {
            return restOffset
        }

        let dx = pointer.x - eyeCenter.x
        let dy = pointer.y - eyeCenter.y
        let distance = hypot(dx, dy)
        let trackedOffset: CGPoint
        if distance > 0.001 {
            // Smooth hyperbolic falloff keeps tracking responsive across the screen without snapping.
            let pull = maxTravel * CGFloat(tanh(Double(distance / max(24, maxTravel * 8.0))))
            trackedOffset = CGPoint(x: (dx / distance) * pull, y: (dy / distance) * pull)
        } else {
            trackedOffset = .zero
        }

        switch style {
        case .classic:
            return trackedOffset
        case .sleepyBlink:
            return CGPoint(
                x: trackedOffset.x * 0.72,
                y: trackedOffset.y * 0.65 - maxTravel * 0.18
            )
        case .crossEyed:
            // Preserve strong inward convergence with a subtle live reaction to the cursor.
            return clampVector(
                CGPoint(
                    x: restOffset.x + trackedOffset.x * 0.22,
                    y: restOffset.y + trackedOffset.y * 0.22
                ),
                maxRadius: maxTravel
            )
        case .watchEachOther:
            return clampVector(
                CGPoint(
                    x: restOffset.x + trackedOffset.x * 0.14,
                    y: restOffset.y + trackedOffset.y * 0.14
                ),
                maxRadius: maxTravel
            )
        }
    }

    private nonisolated static func clampVector(_ point: CGPoint, maxRadius: CGFloat) -> CGPoint {
        let len = hypot(point.x, point.y)
        guard len > maxRadius, len > 0.0001 else { return point }
        let scale = maxRadius / len
        return CGPoint(x: point.x * scale, y: point.y * scale)
    }

    // MARK: - Static Preview Renderer

    /// Draws crisp googly eyes directly into a `CGContext` for `FrameInspector` and
    /// `ProUpgradeSheet` live previews.
    nonisolated static func renderPreviewEyes(
        in context: CGContext,
        rect: CGRect,
        pairs: [DetectedEyePair],
        settings: GooglyEyesSettings,
        gazeTarget: CGPoint? = nil
    ) {
        guard settings.isEnabled, !pairs.isEmpty, rect.width > 4, rect.height > 4 else { return }

        let sanitizedPairs = pairs.map { $0.clamped() }
        let minDim = min(rect.width, rect.height)
        let irisColor = NSColor.fromHex(settings.irisColorHex) ?? NSColor(red: 0.08, green: 0.08, blue: 0.08, alpha: 1)
        let usesCustomIris = settings.irisColorHex.uppercased() != GooglyEyesSettings.defaultIrisColorHex
        let previewPointer = gazeTarget ?? CGPoint(x: rect.width * 0.85, y: rect.height * 0.78)

        context.saveGState()
        context.translateBy(x: rect.origin.x, y: rect.origin.y)

        for (pairIndex, pair) in sanitizedPairs.enumerated() {
            let leftCenter = eyePoint(for: pair.leftEyeCenter, in: rect.size)
            let rightCenter = eyePoint(for: pair.rightEyeCenter, in: rect.size)
            let rawDiameter = pair.baseDiameter * minDim * settings.scale
            let eyeDistance = hypot(rightCenter.x - leftCenter.x, rightCenter.y - leftCenter.y)
            let maxSafeDiameter = eyeDistance > 4 ? eyeDistance * 0.94 : minDim * 0.36
            let diameter = max(7, min(maxSafeDiameter, rawDiameter))
            let maxTravel = diameter * 0.22

            let rest = restPupilOffsets(
                style: settings.style,
                pairIndex: pairIndex,
                allPairs: sanitizedPairs,
                imageSize: rect.size,
                maxTravel: maxTravel
            )

            let eyeSpecs: [(CGPoint, CGPoint)] = [
                (leftCenter, rest.left),
                (rightCenter, rest.right)
            ]

            for (center, restOffset) in eyeSpecs {
                let offset = pupilOffset(
                    for: settings.style,
                    eyeCenter: center,
                    maxTravel: maxTravel,
                    restOffset: restOffset,
                    pointerInContainer: previewPointer
                )
                drawSinglePreviewEye(
                    in: context,
                    center: center,
                    diameter: diameter,
                    pupilOffset: offset,
                    style: settings.style,
                    irisColor: irisColor,
                    usesCustomIris: usesCustomIris
                )
            }
        }

        context.restoreGState()
    }

    private nonisolated static func drawSinglePreviewEye(
        in context: CGContext,
        center: CGPoint,
        diameter: CGFloat,
        pupilOffset: CGPoint,
        style: GooglyEyeStyle,
        irisColor: NSColor,
        usesCustomIris: Bool
    ) {
        let radius = diameter * 0.5
        let eyeRect = CGRect(x: center.x - radius, y: center.y - radius, width: diameter, height: diameter)

        context.saveGState()

        // Outer sclera with soft drop shadow.
        context.saveGState()
        context.setShadow(
            offset: CGSize(width: 0, height: -max(0.8, diameter * 0.04)),
            blur: max(1.2, diameter * 0.1),
            color: NSColor.black.withAlphaComponent(0.28).cgColor
        )
        context.setFillColor(NSColor(red: 0.98, green: 0.975, blue: 0.96, alpha: 1).cgColor)
        context.fillEllipse(in: eyeRect)
        context.restoreGState()

        // Subtle dark rim around sclera.
        context.setStrokeColor(NSColor(white: 0.12, alpha: 0.24).cgColor)
        context.setLineWidth(max(0.7, diameter * 0.032))
        context.strokeEllipse(in: eyeRect)

        // Clip interior to inner sclera circle.
        let innerRect = eyeRect.insetBy(dx: diameter * 0.03, dy: diameter * 0.03)
        context.addEllipse(in: innerRect)
        context.clip()

        // Inner plastic dome rim shading.
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        if let rimGradient = CGGradient(
            colorsSpace: colorSpace,
            colors: [
                NSColor.clear.cgColor,
                NSColor.clear.cgColor,
                NSColor.black.withAlphaComponent(0.11).cgColor
            ] as CFArray,
            locations: [0.0, 0.72, 1.0]
        ) {
            context.drawRadialGradient(
                rimGradient,
                startCenter: CGPoint(x: center.x - radius * 0.08, y: center.y + radius * 0.08),
                startRadius: 0,
                endCenter: center,
                endRadius: radius,
                options: [.drawsAfterEndLocation]
            )
        }

        // Iris + pupil.
        let pupilDiameter = diameter * 0.46
        let pupilCenter = CGPoint(x: center.x + pupilOffset.x, y: center.y + pupilOffset.y)
        let pupilRect = CGRect(
            x: pupilCenter.x - pupilDiameter * 0.5,
            y: pupilCenter.y - pupilDiameter * 0.5,
            width: pupilDiameter,
            height: pupilDiameter
        )
        context.setFillColor(irisColor.cgColor)
        context.fillEllipse(in: pupilRect)

        if usesCustomIris {
            let coreRect = pupilRect.insetBy(dx: pupilDiameter * 0.22, dy: pupilDiameter * 0.22)
            context.setFillColor(NSColor(white: 0.06, alpha: 0.92).cgColor)
            context.fillEllipse(in: coreRect)
        }

        // Specular catchlights.
        context.setFillColor(NSColor.white.withAlphaComponent(0.92).cgColor)
        let primarySize = max(1.4, pupilDiameter * 0.28)
        context.fillEllipse(in: CGRect(
            x: pupilRect.minX + pupilDiameter * 0.22,
            y: pupilRect.minY + pupilDiameter * 0.56,
            width: primarySize,
            height: primarySize
        ))
        let secondarySize = max(0.9, pupilDiameter * 0.13)
        context.fillEllipse(in: CGRect(
            x: pupilRect.minX + pupilDiameter * 0.58,
            y: pupilRect.minY + pupilDiameter * 0.24,
            width: secondarySize,
            height: secondarySize
        ))

        // Plastic dome crescent sheen.
        context.setFillColor(NSColor.white.withAlphaComponent(0.30).cgColor)
        context.fillEllipse(in: CGRect(
            x: eyeRect.minX + diameter * 0.20,
            y: eyeRect.minY + diameter * 0.64,
            width: diameter * 0.44,
            height: diameter * 0.22
        ))

        // Sleepy eyelid.
        if style == .sleepyBlink {
            let lidHeight = diameter * 0.40
            let lidRect = CGRect(
                x: eyeRect.minX - 2,
                y: eyeRect.maxY - lidHeight,
                width: diameter + 4,
                height: lidHeight + 2
            )
            context.setFillColor(NSColor(red: 0.91, green: 0.87, blue: 0.82, alpha: 0.96).cgColor)
            context.fill(lidRect)
            context.setStrokeColor(NSColor(white: 0.15, alpha: 0.55).cgColor)
            context.setLineWidth(max(1.0, diameter * 0.05))
            context.move(to: CGPoint(x: eyeRect.minX - 2, y: lidRect.minY))
            context.addLine(to: CGPoint(x: eyeRect.maxX + 2, y: lidRect.minY))
            context.strokePath()
        }

        context.restoreGState()
    }
}
