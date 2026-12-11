import AppKit
import ImageIO
import SwiftUI

// MARK: - Per-Item Validation & Import Results

struct EditionMigrationItemFailure: Identifiable, Equatable, Sendable {
    let id: UUID
    let itemName: String
    let reason: String

    init(id: UUID = UUID(), itemName: String, reason: String) {
        self.id = id; self.itemName = itemName; self.reason = reason
    }
}

enum EditionMigrationImportResult: Equatable, Sendable {
    /// `skipped` lists items that could not be read and were left in the previous library.
    case succeeded(summary: EditionLibrarySummary, skipped: [EditionMigrationItemFailure])
    case failed(headline: String, failures: [EditionMigrationItemFailure])
}

// MARK: - Validated Edition Migration Importer

/// Validates every widget, collage, slideshow, saved setup, media file, and custom font,
/// then delegates atomic staging and commit to `SandboxLibraryImport`. Unreadable items are
/// skipped and reported rather than blocking the rest; a library that cannot be read at all,
/// or has nothing readable, leaves the destination untouched and never broadcasts completion.
enum EditionMigrationImporter {
    struct ValidationReport: Equatable, Sendable {
        /// Counts only what will be copied.
        let summary: EditionLibrarySummary
        let skipped: [EditionMigrationItemFailure]
        let excludedIDs: Set<UUID>
    }

    enum ValidationOutcome: Equatable, Sendable {
        case valid(ValidationReport)
        case invalid([EditionMigrationItemFailure])
    }

    private struct FailureList: Error, Sendable { let failures: [EditionMigrationItemFailure] }
    private typealias PreparedResult = Result<(staging: URL, report: ValidationReport), FailureList>

    static func validateLibrary(at sourceDirectory: URL) -> ValidationOutcome {
        EditionMigrationCoordinator.withSecurityScopedAccess(to: sourceDirectory) { validateLibraryUnlocked(at: sourceDirectory) }
    }

    static func importLibrary(
        from sourceDirectory: URL, to destinationDirectory: URL,
        stagingParent: URL? = nil, broadcastCompletion: ((Int, Int) -> Void)? = nil
    ) -> EditionMigrationImportResult {
        if let blocked = preflightError(from: sourceDirectory, to: destinationDirectory, canImport: SandboxLibraryImport.destinationIsEmpty(destinationDirectory)) {
            return blocked
        }
        let prepared = validateAndPrepare(from: sourceDirectory, stagingParent: stagingParent ?? destinationDirectory.deletingLastPathComponent())
        return commitStaged(prepared, to: destinationDirectory) { broadcastCompletion?($0.summary.totalItems, $0.skipped.count) }
    }

    @MainActor
    static func importLibrary(
        from sourceDirectory: URL, into manager: PhotoManager,
        broadcastCompletion: ((Int, Int) -> Void)? = nil
    ) async -> EditionMigrationImportResult {
        let broadcastCompletion = broadcastCompletion ?? { total, skipped in
            EditionMigrationCoordinator.broadcastMigrationCompleted(
                totalItems: total, skippedItems: skipped, sourcePath: sourceDirectory.path
            )
        }
        let destination = manager.storageDir
        if let blocked = preflightError(from: sourceDirectory, to: destination, canImport: manager.canImportExistingLibrary) {
            return blocked
        }

        let generation = manager.desktopGeneration
        let stagingParent = destination.deletingLastPathComponent()
        manager.beginMediaImport()
        defer { manager.endMediaImport() }

        let prepared = await Task.detached(priority: .userInitiated) {
            validateAndPrepare(from: sourceDirectory, stagingParent: stagingParent)
        }.value

        return commitStaged(prepared, to: destination, preCommit: {
            guard !Task.isCancelled, manager.desktopGeneration == generation, manager.photos.isEmpty,
                  SandboxLibraryImport.destinationIsEmpty(destination) else {
                return failure("Current desktop", SandboxLibraryImport.ImportError.changedDesktop.localizedDescription)
            }
            return nil
        }, afterCommit: { report in
            manager.loadSaved()
            manager.removedWidgetCount = (try? DesktopSetupLibrary.read(in: destination).removed?.photos.count) ?? 0
            manager.installLiveFolderWatchers()
            broadcastCompletion(report.summary.totalItems, report.skipped.count)
        })
    }

