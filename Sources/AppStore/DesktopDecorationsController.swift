import AppKit
import Combine
import Foundation
import QuartzCore

// MARK: - Snow Accumulation & Melt Model

/// Tracks settled snow depth across horizontal bins along the top edge of one photo frame.
/// Kept as a pure value type so snow collision, cursor brush-off, and melting stay deterministic
/// and directly testable without live overlay windows.
struct FrameSnowDrift: Equatable {
    static let defaultBinWidth: CGFloat = 10
    static let maxDepth: CGFloat = 18

    let frame: CGRect
    let binWidth: CGFloat
    var depths: [CGFloat]

    init(frame: CGRect, binWidth: CGFloat = FrameSnowDrift.defaultBinWidth) {
        self.frame = frame
        self.binWidth = max(2, binWidth)
        let count = max(1, Int(ceil(max(1, frame.width) / self.binWidth)))
        self.depths = Array(repeating: 0, count: count)
    }

    var totalSnow: CGFloat {
        depths.reduce(0, +)
    }

    var maxSettledDepth: CGFloat {
        depths.max() ?? 0
    }

    /// Returns the settled snow height above `frame.maxY` at horizontal coordinate `x`.
    func depth(atX x: CGFloat) -> CGFloat {
        guard frame.width > 0, !depths.isEmpty else { return 0 }
        let localX = x - frame.minX
        guard localX >= 0, localX <= frame.width else { return 0 }
        let idx = min(depths.count - 1, max(0, Int(floor(localX / binWidth))))
        return depths[idx]
    }

    /// Deposits snow at horizontal position `x`, feathering slightly into neighboring bins
    /// so drifts build soft, pillowy mounds instead of jagged spikes.
    @discardableResult
    mutating func accumulate(
        atX x: CGFloat,
        amount: CGFloat,
        maxDepth: CGFloat = FrameSnowDrift.maxDepth
    ) -> Bool {
        guard frame.width > 0, amount > 0, !depths.isEmpty else { return false }
        let localX = x - frame.minX
        guard localX >= -binWidth * 0.5, localX <= frame.width + binWidth * 0.5 else {
            return false
        }

        let idx = min(depths.count - 1, max(0, Int(floor(localX / binWidth))))
        depths[idx] = min(maxDepth, depths[idx] + amount)

        let spread = amount * 0.42
        if idx > 0 {
            depths[idx - 1] = min(maxDepth, depths[idx - 1] + spread)
        }
        if idx + 1 < depths.count {
            depths[idx + 1] = min(maxDepth, depths[idx + 1] + spread)
        }
        return true
    }

    /// Brushes settled snow off along this frame's top edge near `point`.
    /// Returns the displaced `(x, amount)` segments so the overlay can emit puff particles.
    mutating func brushOff(
        near point: CGPoint,
        brushRadius: CGFloat = 34,
        verticalTolerance: CGFloat = 28
    ) -> [(x: CGFloat, amount: CGFloat)] {
        guard frame.width > 0, !depths.isEmpty else { return [] }
        guard point.y >= frame.maxY - verticalTolerance,
              point.y <= frame.maxY + Self.maxDepth + verticalTolerance else {
            return []
        }
        guard point.x >= frame.minX - brushRadius,
              point.x <= frame.maxX + brushRadius else {
            return []
        }

        var displaced: [(x: CGFloat, amount: CGFloat)] = []
        for idx in depths.indices where depths[idx] > 0.05 {
            let binCenterX = frame.minX + (CGFloat(idx) + 0.5) * binWidth
            let dist = abs(binCenterX - point.x)
            guard dist <= brushRadius else { continue }

            let coreRadius = brushRadius * 0.55
            let factor: CGFloat
            if dist <= coreRadius {
                factor = 1.0
            } else {
                factor = max(0, 1.0 - (dist - coreRadius) / max(1, brushRadius - coreRadius))
            }

            let removed = depths[idx] * factor
            if removed > 0.05 {
                depths[idx] = max(0, depths[idx] - removed)
                if depths[idx] < 0.08 {
                    depths[idx] = 0
                }
                displaced.append((x: binCenterX, amount: removed))
            }
        }
        return displaced
    }

    /// Melts settled snow gradually over `dt` seconds using smooth proportional + linear decay.
    mutating func applyMelt(
        dt: TimeInterval,
        linearRate: CGFloat = 0.22,
        decayRate: CGFloat = 0.035
    ) {
        guard dt > 0 else { return }
        let step = CGFloat(dt)
        let retention = max(0, 1.0 - decayRate * step)
        for idx in depths.indices where depths[idx] > 0 {
            let next = depths[idx] * retention - linearRate * step
            depths[idx] = next > 0.02 ? next : 0
        }
    }

    /// Populates a gentle static snowcap for Reduce Motion mode.
    mutating func seedStaticDrift(intensity: CGFloat) {
        let clamped = min(1.0, max(0.2, intensity))
        let peak = Self.maxDepth * (0.35 + 0.35 * clamped)
        let count = depths.count
        for idx in depths.indices {
            let u = count > 1 ? CGFloat(idx) / CGFloat(count - 1) : 0.5
            let edgeTaper = sin(u * .pi)
            let undulation = 0.78 + 0.22 * sin(u * .pi * 3.0 + 0.6)
            depths[idx] = peak * pow(max(0, edgeTaper), 0.45) * undulation
        }
    }

    /// Resamples existing settled snow depths onto a resized/moved frame width.
    func remapped(to newFrame: CGRect) -> FrameSnowDrift {
        var next = FrameSnowDrift(frame: newFrame, binWidth: binWidth)
        guard !depths.isEmpty, !next.depths.isEmpty else { return next }
        let oldCount = depths.count
        let newCount = next.depths.count
        for idx in 0..<newCount {
            let u = newCount > 1 ? CGFloat(idx) / CGFloat(newCount - 1) : 0.5
            let oldIdx = min(oldCount - 1, max(0, Int((u * CGFloat(oldCount - 1)).rounded())))
            next.depths[idx] = depths[oldIdx]
        }
        return next
    }
}

/// Manages settled snowdrifts across all visible photo frames on a screen.
struct SnowDriftField: Equatable {
    private(set) var drifts: [FrameSnowDrift] = []

    var totalSnow: CGFloat {
        drifts.reduce(0) { $0 + $1.totalSnow }
    }

    mutating func updateFrames(_ frames: [CGRect], staticIntensity: CGFloat? = nil) {
        let previous = drifts
        var next: [FrameSnowDrift] = []
        next.reserveCapacity(frames.count)
        var usedPrevious = Set<Int>()

        for frame in frames where frame.width >= 20 && frame.height >= 20 {
            if let staticIntensity {
                var drift = FrameSnowDrift(frame: frame)
                drift.seedStaticDrift(intensity: staticIntensity)
                next.append(drift)
                continue
            }

            // Preserve settled snow if a matching frame stayed nearby across layout updates.
            var bestIndex: Int?
            var bestDistance = CGFloat.greatestFiniteMagnitude
            for (idx, old) in previous.enumerated() where !usedPrevious.contains(idx) {
                let dist = hypot(old.frame.midX - frame.midX, old.frame.midY - frame.midY)
                if dist < 80, dist < bestDistance {
                    bestDistance = dist
                    bestIndex = idx
                }
            }

            if let match = bestIndex {
                usedPrevious.insert(match)
                next.append(previous[match].remapped(to: frame))
            } else {
                next.append(FrameSnowDrift(frame: frame))
            }
        }
        drifts = next
    }

    /// Checks whether a falling snowflake crossing from `previousY` to `nextY` at `x`
    /// hits any frame's top edge, accumulating snow where it lands.
    @discardableResult
    mutating func collideFlake(
        x: CGFloat,
        previousY: CGFloat,
        nextY: CGFloat,
        amount: CGFloat
    ) -> Bool {
        for idx in drifts.indices {
            let frame = drifts[idx].frame
            guard x >= frame.minX + 2, x <= frame.maxX - 2 else { continue }
            let surfaceY = frame.maxY + drifts[idx].depth(atX: x)
            if previousY >= frame.maxY - 2 && nextY <= surfaceY + 3 && nextY >= frame.maxY - 12 {
                return drifts[idx].accumulate(atX: x, amount: amount)
            }
        }
        return false
    }

    /// Brushes snow near `point` across all frames, returning world-space burst locations.
    mutating func brushOff(
        near point: CGPoint,
        brushRadius: CGFloat = 34,
        verticalTolerance: CGFloat = 28
    ) -> [(point: CGPoint, amount: CGFloat)] {
        var puffs: [(point: CGPoint, amount: CGFloat)] = []
        for idx in drifts.indices {
            let segments = drifts[idx].brushOff(
                near: point,
                brushRadius: brushRadius,
                verticalTolerance: verticalTolerance
            )
            let topY = drifts[idx].frame.maxY
            for segment in segments {
                puffs.append((point: CGPoint(x: segment.x, y: topY + 2), amount: segment.amount))
            }
        }
        return puffs
    }

    mutating func applyMelt(dt: TimeInterval, linearRate: CGFloat = 0.22, decayRate: CGFloat = 0.035) {
        for idx in drifts.indices {
            drifts[idx].applyMelt(dt: dt, linearRate: linearRate, decayRate: decayRate)
        }
    }
}

// MARK: - Desktop Decorations Controller

/// Coordinates borderless, click-through seasonal overlay panels across all connected displays
/// for Arras Pro Desktop Decorations. Consumes zero idle CPU when set to `.none`, hidden for
/// presence, sleeping/locked, or displaying calm static scenes under Reduce Motion.
@MainActor
final class DesktopDecorationsController: ObservableObject {
    static let shared = DesktopDecorationsController()

