import Foundation

// MARK: - Googly Eyes (Free Classic + Pro Styles, App Store edition)

enum GooglyEyeStyle: String, Codable, CaseIterable, Identifiable {
    case classic
    case sleepyBlink
    case crossEyed
    case watchEachOther

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .classic: return "Classic"
        case .sleepyBlink: return "Sleepy blink"
        case .crossEyed: return "Cross-eyed"
        case .watchEachOther: return "Watch each other"
        }
    }

    var requiresPro: Bool {
        self != .classic
    }
}

struct GooglyEyesSettings: Codable, Equatable {
    var isEnabled: Bool
    var style: GooglyEyeStyle
    /// Multiplier around the auto-detected eye diameter (0.6...1.8). Pro when != 1.0.
    var scale: CGFloat
    /// Hex colour for the iris ring/pupil tint. Pro when != "#141414".
    var irisColorHex: String

    static let defaultIrisColorHex = "#141414"

    init(
        isEnabled: Bool = false,
        style: GooglyEyeStyle = .classic,
        scale: CGFloat = 1.0,
        irisColorHex: String = GooglyEyesSettings.defaultIrisColorHex
    ) {
        self.isEnabled = isEnabled
        self.style = style
        self.scale = min(1.8, max(0.6, scale))
        self.irisColorHex = irisColorHex
    }

    var usesProFeatures: Bool {
        style.requiresPro
            || abs(scale - 1.0) > 0.01
            || irisColorHex.uppercased() != Self.defaultIrisColorHex
    }

    enum CodingKeys: String, CodingKey {
        case isEnabled, style, scale, irisColorHex
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        isEnabled = try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? false
        let rawStyle = try c.decodeIfPresent(String.self, forKey: .style) ?? GooglyEyeStyle.classic.rawValue
        style = GooglyEyeStyle(rawValue: rawStyle) ?? .classic
        let rawScale = try c.decodeIfPresent(CGFloat.self, forKey: .scale) ?? 1.0
        scale = min(1.8, max(0.6, rawScale.isFinite ? rawScale : 1.0))
        irisColorHex = try c.decodeIfPresent(String.self, forKey: .irisColorHex) ?? Self.defaultIrisColorHex
    }
}

// MARK: - Frame Materials (Pro, App Store edition)

enum FrameMaterialStyle: String, Codable, CaseIterable, Identifiable {
    case none
    case walnut
    case brass
    case galleryWhite
    case filmNegativeStrip
    case postageStamp
    case tornPaper

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .none: return "None"
        case .walnut: return "Walnut"
        case .brass: return "Brass"
        case .galleryWhite: return "Gallery white"
        case .filmNegativeStrip: return "Film-negative strip"
        case .postageStamp: return "Postage stamp"
        case .tornPaper: return "Torn paper"
        }
    }

    var detail: String {
        switch self {
        case .none: return "Use your standard border and mat."
        case .walnut: return "Warm dark walnut wood frame with beveled edge."
        case .brass: return "Brushed brass moulding with subtle metallic sheen."
        case .galleryWhite: return "Deep matte white museum box frame."
        case .filmNegativeStrip: return "35mm celluloid border with sprocket holes."
        case .postageStamp: return "Perforated stamp margin around the photo."
        case .tornPaper: return "Hand-torn deckled paper border."
        }
    }

    var requiresPro: Bool { self != .none }
}

// MARK: - Hanging Frames (Pro, App Store edition)

enum HangingHardwareKind: String, Codable, CaseIterable, Identifiable {
    case none
    case nailAndString
    case washiTape
    case pushpin
    case fridgeMagnet
    case bulldogClip

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .none: return "None"
        case .nailAndString: return "Nail and string"
        case .washiTape: return "Washi tape"
        case .pushpin: return "Pushpin"
        case .fridgeMagnet: return "Fridge magnet"
        case .bulldogClip: return "Bulldog clip"
        }
    }

    var requiresPro: Bool { self != .none }

    /// Extra top padding needed above the photo rect so hardware never clips.
    var topClearance: CGFloat {
        switch self {
        case .none: return 0
        case .nailAndString: return 34
        case .washiTape: return 14
        case .pushpin: return 18
        case .fridgeMagnet: return 14
        case .bulldogClip: return 26
        }
    }
}

