import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
import AudioToolbox
#endif

/// What the person does on this platform: click on a Mac, tap on iPad.
private enum StudyGesture {
    #if os(macOS)
    static let verb = "Click"
    #else
    static let verb = "Tap"
    #endif
}

// MARK: - Study Color

/// An sRGB colour read from a reference, with the value (CIE L*) painters judge it by.
struct StudyColor: Sendable, Equatable {
    let red: UInt8
    let green: UInt8
    let blue: UInt8

    var hex: String { String(format: "#%02X%02X%02X", red, green, blue) }
    /// Perceived lightness from 0 (black) to 100 (white).
    var lightness: Double { StudyMath.lightness(red: red, green: green, blue: blue) }
    var color: Color { Color(red: Double(red) / 255, green: Double(green) / 255, blue: Double(blue) / 255) }
}

// MARK: - Study Math

/// The arithmetic behind the study tools, free of view state so it can be tested and shared
/// by the Mac and iPad. Image points are unit coordinates with the origin at the top left.
enum StudyMath {
    private static let linearTable: [Double] = (0..<256).map { value in
        let v = Double(value) / 255
        return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
    }

    /// CIE L* (0...100) for relative luminance Y (0...1).
    static func lightness(luminance y: Double) -> Double {
        let f = y > 216.0 / 24389 ? cbrt(y) : (24389.0 / 27 * y + 16) / 116
        return min(100, max(0, 116 * f - 16))
    }

    static func lightness(red: UInt8, green: UInt8, blue: UInt8) -> Double {
        lightness(luminance: 0.2126 * linearTable[Int(red)] + 0.7152 * linearTable[Int(green)] + 0.0722 * linearTable[Int(blue)])
    }

    /// The sRGB grey whose lightness is `lightness`.
    static func grey(lightness: Double) -> UInt8 {
        let l = min(100, max(0, lightness))
        let f = (l + 16) / 116
        let y = l > 8 ? f * f * f : l * 27 / 24389
        let encoded = y <= 0.0031308 ? 12.92 * y : 1.055 * pow(y, 1 / 2.4) - 0.055
        return UInt8((min(1, max(0, encoded)) * 255).rounded())
    }

    // MARK: Values

    /// Lightness boundaries that split 0...100 into `groups` even bands. `balance` (-0.3...0.3)
    /// moves every boundary together, the way a painter decides where shadow ends.
    static func valueThresholds(groups: Int, balance: Double) -> [Double] {
        let count = min(5, max(2, groups))
        let shift = min(0.3, max(-0.3, balance.isFinite ? balance : 0))
        return (1..<count).map { min(98, max(2, (Double($0) / Double(count) + shift) * 100)) }
    }

    static func band(for lightness: Double, thresholds: [Double]) -> Int {
        thresholds.reduce(0) { lightness >= $1 ? $0 + 1 : $0 }
    }

    /// The grey shown for a band: evenly spaced in lightness from black to white.
    static func tone(band: Int, groups: Int) -> UInt8 {
        guard groups > 1 else { return 128 }
        return grey(lightness: 100 * Double(min(groups - 1, max(0, band))) / Double(groups - 1))
    }

    /// Reduces a picture to a few flat values. Transparent areas read as white paper.
    static func valueStudy(_ image: CGImage, groups: Int, balance: Double, maxSide: Int = 1400) -> CGImage? {
        let scale = min(1, Double(maxSide) / Double(max(1, max(image.width, image.height))))
        let width = max(1, Int(Double(image.width) * scale)), height = max(1, Int(Double(image.height) * scale))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let data = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        let rect = CGRect(x: 0, y: 0, width: width, height: height)
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(rect)
        context.interpolationQuality = .high
        context.draw(image, in: rect)

        let thresholds = valueThresholds(groups: groups, balance: balance)
        let count = thresholds.count + 1
        // Luminance is bucketed so the per-pixel work is three table reads and a multiply-add.
        let buckets = 2048
        let tones: [UInt8] = (0...buckets).map { step in
            tone(band: band(for: lightness(luminance: Double(step) / Double(buckets)), thresholds: thresholds), groups: count)
        }
        let r = linearTable.map { 0.2126 * $0 * Double(buckets) }
        let g = linearTable.map { 0.7152 * $0 * Double(buckets) }
        let b = linearTable.map { 0.0722 * $0 * Double(buckets) }
        r.withUnsafeBufferPointer { r in g.withUnsafeBufferPointer { g in b.withUnsafeBufferPointer { b in
            tones.withUnsafeBufferPointer { tones in
                for offset in stride(from: 0, to: width * height * 4, by: 4) {
                    let y = Int(r[Int(data[offset])] + g[Int(data[offset + 1])] + b[Int(data[offset + 2])])
                    let tone = tones[min(buckets, y)]
                    data[offset] = tone; data[offset + 1] = tone; data[offset + 2] = tone; data[offset + 3] = 255
                }
            }
        }}}
        return context.makeImage()
    }

    // MARK: Colour

    /// Draws `image` into a small sRGB bitmap and returns its opaque pixels.
    private static func pixels(of image: CGImage, side: Int) -> [StudyColor] {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                                      bytesPerRow: side * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let data = context.data?.assumingMemoryBound(to: UInt8.self) else { return [] }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        return (0..<(side * side)).compactMap { i in
            data[i * 4 + 3] > 245 ? StudyColor(red: data[i * 4], green: data[i * 4 + 1], blue: data[i * 4 + 2]) : nil
        }
    }