    static let activeDecorationKey = "desktopDecorations.activeKind"
    static let stringLightsModeKey = "desktopDecorations.stringLightsMode"
    static let intensityKey = "desktopDecorations.intensity"
    static let defaultIntensity: Double = 0.7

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
            updateOverlayConfiguration()
            reconcileTimer()
        }
    }

    @Published var intensity: Double {
        didSet {
            let clamped = Self.clampIntensity(intensity)
            if clamped != intensity {
                intensity = clamped
                return
            }
            defaults.set(clamped, forKey: Self.intensityKey)
            updateOverlayConfiguration()
        }
    }

    @Published private(set) var isPresenceHidden: Bool = false
    private(set) var visibleWidgetFrames: [CGRect] = []

    var hasActiveOverlays: Bool { !overlayPanels.isEmpty }
    var isAnimating: Bool { animationTimer != nil }
    var hasMouseMonitor: Bool { globalMouseMonitor != nil || localMouseMonitor != nil }

    private let defaults: UserDefaults
    private let managesWindows: Bool
    private let hasProAccessProvider: @MainActor () -> Bool
    private var overlayPanels: [DecorationOverlayPanel] = []
    private var animationTimer: Timer?
    private var lastTickTime: TimeInterval = 0
    nonisolated(unsafe) private var globalMouseMonitor: Any?
    nonisolated(unsafe) private var localMouseMonitor: Any?
    private var lastPointerLocation: CGPoint?
    private var lastPointerEventTime: TimeInterval = 0

    private var isScreenLocked: Bool = false
    private var runtimeEnvironment: RuntimeActivityEnvironment = RuntimeActivityCenter.shared.environment
    nonisolated(unsafe) private var activityListenerID: UUID?
    nonisolated(unsafe) private var notificationTokens: [NSObjectProtocol] = []
    nonisolated(unsafe) private var distributedTokens: [NSObjectProtocol] = []

    init(
        defaults: UserDefaults = .standard,
        managesWindows: Bool? = nil,
        hasProAccessProvider: (@MainActor () -> Bool)? = nil
    ) {
        self.defaults = defaults
        let resolvedManagesWindows = managesWindows ?? !PhotoManager.isUnitTestHost
        self.managesWindows = resolvedManagesWindows
        self.hasProAccessProvider = hasProAccessProvider ?? { ArrasProStore.shared.hasProAccess }

        let savedKind = defaults.string(forKey: Self.activeDecorationKey)
            .flatMap(DesktopDecorationKind.init(rawValue:)) ?? .none
        let savedLights = defaults.string(forKey: Self.stringLightsModeKey)
            .flatMap(StringLightsMode.init(rawValue:)) ?? .warm
        let savedIntensity: Double
        if defaults.object(forKey: Self.intensityKey) != nil {
            savedIntensity = Self.clampIntensity(defaults.double(forKey: Self.intensityKey))
        } else {
            savedIntensity = Self.defaultIntensity
        }

        self.activeDecoration = savedKind
        self.stringLightsMode = savedLights
        self.intensity = savedIntensity

        if resolvedManagesWindows {
            installSystemObservers()
            reconcileRuntime()
        }
    }

    deinit {
        if let globalMouseMonitor {
            NSEvent.removeMonitor(globalMouseMonitor)
        }
        if let localMouseMonitor {
            NSEvent.removeMonitor(localMouseMonitor)
        }
        let defaultCenter = NotificationCenter.default
        for token in notificationTokens {
            defaultCenter.removeObserver(token)
        }
        if let listenerID = activityListenerID {
            Task { @MainActor in
                RuntimeActivityCenter.shared.removeListener(listenerID)
            }
        }
        let distributedCenter = DistributedNotificationCenter.default()
        for token in distributedTokens {
            distributedCenter.removeObserver(token)
        }
    }

    // MARK: - Public coordination API

    /// Updates the current visible photo frame rectangles (in global AppKit screen coordinates).
    func updateWidgetFrames(_ frames: [CGRect]) {
        visibleWidgetFrames = frames
        guard !overlayPanels.isEmpty else { return }
        for panel in overlayPanels {
            panel.decorationView.updateGlobalWidgetFrames(frames)
        }
    }

    /// Called by `PhotoManager` / `PresenceMonitor` when widgets are suppressed for fullscreen or conferencing.
    func setPresenceHidden(_ hidden: Bool) {
        guard hidden != isPresenceHidden else { return }
        isPresenceHidden = hidden
        reconcileRuntime()
    }

    /// Convenience setter for programmatic control.
    func setActiveDecoration(_ kind: DesktopDecorationKind) {
        activeDecoration = kind
    }

    /// Re-evaluates overlay visibility when Pro entitlement or trial state changes.
    func reconcileProAccess() {
        reconcileRuntime()
    }

    /// Immediately tears down all overlay panels, animation timers, and mouse monitors.
    func teardown() {
        stopTimer()
        removeMouseMonitors()
        for panel in overlayPanels {
            panel.orderOut(nil)
            panel.contentView = nil
            panel.close()
        }
        overlayPanels.removeAll()
        lastPointerLocation = nil
    }

    // MARK: - Runtime lifecycle

    private var shouldReduceMotion: Bool {
        runtimeEnvironment.shouldReduceMotion || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    private var shouldHideOverlays: Bool {
        activeDecoration == .none
            || !hasProAccessProvider()
            || isPresenceHidden
            || runtimeEnvironment.isPresenceSuppressed
            || !managesWindows
    }

    private var shouldPauseMotion: Bool {
        shouldHideOverlays
            || shouldReduceMotion
            || runtimeEnvironment.isSleeping
            || isScreenLocked
            || runtimeEnvironment.thermalState == .critical
    }

    private func reconcileRuntime() {
        if shouldHideOverlays {
            teardown()
            return
        }

        rebuildOverlaysForConnectedScreens()
        updateOverlayConfiguration()
        reconcileMouseMonitors()
        reconcileTimer()
    }

    private func rebuildOverlaysForConnectedScreens() {
        let screens = NSScreen.screens
        guard !screens.isEmpty else {
            teardown()
            return
        }

        // Rebuild cleanly if display count or frames changed.
        let matching = overlayPanels.count == screens.count
            && zip(overlayPanels, screens).allSatisfy { $0.0.frame == $0.1.frame }

        if !matching {
            for panel in overlayPanels {
                panel.orderOut(nil)
                panel.contentView = nil
                panel.close()
            }
            overlayPanels = screens.map { screen in
                let panel = DecorationOverlayPanel(screen: screen)
                panel.decorationView.configure(
                    kind: activeDecoration,
                    stringLightsMode: stringLightsMode,
                    intensity: intensity,
                    reduceMotion: shouldReduceMotion,
                    globalFrames: visibleWidgetFrames
                )
                panel.orderFrontRegardless()
                return panel
            }
        } else {
            for panel in overlayPanels where !panel.isVisible {
                panel.orderFrontRegardless()
            }
        }
    }

    private func updateOverlayConfiguration() {
        guard !overlayPanels.isEmpty else { return }
        let reduced = shouldReduceMotion
        for panel in overlayPanels {
            panel.decorationView.configure(
                kind: activeDecoration,
                stringLightsMode: stringLightsMode,
                intensity: intensity,
                reduceMotion: reduced,
                globalFrames: visibleWidgetFrames
            )
        }
    }

    private func reconcileTimer() {
        if shouldPauseMotion || overlayPanels.isEmpty {
            stopTimer()
            if !overlayPanels.isEmpty {
                // Ensure a calm static frame is displayed when Reduce Motion is enabled.
                for panel in overlayPanels {
                    panel.decorationView.renderStaticSnapshot()
                }
            }
            return
        }

        let interval = preferredFrameInterval()
        if let existing = animationTimer, abs(existing.timeInterval - interval) < 0.002 {
            return
        }

        stopTimer()
        lastTickTime = ProcessInfo.processInfo.systemUptime
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.stepAnimation()
            }
        }
        timer.tolerance = min(0.02, interval * 0.25)
        RunLoop.main.add(timer, forMode: .common)
        animationTimer = timer
    }

    private func preferredFrameInterval() -> TimeInterval {
        let lowPower = runtimeEnvironment.isLowPowerModeEnabled
            || runtimeEnvironment.isRunningOnLowBattery
            || runtimeEnvironment.thermalState == .serious

        if activeDecoration == .stringLights,
           stringLightsMode == .warm || stringLightsMode == .multicolour {
            return lowPower ? (1.0 / 6.0) : (1.0 / 8.0)
        }
        return lowPower ? (1.0 / 10.0) : (1.0 / 16.0)
    }

    private func stopTimer() {
        animationTimer?.invalidate()
        animationTimer = nil
    }

    private func stepAnimation() {
        guard !shouldPauseMotion, !overlayPanels.isEmpty else {
            stopTimer()
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        let dt = min(0.08, max(0.001, now - lastTickTime))
        lastTickTime = now

        for panel in overlayPanels {
            panel.decorationView.step(dt: dt, elapsed: now)
        }
    }

    // MARK: - Snow cursor brush-off monitor

    private func reconcileMouseMonitors() {
        let needsSnowCursorBrush = activeDecoration == .snow
            && !shouldPauseMotion
            && !overlayPanels.isEmpty

        guard needsSnowCursorBrush else {
            removeMouseMonitors()
            return
        }

        if globalMouseMonitor == nil {
            globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(
                matching: [.mouseMoved, .leftMouseDragged]
            ) { [weak self] _ in
                let loc = NSEvent.mouseLocation
                Task { @MainActor [weak self] in
                    self?.handlePointerMove(globalLocation: loc)
                }
            }
        }

        if localMouseMonitor == nil {
            localMouseMonitor = NSEvent.addLocalMonitorForEvents(
                matching: [.mouseMoved, .leftMouseDragged]
            ) { [weak self] event in
                let loc = NSEvent.mouseLocation
                Task { @MainActor [weak self] in
                    self?.handlePointerMove(globalLocation: loc)
                }
                return event
            }
        }
    }

    private func removeMouseMonitors() {
        if let globalMouseMonitor {
            NSEvent.removeMonitor(globalMouseMonitor)
            self.globalMouseMonitor = nil
        }
        if let localMouseMonitor {
            NSEvent.removeMonitor(localMouseMonitor)
            self.localMouseMonitor = nil
        }
        lastPointerLocation = nil
    }

    private func handlePointerMove(globalLocation: CGPoint) {
        guard activeDecoration == .snow, !shouldPauseMotion, !overlayPanels.isEmpty else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastPointerEventTime >= 0.014 else { return }
        let dt = max(0.014, now - lastPointerEventTime)
        lastPointerEventTime = now

        let velocity: CGVector
        if let prev = lastPointerLocation {
            velocity = CGVector(
                dx: (globalLocation.x - prev.x) / CGFloat(dt),
                dy: (globalLocation.y - prev.y) / CGFloat(dt)
            )
        } else {
            velocity = .zero
        }
        lastPointerLocation = globalLocation

        for panel in overlayPanels {
            if panel.frame.insetBy(dx: -40, dy: -40).contains(globalLocation) {
                panel.decorationView.handleGlobalPointerMove(globalLocation, velocity: velocity)
            }
        }
    }

    // MARK: - System observers

    private func installSystemObservers() {
        activityListenerID = RuntimeActivityCenter.shared.addListener { [weak self] env in
            guard let self else { return }
            self.runtimeEnvironment = env
            self.reconcileRuntime()
        }

        let center = NotificationCenter.default
        notificationTokens.append(center.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.reconcileRuntime()
            }
        })

        let distributed = DistributedNotificationCenter.default()
        distributedTokens.append(distributed.addObserver(
            forName: Notification.Name("com.apple.screenIsLocked"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.isScreenLocked = true
                self?.reconcileRuntime()
            }
        })
        distributedTokens.append(distributed.addObserver(
            forName: Notification.Name("com.apple.screenIsUnlocked"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.isScreenLocked = false
                self?.reconcileRuntime()
            }
        })
    }

    private static func clampIntensity(_ value: Double) -> Double {
        guard value.isFinite else { return defaultIntensity }
        return min(1.0, max(0.2, value))
    }
}

