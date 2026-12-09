import AppKit

/// Vector template icon for the macOS menu bar item (`18×18pt`),
/// distilled from Arras's three-tile mark (L-block, cantilevered accent bar, bottom-right block).
enum MenuBarIcon {
    static let canvasSize = NSSize(width: 18, height: 18)

    /// Builds a pixel-snapped macOS template `NSImage` derived from the Arras app logo.
    static func makeTemplateImage() -> NSImage {
        let image = NSImage(size: canvasSize, flipped: true) { _ in
            NSColor.black.setFill()
            NSColor.black.setStroke()

            // 1. Bold L-shaped anchor block (left + bottom foot)
            let x0: CGFloat = 1.25
            let xStem: CGFloat = 5.75
            let xFoot: CGFloat = 8.0
            let yTop: CGFloat = 2.5
            let yStep: CGFloat = 10.75
            let yBottom: CGFloat = 15.5
            let rOuter: CGFloat = 1.25
            let rInner: CGFloat = 0.45

            let vertices: [(point: NSPoint, radius: CGFloat)] = [
                (NSPoint(x: x0, y: yTop), rOuter),
                (NSPoint(x: xStem, y: yTop), rOuter),
                (NSPoint(x: xStem, y: yStep), rInner),
                (NSPoint(x: xFoot, y: yStep), rOuter),
                (NSPoint(x: xFoot, y: yBottom), rOuter),
                (NSPoint(x: x0, y: yBottom), rOuter)
            ]

            let lBlock = NSBezierPath()
            let startMid = NSPoint(
                x: (vertices[5].point.x + vertices[0].point.x) * 0.5,
                y: (vertices[5].point.y + vertices[0].point.y) * 0.5
            )
            lBlock.move(to: startMid)
            for idx in vertices.indices {
                let current = vertices[idx]
                let next = idx + 1 < vertices.count ? vertices[idx + 1].point : startMid
                lBlock.appendArc(from: current.point, to: next, radius: current.radius)
            }
            lBlock.close()
            lBlock.fill()

            // 2. Top-right cantilevered accent bar (outlined stroke matching the terracotta tile)
            let barStroke: CGFloat = 1.35
            let barRect = NSRect(x: 6.75, y: 2.5, width: 10.0, height: 5.25)
                .insetBy(dx: barStroke * 0.5, dy: barStroke * 0.5)
            let accentBar = NSBezierPath(roundedRect: barRect, xRadius: 1.15, yRadius: 1.15)
            accentBar.lineWidth = barStroke
            accentBar.stroke()

            // 3. Bottom-right vertical block
            let rightBlock = NSBezierPath(
                roundedRect: NSRect(x: 9.0, y: 8.75, width: 5.75, height: 6.75),
                xRadius: 1.25,
                yRadius: 1.25
            )
            rightBlock.fill()

            return true
        }
        image.isTemplate = true
        return image
    }
}
