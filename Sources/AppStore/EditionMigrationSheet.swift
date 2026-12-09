import AppKit
import ImageIO
import SwiftUI

// MARK: - Per-Item Validation & Import Results

struct EditionMigrationItemFailure: Identifiable, Equatable, Sendable {
    let id: UUID
    let itemName: String
    let reason: String

    init(id: UUID = UUID(), itemName: String, reason: String) {
        self.id = id
        self.itemName = itemName
        self.reason = reason
    }
}

enum EditionMigrationImportResult: Equatable, Sendable {
    case succeeded(summary: EditionLibrarySummary)
    case failed(headline: String, failures: [EditionMigrationItemFailure])
}

// MARK: - Validated Edition Migration Importer

/// Validates every widget, collage, slideshow, saved setup, media file, and custom font
/// before delegating atomic staging and commit to `SandboxLibraryImport`.
/// If any item fails validation, reports every failing item by name, leaves the destination
/// untouched, and never broadcasts completion to the Direct edition.
enum EditionMigrationImporter {
    enum ValidationOutcome: Equatable, Sendable {
        case valid(EditionLibrarySummary)
        case invalid([EditionMigrationItemFailure])
    }

    /// Validates all items and referenced files in `sourceDirectory` without modifying any files.
    static func validateLibrary(at sourceDirectory: URL) -> ValidationOutcome {
        let access = sourceDirectory.startAccessingSecurityScopedResource()
        defer {
            if access {
                sourceDirectory.stopAccessingSecurityScopedResource()
            }
        }
        return validateLibraryUnlocked(at: sourceDirectory)
    }

    /// Directory-level validated import used by both the app flow and unit tests.
    /// Broadcasts completion ONLY after 100% of items are validated and atomically committed.
    static func importLibrary(
        from sourceDirectory: URL,
        to destinationDirectory: URL,
        stagingParent: URL? = nil,
        broadcastCompletion: ((Int) -> Void)? = nil
    ) -> EditionMigrationImportResult {
        guard SandboxLibraryImport.destinationIsEmpty(destinationDirectory) else {
            return .failed(
                headline: MigrationOfferPolicy.partialFailureHeadline,
                failures: [
                    EditionMigrationItemFailure(
                        itemName: "Current library",
                        reason: SandboxLibraryImport.ImportError.destinationNotEmpty.localizedDescription
                    )
                ]
            )
        }

        guard sourceDirectory.resolvingSymlinksInPath().standardizedFileURL
            != destinationDirectory.resolvingSymlinksInPath().standardizedFileURL else {
            return .failed(
                headline: MigrationOfferPolicy.partialFailureHeadline,
                failures: [
                    EditionMigrationItemFailure(
                        itemName: "Selected folder",
                        reason: SandboxLibraryImport.ImportError.invalidLibrary.localizedDescription
                    )
                ]
            )
        }

        let access = sourceDirectory.startAccessingSecurityScopedResource()
        defer {
            if access {
                sourceDirectory.stopAccessingSecurityScopedResource()
            }
        }

        switch validateLibraryUnlocked(at: sourceDirectory) {
        case .invalid(let failures):
            return .failed(headline: MigrationOfferPolicy.partialFailureHeadline, failures: failures)

        case .valid(let summary):
            let resolvedStagingParent = stagingParent ?? destinationDirectory.deletingLastPathComponent()
            do {
                let staging = try SandboxLibraryImport.prepare(
                    from: sourceDirectory,
                    stagingParent: resolvedStagingParent
                )
                defer { try? FileManager.default.removeItem(at: staging) }
                try SandboxLibraryImport.commit(staging, to: destinationDirectory)
                broadcastCompletion?(summary.totalItems)
                return .succeeded(summary: summary)
            } catch {
                return .failed(
                    headline: MigrationOfferPolicy.partialFailureHeadline,
                    failures: [
                        EditionMigrationItemFailure(
                            itemName: "Library transfer",
                            reason: error.localizedDescription
                        )
                    ]
                )
            }
        }
    }

