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

    /// Re-expresses pairs detected on the whole image in the coordinates of the visible slot.
    /// Collage cells and fixed Spaces crop (or letterbox) the image, so placing eyes from
    /// whole-image coordinates put them on the wrong spot, even between cells. Pairs whose eyes
    /// are cropped out of the slot are dropped instead of being drawn over a neighbour.
    /// `container` is the rectangle the result is normalized to; it defaults to the visible
    /// slot and is the whole print when several Film Lab panels share one overlay.
    static func remapped(_ pairs: [DetectedEyePair], imageFrame: CGRect, visibleRect: CGRect,
                         container: CGRect? = nil) -> [DetectedEyePair] {
        let box = container ?? visibleRect
        guard imageFrame.width > 0, imageFrame.height > 0, visibleRect.width > 0, visibleRect.height > 0,
              box.width > 0, box.height > 0 else { return pairs }
        if container == nil, abs(imageFrame.minX - visibleRect.minX) < 0.5, abs(imageFrame.minY - visibleRect.minY) < 0.5,
           abs(imageFrame.width - visibleRect.width) < 0.5, abs(imageFrame.height - visibleRect.height) < 0.5 {
            return pairs
        }
        func absolute(_ p: CGPoint) -> CGPoint {
            CGPoint(x: imageFrame.minX + p.x * imageFrame.width, y: imageFrame.minY + p.y * imageFrame.height)
        }
        // Keep a small margin so an eye is never sliced by the slot edge.
        let safe = visibleRect.insetBy(dx: visibleRect.width * 0.02, dy: visibleRect.height * 0.02)
        let diameterScale = min(imageFrame.width, imageFrame.height) / min(box.width, box.height)
        return pairs.compactMap { pair in
            let left = absolute(pair.leftEyeCenter), right = absolute(pair.rightEyeCenter)
            guard safe.contains(left), safe.contains(right) else { return nil }
            return DetectedEyePair(
                leftEyeCenter: CGPoint(x: (left.x - box.minX) / box.width, y: (left.y - box.minY) / box.height),
                rightEyeCenter: CGPoint(x: (right.x - box.minX) / box.width, y: (right.y - box.minY) / box.height),
                baseDiameter: pair.baseDiameter * diameterScale, isPet: pair.isPet)
        }
    }
}

// MARK: - Vision Face & Pet Detector

