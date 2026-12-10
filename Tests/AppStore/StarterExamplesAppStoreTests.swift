import AppKit
import XCTest
@testable import Arras

final class StarterExamplesAppStoreTests: XCTestCase {

    // MARK: - App Store Catalog & Pro Gating

    func testAppStoreCatalogExposesTenExamplesWithStableIdentifiers() {
        let cases = StarterExample.allCases
        XCTAssertEqual(cases.count, 10)
        XCTAssertEqual(StarterExample.available, cases)

        let expectedCore: [StarterExample] = [
            .minimal, .polaroid, .galleryWall, .moodboard, .animated, .rotatingSpace
        ]
        let expectedNew: [StarterExample] = [
            .googlyEyes, .instantFilmNote, .hangingFrame, .stickerCutout
        ]
        for example in expectedCore + expectedNew {
            XCTAssertTrue(cases.contains(example), "Missing \(example.rawValue)")
            XCTAssertFalse(example.title.isEmpty)
            XCTAssertFalse(example.detail.isEmpty)
            XCTAssertFalse(example.contents.isEmpty)
            XCTAssertFalse(example.features.isEmpty)
            XCTAssertFalse(example.steps.isEmpty)
            XCTAssertFalse(example.frames.isEmpty)
        }
    }

    func testRequiredProFeatureAndPreviewGatingMatchFreeVsProAccess() {
        let freeExamples: [StarterExample] = [
            .minimal, .polaroid, .galleryWall, .moodboard, .animated, .rotatingSpace, .googlyEyes
        ]
        for example in freeExamples {
            XCTAssertNil(example.requiredProFeature, "\(example.rawValue) must be free")
            XCTAssertFalse(example.requiresProPreview(hasProAccess: false))
            XCTAssertFalse(example.requiresProPreview(hasProAccess: true))
        }

        XCTAssertEqual(StarterExample.instantFilmNote.requiredProFeature, .filmLab)
        XCTAssertEqual(StarterExample.hangingFrame.requiredProFeature, .hangingFrames)
        XCTAssertEqual(StarterExample.stickerCutout.requiredProFeature, .subjectCutoutAndParallax)

        let proExamples: [StarterExample] = [.instantFilmNote, .hangingFrame, .stickerCutout]
        for example in proExamples {
            XCTAssertTrue(example.requiresProPreview(hasProAccess: false), "\(example.rawValue) must gate non-Pro users behind Preview")
            XCTAssertFalse(example.requiresProPreview(hasProAccess: true), "\(example.rawValue) must allow Pro users to add directly")
        }
    }

    // MARK: - PhotoItem Configuration

    func testNewStarterExamplesConfigureExpectedAppStoreFeatureFields() {
        var googly = PhotoItem(filename: "pet.png")
        StarterExample.googlyEyes.configure(&googly, index: 0)
        XCTAssertEqual(googly.customName, "Googly Eyes")
        XCTAssertEqual(googly.googlyEyes, GooglyEyesSettings(isEnabled: true, style: .classic))
        XCTAssertTrue(googly.shadowEnabled)
        XCTAssertGreaterThan(googly.cornerRadius, 0)

        var film = PhotoItem(filename: "coast.png")
        StarterExample.instantFilmNote.configure(&film, index: 0)
        XCTAssertEqual(film.customName, "Instant Film with a Note")
        XCTAssertEqual(film.filmLab?.stock, .classicInstant)
        XCTAssertEqual(film.filmLab?.developSpeed, .oneMinute)
        XCTAssertEqual(film.filmLab?.caption, "Sunday walk")
        XCTAssertEqual(film.backNote?.text, "Morning walk along the cliffs before the fog cleared.")
        XCTAssertEqual(film.backNote?.dateLabel, "October 2026")
        XCTAssertEqual(film.backNote?.locationLabel, "Big Sur")
        XCTAssertEqual(film.backNote?.hasContent, true)

        var hanging = PhotoItem(filename: "botanical.png")
        StarterExample.hangingFrame.configure(&hanging, index: 0)
        XCTAssertEqual(hanging.customName, "Hanging Frame")
        XCTAssertEqual(hanging.hangingFrame, HangingFrameSettings(hardware: .pushpin, slightlyCrooked: true))
        XCTAssertEqual(hanging.frameMaterial, FrameMaterialStyle.galleryWhite.rawValue)
        XCTAssertEqual(hanging.resolvedFrameMaterial, .galleryWhite)

        var sticker = PhotoItem(filename: "pet.png")
        StarterExample.stickerCutout.configure(&sticker, index: 0)
        XCTAssertEqual(sticker.customName, "Sticker Cutout")
        XCTAssertEqual(
            sticker.subjectEffect,
            SubjectEffectSettings(
                mode: .cutoutSticker,
                stickerOutlineEnabled: true,
                stickerOutlineColorHex: "#FFFFFF",
                stickerOutlineWidth: 8
            )
        )
        XCTAssertEqual(sticker.subjectEffect?.isActive, true)
    }

