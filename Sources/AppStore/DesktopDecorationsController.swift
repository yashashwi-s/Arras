import AppKit
import Combine
import Foundation
import QuartzCore

// MARK: - UUID-Keyed Decoration Target

/// Describes one desktop photo target in global screen coordinates so desktop decorations
/// track, translate, clip, and prune per-photo overlays deterministically by photo UUID.
struct DecorationTarget: Equatable {
    let id: UUID
    let frame: CGRect
    let cornerRadius: CGFloat
    let tiltDegrees: CGFloat
    let isCutoutSticker: Bool

    init(
        id: UUID,
        frame: CGRect,
        cornerRadius: CGFloat = 0,
        tiltDegrees: CGFloat = 0,
        isCutoutSticker: Bool = false
    ) {
        self.id = id
        self.frame = frame
        self.cornerRadius = max(0, cornerRadius)
        self.tiltDegrees = tiltDegrees
        self.isCutoutSticker = isCutoutSticker
    }
}

/// Velocity-scaled snow burst emitted when a snowy photo moves briskly across the desktop.
struct ShedSnowBurst: Equatable {
    let point: CGPoint
    let velocity: CGVector
    let amount: CGFloat
}

// MARK: - Snow Accumulation, Swept Brush-Off & Melt Model

/// Tracks settled snow depth across fine horizontal bins along one photo frame's top edge.
/// Pure value type so collision, swept cursor brush-off, brisk-drag shedding, and melt stay
/// deterministic and thoroughly unit-testable.
struct FrameSnowDrift: Equatable {
    static let defaultBinWidth: CGFloat = 6
    static let maxDepth: CGFloat = 18
    static let defaultGraceDuration: CGFloat = 1.4

    let id: UUID
    let frame: CGRect
    let cornerRadius: CGFloat
    let tiltDegrees: CGFloat
    let binWidth: CGFloat
    var depths: [CGFloat]
    var graceRemaining: [CGFloat]

    init(
        id: UUID = UUID(),
        frame: CGRect,
        cornerRadius: CGFloat = 0,
        tiltDegrees: CGFloat = 0,
        binWidth: CGFloat = FrameSnowDrift.defaultBinWidth
    ) {
        self.id = id
        self.frame = frame
        self.cornerRadius = max(0, cornerRadius)
        self.tiltDegrees = tiltDegrees
        self.binWidth = max(2, binWidth)
        let count = max(1, Int(ceil(max(1, frame.width) / self.binWidth)))
        self.depths = Array(repeating: 0, count: count)
        self.graceRemaining = Array(repeating: 0, count: count)
    }

    var totalSnow: CGFloat { depths.reduce(0, +) }
    var maxSettledDepth: CGFloat { depths.max() ?? 0 }

    func depth(atX x: CGFloat) -> CGFloat {
        let localX = x - frame.minX
        guard frame.width > 0, !depths.isEmpty, localX >= 0, localX <= frame.width else { return 0 }
        return depths[binIndex(for: localX)]
    }

    /// Deposits snow at `x`, softly feathering across neighboring bins for organic pillowy mounds.
    @discardableResult
    mutating func accumulate(atX x: CGFloat, amount: CGFloat, maxDepth: CGFloat = FrameSnowDrift.maxDepth) -> Bool {
        let localX = x - frame.minX
        guard frame.width > 0, amount > 0, !depths.isEmpty,
              localX >= -binWidth * 0.5, localX <= frame.width + binWidth * 0.5 else { return false }
        let idx = binIndex(for: localX)
        let weights: [(Int, CGFloat, CGFloat)] = [
            (-2, 0.30, 0.50),
            (-1, 0.62, 0.80),
            (0, 1.00, 1.00),
            (1, 0.62, 0.80),
            (2, 0.30, 0.50),
        ]
        for (offset, weight, graceScale) in weights {
            let targetIdx = idx + offset
            guard depths.indices.contains(targetIdx) else { continue }
            depths[targetIdx] = min(maxDepth, depths[targetIdx] + amount * weight)
            graceRemaining[targetIdx] = max(graceRemaining[targetIdx], Self.defaultGraceDuration * graceScale)
        }
        return true
    }

    /// Brushes settled snow along the swept cursor segment `previousPoint -> currentPoint` so
    /// fast pointer swipes never skip intermediate bins along a photo's top edge.
    mutating func brushOff(
        from previousPoint: CGPoint,
        to currentPoint: CGPoint,
        brushRadius: CGFloat = 34,
        verticalTolerance: CGFloat = 28
    ) -> [(x: CGFloat, amount: CGFloat)] {
        guard frame.width > 0, !depths.isEmpty else { return [] }
        let minTopY = frame.maxY - verticalTolerance
        let maxTopY = frame.maxY + Self.maxDepth + verticalTolerance
        let segMinX = min(previousPoint.x, currentPoint.x)
        let segMaxX = max(previousPoint.x, currentPoint.x)
        let segMinY = min(previousPoint.y, currentPoint.y)
        let segMaxY = max(previousPoint.y, currentPoint.y)
        guard segMaxX >= frame.minX - brushRadius, segMinX <= frame.maxX + brushRadius,
              segMaxY >= minTopY, segMinY <= maxTopY else {
            return []
        }

        let vx = currentPoint.x - previousPoint.x
        let vy = currentPoint.y - previousPoint.y
        let segLenSq = vx * vx + vy * vy
        let core = brushRadius * 0.58
        let falloff = max(1, brushRadius - core)
        var displaced: [(x: CGFloat, amount: CGFloat)] = []

        for idx in depths.indices where depths[idx] > 0.05 {
            let cx = frame.minX + (CGFloat(idx) + 0.5) * binWidth
            let cy = frame.maxY + depths[idx] * 0.45
            let closest: CGPoint
            if segLenSq < 0.0001 {
                closest = currentPoint
            } else {
                let t = AppStoreGraphics.clamp(((cx - previousPoint.x) * vx + (cy - previousPoint.y) * vy) / segLenSq, min: 0, max: 1)
                closest = CGPoint(x: previousPoint.x + vx * t, y: previousPoint.y + vy * t)
            }
            guard closest.y >= minTopY, closest.y <= maxTopY else { continue }
            let dist = abs(cx - closest.x)
            guard dist <= brushRadius else { continue }
            let factor = dist <= core ? 1.0 : max(0, 1.0 - (dist - core) / falloff)
            let removed = depths[idx] * factor
            guard removed > 0.05 else { continue }
            let remaining = depths[idx] - removed
            if remaining >= 0.08 {
                depths[idx] = remaining
            } else {
                depths[idx] = 0
                graceRemaining[idx] = 0
            }
            displaced.append((x: cx, amount: removed))
        }
        return displaced
    }

    /// Point-sample wrapper retained for backwards compatibility with existing callers/tests.
    mutating func brushOff(
        near point: CGPoint,
        brushRadius: CGFloat = 34,
        verticalTolerance: CGFloat = 28
    ) -> [(x: CGFloat, amount: CGFloat)] {
        brushOff(from: point, to: point, brushRadius: brushRadius, verticalTolerance: verticalTolerance)
    }

    /// Gently diffuses sharp peaks into immediate neighbors while preserving brushed gaps.
    mutating func smoothNeighbors(strength: CGFloat = 0.14) {
        guard depths.count >= 3, strength > 0 else { return }
        let snapshot = depths
        let half = strength * 0.5
        for idx in depths.indices where snapshot[idx] > 0.05 {
            let left = idx > 0 ? snapshot[idx - 1] : 0
            let right = idx + 1 < snapshot.count ? snapshot[idx + 1] : 0
            depths[idx] = min(Self.maxDepth, max(0, snapshot[idx] * (1.0 - strength) + (left + right) * half))
        }
    }

    /// Computes a softly smoothed display profile for pillowy Bezier rendering without eroding
    /// stored depths or closing cleanly brushed-off gaps.
    func smoothedVisualDepths() -> [CGFloat] {
        guard depths.count >= 3 else { return depths }
        var pass = depths
        for _ in 0..<2 {
            var next = pass
            for i in pass.indices {
                let left = i > 0 ? pass[i - 1] : 0
                let center = pass[i]
                let right = i + 1 < pass.count ? pass[i + 1] : 0
                if center <= 0.04 && (left <= 0.04 || right <= 0.04) {
                    next[i] = 0
                } else {
                    next[i] = min(Self.maxDepth, left * 0.22 + center * 0.56 + right * 0.22)
                }
            }
            pass = next
        }
        // Taper subtly near rounded corners so mounds nestle smoothly inside the top edge.
        let cornerTaperWidth = min(cornerRadius * 0.65, frame.width * 0.16)
        if cornerTaperWidth > 1 {
            for i in pass.indices where pass[i] > 0 {
                let localX = (CGFloat(i) + 0.5) * binWidth
                let distFromEdge = min(localX, frame.width - localX)
                if distFromEdge < cornerTaperWidth {
                    let u = AppStoreGraphics.clamp(distFromEdge / cornerTaperWidth, min: 0, max: 1)
                    pass[i] *= u * u * (3 - 2 * u)
                }
            }
        }
        return pass
    }

    /// Melts settled snow gently; recently deposited bins melt at a calmer rate during their
    /// short grace window so pillowy mounds build naturally and melt smoothly when left alone.
    mutating func applyMelt(dt: TimeInterval, linearRate: CGFloat = 0.035, decayRate: CGFloat = 0.010) {
        guard dt > 0 else { return }
        let step = CGFloat(dt)
        for idx in depths.indices where depths[idx] > 0 {
            let grace = graceRemaining[idx]
            let meltScale: CGFloat
            if grace > 0 {
                graceRemaining[idx] = max(0, grace - step)
                meltScale = 0.25
            } else {
                meltScale = 1.0
            }
            let effStep = step * meltScale
            let retention = max(0, 1.0 - decayRate * effStep)
            let next = depths[idx] * retention - linearRate * effStep
            if next > 0.02 {
                depths[idx] = next
            } else {
                depths[idx] = 0
                graceRemaining[idx] = 0
            }
        }
    }

    mutating func seedStaticDrift(intensity: CGFloat) {
        let peak = Self.maxDepth * (0.40 + 0.36 * AppStoreGraphics.clamp(intensity, min: 0.2, max: 1.0))
        let count = depths.count
        for idx in depths.indices {
            let u = count > 1 ? CGFloat(idx) / CGFloat(count - 1) : 0.5
            depths[idx] = peak * pow(max(0, sin(u * .pi)), 0.55) * (0.80 + 0.20 * sin(u * .pi * 3.0 + 0.6))
            graceRemaining[idx] = 0
        }
    }

    /// Translates or resamples this drift onto `target`, shedding snow puffs if moved briskly.
    /// Moves or resamples the drift onto `target` without losing snow. Shedding is separate
    /// (`shed(displacement:threshold:)`) so it can be judged per rendered frame, independent of
    /// how many mouse events a drag delivers.
    func updated(for target: DecorationTarget) -> (drift: FrameSnowDrift, shapeChanged: Bool) {
        let sizeChanged = abs(target.frame.width - frame.width) > 0.5 || abs(target.cornerRadius - cornerRadius) > 0.5
        let workingDepths = depths
        let workingGrace = graceRemaining

        var next = FrameSnowDrift(
            id: target.id,
            frame: target.frame,
            cornerRadius: target.cornerRadius,
            tiltDegrees: target.tiltDegrees,
            binWidth: binWidth
        )
        if workingDepths.count == next.depths.count {
            next.depths = workingDepths
            next.graceRemaining = workingGrace
        } else if !workingDepths.isEmpty && !next.depths.isEmpty {
            let oldMax = workingDepths.count - 1
            let newCount = next.depths.count
            for idx in 0..<newCount {
                let u = newCount > 1 ? CGFloat(idx) / CGFloat(newCount - 1) : 0.5
                let src = AppStoreGraphics.clamp(Int((u * CGFloat(oldMax)).rounded()), min: 0, max: oldMax)
                next.depths[idx] = workingDepths[src]
                next.graceRemaining[idx] = workingGrace[src]
            }
        }
        return (next, sizeChanged)
    }

    /// Sheds part of the drift after the photo moved by `displacement` within one frame.
    /// Bursts start partway along the path the snow travelled, flung in the drag direction.
    mutating func shed(displacement: CGVector, threshold: CGFloat) -> [ShedSnowBurst] {
        let delta = hypot(displacement.dx, displacement.dy)
        guard delta > threshold, totalSnow > 0.25 else { return [] }
        let shedFraction = AppStoreGraphics.clamp((delta - threshold) * 0.0085, min: 0.07, max: 0.48)
        let vxBase = AppStoreGraphics.clamp(displacement.dx * 4.2, min: -220, max: 220)
        let vyBase = AppStoreGraphics.clamp(displacement.dy * 3.2 + 48, min: 18, max: 180)
        let snowBins = depths.indices.filter { depths[$0] > 0.35 }
        let strideStep = max(1, snowBins.count / 16)
        var bursts: [ShedSnowBurst] = []
        for (order, idx) in snowBins.enumerated() {
            let removed = depths[idx] * shedFraction
            guard removed > 0.05 else { continue }
            let remaining = depths[idx] - removed
            depths[idx] = remaining >= 0.08 ? remaining : 0
            if remaining < 0.08 { graceRemaining[idx] = 0 }
            if order.isMultiple(of: strideStep) {
                let x = frame.minX + (CGFloat(idx) + 0.5) * binWidth - displacement.dx * 0.65
                let y = frame.maxY - displacement.dy * 0.65 + depths[idx] * 0.35
                bursts.append(ShedSnowBurst(
                    point: CGPoint(x: x, y: y),
                    velocity: CGVector(dx: vxBase, dy: vyBase),
                    amount: removed
                ))
            }
        }
        return bursts
    }

    private func binIndex(for localX: CGFloat) -> Int {
        AppStoreGraphics.clamp(Int(floor(localX / binWidth)), min: 0, max: depths.count - 1)
    }
}

/// Manages UUID-keyed settled snowdrifts across all visible non-sticker photo targets on a screen.
struct SnowDriftField: Equatable {
    private(set) var drifts: [FrameSnowDrift] = []
    var totalSnow: CGFloat { drifts.reduce(0) { $0 + $1.totalSnow } }

    func drift(for id: UUID) -> FrameSnowDrift? {
        drifts.first { $0.id == id }
    }

    /// Updates drifts keyed strictly by `target.id`: translates moved targets, resamples resized
    /// targets, and immediately removes hidden/deleted/sticker UUIDs.
    @discardableResult
    mutating func updateTargets(
        _ targets: [DecorationTarget],
        staticIntensity: CGFloat? = nil
    ) -> Set<UUID> {
        let previousByID = Dictionary(uniqueKeysWithValues: drifts.map { ($0.id, $0) })
        var next: [FrameSnowDrift] = []
        next.reserveCapacity(targets.count)
        var dirtyIDs = Set<UUID>()

        for target in targets where !target.isCutoutSticker && target.frame.width >= 20 && target.frame.height >= 20 {
            if let staticIntensity {
                var drift = FrameSnowDrift(
                    id: target.id,
                    frame: target.frame,
                    cornerRadius: target.cornerRadius,
                    tiltDegrees: target.tiltDegrees
                )
                drift.seedStaticDrift(intensity: staticIntensity)
                next.append(drift)
                dirtyIDs.insert(target.id)
                continue
            }
            if let existing = previousByID[target.id] {
                let result = existing.updated(for: target)
                next.append(result.drift)
                if result.shapeChanged { dirtyIDs.insert(target.id) }
            } else {
                next.append(FrameSnowDrift(
                    id: target.id,
                    frame: target.frame,
                    cornerRadius: target.cornerRadius,
                    tiltDegrees: target.tiltDegrees
                ))
                dirtyIDs.insert(target.id)
            }
        }
        drifts = next
        return dirtyIDs
    }

    mutating func shed(id: UUID, displacement: CGVector, threshold: CGFloat) -> [ShedSnowBurst] {
        guard let index = drifts.firstIndex(where: { $0.id == id }) else { return [] }
        return drifts[index].shed(displacement: displacement, threshold: threshold)
    }

    @discardableResult
    mutating func collideFlake(
        x: CGFloat,
        previousY: CGFloat,
        nextY: CGFloat,
        amount: CGFloat,
        hitDriftID: inout UUID?
    ) -> Bool {
        for idx in drifts.indices {
            let f = drifts[idx].frame
            guard x >= f.minX + 2, x <= f.maxX - 2 else { continue }
            let surfaceY = f.maxY + drifts[idx].depth(atX: x)
            if previousY >= f.maxY - 2 && nextY <= surfaceY + 3 && nextY >= f.maxY - 28 {
                if drifts[idx].accumulate(atX: x, amount: amount) {
                    hitDriftID = drifts[idx].id
                    return true
                }
            }
        }
        return false
    }

    @discardableResult
    mutating func collideFlake(x: CGFloat, previousY: CGFloat, nextY: CGFloat, amount: CGFloat) -> Bool {
        var unused: UUID?
        return collideFlake(x: x, previousY: previousY, nextY: nextY, amount: amount, hitDriftID: &unused)
    }

    mutating func brushOff(
        from previousPoint: CGPoint,
        to currentPoint: CGPoint,
        brushRadius: CGFloat = 34,
        verticalTolerance: CGFloat = 28,
        affectedIDs: inout Set<UUID>
    ) -> [(point: CGPoint, amount: CGFloat)] {
        var results: [(point: CGPoint, amount: CGFloat)] = []
        for idx in drifts.indices {
            let topY = drifts[idx].frame.maxY
            let displaced = drifts[idx].brushOff(
                from: previousPoint,
                to: currentPoint,
                brushRadius: brushRadius,
                verticalTolerance: verticalTolerance
            )
            if !displaced.isEmpty {
                affectedIDs.insert(drifts[idx].id)
                for item in displaced {
                    results.append((point: CGPoint(x: item.x, y: topY + 2), amount: item.amount))
                }
            }
        }
        return results
    }

    mutating func brushOff(
        from previousPoint: CGPoint,
        to currentPoint: CGPoint,
        brushRadius: CGFloat = 34,
        verticalTolerance: CGFloat = 28
    ) -> [(point: CGPoint, amount: CGFloat)] {
        var unused = Set<UUID>()
        return brushOff(
            from: previousPoint,
            to: currentPoint,
            brushRadius: brushRadius,
            verticalTolerance: verticalTolerance,
            affectedIDs: &unused
        )
    }

    mutating func brushOff(
        near point: CGPoint,
        brushRadius: CGFloat = 34,
        verticalTolerance: CGFloat = 28
    ) -> [(point: CGPoint, amount: CGFloat)] {
        brushOff(from: point, to: point, brushRadius: brushRadius, verticalTolerance: verticalTolerance)
    }

    mutating func applyMelt(dt: TimeInterval, linearRate: CGFloat = 0.035, decayRate: CGFloat = 0.010) {
        for idx in drifts.indices {
            drifts[idx].applyMelt(dt: dt, linearRate: linearRate, decayRate: decayRate)
        }
    }