    /// Main-actor import flow bound to `PhotoManager`, keeping file I/O off the main thread
    /// and checking the desktop generation guard before atomic commit.
    @MainActor
    static func importLibrary(
        from sourceDirectory: URL,
        into manager: PhotoManager,
        broadcastCompletion: @escaping (Int) -> Void = {
            EditionMigrationCoordinator.broadcastMigrationCompleted(totalItems: $0)
        }
    ) async -> EditionMigrationImportResult {
        guard manager.canImportExistingLibrary else {
            return .failed(
                headline: MigrationOfferPolicy.partialFailureHeadline,
                failures: [
                    EditionMigrationItemFailure(
                        itemName: "Current library",
                        reason: SandboxLibraryImport.ImportError.destinationNotEmpty.localizedDescription
                    )
                ]
            )
        }

        let destination = manager.storageDir
        guard sourceDirectory.resolvingSymlinksInPath().standardizedFileURL
            != destination.resolvingSymlinksInPath().standardizedFileURL else {
            return .failed(
                headline: MigrationOfferPolicy.partialFailureHeadline,
                failures: [
                    EditionMigrationItemFailure(
                        itemName: "Selected folder",
                        reason: SandboxLibraryImport.ImportError.invalidLibrary.localizedDescription
                    )
                ]
            )
        }

        let generation = manager.desktopGeneration
        let stagingParent = destination.deletingLastPathComponent()
        manager.beginMediaImport()
        defer { manager.endMediaImport() }

        let prepared: Result<(staging: URL, summary: EditionLibrarySummary), PreparedFailure> =
            await Task.detached(priority: .userInitiated) {
                let access = sourceDirectory.startAccessingSecurityScopedResource()
                defer {
                    if access {
                        sourceDirectory.stopAccessingSecurityScopedResource()
                    }
                }

                switch validateLibraryUnlocked(at: sourceDirectory) {
                case .invalid(let failures):
                    return .failure(PreparedFailure(failures: failures))

                case .valid(let summary):
                    do {
                        let staging = try SandboxLibraryImport.prepare(
                            from: sourceDirectory,
                            stagingParent: stagingParent
                        )
                        return .success((staging: staging, summary: summary))
                    } catch {
                        return .failure(
                            PreparedFailure(failures: [
                                EditionMigrationItemFailure(
                                    itemName: "Library transfer",
                                    reason: error.localizedDescription
                                )
                            ])
                        )
                    }
                }
            }.value

        switch prepared {
        case .failure(let preparedFailure):
            return .failed(
                headline: MigrationOfferPolicy.partialFailureHeadline,
                failures: preparedFailure.failures
            )

        case .success(let staged):
            defer { try? FileManager.default.removeItem(at: staged.staging) }

            guard !Task.isCancelled,
                  manager.desktopGeneration == generation,
                  manager.photos.isEmpty,
                  SandboxLibraryImport.destinationIsEmpty(destination) else {
                return .failed(
                    headline: MigrationOfferPolicy.partialFailureHeadline,
                    failures: [
                        EditionMigrationItemFailure(
                            itemName: "Current desktop",
                            reason: SandboxLibraryImport.ImportError.changedDesktop.localizedDescription
                        )
                    ]
                )
            }

            do {
                try SandboxLibraryImport.commit(staged.staging, to: destination)
                manager.loadSaved()
                manager.removedWidgetCount = (try? DesktopSetupLibrary.read(in: destination).removed?.photos.count) ?? 0
                manager.installLiveFolderWatchers()
                broadcastCompletion(staged.summary.totalItems)
                return .succeeded(summary: staged.summary)
            } catch {
                return .failed(
                    headline: MigrationOfferPolicy.partialFailureHeadline,
                    failures: [
                        EditionMigrationItemFailure(
                            itemName: "Library transfer",
                            reason: error.localizedDescription
                        )
                    ]
                )
            }
        }
    }

    // MARK: - Validation Internals

    private struct PreparedFailure: Error, Sendable {
        let failures: [EditionMigrationItemFailure]
    }

