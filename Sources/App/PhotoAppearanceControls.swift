import AppKit

// MARK: - Borders, frames & depth
//
// These setters look up the live window through `PhotoManager.windows`, the same dictionary
// every other setter uses. They used to scan `NSApp.windows` for a window whose `photoId`
// matched, which looked equivalent and was not: widget windows are created with
// `isReleasedWhenClosed = false` on purpose, so a closed one stays in `NSApp.windows` for the
// life of the process. After a single hide/show cycle — or a monitor unplug, or a privacy
// auto-hide — the scan returned the corpse, and mat, shape, stroke, gradient, tilt and every
// style preset silently stopped applying while the four setters that live in ImageManager
// carried on working.

extension PhotoManager {
    /// Persist the photo and its enclosing collage together before changing live windows.
    /// A failed save must leave both the preview and desktop at their last saved appearance.
    func editAppearance(_ id: UUID, _ edit: (inout PhotoItem) -> Void) {
        guard let index = photos.firstIndex(where: { $0.id == id }) else { return }
        let previous = photos
        edit(&photos[index])
        photos[index].stylePreset = nil
        let parent = photos[index].collageParentID
        if let parent { fitCollageModel(parent) }
        guard persist() else { photos = previous; return }
        applyLiveAppearance(photos[index])
        if let parent { fitCollageWindow(parent) }
    }

    func setMat(_ id: UUID, width: CGFloat, colorHex: String) {
        guard width.isFinite else { return }
        editAppearance(id) { $0.matWidth = max(0, width); $0.matColorHex = colorHex }
    }

    func setShapeMask(_ id: UUID, _ shape: PhotoShapeMask) {
        editAppearance(id) { $0.shapeMask = shape.rawValue }
    }

    func setBorderStyle(_ id: UUID, _ style: PhotoBorderStyle) {
        editAppearance(id) { $0.borderStyle = style.rawValue }
    }

    func setBorderGradient(_ id: UUID, enabled: Bool, colorHex: String) {
        editAppearance(id) { $0.borderGradientEnabled = enabled; $0.borderGradientColorHex = colorHex }
    }

    func setTilt(_ id: UUID, _ degrees: Double) {
        guard degrees.isFinite else { return }
        editAppearance(id) { $0.tiltDegrees = max(-12, min(12, degrees)) }
    }

    #if ARRAS_APP_STORE
    func setGooglyEyes(_ id: UUID, _ settings: GooglyEyesSettings?) {
        editAppearance(id) { item in
            if let settings, settings.isEnabled {
                item.googlyEyes = settings
            } else {
                item.googlyEyes = nil
            }
        }
    }

    func setFrameMaterial(_ id: UUID, _ material: FrameMaterialStyle) {
        editAppearance(id) { item in
            item.frameMaterial = material == .none ? nil : material.rawValue
            if material != .none {
                item.filmLab = nil
                if item.subjectEffect?.mode == .cutoutSticker {
                    item.subjectEffect = nil
                }
            }
        }
        syncDesktopDecorationsAndFilmScheduler()
    }

    func setHangingFrame(_ id: UUID, _ settings: HangingFrameSettings?) {
        editAppearance(id) { item in
            if let settings, settings.isActive {
                item.hangingFrame = settings
            } else {
                item.hangingFrame = nil
            }
        }
        syncDesktopDecorationsAndFilmScheduler()
    }

    func setFilmLab(_ id: UUID, _ settings: FilmLabSettings?) {
        editAppearance(id) { item in
            item.filmLab = settings
            if settings != nil {
                item.frameMaterial = nil
                // Prints are flat paper; cutouts and 3D depth treat the photo as an object.
                item.subjectEffect = nil
            }
        }
        syncDesktopDecorationsAndFilmScheduler()
    }

    func setSubjectEffect(_ id: UUID, _ settings: SubjectEffectSettings?) {
        editAppearance(id) { item in
            if let settings, settings.isActive {
                item.subjectEffect = settings
                item.filmLab = nil
                if settings.mode == .cutoutSticker {
                    item.frameMaterial = nil
                }
            } else {
                item.subjectEffect = nil
            }
        }
        syncDesktopDecorationsAndFilmScheduler()
    }

    func setBackNote(_ id: UUID, _ note: PhotoBackNote?) {
        editAppearance(id) { item in
            if let note, note.hasContent || note.paperStyle != .archivalCream || !note.useHandwritingFont {
                item.backNote = note
            } else {
                item.backNote = nil
            }
        }
    }

    func toggleBackNoteFlip(_ id: UUID) {
        guard let view = windows[id]?.contentView as? DraggablePhotoView else { return }
        view.toggleBackNoteFlip()
    }

    private static var lastFilmShakePersistTime: TimeInterval = 0
    private static var lastFilmShakeRenderTime: TimeInterval = 0
    private static var filmExtraImageCache: [UUID: (key: String, images: [NSImage])] = [:]