    mutating func smoothNeighbors(strength: CGFloat = 0.14) {
        for idx in drifts.indices where drifts[idx].totalSnow > 0.1 {
            drifts[idx].smoothNeighbors(strength: strength)
        }
    }
}

// MARK: - Weak DisplayLink Proxy

/// Breaks `CADisplayLink`'s strong reference to its target so the controller can deallocate
/// cleanly even if a caller forgets to invoke `teardown()`.
private final class DisplayLinkProxy: NSObject {
    weak var owner: DesktopDecorationsController?

    init(owner: DesktopDecorationsController) {
        self.owner = owner
    }

    @objc func handleTick(_ link: CADisplayLink) {
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                owner?.handleDisplayLinkTick(link)
            }
        } else {
            Task { @MainActor [weak self] in
                self?.owner?.handleDisplayLinkTick(link)
            }
        }
    }
}

// MARK: - Desktop Decorations Controller

/// Coordinates borderless, click-through GPU Core Animation seasonal overlay panels across
/// connected displays.
/// - Zero panels, zero display links, and zero pointer taps remain active when Off, non-Pro, or hidden.
/// - `.stringLights`, `.diwaliDiyas`, `.holiColourDust`, `.halloweenCobwebs`, and `.monsoonRain`
///   rain streaks animate 100% on the macOS Core Animation render server (0% app CPU, 60–120 FPS).
/// - `.snow`, `.springPetals`, `.autumnLeaves`, and `.monsoonRain` glass droplets drive pooled
///   `CALayer` sprites from a native VSync `NSView.displayLink(target:selector:)` (<0.2 ms/frame).
/// - Under Low Power Mode, <=20% unplugged battery, or `.serious` thermal state, the display link
///   steps smoothly down to 20–30 FPS instead of freezing snow mid-air. True full-display occlusion,
///   sleep/lock, `.critical` thermal state, presence suppression, or Reduce Motion pause motion.
@MainActor
final class DesktopDecorationsController: ObservableObject {
    static let shared = DesktopDecorationsController()
    static let activeDecorationKey = "desktopDecorations.activeKind"
    static let stringLightsModeKey = "desktopDecorations.stringLightsMode"
    static let intensityKey = "desktopDecorations.intensity"
    static let defaultIntensity: Double = 0.7

    static let standardFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
    static let lowPowerFrameRateRange = CAFrameRateRange(minimum: 20, maximum: 30, preferred: 30)

    private struct AppliedConfiguration: Equatable {
        let kind: DesktopDecorationKind
        let stringLightsMode: StringLightsMode
        let intensity: Double
        let calmStatic: Bool
        let globalTargets: [DecorationTarget]
    }

    @Published var activeDecoration: DesktopDecorationKind {
        didSet {
            guard activeDecoration != oldValue else { return }
            defaults.set(activeDecoration.rawValue, forKey: Self.activeDecorationKey)
            reconcileRuntime()
        }
    }

    @Published var stringLightsMode: StringLightsMode {
        didSet {
            guard stringLightsMode != oldValue else { return }
            defaults.set(stringLightsMode.rawValue, forKey: Self.stringLightsModeKey)
            reconcileRuntime()
        }
    }

    @Published var intensity: Double {
        didSet {
            let clamped = Self.clampIntensity(intensity)
            if clamped != intensity { intensity = clamped; return }
            defaults.set(clamped, forKey: Self.intensityKey)
            reconcileRuntime()
        }
    }

    @Published private(set) var isPresenceHidden = false
    private var lastNotifiedLowPowerMotion = false
    private var lastNotifiedReduceMotion = false

    /// True under Low Power Mode, <=20% unplugged battery, or `.serious` thermal pressure,
    /// where the display link steps smoothly down to 20–30 FPS instead of freezing snow mid-air.
    var prefersLowPowerMotion: Bool { computedPrefersLowPowerMotion }
    var isReduceMotionEnabled: Bool { effectiveRuntimeEnvironment.shouldReduceMotion }

    private(set) var isExcludedFromScreenCapture = false
    private(set) var visibleDecorationTargets: [DecorationTarget] = []

    var hasActiveOverlays: Bool { !overlayPanels.isEmpty }
    var isDisplayLinkRunning: Bool { displayLink != nil }
    var hasMouseMonitor: Bool { pointerObserverID != nil }
    var activePreferredFrameRateRange: CAFrameRateRange? { displayLink?.preferredFrameRateRange }

    /// Only interactive / colliding particle physics decorations need an app-side `CADisplayLink`.
    /// Anchored and ambient GPU animations (String Lights, Diwali Diyas, Holi Dust, Cobwebs) run
    /// completely on the Core Animation render server with zero displayLink overhead.
    var requiresDisplayLink: Bool {
        switch activeDecoration {
        case .none, .stringLights, .diwaliDiyas, .holiColourDust, .halloweenCobwebs:
            return false
        case .snow, .springPetals, .autumnLeaves, .monsoonRain:
            return true
        }
    }

    /// Whether the active decoration drives continuous animations directly on the CA render server.
    var usesRenderServerAnimation: Bool {
        switch activeDecoration {
        case .none, .snow, .springPetals, .autumnLeaves:
            return false
        case .stringLights:
            return stringLightsMode == .twinkle || stringLightsMode == .chase
        case .diwaliDiyas, .holiColourDust, .halloweenCobwebs, .monsoonRain:
            return true
        }
    }

    var targetPreferredFrameRateRange: CAFrameRateRange? {
        guard requiresDisplayLink, !shouldPauseMotion else { return nil }
        return computedPrefersLowPowerMotion ? Self.lowPowerFrameRateRange : Self.standardFrameRateRange
    }

    var isAnimating: Bool {
        guard hasActiveOverlays, !shouldPauseMotion else { return false }
        return isDisplayLinkRunning || usesRenderServerAnimation
    }

    /// True ONLY when every active overlay panel is genuinely fully occluded on its display.
    var isOverlayOccluded: Bool {
        !overlayPanels.isEmpty && overlayPanels.allSatisfy { isPanelOccluded($0) }
    }

    var activityDecision: RuntimeActivityDecision {
        RuntimeActivityPolicy.decision(for: RuntimeActivityInput(
            isOccluded: isOverlayOccluded,
            environment: effectiveRuntimeEnvironment
        ))
    }

    var shouldHideOverlays: Bool {
        activeDecoration == .none
            || !hasAccessToActiveDecoration
            || isPresenceHidden
            || effectiveRuntimeEnvironment.isPresenceSuppressed
    }

    /// Pauses completely on hide/presence suppression, true full-display occlusion, sleep/lock,
    /// `.critical` thermal state, or Reduce Motion. Low Power Mode, <=20% battery, and `.serious`
    /// thermal pressure step frame rate down to 20–30 FPS instead of freezing snow mid-air.
    var shouldPauseMotion: Bool {
        shouldHideOverlays
            || isOverlayOccluded
            || isSleepingOrLocked
            || effectiveRuntimeEnvironment.shouldReduceMotion
            || effectiveRuntimeEnvironment.thermalState == .critical
    }

    private var effectiveRuntimeEnvironment: RuntimeActivityEnvironment {
        var env = runtimeEnvironmentProvider?() ?? RuntimeActivityCenter.shared.environment
        if let reduceMotionProvider, reduceMotionProvider() {
            env.shouldReduceMotion = true
        }
        if isPresenceHidden {
            env.isPresenceSuppressed = true
        }
        if isScreenLocked {
            env.isSleeping = true
        }
        return env
    }

    private var computedPrefersLowPowerMotion: Bool {
        let env = effectiveRuntimeEnvironment
        return env.isLowPowerModeEnabled
            || env.isRunningOnLowBattery
            || env.thermalState == .serious
    }

    private var isSleepingOrLocked: Bool {
        isScreenLocked || effectiveRuntimeEnvironment.isSleeping
    }

    private var usesCalmStaticPresentation: Bool {
        let env = effectiveRuntimeEnvironment
        return env.shouldReduceMotion || env.thermalState == .critical
    }

    private let defaults: UserDefaults
    private let managesWindows: Bool
    /// Test override for Pro access; production asks the store about the active decoration,
    /// so a free-listed decoration (Snow this season) runs without Pro.
    private let hasProAccessProvider: (@MainActor () -> Bool)?

    private var hasAccessToActiveDecoration: Bool {
        hasProAccessProvider?() ?? ArrasProStore.shared.hasAccess(to: .decoration(activeDecoration))
    }
    private let reduceMotionProvider: (@MainActor () -> Bool)?
    private let runtimeEnvironmentProvider: (@MainActor () -> RuntimeActivityEnvironment)?
    private let panelOcclusionProvider: (@MainActor (DesktopDecorationsPanel) -> Bool)?
    private var overlayPanels: [DesktopDecorationsPanel] = []
    private var pendingInitialVisibilityPanels: Set<ObjectIdentifier> = []
    private var lastAppliedConfiguration: AppliedConfiguration?
    private var lastTickTime: CFTimeInterval = 0
    private var lastPointerLocation: CGPoint?
    private var lastPointerEventTime: TimeInterval = 0
    private var isScreenLocked = false
    nonisolated(unsafe) private var displayLink: CADisplayLink?
    private var displayLinkProxy: DisplayLinkProxy?
    nonisolated(unsafe) private var pointerObserverID: UUID?
    nonisolated(unsafe) private var activityListenerID: UUID?
    nonisolated(unsafe) private var panelOcclusionTokens: [NSObjectProtocol] = []
    nonisolated(unsafe) private var notificationTokens: [NSObjectProtocol] = []
    nonisolated(unsafe) private var workspaceTokens: [NSObjectProtocol] = []
    nonisolated(unsafe) private var distributedTokens: [NSObjectProtocol] = []

    /// Exposed internally for unit tests inspecting overlay panel state and GPU layers.
    var activeOverlayPanels: [DesktopDecorationsPanel] { overlayPanels }

    init(
        defaults: UserDefaults = .standard,
        managesWindows: Bool? = nil,
        hasProAccessProvider: (@MainActor () -> Bool)? = nil,
        reduceMotionProvider: (@MainActor () -> Bool)? = nil,
        runtimeEnvironmentProvider: (@MainActor () -> RuntimeActivityEnvironment)? = nil,
        panelOcclusionProvider: (@MainActor (DesktopDecorationsPanel) -> Bool)? = nil
    ) {
        self.defaults = defaults
        let resolvedManagesWindows = managesWindows ?? !PhotoManager.isUnitTestHost
        self.managesWindows = resolvedManagesWindows
        self.hasProAccessProvider = hasProAccessProvider
        self.reduceMotionProvider = reduceMotionProvider
        self.runtimeEnvironmentProvider = runtimeEnvironmentProvider
        self.panelOcclusionProvider = panelOcclusionProvider
        self.activeDecoration = defaults.string(forKey: Self.activeDecorationKey).flatMap(DesktopDecorationKind.init(rawValue:)) ?? .none
        self.stringLightsMode = defaults.string(forKey: Self.stringLightsModeKey).flatMap(StringLightsMode.init(rawValue:)) ?? .warm
        self.intensity = defaults.object(forKey: Self.intensityKey) != nil
            ? Self.clampIntensity(defaults.double(forKey: Self.intensityKey))
            : Self.defaultIntensity
        self.lastNotifiedLowPowerMotion = computedPrefersLowPowerMotion
        self.lastNotifiedReduceMotion = effectiveRuntimeEnvironment.shouldReduceMotion
        if resolvedManagesWindows {
            installSystemObservers()
            reconcileRuntime()
        }
    }

    deinit {
        if Thread.isMainThread { displayLink?.invalidate() }
        displayLink = nil
        if let id = pointerObserverID { Task { @MainActor in DesktopPointerMonitor.shared.removeObserver(id) } }
        if let id = activityListenerID { Task { @MainActor in RuntimeActivityCenter.shared.removeListener(id) } }
        panelOcclusionTokens.forEach { NotificationCenter.default.removeObserver($0) }
        notificationTokens.forEach { NotificationCenter.default.removeObserver($0) }
        workspaceTokens.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        distributedTokens.forEach { DistributedNotificationCenter.default().removeObserver($0) }
    }

    // MARK: - Public Coordination API

    /// Updates UUID-keyed decoration targets deterministically across all active overlay panels.
    /// NEVER dropped while occluded or sleeping so moved, resized, hidden, removed, or cutout
    /// sticker targets never leave ghost snowdrifts, leaves, or droplets behind.
    func updateDecorationTargets(_ targets: [DecorationTarget]) {
        let sorted = targets.sorted { $0.id.uuidString < $1.id.uuidString }
        guard sorted != visibleDecorationTargets else { return }
        visibleDecorationTargets = sorted
        guard managesWindows, !shouldHideOverlays, !overlayPanels.isEmpty else { return }
        for panel in overlayPanels {
            panel.decorationView.updateGlobalTargets(sorted)
        }
        lastAppliedConfiguration = AppliedConfiguration(
            kind: activeDecoration,
            stringLightsMode: stringLightsMode,
            intensity: intensity,
            calmStatic: usesCalmStaticPresentation,
            globalTargets: sorted
        )
    }

    /// Applies macOS screen-capture exclusion (`NSWindow.SharingType`) to all current and future
    /// decoration overlay panels. If WindowServer refuses to relax `.none` back to `.readOnly`
    /// in place on an existing panel, rebuilds the overlay panels cleanly with the requested state.
    func applyScreenCaptureExclusion(_ excluded: Bool) {
        isExcludedFromScreenCapture = excluded
        let sharingType: NSWindow.SharingType = excluded ? .none : .readOnly
        var needsPanelRebuild = false
        for panel in overlayPanels {
            panel.sharingType = sharingType
            if panel.sharingType != sharingType {
                needsPanelRebuild = true
            }
        }
        if needsPanelRebuild && managesWindows && !shouldHideOverlays {
            closePanels()
            lastAppliedConfiguration = nil
            reconcileRuntime()
        }
    }

    func setPresenceHidden(_ hidden: Bool) {
        guard hidden != isPresenceHidden else { return }
        isPresenceHidden = hidden
        reconcileRuntime()
    }

    func setActiveDecoration(_ kind: DesktopDecorationKind) { activeDecoration = kind }
    func reconcileProAccess() { reconcileRuntime() }
    func reconcileRuntimeActivity() { reconcileRuntime() }

    func teardown() {
        stopDisplayLink()
        removeMouseMonitor()
        closePanels()
        lastAppliedConfiguration = nil
        lastPointerLocation = nil
        pendingInitialVisibilityPanels.removeAll()
    }

    // MARK: - Runtime Lifecycle

    private func syncPublishedRuntimeFlags() {
        let nextLowPower = computedPrefersLowPowerMotion
        let nextReduceMotion = effectiveRuntimeEnvironment.shouldReduceMotion
        if nextLowPower != lastNotifiedLowPowerMotion || nextReduceMotion != lastNotifiedReduceMotion {
            lastNotifiedLowPowerMotion = nextLowPower
            lastNotifiedReduceMotion = nextReduceMotion
            objectWillChange.send()
        }
    }

    private func reconcileRuntime() {
        syncPublishedRuntimeFlags()
        guard managesWindows, !shouldHideOverlays else { teardown(); return }
        if reconcilePanels() {
            lastAppliedConfiguration = nil
        }
        reconcileMotionAndMonitors()
    }

    private func reconcileMotionAndMonitors() {
        syncPublishedRuntimeFlags()
        guard managesWindows, !shouldHideOverlays, !overlayPanels.isEmpty else {
            stopDisplayLink()
            removeMouseMonitor()
            return
        }

        // Always apply configuration before occlusion checks so freshly ordered panels never
        // stay blank if WindowServer hasn't flipped `occlusionState` to `.visible` yet.
        let calmStatic = usesCalmStaticPresentation
        let targetConfig = AppliedConfiguration(
            kind: activeDecoration,
            stringLightsMode: stringLightsMode,
            intensity: intensity,
            calmStatic: calmStatic,
            globalTargets: visibleDecorationTargets
        )
        if lastAppliedConfiguration != targetConfig {
            updateOverlayConfiguration(calmStatic: calmStatic)
            lastAppliedConfiguration = targetConfig
        }

        let globallyPaused = shouldPauseMotion
        for panel in overlayPanels {
            let panelPaused = globallyPaused || isPanelOccluded(panel)
            panel.decorationView.setRenderServerAnimationsPaused(panelPaused)
        }

        if globallyPaused {
            stopDisplayLink()
            removeMouseMonitor()
            return
        }

        reconcileMouseMonitor()
        reconcileDisplayLink()
    }

