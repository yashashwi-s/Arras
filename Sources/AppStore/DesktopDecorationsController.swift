import AppKit
import Combine
import Foundation
import QuartzCore

// MARK: - Snow Accumulation & Melt Model

/// Tracks settled snow depth across horizontal bins along one photo frame's top edge.
/// Pure value type so collision, cursor brush-off, and melt stay deterministic and testable.
struct FrameSnowDrift: Equatable {
    static let defaultBinWidth: CGFloat = 10
    static let maxDepth: CGFloat = 18

    let frame: CGRect
    let binWidth: CGFloat
    var depths: [CGFloat]

    init(frame: CGRect, binWidth: CGFloat = FrameSnowDrift.defaultBinWidth) {
        self.frame = frame
        self.binWidth = max(2, binWidth)
        self.depths = Array(repeating: 0, count: max(1, Int(ceil(max(1, frame.width) / self.binWidth))))
    }

    var totalSnow: CGFloat { depths.reduce(0, +) }
    var maxSettledDepth: CGFloat { depths.max() ?? 0 }

    func depth(atX x: CGFloat) -> CGFloat {
        let localX = x - frame.minX
        guard frame.width > 0, !depths.isEmpty, localX >= 0, localX <= frame.width else { return 0 }
        return depths[binIndex(for: localX)]
    }

    /// Deposits snow at `x`, feathering into neighboring bins for soft pillowy mounds.
    @discardableResult
    mutating func accumulate(atX x: CGFloat, amount: CGFloat, maxDepth: CGFloat = FrameSnowDrift.maxDepth) -> Bool {
        let localX = x - frame.minX
        guard frame.width > 0, amount > 0, !depths.isEmpty,
              localX >= -binWidth * 0.5, localX <= frame.width + binWidth * 0.5 else { return false }
        let idx = binIndex(for: localX)
        depths[idx] = min(maxDepth, depths[idx] + amount)
        let spread = amount * 0.42
        if idx > 0 { depths[idx - 1] = min(maxDepth, depths[idx - 1] + spread) }
        if idx + 1 < depths.count { depths[idx + 1] = min(maxDepth, depths[idx + 1] + spread) }
        return true
    }

    /// Brushes settled snow near `point` along this frame's top edge, returning displaced segments.
    mutating func brushOff(near point: CGPoint, brushRadius: CGFloat = 34, verticalTolerance: CGFloat = 28) -> [(x: CGFloat, amount: CGFloat)] {
        guard frame.width > 0, !depths.isEmpty,
              point.y >= frame.maxY - verticalTolerance, point.y <= frame.maxY + Self.maxDepth + verticalTolerance,
              point.x >= frame.minX - brushRadius, point.x <= frame.maxX + brushRadius else { return [] }
        let core = brushRadius * 0.55
        let falloff = max(1, brushRadius - core)
        var displaced: [(x: CGFloat, amount: CGFloat)] = []
        for idx in depths.indices where depths[idx] > 0.05 {
            let cx = frame.minX + (CGFloat(idx) + 0.5) * binWidth
            let dist = abs(cx - point.x)
            guard dist <= brushRadius else { continue }
            let removed = depths[idx] * (dist <= core ? 1.0 : max(0, 1.0 - (dist - core) / falloff))
            guard removed > 0.05 else { continue }
            let remaining = depths[idx] - removed
            depths[idx] = remaining >= 0.08 ? remaining : 0
            displaced.append((x: cx, amount: removed))
        }
        return displaced
    }

    mutating func applyMelt(dt: TimeInterval, linearRate: CGFloat = 0.22, decayRate: CGFloat = 0.035) {
        guard dt > 0 else { return }
        let step = CGFloat(dt)
        let retention = max(0, 1.0 - decayRate * step)
        for idx in depths.indices where depths[idx] > 0 {
            let next = depths[idx] * retention - linearRate * step
            depths[idx] = next > 0.02 ? next : 0
        }
    }

    mutating func seedStaticDrift(intensity: CGFloat) {
        let peak = Self.maxDepth * (0.35 + 0.35 * AppStoreGraphics.clamp(intensity, min: 0.2, max: 1.0))
        let count = depths.count
        for idx in depths.indices {
            let u = count > 1 ? CGFloat(idx) / CGFloat(count - 1) : 0.5
            depths[idx] = peak * pow(max(0, sin(u * .pi)), 0.45) * (0.78 + 0.22 * sin(u * .pi * 3.0 + 0.6))
        }
    }

    func remapped(to newFrame: CGRect) -> FrameSnowDrift {
        var next = FrameSnowDrift(frame: newFrame, binWidth: binWidth)
        guard !depths.isEmpty, !next.depths.isEmpty else { return next }
        let oldMax = depths.count - 1
        let newCount = next.depths.count
        for idx in 0..<newCount {
            let u = newCount > 1 ? CGFloat(idx) / CGFloat(newCount - 1) : 0.5
            next.depths[idx] = depths[AppStoreGraphics.clamp(Int((u * CGFloat(oldMax)).rounded()), min: 0, max: oldMax)]
        }
        return next
    }

    private func binIndex(for localX: CGFloat) -> Int {
        AppStoreGraphics.clamp(Int(floor(localX / binWidth)), min: 0, max: depths.count - 1)
    }
}

/// Manages settled snowdrifts across all visible photo frames on a screen.
struct SnowDriftField: Equatable {
    private(set) var drifts: [FrameSnowDrift] = []
    var totalSnow: CGFloat { drifts.reduce(0) { $0 + $1.totalSnow } }

    mutating func updateFrames(_ frames: [CGRect], staticIntensity: CGFloat? = nil) {
        let previous = drifts
        var next: [FrameSnowDrift] = []
        next.reserveCapacity(frames.count)
        var used = Set<Int>()
        for frame in frames where frame.width >= 20 && frame.height >= 20 {
            if let staticIntensity {
                var drift = FrameSnowDrift(frame: frame)
                drift.seedStaticDrift(intensity: staticIntensity)
                next.append(drift)
                continue
            }
            // Preserve settled snow when a matching frame stays nearby across layout updates.
            var match: (index: Int, dist: CGFloat)?
            for (idx, old) in previous.enumerated() where !used.contains(idx) {
                let d = hypot(old.frame.midX - frame.midX, old.frame.midY - frame.midY)
                if d < 80 && d < (match?.dist ?? .greatestFiniteMagnitude) { match = (idx, d) }
            }
            if let match {
                used.insert(match.index)
                next.append(previous[match.index].remapped(to: frame))
            } else {
                next.append(FrameSnowDrift(frame: frame))
            }
        }
        drifts = next
    }

    @discardableResult
    mutating func collideFlake(x: CGFloat, previousY: CGFloat, nextY: CGFloat, amount: CGFloat) -> Bool {
        for idx in drifts.indices {
            let f = drifts[idx].frame
            guard x >= f.minX + 2, x <= f.maxX - 2 else { continue }
            if previousY >= f.maxY - 2 && nextY <= f.maxY + drifts[idx].depth(atX: x) + 3 && nextY >= f.maxY - 12 {
                return drifts[idx].accumulate(atX: x, amount: amount)
            }
        }
        return false
    }

    mutating func brushOff(near point: CGPoint, brushRadius: CGFloat = 34, verticalTolerance: CGFloat = 28) -> [(point: CGPoint, amount: CGFloat)] {
        drifts.indices.flatMap { idx in
            let topY = drifts[idx].frame.maxY
            return drifts[idx].brushOff(near: point, brushRadius: brushRadius, verticalTolerance: verticalTolerance)
                .map { (point: CGPoint(x: $0.x, y: topY + 2), amount: $0.amount) }
        }
    }

    mutating func applyMelt(dt: TimeInterval, linearRate: CGFloat = 0.22, decayRate: CGFloat = 0.035) {
        for idx in drifts.indices { drifts[idx].applyMelt(dt: dt, linearRate: linearRate, decayRate: decayRate) }
    }
}

// MARK: - Desktop Decorations Controller

/// Coordinates borderless, click-through seasonal overlay panels across connected displays.
/// Zero panels, zero timers, and zero pointer taps remain active when Off, non-Pro, or hidden.
/// All motion pauses completely under `RuntimeActivityPolicy` blockers, full occlusion, or
/// covered-desktop state, and static String Lights run with zero animation timers.
@MainActor
final class DesktopDecorationsController: ObservableObject {
    static let shared = DesktopDecorationsController()
    static let activeDecorationKey = "desktopDecorations.activeKind"
    static let stringLightsModeKey = "desktopDecorations.stringLightsMode"
    static let intensityKey = "desktopDecorations.intensity"
    static let defaultIntensity: Double = 0.7

    private struct AppliedConfiguration: Equatable {
        let kind: DesktopDecorationKind
        let stringLightsMode: StringLightsMode
        let intensity: Double
        let calmStatic: Bool
        let globalFrames: [CGRect]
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
    private(set) var isCoveredByApps = false
    private(set) var visibleWidgetFrames: [CGRect] = []

    var hasActiveOverlays: Bool { !overlayPanels.isEmpty }
    var isTimerRunning: Bool { animationTimer != nil }
    var isAnimating: Bool { isTimerRunning }
    var hasMouseMonitor: Bool { pointerObserverID != nil }
    var activeTimerInterval: TimeInterval? { animationTimer?.timeInterval }
    var activeTimerTolerance: TimeInterval? { animationTimer?.tolerance }

    /// Static String Lights (`warm`, `multicolour`) render once on activation/frame changes and
    /// never schedule a repeating timer; only animated decorations and modes require a timer.
    var requiresAnimationTimer: Bool {
        switch activeDecoration {
        case .none:
            return false
        case .stringLights:
            return stringLightsMode == .twinkle || stringLightsMode == .chase
        case .snow, .diwaliDiyas, .holiColourDust, .halloweenCobwebs, .springPetals, .autumnLeaves, .monsoonRain:
            return true
        }
    }

    /// Capped frame intervals: 12 Hz for particle effects, 6–8 Hz for anchored effects, nil when static.
    var targetAnimationInterval: TimeInterval? {
        guard requiresAnimationTimer else { return nil }
        switch activeDecoration {
        case .none:
            return nil
        case .stringLights:
            return 1.0 / 6.0
        case .diwaliDiyas:
            return 1.0 / 8.0
        case .halloweenCobwebs:
            return 1.0 / 6.0
        case .snow, .holiColourDust, .springPetals, .autumnLeaves, .monsoonRain:
            return 1.0 / 12.0
        }
    }

    var isOverlayOccluded: Bool {
        isCoveredByApps || (!overlayPanels.isEmpty && overlayPanels.allSatisfy { isPanelOccluded($0) })
    }

    var activityDecision: RuntimeActivityDecision {
        var env = currentRuntimeEnvironment
        if let reduceMotionProvider, reduceMotionProvider() {
            env.shouldReduceMotion = true
        }
        if isPresenceHidden {
            env.isPresenceSuppressed = true
        }
        if isScreenLocked {
            env.isSleeping = true
        }
        return RuntimeActivityPolicy.decision(for: RuntimeActivityInput(
            isOccluded: isOverlayOccluded,
            environment: env
        ))
    }

    var shouldHideOverlays: Bool {
        activeDecoration == .none || !hasProAccessProvider() || isPresenceHidden || currentRuntimeEnvironment.isPresenceSuppressed
    }

    var shouldPauseMotion: Bool {
        shouldHideOverlays || activityDecision.isPaused
    }