    /// The picture's main colours, dark to light. Clusters start from evenly spaced values so
    /// the result is the same every time and covers shadows as well as lights.
    static func palette(_ image: CGImage, count: Int = 6) -> [StudyColor] {
        let samples = pixels(of: image, side: 40).sorted { $0.lightness < $1.lightness }
        guard !samples.isEmpty, count > 0 else { return [] }
        let points = samples.map { SIMD3<Double>(Double($0.red), Double($0.green), Double($0.blue)) }
        var centers = (0..<count).map { points[($0 * 2 + 1) * points.count / (count * 2)] }
        var members = [Int](repeating: 0, count: count)
        for _ in 0..<10 {
            var sums = [SIMD3<Double>](repeating: .zero, count: count)
            members = [Int](repeating: 0, count: count)
            for point in points {
                var best = 0, bestDistance = Double.infinity
                for (index, center) in centers.enumerated() {
                    let d = point - center
                    let distance = (d * d).sum()
                    if distance < bestDistance { best = index; bestDistance = distance }
                }
                sums[best] += point
                members[best] += 1
            }
            for index in centers.indices where members[index] > 0 { centers[index] = sums[index] / Double(members[index]) }
        }
        var seen = Set<String>()
        return centers.indices.filter { members[$0] > 0 }.map { index in
            let c = centers[index]
            return StudyColor(red: UInt8(c.x.rounded()), green: UInt8(c.y.rounded()), blue: UInt8(c.z.rounded()))
        }
        .filter { seen.insert($0.hex).inserted }
        .sorted { $0.lightness < $1.lightness }
    }

    /// The average colour of the 3 × 3 pixels around a unit point.
    static func color(in image: CGImage, at point: CGPoint) -> StudyColor? {
        guard image.width > 0, image.height > 0, (0...1).contains(point.x), (0...1).contains(point.y) else { return nil }
        let x = min(image.width - 1, Int(point.x * CGFloat(image.width)))
        let y = min(image.height - 1, Int(point.y * CGFloat(image.height)))
        let area = CGRect(x: x - 1, y: y - 1, width: 3, height: 3)
            .intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard let crop = image.cropping(to: area) else { return nil }
        let found = pixels(of: crop, side: 3)
        guard !found.isEmpty else { return nil }
        func mean(_ value: (StudyColor) -> UInt8) -> UInt8 {
            UInt8((Double(found.reduce(0) { $0 + Int(value($1)) }) / Double(found.count)).rounded())
        }
        return StudyColor(red: mean(\.red), green: mean(\.green), blue: mean(\.blue))
    }

    // MARK: Geometry

    /// The unit image point under a canvas point, undoing zoom, pan and mirroring.
    /// Values outside 0...1 mean the point is beside the picture.
    static func imagePoint(_ point: CGPoint, canvas size: CGSize, scale: CGFloat, offset: CGSize, mirrored: Bool) -> CGPoint {
        guard size.width > 0, size.height > 0, scale > 0 else { return .zero }
        var x = (point.x - size.width / 2 - offset.width) / scale + size.width / 2
        let y = (point.y - size.height / 2 - offset.height) / scale + size.height / 2
        if mirrored { x = size.width - x }
        return CGPoint(x: x / size.width, y: y / size.height)
    }

    /// Length in source pixels and the angle from horizontal (-90...90°, counter-clockwise
    /// positive) as the line appears on screen.
    static func measure(from start: CGPoint, to end: CGPoint, pixels: CGSize, mirrored: Bool) -> (length: Double, angle: Double) {
        let dx = Double(end.x - start.x) * Double(pixels.width) * (mirrored ? -1 : 1)
        let dy = Double(end.y - start.y) * Double(pixels.height)
        var angle = atan2(-dy, dx) * 180 / .pi
        if angle > 90 { angle -= 180 } else if angle <= -90 { angle += 180 }
        return (hypot(dx, dy), angle == -0 ? 0 : angle)
    }

    /// Grid line positions in unit coordinates. Square cells take their size from the short
    /// side and start at the top left, the way a drawing grid is ruled onto paper.
    static func gridLines(divisions: Int, square: Bool, aspect: CGFloat) -> (vertical: [CGFloat], horizontal: [CGFloat]) {
        guard divisions > 1, aspect > 0 else { return ([], []) }
        let n = CGFloat(divisions)
        guard square else {
            let lines = (1..<divisions).map { CGFloat($0) / n }
            return (lines, lines)
        }
        // In units of the image's width and height respectively.
        let cellWidth = aspect >= 1 ? 1 / (n * aspect) : 1 / n
        let cellHeight = aspect >= 1 ? 1 / n : aspect / n
        func lines(_ step: CGFloat) -> [CGFloat] {
            stride(from: step, to: 1 - step * 0.02, by: step).map { $0 }
        }
        return (lines(cellWidth), lines(cellHeight))
    }
}

// MARK: - Study Canvas