    // MARK: - Bundled StarterPetPortrait & Apple Vision Integration

    @MainActor
    func testStarterPetPortraitLoadsAndPassesRealAppleVisionDetectionAndCutout() async throws {
        await GooglyEyesFaceDetector.shared.clearCache()
        await SubjectCutoutEngine.shared.clearCache()

        let bundledAsset = NSImage(named: "StarterPetPortrait")
        XCTAssertNotNil(bundledAsset, "StarterPetPortrait must load from the App Store host app bundle")

        let petImage = StarterArtwork.image(for: .googlyEyes)
        XCTAssertEqual(petImage.size.width / petImage.size.height, 4.0 / 3.0, accuracy: 0.01)

        let eyePairs = await GooglyEyesFaceDetector.shared.detectEyePairs(
            in: petImage,
            filename: "test-starter-pet.png"
        )
        XCTAssertGreaterThanOrEqual(eyePairs.count, 1, "Vision must detect the golden retriever's eyes")
        XCTAssertTrue(eyePairs.contains(where: \.isPet), "Detected eye pair on StarterPetPortrait must be flagged as a pet")

        let stickerSettings = SubjectEffectSettings(
            mode: .cutoutSticker,
            stickerOutlineEnabled: true,
            stickerOutlineColorHex: "#FFFFFF",
            stickerOutlineWidth: 8
        )
        let cutout = await SubjectCutoutEngine.shared.extractLayers(
            from: petImage,
            filename: "test-starter-pet.png",
            settings: stickerSettings,
            targetPixelSize: CGSize(width: 512, height: 512)
        )
        XCTAssertTrue(cutout.hasDetectedSubject, "Vision foreground segmentation must isolate the puppy subject")
        XCTAssertFalse(cutout.subjectBoundsNormalized.isEmpty)

        // All 10 synchronous previews exist and Vision-enhanced previews load cleanly.
        for example in StarterExample.allCases {
            let preview = try XCTUnwrap(StarterArtwork.previews[example], "Missing preview for \(example.rawValue)")
            XCTAssertEqual(preview.size, NSSize(width: 560, height: 320))
        }
        let visionPreviews = await StarterArtwork.loadVisionPreviewsIfNeeded()
        XCTAssertNotNil(visionPreviews[.googlyEyes])
        XCTAssertNotNil(visionPreviews[.stickerCutout])
    }

    // MARK: - PhotoManager Integration

    @MainActor
    func testAddStarterExamplePersistsGooglyEyesAndNewAppStoreExamples() throws {
        try withTestLibrary { manager in
            XCTAssertTrue(manager.addStarterExample(.googlyEyes, makeVisible: false))
            let added = try XCTUnwrap(manager.photos.first)
            XCTAssertEqual(added.customName, "Googly Eyes")
            XCTAssertEqual(added.googlyEyes?.isEnabled, true)
            XCTAssertEqual(added.googlyEyes?.style, .classic)
            XCTAssertFalse(added.filename.isEmpty)
            XCTAssertTrue(FileManager.default.fileExists(atPath: manager.storageDir.appendingPathComponent(added.filename).path))

            XCTAssertTrue(manager.addStarterExample(.instantFilmNote, makeVisible: false))
            XCTAssertTrue(manager.addStarterExample(.hangingFrame, makeVisible: false))
            XCTAssertTrue(manager.addStarterExample(.stickerCutout, makeVisible: false))
            XCTAssertEqual(manager.photos.count, 4)

            let reloaded = PhotoManager(storageDirectory: manager.storageDir)
            XCTAssertEqual(reloaded.photos.count, 4)
            XCTAssertEqual(reloaded.photos.first { $0.customName == "Googly Eyes" }?.googlyEyes?.isEnabled, true)
            XCTAssertEqual(reloaded.photos.first { $0.customName == "Instant Film with a Note" }?.filmLab?.stock, .classicInstant)
            XCTAssertEqual(reloaded.photos.first { $0.customName == "Instant Film with a Note" }?.backNote?.locationLabel, "Big Sur")
            XCTAssertEqual(reloaded.photos.first { $0.customName == "Hanging Frame" }?.hangingFrame?.hardware, .pushpin)
            XCTAssertEqual(reloaded.photos.first { $0.customName == "Hanging Frame" }?.resolvedFrameMaterial, .galleryWhite)
            XCTAssertEqual(reloaded.photos.first { $0.customName == "Sticker Cutout" }?.subjectEffect?.mode, .cutoutSticker)
        }
    }
}