    /// Returns `true` if overlay panels were rebuilt.
    @discardableResult
    private func reconcilePanels() -> Bool {
        let screens = NSScreen.screens
        guard !screens.isEmpty else { teardown(); return false }
        let sharingType: NSWindow.SharingType = isExcludedFromScreenCapture ? .none : .readOnly

        if overlayPanels.count == screens.count && zip(overlayPanels, screens).allSatisfy({ $0.0.frame == $0.1.frame }) {
            for (panel, screen) in zip(overlayPanels, screens) {
                panel.sharingType = sharingType
                let localVisible = screen.visibleFrame.offsetBy(dx: -screen.frame.origin.x, dy: -screen.frame.origin.y)
                panel.decorationView.updateLocalVisibleFrame(localVisible)
                if !panel.isVisible { panel.orderFrontRegardless() }
            }
            return false
        }

        closePanels()
        var needsDeferredVisibilityCheck = false
        overlayPanels = screens.map { screen in
            let panel = DesktopDecorationsPanel(screen: screen)
            panel.sharingType = sharingType
            let panelID = ObjectIdentifier(panel)
            let token = NotificationCenter.default.addObserver(
                forName: NSWindow.didChangeOcclusionStateNotification,
                object: panel,
                queue: .main
            ) { [weak self] _ in
                if Thread.isMainThread {
                    MainActor.assumeIsolated { self?.handlePanelOcclusionDidChange(panelID: panelID) }
                } else {
                    Task { @MainActor [weak self] in self?.handlePanelOcclusionDidChange(panelID: panelID) }
                }
            }
            panelOcclusionTokens.append(token)
            panel.orderFrontRegardless()
            if panelOcclusionProvider == nil && RuntimeActivityPolicy.isFullyOccluded(panel.occlusionState) {
                pendingInitialVisibilityPanels.insert(panelID)
                needsDeferredVisibilityCheck = true
            }
            return panel
        }

        if needsDeferredVisibilityCheck {
            // Re-evaluate once WindowServer has committed the newly ordered panel's occlusion bit.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, !self.pendingInitialVisibilityPanels.isEmpty else { return }
                    self.pendingInitialVisibilityPanels.removeAll()
                    self.reconcileMotionAndMonitors()
                }
            }
        }
        return true
    }

    private func closePanels() {
        stopDisplayLink()
        panelOcclusionTokens.forEach { NotificationCenter.default.removeObserver($0) }
        panelOcclusionTokens.removeAll()
        pendingInitialVisibilityPanels.removeAll()
        for panel in overlayPanels {
            panel.orderOut(nil)
            panel.contentView = nil
            panel.close()
        }
        overlayPanels.removeAll()
    }

    private func isPanelOccluded(_ panel: DesktopDecorationsPanel) -> Bool {
        if let panelOcclusionProvider {
            return panelOcclusionProvider(panel)
        }
        if pendingInitialVisibilityPanels.contains(ObjectIdentifier(panel)) {
            return false
        }
        return RuntimeActivityPolicy.isFullyOccluded(panel.occlusionState)
    }

    private func handlePanelOcclusionDidChange(panelID: ObjectIdentifier) {
        pendingInitialVisibilityPanels.remove(panelID)
        reconcileMotionAndMonitors()
    }

    private func updateOverlayConfiguration(calmStatic: Bool) {
        guard !overlayPanels.isEmpty else { return }
        for panel in overlayPanels {
            panel.decorationView.configure(
                kind: activeDecoration,
                stringLightsMode: stringLightsMode,
                intensity: intensity,
                reduceMotion: calmStatic,
                globalTargets: visibleDecorationTargets
            )
        }
    }

    // MARK: - VSync DisplayLink Loop

    private func stopDisplayLink() {
        displayLink?.invalidate()
        displayLink = nil
        displayLinkProxy = nil
        lastTickTime = 0
    }

    private func reconcileDisplayLink() {
        guard managesWindows, !shouldPauseMotion, !overlayPanels.isEmpty,
              let range = targetPreferredFrameRateRange else {
            stopDisplayLink()
            return
        }

        if let existing = displayLink {
            if existing.preferredFrameRateRange != range {
                existing.preferredFrameRateRange = range
            }
            return
        }

        guard let hostPanel = overlayPanels.first(where: { !isPanelOccluded($0) }) ?? overlayPanels.first else {
            stopDisplayLink()
            return
        }
        let proxy = DisplayLinkProxy(owner: self)
        let link = hostPanel.decorationView.displayLink(target: proxy, selector: #selector(DisplayLinkProxy.handleTick(_:)))
        link.preferredFrameRateRange = range
        link.add(to: .main, forMode: .common)
        displayLinkProxy = proxy
        displayLink = link
        lastTickTime = 0
    }

    fileprivate func handleDisplayLinkTick(_ link: CADisplayLink) {
        guard !shouldPauseMotion, requiresDisplayLink, !overlayPanels.isEmpty else {
            stopDisplayLink()
            return
        }
        let now = link.timestamp > 0 ? link.timestamp : CACurrentMediaTime()
        let rawDT: CFTimeInterval
        if lastTickTime > 0 && now > lastTickTime {
            rawDT = now - lastTickTime
        } else {
            let nominal = link.targetTimestamp - link.timestamp
            rawDT = nominal > 0.001 ? nominal : (1.0 / 60.0)
        }
        lastTickTime = now
        let dt = AppStoreGraphics.clamp(rawDT, min: 1.0 / 240.0, max: 0.05)
        for panel in overlayPanels where !isPanelOccluded(panel) {
            panel.decorationView.step(dt: dt, elapsed: now)
        }
    }

    // MARK: - Shared Pointer Monitor & System Observers

    private func reconcileMouseMonitor() {
        guard activeDecoration == .snow, !shouldPauseMotion, !overlayPanels.isEmpty else {
            removeMouseMonitor()
            return
        }
        guard pointerObserverID == nil else { return }
        // Disable drag events so dragging a snowy window sheds snow organically via target motion
        // rather than double-brushing at the dragged cursor point.
        pointerObserverID = DesktopPointerMonitor.shared.addObserver(includeDragEvents: false) { [weak self] location in
            self?.handlePointerMove(globalLocation: location)
        }
    }

    private func removeMouseMonitor() {
        if let id = pointerObserverID {
            pointerObserverID = nil
            DesktopPointerMonitor.shared.removeObserver(id)
        }
        lastPointerLocation = nil
        lastPointerEventTime = 0
    }

    func handlePointerMove(globalLocation: CGPoint) {
        guard activeDecoration == .snow, !shouldPauseMotion, !overlayPanels.isEmpty else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let elapsedSinceLast = now - lastPointerEventTime
        let previousPoint: CGPoint
        let velocity: CGVector
        if let last = lastPointerLocation, elapsedSinceLast > 0 && elapsedSinceLast < 0.25 {
            let dt = max(0.008, elapsedSinceLast)
            previousPoint = last
            velocity = CGVector(
                dx: (globalLocation.x - last.x) / CGFloat(dt),
                dy: (globalLocation.y - last.y) / CGFloat(dt)
            )
        } else {
            previousPoint = globalLocation
            velocity = .zero
        }
        lastPointerEventTime = now
        lastPointerLocation = globalLocation

        let segRect = CGRect(
            x: min(previousPoint.x, globalLocation.x),
            y: min(previousPoint.y, globalLocation.y),
            width: abs(globalLocation.x - previousPoint.x),
            height: abs(globalLocation.y - previousPoint.y)
        ).insetBy(dx: -48, dy: -48)

        for panel in overlayPanels where !isPanelOccluded(panel) && panel.frame.intersects(segRect) {
            panel.decorationView.brushOff(from: previousPoint, to: globalLocation, velocity: velocity)
        }
    }

    private func installSystemObservers() {
        if runtimeEnvironmentProvider == nil {
            activityListenerID = RuntimeActivityCenter.shared.addListener { [weak self] _ in
                self?.reconcileRuntime()
            }
        }
        notificationTokens.append(NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            if Thread.isMainThread {
                MainActor.assumeIsolated { self?.reconcileRuntime() }
            } else {
                Task { @MainActor [weak self] in self?.reconcileRuntime() }
            }
        })

        // Clear `isScreenLocked` on wake notifications too so clamshell/fast-user-switch transitions
        // can never leave decorations stuck paused if `screenIsUnlocked` was missed.
        let workspaceCenter = NSWorkspace.shared.notificationCenter
        let wakeNotifications: [Notification.Name] = [
            NSWorkspace.didWakeNotification,
            NSWorkspace.screensDidWakeNotification,
            NSWorkspace.sessionDidBecomeActiveNotification,
        ]
        for name in wakeNotifications {
            workspaceTokens.append(workspaceCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                if Thread.isMainThread {
                    MainActor.assumeIsolated {
                        self?.isScreenLocked = false
                        self?.reconcileMotionAndMonitors()
                    }
                } else {
                    Task { @MainActor [weak self] in
                        self?.isScreenLocked = false
                        self?.reconcileMotionAndMonitors()
                    }
                }
            })
        }

        let distributed = DistributedNotificationCenter.default()
        for (name, locked) in [("com.apple.screenIsLocked", true), ("com.apple.screenIsUnlocked", false)] {
            distributedTokens.append(distributed.addObserver(forName: Notification.Name(name), object: nil, queue: .main) { [weak self] _ in
                if Thread.isMainThread {
                    MainActor.assumeIsolated {
                        self?.isScreenLocked = locked
                        self?.reconcileMotionAndMonitors()
                    }
                } else {
                    Task { @MainActor [weak self] in
                        self?.isScreenLocked = locked
                        self?.reconcileMotionAndMonitors()
                    }
                }
            })
        }
    }

    private static func clampIntensity(_ value: Double) -> Double {
        value.isFinite ? AppStoreGraphics.clamp(value, min: 0.2, max: 1.0) : defaultIntensity
    }
}

// MARK: - Borderless Click-Through Overlay Panel

/// Internal overlay panel type so `WindowCoverageMonitor` can identify and exclude decoration
/// canvases from covering-window `chromeIDs`.
final class DesktopDecorationsPanel: NSPanel {
    let decorationView: DesktopDecorationView

    init(screen: NSScreen) {
        let frame = screen.frame
        let localVisible = screen.visibleFrame.offsetBy(dx: -frame.origin.x, dy: -frame.origin.y)
        let view = DesktopDecorationView(
            frame: NSRect(origin: .zero, size: frame.size),
            screenOrigin: frame.origin,
            visibleFrame: localVisible
        )
        self.decorationView = view
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        isExcludedFromWindowsMenu = true
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .transient]
        level = NSWindow.Level(rawValue: WidgetDepth.aboveWidgets.windowLevel.rawValue + 1)
        contentView = view
        setFrame(frame, display: false)
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

typealias DesktopDecorationsOverlayWindow = DesktopDecorationsPanel

// MARK: - Pre-Baked GPU Sprite Texture Atlas

/// Pre-bakes tiny, crisp Retina `CGImage` textures once on first access so every decoration
/// composites directly on the GPU with zero per-frame Core Graphics rasterization.
@MainActor
private enum DecorationSpriteAtlas {
    private static func c(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
        AppStoreGraphics.sRGBColor(r, g, b, a)
    }

    private static func bake(size: CGSize, scale: CGFloat = 2.0, draw: (CGContext) -> Void) -> CGImage? {
        guard let ctx = AppStoreGraphics.makeBitmapContext(size: size, scale: scale) else { return nil }
        draw(ctx)
        return ctx.makeImage()
    }

    private static func radialGradient(_ colors: [CGColor], locations: [CGFloat]) -> CGGradient? {
        CGGradient(colorsSpace: AppStoreGraphics.sRGBColorSpace, colors: colors as CFArray, locations: locations)
    }

    private static func linearGradient(_ colors: [CGColor], locations: [CGFloat] = [0, 1]) -> CGGradient? {
        CGGradient(colorsSpace: AppStoreGraphics.sRGBColorSpace, colors: colors as CFArray, locations: locations)
    }

    // MARK: Palette & Shape Paths

    static let snowFill = c(0.955, 0.978, 1.0, 0.96)
    static let snowHighlight = c(1.0, 1.0, 1.0, 0.96)
    static let snowShadow = c(0.08, 0.14, 0.26, 0.30)
    static let cordStroke = c(0.14, 0.14, 0.13, 0.90)
    static let cordShadow = c(0.0, 0.0, 0.0, 0.34)
    static let cobwebSilk = c(0.93, 0.95, 0.98, 1.0)
    static let spiderThread = c(0.92, 0.94, 0.97, 0.62)

    struct LightPalette {
        let glow: CGImage?
        let litBulb: CGImage?
    }

    // MARK: Snow Sprites (3 Soft Bokeh Sizes + Airy Puff)

    static let snowflakeSprites: [CGImage?] = [
        bakeSnowflake(diameter: 12, coreStop: 0.42, haloAlpha: 0.35),
        bakeSnowflake(diameter: 18, coreStop: 0.34, haloAlpha: 0.48),
        bakeSnowflake(diameter: 26, coreStop: 0.28, haloAlpha: 0.52),
    ]

    static let snowPuffSprite: CGImage? = bake(size: CGSize(width: 16, height: 16), scale: 2.0) { ctx in
        let center = CGPoint(x: 8, y: 8)
        if let g = radialGradient([c(1, 1, 1, 0.95), c(0.93, 0.97, 1.0, 0.55), c(0.90, 0.95, 1.0, 0.0)], locations: [0, 0.50, 1.0]) {
            ctx.drawRadialGradient(g, startCenter: center, startRadius: 0, endCenter: center, endRadius: 7.5, options: [])
        }
    }

    private static func bakeSnowflake(diameter: CGFloat, coreStop: CGFloat, haloAlpha: CGFloat) -> CGImage? {
        bake(size: CGSize(width: diameter, height: diameter), scale: 2.0) { ctx in
            let r = diameter * 0.5
            let center = CGPoint(x: r, y: r)
            if let g = radialGradient(
                [c(1.0, 1.0, 1.0, 0.98), c(0.95, 0.98, 1.0, haloAlpha), c(0.90, 0.95, 1.0, 0.0)],
                locations: [0.0, coreStop, 1.0]
            ) {
                ctx.drawRadialGradient(g, startCenter: center, startRadius: 0, endCenter: center, endRadius: r - 0.5, options: [])
            }
            ctx.setFillColor(c(1, 1, 1, 0.96))
            let coreR = r * coreStop * 0.72
            ctx.fillEllipse(in: CGRect(x: r - coreR, y: r - coreR, width: coreR * 2, height: coreR * 2))
        }
    }

    // MARK: String Light Sprites

    static let bulbSocketAndBaseSprite: CGImage? = bake(size: CGSize(width: 14, height: 18), scale: 3.0) { ctx in
        ctx.setFillColor(c(0.15, 0.15, 0.14, 0.96))
        ctx.fill(CGRect(x: 4.8, y: 12.6, width: 4.4, height: 3.6))
        ctx.setFillColor(c(0.08, 0.08, 0.10, 0.92))
        ctx.fillEllipse(in: CGRect(x: 3.4, y: 4.2, width: 7.2, height: 8.8))
    }

    static let warmLight = bakeLightPalette(r: 1.0, g: 0.80, b: 0.44)
    static let twinkleBrightLight = bakeLightPalette(r: 1.0, g: 0.92, b: 0.70)
    static let twinkleDeepLight = bakeLightPalette(r: 1.0, g: 0.77, b: 0.36)
    static let multiLights: [LightPalette] = [
        bakeLightPalette(r: 1.00, g: 0.36, b: 0.34),
        bakeLightPalette(r: 1.00, g: 0.78, b: 0.24),
        bakeLightPalette(r: 0.28, g: 0.82, b: 0.48),
        bakeLightPalette(r: 0.32, g: 0.66, b: 1.00),
        bakeLightPalette(r: 1.00, g: 0.52, b: 0.32),
    ]

    private static func bakeLightPalette(r: CGFloat, g: CGFloat, b: CGFloat) -> LightPalette {
        let glow = bake(size: CGSize(width: 56, height: 56), scale: 2.0) { ctx in
            let center = CGPoint(x: 28, y: 28)
            if let grad = radialGradient(
                [c(r, g, b, 0.60), c(r, g, b, 0.20), c(r, g, b, 0.0)],
                locations: [0.0, 0.44, 1.0]
            ) {
                ctx.drawRadialGradient(grad, startCenter: center, startRadius: 0.5, endCenter: center, endRadius: 27, options: [])
            }
        }
        let litBulb = bake(size: CGSize(width: 14, height: 18), scale: 3.0) { ctx in
            let glass = CGRect(x: 3.4, y: 4.2, width: 7.2, height: 8.8)
            ctx.setFillColor(c(r, g, b, 0.96))
            ctx.fillEllipse(in: glass)
            ctx.setFillColor(c(1.0, 0.99, 0.94, 0.94))
            ctx.fillEllipse(in: CGRect(x: 5.5, y: 7.2, width: 3.0, height: 3.4))
            ctx.setFillColor(c(1.0, 1.0, 1.0, 0.72))
            ctx.fillEllipse(in: CGRect(x: 4.6, y: 9.8, width: 1.5, height: 2.0))
        }
        return LightPalette(glow: glow, litBulb: litBulb)
    }

    // MARK: Diwali Diya Sprites

    static let diyaBowlSprite: CGImage? = bake(size: CGSize(width: 32, height: 18), scale: 3.0) { ctx in
        let cx: CGFloat = 16
        let by: CGFloat = 3.0
        ctx.setFillColor(c(0, 0, 0, 0.34))
        ctx.fillEllipse(in: CGRect(x: cx - 10.5, y: by - 1.2, width: 21.0, height: 4.0))

        let bowl = CGMutablePath()
        bowl.move(to: CGPoint(x: cx - 11.5, y: by + 7.5))
        bowl.addQuadCurve(to: CGPoint(x: cx, y: by + 1.0), control: CGPoint(x: cx - 9.0, y: by + 1.2))
        bowl.addQuadCurve(to: CGPoint(x: cx + 11.5, y: by + 7.5), control: CGPoint(x: cx + 9.0, y: by + 1.2))
        bowl.addQuadCurve(to: CGPoint(x: cx - 11.5, y: by + 7.5), control: CGPoint(x: cx, y: by + 10.2))
        bowl.closeSubpath()

        if let clay = linearGradient([c(0.81, 0.41, 0.21, 0.98), c(0.54, 0.22, 0.11, 0.98)]) {
            ctx.saveGState()
            ctx.addPath(bowl)
            ctx.clip()
            ctx.drawLinearGradient(clay, start: CGPoint(x: cx, y: by + 10.5), end: CGPoint(x: cx, y: by), options: [])
            ctx.restoreGState()
        }
        ctx.setStrokeColor(c(0.93, 0.74, 0.36, 0.88))
        ctx.setLineWidth(1.1)
        ctx.strokeEllipse(in: CGRect(x: cx - 9.2, y: by + 5.6, width: 18.4, height: 3.4))
        ctx.setFillColor(c(0.28, 0.14, 0.08, 0.90))
        ctx.fillEllipse(in: CGRect(x: cx - 7.4, y: by + 6.0, width: 14.8, height: 2.5))
    }

    static let diyaFlameSprite: CGImage? = bake(size: CGSize(width: 16, height: 24), scale: 3.0) { ctx in
        let base = CGPoint(x: 8, y: 2.5)
        func drawTeardrop(baseY: CGFloat, halfW: CGFloat, height: CGFloat, midRatio: CGFloat, color: CGColor) {
            let b = CGPoint(x: 8, y: baseY)
            let tip = CGPoint(x: 8, y: baseY + height)
            let midY = baseY + height * midRatio
            ctx.beginPath()
            ctx.move(to: b)
            ctx.addQuadCurve(to: tip, control: CGPoint(x: 8 - halfW, y: midY))
            ctx.addQuadCurve(to: b, control: CGPoint(x: 8 + halfW, y: midY))
            ctx.closePath()
            ctx.setFillColor(color)
            ctx.fillPath()
        }
        drawTeardrop(baseY: base.y, halfW: 5.2, height: 16.5, midRatio: 0.44, color: c(1.0, 0.48, 0.10, 0.94))
        drawTeardrop(baseY: base.y + 1.0, halfW: 3.0, height: 11.0, midRatio: 0.48, color: c(1.0, 0.88, 0.34, 0.96))
        ctx.setFillColor(c(1.0, 0.98, 0.90, 0.98))
        ctx.fillEllipse(in: CGRect(x: 6.6, y: base.y + 1.8, width: 2.8, height: 4.5))
    }

    static let diyaAuraSprite: CGImage? = bake(size: CGSize(width: 88, height: 88), scale: 2.0) { ctx in
        let center = CGPoint(x: 44, y: 44)
        if let g = radialGradient(
            [c(1.0, 0.80, 0.28, 0.48), c(0.98, 0.52, 0.12, 0.18), c(0.96, 0.40, 0.08, 0.0)],
            locations: [0.0, 0.45, 1.0]
        ) {
            ctx.drawRadialGradient(g, startCenter: center, startRadius: 1, endCenter: center, endRadius: 43, options: [])
        }
    }

    // MARK: Holi Pigment Sprites (128x128 Soft Radial Blooms + Tiny Motes)