struct HangingFrameSettings: Codable, Equatable {
    var hardware: HangingHardwareKind
    var slightlyCrooked: Bool

    init(hardware: HangingHardwareKind = .none, slightlyCrooked: Bool = false) {
        self.hardware = hardware
        self.slightlyCrooked = slightlyCrooked
    }

    var isActive: Bool { hardware != .none }

    enum CodingKeys: String, CodingKey {
        case hardware, slightlyCrooked
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let raw = try c.decodeIfPresent(String.self, forKey: .hardware) ?? HangingHardwareKind.none.rawValue
        hardware = HangingHardwareKind(rawValue: raw) ?? .none
        slightlyCrooked = try c.decodeIfPresent(Bool.self, forKey: .slightlyCrooked) ?? false
    }

    /// Deterministic gentle crooked angle in degrees derived from the widget's UUID.
    static func crookedAngleDegrees(for id: UUID) -> Double {
        let bytes = withUnsafeBytes(of: id.uuid) { Array($0) }
        let sign: Double = (bytes[0] & 1) == 0 ? 1.0 : -1.0
        let magnitude = 1.6 + (Double(bytes[1]) / 255.0) * 1.4 // 1.6...3.0 degrees
        return sign * magnitude
    }
}

// MARK: - Film Lab (Pro, App Store edition)

enum FilmStockKind: String, Codable, CaseIterable, Identifiable {
    case classicInstant
    case squareInstant
    case wideInstant
    case halfFramePair
    case photoBoothStrip
    case expiredFilm

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .classicInstant: return "Classic Instant"
        case .squareInstant: return "Square Instant"
        case .wideInstant: return "Wide Instant"
        case .halfFramePair: return "Half-frame pair"
        case .photoBoothStrip: return "Photo-booth strip"
        case .expiredFilm: return "Expired film"
        }
    }

    var detail: String {
        switch self {
        case .classicInstant: return "White instant print border with warm analog tone."
        case .squareInstant: return "Square instant frame with deep lower margin."
        case .wideInstant: return "Wide landscape instant stock with matte cream border."
        case .halfFramePair: return "Two side-by-side 35mm half frames on one strip."
        case .photoBoothStrip: return "Four-photo vertical strip with classic booth framing."
        case .expiredFilm: return "Faded colour cast with warm edge light leaks."
        }
    }
}

enum FilmDevelopSpeed: String, Codable, CaseIterable, Identifiable {
    case instant
    case oneMinute
    case tomorrow

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .instant: return "Instant"
        case .oneMinute: return "About 1 minute"
        case .tomorrow: return "Tomorrow"
        }
    }

    var detail: String {
        switch self {
        case .instant: return "Develops immediately."
        case .oneMinute: return "Develops over a minute. Drag-shake the frame to speed it up."
        case .tomorrow: return "Stays blank until the next morning."
        }
    }
}

struct FilmLabSettings: Codable, Equatable {
    var stock: FilmStockKind
    var developSpeed: FilmDevelopSpeed
    /// Timestamp when the current photo started developing.
    var exposureStartedAt: Date
    /// Extra progress (0...1) accumulated by drag-shaking the frame during 1-minute development.
    var shakeBoost: Double
    /// Optional extra filenames for multi-frame stocks (half-frame pair = 2, photo-booth strip = 4).
    var stripFilenames: [String]
    /// Optional short caption printed on the lower chin of instant film stocks.
    var caption: String?

    init(
        stock: FilmStockKind = .classicInstant,
        developSpeed: FilmDevelopSpeed = .oneMinute,
        exposureStartedAt: Date = Date(),
        shakeBoost: Double = 0,
        stripFilenames: [String] = [],
        caption: String? = nil
    ) {
        self.stock = stock
        self.developSpeed = developSpeed
        self.exposureStartedAt = exposureStartedAt
        self.shakeBoost = min(1, max(0, shakeBoost))
        self.stripFilenames = stripFilenames
        self.caption = Self.sanitizeCaption(caption)
    }

