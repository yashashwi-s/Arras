import Foundation

// MARK: - Private Clamping & Decoding Helpers

private func clamp<T: Comparable>(_ value: T, _ range: ClosedRange<T>) -> T {
    min(range.upperBound, max(range.lowerBound, value))
}

private func clampFinite<T: BinaryFloatingPoint>(_ value: T, _ range: ClosedRange<T>, fallback: T) -> T {
    clamp(value.isFinite ? value : fallback, range)
}

private extension KeyedDecodingContainer {
    func decode<T: Decodable>(_ key: Key, default fallback: T) throws -> T {
        try decodeIfPresent(T.self, forKey: key) ?? fallback
    }

    func decodeEnum<T: RawRepresentable>(_ key: Key, default fallback: T) throws -> T where T.RawValue == String {
        try decodeIfPresent(String.self, forKey: key).flatMap(T.init(rawValue:)) ?? fallback
    }
}

// MARK: - Googly Eyes (Free Classic + Pro Styles, App Store edition)

enum GooglyEyeStyle: String, Codable, CaseIterable, Identifiable {
    case classic, sleepyBlink, crossEyed, watchEachOther
    var id: String { rawValue }
    var requiresPro: Bool { self != .classic }
    var displayName: String {
        switch self {
        case .classic: "Classic"
        case .sleepyBlink: "Sleepy blink"
        case .crossEyed: "Cross-eyed"
        case .watchEachOther: "Watch each other"
        }
    }
}

struct GooglyEyesSettings: Codable, Equatable {
    var isEnabled: Bool
    var style: GooglyEyeStyle
    var scale: CGFloat
    var irisColorHex: String

    static let defaultIrisColorHex = "#141414"
    enum CodingKeys: String, CodingKey { case isEnabled, style, scale, irisColorHex }

    init(isEnabled: Bool = false, style: GooglyEyeStyle = .classic, scale: CGFloat = 1.0, irisColorHex: String = GooglyEyesSettings.defaultIrisColorHex) {
        self.isEnabled = isEnabled
        self.style = style
        self.scale = clampFinite(scale, 0.6...1.8, fallback: 1.0)
        self.irisColorHex = irisColorHex
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            isEnabled: try c.decode(.isEnabled, default: false),
            style: try c.decodeEnum(.style, default: .classic),
            scale: try c.decode(.scale, default: 1.0),
            irisColorHex: try c.decode(.irisColorHex, default: Self.defaultIrisColorHex)
        )
    }

    var usesProFeatures: Bool {
        style.requiresPro || abs(scale - 1.0) > 0.01 || irisColorHex.uppercased() != Self.defaultIrisColorHex
    }
}

// MARK: - Frame Materials (Pro, App Store edition)

enum FrameMaterialStyle: String, Codable, CaseIterable, Identifiable {
    case none, walnut, brass, galleryWhite, filmNegativeStrip, postageStamp, tornPaper
    var id: String { rawValue }
    var requiresPro: Bool { self != .none }
    var displayName: String { metadata.name }
    var detail: String { metadata.detail }

    private var metadata: (name: String, detail: String) {
        switch self {
        case .none: ("None", "Use your standard border and mat.")
        case .walnut: ("Walnut", "Rounded walnut moulding around a linen mat.")
        case .brass: ("Brass", "Polished brass moulding with a dark inner liner.")
        case .galleryWhite: ("Gallery white", "Slim white frame around a wide museum mat.")
        case .filmNegativeStrip: ("Film-negative strip", "35mm celluloid border with sprocket holes.")
        case .postageStamp: ("Postage stamp", "Perforated stamp margin around the photo.")
        case .tornPaper: ("Torn paper", "Hand-torn deckled paper border.")
        }
    }
}

// MARK: - Hanging Frames (Pro, App Store edition)

enum HangingHardwareKind: String, Codable, CaseIterable, Identifiable {
    case none, nailAndString, washiTape, pushpin, fridgeMagnet, bulldogClip
    var id: String { rawValue }
    var requiresPro: Bool { self != .none }
    var displayName: String { metadata.name }
    /// Extra top padding needed above the photo rect so hardware never clips.
    var topClearance: CGFloat { metadata.topClearance }