/// Runs Apple Vision face-landmark and pet detection off the main actor with a bounded LRU cache.
actor GooglyEyesFaceDetector {
    static let shared = GooglyEyesFaceDetector()
    static let maxCacheEntries = 256
    static let humanEyeScaleFactor: CGFloat = 0.36
    static let petEyeScaleFactor: CGFloat = 0.38
    static let minimumNormalizedEyeDiameter: CGFloat = 0.028
    static let maximumNormalizedEyeDiameter: CGFloat = 0.26
    static let petEyeRefinementRadiusNormalized: CGFloat = 0.014

    private struct CacheKey: Hashable {
        let filename: String
        let width, height: Int
        let renderKey: String
    }

    private var cache: [CacheKey: [DetectedEyePair]] = [:]
    private var accessOrder: [CacheKey] = []

    var cachedEntryCount: Int { cache.count }

    func cachedPairs(for filename: String, imageSize: CGSize, renderKey: String = "") -> [DetectedEyePair]? {
        let key = CacheKey(
            filename: filename,
            width: max(0, Int(imageSize.width.rounded())),
            height: max(0, Int(imageSize.height.rounded())),
            renderKey: renderKey
        )
        guard let hit = cache[key] else { return nil }
        touch(key)
        return hit
    }

    func clearCache() {
        cache.removeAll()
        accessOrder.removeAll()
    }

    func detectEyePairs(in image: NSImage, filename: String, renderKey: String = "") async -> [DetectedEyePair] {
        guard let cgImage = AppStoreGraphics.cgImage(from: image) else { return [] }
        return await detectEyePairs(in: cgImage, filename: filename, renderKey: renderKey)
    }

    func detectEyePairs(in cgImage: CGImage, filename: String, renderKey: String = "") async -> [DetectedEyePair] {
        let size = CGSize(width: cgImage.width, height: cgImage.height)
        guard size.width >= 16, size.height >= 16 else { return [] }
        let key = CacheKey(filename: filename, width: cgImage.width, height: cgImage.height, renderKey: renderKey)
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

        // Every photo is tried, not just those with a recognized cat or dog: the pose model
        // also finds kittens, foxes and other pets that the animal classifier misses.
        var poses = detectPetEyes(in: cgImage, expected: max(1, animalBoxes.count))
            .filter { eyes in !humanBoxes.contains { $0.insetBy(dx: -0.02, dy: -0.02).contains(eyes.midpoint) } }
        for box in animalBoxes {
            let expanded = box.insetBy(dx: -0.04, dy: -0.04)
            if let index = poses.indices.filter({ expanded.contains(poses[$0].left) && expanded.contains(poses[$0].right) })
                .max(by: { poses[$0].confidence < poses[$1].confidence }) {
                pairs.append(petEyePair(from: poses.remove(at: index), in: cgImage, imageSize: imageSize))
            } else {
                pairs.append(estimatePetEyePair(from: box, imageSize: imageSize))
            }
        }
        for eyes in poses where eyes.confidence >= petPoseOnlyConfidence {
            pairs.append(petEyePair(from: eyes, in: cgImage, imageSize: imageSize))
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
        return DetectedEyePair(
            leftEyeCenter: left,
            rightEyeCenter: right,
            baseDiameter: eyeDiameter(left: left, right: right, imageSize: imageSize, scaleFactor: humanEyeScaleFactor)
        )
    }

    private static func centroid(of region: VNFaceLandmarkRegion2D?, in box: CGRect) -> CGPoint? {
        guard let region, region.pointCount > 0 else { return nil }
        let pts = region.normalizedPoints
        let sum = pts.reduce(CGPoint.zero) { CGPoint(x: $0.x + $1.x, y: $0.y + $1.y) }
        let n = CGFloat(pts.count)
        return DetectedEyePair.clampPoint(CGPoint(x: box.minX + (sum.x / n) * box.width, y: box.minY + (sum.y / n) * box.height))
    }

    /// Eye positions from the animal pose model, in whole-image coordinates. `confidence` is the
    /// weakest of both eyes and the nose.
    private struct PetEyes {
        let left, right: CGPoint
        let confidence: CGFloat
        var midpoint: CGPoint { CGPoint(x: (left.x + right.x) * 0.5, y: (left.y + right.y) * 0.5) }
    }

    /// The pose model is trained on whole animals and often returns nothing for a portrait
    /// that fills the frame, so later passes shrink the photo inside a plain border.
    private static let petPoseMargins: [CGFloat] = [0, 0.25, 0.75]
    private static let petPoseOnlyConfidence: CGFloat = 0.6

    private static func detectPetEyes(in cgImage: CGImage, expected: Int) -> [PetEyes] {
        var best: [PetEyes] = []
        for margin in petPoseMargins {
            guard let input = margin == 0 ? cgImage : bordered(cgImage, margin: margin) else { continue }
            let request = VNDetectAnimalBodyPoseRequest()
            guard (try? VNImageRequestHandler(cgImage: input, options: [:]).perform([request])) != nil else { continue }
            func whole(_ p: CGPoint) -> CGPoint {
                CGPoint(x: p.x * (1 + 2 * margin) - margin, y: p.y * (1 + 2 * margin) - margin)
            }
            let found = (request.results ?? []).compactMap { pose -> PetEyes? in
                guard let l = try? pose.recognizedPoint(.leftEye), let r = try? pose.recognizedPoint(.rightEye),
                      l.confidence >= 0.3, r.confidence >= 0.3 else { return nil }
                let left = whole(l.location), right = whole(r.location)
                let unit = CGRect(x: 0, y: 0, width: 1, height: 1)
                guard unit.contains(left), unit.contains(right),
                      hypot(left.x - right.x, left.y - right.y) > 0.015 else { return nil }
                let nose = (try? pose.recognizedPoint(.nose))?.confidence ?? 0
                return PetEyes(left: left, right: right, confidence: CGFloat(min(l.confidence, r.confidence, nose)))
            }
            if found.count > best.count { best = found }
            if best.count >= expected { break }
        }
        return best
    }

    /// The photo centered in a gray border `margin` times its own size on every side.
    private static func bordered(_ image: CGImage, margin: CGFloat, maxPixel: CGFloat = 1280) -> CGImage? {
        let full = CGSize(width: CGFloat(image.width) * (1 + 2 * margin), height: CGFloat(image.height) * (1 + 2 * margin))
        let scale = min(1, maxPixel / max(full.width, full.height))
        let size = CGSize(width: (full.width * scale).rounded(), height: (full.height * scale).rounded())
        guard size.width >= 16, size.height >= 16,
              let ctx = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8,
                                  bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.setFillColor(CGColor(gray: 0.5, alpha: 1))
        ctx.fill(CGRect(origin: .zero, size: size))
        ctx.interpolationQuality = .high
        let w = size.width / (1 + 2 * margin), h = size.height / (1 + 2 * margin)
        ctx.draw(image, in: CGRect(x: (size.width - w) / 2, y: (size.height - h) / 2, width: w, height: h))
        return ctx.makeImage()
    }

    private static func petEyePair(from eyes: PetEyes, in cgImage: CGImage, imageSize: CGSize) -> DetectedEyePair {
        let left = refineDarkEyeCenter(around: eyes.left, in: cgImage)
        let right = refineDarkEyeCenter(around: eyes.right, in: cgImage)
        return DetectedEyePair(
            leftEyeCenter: left,
            rightEyeCenter: right,
            baseDiameter: eyeDiameter(left: left, right: right, imageSize: imageSize, scaleFactor: petEyeScaleFactor),
            isPet: true
        )
    }

    /// Refines a normalized bottom-left eye landmark toward the centroid of the darkest
    /// eye-socket cluster within `±searchRadiusNormalized`, eliminating Vision drift onto cheek fur.
    static func refineDarkEyeCenter(
        around normalizedPoint: CGPoint,
        in cgImage: CGImage,
        searchRadiusNormalized: CGFloat = petEyeRefinementRadiusNormalized
    ) -> CGPoint {
        let clamped = DetectedEyePair.clampPoint(normalizedPoint)
        let imgW = cgImage.width
        let imgH = cgImage.height
        guard imgW >= 16, imgH >= 16,
              searchRadiusNormalized.isFinite, searchRadiusNormalized > 0 else {
            return clamped
        }

        // Sample slightly wider than the maximum shift radius so an offset eyeball fits completely inside the disk.
        let sampleRadius = searchRadiusNormalized * 1.45
        let radX = sampleRadius * CGFloat(imgW)
        let radY = sampleRadius * CGFloat(imgH)
        let cxPx = clamped.x * CGFloat(imgW)
        // CGImage pixel coordinates have y = 0 at the top edge.
        let cyTopPx = (1.0 - clamped.y) * CGFloat(imgH)

        let cropX0 = max(0, Int(floor(cxPx - radX)))
        let cropX1 = min(imgW, Int(ceil(cxPx + radX)))
        let cropY0 = max(0, Int(floor(cyTopPx - radY)))
        let cropY1 = min(imgH, Int(ceil(cyTopPx + radY)))
        let cropW = cropX1 - cropX0
        let cropH = cropY1 - cropY0
        guard cropW >= 3, cropH >= 3,
              let cropped = cgImage.cropping(to: CGRect(x: cropX0, y: cropY0, width: cropW, height: cropH)) else {
            return clamped
        }

        let sampleW = min(32, cropW)
        let sampleH = min(32, cropH)
        var luma = [UInt8](repeating: 255, count: sampleW * sampleH)
        guard let ctx = CGContext(
            data: &luma,
            width: sampleW,
            height: sampleH,
            bitsPerComponent: 8,
            bytesPerRow: sampleW,
            space: AppStoreGraphics.grayColorSpace,
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else {
            return clamped
        }
        ctx.interpolationQuality = .medium
        ctx.draw(cropped, in: CGRect(x: 0, y: 0, width: sampleW, height: sampleH))

        var minVal: CGFloat = 1.0
        var maxVal: CGFloat = 0.0
        for byte in luma {
            let v = CGFloat(byte) / 255.0
            if v < minVal { minVal = v }
            if v > maxVal { maxVal = v }
        }
        let contrast = maxVal - minVal
        // Skip flat or uniformly bright/dark patches (e.g. solid black fur with no local socket contrast).
        guard contrast >= 0.14, minVal <= 0.42 else { return clamped }

        let darkThreshold = minVal + contrast * 0.34
        let invRadX = 1.0 / max(1.0, radX)
        let invRadY = 1.0 / max(1.0, radY)
        var sumW: CGFloat = 0
        var sumX: CGFloat = 0
        var sumY: CGFloat = 0

        for r in 0..<sampleH {
            let pyTop = CGFloat(cropY0) + (CGFloat(r) + 0.5) / CGFloat(sampleH) * CGFloat(cropH)
            let dy = (pyTop - cyTopPx) * invRadY
            let rowOffset = r * sampleW
            for c in 0..<sampleW {
                let v = CGFloat(luma[rowOffset + c]) / 255.0
                guard v < darkThreshold else { continue }
                let px = CGFloat(cropX0) + (CGFloat(c) + 0.5) / CGFloat(sampleW) * CGFloat(cropW)
                let dx = (px - cxPx) * invRadX
                let r2 = dx * dx + dy * dy
                guard r2 <= 1.0 else { continue }
                let darkness = darkThreshold - v
                // Mild center bias breaks ties without pulling the centroid off a slightly offset eyeball.
                let radialPrior = 0.80 + 0.20 * (1.0 - r2)
                let w = darkness * darkness * radialPrior
                sumW += w
                sumX += px * w
                sumY += pyTop * w
            }
        }

        guard sumW > 1e-6 else { return clamped }
        let refinedNormX = (sumX / sumW) / CGFloat(imgW)
        let refinedNormY = 1.0 - (sumY / sumW) / CGFloat(imgH)
        let dx = AppStoreGraphics.clamp(refinedNormX - clamped.x, min: -searchRadiusNormalized, max: searchRadiusNormalized)
        let dy = AppStoreGraphics.clamp(refinedNormY - clamped.y, min: -searchRadiusNormalized, max: searchRadiusNormalized)
        return DetectedEyePair.clampPoint(CGPoint(x: clamped.x + dx, y: clamped.y + dy))
    }

    static func estimatePetEyePair(from box: CGRect, imageSize: CGSize) -> DetectedEyePair {
        let aspect = box.width / max(box.height, 0.001)
        let wide = aspect > 1.25
        let y = box.minY + box.height * (wide ? 0.72 : 0.73)
        let halfSpan = box.width * (wide ? 0.085 : 0.115)
        let left = CGPoint(x: box.midX - halfSpan, y: y)
        let right = CGPoint(x: box.midX + halfSpan, y: y)
        return DetectedEyePair(
            leftEyeCenter: left,
            rightEyeCenter: right,
            baseDiameter: eyeDiameter(left: left, right: right, imageSize: imageSize, scaleFactor: petEyeScaleFactor),
            isPet: true
        )
    }

    private static func eyeDiameter(left: CGPoint, right: CGPoint, imageSize: CGSize, scaleFactor: CGFloat) -> CGFloat {
        let minDim = max(1, min(imageSize.width, imageSize.height))
        let pxDist = hypot((right.x - left.x) * imageSize.width, (right.y - left.y) * imageSize.height)
        return AppStoreGraphics.clamp(
            (pxDist / minDim) * scaleFactor,
            min: minimumNormalizedEyeDiameter,
            max: maximumNormalizedEyeDiameter
        )
    }

    private static func intersectionRatio(_ a: CGRect, _ b: CGRect) -> CGFloat {
        let inter = a.intersection(b)
        guard !inter.isNull, !inter.isEmpty else { return 0 }
        let minArea = min(a.width * a.height, b.width * b.height)
        return minArea > 0 ? (inter.width * inter.height) / minArea : 0
    }
}

// MARK: - Shared Sleepy Blink Scheduler

/// Single shared tolerant timer driving one-shot `.sleepyBlink` eyelid animations across all
/// active googly-eye widgets. Replaces `.repeatCount = .infinity` Core Animation keyframes so
/// WindowServer does not composite idle windows continuously at 60/120 Hz.
@MainActor
final class GooglyBlinkScheduler {
    static let shared = GooglyBlinkScheduler()
    static let blinkInterval: TimeInterval = 4.5
    static let blinkTolerance: TimeInterval = 1.0
    static let blinkDuration: CFTimeInterval = 0.45

    private struct Entry {
        weak var controller: GooglyEyesOverlayController?
    }

    private var entries: [ObjectIdentifier: Entry] = [:]
    private var timer: Timer?

    var registeredCount: Int {
        pruneDeallocated()
        return entries.count
    }

    var isTimerRunning: Bool { timer != nil }

    private init() {}

    func register(_ controller: GooglyEyesOverlayController) {
        entries[ObjectIdentifier(controller)] = Entry(controller: controller)
        reconcileTimer()
    }

    func unregister(_ controller: GooglyEyesOverlayController) {
        unregister(objectID: ObjectIdentifier(controller))
    }

    func unregister(objectID: ObjectIdentifier) {
        entries.removeValue(forKey: objectID)
        pruneDeallocated()
        reconcileTimer()
    }

    /// Deterministic hook used by the shared timer and unit tests to fire one blink cycle.
    func fireBlinkCycleNow() {
        pruneDeallocated()
        guard !entries.isEmpty else {
            reconcileTimer()
            return
        }
        for controller in entries.values.compactMap(\.controller) {
            controller.triggerOneShotBlink()
        }
    }

    private func pruneDeallocated() {
        entries = entries.filter { $0.value.controller != nil }
    }

    private func reconcileTimer() {
        if entries.isEmpty {
            timer?.invalidate()
            timer = nil
        } else if timer == nil {
            let scheduled = Timer(timeInterval: Self.blinkInterval, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.fireBlinkCycleNow()
                }
            }
            scheduled.tolerance = Self.blinkTolerance
            RunLoop.main.add(scheduled, forMode: .common)
            timer = scheduled
        }
    }
}

// MARK: - Googly Eyes Overlay Controller

/// Interactive `CALayer` googly-eye overlay driven by `DesktopPointerMonitor.shared`,
/// one-shot render-server wobble animations, and the shared tolerant `GooglyBlinkScheduler`.
@MainActor
final class GooglyEyesOverlayController {
    static let blinkAnimationKey = "googlySleepyBlink"
    static let wobbleAnimationKey = "googlyPupilWobble"
    static let restReturnAnimationKey = "googlyPupilRestReturn"
    nonisolated static let gazeDeltaDeadband: CGFloat = 0.06
    nonisolated static let diameterReuseToleranceRatio: CGFloat = 0.10
    nonisolated static let socketBitmapPad: CGFloat = 1.0

    private enum Palette {
        static let scleraCenter = AppStoreGraphics.sRGBColor(0.996, 0.994, 0.988)
        static let scleraMid = AppStoreGraphics.sRGBColor(0.968, 0.966, 0.958)
        static let scleraEdge = AppStoreGraphics.sRGBColor(0.895, 0.900, 0.912)
        static let scleraOuterRim = AppStoreGraphics.sRGBColor(0.10, 0.10, 0.12, 0.30)
        static let scleraInnerRimHighlight = AppStoreGraphics.sRGBColor(1, 1, 1, 0.55)
        static let defaultIris = AppStoreGraphics.sRGBColor(0.06, 0.06, 0.07)
        static let pupilCore = AppStoreGraphics.sRGBColor(0.03, 0.03, 0.04, 0.96)
        static let catchlight = AppStoreGraphics.sRGBColor(1, 1, 1, 0.84)
        static let secondaryBounce = AppStoreGraphics.sRGBColor(1, 1, 1, 0.28)
        static let eyelidTop = AppStoreGraphics.sRGBColor(0.93, 0.90, 0.85, 0.96)
        static let eyelidBottom = AppStoreGraphics.sRGBColor(0.84, 0.80, 0.75, 0.96)
        static let eyelidStroke = AppStoreGraphics.sRGBColor(0.16, 0.15, 0.14, 0.62)
        static let concaveShadowColors: CFArray = [
            AppStoreGraphics.sRGBColor(0, 0, 0, 0),
            AppStoreGraphics.sRGBColor(0, 0, 0, 0),
            AppStoreGraphics.sRGBColor(0, 0, 0, 0.08),
            AppStoreGraphics.sRGBColor(0, 0, 0, 0.22)
        ] as CFArray
    }

    private struct EyeLayout {
        let pairIndex: Int
        let center, restOffset: CGPoint
        let diameter, maxTravel: CGFloat
    }

    private struct EyeNode {
        var layout: EyeLayout
        let builtDiameter: CGFloat
        let rootLayer: CALayer
        let interiorLayer: CALayer
        let pupilCarrierLayer: CALayer
        let sheenLayer: CALayer
        let eyelidLayer: CALayer?
        var interiorMid: CGFloat
        var eyelidRestY: CGFloat
    }

    let containerLayer = CALayer()
    var convertScreenPointToLocal: ((CGPoint) -> CGPoint)?
    var reduceMotionOverride: Bool? { didSet { handleReduceMotionChange() } }
    /// Current widget tilt in degrees (CCW positive) so drag impulse and drop wobble
    /// align accurately with screen-space velocity and gravity.
    var activeTiltDegrees: CGFloat = 0

    nonisolated(unsafe) private var pointerObserverID: UUID?
    nonisolated(unsafe) private var reduceMotionObserver: NSObjectProtocol?
    private var eyeNodes: [EyeNode] = []
    private var builtStyle: GooglyEyeStyle?
    private var builtIrisColorHex: String?
    private var builtScaleTenths: Int?
    private var lastDragImpulseAt: CFTimeInterval = -.infinity
    private var lastImpulseDirection: CGVector = .zero
    private let blinkPhaseJitter: CFTimeInterval

    private(set) var isActive: Bool = true
    private(set) var effectiveSettings: GooglyEyesSettings?
    private(set) var clampedPairs: [DetectedEyePair] = []
    private(set) var currentImageRect: CGRect = .zero
    private(set) var committedGazeCount: Int = 0
    private(set) var layerRebuildCount: Int = 0

    var isAttached: Bool { containerLayer.superlayer != nil }
    var isTrackingPointer: Bool { pointerObserverID != nil }
    var renderedEyeCount: Int { eyeNodes.count }
    var effectiveReduceMotion: Bool { reduceMotionOverride ?? NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    init() {
        containerLayer.masksToBounds = false
        containerLayer.zPosition = 50
        let hash = UInt64(bitPattern: Int64(ObjectIdentifier(containerLayer).hashValue))
        blinkPhaseJitter = Double(hash % 7) * 0.08
    }

    deinit {
        if let obs = reduceMotionObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
        }
        let pointerID = pointerObserverID
        let objectID = ObjectIdentifier(self)
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                if let pointerID { DesktopPointerMonitor.shared.removeObserver(pointerID) }
                GooglyBlinkScheduler.shared.unregister(objectID: objectID)
            }
        } else {
            Task { @MainActor in
                if let pointerID { DesktopPointerMonitor.shared.removeObserver(pointerID) }
                GooglyBlinkScheduler.shared.unregister(objectID: objectID)
            }
        }
    }

    // MARK: - Free vs Pro Resolution & Lifecycle

    nonisolated static func resolvedSettings(_ settings: GooglyEyesSettings?, isPro: Bool, allowProPreview: Bool = false) -> GooglyEyesSettings? {
        guard let settings, settings.isEnabled else { return nil }
        return (isPro || allowProPreview)
            ? GooglyEyesSettings(isEnabled: true, style: settings.style, scale: settings.scale, irisColorHex: settings.irisColorHex)
            : GooglyEyesSettings(isEnabled: true)
    }

    /// Gates pointer tracking, wobble animations, and sleepy-blink scheduling against
    /// window occlusion and runtime activity policy. When deactivated, smoothly returns
    /// pupils to `restOffset` so eyes never freeze stuck mid-gaze.
    func setActive(_ active: Bool) {
        guard active != isActive else { return }
        isActive = active
        if !active {
            let reduced = effectiveReduceMotion
            withoutImplicitActions {
                for node in eyeNodes {
                    let fromPos = node.pupilCarrierLayer.presentation()?.position ?? node.pupilCarrierLayer.position
                    let restPos = CGPoint(x: node.interiorMid + node.layout.restOffset.x, y: node.interiorMid + node.layout.restOffset.y)
                    node.pupilCarrierLayer.removeAnimation(forKey: Self.wobbleAnimationKey)
                    node.pupilCarrierLayer.removeAnimation(forKey: Self.restReturnAnimationKey)
                    node.eyelidLayer?.removeAnimation(forKey: Self.blinkAnimationKey)
                    node.pupilCarrierLayer.position = restPos
                    if !reduced, hypot(restPos.x - fromPos.x, restPos.y - fromPos.y) > 0.25 {
                        let glide = CABasicAnimation(keyPath: "position")
                        glide.fromValue = NSValue(point: fromPos)
                        glide.toValue = NSValue(point: restPos)
                        glide.duration = 0.18
                        glide.timingFunction = CAMediaTimingFunction(name: .easeOut)
                        glide.isRemovedOnCompletion = true
                        node.pupilCarrierLayer.add(glide, forKey: Self.restReturnAnimationKey)
                    }
                }
            }
        }
        updateSubscriptions()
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
        lastDragImpulseAt = -.infinity
        lastImpulseDirection = .zero
        updateSubscriptions()
    }

    func configure(
        settings: GooglyEyesSettings?,
        pairs: [DetectedEyePair],
        imageRect: CGRect,
        isPro: Bool,
        allowProPreview: Bool = false,
        forceRebuild: Bool = false
    ) {
        currentImageRect = imageRect
        guard let resolved = Self.resolvedSettings(settings, isPro: isPro, allowProPreview: allowProPreview),
              !pairs.isEmpty, imageRect.width > 4, imageRect.height > 4 else {
            effectiveSettings = nil
            clampedPairs = []
            clearEyeLayers()
            withoutImplicitActions { containerLayer.isHidden = true }
            updateSubscriptions()
            return
        }

        let newClampedPairs = pairs.map { $0.clamped() }
        let scale = hostViewAndWindow()?.1.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        let scaleTenths = Int((scale * 10.0).rounded())
        let normalizedHex = resolved.irisColorHex.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let layouts = Self.resolvedEyeLayouts(pairs: newClampedPairs, settings: resolved, size: imageRect.size, minDiameter: 8)
        let reduced = effectiveReduceMotion

        if canReuseExistingNodes(
            layouts: layouts,
            pairs: newClampedPairs,
            style: resolved.style,
            normalizedHex: normalizedHex,
            scaleTenths: scaleTenths,
            forceRebuild: forceRebuild
        ) {
            effectiveSettings = resolved
            clampedPairs = newClampedPairs
            withoutImplicitActions {
                containerLayer.isHidden = false
                containerLayer.frame = imageRect
                for index in eyeNodes.indices {
                    updateEyeNode(&eyeNodes[index], with: layouts[index], reduced: reduced)
                }
            }
        } else {
            effectiveSettings = resolved
            clampedPairs = newClampedPairs
            let irisColor = NSColor.fromHex(resolved.irisColorHex)?.cgColor ?? Palette.defaultIris
            let customIris = Self.shouldDrawCustomIrisCore(irisColor: irisColor, normalizedHex: normalizedHex)

            withoutImplicitActions {
                containerLayer.isHidden = false
                containerLayer.frame = imageRect
                clearEyeLayers()
                for layout in layouts {
                    let node = buildEyeNode(layout: layout, style: resolved.style, irisColor: irisColor, customIris: customIris, scale: scale)
                    containerLayer.addSublayer(node.rootLayer)
                    eyeNodes.append(node)
                }
            }
            builtStyle = resolved.style
            builtIrisColorHex = normalizedHex
            builtScaleTenths = scaleTenths
            layerRebuildCount += 1
        }

        updateSubscriptions()
        if isActive && !reduced { updateGaze(forScreenPoint: NSEvent.mouseLocation) }
    }

    /// Updates eye geometry for a resized image rect; pass `forceRebuild: true` on `mouseUp`
    /// to re-rasterize crisp Retina eye bitmaps after a ±10% scaled drag-resize.
    func updateLayout(imageRect: CGRect, forceRebuild: Bool = false) {
        guard let settings = effectiveSettings, !clampedPairs.isEmpty else {
            currentImageRect = imageRect
            return
        }
        configure(
            settings: settings,
            pairs: clampedPairs,
            imageRect: imageRect,
            isPro: true,
            allowProPreview: true,
            forceRebuild: forceRebuild
        )
    }

    // MARK: - Drag & Drop Wobble

    @discardableResult
    func applyImpulse(velocity: CGVector, reduceMotion: Bool? = nil) -> Bool {
        guard isActive, !(reduceMotion ?? effectiveReduceMotion), !eyeNodes.isEmpty,
              velocity.dx.isFinite, velocity.dy.isFinite else { return false }
        let speed = hypot(velocity.dx, velocity.dy)
        guard speed > 1 else { return false }

        let localVel = Self.rotateScreenVectorToLocal(velocity, tiltDegrees: activeTiltDegrees)
        let dx = localVel.dx / speed
        let dy = localVel.dy / speed

        // Avoid restarting sin(0) = 0 on every mouseDragged tick while dragging smoothly in one direction.
        let now = CACurrentMediaTime()
        let hasActiveWobble = eyeNodes.first?.pupilCarrierLayer.animation(forKey: Self.wobbleAnimationKey) != nil
        let sameDirectionDot = dx * lastImpulseDirection.dx + dy * lastImpulseDirection.dy
        if hasActiveWobble && (now - lastDragImpulseAt) < 0.16 && sameDirectionDot > 0.35 {
            return false
        }
        lastDragImpulseAt = now
        lastImpulseDirection = CGVector(dx: dx, dy: dy)

        let strength = min(1.0, speed / 900.0)
        for (i, node) in eyeNodes.enumerated() {
            let amp = node.layout.maxTravel * (0.34 + 0.56 * strength)
            let sign: CGFloat = i.isMultiple(of: 2) ? 1 : -1
            let ampX = -dx * amp - dy * amp * 0.18 * sign
            let ampY = -dy * amp + dx * amp * 0.18 * sign
            installClampedWobble(on: node, ampX: ampX, ampY: ampY, duration: 0.68)
        }
        return true
    }

    @discardableResult
    func triggerDropWobble(reduceMotion: Bool? = nil) -> Bool {
        guard isActive, !(reduceMotion ?? effectiveReduceMotion), !eyeNodes.isEmpty else { return false }
        lastDragImpulseAt = -.infinity
        lastImpulseDirection = .zero

        // Rotate screen-space gravity (0, -1) and horizontal kick (1, 0) into the tilted widget frame.
        let localRight = Self.rotateScreenVectorToLocal(CGVector(dx: 1, dy: 0), tiltDegrees: activeTiltDegrees)
        let localGravity = Self.rotateScreenVectorToLocal(CGVector(dx: 0, dy: -1), tiltDegrees: activeTiltDegrees)

        for (i, node) in eyeNodes.enumerated() {
            let sign: CGFloat = i.isMultiple(of: 2) ? 1 : -1
            let sideAmp = node.layout.maxTravel * 0.42 * sign
            let dropAmp = node.layout.maxTravel * 0.78
            let ampX = localRight.dx * sideAmp + localGravity.dx * dropAmp
            let ampY = localRight.dy * sideAmp + localGravity.dy * dropAmp
            installClampedWobble(on: node, ampX: ampX, ampY: ampY, duration: 0.72)
        }
        return true
    }

    /// Fires a crisp one-shot 0.45s eyelid blink animation across all `.sleepyBlink` nodes.
    func triggerOneShotBlink() {
        guard hasActiveOverlay, isActive, !effectiveReduceMotion,
              effectiveSettings?.style == .sleepyBlink else { return }
        for node in eyeNodes {
            guard let lid = node.eyelidLayer else { continue }
            lid.add(
                makeOneShotBlinkAnimation(pairIndex: node.layout.pairIndex, restY: node.eyelidRestY, closedY: 0),
                forKey: Self.blinkAnimationKey
            )
        }
    }

    nonisolated static func rotateScreenVectorToLocal(_ vector: CGVector, tiltDegrees: CGFloat) -> CGVector {
        guard tiltDegrees.isFinite, abs(tiltDegrees) > 0.0001 else { return vector }
        let rad = -tiltDegrees * .pi / 180.0
        let c = cos(rad)
        let s = sin(rad)
        return CGVector(
            dx: vector.dx * c - vector.dy * s,
            dy: vector.dx * s + vector.dy * c
        )
    }

    private func installClampedWobble(on node: EyeNode, ampX: CGFloat, ampY: CGFloat, duration: CFTimeInterval) {
        let steps = 36
        let keyTimes = (0...steps).map { NSNumber(value: Double($0) / Double(steps)) }
        let currentOffset = CGPoint(
            x: node.pupilCarrierLayer.position.x - node.interiorMid,
            y: node.pupilCarrierLayer.position.y - node.interiorMid
        )
        let pupilRadius = node.pupilCarrierLayer.bounds.width * 0.5
        let safeRadius = max(0.5, node.interiorMid - pupilRadius * 0.90)

        var xs: [CGFloat] = []
        var ys: [CGFloat] = []
        xs.reserveCapacity(steps + 1)
        ys.reserveCapacity(steps + 1)

        for i in 0...steps {
            if i == steps {
                xs.append(0)
                ys.append(0)
                continue
            }
            let t = (CGFloat(i) / CGFloat(steps)) * CGFloat(duration)
            let decay = exp(-5.4 * t)
            let rawX = ampX * decay * sin(2 * .pi * 3.1 * t)
            let rawY = ampY * decay * sin(2 * .pi * 3.6 * t)
            let total = Self.clampVector(CGPoint(x: currentOffset.x + rawX, y: currentOffset.y + rawY), maxRadius: safeRadius)
            xs.append(total.x - currentOffset.x)
            ys.append(total.y - currentOffset.y)
        }

        let xAnim = CAKeyframeAnimation(keyPath: "transform.translation.x")
        xAnim.values = xs
        xAnim.keyTimes = keyTimes
        xAnim.isAdditive = true

        let yAnim = CAKeyframeAnimation(keyPath: "transform.translation.y")
        yAnim.values = ys
        yAnim.keyTimes = keyTimes
        yAnim.isAdditive = true

        let group = CAAnimationGroup()
        group.animations = [xAnim, yAnim]
        group.duration = duration
        group.isRemovedOnCompletion = true
        node.pupilCarrierLayer.add(group, forKey: Self.wobbleAnimationKey)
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

        let shouldTrack = hasActiveOverlay && isActive && !effectiveReduceMotion
        if shouldTrack && pointerObserverID == nil {
            pointerObserverID = DesktopPointerMonitor.shared.addObserver(includeDragEvents: true) { [weak self] pt in
                self?.updateGaze(forScreenPoint: pt)
            }
        } else if !shouldTrack, let id = pointerObserverID {
            DesktopPointerMonitor.shared.removeObserver(id)
            pointerObserverID = nil
        }

        let shouldBlink = shouldTrack && effectiveSettings?.style == .sleepyBlink
        if shouldBlink {
            GooglyBlinkScheduler.shared.register(self)
        } else {
            GooglyBlinkScheduler.shared.unregister(self)
        }
    }

    private func handleReduceMotionChange() {
        updateSubscriptions()
        guard !eyeNodes.isEmpty else { return }
        if effectiveReduceMotion {
            withoutImplicitActions {
                for node in eyeNodes {
                    node.pupilCarrierLayer.removeAnimation(forKey: Self.wobbleAnimationKey)
                    node.pupilCarrierLayer.removeAnimation(forKey: Self.restReturnAnimationKey)
                    node.eyelidLayer?.removeAnimation(forKey: Self.blinkAnimationKey)
                    node.pupilCarrierLayer.position = CGPoint(x: node.interiorMid + node.layout.restOffset.x, y: node.interiorMid + node.layout.restOffset.y)
                }
            }
        }
    }

    func updateGaze(forScreenPoint screenPoint: CGPoint) {
        guard let settings = effectiveSettings, !eyeNodes.isEmpty, isActive, !effectiveReduceMotion else { return }
        guard screenPoint.x.isFinite && screenPoint.y.isFinite else { return }
        let localPointer = resolveLocalPoint(fromScreenPoint: screenPoint)
        let pairCount = clampedPairs.count

        var maxDelta: CGFloat = 0
        var offsets: [CGPoint] = []
        offsets.reserveCapacity(eyeNodes.count)

        for node in eyeNodes {
            let offset = Self.pupilOffset(
                for: settings.style,
                eyeCenter: node.layout.center,
                eyeDiameter: node.layout.diameter,
                maxTravel: node.layout.maxTravel,
                restOffset: node.layout.restOffset,
                pointerInContainer: localPointer,
                pairCount: pairCount
            )
            offsets.append(offset)
            let current = node.pupilCarrierLayer.position
            let delta = hypot((node.interiorMid + offset.x) - current.x, (node.interiorMid + offset.y) - current.y)
            if delta > maxDelta { maxDelta = delta }
        }
        guard maxDelta >= Self.gazeDeltaDeadband else { return }

        withoutImplicitActions {
            for (index, node) in eyeNodes.enumerated() {
                let offset = offsets[index]
                node.pupilCarrierLayer.removeAnimation(forKey: Self.restReturnAnimationKey)
                node.pupilCarrierLayer.position = CGPoint(x: node.interiorMid + offset.x, y: node.interiorMid + offset.y)
            }
        }
        committedGazeCount += 1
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
        if let custom = convertScreenPointToLocal {
            let pt = custom(screenPoint)
            return (pt.x.isFinite && pt.y.isFinite) ? pt : nil
        }
        guard let (view, window) = hostViewAndWindow() else { return nil }
        let viewPoint = view.convert(window.convertPoint(fromScreen: screenPoint), from: nil)
        guard viewPoint.x.isFinite && viewPoint.y.isFinite else { return nil }
        let converted: CGPoint
        if let rootLayer = view.layer {
            if let targetPres = containerLayer.presentation(), let rootPres = rootLayer.presentation() {
                let presPt = rootPres.convert(viewPoint, to: targetPres)
                converted = (presPt.x.isFinite && presPt.y.isFinite) ? presPt : rootLayer.convert(viewPoint, to: containerLayer)
            } else {
                converted = rootLayer.convert(viewPoint, to: containerLayer)
            }
        } else {
            converted = CGPoint(x: viewPoint.x - containerLayer.frame.origin.x, y: viewPoint.y - containerLayer.frame.origin.y)
        }
        return (converted.x.isFinite && converted.y.isFinite) ? converted : nil
    }

    // MARK: - Layer Construction & In-Place Reuse

    private func canReuseExistingNodes(
        layouts: [EyeLayout],
        pairs: [DetectedEyePair],
        style: GooglyEyeStyle,
        normalizedHex: String,
        scaleTenths: Int,
        forceRebuild: Bool
    ) -> Bool {
        guard !eyeNodes.isEmpty,
              eyeNodes.count == layouts.count,
              clampedPairs == pairs,
              builtStyle == style,
              builtIrisColorHex == normalizedHex,
              builtScaleTenths == scaleTenths else {
            return false
        }
        for (node, layout) in zip(eyeNodes, layouts) {
            if forceRebuild {
                if abs(layout.diameter - node.builtDiameter) > 0.5 { return false }
            } else if abs(layout.diameter - node.builtDiameter) > node.builtDiameter * Self.diameterReuseToleranceRatio {
                return false
            }
        }
        return true
    }

    private func updateEyeNode(_ node: inout EyeNode, with layout: EyeLayout, reduced: Bool) {
        let d = layout.diameter
        let pad = Self.socketBitmapPad
        let diameterChanged = abs(d - node.layout.diameter) > 0.01

        node.rootLayer.position = layout.center

        if diameterChanged {
            let rootBounds = CGRect(origin: .zero, size: CGSize(width: d + pad * 2, height: d + pad * 2))
            let eyeRect = CGRect(x: pad, y: pad, width: d, height: d)
            let innerFrame = eyeRect.insetBy(dx: d * 0.04, dy: d * 0.04)
            let newMid = innerFrame.width * 0.5
            let pd = d * 0.45

            let oldMid = node.interiorMid
            let oldOffset = CGPoint(
                x: node.pupilCarrierLayer.position.x - oldMid,
                y: node.pupilCarrierLayer.position.y - oldMid
            )
            let travelScale = node.layout.maxTravel > 0.001 ? (layout.maxTravel / node.layout.maxTravel) : 1.0

            node.rootLayer.bounds = rootBounds
            node.rootLayer.shadowRadius = max(1.2, d * 0.085)
            node.rootLayer.shadowOffset = CGSize(width: 0, height: -max(0.8, d * 0.045))
            node.rootLayer.shadowPath = CGPath(ellipseIn: eyeRect, transform: nil)

            node.interiorLayer.frame = innerFrame
            node.interiorLayer.cornerRadius = newMid

            node.pupilCarrierLayer.bounds = CGRect(origin: .zero, size: CGSize(width: pd, height: pd))
            node.pupilCarrierLayer.shadowRadius = max(0.8, pd * 0.09)
            node.pupilCarrierLayer.shadowOffset = CGSize(width: 0, height: -max(0.4, pd * 0.05))
            node.pupilCarrierLayer.shadowPath = CGPath(ellipseIn: CGRect(origin: .zero, size: CGSize(width: pd, height: pd)), transform: nil)
            if reduced {
                node.pupilCarrierLayer.position = CGPoint(x: newMid + layout.restOffset.x, y: newMid + layout.restOffset.y)
            } else {
                node.pupilCarrierLayer.position = CGPoint(
                    x: newMid + oldOffset.x * travelScale,
                    y: newMid + oldOffset.y * travelScale
                )
            }

            node.sheenLayer.frame = CGRect(origin: .zero, size: innerFrame.size)

            if let lid = node.eyelidLayer {
                let restY = innerFrame.height * 0.60
                lid.bounds = CGRect(origin: .zero, size: innerFrame.size)
                lid.position = CGPoint(x: newMid, y: restY)
                node.eyelidRestY = restY
            }

            node.interiorMid = newMid
        } else if reduced {
            node.pupilCarrierLayer.position = CGPoint(x: node.interiorMid + layout.restOffset.x, y: node.interiorMid + layout.restOffset.y)
        }

        node.layout = layout
    }

    private func clearEyeLayers() {
        for node in eyeNodes {
            node.pupilCarrierLayer.removeAllAnimations()
            node.eyelidLayer?.removeAllAnimations()
            node.rootLayer.removeFromSuperlayer()
        }
        eyeNodes.removeAll()
        builtStyle = nil
        builtIrisColorHex = nil
        builtScaleTenths = nil
    }

    private func buildEyeNode(layout: EyeLayout, style: GooglyEyeStyle, irisColor: CGColor, customIris: Bool, scale: CGFloat) -> EyeNode {
        let d = layout.diameter
        let pad = Self.socketBitmapPad
        let rootBounds = CGRect(origin: .zero, size: CGSize(width: d + pad * 2, height: d + pad * 2))
        let eyeRect = CGRect(x: pad, y: pad, width: d, height: d)

        let root = CALayer()
        root.bounds = rootBounds
        root.position = layout.center
        root.contentsScale = scale
        root.shadowColor = AppStoreGraphics.sRGBColor(0, 0, 0)
        root.shadowOpacity = 0.28
        root.shadowRadius = max(1.2, d * 0.085)
        root.shadowOffset = CGSize(width: 0, height: -max(0.8, d * 0.045))
        root.shadowPath = CGPath(ellipseIn: eyeRect, transform: nil)
        root.contents = Self.renderLayerImage(size: rootBounds.size, scale: scale) {
            Self.drawEyeSocket(in: $0, eyeRect: eyeRect, drawShadow: false)
        }

        // Circular cornerRadius clip avoids an offscreen CAShapeLayer mask pass per eye.
        let innerFrame = eyeRect.insetBy(dx: d * 0.04, dy: d * 0.04)
        let interiorMid = innerFrame.width * 0.5
        let interior = CALayer()
        interior.frame = innerFrame
        interior.cornerRadius = interiorMid
        interior.masksToBounds = true
        interior.contentsScale = scale
        root.addSublayer(interior)

        let pd = d * 0.45
        let pupilBounds = CGRect(origin: .zero, size: CGSize(width: pd, height: pd))
        let pupilCarrier = CALayer()
        pupilCarrier.bounds = pupilBounds
        pupilCarrier.position = CGPoint(x: interiorMid + layout.restOffset.x, y: interiorMid + layout.restOffset.y)
        pupilCarrier.contentsScale = scale
        pupilCarrier.shadowColor = AppStoreGraphics.sRGBColor(0, 0, 0)
        pupilCarrier.shadowOpacity = 0.24
        pupilCarrier.shadowRadius = max(0.8, pd * 0.09)
        pupilCarrier.shadowOffset = CGSize(width: 0, height: -max(0.4, pd * 0.05))
        pupilCarrier.shadowPath = CGPath(ellipseIn: pupilBounds, transform: nil)
        pupilCarrier.contents = Self.renderLayerImage(size: pupilBounds.size, scale: scale) {
            Self.drawEyePupil(in: $0, pupilRect: pupilBounds, irisColor: irisColor, customIris: customIris)
        }
        interior.addSublayer(pupilCarrier)

        var eyelid: CALayer?
        let eyelidRestY = innerFrame.height * 0.60
        if style == .sleepyBlink {
            // Eyelid sits underneath the clear plastic dome sheen and translates on `position.y`
            // so the lash line stays crisp with zero stroke-width squish during blinks.
            let lid = CALayer()
            lid.anchorPoint = CGPoint(x: 0.5, y: 0.0)
            lid.bounds = CGRect(origin: .zero, size: innerFrame.size)
            lid.position = CGPoint(x: interiorMid, y: eyelidRestY)
            lid.contentsScale = scale
            lid.contents = Self.renderLayerImage(size: innerFrame.size, scale: scale) {
                Self.drawEyelid(in: $0, bounds: CGRect(origin: .zero, size: innerFrame.size), eyeDiameter: d)
            }
            interior.addSublayer(lid)
            eyelid = lid
        }

        let sheen = CALayer()
        sheen.frame = CGRect(origin: .zero, size: innerFrame.size)
        sheen.contentsScale = scale
        sheen.contents = Self.renderLayerImage(size: innerFrame.size, scale: scale) {
            Self.drawDomeSheen(in: $0, interiorRect: CGRect(origin: .zero, size: innerFrame.size))
        }
        interior.addSublayer(sheen)

        return EyeNode(
            layout: layout,
            builtDiameter: d,
            rootLayer: root,
            interiorLayer: interior,
            pupilCarrierLayer: pupilCarrier,
            sheenLayer: sheen,
            eyelidLayer: eyelid,
            interiorMid: interiorMid,
            eyelidRestY: eyelidRestY
        )
    }

    private func makeOneShotBlinkAnimation(pairIndex: Int, restY: CGFloat, closedY: CGFloat) -> CAKeyframeAnimation {
        let anim = CAKeyframeAnimation(keyPath: "position.y")
        anim.values = [restY, closedY, restY * 1.03, restY]
        anim.keyTimes = [0.0, 0.42, 0.82, 1.0]
        anim.duration = GooglyBlinkScheduler.blinkDuration
        anim.repeatCount = 1
        anim.isRemovedOnCompletion = true
        anim.timingFunctions = [.easeIn, .easeOut, .easeInEaseOut].map { CAMediaTimingFunction(name: $0) }
        let offset = blinkPhaseJitter + Double(pairIndex % 3) * 0.11
        if offset > 0.001 {
            anim.beginTime = CACurrentMediaTime() + offset
        }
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
            let d = max(minDiameter, min(dist > 4 ? dist * 0.90 : minDim * 0.34, pair.baseDiameter * minDim * settings.scale))
            let maxTravel = d * 0.20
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
            let droop = CGPoint(x: 0, y: -maxTravel * 0.24)
            return (droop, droop)
        case .crossEyed:
            let inward = maxTravel * 0.84
            return (
                CGPoint(x: ux * inward, y: uy * inward - maxTravel * 0.16),
                CGPoint(x: -ux * inward, y: -uy * inward - maxTravel * 0.16)
            )
        case .watchEachOther:
            if allPairs.count >= 2 {
                let myMid = eyePoint(for: pair.midpoint, in: imageSize)
                if let target = allPairs.enumerated()
                    .filter({ $0.offset != pairIndex })
                    .map({ eyePoint(for: $0.element.midpoint, in: imageSize) })
                    .min(by: { hypot($0.x - myMid.x, $0.y - myMid.y) < hypot($1.x - myMid.x, $1.y - myMid.y) }) {
                    let dx = target.x - myMid.x, dy = target.y - myMid.y
                    let d = max(0.001, hypot(dx, dy))
                    let off = CGPoint(x: (dx / d) * maxTravel * 0.88, y: (dy / d) * maxTravel * 0.88)
                    return (off, off)
                }
            }
            // Single-face `.watchEachOther` turns level toward the sibling eye (distinct from
            // `.crossEyed`'s downward nose-bridge cross) and glances toward nearby cursors.
            let toward = maxTravel * 0.78
            return (CGPoint(x: ux * toward, y: uy * toward), CGPoint(x: -ux * toward, y: -uy * toward))
        }
    }

    private nonisolated static func pupilOffset(
        for style: GooglyEyeStyle,
        eyeCenter: CGPoint,
        eyeDiameter: CGFloat,
        maxTravel: CGFloat,
        restOffset: CGPoint,
        pointerInContainer: CGPoint?,
        pairCount: Int
    ) -> CGPoint {
        guard let ptr = pointerInContainer, ptr.x.isFinite, ptr.y.isFinite else { return restOffset }
        let dx = ptr.x - eyeCenter.x, dy = ptr.y - eyeCenter.y, dist = hypot(dx, dy)
        let tracked: CGPoint
        if dist > 0.001 {
            let falloff = max(90.0, eyeDiameter * 5.5)
            let pull = maxTravel * CGFloat(tanh(Double(dist / falloff)))
            tracked = CGPoint(x: (dx / dist) * pull, y: (dy / dist) * pull)
        } else {
            tracked = .zero
        }
        switch style {
        case .classic:
            return tracked
        case .sleepyBlink:
            return clampVector(CGPoint(x: tracked.x * 0.76, y: tracked.y * 0.68 - maxTravel * 0.16), maxRadius: maxTravel)
        case .crossEyed:
            return clampVector(CGPoint(x: restOffset.x + tracked.x * 0.36, y: restOffset.y + tracked.y * 0.36), maxRadius: maxTravel)
        case .watchEachOther:
            if pairCount < 2 {
                // Single-face: lean dynamically toward the cursor when nearby, glance back at sibling when far.
                let proximity = CGFloat(exp(-Double(dist / max(120.0, eyeDiameter * 6.0))))
                let pointerWeight = 0.30 + 0.35 * proximity
                return clampVector(
                    CGPoint(
                        x: restOffset.x * (1.0 - 0.35 * proximity) + tracked.x * pointerWeight,
                        y: restOffset.y * (1.0 - 0.35 * proximity) + tracked.y * pointerWeight
                    ),
                    maxRadius: maxTravel
                )
            }
            return clampVector(CGPoint(x: restOffset.x + tracked.x * 0.30, y: restOffset.y + tracked.y * 0.30), maxRadius: maxTravel)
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
        let normalizedHex = settings.irisColorHex.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let irisColor = NSColor.fromHex(settings.irisColorHex)?.cgColor ?? Palette.defaultIris
        let customIris = shouldDrawCustomIrisCore(irisColor: irisColor, normalizedHex: normalizedHex)
        let previewPointer = gazeTarget ?? CGPoint(x: rect.width * 0.85, y: rect.height * 0.78)
        let clamped = pairs.map { $0.clamped() }

        context.saveGState()
        context.translateBy(x: rect.origin.x, y: rect.origin.y)
        for layout in resolvedEyeLayouts(pairs: clamped, settings: settings, size: rect.size, minDiameter: 7) {
            let d = layout.diameter, r = d * 0.5
            let eyeRect = CGRect(x: layout.center.x - r, y: layout.center.y - r, width: d, height: d)
            let innerRect = eyeRect.insetBy(dx: d * 0.04, dy: d * 0.04)
            let offset = pupilOffset(
                for: settings.style,
                eyeCenter: layout.center,
                eyeDiameter: d,
                maxTravel: layout.maxTravel,
                restOffset: layout.restOffset,
                pointerInContainer: previewPointer,
                pairCount: clamped.count
            )

            context.saveGState()
            drawEyeSocket(in: context, eyeRect: eyeRect, drawShadow: true)
            context.addEllipse(in: innerRect)
            context.clip()

            let pd = d * 0.45
            let pupilRect = CGRect(
                x: layout.center.x + offset.x - pd * 0.5,
                y: layout.center.y + offset.y - pd * 0.5,
                width: pd,
                height: pd
            )
            context.saveGState()
            context.setShadow(
                offset: CGSize(width: 0, height: -max(0.4, pd * 0.05)),
                blur: max(0.8, pd * 0.09),
                color: AppStoreGraphics.sRGBColor(0, 0, 0, 0.24)
            )
            drawEyePupil(in: context, pupilRect: pupilRect, irisColor: irisColor, customIris: customIris)
            context.restoreGState()

            if settings.style == .sleepyBlink {
                context.saveGState()
                context.translateBy(x: innerRect.minX, y: innerRect.minY + innerRect.height * 0.60)
                drawEyelid(in: context, bounds: CGRect(origin: .zero, size: innerRect.size), eyeDiameter: d)
                context.restoreGState()
            }

            drawDomeSheen(in: context, interiorRect: innerRect)
            context.restoreGState()
        }
        context.restoreGState()
    }

    private nonisolated static func shouldDrawCustomIrisCore(irisColor: CGColor, normalizedHex: String) -> Bool {
        guard normalizedHex != GooglyEyesSettings.defaultIrisColorHex else { return false }
        guard let converted = irisColor.converted(to: AppStoreGraphics.sRGBColorSpace, intent: .defaultIntent, options: nil),
              let comps = converted.components, comps.count >= 3 else {
            return false
        }
        let luma = 0.2126 * comps[0] + 0.7152 * comps[1] + 0.0722 * comps[2]
        // Keep pure black and near-black choices as glossy single-disc pupils instead of drawing a lighter core.
        return luma > 0.10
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
            ctx.setShadow(offset: CGSize(width: 0, height: -max(0.8, d * 0.045)), blur: max(1.2, d * 0.095), color: AppStoreGraphics.sRGBColor(0, 0, 0, 0.28))
        }
        ctx.setFillColor(Palette.scleraCenter)
        ctx.fillEllipse(in: eyeRect)
        ctx.restoreGState()

        // Subtle 3D plastic dome pearl shading inside sclera.
        ctx.saveGState()
        ctx.addEllipse(in: eyeRect)
        ctx.clip()
        if let baseGrad = CGGradient(
            colorsSpace: AppStoreGraphics.sRGBColorSpace,
            colors: [Palette.scleraCenter, Palette.scleraMid, Palette.scleraEdge] as CFArray,
            locations: [0, 0.62, 1]
        ) {
            ctx.drawRadialGradient(
                baseGrad,
                startCenter: CGPoint(x: center.x - r * 0.20, y: center.y + r * 0.22),
                startRadius: 0,
                endCenter: center,
                endRadius: r,
                options: [.drawsAfterEndLocation]
            )
        }
        // Concave inner socket wall shadow around the clear dome rim.
        if let rimGrad = CGGradient(
            colorsSpace: AppStoreGraphics.sRGBColorSpace,
            colors: Palette.concaveShadowColors,
            locations: [0, 0.66, 0.87, 1]
        ) {
            ctx.drawRadialGradient(
                rimGrad,
                startCenter: CGPoint(x: center.x + r * 0.08, y: center.y - r * 0.10),
                startRadius: 0,
                endCenter: center,
                endRadius: r,
                options: [.drawsAfterEndLocation]
            )
        }
        ctx.restoreGState()

        // Crisp outer plastic rim bevel + subtle upper-left inner edge catchlight.
        let rimWidth = max(0.75, d * 0.036)
        ctx.setStrokeColor(Palette.scleraOuterRim)
        ctx.setLineWidth(rimWidth)
        ctx.strokeEllipse(in: eyeRect.insetBy(dx: rimWidth * 0.5, dy: rimWidth * 0.5))

        ctx.saveGState()
        ctx.setStrokeColor(Palette.scleraInnerRimHighlight)
        ctx.setLineWidth(max(0.5, d * 0.024))
        ctx.addArc(center: center, radius: max(1, r - rimWidth * 1.15), startAngle: .pi * 0.55, endAngle: .pi * 1.02, clockwise: false)
        ctx.strokePath()
        ctx.restoreGState()
    }

    private nonisolated static func drawEyePupil(in ctx: CGContext, pupilRect: CGRect, irisColor: CGColor, customIris: Bool) {
        let pd = pupilRect.width, r = pd * 0.5, center = CGPoint(x: pupilRect.midX, y: pupilRect.midY)

        ctx.saveGState()
        ctx.addEllipse(in: pupilRect)
        ctx.clip()

        if customIris,
           let comps = irisColor.converted(to: AppStoreGraphics.sRGBColorSpace, intent: .defaultIntent, options: nil)?.components,
           comps.count >= 3 {
            let lightIris = AppStoreGraphics.sRGBColor(min(1, comps[0] * 1.25 + 0.08), min(1, comps[1] * 1.25 + 0.08), min(1, comps[2] * 1.25 + 0.08), 1)
            let darkLimbal = AppStoreGraphics.sRGBColor(comps[0] * 0.55, comps[1] * 0.55, comps[2] * 0.55, 1)
            if let irisGrad = CGGradient(
                colorsSpace: AppStoreGraphics.sRGBColorSpace,
                colors: [lightIris, irisColor, darkLimbal] as CFArray,
                locations: [0, 0.72, 1]
            ) {
                ctx.drawRadialGradient(
                    irisGrad,
                    startCenter: CGPoint(x: center.x - r * 0.18, y: center.y + r * 0.18),
                    startRadius: 0,
                    endCenter: center,
                    endRadius: r,
                    options: [.drawsAfterEndLocation]
                )
            } else {
                ctx.setFillColor(irisColor)
                ctx.fill(pupilRect)
            }
            ctx.setFillColor(Palette.pupilCore)
            ctx.fillEllipse(in: pupilRect.insetBy(dx: pd * 0.24, dy: pd * 0.24))
        } else {
            // Glossy jet-black plastic disc with subtle specular dome gradient.
            if let discGrad = CGGradient(
                colorsSpace: AppStoreGraphics.sRGBColorSpace,
                colors: [
                    AppStoreGraphics.sRGBColor(0.20, 0.20, 0.22, 1),
                    AppStoreGraphics.sRGBColor(0.06, 0.06, 0.07, 1),
                    AppStoreGraphics.sRGBColor(0.02, 0.02, 0.03, 1)
                ] as CFArray,
                locations: [0, 0.52, 1]
            ) {
                ctx.drawRadialGradient(
                    discGrad,
                    startCenter: CGPoint(x: center.x - r * 0.26, y: center.y + r * 0.26),
                    startRadius: 0,
                    endCenter: center,
                    endRadius: r,
                    options: [.drawsAfterEndLocation]
                )
            } else {
                ctx.setFillColor(irisColor)
                ctx.fill(pupilRect)
            }
        }
        ctx.restoreGState()

        // Crisp, restrained glossy plastic specular catchlight + tiny opposite rim bounce.
        let pSpec = max(1.0, pd * 0.17)
        let sSpec = max(0.65, pd * 0.085)
        ctx.setFillColor(Palette.catchlight)
        ctx.fillEllipse(in: CGRect(x: pupilRect.minX + pd * 0.25, y: pupilRect.minY + pd * 0.60, width: pSpec, height: pSpec))
        ctx.setFillColor(Palette.secondaryBounce)
        ctx.fillEllipse(in: CGRect(x: pupilRect.minX + pd * 0.64, y: pupilRect.minY + pd * 0.22, width: sSpec, height: sSpec))
    }

    private nonisolated static func drawDomeSheen(in ctx: CGContext, interiorRect: CGRect) {
        let d = interiorRect.width, r = d * 0.5
        let center = CGPoint(x: interiorRect.midX, y: interiorRect.midY)
        guard d >= 4 else { return }

        // Delicate curved crescent glass highlight hugging the upper-left plastic dome rim
        // so it reads as clear molded plastic without washing out an up-left pupil.
        ctx.saveGState()
        let arcRadius = r * 0.80
        ctx.setLineCap(.round)
        ctx.setLineWidth(max(1.0, d * 0.075))
        ctx.setStrokeColor(AppStoreGraphics.sRGBColor(1, 1, 1, 0.44))
        ctx.addArc(center: center, radius: arcRadius, startAngle: .pi * 0.62, endAngle: .pi * 0.96, clockwise: false)
        ctx.strokePath()

        ctx.setLineWidth(max(0.65, d * 0.036))
        ctx.setStrokeColor(AppStoreGraphics.sRGBColor(1, 1, 1, 0.28))
        ctx.addArc(center: center, radius: r * 0.86, startAngle: .pi * 1.66, endAngle: .pi * 1.88, clockwise: false)
        ctx.strokePath()
        ctx.restoreGState()
    }

    private nonisolated static func drawEyelid(in ctx: CGContext, bounds: CGRect, eyeDiameter: CGFloat) {
        let fillRect = CGRect(x: bounds.minX - 2, y: bounds.minY, width: bounds.width + 4, height: bounds.height + 2)
        ctx.saveGState()
        ctx.clip(to: fillRect)
        if let grad = CGGradient(
            colorsSpace: AppStoreGraphics.sRGBColorSpace,
            colors: [Palette.eyelidTop, Palette.eyelidBottom] as CFArray,
            locations: [0, 1]
        ) {
            ctx.drawLinearGradient(
                grad,
                start: CGPoint(x: bounds.midX, y: bounds.maxY),
                end: CGPoint(x: bounds.midX, y: bounds.minY),
                options: []
            )
        } else {
            ctx.setFillColor(Palette.eyelidTop)
            ctx.fill(fillRect)
        }
        ctx.restoreGState()

        let lashWidth = max(1.0, eyeDiameter * 0.048)
        ctx.setStrokeColor(Palette.eyelidStroke)
        ctx.setLineWidth(lashWidth)
        ctx.move(to: CGPoint(x: bounds.minX - 2, y: bounds.minY + lashWidth * 0.5))
        ctx.addLine(to: CGPoint(x: bounds.maxX + 2, y: bounds.minY + lashWidth * 0.5))
        ctx.strokePath()
    }
}