    private static func validateLibraryUnlocked(at sourceDirectory: URL) -> ValidationOutcome {
        let fileManager = FileManager.default
        let canonicalSource = sourceDirectory.resolvingSymlinksInPath().standardizedFileURL

        guard let manifestURL = safeRegularFile("photos.json", in: canonicalSource) else {
            return .invalid([
                EditionMigrationItemFailure(
                    itemName: "Library manifest (photos.json)",
                    reason: "Missing or unreadable photos.json in the selected folder."
                )
            ])
        }

        guard let manifestData = try? Data(contentsOf: manifestURL),
              let items = try? JSONDecoder().decode([PhotoItem].self, from: manifestData),
              Set(items.map(\.id)).count == items.count else {
            return .invalid([
                EditionMigrationItemFailure(
                    itemName: "Library manifest (photos.json)",
                    reason: "Could not decode the saved widget list."
                )
            ])
        }

        var failures: [EditionMigrationItemFailure] = []
        let setupsPath = canonicalSource.appendingPathComponent("setups.json").path
        let setups: DesktopSetupLibrary
        if fileManager.fileExists(atPath: setupsPath) {
            if safeRegularFile("setups.json", in: canonicalSource) == nil {
                failures.append(
                    EditionMigrationItemFailure(
                        itemName: "Saved Setups (setups.json)",
                        reason: "Saved setups file is an unsupported link or unreadable."
                    )
                )
                setups = DesktopSetupLibrary()
            } else if let decodedSetups = try? DesktopSetupLibrary.read(in: canonicalSource, desktopData: manifestData) {
                setups = decodedSetups
            } else {
                failures.append(
                    EditionMigrationItemFailure(
                        itemName: "Saved Setups (setups.json)",
                        reason: "Could not read saved setups."
                    )
                )
                setups = DesktopSetupLibrary()
            }
        } else {
            setups = DesktopSetupLibrary()
        }

        for (index, item) in items.enumerated() where !item.isRetiredCompositionContainer {
            let name = displayName(for: item, index: index)
            if let reason = validateItemFiles(item, in: canonicalSource) {
                failures.append(EditionMigrationItemFailure(id: item.id, itemName: name, reason: reason))
            }
        }

        for (index, item) in setups.retainedPhotos.enumerated() where !item.isRetiredCompositionContainer {
            let name = "\(displayName(for: item, index: index)) (Saved Setup)"
            if let reason = validateItemFiles(item, in: canonicalSource) {
                failures.append(EditionMigrationItemFailure(itemName: name, reason: reason))
            }
        }

        guard failures.isEmpty else {
            return .invalid(failures)
        }

        return .valid(EditionMigrationCoordinator.summarize(items: items))
    }

    private static func validateItemFiles(_ item: PhotoItem, in canonicalSource: URL) -> String? {
        var problems: [String] = []
        var seenMedia = Set<String>()

        for name in PhotoManager.managedFilenames(in: item) {
            guard seenMedia.insert(name).inserted else { continue }
            guard PhotoManager.isManagedMediaFilename(name) else {
                problems.append("Invalid media filename (\(name))")
                continue
            }
            guard let fileURL = safeRegularFile(name, in: canonicalSource) else {
                let expectedPath = canonicalSource.appendingPathComponent(name).path
                if FileManager.default.fileExists(atPath: expectedPath) {
                    problems.append("Unsupported link or folder (\(name))")
                } else {
                    problems.append("Missing media file (\(name))")
                }
                continue
            }
            if VideoMediaSupport.isSupportedVideoURL(fileURL) {
                if !VideoMediaSupport.isPlayableVideo(at: fileURL) {
                    problems.append("Unreadable video (\(name))")
                }
            } else if !isReadableImage(at: fileURL) {
                problems.append("Unreadable image (\(name))")
            }
        }

        let fontNames = Set(item.desktopCollage?.fontFileNames ?? [])
        if !fontNames.isEmpty {
            let fontDirectory = CollageFontLibrary.directory(in: canonicalSource)
            let fontDirectorySafe = fontDirectory.resolvingSymlinksInPath().deletingLastPathComponent() == canonicalSource
            for fontName in fontNames.sorted() {
                guard fontDirectorySafe,
                      CollageFontLibrary.isManagedFilename(fontName),
                      let fontURL = safeRegularFile(fontName, in: fontDirectory),
                      !CollageFontLibrary.names(at: fontURL).isEmpty else {
                    problems.append("Missing or unreadable font (\(fontName))")
                    continue
                }
            }
        }

        return problems.isEmpty ? nil : problems.joined(separator: "; ")
    }

    private static func safeRegularFile(_ name: String, in canonicalDirectory: URL) -> URL? {
        guard !name.isEmpty,
              !name.hasPrefix("."),
              !name.contains("\0"),
              name == (name as NSString).lastPathComponent else {
            return nil
        }
        let fileURL = canonicalDirectory.appendingPathComponent(name)
        guard let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
              values.isRegularFile == true,
              values.isSymbolicLink != true,
              fileURL.resolvingSymlinksInPath().deletingLastPathComponent() == canonicalDirectory else {
            return nil
        }
        return fileURL
    }