    private var metadata: (name: String, topClearance: CGFloat) {
        switch self {
        case .none: ("None", 0)
        case .nailAndString: ("Nail and string", 34)
        case .washiTape: ("Washi tape", 14)
        case .pushpin: ("Pushpin", 18)
        case .fridgeMagnet: ("Fridge magnet", 14)
        case .bulldogClip: ("Bulldog clip", 26)
        }
    }
}

struct HangingFrameSettings: Codable, Equatable {
    var hardware: HangingHardwareKind
    var slightlyCrooked: Bool

    enum CodingKeys: String, CodingKey { case hardware, slightlyCrooked }

    init(hardware: HangingHardwareKind = .none, slightlyCrooked: Bool = false) {
        self.hardware = hardware
        self.slightlyCrooked = slightlyCrooked
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            hardware: try c.decodeEnum(.hardware, default: .none),
            slightlyCrooked: try c.decode(.slightlyCrooked, default: false)
        )
    }

    var isActive: Bool { hardware != .none }

    /// Deterministic gentle crooked angle in degrees (1.6...3.0) derived from the widget's UUID.
    static func crookedAngleDegrees(for id: UUID) -> Double {
        withUnsafeBytes(of: id.uuid) { bytes in
            let sign: Double = (bytes[0] & 1) == 0 ? 1.0 : -1.0
            return sign * (1.6 + (Double(bytes[1]) / 255.0) * 1.4)
        }
    }
}

// MARK: - Film Lab (Pro, App Store edition)

enum FilmStockKind: String, Codable, CaseIterable, Identifiable {
    case classicInstant, squareInstant, wideInstant, halfFramePair, photoBoothStrip, expiredFilm
    var id: String { rawValue }
    var displayName: String { metadata.name }
    var detail: String { metadata.detail }

    private var metadata: (name: String, detail: String) {
        switch self {
        case .classicInstant: ("Classic Instant", "White instant print border with warm analog tone.")
        case .squareInstant: ("Square Instant", "Square instant frame with deep lower margin.")
        case .wideInstant: ("Wide Instant", "Wide landscape instant stock with matte cream border.")
        case .halfFramePair: ("Half-frame pair", "Two side-by-side 35mm half frames on one strip.")
        case .photoBoothStrip: ("Photo-booth strip", "Four-photo vertical strip with classic booth framing.")
        case .expiredFilm: ("Expired film", "Faded color cast with warm edge light leaks.")
        }
    }
}

enum FilmDevelopSpeed: String, Codable, CaseIterable, Identifiable {
    case instant, oneMinute, tomorrow
    var id: String { rawValue }
    var displayName: String { metadata.name }
    var detail: String { metadata.detail }

    private var metadata: (name: String, detail: String) {
        switch self {
        case .instant: ("Instant", "Develops immediately.")
        case .oneMinute: ("About 1 minute", "Develops over a minute. Drag-shake the frame to speed it up.")
        case .tomorrow: ("Tomorrow", "Stays blank until the next morning.")
        }
    }
}

struct FilmLabSettings: Codable, Equatable {
    var stock: FilmStockKind
    var developSpeed: FilmDevelopSpeed
    var exposureStartedAt: Date
    var shakeBoost: Double
    var stripFilenames: [String]
    var caption: String?

    enum CodingKeys: String, CodingKey { case stock, developSpeed, exposureStartedAt, shakeBoost, stripFilenames, caption }

    init(stock: FilmStockKind = .classicInstant, developSpeed: FilmDevelopSpeed = .oneMinute,
         exposureStartedAt: Date = Date(), shakeBoost: Double = 0, stripFilenames: [String] = [], caption: String? = nil) {
        self.stock = stock
        self.developSpeed = developSpeed
        self.exposureStartedAt = exposureStartedAt
        self.shakeBoost = clampFinite(shakeBoost, 0...1, fallback: 0)
        self.stripFilenames = stripFilenames
        self.caption = Self.sanitizeCaption(caption)
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // Missing speed/timestamp default to already-developed so legacy stores never render blank.
        self.init(
            stock: try c.decodeEnum(.stock, default: .classicInstant),
            developSpeed: try c.decodeEnum(.developSpeed, default: .instant),
            exposureStartedAt: try c.decode(.exposureStartedAt, default: .distantPast),
            shakeBoost: try c.decode(.shakeBoost, default: 0),
            stripFilenames: try c.decode(.stripFilenames, default: []),
            caption: try c.decodeIfPresent(String.self, forKey: .caption)
        )
    }

