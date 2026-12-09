import SwiftUI

// MARK: - Desktop Decorations View

/// Native macOS selector for Arras Pro Desktop Decorations. Embeddable in Preferences
/// or a standalone menu-bar popover while remaining decoupled from Pro entitlement storage.
struct DesktopDecorationsView: View {
    @ObservedObject var controller: DesktopDecorationsController
    let hasProAccess: Bool
    var onRequestProPreview: (DesktopDecorationKind) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 8), count: 3)

    @MainActor
    init(
        controller: DesktopDecorationsController? = nil,
        hasProAccess: Bool,
        onRequestProPreview: @escaping (DesktopDecorationKind) -> Void = { _ in }
    ) {
        self.controller = controller ?? DesktopDecorationsController.shared
        self.hasProAccess = hasProAccess
        self.onRequestProPreview = onRequestProPreview
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            LazyVGrid(columns: columns, spacing: 8) {
                ForEach(DesktopDecorationKind.allCases) { kind in
                    decorationCard(for: kind)
                }
            }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.16), value: controller.activeDecoration)

            if controller.activeDecoration == .stringLights {
                HStack(spacing: 10) {
                    Text("Style")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                    Picker("String lights style", selection: $controller.stringLightsMode) {
                        ForEach(StringLightsMode.allCases) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .controlSize(.small)
                    .accessibilityLabel("String lights style")
                    .accessibilityHint("Chooses how bulbs along the top of your photo frames glow or animate")
                }
                .padding(.top, 2)
            }

            if controller.activeDecoration != .none {
                HStack(spacing: 10) {
                    Text("Intensity")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                    Slider(value: $controller.intensity, in: 0.2...1.0, step: 0.05)
                        .controlSize(.small)
                        .accessibilityLabel("Decoration intensity")
                        .accessibilityValue("\(Int((controller.intensity * 100).rounded())) percent")
                        .accessibilityHint("Adjusts how dense or bright the desktop decoration appears")
                    Text("\(Int((controller.intensity * 100).rounded()))%")
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(width: 34, alignment: .trailing)
                }
            }

            if reduceMotion && controller.activeDecoration != .none {
                Text("Reduce Motion is on. Decorations stay still on your desktop.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Text("A new decoration ships free to Pro owners for each festival.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("desktop-decorations-view")
    }

    // MARK: - Decoration card

    private func decorationCard(for kind: DesktopDecorationKind) -> some View {
        let isSelected = controller.activeDecoration == kind
        let showsProBadge = kind.requiresPro && !hasProAccess
        let borderOpacity = contrast == .increased ? 0.34 : 0.16

        return Button {
            select(kind)
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                DecorationPreviewSwatch(
                    kind: kind,
                    stringLightsMode: controller.stringLightsMode
                )
                .frame(height: 50)
                .frame(maxWidth: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.75)
                )
                .accessibilityHidden(true)

                HStack(alignment: .center, spacing: 4) {
                    Text(kind.displayName)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    if showsProBadge {
                        Text("Pro")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(Color.primary.opacity(0.08))
                            )
                            .accessibilityHidden(true)
                    }
                }

                Text(kind.detail)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, minHeight: 26, alignment: .topLeading)
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isSelected ? Color.accentColor.opacity(0.10) : Color(nsColor: .controlBackgroundColor).opacity(0.6))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(
                        isSelected ? Color.accentColor : Color.primary.opacity(borderOpacity),
                        lineWidth: isSelected ? 1.5 : 1.0
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .help(kind.detail)
        .accessibilityLabel(showsProBadge ? "\(kind.displayName), Arras Pro" : kind.displayName)
        .accessibilityValue(isSelected ? "Selected" : "Not selected")
        .accessibilityHint(
            showsProBadge
                ? "\(kind.detail) Previews this Arras Pro decoration."
                : kind.detail
        )
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("decoration-option-\(kind.rawValue)")
    }

    private func select(_ kind: DesktopDecorationKind) {
        if kind == .none || hasProAccess {
            controller.activeDecoration = kind
        } else {
            onRequestProPreview(kind)
        }
    }
}

