import AppKit
import CoreGraphics
import CoreImage
import Foundation
import QuartzCore

// MARK: - Shared App Store Graphics & Deterministic Primitives

enum AppStoreGraphics {
    static let sRGBColorSpace: CGColorSpace =
        CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

    static let grayColorSpace: CGColorSpace = CGColorSpaceCreateDeviceGray()

    /// Shares the single app-wide Metal-backed `CIContext` instead of allocating
    /// redundant GPU command queues per feature engine.
    static var ciContext: CIContext { PhotoReferenceRenderer.context }

    static func sRGBColor(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
        CGColor(colorSpace: sRGBColorSpace, components: [r, g, b, a])
            ?? NSColor(srgbRed: r, green: g, blue: b, alpha: a).cgColor
    }

    static func clamp<T: Comparable>(_ value: T, min lower: T, max upper: T) -> T {
        Swift.min(upper, Swift.max(lower, value))
    }

    static func clampFinite(_ value: CGFloat, min lower: CGFloat, max upper: CGFloat, fallback: CGFloat) -> CGFloat {
        value.isFinite ? clamp(value, min: lower, max: upper) : fallback
    }

    static func makeBitmapContext(size: CGSize, scale: CGFloat) -> CGContext? {
        guard size.width >= 1, size.height >= 1,
              size.width.isFinite, size.height.isFinite,
              scale.isFinite, scale > 0 else {
            return nil
        }
        let pw = max(1, Int((size.width * scale).rounded()))
        let ph = max(1, Int((size.height * scale).rounded()))
        guard let ctx = CGContext(
            data: nil,
            width: pw,
            height: ph,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: sRGBColorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }
        ctx.scaleBy(x: scale, y: scale)
        ctx.interpolationQuality = .high
        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)
        return ctx
    }

    static func defaultBackingScale() -> CGFloat {
        guard Thread.isMainThread else { return 2.0 }
        let factor = MainActor.assumeIsolated { NSScreen.main?.backingScaleFactor ?? 2.0 }
        return clampFinite(factor, min: 1.0, max: 3.0, fallback: 2.0)
    }

    static func renderImage(
        size: CGSize,
        scale: CGFloat? = nil,
        draw: (CGContext) -> Void
    ) -> NSImage? {
        guard size.width >= 2, size.height >= 2,
              size.width.isFinite, size.height.isFinite else {
            return nil
        }
        let resolvedScale: CGFloat
        if let scale {
            resolvedScale = scale
        } else if max(size.width, size.height) > 1600 {
            resolvedScale = 1.0
        } else {
            resolvedScale = defaultBackingScale()
        }
        guard let ctx = makeBitmapContext(size: size, scale: resolvedScale) else { return nil }
        draw(ctx)
        guard let cg = ctx.makeImage() else { return nil }
        return NSImage(cgImage: cg, size: size)
    }

    static func cgImage(from image: NSImage) -> CGImage? {
        var proposed = NSRect(origin: .zero, size: image.size)
        return image.cgImage(forProposedRect: &proposed, context: nil, hints: nil)
    }
}

// MARK: - Deterministic SplitMix64 RNG

struct DeterministicRNG {
    private var state: UInt64

    init(seed: UInt64) {
        self.state = seed == 0 ? 0x9E37_79B9_7F4A_7C15 : seed
    }

    init(uuid: UUID) {
        let seed: UInt64 = withUnsafeBytes(of: uuid.uuid) { raw in
            let lo = raw.load(fromByteOffset: 0, as: UInt64.self)
            let hi = raw.load(fromByteOffset: 8, as: UInt64.self)
            return lo ^ (hi &* 0x9E37_79B9_7F4A_7C15)
        }
        self.init(seed: seed)
    }

    mutating func nextUInt64() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func nextUnit() -> CGFloat {
        CGFloat(nextUInt64() >> 11) / CGFloat(1 << 53)
    }

    mutating func nextRange(_ range: ClosedRange<CGFloat>) -> CGFloat {
        range.lowerBound + (range.upperBound - range.lowerBound) * nextUnit()
    }
}