    static func sanitizeCaption(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let singleLine = raw.replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return singleLine.isEmpty ? nil : String(singleLine.prefix(80))
    }

    func developmentProgress(at now: Date = Date(), calendar: Calendar = .current) -> Double {
        switch developSpeed {
        case .instant: return 1.0
        case .oneMinute: return min(1.0, (max(0, now.timeIntervalSince(exposureStartedAt)) / 60.0) + shakeBoost)
        case .tomorrow:
            let readyDate = Self.nextMorningDate(after: exposureStartedAt, calendar: calendar)
            guard now >= readyDate else { return 0.0 }
            return clamp(now.timeIntervalSince(readyDate) / 8.0, 0.0...1.0)
        }
    }

    /// 7:00 AM on the calendar day after `exposureDate`.
    static func nextMorningDate(after exposureDate: Date, calendar: Calendar = .current) -> Date {
        let startOfDay = calendar.startOfDay(for: exposureDate)
        let nextDay = calendar.date(byAdding: .day, value: 1, to: startOfDay) ?? exposureDate.addingTimeInterval(86_400)
        return calendar.date(bySettingHour: 7, minute: 0, second: 0, of: nextDay) ?? nextDay
    }
}

// MARK: - Desktop Decorations (Pro, App Store edition)

enum DesktopDecorationKind: String, Codable, CaseIterable, Identifiable {
    case none, snow, stringLights, diwaliDiyas, holiColourDust, halloweenCobwebs, springPetals, autumnLeaves, monsoonRain
    // Appended, never reordered: the raw values are persisted and the scene seed uses the case order.
    case fireflies, newYearConfetti, christmasBaubles, ramadanLanterns
    var id: String { rawValue }
    var requiresPro: Bool { self != .none }
    var displayName: String { metadata.name }
    var detail: String { metadata.detail }

    private var metadata: (name: String, detail: String) {
        switch self {
        case .none: ("Off", "No seasonal overlay on the desktop.")
        case .snow: ("Snow", "Falls across the desktop, settles on top of frames, brushes off with the pointer, and melts gently.")
        case .stringLights: ("String lights", "Festive lights draped across the top edge of your frames.")
        case .diwaliDiyas: ("Diwali diyas", "Warm flickering clay diyas resting along frame ledges.")
        case .holiColourDust: ("Holi color dust", "Soft drifting clouds of festival color powder.")
        case .halloweenCobwebs: ("Halloween cobwebs", "Corner cobwebs on frames with a swinging spider.")
        case .springPetals: ("Spring petals", "Soft petals drifting slowly across the desktop.")
        case .autumnLeaves: ("Autumn leaves", "Falling autumn leaves that collect along the top edges of frames.")
        case .monsoonRain: ("Monsoon rain", "Monsoon rain streaking softly down the glass over each photo.")
        case .fireflies: ("Fireflies", "Fireflies drifting between your frames, glowing softly as they wander.")
        case .newYearConfetti: ("New Year confetti", "Metallic confetti tumbling down the desktop, with a little resting on your frames.")
        case .christmasBaubles: ("Christmas baubles", "Glass baubles hanging beneath your frames on ribbons, swaying and catching the light.")
        case .ramadanLanterns: ("Ramadan lanterns", "Glowing lanterns, crescent moons and stars hanging beneath your frames.")
        }
    }
}

enum StringLightsMode: String, Codable, CaseIterable, Identifiable {
    case warm, multicolour, twinkle, chase
    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .warm: "Warm"
        case .multicolour: "Multicolor"
        case .twinkle: "Twinkle"
        case .chase: "Chase"
        }
    }
}