// MARK: - Borderless Click-Through Overlay Panel

private final class DecorationOverlayPanel: NSPanel {
    let decorationView: DesktopDecorationView

    init(screen: NSScreen) {
        let screenFrame = screen.frame
        let view = DesktopDecorationView(
            frame: NSRect(origin: .zero, size: screenFrame.size),
            screenOrigin: screenFrame.origin
        )
        self.decorationView = view

        super.init(
            contentRect: screenFrame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        isExcludedFromWindowsMenu = true
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        animationBehavior = .none

        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .transient]
        // Sit just above Arras's desktop/above-widgets photo frames while staying politely
        // behind normal app windows so decorations never block work.
        level = NSWindow.Level(rawValue: WidgetDepth.aboveWidgets.windowLevel.rawValue + 1)

        contentView = view
        setFrame(screenFrame, display: false)
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }
}

// MARK: - Decoration Renderer View

private final class DesktopDecorationView: NSView {
    private let screenOrigin: CGPoint
    private var kind: DesktopDecorationKind = .none
    private var stringLightsMode: StringLightsMode = .warm
    private var intensity: Double = DesktopDecorationsController.defaultIntensity
    private var reduceMotion: Bool = false
    private var localWidgetFrames: [CGRect] = []
    private var elapsedTime: TimeInterval = 0

    // Snow state
    private struct Snowflake {
        var x: CGFloat
        var y: CGFloat
        var radius: CGFloat
        var speedY: CGFloat
        var driftAmplitude: CGFloat
        var driftFreq: CGFloat
        var phase: CGFloat
        var alpha: CGFloat
    }

    private struct SnowPuffParticle {
        var x: CGFloat
        var y: CGFloat
        var vx: CGFloat
        var vy: CGFloat
        var radius: CGFloat
        var life: CGFloat
        var maxLife: CGFloat
    }

    private var snowflakes: [Snowflake] = []
    private var snowDrifts = SnowDriftField()
    private var snowPuffs: [SnowPuffParticle] = []

    // Holi colour dust state
    private struct HoliCloud {
        var x: CGFloat
        var y: CGFloat
        var vx: CGFloat
        var vy: CGFloat
        var baseRadius: CGFloat
        var maxRadius: CGFloat
        var age: CGFloat
        var lifetime: CGFloat
        var colorIndex: Int
    }

    private struct HoliMote {
        var x: CGFloat
        var y: CGFloat
        var vx: CGFloat
        var vy: CGFloat
        var radius: CGFloat
        var phase: CGFloat
        var colorIndex: Int
    }

    private var holiClouds: [HoliCloud] = []
    private var holiMotes: [HoliMote] = []

    // Spring petals state
    private struct BlossomPetal {
        var x: CGFloat
        var y: CGFloat
        var vx: CGFloat
        var vy: CGFloat
        var size: CGFloat
        var angle: CGFloat
        var angularVelocity: CGFloat
        var tumblePhase: CGFloat
        var tumbleSpeed: CGFloat
        var tintIndex: Int
    }

    private var petals: [BlossomPetal] = []

    // Autumn leaves state
    private struct FallingLeaf {
        var x: CGFloat
        var y: CGFloat
        var vx: CGFloat
        var vy: CGFloat
        var size: CGFloat
        var angle: CGFloat
        var swayPhase: CGFloat
        var swayFreq: CGFloat
        var colorIndex: Int
    }

    private struct SettledLeaf {
        var x: CGFloat
        var y: CGFloat
        var size: CGFloat
        var angle: CGFloat
        var colorIndex: Int
        var age: CGFloat
        var lifetime: CGFloat
    }

    private var fallingLeaves: [FallingLeaf] = []
    private var settledLeaves: [SettledLeaf] = []

    // Monsoon rain state
    private struct RainStreak {
        var x: CGFloat
        var y: CGFloat
        var length: CGFloat
        var speed: CGFloat
        var alpha: CGFloat
    }

    private struct GlassDroplet {
        var frameIndex: Int
        var xFraction: CGFloat
        var yOffsetFromTop: CGFloat
        var radius: CGFloat
        var speed: CGFloat
        var wigglePhase: CGFloat
        var trailLength: CGFloat
    }

    private var rainStreaks: [RainStreak] = []
    private var glassDroplets: [GlassDroplet] = []

    init(frame: NSRect, screenOrigin: CGPoint) {
        self.screenOrigin = screenOrigin
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        layer?.isOpaque = false
        layer?.drawsAsynchronously = true
    }

    required init?(coder: NSCoder) {
        nil
    }

    override var isOpaque: Bool { false }
    override var isFlipped: Bool { false }

    // MARK: - Configuration & frame sync

    func configure(
        kind: DesktopDecorationKind,
        stringLightsMode: StringLightsMode,
        intensity: Double,
        reduceMotion: Bool,
        globalFrames: [CGRect]
    ) {
        let kindChanged = self.kind != kind
        let reduceChanged = self.reduceMotion != reduceMotion
        let intensityChanged = abs(self.intensity - intensity) > 0.01

        self.kind = kind
        self.stringLightsMode = stringLightsMode
        self.intensity = intensity
        self.reduceMotion = reduceMotion

        updateLocalFrames(from: globalFrames)

        if kindChanged || reduceChanged || intensityChanged {
            rebuildSimulationState()
        }
        needsDisplay = true
    }

    func updateGlobalWidgetFrames(_ globalFrames: [CGRect]) {
        updateLocalFrames(from: globalFrames)
        if kind == .snow {
            snowDrifts.updateFrames(
                localWidgetFrames,
                staticIntensity: reduceMotion ? CGFloat(intensity) : nil
            )
        } else if kind == .autumnLeaves {
            reconcileSettledLeavesForUpdatedFrames()
        } else if kind == .monsoonRain {
            rebuildGlassDroplets()
        }
        needsDisplay = true
    }

    func renderStaticSnapshot() {
        if kind == .snow {
            snowDrifts.updateFrames(localWidgetFrames, staticIntensity: CGFloat(intensity))
        }
        needsDisplay = true
    }

    func handleGlobalPointerMove(_ globalPoint: CGPoint, velocity: CGVector) {
        guard kind == .snow, !reduceMotion else { return }
        let local = CGPoint(
            x: globalPoint.x - screenOrigin.x,
            y: globalPoint.y - screenOrigin.y
        )
        let puffs = snowDrifts.brushOff(near: local)
        guard !puffs.isEmpty else { return }

        let clampedVX = max(-220, min(220, velocity.dx * 0.28))
        for burst in puffs {
            let count = min(5, max(2, Int((burst.amount * 0.8).rounded())))
            for _ in 0..<count where snowPuffs.count < 160 {
                let jitterX = CGFloat.random(in: -48...48)
                let liftY = CGFloat.random(in: 36...110)
                let maxLife = CGFloat.random(in: 0.45...0.95)
                snowPuffs.append(SnowPuffParticle(
                    x: burst.point.x + CGFloat.random(in: -5...5),
                    y: burst.point.y + CGFloat.random(in: 0...4),
                    vx: clampedVX + jitterX,
                    vy: liftY,
                    radius: CGFloat.random(in: 1.4...3.2),
                    life: maxLife,
                    maxLife: maxLife
                ))
            }
        }
        needsDisplay = true
    }

    // MARK: - Simulation stepping

    func step(dt: TimeInterval, elapsed: TimeInterval) {
        guard !reduceMotion, kind != .none else { return }
        elapsedTime = elapsed
        let stepDT = CGFloat(dt)

        switch kind {
        case .none:
            return
        case .snow:
            stepSnow(dt: dt, stepDT: stepDT)
        case .stringLights:
            break
        case .diwaliDiyas:
            break
        case .holiColourDust:
            stepHoliDust(stepDT: stepDT)
        case .halloweenCobwebs:
            break
        case .springPetals:
            stepSpringPetals(stepDT: stepDT)
        case .autumnLeaves:
            stepAutumnLeaves(stepDT: stepDT)
        case .monsoonRain:
            stepMonsoonRain(stepDT: stepDT)
        }

        needsDisplay = true
    }

    private func updateLocalFrames(from globalFrames: [CGRect]) {
        let clipBounds = bounds.insetBy(dx: -80, dy: -80)
        localWidgetFrames = globalFrames.compactMap { frame in
            let local = frame.offsetBy(dx: -screenOrigin.x, dy: -screenOrigin.y)
            guard local.width >= 20, local.height >= 20, local.intersects(clipBounds) else {
                return nil
            }
            return local
        }
    }

