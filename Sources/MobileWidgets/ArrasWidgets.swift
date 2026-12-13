import AppIntents
import SwiftUI
import WidgetKit

// MARK: - Bundle

@main
struct ArrasWidgets: WidgetBundle {
    var body: some Widget { ArrasPhotoWidget() }
}

/// One widget for every placement: Home Screen sizes (which StandBy also uses) and the
/// Lock Screen circle and note. Each instance shows a chosen photo, or shuffles hourly.
struct ArrasPhotoWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "ArrasPhoto", intent: ChoosePrintIntent.self, provider: PrintProvider()) { entry in
            PrintWidgetView(entry: entry)
        }
        .configurationDisplayName("Arras Photo")
        .description("A framed photo from your Arras library. Tap it to adjust the photo in Arras.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .systemExtraLarge,
                            .accessoryCircular, .accessoryRectangular])
        .contentMarginsDisabled()
    }
}

// MARK: - Configuration

struct PrintEntity: AppEntity {
    let id: UUID
    let name: String

    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Photo"
    static var defaultQuery = PrintQuery()
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
}

struct PrintQuery: EntityQuery {
    /// A photo that has been removed still resolves. Leaving it out would clear the widget's
    /// choice, which means "shuffle", and put other photos where one was picked on purpose.
    func entities(for identifiers: [UUID]) async throws -> [PrintEntity] {
        let known = Dictionary(all().map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return identifiers.map { known[$0] ?? PrintEntity(id: $0, name: "Removed Photo") }
    }

    func suggestedEntities() async throws -> [PrintEntity] { all() }

    private func all() -> [PrintEntity] {
        MobileLibraryStore.readIndex().map { PrintEntity(id: $0.id, name: $0.name) }
    }
}

struct ChoosePrintIntent: WidgetConfigurationIntent {
    static var title: LocalizedStringResource = "Choose Photo"
    static var description = IntentDescription("Pick a photo, or leave it empty to shuffle through your library every hour.")

    @Parameter(title: "Photo")
    var photo: PrintEntity?
}

/// Turning a print over is per photo and shared by every widget showing it.
struct FlipPrintIntent: AppIntent {
    static var title: LocalizedStringResource = "Turn Photo Over"
    static var isDiscoverable = false

    @Parameter(title: "Photo")
    var printID: String

    init() {}
    init(printID: UUID) { self.printID = printID.uuidString }

    func perform() async throws -> some IntentResult {
        FlipState.toggle(printID)
        return .result()
    }
}

enum FlipState {
    private static let key = "widget.flippedPrints"
    private static var defaults: UserDefaults { UserDefaults(suiteName: MobileLibraryStore.appGroup) ?? .standard }

    static func isFlipped(_ id: UUID) -> Bool {
        (defaults.stringArray(forKey: key) ?? []).contains(id.uuidString)
    }

    static func toggle(_ id: String) {
        var ids = Set(defaults.stringArray(forKey: key) ?? [])
        if ids.contains(id) { ids.remove(id) } else { ids.insert(id) }
        defaults.set(Array(ids), forKey: key)
    }
}

// MARK: - Timeline

struct PrintEntry: TimelineEntry {
    let date: Date
    let print: MobilePrint?
    var flipped = false
    var isEmptyLibrary = false
    /// The chosen photo is no longer in the library.
    var isMissingChoice = false
    /// A bundled example shown in the widget gallery before the library has photos.
    var isSample = false
    /// Shown in the widget gallery, where controls would only be clutter.
    var isPreview = false
}

/// The widget gallery shows a real framed print in every size, even before any photo is
/// added, so people can see what they are placing and pick a size.
enum SamplePrint {
    static var entry: PrintEntry {
        var print = MobilePrint(name: "Biscuit", imageFile: "", look: .instant,
                                image: UIImage(named: "StarterPetPortrait") ?? UIImage())
        print.framing = PrintFraming(square: PrintCrop(zoom: 1.35), wide: PrintCrop(y: 0.42, zoom: 1.2))
        print.location = "Home · Spring 2026"
        print.note = "Ten weeks old."
        return PrintEntry(date: .now, print: print, isSample: true)
    }
}

struct PrintProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> PrintEntry {
        SamplePrint.entry
    }