// MARK: - Subject Cutout & 3D Depth Parallax (Pro, App Store edition)

enum SubjectEffectMode: String, Codable, CaseIterable, Identifiable {
    case none, cutoutSticker, depthParallax
    var id: String { rawValue }
    var requiresPro: Bool { self != .none }
    var displayName: String { metadata.name }
    var detail: String { metadata.detail }

    private var metadata: (name: String, detail: String) {
        switch self {
        case .none: ("Off", "Display the full rectangular or shaped photo normally.")
        case .cutoutSticker: ("Sticker cutout", "Lifts the foreground subject on device into a floating desktop sticker with an optional die-cut edge.")
        case .depthParallax: ("3D depth parallax", "Separates the subject and background on device so the photo shifts subtly in 3D as the pointer moves.")
        }
    }
}

struct SubjectEffectSettings: Codable, Equatable {
    var mode: SubjectEffectMode
    var stickerOutlineEnabled: Bool
    var stickerOutlineColorHex: String
    var stickerOutlineWidth: CGFloat
    var parallaxStrength: CGFloat

    static let defaultOutlineColorHex = "#FFFFFF"
    enum CodingKeys: String, CodingKey { case mode, stickerOutlineEnabled, stickerOutlineColorHex, stickerOutlineWidth, parallaxStrength }

    init(mode: SubjectEffectMode = .none, stickerOutlineEnabled: Bool = true,
         stickerOutlineColorHex: String = SubjectEffectSettings.defaultOutlineColorHex,
         stickerOutlineWidth: CGFloat = 6, parallaxStrength: CGFloat = 1.0) {
        self.mode = mode
        self.stickerOutlineEnabled = stickerOutlineEnabled
        self.stickerOutlineColorHex = stickerOutlineColorHex
        self.stickerOutlineWidth = clampFinite(stickerOutlineWidth, 2...14, fallback: 6)
        self.parallaxStrength = clampFinite(parallaxStrength, 0.25...1.5, fallback: 1.0)
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            mode: try c.decodeEnum(.mode, default: .none),
            stickerOutlineEnabled: try c.decode(.stickerOutlineEnabled, default: true),
            stickerOutlineColorHex: try c.decode(.stickerOutlineColorHex, default: Self.defaultOutlineColorHex),
            stickerOutlineWidth: try c.decode(.stickerOutlineWidth, default: 6),
            parallaxStrength: try c.decode(.parallaxStrength, default: 1.0)
        )
    }

    var isActive: Bool { mode != .none }
}

// MARK: - Back-of-Photo Notes (Pro, App Store edition)

enum BackNotePaperStyle: String, Codable, CaseIterable, Identifiable {
    case archivalCream, postcard, linedNotebook, darkSlate
    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .archivalCream: "Archival paper"
        case .postcard: "Postcard"
        case .linedNotebook: "Lined note"
        case .darkSlate: "Dark slate"
        }
    }
}

struct PhotoBackNote: Codable, Equatable {
    var text: String
    var dateLabel: String
    var locationLabel: String
    var paperStyle: BackNotePaperStyle
    var useHandwritingFont: Bool

    enum CodingKeys: String, CodingKey { case text, dateLabel, locationLabel, paperStyle, useHandwritingFont }

    init(text: String = "", dateLabel: String = "", locationLabel: String = "",
         paperStyle: BackNotePaperStyle = .archivalCream, useHandwritingFont: Bool = true) {
        self.text = String(text.prefix(600))
        self.dateLabel = String(dateLabel.trimmingCharacters(in: .whitespacesAndNewlines).prefix(64))
        self.locationLabel = String(locationLabel.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))
        self.paperStyle = paperStyle
        self.useHandwritingFont = useHandwritingFont
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            text: try c.decode(.text, default: ""),
            dateLabel: try c.decode(.dateLabel, default: ""),
            locationLabel: try c.decode(.locationLabel, default: ""),
            paperStyle: try c.decodeEnum(.paperStyle, default: .archivalCream),
            useHandwritingFont: try c.decode(.useHandwritingFont, default: true)
        )
    }

    var hasContent: Bool {
        [text, dateLabel, locationLabel].contains { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }
}