    enum CodingKeys: String, CodingKey {
        case stock, developSpeed, exposureStartedAt, shakeBoost, stripFilenames, caption
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let rawStock = try c.decodeIfPresent(String.self, forKey: .stock) ?? FilmStockKind.classicInstant.rawValue
        stock = FilmStockKind(rawValue: rawStock) ?? .classicInstant
        let rawSpeed = try c.decodeIfPresent(String.self, forKey: .developSpeed) ?? FilmDevelopSpeed.instant.rawValue
        developSpeed = FilmDevelopSpeed(rawValue: rawSpeed) ?? .instant
        exposureStartedAt = try c.decodeIfPresent(Date.self, forKey: .exposureStartedAt) ?? .distantPast
        let rawBoost = try c.decodeIfPresent(Double.self, forKey: .shakeBoost) ?? 0
        shakeBoost = min(1, max(0, rawBoost.isFinite ? rawBoost : 0))
        stripFilenames = try c.decodeIfPresent([String].self, forKey: .stripFilenames) ?? []
        caption = Self.sanitizeCaption(try c.decodeIfPresent(String.self, forKey: .caption))
    }

    static func sanitizeCaption(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let singleLine = raw
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !singleLine.isEmpty else { return nil }
        return String(singleLine.prefix(80))
    }

    /// Computes normalized development progress in `0...1` for `now`.
    func developmentProgress(at now: Date = Date(), calendar: Calendar = .current) -> Double {
        switch developSpeed {
        case .instant:
            return 1.0
        case .oneMinute:
            let elapsed = max(0, now.timeIntervalSince(exposureStartedAt))
            return min(1.0, (elapsed / 60.0) + shakeBoost)
        case .tomorrow:
            let readyDate = Self.nextMorningDate(after: exposureStartedAt, calendar: calendar)
            if now >= readyDate {
                // Gentle 8-second reveal once morning arrives
                let sinceMorning = now.timeIntervalSince(readyDate)
                return min(1.0, max(0.0, sinceMorning / 8.0))
            }
            return 0.0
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
    case none
    case snow
    case stringLights
    case diwaliDiyas
    case holiColourDust
    case halloweenCobwebs
    case springPetals
    case autumnLeaves
    case monsoonRain

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .none: return "Off"
        case .snow: return "Snow"
        case .stringLights: return "String lights"
        case .diwaliDiyas: return "Diwali diyas"
        case .holiColourDust: return "Holi colour dust"
        case .halloweenCobwebs: return "Halloween cobwebs"
        case .springPetals: return "Spring petals"
        case .autumnLeaves: return "Autumn leaves"
        case .monsoonRain: return "Monsoon rain"
        }
    }

    var detail: String {
        switch self {
        case .none: return "No seasonal overlay on the desktop."
        case .snow: return "Falls across the desktop, settles on top of frames, brushes off with the pointer, and melts gently."
        case .stringLights: return "Festive lights draped across the top edge of your frames."
        case .diwaliDiyas: return "Warm flickering clay diyas resting along frame ledges."
        case .holiColourDust: return "Soft drifting clouds of festival colour powder."
        case .halloweenCobwebs: return "Corner cobwebs on frames with a swinging spider."
        case .springPetals: return "Soft petals drifting slowly across the desktop."
        case .autumnLeaves: return "Falling autumn leaves that collect along the top edges of frames."
        case .monsoonRain: return "Monsoon rain streaking softly down the glass over each photo."
        }
    }

    var requiresPro: Bool { self != .none }
}

enum StringLightsMode: String, Codable, CaseIterable, Identifiable {
    case warm
    case multicolour
    case twinkle
    case chase

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .warm: return "Warm"
        case .multicolour: return "Multicolour"
        case .twinkle: return "Twinkle"
        case .chase: return "Chase"
        }
    }
}

// MARK: - Subject Cutout & 3D Depth Parallax (Pro, App Store edition)