/// Study controls are view state. They never modify an image in the library.
struct StudyCanvas: View {
    let image: Image
    let aspect: CGFloat
    /// A fixed canvas height, or nil to fill the height the parent offers.
    var height: CGFloat? = nil
    /// Upright pixels for the palette, colour picking, values and measuring.
    var source: CGImage? = nil
    /// Whether the Arras Pro with Reference tools are unlocked.
    var fullTools = true
    /// Offers Reference when a locked tool is chosen. Without it, locked tools stay out of sight.
    var onUpgrade: (() -> Void)? = nil

    @State private var palette: [StudyColor] = []
    @State private var copied: String?
    @State private var view = StudyView.original
    @State private var groups = 2
    @State private var balance = 0.0
    @State private var valueImage: CGImage?
    @State private var divisions = 0
    @State private var squareCells = false
    @State private var diagonals = false
    @State private var mirrored = false
    @State private var zoom: CGFloat = 1
    @State private var pan = CGSize.zero
    @GestureState private var translation = CGSize.zero
    @GestureState private var magnification: CGFloat = 1
    @State private var tool = StudyTool.move
    /// Measured line in unit image coordinates, so it stays on the feature while zooming.
    @State private var line: (CGPoint, CGPoint)?
    /// A measured length, as a fraction of the image width, that later lines are compared with.
    @State private var unit: Double?
    @State private var picked: (color: StudyColor, point: CGPoint)?

    private enum StudyView: String, CaseIterable {
        case original = "Original", gray = "Grayscale", values = "Values", squint = "Squint"
    }

    private enum StudyTool { case move, measure, pick }

    private var showsLockedTools: Bool { fullTools || onUpgrade != nil }
    private var pixelSize: CGSize {
        source.map { CGSize(width: $0.width, height: $0.height) } ?? CGSize(width: 1000 * aspect, height: 1000)
    }

    var body: some View {
        VStack(spacing: 10) {
            canvas
            if !palette.isEmpty { paletteRow }
            Picker("Study", selection: $view) {
                ForEach(StudyView.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented).labelsHidden()
            if view == .values { valueControls }
            toolRow
            statusRow
        }
        .background { shortcuts }
        .task(id: source.map(ObjectIdentifier.init)) {
            copied = nil
            line = nil
            picked = nil
            pan = .zero
            zoom = 1
            guard let source else { palette = []; return }
            let sampled = await Task.detached(priority: .utility) { StudyMath.palette(source) }.value
            if !Task.isCancelled { palette = sampled }
        }
        .task(id: valueKey) {
            guard view == .values, let source else { valueImage = nil; return }
            // Let a dragged slider settle before redrawing a large picture.
            try? await Task.sleep(for: .milliseconds(valueImage == nil ? 0 : 60))
            guard !Task.isCancelled else { return }
            let (groups, balance) = (groups, balance)
            let study = await Task.detached(priority: .userInitiated) {
                StudyMath.valueStudy(source, groups: groups, balance: balance)
            }.value
            if !Task.isCancelled { valueImage = study }
        }
        .onChange(of: fullTools) { _, unlocked in
            guard !unlocked else { return }
            // A refunded purchase leaves only the free tools active.
            if groups > 2 { groups = 2 }
            if tool == .pick { tool = .move }
            squareCells = false
            diagonals = false
            unit = nil
        }
    }

    private var valueKey: String {
        "\(view == .values)-\(groups)-\(balance)-\(source.map { "\(ObjectIdentifier($0))" } ?? "")"
    }

    // MARK: Canvas

    private var canvas: some View {
        GeometryReader { geo in
            let width = min(geo.size.width, geo.size.height * max(0.01, aspect))
            let size = CGSize(width: width, height: width / max(0.01, aspect))
            ZStack {
                // Neutral grey, not black: a dark surround makes values read lighter than they are.
                Color(white: 0.2)
                framedImage(size)
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .clipShape(.rect(cornerRadius: 11))
        }
        .frame(minHeight: height ?? 160, maxHeight: height ?? .infinity)
        .frame(height: height)
    }

    @ViewBuilder private var studyImage: some View {
        if view == .values, let valueImage {
            Image(decorative: valueImage, scale: 1).resizable().scaledToFit()
        } else {
            image.resizable().scaledToFit()
                .saturation(view == .original || view == .squint ? 1 : 0)
                // Without pixels to analyse, two values fall back to a hard contrast curve.
                .brightness(view == .values ? -balance : 0)
                .contrast(view == .values ? 100 : 1)
        }
    }

    private func framedImage(_ size: CGSize) -> some View {
        let scale = min(8, max(1, zoom * magnification))
        let offset = clamped(size, scale: scale, delta: translation)
        return ZStack {
            studyImage
                .blur(radius: view == .squint ? min(14, max(3, size.width / 90)) : 0)
            guides(size, scale: scale)
        }
        .frame(width: size.width, height: size.height)
        .scaleEffect(x: mirrored ? -scale : scale, y: scale)
        .offset(offset)
        .frame(width: size.width, height: size.height)
        .clipped()
        .overlay(alignment: .top) { readout(scale: scale).padding(8) }
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: tool == .pick ? 0 : 2)
            .updating($translation) { value, state, _ in if tool == .move { state = value.translation } }
            .onChanged { value in
                let point = { StudyMath.imagePoint($0, canvas: size, scale: scale, offset: offset, mirrored: mirrored) }
                switch tool {
                case .move: break
                case .measure: line = (clampUnit(point(value.startLocation)), clampUnit(point(value.location)))
                case .pick: pick(at: point(value.location))
                }
            }
            .onEnded { value in
                if tool == .move { pan = clamped(size, scale: zoom, delta: value.translation) }
            }, including: tool != .move || zoom > 1 ? .all : .subviews)
        .simultaneousGesture(MagnifyGesture()
            .updating($magnification) { value, state, _ in state = value.magnification }
            .onEnded { adjust(by: zoom * ($0.magnification - 1)) })
    }