// MARK: - Smart Setup Switching (Pro, App Store edition)

enum SetupAppearanceCondition: String, Codable, CaseIterable, Identifiable {
    case light, dark
    var id: String { rawValue }
    var displayName: String { self == .light ? "Light appearance" : "Dark appearance" }
}

enum SetupTimeWindowKind: String, Codable, CaseIterable, Identifiable {
    case daytime, evening
    var id: String { rawValue }
    var displayName: String { self == .daytime ? "Daytime" : "Evening" }
}

struct SetupAutomationConfiguration: Codable, Equatable {
    var appearanceRulesEnabled: Bool
    var lightModeSetupID: UUID?
    var darkModeSetupID: UUID?
    var timeRulesEnabled: Bool
    var daytimeSetupID: UUID?
    var eveningSetupID: UUID?
    var daytimeStartMinutes: Int
    var eveningStartMinutes: Int

    static let defaultDaytimeStartMinutes = 7 * 60
    static let defaultEveningStartMinutes = 19 * 60

    enum CodingKeys: String, CodingKey {
        case appearanceRulesEnabled, lightModeSetupID, darkModeSetupID, timeRulesEnabled
        case daytimeSetupID, eveningSetupID, daytimeStartMinutes, eveningStartMinutes
    }

    init(appearanceRulesEnabled: Bool = false, lightModeSetupID: UUID? = nil, darkModeSetupID: UUID? = nil,
         timeRulesEnabled: Bool = false, daytimeSetupID: UUID? = nil, eveningSetupID: UUID? = nil,
         daytimeStartMinutes: Int = SetupAutomationConfiguration.defaultDaytimeStartMinutes,
         eveningStartMinutes: Int = SetupAutomationConfiguration.defaultEveningStartMinutes) {
        self.appearanceRulesEnabled = appearanceRulesEnabled
        self.lightModeSetupID = lightModeSetupID
        self.darkModeSetupID = darkModeSetupID
        self.timeRulesEnabled = timeRulesEnabled
        self.daytimeSetupID = daytimeSetupID
        self.eveningSetupID = eveningSetupID
        self.daytimeStartMinutes = clamp(daytimeStartMinutes, 0...1439)
        self.eveningStartMinutes = clamp(eveningStartMinutes, 0...1439)
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            appearanceRulesEnabled: try c.decode(.appearanceRulesEnabled, default: false),
            lightModeSetupID: try c.decodeIfPresent(UUID.self, forKey: .lightModeSetupID),
            darkModeSetupID: try c.decodeIfPresent(UUID.self, forKey: .darkModeSetupID),
            timeRulesEnabled: try c.decode(.timeRulesEnabled, default: false),
            daytimeSetupID: try c.decodeIfPresent(UUID.self, forKey: .daytimeSetupID),
            eveningSetupID: try c.decodeIfPresent(UUID.self, forKey: .eveningSetupID),
            daytimeStartMinutes: try c.decode(.daytimeStartMinutes, default: Self.defaultDaytimeStartMinutes),
            eveningStartMinutes: try c.decode(.eveningStartMinutes, default: Self.defaultEveningStartMinutes)
        )
    }

    var hasActiveRule: Bool {
        (appearanceRulesEnabled && (lightModeSetupID != nil || darkModeSetupID != nil))
            || (timeRulesEnabled && (daytimeSetupID != nil || eveningSetupID != nil))
    }
}

// MARK: - Credits Tools (App Store edition, later release)

enum CreditsToolKind: String, Codable, CaseIterable, Identifiable {
    case livingPortrait, restoreHeirloom, smartUncrop, cleanDistraction
    var id: String { rawValue }
    var displayName: String { metadata.name }
    var creditCost: Int { metadata.cost }
    var systemImageName: String { metadata.symbol }
    var summary: String { metadata.summary }