    private static let holiRGB: [(CGFloat, CGFloat, CGFloat)] = [
        (1.00, 0.48, 0.05),
        (0.91, 0.12, 0.46),
        (0.02, 0.72, 0.78),
        (1.00, 0.74, 0.04),
        (0.72, 0.22, 0.84),
    ]

    static let holiCloudSprites: [CGImage?] = holiRGB.map { rgb in
        bake(size: CGSize(width: 128, height: 128), scale: 1.0) { ctx in
            let center = CGPoint(x: 64, y: 64)
            if let primary = radialGradient(
                [c(rgb.0, rgb.1, rgb.2, 0.42), c(rgb.0, rgb.1, rgb.2, 0.18), c(rgb.0, rgb.1, rgb.2, 0.0)],
                locations: [0.0, 0.50, 1.0]
            ) {
                ctx.drawRadialGradient(primary, startCenter: center, startRadius: 0, endCenter: center, endRadius: 60, options: [])
            }
            if let secondary = radialGradient(
                [c(rgb.0, rgb.1, rgb.2, 0.20), c(rgb.0, rgb.1, rgb.2, 0.0)],
                locations: [0.0, 1.0]
            ) {
                let off1 = CGPoint(x: 52, y: 74)
                let off2 = CGPoint(x: 78, y: 56)
                ctx.drawRadialGradient(secondary, startCenter: off1, startRadius: 0, endCenter: off1, endRadius: 38, options: [])
                ctx.drawRadialGradient(secondary, startCenter: off2, startRadius: 0, endCenter: off2, endRadius: 34, options: [])
            }
        }
    }

    static let holiMoteSprites: [CGImage?] = holiRGB.map { rgb in
        bake(size: CGSize(width: 10, height: 10), scale: 2.0) { ctx in
            let center = CGPoint(x: 5, y: 5)
            if let g = radialGradient(
                [c(rgb.0, rgb.1, rgb.2, 0.92), c(rgb.0, rgb.1, rgb.2, 0.35), c(rgb.0, rgb.1, rgb.2, 0.0)],
                locations: [0.0, 0.55, 1.0]
            ) {
                ctx.drawRadialGradient(g, startCenter: center, startRadius: 0, endCenter: center, endRadius: 4.5, options: [])
            }
        }
    }

    // MARK: Halloween Spider Sprite

    static let spiderSprite: CGImage? = bake(size: CGSize(width: 24, height: 22), scale: 2.0) { ctx in
        let cx: CGFloat = 12
        let cy: CGFloat = 10
        ctx.setStrokeColor(c(0.10, 0.10, 0.12, 0.92))
        ctx.setLineWidth(1.0)
        ctx.setLineCap(.round)
        let legs: [(CGFloat, CGFloat, CGFloat)] = [(2.2, 5.8, 4.2), (0.6, 6.8, 1.4), (-1.2, 6.4, -2.2), (-2.8, 5.2, -5.2)]
        for (sy, ex, ty) in legs {
            for sign: CGFloat in [-1, 1] {
                ctx.move(to: CGPoint(x: cx + sign * 1.7, y: cy + sy))
                ctx.addLine(to: CGPoint(x: cx + sign * ex, y: cy + sy + 1.5))
                ctx.addLine(to: CGPoint(x: cx + sign * (ex + 2.0), y: cy + ty))
            }
        }
        ctx.strokePath()
        ctx.setFillColor(c(0.10, 0.10, 0.12, 0.96))
        ctx.fillEllipse(in: CGRect(x: cx - 3.4, y: cy - 1.6, width: 6.8, height: 6.8))
        ctx.fillEllipse(in: CGRect(x: cx - 2.1, y: cy - 5.0, width: 4.2, height: 4.0))
        ctx.setFillColor(c(1.0, 1.0, 1.0, 0.24))
        ctx.fillEllipse(in: CGRect(x: cx - 1.6, y: cy + 2.0, width: 1.6, height: 1.4))
    }

    // MARK: Spring Blossom Petal Sprites (3 Tints)

    static let petalSprites: [CGImage?] = [
        bakePetal(fill: c(0.99, 0.83, 0.88, 0.92), stroke: c(0.90, 0.58, 0.68, 0.30)),
        bakePetal(fill: c(0.96, 0.72, 0.80, 0.92), stroke: c(0.86, 0.50, 0.62, 0.30)),
        bakePetal(fill: c(1.00, 0.96, 0.95, 0.92), stroke: c(0.92, 0.72, 0.76, 0.28)),
    ]

    private static func bakePetal(fill: CGColor, stroke: CGColor) -> CGImage? {
        bake(size: CGSize(width: 20, height: 20), scale: 3.0) { ctx in
            ctx.translateBy(x: 10, y: 10)
            ctx.scaleBy(x: 12.5, y: 12.5)
            let p = CGMutablePath()
            p.move(to: CGPoint(x: 0, y: -0.55))
            p.addCurve(to: CGPoint(x: -0.18, y: 0.58), control1: CGPoint(x: -0.72, y: -0.20), control2: CGPoint(x: -0.65, y: 0.45))
            p.addLine(to: CGPoint(x: 0, y: 0.36))
            p.addLine(to: CGPoint(x: 0.18, y: 0.58))
            p.addCurve(to: CGPoint(x: 0, y: -0.55), control1: CGPoint(x: 0.65, y: 0.45), control2: CGPoint(x: 0.72, y: -0.20))
            p.closeSubpath()
            ctx.addPath(p)
            ctx.setFillColor(fill)
            ctx.fillPath()
            ctx.addPath(p)
            ctx.setStrokeColor(stroke)
            ctx.setLineWidth(0.06)
            ctx.strokePath()
        }
    }

    // MARK: Autumn Leaf Sprites (4 Warm Tones with Shadow & Vein Baked In)

    static let autumnLeafSprites: [CGImage?] = [
        bakeAutumnLeaf(fill: c(0.86, 0.47, 0.10, 0.96)),
        bakeAutumnLeaf(fill: c(0.73, 0.24, 0.14, 0.96)),
        bakeAutumnLeaf(fill: c(0.90, 0.67, 0.16, 0.96)),
        bakeAutumnLeaf(fill: c(0.78, 0.34, 0.15, 0.96)),
    ]

    private static func bakeAutumnLeaf(fill: CGColor) -> CGImage? {
        bake(size: CGSize(width: 26, height: 26), scale: 3.0) { ctx in
            let leafPath = CGMutablePath()
            leafPath.move(to: CGPoint(x: 0, y: -0.62))
            leafPath.addQuadCurve(to: CGPoint(x: -0.56, y: -0.05), control: CGPoint(x: -0.42, y: -0.42))
            leafPath.addQuadCurve(to: CGPoint(x: -0.34, y: 0.34), control: CGPoint(x: -0.62, y: 0.22))
            leafPath.addQuadCurve(to: CGPoint(x: 0, y: 0.68), control: CGPoint(x: -0.16, y: 0.56))
            leafPath.addQuadCurve(to: CGPoint(x: 0.34, y: 0.34), control: CGPoint(x: 0.16, y: 0.56))
            leafPath.addQuadCurve(to: CGPoint(x: 0.56, y: -0.05), control: CGPoint(x: 0.62, y: 0.22))
            leafPath.addQuadCurve(to: CGPoint(x: 0, y: -0.62), control: CGPoint(x: 0.42, y: -0.42))
            leafPath.closeSubpath()

            ctx.saveGState()
            ctx.translateBy(x: 13.5, y: 12.2)
            ctx.scaleBy(x: 15.0, y: 15.0)
            ctx.addPath(leafPath)
            ctx.setFillColor(c(0, 0, 0, 0.20))
            ctx.fillPath()
            ctx.restoreGState()

            ctx.translateBy(x: 13.0, y: 13.0)
            ctx.scaleBy(x: 15.0, y: 15.0)
            ctx.addPath(leafPath)
            ctx.setFillColor(fill)
            ctx.fillPath()

            ctx.setStrokeColor(c(0.32, 0.14, 0.06, 0.45))
            ctx.setLineWidth(0.055)
            ctx.setLineCap(.round)
            ctx.move(to: CGPoint(x: 0, y: -0.78))
            ctx.addLine(to: CGPoint(x: 0, y: 0.52))
            ctx.move(to: CGPoint(x: 0, y: -0.12))
            ctx.addLine(to: CGPoint(x: -0.32, y: 0.10))
            ctx.move(to: CGPoint(x: 0, y: -0.12))
            ctx.addLine(to: CGPoint(x: 0.32, y: 0.10))
            ctx.strokePath()
        }
    }

    // MARK: Monsoon Rain Sprites (Angled Streak, Glossy Glass Bead & Moisture Trail)

    static let rainStreakSprite: CGImage? = bake(size: CGSize(width: 14, height: 44), scale: 2.0) { ctx in
        let start = CGPoint(x: 11.4, y: 42.0)
        let end = CGPoint(x: 2.6, y: 3.0)
        let strokePath = CGMutablePath()
        strokePath.move(to: start)
        strokePath.addLine(to: end)
        // A faint slate halo keeps streaks readable on light wallpapers, where a pure
        // white-blue streak disappeared and rain looked like it existed only on photos.
        ctx.saveGState()
        ctx.addPath(strokePath.copy(strokingWithWidth: 2.6, lineCap: .round, lineJoin: .round, miterLimit: 2))
        ctx.clip()
        if let halo = linearGradient([c(0.16, 0.24, 0.34, 0.0), c(0.16, 0.24, 0.34, 0.30), c(0.16, 0.24, 0.34, 0.36)], locations: [0, 0.65, 1]) {
            ctx.drawLinearGradient(halo, start: start, end: end, options: [])
        }
        ctx.restoreGState()
        let stroked = strokePath.copy(strokingWithWidth: 1.35, lineCap: .round, lineJoin: .round, miterLimit: 2)
        ctx.addPath(stroked)
        ctx.clip()
        if let grad = linearGradient([c(0.84, 0.92, 1.0, 0.0), c(0.84, 0.92, 1.0, 0.88), c(0.94, 0.98, 1.0, 0.95)], locations: [0, 0.65, 1]) {
            ctx.drawLinearGradient(grad, start: start, end: end, options: [])
        }
    }

    static let rainDropletSprite: CGImage? = bake(size: CGSize(width: 16, height: 22), scale: 2.0) { ctx in
        let bead = CGRect(x: 3.0, y: 3.5, width: 10.0, height: 13.5)
        ctx.setFillColor(c(0.10, 0.20, 0.34, 0.25))
        ctx.fillEllipse(in: bead.offsetBy(dx: 0.5, dy: -1.0))

        ctx.saveGState()
        ctx.addEllipse(in: bead)
        ctx.clip()
        if let g = linearGradient([c(0.90, 0.96, 1.0, 0.28), c(0.82, 0.93, 1.0, 0.56)], locations: [0, 1]) {
            ctx.drawLinearGradient(g, start: CGPoint(x: 8, y: bead.maxY), end: CGPoint(x: 8, y: bead.minY), options: [])
        }
        ctx.restoreGState()

        ctx.setStrokeColor(c(1.0, 1.0, 1.0, 0.56))
        ctx.setLineWidth(0.85)
        ctx.strokeEllipse(in: bead)
        ctx.setFillColor(c(1.0, 1.0, 1.0, 0.92))
        ctx.fillEllipse(in: CGRect(x: 5.0, y: 11.8, width: 2.8, height: 2.8))
        ctx.setFillColor(c(0.95, 0.99, 1.0, 0.62))
        ctx.fillEllipse(in: CGRect(x: 6.2, y: 4.8, width: 4.0, height: 1.6))
    }

    static let rainTrailSprite: CGImage? = bake(size: CGSize(width: 4, height: 32), scale: 2.0) { ctx in
        let rect = CGRect(x: 1.2, y: 0, width: 1.6, height: 32)
        ctx.clip(to: rect)
        if let grad = linearGradient([c(0.88, 0.95, 1.0, 0.34), c(0.88, 0.95, 1.0, 0.0)], locations: [0, 1]) {
            ctx.drawLinearGradient(grad, start: CGPoint(x: 2, y: 0), end: CGPoint(x: 2, y: 32), options: [])
        }
    }
}

// MARK: - Pure Layer-Hosted Core Animation Decoration View

/// Pure layer-hosted Core Animation desktop overlay view with ZERO `NSView.draw(_:)` full-screen
/// Retina software rasterization. All visual elements are GPU-composited `CALayer`, `CAShapeLayer`,
/// and (for Holi motes) `CAEmitterLayer` nodes driven either by zero-CPU render-server animations or by pooled
/// sprite updates inside `CATransaction.setDisableActions(true)`.
final class DesktopDecorationView: NSView {
    private typealias Atlas = DecorationSpriteAtlas

    /// Cobwebs fall back to the screen corners when no photo is visible.
    private static let screenCornerTargetID = UUID(uuidString: "41525241-5344-4543-0000-000000000000")!

    private static let disabledLayerActions: [String: CAAction] = [
        "position": NSNull(),
        "bounds": NSNull(),
        "frame": NSNull(),
        "opacity": NSNull(),
        "transform": NSNull(),
        "sublayerTransform": NSNull(),
        "hidden": NSNull(),
        "path": NSNull(),
        "shadowPath": NSNull(),
        "contents": NSNull(),
        "cornerRadius": NSNull(),
    ]

    private struct Snowflake {
        var x, y, radius, speedY, driftAmp, driftFreq, phase, alpha: CGFloat
        var spriteIndex: Int
    }

    private struct SnowPuff {
        var x, y, vx, vy, radius, life, maxLife: CGFloat
    }

    private struct BlossomPetal {
        var x, y, vx, vy, size, angle, angVel, tumble, tumbleSpeed: CGFloat
        var tint: Int
    }

    private struct FallingLeaf {
        var x, y, vx, vy, size, angle, swayPhase, swayFreq: CGFloat
        var color: Int
    }

    private struct SettledLeaf {
        var localX, localYOffset, size, angle, age, life: CGFloat
        var color: Int
        let layer: CALayer
    }

    @MainActor
    private final class SnowDriftLayerNode {
        let containerLayer = CALayer()
        let bodyLayer = CAShapeLayer()
        let highlightLayer = CAShapeLayer()
        var lastFrame: CGRect = .zero

        init(scale: CGFloat) {
            containerLayer.actions = DesktopDecorationView.disabledLayerActions
            bodyLayer.actions = DesktopDecorationView.disabledLayerActions
            highlightLayer.actions = DesktopDecorationView.disabledLayerActions

            bodyLayer.contentsScale = scale
            bodyLayer.fillColor = Atlas.snowFill
            bodyLayer.shadowColor = Atlas.snowShadow
            bodyLayer.shadowOpacity = 1.0
            bodyLayer.shadowRadius = 2.6
            bodyLayer.shadowOffset = CGSize(width: 0, height: -1.4)

            highlightLayer.contentsScale = scale
            highlightLayer.fillColor = nil
            highlightLayer.strokeColor = Atlas.snowHighlight
            highlightLayer.lineWidth = 1.5
            highlightLayer.lineCap = .round
            highlightLayer.lineJoin = .round

            containerLayer.addSublayer(bodyLayer)
            containerLayer.addSublayer(highlightLayer)
        }
    }

    @MainActor
    private final class SettledLeafTargetNode {
        let containerLayer = CALayer()
        var target: DecorationTarget
        var leaves: [SettledLeaf] = []

        init(target: DecorationTarget) {
            self.target = target
            containerLayer.actions = DesktopDecorationView.disabledLayerActions
            applyTargetGeometry(target)
        }

        func applyTargetGeometry(_ target: DecorationTarget) {
            self.target = target
            containerLayer.bounds = CGRect(origin: .zero, size: target.frame.size)
            containerLayer.position = CGPoint(x: target.frame.midX, y: target.frame.midY)
            containerLayer.transform = target.tiltDegrees == 0
                ? CATransform3DIdentity
                : CATransform3DMakeRotation(target.tiltDegrees * .pi / 180, 0, 0, 1)
        }
    }

    private struct GlassDroplet {
        var xFrac, yOffset, radius, speed, phase, trail: CGFloat
        let beadLayer: CALayer
        let trailLayer: CALayer
    }

    @MainActor
    private final class DropletTargetNode {
        let containerLayer = CALayer()
        var target: DecorationTarget
        var droplets: [GlassDroplet] = []

        init(target: DecorationTarget) {
            self.target = target
            containerLayer.actions = DesktopDecorationView.disabledLayerActions
            containerLayer.masksToBounds = true
            applyTargetGeometry(target)
        }

        func applyTargetGeometry(_ target: DecorationTarget) {
            self.target = target
            containerLayer.bounds = CGRect(origin: .zero, size: target.frame.size)
            containerLayer.position = CGPoint(x: target.frame.midX, y: target.frame.midY)
            let clampedRadius = min(target.cornerRadius, min(target.frame.width, target.frame.height) * 0.5)
            containerLayer.cornerRadius = clampedRadius
            containerLayer.transform = target.tiltDegrees == 0
                ? CATransform3DIdentity
                : CATransform3DMakeRotation(target.tiltDegrees * .pi / 180, 0, 0, 1)
        }
    }

    private let rootLayer = CALayer()
    private let sceneLayer = CALayer()
    private let screenOrigin: CGPoint
    private var hasExplicitVisibleFrame: Bool
    private(set) var localVisibleFrame: CGRect
    private var kind: DesktopDecorationKind = .none
    private var stringLightsMode: StringLightsMode = .warm
    private var intensity: Double = DesktopDecorationsController.defaultIntensity
    private var reduceMotion = false
    private(set) var activeTargets: [DecorationTarget] = []
    private var localTargets: [DecorationTarget] = []
    private var rng: DeterministicRNG
    private(set) var snowDrifts = SnowDriftField()
    private(set) var areLayerAnimationsPaused = false

    // Pooled GPU layers & active physics state (non-empty ONLY for the active decoration kind).
    private var driftsHostLayer: CALayer?
    private var driftNodes: [UUID: SnowDriftLayerNode] = [:]
    /// Per-photo layer groups of anchored decorations (lights, diyas, webs). A moved photo
    /// translates its own groups; rebuilding would restart every twinkle on each drag step.
    private var anchoredHosts: [UUID: [CALayer]] = [:]
    private var anchoredBuiltTargets: [UUID: DecorationTarget] = [:]
    private var pendingShedDisplacement: [UUID: CGVector] = [:]
    private var lastStepTimestamp: CFTimeInterval = 0
    private var snowflakes: [Snowflake] = []
    private var snowflakeLayers: [CALayer] = []
    private var snowPuffs: [SnowPuff] = []
    private var snowPuffLayers: [CALayer] = []
    private var meltPathAccumulator: TimeInterval = 0

    private var petals: [BlossomPetal] = []
    private var petalLayers: [CALayer] = []

    private var fallingLeaves: [FallingLeaf] = []
    private var fallingLeafLayers: [CALayer] = []
    private var settledLeafHostLayer: CALayer?
    private var settledLeafNodes: [UUID: SettledLeafTargetNode] = [:]