enum SubjectEffectMode: String, Codable, CaseIterable, Identifiable {
    case none
    case cutoutSticker
    case depthParallax

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .none: return "Off"
        case .cutoutSticker: return "Sticker cutout"
        case .depthParallax: return "3D depth parallax"
        }
    }

    var detail: String {
        switch self {
        case .none:
            return "Display the full rectangular or shaped photo normally."
        case .cutoutSticker:
            return "Lifts the foreground subject on device into a floating desktop sticker with an optional die-cut edge."
        case .depthParallax:
            return "Separates the subject and background on device so the photo shifts subtly in 3D as the pointer moves."
        }
    }

    var requiresPro: Bool { self != .none }
}

struct SubjectEffectSettings: Codable, Equatable {
    var mode: SubjectEffectMode
    var stickerOutlineEnabled: Bool
    var stickerOutlineColorHex: String
    /// Die-cut sticker border width in points (2...14).
    var stickerOutlineWidth: CGFloat
    /// Parallax depth intensity multiplier (0.25...1.5).
    var parallaxStrength: CGFloat

    static let defaultOutlineColorHex = "#FFFFFF"

    init(
        mode: SubjectEffectMode = .none,
        stickerOutlineEnabled: Bool = true,
        stickerOutlineColorHex: String = SubjectEffectSettings.defaultOutlineColorHex,
        stickerOutlineWidth: CGFloat = 6,
        parallaxStrength: CGFloat = 1.0
    ) {
        self.mode = mode
        self.stickerOutlineEnabled = stickerOutlineEnabled
        self.stickerOutlineColorHex = stickerOutlineColorHex
        self.stickerOutlineWidth = min(14, max(2, stickerOutlineWidth.isFinite ? stickerOutlineWidth : 6))
        self.parallaxStrength = min(1.5, max(0.25, parallaxStrength.isFinite ? parallaxStrength : 1.0))
    }

    var isActive: Bool { mode != .none }

    enum CodingKeys: String, CodingKey {
        case mode, stickerOutlineEnabled, stickerOutlineColorHex, stickerOutlineWidth, parallaxStrength
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let rawMode = try c.decodeIfPresent(String.self, forKey: .mode) ?? SubjectEffectMode.none.rawValue
        mode = SubjectEffectMode(rawValue: rawMode) ?? .none
        stickerOutlineEnabled = try c.decodeIfPresent(Bool.self, forKey: .stickerOutlineEnabled) ?? true
        stickerOutlineColorHex = try c.decodeIfPresent(String.self, forKey: .stickerOutlineColorHex) ?? Self.defaultOutlineColorHex
        let rawWidth = try c.decodeIfPresent(CGFloat.self, forKey: .stickerOutlineWidth) ?? 6
        stickerOutlineWidth = min(14, max(2, rawWidth.isFinite ? rawWidth : 6))
        let rawStrength = try c.decodeIfPresent(CGFloat.self, forKey: .parallaxStrength) ?? 1.0
        parallaxStrength = min(1.5, max(0.25, rawStrength.isFinite ? rawStrength : 1.0))
    }
}

// MARK: - Back-of-Photo Notes (Pro, App Store edition)

enum BackNotePaperStyle: String, Codable, CaseIterable, Identifiable {
    case archivalCream
    case postcard
    case linedNotebook
    case darkSlate

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .archivalCream: return "Archival paper"
        case .postcard: return "Postcard"
        case .linedNotebook: return "Lined note"
        case .darkSlate: return "Dark slate"
        }
    }
}

struct PhotoBackNote: Codable, Equatable {
    var text: String
    var dateLabel: String
    var locationLabel: String
    var paperStyle: BackNotePaperStyle
    var useHandwritingFont: Bool