    private var metadata: (name: String, cost: Int, symbol: String, summary: String) {
        switch self {
        case .livingPortrait: ("Living Portrait", 2, "sparkles", "Turns a still portrait into a subtle 4-second muted loop with gentle breathing, a blink, or hair and fur in a breeze.")
        case .restoreHeirloom: ("Restore & Colorize", 2, "wand.and.stars", "Repairs scratches, blur, and fading on old family photos and optionally restores natural color while keeping your original.")
        case .smartUncrop: ("Smart Edge Uncrop", 1, "arrow.up.left.and.arrow.down.right", "Gently extends tight photo edges so a favorite shot fits a desktop frame or collage without cropping faces.")
        case .cleanDistraction: ("Clean Distraction", 1, "eraser", "Removes a stray sign, cable, or background photobomber from a photo while preserving the original file.")
        }
    }
}

// MARK: - Pro Feature Descriptor (for Live Preview Unlock Sheet)

enum ArrasProFeature: String, Identifiable, CaseIterable {
    case decorations, filmLab, hangingFrames, frameMaterials, googlyEyesStyles, subjectCutoutAndParallax, backNotes, smartSetups
    var id: String { rawValue }
    var title: String { metadata.title }
    var summary: String { metadata.summary }

    private var metadata: (title: String, summary: String) {
        switch self {
        case .decorations: ("Desktop Decorations", "Snow that settles on frames, string lights, Diwali diyas, Holi dust, cobwebs, spring petals, autumn leaves and monsoon rain. New festival decorations ship free to Pro owners.")
        case .filmLab: ("Film Lab", "Instant, half-frame, photo-booth and expired film stocks that develop in real time with optional handwritten chin captions.")
        case .hangingFrames: ("Hanging Frames", "Hang photos with nail and string, washi tape, pushpins, fridge magnets or bulldog clips that swing when dragged and released.")
        case .frameMaterials: ("Frame Materials", "Walnut, brass, gallery white, film-negative strip, postage stamp and torn paper frames.")
        case .googlyEyesStyles: ("Googly Eyes Styles", "Adjust eye size and iris color, or switch to sleepy blink, cross-eyed and eyes that watch each other.")
        case .subjectCutoutAndParallax: ("Cutout Stickers & 3D Depth", "Lift pets, people or objects on device into floating desktop stickers or 3D depth parallax frames.")
        case .backNotes: ("Back-of-Photo Notes", "Flip any photo frame over to write a date, place and memory note on the back.")
        case .smartSetups: ("Smart Setup Switching", "Automatically switch saved desktop setups for Light and Dark appearance, daytime and evening, or macOS Focus modes.")
        }
    }
}

// MARK: - Free Items (App Store edition)

/// One Pro item that the free list can open to everyone without an app update.
enum ProItem: Hashable {
    case feature(ArrasProFeature)
    case decoration(DesktopDecorationKind)
    case frameMaterial(FrameMaterialStyle)
    case hangingHardware(HangingHardwareKind)
    case filmStock(FilmStockKind)
    case googlyStyle(GooglyEyeStyle)
    case subjectEffect(SubjectEffectMode)

    /// The feature an individual item belongs to. Freeing a feature frees all of its items.
    var feature: ArrasProFeature {
        switch self {
        case .feature(let feature): feature
        case .decoration: .decorations
        case .frameMaterial: .frameMaterials
        case .hangingHardware: .hangingFrames
        case .filmStock: .filmLab
        case .googlyStyle: .googlyEyesStyles
        case .subjectEffect: .subjectCutoutAndParallax
        }
    }

    /// Stable identifier used in `free-items.json`, such as `decoration.snow`.
    var identifier: String {
        switch self {
        case .feature(let value): "feature.\(value.rawValue)"
        case .decoration(let value): "decoration.\(value.rawValue)"
        case .frameMaterial(let value): "frameMaterial.\(value.rawValue)"
        case .hangingHardware(let value): "hangingHardware.\(value.rawValue)"
        case .filmStock(let value): "filmStock.\(value.rawValue)"
        case .googlyStyle(let value): "googlyStyle.\(value.rawValue)"
        case .subjectEffect(let value): "subjectEffect.\(value.rawValue)"
        }
    }