    private var rainStreakHostLayer: CALayer?
    private var dropletHostLayer: CALayer?
    private var dropletNodes: [UUID: DropletTargetNode] = [:]

    // Telemetry exposed internally for unit tests.
    var activeSnowPuffCount: Int { snowPuffs.count }
    var activeDriftLayerIDs: Set<UUID> { Set(driftNodes.keys) }
    var activeDropletContainerIDs: Set<UUID> { Set(dropletNodes.keys) }
    var activeSettledLeafTargetIDs: Set<UUID> { Set(settledLeafNodes.keys) }
    var sceneSublayerCount: Int { sceneLayer.sublayers?.count ?? 0 }

    private var backingScale: CGFloat {
        window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
    }

    init(frame: NSRect, screenOrigin: CGPoint, visibleFrame: CGRect? = nil) {
        self.screenOrigin = screenOrigin
        self.hasExplicitVisibleFrame = visibleFrame != nil
        self.localVisibleFrame = visibleFrame ?? CGRect(origin: .zero, size: frame.size)
        self.rng = DeterministicRNG(seed: Self.makeSeed(origin: screenOrigin, salt: 0))
        super.init(frame: frame)

        rootLayer.frame = CGRect(origin: .zero, size: frame.size)
        rootLayer.backgroundColor = NSColor.clear.cgColor
        rootLayer.isOpaque = false
        rootLayer.actions = Self.disabledLayerActions

        sceneLayer.frame = rootLayer.bounds
        sceneLayer.backgroundColor = NSColor.clear.cgColor
        sceneLayer.isOpaque = false
        sceneLayer.actions = Self.disabledLayerActions
        rootLayer.addSublayer(sceneLayer)

        // Pure layer-hosted view: assigning `layer` BEFORE `wantsLayer = true` guarantees AppKit
        // never allocates a full-screen Retina software backing store or invokes `draw(_:)`.
        self.layer = rootLayer
        self.wantsLayer = true
    }

    required init?(coder: NSCoder) { nil }
    override var isOpaque: Bool { false }
    override var isFlipped: Bool { false }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        rootLayer.frame = CGRect(origin: .zero, size: newSize)
        sceneLayer.frame = rootLayer.bounds
        if !hasExplicitVisibleFrame || localVisibleFrame.isEmpty {
            localVisibleFrame = rootLayer.bounds
        }
        CATransaction.commit()
        if kind != .none {
            rebuildActiveScene()
        }
    }

    func updateLocalVisibleFrame(_ visibleFrame: CGRect) {
        hasExplicitVisibleFrame = true
        guard visibleFrame != localVisibleFrame else { return }
        localVisibleFrame = visibleFrame
        if localSurfaceTargets.isEmpty && (kind == .stringLights || kind == .diwaliDiyas || kind == .halloweenCobwebs) {
            rebuildActiveScene()
        }
    }

    // MARK: - Configuration & Target Sync

    func configure(
        kind: DesktopDecorationKind,
        stringLightsMode: StringLightsMode,
        intensity: Double,
        reduceMotion: Bool,
        globalTargets: [DecorationTarget]
    ) {
        let needsRebuild = self.kind != kind
            || self.stringLightsMode != stringLightsMode
            || self.reduceMotion != reduceMotion
            || abs(self.intensity - intensity) > 0.01
            || sceneLayer.sublayers?.isEmpty ?? true
        self.kind = kind
        self.stringLightsMode = stringLightsMode
        self.intensity = intensity
        self.reduceMotion = reduceMotion
        let targetsChanged = updateLocalTargets(from: globalTargets)
        if needsRebuild {
            rebuildActiveScene()
        } else if targetsChanged {
            applyTargetDeltaToCurrentScene()
        }
    }

    func updateGlobalTargets(_ globalTargets: [DecorationTarget]) {
        guard updateLocalTargets(from: globalTargets) else { return }
        applyTargetDeltaToCurrentScene()
    }

    func renderStaticSnapshot() {
        guard kind == .snow else { return }
        let dirtyIDs = snowDrifts.updateTargets(localSurfaceTargets, staticIntensity: CGFloat(intensity))
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        syncSnowDriftLayers(dirtyIDs: dirtyIDs)
        CATransaction.commit()
    }

    /// The scene's own clock. Pause/resume shifts `sceneLayer.beginTime`, so after the first
    /// resume this runs behind `CACurrentMediaTime()`. Emitters pre-warmed against the absolute
    /// clock would get a begin time in the future and stay invisible for the length of every
    /// earlier pause, which is why Monsoon streaks vanished while per-photo droplets kept running.
    func sceneLocalTime() -> CFTimeInterval {
        sceneLayer.convertTime(CACurrentMediaTime(), from: nil)
    }

    /// Freezes or resumes Core Animation render-server animations so occluded/sleeping displays
    /// incur zero GPU work while preserving exact animation phase across resume.
    func setRenderServerAnimationsPaused(_ paused: Bool) {
        guard paused != areLayerAnimationsPaused else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if paused {
            let pausedTime = sceneLayer.convertTime(CACurrentMediaTime(), from: nil)
            sceneLayer.speed = 0.0
            sceneLayer.timeOffset = pausedTime
            areLayerAnimationsPaused = true
        } else {
            let pausedTime = sceneLayer.timeOffset
            sceneLayer.speed = 1.0
            sceneLayer.timeOffset = 0.0
            sceneLayer.beginTime = 0.0
            let sincePause = sceneLayer.convertTime(CACurrentMediaTime(), from: nil) - pausedTime
            sceneLayer.beginTime = sincePause
            areLayerAnimationsPaused = false
        }
        CATransaction.commit()
    }

    // MARK: - Swept Interactive Snow Brush-Off

    func brushOff(from previousGlobalPoint: CGPoint, to currentGlobalPoint: CGPoint, velocity: CGVector) {
        guard kind == .snow, !reduceMotion else { return }
        let prevLocal = CGPoint(x: previousGlobalPoint.x - screenOrigin.x, y: previousGlobalPoint.y - screenOrigin.y)
        let currLocal = CGPoint(x: currentGlobalPoint.x - screenOrigin.x, y: currentGlobalPoint.y - screenOrigin.y)
        var affectedIDs = Set<UUID>()
        let bursts = snowDrifts.brushOff(from: prevLocal, to: currLocal, affectedIDs: &affectedIDs)
        guard !bursts.isEmpty else { return }

        let vxBase = AppStoreGraphics.clamp(velocity.dx * 0.30, min: -260, max: 260)
        let vyBase = AppStoreGraphics.clamp(velocity.dy * 0.26, min: -60, max: 220)

        for burst in bursts {
            let count = AppStoreGraphics.clamp(Int((burst.amount * 0.85).rounded()), min: 2, max: 5)
            for _ in 0..<count where snowPuffs.count < snowPuffLayers.count {
                let life = rand(0.42...0.92)
                snowPuffs.append(SnowPuff(
                    x: burst.point.x + rand(-5...5),
                    y: burst.point.y + rand(0...4),
                    vx: vxBase + rand(-55...55),
                    vy: max(28, 62 + vyBase) + rand(-18...54),
                    radius: rand(1.6...3.4),
                    life: life,
                    maxLife: life
                ))
            }
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        syncSnowDriftLayers(dirtyIDs: affectedIDs)
        syncSnowPuffLayers()
        CATransaction.commit()
    }

    func handleGlobalPointerMove(_ globalPoint: CGPoint, velocity: CGVector) {
        brushOff(from: globalPoint, to: globalPoint, velocity: velocity)
    }

    // MARK: - VSync Physics Stepping (Pooled GPU CALayers)

    func step(dt: TimeInterval, elapsed: TimeInterval) {
        guard !reduceMotion, kind != .none else { return }
        let stepDT = CGFloat(AppStoreGraphics.clamp(dt, min: 0.001, max: 0.05))
        let w = max(1, bounds.width)
        let h = max(1, bounds.height)
        let time = CGFloat(elapsed)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        switch kind {
        case .snow:
            stepSnow(dt: dt, stepDT: stepDT, time: time, w: w, h: h)
        case .springPetals:
            stepSpringPetals(stepDT: stepDT, time: time, w: w, h: h)
        case .autumnLeaves:
            stepAutumnLeaves(stepDT: stepDT, time: time, w: w, h: h)
        case .monsoonRain:
            stepMonsoonDroplets(stepDT: stepDT, time: time)
        case .none, .stringLights, .diwaliDiyas, .holiColourDust, .halloweenCobwebs:
            break
        }
    }

    /// Judges shedding from motion accumulated over one frame, so a 1000 Hz mouse and a 60 Hz
    /// one shed the same snow for the same drag speed (about 360 pt/s before any falls).
    private func flushPendingShedding(frameDT: TimeInterval) {
        guard !pendingShedDisplacement.isEmpty else { return }
        let threshold = CGFloat(360 * AppStoreGraphics.clamp(frameDT, min: 1.0 / 120.0, max: 0.05))
        var bursts: [ShedSnowBurst] = []
        var dirtyIDs = Set<UUID>()
        for (id, displacement) in pendingShedDisplacement {
            let shed = snowDrifts.shed(id: id, displacement: displacement, threshold: threshold)
            if !shed.isEmpty {
                bursts.append(contentsOf: shed)
                dirtyIDs.insert(id)
            }
        }
        pendingShedDisplacement.removeAll(keepingCapacity: true)
        guard !bursts.isEmpty else { return }
        syncSnowDriftLayers(dirtyIDs: dirtyIDs)
        spawnShedSnowPuffs(bursts)
        syncSnowPuffLayers()
    }

    private func stepSnow(dt: TimeInterval, stepDT: CGFloat, time: CGFloat, w: CGFloat, h: CGFloat) {
        lastStepTimestamp = CACurrentMediaTime()
        flushPendingShedding(frameDT: dt)
        let depositScale = CGFloat(0.36 * (0.65 + 0.55 * intensity))
        var dirtyIDs = Set<UUID>()

        for i in snowflakes.indices {
            let prevY = snowflakes[i].y
            snowflakes[i].x = Self.wrap(
                snowflakes[i].x + sin(time * snowflakes[i].driftFreq + snowflakes[i].phase) * snowflakes[i].driftAmp * stepDT,
                min: -16,
                max: w + 16
            )
            snowflakes[i].y -= snowflakes[i].speedY * stepDT

            var hitID: UUID?
            let landed = snowDrifts.collideFlake(
                x: snowflakes[i].x,
                previousY: prevY,
                nextY: snowflakes[i].y,
                amount: snowflakes[i].radius * depositScale,
                hitDriftID: &hitID
            )
            if let hitID { dirtyIDs.insert(hitID) }

            if landed || snowflakes[i].y < -16 {
                snowflakes[i] = makeSnowflake(w, h, randomY: false)
                configureSnowflakeLayer(snowflakeLayers[i], for: snowflakes[i])
            } else if i < snowflakeLayers.count {
                snowflakeLayers[i].position = CGPoint(x: snowflakes[i].x, y: snowflakes[i].y)
            }
        }

        let hadSnow = snowDrifts.totalSnow > 0.02
        if hadSnow {
            snowDrifts.applyMelt(dt: dt, linearRate: 0.035, decayRate: 0.010)
            meltPathAccumulator += dt
            if meltPathAccumulator >= 0.08 {
                meltPathAccumulator = 0
                snowDrifts.smoothNeighbors(strength: 0.05)
                for drift in snowDrifts.drifts {
                    dirtyIDs.insert(drift.id)
                }
            }
        } else {
            meltPathAccumulator = 0
        }

        if !dirtyIDs.isEmpty {
            syncSnowDriftLayers(dirtyIDs: dirtyIDs)
        }

        if !snowPuffs.isEmpty {
            let drag = pow(0.36, stepDT)
            Self.compactInPlace(&snowPuffs) { p in
                p.life -= stepDT
                guard p.life > 0 else { return false }
                p.x += p.vx * stepDT
                p.y += p.vy * stepDT
                p.vy -= 195 * stepDT
                p.vx *= drag
                return true
            }
            syncSnowPuffLayers()
        }
    }

    private func stepSpringPetals(stepDT: CGFloat, time: CGFloat, w: CGFloat, h: CGFloat) {
        let breeze = sin(time * 0.55) * 16 + cos(time * 0.28) * 6
        for i in petals.indices {
            petals[i].x += (petals[i].vx + breeze) * stepDT
            petals[i].y -= petals[i].vy * stepDT
            petals[i].angle += petals[i].angVel * stepDT
            petals[i].tumble += petals[i].tumbleSpeed * stepDT
            if petals[i].y < -20 || petals[i].x > w + 28 {
                petals[i] = makePetal(w, h, tint: petals[i].tint, randomY: false)
            }
            if i < petalLayers.count {
                applyPetalTransform(petalLayers[i], petal: petals[i])
            }
        }
    }

    private func stepAutumnLeaves(stepDT: CGFloat, time: CGFloat, w: CGFloat, h: CGFloat) {
        let alphaScale = Float(0.65 + 0.35 * intensity)
        let perTargetLimit = 14
        let surfaces = localSurfaceTargets

        for i in fallingLeaves.indices {
            let prevY = fallingLeaves[i].y
            let wave = time * fallingLeaves[i].swayFreq + fallingLeaves[i].swayPhase
            fallingLeaves[i].x = Self.wrap(fallingLeaves[i].x + (fallingLeaves[i].vx + sin(wave) * 30) * stepDT, min: -24, max: w + 24)
            fallingLeaves[i].y -= fallingLeaves[i].vy * stepDT
            fallingLeaves[i].angle += cos(wave) * 1.45 * stepDT

            var respawn = fallingLeaves[i].y < -24
            if !respawn {
                for target in surfaces {
                    let f = target.frame
                    if fallingLeaves[i].x >= f.minX + 6, fallingLeaves[i].x <= f.maxX - 6,
                       prevY >= f.maxY - 2, fallingLeaves[i].y <= f.maxY + 4,
                       let node = settledLeafNodes[target.id], node.leaves.count < perTargetLimit {
                        appendSettledLeaf(
                            to: node,
                            localX: fallingLeaves[i].x - f.minX,
                            localYOffset: rand(-1...4),
                            size: fallingLeaves[i].size,
                            angle: rand(-0.75...0.75),
                            life: rand(22...38),
                            color: fallingLeaves[i].color,
                            alphaScale: alphaScale
                        )
                        respawn = true
                        break
                    }
                }
            }
            if respawn {
                fallingLeaves[i] = makeLeaf(w, h, color: fallingLeaves[i].color, randomY: false)
            }
            if i < fallingLeafLayers.count {
                applyLeafLayerTransform(fallingLeafLayers[i], x: fallingLeaves[i].x, y: fallingLeaves[i].y, size: fallingLeaves[i].size, angle: fallingLeaves[i].angle)
            }
        }

        for node in settledLeafNodes.values where !node.leaves.isEmpty {
            Self.compactInPlace(&node.leaves) { leaf in
                leaf.age += stepDT
                if leaf.age >= leaf.life {
                    leaf.layer.removeFromSuperlayer()
                    return false
                }
                let fade = max(0, 1.0 - max(0, leaf.age - (leaf.life - 4.0)) / 4.0)
                leaf.layer.opacity = Float(0.92 * fade) * alphaScale
                return true
            }
        }
    }

    private func stepMonsoonDroplets(stepDT: CGFloat, time: CGFloat) {
        for node in dropletNodes.values {
            let f = node.target.frame
            guard f.width > 4, f.height > 8 else { continue }
            for i in node.droplets.indices {
                let phase = node.droplets[i].phase
                let surge = 0.45 + 0.55 * max(0, sin(time * 2.0 + phase))
                node.droplets[i].yOffset += node.droplets[i].speed * surge * stepDT
                node.droplets[i].xFrac = AppStoreGraphics.clamp(
                    node.droplets[i].xFrac + sin(time * 1.4 + phase) * 0.0022 * stepDT,
                    min: 0.05,
                    max: 0.95
                )
                if node.droplets[i].yOffset > f.height - 4 {
                    node.droplets[i].yOffset = rand(3...14)
                    node.droplets[i].xFrac = rand(0.06...0.94)
                    node.droplets[i].radius = rand(2.1...4.2)
                    node.droplets[i].speed = rand(18...62)
                    node.droplets[i].trail = rand(12...34)
                }
                positionGlassDroplet(node.droplets[i], inSize: f.size)
            }
        }
    }

    // MARK: - Scene Construction & Layer Management

    private var localSurfaceTargets: [DecorationTarget] {
        localTargets.filter { !$0.isCutoutSticker && $0.frame.width >= 20 && $0.frame.height >= 20 }
    }

    private func rand(_ range: ClosedRange<CGFloat>) -> CGFloat { rng.nextRange(range) }

    @discardableResult
    private func updateLocalTargets(from globalTargets: [DecorationTarget]) -> Bool {
        activeTargets = globalTargets
        let clip = bounds.insetBy(dx: -80, dy: -80)
        let next = globalTargets.compactMap { target -> DecorationTarget? in
            let localRect = target.frame.offsetBy(dx: -screenOrigin.x, dy: -screenOrigin.y)
            guard localRect.width >= 20, localRect.height >= 20, localRect.intersects(clip) else { return nil }
            return DecorationTarget(
                id: target.id,
                frame: localRect,
                cornerRadius: target.cornerRadius,
                tiltDegrees: target.tiltDegrees,
                isCutoutSticker: target.isCutoutSticker
            )
        }
        guard next != localTargets else { return false }
        localTargets = next
        return true
    }

    private func clearSceneLayers() {
        sceneLayer.speed = 1.0
        sceneLayer.timeOffset = 0.0
        sceneLayer.beginTime = 0.0
        areLayerAnimationsPaused = false
        sceneLayer.sublayers?.forEach { $0.removeFromSuperlayer() }

        driftsHostLayer = nil
        driftNodes.removeAll()
        anchoredHosts.removeAll()
        anchoredBuiltTargets.removeAll()
        pendingShedDisplacement.removeAll()
        snowflakes.removeAll()
        snowflakeLayers.removeAll()
        snowPuffs.removeAll()
        snowPuffLayers.removeAll()
        meltPathAccumulator = 0

        petals.removeAll()
        petalLayers.removeAll()

        fallingLeaves.removeAll()
        fallingLeafLayers.removeAll()
        settledLeafHostLayer = nil
        settledLeafNodes.removeAll()

        rainStreakHostLayer = nil
        dropletHostLayer = nil
        dropletNodes.removeAll()
    }

    private func rebuildActiveScene() {
        let wasPaused = areLayerAnimationsPaused
        CATransaction.begin()
        CATransaction.setDisableActions(true)

        clearSceneLayers()
        let salt = UInt64(DesktopDecorationKind.allCases.firstIndex(of: kind) ?? 0) &+ 1
        rng = DeterministicRNG(seed: Self.makeSeed(origin: screenOrigin, salt: salt))

        let w = max(320, bounds.width)
        let h = max(240, bounds.height)
        let density = intensity * Double(AppStoreGraphics.clamp((w * h) / (1440.0 * 900.0), min: 0.5, max: 2.0))
        func count(_ aMin: Int, _ aScale: Double, _ rMin: Int, _ rScale: Double) -> Int {
            reduceMotion ? max(rMin, Int(rScale * density)) : max(aMin, Int(aScale * density))
        }

        switch kind {
        case .none:
            break
        case .snow:
            buildSnowScene(w: w, h: h, flakeCount: count(44, 105, 18, 30))
        case .stringLights:
            buildStringLightsScene()
        case .diwaliDiyas:
            buildDiwaliDiyasScene()
        case .holiColourDust:
            buildHoliDustScene(w: w, h: h, cloudCount: count(7, 13, 5, 7), moteRate: count(14, 34, 14, 20))
        case .halloweenCobwebs:
            buildCobwebsScene()
        case .springPetals:
            buildSpringPetalsScene(w: w, h: h, petalCount: count(28, 56, 14, 22))
        case .autumnLeaves:
            buildAutumnLeavesScene(w: w, h: h, leafCount: count(20, 40, 10, 16))
        case .monsoonRain:
            buildMonsoonRainScene(w: w, h: h, staticStreakCount: count(24, 38, 22, 34))
        }

        CATransaction.commit()
        if wasPaused {
            setRenderServerAnimationsPaused(true)
        }
    }

    private func applyTargetDeltaToCurrentScene() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        switch kind {
        case .snow:
            let previousFrames = Dictionary(uniqueKeysWithValues: snowDrifts.drifts.map { ($0.id, $0.frame) })
            let dirtyIDs = snowDrifts.updateTargets(
                localSurfaceTargets,
                staticIntensity: reduceMotion ? CGFloat(intensity) : nil
            )
            syncSnowDriftLayers(dirtyIDs: dirtyIDs)
            guard !reduceMotion else { pendingShedDisplacement.removeAll(); break }
            // Drifts follow their photo immediately; shedding waits for the frame boundary.
            for drift in snowDrifts.drifts {
                guard let old = previousFrames[drift.id], old.size == drift.frame.size else { continue }
                let moved = CGVector(dx: drift.frame.midX - old.midX, dy: drift.frame.midY - old.midY)
                guard moved.dx != 0 || moved.dy != 0 else { continue }
                let pending = pendingShedDisplacement[drift.id] ?? .zero
                pendingShedDisplacement[drift.id] = CGVector(dx: pending.dx + moved.dx, dy: pending.dy + moved.dy)
            }
            if CACurrentMediaTime() - lastStepTimestamp > 0.1 { flushPendingShedding(frameDT: 1.0 / 60.0) }
        case .autumnLeaves:
            syncAutumnSettledTargets()
        case .monsoonRain:
            syncMonsoonDropletTargets()
        case .stringLights, .diwaliDiyas, .halloweenCobwebs:
            if translateAnchoredScene() { return }
            let wasPaused = areLayerAnimationsPaused
            clearSceneLayers()
            switch kind {
            case .stringLights: buildStringLightsScene()
            case .diwaliDiyas: buildDiwaliDiyasScene()
            case .halloweenCobwebs: buildCobwebsScene()
            default: break
            }
            if wasPaused { setRenderServerAnimationsPaused(true) }
        case .none, .holiColourDust, .springPetals:
            break
        }
    }