    private func clampUnit(_ point: CGPoint) -> CGPoint {
        CGPoint(x: min(1, max(0, point.x)), y: min(1, max(0, point.y)))
    }

    private func pick(at point: CGPoint) {
        guard let source, (0...1).contains(point.x), (0...1).contains(point.y),
              let color = StudyMath.color(in: source, at: point) else { return }
        picked = (color, point)
    }

    private func adjust(by amount: CGFloat) {
        zoom = min(8, max(1, zoom + amount))
        pan = .zero
    }

    private func clamped(_ size: CGSize, scale: CGFloat, delta: CGSize) -> CGSize {
        let x = size.width * (scale - 1) / 2
        let y = size.height * (scale - 1) / 2
        return CGSize(width: min(x, max(-x, pan.width + delta.width)),
                      height: min(y, max(-y, pan.height + delta.height)))
    }

    /// Grid, measuring line and picked point, drawn in image space so they follow zoom and
    /// mirroring. Strokes are divided by the zoom so they stay hairline.
    @ViewBuilder private func guides(_ size: CGSize, scale: CGFloat) -> some View {
        let hairline = 0.8 / scale
        if divisions > 1 {
            let lines = StudyMath.gridLines(divisions: divisions, square: squareCells, aspect: aspect)
            Path { path in
                for x in lines.vertical {
                    path.move(to: CGPoint(x: x * size.width, y: 0))
                    path.addLine(to: CGPoint(x: x * size.width, y: size.height))
                }
                for y in lines.horizontal {
                    path.move(to: CGPoint(x: 0, y: y * size.height))
                    path.addLine(to: CGPoint(x: size.width, y: y * size.height))
                }
                if diagonals {
                    path.move(to: .zero); path.addLine(to: CGPoint(x: size.width, y: size.height))
                    path.move(to: CGPoint(x: size.width, y: 0)); path.addLine(to: CGPoint(x: 0, y: size.height))
                }
            }
            .stroke(.white.opacity(0.85), lineWidth: hairline)
            .shadow(color: .black.opacity(0.6), radius: 0.6 / scale)
            .allowsHitTesting(false)
        } else if diagonals {
            Path { path in
                path.move(to: .zero); path.addLine(to: CGPoint(x: size.width, y: size.height))
                path.move(to: CGPoint(x: size.width, y: 0)); path.addLine(to: CGPoint(x: 0, y: size.height))
            }
            .stroke(.white.opacity(0.85), lineWidth: hairline)
            .shadow(color: .black.opacity(0.6), radius: 0.6 / scale)
            .allowsHitTesting(false)
        }
        if let (start, end) = line {
            let a = CGPoint(x: start.x * size.width, y: start.y * size.height)
            let b = CGPoint(x: end.x * size.width, y: end.y * size.height)
            Path { path in path.move(to: a); path.addLine(to: b) }
                .stroke(.yellow, style: StrokeStyle(lineWidth: 2 / scale, lineCap: .round))
                .shadow(color: .black.opacity(0.5), radius: 1 / scale)
                .allowsHitTesting(false)
        }
        if let picked {
            Circle()
                .stroke(.white, lineWidth: 2 / scale)
                .background(Circle().stroke(.black.opacity(0.5), lineWidth: 4 / scale))
                .frame(width: 14 / scale, height: 14 / scale)
                .position(x: picked.point.x * size.width, y: picked.point.y * size.height)
                .allowsHitTesting(false)
        }
    }

    @ViewBuilder private func readout(scale: CGFloat) -> some View {
        if tool == .measure, let (start, end) = line {
            let m = StudyMath.measure(from: start, to: end, pixels: pixelSize, mirrored: mirrored)
            let fraction = m.length / Double(max(1, pixelSize.width))
            HStack(spacing: 6) {
                if let unit, unit > 0 {
                    Text(String(format: "%.2f × unit", fraction / unit))
                    Text("·").foregroundStyle(.secondary)
                }
                Text("\(Int(m.length.rounded())) px · \(Int(m.angle.rounded()))°")
            }
            .font(.caption.monospacedDigit())
            .padding(.horizontal, 8).padding(.vertical, 5)
            .background(.regularMaterial, in: Capsule())
            .accessibilityElement(children: .combine)
        } else if tool == .pick, let picked {
            Button { copy(picked.color.hex) } label: {
                HStack(spacing: 7) {
                    picked.color.color.frame(width: 18, height: 18)
                        .clipShape(.rect(cornerRadius: 4))
                        .overlay(RoundedRectangle(cornerRadius: 4).stroke(.primary.opacity(0.25)))
                    Text(picked.color.hex).fontWeight(.semibold)
                    Text("Value \(Int(picked.color.lightness.rounded()))").foregroundStyle(.secondary)
                    Image(systemName: copied == picked.color.hex ? "checkmark" : "doc.on.doc").foregroundStyle(.secondary)
                }
                .font(.caption.monospacedDigit())
                .padding(.horizontal, 8).padding(.vertical, 5)
                .background(.regularMaterial, in: Capsule())
            }
            .buttonStyle(.plain)
            .help("Copy \(picked.color.hex)")
            .accessibilityLabel("Picked color \(picked.color.hex), value \(Int(picked.color.lightness.rounded())) of 100. Copy")
        }
    }

