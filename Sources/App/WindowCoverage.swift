import AppKit

struct CoverageWindow {
    let id: Int
    let bounds: CGRect
    let layer: Int
    let alpha: Double
    var ownerPID: pid_t? = nil
    var ownerName: String? = nil
}

/// WindowServer lists windows front to back. Only geometry and process identity are used;
/// no window titles, screenshots, Accessibility access, or pixel contents are read.
enum WindowCoveragePolicy {
    /// Interactive effects keep running until at least this share of the widget is hidden.
    static let mostlyHiddenFraction: CGFloat = 0.85

    /// macOS screenshot and recording UI. Cmd-Shift-3/4/5 put a transparent, display-sized
    /// `screencapture` window at layer ~1500 above everything (measured on macOS 27). Treating
    /// it as a cover froze Googly Eyes and 3D Depth exactly while the user framed a screenshot.
    static let captureOverlayOwners: Set<String> = ["screencapture", "screencaptureui", "Screenshot"]

    static func isCovered(
        windowID: Int,
        contentBounds: CGRect,
        windows: [CoverageWindow],
        dockPIDs: Set<pid_t> = [],
        displayBounds: [CGRect] = []
    ) -> Bool {
        coveringRects(windowID: windowID, contentBounds: contentBounds, windows: windows,
                      dockPIDs: dockPIDs, displayBounds: displayBounds).contains { candidate in
            let overlap = contentBounds.intersection(candidate)
            return !overlap.isNull && overlap.width > 0 && overlap.height > 0
        }
    }

    /// Share of the widget hidden by windows in front, sampled on an 8×8 grid of cell centres.
    /// Sampling handles several overlapping covers without computing a union of rectangles.
    static func coveredFraction(
        windowID: Int,
        contentBounds: CGRect,
        windows: [CoverageWindow],
        dockPIDs: Set<pid_t> = [],
        displayBounds: [CGRect] = []
    ) -> CGFloat {
        let covers = coveringRects(windowID: windowID, contentBounds: contentBounds, windows: windows,
                                   dockPIDs: dockPIDs, displayBounds: displayBounds)
            .filter { $0.intersects(contentBounds) }
        guard !covers.isEmpty else { return 0 }
        let steps = 8
        var hidden = 0
        for row in 0..<steps {
            for column in 0..<steps {
                let point = CGPoint(
                    x: contentBounds.minX + contentBounds.width * (CGFloat(column) + 0.5) / CGFloat(steps),
                    y: contentBounds.minY + contentBounds.height * (CGFloat(row) + 0.5) / CGFloat(steps)
                )
                if covers.contains(where: { $0.contains(point) }) { hidden += 1 }
            }
        }
        return CGFloat(hidden) / CGFloat(steps * steps)
    }

    private static func coveringRects(
        windowID: Int,
        contentBounds: CGRect,
        windows: [CoverageWindow],
        dockPIDs: Set<pid_t>,
        displayBounds: [CGRect]
    ) -> [CGRect] {
        guard !contentBounds.isEmpty,
              let target = windows.firstIndex(where: { $0.id == windowID }) else { return [] }
        return windows[..<target].filter { candidate in
            // Desktop backgrounds/icon surfaces are not app content. Ignore invisible helper
            // windows, and mere edge contact, but pause for any actual app-window overlap.
            guard candidate.layer >= 0, candidate.alpha > 0.05 else { return false }
            if let owner = candidate.ownerName, captureOverlayOwners.contains(owner) { return false }
            // Display-sized windows above the screen-saver level are system overlays (capture
            // crosshairs, accessibility zoom shields), not app content hiding the desktop.
            if candidate.layer > Int(CGWindowLevelForKey(.screenSaverWindow)),
               displayBounds.contains(where: { !$0.isEmpty && candidate.bounds.contains($0) }) {
                return false
            }
            // macOS can report an opaque, display-sized Dock helper above every widget even
            // when the desktop is visible. Exclude only that shell surface, not app panels
            // at the same level or the actual Dock strip. AppKit's occlusion signal still
            // pauses playback when the system genuinely hides the widget.
            if let ownerPID = candidate.ownerPID,
               dockPIDs.contains(ownerPID),
               candidate.layer == Int(CGWindowLevelForKey(.dockWindow)),
               displayBounds.contains(where: { !$0.isEmpty && candidate.bounds.contains($0) }) {
                return false
            }
            return true
        }.map(\.bounds)
    }

    /// Convert the photo rectangle using its own WindowServer bounds. This also works on
    /// displays above or left of the primary display, without assuming a primary screen height.
    static func contentBounds(photo: CGRect, appKitWindow: CGRect, serverWindow: CGRect) -> CGRect {
        CGRect(x: serverWindow.minX + photo.minX - appKitWindow.minX,
               y: serverWindow.minY + appKitWindow.maxY - photo.maxY,
               width: photo.width, height: photo.height)
    }
}

