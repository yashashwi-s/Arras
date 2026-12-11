import SwiftUI

// MARK: - Desktop Decorations View

/// Native macOS selector for Desktop Decorations. Access is decided per decoration by the
/// caller, so a free-this-season item can sit beside Pro ones without this view knowing why.
struct DesktopDecorationsView: View {
    @ObservedObject var controller: DesktopDecorationsController
    var hasAccess: (DesktopDecorationKind) -> Bool
    var freeBadge: (DesktopDecorationKind) -> String?
    var onRequestProPreview: (DesktopDecorationKind) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    private let columns = [GridItem(.adaptive(minimum: 168, maximum: 260), spacing: 10)]

    @MainActor
    init(
        controller: DesktopDecorationsController? = nil,
        hasAccess: @escaping (DesktopDecorationKind) -> Bool,
        freeBadge: @escaping (DesktopDecorationKind) -> String? = { _ in nil },
        onRequestProPreview: @escaping (DesktopDecorationKind) -> Void = { _ in }
    ) {
        self.controller = controller ?? DesktopDecorationsController.shared
        self.hasAccess = hasAccess
        self.freeBadge = freeBadge
        self.onRequestProPreview = onRequestProPreview
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            LazyVGrid(columns: columns, spacing: 10) {
                ForEach(DesktopDecorationKind.allCases) { decorationCard(for: $0) }
            }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.16), value: controller.activeDecoration)

            if controller.activeDecoration == .stringLights {
                HStack(spacing: 10) {
                    Text("Style").font(.system(size: 12)).foregroundStyle(.secondary)
                    Picker("String lights style", selection: $controller.stringLightsMode) {
                        ForEach(StringLightsMode.allCases) { Text($0.displayName).tag($0) }
                    }
                    .pickerStyle(.segmented).labelsHidden().controlSize(.small)
                    .accessibilityLabel("String lights style")
                    .accessibilityHint("Chooses how bulbs along the top of your photo frames glow or animate")
                }
                .padding(.top, 2)
            }

            if controller.activeDecoration != .none {
                let percent = Int((controller.intensity * 100).rounded())
                HStack(spacing: 10) {
                    Text("Intensity").font(.system(size: 12)).foregroundStyle(.secondary)
                    Slider(value: $controller.intensity, in: 0.2...1.0, step: 0.05).controlSize(.small)
                        .accessibilityLabel("Decoration intensity")
                        .accessibilityValue("\(percent) percent")
                        .accessibilityHint("Adjusts how dense or bright the desktop decoration appears")
                    Text("\(percent)%").font(.caption).monospacedDigit().foregroundStyle(.secondary).frame(width: 34, alignment: .trailing)
                }
            }

            let staticReduceMotion = reduceMotion || controller.isReduceMotionEnabled
            if staticReduceMotion && controller.activeDecoration != .none {
                Text("Reduce Motion is on. Decorations stay still on your desktop.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else if controller.prefersLowPowerMotion && controller.activeDecoration != .none && controller.requiresDisplayLink {
                Text("Low power mode is active. Motion steps down to save battery.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("desktop-decorations-view")
    }

    private func decorationCard(for kind: DesktopDecorationKind) -> some View {
        let selected = controller.activeDecoration == kind
        let unlocked = kind == .none || hasAccess(kind)
        let free = kind == .none ? nil : freeBadge(kind)
        let showsPro = !unlocked
        let card = RoundedRectangle(cornerRadius: 10, style: .continuous)
        let swatch = RoundedRectangle(cornerRadius: 7, style: .continuous)

        return Button {
            if unlocked { controller.activeDecoration = kind } else { onRequestProPreview(kind) }
        } label: {
            VStack(alignment: .leading, spacing: 7) {
                DecorationPreviewSwatch(kind: kind, stringLightsMode: controller.stringLightsMode)
                    .frame(maxWidth: .infinity, minHeight: 84, maxHeight: 84).clipShape(swatch)
                    .overlay(swatch.strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.75))
                    .accessibilityHidden(true)
                HStack(spacing: 4) {
                    Text(kind.displayName).font(.callout.weight(.medium)).foregroundStyle(.primary).lineLimit(1)
                    Spacer(minLength: 0)
                    if let free { FreeItemBadge(text: free).accessibilityHidden(true) }
                    else if showsPro { ProBadge().accessibilityHidden(true) }
                }
                Text(kind.detail)
                    .font(.caption).foregroundStyle(.secondary).lineLimit(3).multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .topLeading)
            }
            .padding(10).frame(maxWidth: .infinity, alignment: .leading)
            .background(selected ? Color.accentColor.opacity(0.10) : Color(nsColor: .controlBackgroundColor).opacity(0.6), in: card)
            .overlay(card.strokeBorder(selected ? Color.accentColor : Color.primary.opacity(contrast == .increased ? 0.34 : 0.16), lineWidth: selected ? 1.5 : 1.0))
            .contentShape(card)
        }
        .buttonStyle(.plain)
        .help(kind.detail)
        .accessibilityLabel(showsPro ? "\(kind.displayName), Arras Pro" : (free.map { "\(kind.displayName), \($0)" } ?? kind.displayName))
        .accessibilityValue(selected ? "Selected" : "Not selected")
        .accessibilityHint(showsPro ? "\(kind.detail) Previews this Arras Pro decoration." : kind.detail)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("decoration-option-\(kind.rawValue)")
    }
}

