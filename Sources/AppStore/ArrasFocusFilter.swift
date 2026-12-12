import AppIntents
import Foundation

// MARK: - Saved Setup Entity & Query

/// AppIntents representation of a saved Arras desktop setup for macOS Focus Filters.
struct ArrasSavedSetupEntity: AppEntity, Equatable, Hashable, Sendable {
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Saved Setup"
    static var defaultQuery = ArrasSavedSetupQuery()

    let id: UUID
    let name: String
    let photoCount: Int

    init(id: UUID, name: String, photoCount: Int) {
        self.id = id
        self.name = name
        self.photoCount = max(0, photoCount)
    }

    init(setup: SavedDesktopSetup) {
        self.id = setup.id
        self.name = setup.name
        self.photoCount = setup.photos.filter { $0.desktopCollage == nil }.count
    }

    var displayRepresentation: DisplayRepresentation {
        let unit = photoCount == 1 ? "photo" : "photos"
        return DisplayRepresentation(
            title: "\(name)",
            subtitle: "\(photoCount) \(unit)"
        )
    }
}

/// Queries saved setups from the active `PhotoManager` library on the main actor.
struct ArrasSavedSetupQuery: EntityQuery {
    func entities(for identifiers: [UUID]) async throws -> [ArrasSavedSetupEntity] {
        let all = await Self.loadEntities()
        let byID = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })
        return identifiers.compactMap { byID[$0] }
    }

    func suggestedEntities() async throws -> [ArrasSavedSetupEntity] {
        await Self.loadEntities()
    }

    @MainActor
    private static func loadEntities() -> [ArrasSavedSetupEntity] {
        guard let manager = try? ArrasIntentBridge.manager() else { return [] }
        return loadEntities(in: manager.storageDir)
    }

    static func loadEntities(in storageDirectory: URL) -> [ArrasSavedSetupEntity] {
        guard let library = try? DesktopSetupLibrary.read(in: storageDirectory) else {
            return []
        }
        return library.setups.map(ArrasSavedSetupEntity.init(setup:))
    }
}

// MARK: - Desktop Decoration Option

/// AppIntents enum exposing Arras Pro desktop decorations to macOS Focus Filters.
enum ArrasFocusDecorationOption: String, AppEnum, CaseIterable, Sendable {
    case off = "none"
    case snow
    case stringLights
    case diwaliDiyas
    case holiColourDust
    case halloweenCobwebs
    case springPetals
    case autumnLeaves
    case monsoonRain
    case fireflies
    case newYearConfetti
    case christmasBaubles
    case ramadanLanterns

    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Desktop Decoration"

    static var caseDisplayRepresentations: [ArrasFocusDecorationOption: DisplayRepresentation] = [
        .off: DisplayRepresentation(title: "Off"),
        .snow: DisplayRepresentation(title: "Snow"),
        .stringLights: DisplayRepresentation(title: "String lights"),
        .diwaliDiyas: DisplayRepresentation(title: "Diwali diyas"),
        .holiColourDust: DisplayRepresentation(title: "Holi color dust"),
        .halloweenCobwebs: DisplayRepresentation(title: "Halloween cobwebs"),
        .springPetals: DisplayRepresentation(title: "Spring petals"),
        .autumnLeaves: DisplayRepresentation(title: "Autumn leaves"),
        .monsoonRain: DisplayRepresentation(title: "Monsoon rain"),
        .fireflies: DisplayRepresentation(title: "Fireflies"),
        .newYearConfetti: DisplayRepresentation(title: "New Year confetti"),
        .christmasBaubles: DisplayRepresentation(title: "Christmas baubles"),
        .ramadanLanterns: DisplayRepresentation(title: "Ramadan lanterns")
    ]

    var decorationKind: DesktopDecorationKind {
        switch self {
        case .off: return .none
        case .snow: return .snow
        case .stringLights: return .stringLights
        case .diwaliDiyas: return .diwaliDiyas
        case .holiColourDust: return .holiColourDust
        case .halloweenCobwebs: return .halloweenCobwebs
        case .springPetals: return .springPetals
        case .autumnLeaves: return .autumnLeaves
        case .monsoonRain: return .monsoonRain
        case .fireflies: return .fireflies
        case .newYearConfetti: return .newYearConfetti
        case .christmasBaubles: return .christmasBaubles
        case .ramadanLanterns: return .ramadanLanterns
        }
    }

    var displayTitle: String {
        decorationKind.displayName
    }

    init(decorationKind: DesktopDecorationKind) {
        switch decorationKind {
        case .none: self = .off
        case .snow: self = .snow
        case .stringLights: self = .stringLights
        case .diwaliDiyas: self = .diwaliDiyas
        case .holiColourDust: self = .holiColourDust
        case .halloweenCobwebs: self = .halloweenCobwebs
        case .springPetals: self = .springPetals
        case .autumnLeaves: self = .autumnLeaves
        case .monsoonRain: self = .monsoonRain
        case .fireflies: self = .fireflies
        case .newYearConfetti: self = .newYearConfetti
        case .christmasBaubles: self = .christmasBaubles
        case .ramadanLanterns: self = .ramadanLanterns
        }
    }
}

// MARK: - Focus Filter Intent

/// Native macOS Focus Filter linking any Focus mode to a saved desktop setup and optional decoration.
struct ArrasFocusFilter: SetFocusFilterIntent {
    static var title: LocalizedStringResource = "Set Arras Desktop Setup"
    static var description: IntentDescription? = IntentDescription(
        "Switches your Arras saved desktop setup and optional decoration while this Focus is active."
    )

    @Parameter(title: "Saved Setup")
    var setup: ArrasSavedSetupEntity?

    @Parameter(title: "Desktop Decoration")
    var decoration: ArrasFocusDecorationOption?

    /// Plain macOS summary shown in System Settings under Focus Filters.
    var summarySubtitle: String {
        switch (setup, decoration) {
        case let (selectedSetup?, selectedDecoration?):
            let decorationText = selectedDecoration == .off
                ? "Decorations off"
                : selectedDecoration.displayTitle
            return "\(selectedSetup.name) · \(decorationText)"
        case let (selectedSetup?, nil):
            return selectedSetup.name
        case let (nil, selectedDecoration?):
            return selectedDecoration == .off
                ? "Decorations off"
                : "Decoration: \(selectedDecoration.displayTitle)"
        case (nil, nil):
            return "Keep current desktop"
        }
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(
            title: "Set Arras Desktop Setup",
            subtitle: "\(summarySubtitle)"
        )
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        guard ArrasProStore.shared.hasAccess(to: .feature(.smartSetups)) else {
            return .result()
        }
        SetupAutomationController.shared.applyFocusFilter(
            setupID: setup?.id,
            decoration: decoration?.decorationKind
        )
        return .result()
    }
}