    init(
        text: String = "",
        dateLabel: String = "",
        locationLabel: String = "",
        paperStyle: BackNotePaperStyle = .archivalCream,
        useHandwritingFont: Bool = true
    ) {
        self.text = String(text.prefix(600))
        self.dateLabel = String(dateLabel.trimmingCharacters(in: .whitespacesAndNewlines).prefix(64))
        self.locationLabel = String(locationLabel.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))
        self.paperStyle = paperStyle
        self.useHandwritingFont = useHandwritingFont
    }

    var hasContent: Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !dateLabel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !locationLabel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    enum CodingKeys: String, CodingKey {
        case text, dateLabel, locationLabel, paperStyle, useHandwritingFont
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let rawText = try c.decodeIfPresent(String.self, forKey: .text) ?? ""
        let rawDate = try c.decodeIfPresent(String.self, forKey: .dateLabel) ?? ""
        let rawLocation = try c.decodeIfPresent(String.self, forKey: .locationLabel) ?? ""
        let rawStyle = try c.decodeIfPresent(String.self, forKey: .paperStyle) ?? BackNotePaperStyle.archivalCream.rawValue
        let handwriting = try c.decodeIfPresent(Bool.self, forKey: .useHandwritingFont) ?? true
        self.init(
            text: rawText,
            dateLabel: rawDate,
            locationLabel: rawLocation,
            paperStyle: BackNotePaperStyle(rawValue: rawStyle) ?? .archivalCream,
            useHandwritingFont: handwriting
        )
    }
}

// MARK: - Smart Setup Switching (Pro, App Store edition)

enum SetupAppearanceCondition: String, Codable, CaseIterable, Identifiable {
    case light
    case dark

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .light: return "Light appearance"
        case .dark: return "Dark appearance"
        }
    }
}

enum SetupTimeWindowKind: String, Codable, CaseIterable, Identifiable {
    case daytime
    case evening

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .daytime: return "Daytime"
        case .evening: return "Evening"
        }
    }
}

struct SetupAutomationConfiguration: Codable, Equatable {
    var appearanceRulesEnabled: Bool
    var lightModeSetupID: UUID?
    var darkModeSetupID: UUID?
    var timeRulesEnabled: Bool
    var daytimeSetupID: UUID?
    var eveningSetupID: UUID?
    /// Minutes after midnight (`0...1439`). Defaults to 07:00 and 19:00.
    var daytimeStartMinutes: Int
    var eveningStartMinutes: Int

    static let defaultDaytimeStartMinutes = 7 * 60
    static let defaultEveningStartMinutes = 19 * 60

    init(
        appearanceRulesEnabled: Bool = false,
        lightModeSetupID: UUID? = nil,
        darkModeSetupID: UUID? = nil,
        timeRulesEnabled: Bool = false,
        daytimeSetupID: UUID? = nil,
        eveningSetupID: UUID? = nil,
        daytimeStartMinutes: Int = SetupAutomationConfiguration.defaultDaytimeStartMinutes,
        eveningStartMinutes: Int = SetupAutomationConfiguration.defaultEveningStartMinutes
    ) {
        self.appearanceRulesEnabled = appearanceRulesEnabled
        self.lightModeSetupID = lightModeSetupID
        self.darkModeSetupID = darkModeSetupID
        self.timeRulesEnabled = timeRulesEnabled
        self.daytimeSetupID = daytimeSetupID
        self.eveningSetupID = eveningSetupID
        self.daytimeStartMinutes = min(1439, max(0, daytimeStartMinutes))
        self.eveningStartMinutes = min(1439, max(0, eveningStartMinutes))
    }

    var hasActiveRule: Bool {
        (appearanceRulesEnabled && (lightModeSetupID != nil || darkModeSetupID != nil))
            || (timeRulesEnabled && (daytimeSetupID != nil || eveningSetupID != nil))
    }

    enum CodingKeys: String, CodingKey {
        case appearanceRulesEnabled, lightModeSetupID, darkModeSetupID
        case timeRulesEnabled, daytimeSetupID, eveningSetupID
        case daytimeStartMinutes, eveningStartMinutes
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            appearanceRulesEnabled: try c.decodeIfPresent(Bool.self, forKey: .appearanceRulesEnabled) ?? false,
            lightModeSetupID: try c.decodeIfPresent(UUID.self, forKey: .lightModeSetupID),
            darkModeSetupID: try c.decodeIfPresent(UUID.self, forKey: .darkModeSetupID),
            timeRulesEnabled: try c.decodeIfPresent(Bool.self, forKey: .timeRulesEnabled) ?? false,
            daytimeSetupID: try c.decodeIfPresent(UUID.self, forKey: .daytimeSetupID),
            eveningSetupID: try c.decodeIfPresent(UUID.self, forKey: .eveningSetupID),
            daytimeStartMinutes: try c.decodeIfPresent(Int.self, forKey: .daytimeStartMinutes) ?? Self.defaultDaytimeStartMinutes,
            eveningStartMinutes: try c.decodeIfPresent(Int.self, forKey: .eveningStartMinutes) ?? Self.defaultEveningStartMinutes
        )
    }
}