    // MARK: Controls

    private var paletteRow: some View {
        VStack(spacing: 6) {
            HStack {
                Text("Palette").font(.caption.weight(.semibold))
                Spacer()
                Text(copied.map { "Copied \($0)" } ?? "\(StudyGesture.verb) a color to copy its hex")
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            HStack(spacing: 2) {
                ForEach(palette.indices, id: \.self) { index in
                    let swatch = palette[index]
                    Button { copy(swatch.hex) } label: {
                        swatch.color.frame(height: 22)
                            .overlay {
                                if copied == swatch.hex { Image(systemName: "checkmark").foregroundStyle(.white).shadow(radius: 2) }
                            }
                    }
                    .buttonStyle(.plain)
                    .help("Copy \(swatch.hex) · value \(Int(swatch.lightness.rounded()))")
                    .accessibilityLabel("Copy \(swatch.hex), value \(Int(swatch.lightness.rounded()))")
                    .draggable(swatch.hex)
                }
            }
            .clipShape(.rect(cornerRadius: 6))
        }
    }

    private var valueControls: some View {
        HStack(spacing: 10) {
            Picker("Values", selection: Binding(get: { groups }, set: { value in
                if value > 2 && !fullTools { onUpgrade?() } else { groups = value }
            })) {
                ForEach(showsLockedTools ? Array(2...5) : [2], id: \.self) { Text("\($0)").tag($0) }
            }
            .pickerStyle(.segmented).fixedSize().labelsHidden()
            .accessibilityLabel("Value groups")
            .help(fullTools ? "Number of value groups" : "Three to five values are included in Arras Pro with Reference")
            if !fullTools && showsLockedTools {
                Image(systemName: "lock.fill").font(.caption2).foregroundStyle(.secondary).accessibilityHidden(true)
            }
            Text(groups == 2 ? "Threshold" : "Balance").font(.caption).foregroundStyle(.secondary)
            Slider(value: $balance, in: -0.3...0.3).accessibilityLabel(groups == 2 ? "Notan threshold" : "Value balance")
        }
    }

    private var toolRow: some View {
        HStack(spacing: 14) {
            gridMenu
            Button { mirrored.toggle() } label: { Image(systemName: "arrow.left.and.right.righttriangle.left.righttriangle.right") }
                .tint(mirrored ? Color.accentColor : Color.primary).accessibilityLabel("Mirror")
                .help(mirrored ? "Show unmirrored (M)" : "Mirror to check proportions (M)")
            Button { toggle(.measure) } label: { Image(systemName: "ruler") }
                .tint(tool == .measure ? Color.accentColor : Color.primary).accessibilityLabel("Measure")
                .help(tool == .measure ? "Stop measuring (R)" : "Measure a distance and angle (R)")
            if showsLockedTools {
                Button { toggle(.pick) } label: { lockable("eyedropper", locked: !fullTools) }
                    .tint(tool == .pick ? Color.accentColor : Color.primary).accessibilityLabel("Pick a color")
                    .help(fullTools ? "Pick a color and read its value (I)" : "Color picking is included in Arras Pro with Reference")
            }
            Spacer()
            Button { adjust(by: -0.5) } label: { Image(systemName: "minus.magnifyingglass") }
                .disabled(zoom <= 1).accessibilityLabel("Zoom out")
            Button("\(Int(zoom * 100))%") { zoom = 1; pan = .zero }
                .monospacedDigit().accessibilityLabel("Reset zoom")
            Button { adjust(by: 0.5) } label: { Image(systemName: "plus.magnifyingglass") }
                .disabled(zoom >= 8).accessibilityLabel("Zoom in")
        }.buttonStyle(.borderless)
    }

    private var gridMenu: some View {
        Menu {
            ForEach([0, 2, 3, 4, 6, 8], id: \.self) { count in
                Button { divisions = count } label: {
                    if divisions == count { Label(gridName(count), systemImage: "checkmark") } else { Text(gridName(count)) }
                }
            }
            if showsLockedTools {
                Divider()
                Toggle(fullTools ? "Square Cells" : "Square Cells (Pro with Reference)", isOn: squareCellsBinding)
                Toggle(fullTools ? "Diagonals" : "Diagonals (Pro with Reference)", isOn: lockedBinding($diagonals))
            }
        } label: {
            Label(divisions == 0 ? "Grid" : squareCells ? "Square · \(divisions)" : gridName(divisions), systemImage: "grid")
        }
        .fixedSize().accessibilityLabel("Grid")
        .help(squareCells && divisions > 1 ? "Square cells, \(divisions) along the short side (G)" : "Overlay a drawing grid (G)")
    }

    private func gridName(_ count: Int) -> String {
        switch count {
        case 0: return "No Grid"
        case 3: return "3 × 3 (Thirds)"
        default: return "\(count) × \(count)"
        }
    }

    /// Square cells need a grid to draw, so turning them on starts one.
    private var squareCellsBinding: Binding<Bool> {
        let saved = lockedBinding($squareCells)
        return Binding(get: { saved.wrappedValue }, set: { on in
            saved.wrappedValue = on
            if on, fullTools, divisions == 0 { divisions = 4 }
        })
    }

    private func lockedBinding(_ value: Binding<Bool>) -> Binding<Bool> {
        Binding(get: { value.wrappedValue }, set: { newValue in
            if fullTools { value.wrappedValue = newValue } else { onUpgrade?() }
        })
    }

    private func lockable(_ symbol: String, locked: Bool) -> some View {
        Image(systemName: symbol)
            .overlay(alignment: .bottomTrailing) {
                if locked {
                    Image(systemName: "lock.fill").font(.system(size: 7, weight: .bold))
                        .offset(x: 4, y: 3).foregroundStyle(.secondary)
                }
            }
    }

    private func toggle(_ next: StudyTool) {
        if next == .pick && !fullTools { onUpgrade?(); return }
        tool = tool == next ? .move : next
        if tool != .measure { line = nil }
        if tool != .pick { picked = nil }
    }

    private var hint: String? {
        switch tool {
        case .move: return nil
        case .measure:
            if line == nil { return unit == nil ? "Drag to measure distance and angle." : "Drag to compare a length with your unit." }
            return nil
        case .pick: return picked == nil ? "\(StudyGesture.verb) or drag across the picture to read a color." : nil
        }
    }

    // MARK: Measuring units

    /// While measuring, a finished line can become the unit (a head, say) that every later
    /// line is compared with. Otherwise the row explains the active tool.
    @ViewBuilder private var statusRow: some View {
        if tool == .measure, let (start, end) = line, showsLockedTools {
            HStack(spacing: 8) {
                Text(unit == nil ? "Make this length a unit, such as a head, and compare others with it."
                                 : "Lengths are shown as multiples of your unit.")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                Spacer(minLength: 4)
                if unit != nil { Button("Clear Unit") { unit = nil } }
                Button {
                    guard fullTools else { onUpgrade?(); return }
                    let length = StudyMath.measure(from: start, to: end, pixels: pixelSize, mirrored: mirrored).length
                    if length > 0 { unit = length / Double(max(1, pixelSize.width)) }
                } label: {
                    HStack(spacing: 3) {
                        Text(unit == nil ? "Set as Unit" : "Use as Unit")
                        if !fullTools { Image(systemName: "lock.fill").font(.caption2) }
                    }
                }
            }
            .controlSize(.small)
        } else if let hint {
            HStack {
                Text(hint).font(.caption).foregroundStyle(.secondary)
                Spacer()
            }
        }
    }

    // MARK: Keyboard

    /// Single-key shortcuts while the canvas window is key. Buttons stay invisible to
    /// VoiceOver, which reaches the same actions through the visible controls.
    private var shortcuts: some View {
        Group {
            Button("") { mirrored.toggle() }.keyboardShortcut("m", modifiers: [])
            Button("") { toggle(.measure) }.keyboardShortcut("r", modifiers: [])
            Button("") { toggle(.pick) }.keyboardShortcut("i", modifiers: [])
            Button("") {
                let steps = [0, 3, 4, 6, 8]
                divisions = steps[((steps.firstIndex(of: divisions) ?? 0) + 1) % steps.count]
            }.keyboardShortcut("g", modifiers: [])
            Button("") {
                let all = StudyView.allCases
                view = all[((all.firstIndex(of: view) ?? 0) + 1) % all.count]
            }.keyboardShortcut("v", modifiers: [])
            Button("") { adjust(by: 0.5) }.keyboardShortcut("=", modifiers: [])
            Button("") { adjust(by: -0.5) }.keyboardShortcut("-", modifiers: [])
            Button("") { zoom = 1; pan = .zero }.keyboardShortcut("0", modifiers: [])
        }
        .opacity(0).frame(width: 0, height: 0).accessibilityHidden(true)
    }

    private func copy(_ hex: String) {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(hex, forType: .string)
        #else
        UIPasteboard.general.string = hex
        #endif
        copied = hex
    }
}

// MARK: - Timed Drawing

/// A drawing class: short gesture poses first, then longer studies, as in a life-drawing room.
enum DrawingClass: String, CaseIterable, Identifiable, Sendable {
    case warmUp, classic, longStudy