    private static func isReadableImage(at url: URL) -> Bool {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              CGImageSourceGetCount(source) > 0,
              CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceThumbnailMaxPixelSize: 128
              ] as CFDictionary) != nil else {
            return false
        }
        return true
    }

    private static func displayName(for item: PhotoItem, index: Int) -> String {
        if let custom = item.customName?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
            return custom
        }
        if let caption = item.desktopCollage?.caption.trimmingCharacters(in: .whitespacesAndNewlines), !caption.isEmpty {
            return caption
        }
        if let folderName = item.liveFolderSource?.displayName.trimmingCharacters(in: .whitespacesAndNewlines),
           !folderName.isEmpty {
            return folderName
        }
        if let albumName = item.photosLibrarySource?.displayName.trimmingCharacters(in: .whitespacesAndNewlines),
           !albumName.isEmpty {
            return albumName
        }
        if !item.filename.isEmpty {
            return item.filename
        }
        if let firstSlide = item.spaceImageFilenames.first, !firstSlide.isEmpty {
            return firstSlide
        }
        if item.desktopCollage != nil {
            return "Collage \(index + 1)"
        }
        if !item.spaceImageFilenames.isEmpty {
            return "Slideshow \(index + 1)"
        }
        return "Widget \(index + 1)"
    }
}

// MARK: - Edition Migration Sheet