// MARK: - Drawn Vector Preview Swatches

private struct DecorationPreviewSwatch: View {
    let kind: DesktopDecorationKind
    let stringLightsMode: StringLightsMode

    var body: some View {
        Canvas { context, size in
            drawBackdrop(in: &context, size: size)
            switch kind {
            case .none:
                drawMiniFrame(in: &context, size: size, borderColor: Color.primary.opacity(0.28))
                var slash = Path()
                slash.move(to: CGPoint(x: size.width * 0.36, y: size.height * 0.72))
                slash.addLine(to: CGPoint(x: size.width * 0.64, y: size.height * 0.28))
                context.stroke(slash, with: .color(.secondary.opacity(0.45)), lineWidth: 1.5)

            case .snow:
                let frame = drawMiniFrame(in: &context, size: size, borderColor: .white.opacity(0.85))
                var drift = Path()
                drift.move(to: CGPoint(x: frame.minX - 1, y: frame.minY + 1))
                drift.addCurve(
                    to: CGPoint(x: frame.midX, y: frame.minY - 5.5),
                    control1: CGPoint(x: frame.minX + frame.width * 0.16, y: frame.minY - 6.5),
                    control2: CGPoint(x: frame.minX + frame.width * 0.38, y: frame.minY - 4.0)
                )
                drift.addCurve(
                    to: CGPoint(x: frame.maxX + 1, y: frame.minY + 1),
                    control1: CGPoint(x: frame.midX + frame.width * 0.20, y: frame.minY - 7.0),
                    control2: CGPoint(x: frame.maxX - frame.width * 0.12, y: frame.minY - 5.0)
                )
                drift.closeSubpath()
                context.fill(drift, with: .color(.white.opacity(0.96)))

                let flakes: [(CGFloat, CGFloat, CGFloat)] = [
                    (0.14, 0.22, 2.2), (0.30, 0.16, 1.6), (0.56, 0.18, 2.0),
                    (0.80, 0.26, 2.3), (0.20, 0.62, 1.7), (0.86, 0.68, 1.8),
                    (0.70, 0.12, 1.4), (0.44, 0.26, 1.5),
                ]
                for (fx, fy, r) in flakes {
                    let rect = CGRect(x: size.width * fx - r, y: size.height * fy - r, width: r * 2, height: r * 2)
                    context.fill(Path(ellipseIn: rect), with: .color(.white.opacity(0.88)))
                }

            case .stringLights:
                let frame = drawMiniFrame(in: &context, size: size, borderColor: .white.opacity(0.45))
                let start = CGPoint(x: frame.minX - 10, y: frame.minY + 1)
                let end = CGPoint(x: frame.maxX + 10, y: frame.minY + 1)
                let ctrl = CGPoint(x: frame.midX, y: frame.minY + 11)
                var wire = Path()
                wire.move(to: start)
                wire.addQuadCurve(to: end, control: ctrl)
                context.stroke(wire, with: .color(Color(white: 0.15)), lineWidth: 1.4)

                let warmColor = Color(red: 1.0, green: 0.80, blue: 0.36)
                let multi: [Color] = [
                    Color(red: 1.0, green: 0.38, blue: 0.35),
                    Color(red: 1.0, green: 0.78, blue: 0.24),
                    Color(red: 0.28, green: 0.84, blue: 0.48),
                    Color(red: 0.34, green: 0.68, blue: 1.0),
                    Color(red: 1.0, green: 0.54, blue: 0.32),
                ]
                let bulbCount = 5
                for i in 0..<bulbCount {
                    let t = (CGFloat(i) + 0.5) / CGFloat(bulbCount)
                    let oneMinusT = 1.0 - t
                    let bx = oneMinusT * oneMinusT * start.x + 2 * oneMinusT * t * ctrl.x + t * t * end.x
                    let by = oneMinusT * oneMinusT * start.y + 2 * oneMinusT * t * ctrl.y + t * t * end.y + 3.2
                    let color: Color = (stringLightsMode == .multicolour || stringLightsMode == .chase)
                        ? multi[i % multi.count]
                        : warmColor
                    let halo = CGRect(x: bx - 7, y: by - 7, width: 14, height: 14)
                    context.fill(Path(ellipseIn: halo), with: .color(color.opacity(0.32)))
                    let bulb = CGRect(x: bx - 2.6, y: by - 3.0, width: 5.2, height: 6.0)
                    context.fill(Path(ellipseIn: bulb), with: .color(color))
                }

            case .diwaliDiyas:
                let frame = drawMiniFrame(in: &context, size: size, borderColor: Color(red: 0.96, green: 0.78, blue: 0.42).opacity(0.55))
                let xs = [frame.minX + frame.width * 0.28, frame.maxX - frame.width * 0.28]
                let baseY = frame.maxY - 1
                for x in xs {
                    let glow = CGRect(x: x - 11, y: baseY - 19, width: 22, height: 22)
                    context.fill(Path(ellipseIn: glow), with: .color(Color(red: 1.0, green: 0.72, blue: 0.20).opacity(0.36)))

                    var bowl = Path()
                    bowl.move(to: CGPoint(x: x - 7, y: baseY - 4))
                    bowl.addQuadCurve(to: CGPoint(x: x + 7, y: baseY - 4), control: CGPoint(x: x, y: baseY + 3))
                    bowl.closeSubpath()
                    context.fill(bowl, with: .color(Color(red: 0.76, green: 0.36, blue: 0.18)))

                    var flame = Path()
                    flame.move(to: CGPoint(x: x, y: baseY - 4))
                    flame.addQuadCurve(to: CGPoint(x: x, y: baseY - 13), control: CGPoint(x: x - 3.5, y: baseY - 8))
                    flame.addQuadCurve(to: CGPoint(x: x, y: baseY - 4), control: CGPoint(x: x + 3.5, y: baseY - 8))
                    context.fill(flame, with: .color(Color(red: 1.0, green: 0.84, blue: 0.30)))
                }

            case .holiColourDust:
                let puffs: [(CGFloat, CGFloat, CGFloat, Color)] = [
                    (0.24, 0.42, 22, Color(red: 1.00, green: 0.48, blue: 0.06)),
                    (0.54, 0.34, 24, Color(red: 0.91, green: 0.14, blue: 0.48)),
                    (0.78, 0.56, 22, Color(red: 0.04, green: 0.72, blue: 0.78)),
                    (0.42, 0.70, 20, Color(red: 1.00, green: 0.74, blue: 0.05)),
                ]
                for (px, py, r, color) in puffs {
                    let center = CGPoint(x: size.width * px, y: size.height * py)
                    context.fill(
                        Path(ellipseIn: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)),
                        with: .radialGradient(
                            Gradient(colors: [color.opacity(0.48), color.opacity(0.0)]),
                            center: center,
                            startRadius: 0,
                            endRadius: r
                        )
                    )
                }

            case .halloweenCobwebs:
                let frame = drawMiniFrame(in: &context, size: size, borderColor: .white.opacity(0.32))
                let corner = CGPoint(x: frame.minX, y: frame.minY)
                let radius: CGFloat = 22
                var web = Path()
                for i in 0..<5 {
                    let angle = (CGFloat(i) / 4.0) * (.pi * 0.5)
                    web.move(to: corner)
                    web.addLine(to: CGPoint(x: corner.x + cos(angle) * radius, y: corner.y + sin(angle) * radius))
                }
                for ring in [0.42 as CGFloat, 0.72, 0.96] {
                    let r = radius * ring
                    for i in 0..<4 {
                        let a0 = (CGFloat(i) / 4.0) * (.pi * 0.5)
                        let a1 = (CGFloat(i + 1) / 4.0) * (.pi * 0.5)
                        let mid = (a0 + a1) * 0.5
                        web.move(to: CGPoint(x: corner.x + cos(a0) * r, y: corner.y + sin(a0) * r))
                        web.addQuadCurve(
                            to: CGPoint(x: corner.x + cos(a1) * r, y: corner.y + sin(a1) * r),
                            control: CGPoint(x: corner.x + cos(mid) * r * 0.78, y: corner.y + sin(mid) * r * 0.78)
                        )
                    }
                }
                context.stroke(web, with: .color(.white.opacity(0.65)), lineWidth: 0.8)

                let threadTop = CGPoint(x: frame.maxX - 9, y: frame.minY)
                let spider = CGPoint(x: frame.maxX - 9, y: frame.minY + 15)
                var thread = Path()
                thread.move(to: threadTop)
                thread.addLine(to: spider)
                context.stroke(thread, with: .color(.white.opacity(0.55)), lineWidth: 0.7)
                context.fill(
                    Path(ellipseIn: CGRect(x: spider.x - 2.6, y: spider.y - 2.6, width: 5.2, height: 5.2)),
                    with: .color(Color(white: 0.08))
                )

            case .springPetals:
                let spots: [(CGFloat, CGFloat, CGFloat, Color)] = [
                    (0.20, 0.28, -0.4, Color(red: 0.99, green: 0.82, blue: 0.88)),
                    (0.46, 0.22, 0.5, Color(red: 0.96, green: 0.70, blue: 0.79)),
                    (0.76, 0.30, -0.2, Color(red: 1.00, green: 0.96, blue: 0.95)),
                    (0.32, 0.64, 0.8, Color(red: 0.97, green: 0.75, blue: 0.83)),
                    (0.64, 0.68, -0.6, Color(red: 0.99, green: 0.85, blue: 0.90)),
                    (0.84, 0.72, 0.3, Color(red: 0.96, green: 0.72, blue: 0.80)),
                ]
                for (px, py, rot, color) in spots {
                    var copy = context
                    copy.translateBy(x: size.width * px, y: size.height * py)
                    copy.rotate(by: Angle(radians: Double(rot)))
                    let rect = CGRect(x: -5.5, y: -3.2, width: 11, height: 6.4)
                    copy.fill(Path(ellipseIn: rect), with: .color(color))
                }

            case .autumnLeaves:
                let frame = drawMiniFrame(in: &context, size: size, borderColor: Color(red: 0.62, green: 0.34, blue: 0.16).opacity(0.45))
                let leaves: [(CGFloat, CGFloat, CGFloat, Color)] = [
                    (frame.minX + 10, frame.minY - 1, -0.3, Color(red: 0.85, green: 0.45, blue: 0.10)),
                    (frame.midX, frame.minY - 2, 0.25, Color(red: 0.74, green: 0.24, blue: 0.14)),
                    (frame.maxX - 10, frame.minY - 1, 0.5, Color(red: 0.90, green: 0.66, blue: 0.16)),
                    (size.width * 0.20, size.height * 0.22, -0.5, Color(red: 0.78, green: 0.34, blue: 0.15)),
                    (size.width * 0.82, size.height * 0.34, 0.4, Color(red: 0.88, green: 0.55, blue: 0.12)),
                ]
                for (lx, ly, rot, color) in leaves {
                    var copy = context
                    copy.translateBy(x: lx, y: ly)
                    copy.rotate(by: Angle(radians: Double(rot)))
                    var leaf = Path()
                    leaf.move(to: CGPoint(x: -5.5, y: 0))
                    leaf.addQuadCurve(to: CGPoint(x: 5.5, y: 0), control: CGPoint(x: 0, y: -5.2))
                    leaf.addQuadCurve(to: CGPoint(x: -5.5, y: 0), control: CGPoint(x: 0, y: 5.2))
                    copy.fill(leaf, with: .color(color))
                }

            case .monsoonRain:
                let frame = drawMiniFrame(in: &context, size: size, borderColor: .white.opacity(0.45))
                var streaks = Path()
                for i in 0..<7 {
                    let sx = size.width * (0.08 + CGFloat(i) * 0.14)
                    let sy = size.height * (i % 2 == 0 ? 0.10 : 0.26)
                    streaks.move(to: CGPoint(x: sx, y: sy))
                    streaks.addLine(to: CGPoint(x: sx - 5, y: sy + 18))
                }
                context.stroke(streaks, with: .color(Color(red: 0.78, green: 0.89, blue: 0.99).opacity(0.55)), lineWidth: 1.0)

                let drops: [(CGFloat, CGFloat, CGFloat)] = [
                    (frame.minX + frame.width * 0.26, frame.minY + frame.height * 0.34, 2.2),
                    (frame.minX + frame.width * 0.58, frame.minY + frame.height * 0.62, 2.6),
                    (frame.minX + frame.width * 0.76, frame.minY + frame.height * 0.28, 1.9),
                ]
                for (dx, dy, r) in drops {
                    let dropRect = CGRect(x: dx - r, y: dy - r * 1.25, width: r * 2, height: r * 2.5)
                    context.fill(Path(ellipseIn: dropRect), with: .color(.white.opacity(0.58)))
                    let glint = CGRect(x: dx - r * 0.45, y: dy - r * 0.7, width: 1.4, height: 1.4)
                    context.fill(Path(ellipseIn: glint), with: .color(.white.opacity(0.95)))
                }
            }
        }
    }

    private func drawBackdrop(in context: inout GraphicsContext, size: CGSize) {
        let rect = CGRect(origin: .zero, size: size)
        let colors: [Color]
        switch kind {
        case .none:
            colors = [Color.primary.opacity(0.05), Color.primary.opacity(0.03)]
        case .snow:
            colors = [Color(red: 0.22, green: 0.30, blue: 0.44), Color(red: 0.34, green: 0.44, blue: 0.58)]
        case .stringLights:
            colors = [Color(red: 0.14, green: 0.16, blue: 0.24), Color(red: 0.20, green: 0.21, blue: 0.30)]
        case .diwaliDiyas:
            colors = [Color(red: 0.16, green: 0.11, blue: 0.24), Color(red: 0.28, green: 0.16, blue: 0.24)]
        case .holiColourDust:
            colors = [Color(red: 0.97, green: 0.96, blue: 0.94), Color(red: 0.94, green: 0.92, blue: 0.96)]
        case .halloweenCobwebs:
            colors = [Color(red: 0.17, green: 0.18, blue: 0.24), Color(red: 0.24, green: 0.23, blue: 0.30)]
        case .springPetals:
            colors = [Color(red: 0.87, green: 0.92, blue: 0.98), Color(red: 0.97, green: 0.92, blue: 0.94)]
        case .autumnLeaves:
            colors = [Color(red: 0.94, green: 0.89, blue: 0.81), Color(red: 0.88, green: 0.78, blue: 0.67)]
        case .monsoonRain:
            colors = [Color(red: 0.20, green: 0.29, blue: 0.38), Color(red: 0.28, green: 0.38, blue: 0.48)]
        }
        context.fill(
            Path(rect),
            with: .linearGradient(
                Gradient(colors: colors),
                startPoint: CGPoint(x: 0, y: 0),
                endPoint: CGPoint(x: 0, y: size.height)
            )
        )
    }

    @discardableResult
    private func drawMiniFrame(
        in context: inout GraphicsContext,
        size: CGSize,
        borderColor: Color
    ) -> CGRect {
        let frameWidth = min(56, size.width * 0.54)
        let frameHeight = min(30, size.height * 0.58)
        let rect = CGRect(
            x: (size.width - frameWidth) * 0.5,
            y: (size.height - frameHeight) * 0.56,
            width: frameWidth,
            height: frameHeight
        )
        let path = Path(roundedRect: rect, cornerRadius: 3)
        context.fill(path, with: .color(.white.opacity(0.14)))
        context.stroke(path, with: .color(borderColor), lineWidth: 1.2)
        return rect
    }
}