// MARK: - Shared Ref-Counted Desktop Pointer Monitor

/// Single shared global + local mouse-move tap for Googly Eyes, 3D Depth Parallax,
/// and Snow brush-off. Installs monitors only while at least one observer is registered
/// and tears both down immediately when the last observer unsubscribes.
@MainActor
final class DesktopPointerMonitor {
    static let shared = DesktopPointerMonitor()

    private struct Entry {
        let includeDragEvents: Bool
        let handler: @MainActor (NSPoint) -> Void
    }

    private var entries: [UUID: Entry] = [:]
    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var currentEventMask: NSEvent.EventTypeMask = []
    private var lastDispatchedAt: CFTimeInterval?
    private var trailingFlushTimer: Timer?
    private var hasPendingTrailingEvent: Bool = false
    private var pendingTrailingIsDragOnly: Bool = false
    let minDispatchInterval: CFTimeInterval = 1.0 / 60.0

    var observerCount: Int { entries.count }
    var isMonitoring: Bool { globalMonitor != nil || localMonitor != nil }
    var hasTrailingFlushPending: Bool { hasPendingTrailingEvent }

    private init() {}

    @discardableResult
    func addObserver(
        includeDragEvents: Bool = false,
        handler: @escaping @MainActor (NSPoint) -> Void
    ) -> UUID {
        let id = UUID()
        entries[id] = Entry(includeDragEvents: includeDragEvents, handler: handler)
        reconcileMonitors()
        return id
    }

    func removeObserver(_ id: UUID) {
        guard entries.removeValue(forKey: id) != nil else { return }
        reconcileMonitors()
    }

    /// Deterministic test hook bypassing OS event taps and frame throttling.
    func simulatePointerMove(to screenPoint: NSPoint, isDragEvent: Bool = false) {
        guard !entries.isEmpty else { return }
        deliver(screenPoint, isDragEvent: isDragEvent)
    }

    /// Synchronous main-thread throttle gate used by AppKit event monitors and tests.
    /// Drops intermediate high-polling-rate events with zero heap allocations and marks
    /// a trailing-edge flush so fast cursor stops always land on the final settled point.
    @discardableResult
    func dispatchThrottled(
        at location: @autoclosure () -> NSPoint,
        now: CFTimeInterval = CACurrentMediaTime()
    ) -> Bool {
        dispatchThrottled(at: location(), isDragEvent: false, now: now, scheduleTrailingFlush: false)
    }

    @discardableResult
    func dispatchThrottled(
        at location: @autoclosure () -> NSPoint,
        isDragEvent: Bool,
        now: CFTimeInterval = CACurrentMediaTime(),
        scheduleTrailingFlush: Bool = false
    ) -> Bool {
        guard !entries.isEmpty else { return false }
        if isDragEvent && !entries.values.contains(where: \.includeDragEvents) {
            return false
        }
        if let lastDispatchedAt, now - lastDispatchedAt < minDispatchInterval {
            pendingTrailingIsDragOnly = hasPendingTrailingEvent
                ? (pendingTrailingIsDragOnly && isDragEvent)
                : isDragEvent
            hasPendingTrailingEvent = true
            if scheduleTrailingFlush {
                scheduleTrailingFlushIfNeeded(remaining: max(0.002, minDispatchInterval - (now - lastDispatchedAt)))
            }
            return false
        }
        cancelTrailingFlushTimer()
        hasPendingTrailingEvent = false
        pendingTrailingIsDragOnly = false
        lastDispatchedAt = now
        deliver(location(), isDragEvent: isDragEvent)
        return true
    }

    /// Flushes any coalesced trailing-edge pointer event immediately (invoked by the one-shot
    /// trailing timer on live events or deterministically in unit tests).
    @discardableResult
    func flushPendingTrailingEvent(
        at explicitLocation: NSPoint? = nil,
        now: CFTimeInterval = CACurrentMediaTime()
    ) -> Bool {
        cancelTrailingFlushTimer()
        guard hasPendingTrailingEvent, !entries.isEmpty else {
            hasPendingTrailingEvent = false
            pendingTrailingIsDragOnly = false
            return false
        }
        let dragOnly = pendingTrailingIsDragOnly
        hasPendingTrailingEvent = false
        pendingTrailingIsDragOnly = false
        lastDispatchedAt = now
        deliver(explicitLocation ?? NSEvent.mouseLocation, isDragEvent: dragOnly)
        return true
    }