    func snapshot(for configuration: ChoosePrintIntent, in context: Context) async -> PrintEntry {
        let prints = MobileLibraryStore.readIndex()
        let chosen: MobilePrint?
        if let choice = configuration.photo {
            chosen = prints.first { $0.id == choice.id }
            if chosen == nil && !context.isPreview { return PrintEntry(date: .now, print: nil, isMissingChoice: true) }
        } else {
            chosen = prints.first
        }
        // In the gallery an empty library still previews a real print.
        if chosen == nil && context.isPreview { return SamplePrint.entry }
        var result = entry(chosen, at: .now, in: context, emptyLibrary: prints.isEmpty)
        result.isPreview = context.isPreview
        return result
    }

    func timeline(for configuration: ChoosePrintIntent, in context: Context) async -> Timeline<PrintEntry> {
        let prints = MobileLibraryStore.readIndex()
        guard !prints.isEmpty || configuration.photo != nil else {
            return Timeline(entries: [PrintEntry(date: .now, print: nil, isEmptyLibrary: true)], policy: .never)
        }
        if let choice = configuration.photo {
            // The app reloads timelines whenever the library changes, so a fixed photo never polls.
            guard let chosen = prints.first(where: { $0.id == choice.id }) else {
                return Timeline(entries: [PrintEntry(date: .now, print: nil, isMissingChoice: true)], policy: .never)
            }
            return Timeline(entries: [entry(chosen, at: .now, in: context)], policy: .never)
        }
        // Shuffle: a stable hourly rotation, so every widget on the same library agrees.
        // Every entry's photo is decoded when the timeline is delivered, and the extension
        // has roughly 30 MB, so the timeline covers three hours and each photo is decoded
        // once, at most 1200 pixels on its long side (enough for a Large widget).
        let calendar = Calendar.current
        let hour = calendar.dateInterval(of: .hour, for: .now)?.start ?? .now
        var decoded: [UUID: UIImage] = [:]
        var entries: [PrintEntry] = []
        for offset in 0..<3 {
            let date = calendar.date(byAdding: .hour, value: offset, to: hour) ?? hour
            let slot = Int(date.timeIntervalSince1970 / 3600)
            let print = prints[slot % prints.count]
            let shown = entry(print, at: offset == 0 ? .now : date, in: context,
                              maxPixel: Self.shuffleMaxPixel, reusing: decoded[print.id])
            decoded[print.id] = shown.print?.image
            entries.append(shown)
        }
        return Timeline(entries: entries, policy: .atEnd)
    }

    private static let shuffleMaxPixel = 1200

    private func entry(_ stored: MobilePrint?, at date: Date, in context: Context, emptyLibrary: Bool = false,
                       maxPixel: Int = 2048, reusing image: UIImage? = nil) -> PrintEntry {
        guard var print = stored else { return PrintEntry(date: date, print: nil, isEmptyLibrary: emptyLibrary) }
        print.image = image ?? MobileLibraryStore.image(for: print, maxPixel: min(maxPixel, pixelBudget(context, for: print)))
            ?? UIImage()
        return PrintEntry(date: date, print: print, flipped: FlipState.isFlipped(print.id))
    }

    /// Enough pixels for a sharp widget while staying inside the extension's memory limit.
    /// A zoomed crop shows a smaller part of the photo, and a cover crop of a photo whose
    /// shape differs from the widget's discards some of it, so both earn extra pixels up to
    /// 2048 on the long side (about 12 MB decoded).
    private func pixelBudget(_ context: Context, for print: MobilePrint) -> Int {
        let side = max(context.displaySize.width, context.displaySize.height)
        let zoom = print.fill ? print.framing.crop(for: context.displaySize).zoom : 1
        return max(240, min(2048, Int(side * 3 * 1.5 * zoom)))
    }
}