    func applyFilmShakeBoost(_ id: UUID, delta: Double) {
        guard delta.isFinite, delta > 0,
              let index = photos.firstIndex(where: { $0.id == id }),
              var film = photos[index].filmLab else { return }
        let updated = min(1.0, film.shakeBoost + delta)
        guard updated > film.shakeBoost else { return }
        film.shakeBoost = updated
        photos[index].filmLab = film

        let now = ProcessInfo.processInfo.systemUptime
        let completed = film.developmentProgress() >= 1.0
        if completed || (now - Self.lastFilmShakePersistTime) >= 1.5 {
            Self.lastFilmShakePersistTime = now
            persist()
        }

        if let view = windows[id]?.contentView as? DraggablePhotoView {
            view.updateFilmLabProgressOnly(film)
            if completed || (now - Self.lastFilmShakeRenderTime) >= 0.10 {
                Self.lastFilmShakeRenderTime = now
                view.refreshFilmDevelopmentFrame()
            }
        }
        if completed {
            syncDesktopDecorationsAndFilmScheduler()
        }
    }

    func dropPhotoIntoFilmWidget(_ id: UUID, url: URL) async {
        guard let existing = photos.first(where: { $0.id == id }),
              let existingFilm = existing.filmLab else { return }
        let result = await replacePhoto(id, with: url)
        guard result.failed.isEmpty,
              let index = photos.firstIndex(where: { $0.id == id }) else { return }
        var freshFilm = existingFilm
        freshFilm.exposureStartedAt = Date()
        freshFilm.shakeBoost = 0
        photos[index].filmLab = freshFilm
        persist()
        applyLiveAppearance(photos[index])
        syncDesktopDecorationsAndFilmScheduler()
    }

    func refreshAllLiveAppearancesForProAccessChange() {
        for item in photos where windows[item.id] != nil {
            applyLiveAppearance(item)
        }
        syncDesktopDecorationsAndFilmScheduler()
    }

    func filmExtraImages(for item: PhotoItem) -> [NSImage] {
        guard !item.spaceImageFilenames.isEmpty else {
            Self.filmExtraImageCache.removeValue(forKey: item.id)
            return []
        }
        let extraNames = Array(item.spaceImageFilenames.filter { $0 != item.filename }.prefix(3))
        let cacheKey = extraNames.joined(separator: "|")
        if let cached = Self.filmExtraImageCache[item.id], cached.key == cacheKey {
            return cached.images
        }
        let extras = extraNames.compactMap { NSImage(contentsOf: storageDir.appendingPathComponent($0)) }
        if Self.filmExtraImageCache.count >= 24 {
            Self.filmExtraImageCache.removeAll()
        }
        Self.filmExtraImageCache[item.id] = (cacheKey, extras)
        return extras
    }
    #endif

    // MARK: - Style presets

    func applyPreset(_ id: UUID, _ preset: StylePreset) {
        guard let index = photos.firstIndex(where: { $0.id == id }) else { return }
        let previous = photos
        photos[index] = preset.applying(to: photos[index])

        let parent = photos[index].collageParentID
        if let parent { fitCollageModel(parent) }
        guard persist() else { photos = previous; return }
        applyLiveAppearance(photos[index])
        if let parent { fitCollageWindow(parent) }
    }

    /// Pushes every appearance field of `item` onto its live window in one shot -- used by
    /// preset application, where a dozen fields change together and re-deriving each one
    /// through its own single-field setter would mean a dozen separate redraw passes for
    /// what the user experiences as one click.
    private func applyLiveAppearance(_ item: PhotoItem) {
        guard let window = windows[item.id],
              let view = window.contentView as? DraggablePhotoView else { return }
        view.setCornerRadius(item.cornerRadius)
        window.applyShadowSettings(enabled: item.shadowEnabled, blur: item.shadowBlur, opacity: item.shadowOpacity)
        view.applyBorder(width: item.borderWidth, color: item.borderColor)
        view.setBorderStyle(PhotoBorderStyle(rawValue: item.borderStyle) ?? .solid)
        view.setBorderGradient(enabled: item.borderGradientEnabled, color: item.borderGradientColor)
        view.setMat(width: item.matWidth, color: item.matColor)
        view.setShapeMask(PhotoShapeMask(rawValue: item.shapeMask) ?? .roundedRect)
        view.setTilt(CGFloat(item.tiltDegrees))
        if item.vignetteEnabled {
            view.applyVignette()
        } else {
            view.removeVignette()
        }
        window.setPhotoOpacity(item.opacity)
        window.setRevealOnHover(item.revealOnHover, animated: false)
        view.setFocalPoint(
            item.focalPoint,
            cropEnabled: !item.spaceImageFilenames.isEmpty && item.folderSizeMode == "fixed"
        )
        #if ARRAS_APP_STORE
        view.setGooglyEyes(item.googlyEyes)
        view.setFrameMaterial(item.resolvedFrameMaterial)
        view.setHangingFrame(item.hangingFrame)
        view.setFilmLab(item.filmLab, extraImages: filmExtraImages(for: item))
        view.setSubjectEffect(item.subjectEffect)
        view.setBackNote(item.backNote)
        #endif
        // Mat, shadow and tilt all changed at once; re-derive the padding once at the end.
        window.refreshCanvasInset()
        #if ARRAS_APP_STORE
        syncDesktopDecorationsAndFilmScheduler()
        #endif
    }

    /// Re-renders an already-mutated appearance snapshot without saving. Selection-wide style
    /// paste uses this hook so every target updates together and the manager can perform one
    /// transactional photos.json write.
    func refreshLiveAppearance(_ item: PhotoItem) {
        applyLiveAppearance(item)
    }
}