    var id: String { rawValue }

    var title: String {
        switch self {
        case .warmUp: return "Warm-up"
        case .classic: return "Class"
        case .longStudy: return "Long study"
        }
    }

    var steps: [(count: Int, seconds: Int)] {
        switch self {
        case .warmUp: return [(10, 30), (5, 60)]
        case .classic: return [(8, 30), (4, 60), (2, 300), (1, 600)]
        case .longStudy: return [(4, 60), (2, 300), (1, 900), (1, 1800)]
        }
    }

    var durations: [Int] { steps.flatMap { Array(repeating: $0.seconds, count: $0.count) } }
    var summary: String { steps.map { "\($0.count) × \(DrawingPlanner.format($0.seconds))" }.joined(separator: ", then ") }
}

struct DrawingSlot: Equatable, Sendable {
    let photo: Int
    let seconds: Int
}

enum DrawingPlanner {
    /// Pairs each duration with a photo in shuffled order. With fewer photos than poses, the
    /// order is reshuffled for each pass and never shows the same photo twice in a row.
    static func slots<G: RandomNumberGenerator>(photoCount: Int, durations: [Int], using generator: inout G) -> [DrawingSlot] {
        guard photoCount > 0 else { return [] }
        var order: [Int] = []
        while order.count < durations.count {
            var pass = Array(0..<photoCount).shuffled(using: &generator)
            if photoCount > 1, let last = order.last, pass.first == last { pass.swapAt(0, pass.count - 1) }
            order.append(contentsOf: pass)
        }
        return zip(order, durations).map { DrawingSlot(photo: $0, seconds: $1) }
    }