    private func rebuildSimulationState() {
        snowflakes.removeAll()
        snowPuffs.removeAll()
        holiClouds.removeAll()
        holiMotes.removeAll()
        petals.removeAll()
        fallingLeaves.removeAll()
        settledLeaves.removeAll()
        rainStreaks.removeAll()
        glassDroplets.removeAll()

        let width = max(320, bounds.width)
        let height = max(240, bounds.height)
        let areaScale = Double(min(2.0, max(0.5, (width * height) / (1440.0 * 900.0))))
        let density = intensity * areaScale

        switch kind {
        case .none, .stringLights, .diwaliDiyas, .halloweenCobwebs:
            break

        case .snow:
            snowDrifts.updateFrames(
                localWidgetFrames,
                staticIntensity: reduceMotion ? CGFloat(intensity) : nil
            )
            let count = reduceMotion ? max(16, Int(28 * density)) : max(36, Int(90 * density))
            snowflakes = (0..<count).map { _ in
                makeSnowflake(width: width, height: height, randomY: true)
            }

        case .holiColourDust:
            let cloudCount = reduceMotion ? max(6, Int(8 * density)) : max(8, Int(14 * density))
            holiClouds = (0..<cloudCount).map { idx in
                makeHoliCloud(width: width, height: height, colorIndex: idx % 5, randomAge: true)
            }
            let moteCount = reduceMotion ? max(18, Int(24 * density)) : max(34, Int(64 * density))
            holiMotes = (0..<moteCount).map { idx in
                HoliMote(
                    x: CGFloat.random(in: 0...width),
                    y: CGFloat.random(in: 0...height),
                    vx: CGFloat.random(in: -14...18),
                    vy: CGFloat.random(in: -8...12),
                    radius: CGFloat.random(in: 1.5...3.8),
                    phase: CGFloat.random(in: 0...(2 * .pi)),
                    colorIndex: idx % 5
                )
            }

        case .springPetals:
            let count = reduceMotion ? max(14, Int(22 * density)) : max(24, Int(48 * density))
            petals = (0..<count).map { idx in
                makeBlossomPetal(width: width, height: height, tintIndex: idx % 3, randomY: true)
            }

        case .autumnLeaves:
            let count = reduceMotion ? max(10, Int(16 * density)) : max(18, Int(36 * density))
            fallingLeaves = (0..<count).map { idx in
                makeFallingLeaf(width: width, height: height, colorIndex: idx % 4, randomY: true)
            }
            if reduceMotion {
                seedStaticAutumnLeaves()
            }

        case .monsoonRain:
            let streakCount = reduceMotion ? max(24, Int(36 * density)) : max(55, Int(115 * density))
            rainStreaks = (0..<streakCount).map { _ in
                makeRainStreak(width: width, height: height, randomY: true)
            }
            rebuildGlassDroplets()
        }
    }

    // MARK: - 1. Snow simulation

    private func makeSnowflake(width: CGFloat, height: CGFloat, randomY: Bool) -> Snowflake {
        let depth = CGFloat.random(in: 0.25...1.0)
        return Snowflake(
            x: CGFloat.random(in: 0...width),
            y: randomY ? CGFloat.random(in: 0...height) : height + CGFloat.random(in: 4...42),
            radius: 1.4 + depth * 3.1,
            speedY: 22 + depth * 46,
            driftAmplitude: 8 + depth * 18,
            driftFreq: CGFloat.random(in: 0.7...1.8),
            phase: CGFloat.random(in: 0...(2 * .pi)),
            alpha: 0.42 + depth * 0.50
        )
    }

    private func stepSnow(dt: TimeInterval, stepDT: CGFloat) {
        let width = max(1, bounds.width)
        let height = max(1, bounds.height)
        let time = CGFloat(elapsedTime)

        for idx in snowflakes.indices {
            let prevY = snowflakes[idx].y
            let sway = sin(time * snowflakes[idx].driftFreq + snowflakes[idx].phase)
                * snowflakes[idx].driftAmplitude * stepDT
            snowflakes[idx].x += sway
            snowflakes[idx].y -= snowflakes[idx].speedY * stepDT

            if snowflakes[idx].x < -12 { snowflakes[idx].x = width + 10 }
            if snowflakes[idx].x > width + 12 { snowflakes[idx].x = -10 }

            let deposit = snowflakes[idx].radius * 0.52 * CGFloat(0.65 + 0.55 * intensity)
            if snowDrifts.collideFlake(
                x: snowflakes[idx].x,
                previousY: prevY,
                nextY: snowflakes[idx].y,
                amount: deposit
            ) {
                snowflakes[idx] = makeSnowflake(width: width, height: height, randomY: false)
                continue
            }

            if snowflakes[idx].y < -12 {
                snowflakes[idx] = makeSnowflake(width: width, height: height, randomY: false)
            }
        }

        // Gradual natural melting so drifts gently subside when left alone.
        snowDrifts.applyMelt(dt: dt, linearRate: 0.14, decayRate: 0.025)

        // Update cursor-brushed scatter puffs.
        var alive: [SnowPuffParticle] = []
        alive.reserveCapacity(snowPuffs.count)
        for var puff in snowPuffs {
            puff.life -= stepDT
            guard puff.life > 0 else { continue }
            puff.x += puff.vx * stepDT
            puff.y += puff.vy * stepDT
            puff.vy -= 185 * stepDT
            puff.vx *= pow(0.45, stepDT)
            alive.append(puff)
        }
        snowPuffs = alive
    }

    // MARK: - 4. Holi colour dust simulation

    private func makeHoliCloud(
        width: CGFloat,
        height: CGFloat,
        colorIndex: Int,
        randomAge: Bool
    ) -> HoliCloud {
        let lifetime = CGFloat.random(in: 8.5...15.0)
        return HoliCloud(
            x: CGFloat.random(in: 40...max(60, width - 40)),
            y: CGFloat.random(in: 40...max(60, height - 40)),
            vx: CGFloat.random(in: -12...16),
            vy: CGFloat.random(in: -6...10),
            baseRadius: CGFloat.random(in: 36...72),
            maxRadius: CGFloat.random(in: 110...210),
            age: randomAge ? CGFloat.random(in: 0...lifetime) : 0,
            lifetime: lifetime,
            colorIndex: colorIndex
        )
    }

    private func stepHoliDust(stepDT: CGFloat) {
        let width = max(1, bounds.width)
        let height = max(1, bounds.height)

        for idx in holiClouds.indices {
            holiClouds[idx].age += stepDT
            holiClouds[idx].x += holiClouds[idx].vx * stepDT
            holiClouds[idx].y += holiClouds[idx].vy * stepDT
            if holiClouds[idx].age >= holiClouds[idx].lifetime {
                holiClouds[idx] = makeHoliCloud(
                    width: width,
                    height: height,
                    colorIndex: (holiClouds[idx].colorIndex + 1) % 5,
                    randomAge: false
                )
            }
        }

        let time = CGFloat(elapsedTime)
        for idx in holiMotes.indices {
            holiMotes[idx].x += (holiMotes[idx].vx + sin(time + holiMotes[idx].phase) * 6) * stepDT
            holiMotes[idx].y += (holiMotes[idx].vy + cos(time * 0.8 + holiMotes[idx].phase) * 4) * stepDT
            if holiMotes[idx].x < -10 { holiMotes[idx].x = width + 8 }
            if holiMotes[idx].x > width + 10 { holiMotes[idx].x = -8 }
            if holiMotes[idx].y < -10 { holiMotes[idx].y = height + 8 }
            if holiMotes[idx].y > height + 10 { holiMotes[idx].y = -8 }
        }
    }

    // MARK: - 6. Spring petals simulation

    private func makeBlossomPetal(
        width: CGFloat,
        height: CGFloat,
        tintIndex: Int,
        randomY: Bool
    ) -> BlossomPetal {
        BlossomPetal(
            x: randomY ? CGFloat.random(in: 0...width) : CGFloat.random(in: -width * 0.2...width),
            y: randomY ? CGFloat.random(in: 0...height) : height + CGFloat.random(in: 8...56),
            vx: CGFloat.random(in: 18...42),
            vy: CGFloat.random(in: 24...52),
            size: CGFloat.random(in: 5.5...10.5),
            angle: CGFloat.random(in: 0...(2 * .pi)),
            angularVelocity: CGFloat.random(in: -1.6...1.6),
            tumblePhase: CGFloat.random(in: 0...(2 * .pi)),
            tumbleSpeed: CGFloat.random(in: 1.4...3.2),
            tintIndex: tintIndex
        )
    }

    private func stepSpringPetals(stepDT: CGFloat) {
        let width = max(1, bounds.width)
        let height = max(1, bounds.height)
        let breeze = sin(CGFloat(elapsedTime) * 0.55) * 14

        for idx in petals.indices {
            petals[idx].x += (petals[idx].vx + breeze) * stepDT
            petals[idx].y -= petals[idx].vy * stepDT
            petals[idx].angle += petals[idx].angularVelocity * stepDT
            petals[idx].tumblePhase += petals[idx].tumbleSpeed * stepDT

            if petals[idx].y < -18 || petals[idx].x > width + 24 {
                petals[idx] = makeBlossomPetal(
                    width: width,
                    height: height,
                    tintIndex: petals[idx].tintIndex,
                    randomY: false
                )
            }
        }
    }

    // MARK: - 7. Autumn leaves simulation

    private func makeFallingLeaf(
        width: CGFloat,
        height: CGFloat,
        colorIndex: Int,
        randomY: Bool
    ) -> FallingLeaf {
        FallingLeaf(
            x: CGFloat.random(in: 0...width),
            y: randomY ? CGFloat.random(in: 0...height) : height + CGFloat.random(in: 12...64),
            vx: CGFloat.random(in: -10...22),
            vy: CGFloat.random(in: 26...56),
            size: CGFloat.random(in: 8...14.5),
            angle: CGFloat.random(in: 0...(2 * .pi)),
            swayPhase: CGFloat.random(in: 0...(2 * .pi)),
            swayFreq: CGFloat.random(in: 1.0...2.2),
            colorIndex: colorIndex
        )
    }

    private func seedStaticAutumnLeaves() {
        settledLeaves.removeAll()
        for frame in localWidgetFrames {
            let count = max(3, min(10, Int((frame.width / 46.0).rounded())))
            for i in 0..<count {
                let frac = (CGFloat(i) + 0.5) / CGFloat(count)
                settledLeaves.append(SettledLeaf(
                    x: frame.minX + 10 + (frame.width - 20) * frac,
                    y: frame.maxY + CGFloat(i % 3) * 1.5,
                    size: 9.0 + CGFloat(i % 3) * 1.8,
                    angle: CGFloat((i * 37) % 100) * 0.04 - 2.0,
                    colorIndex: i % 4,
                    age: 0,
                    lifetime: 999
                ))
            }
        }
    }

    private func reconcileSettledLeavesForUpdatedFrames() {
        if reduceMotion {
            seedStaticAutumnLeaves()
            return
        }
        settledLeaves.removeAll { leaf in
            !localWidgetFrames.contains { frame in
                leaf.x >= frame.minX - 6 && leaf.x <= frame.maxX + 6
                    && abs(leaf.y - frame.maxY) <= 14
            }
        }
    }