    /// Delivers a settled pointer location immediately (e.g., on mouse-up after a drag).
    func dispatchImmediate(
        at location: NSPoint,
        isDragEvent: Bool = false,
        now: CFTimeInterval = CACurrentMediaTime()
    ) {
        cancelTrailingFlushTimer()
        hasPendingTrailingEvent = false
        pendingTrailingIsDragOnly = false
        guard !entries.isEmpty else { return }
        lastDispatchedAt = now
        deliver(location, isDragEvent: isDragEvent)
    }

    private func desiredEventMask() -> NSEvent.EventTypeMask {
        guard !entries.isEmpty else { return [] }
        let needsDrag = entries.values.contains { $0.includeDragEvents }
        return needsDrag
            ? [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged, .leftMouseUp]
            : [.mouseMoved, .leftMouseUp]
    }

    private func reconcileMonitors() {
        let mask = desiredEventMask()
        guard mask != currentEventMask else { return }
        teardownMonitors()
        currentEventMask = mask
        guard !mask.isEmpty else { return }

        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] event in
            let eventType = event.type
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    self?.handleMonitorEvent(type: eventType, location: nil)
                }
            } else {
                let location = NSEvent.mouseLocation
                Task { @MainActor [weak self] in
                    self?.handleMonitorEvent(type: eventType, location: location)
                }
            }
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            let eventType = event.type
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    self?.handleMonitorEvent(type: eventType, location: nil)
                }
            } else {
                let location = NSEvent.mouseLocation
                Task { @MainActor [weak self] in
                    self?.handleMonitorEvent(type: eventType, location: location)
                }
            }
            return event
        }
    }

    private func handleMonitorEvent(type: NSEvent.EventType, location: NSPoint?) {
        if type == .leftMouseUp {
            dispatchImmediate(at: location ?? NSEvent.mouseLocation, isDragEvent: false)
            return
        }
        let isDrag = type == .leftMouseDragged || type == .rightMouseDragged || type == .otherMouseDragged
        _ = dispatchThrottled(
            at: location ?? NSEvent.mouseLocation,
            isDragEvent: isDrag,
            scheduleTrailingFlush: true
        )
    }

    private func scheduleTrailingFlushIfNeeded(remaining: CFTimeInterval) {
        guard trailingFlushTimer == nil else { return }
        let timer = Timer(timeInterval: remaining, repeats: false) { [weak self] _ in
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    _ = self?.flushPendingTrailingEvent()
                }
            } else {
                Task { @MainActor [weak self] in
                    _ = self?.flushPendingTrailingEvent()
                }
            }
        }
        timer.tolerance = 0.002
        RunLoop.main.add(timer, forMode: .common)
        trailingFlushTimer = timer
    }

    private func cancelTrailingFlushTimer() {
        trailingFlushTimer?.invalidate()
        trailingFlushTimer = nil
    }

    private func teardownMonitors() {
        cancelTrailingFlushTimer()
        if let globalMonitor {
            NSEvent.removeMonitor(globalMonitor)
            self.globalMonitor = nil
        }
        if let localMonitor {
            NSEvent.removeMonitor(localMonitor)
            self.localMonitor = nil
        }
        currentEventMask = []
        lastDispatchedAt = nil
        hasPendingTrailingEvent = false
        pendingTrailingIsDragOnly = false
    }

    private func deliver(_ screenPoint: NSPoint, isDragEvent: Bool) {
        if entries.count == 1, let only = entries.values.first {
            if !isDragEvent || only.includeDragEvents {
                only.handler(screenPoint)
            }
            return
        }
        let snapshot = Array(entries.values)
        for entry in snapshot where !isDragEvent || entry.includeDragEvents {
            entry.handler(screenPoint)
        }
    }
}