    private func registerAnchoredHost(_ host: CALayer, for target: DecorationTarget?) {
        guard let target else { return }
        anchoredHosts[target.id, default: []].append(host)
        anchoredBuiltTargets[target.id] = target
    }

    /// Moves anchored groups with their photos. Returns false when the photo set, a size, a
    /// tilt or a corner radius changed, which needs a rebuild of the scene.
    private func translateAnchoredScene() -> Bool {
        let targets = localSurfaceTargets
        guard !targets.isEmpty, targets.count == anchoredBuiltTargets.count else { return false }
        for target in targets {
            guard let built = anchoredBuiltTargets[target.id],
                  built.frame.size == target.frame.size,
                  built.tiltDegrees == target.tiltDegrees,
                  built.cornerRadius == target.cornerRadius else { return false }
        }
        let center = CGPoint(x: sceneLayer.bounds.midX, y: sceneLayer.bounds.midY)
        for target in targets {
            guard let built = anchoredBuiltTargets[target.id] else { continue }
            let position = CGPoint(x: center.x + target.frame.minX - built.frame.minX,
                                   y: center.y + target.frame.minY - built.frame.minY)
            for host in anchoredHosts[target.id] ?? [] { host.position = position }
        }
        return true
    }

    // MARK: 1. Snow GPU Scene

    private func buildSnowScene(w: CGFloat, h: CGFloat, flakeCount: Int) {
        let host = CALayer()
        host.frame = sceneLayer.bounds
        host.actions = Self.disabledLayerActions
        sceneLayer.addSublayer(host)
        driftsHostLayer = host

        let dirtyIDs = snowDrifts.updateTargets(
            localSurfaceTargets,
            staticIntensity: reduceMotion ? CGFloat(intensity) : nil
        )
        syncSnowDriftLayers(dirtyIDs: dirtyIDs)

        snowflakes = (0..<flakeCount).map { _ in makeSnowflake(w, h, randomY: true) }
        snowflakeLayers = snowflakes.map { flake in
            let layer = makeSpriteLayer(contents: Atlas.snowflakeSprites[flake.spriteIndex])
            configureSnowflakeLayer(layer, for: flake)
            sceneLayer.addSublayer(layer)
            return layer
        }

        let puffPoolCapacity = reduceMotion ? 0 : 140
        snowPuffLayers = (0..<puffPoolCapacity).map { _ in
            let layer = makeSpriteLayer(contents: Atlas.snowPuffSprite)
            layer.isHidden = true
            sceneLayer.addSublayer(layer)
            return layer
        }
    }

    private func makeSnowflake(_ w: CGFloat, _ h: CGFloat, randomY: Bool) -> Snowflake {
        let depth = rand(0.22...1.0)
        let spriteIndex = depth < 0.45 ? 0 : (depth < 0.78 ? 1 : 2)
        return Snowflake(
            x: rand(0...w),
            y: randomY ? rand(0...h) : h + rand(6...48),
            radius: 1.9 + depth * 4.6,
            speedY: 26 + depth * 50,
            driftAmp: 10 + depth * 18,
            driftFreq: rand(0.65...1.65),
            phase: rand(0...(2 * .pi)),
            alpha: 0.46 + depth * 0.50,
            spriteIndex: spriteIndex
        )
    }

    private func configureSnowflakeLayer(_ layer: CALayer, for flake: Snowflake) {
        let scale = CGFloat(0.58 + 0.42 * intensity)
        let diameter = flake.radius * 2.8
        layer.contents = Atlas.snowflakeSprites[flake.spriteIndex]
        layer.bounds = CGRect(x: 0, y: 0, width: diameter, height: diameter)
        layer.position = CGPoint(x: flake.x, y: flake.y)
        layer.opacity = Float(min(1.0, flake.alpha * scale))
    }

    private func spawnShedSnowPuffs(_ bursts: [ShedSnowBurst]) {
        for burst in bursts {
            let count = AppStoreGraphics.clamp(Int((burst.amount * 0.9).rounded()), min: 1, max: 3)
            for _ in 0..<count where snowPuffs.count < snowPuffLayers.count {
                let life = rand(0.42...0.88)
                snowPuffs.append(SnowPuff(
                    x: burst.point.x + rand(-6...6),
                    y: burst.point.y + rand(0...4),
                    vx: burst.velocity.dx + rand(-55...55),
                    vy: burst.velocity.dy + rand(-18...42),
                    radius: rand(1.5...3.2),
                    life: life,
                    maxLife: life
                ))
            }
        }
    }

    private func syncSnowPuffLayers() {
        for i in snowPuffLayers.indices {
            if i < snowPuffs.count {
                let p = snowPuffs[i]
                let d = p.radius * 3.0
                snowPuffLayers[i].isHidden = false
                snowPuffLayers[i].bounds = CGRect(x: 0, y: 0, width: d, height: d)
                snowPuffLayers[i].position = CGPoint(x: p.x, y: p.y)
                snowPuffLayers[i].opacity = Float(max(0, p.life / max(0.01, p.maxLife)) * 0.92)
            } else if !snowPuffLayers[i].isHidden {
                snowPuffLayers[i].isHidden = true
            }
        }
    }

    private func syncSnowDriftLayers(dirtyIDs: Set<UUID>) {
        guard let host = driftsHostLayer else { return }
        let liveIDs = Set(snowDrifts.drifts.map(\.id))

        for obsoleteID in driftNodes.keys where !liveIDs.contains(obsoleteID) {
            driftNodes[obsoleteID]?.containerLayer.removeFromSuperlayer()
            driftNodes.removeValue(forKey: obsoleteID)
        }

        let scale = backingScale
        for drift in snowDrifts.drifts {
            let node: SnowDriftLayerNode
            var mustRebuildPath = dirtyIDs.contains(drift.id)
            if let existing = driftNodes[drift.id] {
                node = existing
            } else {
                node = SnowDriftLayerNode(scale: scale)
                host.addSublayer(node.containerLayer)
                driftNodes[drift.id] = node
                mustRebuildPath = true
            }

            if node.lastFrame != drift.frame || mustRebuildPath {
                node.containerLayer.bounds = CGRect(origin: .zero, size: drift.frame.size)
                node.containerLayer.position = CGPoint(x: drift.frame.midX, y: drift.frame.midY)
                node.containerLayer.transform = drift.tiltDegrees == 0
                    ? CATransform3DIdentity
                    : CATransform3DMakeRotation(drift.tiltDegrees * .pi / 180, 0, 0, 1)
                node.lastFrame = drift.frame
            }

            if mustRebuildPath {
                if drift.totalSnow <= 0.08 {
                    node.bodyLayer.path = nil
                    node.bodyLayer.shadowPath = nil
                    node.highlightLayer.path = nil
                } else {
                    let (bodyPath, highlightPath) = buildPillowyDriftPaths(for: drift)
                    node.bodyLayer.path = bodyPath
                    node.bodyLayer.shadowPath = bodyPath
                    node.highlightLayer.path = highlightPath
                }
            }
        }
    }

    /// Builds smooth tapered-to-zero pillowy Bezier paths along the top edge (`y = frame.height`)
    /// of a drift container, eliminating flat razor lines and hard vertical cliff edges.
    private func buildPillowyDriftPaths(for drift: FrameSnowDrift) -> (body: CGPath, highlight: CGPath) {
        let smoothed = drift.smoothedVisualDepths()
        let w = drift.frame.width
        let topY = drift.frame.height
        let edgeInset = min(drift.cornerRadius * 0.45, w * 0.12)

        let body = CGMutablePath()
        let highlight = CGMutablePath()

        var idx = 0
        while idx < smoothed.count {
            while idx < smoothed.count && smoothed[idx] <= 0.08 { idx += 1 }
            guard idx < smoothed.count else { break }
            let start = idx
            var runPeak: CGFloat = 0
            while idx < smoothed.count && smoothed[idx] > 0.08 {
                runPeak = max(runPeak, smoothed[idx])
                idx += 1
            }
            let end = idx - 1
            let leftX = max(edgeInset, CGFloat(start) * drift.binWidth - drift.binWidth * 0.35)
            let rightX = min(w - edgeInset, CGFloat(end + 1) * drift.binWidth + drift.binWidth * 0.35)
            guard rightX - leftX >= 2.0 else { continue }

            var pts: [CGPoint] = []
            pts.reserveCapacity(end - start + 3)
            pts.append(CGPoint(x: leftX, y: topY))
            for bin in start...end {
                let bx = AppStoreGraphics.clamp(
                    (CGFloat(bin) + 0.5) * drift.binWidth,
                    min: leftX + 0.5,
                    max: rightX - 0.5
                )
                pts.append(CGPoint(x: bx, y: topY + smoothed[bin]))
            }
            pts.append(CGPoint(x: rightX, y: topY))

            // Pillowy upper crest via smooth quadratic midpoint interpolation.
            let firstMid = CGPoint(x: (pts[0].x + pts[1].x) * 0.5, y: (pts[0].y + pts[1].y) * 0.5)
            body.move(to: pts[0])
            body.addQuadCurve(
                to: firstMid,
                control: CGPoint(x: (pts[0].x + firstMid.x) * 0.5, y: topY + (pts[1].y - topY) * 0.38)
            )

            let lastCrestIdx = pts.count - 1
            var prevMid = firstMid
            for pIdx in 1..<lastCrestIdx {
                let nextMid = CGPoint(x: (pts[pIdx].x + pts[pIdx + 1].x) * 0.5, y: (pts[pIdx].y + pts[pIdx + 1].y) * 0.5)
                body.addQuadCurve(to: nextMid, control: pts[pIdx])
                prevMid = nextMid
            }
            let endPt = pts[lastCrestIdx]
            let prevPeakH = pts[lastCrestIdx - 1].y - topY
            body.addQuadCurve(
                to: endPt,
                control: CGPoint(x: (prevMid.x + endPt.x) * 0.5, y: topY + prevPeakH * 0.38)
            )

            // Soft gently tucked underside hugging the photo rim.
            let tuck = min(1.8, runPeak * 0.16)
            let span = rightX - leftX
            if span > 16 {
                body.addCurve(
                    to: pts[0],
                    control1: CGPoint(x: rightX - span * 0.18, y: topY - tuck),
                    control2: CGPoint(x: leftX + span * 0.18, y: topY - tuck)
                )
            } else {
                body.addQuadCurve(to: pts[0], control: CGPoint(x: (leftX + rightX) * 0.5, y: topY - tuck))
            }
            body.closeSubpath()

            // Crisp sunlit top highlight tracing the upper pillow arch.
            if runPeak >= 1.6 && pts.count >= 3 {
                let hOffset: CGFloat = 0.85
                let hStart = CGPoint(x: firstMid.x, y: max(topY + 0.4, firstMid.y - hOffset))
                highlight.move(to: hStart)
                for pIdx in 1..<lastCrestIdx {
                    let nextMid = CGPoint(
                        x: (pts[pIdx].x + pts[pIdx + 1].x) * 0.5,
                        y: max(topY + 0.4, (pts[pIdx].y + pts[pIdx + 1].y) * 0.5 - hOffset)
                    )
                    let ctrl = CGPoint(x: pts[pIdx].x, y: max(topY + 0.4, pts[pIdx].y - hOffset))
                    highlight.addQuadCurve(to: nextMid, control: ctrl)
                }
            }
        }
        return (body, highlight)
    }

    // MARK: 2. String Lights GPU Scene (Zero-CPU Render Server)

    private func buildStringLightsScene() {
        let surfaces = localSurfaceTargets
        let safeTopY = max(48, localVisibleFrame.maxY - 6)
        let spans: [(start: CGPoint, end: CGPoint, tilt: CGFloat, center: CGPoint, target: DecorationTarget?)]
        if surfaces.isEmpty {
            let leftX = localVisibleFrame.minX + 16
            let rightX = max(leftX + 80, localVisibleFrame.maxX - 16)
            spans = [(
                CGPoint(x: leftX, y: safeTopY),
                CGPoint(x: rightX, y: safeTopY),
                0,
                CGPoint(x: (leftX + rightX) * 0.5, y: safeTopY),
                nil
            )]
        } else {
            spans = surfaces.map { target in
                let f = target.frame
                let start = CGPoint(x: f.minX - 4, y: f.maxY + 2)
                let end = CGPoint(x: f.maxX + 4, y: f.maxY + 2)
                return (start, end, target.tiltDegrees, CGPoint(x: f.midX, y: f.midY), target)
            }
        }

        let spacing = AppStoreGraphics.clamp(34 - CGFloat(intensity) * 8, min: 24, max: 38)
        let glowScale = CGFloat(0.58 + 0.52 * intensity)
        let scale = backingScale
        var globalBulbIndex = 0

        for span in spans {
            let group = CALayer()
            group.actions = Self.disabledLayerActions
            group.frame = sceneLayer.bounds
            if span.tilt != 0 {
                // Pivot strand cleanly around the tilted photo center.
                var t = CATransform3DMakeTranslation(span.center.x, span.center.y, 0)
                t = CATransform3DRotate(t, span.tilt * .pi / 180, 0, 0, 1)
                t = CATransform3DTranslate(t, -span.center.x, -span.center.y, 0)
                group.sublayerTransform = t
            }
            sceneLayer.addSublayer(group)
            registerAnchoredHost(group, for: span.target)

            let totalW = max(40, span.end.x - span.start.x)
            let swags = max(1, Int((totalW / 220.0).rounded()))
            let swagW = totalW / CGFloat(swags)
            let sag = AppStoreGraphics.clamp(swagW * 0.055, min: 4.5, max: 12.0)
            let perSwag = max(3, Int((swagW / spacing).rounded()))

            let cordPath = CGMutablePath()
            var bulbs: [CGPoint] = []

            for s in 0..<swags {
                let p0 = CGPoint(x: span.start.x + CGFloat(s) * swagW, y: span.start.y)
                let p2 = CGPoint(x: p0.x + swagW, y: span.end.y)
                let ctrl = CGPoint(x: (p0.x + p2.x) * 0.5, y: p0.y - sag * 2.0)
                if s == 0 { cordPath.move(to: p0) }
                cordPath.addQuadCurve(to: p2, control: ctrl)

                for b in 0..<perSwag {
                    let t = (CGFloat(b) + 0.5) / CGFloat(perSwag)
                    let u = 1.0 - t
                    let wire = CGPoint(
                        x: u * u * p0.x + 2 * u * t * ctrl.x + t * t * p2.x,
                        y: u * u * p0.y + 2 * u * t * ctrl.y + t * t * p2.y
                    )
                    bulbs.append(CGPoint(x: wire.x, y: wire.y - 4.8))
                }
            }

            let cordShadow = CAShapeLayer()
            cordShadow.contentsScale = scale
            cordShadow.path = cordPath
            cordShadow.fillColor = nil
            cordShadow.strokeColor = Atlas.cordShadow
            cordShadow.lineWidth = 2.8
            cordShadow.position = CGPoint(x: 0, y: -1.2)
            group.addSublayer(cordShadow)

            let cordLayer = CAShapeLayer()
            cordLayer.contentsScale = scale
            cordLayer.path = cordPath
            cordLayer.fillColor = nil
            cordLayer.strokeColor = Atlas.cordStroke
            cordLayer.lineWidth = 2.0
            group.addSublayer(cordLayer)

            for center in bulbs {
                let palette = lightPalette(forIndex: globalBulbIndex)
                // Bulbs and glow were 14 pt and read as specks on a Retina desktop.
                let glowSize = 50.0 + 26.0 * glowScale

                let glowLayer = makeSpriteLayer(contents: palette.glow)
                glowLayer.bounds = CGRect(x: 0, y: 0, width: glowSize, height: glowSize)
                glowLayer.position = center

                let socketLayer = makeSpriteLayer(contents: Atlas.bulbSocketAndBaseSprite)
                socketLayer.bounds = CGRect(x: 0, y: 0, width: 19, height: 24.5)
                socketLayer.position = CGPoint(x: center.x, y: center.y - 1.0)

                let litLayer = makeSpriteLayer(contents: palette.litBulb)
                litLayer.bounds = CGRect(x: 0, y: 0, width: 19, height: 24.5)
                litLayer.position = CGPoint(x: center.x, y: center.y - 1.0)

                applyStringLightMode(
                    glowLayer: glowLayer,
                    litLayer: litLayer,
                    index: globalBulbIndex,
                    glowScale: glowScale
                )

                group.addSublayer(glowLayer)
                group.addSublayer(socketLayer)
                group.addSublayer(litLayer)
                globalBulbIndex += 1
            }
        }
    }