    static func slots(photoCount: Int, durations: [Int]) -> [DrawingSlot] {
        var generator = SystemRandomNumberGenerator()
        return slots(photoCount: photoCount, durations: durations, using: &generator)
    }

    /// Fixed timing: one pose per photo, optionally limited to `limit` photos (0 means all).
    static func fixed(photoCount: Int, seconds: Int, limit: Int) -> [Int] {
        Array(repeating: max(1, seconds), count: limit > 0 ? min(limit, photoCount) : photoCount)
    }

    static func format(_ seconds: Int) -> String {
        if seconds < 60 { return "\(seconds) s" }
        if seconds % 60 == 0 { return "\(seconds / 60) min" }
        return "\(seconds / 60) min \(seconds % 60) s"
    }

    static func clock(_ seconds: Int) -> String {
        String(format: "%d:%02d", max(0, seconds) / 60, max(0, seconds) % 60)
    }
}

// MARK: - Keeping the screen awake

/// Holds off auto-lock (iPhone, iPad) or display sleep (Mac) while someone is watching the
/// screen without touching it, as when drawing a ten-minute pose. Released when `active`
/// turns false or the view goes away.
private struct ScreenAwake: ViewModifier {
    let active: Bool
    #if os(macOS)
    @State private var activity: NSObjectProtocol?
    #endif

    func body(content: Content) -> some View {
        content
            .onAppear { set(active) }
            .onChange(of: active) { _, active in set(active) }
            .onDisappear { set(false) }
    }

    private func set(_ awake: Bool) {
        #if os(macOS)
        if awake, activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(
                options: [.userInitiated, .idleDisplaySleepDisabled], reason: "Timed drawing")
        } else if !awake, let current = activity {
            ProcessInfo.processInfo.endActivity(current)
            activity = nil
        }
        #else
        UIApplication.shared.isIdleTimerDisabled = awake
        #endif
    }
}

extension View {
    func keepsScreenAwake(_ active: Bool) -> some View { modifier(ScreenAwake(active: active)) }
}

struct DrawingSession<Photo: View>: View {
    let count: Int
    /// Whether drawing classes (Arras Pro with Reference) are unlocked.
    var fullTools = true
    /// Offers Reference when a locked class is chosen. Without it, classes stay out of sight.
    var onUpgrade: (() -> Void)? = nil
    @ViewBuilder let photo: (Int) -> Photo
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("arras.drawing.seconds") private var seconds = 60
    @AppStorage("arras.drawing.limit") private var limit = 0
    @AppStorage("arras.drawing.class") private var classChoice = ""
    @AppStorage("arras.drawing.greyscale") private var greyscale = false
    @AppStorage("arras.drawing.mirror") private var mirrored = false
    @AppStorage("arras.drawing.chime") private var chime = false
    @State private var slots: [DrawingSlot] = []
    @State private var index = 0
    @State private var remaining = 0
    @State private var paused = false
    @State private var elapsed = 0
    /// The furthest pose shown, so ending early counts only the poses actually drawn.
    @State private var reached = 0

    private var drawingClass: DrawingClass? {
        guard fullTools else { return nil }
        return DrawingClass(rawValue: classChoice)
    }
    private var plannedDurations: [Int] {
        drawingClass?.durations ?? DrawingPlanner.fixed(photoCount: count, seconds: seconds, limit: limit)
    }
    private var finished: Bool { !slots.isEmpty && index >= slots.count }