    private var currentRuntimeEnvironment: RuntimeActivityEnvironment {
        runtimeEnvironmentProvider?() ?? RuntimeActivityCenter.shared.environment
    }

    private var isSleepingOrLocked: Bool {
        isScreenLocked || currentRuntimeEnvironment.isSleeping
    }

    /// Energy/accessibility blockers keep visible panels in a calm static snapshot with zero timer.
    private var usesCalmStaticPresentation: Bool {
        let blockers = activityDecision.blockers
        return blockers.contains(.reduceMotion)
            || blockers.contains(.lowPowerMode)
            || blockers.contains(.lowBattery)
            || blockers.contains(.thermalPressure)
    }

    private let defaults: UserDefaults
    private let managesWindows: Bool
    private let hasProAccessProvider: @MainActor () -> Bool
    private let reduceMotionProvider: (@MainActor () -> Bool)?
    private let runtimeEnvironmentProvider: (@MainActor () -> RuntimeActivityEnvironment)?
    private let panelOcclusionProvider: (@MainActor (DesktopDecorationsPanel) -> Bool)?
    private var overlayPanels: [DesktopDecorationsPanel] = []
    private var lastAppliedConfiguration: AppliedConfiguration?
    private var lastTickTime: TimeInterval = 0
    private var lastPointerLocation: CGPoint?
    private var lastPointerEventTime: TimeInterval = 0
    private var isScreenLocked = false
    nonisolated(unsafe) private var animationTimer: Timer?
    nonisolated(unsafe) private var pointerObserverID: UUID?
    nonisolated(unsafe) private var activityListenerID: UUID?
    nonisolated(unsafe) private var panelOcclusionTokens: [NSObjectProtocol] = []
    nonisolated(unsafe) private var notificationTokens: [NSObjectProtocol] = []
    nonisolated(unsafe) private var distributedTokens: [NSObjectProtocol] = []

    /// Exposed internally for tests verifying per-panel occlusion observers and zero-redraw coverage.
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
        self.hasProAccessProvider = hasProAccessProvider ?? { ArrasProStore.shared.cachedHasProAccess }
        self.reduceMotionProvider = reduceMotionProvider
        self.runtimeEnvironmentProvider = runtimeEnvironmentProvider
        self.panelOcclusionProvider = panelOcclusionProvider
        self.activeDecoration = defaults.string(forKey: Self.activeDecorationKey).flatMap(DesktopDecorationKind.init(rawValue:)) ?? .none
        self.stringLightsMode = defaults.string(forKey: Self.stringLightsModeKey).flatMap(StringLightsMode.init(rawValue:)) ?? .warm
        self.intensity = defaults.object(forKey: Self.intensityKey) != nil
            ? Self.clampIntensity(defaults.double(forKey: Self.intensityKey))
            : Self.defaultIntensity
        if resolvedManagesWindows {
            installSystemObservers()
            reconcileRuntime()
        }
    }

    deinit {
        if Thread.isMainThread { animationTimer?.invalidate() }
        animationTimer = nil
        if let id = pointerObserverID { Task { @MainActor in DesktopPointerMonitor.shared.removeObserver(id) } }
        if let id = activityListenerID { Task { @MainActor in RuntimeActivityCenter.shared.removeListener(id) } }
        panelOcclusionTokens.forEach { NotificationCenter.default.removeObserver($0) }
        notificationTokens.forEach { NotificationCenter.default.removeObserver($0) }
        distributedTokens.forEach { DistributedNotificationCenter.default().removeObserver($0) }
    }

    // MARK: - Public Coordination API

    func updateWidgetFrames(_ frames: [CGRect]) {
        guard frames != visibleWidgetFrames else { return }
        visibleWidgetFrames = frames
        guard managesWindows, !shouldHideOverlays, !overlayPanels.isEmpty else { return }
        guard !isOverlayOccluded && !isSleepingOrLocked else { return }
        for panel in overlayPanels { panel.decorationView.updateGlobalWidgetFrames(frames) }
        lastAppliedConfiguration = AppliedConfiguration(
            kind: activeDecoration,
            stringLightsMode: stringLightsMode,
            intensity: intensity,
            calmStatic: usesCalmStaticPresentation,
            globalFrames: frames
        )
    }

    func setPresenceHidden(_ hidden: Bool) {
        guard hidden != isPresenceHidden else { return }
        isPresenceHidden = hidden
        reconcileRuntime()
    }

    func setCoveredByApps(_ covered: Bool) {
        guard covered != isCoveredByApps else { return }
        isCoveredByApps = covered
        reconcileMotionAndMonitors()
    }

    func setActiveDecoration(_ kind: DesktopDecorationKind) { activeDecoration = kind }
    func reconcileProAccess() { reconcileRuntime() }
    func reconcileRuntimeActivity() { reconcileRuntime() }

    func teardown() {
        stopTimer()
        removeMouseMonitor()
        closePanels()
        lastAppliedConfiguration = nil
        lastPointerLocation = nil
    }

    // MARK: - Runtime Lifecycle

    private func reconcileRuntime() {
        guard managesWindows, !shouldHideOverlays else { teardown(); return }
        if reconcilePanels() {
            lastAppliedConfiguration = nil
        }
        reconcileMotionAndMonitors()
    }

    private func reconcileMotionAndMonitors() {
        guard managesWindows, !shouldHideOverlays, !overlayPanels.isEmpty else {
            stopTimer()
            removeMouseMonitor()
            return
        }

        // Stop timers and pointer monitoring with zero redraws while covered, occluded, or sleeping.
        if isOverlayOccluded || isSleepingOrLocked {
            stopTimer()
            removeMouseMonitor()
            return
        }

        let calmStatic = usesCalmStaticPresentation
        let targetConfig = AppliedConfiguration(
            kind: activeDecoration,
            stringLightsMode: stringLightsMode,
            intensity: intensity,
            calmStatic: calmStatic,
            globalFrames: visibleWidgetFrames
        )
        if lastAppliedConfiguration != targetConfig {
            updateOverlayConfiguration(calmStatic: calmStatic)
            lastAppliedConfiguration = targetConfig
        }

        reconcileMouseMonitor()
        reconcileTimer()
    }

    /// Returns `true` if overlay panels were rebuilt.
    @discardableResult
    private func reconcilePanels() -> Bool {
        let screens = NSScreen.screens
        guard !screens.isEmpty else { teardown(); return false }
        if overlayPanels.count == screens.count && zip(overlayPanels, screens).allSatisfy({ $0.0.frame == $0.1.frame }) {
            for panel in overlayPanels where !panel.isVisible { panel.orderFrontRegardless() }
            return false
        }
        closePanels()
        overlayPanels = screens.map { screen in
            let panel = DesktopDecorationsPanel(screen: screen)
            let token = NotificationCenter.default.addObserver(
                forName: NSWindow.didChangeOcclusionStateNotification,
                object: panel,
                queue: .main
            ) { [weak self] _ in
                if Thread.isMainThread {
                    MainActor.assumeIsolated { self?.handlePanelOcclusionDidChange() }
                } else {
                    Task { @MainActor [weak self] in self?.handlePanelOcclusionDidChange() }
                }
            }
            panelOcclusionTokens.append(token)
            panel.orderFrontRegardless()
            return panel
        }
        return true
    }

    private func closePanels() {
        panelOcclusionTokens.forEach { NotificationCenter.default.removeObserver($0) }
        panelOcclusionTokens.removeAll()
        for panel in overlayPanels {
            panel.orderOut(nil)
            panel.contentView = nil
            panel.close()
        }
        overlayPanels.removeAll()
    }

    private func isPanelOccluded(_ panel: DesktopDecorationsPanel) -> Bool {
        panelOcclusionProvider?(panel) ?? RuntimeActivityPolicy.isFullyOccluded(panel.occlusionState)
    }

    private func handlePanelOcclusionDidChange() {
        reconcileMotionAndMonitors()
    }

    private func updateOverlayConfiguration(calmStatic: Bool) {
        guard !overlayPanels.isEmpty else { return }
        for panel in overlayPanels {
            panel.decorationView.configure(
                kind: activeDecoration, stringLightsMode: stringLightsMode,
                intensity: intensity, reduceMotion: calmStatic, globalFrames: visibleWidgetFrames
            )
        }
    }

    private func stopTimer() {
        animationTimer?.invalidate()
        animationTimer = nil
    }