    // MARK: - Adding to a Non-Empty Desktop

    enum MergePackageResult: Sendable {
        case ready(archive: URL, summary: EditionLibrarySummary, skipped: [EditionMigrationItemFailure])
        case failed(headline: String, failures: [EditionMigrationItemFailure])
    }

    /// A desktop that already has widgets is never overwritten by a folder copy. Instead the
    /// selected library is validated exactly as for an empty import, then packed into a
    /// temporary `.arras` archive so the user picks widgets in the Import Backup merge flow.
    static func packageLibraryForMerge(
        from sourceDirectory: URL, temporaryParent: URL = FileManager.default.temporaryDirectory, version: String
    ) -> MergePackageResult {
        let container = temporaryParent.appendingPathComponent("ArrasLibraryMerge-" + UUID().uuidString, isDirectory: true)
        switch validateAndPrepare(from: sourceDirectory, stagingParent: temporaryParent) {
        case .failure(let error):
            return .failed(headline: MigrationOfferPolicy.importFailureHeadline, failures: error.failures)
        case .success(let staged):
            defer { try? FileManager.default.removeItem(at: staged.staging) }
            do {
                let data = try Data(contentsOf: staged.staging.appendingPathComponent("photos.json"))
                let items = try JSONDecoder().decode([PhotoItem].self, from: data)
                try FileManager.default.createDirectory(at: container, withIntermediateDirectories: true)
                let archive = container.appendingPathComponent("Previous Arras Library.arras")
                _ = try PhotoManager.writeLibraryArchive(items: items, storageDirectory: staged.staging,
                                                         to: archive, version: version)
                return .ready(archive: archive, summary: staged.report.summary, skipped: staged.report.skipped)
            } catch {
                try? FileManager.default.removeItem(at: container)
                return .failed(headline: MigrationOfferPolicy.importFailureHeadline,
                               failures: [EditionMigrationItemFailure(itemName: "Library transfer", reason: error.localizedDescription)])
            }
        }
    }

    // MARK: - Validation & Commit Internals

    private static func canonicalURL(_ url: URL) -> URL { url.resolvingSymlinksInPath().standardizedFileURL }

    private static func failure(_ itemName: String, _ reason: String) -> EditionMigrationImportResult {
        .failed(headline: MigrationOfferPolicy.importFailureHeadline, failures: [EditionMigrationItemFailure(itemName: itemName, reason: reason)])
    }

    private static func preflightError(from source: URL, to destination: URL, canImport: Bool) -> EditionMigrationImportResult? {
        guard canImport else { return failure("Current library", SandboxLibraryImport.ImportError.destinationNotEmpty.localizedDescription) }
        guard canonicalURL(source) != canonicalURL(destination) else { return failure("Selected folder", SandboxLibraryImport.ImportError.invalidLibrary.localizedDescription) }
        return nil
    }

    private static func commitStaged(
        _ prepared: PreparedResult, to destination: URL,
        preCommit: () -> EditionMigrationImportResult? = { nil },
        afterCommit: (ValidationReport) -> Void
    ) -> EditionMigrationImportResult {
        switch prepared {
        case .failure(let error):
            return .failed(headline: MigrationOfferPolicy.importFailureHeadline, failures: error.failures)
        case .success(let staged):
            defer { try? FileManager.default.removeItem(at: staged.staging) }
            if let blocked = preCommit() { return blocked }
            do {
                try SandboxLibraryImport.commit(staged.staging, to: destination)
                afterCommit(staged.report)
                return .succeeded(summary: staged.report.summary, skipped: staged.report.skipped)
            } catch {
                return failure("Library transfer", error.localizedDescription)
            }
        }
    }