/// One metadata snapshot per tick for every widget, including while a covering app is dragged.
/// AppKit's occlusion notification alone does not fire for partial coverage changes.
@MainActor
final class WindowCoverageMonitor {
    static let shared = WindowCoverageMonitor()
    private let windows = NSHashTable<DesktopPhotoWindow>.weakObjects()
    private var timer: Timer?
    var isPolling: Bool { timer != nil }

    func add(_ window: DesktopPhotoWindow) {
        guard window.hasDynamicContent else { remove(window); return }
        // Re-adding a tracked window is a no-op. Refreshing here would issue one WindowServer
        // query per widget on every sync, and syncs run for each visible widget.
        guard !windows.contains(window) else { return }
        windows.add(window)
        if timer == nil {
            let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.refresh() }
            }
            timer.tolerance = 0.1
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        }
        refresh()
    }

    func remove(_ window: DesktopPhotoWindow) {
        windows.remove(window)
        if windows.allObjects.isEmpty {
            timer?.invalidate()
            timer = nil
        }
    }

    func refresh() {
        // Other blockers already stop all expensive work. Avoid querying WindowServer while
        // sleeping or conserving energy; refresh on the next tick when those conditions end.
        // Pointer-driven effects outlive the power-saving blockers, so their widgets still
        // need to learn when another app covers or uncovers them.
        let decision = RuntimeActivityPolicy.decision(for: RuntimeActivityInput(
            environment: RuntimeActivityCenter.shared.environment
        ))
        guard decision.allowsInteractiveEffects else { return }
        let targets = windows.allObjects.filter {
            $0.isVisible && $0.hasDynamicContent
                && (decision.allowsExpensiveAnimation || $0.hasPointerDrivenEffect)
        }
        guard !targets.isEmpty else { return }
        // Keep desktop entries: excluding them also removes Arras desktop-level widgets.
        // The policy filters background layers only among potential covering windows.
        guard let info = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly], kCGNullWindowID
        ) as? [[String: Any]] else { return }
        // Caption/guide windows have large transparent canvases. Their window
        // rectangles are not covers, even when WindowServer briefly retains
        // an ordered-out panel after AppKit marks it invisible.
        let chromeIDs = Set(NSApp.windows.filter {
            #if ARRAS_APP_STORE
            if $0 is DesktopDecorationsPanel { return true }
            #endif
            return $0 is CollageLabelWindow || $0 is SnapGuideOverlay
        }.map(\.windowNumber))
        let dockPIDs = Set(NSRunningApplication.runningApplications(
            withBundleIdentifier: "com.apple.dock"
        ).map(\.processIdentifier))
        // Use Quartz display coordinates, matching kCGWindowBounds on Retina and on displays
        // above or left of the primary display. AppKit's screen rectangles have a flipped Y.
        let displayBounds = NSScreen.screens.compactMap { screen -> CGRect? in
            guard let number = screen.deviceDescription[
                NSDeviceDescriptionKey("NSScreenNumber")
            ] as? NSNumber else { return nil }
            return CGDisplayBounds(CGDirectDisplayID(number.uint32Value))
        }
        let snapshot = info.compactMap { entry -> CoverageWindow? in
            guard let id = entry[kCGWindowNumber as String] as? Int,
                  !chromeIDs.contains(id),
                  let bounds = entry[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: bounds),
                  let layer = entry[kCGWindowLayer as String] as? Int else { return nil }
            return CoverageWindow(id: id, bounds: rect, layer: layer,
                                  alpha: entry[kCGWindowAlpha as String] as? Double ?? 1,
                                  ownerPID: entry[kCGWindowOwnerPID as String] as? pid_t,
                                  ownerName: entry[kCGWindowOwnerName as String] as? String)
        }
        for window in targets {
            guard let record = snapshot.first(where: { $0.id == window.windowNumber }) else {
                window.setCoverage(overlapped: false, mostlyHidden: false)
                continue
            }
            let bounds = WindowCoveragePolicy.contentBounds(
                photo: window.visualFrame, appKitWindow: window.frame, serverWindow: record.bounds
            )
            let hidden = WindowCoveragePolicy.coveredFraction(
                windowID: window.windowNumber, contentBounds: bounds, windows: snapshot,
                dockPIDs: dockPIDs, displayBounds: displayBounds
            )
            let overlapped = hidden > 0 || WindowCoveragePolicy.isCovered(
                windowID: window.windowNumber, contentBounds: bounds, windows: snapshot,
                dockPIDs: dockPIDs, displayBounds: displayBounds
            )
            window.setCoverage(overlapped: overlapped,
                               mostlyHidden: hidden >= WindowCoveragePolicy.mostlyHiddenFraction)
        }
    }
}