    private func reconcileTimer() {
        guard managesWindows, !shouldPauseMotion, !overlayPanels.isEmpty,
              let interval = targetAnimationInterval else {
            stopTimer()
            return
        }
        if let existing = animationTimer, abs(existing.timeInterval - interval) < 0.002 { return }

        stopTimer()
        lastTickTime = ProcessInfo.processInfo.systemUptime
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] timer in
            guard self != nil else { timer.invalidate(); return }
            if Thread.isMainThread {
                MainActor.assumeIsolated { self?.stepAnimation() }
            } else {
                Task { @MainActor [weak self] in self?.stepAnimation() }
            }
        }
        timer.tolerance = max(0.025, interval * 0.35)
        RunLoop.main.add(timer, forMode: .common)
        animationTimer = timer
    }

    private func stepAnimation() {
        guard !shouldPauseMotion, requiresAnimationTimer, !overlayPanels.isEmpty else {
            stopTimer()
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        let dt = AppStoreGraphics.clamp(now - lastTickTime, min: 0.001, max: 0.2)
        lastTickTime = now
        for panel in overlayPanels where !isPanelOccluded(panel) {
            panel.decorationView.step(dt: dt, elapsed: now)
        }
    }

    // MARK: - Shared Pointer Monitor & System Observers

    private func reconcileMouseMonitor() {
        guard activeDecoration == .snow, !shouldPauseMotion, !overlayPanels.isEmpty else { removeMouseMonitor(); return }
        guard pointerObserverID == nil else { return }
        pointerObserverID = DesktopPointerMonitor.shared.addObserver(includeDragEvents: true) { [weak self] location in
            self?.handlePointerMove(globalLocation: location)
        }
    }

    private func removeMouseMonitor() {
        if let id = pointerObserverID {
            pointerObserverID = nil
            DesktopPointerMonitor.shared.removeObserver(id)
        }
        lastPointerLocation = nil
    }

    private func handlePointerMove(globalLocation: CGPoint) {
        guard activeDecoration == .snow, !shouldPauseMotion, !overlayPanels.isEmpty else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let dt = max(0.014, now - lastPointerEventTime)
        lastPointerEventTime = now
        let velocity: CGVector = lastPointerLocation.map {
            CGVector(dx: (globalLocation.x - $0.x) / CGFloat(dt), dy: (globalLocation.y - $0.y) / CGFloat(dt))
        } ?? .zero
        lastPointerLocation = globalLocation
        for panel in overlayPanels where !isPanelOccluded(panel) && panel.frame.insetBy(dx: -40, dy: -40).contains(globalLocation) {
            panel.decorationView.handleGlobalPointerMove(globalLocation, velocity: velocity)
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
        let view = DesktopDecorationView(frame: NSRect(origin: .zero, size: frame.size), screenOrigin: frame.origin)
        self.decorationView = view
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false; backgroundColor = .clear; hasShadow = false
        ignoresMouseEvents = true; isExcludedFromWindowsMenu = true; isReleasedWhenClosed = false
        hidesOnDeactivate = false; animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .transient]
        level = NSWindow.Level(rawValue: WidgetDepth.aboveWidgets.windowLevel.rawValue + 1)
        contentView = view; setFrame(frame, display: false)
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

typealias DesktopDecorationsOverlayWindow = DesktopDecorationsPanel

// MARK: - Pre-Allocated Graphics Resources

/// Immutable sRGB colors, gradients, and unit paths cached once so the render loop makes zero
/// per-frame `CGColorSpace`, `CGColor`, `CGGradient`, or unit `CGPath` allocations.
@MainActor
private enum DecorationResources {
    struct GlowTone { let color: CGColor; let glow: CGGradient? }

    private static func c(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor { AppStoreGraphics.sRGBColor(r, g, b, a) }
    private static func linear(_ a: CGColor, _ b: CGColor) -> CGGradient? {
        CGGradient(colorsSpace: AppStoreGraphics.sRGBColorSpace, colors: [a, b] as CFArray, locations: [0, 1])
    }
    private static func radial(_ colors: [CGColor], midLoc: CGFloat = 0.45) -> CGGradient? {
        CGGradient(colorsSpace: AppStoreGraphics.sRGBColorSpace, colors: colors as CFArray, locations: [0, midLoc, 1])
    }
    private static func light(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> GlowTone {
        GlowTone(color: c(r, g, b), glow: radial([c(r, g, b, 0.50), c(r, g, b, 0.16), c(r, g, b, 0)]))
    }
    private static func holi(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> GlowTone {
        GlowTone(color: c(r, g, b), glow: radial([c(r, g, b, 0.34), c(r, g, b, 0.14), c(r, g, b, 0)], midLoc: 0.52))
    }
    private static func closedPath(_ build: (CGMutablePath) -> Void) -> CGPath {
        let p = CGMutablePath(); build(p); p.closeSubpath(); return p
    }

    static let white = c(1, 1, 1), snowHalo = c(0.92, 0.96, 1.0), snowShadow = c(0.10, 0.16, 0.28, 0.24)
    static let snowDriftGradient = linear(c(1, 1, 1, 0.96), c(0.91, 0.95, 0.99, 0.94))
    static let cordStroke = c(0.14, 0.14, 0.13, 0.88), cordShadow = c(0, 0, 0, 0.32)
    static let socketFill = c(0.16, 0.16, 0.15, 0.94), bulbDarkBase = c(0.05, 0.05, 0.06, 0.94), filamentCore = c(1.0, 0.99, 0.94)
    static let warmLight = light(1.0, 0.80, 0.44), twinkleBright = light(1.0, 0.92, 0.70), twinkleDeep = light(1.0, 0.78, 0.38)
    static let multiLights = [light(1, 0.36, 0.34), light(1, 0.78, 0.24), light(0.28, 0.82, 0.48), light(0.32, 0.66, 1), light(1, 0.52, 0.32)]
    static let diyaShadow = c(0, 0, 0, 0.34), diyaRim = c(0.92, 0.72, 0.34, 0.85), diyaOil = c(0.28, 0.14, 0.08, 0.88)
    static let diyaOuterFlame = c(1, 0.50, 0.10, 0.92), diyaInnerFlame = c(1, 0.88, 0.36, 0.96), diyaCore = c(1, 0.98, 0.88, 0.96)
    static let diyaClayGradient = linear(c(0.79, 0.39, 0.20, 0.98), c(0.55, 0.22, 0.11, 0.98))
    static let diyaAuraGradient = radial([c(1, 0.78, 0.26, 0.44), c(0.98, 0.52, 0.12, 0.16), c(0.96, 0.40, 0.08, 0)])
    static let holiTones = [holi(1, 0.48, 0.05), holi(0.91, 0.12, 0.46), holi(0.02, 0.72, 0.78), holi(1, 0.74, 0.04), holi(0.72, 0.22, 0.84)]
    static let cobwebSilk = c(0.92, 0.94, 0.97), spiderThread = c(0.92, 0.94, 0.96, 0.55)
    static let spiderBody = c(0.11, 0.11, 0.13, 0.92), spiderLeg = c(0.11, 0.11, 0.13, 0.90)
    static let spiderLegs: [(CGFloat, CGFloat, CGFloat)] = [(2.0, 5.4, 3.8), (0.4, 6.2, 1.2), (-1.2, 6.0, -2.0), (-2.8, 5.0, -5.0)]
    static let petalColors = [c(0.99, 0.83, 0.88, 0.88), c(0.96, 0.72, 0.80, 0.88), c(1, 0.97, 0.96, 0.88)]
    static let petalStroke = c(0.90, 0.58, 0.68, 0.25)
    static let autumnColors = [c(0.86, 0.47, 0.10), c(0.73, 0.24, 0.14), c(0.90, 0.67, 0.16), c(0.78, 0.34, 0.15)]
    static let leafShadow = c(0, 0, 0, 0.22), leafVein = c(0.32, 0.14, 0.06, 0.45)
    static let rainStreak = c(0.80, 0.89, 0.98), dropletTrail = c(0.88, 0.94, 1, 0.24), dropletShadow = c(0.12, 0.22, 0.34, 0.22)
    static let dropletFill = c(0.86, 0.94, 1, 0.38), dropletStroke = c(1, 1, 1, 0.48), dropletGlint = c(1, 1, 1, 0.85)

    static let diyaBowlPath = closedPath { p in
        p.move(to: CGPoint(x: -11.5, y: 7.5))
        p.addQuadCurve(to: CGPoint(x: 0, y: 1.0), control: CGPoint(x: -9.0, y: 1.2))
        p.addQuadCurve(to: CGPoint(x: 11.5, y: 7.5), control: CGPoint(x: 9.0, y: 1.2))
        p.addQuadCurve(to: CGPoint(x: -11.5, y: 7.5), control: CGPoint(x: 0, y: 10.2))
    }

    static let petalUnitPath = closedPath { p in
        p.move(to: CGPoint(x: 0, y: -0.55))
        p.addCurve(to: CGPoint(x: -0.18, y: 0.58), control1: CGPoint(x: -0.72, y: -0.20), control2: CGPoint(x: -0.65, y: 0.45))
        p.addLine(to: CGPoint(x: 0, y: 0.36))
        p.addLine(to: CGPoint(x: 0.18, y: 0.58))
        p.addCurve(to: CGPoint(x: 0, y: -0.55), control1: CGPoint(x: 0.65, y: 0.45), control2: CGPoint(x: 0.72, y: -0.20))
    }

    static let autumnLeafUnitPath = closedPath { p in
        p.move(to: CGPoint(x: 0, y: -0.62))
        p.addQuadCurve(to: CGPoint(x: -0.56, y: -0.05), control: CGPoint(x: -0.42, y: -0.42))
        p.addQuadCurve(to: CGPoint(x: -0.34, y: 0.34), control: CGPoint(x: -0.62, y: 0.22))
        p.addQuadCurve(to: CGPoint(x: 0, y: 0.68), control: CGPoint(x: -0.16, y: 0.56))
        p.addQuadCurve(to: CGPoint(x: 0.34, y: 0.34), control: CGPoint(x: 0.16, y: 0.56))
        p.addQuadCurve(to: CGPoint(x: 0.56, y: -0.05), control: CGPoint(x: 0.62, y: 0.22))
        p.addQuadCurve(to: CGPoint(x: 0, y: -0.62), control: CGPoint(x: 0.42, y: -0.42))
    }
}

// MARK: - Decoration Renderer View

final class DesktopDecorationView: NSView {
    private typealias Res = DecorationResources

    private struct Snowflake { var x, y, radius, speedY, driftAmp, driftFreq, phase, alpha: CGFloat }
    private struct SnowPuff { var x, y, vx, vy, radius, life, maxLife: CGFloat }
    private struct HoliCloud { var x, y, vx, vy, baseR, maxR, age, life: CGFloat; var color: Int }
    private struct HoliMote { var x, y, vx, vy, radius, phase: CGFloat; var color: Int }
    private struct BlossomPetal { var x, y, vx, vy, size, angle, angVel, tumble, tumbleSpeed: CGFloat; var tint: Int }
    private struct FallingLeaf { var x, y, vx, vy, size, angle, swayPhase, swayFreq: CGFloat; var color: Int }
    private struct SettledLeaf { var x, y, size, angle, age, life: CGFloat; var color: Int }
    private struct RainStreak { var x, y, length, speed, alpha: CGFloat }
    private struct GlassDroplet { var frameIndex: Int; var xFrac, yOffset, radius, speed, phase, trail: CGFloat }
    private struct BulbAnchor { let center, wire: CGPoint }
    private struct SpiderAnchor { let anchor: CGPoint; let threadLength: CGFloat }

    /// Holds only the active decoration's state so inactive effects occupy zero memory.
    private enum SceneState {
        case empty
        case snow(flakes: [Snowflake], puffs: [SnowPuff])
        case stringLights(cord: CGPath, bulbs: [BulbAnchor])
        case diwaliDiyas(positions: [CGPoint])
        case holiDust(clouds: [HoliCloud], motes: [HoliMote])
        case halloweenCobwebs(spokes: CGPath, rings: CGPath, spiders: [SpiderAnchor])
        case springPetals([BlossomPetal])
        case autumnLeaves(falling: [FallingLeaf], settled: [SettledLeaf])
        case monsoonRain(streaks: [RainStreak], droplets: [GlassDroplet])
    }

    /// Tracks coarse non-overlapping spatial tile bounds + full union so particle ticks invalidate
    /// minimal dirty rects when coverage is < 55% of view bounds with zero per-frame allocations.
    private struct DirtyGrid {
        static let cols = 4
        static let rows = 3
        static let tileCount = cols * rows

        var tiles: [CGRect] = Array(repeating: .null, count: tileCount)
        var unionRect: CGRect = .null

        mutating func reset() {
            for i in 0..<Self.tileCount { tiles[i] = .null }
            unionRect = .null
        }

        mutating func insert(_ rect: CGRect, in bounds: CGRect) {
            let clipped = rect.intersection(bounds)
            guard !clipped.isNull, clipped.width > 0, clipped.height > 0,
                  bounds.width > 0, bounds.height > 0 else { return }
            unionRect = unionRect.isNull ? clipped : unionRect.union(clipped)
            let tileW = bounds.width / CGFloat(Self.cols)
            let tileH = bounds.height / CGFloat(Self.rows)
            guard tileW > 0, tileH > 0 else { return }
            let minCol = AppStoreGraphics.clamp(Int(floor((clipped.minX - bounds.minX) / tileW)), min: 0, max: Self.cols - 1)
            let maxCol = AppStoreGraphics.clamp(Int(floor((clipped.maxX - 0.001 - bounds.minX) / tileW)), min: 0, max: Self.cols - 1)
            let minRow = AppStoreGraphics.clamp(Int(floor((clipped.minY - bounds.minY) / tileH)), min: 0, max: Self.rows - 1)
            let maxRow = AppStoreGraphics.clamp(Int(floor((clipped.maxY - 0.001 - bounds.minY) / tileH)), min: 0, max: Self.rows - 1)
            for row in minRow...maxRow {
                let ty = bounds.minY + CGFloat(row) * tileH
                for col in minCol...maxCol {
                    let tx = bounds.minX + CGFloat(col) * tileW
                    let piece = clipped.intersection(CGRect(x: tx, y: ty, width: tileW, height: tileH))
                    guard !piece.isNull, !piece.isEmpty else { continue }
                    let idx = row * Self.cols + col
                    tiles[idx] = tiles[idx].isNull ? piece : tiles[idx].union(piece)
                }
            }
        }
    }

    private let screenOrigin: CGPoint
    private var kind: DesktopDecorationKind = .none
    private var stringLightsMode: StringLightsMode = .warm
    private var intensity: Double = DesktopDecorationsController.defaultIntensity
    private var reduceMotion = false
    private var localWidgetFrames: [CGRect] = []
    private var elapsedTime: TimeInterval = 0
    private var rng: DeterministicRNG
    private(set) var snowDrifts = SnowDriftField()
    private var scene: SceneState = .empty
    private var frameAnchorDirtyRects: [CGRect] = []
    private var sceneCoverageRects: [CGRect] = []
    private var previousDirtyGrid = DirtyGrid()
    private var currentDirtyGrid = DirtyGrid()

    // Lightweight invalidation telemetry used by unit tests to verify dirty-rect & zero-redraw contracts.
    private(set) var invalidationCount = 0
    private(set) var lastInvalidationWasFullView = false
    private(set) var lastInvalidatedRects: [CGRect] = []
    var activeAnchorDirtyRects: [CGRect] { frameAnchorDirtyRects }

    init(frame: NSRect, screenOrigin: CGPoint) {
        self.screenOrigin = screenOrigin
        self.rng = DeterministicRNG(seed: Self.makeSeed(origin: screenOrigin, salt: 0))
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        layer?.isOpaque = false
    }

    required init?(coder: NSCoder) { nil }
    override var isOpaque: Bool { false }
    override var isFlipped: Bool { false }
    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        rebuildStaticSceneIfNeeded()
        populateDirtyGrid(&previousDirtyGrid)
    }

    // MARK: - Configuration & Frame Sync

    func configure(kind: DesktopDecorationKind, stringLightsMode: StringLightsMode, intensity: Double, reduceMotion: Bool, globalFrames: [CGRect]) {
        let needsRebuild = self.kind != kind || self.reduceMotion != reduceMotion || abs(self.intensity - intensity) > 0.01
        self.kind = kind
        self.stringLightsMode = stringLightsMode
        self.intensity = intensity
        self.reduceMotion = reduceMotion
        let framesChanged = updateLocalFrames(from: globalFrames)
        if needsRebuild { rebuildSimulationState() } else if framesChanged { rebuildStaticSceneIfNeeded() }
        populateDirtyGrid(&previousDirtyGrid)
        invalidateFullBounds()
    }

    func updateGlobalWidgetFrames(_ globalFrames: [CGRect]) {
        guard updateLocalFrames(from: globalFrames) else { return }
        switch kind {
        case .snow:
            snowDrifts.updateFrames(localWidgetFrames, staticIntensity: reduceMotion ? CGFloat(intensity) : nil)
            populateDirtyGrid(&previousDirtyGrid)
            invalidateFullBounds()
        case .autumnLeaves:
            if case .autumnLeaves(let falling, var settled) = scene {
                settled = reduceMotion ? makeStaticAutumnLeaves() : settled.filter { leaf in
                    localWidgetFrames.contains { leaf.x >= $0.minX - 6 && leaf.x <= $0.maxX + 6 && abs(leaf.y - $0.maxY) <= 14 }
                }
                scene = .autumnLeaves(falling: falling, settled: settled)
            }
            populateDirtyGrid(&previousDirtyGrid)
            invalidateFullBounds()
        case .monsoonRain:
            if case .monsoonRain(let streaks, _) = scene { scene = .monsoonRain(streaks: streaks, droplets: makeGlassDroplets()) }
            populateDirtyGrid(&previousDirtyGrid)
            invalidateFullBounds()
        case .stringLights, .diwaliDiyas, .halloweenCobwebs:
            let oldCoverage = sceneCoverageRects
            rebuildStaticSceneIfNeeded()
            if oldCoverage.isEmpty {
                invalidateFullBounds()
            } else {
                invalidatePartialRects(Self.coalesceOverlappingRects(oldCoverage + sceneCoverageRects))
            }
        case .none, .holiColourDust, .springPetals:
            break
        }
    }

    func renderStaticSnapshot() {
        if kind == .snow { snowDrifts.updateFrames(localWidgetFrames, staticIntensity: CGFloat(intensity)) }
        populateDirtyGrid(&previousDirtyGrid)
        invalidateFullBounds()
    }

    func handleGlobalPointerMove(_ globalPoint: CGPoint, velocity: CGVector) {
        guard kind == .snow, !reduceMotion, case .snow(let flakes, var puffs) = scene else { return }
        let localPoint = CGPoint(x: globalPoint.x - screenOrigin.x, y: globalPoint.y - screenOrigin.y)
        let bursts = snowDrifts.brushOff(near: localPoint)
        guard !bursts.isEmpty else { return }
        let clampedVX = AppStoreGraphics.clamp(velocity.dx * 0.28, min: -220, max: 220)
        var brushedRect = CGRect(x: localPoint.x - 42, y: localPoint.y - 34, width: 84, height: FrameSnowDrift.maxDepth + 68)
        for burst in bursts {
            brushedRect = brushedRect.union(CGRect(x: burst.point.x - 16, y: burst.point.y - 12, width: 32, height: FrameSnowDrift.maxDepth + 24))
            let count = AppStoreGraphics.clamp(Int((burst.amount * 0.8).rounded()), min: 2, max: 5)
            for _ in 0..<count where puffs.count < 160 {
                let life = rand(0.45...0.95)
                let puff = SnowPuff(x: burst.point.x + rand(-5...5), y: burst.point.y + rand(0...4),
                                    vx: clampedVX + rand(-48...48), vy: rand(36...110), radius: rand(1.4...3.2), life: life, maxLife: life)
                puffs.append(puff)
                let r = puff.radius + 1.5
                let pr = CGRect(x: puff.x - r, y: puff.y - r, width: r * 2, height: r * 2)
                brushedRect = brushedRect.union(pr)
                previousDirtyGrid.insert(pr, in: bounds)
            }
        }
        scene = .snow(flakes: flakes, puffs: puffs)
        let clipped = brushedRect.intersection(bounds)
        if !clipped.isNull && !clipped.isEmpty {
            previousDirtyGrid.insert(clipped, in: bounds)
            invalidatePartialRects([clipped])
        }
    }

    // MARK: - Scene Construction & Static Layouts

    private func rand(_ range: ClosedRange<CGFloat>) -> CGFloat { rng.nextRange(range) }

    @discardableResult
    private func updateLocalFrames(from globalFrames: [CGRect]) -> Bool {
        let clip = bounds.insetBy(dx: -80, dy: -80)
        let next = globalFrames.compactMap { frame -> CGRect? in
            let local = frame.offsetBy(dx: -screenOrigin.x, dy: -screenOrigin.y)
            return (local.width >= 20 && local.height >= 20 && local.intersects(clip)) ? local : nil
        }
        guard next != localWidgetFrames else { return false }
        localWidgetFrames = next
        return true
    }

    private func rebuildSimulationState() {
        let salt = UInt64(DesktopDecorationKind.allCases.firstIndex(of: kind) ?? 0) &+ 1
        rng = DeterministicRNG(seed: Self.makeSeed(origin: screenOrigin, salt: salt))
        let w = max(320, bounds.width), h = max(240, bounds.height)
        let density = intensity * Double(AppStoreGraphics.clamp((w * h) / (1440.0 * 900.0), min: 0.5, max: 2.0))
        func count(_ aMin: Int, _ aScale: Double, _ rMin: Int, _ rScale: Double) -> Int {
            reduceMotion ? max(rMin, Int(rScale * density)) : max(aMin, Int(aScale * density))
        }

        switch kind {
        case .none: scene = .empty
        case .stringLights, .diwaliDiyas, .halloweenCobwebs: rebuildStaticSceneIfNeeded()
        case .snow:
            snowDrifts.updateFrames(localWidgetFrames, staticIntensity: reduceMotion ? CGFloat(intensity) : nil)
            scene = .snow(flakes: (0..<count(36, 90, 16, 28)).map { _ in makeSnowflake(w, h, randomY: true) }, puffs: [])
        case .holiColourDust:
            scene = .holiDust(
                clouds: (0..<count(8, 14, 6, 8)).map { makeHoliCloud(w, h, color: $0 % 5, randomAge: true) },
                motes: (0..<count(34, 64, 18, 24)).map {
                    HoliMote(x: rand(0...w), y: rand(0...h), vx: rand(-14...18), vy: rand(-8...12), radius: rand(1.5...3.8), phase: rand(0...(2 * .pi)), color: $0 % 5)
                }
            )
        case .springPetals:
            scene = .springPetals((0..<count(24, 48, 14, 22)).map { makePetal(w, h, tint: $0 % 3, randomY: true) })
        case .autumnLeaves:
            scene = .autumnLeaves(falling: (0..<count(18, 36, 10, 16)).map { makeLeaf(w, h, color: $0 % 4, randomY: true) },
                                  settled: reduceMotion ? makeStaticAutumnLeaves() : [])
        case .monsoonRain:
            scene = .monsoonRain(streaks: (0..<count(55, 115, 24, 36)).map { _ in makeRainStreak(w, h, randomY: true) }, droplets: makeGlassDroplets())
        }
    }

    private func rebuildStaticSceneIfNeeded() {
        frameAnchorDirtyRects.removeAll()
        sceneCoverageRects.removeAll()
        switch kind {
        case .stringLights:
            let spans: [(CGPoint, CGPoint)] = localWidgetFrames.isEmpty
                ? [(CGPoint(x: 16, y: max(40, bounds.height - 28)), CGPoint(x: max(100, bounds.width - 16), y: max(40, bounds.height - 28)))]
                : localWidgetFrames.map { (CGPoint(x: $0.minX - 4, y: $0.maxY + 1), CGPoint(x: $0.maxX + 4, y: $0.maxY + 1)) }
            let cord = CGMutablePath()
            var bulbs: [BulbAnchor] = []
            var rawRects: [CGRect] = []
            let spacing = AppStoreGraphics.clamp(34 - CGFloat(intensity) * 8, min: 24, max: 38)
            for (start, end) in spans {
                let totalW = max(40, end.x - start.x), swags = max(1, Int((totalW / 220.0).rounded()))
                let swagW = totalW / CGFloat(swags), sag = AppStoreGraphics.clamp(swagW * 0.085, min: 7, max: 18)
                let perSwag = max(3, Int((swagW / spacing).rounded()))
                var spanRect = CGRect(x: min(start.x, end.x), y: min(start.y, end.y) - sag - 4.5, width: totalW, height: sag + 6.5)
                for s in 0..<swags {
                    let p0 = CGPoint(x: start.x + CGFloat(s) * swagW, y: start.y), p2 = CGPoint(x: p0.x + swagW, y: end.y)
                    let ctrl = CGPoint(x: (p0.x + p2.x) * 0.5, y: p0.y - sag * 2.0)
                    if s == 0 { cord.move(to: p0) }
                    cord.addQuadCurve(to: p2, control: ctrl)
                    for b in 0..<perSwag {
                        let t = (CGFloat(b) + 0.5) / CGFloat(perSwag), u = 1.0 - t
                        let wire = CGPoint(x: u * u * p0.x + 2 * u * t * ctrl.x + t * t * p2.x, y: u * u * p0.y + 2 * u * t * ctrl.y + t * t * p2.y)
                        let center = CGPoint(x: wire.x, y: wire.y - 4.5)
                        bulbs.append(BulbAnchor(center: center, wire: wire))
                        spanRect = spanRect.union(CGRect(x: center.x - 27, y: center.y - 27, width: 54, height: 54))
                    }
                }
                let clipped = spanRect.insetBy(dx: -4, dy: -4).intersection(bounds)
                if !clipped.isNull && !clipped.isEmpty { rawRects.append(clipped) }
            }
            let coalesced = Self.coalesceOverlappingRects(rawRects)
            frameAnchorDirtyRects = coalesced
            sceneCoverageRects = coalesced
            scene = .stringLights(cord: cord, bulbs: bulbs)

        case .diwaliDiyas:
            var positions: [CGPoint] = []
            if localWidgetFrames.isEmpty {
                let n = AppStoreGraphics.clamp(Int((bounds.width / 180.0).rounded()), min: 4, max: 9)
                let span = max(0, bounds.width - 120)
                positions = (0..<n).map { CGPoint(x: 60 + span * (CGFloat($0) + 0.5) / CGFloat(n), y: 76) }
            } else {
                for f in localWidgetFrames {
                    let n = AppStoreGraphics.clamp(Int((f.width / 115.0).rounded()), min: 2, max: 4)
                    let span = max(0, f.width - 36)
                    for i in 0..<n { positions.append(CGPoint(x: f.minX + 18 + span * (CGFloat(i) + 0.5) / CGFloat(n), y: f.minY + 3)) }
                    if f.width >= 220 && f.height >= 160 {
                        positions.append(contentsOf: [CGPoint(x: f.minX + 24, y: f.maxY + 2), CGPoint(x: f.maxX - 24, y: f.maxY + 2)])
                    }
                }
            }
            let rawRects = positions.compactMap { p -> CGRect? in
                let r = CGRect(x: p.x - 46, y: p.y - 30, width: 92, height: 94).intersection(bounds)
                return (!r.isNull && !r.isEmpty) ? r : nil
            }
            let coalesced = Self.coalesceOverlappingRects(rawRects)
            frameAnchorDirtyRects = coalesced
            sceneCoverageRects = coalesced
            scene = .diwaliDiyas(positions: positions)

        case .halloweenCobwebs:
            let targets = localWidgetFrames.isEmpty ? [bounds.insetBy(dx: 8, dy: 28)] : localWidgetFrames
            let spokes = CGMutablePath(), rings = CGMutablePath()
            var spiders: [SpiderAnchor] = []
            var spiderRects: [CGRect] = []
            var coverageRects: [CGRect] = []
            for (index, f) in targets.enumerated() {
                let radius = AppStoreGraphics.clamp(min(f.width, f.height) * 0.34, min: 32, max: 76)
                let drawLeft = index.isMultiple(of: 2) || f.width >= 200
                let drawRight = !index.isMultiple(of: 2) || f.width >= 200
                if drawLeft {
                    appendCobweb(corner: CGPoint(x: f.minX, y: f.maxY), radius: radius, isRight: false, spokes: spokes, rings: rings)
                    let r = CGRect(x: f.minX - 2, y: f.maxY - radius - 2, width: radius + 4, height: radius + 4).intersection(bounds)
                    if !r.isNull && !r.isEmpty { coverageRects.append(r) }
                }
                if drawRight {
                    let rr = radius * 0.92
                    appendCobweb(corner: CGPoint(x: f.maxX, y: f.maxY), radius: rr, isRight: true, spokes: spokes, rings: rings)
                    let r = CGRect(x: f.maxX - rr - 2, y: f.maxY - rr - 2, width: rr + 4, height: rr + 4).intersection(bounds)
                    if !r.isNull && !r.isEmpty { coverageRects.append(r) }
                }
                let anchorX = drawRight ? (f.maxX - radius * 0.48) : (f.minX + radius * 0.48)
                let spider = SpiderAnchor(anchor: CGPoint(x: anchorX, y: f.maxY - radius * 0.25), threadLength: AppStoreGraphics.clamp(f.height * 0.22, min: 22, max: 46))
                spiders.append(spider)
                let swept = Self.spiderSweptBounds(spider).intersection(bounds)
                if !swept.isNull && !swept.isEmpty {
                    spiderRects.append(swept)
                    coverageRects.append(swept)
                }
            }
            frameAnchorDirtyRects = Self.coalesceOverlappingRects(spiderRects)
            sceneCoverageRects = Self.coalesceOverlappingRects(coverageRects)
            scene = .halloweenCobwebs(spokes: spokes, rings: rings, spiders: spiders)

        default: break
        }
    }

    private func appendCobweb(corner: CGPoint, radius: CGFloat, isRight: Bool, spokes: CGMutablePath, rings: CGMutablePath) {
        let start: CGFloat = isRight ? .pi : 0, step: CGFloat = (isRight ? 0.5 * .pi : -0.5 * .pi) / 5.0
        for i in 0..<6 {
            let a = start + step * CGFloat(i)
            spokes.move(to: corner)
            spokes.addLine(to: CGPoint(x: corner.x + cos(a) * radius, y: corner.y + sin(a) * radius))
        }
        for ring in 1...5 {
            let r = radius * CGFloat(ring) / 5.0, sagR = r * 0.80
            for i in 0..<5 {
                let a0 = start + step * CGFloat(i), a1 = a0 + step, mid = (a0 + a1) * 0.5
                rings.move(to: CGPoint(x: corner.x + cos(a0) * r, y: corner.y + sin(a0) * r))
                rings.addQuadCurve(to: CGPoint(x: corner.x + cos(a1) * r, y: corner.y + sin(a1) * r),
                                   control: CGPoint(x: corner.x + cos(mid) * sagR, y: corner.y + sin(mid) * sagR))
            }
        }
    }

    // MARK: - Simulation Stepping & Spawners

    func step(dt: TimeInterval, elapsed: TimeInterval) {
        guard !reduceMotion, kind != .none else { return }
        if kind == .stringLights && (stringLightsMode == .warm || stringLightsMode == .multicolour) { return }
        elapsedTime = elapsed
        let stepDT = CGFloat(dt), w = max(1, bounds.width), h = max(1, bounds.height), time = CGFloat(elapsed)

        switch scene {
        case .empty:
            return
        case .stringLights, .diwaliDiyas, .halloweenCobwebs:
            invalidatePartialRects(frameAnchorDirtyRects)
            return
        case .snow(var flakes, var puffs):
            let deposit = 0.52 * CGFloat(0.65 + 0.55 * intensity)
            for i in flakes.indices {
                let prevY = flakes[i].y
                flakes[i].x = Self.wrap(flakes[i].x + sin(time * flakes[i].driftFreq + flakes[i].phase) * flakes[i].driftAmp * stepDT, min: -12, max: w + 12)
                flakes[i].y -= flakes[i].speedY * stepDT
                if snowDrifts.collideFlake(x: flakes[i].x, previousY: prevY, nextY: flakes[i].y, amount: flakes[i].radius * deposit) || flakes[i].y < -12 {
                    flakes[i] = makeSnowflake(w, h, randomY: false)
                }
            }
            snowDrifts.applyMelt(dt: dt, linearRate: 0.14, decayRate: 0.025)
            let drag = pow(0.45, stepDT)
            Self.compactInPlace(&puffs) { p in
                p.life -= stepDT
                guard p.life > 0 else { return false }
                p.x += p.vx * stepDT; p.y += p.vy * stepDT; p.vy -= 185 * stepDT; p.vx *= drag
                return true
            }
            scene = .snow(flakes: flakes, puffs: puffs)

        case .holiDust(var clouds, var motes):
            for i in clouds.indices {
                clouds[i].age += stepDT; clouds[i].x += clouds[i].vx * stepDT; clouds[i].y += clouds[i].vy * stepDT
                if clouds[i].age >= clouds[i].life { clouds[i] = makeHoliCloud(w, h, color: (clouds[i].color + 1) % 5, randomAge: false) }
            }
            for i in motes.indices {
                let p = motes[i].phase
                motes[i].x = Self.wrap(motes[i].x + (motes[i].vx + sin(time + p) * 6) * stepDT, min: -10, max: w + 10)
                motes[i].y = Self.wrap(motes[i].y + (motes[i].vy + cos(time * 0.8 + p) * 4) * stepDT, min: -10, max: h + 10)
            }
            scene = .holiDust(clouds: clouds, motes: motes)

        case .springPetals(var petals):
            let breeze = sin(time * 0.55) * 14
            for i in petals.indices {
                petals[i].x += (petals[i].vx + breeze) * stepDT; petals[i].y -= petals[i].vy * stepDT
                petals[i].angle += petals[i].angVel * stepDT; petals[i].tumble += petals[i].tumbleSpeed * stepDT
                if petals[i].y < -18 || petals[i].x > w + 24 { petals[i] = makePetal(w, h, tint: petals[i].tint, randomY: false) }
            }
            scene = .springPetals(petals)

        case .autumnLeaves(var falling, var settled):
            let maxSettled = max(24, localWidgetFrames.count * 14)
            for i in falling.indices {
                let prevY = falling[i].y, wave = time * falling[i].swayFreq + falling[i].swayPhase
                falling[i].x = Self.wrap(falling[i].x + (falling[i].vx + sin(wave) * 28) * stepDT, min: -20, max: w + 20)
                falling[i].y -= falling[i].vy * stepDT
                falling[i].angle += cos(wave) * 1.4 * stepDT
                var respawn = falling[i].y < -22
                if !respawn {
                    for f in localWidgetFrames where falling[i].x >= f.minX + 6 && falling[i].x <= f.maxX - 6 && prevY >= f.maxY - 2 && falling[i].y <= f.maxY + 4 {
                        if settled.count < maxSettled {
                            settled.append(SettledLeaf(x: falling[i].x, y: f.maxY + rand(-1...4), size: falling[i].size,
                                                       angle: rand(-0.75...0.75), age: 0, life: rand(22...38), color: falling[i].color))
                        }
                        respawn = true
                        break
                    }
                }
                if respawn { falling[i] = makeLeaf(w, h, color: falling[i].color, randomY: false) }
            }
            Self.compactInPlace(&settled) { $0.age += stepDT; return $0.age < $0.life }
            scene = .autumnLeaves(falling: falling, settled: settled)

        case .monsoonRain(var streaks, var droplets):
            for i in streaks.indices {
                let dy = streaks[i].speed * stepDT
                streaks[i].y -= dy; streaks[i].x -= dy * 0.23
                if streaks[i].y < -40 || streaks[i].x < -100 { streaks[i] = makeRainStreak(w, h, randomY: false) }
            }
            for i in droplets.indices {
                let fi = droplets[i].frameIndex
                guard localWidgetFrames.indices.contains(fi) else { continue }
                let phase = droplets[i].phase
                droplets[i].yOffset += droplets[i].speed * (0.55 + 0.45 * max(0, sin(time * 2.1 + phase))) * stepDT
                droplets[i].xFrac = AppStoreGraphics.clamp(droplets[i].xFrac + sin(time * 1.4 + phase) * 0.002 * stepDT, min: 0.04, max: 0.96)
                if droplets[i].yOffset > localWidgetFrames[fi].height - 6 {
                    droplets[i].yOffset = rand(3...16); droplets[i].xFrac = rand(0.05...0.95)
                    droplets[i].radius = rand(2.0...4.3); droplets[i].speed = rand(16...58)
                }
            }
            scene = .monsoonRain(streaks: streaks, droplets: droplets)
        }
        invalidateParticleDelta()
    }

    // MARK: - Dirty-Rect Invalidation

    private func invalidateFullBounds() {
        invalidationCount += 1
        lastInvalidationWasFullView = true
        lastInvalidatedRects = bounds.isEmpty ? [] : [bounds]
        needsDisplay = true
    }

    private func invalidatePartialRects(_ rects: [CGRect]) {
        let valid = rects.compactMap { rect -> CGRect? in
            let clipped = rect.intersection(bounds)
            return (!clipped.isNull && clipped.width > 0 && clipped.height > 0) ? clipped : nil
        }
        guard !valid.isEmpty else { return }
        invalidationCount += 1
        lastInvalidationWasFullView = false
        lastInvalidatedRects = valid
        for rect in valid { setNeedsDisplay(rect) }
    }

    private func invalidateParticleDelta() {
        populateDirtyGrid(&currentDirtyGrid)
        let combinedUnion: CGRect
        switch (previousDirtyGrid.unionRect.isNull, currentDirtyGrid.unionRect.isNull) {
        case (true, true):
            return
        case (false, true):
            combinedUnion = previousDirtyGrid.unionRect
        case (true, false):
            combinedUnion = currentDirtyGrid.unionRect
        case (false, false):
            combinedUnion = previousDirtyGrid.unionRect.union(currentDirtyGrid.unionRect)
        }

        let viewArea = bounds.width * bounds.height
        guard viewArea > 0 else { return }

        var tileRects: [CGRect] = []
        tileRects.reserveCapacity(DirtyGrid.tileCount)
        var tilesArea: CGFloat = 0
        for i in 0..<DirtyGrid.tileCount {
            let prev = previousDirtyGrid.tiles[i]
            let curr = currentDirtyGrid.tiles[i]
            let merged: CGRect
            if prev.isNull && curr.isNull { continue }
            else if prev.isNull { merged = curr }
            else if curr.isNull { merged = prev }
            else { merged = prev.union(curr) }
            let clipped = merged.intersection(bounds)
            guard !clipped.isNull, clipped.width > 0, clipped.height > 0 else { continue }
            tileRects.append(clipped)
            tilesArea += clipped.width * clipped.height
        }

        swap(&previousDirtyGrid, &currentDirtyGrid)

        let unionClipped = combinedUnion.intersection(bounds)
        let unionArea = (unionClipped.isNull || unionClipped.isEmpty) ? viewArea : (unionClipped.width * unionClipped.height)
        let threshold = viewArea * 0.55

        if unionArea < threshold && unionArea <= tilesArea * 1.15 {
            invalidatePartialRects([unionClipped])
        } else if tilesArea < threshold && !tileRects.isEmpty {
            invalidatePartialRects(tileRects)
        } else {
            invalidateFullBounds()
        }
    }

    private func populateDirtyGrid(_ grid: inout DirtyGrid) {
        grid.reset()
        switch scene {
        case .empty, .stringLights, .diwaliDiyas, .halloweenCobwebs:
            break
        case .snow(let flakes, let puffs):
            for drift in snowDrifts.drifts where drift.totalSnow > 0.02 {
                grid.insert(Self.snowDriftBounds(drift.frame), in: bounds)
            }
            for f in flakes {
                let r = f.radius + (f.radius >= 2.8 ? 2.5 : 1.5)
                grid.insert(CGRect(x: f.x - r, y: f.y - r, width: r * 2, height: r * 2), in: bounds)
            }
            for p in puffs {
                let r = p.radius + 1.5
                grid.insert(CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2), in: bounds)
            }
        case .holiDust(let clouds, let motes):
            for c in clouds {
                let frac = reduceMotion ? 0.5 : AppStoreGraphics.clamp(c.age / max(0.1, c.life), min: 0, max: 1)
                let r = c.baseR + (c.maxR - c.baseR) * frac + 2
                grid.insert(CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2), in: bounds)
            }
            for m in motes {
                let r = m.radius + 1.5
                grid.insert(CGRect(x: m.x - r, y: m.y - r, width: r * 2, height: r * 2), in: bounds)
            }
        case .springPetals(let petals):
            for p in petals {
                let r = p.size * 0.85 + 2
                grid.insert(CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2), in: bounds)
            }
        case .autumnLeaves(let falling, let settled):
            for l in falling {
                let r = l.size * 0.9 + 3
                grid.insert(CGRect(x: l.x - r, y: l.y - r, width: r * 2, height: r * 2), in: bounds)
            }
            for l in settled {
                let r = l.size * 0.9 + 3
                grid.insert(CGRect(x: l.x - r, y: l.y - r, width: r * 2, height: r * 2), in: bounds)
            }
        case .monsoonRain(let streaks, let droplets):
            for s in streaks {
                let dx = s.length * 0.23
                grid.insert(CGRect(x: s.x - dx - 2, y: s.y - s.length - 2, width: dx + 4, height: s.length + 4), in: bounds)
            }
            for d in droplets where localWidgetFrames.indices.contains(d.frameIndex) {
                let f = localWidgetFrames[d.frameIndex], x = f.minX + f.width * d.xFrac, y = f.maxY - d.yOffset
                let rx = d.radius + 2, ry = d.radius * 1.32 + 2
                let topY = min(f.maxY, y + d.trail + 2)
                grid.insert(CGRect(x: x - rx, y: y - ry, width: rx * 2, height: max(ry * 2, topY - (y - ry))), in: bounds)
            }
        }
    }

    private static func snowDriftBounds(_ frame: CGRect) -> CGRect {
        CGRect(x: frame.minX - 2, y: frame.maxY - 6, width: frame.width + 4, height: FrameSnowDrift.maxDepth + 10)
    }

    private static func spiderSweptBounds(_ spider: SpiderAnchor) -> CGRect {
        let maxLen = spider.threadLength + 3.0
        let halfX = sin(CGFloat(0.25)) * maxLen + 12.0
        return CGRect(x: spider.anchor.x - halfX, y: spider.anchor.y - maxLen - 12.0, width: halfX * 2.0, height: maxLen + 16.0)
    }

    private static func coalesceOverlappingRects(_ rects: [CGRect]) -> [CGRect] {
        var result: [CGRect] = []
        for rect in rects where !rect.isNull && !rect.isEmpty {
            var current = rect
            var merged = true
            while merged {
                merged = false
                for idx in result.indices.reversed() where result[idx].intersects(current) {
                    current = current.union(result.remove(at: idx))
                    merged = true
                }
            }
            result.append(current)
        }
        return result
    }

    private func makeSnowflake(_ w: CGFloat, _ h: CGFloat, randomY: Bool) -> Snowflake {
        let d = rand(0.25...1.0)
        return Snowflake(x: rand(0...w), y: randomY ? rand(0...h) : h + rand(4...42), radius: 1.4 + d * 3.1,
                         speedY: 22 + d * 46, driftAmp: 8 + d * 18, driftFreq: rand(0.7...1.8), phase: rand(0...(2 * .pi)), alpha: 0.42 + d * 0.50)
    }

    private func makeHoliCloud(_ w: CGFloat, _ h: CGFloat, color: Int, randomAge: Bool) -> HoliCloud {
        let life = rand(8.5...15.0)
        return HoliCloud(x: rand(40...max(60, w - 40)), y: rand(40...max(60, h - 40)), vx: rand(-12...16), vy: rand(-6...10),
                         baseR: rand(36...72), maxR: rand(110...210), age: randomAge ? rand(0...life) : 0, life: life, color: color)
    }

    private func makePetal(_ w: CGFloat, _ h: CGFloat, tint: Int, randomY: Bool) -> BlossomPetal {
        BlossomPetal(x: randomY ? rand(0...w) : rand(-w * 0.2...w), y: randomY ? rand(0...h) : h + rand(8...56),
                     vx: rand(18...42), vy: rand(24...52), size: rand(5.5...10.5), angle: rand(0...(2 * .pi)),
                     angVel: rand(-1.6...1.6), tumble: rand(0...(2 * .pi)), tumbleSpeed: rand(1.4...3.2), tint: tint)
    }

    private func makeLeaf(_ w: CGFloat, _ h: CGFloat, color: Int, randomY: Bool) -> FallingLeaf {
        FallingLeaf(x: rand(0...w), y: randomY ? rand(0...h) : h + rand(12...64), vx: rand(-10...22), vy: rand(26...56),
                    size: rand(8...14.5), angle: rand(0...(2 * .pi)), swayPhase: rand(0...(2 * .pi)), swayFreq: rand(1.0...2.2), color: color)
    }

    private func makeStaticAutumnLeaves() -> [SettledLeaf] {
        localWidgetFrames.flatMap { f -> [SettledLeaf] in
            let n = AppStoreGraphics.clamp(Int((f.width / 46.0).rounded()), min: 3, max: 10)
            return (0..<n).map { i in
                SettledLeaf(x: f.minX + 10 + (f.width - 20) * (CGFloat(i) + 0.5) / CGFloat(n), y: f.maxY + CGFloat(i % 3) * 1.5,
                            size: 9.0 + CGFloat(i % 3) * 1.8, angle: CGFloat((i * 37) % 100) * 0.04 - 2.0, age: 0, life: 999, color: i % 4)
            }
        }
    }

    private func makeRainStreak(_ w: CGFloat, _ h: CGFloat, randomY: Bool) -> RainStreak {
        let d = rand(0.35...1.0)
        return RainStreak(x: rand(-80...(w + 120)), y: randomY ? rand(0...h) : h + rand(10...120), length: 16 + d * 26, speed: 480 + d * 360, alpha: 0.14 + d * 0.24)
    }

    private func makeGlassDroplets() -> [GlassDroplet] {
        guard !localWidgetFrames.isEmpty else { return [] }
        let base = reduceMotion ? 7 : max(6, Int((12.0 * intensity).rounded()))
        return localWidgetFrames.enumerated().flatMap { fi, f -> [GlassDroplet] in
            let n = AppStoreGraphics.clamp(Int(CGFloat(base) * max(0.6, f.width / 240.0)), min: 4, max: 22)
            return (0..<n).map { _ in
                GlassDroplet(frameIndex: fi, xFrac: rand(0.05...0.95), yOffset: rand(4...max(12, f.height - 8)),
                             radius: rand(2.0...4.3), speed: rand(16...58), phase: rand(0...(2 * .pi)), trail: rand(10...34))
            }
        }
    }

    // MARK: - Core Graphics Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.clear(dirtyRect)
        guard kind != .none else { return }
        ctx.withGState {
            ctx.setAllowsAntialiasing(true)
            ctx.setShouldAntialias(true)
            switch scene {
            case .empty: break
            case .snow(let flakes, let puffs): drawSnow(flakes: flakes, puffs: puffs, dirtyRect: dirtyRect, in: ctx)
            case .stringLights(let cord, let bulbs): drawStringLights(cord: cord, bulbs: bulbs, dirtyRect: dirtyRect, in: ctx)
            case .diwaliDiyas(let positions): drawDiwaliDiyas(positions: positions, dirtyRect: dirtyRect, in: ctx)
            case .holiDust(let clouds, let motes): drawHoliDust(clouds: clouds, motes: motes, dirtyRect: dirtyRect, in: ctx)
            case .halloweenCobwebs(let spokes, let rings, let spiders): drawCobwebs(spokes: spokes, rings: rings, spiders: spiders, dirtyRect: dirtyRect, in: ctx)
            case .springPetals(let petals): drawSpringPetals(petals, dirtyRect: dirtyRect, in: ctx)
            case .autumnLeaves(let falling, let settled): drawAutumnLeaves(falling: falling, settled: settled, dirtyRect: dirtyRect, in: ctx)
            case .monsoonRain(let streaks, let droplets): drawMonsoonRain(streaks: streaks, droplets: droplets, dirtyRect: dirtyRect, in: ctx)
            }
        }
    }

    private func drawSnow(flakes: [Snowflake], puffs: [SnowPuff], dirtyRect: CGRect, in ctx: CGContext) {
        let scale = CGFloat(0.55 + 0.45 * intensity)
        for drift in snowDrifts.drifts where drift.totalSnow > 0.2 && Self.snowDriftBounds(drift.frame).intersects(dirtyRect) {
            drawSnowDrift(drift, in: ctx)
        }
        ctx.withGState {
            ctx.setFillColor(Res.snowHalo)
            for f in flakes where f.radius >= 2.8 {
                let r = f.radius + 1.4
                guard f.x + r >= dirtyRect.minX, f.x - r <= dirtyRect.maxX,
                      f.y + r >= dirtyRect.minY, f.y - r <= dirtyRect.maxY else { continue }
                ctx.setAlpha(f.alpha * scale * 0.28); ctx.fillOval(f.x, f.y, r)
            }
            ctx.setFillColor(Res.white)
            for f in flakes {
                guard f.x + f.radius >= dirtyRect.minX, f.x - f.radius <= dirtyRect.maxX,
                      f.y + f.radius >= dirtyRect.minY, f.y - f.radius <= dirtyRect.maxY else { continue }
                ctx.setAlpha(f.alpha * scale); ctx.fillOval(f.x, f.y, f.radius)
            }
            for p in puffs {
                guard p.x + p.radius >= dirtyRect.minX, p.x - p.radius <= dirtyRect.maxX,
                      p.y + p.radius >= dirtyRect.minY, p.y - p.radius <= dirtyRect.maxY else { continue }
                ctx.setAlpha(max(0, p.life / max(0.01, p.maxLife)) * 0.9); ctx.fillOval(p.x, p.y, p.radius)
            }
        }
    }

    private func drawSnowDrift(_ drift: FrameSnowDrift, in ctx: CGContext) {
        let f = drift.frame, depths = drift.depths
        guard !depths.isEmpty, let gradient = Res.snowDriftGradient else { return }
        var idx = 0
        while idx < depths.count {
            while idx < depths.count && depths[idx] <= 0.1 { idx += 1 }
            guard idx < depths.count else { break }
            let start = idx
            while idx < depths.count && depths[idx] > 0.1 { idx += 1 }
            let end = idx - 1
            let leftX = f.minX + CGFloat(start) * drift.binWidth, rightX = min(f.maxX, f.minX + CGFloat(end + 1) * drift.binWidth), baseY = f.maxY - 2.0
            let path = CGMutablePath()
            path.move(to: CGPoint(x: leftX, y: baseY))
            var prev = CGPoint(x: leftX, y: f.maxY + 0.5)
            path.addLine(to: prev)
            for bin in start...end {
                let curr = CGPoint(x: min(f.maxX, f.minX + (CGFloat(bin) + 0.5) * drift.binWidth), y: f.maxY + depths[bin])
                path.addQuadCurve(to: CGPoint(x: (prev.x + curr.x) * 0.5, y: (prev.y + curr.y) * 0.5), control: prev)
                prev = curr
            }
            let last = CGPoint(x: rightX, y: f.maxY + 0.5)
            path.addQuadCurve(to: CGPoint(x: (prev.x + last.x) * 0.5, y: (prev.y + last.y) * 0.5), control: prev)
            path.addLine(to: last)
            path.addLine(to: CGPoint(x: rightX, y: baseY))
            path.closeSubpath()

            // Lightweight 1-pass soft translucent under-rim instead of per-drift Gaussian blur.
            ctx.withGState {
                ctx.translateBy(x: 0, y: -1.5)
                ctx.fillPath(path, color: Res.snowShadow)
            }
            ctx.withGState {
                ctx.addPath(path); ctx.clip()
                ctx.drawLinearGradient(gradient, start: CGPoint(x: f.midX, y: f.maxY + FrameSnowDrift.maxDepth), end: CGPoint(x: f.midX, y: baseY), options: [])
            }
        }
    }

    private func drawStringLights(cord: CGPath, bulbs: [BulbAnchor], dirtyRect: CGRect, in ctx: CGContext) {
        if cord.boundingBoxOfPath.insetBy(dx: -4, dy: -4).intersects(dirtyRect) {
            ctx.withGState {
                ctx.translateBy(x: 0, y: -1.2)
                ctx.strokePath(cord, color: Res.cordShadow, width: 2.2)
            }
            ctx.strokePath(cord, color: Res.cordStroke, width: 1.6)
        }
        let t = reduceMotion ? 0.0 : elapsedTime, glowScale = CGFloat(0.55 + 0.55 * intensity)
        for (index, bulb) in bulbs.enumerated() {
            let maxExtent: CGFloat = 26
            guard bulb.center.x + maxExtent >= dirtyRect.minX,
                  bulb.center.x - maxExtent <= dirtyRect.maxX,
                  bulb.center.y + maxExtent >= dirtyRect.minY,
                  bulb.center.y - maxExtent <= dirtyRect.maxY else { continue }
            let (tone, brightness) = stringLightTone(index: index, time: t)
            let effGlow = min(1.0, brightness * glowScale)
            ctx.drawGlow(tone.glow, at: bulb.center, startR: 1, endR: 11.0 + effGlow * 13.0, alpha: effGlow)
            ctx.setFillColor(Res.socketFill)
            ctx.fill(CGRect(x: bulb.wire.x - 2.0, y: bulb.wire.y - 2.8, width: 4.0, height: 3.0))
            let rect = CGRect(x: bulb.center.x - 3.3, y: bulb.center.y - 4.0, width: 6.6, height: 7.4)
            ctx.setFillColor(Res.bulbDarkBase)
            ctx.fillEllipse(in: rect)
            ctx.withGState {
                ctx.setFillColor(tone.color); ctx.setAlpha(min(1.0, 0.45 + 0.55 * brightness) * 0.94); ctx.fillEllipse(in: rect)
                ctx.setFillColor(Res.filamentCore); ctx.setAlpha(min(1.0, 0.85 * brightness))
                ctx.fillEllipse(in: CGRect(x: bulb.center.x - 1.4, y: bulb.center.y - 1.4, width: 2.8, height: 3.0))
            }
        }
    }

    private func stringLightTone(index: Int, time t: TimeInterval) -> (Res.GlowTone, CGFloat) {
        switch stringLightsMode {
        case .warm:
            return (Res.warmLight, 0.92)
        case .multicolour:
            return (Res.multiLights[index % Res.multiLights.count], 0.92)
        case .twinkle:
            let b: CGFloat = reduceMotion ? (index.isMultiple(of: 2) ? 0.96 : 0.60)
                : CGFloat(0.32 + 0.54 * (0.5 + 0.5 * sin(t * 3.4 + Double(index) * 2.17)) + 0.26 * pow(max(0, sin(t * 1.9 + Double(index) * 3.7)), 4))
            return (index.isMultiple(of: 3) ? Res.twinkleBright : Res.twinkleDeep, b)
        case .chase:
            let b: CGFloat = reduceMotion ? (index.isMultiple(of: 3) ? 1.0 : 0.45) : {
                let p = (t * 4.5 - Double(index) * 0.55).truncatingRemainder(dividingBy: 4.0)
                return CGFloat(0.28 + 0.72 * max(0.0, 1.0 - abs((p < 0 ? p + 4.0 : p) - 1.0)))
            }()
            return (Res.multiLights[index % Res.multiLights.count], b)
        }
    }

    private func drawDiwaliDiyas(positions: [CGPoint], dirtyRect: CGRect, in ctx: CGContext) {
        let t = reduceMotion ? 0.0 : elapsedTime, baseIntensity = CGFloat(intensity)
        for (index, base) in positions.enumerated() {
            guard CGRect(x: base.x - 46, y: base.y - 30, width: 92, height: 94).intersects(dirtyRect) else { continue }
            let phase = Double(index) * 1.73
            let flicker: CGFloat = reduceMotion ? 1.0 : CGFloat(0.88 + 0.09 * sin(t * 7.8 + phase) + 0.05 * sin(t * 14.3 + phase * 1.9))
            let sway: CGFloat = reduceMotion ? 0.0 : CGFloat(sin(t * 5.2 + phase) * 1.25 + sin(t * 11.4 + phase) * 0.45)
            let flameBase = CGPoint(x: base.x, y: base.y + 8.5)
            ctx.drawGlow(Res.diyaAuraGradient, at: CGPoint(x: flameBase.x + sway * 0.5, y: flameBase.y + 7.5),
                         startR: 2, endR: (22.0 + 18.0 * baseIntensity) * flicker, alpha: min(1.0, baseIntensity * flicker))
            // Lightweight seated shadow without per-diya offscreen Gaussian blur.
            ctx.setFillColor(Res.diyaShadow)
            ctx.fillEllipse(in: CGRect(x: base.x - 10.5, y: base.y - 0.8, width: 21.0, height: 3.8))
            if let clay = Res.diyaClayGradient {
                ctx.withGState {
                    ctx.translateBy(x: base.x, y: base.y)
                    ctx.addPath(Res.diyaBowlPath); ctx.clip()
                    ctx.drawLinearGradient(clay, start: CGPoint(x: 0, y: 10), end: .zero, options: [])
                }
            }
            ctx.setStrokeColor(Res.diyaRim); ctx.setLineWidth(1.1)
            ctx.strokeEllipse(in: CGRect(x: base.x - 9.2, y: base.y + 5.6, width: 18.4, height: 3.4))
            ctx.setFillColor(Res.diyaOil)
            ctx.fillEllipse(in: CGRect(x: base.x - 7.4, y: base.y + 6.0, width: 14.8, height: 2.5))

            let flameH = 13.5 * flicker
            ctx.drawFlame(base: flameBase, width: 4.6, height: flameH, sway: sway, midRatio: 0.45, color: Res.diyaOuterFlame)
            ctx.drawFlame(base: CGPoint(x: flameBase.x, y: flameBase.y + 1.0), width: 2.5, height: flameH * 0.68 - 1.0, sway: sway * 0.65, midRatio: 0.50, color: Res.diyaInnerFlame)
            ctx.setFillColor(Res.diyaCore)
            ctx.fillEllipse(in: CGRect(x: flameBase.x - 1.3, y: flameBase.y + 1.6, width: 2.6, height: 4.0))
        }
    }

    private func drawHoliDust(clouds: [HoliCloud], motes: [HoliMote], dirtyRect: CGRect, in ctx: CGContext) {
        let alphaScale = CGFloat(0.28 + 0.38 * intensity)
        for c in clouds {
            let f = reduceMotion ? 0.5 : AppStoreGraphics.clamp(c.age / max(0.1, c.life), min: 0, max: 1)
            let endR = c.baseR + (c.maxR - c.baseR) * f
            guard c.x + endR >= dirtyRect.minX, c.x - endR <= dirtyRect.maxX,
                  c.y + endR >= dirtyRect.minY, c.y - endR <= dirtyRect.maxY else { continue }
            ctx.drawGlow(Res.holiTones[c.color % Res.holiTones.count].glow, at: CGPoint(x: c.x, y: c.y),
                         endR: endR, alpha: sin(f * .pi) * alphaScale)
        }
        ctx.withGState {
            let time = CGFloat(elapsedTime)
            for m in motes {
                let r = m.radius + 1
                guard m.x + r >= dirtyRect.minX, m.x - r <= dirtyRect.maxX,
                      m.y + r >= dirtyRect.minY, m.y - r <= dirtyRect.maxY else { continue }
                let shimmer: CGFloat = reduceMotion ? 0.65 : (0.45 + 0.45 * sin(time * 1.8 + m.phase))
                ctx.setFillColor(Res.holiTones[m.color % Res.holiTones.count].color)
                ctx.setAlpha(min(1.0, shimmer * alphaScale * 1.15))
                ctx.fillOval(m.x, m.y, m.radius)
            }
        }
    }

    private func drawCobwebs(spokes: CGPath, rings: CGPath, spiders: [SpiderAnchor], dirtyRect: CGRect, in ctx: CGContext) {
        if spokes.boundingBoxOfPath.insetBy(dx: -2, dy: -2).intersects(dirtyRect) {
            ctx.withGState {
                ctx.setAlpha(CGFloat(0.36 + 0.30 * intensity)); ctx.setLineCap(.round)
                ctx.strokePath(spokes, color: Res.cobwebSilk, width: 0.9)
                ctx.strokePath(rings, color: Res.cobwebSilk, width: 0.75)
            }
        }
        let t = reduceMotion ? 0.0 : elapsedTime
        for (index, item) in spiders.enumerated() {
            guard Self.spiderSweptBounds(item).intersects(dirtyRect) else { continue }
            let phase = Double(index) * 1.41
            let swing: CGFloat = reduceMotion ? 0.0 : CGFloat(sin(t * 1.55 + phase) * 0.24)
            let len = item.threadLength + (reduceMotion ? 0.0 : CGFloat(sin(t * 0.9 + phase) * 3.0))
            let pos = CGPoint(x: item.anchor.x + sin(swing) * len, y: item.anchor.y - cos(swing) * len)
            ctx.withGState {
                ctx.setStrokeColor(Res.spiderThread); ctx.setLineWidth(0.75); ctx.strokeLine(from: item.anchor, to: pos)
                ctx.translateBy(x: pos.x, y: pos.y); ctx.rotate(by: swing)
                ctx.setFillColor(Res.spiderBody)
                ctx.fillEllipse(in: CGRect(x: -3.2, y: -1.8, width: 6.4, height: 6.4))
                ctx.fillEllipse(in: CGRect(x: -2.0, y: -4.8, width: 4.0, height: 3.8))
                ctx.setStrokeColor(Res.spiderLeg); ctx.setLineWidth(0.9)
                for (sy, ex, ty) in Res.spiderLegs {
                    for s: CGFloat in [-1, 1] {
                        ctx.move(to: CGPoint(x: s * 1.6, y: sy)); ctx.addLine(to: CGPoint(x: s * ex, y: sy + 1.4)); ctx.addLine(to: CGPoint(x: s * (ex + 1.8), y: ty))
                    }
                }
                ctx.strokePath()
            }
        }
    }

    private func drawSpringPetals(_ petals: [BlossomPetal], dirtyRect: CGRect, in ctx: CGContext) {
        let alphaScale = CGFloat(0.62 + 0.38 * intensity)
        for p in petals {
            let maxExtent = p.size + 2
            guard p.x + maxExtent >= dirtyRect.minX, p.x - maxExtent <= dirtyRect.maxX,
                  p.y + maxExtent >= dirtyRect.minY, p.y - maxExtent <= dirtyRect.maxY else { continue }
            ctx.withGState {
                ctx.setAlpha(alphaScale)
                ctx.translateBy(x: p.x, y: p.y); ctx.rotate(by: p.angle)
                ctx.scaleBy(x: p.size, y: p.size * max(0.28, abs(cos(p.tumble))))
                ctx.fillPath(Res.petalUnitPath, color: Res.petalColors[p.tint % Res.petalColors.count])
                ctx.strokePath(Res.petalUnitPath, color: Res.petalStroke, width: 0.6 / max(1, p.size))
            }
        }
    }

    private func drawAutumnLeaves(falling: [FallingLeaf], settled: [SettledLeaf], dirtyRect: CGRect, in ctx: CGContext) {
        let alphaScale = CGFloat(0.65 + 0.35 * intensity)
        func drawOne(_ x: CGFloat, _ y: CGFloat, _ size: CGFloat, _ angle: CGFloat, _ color: Int, _ alpha: CGFloat) {
            let maxExtent = size + 3
            guard x + maxExtent >= dirtyRect.minX, x - maxExtent <= dirtyRect.maxX,
                  y + maxExtent >= dirtyRect.minY, y - maxExtent <= dirtyRect.maxY else { return }
            ctx.withGState {
                ctx.setAlpha(alpha)
                // Lightweight 1-pass translucent offset fill instead of per-leaf offscreen Gaussian blur.
                ctx.withGState {
                    ctx.translateBy(x: x + 0.4, y: y - 1.2); ctx.rotate(by: angle); ctx.scaleBy(x: size, y: size)
                    ctx.fillPath(Res.autumnLeafUnitPath, color: Res.leafShadow)
                }
                ctx.translateBy(x: x, y: y); ctx.rotate(by: angle); ctx.scaleBy(x: size, y: size)
                ctx.fillPath(Res.autumnLeafUnitPath, color: Res.autumnColors[color % Res.autumnColors.count])
                ctx.setStrokeColor(Res.leafVein); ctx.setLineWidth(0.75 / max(1, size))
                ctx.strokeLine(from: CGPoint(x: 0, y: -0.80), to: CGPoint(x: 0, y: 0.52))
            }
        }
        for l in settled { drawOne(l.x, l.y, l.size, l.angle, l.color, 0.92 * max(0, 1.0 - max(0, l.age - (l.life - 4.0)) / 4.0) * alphaScale) }
        for l in falling { drawOne(l.x, l.y, l.size, l.angle, l.color, 0.90 * alphaScale) }
    }

    private func drawMonsoonRain(streaks: [RainStreak], droplets: [GlassDroplet], dirtyRect: CGRect, in ctx: CGContext) {
        let alphaScale = CGFloat(0.55 + 0.45 * intensity)
        ctx.withGState {
            ctx.setLineCap(.round); ctx.setLineWidth(1.0); ctx.setStrokeColor(Res.rainStreak)
            for s in streaks {
                let endX = s.x - s.length * 0.23, endY = s.y - s.length
                guard s.x + 1 >= dirtyRect.minX, endX - 1 <= dirtyRect.maxX,
                      s.y + 1 >= dirtyRect.minY, endY - 1 <= dirtyRect.maxY else { continue }
                ctx.setAlpha(s.alpha * alphaScale)
                ctx.strokeLine(from: CGPoint(x: s.x, y: s.y), to: CGPoint(x: endX, y: endY))
            }
        }
        // Droplets are generated grouped by frameIndex; clip once per frame rather than per bead.
        var clippedFrame: Int?
        defer { if clippedFrame != nil { ctx.restoreGState() } }
        for d in droplets where localWidgetFrames.indices.contains(d.frameIndex) {
            let f = localWidgetFrames[d.frameIndex]
            guard f.intersects(dirtyRect) else { continue }
            let x = f.minX + f.width * d.xFrac, y = f.maxY - d.yOffset
            guard y >= f.minY + 3, y <= f.maxY - 3 else { continue }
            let rx = d.radius, ry = d.radius * 1.32
            let topY = reduceMotion ? (y + ry + 1) : min(f.maxY, y + d.trail + 1)
            guard x + rx + 1 >= dirtyRect.minX, x - rx - 1 <= dirtyRect.maxX,
                  topY >= dirtyRect.minY, y - ry - 1 <= dirtyRect.maxY else { continue }
            if clippedFrame != d.frameIndex {
                if clippedFrame != nil { ctx.restoreGState() }
                ctx.saveGState(); ctx.clip(to: f.insetBy(dx: 2, dy: 2)); ctx.setAlpha(alphaScale); ctx.setLineCap(.round)
                clippedFrame = d.frameIndex
            }
            if !reduceMotion {
                ctx.setStrokeColor(Res.dropletTrail); ctx.setLineWidth(max(0.8, d.radius * 0.45))
                ctx.strokeLine(from: CGPoint(x: x, y: y + d.radius), to: CGPoint(x: x, y: min(f.maxY - 2, y + d.trail)))
            }
            let bead = CGRect(x: x - rx, y: y - ry, width: rx * 2, height: ry * 2)
            ctx.setFillColor(Res.dropletShadow); ctx.fillEllipse(in: bead.offsetBy(dx: 0.4, dy: -0.9))
            ctx.setFillColor(Res.dropletFill); ctx.fillEllipse(in: bead)
            ctx.setStrokeColor(Res.dropletStroke); ctx.setLineWidth(0.7); ctx.strokeEllipse(in: bead)
            let g = max(1.1, rx * 0.52)
            ctx.setFillColor(Res.dropletGlint); ctx.fillEllipse(in: CGRect(x: x - rx * 0.48, y: y + ry * 0.14, width: g, height: g))
        }
    }

    // MARK: - Simulation Utilities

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
        let x = UInt64(bitPattern: Int64(origin.x.rounded())), y = UInt64(bitPattern: Int64(origin.y.rounded()))
        return (x &* 0x9E37_79B9_7F4A_7C15) ^ (y &* 0xBF58_476D_1CE4_E5B9) ^ (salt &* 0x94D0_49BB_1331_11EB)
    }
}