    private static func validateAndPrepare(from sourceDirectory: URL, stagingParent: URL) -> PreparedResult {
        EditionMigrationCoordinator.withSecurityScopedAccess(to: sourceDirectory) {
            switch validateLibraryUnlocked(at: sourceDirectory) {
            case .invalid(let failures):
                return .failure(FailureList(failures: failures))
            case .valid(let report):
                do {
                    let staging = try SandboxLibraryImport.prepare(from: sourceDirectory, stagingParent: stagingParent, excluding: report.excludedIDs)
                    return .success((staging, report))
                } catch {
                    return .failure(FailureList(failures: [EditionMigrationItemFailure(itemName: "Library transfer", reason: error.localizedDescription)]))
                }
            }
        }
    }

    private static func validateLibraryUnlocked(at sourceDirectory: URL) -> ValidationOutcome {
        let canonical = canonicalURL(sourceDirectory)
        guard let manifestURL = EditionMigrationCoordinator.safeRegularFile("photos.json", in: canonical) else {
            return .invalid([EditionMigrationItemFailure(itemName: "Library manifest (photos.json)", reason: "Missing or unreadable photos.json in the selected folder.")])
        }
        guard let manifestData = try? Data(contentsOf: manifestURL),
              let items = try? JSONDecoder().decode([PhotoItem].self, from: manifestData),
              Set(items.map(\.id)).count == items.count else {
            return .invalid([EditionMigrationItemFailure(itemName: "Library manifest (photos.json)", reason: "Could not decode the saved widget list.")])
        }

        var setups = DesktopSetupLibrary()
        if FileManager.default.fileExists(atPath: canonical.appendingPathComponent("setups.json").path) {
            if EditionMigrationCoordinator.safeRegularFile("setups.json", in: canonical) == nil {
                return .invalid([EditionMigrationItemFailure(itemName: "Saved Setups (setups.json)", reason: "Saved setups file is an unsupported link or unreadable.")])
            } else if let decoded = try? DesktopSetupLibrary.read(in: canonical, desktopData: manifestData) {
                setups = decoded
            } else {
                return .invalid([EditionMigrationItemFailure(itemName: "Saved Setups (setups.json)", reason: "Could not read saved setups.")])
            }
        }

        var skipped: [EditionMigrationItemFailure] = []
        var excluded = Set<UUID>()
        func validateList(_ list: [PhotoItem], suffix: String) {
            for (index, item) in list.enumerated() where !item.isRetiredCompositionContainer && !excluded.contains(item.id) {
                if let reason = validateItemFiles(item, in: canonical) {
                    excluded.insert(item.id)
                    skipped.append(EditionMigrationItemFailure(itemName: "\(displayName(for: item, index: index))\(suffix)", reason: reason))
                }
            }
        }
        validateList(items, suffix: "")
        validateList(setups.retainedPhotos, suffix: " (Saved Setup)")

        let allExcluded = SandboxLibraryImport.expandedExclusion(excluded, in: items + setups.retainedPhotos)
        let kept = items.filter { !allExcluded.contains($0.id) }
        let summary = EditionMigrationCoordinator.summarize(items: kept)
        // Copying an empty desktop would only look like success, so a library whose every
        // widget is unreadable reports those failures instead.
        if summary.totalItems == 0, !skipped.isEmpty { return .invalid(skipped) }
        return .valid(ValidationReport(summary: summary, skipped: skipped, excludedIDs: excluded))
    }

