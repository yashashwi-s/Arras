import Foundation

/// The bounded set of actions available to a widget's double-click gesture.
///
/// Desktop widgets are intentionally not an arbitrary action host. Keeping this enum small
/// makes the interaction predictable and lets old layouts decode safely if a future action is
/// added later.
enum WidgetClickAction: String, Codable, CaseIterable, Identifiable, Hashable {
    case advance
    case quickLook
    case revealStoredMedia
    case copyPath
    #if ARRAS_APP_STORE
    /// Flips the frame to its back (and front again). The default for new still photos in
    /// the App Store edition; the direct edition decodes "flip" as `.advance`.
    case flip
    #endif

    var id: String { rawValue }

    /// The double-click action for a newly added widget. Videos keep the historical action
    /// because flipping would hide playback behind paper.
    static func newWidgetDefault(isVideo: Bool) -> WidgetClickAction {
        #if ARRAS_APP_STORE
        return isVideo ? .advance : .flip
        #else
        return .advance
        #endif
    }

    var displayName: String {
        switch self {
        case .advance: return "Advance"
        case .quickLook: return "Quick Look"
        case .revealStoredMedia: return "Reveal Stored Media"
        case .copyPath: return "Copy Path"
        #if ARRAS_APP_STORE
        case .flip: return "Flip Over"
        #endif
        }
    }

    init?(persistedValue: String) {
        switch persistedValue {
        case "advance", "next", "nextImage": self = .advance
        case "quickLook", "quick-look", "preview": self = .quickLook
        case "revealStoredMedia", "reveal", "revealInFinder": self = .revealStoredMedia
        case "copyPath", "copy": self = .copyPath
        #if ARRAS_APP_STORE
        case "flip": self = .flip
        #endif
        default: return nil
        }
    }

    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = Self(persistedValue: raw) ?? .advance
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

}