// MARK: - Core Graphics Helpers

private extension CGContext {
    func withGState(_ body: () -> Void) { saveGState(); body(); restoreGState() }
    func fillOval(_ x: CGFloat, _ y: CGFloat, _ rx: CGFloat, _ ry: CGFloat? = nil) {
        let h = ry ?? rx; fillEllipse(in: CGRect(x: x - rx, y: y - h, width: rx * 2, height: h * 2))
    }
    func fillPath(_ path: CGPath, color: CGColor) { addPath(path); setFillColor(color); fillPath() }
    func strokePath(_ path: CGPath, color: CGColor, width: CGFloat) { addPath(path); setStrokeColor(color); setLineWidth(width); strokePath() }
    func strokeLine(from a: CGPoint, to b: CGPoint) { move(to: a); addLine(to: b); strokePath() }
    func drawGlow(_ gradient: CGGradient?, at center: CGPoint, startR: CGFloat = 0, endR: CGFloat, alpha: CGFloat) {
        guard let gradient, alpha > 0.001 else { return }
        withGState { setAlpha(alpha); drawRadialGradient(gradient, startCenter: center, startRadius: startR, endCenter: center, endRadius: endR, options: []) }
    }
    func drawFlame(base: CGPoint, width: CGFloat, height: CGFloat, sway: CGFloat, midRatio: CGFloat, color: CGColor) {
        let tip = CGPoint(x: base.x + sway, y: base.y + height), midY = base.y + height * midRatio
        beginPath(); move(to: base)
        addQuadCurve(to: tip, control: CGPoint(x: base.x - width, y: midY))
        addQuadCurve(to: base, control: CGPoint(x: base.x + width, y: midY))
        closePath(); setFillColor(color); fillPath()
    }
}