// MARK: - Drawn Vector Preview Swatches

private struct DecorationPreviewSwatch: View {
    let kind: DesktopDecorationKind
    let stringLightsMode: StringLightsMode

    private static func rgb(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1) -> Color { Color(red: r, green: g, blue: b).opacity(a) }
    private static func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }

    var body: some View {
        Canvas { ctx, full in
            // The vector art is drawn on a 50 pt tall stage; scale it to the card so
            // larger cards stay crisp and in proportion instead of floating in empty space.
            let k = max(1, full.height / 50)
            ctx.scaleBy(x: k, y: k)
            let s = CGSize(width: full.width / k, height: full.height / k)
            ctx.fill(Path(CGRect(origin: .zero, size: s)), with: .linearGradient(Gradient(colors: backdrop), startPoint: .zero, endPoint: Self.pt(0, s.height)))
            switch kind {
            case .none:
                miniFrame(&ctx, s, .primary.opacity(0.28))
                stroke(&ctx, .secondary.opacity(0.45), 1.5) { $0.move(to: Self.pt(s.width * 0.36, s.height * 0.72)); $0.addLine(to: Self.pt(s.width * 0.64, s.height * 0.28)) }
            case .snow:
                let f = miniFrame(&ctx, s, .white.opacity(0.85))
                fill(&ctx, .white.opacity(0.96)) {
                    $0.move(to: Self.pt(f.minX - 1, f.minY + 1))
                    $0.addCurve(to: Self.pt(f.midX, f.minY - 5.5), control1: Self.pt(f.minX + f.width * 0.16, f.minY - 6.5), control2: Self.pt(f.minX + f.width * 0.38, f.minY - 4.0))
                    $0.addCurve(to: Self.pt(f.maxX + 1, f.minY + 1), control1: Self.pt(f.midX + f.width * 0.20, f.minY - 7.0), control2: Self.pt(f.maxX - f.width * 0.12, f.minY - 5.0))
                }
                for (fx, fy, r) in [(0.14, 0.22, 2.2), (0.30, 0.16, 1.6), (0.56, 0.18, 2.0), (0.80, 0.26, 2.3), (0.20, 0.62, 1.7), (0.86, 0.68, 1.8), (0.70, 0.12, 1.4), (0.44, 0.26, 1.5)] as [(CGFloat, CGFloat, CGFloat)] {
                    dot(&ctx, Self.pt(s.width * fx, s.height * fy), r, color: .white.opacity(0.88))
                }
            case .stringLights:
                let f = miniFrame(&ctx, s, .white.opacity(0.45))
                let p0 = Self.pt(f.minX - 10, f.minY + 1), p2 = Self.pt(f.maxX + 10, f.minY + 1), ctrl = Self.pt(f.midX, f.minY + 11)
                stroke(&ctx, Color(white: 0.15), 1.4) { $0.move(to: p0); $0.addQuadCurve(to: p2, control: ctrl) }
                let multi = [Self.rgb(1, 0.38, 0.35), Self.rgb(1, 0.78, 0.24), Self.rgb(0.28, 0.84, 0.48), Self.rgb(0.34, 0.68, 1), Self.rgb(1, 0.54, 0.32)]
                let colorful = stringLightsMode == .multicolour || stringLightsMode == .chase
                for i in 0..<5 {
                    let t = (CGFloat(i) + 0.5) / 5.0, u = 1.0 - t
                    let c = Self.pt(u * u * p0.x + 2 * u * t * ctrl.x + t * t * p2.x, u * u * p0.y + 2 * u * t * ctrl.y + t * t * p2.y + 3.2)
                    let col = colorful ? multi[i] : Self.rgb(1, 0.80, 0.36)
                    dot(&ctx, c, 7, color: col.opacity(0.32)); dot(&ctx, c, 2.6, ry: 3.0, color: col)
                }
            case .diwaliDiyas:
                let f = miniFrame(&ctx, s, Self.rgb(0.96, 0.78, 0.42, 0.55)), y = f.maxY - 1
                for x in [f.minX + f.width * 0.28, f.maxX - f.width * 0.28] {
                    dot(&ctx, Self.pt(x, y - 8), 11, color: Self.rgb(1, 0.72, 0.20, 0.36))
                    fill(&ctx, Self.rgb(0.76, 0.36, 0.18)) { $0.move(to: Self.pt(x - 7, y - 4)); $0.addQuadCurve(to: Self.pt(x + 7, y - 4), control: Self.pt(x, y + 3)) }
                    fill(&ctx, Self.rgb(1, 0.84, 0.30)) {
                        $0.move(to: Self.pt(x, y - 4)); $0.addQuadCurve(to: Self.pt(x, y - 13), control: Self.pt(x - 3.5, y - 8))
                        $0.addQuadCurve(to: Self.pt(x, y - 4), control: Self.pt(x + 3.5, y - 8))
                    }
                }
            case .holiColourDust:
                for (px, py, r, col) in [(0.24, 0.42, 22, Self.rgb(1, 0.48, 0.06)), (0.54, 0.34, 24, Self.rgb(0.91, 0.14, 0.48)),
                                         (0.78, 0.56, 22, Self.rgb(0.04, 0.72, 0.78)), (0.42, 0.70, 20, Self.rgb(1, 0.74, 0.05))] as [(CGFloat, CGFloat, CGFloat, Color)] {
                    let c = Self.pt(s.width * px, s.height * py)
                    ctx.fill(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)),
                             with: .radialGradient(Gradient(colors: [col.opacity(0.48), col.opacity(0)]), center: c, startRadius: 0, endRadius: r))
                }
            case .halloweenCobwebs:
                let f = miniFrame(&ctx, s, .white.opacity(0.32)), c = Self.pt(f.minX, f.minY)
                stroke(&ctx, .white.opacity(0.65), 0.8) { web in
                    for i in 0..<5 { let a = CGFloat(i) * .pi / 8; web.move(to: c); web.addLine(to: Self.pt(c.x + cos(a) * 22, c.y + sin(a) * 22)) }
                    for r in [9.2, 15.8, 21.1] as [CGFloat] {
                        for i in 0..<4 {
                            let a0 = CGFloat(i) * .pi / 8, a1 = CGFloat(i + 1) * .pi / 8, m = (a0 + a1) * 0.5
                            web.move(to: Self.pt(c.x + cos(a0) * r, c.y + sin(a0) * r))
                            web.addQuadCurve(to: Self.pt(c.x + cos(a1) * r, c.y + sin(a1) * r), control: Self.pt(c.x + cos(m) * r * 0.78, c.y + sin(m) * r * 0.78))
                        }
                    }
                }
                let spider = Self.pt(f.maxX - 9, f.minY + 15)
                stroke(&ctx, .white.opacity(0.55), 0.7) { $0.move(to: Self.pt(f.maxX - 9, f.minY)); $0.addLine(to: spider) }
                dot(&ctx, spider, 2.6, color: Color(white: 0.08))
            case .springPetals:
                scatter(&ctx, shape: Path(ellipseIn: CGRect(x: -5.5, y: -3.2, width: 11, height: 6.4)), items: [
                    (s.width * 0.20, s.height * 0.28, -0.4, Self.rgb(0.99, 0.82, 0.88)), (s.width * 0.46, s.height * 0.22, 0.5, Self.rgb(0.96, 0.70, 0.79)),
                    (s.width * 0.76, s.height * 0.30, -0.2, Self.rgb(1, 0.96, 0.95)), (s.width * 0.32, s.height * 0.64, 0.8, Self.rgb(0.97, 0.75, 0.83)),
                    (s.width * 0.64, s.height * 0.68, -0.6, Self.rgb(0.99, 0.85, 0.90)), (s.width * 0.84, s.height * 0.72, 0.3, Self.rgb(0.96, 0.72, 0.80)),
                ])
            case .autumnLeaves:
                let f = miniFrame(&ctx, s, Self.rgb(0.62, 0.34, 0.16, 0.45))
                let leaf = Path { $0.move(to: Self.pt(-5.5, 0)); $0.addQuadCurve(to: Self.pt(5.5, 0), control: Self.pt(0, -5.2)); $0.addQuadCurve(to: Self.pt(-5.5, 0), control: Self.pt(0, 5.2)) }
                scatter(&ctx, shape: leaf, items: [
                    (f.minX + 10, f.minY - 1, -0.3, Self.rgb(0.85, 0.45, 0.10)), (f.midX, f.minY - 2, 0.25, Self.rgb(0.74, 0.24, 0.14)),
                    (f.maxX - 10, f.minY - 1, 0.5, Self.rgb(0.90, 0.66, 0.16)), (s.width * 0.20, s.height * 0.22, -0.5, Self.rgb(0.78, 0.34, 0.15)),
                    (s.width * 0.82, s.height * 0.34, 0.4, Self.rgb(0.88, 0.55, 0.12)),
                ])
            case .monsoonRain:
                let f = miniFrame(&ctx, s, .white.opacity(0.45))
                stroke(&ctx, Self.rgb(0.78, 0.89, 0.99, 0.55), 1.0) { p in
                    for i in 0..<7 {
                        let sx = s.width * (0.08 + CGFloat(i) * 0.14), sy = s.height * (i.isMultiple(of: 2) ? 0.10 : 0.26)
                        p.move(to: Self.pt(sx, sy)); p.addLine(to: Self.pt(sx - 5, sy + 18))
                    }
                }
                for (fx, fy, r) in [(0.26, 0.34, 2.2), (0.58, 0.62, 2.6), (0.76, 0.28, 1.9)] as [(CGFloat, CGFloat, CGFloat)] {
                    let p = Self.pt(f.minX + f.width * fx, f.minY + f.height * fy)
                    dot(&ctx, p, r, ry: r * 1.25, color: .white.opacity(0.58))
                    dot(&ctx, Self.pt(p.x - r * 0.45 + 0.7, p.y - r * 0.7 + 0.7), 0.7, color: .white.opacity(0.95))
                }
            }
        }
    }

    private var backdrop: [Color] {
        switch kind {
        case .none: return [.primary.opacity(0.05), .primary.opacity(0.03)]
        case .snow: return [Self.rgb(0.22, 0.30, 0.44), Self.rgb(0.34, 0.44, 0.58)]
        case .stringLights: return [Self.rgb(0.14, 0.16, 0.24), Self.rgb(0.20, 0.21, 0.30)]
        case .diwaliDiyas: return [Self.rgb(0.16, 0.11, 0.24), Self.rgb(0.28, 0.16, 0.24)]
        case .holiColourDust: return [Self.rgb(0.97, 0.96, 0.94), Self.rgb(0.94, 0.92, 0.96)]
        case .halloweenCobwebs: return [Self.rgb(0.17, 0.18, 0.24), Self.rgb(0.24, 0.23, 0.30)]
        case .springPetals: return [Self.rgb(0.87, 0.92, 0.98), Self.rgb(0.97, 0.92, 0.94)]
        case .autumnLeaves: return [Self.rgb(0.94, 0.89, 0.81), Self.rgb(0.88, 0.78, 0.67)]
        case .monsoonRain: return [Self.rgb(0.20, 0.29, 0.38), Self.rgb(0.28, 0.38, 0.48)]
        }
    }

    @discardableResult
    private func miniFrame(_ ctx: inout GraphicsContext, _ s: CGSize, _ border: Color) -> CGRect {
        let w = min(56, s.width * 0.54), h = min(30, s.height * 0.58)
        let rect = CGRect(x: (s.width - w) * 0.5, y: (s.height - h) * 0.56, width: w, height: h)
        let path = Path(roundedRect: rect, cornerRadius: 3)
        ctx.fill(path, with: .color(.white.opacity(0.14))); ctx.stroke(path, with: .color(border), lineWidth: 1.2)
        return rect
    }
    private func scatter(_ ctx: inout GraphicsContext, shape: Path, items: [(CGFloat, CGFloat, Double, Color)]) {
        for (x, y, rot, col) in items { var copy = ctx; copy.translateBy(x: x, y: y); copy.rotate(by: .radians(rot)); copy.fill(shape, with: .color(col)) }
    }
    private func dot(_ ctx: inout GraphicsContext, _ c: CGPoint, _ rx: CGFloat, ry: CGFloat? = nil, color: Color) {
        let h = ry ?? rx; ctx.fill(Path(ellipseIn: CGRect(x: c.x - rx, y: c.y - h, width: rx * 2, height: h * 2)), with: .color(color))
    }
    private func fill(_ ctx: inout GraphicsContext, _ color: Color, _ build: (inout Path) -> Void) {
        ctx.fill(Path { var p = $0; build(&p); p.closeSubpath(); $0 = p }, with: .color(color))
    }
    private func stroke(_ ctx: inout GraphicsContext, _ color: Color, _ width: CGFloat, _ build: (inout Path) -> Void) {
        ctx.stroke(Path(build), with: .color(color), lineWidth: width)
    }
}