    private static func validateItemFiles(_ item: PhotoItem, in canonicalSource: URL) -> String? {
        var problems: [String] = []
        var seenMedia = Set<String>()

        for name in PhotoManager.managedFilenames(in: item) where seenMedia.insert(name).inserted {
            guard PhotoManager.isManagedMediaFilename(name) else { problems.append("Invalid media filename (\(name))"); continue }
            guard let fileURL = EditionMigrationCoordinator.safeRegularFile(name, in: canonicalSource) else {
                let exists = FileManager.default.fileExists(atPath: canonicalSource.appendingPathComponent(name).path)
                problems.append(exists ? "Unsupported link or folder (\(name))" : "Missing media file (\(name))"); continue
            }
            if VideoMediaSupport.isSupportedVideoURL(fileURL) {
                if !VideoMediaSupport.isPlayableVideo(at: fileURL) { problems.append("Unreadable video (\(name))") }
            } else if !isReadableImage(at: fileURL) {
                problems.append("Unreadable image (\(name))")
            }
        }

        let fontNames = Set(item.desktopCollage?.fontFileNames ?? [])
        if !fontNames.isEmpty {
            let fontDir = CollageFontLibrary.directory(in: canonicalSource)
            let fontDirSafe = fontDir.resolvingSymlinksInPath().deletingLastPathComponent() == canonicalSource
            for fontName in fontNames.sorted() {
                guard fontDirSafe, CollageFontLibrary.isManagedFilename(fontName),
                      let fontURL = EditionMigrationCoordinator.safeRegularFile(fontName, in: fontDir),
                      !CollageFontLibrary.names(at: fontURL).isEmpty else {
                    problems.append("Missing or unreadable font (\(fontName))"); continue
                }
            }
        }
        return problems.isEmpty ? nil : problems.joined(separator: "; ")
    }

    private static func isReadableImage(at url: URL) -> Bool {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), CGImageSourceGetCount(source) > 0 else { return false }
        let opts = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 128] as CFDictionary
        return CGImageSourceCreateThumbnailAtIndex(source, 0, opts) != nil
    }

    private static func displayName(for item: PhotoItem, index: Int) -> String {
        let candidates = [item.customName, item.desktopCollage?.caption, item.liveFolderSource?.displayName, item.photosLibrarySource?.displayName]
        if let name = candidates.compactMap({ $0?.trimmingCharacters(in: .whitespacesAndNewlines) }).first(where: { !$0.isEmpty }) { return name }
        if !item.filename.isEmpty { return item.filename }
        if let firstSlide = item.spaceImageFilenames.first, !firstSlide.isEmpty { return firstSlide }
        if item.desktopCollage != nil { return "Collage \(index + 1)" }
        return item.spaceImageFilenames.isEmpty ? "Widget \(index + 1)" : "Slideshow \(index + 1)"
    }
}

// MARK: - Edition Migration Sheet

struct EditionMigrationSheet: View {
    @ObservedObject var manager: PhotoManager
    var initialSourceDirectory: URL? = nil
    var openedFromHandoff: Bool = false
    var onMenuUpdate: (() -> Void)? = nil
    var onDismiss: (() -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var step: Step = .locate
    @State private var locateError: String?
    @State private var reconnectedIDs: Set<UUID> = []
    @State private var reconnectingID: UUID?
    @State private var reconnectErrors: [UUID: String] = [:]
    @State private var isPackagingMerge = false

    private enum Step: Equatable {
        case locate
        case confirm(sourceURL: URL, summary: EditionLibrarySummary)
        case importing(summary: EditionLibrarySummary)
        case failed(headline: String, failures: [EditionMigrationItemFailure])
        case completed(summary: EditionLibrarySummary, skipped: [EditionMigrationItemFailure])
    }

    private var isAlreadyOccupied: Bool { if case .locate = step { return !manager.canImportExistingLibrary }; return false }

    var body: some View {
        VStack(spacing: 0) {
            contentView.frame(maxWidth: .infinity, alignment: .leading).padding(20)
            Divider()
            footerView.padding(.horizontal, 20).padding(.vertical, 14)
        }
        .frame(width: 480)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: step)
        .onAppear(perform: configureInitialStep)
        .accessibilityIdentifier("edition-migration-sheet")
    }

    // MARK: - Step Content

