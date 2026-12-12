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
        case .none, .stringLights, .diwaliDiyas, .holiColourDust, .halloweenCobwebs,
             .fireflies, .newYearConfetti, .christmasBaubles, .ramadanLanterns:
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
        case .diwaliDiyas, .holiColourDust, .halloweenCobwebs, .monsoonRain,
             .fireflies, .newYearConfetti, .christmasBaubles, .ramadanLanterns:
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

    /// Indices 0–2 are soft bokeh flakes for distance; 3–4 are six-armed crystals that only the
    /// nearest flakes use, so the scene reads as real snow up close without getting busy.
    static let snowflakeSprites: [CGImage?] = [
        bakeSnowflake(diameter: 12, coreStop: 0.42, haloAlpha: 0.35),
        bakeSnowflake(diameter: 18, coreStop: 0.34, haloAlpha: 0.48),
        bakeSnowflake(diameter: 26, coreStop: 0.28, haloAlpha: 0.52),
        bakeSnowCrystal(branchy: true),
        bakeSnowCrystal(branchy: false),
    ]
    static let firstCrystalSpriteIndex = 3

    private static func bakeSnowCrystal(branchy: Bool) -> CGImage? {
        bake(size: CGSize(width: 30, height: 30), scale: 3.0) { ctx in
            ctx.translateBy(x: 15, y: 15)
            if let halo = radialGradient([c(0.90, 0.95, 1.0, 0.30), c(0.90, 0.95, 1.0, 0)], locations: [0, 1]) {
                ctx.drawRadialGradient(halo, startCenter: .zero, startRadius: 0, endCenter: .zero, endRadius: 14, options: [])
            }
            ctx.setLineCap(.round)
            for pass in 0..<2 {
                ctx.setStrokeColor(pass == 0 ? c(0.70, 0.82, 1.0, 0.35) : c(1, 1, 1, 0.96))
                ctx.setLineWidth(pass == 0 ? 2.2 : 1.05)
                for arm in 0..<6 {
                    ctx.saveGState()
                    ctx.rotate(by: CGFloat(arm) * .pi / 3)
                    ctx.move(to: .zero)
                    ctx.addLine(to: CGPoint(x: 0, y: 12.2))
                    let branches: [(CGFloat, CGFloat)] = branchy ? [(4.2, 3.4), (7.4, 2.8), (10.0, 1.8)] : [(6.4, 3.6)]
                    for (y, len) in branches {
                        ctx.move(to: CGPoint(x: 0, y: y))
                        ctx.addLine(to: CGPoint(x: -len, y: y + len * 0.9))
                        ctx.move(to: CGPoint(x: 0, y: y))
                        ctx.addLine(to: CGPoint(x: len, y: y + len * 0.9))
                    }
                    ctx.strokePath()
                    ctx.restoreGState()
                }
            }
            ctx.setFillColor(c(1, 1, 1, 0.95))
            if !branchy {
                let hex = CGMutablePath()
                for i in 0..<6 {
                    let a = CGFloat(i) * .pi / 3 + .pi / 6
                    let pt = CGPoint(x: cos(a) * 3.2, y: sin(a) * 3.2)
                    if i == 0 { hex.move(to: pt) } else { hex.addLine(to: pt) }
                }
                hex.closeSubpath()
                ctx.addPath(hex)
                ctx.fillPath()
            } else {
                ctx.fillEllipse(in: CGRect(x: -1.6, y: -1.6, width: 3.2, height: 3.2))
            }
        }
    }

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

    /// C9-style glass bulb hanging below its socket, in the 14×18 sprite box the scene expects.
    private static func bulbGlassPath() -> CGPath {
        let p = CGMutablePath()
        p.move(to: CGPoint(x: 4.3, y: 12.4))
        p.addCurve(to: CGPoint(x: 7.0, y: 1.0), control1: CGPoint(x: 2.2, y: 9.6), control2: CGPoint(x: 3.0, y: 4.0))
        p.addCurve(to: CGPoint(x: 9.7, y: 12.4), control1: CGPoint(x: 11.0, y: 4.0), control2: CGPoint(x: 11.8, y: 9.6))
        p.closeSubpath()
        return p
    }

    static let bulbSocketAndBaseSprite: CGImage? = bake(size: CGSize(width: 14, height: 18), scale: 3.0) { ctx in
        ctx.addPath(bulbGlassPath())
        ctx.setFillColor(c(0.10, 0.11, 0.13, 0.82))
        ctx.fillPath()
        let cap = CGRect(x: 4.4, y: 12.0, width: 5.2, height: 4.8)
        if let g = linearGradient([c(0.06, 0.16, 0.10, 0.98), c(0.20, 0.32, 0.22, 0.98), c(0.05, 0.12, 0.08, 0.98)], locations: [0, 0.45, 1]) {
            ctx.saveGState()
            ctx.addPath(CGPath(roundedRect: cap, cornerWidth: 1.0, cornerHeight: 1.0, transform: nil))
            ctx.clip()
            ctx.drawLinearGradient(g, start: CGPoint(x: cap.minX, y: 0), end: CGPoint(x: cap.maxX, y: 0), options: [])
            ctx.restoreGState()
        }
        ctx.setStrokeColor(c(0, 0, 0, 0.35))
        ctx.setLineWidth(0.35)
        for y in [13.4, 14.8] as [CGFloat] {
            ctx.move(to: CGPoint(x: cap.minX + 0.3, y: y))
            ctx.addLine(to: CGPoint(x: cap.maxX - 0.3, y: y))
        }
        ctx.strokePath()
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
            let glass = bulbGlassPath()
            ctx.saveGState()
            ctx.addPath(glass)
            ctx.clip()
            // Lit glass: a hot near-white core falling off to saturated colour at the rim.
            if let body = radialGradient(
                [c(min(1, r * 0.5 + 0.5), min(1, g * 0.5 + 0.5), min(1, b * 0.5 + 0.5), 1.0), c(r, g, b, 0.98), c(r * 0.72, g * 0.72, b * 0.72, 0.98)],
                locations: [0, 0.48, 1]
            ) {
                ctx.drawRadialGradient(body, startCenter: CGPoint(x: 7, y: 6.6), startRadius: 0, endCenter: CGPoint(x: 7, y: 6.6), endRadius: 6.4, options: [])
            }
            ctx.restoreGState()
            ctx.setFillColor(c(1, 1, 1, 0.70))
            ctx.addPath(CGPath(ellipseIn: CGRect(x: 4.5, y: 6.4, width: 1.3, height: 4.2), transform: nil))
            ctx.fillPath()
            ctx.setFillColor(c(1, 1, 1, 0.45))
            ctx.fillEllipse(in: CGRect(x: 6.2, y: 2.4, width: 1.2, height: 1.2))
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
        // Painted dots along the belly, as on hand-decorated clay diyas.
        for i in 0..<7 {
            let t = CGFloat(i) / 6.0
            let x = cx - 7.6 + t * 15.2
            let y = by + 3.6 - 1.4 * sin(t * .pi)
            ctx.setFillColor(i % 2 == 0 ? c(1.0, 0.86, 0.42, 0.92) : c(0.98, 0.95, 0.88, 0.85))
            ctx.fillEllipse(in: CGRect(x: x - 0.55, y: y - 0.55, width: 1.1, height: 1.1))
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
        if let halo = radialGradient([c(1.0, 0.70, 0.25, 0.42), c(1.0, 0.55, 0.15, 0)], locations: [0, 1]) {
            let hc = CGPoint(x: 8, y: base.y + 7.5)
            ctx.drawRadialGradient(halo, startCenter: hc, startRadius: 0, endCenter: hc, endRadius: 8, options: [])
        }
        drawTeardrop(baseY: base.y, halfW: 5.2, height: 16.5, midRatio: 0.44, color: c(1.0, 0.48, 0.10, 0.94))
        drawTeardrop(baseY: base.y + 1.0, halfW: 3.0, height: 11.0, midRatio: 0.48, color: c(1.0, 0.88, 0.34, 0.96))
        ctx.setFillColor(c(1.0, 0.98, 0.90, 0.98))
        ctx.fillEllipse(in: CGRect(x: 6.6, y: base.y + 1.8, width: 2.8, height: 4.5))
        // The blue root of a real wick flame.
        ctx.setFillColor(c(0.42, 0.58, 1.0, 0.55))
        ctx.fillEllipse(in: CGRect(x: 6.9, y: base.y - 0.2, width: 2.2, height: 1.8))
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

    static let spiderSprite: CGImage? = bake(size: CGSize(width: 24, height: 22), scale: 3.0) { ctx in
        let cx: CGFloat = 12
        let cy: CGFloat = 10
        ctx.setStrokeColor(c(0.09, 0.08, 0.10, 0.95))
        ctx.setLineWidth(0.95)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        // Each leg rises to a knee then drops to the foot, which is what reads as "spider".
        let legs: [(hip: CGFloat, knee: CGPoint, foot: CGPoint)] = [
            (2.0, CGPoint(x: 5.4, y: 8.6), CGPoint(x: 9.8, y: 6.0)),
            (0.8, CGPoint(x: 6.4, y: 5.6), CGPoint(x: 10.6, y: 1.6)),
            (-0.6, CGPoint(x: 6.0, y: 2.0), CGPoint(x: 9.4, y: -3.2)),
            (-1.8, CGPoint(x: 4.6, y: -1.4), CGPoint(x: 6.6, y: -6.8)),
        ]
        for leg in legs {
            for sign: CGFloat in [-1, 1] {
                ctx.move(to: CGPoint(x: cx + sign * 1.4, y: cy + leg.hip))
                ctx.addLine(to: CGPoint(x: cx + sign * leg.knee.x, y: cy + leg.knee.y))
                ctx.addLine(to: CGPoint(x: cx + sign * leg.foot.x, y: cy + leg.foot.y))
            }
        }
        ctx.strokePath()
        let abdomen = CGRect(x: cx - 3.6, y: cy - 6.2, width: 7.2, height: 8.0)
        let head = CGRect(x: cx - 2.4, y: cy + 0.6, width: 4.8, height: 4.4)
        for rect in [abdomen, head] {
            ctx.saveGState()
            ctx.addEllipse(in: rect)
            ctx.clip()
            if let g = radialGradient([c(0.32, 0.30, 0.34, 1), c(0.07, 0.06, 0.08, 1)], locations: [0, 1]) {
                let hi = CGPoint(x: rect.midX - rect.width * 0.18, y: rect.midY + rect.height * 0.2)
                ctx.drawRadialGradient(g, startCenter: hi, startRadius: 0, endCenter: CGPoint(x: rect.midX, y: rect.midY), endRadius: rect.width * 0.62, options: [.drawsAfterEndLocation])
            }
            ctx.restoreGState()
        }
        ctx.setFillColor(c(1, 1, 1, 0.55))
        ctx.fillEllipse(in: CGRect(x: cx - 2.0, y: cy - 1.4, width: 1.4, height: 1.0))
    }

    // MARK: Spring Blossom Petal Sprites (Notched Cherry Petals, 4 Tints)

    /// Cherry blossom petals have a notch at the tip and blush deeper toward the base. A plain
    /// heart-ish blob read as confetti, so each tint is a base-to-tip gradient with faint veins.
    static let petalSprites: [CGImage?] = [
        bakePetal(base: c(0.95, 0.56, 0.68), tip: c(1.00, 0.90, 0.93)),
        bakePetal(base: c(0.97, 0.72, 0.80), tip: c(1.00, 0.97, 0.97)),
        bakePetal(base: c(0.90, 0.44, 0.58), tip: c(0.99, 0.80, 0.86)),
        bakePetal(base: c(0.99, 0.84, 0.88), tip: c(1.00, 1.00, 1.00)),
    ]

    private static func petalPath() -> CGPath {
        let p = CGMutablePath()
        p.move(to: CGPoint(x: 0, y: -0.90))
        p.addCurve(to: CGPoint(x: -0.56, y: 0.42), control1: CGPoint(x: -0.26, y: -0.70), control2: CGPoint(x: -0.64, y: -0.06))
        p.addCurve(to: CGPoint(x: -0.09, y: 0.88), control1: CGPoint(x: -0.48, y: 0.80), control2: CGPoint(x: -0.24, y: 0.93))
        p.addLine(to: CGPoint(x: 0, y: 0.68))
        p.addLine(to: CGPoint(x: 0.09, y: 0.88))
        p.addCurve(to: CGPoint(x: 0.56, y: 0.42), control1: CGPoint(x: 0.24, y: 0.93), control2: CGPoint(x: 0.48, y: 0.80))
        p.addCurve(to: CGPoint(x: 0, y: -0.90), control1: CGPoint(x: 0.64, y: -0.06), control2: CGPoint(x: 0.26, y: -0.70))
        p.closeSubpath()
        return p
    }

    private static func bakePetal(base: CGColor, tip: CGColor) -> CGImage? {
        bake(size: CGSize(width: 24, height: 24), scale: 3.0) { ctx in
            ctx.translateBy(x: 12, y: 12)
            ctx.scaleBy(x: 10.6, y: 10.6)
            let path = petalPath()
            ctx.saveGState()
            ctx.addPath(path)
            ctx.clip()
            if let g = linearGradient([base, tip], locations: [0, 1]) {
                ctx.drawLinearGradient(g, start: CGPoint(x: 0, y: -0.9), end: CGPoint(x: 0, y: 0.9), options: [])
            }
            // A soft inner sheen keeps petals luminous against dark wallpapers.
            if let sheen = radialGradient([c(1, 1, 1, 0.38), c(1, 1, 1, 0)], locations: [0, 1]) {
                ctx.drawRadialGradient(sheen, startCenter: CGPoint(x: -0.16, y: 0.30), startRadius: 0, endCenter: CGPoint(x: -0.16, y: 0.30), endRadius: 0.55, options: [])
            }
            ctx.setStrokeColor(c(0.86, 0.46, 0.58, 0.22))
            ctx.setLineWidth(0.035)
            ctx.setLineCap(.round)
            for (dx, top) in [(-0.26, 0.56), (0.0, 0.60), (0.26, 0.56)] as [(CGFloat, CGFloat)] {
                ctx.move(to: CGPoint(x: 0, y: -0.78))
                ctx.addQuadCurve(to: CGPoint(x: dx, y: top), control: CGPoint(x: dx * 0.4, y: -0.05))
            }
            ctx.strokePath()
            ctx.restoreGState()
            ctx.addPath(path)
            ctx.setStrokeColor(c(0.82, 0.42, 0.55, 0.26))
            ctx.setLineWidth(0.045)
            ctx.strokePath()
        }
    }

    // MARK: Autumn Leaf Sprites (Maple, Oak and Aspen with Gradient, Veins and Stem)

    private enum LeafShape { case maple, oak, aspen }

    /// Real leaf silhouettes in six autumn colourings. The earlier single rounded diamond read
    /// as a generic sticker; shape variety is what makes a falling-leaf scene feel natural.
    static let autumnLeafSprites: [CGImage?] = [
        bakeAutumnLeaf(.maple, center: c(0.94, 0.38, 0.15), edge: c(0.62, 0.10, 0.08)),
        bakeAutumnLeaf(.maple, center: c(0.99, 0.66, 0.20), edge: c(0.84, 0.32, 0.08)),
        bakeAutumnLeaf(.oak, center: c(0.88, 0.52, 0.22), edge: c(0.56, 0.27, 0.10)),
        bakeAutumnLeaf(.aspen, center: c(1.00, 0.86, 0.36), edge: c(0.88, 0.60, 0.12)),
        bakeAutumnLeaf(.maple, center: c(1.00, 0.82, 0.32), edge: c(0.86, 0.48, 0.10)),
        bakeAutumnLeaf(.oak, center: c(0.74, 0.30, 0.14), edge: c(0.46, 0.14, 0.08)),
    ]

    private static func leafPath(_ shape: LeafShape) -> CGPath {
        let p = CGMutablePath()
        switch shape {
        case .maple:
            // Hand-placed sugar-maple outline: broad lobes with toothed shoulders and rounded
            // sinuses. A smooth polar curve read as a starfish at falling-leaf sizes.
            let half: [CGPoint] = [
                CGPoint(x: 0.00, y: 1.00), CGPoint(x: 0.11, y: 0.76), CGPoint(x: 0.25, y: 0.84),
                CGPoint(x: 0.22, y: 0.56), CGPoint(x: 0.17, y: 0.38), CGPoint(x: 0.42, y: 0.48),
                CGPoint(x: 0.52, y: 0.66), CGPoint(x: 0.61, y: 0.52), CGPoint(x: 0.95, y: 0.58),
                CGPoint(x: 0.76, y: 0.34), CGPoint(x: 0.84, y: 0.18), CGPoint(x: 0.58, y: 0.15),
                CGPoint(x: 0.42, y: 0.03), CGPoint(x: 0.57, y: -0.12), CGPoint(x: 0.64, y: -0.30),
                CGPoint(x: 0.38, y: -0.22), CGPoint(x: 0.22, y: -0.30), CGPoint(x: 0.07, y: -0.42),
            ]
            let outline = half + [CGPoint(x: 0, y: -0.47)] + half.dropFirst().reversed().map { CGPoint(x: -$0.x, y: $0.y) }
            // Rounded sinuses (inner points) and sharp tips: midpoint quad curves through every vertex.
            let n = outline.count
            func mid(_ a: CGPoint, _ b: CGPoint) -> CGPoint { CGPoint(x: (a.x + b.x) * 0.5, y: (a.y + b.y) * 0.5) }
            p.move(to: mid(outline[n - 1], outline[0]))
            for i in 0..<n {
                let current = outline[i]
                let next = outline[(i + 1) % n]
                let isTip = hypot(current.x, current.y - 0.2) > 0.62
                if isTip {
                    p.addLine(to: current)
                    p.addLine(to: mid(current, next))
                } else {
                    p.addQuadCurve(to: mid(current, next), control: current)
                }
            }
        case .oak:
            let steps = 220
            for i in 0...steps {
                let t = CGFloat(i) / CGFloat(steps)
                let theta = -CGFloat.pi / 2 + 0.10 + t * (2 * .pi - 0.20)
                let a = theta - .pi / 2
                let r = 0.62 + 0.20 * pow(abs(cos(4.5 * a)), 0.7)
                let point = CGPoint(x: cos(theta) * r * 0.62, y: sin(theta) * r + 0.08)
                if i == 0 { p.move(to: point) } else { p.addLine(to: point) }
            }
            p.addLine(to: CGPoint(x: 0, y: -0.50))
        case .aspen:
            p.move(to: CGPoint(x: 0, y: 0.96))
            p.addCurve(to: CGPoint(x: 0, y: -0.66), control1: CGPoint(x: 0.82, y: 0.52), control2: CGPoint(x: 0.70, y: -0.70))
            p.addCurve(to: CGPoint(x: 0, y: 0.96), control1: CGPoint(x: -0.70, y: -0.70), control2: CGPoint(x: -0.82, y: 0.52))
        }
        p.closeSubpath()
        return p
    }

    private static func bakeAutumnLeaf(_ shape: LeafShape, center: CGColor, edge: CGColor) -> CGImage? {
        bake(size: CGSize(width: 40, height: 40), scale: 3.0) { ctx in
            let path = leafPath(shape)
            let k: CGFloat = 17.0
            // Soft contact shadow, baked so falling and settled leaves both get depth for free.
            ctx.saveGState()
            ctx.translateBy(x: 20.8, y: 19.0)
            ctx.scaleBy(x: k, y: k)
            ctx.addPath(path)
            ctx.setFillColor(c(0, 0, 0, 0.18))
            ctx.fillPath()
            ctx.restoreGState()

            ctx.translateBy(x: 20, y: 20)
            ctx.scaleBy(x: k, y: k)
            ctx.setStrokeColor(c(0.36, 0.20, 0.10, 0.85))
            ctx.setLineWidth(0.06)
            ctx.setLineCap(.round)
            ctx.move(to: CGPoint(x: 0, y: -0.48))
            ctx.addQuadCurve(to: CGPoint(x: 0.05, y: -1.08), control: CGPoint(x: -0.04, y: -0.80))
            ctx.strokePath()

            ctx.saveGState()
            ctx.addPath(path)
            ctx.clip()
            if let g = radialGradient([center, edge], locations: [0.15, 1]) {
                ctx.drawRadialGradient(g, startCenter: CGPoint(x: -0.10, y: 0.18), startRadius: 0, endCenter: CGPoint(x: 0, y: 0.10), endRadius: 1.0, options: [])
            }
            if let sheen = linearGradient([c(1, 1, 1, 0.16), c(1, 1, 1, 0)], locations: [0, 1]) {
                ctx.drawLinearGradient(sheen, start: CGPoint(x: -0.6, y: 0.7), end: CGPoint(x: 0.3, y: -0.2), options: [])
            }
            ctx.setStrokeColor(c(1.0, 0.92, 0.72, 0.38))
            ctx.setLineWidth(0.032)
            ctx.setLineCap(.round)
            switch shape {
            case .maple:
                // Palmate veins run from the stalk to each lobe tip.
                for tip in [CGPoint(x: 0, y: 0.90), CGPoint(x: 0.84, y: 0.53), CGPoint(x: -0.84, y: 0.53),
                            CGPoint(x: 0.56, y: -0.24), CGPoint(x: -0.56, y: -0.24)] {
                    ctx.move(to: CGPoint(x: 0, y: -0.40))
                    ctx.addQuadCurve(to: tip, control: CGPoint(x: tip.x * 0.35, y: tip.y * 0.55 - 0.08))
                }
            case .oak, .aspen:
                ctx.move(to: CGPoint(x: 0, y: -0.52))
                ctx.addLine(to: CGPoint(x: 0, y: 0.86))
                for i in 0..<4 {
                    let y = -0.30 + CGFloat(i) * 0.30
                    let reach: CGFloat = shape == .oak ? 0.40 : 0.46 - CGFloat(i) * 0.06
                    ctx.move(to: CGPoint(x: 0, y: y))
                    ctx.addLine(to: CGPoint(x: -reach, y: y + 0.20))
                    ctx.move(to: CGPoint(x: 0, y: y))
                    ctx.addLine(to: CGPoint(x: reach, y: y + 0.20))
                }
            }
            ctx.strokePath()
            ctx.restoreGState()
            ctx.addPath(path)
            ctx.setStrokeColor(c(0.30, 0.10, 0.04, 0.30))
            ctx.setLineWidth(0.04)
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
    // MARK: Firefly Sprite (Warm Yellow-Green Glow with a Bright Core)

    static let fireflyGlowSprite: CGImage? = bake(size: CGSize(width: 40, height: 40), scale: 2.0) { ctx in
        let center = CGPoint(x: 20, y: 20)
        if let g = radialGradient(
            [c(1.0, 1.0, 0.86, 1.0), c(0.93, 1.0, 0.46, 0.95), c(0.78, 0.96, 0.26, 0.52), c(0.64, 0.88, 0.18, 0.18), c(0.55, 0.80, 0.12, 0)],
            locations: [0, 0.09, 0.24, 0.52, 1]
        ) {
            ctx.drawRadialGradient(g, startCenter: center, startRadius: 0, endCenter: center, endRadius: 20, options: [])
        }
    }

    // MARK: New Year Confetti Sprites (Metallic Strips, Curls and Sequins)

    enum ConfettiShape: CaseIterable { case strip, curl, sequin }

    /// Metallics first so most pieces read as gold, silver and champagne; a few deep colours
    /// keep the fall from looking monochrome.
    private static let confettiColors: [(base: CGColor, shine: CGColor)] = [
        (c(0.86, 0.66, 0.24), c(1.00, 0.92, 0.62)),
        (c(0.70, 0.72, 0.76), c(0.98, 0.99, 1.00)),
        (c(0.84, 0.56, 0.52), c(1.00, 0.86, 0.80)),
        (c(0.92, 0.82, 0.62), c(1.00, 0.97, 0.88)),
        (c(0.12, 0.30, 0.62), c(0.46, 0.66, 0.98)),
        (c(0.66, 0.12, 0.34), c(0.98, 0.48, 0.66)),
        (c(0.08, 0.48, 0.42), c(0.42, 0.88, 0.76)),
    ]

    static let confettiSprites: [ConfettiShape: [CGImage?]] = Dictionary(uniqueKeysWithValues: ConfettiShape.allCases.map { shape in
        (shape, confettiColors.map { bakeConfetti(shape, base: $0.base, shine: $0.shine) })
    })
    static var confettiColorCount: Int { confettiColors.count }

    private static func bakeConfetti(_ shape: ConfettiShape, base: CGColor, shine: CGColor) -> CGImage? {
        let size: CGSize
        switch shape {
        case .strip: size = CGSize(width: 12, height: 6)
        case .curl: size = CGSize(width: 8, height: 20)
        case .sequin: size = CGSize(width: 8, height: 8)
        }
        return bake(size: size, scale: 3.0) { ctx in
            let rect = CGRect(origin: .zero, size: size)
            let path = CGMutablePath()
            switch shape {
            case .strip:
                path.addRoundedRect(in: rect.insetBy(dx: 0.6, dy: 0.6), cornerWidth: 0.8, cornerHeight: 0.8)
            case .curl:
                // A short paper serpentine: a thick wave rather than a flat bar.
                let stroke = CGMutablePath()
                stroke.move(to: CGPoint(x: 4, y: 1.6))
                stroke.addCurve(to: CGPoint(x: 4, y: 10), control1: CGPoint(x: 7.4, y: 3.6), control2: CGPoint(x: 0.6, y: 7.6))
                stroke.addCurve(to: CGPoint(x: 4, y: 18.4), control1: CGPoint(x: 7.4, y: 12.4), control2: CGPoint(x: 0.6, y: 16.4))
                path.addPath(stroke.copy(strokingWithWidth: 2.4, lineCap: .round, lineJoin: .round, miterLimit: 2))
            case .sequin:
                path.addEllipse(in: rect.insetBy(dx: 0.8, dy: 0.8))
            }
            ctx.addPath(path)
            ctx.clip()
            // A diagonal light band is what makes flat colour read as foil.
            if let foil = linearGradient([base, shine, base, base.copy(alpha: 1) ?? base], locations: [0, 0.42, 0.62, 1]) {
                ctx.drawLinearGradient(foil, start: .zero, end: CGPoint(x: size.width, y: size.height), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
            }
            if shape == .sequin {
                ctx.setFillColor(c(1, 1, 1, 0.55))
                ctx.fillEllipse(in: CGRect(x: 2.0, y: 4.2, width: 2.0, height: 1.6))
            }
        }
    }

    // MARK: Christmas Bauble Sprites (Glass Spheres and Finials with Metal Caps)

    enum BaubleStyle { case plain, banded, frosted, finial }

    struct BaubleSprite {
        let image: CGImage?
        /// Sprite size in points; the hanging ring sits at the top centre.
        let size: CGSize
    }

    static let baubleSprites: [BaubleSprite] = [
        bakeBauble(.plain, glass: c(0.74, 0.06, 0.10), rim: c(0.32, 0.01, 0.04), metal: .gold),
        bakeBauble(.banded, glass: c(0.05, 0.40, 0.24), rim: c(0.01, 0.14, 0.08), metal: .gold),
        bakeBauble(.frosted, glass: c(0.86, 0.66, 0.26), rim: c(0.48, 0.30, 0.06), metal: .gold),
        bakeBauble(.finial, glass: c(0.10, 0.20, 0.52), rim: c(0.02, 0.05, 0.20), metal: .silver),
        bakeBauble(.banded, glass: c(0.80, 0.82, 0.88), rim: c(0.40, 0.42, 0.50), metal: .silver),
        bakeBauble(.plain, glass: c(0.46, 0.08, 0.30), rim: c(0.18, 0.02, 0.10), metal: .gold),
        bakeBauble(.finial, glass: c(0.78, 0.08, 0.12), rim: c(0.30, 0.01, 0.04), metal: .gold),
    ]

    enum MetalFinish { case gold, silver, brass }

    private static func metalGradient(_ finish: MetalFinish) -> CGGradient? {
        switch finish {
        case .gold:
            return linearGradient([c(0.62, 0.44, 0.12), c(1.0, 0.90, 0.56), c(0.78, 0.58, 0.18), c(0.52, 0.36, 0.10)], locations: [0, 0.35, 0.65, 1])
        case .silver:
            return linearGradient([c(0.52, 0.54, 0.58), c(0.98, 0.98, 1.0), c(0.70, 0.72, 0.76), c(0.44, 0.46, 0.50)], locations: [0, 0.35, 0.65, 1])
        case .brass:
            return linearGradient([c(0.44, 0.28, 0.08), c(0.94, 0.76, 0.36), c(0.66, 0.46, 0.14), c(0.36, 0.22, 0.06)], locations: [0, 0.35, 0.65, 1])
        }
    }

    private static func bakeBauble(_ style: BaubleStyle, glass: CGColor, rim: CGColor, metal: MetalFinish) -> BaubleSprite {
        let size = style == .finial ? CGSize(width: 30, height: 46) : CGSize(width: 32, height: 40)
        let image = bake(size: size, scale: 3.0) { ctx in
            let cx = size.width / 2
            // Glass body.
            let body = CGMutablePath()
            let ball: CGRect
            if style == .finial {
                ball = CGRect(x: cx - 13, y: 14, width: 26, height: 24)
                body.move(to: CGPoint(x: cx, y: 1.0))
                body.addCurve(to: CGPoint(x: cx + 13, y: 26), control1: CGPoint(x: cx + 2, y: 9), control2: CGPoint(x: cx + 13, y: 15))
                body.addCurve(to: CGPoint(x: cx, y: 38.5), control1: CGPoint(x: cx + 13, y: 33), control2: CGPoint(x: cx + 7, y: 38.5))
                body.addCurve(to: CGPoint(x: cx - 13, y: 26), control1: CGPoint(x: cx - 7, y: 38.5), control2: CGPoint(x: cx - 13, y: 33))
                body.addCurve(to: CGPoint(x: cx, y: 1.0), control1: CGPoint(x: cx - 13, y: 15), control2: CGPoint(x: cx - 2, y: 9))
                body.closeSubpath()
            } else {
                ball = CGRect(x: cx - 14.5, y: 1.0, width: 29, height: 29)
                body.addEllipse(in: ball)
            }
            ctx.saveGState()
            ctx.addPath(body)
            ctx.clip()
            let light = CGPoint(x: ball.minX + ball.width * 0.34, y: ball.minY + ball.height * 0.68)
            if let g = radialGradient([glass.copy(alpha: 1).map { mix($0, c(1, 1, 1), 0.38) } ?? glass, glass, rim], locations: [0, 0.42, 1]) {
                ctx.drawRadialGradient(g, startCenter: light, startRadius: 0, endCenter: CGPoint(x: ball.midX, y: ball.midY), endRadius: ball.width * 0.62, options: [.drawsAfterEndLocation])
            }
            switch style {
            case .banded:
                let bandY = ball.midY - 1.5
                if let m = metalGradient(metal) {
                    ctx.saveGState()
                    ctx.clip(to: CGRect(x: 0, y: bandY - 2.4, width: size.width, height: 4.8))
                    ctx.drawLinearGradient(m, start: CGPoint(x: 0, y: bandY - 2.4), end: CGPoint(x: 0, y: bandY + 2.4), options: [])
                    ctx.restoreGState()
                }
                ctx.setFillColor(c(1, 1, 1, 0.85))
                for i in 0..<5 {
                    let x = ball.minX + 4 + CGFloat(i) * (ball.width - 8) / 4
                    ctx.fillEllipse(in: CGRect(x: x - 0.7, y: bandY - 0.7, width: 1.4, height: 1.4))
                }
            case .frosted:
                // Glitter-frosted lower half.
                ctx.setFillColor(c(1, 1, 1, 0.20))
                ctx.fill(CGRect(x: 0, y: 0, width: size.width, height: ball.midY - 2))
                var seed: UInt32 = 7
                for _ in 0..<46 {
                    seed = seed &* 1_103_515_245 &+ 12_345
                    let x = ball.minX + CGFloat(seed % 290) / 10
                    seed = seed &* 1_103_515_245 &+ 12_345
                    let y = ball.minY + CGFloat(seed % 130) / 10
                    ctx.setFillColor(c(1, 1, 1, 0.55 + CGFloat(seed % 40) / 100))
                    ctx.fillEllipse(in: CGRect(x: x, y: y, width: 0.9, height: 0.9))
                }
            case .finial:
                ctx.setStrokeColor(c(1, 1, 1, 0.30))
                ctx.setLineWidth(0.8)
                for dx in [-6.0, 0.0, 6.0] as [CGFloat] {
                    ctx.move(to: CGPoint(x: cx + dx * 0.25, y: 2))
                    ctx.addQuadCurve(to: CGPoint(x: cx + dx * 0.4, y: 37), control: CGPoint(x: cx + dx * 1.9, y: 22))
                }
                ctx.strokePath()
            case .plain:
                break
            }
            // Window reflection and rim light sell the glass.
            ctx.setFillColor(c(1, 1, 1, 0.78))
            ctx.addEllipse(in: CGRect(x: light.x - 3.6, y: light.y - 2.0, width: 5.2, height: 7.2))
            ctx.fillPath()
            ctx.setFillColor(c(1, 1, 1, 0.95))
            ctx.fillEllipse(in: CGRect(x: light.x - 2.0, y: light.y + 1.6, width: 1.8, height: 1.8))
            ctx.setStrokeColor(c(1, 1, 1, 0.22))
            ctx.setLineWidth(1.0)
            ctx.addArc(center: CGPoint(x: ball.midX, y: ball.midY), radius: ball.width * 0.5 - 1.6, startAngle: -1.2, endAngle: -0.1, clockwise: false)
            ctx.strokePath()
            ctx.restoreGState()

            // Crimped metal cap and hanging loop.
            let capTop = size.height - 3.5
            let capRect = CGRect(x: cx - 4, y: capTop - 5, width: 8, height: 5)
            let capBottom = style == .finial ? CGFloat(36.5) : ball.maxY - 1.5
            let cap = CGRect(x: capRect.minX, y: capBottom, width: capRect.width, height: capTop - capBottom)
            if let m = metalGradient(metal) {
                ctx.saveGState()
                ctx.addPath(CGPath(roundedRect: cap, cornerWidth: 1.2, cornerHeight: 1.2, transform: nil))
                ctx.clip()
                ctx.drawLinearGradient(m, start: CGPoint(x: cap.minX, y: 0), end: CGPoint(x: cap.maxX, y: 0), options: [])
                ctx.restoreGState()
            }
            ctx.setStrokeColor(c(0, 0, 0, 0.22))
            ctx.setLineWidth(0.4)
            for i in 1..<4 {
                let x = cap.minX + CGFloat(i) * cap.width / 4
                ctx.move(to: CGPoint(x: x, y: cap.minY + 0.4))
                ctx.addLine(to: CGPoint(x: x, y: cap.maxY - 0.4))
            }
            ctx.strokePath()
            ctx.setStrokeColor(metal == .silver ? c(0.82, 0.84, 0.88) : c(0.90, 0.74, 0.36))
            ctx.setLineWidth(0.9)
            ctx.strokeEllipse(in: CGRect(x: cx - 1.8, y: capTop - 0.4, width: 3.6, height: 3.4))
        }
        return BaubleSprite(image: image, size: size)
    }

    private static func mix(_ a: CGColor, _ b: CGColor, _ t: CGFloat) -> CGColor {
        let ac = a.converted(to: AppStoreGraphics.sRGBColorSpace, intent: .defaultIntent, options: nil)?.components ?? [0, 0, 0, 1]
        let bc = b.converted(to: AppStoreGraphics.sRGBColorSpace, intent: .defaultIntent, options: nil)?.components ?? [0, 0, 0, 1]
        guard ac.count >= 3, bc.count >= 3 else { return a }
        return c(ac[0] + (bc[0] - ac[0]) * t, ac[1] + (bc[1] - ac[1]) * t, ac[2] + (bc[2] - ac[2]) * t)
    }

    /// Four-point star used as the glint that flashes across a bauble.
    static let glintSprite: CGImage? = bake(size: CGSize(width: 14, height: 14), scale: 3.0) { ctx in
        let center = CGPoint(x: 7, y: 7)
        if let g = radialGradient([c(1, 1, 1, 0.9), c(1, 1, 1, 0)], locations: [0, 1]) {
            ctx.drawRadialGradient(g, startCenter: center, startRadius: 0, endCenter: center, endRadius: 3.4, options: [])
        }
        let star = CGMutablePath()
        for i in 0..<8 {
            let angle = CGFloat(i) * .pi / 4 + .pi / 2
            let r: CGFloat = i % 2 == 0 ? 6.8 : 1.0
            let point = CGPoint(x: center.x + cos(angle) * r, y: center.y + sin(angle) * r)
            if i == 0 { star.move(to: point) } else { star.addLine(to: point) }
        }
        star.closeSubpath()
        ctx.addPath(star)
        ctx.setFillColor(c(1, 1, 1, 0.95))
        ctx.fillPath()
    }

    /// A small satin bow where each ribbon is tied to the frame.
    static let ribbonBowSprite: CGImage? = bake(size: CGSize(width: 18, height: 12), scale: 3.0) { ctx in
        let red = c(0.78, 0.08, 0.12)
        let dark = c(0.46, 0.02, 0.06)
        for side in [-1.0, 1.0] as [CGFloat] {
            let loop = CGMutablePath()
            loop.move(to: CGPoint(x: 9, y: 6.5))
            loop.addCurve(to: CGPoint(x: 9 + side * 8.2, y: 9.8), control1: CGPoint(x: 9 + side * 3, y: 12), control2: CGPoint(x: 9 + side * 8.6, y: 12.2))
            loop.addCurve(to: CGPoint(x: 9, y: 6.5), control1: CGPoint(x: 9 + side * 8, y: 5.4), control2: CGPoint(x: 9 + side * 3, y: 5.2))
            ctx.addPath(loop)
            ctx.setFillColor(red)
            ctx.fillPath()
            let tail = CGMutablePath()
            tail.move(to: CGPoint(x: 9, y: 6))
            tail.addLine(to: CGPoint(x: 9 + side * 4.6, y: 0.6))
            tail.addLine(to: CGPoint(x: 9 + side * 2.6, y: 0.4))
            tail.closeSubpath()
            ctx.addPath(tail)
            ctx.setFillColor(dark)
            ctx.fillPath()
        }
        ctx.setFillColor(c(0.95, 0.30, 0.32, 0.55))
        ctx.fillEllipse(in: CGRect(x: 3.4, y: 8.6, width: 3.4, height: 1.4))
        ctx.fillEllipse(in: CGRect(x: 11.2, y: 8.6, width: 3.4, height: 1.4))
        ctx.setFillColor(dark)
        ctx.fill(CGRect(x: 7.6, y: 5.0, width: 2.8, height: 3.4))
    }

    // MARK: Ramadan Lantern Sprites (Fanoos with Lit Glass, Crescent Moons and Stars)

    struct LanternSprite {
        let image: CGImage?
        let glow: CGImage?
        let size: CGSize
    }

    static let lanternSprites: [LanternSprite] = [
        bakeLantern(glass: c(1.00, 0.72, 0.30), deep: c(0.86, 0.36, 0.08), tall: true),
        bakeLantern(glass: c(0.40, 0.86, 0.74), deep: c(0.06, 0.46, 0.42), tall: false),
        bakeLantern(glass: c(1.00, 0.56, 0.46), deep: c(0.74, 0.16, 0.22), tall: true),
        bakeLantern(glass: c(0.56, 0.70, 1.00), deep: c(0.16, 0.26, 0.70), tall: false),
    ]

    private static func bakeLantern(glass: CGColor, deep: CGColor, tall: Bool) -> LanternSprite {
        let size = tall ? CGSize(width: 30, height: 60) : CGSize(width: 30, height: 52)
        let image = bake(size: size, scale: 3.0) { ctx in
            let cx = size.width / 2
            let bodyTop = size.height - (tall ? 20 : 17)
            let bodyBottom: CGFloat = tall ? 12 : 11
            let halfTop: CGFloat = 8.5
            let halfBelly: CGFloat = 11.5
            let halfBottom: CGFloat = 7.0
            let bellyY = bodyBottom + (bodyTop - bodyBottom) * 0.42

            // Lit glass: a hexagonal fanoos seen face-on, glowing hottest at the flame.
            let glassPath = CGMutablePath()
            glassPath.move(to: CGPoint(x: cx - halfTop, y: bodyTop))
            glassPath.addLine(to: CGPoint(x: cx + halfTop, y: bodyTop))
            glassPath.addLine(to: CGPoint(x: cx + halfBelly, y: bellyY))
            glassPath.addLine(to: CGPoint(x: cx + halfBottom, y: bodyBottom))
            glassPath.addLine(to: CGPoint(x: cx - halfBottom, y: bodyBottom))
            glassPath.addLine(to: CGPoint(x: cx - halfBelly, y: bellyY))
            glassPath.closeSubpath()
            ctx.saveGState()
            ctx.addPath(glassPath)
            ctx.clip()
            let flame = CGPoint(x: cx, y: bellyY - 1)
            if let g = radialGradient([c(1, 0.98, 0.86), glass, deep], locations: [0, 0.34, 1]) {
                ctx.drawRadialGradient(g, startCenter: flame, startRadius: 0, endCenter: flame, endRadius: 15, options: [.drawsAfterEndLocation])
            }
            // Pierced-brass arches on each pane.
            ctx.setStrokeColor(c(0.30, 0.18, 0.06, 0.78))
            ctx.setLineWidth(0.9)
            for paneX in [cx - 6.2, cx, cx + 6.2] {
                let archTop = bodyTop - 4.5
                ctx.move(to: CGPoint(x: paneX - 2.2, y: bodyBottom + 3))
                ctx.addLine(to: CGPoint(x: paneX - 2.2, y: archTop - 3))
                ctx.addQuadCurve(to: CGPoint(x: paneX + 2.2, y: archTop - 3), control: CGPoint(x: paneX, y: archTop + 1.5))
                ctx.addLine(to: CGPoint(x: paneX + 2.2, y: bodyBottom + 3))
            }
            ctx.strokePath()
            ctx.restoreGState()

            // Brass frame: ribs between panes and the outline.
            ctx.setStrokeColor(c(0.46, 0.30, 0.08))
            ctx.setLineWidth(1.3)
            ctx.addPath(glassPath)
            ctx.strokePath()
            ctx.setLineWidth(1.0)
            for side in [-1.0, 1.0] as [CGFloat] {
                ctx.move(to: CGPoint(x: cx + side * 3.1, y: bodyTop))
                ctx.addLine(to: CGPoint(x: cx + side * 3.4, y: bellyY))
                ctx.addLine(to: CGPoint(x: cx + side * 2.6, y: bodyBottom))
            }
            ctx.strokePath()

            // Domed cap, finial and ring.
            let dome = CGMutablePath()
            dome.move(to: CGPoint(x: cx - halfTop - 2.4, y: bodyTop - 0.5))
            dome.addLine(to: CGPoint(x: cx + halfTop + 2.4, y: bodyTop - 0.5))
            dome.addLine(to: CGPoint(x: cx + halfTop + 1.4, y: bodyTop + 2))
            dome.addQuadCurve(to: CGPoint(x: cx, y: bodyTop + (tall ? 12 : 10)), control: CGPoint(x: cx + halfTop, y: bodyTop + (tall ? 9 : 8)))
            dome.addQuadCurve(to: CGPoint(x: cx - halfTop - 1.4, y: bodyTop + 2), control: CGPoint(x: cx - halfTop, y: bodyTop + (tall ? 9 : 8)))
            dome.closeSubpath()
            // Base cone and drop.
            let base = CGMutablePath()
            base.move(to: CGPoint(x: cx - halfBottom - 1.6, y: bodyBottom + 0.5))
            base.addLine(to: CGPoint(x: cx + halfBottom + 1.6, y: bodyBottom + 0.5))
            base.addQuadCurve(to: CGPoint(x: cx, y: 3.2), control: CGPoint(x: cx + 3, y: bodyBottom - 4))
            base.addQuadCurve(to: CGPoint(x: cx - halfBottom - 1.6, y: bodyBottom + 0.5), control: CGPoint(x: cx - 3, y: bodyBottom - 4))
            base.closeSubpath()
            if let m = metalGradient(.brass) {
                for part in [dome, base] as [CGPath] {
                    ctx.saveGState()
                    ctx.addPath(part)
                    ctx.clip()
                    ctx.drawLinearGradient(m, start: CGPoint(x: cx - 12, y: 0), end: CGPoint(x: cx + 12, y: 0), options: [])
                    ctx.restoreGState()
                }
            }
            ctx.setFillColor(c(0.86, 0.66, 0.30))
            ctx.fillEllipse(in: CGRect(x: cx - 1.3, y: 1.0, width: 2.6, height: 2.6))
            let spireBase = bodyTop + (tall ? 11.5 : 9.5)
            ctx.setStrokeColor(c(0.78, 0.58, 0.22))
            ctx.setLineWidth(1.1)
            ctx.move(to: CGPoint(x: cx, y: spireBase))
            ctx.addLine(to: CGPoint(x: cx, y: size.height - 4.4))
            ctx.strokePath()
            ctx.setLineWidth(1.0)
            ctx.strokeEllipse(in: CGRect(x: cx - 2, y: size.height - 4.6, width: 4, height: 4))
        }
        let glow = bake(size: CGSize(width: 64, height: 64), scale: 1.5) { ctx in
            let center = CGPoint(x: 32, y: 32)
            if let g = radialGradient([glass.copy(alpha: 0.55) ?? glass, glass.copy(alpha: 0.16) ?? glass, glass.copy(alpha: 0) ?? glass], locations: [0, 0.45, 1]) {
                ctx.drawRadialGradient(g, startCenter: center, startRadius: 0, endCenter: center, endRadius: 32, options: [])
            }
        }
        return LanternSprite(image: image, glow: glow, size: size)
    }

    static let crescentSprite: CGImage? = bake(size: CGSize(width: 30, height: 34), scale: 3.0) { ctx in
        let moon = CGMutablePath()
        moon.addEllipse(in: CGRect(x: 2, y: 2, width: 26, height: 26))
        let bite = CGPath(ellipseIn: CGRect(x: 9.5, y: 6.5, width: 22, height: 22), transform: nil)
        ctx.saveGState()
        ctx.addPath(moon)
        ctx.addPath(bite)
        ctx.clip(using: .evenOdd)
        ctx.addPath(moon)
        ctx.clip()
        if let m = linearGradient([c(0.98, 0.84, 0.44), c(1.0, 0.95, 0.72), c(0.82, 0.60, 0.18)], locations: [0, 0.4, 1]) {
            ctx.drawLinearGradient(m, start: CGPoint(x: 2, y: 28), end: CGPoint(x: 24, y: 2), options: [])
        }
        ctx.restoreGState()
        // Small hanging ring at the upper horn so the crescent dangles naturally.
        ctx.setStrokeColor(c(0.86, 0.68, 0.30))
        ctx.setLineWidth(1.0)
        ctx.strokeEllipse(in: CGRect(x: 13, y: 29, width: 4, height: 4))
    }

    static let hangingStarSprite: CGImage? = bake(size: CGSize(width: 18, height: 20), scale: 3.0) { ctx in
        let center = CGPoint(x: 9, y: 9)
        let star = CGMutablePath()
        for i in 0..<10 {
            let angle = CGFloat(i) * .pi / 5 + .pi / 2
            let r: CGFloat = i % 2 == 0 ? 8 : 3.4
            let point = CGPoint(x: center.x + cos(angle) * r, y: center.y + sin(angle) * r)
            if i == 0 { star.move(to: point) } else { star.addLine(to: point) }
        }
        star.closeSubpath()
        ctx.saveGState()
        ctx.addPath(star)
        ctx.clip()
        if let m = linearGradient([c(1.0, 0.94, 0.66), c(0.88, 0.66, 0.22)], locations: [0, 1]) {
            ctx.drawLinearGradient(m, start: CGPoint(x: 3, y: 17), end: CGPoint(x: 15, y: 1), options: [])
        }
        ctx.restoreGState()
    }

    /// Warm halo behind hanging crescents and stars.
    static let warmHaloSprite: CGImage? = bake(size: CGSize(width: 48, height: 48), scale: 1.5) { ctx in
        let center = CGPoint(x: 24, y: 24)
        if let g = radialGradient([c(1.0, 0.86, 0.50, 0.42), c(1.0, 0.80, 0.40, 0)], locations: [0, 1]) {
            ctx.drawRadialGradient(g, startCenter: center, startRadius: 0, endCenter: center, endRadius: 24, options: [])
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

    private var confettiRestHosts: [CALayer] = []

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
        if localSurfaceTargets.isEmpty && Self.hasScreenEdgeFallback(kind) {
            rebuildActiveScene()
        }
    }

    /// Decorations that sit on photos and fall back to the screen's edges when none are visible.
    private static func hasScreenEdgeFallback(_ kind: DesktopDecorationKind) -> Bool {
        [.stringLights, .diwaliDiyas, .halloweenCobwebs, .christmasBaubles, .ramadanLanterns].contains(kind)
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
        case .none, .stringLights, .diwaliDiyas, .holiColourDust, .halloweenCobwebs,
             .fireflies, .newYearConfetti, .christmasBaubles, .ramadanLanterns:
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

        confettiRestHosts.removeAll()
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
        case .fireflies:
            buildFirefliesScene(w: w, h: h, count: count(16, 30, 12, 18))
        case .newYearConfetti:
            buildConfettiScene(w: w, h: h, pieceCount: count(64, 140, 26, 40))
        case .christmasBaubles, .ramadanLanterns:
            buildHangingOrnamentsScene()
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
        case .stringLights, .diwaliDiyas, .halloweenCobwebs, .christmasBaubles, .ramadanLanterns:
            if translateAnchoredScene() { return }
            let wasPaused = areLayerAnimationsPaused
            clearSceneLayers()
            switch kind {
            case .stringLights: buildStringLightsScene()
            case .diwaliDiyas: buildDiwaliDiyasScene()
            case .halloweenCobwebs: buildCobwebsScene()
            case .christmasBaubles, .ramadanLanterns: buildHangingOrnamentsScene()
            default: break
            }
            if wasPaused { setRenderServerAnimationsPaused(true) }
        case .newYearConfetti:
            // Only the confetti resting on frames follows photos; the falling layer is screen-wide.
            if translateAnchoredScene() { return }
            syncRestingConfetti()
        case .none, .holiColourDust, .springPetals, .fireflies:
            break
        }
    }

    /// Rotates a full-scene group's sublayers around a photo's center, so a decoration follows
    /// the tilt of the print it hangs on. Core Animation applies `sublayerTransform` about the
    /// layer's anchor point (the middle of the scene), so the pivot is measured from there.
    static func tiltTransform(degrees: CGFloat, around pivot: CGPoint, in bounds: CGRect) -> CATransform3D {
        guard degrees != 0 else { return CATransform3DIdentity }
        let x = pivot.x - bounds.midX, y = pivot.y - bounds.midY
        var t = CATransform3DMakeTranslation(x, y, 0)
        t = CATransform3DRotate(t, degrees * .pi / 180, 0, 0, 1)
        return CATransform3DTranslate(t, -x, -y, 0)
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
        var spriteIndex = depth < 0.45 ? 0 : (depth < 0.78 ? 1 : 2)
        // Only the nearest flakes show their crystal shape; farther ones stay soft bokeh.
        if depth > 0.84, rand(0...1) < 0.6 {
            spriteIndex = Atlas.firstCrystalSpriteIndex + (rand(0...1) < 0.5 ? 0 : 1)
        }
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
        let diameter = flake.radius * (flake.spriteIndex >= Atlas.firstCrystalSpriteIndex ? 3.9 : 2.8)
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
            group.sublayerTransform = Self.tiltTransform(
                degrees: span.tilt, around: span.center, in: group.bounds)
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
            host.sublayerTransform = Self.tiltTransform(
                degrees: item.tilt, around: item.pivot, in: host.bounds)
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
            host.sublayerTransform = Self.tiltTransform(
                degrees: target.tiltDegrees, around: CGPoint(x: f.midX, y: f.midY), in: host.bounds)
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

            // A faint dark under-stroke keeps silk visible on bright photos, where pure white
            // threads disappeared; it reads as the web's own shadow on the print.
            let silkShadowPath = CGMutablePath()
            silkShadowPath.addPath(spokesPath)
            silkShadowPath.addPath(ringsPath)
            let silkShadow = CAShapeLayer()
            silkShadow.contentsScale = scale
            silkShadow.path = silkShadowPath
            silkShadow.fillColor = nil
            silkShadow.strokeColor = AppStoreGraphics.sRGBColor(0.05, 0.06, 0.10, 0.22)
            silkShadow.lineWidth = 1.5
            silkShadow.lineCap = .round
            silkShadow.position = CGPoint(x: 0.6, y: -0.9)
            silkShadow.opacity = silkOpacity
            host.addSublayer(silkShadow)

            let spokesLayer = CAShapeLayer()
            spokesLayer.contentsScale = scale
            spokesLayer.path = spokesPath
            spokesLayer.fillColor = nil
            spokesLayer.strokeColor = Atlas.cobwebSilk
            spokesLayer.lineWidth = 0.85
            spokesLayer.lineCap = .round
            spokesLayer.opacity = silkOpacity
            host.addSublayer(spokesLayer)

            let ringsLayer = CAShapeLayer()
            ringsLayer.contentsScale = scale
            ringsLayer.path = ringsPath
            ringsLayer.fillColor = nil
            ringsLayer.strokeColor = Atlas.cobwebSilk
            ringsLayer.lineWidth = 0.6
            ringsLayer.lineCap = .round
            ringsLayer.opacity = silkOpacity
            host.addSublayer(ringsLayer)

            // Dew beads where spirals cross the radials catch the light like real morning webs.
            let dewPath = CGMutablePath()
            for bead in cobwebDewBeads(frame: f, radius: radius, left: drawLeft, right: drawRight) {
                dewPath.addEllipse(in: CGRect(x: bead.x - 1.1, y: bead.y - 1.1, width: 2.2, height: 2.2))
            }
            let dewLayer = CAShapeLayer()
            dewLayer.contentsScale = scale
            dewLayer.path = dewPath
            dewLayer.fillColor = AppStoreGraphics.sRGBColor(1, 1, 1, 0.92)
            dewLayer.shadowColor = AppStoreGraphics.sRGBColor(0.8, 0.9, 1.0, 1)
            dewLayer.shadowRadius = 1.6
            dewLayer.shadowOpacity = 0.9
            dewLayer.shadowOffset = .zero
            dewLayer.opacity = silkOpacity
            host.addSublayer(dewLayer)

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

    /// Radials at slightly uneven angles and spirals that tighten toward the hub, like an orb
    /// web. Perfectly even spokes and rings read as a printed icon rather than silk.
    private static func cobwebAngles(isRight: Bool) -> [CGFloat] {
        let start: CGFloat = isRight ? .pi : 0
        let span: CGFloat = isRight ? 0.5 * .pi : -0.5 * .pi
        let jitter: [CGFloat] = [0, 0.05, -0.04, 0.03, -0.05, 0.04, 0]
        return (0..<7).map { i in start + span * (CGFloat(i) / 6.0 + (i == 0 || i == 6 ? 0 : jitter[i] * 0.5)) }
    }

    private static func cobwebRingRadii(_ radius: CGFloat) -> [CGFloat] {
        (1...7).map { radius * pow(CGFloat($0) / 7.0, 0.85) }
    }

    private func appendCobweb(corner: CGPoint, radius: CGFloat, isRight: Bool, spokes: CGMutablePath, rings: CGMutablePath) {
        let angles = Self.cobwebAngles(isRight: isRight)
        for a in angles {
            spokes.move(to: corner)
            spokes.addLine(to: CGPoint(x: corner.x + cos(a) * radius * 1.04, y: corner.y + sin(a) * radius * 1.04))
        }
        for r in Self.cobwebRingRadii(radius) {
            let sagR = r * 0.84
            for i in 0..<(angles.count - 1) {
                let a0 = angles[i]
                let a1 = angles[i + 1]
                let mid = (a0 + a1) * 0.5
                rings.move(to: CGPoint(x: corner.x + cos(a0) * r, y: corner.y + sin(a0) * r))
                rings.addQuadCurve(
                    to: CGPoint(x: corner.x + cos(a1) * r, y: corner.y + sin(a1) * r),
                    control: CGPoint(x: corner.x + cos(mid) * sagR, y: corner.y + sin(mid) * sagR)
                )
            }
        }
    }

    private func cobwebDewBeads(frame f: CGRect, radius: CGFloat, left: Bool, right: Bool) -> [CGPoint] {
        var beads: [CGPoint] = []
        let picks: [(ring: Int, spoke: Int)] = [(2, 2), (4, 4), (5, 1), (6, 3), (3, 5)]
        for (isRight, enabled, r) in [(false, left, radius), (true, right, radius * 0.92)] where enabled {
            let corner = CGPoint(x: isRight ? f.maxX : f.minX, y: f.maxY)
            let angles = Self.cobwebAngles(isRight: isRight)
            let radii = Self.cobwebRingRadii(r)
            for pick in picks {
                let a = angles[pick.spoke]
                beads.append(CGPoint(x: corner.x + cos(a) * radii[pick.ring], y: corner.y + sin(a) * radii[pick.ring]))
            }
        }
        return beads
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
            size: rand(12.0...21.0),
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
            size: rand(18.0...30.0),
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

    // MARK: 9. Fireflies GPU Scene (Render-Server Wander Paths + Blink)

    private func buildFirefliesScene(w: CGFloat, h: CGFloat, count: Int) {
        let host = CALayer()
        host.frame = sceneLayer.bounds
        host.actions = Self.disabledLayerActions
        sceneLayer.addSublayer(host)

        let surfaces = localSurfaceTargets
        let area = (localVisibleFrame.isEmpty ? bounds : localVisibleFrame).insetBy(dx: 40, dy: 40)
        let alphaScale = CGFloat(0.70 + 0.30 * intensity)

        for index in 0..<count {
            // Most fireflies linger around photos, the way they gather at the edge of a lit
            // window; the rest drift through open desktop.
            let center: CGPoint
            if !surfaces.isEmpty && index % 5 != 4 {
                let f = surfaces[index % surfaces.count].frame.insetBy(dx: -rand(14...56), dy: -rand(14...56))
                let u = rand(0...1)
                switch index % 4 {
                case 0: center = CGPoint(x: f.minX + f.width * u, y: f.maxY)
                case 1: center = CGPoint(x: f.maxX, y: f.minY + f.height * u)
                case 2: center = CGPoint(x: f.minX + f.width * u, y: f.minY)
                default: center = CGPoint(x: f.minX, y: f.minY + f.height * u)
                }
            } else {
                center = CGPoint(x: rand(area.minX...max(area.minX + 1, area.maxX)), y: rand(area.minY...max(area.minY + 1, area.maxY)))
            }

            let size = rand(24...40) * CGFloat(0.85 + 0.30 * intensity)
            let glow = makeSpriteLayer(contents: Atlas.fireflyGlowSprite)
            glow.bounds = CGRect(x: 0, y: 0, width: size, height: size)

            guard !reduceMotion else {
                glow.position = center
                glow.opacity = Float(rand(0.45...0.85) * alphaScale)
                host.addSublayer(glow)
                continue
            }

            let rx = rand(50...150)
            let ry = rand(30...90)
            let path = Self.smoothLoop(center: center, rx: rx, ry: ry, points: 6, jitter: { self.rand($0) })
            let wander = CAKeyframeAnimation(keyPath: "position")
            wander.path = path
            wander.calculationMode = .paced
            let circumference = 2 * .pi * sqrt((rx * rx + ry * ry) / 2)
            wander.duration = CFTimeInterval(circumference / rand(9...20))
            wander.repeatCount = .infinity
            let phase = rand(0...1)
            wander.timeOffset = CFTimeInterval(phase) * wander.duration
            wander.isRemovedOnCompletion = false
            glow.position = path.currentPoint
            glow.add(wander, forKey: "fireflyWander")

            // Fireflies glow in slow pulses: mostly dim, then a soft bloom and fade.
            let low = Float(0.22 * alphaScale)
            let peak = Float(alphaScale)
            let flash = Double(rand(0.20...0.62))
            let blink = CAKeyframeAnimation(keyPath: "opacity")
            blink.values = [low, low, peak, peak * 0.80, low, low]
            blink.keyTimes = [0, NSNumber(value: flash), NSNumber(value: flash + 0.09), NSNumber(value: flash + 0.18), NSNumber(value: flash + 0.32), 1]
            blink.duration = Double(rand(2.8...5.6))
            blink.timeOffset = Double(rand(0...1)) * blink.duration
            blink.repeatCount = .infinity
            blink.isRemovedOnCompletion = false
            glow.opacity = peak * 0.7 // model value only; the blink animation drives what is seen
            glow.add(blink, forKey: "fireflyBlink")

            let swell = CAKeyframeAnimation(keyPath: "transform.scale")
            swell.values = [0.72, 0.72, 1.12, 1.0, 0.72, 0.72]
            swell.keyTimes = blink.keyTimes
            swell.duration = blink.duration
            swell.timeOffset = blink.timeOffset
            swell.repeatCount = .infinity
            swell.isRemovedOnCompletion = false
            glow.add(swell, forKey: "fireflySwell")
            host.addSublayer(glow)
        }
    }

    /// Closed Catmull-Rom loop through jittered points on an ellipse: an organic, non-repeating
    /// looking path that the render server follows at constant speed.
    private static func smoothLoop(center: CGPoint, rx: CGFloat, ry: CGFloat, points: Int, jitter: (ClosedRange<CGFloat>) -> CGFloat) -> CGPath {
        let start = jitter(0...(2 * .pi))
        let knots: [CGPoint] = (0..<points).map { i in
            let a = start + CGFloat(i) / CGFloat(points) * 2 * .pi + jitter(-0.35...0.35)
            let r = jitter(0.55...1.0)
            return CGPoint(x: center.x + cos(a) * rx * r, y: center.y + sin(a) * ry * r)
        }
        let path = CGMutablePath()
        path.move(to: knots[0])
        for i in 0..<points {
            let p0 = knots[(i - 1 + points) % points]
            let p1 = knots[i]
            let p2 = knots[(i + 1) % points]
            let p3 = knots[(i + 2) % points]
            path.addCurve(
                to: p2,
                control1: CGPoint(x: p1.x + (p2.x - p0.x) / 6, y: p1.y + (p2.y - p0.y) / 6),
                control2: CGPoint(x: p2.x - (p3.x - p1.x) / 6, y: p2.y - (p3.y - p1.y) / 6)
            )
        }
        path.closeSubpath()
        return path
    }

    // MARK: 10. New Year Confetti GPU Scene (Render-Server Tumble + Per-UUID Resting Pieces)

    private func buildConfettiScene(w: CGFloat, h: CGFloat, pieceCount: Int) {
        let host = CALayer()
        host.frame = sceneLayer.bounds
        host.actions = Self.disabledLayerActions
        sceneLayer.addSublayer(host)
        let alphaScale = Float(0.78 + 0.22 * intensity)

        for index in 0..<pieceCount {
            let (shape, colorIndex) = Self.confettiStyle(index)
            let sprite = Atlas.confettiSprites[shape]?[colorIndex]
            let near = index % 3 == 0
            let k = near ? rand(1.35...1.75) : rand(0.95...1.25)
            let size = Self.confettiSize(shape, scale: k)

            let piece = CALayer()
            piece.actions = Self.disabledLayerActions
            piece.bounds = CGRect(origin: .zero, size: size)
            let face = makeSpriteLayer(contents: sprite, scale: 3.0)
            face.bounds = piece.bounds
            face.position = CGPoint(x: size.width / 2, y: size.height / 2)
            piece.addSublayer(face)
            piece.opacity = alphaScale * Float(near ? 1.0 : 0.82)

            guard !reduceMotion else {
                piece.position = CGPoint(x: rand(0...w), y: rand(0...h))
                piece.transform = CATransform3DMakeRotation(rand(-.pi ... .pi), 0, 0, 1)
                host.addSublayer(piece)
                continue
            }

            // Fall with a lazy side-to-side flutter, spinning and flipping like foil paper.
            let x0 = rand(-20...(w + 20))
            let sway = rand(14...38)
            let swayPhase = rand(0...(2 * .pi))
            let steps = 10
            let values: [NSValue] = (0...steps).map { i in
                let t = CGFloat(i) / CGFloat(steps)
                return NSValue(point: CGPoint(x: x0 + sway * sin(swayPhase + t * 5 * .pi), y: h + 30 - t * (h + 60)))
            }
            let fall = CAKeyframeAnimation(keyPath: "position")
            fall.values = values
            fall.calculationMode = .cubic
            fall.duration = CFTimeInterval((h + 60) / (near ? rand(70...100) : rand(45...68)))
            fall.repeatCount = .infinity
            let phase = rand(0...1)
            fall.timeOffset = CFTimeInterval(phase) * fall.duration
            fall.isRemovedOnCompletion = false
            piece.position = CGPoint(x: x0 + sway * sin(swayPhase + phase * 5 * .pi), y: h + 30 - phase * (h + 60))
            piece.add(fall, forKey: "confettiFall")

            let spin = CABasicAnimation(keyPath: "transform.rotation.z")
            let direction: CGFloat = index.isMultiple(of: 2) ? 1 : -1
            let startAngle = rand(0...(2 * .pi))
            spin.fromValue = startAngle
            spin.toValue = startAngle + direction * 2 * .pi
            spin.duration = CFTimeInterval(rand(2.6...6.5))
            spin.repeatCount = .infinity
            spin.isRemovedOnCompletion = false
            piece.transform = CATransform3DMakeRotation(startAngle, 0, 0, 1)
            piece.add(spin, forKey: "confettiSpin")

            let flip = CABasicAnimation(keyPath: shape == .curl ? "transform.scale.x" : "transform.scale.y")
            flip.fromValue = 1.0
            flip.toValue = -1.0
            flip.duration = CFTimeInterval(rand(0.45...1.1))
            flip.autoreverses = true
            flip.repeatCount = .infinity
            flip.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            flip.timeOffset = CFTimeInterval(rand(0...1)) * flip.duration
            flip.isRemovedOnCompletion = false
            face.add(flip, forKey: "confettiFlip")
            host.addSublayer(piece)
        }
        syncRestingConfetti()
    }

    private static func confettiStyle(_ index: Int) -> (Atlas.ConfettiShape, Int) {
        let shape: Atlas.ConfettiShape = index % 7 == 3 ? .curl : (index % 4 == 1 ? .sequin : .strip)
        // Two in three pieces are metallic (the first four colours).
        let color = index % 3 == 2 ? 4 + (index / 3) % max(1, Atlas.confettiColorCount - 4) : (index * 7 / 3) % 4
        return (shape, color)
    }

    private static func confettiSize(_ shape: Atlas.ConfettiShape, scale k: CGFloat) -> CGSize {
        switch shape {
        case .strip: CGSize(width: 12 * k, height: 6 * k)
        case .curl: CGSize(width: 8 * k * 0.85, height: 20 * k * 0.85)
        case .sequin: CGSize(width: 7 * k, height: 7 * k)
        }
    }

    /// Confetti lying along each photo's top edge. Seeded by the photo's UUID, so a rebuild for a
    /// resize keeps a recognisable arrangement, and each photo's group translates on its own.
    private func syncRestingConfetti() {
        confettiRestHosts.forEach { $0.removeFromSuperlayer() }
        confettiRestHosts.removeAll()
        anchoredHosts.removeAll()
        anchoredBuiltTargets.removeAll()
        let alphaScale = Float(0.82 + 0.18 * intensity)

        for target in localSurfaceTargets {
            let f = target.frame
            var local = DeterministicRNG(uuid: target.id)
            let host = CALayer()
            host.actions = Self.disabledLayerActions
            host.frame = sceneLayer.bounds
            host.sublayerTransform = Self.tiltTransform(
                degrees: target.tiltDegrees, around: CGPoint(x: f.midX, y: f.midY), in: host.bounds)
            let count = AppStoreGraphics.clamp(Int(f.width / 15 * CGFloat(0.55 + 0.6 * intensity)), min: 6, max: 42)
            for i in 0..<count {
                let (shape, colorIndex) = Self.confettiStyle(i &+ Int(local.nextUInt64() % 5))
                let piece = makeSpriteLayer(contents: Atlas.confettiSprites[shape]?[colorIndex], scale: 3.0)
                piece.bounds = CGRect(origin: .zero, size: Self.confettiSize(shape, scale: local.nextRange(0.95...1.25)))
                // Denser toward the corners, like confetti swept to the ends of a shelf.
                let u = local.nextUnit()
                let biased = u < 0.5 ? pow(u * 2, 1.6) * 0.5 : 1 - pow((1 - u) * 2, 1.6) * 0.5
                let x = f.minX + 4 + (f.width - 8) * biased
                if shape == .curl && i % 2 == 0 {
                    // Curls drape over the front edge.
                    piece.position = CGPoint(x: x, y: f.maxY - piece.bounds.height * 0.32)
                    piece.transform = CATransform3DMakeRotation(local.nextRange(-0.35...0.35), 0, 0, 1)
                } else {
                    piece.position = CGPoint(x: x, y: f.maxY + local.nextRange(0.5...2.5))
                    // Pieces lying flat are foreshortened; sequins read edge-on as slivers.
                    var t = CATransform3DMakeRotation(local.nextRange(-0.45...0.45), 0, 0, 1)
                    t = CATransform3DScale(t, 1, shape == .sequin ? 0.45 : local.nextRange(0.45...0.75), 1)
                    piece.transform = t
                }
                piece.opacity = alphaScale
                host.addSublayer(piece)
            }
            sceneLayer.addSublayer(host)
            confettiRestHosts.append(host)
            registerAnchoredHost(host, for: target)
        }
    }

    // MARK: 11–12. Christmas Baubles & Ramadan Lanterns GPU Scene (Swinging Pendulums)

    private enum HangingItem {
        case bauble(Int), lantern(Int), crescent, star

        var isBauble: Bool { if case .bauble = self { true } else { false } }
        var isLantern: Bool { if case .lantern = self { true } else { false } }
    }

    private func buildHangingOrnamentsScene() {
        let surfaces = localSurfaceTargets
        let lanterns = kind == .ramadanLanterns
        let density = 0.75 + 0.45 * intensity

        if surfaces.isEmpty {
            // No photos: hang a festive row from the top of the visible desktop instead.
            let frame = localVisibleFrame
            let host = makeOrnamentHost(tilt: 0, pivot: .zero)
            let count = AppStoreGraphics.clamp(Int(frame.width / 150 * density), min: 4, max: 12)
            for i in 0..<count {
                let x = frame.minX + frame.width * (CGFloat(i) + 0.5) / CGFloat(count) + rand(-16...16)
                let item = hangingItem(index: i, isCentre: i == count / 2, lanterns: lanterns, wide: true)
                let drop = i.isMultiple(of: 2) ? rand(56...130) : rand(20...60)
                addHangingOrnament(item, attach: CGPoint(x: x, y: frame.maxY), drop: drop, index: i, to: host, bow: false)
            }
            sceneLayer.addSublayer(host)
            return
        }

        for (targetIndex, target) in surfaces.enumerated() {
            let f = target.frame
            var local = DeterministicRNG(uuid: target.id)
            let host = makeOrnamentHost(tilt: target.tiltDegrees, pivot: CGPoint(x: f.midX, y: f.midY))
            let count = AppStoreGraphics.clamp(Int((f.width / 95 * density).rounded()), min: 2, max: 6)
            let span = max(0, f.width - 44)
            for i in 0..<count {
                let x = f.minX + 22 + span * (CGFloat(i) + 0.5) / CGFloat(count) + local.nextRange(-7...7)
                let item = hangingItem(index: i + targetIndex * 3, isCentre: count >= 3 && i == count / 2, lanterns: lanterns, wide: f.width >= 260)
                // Alternating long and short ribbons look arranged rather than scattered.
                let drop = i.isMultiple(of: 2) ? local.nextRange(18...36) : local.nextRange(5...15)
                addHangingOrnament(item, attach: CGPoint(x: x, y: f.minY), drop: drop, index: i + targetIndex * 7, to: host, bow: !lanterns)
            }
            sceneLayer.addSublayer(host)
            registerAnchoredHost(host, for: target)
        }
    }

    private func makeOrnamentHost(tilt: CGFloat, pivot: CGPoint) -> CALayer {
        let host = CALayer()
        host.actions = Self.disabledLayerActions
        host.frame = sceneLayer.bounds
        host.sublayerTransform = Self.tiltTransform(degrees: tilt, around: pivot, in: host.bounds)
        return host
    }

    private func hangingItem(index: Int, isCentre: Bool, lanterns: Bool, wide: Bool) -> HangingItem {
        guard lanterns else { return .bauble(index % Atlas.baubleSprites.count) }
        if isCentre && wide { return .crescent }
        if index % 4 == 3 { return .star }
        return .lantern(index % Atlas.lanternSprites.count)
    }

    private func addHangingOrnament(_ item: HangingItem, attach: CGPoint, drop: CGFloat, index: Int, to host: CALayer, bow: Bool) {
        let scale = backingScale
        var itemSize: CGSize
        let sprite: CGImage?
        var glowSprite: CGImage?
        var glowSize: CGFloat = 0
        switch item {
        case .bauble(let i):
            itemSize = Atlas.baubleSprites[i].size
            sprite = Atlas.baubleSprites[i].image
        case .lantern(let i):
            itemSize = Atlas.lanternSprites[i].size
            sprite = Atlas.lanternSprites[i].image
            glowSprite = Atlas.lanternSprites[i].glow
            glowSize = 96
        case .crescent:
            itemSize = CGSize(width: 30, height: 34)
            sprite = Atlas.crescentSprite
            glowSprite = Atlas.warmHaloSprite
            glowSize = 70
        case .star:
            itemSize = CGSize(width: 18, height: 20)
            sprite = Atlas.hangingStarSprite
            glowSprite = Atlas.warmHaloSprite
            glowSize = 44
        }
        // Sprites are baked at 3x, so they stay crisp drawn a little larger than their nominal size.
        let ornamentScale: CGFloat = 1.25
        itemSize = CGSize(width: itemSize.width * ornamentScale, height: itemSize.height * ornamentScale)
        glowSize *= ornamentScale

        // The rig hangs from its top-centre anchor, so rotating it swings the whole ornament.
        let rigHeight = drop + itemSize.height
        let rigWidth = max(itemSize.width, glowSize) + 4
        let rig = CALayer()
        rig.actions = Self.disabledLayerActions
        rig.bounds = CGRect(x: 0, y: 0, width: rigWidth, height: rigHeight)
        rig.anchorPoint = CGPoint(x: 0.5, y: 1.0)
        rig.position = attach

        let midX = rigWidth / 2
        let itemCenter = CGPoint(x: midX, y: itemSize.height / 2)
        if let glowSprite {
            let glow = makeSpriteLayer(contents: glowSprite, scale: 1.5)
            glow.bounds = CGRect(x: 0, y: 0, width: glowSize, height: glowSize)
            glow.position = CGPoint(x: midX, y: itemSize.height * (item.isLantern ? 0.42 : 0.5))
            let base = Float(0.55 + 0.45 * intensity)
            glow.opacity = base
            if !reduceMotion, item.isLantern {
                let flicker = CAKeyframeAnimation(keyPath: "opacity")
                flicker.values = [0.86, 1.0, 0.90, 1.04, 0.82, 0.96, 0.86].map { min(1, $0 * base) }
                flicker.keyTimes = [0, 0.16, 0.34, 0.52, 0.70, 0.86, 1.0]
                flicker.duration = 1.6 + Double(index % 4) * 0.21
                flicker.timeOffset = Double(index) * 0.37
                flicker.repeatCount = .infinity
                flicker.isRemovedOnCompletion = false
                glow.add(flicker, forKey: "lanternFlicker")
            }
            rig.addSublayer(glow)
        }

        let cord = CAShapeLayer()
        cord.contentsScale = scale
        let cordPath = CGMutablePath()
        cordPath.move(to: CGPoint(x: midX, y: rigHeight))
        cordPath.addLine(to: CGPoint(x: midX, y: itemSize.height - 2))
        cord.path = cordPath
        if item.isBauble {
            cord.strokeColor = AppStoreGraphics.sRGBColor(0.70, 0.08, 0.12, 0.95)
            cord.lineWidth = 1.3
        } else {
            // A fine brass chain for lanterns, moons and stars.
            cord.strokeColor = AppStoreGraphics.sRGBColor(0.86, 0.68, 0.32, 0.95)
            cord.lineWidth = 1.0
            cord.lineDashPattern = [1.8, 0.9]
        }
        cord.shadowColor = AppStoreGraphics.sRGBColor(0, 0, 0, 1)
        cord.shadowOpacity = 0.25
        cord.shadowRadius = 0.8
        cord.shadowOffset = CGSize(width: 0.4, height: -0.6)
        rig.addSublayer(cord)

        let body = makeSpriteLayer(contents: sprite, scale: 3.0)
        body.bounds = CGRect(origin: .zero, size: itemSize)
        body.position = itemCenter
        body.shadowColor = AppStoreGraphics.sRGBColor(0, 0, 0, 1)
        body.shadowOpacity = 0.28
        body.shadowRadius = 3
        body.shadowOffset = CGSize(width: 0, height: -2)
        rig.addSublayer(body)

        if case .bauble(let i) = item, !reduceMotion {
            // An occasional glint travels across the glass, as if the light shifted.
            let glint = makeSpriteLayer(contents: Atlas.glintSprite, scale: 3.0)
            let ballCenterY: CGFloat = (Atlas.baubleSprites[i].size.height > 42 ? 26 : 15.5) * ornamentScale
            glint.bounds = CGRect(x: 0, y: 0, width: 14, height: 14)
            glint.position = CGPoint(x: midX - itemSize.width * 0.18, y: ballCenterY + 6 * ornamentScale)
            glint.opacity = 0
            let sparkle = CAKeyframeAnimation(keyPath: "opacity")
            sparkle.values = [0, 0, 1, 0, 0]
            sparkle.keyTimes = [0, 0.78, 0.84, 0.92, 1]
            sparkle.duration = Double(rand(4.5...8.5))
            sparkle.timeOffset = Double(rand(0...1)) * sparkle.duration
            sparkle.repeatCount = .infinity
            sparkle.isRemovedOnCompletion = false
            glint.add(sparkle, forKey: "baubleGlint")
            let twist = CAKeyframeAnimation(keyPath: "transform.rotation.z")
            twist.values = [0, 0, 0.5, 0.9, 0.9]
            twist.keyTimes = sparkle.keyTimes
            twist.duration = sparkle.duration
            twist.timeOffset = sparkle.timeOffset
            twist.repeatCount = .infinity
            twist.isRemovedOnCompletion = false
            glint.add(twist, forKey: "baubleGlintTwist")
            rig.addSublayer(glint)
        }

        if !reduceMotion {
            // Pendulum timing: longer ribbons swing slower and through a smaller arc.
            let length = drop + itemSize.height * 0.5
            let swing = CABasicAnimation(keyPath: "transform.rotation.z")
            let amplitude = AppStoreGraphics.clamp(2.6 / sqrt(max(16, length)), min: 0.035, max: 0.11)
            swing.fromValue = -amplitude
            swing.toValue = amplitude
            swing.duration = 0.9 + Double(sqrt(length)) * 0.17
            swing.autoreverses = true
            swing.repeatCount = .infinity
            swing.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            swing.timeOffset = Double(index) * 0.53
            swing.isRemovedOnCompletion = false
            rig.add(swing, forKey: "ornamentSwing")
        }
        host.addSublayer(rig)

        if bow {
            let knot = makeSpriteLayer(contents: Atlas.ribbonBowSprite, scale: 3.0)
            knot.bounds = CGRect(x: 0, y: 0, width: 18 * ornamentScale, height: 12 * ornamentScale)
            knot.position = CGPoint(x: attach.x, y: attach.y + 1)
            host.addSublayer(knot)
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