/// Multi-step native sheet for importing an existing Direct edition library into the
/// sandboxed Mac App Store edition:
/// 1. Locate & Confirm counts ("Bring them over" | "Start empty")
/// 2. Validated atomic import (with exact per-item failure list if anything fails)
/// 3. Reconnect linked Finder folders and Photos albums in the sandbox, or crisp completion.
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

    private enum Step: Equatable {
        case locate
        case confirm(sourceURL: URL, summary: EditionLibrarySummary)
        case importing(summary: EditionLibrarySummary)
        case failed(headline: String, failures: [EditionMigrationItemFailure])
        case completed(summary: EditionLibrarySummary)
    }

    var body: some View {
        VStack(spacing: 0) {
            contentView
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(20)

            Divider()

            footerView
                .padding(.horizontal, 20)
                .padding(.vertical, 14)
        }
        .frame(width: 480)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: step)
        .onAppear {
            configureInitialStep()
        }
        .accessibilityIdentifier("edition-migration-sheet")
    }

    // MARK: - Step Content

    @ViewBuilder
    private var contentView: some View {
        if !manager.canImportExistingLibrary, case .locate = step {
            alreadyOccupiedView
        } else {
            switch step {
            case .locate:
                locateView
            case .confirm(_, let summary):
                confirmView(summary: summary)
            case .importing(let summary):
                importingView(summary: summary)
            case .failed(let headline, let failures):
                failedView(headline: headline, failures: failures)
            case .completed(let summary):
                completedView(summary: summary)
            }
        }
    }

    private var alreadyOccupiedView: some View {
        HStack(alignment: .top, spacing: 16) {
            appIconView
            VStack(alignment: .leading, spacing: 8) {
                Text("This Library Already Has Widgets")
                    .font(.title3.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)

                Text(SandboxLibraryImport.ImportError.destinationNotEmpty.localizedDescription)
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var locateView: some View {
        HStack(alignment: .top, spacing: 16) {
            appIconView

            VStack(alignment: .leading, spacing: 10) {
                Text(openedFromHandoff ? "Bring Over Your Widgets" : "Move From Previous Arras")
                    .font(.title3.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)

                Text("Select your previous PhotoWidget folder so Arras can read your widgets, collages, and slideshows. Your original library is never modified.")
                    .font(.body)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)

                Text("~/Library/Application Support/PhotoWidget")
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .settingsSectionSurface()

                if let locateError {
                    Label(locateError, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("edition-migration-locate-error")
                }
            }
        }
    }

    private func confirmView(summary: EditionLibrarySummary) -> some View {
        HStack(alignment: .top, spacing: 16) {
            appIconView

            VStack(alignment: .leading, spacing: 10) {
                Text("Confirm Library Import")
                    .font(.title3.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)

                Text(summary.migrationPrompt)
                    .font(.body)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("edition-migration-summary-prompt")

                Text("Your original library stays untouched. Saved setups and custom fonts come over too.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                if summary.needsReconnection {
                    let count = summary.reconnectableSources.count
                    Text("\(count) linked \(count == 1 ? "source" : "sources") will keep their current snapshots and can be reconnected right after import.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func importingView(summary: EditionLibrarySummary) -> some View {
        HStack(alignment: .center, spacing: 16) {
            ProgressView()
                .controlSize(.regular)

            VStack(alignment: .leading, spacing: 4) {
                Text("Bringing over \(summary.totalItems) \(summary.totalItems == 1 ? "item" : "items")…")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)

                Text("Validating images, videos, collages, and fonts before placing them on your desktop.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 12)
    }

    private func failedView(headline: String, failures: [EditionMigrationItemFailure]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.title2)
                    .foregroundStyle(.orange)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 4) {
                    Text(headline)
                        .font(.title3.weight(.semibold))
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier("edition-migration-failure-headline")

                    Text("Fix or remove the items below in your previous Arras, or export a fresh backup, then try again.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(failures) { failure in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(failure.itemName)
                                .font(.subheadline.weight(.medium))
                            Text(failure.reason)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                        .settingsSectionSurface()
                    }
                }
            }
            .frame(maxHeight: 220)
            .accessibilityIdentifier("edition-migration-failure-list")
        }
    }

    @ViewBuilder
    private func completedView(summary: EditionLibrarySummary) -> some View {
        if summary.needsReconnection {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.title2)
                        .foregroundStyle(.green)
                        .accessibilityHidden(true)

                    VStack(alignment: .leading, spacing: 4) {
                        Text("Reconnect Linked Sources")
                            .font(.title3.weight(.semibold))
                            .accessibilityAddTraits(.isHeader)

                        Text("Your widgets are now on your desktop. Grant access again to any linked Finder folders or Photos albums below to keep them syncing.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(summary.reconnectableSources) { source in
                            reconnectRow(for: source)
                        }
                    }
                }
                .frame(maxHeight: 240)
                .accessibilityIdentifier("edition-migration-reconnect-list")
            }
        } else {
            HStack(alignment: .top, spacing: 16) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 32))
                    .foregroundStyle(.green)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 6) {
                    Text("Your Widgets Are Ready")
                        .font(.title3.weight(.semibold))
                        .accessibilityAddTraits(.isHeader)

                    let count = summary.totalItems
                    Text(count > 0
                        ? "All \(count) \(count == 1 ? "item has" : "items have") moved over to Arras from the App Store."
                        : "Your library has moved over to Arras from the App Store.")
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.vertical, 8)
        }
    }

    private func reconnectRow(for source: ReconnectableSource) -> some View {
        let isReconnected = reconnectedIDs.contains(source.id)
        let isBusy = reconnectingID == source.id

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Image(systemName: source.kind == .folder ? "folder" : "photo.on.rectangle.angled")
                    .foregroundStyle(.secondary)
                    .frame(width: 18)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    Text(source.name)
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)
                    Text(source.detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                Spacer(minLength: 8)

                if isReconnected {
                    Label("Reconnected", systemImage: "checkmark.circle.fill")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.green)
                } else if isBusy {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Button("Reconnect") {
                        reconnect(source)
                    }
                    .controlSize(.small)
                    .disabled(reconnectingID != nil)
                    .accessibilityLabel("Reconnect \(source.name)")
                    .accessibilityHint(
                        source.kind == .folder
                            ? "Choose the folder to grant sandbox access for syncing."
                            : "Grant Photos access and reconnect this album."
                    )
                }
            }

            if let error = reconnectErrors[source.id] {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(10)
        .settingsSectionSurface()
    }

    // MARK: - Footer Buttons

    @ViewBuilder
    private var footerView: some View {
        if !manager.canImportExistingLibrary, case .locate = step {
            HStack {
                Spacer()
                Button("Done") {
                    finishAndDismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        } else {
            switch step {
            case .locate:
                HStack(spacing: 10) {
                    Spacer()

                    Button("Start empty") {
                        EditionMigrationCoordinator.markFirstLaunchMigrationDismissed()
                        finishAndDismiss()
                    }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("edition-migration-start-empty-button")

                    Button("Choose Library Folder…") {
                        chooseLibraryFolder()
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("edition-migration-choose-folder-button")
                }

            case .confirm(let sourceURL, let summary):
                HStack(spacing: 10) {
                    Button("Choose Different Folder…") {
                        chooseLibraryFolder()
                    }
                    .buttonStyle(.link)
                    .controlSize(.small)

                    Spacer()

                    Button("Start empty") {
                        EditionMigrationCoordinator.markFirstLaunchMigrationDismissed()
                        finishAndDismiss()
                    }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("edition-migration-start-empty-button")

                    Button("Bring them over") {
                        beginImport(from: sourceURL, summary: summary)
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("edition-migration-bring-over-button")
                }

            case .importing:
                HStack {
                    Spacer()
                    Button("Done") {}
                        .disabled(true)
                }

            case .failed:
                HStack {
                    Spacer()
                    Button("Done") {
                        finishAndDismiss()
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("edition-migration-done-button")
                }

            case .completed:
                HStack {
                    Spacer()
                    Button("Done") {
                        finishAndDismiss()
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(reconnectingID != nil)
                    .accessibilityIdentifier("edition-migration-done-button")
                }
            }
        }
    }

    private var appIconView: some View {
        Image(nsImage: NSApp.applicationIconImage)
            .resizable()
            .interpolation(.high)
            .frame(width: 52, height: 52)
            .accessibilityHidden(true)
    }

    // MARK: - Actions

    private func configureInitialStep() {
        guard case .locate = step, let initialSourceDirectory else { return }
        if let summary = EditionMigrationCoordinator.inspectLibrary(at: initialSourceDirectory) {
            step = .confirm(sourceURL: initialSourceDirectory, summary: summary)
        } else {
            locateError = "Could not read a valid Arras library from the selected folder."
        }
    }

    private func chooseLibraryFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Continue"
        panel.message = "Choose the PhotoWidget folder in ~/Library/Application Support."
        panel.directoryURL = EditionMigrationCoordinator.directLibraryHintURL()
        NSApp.activate(ignoringOtherApps: true)

        guard panel.runModal() == .OK, let selectedURL = panel.url else { return }
        if let summary = EditionMigrationCoordinator.inspectLibrary(at: selectedURL) {
            locateError = nil
            step = .confirm(sourceURL: selectedURL, summary: summary)
        } else {
            locateError = "That folder doesn't contain a valid Arras library (photos.json). Choose the PhotoWidget folder in Application Support."
        }
    }

    private func beginImport(from sourceURL: URL, summary: EditionLibrarySummary) {
        step = .importing(summary: summary)
        Task { @MainActor in
            let result = await EditionMigrationImporter.importLibrary(from: sourceURL, into: manager)
            switch result {
            case .succeeded(let importedSummary):
                onMenuUpdate?()
                step = .completed(summary: importedSummary)
            case .failed(let headline, let failures):
                step = .failed(headline: headline, failures: failures)
            }
        }
    }

    private func reconnect(_ source: ReconnectableSource) {
        reconnectErrors[source.id] = nil
        switch source.kind {
        case .folder:
            reconnectFolder(source)
        case .photosAlbum:
            reconnectPhotosAlbum(source)
        }
    }

    private func reconnectFolder(_ source: ReconnectableSource) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Reconnect"
        panel.message = "Choose the folder for “\(source.name)”."
        if source.detail.hasPrefix("/") {
            panel.directoryURL = URL(fileURLWithPath: source.detail, isDirectory: true)
        }
        NSApp.activate(ignoringOtherApps: true)

        guard panel.runModal() == .OK, let folderURL = panel.url else { return }
        reconnectingID = source.id
        Task { @MainActor in
            defer { reconnectingID = nil }
            let result = await manager.relinkLiveFolder(source.id, to: folderURL)
            onMenuUpdate?()
            let updatedStatus = manager.photos.first(where: { $0.id == source.id })?.liveFolderSource?.status
            if !result.hasFailures, updatedStatus?.needsRelink == false {
                reconnectedIDs.insert(source.id)
                reconnectErrors[source.id] = nil
            } else {
                reconnectErrors[source.id] = result.failed.first?.reason
                    ?? "Could not reconnect this folder. Try selecting it again."
            }
        }
    }

    private func reconnectPhotosAlbum(_ source: ReconnectableSource) {
        reconnectingID = source.id
        Task { @MainActor in
            let status = await PhotosLibraryAuthorization.requestIfNeeded(allowPrompt: true)
            guard PhotosLibraryAuthorization.isUsable(status) else {
                reconnectingID = nil
                PhotosPermissionRecovery.present(for: status)
                reconnectErrors[source.id] = "Allow Photos access in Privacy & Security, then click Reconnect again."
                return
            }

            let existingIdentifier = manager.photos
                .first(where: { $0.id == source.id })?
                .photosLibrarySource?
                .localIdentifier ?? ""

            if !existingIdentifier.isEmpty {
                let result = await manager.refreshPhotosLibraryCollection(
                    source.id,
                    offerPermissionRecovery: false
                )
                onMenuUpdate?()
                let updatedStatus = manager.photos
                    .first(where: { $0.id == source.id })?
                    .photosLibrarySource?
                    .status
                if !result.hasFailures, updatedStatus?.needsRelink == false {
                    reconnectingID = nil
                    reconnectedIDs.insert(source.id)
                    reconnectErrors[source.id] = nil
                    return
                }
            }

            // Fall back to the native Photos album picker when the previous collection ID
            // is unavailable or needs to be re-selected.
            reconnectingID = nil
            PhotosLibraryCollectionPicker.present(
                manager: manager,
                existingWidgetID: source.id,
                onMenuUpdate: {
                    onMenuUpdate?()
                    let updatedSource = manager.photos
                        .first(where: { $0.id == source.id })?
                        .photosLibrarySource
                    if let updatedSource, !updatedSource.status.needsRelink {
                        reconnectedIDs.insert(source.id)
                        reconnectErrors[source.id] = nil
                    }
                }
            )
        }
    }

    private func finishAndDismiss() {
        onDismiss?()
        dismiss()
    }
}

// MARK: - AppKit Sheet & Window Presenter

/// Presents `EditionMigrationSheet` on the Settings window (or as a standalone panel when
/// launched via `arras-store://migrate` before Settings is open).
@MainActor
enum EditionMigrationPresenter {
    private static var activePanel: NSPanel?
    private static var activeSheetWindow: NSWindow?

    static func present(
        manager: PhotoManager,
        parentWindow: NSWindow? = nil,
        openedFromHandoff: Bool = false,
        onMenuUpdate: (() -> Void)? = nil
    ) {
        // Guard against duplicate presentation when Direct posts both a distributed handoff
        // notification and opens `arras-store://migrate` simultaneously.
        if let sheet = activeSheetWindow, sheet.isVisible {
            NSApp.activate(ignoringOtherApps: true)
            sheet.makeKeyAndOrderFront(nil)
            return
        }
        if let panel = activePanel, panel.isVisible {
            NSApp.activate(ignoringOtherApps: true)
            panel.makeKeyAndOrderFront(nil)
            return
        }
        dismissCurrent()
        let content = EditionMigrationSheet(
            manager: manager,
            openedFromHandoff: openedFromHandoff,
            onMenuUpdate: onMenuUpdate,
            onDismiss: { dismissCurrent() }
        )
        let controller = NSHostingController(rootView: content)
        controller.sizingOptions = .preferredContentSize

        if let parentWindow, parentWindow.isVisible {
            let sheet = NSWindow(contentViewController: controller)
            sheet.styleMask = [.titled]
            sheet.isReleasedWhenClosed = false
            activeSheetWindow = sheet
            NSApp.activate(ignoringOtherApps: true)
            parentWindow.beginSheet(sheet) { _ in
                Task { @MainActor in
                    if activeSheetWindow === sheet {
                        activeSheetWindow = nil
                    }
                }
            }
            return
        }

        let panel = NSPanel(contentViewController: controller)
        panel.title = "Bring Over Your Previous Arras"
        panel.styleMask = [.titled, .closable]
        panel.isReleasedWhenClosed = false
        panel.isFloatingPanel = false
        panel.hidesOnDeactivate = false
        panel.level = .normal
        panel.center()
        activePanel = panel
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
    }

    static func dismissCurrent() {
        if let sheet = activeSheetWindow {
            sheet.sheetParent?.endSheet(sheet)
            sheet.orderOut(nil)
            activeSheetWindow = nil
        }
        if let panel = activePanel {
            panel.orderOut(nil)
            panel.close()
            activePanel = nil
        }
    }
}