    private func stepAutumnLeaves(stepDT: CGFloat) {
        let width = max(1, bounds.width)
        let height = max(1, bounds.height)
        let time = CGFloat(elapsedTime)

        for idx in fallingLeaves.indices {
            let prevY = fallingLeaves[idx].y
            let glide = sin(time * fallingLeaves[idx].swayFreq + fallingLeaves[idx].swayPhase) * 28
            fallingLeaves[idx].x += (fallingLeaves[idx].vx + glide) * stepDT
            fallingLeaves[idx].y -= fallingLeaves[idx].vy * stepDT
            fallingLeaves[idx].angle += cos(time * fallingLeaves[idx].swayFreq + fallingLeaves[idx].swayPhase) * 1.4 * stepDT

            if fallingLeaves[idx].x < -20 { fallingLeaves[idx].x = width + 18 }
            if fallingLeaves[idx].x > width + 20 { fallingLeaves[idx].x = -18 }

            // Collect leaves along visible photo frames' top edges.
            var landed = false
            for frame in localWidgetFrames {
                guard fallingLeaves[idx].x >= frame.minX + 6,
                      fallingLeaves[idx].x <= frame.maxX - 6 else { continue }
                if prevY >= frame.maxY - 2 && fallingLeaves[idx].y <= frame.maxY + 4 {
                    if settledLeaves.count < max(24, localWidgetFrames.count * 14) {
                        settledLeaves.append(SettledLeaf(
                            x: fallingLeaves[idx].x,
                            y: frame.maxY + CGFloat.random(in: -1...4),
                            size: fallingLeaves[idx].size,
                            angle: CGFloat.random(in: -0.75...0.75),
                            colorIndex: fallingLeaves[idx].colorIndex,
                            age: 0,
                            lifetime: CGFloat.random(in: 22...38)
                        ))
                    }
                    fallingLeaves[idx] = makeFallingLeaf(
                        width: width,
                        height: height,
                        colorIndex: fallingLeaves[idx].colorIndex,
                        randomY: false
                    )
                    landed = true
                    break
                }
            }
            if landed { continue }

            if fallingLeaves[idx].y < -22 {
                fallingLeaves[idx] = makeFallingLeaf(
                    width: width,
                    height: height,
                    colorIndex: fallingLeaves[idx].colorIndex,
                    randomY: false
                )
            }
        }

        // Gently age out old settled leaves so ledges never become cluttered solid bars.
        settledLeaves = settledLeaves.compactMap { leaf in
            var next = leaf
            next.age += stepDT
            return next.age < next.lifetime ? next : nil
        }
    }

    // MARK: - 8. Monsoon rain simulation

    private func makeRainStreak(width: CGFloat, height: CGFloat, randomY: Bool) -> RainStreak {
        let depth = CGFloat.random(in: 0.35...1.0)
        return RainStreak(
            x: CGFloat.random(in: -80...(width + 120)),
            y: randomY ? CGFloat.random(in: 0...height) : height + CGFloat.random(in: 10...120),
            length: 16 + depth * 26,
            speed: 480 + depth * 360,
            alpha: 0.14 + depth * 0.24
        )
    }

    private func rebuildGlassDroplets() {
        glassDroplets.removeAll()
        guard !localWidgetFrames.isEmpty else { return }
        let basePerFrame = reduceMotion ? 7 : max(6, Int((12.0 * intensity).rounded()))
        for (frameIdx, frame) in localWidgetFrames.enumerated() {
            let scaledCount = max(4, min(22, Int(CGFloat(basePerFrame) * max(0.6, frame.width / 240.0))))
            for _ in 0..<scaledCount {
                glassDroplets.append(GlassDroplet(
                    frameIndex: frameIdx,
                    xFraction: CGFloat.random(in: 0.05...0.95),
                    yOffsetFromTop: CGFloat.random(in: 4...max(12, frame.height - 8)),
                    radius: CGFloat.random(in: 2.0...4.3),
                    speed: CGFloat.random(in: 16...58),
                    wigglePhase: CGFloat.random(in: 0...(2 * .pi)),
                    trailLength: CGFloat.random(in: 10...34)
                ))
            }
        }
    }

    private func stepMonsoonRain(stepDT: CGFloat) {
        let width = max(1, bounds.width)
        let height = max(1, bounds.height)
        // ~13-degree monsoon slant from upper right toward lower left.
        let slantRatio: CGFloat = -0.23

        for idx in rainStreaks.indices {
            let dy = rainStreaks[idx].speed * stepDT
            rainStreaks[idx].y -= dy
            rainStreaks[idx].x += dy * slantRatio
            if rainStreaks[idx].y < -40 || rainStreaks[idx].x < -100 {
                rainStreaks[idx] = makeRainStreak(width: width, height: height, randomY: false)
            }
        }

        let time = CGFloat(elapsedTime)
        for idx in glassDroplets.indices {
            let frameIdx = glassDroplets[idx].frameIndex
            guard localWidgetFrames.indices.contains(frameIdx) else { continue }
            let frame = localWidgetFrames[frameIdx]
            // Raindrops pause briefly then accelerate downward with slight glass tension stutter.
            let surge = 0.55 + 0.45 * max(0, sin(time * 2.1 + glassDroplets[idx].wigglePhase))
            glassDroplets[idx].yOffsetFromTop += glassDroplets[idx].speed * surge * stepDT
            glassDroplets[idx].xFraction += sin(time * 1.4 + glassDroplets[idx].wigglePhase) * 0.002 * stepDT
            glassDroplets[idx].xFraction = min(0.96, max(0.04, glassDroplets[idx].xFraction))

            if glassDroplets[idx].yOffsetFromTop > frame.height - 6 {
                glassDroplets[idx].yOffsetFromTop = CGFloat.random(in: 3...16)
                glassDroplets[idx].xFraction = CGFloat.random(in: 0.05...0.95)
                glassDroplets[idx].radius = CGFloat.random(in: 2.0...4.3)
                glassDroplets[idx].speed = CGFloat.random(in: 16...58)
            }
        }
    }