    private func lightPalette(forIndex index: Int) -> Atlas.LightPalette {
        switch stringLightsMode {
        case .warm:
            return Atlas.warmLight
        case .multicolour, .chase:
            return Atlas.multiLights[index % Atlas.multiLights.count]
        case .twinkle:
            return index.isMultiple(of: 3) ? Atlas.twinkleBrightLight : Atlas.twinkleDeepLight
        }
    }

    private func applyStringLightMode(glowLayer: CALayer, litLayer: CALayer, index: Int, glowScale: CGFloat) {
        let baseGlowOpacity = Float(min(1.0, 0.88 * glowScale))
        switch stringLightsMode {
        case .warm, .multicolour:
            glowLayer.opacity = baseGlowOpacity
            litLayer.opacity = 0.96
        case .twinkle:
            if reduceMotion {
                let bright = index.isMultiple(of: 2)
                glowLayer.opacity = baseGlowOpacity * (bright ? 1.0 : 0.56)
                litLayer.opacity = bright ? 0.98 : 0.66
            } else {
                let duration = 3.1 + Double(index % 5) * 0.27
                let offset = Double(index) * 0.53

                let glowOp = CAKeyframeAnimation(keyPath: "opacity")
                glowOp.values = [0.34, 0.94, 0.52, 1.0, 0.40, 0.86, 0.34].map { $0 * Double(baseGlowOpacity) }
                glowOp.keyTimes = [0, 0.18, 0.36, 0.54, 0.72, 0.88, 1.0]
                glowOp.duration = duration
                glowOp.timeOffset = offset
                glowOp.repeatCount = .infinity
                glowOp.isRemovedOnCompletion = false
                glowLayer.add(glowOp, forKey: "twinkleOpacity")

                let glowSc = CAKeyframeAnimation(keyPath: "transform.scale")
                glowSc.values = [0.84, 1.12, 0.92, 1.18, 0.86, 1.06, 0.84]
                glowSc.keyTimes = glowOp.keyTimes
                glowSc.duration = duration
                glowSc.timeOffset = offset
                glowSc.repeatCount = .infinity
                glowSc.isRemovedOnCompletion = false
                glowLayer.add(glowSc, forKey: "twinkleScale")

                let bulbOp = CAKeyframeAnimation(keyPath: "opacity")
                bulbOp.values = [0.52, 0.98, 0.68, 1.0, 0.58, 0.92, 0.52]
                bulbOp.keyTimes = glowOp.keyTimes
                bulbOp.duration = duration
                bulbOp.timeOffset = offset
                bulbOp.repeatCount = .infinity
                bulbOp.isRemovedOnCompletion = false
                litLayer.add(bulbOp, forKey: "twinkleBulb")
            }
        case .chase:
            if reduceMotion {
                let bright = index.isMultiple(of: 3)
                glowLayer.opacity = baseGlowOpacity * (bright ? 1.0 : 0.40)
                litLayer.opacity = bright ? 1.0 : 0.55
            } else {
                let duration = 1.9
                let phase = (Double(index % 8) / 8.0) * duration

                let glowOp = CAKeyframeAnimation(keyPath: "opacity")
                glowOp.values = [0.24, 0.24, 1.0, 0.68, 0.24, 0.24].map { $0 * Double(baseGlowOpacity) }
                glowOp.keyTimes = [0, 0.14, 0.30, 0.46, 0.64, 1.0]
                glowOp.duration = duration
                glowOp.timeOffset = duration - phase
                glowOp.repeatCount = .infinity
                glowOp.isRemovedOnCompletion = false
                glowLayer.add(glowOp, forKey: "chaseOpacity")

                let glowSc = CAKeyframeAnimation(keyPath: "transform.scale")
                glowSc.values = [0.80, 0.80, 1.22, 1.02, 0.80, 0.80]
                glowSc.keyTimes = glowOp.keyTimes
                glowSc.duration = duration
                glowSc.timeOffset = duration - phase
                glowSc.repeatCount = .infinity
                glowSc.isRemovedOnCompletion = false
                glowLayer.add(glowSc, forKey: "chaseScale")

                let bulbOp = CAKeyframeAnimation(keyPath: "opacity")
                bulbOp.values = [0.44, 0.44, 1.0, 0.80, 0.44, 0.44]
                bulbOp.keyTimes = glowOp.keyTimes
                bulbOp.duration = duration
                bulbOp.timeOffset = duration - phase
                bulbOp.repeatCount = .infinity
                bulbOp.isRemovedOnCompletion = false
                litLayer.add(bulbOp, forKey: "chaseBulb")
            }
        }
    }

    // MARK: 3. Diwali Diyas GPU Scene (Zero-CPU Render Server)

    private func buildDiwaliDiyasScene() {
        let surfaces = localSurfaceTargets
        var placements: [(base: CGPoint, tilt: CGFloat, pivot: CGPoint, target: DecorationTarget?)] = []

        if surfaces.isEmpty {
            let safeW = max(120, localVisibleFrame.width - 120)
            let count = AppStoreGraphics.clamp(Int((localVisibleFrame.width / 180.0).rounded()), min: 4, max: 9)
            let baseY = localVisibleFrame.minY + 18
            for i in 0..<count {
                let x = localVisibleFrame.minX + 60 + safeW * (CGFloat(i) + 0.5) / CGFloat(count)
                let pt = CGPoint(x: x, y: baseY)
                placements.append((pt, 0, pt, nil))
            }
        } else {
            for target in surfaces {
                let f = target.frame
                let pivot = CGPoint(x: f.midX, y: f.midY)
                let count = AppStoreGraphics.clamp(Int((f.width / 115.0).rounded()), min: 2, max: 4)
                let span = max(0, f.width - 36)
                for i in 0..<count {
                    let x = f.minX + 18 + span * (CGFloat(i) + 0.5) / CGFloat(count)
                    placements.append((CGPoint(x: x, y: f.minY - 2), target.tiltDegrees, pivot, target))
                }
                if f.width >= 220 && f.height >= 160 {
                    placements.append((CGPoint(x: f.minX + 24, y: f.maxY + 1), target.tiltDegrees, pivot, target))
                    placements.append((CGPoint(x: f.maxX - 24, y: f.maxY + 1), target.tiltDegrees, pivot, target))
                }
            }
        }

        // Lamps drawn at 1.4x: at 32 pt the bowl and flame were hard to make out.
        let lamp: CGFloat = 1.4
        let auraSize = (48.0 + 38.0 * CGFloat(intensity)) * lamp
        let baseAlpha = Float(min(1.0, 0.58 + 0.42 * intensity))

        for (index, item) in placements.enumerated() {
            let host = CALayer()
            host.actions = Self.disabledLayerActions
            host.frame = sceneLayer.bounds
            if item.tilt != 0 {
                var t = CATransform3DMakeTranslation(item.pivot.x, item.pivot.y, 0)
                t = CATransform3DRotate(t, item.tilt * .pi / 180, 0, 0, 1)
                t = CATransform3DTranslate(t, -item.pivot.x, -item.pivot.y, 0)
                host.sublayerTransform = t
            }
            sceneLayer.addSublayer(host)
            registerAnchoredHost(host, for: item.target)

            let auraLayer = makeSpriteLayer(contents: Atlas.diyaAuraSprite)
            auraLayer.bounds = CGRect(x: 0, y: 0, width: auraSize, height: auraSize)
            auraLayer.position = CGPoint(x: item.base.x, y: item.base.y + 15.0 * lamp)
            auraLayer.opacity = baseAlpha

            let bowlLayer = makeSpriteLayer(contents: Atlas.diyaBowlSprite)
            bowlLayer.bounds = CGRect(x: 0, y: 0, width: 32 * lamp, height: 18 * lamp)
            bowlLayer.position = CGPoint(x: item.base.x, y: item.base.y + 6.0 * lamp)

            let flameLayer = makeSpriteLayer(contents: Atlas.diyaFlameSprite)
            flameLayer.bounds = CGRect(x: 0, y: 0, width: 16 * lamp, height: 24 * lamp)
            flameLayer.anchorPoint = CGPoint(x: 0.5, y: 0.105)
            flameLayer.position = CGPoint(x: item.base.x, y: item.base.y + 9.0 * lamp)

            if !reduceMotion {
                let offset = Double(index) * 0.41
                let scaleDuration = 1.35 + Double(index % 4) * 0.18
                let swayDuration = 1.75 + Double(index % 3) * 0.24

                let flameScale = CAKeyframeAnimation(keyPath: "transform.scale.y")
                flameScale.values = [0.92, 1.09, 0.95, 1.13, 0.89, 1.04, 0.92]
                flameScale.keyTimes = [0, 0.16, 0.34, 0.52, 0.70, 0.86, 1.0]
                flameScale.duration = scaleDuration
                flameScale.timeOffset = offset
                flameScale.repeatCount = .infinity
                flameScale.isRemovedOnCompletion = false
                flameLayer.add(flameScale, forKey: "diyaFlickerScale")

                let flameSway = CAKeyframeAnimation(keyPath: "transform.rotation.z")
                flameSway.values = [-0.075, 0.060, -0.045, 0.085, -0.055, 0.040, -0.075]
                flameSway.keyTimes = [0, 0.18, 0.36, 0.56, 0.74, 0.88, 1.0]
                flameSway.duration = swayDuration
                flameSway.timeOffset = offset * 1.3
                flameSway.repeatCount = .infinity
                flameSway.isRemovedOnCompletion = false
                flameLayer.add(flameSway, forKey: "diyaFlickerSway")

                let auraOpacity = CAKeyframeAnimation(keyPath: "opacity")
                auraOpacity.values = [0.80, 1.00, 0.86, 1.04, 0.78, 0.96, 0.80].map { min(1.0, $0 * Double(baseAlpha)) }
                auraOpacity.keyTimes = flameScale.keyTimes
                auraOpacity.duration = scaleDuration
                auraOpacity.timeOffset = offset
                auraOpacity.repeatCount = .infinity
                auraOpacity.isRemovedOnCompletion = false
                auraLayer.add(auraOpacity, forKey: "diyaAuraOpacity")

                let auraScale = CAKeyframeAnimation(keyPath: "transform.scale")
                auraScale.values = [0.94, 1.06, 0.97, 1.09, 0.92, 1.03, 0.94]
                auraScale.keyTimes = flameScale.keyTimes
                auraScale.duration = scaleDuration
                auraScale.timeOffset = offset
                auraScale.repeatCount = .infinity
                auraScale.isRemovedOnCompletion = false
                auraLayer.add(auraScale, forKey: "diyaAuraScale")
            }

            host.addSublayer(auraLayer)
            host.addSublayer(bowlLayer)
            host.addSublayer(flameLayer)
        }
    }

    // MARK: 4. Holi Colour Dust GPU Scene (Zero-CPU Render Server)

    private func buildHoliDustScene(w: CGFloat, h: CGFloat, cloudCount: Int, moteRate: Int) {
        let alphaScale = CGFloat(0.28 + 0.38 * intensity)

        for i in 0..<cloudCount {
            let colorIdx = i % Atlas.holiCloudSprites.count
            let cloudLayer = makeSpriteLayer(contents: Atlas.holiCloudSprites[colorIdx], scale: 1.0)
            let baseDiameter = rand(180...340)
            cloudLayer.bounds = CGRect(x: 0, y: 0, width: baseDiameter, height: baseDiameter)
            let cx = rand(60...max(80, w - 60))
            let cy = rand(60...max(80, h - 60))
            cloudLayer.position = CGPoint(x: cx, y: cy)

            if reduceMotion {
                cloudLayer.opacity = Float(0.26 * alphaScale)
            } else {
                let life = Double(rand(10.0...16.0))
                let offset = Double(rand(0...CGFloat(life)))
                let driftX = rand(-85...85)
                let driftY = rand(-55...55)

                let posAnim = CAKeyframeAnimation(keyPath: "position")
                posAnim.values = [
                    NSValue(point: CGPoint(x: cx - driftX * 0.5, y: cy - driftY * 0.4)),
                    NSValue(point: CGPoint(x: cx, y: cy + driftY * 0.25)),
                    NSValue(point: CGPoint(x: cx + driftX * 0.5, y: cy + driftY * 0.4)),
                    NSValue(point: CGPoint(x: cx - driftX * 0.5, y: cy - driftY * 0.4)),
                ]
                posAnim.keyTimes = [0, 0.35, 0.72, 1.0]
                posAnim.duration = life
                posAnim.timeOffset = offset
                posAnim.repeatCount = .infinity
                posAnim.isRemovedOnCompletion = false
                cloudLayer.add(posAnim, forKey: "holiDrift")

                let scaleAnim = CAKeyframeAnimation(keyPath: "transform.scale")
                scaleAnim.values = [0.62, 1.05, 1.38, 0.62]
                scaleAnim.keyTimes = [0, 0.45, 0.90, 1.0]
                scaleAnim.duration = life
                scaleAnim.timeOffset = offset
                scaleAnim.repeatCount = .infinity
                scaleAnim.isRemovedOnCompletion = false
                cloudLayer.add(scaleAnim, forKey: "holiScale")

                let peak = Float(min(0.85, alphaScale))
                let opAnim = CAKeyframeAnimation(keyPath: "opacity")
                opAnim.values = [0.0, peak * 0.72, peak, peak * 0.55, 0.0]
                opAnim.keyTimes = [0, 0.22, 0.50, 0.78, 1.0]
                opAnim.duration = life
                opAnim.timeOffset = offset
                opAnim.repeatCount = .infinity
                opAnim.isRemovedOnCompletion = false
                cloudLayer.add(opAnim, forKey: "holiOpacity")
            }
            sceneLayer.addSublayer(cloudLayer)
        }

        if reduceMotion {
            let staticMotes = max(12, moteRate)
            for i in 0..<staticMotes {
                let colorIdx = i % Atlas.holiMoteSprites.count
                let mote = makeSpriteLayer(contents: Atlas.holiMoteSprites[colorIdx])
                let d = rand(4.5...9.0)
                mote.bounds = CGRect(x: 0, y: 0, width: d, height: d)
                mote.position = CGPoint(x: rand(0...w), y: rand(0...h))
                mote.opacity = Float(0.45 * alphaScale)
                sceneLayer.addSublayer(mote)
            }
        } else {
            let emitter = CAEmitterLayer()
            emitter.actions = Self.disabledLayerActions
            emitter.frame = sceneLayer.bounds
            emitter.emitterShape = .rectangle
            emitter.emitterMode = .surface
            emitter.emitterPosition = CGPoint(x: w * 0.5, y: h * 0.5)
            emitter.emitterSize = CGSize(width: w, height: h)
            emitter.beginTime = sceneLocalTime() - 10.0

            let perColorRate = Float(max(0.6, Double(moteRate) / 14.0))
            emitter.emitterCells = Atlas.holiMoteSprites.compactMap { sprite in
                guard let sprite else { return nil }
                let cell = CAEmitterCell()
                cell.contents = sprite
                cell.contentsScale = 2.0
                cell.birthRate = perColorRate
                cell.lifetime = 11.0
                cell.lifetimeRange = 4.0
                cell.velocity = 14.0
                cell.velocityRange = 10.0
                cell.emissionRange = .pi * 2.0
                cell.scale = 0.65
                cell.scaleRange = 0.45
                cell.alphaRange = 0.30
                cell.alphaSpeed = -0.045
                cell.color = AppStoreGraphics.sRGBColor(1, 1, 1, min(1.0, alphaScale * 1.15))
                return cell
            }
            sceneLayer.addSublayer(emitter)
        }
    }

    // MARK: 5. Halloween Cobwebs GPU Scene (Zero-CPU Render Server)

    private func buildCobwebsScene() {
        let surfaces = localSurfaceTargets
        let targets: [DecorationTarget]
        if surfaces.isEmpty {
            let safeInset = localVisibleFrame.insetBy(dx: 8, dy: 8)
            targets = [DecorationTarget(id: Self.screenCornerTargetID, frame: safeInset)]
        } else {
            targets = surfaces
        }

        let scale = backingScale
        let silkOpacity = Float(0.38 + 0.32 * intensity)

        for (index, target) in targets.enumerated() {
            let f = target.frame
            let host = CALayer()
            host.actions = Self.disabledLayerActions
            host.frame = sceneLayer.bounds
            if target.tiltDegrees != 0 {
                var t = CATransform3DMakeTranslation(f.midX, f.midY, 0)
                t = CATransform3DRotate(t, target.tiltDegrees * .pi / 180, 0, 0, 1)
                t = CATransform3DTranslate(t, -f.midX, -f.midY, 0)
                host.sublayerTransform = t
            }
            sceneLayer.addSublayer(host)
            if !surfaces.isEmpty { registerAnchoredHost(host, for: target) }

            let radius = AppStoreGraphics.clamp(min(f.width, f.height) * 0.34, min: 32, max: 76)
            // Derive narrow-frame corner parity from target UUID so adding/removing other photos
            // never flips an existing photo's web side.
            let uuidEven = withUnsafeBytes(of: target.id.uuid) { ($0[0] & 1) == 0 }
            let drawLeft = uuidEven || f.width >= 200
            let drawRight = !uuidEven || f.width >= 200

            let spokesPath = CGMutablePath()
            let ringsPath = CGMutablePath()
            if drawLeft {
                appendCobweb(corner: CGPoint(x: f.minX, y: f.maxY), radius: radius, isRight: false, spokes: spokesPath, rings: ringsPath)
            }
            if drawRight {
                appendCobweb(corner: CGPoint(x: f.maxX, y: f.maxY), radius: radius * 0.92, isRight: true, spokes: spokesPath, rings: ringsPath)
            }

            let spokesLayer = CAShapeLayer()
            spokesLayer.contentsScale = scale
            spokesLayer.path = spokesPath
            spokesLayer.fillColor = nil
            spokesLayer.strokeColor = Atlas.cobwebSilk
            spokesLayer.lineWidth = 0.95
            spokesLayer.lineCap = .round
            spokesLayer.opacity = silkOpacity
            host.addSublayer(spokesLayer)

            let ringsLayer = CAShapeLayer()
            ringsLayer.contentsScale = scale
            ringsLayer.path = ringsPath
            ringsLayer.fillColor = nil
            ringsLayer.strokeColor = Atlas.cobwebSilk
            ringsLayer.lineWidth = 0.78
            ringsLayer.lineCap = .round
            ringsLayer.opacity = silkOpacity
            host.addSublayer(ringsLayer)

            // Hinged spider pendulum rig (`anchorPoint = (0.5, 1.0)` at the web attachment point).
            let anchorX = drawRight ? (f.maxX - radius * 0.48) : (f.minX + radius * 0.48)
            let anchor = CGPoint(x: anchorX, y: f.maxY - radius * 0.25)
            let threadLength = AppStoreGraphics.clamp(f.height * 0.22, min: 22, max: 46)

            let rigHeight = threadLength + 12.0
            let rig = CALayer()
            rig.actions = Self.disabledLayerActions
            rig.bounds = CGRect(x: 0, y: 0, width: 28, height: rigHeight)
            rig.anchorPoint = CGPoint(x: 0.5, y: 1.0)
            rig.position = anchor

            let threadPath = CGMutablePath()
            threadPath.move(to: CGPoint(x: 14, y: rigHeight))
            threadPath.addLine(to: CGPoint(x: 14, y: 11))
            let threadLayer = CAShapeLayer()
            threadLayer.contentsScale = scale
            threadLayer.path = threadPath
            threadLayer.strokeColor = Atlas.spiderThread
            threadLayer.lineWidth = 0.8
            rig.addSublayer(threadLayer)

            let spiderLayer = makeSpriteLayer(contents: Atlas.spiderSprite)
            spiderLayer.bounds = CGRect(x: 0, y: 0, width: 24, height: 22)
            spiderLayer.position = CGPoint(x: 14, y: 10)
            rig.addSublayer(spiderLayer)

            if !reduceMotion {
                let offset = Double(index) * 0.67
                let swing = CABasicAnimation(keyPath: "transform.rotation.z")
                swing.fromValue = -0.23
                swing.toValue = 0.23
                swing.duration = 2.25 + Double(index % 3) * 0.25
                swing.autoreverses = true
                swing.repeatCount = .infinity
                swing.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                swing.timeOffset = offset
                swing.isRemovedOnCompletion = false
                rig.add(swing, forKey: "spiderSwing")

                let bob = CABasicAnimation(keyPath: "transform.scale.y")
                bob.fromValue = 0.93
                bob.toValue = 1.07
                bob.duration = 3.3 + Double(index % 4) * 0.28
                bob.autoreverses = true
                bob.repeatCount = .infinity
                bob.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                bob.timeOffset = offset * 1.2
                bob.isRemovedOnCompletion = false
                rig.add(bob, forKey: "spiderThreadDrop")
            }
            host.addSublayer(rig)
        }
    }