// MARK: - Views

struct PrintWidgetView: View {
    let entry: PrintEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        Group {
            switch family {
            case .accessoryCircular: circular
            case .accessoryRectangular: note
            default: framed
            }
        }
        .containerBackground(for: .widget) {
            if family == .accessoryCircular || family == .accessoryRectangular {
                AccessoryWidgetBackground()
            } else {
                MobileWidgetFace.background(for: entry.print, flipped: entry.flipped)
            }
        }
    }

    /// The crop this widget uses, passed to Arras so a tap opens the matching crop.
    private var shape: PrintFraming.Shape {
        family == .systemMedium || family == .systemExtraLarge ? .wide : .square
    }

    @ViewBuilder private var framed: some View {
        if let print = entry.print {
            MobileWidgetFace(photo: print, flipped: entry.flipped && print.hasBack)
                .accessibilityLabel(entry.flipped && print.hasBack ? "Back of \(print.name)" : print.name)
                .overlay {
                    // Turning over is a small button so a tap anywhere else opens the photo
                    // in Arras to configure it. On the front it sits inside the photo window,
                    // never on the frame (frame sizes are hundredths of the shorter side).
                    if print.hasBack && !entry.isSample && !entry.isPreview {
                        GeometryReader { geo in
                            let unit = min(geo.size.width, geo.size.height) / 100
                            let front = !(entry.flipped && print.hasBack)
                            let side = front ? unit * print.framePadding + 6 : 8
                            let bottom = front ? unit * (print.framePadding + print.frameBottomExtra) + 6 : 8
                            Button(intent: FlipPrintIntent(printID: print.id)) {
                                Image(systemName: "arrow.uturn.backward")
                                    .font(.system(size: 11, weight: .semibold))
                                    .frame(width: 24, height: 24)
                                    .background(.ultraThinMaterial, in: Circle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(front ? "Turn over" : "Turn to the front")
                            .padding(.trailing, side).padding(.bottom, bottom)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                        }
                    }
                }
                .widgetURL(entry.isSample ? URL(string: "arras-widget://library")
                           : URL(string: "arras-widget://edit?print=\(print.id.uuidString)&shape=\(shape.rawValue)"))
        } else {
            empty.widgetURL(URL(string: "arras-widget://library"))
        }
    }

    @ViewBuilder private var circular: some View {
        if let print = entry.print {
            CroppedPhoto(image: print.image, framing: print.framing)
                .clipShape(Circle())
                .widgetAccentable()
                .accessibilityLabel(print.name)
        } else {
            Image(systemName: "photo").font(.title2)
        }
    }

    @ViewBuilder private var note: some View {
        if let print = entry.print {
            HStack(spacing: 8) {
                CroppedPhoto(image: print.image, framing: print.framing)
                    .frame(width: 44, height: 44).clipShape(.rect(cornerRadius: 6))
                    .widgetAccentable()
                VStack(alignment: .leading, spacing: 1) {
                    Text(print.location.isEmpty ? print.name : print.location).font(.headline).lineLimit(1)
                    if !print.note.isEmpty {
                        Text(print.note).font(.caption).lineLimit(2)
                    }
                }
                Spacer(minLength: 0)
            }
            .accessibilityElement(children: .combine)
        } else {
            Text(entry.isMissingChoice ? "Photo removed. Edit this widget to choose another." : "Add photos in Arras")
                .font(.caption)
        }
    }

    private var empty: some View {
        VStack(spacing: 6) {
            Image(systemName: "photo.badge.plus").font(.title2).foregroundStyle(.secondary)
            Text(entry.isMissingChoice ? "Photo removed. Edit this widget to choose another."
                 : entry.isEmptyLibrary ? "Add photos in Arras" : " ").font(.caption).foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding()
    }
}