    // MARK: - Core Graphics drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.clear(dirtyRect)
        guard kind != .none else { return }

        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)

        switch kind {
        case .none:
            break
        case .snow:
            drawSnow(in: ctx)
        case .stringLights:
            drawStringLights(in: ctx)
        case .diwaliDiyas:
            drawDiwaliDiyas(in: ctx)
        case .holiColourDust:
            drawHoliDust(in: ctx)
        case .halloweenCobwebs:
            drawHalloweenCobwebs(in: ctx)
        case .springPetals:
            drawSpringPetals(in: ctx)
        case .autumnLeaves:
            drawAutumnLeaves(in: ctx)
        case .monsoonRain:
            drawMonsoonRain(in: ctx)
        }
    }

    // MARK: - Draw 1: Snow

    private func drawSnow(in ctx: CGContext) {
        let intensityScale = CGFloat(0.55 + 0.45 * intensity)

        // Settled drifts along the top edge of every visible photo frame.
        for drift in snowDrifts.drifts where drift.totalSnow > 0.2 {
            drawSnowDrift(drift, in: ctx)
        }

        // Falling snowflakes.
        for flake in snowflakes {
            let alpha = flake.alpha * intensityScale
            let rect = CGRect(
                x: flake.x - flake.radius,
                y: flake.y - flake.radius,
                width: flake.radius * 2,
                height: flake.radius * 2
            )
            // Soft outer halo on foreground flakes.
            if flake.radius >= 2.8 {
                ctx.setFillColor(rgba(0.92, 0.96, 1.0, alpha * 0.28))
                ctx.fillEllipse(in: rect.insetBy(dx: -1.4, dy: -1.4))
            }
            ctx.setFillColor(rgba(1.0, 1.0, 1.0, alpha))
            ctx.fillEllipse(in: rect)
        }

        // Cursor-brushed scatter puffs.
        for puff in snowPuffs {
            let lifeFraction = max(0, puff.life / max(0.01, puff.maxLife))
            ctx.setFillColor(rgba(1.0, 1.0, 1.0, lifeFraction * 0.9))
            let rect = CGRect(
                x: puff.x - puff.radius,
                y: puff.y - puff.radius,
                width: puff.radius * 2,
                height: puff.radius * 2
            )
            ctx.fillEllipse(in: rect)
        }
    }

    private func drawSnowDrift(_ drift: FrameSnowDrift, in ctx: CGContext) {
        let frame = drift.frame
        let depths = drift.depths
        guard !depths.isEmpty else { return }

        // Split into contiguous non-zero snow segments so brushed gaps expose crisp frame top edge.
        var idx = 0
        while idx < depths.count {
            while idx < depths.count && depths[idx] <= 0.1 { idx += 1 }
            guard idx < depths.count else { break }
            let start = idx
            while idx < depths.count && depths[idx] > 0.1 { idx += 1 }
            let end = idx - 1

            let leftX = frame.minX + CGFloat(start) * drift.binWidth
            let rightX = min(frame.maxX, frame.minX + CGFloat(end + 1) * drift.binWidth)
            let baseY = frame.maxY - 2.0

            let path = CGMutablePath()
            path.move(to: CGPoint(x: leftX, y: baseY))

            var points: [CGPoint] = []
            points.reserveCapacity(end - start + 3)
            points.append(CGPoint(x: leftX, y: frame.maxY + 0.5))
            for bin in start...end {
                let cx = min(frame.maxX, frame.minX + (CGFloat(bin) + 0.5) * drift.binWidth)
                points.append(CGPoint(x: cx, y: frame.maxY + depths[bin]))
            }
            points.append(CGPoint(x: rightX, y: frame.maxY + 0.5))

            path.addLine(to: points[0])
            for pIdx in 1..<points.count {
                let prev = points[pIdx - 1]
                let curr = points[pIdx]
                let mid = CGPoint(x: (prev.x + curr.x) * 0.5, y: (prev.y + curr.y) * 0.5)
                path.addQuadCurve(to: mid, control: prev)
            }
            if let last = points.last {
                path.addLine(to: last)
            }
            path.addLine(to: CGPoint(x: rightX, y: baseY))
            path.closeSubpath()

            ctx.saveGState()
            ctx.setShadow(
                offset: CGSize(width: 0, height: -1.5),
                blur: 3.0,
                color: rgba(0.10, 0.16, 0.28, 0.24)
            )
            ctx.addPath(path)
            ctx.clip()

            if let gradient = CGGradient(
                colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                colors: [
                    rgba(1.0, 1.0, 1.0, 0.96),
                    rgba(0.91, 0.95, 0.99, 0.94),
                ] as CFArray,
                locations: [0.0, 1.0]
            ) {
                ctx.drawLinearGradient(
                    gradient,
                    start: CGPoint(x: frame.midX, y: frame.maxY + FrameSnowDrift.maxDepth),
                    end: CGPoint(x: frame.midX, y: baseY),
                    options: []
                )
            }
            ctx.restoreGState()
        }
    }

    // MARK: - Draw 2: String Lights

    private func drawStringLights(in ctx: CGContext) {
        let spans: [(start: CGPoint, end: CGPoint)]
        if !localWidgetFrames.isEmpty {
            spans = localWidgetFrames.map { frame in
                (
                    start: CGPoint(x: frame.minX - 4, y: frame.maxY + 1),
                    end: CGPoint(x: frame.maxX + 4, y: frame.maxY + 1)
                )
            }
        } else {
            let y = max(40, bounds.height - 28)
            spans = [(
                start: CGPoint(x: 16, y: y),
                end: CGPoint(x: max(100, bounds.width - 16), y: y)
            )]
        }

        var globalBulbIndex = 0
        for span in spans {
            let totalWidth = max(40, span.end.x - span.start.x)
            let swagCount = max(1, Int((totalWidth / 220.0).rounded()))
            let swagWidth = totalWidth / CGFloat(swagCount)
            let sag = min(18, max(7, swagWidth * 0.085))

            // Draw dark draped cord.
            let cordPath = CGMutablePath()
            for s in 0..<swagCount {
                let p0 = CGPoint(x: span.start.x + CGFloat(s) * swagWidth, y: span.start.y)
                let p2 = CGPoint(x: p0.x + swagWidth, y: span.end.y)
                let ctrl = CGPoint(x: (p0.x + p2.x) * 0.5, y: p0.y - sag * 2.0)
                if s == 0 { cordPath.move(to: p0) }
                cordPath.addQuadCurve(to: p2, control: ctrl)
            }

            ctx.saveGState()
            ctx.setShadow(offset: CGSize(width: 0, height: -1), blur: 2, color: rgba(0, 0, 0, 0.32))
            ctx.addPath(cordPath)
            ctx.setStrokeColor(rgba(0.14, 0.14, 0.13, 0.88))
            ctx.setLineWidth(1.6)
            ctx.strokePath()
            ctx.restoreGState()

            // Place glowing bulbs evenly along each catenary swag.
            let spacing: CGFloat = max(24, min(38, 34 - CGFloat(intensity) * 8))
            let bulbsPerSwag = max(3, Int((swagWidth / spacing).rounded()))

            for s in 0..<swagCount {
                let p0 = CGPoint(x: span.start.x + CGFloat(s) * swagWidth, y: span.start.y)
                let p2 = CGPoint(x: p0.x + swagWidth, y: span.end.y)
                let ctrl = CGPoint(x: (p0.x + p2.x) * 0.5, y: p0.y - sag * 2.0)

                for b in 0..<bulbsPerSwag {
                    let t = (CGFloat(b) + 0.5) / CGFloat(bulbsPerSwag)
                    let oneMinusT = 1.0 - t
                    let x = oneMinusT * oneMinusT * p0.x + 2 * oneMinusT * t * ctrl.x + t * t * p2.x
                    let y = oneMinusT * oneMinusT * p0.y + 2 * oneMinusT * t * ctrl.y + t * t * p2.y

                    drawStringLightBulb(
                        at: CGPoint(x: x, y: y - 4.5),
                        wirePoint: CGPoint(x: x, y: y),
                        bulbIndex: globalBulbIndex,
                        in: ctx
                    )
                    globalBulbIndex += 1
                }
            }
        }
    }

    private func drawStringLightBulb(
        at center: CGPoint,
        wirePoint: CGPoint,
        bulbIndex: Int,
        in ctx: CGContext
    ) {
        let palette: [(CGFloat, CGFloat, CGFloat)] = [
            (1.00, 0.36, 0.34), // warm ruby
            (1.00, 0.78, 0.24), // golden amber
            (0.28, 0.82, 0.48), // emerald
            (0.32, 0.66, 1.00), // cobalt blue
            (1.00, 0.52, 0.32), // warm coral
        ]

        let rgb: (CGFloat, CGFloat, CGFloat)
        var brightness: CGFloat = 1.0
        let t = reduceMotion ? 0.0 : elapsedTime

        switch stringLightsMode {
        case .warm:
            rgb = (1.0, 0.80, 0.44)
            brightness = reduceMotion ? 0.92 : CGFloat(0.86 + 0.14 * sin(t * 1.4 + Double(bulbIndex) * 0.9))

        case .multicolour:
            rgb = palette[bulbIndex % palette.count]
            brightness = reduceMotion ? 0.92 : CGFloat(0.88 + 0.12 * sin(t * 1.6 + Double(bulbIndex) * 1.1))

        case .twinkle:
            rgb = (bulbIndex % 3 == 0) ? (1.0, 0.92, 0.70) : (1.0, 0.78, 0.38)
            if reduceMotion {
                brightness = (bulbIndex % 2 == 0) ? 0.96 : 0.60
            } else {
                let wave = 0.5 + 0.5 * sin(t * 3.4 + Double(bulbIndex) * 2.17)
                let sparkle = pow(max(0, sin(t * 1.9 + Double(bulbIndex) * 3.7)), 4)
                brightness = CGFloat(0.32 + 0.54 * wave + 0.26 * sparkle)
            }

        case .chase:
            rgb = palette[bulbIndex % palette.count]
            if reduceMotion {
                brightness = (bulbIndex % 3 == 0) ? 1.0 : 0.45
            } else {
                let phase = (t * 4.5 - Double(bulbIndex) * 0.55).truncatingRemainder(dividingBy: 4.0)
                let wrapped = phase < 0 ? phase + 4.0 : phase
                let pulse = max(0.0, 1.0 - abs(wrapped - 1.0))
                brightness = CGFloat(0.28 + 0.72 * pulse)
            }
        }

        let effectiveGlow = min(1.0, brightness * CGFloat(0.55 + 0.55 * intensity))

        // Radial light bloom.
        let glowRadius = 11.0 + effectiveGlow * 13.0
        if let glow = CGGradient(
            colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
            colors: [
                rgba(rgb.0, rgb.1, rgb.2, 0.50 * effectiveGlow),
                rgba(rgb.0, rgb.1, rgb.2, 0.16 * effectiveGlow),
                rgba(rgb.0, rgb.1, rgb.2, 0.0),
            ] as CFArray,
            locations: [0.0, 0.45, 1.0]
        ) {
            ctx.drawRadialGradient(
                glow,
                startCenter: center,
                startRadius: 1,
                endCenter: center,
                endRadius: glowRadius,
                options: []
            )
        }

        // Socket cap attaching bulb to cord.
        ctx.setFillColor(rgba(0.16, 0.16, 0.15, 0.94))
        ctx.fill(CGRect(x: wirePoint.x - 2.0, y: wirePoint.y - 2.8, width: 4.0, height: 3.0))

        // Bulb glass body.
        let bulbRect = CGRect(x: center.x - 3.3, y: center.y - 4.0, width: 6.6, height: 7.4)
        ctx.setFillColor(rgba(
            min(1, rgb.0 * (0.45 + 0.55 * brightness)),
            min(1, rgb.1 * (0.45 + 0.55 * brightness)),
            min(1, rgb.2 * (0.45 + 0.55 * brightness)),
            0.94
        ))
        ctx.fillEllipse(in: bulbRect)

        // Luminous filament highlight.
        let coreRect = CGRect(x: center.x - 1.4, y: center.y - 1.4, width: 2.8, height: 3.0)
        ctx.setFillColor(rgba(1.0, 0.99, 0.94, 0.85 * brightness))
        ctx.fillEllipse(in: coreRect)
    }

    // MARK: - Draw 3: Diwali Diyas

    private func drawDiwaliDiyas(in ctx: CGContext) {
        var lampPositions: [CGPoint] = []

        if !localWidgetFrames.isEmpty {
            for frame in localWidgetFrames {
                let bottomCount = max(2, min(4, Int((frame.width / 115.0).rounded())))
                for i in 0..<bottomCount {
                    let frac = bottomCount == 1 ? 0.5 : (CGFloat(i) + 0.5) / CGFloat(bottomCount)
                    lampPositions.append(CGPoint(
                        x: frame.minX + 18 + max(0, frame.width - 36) * frac,
                        y: frame.minY + 3
                    ))
                }
                if frame.width >= 220 && frame.height >= 160 {
                    lampPositions.append(CGPoint(x: frame.minX + 24, y: frame.maxY + 2))
                    lampPositions.append(CGPoint(x: frame.maxX - 24, y: frame.maxY + 2))
                }
            }
        } else {
            let count = max(4, min(9, Int((bounds.width / 180.0).rounded())))
            for i in 0..<count {
                let frac = (CGFloat(i) + 0.5) / CGFloat(count)
                lampPositions.append(CGPoint(x: 60 + max(0, bounds.width - 120) * frac, y: 76))
            }
        }

        for (index, base) in lampPositions.enumerated() {
            drawSingleDiya(at: base, index: index, in: ctx)
        }
    }

    private func drawSingleDiya(at base: CGPoint, index: Int, in ctx: CGContext) {
        let t = reduceMotion ? 0.0 : elapsedTime
        let phase = Double(index) * 1.73
        let flicker = reduceMotion
            ? 1.0
            : CGFloat(0.88 + 0.09 * sin(t * 7.8 + phase) + 0.05 * sin(t * 14.3 + phase * 1.9))
        let sway = reduceMotion
            ? 0.0
            : CGFloat(sin(t * 5.2 + phase) * 1.25 + sin(t * 11.4 + phase) * 0.45)

        let flameBase = CGPoint(x: base.x, y: base.y + 8.5)
        let glowCenter = CGPoint(x: flameBase.x + sway * 0.5, y: flameBase.y + 7.5)
        let glowRadius = (22.0 + 18.0 * CGFloat(intensity)) * flicker

        // Soft warm golden radial glow.
        if let aura = CGGradient(
            colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
            colors: [
                rgba(1.00, 0.78, 0.26, 0.44 * CGFloat(intensity) * flicker),
                rgba(0.98, 0.52, 0.12, 0.16 * CGFloat(intensity) * flicker),
                rgba(0.96, 0.40, 0.08, 0.0),
            ] as CFArray,
            locations: [0.0, 0.45, 1.0]
        ) {
            ctx.drawRadialGradient(
                aura,
                startCenter: glowCenter,
                startRadius: 2,
                endCenter: glowCenter,
                endRadius: glowRadius,
                options: []
            )
        }

        // Handcrafted terracotta clay bowl.
        let bowlPath = CGMutablePath()
        bowlPath.move(to: CGPoint(x: base.x - 11.5, y: base.y + 7.5))
        bowlPath.addQuadCurve(
            to: CGPoint(x: base.x, y: base.y + 1.0),
            control: CGPoint(x: base.x - 9.0, y: base.y + 1.2)
        )
        bowlPath.addQuadCurve(
            to: CGPoint(x: base.x + 11.5, y: base.y + 7.5),
            control: CGPoint(x: base.x + 9.0, y: base.y + 1.2)
        )
        bowlPath.addQuadCurve(
            to: CGPoint(x: base.x - 11.5, y: base.y + 7.5),
            control: CGPoint(x: base.x, y: base.y + 10.2)
        )
        bowlPath.closeSubpath()

        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -1.5), blur: 3, color: rgba(0, 0, 0, 0.34))
        ctx.addPath(bowlPath)
        ctx.clip()
        if let clay = CGGradient(
            colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
            colors: [
                rgba(0.79, 0.39, 0.20, 0.98),
                rgba(0.55, 0.22, 0.11, 0.98),
            ] as CFArray,
            locations: [0.0, 1.0]
        ) {
            ctx.drawLinearGradient(
                clay,
                start: CGPoint(x: base.x, y: base.y + 10),
                end: CGPoint(x: base.x, y: base.y),
                options: []
            )
        }
        ctx.restoreGState()

        // Decorative warm gold lip highlight and oil pool.
        ctx.setStrokeColor(rgba(0.92, 0.72, 0.34, 0.85))
        ctx.setLineWidth(1.1)
        ctx.strokeEllipse(in: CGRect(x: base.x - 9.2, y: base.y + 5.6, width: 18.4, height: 3.4))

        ctx.setFillColor(rgba(0.28, 0.14, 0.08, 0.88))
        ctx.fillEllipse(in: CGRect(x: base.x - 7.4, y: base.y + 6.0, width: 14.8, height: 2.5))

        // Outer saffron teardrop flame.
        let flameHeight = 13.5 * flicker
        let flameWidth: CGFloat = 4.6
        let outerFlame = CGMutablePath()
        outerFlame.move(to: flameBase)
        outerFlame.addQuadCurve(
            to: CGPoint(x: flameBase.x + sway, y: flameBase.y + flameHeight),
            control: CGPoint(x: flameBase.x - flameWidth, y: flameBase.y + flameHeight * 0.45)
        )
        outerFlame.addQuadCurve(
            to: flameBase,
            control: CGPoint(x: flameBase.x + flameWidth, y: flameBase.y + flameHeight * 0.45)
        )
        outerFlame.closeSubpath()
        ctx.addPath(outerFlame)
        ctx.setFillColor(rgba(1.0, 0.50, 0.10, 0.92))
        ctx.fillPath()

        // Inner golden flame & bright wick core.
        let innerHeight = flameHeight * 0.68
        let innerFlame = CGMutablePath()
        innerFlame.move(to: CGPoint(x: flameBase.x, y: flameBase.y + 1.0))
        innerFlame.addQuadCurve(
            to: CGPoint(x: flameBase.x + sway * 0.65, y: flameBase.y + innerHeight),
            control: CGPoint(x: flameBase.x - 2.5, y: flameBase.y + innerHeight * 0.5)
        )
        innerFlame.addQuadCurve(
            to: CGPoint(x: flameBase.x, y: flameBase.y + 1.0),
            control: CGPoint(x: flameBase.x + 2.5, y: flameBase.y + innerHeight * 0.5)
        )
        innerFlame.closeSubpath()
        ctx.addPath(innerFlame)
        ctx.setFillColor(rgba(1.0, 0.88, 0.36, 0.96))
        ctx.fillPath()

        ctx.setFillColor(rgba(1.0, 0.98, 0.88, 0.96))
        ctx.fillEllipse(in: CGRect(x: flameBase.x - 1.3, y: flameBase.y + 1.6, width: 2.6, height: 4.0))
    }

    // MARK: - Draw 4: Holi Colour Dust

    private func drawHoliDust(in ctx: CGContext) {
        let pigments: [(CGFloat, CGFloat, CGFloat)] = [
            (1.00, 0.48, 0.05), // saffron
            (0.91, 0.12, 0.46), // vibrant magenta
            (0.02, 0.72, 0.78), // turquoise
            (1.00, 0.74, 0.04), // marigold
            (0.72, 0.22, 0.84), // festive violet-pink
        ]

        let alphaScale = CGFloat(0.28 + 0.38 * intensity)

        for cloud in holiClouds {
            let lifeFrac = reduceMotion ? 0.5 : min(1.0, max(0.0, cloud.age / max(0.1, cloud.lifetime)))
            let envelope = sin(lifeFrac * .pi)
            let radius = cloud.baseRadius + (cloud.maxRadius - cloud.baseRadius) * lifeFrac
            let rgb = pigments[cloud.colorIndex % pigments.count]
            let center = CGPoint(x: cloud.x, y: cloud.y)

            if let gradient = CGGradient(
                colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                colors: [
                    rgba(rgb.0, rgb.1, rgb.2, 0.34 * envelope * alphaScale),
                    rgba(rgb.0, rgb.1, rgb.2, 0.14 * envelope * alphaScale),
                    rgba(rgb.0, rgb.1, rgb.2, 0.0),
                ] as CFArray,
                locations: [0.0, 0.52, 1.0]
            ) {
                ctx.drawRadialGradient(
                    gradient,
                    startCenter: center,
                    startRadius: 0,
                    endCenter: center,
                    endRadius: radius,
                    options: []
                )
            }
        }

        for mote in holiMotes {
            let rgb = pigments[mote.colorIndex % pigments.count]
            let shimmer = reduceMotion ? 0.65 : CGFloat(0.45 + 0.45 * sin(CGFloat(elapsedTime) * 1.8 + mote.phase))
            ctx.setFillColor(rgba(rgb.0, rgb.1, rgb.2, shimmer * alphaScale * 1.15))
            let rect = CGRect(
                x: mote.x - mote.radius,
                y: mote.y - mote.radius,
                width: mote.radius * 2,
                height: mote.radius * 2
            )
            ctx.fillEllipse(in: rect)
        }
    }

    // MARK: - Draw 5: Halloween Cobwebs

    private func drawHalloweenCobwebs(in ctx: CGContext) {
        let targets: [CGRect] = localWidgetFrames.isEmpty
            ? [bounds.insetBy(dx: 8, dy: 28)]
            : localWidgetFrames

        for (index, frame) in targets.enumerated() {
            let webRadius = min(76, max(32, min(frame.width, frame.height) * 0.34))
            let drawLeft = index % 2 == 0 || frame.width >= 200
            let drawRight = index % 2 == 1 || frame.width >= 200

            if drawLeft {
                drawCornerCobweb(
                    corner: CGPoint(x: frame.minX, y: frame.maxY),
                    radius: webRadius,
                    isRightCorner: false,
                    in: ctx
                )
            }
            if drawRight {
                drawCornerCobweb(
                    corner: CGPoint(x: frame.maxX, y: frame.maxY),
                    radius: webRadius * 0.92,
                    isRightCorner: true,
                    in: ctx
                )
            }

            // Tiny silhouette spider hanging on a silk thread from one top corner.
            let anchorX = drawRight ? (frame.maxX - webRadius * 0.48) : (frame.minX + webRadius * 0.48)
            let anchor = CGPoint(x: anchorX, y: frame.maxY - webRadius * 0.25)
            let threadLength = min(46, max(22, frame.height * 0.22))
            drawSwingingSpider(anchor: anchor, threadLength: threadLength, index: index, in: ctx)
        }
    }

    private func drawCornerCobweb(
        corner: CGPoint,
        radius: CGFloat,
        isRightCorner: Bool,
        in ctx: CGContext
    ) {
        let spokeCount = 6
        let ringCount = 5
        let startAngle: CGFloat = isRightCorner ? .pi : 0
        let endAngle: CGFloat = isRightCorner ? (1.5 * .pi) : (-0.5 * .pi)

        var spokeAngles: [CGFloat] = []
        spokeAngles.reserveCapacity(spokeCount)
        for i in 0..<spokeCount {
            let frac = CGFloat(i) / CGFloat(spokeCount - 1)
            spokeAngles.append(startAngle + (endAngle - startAngle) * frac)
        }

        let silkAlpha = CGFloat(0.36 + 0.30 * intensity)
        ctx.saveGState()
        ctx.setStrokeColor(rgba(0.92, 0.94, 0.97, silkAlpha))
        ctx.setLineCap(.round)

        // Radial anchor spokes.
        ctx.setLineWidth(0.9)
        for angle in spokeAngles {
            ctx.move(to: corner)
            ctx.addLine(to: CGPoint(
                x: corner.x + cos(angle) * radius,
                y: corner.y + sin(angle) * radius
            ))
        }
        ctx.strokePath()

        // Concentric scalloped silk rings bowing slightly toward the corner vertex.
        ctx.setLineWidth(0.75)
        for ring in 1...ringCount {
            let ringRadius = radius * (CGFloat(ring) / CGFloat(ringCount))
            for i in 0..<(spokeCount - 1) {
                let a0 = spokeAngles[i]
                let a1 = spokeAngles[i + 1]
                let midAngle = (a0 + a1) * 0.5
                let p0 = CGPoint(x: corner.x + cos(a0) * ringRadius, y: corner.y + sin(a0) * ringRadius)
                let p1 = CGPoint(x: corner.x + cos(a1) * ringRadius, y: corner.y + sin(a1) * ringRadius)
                let sagRadius = ringRadius * 0.80
                let ctrl = CGPoint(x: corner.x + cos(midAngle) * sagRadius, y: corner.y + sin(midAngle) * sagRadius)
                ctx.move(to: p0)
                ctx.addQuadCurve(to: p1, control: ctrl)
            }
        }
        ctx.strokePath()
        ctx.restoreGState()
    }

    private func drawSwingingSpider(
        anchor: CGPoint,
        threadLength: CGFloat,
        index: Int,
        in ctx: CGContext
    ) {
        let t = reduceMotion ? 0.0 : elapsedTime
        let phase = Double(index) * 1.41
        let swingAngle = reduceMotion ? 0.0 : CGFloat(sin(t * 1.55 + phase) * 0.24)
        let bob = reduceMotion ? 0.0 : CGFloat(sin(t * 0.9 + phase) * 3.0)
        let length = threadLength + bob

        let spiderPos = CGPoint(
            x: anchor.x + sin(swingAngle) * length,
            y: anchor.y - cos(swingAngle) * length
        )

        ctx.saveGState()
        // Silk thread.
        ctx.setStrokeColor(rgba(0.92, 0.94, 0.96, 0.55))
        ctx.setLineWidth(0.75)
        ctx.move(to: anchor)
        ctx.addLine(to: spiderPos)
        ctx.strokePath()

        // Tiny silhouette spider body + 8 delicate legs.
        ctx.translateBy(x: spiderPos.x, y: spiderPos.y)
        ctx.rotate(by: swingAngle)

        ctx.setFillColor(rgba(0.11, 0.11, 0.13, 0.92))
        ctx.fillEllipse(in: CGRect(x: -3.2, y: -1.8, width: 6.4, height: 6.4)) // abdomen
        ctx.fillEllipse(in: CGRect(x: -2.0, y: -4.8, width: 4.0, height: 3.8)) // head

        ctx.setStrokeColor(rgba(0.11, 0.11, 0.13, 0.90))
        ctx.setLineWidth(0.9)
        let legOffsets: [(CGFloat, CGFloat, CGFloat)] = [
            (2.0, 5.4, 3.8),
            (0.4, 6.2, 1.2),
            (-1.2, 6.0, -2.0),
            (-2.8, 5.0, -5.0),
        ]
        for (startY, elbowX, tipY) in legOffsets {
            for sign in [-1.0 as CGFloat, 1.0 as CGFloat] {
                ctx.move(to: CGPoint(x: sign * 1.6, y: startY))
                ctx.addLine(to: CGPoint(x: sign * elbowX, y: startY + 1.4))
                ctx.addLine(to: CGPoint(x: sign * (elbowX + 1.8), y: tipY))
            }
        }
        ctx.strokePath()
        ctx.restoreGState()
    }

    // MARK: - Draw 6: Spring Petals

    private func drawSpringPetals(in ctx: CGContext) {
        let tints: [(CGFloat, CGFloat, CGFloat)] = [
            (0.99, 0.83, 0.88), // pale sakura pink
            (0.96, 0.72, 0.80), // soft blush rose
            (1.00, 0.97, 0.96), // warm blossom ivory
        ]
        let alphaScale = CGFloat(0.62 + 0.38 * intensity)

        for petal in petals {
            let rgb = tints[petal.tintIndex % tints.count]
            let tumbleScaleY = max(0.28, abs(cos(petal.tumblePhase)))

            ctx.saveGState()
            ctx.translateBy(x: petal.x, y: petal.y)
            ctx.rotate(by: petal.angle)
            ctx.scaleBy(x: 1.0, y: tumbleScaleY)

            let s = petal.size
            let path = CGMutablePath()
            path.move(to: CGPoint(x: 0, y: -s * 0.55))
            path.addCurve(
                to: CGPoint(x: -s * 0.18, y: s * 0.58),
                control1: CGPoint(x: -s * 0.72, y: -s * 0.20),
                control2: CGPoint(x: -s * 0.65, y: s * 0.45)
            )
            // Classic delicate cherry-blossom notch at petal tip.
            path.addLine(to: CGPoint(x: 0, y: s * 0.36))
            path.addLine(to: CGPoint(x: s * 0.18, y: s * 0.58))
            path.addCurve(
                to: CGPoint(x: 0, y: -s * 0.55),
                control1: CGPoint(x: s * 0.65, y: s * 0.45),
                control2: CGPoint(x: s * 0.72, y: -s * 0.20)
            )
            path.closeSubpath()

            ctx.addPath(path)
            ctx.setFillColor(rgba(rgb.0, rgb.1, rgb.2, 0.88 * alphaScale))
            ctx.fillPath()

            ctx.addPath(path)
            ctx.setStrokeColor(rgba(0.90, 0.58, 0.68, 0.25 * alphaScale))
            ctx.setLineWidth(0.6)
            ctx.strokePath()
            ctx.restoreGState()
        }
    }

    // MARK: - Draw 7: Autumn Leaves

    private func drawAutumnLeaves(in ctx: CGContext) {
        let palette: [(CGFloat, CGFloat, CGFloat)] = [
            (0.86, 0.47, 0.10), // warm amber
            (0.73, 0.24, 0.14), // russet crimson
            (0.90, 0.67, 0.16), // golden ochre
            (0.78, 0.34, 0.15), // burnt sienna
        ]
        let alphaScale = CGFloat(0.65 + 0.35 * intensity)

        for leaf in settledLeaves {
            let remaining = max(0, 1.0 - max(0, leaf.age - (leaf.lifetime - 4.0)) / 4.0)
            let rgb = palette[leaf.colorIndex % palette.count]
            drawAutumnLeafShape(
                at: CGPoint(x: leaf.x, y: leaf.y),
                size: leaf.size,
                angle: leaf.angle,
                rgb: rgb,
                alpha: 0.92 * remaining * alphaScale,
                in: ctx
            )
        }

        for leaf in fallingLeaves {
            let rgb = palette[leaf.colorIndex % palette.count]
            drawAutumnLeafShape(
                at: CGPoint(x: leaf.x, y: leaf.y),
                size: leaf.size,
                angle: leaf.angle,
                rgb: rgb,
                alpha: 0.90 * alphaScale,
                in: ctx
            )
        }
    }

    private func drawAutumnLeafShape(
        at center: CGPoint,
        size: CGFloat,
        angle: CGFloat,
        rgb: (CGFloat, CGFloat, CGFloat),
        alpha: CGFloat,
        in ctx: CGContext
    ) {
        ctx.saveGState()
        ctx.translateBy(x: center.x, y: center.y)
        ctx.rotate(by: angle)

        let path = CGMutablePath()
        // Tapered autumn leaf with subtle side lobes.
        path.move(to: CGPoint(x: 0, y: -size * 0.62))
        path.addQuadCurve(
            to: CGPoint(x: -size * 0.56, y: -size * 0.05),
            control: CGPoint(x: -size * 0.42, y: -size * 0.42)
        )
        path.addQuadCurve(
            to: CGPoint(x: -size * 0.34, y: size * 0.34),
            control: CGPoint(x: -size * 0.62, y: size * 0.22)
        )
        path.addQuadCurve(
            to: CGPoint(x: 0, y: size * 0.68),
            control: CGPoint(x: -size * 0.16, y: size * 0.56)
        )
        path.addQuadCurve(
            to: CGPoint(x: size * 0.34, y: size * 0.34),
            control: CGPoint(x: size * 0.16, y: size * 0.56)
        )
        path.addQuadCurve(
            to: CGPoint(x: size * 0.56, y: -size * 0.05),
            control: CGPoint(x: size * 0.62, y: size * 0.22)
        )
        path.addQuadCurve(
            to: CGPoint(x: 0, y: -size * 0.62),
            control: CGPoint(x: size * 0.42, y: -size * 0.42)
        )
        path.closeSubpath()

        ctx.setShadow(offset: CGSize(width: 0, height: -1), blur: 2, color: rgba(0, 0, 0, 0.22 * alpha))
        ctx.addPath(path)
        ctx.setFillColor(rgba(rgb.0, rgb.1, rgb.2, alpha))
        ctx.fillPath()

        // Delicate central stem & vein.
        ctx.setShadow(offset: .zero, blur: 0, color: nil)
        ctx.setStrokeColor(rgba(0.32, 0.14, 0.06, 0.45 * alpha))
        ctx.setLineWidth(0.75)
        ctx.move(to: CGPoint(x: 0, y: -size * 0.80))
        ctx.addLine(to: CGPoint(x: 0, y: size * 0.52))
        ctx.strokePath()
        ctx.restoreGState()
    }

    // MARK: - Draw 8: Monsoon Rain

    private func drawMonsoonRain(in ctx: CGContext) {
        let alphaScale = CGFloat(0.55 + 0.45 * intensity)
        let slantRatio: CGFloat = -0.23

        // Slanted desktop monsoon streaks.
        ctx.saveGState()
        ctx.setLineCap(.round)
        ctx.setLineWidth(1.0)
        for streak in rainStreaks {
            ctx.setStrokeColor(rgba(0.80, 0.89, 0.98, streak.alpha * alphaScale))
            ctx.move(to: CGPoint(x: streak.x, y: streak.y))
            ctx.addLine(to: CGPoint(
                x: streak.x + streak.length * slantRatio,
                y: streak.y - streak.length
            ))
            ctx.strokePath()
        }
        ctx.restoreGState()

        // Glistening water droplets running down the glass area of each visible photo frame.
        for droplet in glassDroplets {
            guard localWidgetFrames.indices.contains(droplet.frameIndex) else { continue }
            let frame = localWidgetFrames[droplet.frameIndex]
            let x = frame.minX + frame.width * droplet.xFraction
            let y = frame.maxY - droplet.yOffsetFromTop
            guard y >= frame.minY + 3, y <= frame.maxY - 3 else { continue }

            ctx.saveGState()
            ctx.clip(to: frame.insetBy(dx: 2, dy: 2))

            // Faint vertical wet streak left behind by moving droplet.
            if !reduceMotion {
                let trailTop = min(frame.maxY - 2, y + droplet.trailLength)
                ctx.setStrokeColor(rgba(0.88, 0.94, 1.0, 0.24 * alphaScale))
                ctx.setLineWidth(max(0.8, droplet.radius * 0.45))
                ctx.setLineCap(.round)
                ctx.move(to: CGPoint(x: x, y: y + droplet.radius))
                ctx.addLine(to: CGPoint(x: x, y: trailTop))
                ctx.strokePath()
            }

            // Teardrop water bead with soft shadow rim and crisp upper specular highlight.
            let rx = droplet.radius
            let ry = droplet.radius * 1.32
            let beadRect = CGRect(x: x - rx, y: y - ry, width: rx * 2, height: ry * 2)

            ctx.setFillColor(rgba(0.12, 0.22, 0.34, 0.22 * alphaScale))
            ctx.fillEllipse(in: beadRect.offsetBy(dx: 0.4, dy: -0.9))

            ctx.setFillColor(rgba(0.86, 0.94, 1.0, 0.38 * alphaScale))
            ctx.fillEllipse(in: beadRect)

            ctx.setStrokeColor(rgba(1.0, 1.0, 1.0, 0.48 * alphaScale))
            ctx.setLineWidth(0.7)
            ctx.strokeEllipse(in: beadRect)

            // Crisp specular glint near upper-left edge of bead.
            let glint = CGRect(
                x: x - rx * 0.48,
                y: y + ry * 0.14,
                width: max(1.1, rx * 0.52),
                height: max(1.1, rx * 0.52)
            )
            ctx.setFillColor(rgba(1.0, 1.0, 1.0, 0.85 * alphaScale))
            ctx.fillEllipse(in: glint)

            ctx.restoreGState()
        }
    }

    // MARK: - Color helper

    private func rgba(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat) -> CGColor {
        CGColor(colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!, components: [r, g, b, a])!
    }
}