    private func appendCobweb(corner: CGPoint, radius: CGFloat, isRight: Bool, spokes: CGMutablePath, rings: CGMutablePath) {
        let start: CGFloat = isRight ? .pi : 0
        let step: CGFloat = (isRight ? 0.5 * .pi : -0.5 * .pi) / 5.0
        for i in 0..<6 {
            let a = start + step * CGFloat(i)
            spokes.move(to: corner)
            spokes.addLine(to: CGPoint(x: corner.x + cos(a) * radius, y: corner.y + sin(a) * radius))
        }
        for ring in 1...5 {
            let r = radius * CGFloat(ring) / 5.0
            let sagR = r * 0.80
            for i in 0..<5 {
                let a0 = start + step * CGFloat(i)
                let a1 = a0 + step
                let mid = (a0 + a1) * 0.5
                rings.move(to: CGPoint(x: corner.x + cos(a0) * r, y: corner.y + sin(a0) * r))
                rings.addQuadCurve(
                    to: CGPoint(x: corner.x + cos(a1) * r, y: corner.y + sin(a1) * r),
                    control: CGPoint(x: corner.x + cos(mid) * sagR, y: corner.y + sin(mid) * sagR)
                )
            }
        }
    }

    // MARK: 6. Spring Petals GPU Scene (Pooled Sprites + 3D Tumble)

    private func buildSpringPetalsScene(w: CGFloat, h: CGFloat, petalCount: Int) {
        let alphaScale = Float(0.66 + 0.34 * intensity)
        petals = (0..<petalCount).map { makePetal(w, h, tint: $0 % Atlas.petalSprites.count, randomY: true) }
        petalLayers = petals.map { petal in
            let layer = makeSpriteLayer(contents: Atlas.petalSprites[petal.tint])
            layer.opacity = alphaScale
            applyPetalTransform(layer, petal: petal)
            sceneLayer.addSublayer(layer)
            return layer
        }
    }

    private func makePetal(_ w: CGFloat, _ h: CGFloat, tint: Int, randomY: Bool) -> BlossomPetal {
        BlossomPetal(
            x: randomY ? rand(0...w) : rand(-w * 0.2...w),
            y: randomY ? rand(0...h) : h + rand(8...56),
            vx: rand(18...44),
            vy: rand(24...52),
            size: rand(11.0...19.0),
            angle: rand(0...(2 * .pi)),
            angVel: rand(-1.5...1.5),
            tumble: rand(0...(2 * .pi)),
            tumbleSpeed: rand(1.4...3.2),
            tint: tint
        )
    }

    private func applyPetalTransform(_ layer: CALayer, petal: BlossomPetal) {
        let box = petal.size * 1.45
        layer.bounds = CGRect(x: 0, y: 0, width: box, height: box)
        layer.position = CGPoint(x: petal.x, y: petal.y)
        let squash = max(0.32, abs(cos(petal.tumble)))
        var transform = CATransform3DMakeRotation(petal.angle, 0, 0, 1)
        transform = CATransform3DScale(transform, 1.0, squash, 1.0)
        layer.transform = transform
    }

    // MARK: 7. Autumn Leaves GPU Scene (Pooled Sprites + Per-UUID Settled Ledges)

    private func buildAutumnLeavesScene(w: CGFloat, h: CGFloat, leafCount: Int) {
        let settledHost = CALayer()
        settledHost.frame = sceneLayer.bounds
        settledHost.actions = Self.disabledLayerActions
        sceneLayer.addSublayer(settledHost)
        settledLeafHostLayer = settledHost

        syncAutumnSettledTargets()

        let alphaScale = Float(0.68 + 0.32 * intensity)
        fallingLeaves = (0..<leafCount).map { makeLeaf(w, h, color: $0 % Atlas.autumnLeafSprites.count, randomY: true) }
        fallingLeafLayers = fallingLeaves.map { leaf in
            let layer = makeSpriteLayer(contents: Atlas.autumnLeafSprites[leaf.color])
            layer.opacity = 0.92 * alphaScale
            applyLeafLayerTransform(layer, x: leaf.x, y: leaf.y, size: leaf.size, angle: leaf.angle)
            sceneLayer.addSublayer(layer)
            return layer
        }
    }

    private func makeLeaf(_ w: CGFloat, _ h: CGFloat, color: Int, randomY: Bool) -> FallingLeaf {
        FallingLeaf(
            x: rand(0...w),
            y: randomY ? rand(0...h) : h + rand(12...64),
            vx: rand(-10...22),
            vy: rand(26...56),
            size: rand(16.0...26.0),
            angle: rand(0...(2 * .pi)),
            swayPhase: rand(0...(2 * .pi)),
            swayFreq: rand(1.0...2.2),
            color: color
        )
    }

    private func applyLeafLayerTransform(_ layer: CALayer, x: CGFloat, y: CGFloat, size: CGFloat, angle: CGFloat) {
        let box = size * 1.65
        layer.bounds = CGRect(x: 0, y: 0, width: box, height: box)
        layer.position = CGPoint(x: x, y: y)
        layer.transform = CATransform3DMakeRotation(angle, 0, 0, 1)
    }

    private func appendSettledLeaf(
        to node: SettledLeafTargetNode,
        localX: CGFloat,
        localYOffset: CGFloat,
        size: CGFloat,
        angle: CGFloat,
        life: CGFloat,
        color: Int,
        alphaScale: Float
    ) {
        let layer = makeSpriteLayer(contents: Atlas.autumnLeafSprites[color % Atlas.autumnLeafSprites.count])
        layer.opacity = 0.92 * alphaScale
        applyLeafLayerTransform(layer, x: localX, y: node.target.frame.height + localYOffset, size: size, angle: angle)
        node.containerLayer.addSublayer(layer)
        node.leaves.append(SettledLeaf(
            localX: localX,
            localYOffset: localYOffset,
            size: size,
            angle: angle,
            age: 0,
            life: life,
            color: color,
            layer: layer
        ))
    }

    private func syncAutumnSettledTargets() {
        guard let host = settledLeafHostLayer else { return }
        let surfaces = localSurfaceTargets
        let liveIDs = Set(surfaces.map(\.id))

        for obsoleteID in settledLeafNodes.keys where !liveIDs.contains(obsoleteID) {
            settledLeafNodes[obsoleteID]?.containerLayer.removeFromSuperlayer()
            settledLeafNodes.removeValue(forKey: obsoleteID)
        }

        let alphaScale = Float(0.68 + 0.32 * intensity)
        for target in surfaces {
            if let existing = settledLeafNodes[target.id] {
                let oldWidth = max(1, existing.target.frame.width)
                let dx = target.frame.midX - existing.target.frame.midX
                let dy = target.frame.midY - existing.target.frame.midY
                let delta = hypot(dx, dy)
                existing.applyTargetGeometry(target)

                // On brisk movement, rustle a couple of settled leaves loose; keep the rest riding smoothly.
                if !reduceMotion && delta > 14 && existing.leaves.count > 2 {
                    let dropCount = min(2, existing.leaves.count / 3)
                    for _ in 0..<dropCount {
                        let dropped = existing.leaves.removeLast()
                        dropped.layer.removeFromSuperlayer()
                    }
                }
                let widthRatio = target.frame.width / oldWidth
                for i in existing.leaves.indices {
                    existing.leaves[i].localX = AppStoreGraphics.clamp(existing.leaves[i].localX * widthRatio, min: 6, max: max(6, target.frame.width - 6))
                    applyLeafLayerTransform(
                        existing.leaves[i].layer,
                        x: existing.leaves[i].localX,
                        y: target.frame.height + existing.leaves[i].localYOffset,
                        size: existing.leaves[i].size,
                        angle: existing.leaves[i].angle
                    )
                }
            } else {
                let node = SettledLeafTargetNode(target: target)
                host.addSublayer(node.containerLayer)
                settledLeafNodes[target.id] = node
                if reduceMotion {
                    let count = AppStoreGraphics.clamp(Int((target.frame.width / 46.0).rounded()), min: 3, max: 10)
                    for i in 0..<count {
                        let lx = 10 + max(0, target.frame.width - 20) * (CGFloat(i) + 0.5) / CGFloat(count)
                        appendSettledLeaf(
                            to: node,
                            localX: lx,
                            localYOffset: CGFloat(i % 3) * 1.5,
                            size: 10.5 + CGFloat(i % 3) * 1.8,
                            angle: CGFloat((i * 37) % 100) * 0.04 - 2.0,
                            life: 999,
                            color: i % Atlas.autumnLeafSprites.count,
                            alphaScale: alphaScale
                        )
                    }
                }
            }
        }
    }

    // MARK: 8. Monsoon Rain GPU Scene (Animated Streak Sprites + Per-UUID Clipped Glass Droplets)

    private func buildMonsoonRainScene(w: CGFloat, h: CGFloat, staticStreakCount: Int) {
        let alphaScale = CGFloat(0.55 + 0.45 * intensity)

        if reduceMotion {
            for _ in 0..<staticStreakCount {
                let streak = makeSpriteLayer(contents: Atlas.rainStreakSprite)
                let scaleFactor = rand(0.65...1.15)
                streak.bounds = CGRect(x: 0, y: 0, width: 14 * scaleFactor, height: 44 * scaleFactor)
                streak.position = CGPoint(x: rand(0...w), y: rand(0...h))
                streak.opacity = Float(rand(0.18...0.38) * alphaScale)
                sceneLayer.addSublayer(streak)
            }
        } else {
            // Each streak is a sprite with its own repeating render-server fall. A
            // CAEmitterLayer was tried first; on a real build its particles stayed in a
            // thin band beside the emitter line whatever the emission angle, so no rain
            // ever crossed the desktop. Explicit position animations fall exactly where
            // the code says, still cost no app CPU per frame, and pause with sceneLayer.
            let host = CALayer()
            host.frame = sceneLayer.bounds
            host.actions = Self.disabledLayerActions
            let widthScale = AppStoreGraphics.clamp(w / 1440.0, min: 0.5, max: 2.2)
            let streakCount = AppStoreGraphics.clamp(Int((70.0 + 80.0 * intensity) * Double(widthScale)), min: 40, max: 240)
            let slant: CGFloat = 0.23 // matches the sprite's "/" lean
            let travel = h + 140
            for index in 0..<streakCount {
                let isNear = index % 3 == 0
                let size = isNear ? rand(0.85...1.18) : rand(0.55...0.82)
                let streak = makeSpriteLayer(contents: Atlas.rainStreakSprite)
                streak.bounds = CGRect(x: 0, y: 0, width: 14 * size, height: 44 * size)
                streak.opacity = Float((isNear ? rand(0.46...0.64) : rand(0.26...0.40)) * alphaScale)
                // Start across a widened span so the leftward drift still covers the right edge.
                let startX = rand(-0.04 * w...(w + travel * slant))
                let start = CGPoint(x: startX, y: h + 70)
                let end = CGPoint(x: startX - travel * slant, y: start.y - travel)
                streak.position = start
                let fall = CABasicAnimation(keyPath: "position")
                fall.fromValue = NSValue(point: start)
                fall.toValue = NSValue(point: end)
                fall.duration = CFTimeInterval(travel / (isNear ? rand(780...920) : rand(520...640)))
                fall.repeatCount = .infinity
                // A random phase fills the screen immediately instead of starting as one row.
                fall.timeOffset = CFTimeInterval(rand(0...1)) * fall.duration
                fall.isRemovedOnCompletion = false
                streak.add(fall, forKey: "monsoonFall")
                host.addSublayer(streak)
            }
            sceneLayer.addSublayer(host)
            rainStreakHostLayer = host
        }

        let host = CALayer()
        host.frame = sceneLayer.bounds
        host.actions = Self.disabledLayerActions
        sceneLayer.addSublayer(host)
        dropletHostLayer = host

        syncMonsoonDropletTargets()
    }

    private func syncMonsoonDropletTargets() {
        guard let host = dropletHostLayer else { return }
        let surfaces = localSurfaceTargets
        let liveIDs = Set(surfaces.map(\.id))

        for obsoleteID in dropletNodes.keys where !liveIDs.contains(obsoleteID) {
            dropletNodes[obsoleteID]?.containerLayer.removeFromSuperlayer()
            dropletNodes.removeValue(forKey: obsoleteID)
        }

        let alphaScale = Float(0.62 + 0.38 * intensity)
        let baseCount = reduceMotion ? 7 : max(6, Int((12.0 * intensity).rounded()))

        for target in surfaces {
            if let existing = dropletNodes[target.id] {
                // Smoothly translate/resize/tilt this photo's clipped glass container without
                // resetting droplets on this or any other photo!
                existing.applyTargetGeometry(target)
                let maxYOffset = max(8, target.frame.height - 6)
                for i in existing.droplets.indices {
                    if existing.droplets[i].yOffset > maxYOffset {
                        existing.droplets[i].yOffset = rand(4...maxYOffset)
                    }
                    positionGlassDroplet(existing.droplets[i], inSize: target.frame.size)
                }
            } else {
                let node = DropletTargetNode(target: target)
                host.addSublayer(node.containerLayer)
                let count = AppStoreGraphics.clamp(Int(CGFloat(baseCount) * max(0.6, target.frame.width / 240.0)), min: 4, max: 22)
                var droplets: [GlassDroplet] = []
                droplets.reserveCapacity(count)
                for _ in 0..<count {
                    let trailLayer = makeSpriteLayer(contents: Atlas.rainTrailSprite)
                    trailLayer.opacity = reduceMotion ? 0 : alphaScale * 0.85
                    let beadLayer = makeSpriteLayer(contents: Atlas.rainDropletSprite)
                    beadLayer.opacity = alphaScale
                    node.containerLayer.addSublayer(trailLayer)
                    node.containerLayer.addSublayer(beadLayer)

                    let drop = GlassDroplet(
                        xFrac: rand(0.06...0.94),
                        yOffset: rand(4...max(12, target.frame.height - 8)),
                        radius: rand(2.1...4.2),
                        speed: rand(18...60),
                        phase: rand(0...(2 * .pi)),
                        trail: rand(12...34),
                        beadLayer: beadLayer,
                        trailLayer: trailLayer
                    )
                    positionGlassDroplet(drop, inSize: target.frame.size)
                    droplets.append(drop)
                }
                node.droplets = droplets
                dropletNodes[target.id] = node
            }
        }
    }

    private func positionGlassDroplet(_ drop: GlassDroplet, inSize size: CGSize) {
        let x = size.width * drop.xFrac
        let y = size.height - drop.yOffset
        let w = drop.radius * 3.1
        let h = drop.radius * 4.2
        drop.beadLayer.bounds = CGRect(x: 0, y: 0, width: w, height: h)
        drop.beadLayer.position = CGPoint(x: x, y: y)

        if !reduceMotion {
            let trailW = max(1.6, drop.radius * 0.55)
            let trailH = min(drop.trail, max(4, drop.yOffset))
            drop.trailLayer.bounds = CGRect(x: 0, y: 0, width: trailW, height: trailH)
            drop.trailLayer.position = CGPoint(x: x, y: y + drop.radius * 0.9 + trailH * 0.5)
        }
    }

    // MARK: - Layer & Math Utilities

    private func makeSpriteLayer(contents: CGImage?, scale: CGFloat = 2.0) -> CALayer {
        let layer = CALayer()
        layer.actions = Self.disabledLayerActions
        layer.contents = contents
        layer.contentsScale = scale
        layer.contentsGravity = .resize
        return layer
    }

    private static func compactInPlace<T>(_ array: inout [T], keep: (inout T) -> Bool) {
        guard !array.isEmpty else { return }
        var write = 0
        for read in array.indices where keep(&array[read]) {
            if write != read { array[write] = array[read] }
            write += 1
        }
        if write < array.count { array.removeSubrange(write..<array.count) }
    }

    private static func wrap(_ value: CGFloat, min lower: CGFloat, max upper: CGFloat) -> CGFloat {
        value < lower ? upper - 2 : (value > upper ? lower + 2 : value)
    }

    private static func makeSeed(origin: CGPoint, salt: UInt64) -> UInt64 {
        let x = UInt64(bitPattern: Int64(origin.x.rounded()))
        let y = UInt64(bitPattern: Int64(origin.y.rounded()))
        return (x &* 0x9E37_79B9_7F4A_7C15) ^ (y &* 0xBF58_476D_1CE4_E5B9) ^ (salt &* 0x94D0_49BB_1331_11EB)
    }
}