// MARK: - Credits Tools (App Store edition, later release)

enum CreditsToolKind: String, Codable, CaseIterable, Identifiable {
    case livingPortrait
    case restoreHeirloom
    case smartUncrop
    case cleanDistraction

    var id: String { rawValue }

    var creditCost: Int {
        switch self {
        case .livingPortrait, .restoreHeirloom:
            return 2
        case .smartUncrop, .cleanDistraction:
            return 1
        }
    }

    var displayName: String {
        switch self {
        case .livingPortrait: return "Living Portrait"
        case .restoreHeirloom: return "Restore & Colorize"
        case .smartUncrop: return "Smart Edge Uncrop"
        case .cleanDistraction: return "Clean Distraction"
        }
    }

    var summary: String {
        switch self {
        case .livingPortrait:
            return "Turns a still portrait into a subtle 4-second muted loop with gentle breathing, a blink, or hair and fur in a breeze."
        case .restoreHeirloom:
            return "Repairs scratches, blur, and fading on old family photos and optionally restores natural colour while keeping your original."
        case .smartUncrop:
            return "Gently extends tight photo edges so a favourite shot fits a desktop frame or collage without cropping faces."
        case .cleanDistraction:
            return "Removes a stray sign, cable, or background photobomber from a photo while preserving the original file."
        }
    }

    var systemImageName: String {
        switch self {
        case .livingPortrait: return "sparkles"
        case .restoreHeirloom: return "wand.and.stars"
        case .smartUncrop: return "arrow.up.left.and.arrow.down.right"
        case .cleanDistraction: return "eraser"
        }
    }
}

// MARK: - Pro Feature Descriptor (for Live Preview Unlock Sheet)

enum ArrasProFeature: String, Identifiable, CaseIterable {
    case decorations
    case filmLab
    case hangingFrames
    case frameMaterials
    case googlyEyesStyles
    case subjectCutoutAndParallax
    case backNotes
    case smartSetups

    var id: String { rawValue }

    var title: String {
        switch self {
        case .decorations: return "Desktop Decorations"
        case .filmLab: return "Film Lab"
        case .hangingFrames: return "Hanging Frames"
        case .frameMaterials: return "Frame Materials"
        case .googlyEyesStyles: return "Googly Eyes Styles"
        case .subjectCutoutAndParallax: return "Cutout Stickers & 3D Depth"
        case .backNotes: return "Back-of-Photo Notes"
        case .smartSetups: return "Smart Setup Switching"
        }
    }

    var summary: String {
        switch self {
        case .decorations:
            return "Snow that settles on frames, string lights, Diwali diyas, Holi dust, cobwebs, spring petals, autumn leaves and monsoon rain. New festival decorations ship free to Pro owners."
        case .filmLab:
            return "Instant, half-frame, photo-booth and expired film stocks that develop in real time with optional handwritten chin captions."
        case .hangingFrames:
            return "Hang photos with nail and string, washi tape, pushpins, fridge magnets or bulldog clips that swing when dragged and released."
        case .frameMaterials:
            return "Walnut, brass, gallery white, film-negative strip, postage stamp and torn paper frames."
        case .googlyEyesStyles:
            return "Adjust eye size and iris colour, or switch to sleepy blink, cross-eyed and eyes that watch each other."
        case .subjectCutoutAndParallax:
            return "Lift pets, people or objects on device into floating desktop stickers or 3D depth parallax frames."
        case .backNotes:
            return "Flip any photo frame over to write a date, place and memory note on the back."
        case .smartSetups:
            return "Automatically switch saved desktop setups for Light and Dark appearance, daytime and evening, or macOS Focus modes."
        }
    }
}