    @ViewBuilder
    private var contentView: some View {
        if isAlreadyOccupied {
            appIconHeader("Add Your Previous Arras Widgets") {
                Text(initialSourceDirectory != nil
                    ? "Your previous Arras sent over its library. This desktop already has widgets, so nothing here will be replaced: next, pick which widgets to add alongside the ones you have."
                    : "This desktop already has widgets, so nothing here will be replaced. Choose your previous library folder, then pick which widgets to add alongside the ones you have.")
                    .font(.body).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
                if initialSourceDirectory == nil { libraryPathHint }
                caption("Saved setups stay in the previous app. Export them there as .arras backups to bring them over too.")
                if isPackagingMerge {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        caption("Checking the library…")
                    }
                }
                if let locateError {
                    Label(locateError, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("edition-migration-locate-error")
                }
            }
        } else {
            switch step {
            case .locate: locateView
            case .confirm(_, let summary): confirmView(summary: summary)
            case .importing(let summary):
                HStack(spacing: 16) {
                    ProgressView().controlSize(.regular)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Bringing over \(summary.totalItems) \(summary.totalItems == 1 ? "item" : "items")…")
                            .font(.headline).accessibilityAddTraits(.isHeader)
                        caption("Validating images, videos, collages, and fonts before placing them on your desktop.")
                    }
                }
                .padding(.vertical, 12)
            case .failed(let headline, let failures):
                scrollableSection(
                    symbol: "exclamationmark.triangle.fill", tint: .orange,
                    title: headline, titleID: "edition-migration-failure-headline",
                    subtitle: "Open your previous Arras to check these, or export an .arras backup there and import it here instead.",
                    maxHeight: 220, listID: "edition-migration-failure-list"
                ) {
                    ForEach(failures) { failureRow($0) }
                }
            case .completed(let summary, let skipped):
                completedView(summary: summary, skipped: skipped)
            }
        }
    }

    private var locateView: some View {
        appIconHeader("Bring Over Your Previous Arras") {
            Text("If your previous Arras is version 2.6, open it and choose Move to App Store… from its menu. It sends your widgets here by itself.")
                .font(.body).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("edition-migration-handoff-hint")
            Text("With an older version, click Choose Library Folder… The panel opens on the right folder, so just click Continue. Your previous library is never changed.")
                .font(.body).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
            libraryPathHint
            if let locateError {
                Label(locateError, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("edition-migration-locate-error")
            }
        }
    }

    private var libraryPathHint: some View {
        Text("~/Library/Application Support/PhotoWidget")
            .font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
            .padding(.horizontal, 10).padding(.vertical, 6).settingsSectionSurface()
    }

    private func confirmView(summary: EditionLibrarySummary) -> some View {
        appIconHeader(openedFromHandoff ? "Your Widgets Are Ready to Move" : "Confirm Library Import") {
            Text(summary.migrationPrompt)
                .font(.body).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("edition-migration-summary-prompt")
            caption("Your original library stays untouched. Saved setups and custom fonts come over too.")
            if summary.needsReconnection {
                let count = summary.reconnectableSources.count
                caption("\(count) linked \(count == 1 ? "source" : "sources") will keep their current snapshots and can be reconnected right after import.")
            }
        }
    }

    @ViewBuilder
    private func completedView(summary: EditionLibrarySummary, skipped: [EditionMigrationItemFailure]) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            if summary.needsReconnection {
                scrollableSection(
                    symbol: "checkmark.circle.fill", tint: .green, title: "Reconnect Linked Sources",
                    subtitle: "Your widgets are now on your desktop. Grant access again to any linked Finder folders or Photos albums below to keep them syncing.",
                    maxHeight: skipped.isEmpty ? 240 : 150, listID: "edition-migration-reconnect-list"
                ) {
                    ForEach(summary.reconnectableSources) { reconnectRow(for: $0) }
                }
            } else {
                let count = summary.totalItems
                HStack(alignment: .top, spacing: 16) {
                    Image(systemName: "checkmark.circle.fill").font(.system(size: 32)).foregroundStyle(.green).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Your Widgets Are Ready").font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
                        Text(count > 1
                            ? "\(skipped.isEmpty ? "All " : "")\(count) items have moved over to Arras from the App Store."
                            : count == 1 ? "Your widget has moved over to Arras from the App Store."
                            : "Your library has moved over to Arras from the App Store.")
                            .font(.body).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("edition-migration-completed-message")
                    }
                }
                .padding(.vertical, 8)
            }
            if !skipped.isEmpty {
                scrollableSection(
                    symbol: "exclamationmark.triangle.fill", tint: .orange,
                    title: MigrationOfferPolicy.skippedItemsSummary(count: skipped.count),
                    titleID: "edition-migration-skipped-headline",
                    subtitle: "Their photos may be missing or damaged. Keep your previous Arras if you still need them.",
                    maxHeight: 150, listID: "edition-migration-skipped-list"
                ) {
                    ForEach(skipped) { failureRow($0) }
                }
            }
        }
    }

    private func failureRow(_ failure: EditionMigrationItemFailure) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(failure.itemName).font(.subheadline.weight(.medium))
            caption(failure.reason)
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(10).settingsSectionSurface()
    }

    private func reconnectRow(for source: ReconnectableSource) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Image(systemName: source.kind == .folder ? "folder" : "photo.on.rectangle.angled")
                    .foregroundStyle(.secondary).frame(width: 18).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(source.name).font(.subheadline.weight(.medium)).lineLimit(1)
                    Text(source.detail).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength: 8)
                if reconnectedIDs.contains(source.id) {
                    Label("Reconnected", systemImage: "checkmark.circle.fill").font(.caption.weight(.medium)).foregroundStyle(.green)
                } else if reconnectingID == source.id {
                    ProgressView().controlSize(.small)
                } else {
                    Button("Reconnect") { reconnect(source) }
                        .controlSize(.small).disabled(reconnectingID != nil)
                        .accessibilityLabel("Reconnect \(source.name)")
                        .accessibilityHint(source.kind == .folder
                            ? "Choose the folder to grant sandbox access for syncing."
                            : "Grant Photos access and reconnect this album.")
                }
            }
            if let error = reconnectErrors[source.id] {
                Text(error).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(10).settingsSectionSurface()
    }

    // MARK: - Shared View Builders & Footer

    private func caption(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    private func appIconHeader<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(alignment: .top, spacing: 16) {
            Image(nsImage: NSApp.applicationIconImage).resizable().interpolation(.high).frame(width: 52, height: 52).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 10) {
                Text(title).font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
                content()
            }
        }
    }

    private func scrollableSection<Rows: View>(
        symbol: String, tint: Color, title: String, titleID: String? = nil,
        subtitle: String, maxHeight: CGFloat, listID: String, @ViewBuilder rows: () -> Rows
    ) -> some View {
        let heading = Text(title).font(.title3.weight(.semibold)).fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: symbol).font(.title2).foregroundStyle(tint).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    if let titleID { heading.accessibilityIdentifier(titleID) } else { heading }
                    caption(subtitle)
                }
            }
            ScrollView { VStack(alignment: .leading, spacing: 8) { rows() } }
                .frame(maxHeight: maxHeight).accessibilityIdentifier(listID)
        }
    }

    private var footerView: some View {
        HStack(spacing: 10) {
            if case .confirm = step, !isAlreadyOccupied {
                Button("Choose Different Folder…", action: chooseLibraryFolder).buttonStyle(.link).controlSize(.small)
            }
            Spacer()
            if isAlreadyOccupied {
                Button("Cancel", action: finishAndDismiss).keyboardShortcut(.cancelAction)
                if let initialSourceDirectory {
                    Button("Choose Widgets…") { addLibrary(from: initialSourceDirectory) }
                        .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                        .disabled(isPackagingMerge)
                        .accessibilityIdentifier("edition-migration-add-handoff-button")
                } else {
                    Button("Choose Library Folder…", action: chooseLibraryFolderToAdd)
                        .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                        .disabled(isPackagingMerge)
                        .accessibilityIdentifier("edition-migration-add-folder-button")
                }
            } else {
                switch step {
                case .locate:
                    startEmptyButton
                    Button("Choose Library Folder…", action: chooseLibraryFolder)
                        .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                        .accessibilityIdentifier("edition-migration-choose-folder-button")
                case .confirm(let sourceURL, let summary):
                    startEmptyButton
                    Button("Bring them over") { beginImport(from: sourceURL, summary: summary) }
                        .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                        .accessibilityIdentifier("edition-migration-bring-over-button")
                case .importing:
                    Button("Done") {}.disabled(true)
                case .failed, .completed:
                    Button("Done", action: finishAndDismiss)
                        .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                        .disabled(reconnectingID != nil)
                        .accessibilityIdentifier("edition-migration-done-button")
                }
            }
        }
    }

    private var startEmptyButton: some View {
        Button("Start empty") { EditionMigrationCoordinator.markFirstLaunchMigrationDismissed(); finishAndDismiss() }
            .keyboardShortcut(.cancelAction)
            .accessibilityIdentifier("edition-migration-start-empty-button")
    }

    // MARK: - Actions

    private func configureInitialStep() {
        guard case .locate = step, let initialSourceDirectory else { return }
        if let summary = EditionMigrationCoordinator.inspectLibrary(at: initialSourceDirectory) {
            step = .confirm(sourceURL: initialSourceDirectory, summary: summary)
        } else {
            locateError = "The folder your previous Arras sent isn't a readable library. Choose it yourself with Choose Library Folder…"
        }
    }

    private func chooseDirectory(prompt: String, message: String, directoryURL: URL?) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false; panel.canChooseDirectories = true; panel.allowsMultipleSelection = false
        panel.prompt = prompt; panel.message = message; panel.directoryURL = directoryURL
        NSApp.activate(ignoringOtherApps: true)
        return panel.runModal() == .OK ? panel.url : nil
    }

    private func chooseLibraryFolder() {
        guard let url = chooseDirectory(
            prompt: "Continue", message: "Choose the PhotoWidget folder in ~/Library/Application Support.",
            directoryURL: EditionMigrationCoordinator.directLibraryHintURL()
        ) else { return }
        if let summary = EditionMigrationCoordinator.inspectLibrary(at: url) {
            locateError = nil; step = .confirm(sourceURL: url, summary: summary)
        } else {
            locateError = "That folder isn't an Arras library. Choose the PhotoWidget folder in Library › Application Support."
        }
    }

    private func chooseLibraryFolderToAdd() {
        guard let url = chooseDirectory(
            prompt: "Continue", message: "Choose the PhotoWidget folder in ~/Library/Application Support.",
            directoryURL: EditionMigrationCoordinator.directLibraryHintURL()
        ) else { return }
        addLibrary(from: url)
    }

    private func addLibrary(from url: URL) {
        guard EditionMigrationCoordinator.inspectLibrary(at: url) != nil else {
            locateError = "That folder isn't an Arras library. Choose the PhotoWidget folder in Library › Application Support."
            return
        }
        locateError = nil
        isPackagingMerge = true
        EditionMigrationPresenter.importInProgress = true
        let version = Constants.version
        Task { @MainActor in
            manager.beginMediaImport()
            let result = await Task.detached(priority: .userInitiated) {
                EditionMigrationImporter.packageLibraryForMerge(from: url, version: version)
            }.value
            manager.endMediaImport()
            isPackagingMerge = false
            EditionMigrationPresenter.importInProgress = false
            switch result {
            case .ready(let archive, _, let skipped):
                finishAndDismiss()
                if !skipped.isEmpty { Self.showSkippedAlert(skipped) }
                LayoutArchiveImportFlow.present(url: archive, manager: manager, onMenuUpdate: onMenuUpdate,
                                                removeArchiveWhenDone: true)
            case .failed(let headline, let failures):
                locateError = ([headline] + failures.prefix(3).map { "\($0.itemName): \($0.reason)" }).joined(separator: "\n")
            }
        }
    }

    private static func showSkippedAlert(_ skipped: [EditionMigrationItemFailure]) {
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = MigrationOfferPolicy.skippedItemsSummary(count: skipped.count)
        let names = skipped.prefix(6).map(\.itemName).joined(separator: ", ")
        alert.informativeText = skipped.count > 6 ? "\(names), and \(skipped.count - 6) more." : names
        alert.addButton(withTitle: "Continue")
        alert.runModal()
    }

    private func beginImport(from sourceURL: URL, summary: EditionLibrarySummary) {
        step = .importing(summary: summary)
        EditionMigrationPresenter.importInProgress = true
        Task { @MainActor in
            defer { EditionMigrationPresenter.importInProgress = false }
            switch await EditionMigrationImporter.importLibrary(from: sourceURL, into: manager) {
            case .succeeded(let imported, let skipped): onMenuUpdate?(); step = .completed(summary: imported, skipped: skipped)
            case .failed(let headline, let failures): step = .failed(headline: headline, failures: failures)
            }
        }
    }

    private func photo(for id: UUID) -> PhotoItem? { manager.photos.first { $0.id == id } }

    @discardableResult
    private func recordReconnectedIfSynced(_ id: UUID, needsRelink: Bool?, hasFailures: Bool = false) -> Bool {
        guard !hasFailures, needsRelink == false else { return false }
        reconnectedIDs.insert(id); reconnectErrors[id] = nil
        return true
    }

    private func reconnect(_ source: ReconnectableSource) {
        reconnectErrors[source.id] = nil
        switch source.kind {
        case .folder:
            let dir = source.detail.hasPrefix("/") ? URL(fileURLWithPath: source.detail, isDirectory: true) : nil
            guard let folderURL = chooseDirectory(prompt: "Reconnect", message: "Choose the folder for “\(source.name)”.", directoryURL: dir) else { return }
            reconnectingID = source.id
            Task { @MainActor in
                defer { reconnectingID = nil }
                let result = await manager.relinkLiveFolder(source.id, to: folderURL)
                onMenuUpdate?()
                if !recordReconnectedIfSynced(source.id, needsRelink: photo(for: source.id)?.liveFolderSource?.status.needsRelink, hasFailures: result.hasFailures) {
                    reconnectErrors[source.id] = result.failed.first?.reason ?? "Could not reconnect this folder. Try selecting it again."
                }
            }
        case .photosAlbum:
            reconnectingID = source.id
            Task { @MainActor in
                let status = await PhotosLibraryAuthorization.requestIfNeeded(allowPrompt: true)
                guard PhotosLibraryAuthorization.isUsable(status) else {
                    reconnectingID = nil
                    PhotosPermissionRecovery.present(for: status)
                    reconnectErrors[source.id] = "Allow Photos access in Privacy & Security, then click Reconnect again."
                    return
                }
                if let existingID = photo(for: source.id)?.photosLibrarySource?.localIdentifier, !existingID.isEmpty {
                    let result = await manager.refreshPhotosLibraryCollection(source.id, offerPermissionRecovery: false)
                    onMenuUpdate?()
                    if recordReconnectedIfSynced(source.id, needsRelink: photo(for: source.id)?.photosLibrarySource?.status.needsRelink, hasFailures: result.hasFailures) {
                        reconnectingID = nil; return
                    }
                }
                reconnectingID = nil
                PhotosLibraryCollectionPicker.present(manager: manager, existingWidgetID: source.id) {
                    onMenuUpdate?()
                    recordReconnectedIfSynced(source.id, needsRelink: photo(for: source.id)?.photosLibrarySource?.status.needsRelink)
                }
            }
        }
    }

    private func finishAndDismiss() { onDismiss?(); dismiss() }
}

// MARK: - AppKit Sheet & Window Presenter

@MainActor
enum EditionMigrationPresenter {
    private static let modal = MigrationModalPresenter()
    /// While a copy or merge package is being prepared, a late handoff must not replace the
    /// sheet that owns it; the visible sheet is brought forward instead.
    static var importInProgress = false

    /// `sourceDirectory` is a library folder handed over by the Direct edition. It replaces a
    /// visible locate sheet (for example the first-launch offer) so the person lands on the
    /// confirmation step rather than an Open panel.
    static func present(manager: PhotoManager, parentWindow: NSWindow? = nil, sourceDirectory: URL? = nil,
                        onMenuUpdate: (() -> Void)? = nil) {
        let handoff = sourceDirectory != nil
        modal.present(title: "Bring Over Your Previous Arras", parentWindow: parentWindow,
                      deduplicate: !handoff || importInProgress) {
            EditionMigrationSheet(
                manager: manager, initialSourceDirectory: sourceDirectory, openedFromHandoff: handoff,
                onMenuUpdate: onMenuUpdate, onDismiss: dismissCurrent
            )
        }
    }

    static func dismissCurrent() { modal.dismissCurrent() }
}