    init?(identifier: String) {
        let parts = identifier.split(separator: ".", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return nil }
        let value = parts[1]
        switch parts[0] {
        case "feature": guard let v = ArrasProFeature(rawValue: value) else { return nil }; self = .feature(v)
        case "decoration": guard let v = DesktopDecorationKind(rawValue: value), v != .none else { return nil }; self = .decoration(v)
        case "frameMaterial": guard let v = FrameMaterialStyle(rawValue: value), v != .none else { return nil }; self = .frameMaterial(v)
        case "hangingHardware": guard let v = HangingHardwareKind(rawValue: value), v != .none else { return nil }; self = .hangingHardware(v)
        case "filmStock": guard let v = FilmStockKind(rawValue: value) else { return nil }; self = .filmStock(v)
        case "googlyStyle": guard let v = GooglyEyeStyle(rawValue: value), v != .classic else { return nil }; self = .googlyStyle(v)
        case "subjectEffect": guard let v = SubjectEffectMode(rawValue: value), v != .none else { return nil }; self = .subjectEffect(v)
        default: return nil
        }
    }
}

/// Which Pro items are free right now. The App Store edition ships `seasonDefault` and replaces
/// it with `free-items.json` from the public repository, so the free set changes without an
/// update. Unknown identifiers are ignored so an older app never rejects a newer list.
struct FreeItemsConfig: Codable, Equatable, Sendable {
    struct Entry: Codable, Equatable, Sendable {
        var item: String
        var from: Date?
        var until: Date?
    }

    static let currentVersion = 1
    static let maximumEntries = 200

    var version: Int
    var free: [Entry]

    func includes(_ item: ProItem, at date: Date) -> Bool {
        let ids: Set<String> = [item.identifier, ProItem.feature(item.feature).identifier]
        return free.contains { entry in
            ids.contains(entry.item)
                && (entry.from.map { date >= $0 } ?? true)
                && (entry.until.map { date < $0 } ?? true)
        }
    }

    /// The next instant an entry starts or ends, so access is reconciled exactly then.
    func nextBoundary(after date: Date) -> Date? {
        free.flatMap { [$0.from, $0.until] }.compactMap { $0 }.filter { $0 > date }.min()
    }

    /// When a currently free item stops being free. `.some(nil)` means free with no end date;
    /// `nil` means it is not free right now.
    func freeUntil(_ item: ProItem, at date: Date) -> Date?? {
        let ids: Set<String> = [item.identifier, ProItem.feature(item.feature).identifier]
        let active = free.filter { entry in
            ids.contains(entry.item)
                && (entry.from.map { date >= $0 } ?? true)
                && (entry.until.map { date < $0 } ?? true)
        }
        guard !active.isEmpty else { return nil }
        if active.contains(where: { $0.until == nil }) { return .some(nil) }
        return .some(active.compactMap(\.until).max())
    }

    /// Items currently free, for the Pro sheet and Settings.
    func activeItems(at date: Date) -> [ProItem] {
        var seen = Set<String>()
        return free.compactMap { entry -> ProItem? in
            guard (entry.from.map { date >= $0 } ?? true), (entry.until.map { date < $0 } ?? true),
                  seen.insert(entry.item).inserted else { return nil }
            return ProItem(identifier: entry.item)
        }
    }

    static func decode(_ data: Data) -> FreeItemsConfig? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let config = try? decoder.decode(FreeItemsConfig.self, from: data),
              config.version == currentVersion, config.free.count <= maximumEntries else { return nil }
        return config
    }

    func encoded() -> Data? {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return try? encoder.encode(self)
    }

    /// Bundled launch season: Snow through Orthodox Christmas, two frame materials, the
    /// classic instant film stock and washi tape. Matches `free-items.json` at release.
    static let seasonDefault: FreeItemsConfig = {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        let snowEnds = utc.date(from: DateComponents(year: 2027, month: 1, day: 8))
        return FreeItemsConfig(version: currentVersion, free: [
            Entry(item: "decoration.snow", until: snowEnds),
            Entry(item: "frameMaterial.galleryWhite"),
            Entry(item: "frameMaterial.walnut"),
            Entry(item: "filmStock.classicInstant"),
            Entry(item: "hangingHardware.washiTape"),
        ])
    }()
}