    var body: some View {
        VStack(spacing: 14) {
            HStack {
                Text(finished ? "Session complete" : "Timed drawing").font(.headline)
                Spacer()
                if !slots.isEmpty && !finished {
                    Button("End Session") { index = slots.count }
                }
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            if slots.isEmpty {
                setup
            } else if !finished {
                session
            } else {
                summary
            }
        }
        .padding(18)
        .task(id: "\(paused)-\(index)-\(phase)-\(slots.count)") {
            guard !paused, phase == .active, index < slots.count else { return }
            do {
                while remaining > 0 {
                    try await Task.sleep(for: .seconds(1))
                    remaining -= 1
                    elapsed += 1
                }
                advance()
            } catch { /* Session paused or closed. */ }
        }
        .keepsScreenAwake(!slots.isEmpty && !finished && !paused)
    }

    // MARK: Setup

    private var setup: some View {
        VStack(spacing: 12) {
            if count > 0 {
                styled(photo(0)).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            settingsForm {
                if fullTools || onUpgrade != nil {
                    LabeledContent("Session") {
                        Picker("Session", selection: Binding(get: { drawingClass?.rawValue ?? "" }, set: { value in
                            if !value.isEmpty && !fullTools { onUpgrade?() } else { classChoice = value }
                        })) {
                            Text("Fixed time").tag("")
                            Divider()
                            ForEach(DrawingClass.allCases) { option in
                                Text(fullTools ? option.title : "\(option.title) (Pro with Reference)").tag(option.rawValue)
                            }
                        }.labelsHidden().fixedSize()
                    }
                }
                if let drawingClass {
                    LabeledContent("Poses", value: drawingClass.summary)
                } else {
                    LabeledContent("Time per photo") {
                        Picker("Time per photo", selection: $seconds) {
                            ForEach([30, 60, 120, 300, 600], id: \.self) { Text(DrawingPlanner.format($0)).tag($0) }
                        }.labelsHidden().fixedSize()
                    }
                    LabeledContent("Photos") {
                        Picker("Photos", selection: $limit) {
                            ForEach([5, 10, 20], id: \.self) { value in
                                if value < count { Text("\(value)").tag(value) }
                            }
                            Text("All \(count)").tag(0)
                        }.labelsHidden().fixedSize()
                    }
                }
                Toggle("Grayscale", isOn: $greyscale)
                Toggle("Mirror", isOn: $mirrored)
                Toggle("Chime between photos", isOn: $chime)
            }
            Button {
                start()
            } label: {
                Text("Start · \(plannedDurations.count) poses · \(DrawingPlanner.format(plannedDurations.reduce(0, +)))")
            }
            .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            .disabled(count == 0)
        }
        .onAppear { if limit >= count { limit = 0 } }
    }

    /// Mac: a compact two-column form. iPad: plain rows, since a Form would scroll inside the sheet.
    @ViewBuilder private func settingsForm(@ViewBuilder _ rows: () -> some View) -> some View {
        #if os(macOS)
        Form { rows() }.formStyle(.columns).fixedSize(horizontal: false, vertical: true)
        #else
        VStack(alignment: .leading, spacing: 8) { rows() }
            .pickerStyle(.menu)
            .frame(maxWidth: 420)
        #endif
    }

    private func start() {
        slots = DrawingPlanner.slots(photoCount: count, durations: plannedDurations)
        index = 0
        reached = 0
        elapsed = 0
        remaining = slots.first?.seconds ?? 0
        paused = false
    }

    // MARK: Session

    private var session: some View {
        let slot = slots[index]
        let warning = remaining <= 5 && slot.seconds >= 30
        return VStack(spacing: 12) {
            styled(photo(slot.photo))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .id(index)
                .transition(.opacity)
            HStack(spacing: 14) {
                Button { previous() } label: { Image(systemName: "backward.fill") }
                    .keyboardShortcut(.leftArrow, modifiers: [])
                    .disabled(index == 0).accessibilityLabel("Previous photo")
                Button { paused.toggle() } label: { Image(systemName: paused ? "play.fill" : "pause.fill") }
                    .keyboardShortcut(.space, modifiers: [])
                    .accessibilityLabel(paused ? "Resume" : "Pause")
                Text(DrawingPlanner.clock(remaining))
                    .font(.headline.monospacedDigit())
                    .foregroundStyle(warning ? Color.orange : Color.primary)
                    .accessibilityLabel("\(remaining) seconds left")
                ProgressView(value: Double(remaining), total: Double(max(1, slot.seconds)))
                    .tint(warning ? .orange : nil)
                Text("\(index + 1) / \(slots.count)").monospacedDigit()
                Button { advance() } label: { Image(systemName: "forward.fill") }
                    .keyboardShortcut(.rightArrow, modifiers: [])
                    .accessibilityLabel("Next photo")
            }
            .buttonStyle(.borderless)
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: index)
    }

    private var summary: some View {
        let drawn = slots.prefix(min(slots.count, reached + 1))
        return VStack(spacing: 12) {
            Text("\(drawn.count) \(drawn.count == 1 ? "pose" : "poses") in \(DrawingPlanner.format(elapsed < 60 ? elapsed : elapsed / 60 * 60))")
                .foregroundStyle(.secondary)
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 114))]) {
                    ForEach(Array(drawn.enumerated()), id: \.offset) { _, slot in
                        VStack(spacing: 3) {
                            photo(slot.photo).frame(height: 96)
                            Text(DrawingPlanner.format(slot.seconds)).font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            Button("New Session") { slots = []; index = 0 }
        }
    }

    private func styled(_ content: Photo) -> some View {
        content
            .saturation(greyscale ? 0 : 1)
            .scaleEffect(x: mirrored ? -1 : 1, y: 1)
    }

    private func previous() {
        guard index > 0 else { return }
        index -= 1
        remaining = slots[index].seconds
    }

    private func advance() {
        index += 1
        if index < slots.count {
            reached = max(reached, index)
            remaining = slots[index].seconds
            if chime { playChime() }
        } else if chime {
            playChime()
        }
    }

    private func playChime() {
        #if os(macOS)
        NSSound(named: "Tink")?.play()
        #else
        AudioServicesPlaySystemSound(1057)
        #endif
    }
}
