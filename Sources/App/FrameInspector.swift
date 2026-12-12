import SwiftUI
import AppKit

/// Photo-first styling: compare complete looks, then fine-tune individual controls.
#if ARRAS_APP_STORE
enum FrameInspectorTab: String, Hashable, Identifiable {
    case looks
    case effects
    case adjust
    var id: String { rawValue }
}

enum EffectCategory: String, CaseIterable, Identifiable {
    case googlyEyes
    case subjectCutout
    case filmLab
    case frameMaterial
    case hangingFrame
    case backNote

    var id: String { rawValue }

    var title: String {
        switch self {
        case .googlyEyes: "Googly Eyes"
        case .subjectCutout: "Cutout & 3D Depth"
        case .filmLab: "Film Lab"
        case .frameMaterial: "Frame Material"
        case .hangingFrame: "Hanging Frame"
        case .backNote: "Back Note"
        }
    }

    var requiresPro: Bool { self != .googlyEyes && self != .backNote }

    /// The Pro feature that unlocks this category's locked options.
    var proFeature: ArrasProFeature {
        switch self {
        case .googlyEyes: .googlyEyesStyles
        case .subjectCutout: .subjectCutoutAndParallax
        case .filmLab: .filmLab
        case .frameMaterial: .frameMaterials
        case .hangingFrame: .hangingFrames
        case .backNote: .backNotes
        }
    }

    static func firstActive(in item: PhotoItem) -> EffectCategory? {
        if item.googlyEyes?.isEnabled == true { return .googlyEyes }
        if item.subjectEffect?.isActive == true { return .subjectCutout }
        if item.filmLab != nil { return .filmLab }
        if item.resolvedFrameMaterial != .none { return .frameMaterial }
        if item.hangingFrame?.isActive == true { return .hangingFrame }
        if item.backNote?.hasContent == true { return .backNote }
        return nil
    }
}

extension Notification.Name {
    /// Posted with `userInfo["photoID"] as? UUID` and optional `userInfo["tab"] as? FrameInspectorTab`
    /// to open `FrameInspector` in the Settings window from menus or desktop actions.
    static let openArrasFrameInspector = Notification.Name("ArrasOpenFrameInspector")
}
#endif

/// Which part of the inspector the workspace editor shows inline. The editor owns the
/// header, preview and navigation; the inspector contributes only its controls, so the
/// same bindings, detections and Pro previews serve both presentations.
enum FrameInspectorEmbed: Hashable {
    case adjust
    #if ARRAS_APP_STORE
    case effect(EffectCategory)
    #endif
}

struct FrameInspector: View {
    let item: PhotoItem
    @ObservedObject var manager: PhotoManager
    var embed: FrameInspectorEmbed? = nil
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    #if ARRAS_APP_STORE
    @Environment(\.colorSchemeContrast) private var contrast
    #endif

    @State private var showingAdvanced = false
    #if ARRAS_APP_STORE
    private struct ProPreviewRequest: Identifiable {
        let id = UUID()
        let feature: ArrasProFeature
        let previewPhoto: PhotoItem
        let onUnlocked: () -> Void
    }
    private enum FaceDetectionState: Equatable {
        case idle
        case checking
        case found([DetectedEyePair])
    }
    private enum SubjectDetectionState: Equatable {
        case idle
        case checking
        case isolated
        case noneFound
    }
    @State private var selectedTab: FrameInspectorTab
    @State private var selectedEffectCategory: EffectCategory
    @State private var browsingEffects = false
    @State private var proPreviewRequest: ProPreviewRequest?
    @State private var faceDetectionState: FaceDetectionState = .idle
    @State private var faceDetectionKey: String?
    @State private var subjectDetectionState: SubjectDetectionState = .idle
    @State private var subjectDetectionKey: String?
    @State private var detectedCutout: SubjectCutoutResult?
    @ObservedObject private var proStore = ArrasProStore.shared

    init(item: PhotoItem, manager: PhotoManager, initialTab: FrameInspectorTab? = nil,
         initialEffect: EffectCategory? = nil, embed: FrameInspectorEmbed? = nil) {
        self.item = item
        self.manager = manager
        self.embed = embed
        var initialEffect = initialEffect
        if case .effect(let category) = embed { initialEffect = category }
        let current = manager.photos.first { $0.id == item.id } ?? item
        let firstActive = EffectCategory.firstActive(in: current)
        let resolved: FrameInspectorTab
        if let initialTab {
            resolved = initialTab
        } else if firstActive != nil {
            resolved = .effects
        } else {
            resolved = .looks
        }
        _selectedTab = State(initialValue: resolved)
        _selectedEffectCategory = State(initialValue: initialEffect ?? firstActive ?? .googlyEyes)
    }
    #else
    @State private var showingAdjustments = false
    #endif
    @State private var showingResetConfirmation = false

    /// Re-read from the manager rather than captured, so the sheet reflects edits made through
    /// it (`item` is a value copied when the sheet opened).
    private var live: PhotoItem {
        manager.photos.first { $0.id == item.id } ?? item
    }

    var body: some View {
        Group {
            if let embed {
                embeddedControls(embed)
            } else {
                sheetLayout
            }
        }
        #if ARRAS_APP_STORE
        .onAppear {
            if selectedTab == .effects || embed != nil {
                UserDefaults.standard.set(true, forKey: "arras.26.whatsNewDismissed")
            }
        }
        .onChange(of: selectedTab) { _, newTab in
            if newTab == .effects {
                UserDefaults.standard.set(true, forKey: "arras.26.whatsNewDismissed")
            }
        }
        // The top preview needs detections on every tab, not only while Effects is open.
        // Both runs return early once their key is already resolved.
        .task(id: live.googlyEyes?.isEnabled == true ? effectDetectionKey : "") {
            if live.googlyEyes?.isEnabled == true { await runGooglyEyesDetection() }
        }
        .task(id: live.subjectEffect?.isActive == true ? subjectDetectionTaskKey : "") {
            if live.subjectEffect?.isActive == true { await runSubjectCutoutDetection() }
        }
        #endif
        .alert(
            "Reset Appearance?",
            isPresented: $showingResetConfirmation
        ) {
            Button("Reset Appearance", role: .destructive) {
                manager.applyPreset(live.id, .minimal)
                #if ARRAS_APP_STORE
                manager.setGooglyEyes(live.id, nil)
                manager.setFrameMaterial(live.id, .none)
                manager.setHangingFrame(live.id, nil)
                manager.setFilmLab(live.id, nil)
                manager.setSubjectEffect(live.id, nil)
                manager.setBackNote(live.id, nil)
                #endif
            }
            Button("Cancel", role: .cancel) { }
        } message: {
            #if ARRAS_APP_STORE
            Text("All shape, shadow, mat, border, fade, tilt, and 2.6 effect settings (Googly Eyes, Cutout & 3D Depth, Frame Material, Hanging Frame, Film Lab, and Back Note) will return to the Plain preset.")
            #else
            Text("All shape, shadow, mat, border, fade and tilt changes will return to the Plain preset.")
            #endif
        }
        #if ARRAS_APP_STORE
        .sheet(item: $proPreviewRequest) { request in
            ProUpgradeSheet(
                feature: request.feature,
                store: proStore,
                onUnlocked: {
                    request.onUnlocked()
                    manager.refreshAllLiveAppearancesForProAccessChange()
                }
            ) {
                VStack(spacing: 8) {
                    appearancePreview(
                        request.previewPhoto,
                        size: NSSize(width: 360, height: 150),
                        allowProPreview: true
                    )
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .background(Color(nsColor: .underPageBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                    Text("Live preview on \(manager.label(for: live)).")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        #endif
    }

    @ViewBuilder
    private func embeddedControls(_ embed: FrameInspectorEmbed) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            switch embed {
            case .adjust:
                basics
                Divider().padding(.vertical, 2)
                advanced
                HStack {
                    Spacer()
                    Button("Reset Appearance…") { showingResetConfirmation = true }
                        .controlSize(.small)
                        .accessibilityIdentifier("frame-reset")
                }
            #if ARRAS_APP_STORE
            case .effect:
                effectControls
            #endif
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("frame-inspector-controls")
    }

    private var sheetLayout: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Appearance")
                    .font(.system(size: 13, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                Text(manager.label(for: live))
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer()
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Appearance for \(manager.label(for: live))")
            .accessibilityAddTraits(.isHeader)
            .padding(.horizontal, 20)
            .padding(.top, 18)
            .padding(.bottom, 14)

            Divider()

            appearancePreview(live, size: NSSize(width: 460, height: 120))
                .frame(maxWidth: .infinity).padding(.vertical, 8)
                .background(Color(nsColor: .underPageBackgroundColor))
                .accessibilityLabel("Live appearance preview")
            Spacer().frame(height: 8)
            #if ARRAS_APP_STORE
            Picker("Appearance controls", selection: $selectedTab) {
                Text("Looks").tag(FrameInspectorTab.looks)
                Text("Effects").tag(FrameInspectorTab.effects)
                Text("Adjust").tag(FrameInspectorTab.adjust)
            }
            .pickerStyle(.segmented).labelsHidden()
            .padding(.horizontal, 20).padding(.bottom, 12)
            #else
            Picker("Appearance controls", selection: $showingAdjustments) {
                Text("Looks").tag(false)
                Text("Adjust").tag(true)
            }
            .pickerStyle(.segmented).labelsHidden()
            .padding(.horizontal, 20).padding(.bottom, 12)
            #endif
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    #if ARRAS_APP_STORE
                    switch selectedTab {
                    case .looks:
                        presetChoices
                    case .effects:
                        appStoreEffectsSection
                    case .adjust:
                        basics
                        Divider().padding(.vertical, 2)
                        advanced
                    }
                    #else
                    if showingAdjustments {
                        basics
                        Divider().padding(.vertical, 2)
                        advanced
                    } else {
                        presetChoices
                    }
                    #endif
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 16)
            }
            .focusSection()
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("frame-inspector-controls")

            Divider()

            HStack {
                Button("Reset") { showingResetConfirmation = true }
                    .controlSize(.regular)
                    .accessibilityIdentifier("frame-reset")
                    .accessibilityLabel("Reset frame settings")
                    #if ARRAS_APP_STORE
                    .accessibilityHint("Opens a confirmation before returning every frame and effect setting to the Plain preset")
                    #else
                    .accessibilityHint("Opens a confirmation before returning every frame setting to the Plain preset")
                    #endif
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
                    .controlSize(.regular)
                    .accessibilityIdentifier("frame-done")
                    .accessibilityLabel("Done")
                    .accessibilityHint("Closes Appearance")
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
        }
        .frame(width: 522, height: Constants.editorHeight(508))
        .focusSection()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("frame-inspector")
        .onExitCommand { dismiss() }
    }

    /// Every inspector preview shows the inspected photo, so all of them use its detections.
    /// Effect cards demonstrate the effect: with no face found they keep placeholder eyes.
    @ViewBuilder
    private func appearancePreview(_ photo: PhotoItem, size: NSSize, allowProPreview: Bool = false) -> some View {
        if let thumbnail = manager.thumbnail(for: photo, size: 600),
           let rendered = renderedPreview(photo, thumbnail: thumbnail, size: size, allowProPreview: allowProPreview) {
            Image(nsImage: rendered).resizable().frame(width: size.width, height: size.height)
        } else {
            Image(systemName: "photo").frame(width: size.width, height: size.height).foregroundStyle(.secondary)
        }
    }

    private func renderedPreview(_ photo: PhotoItem, thumbnail: NSImage, size: NSSize, allowProPreview: Bool) -> NSImage? {
        #if ARRAS_APP_STORE
        let eyePairs = allowProPreview && previewEyePairs?.isEmpty == true ? nil : previewEyePairs
        return PhotoAppearancePreview.image(photo: photo, thumbnail: thumbnail, size: size,
                                            allowProPreview: allowProPreview,
                                            eyePairs: eyePairs, cutout: previewCutout)
        #else
        return PhotoAppearancePreview.image(photo: photo, thumbnail: thumbnail, size: size,
                                            allowProPreview: allowProPreview)
        #endif
    }

    private func presetPreview(_ preset: StylePreset) -> some View {
        appearancePreview(preset.applying(to: live), size: NSSize(width: 140, height: 82))
            .frame(maxWidth: .infinity)
            .background(Color(nsColor: .underPageBackgroundColor), in: RoundedRectangle(cornerRadius: 5))
            .accessibilityHidden(true)
    }

    // MARK: - Basics

    @ViewBuilder
    private var presetChoices: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Choose a look").font(.subheadline.bold())
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                ForEach(StylePreset.allCases, id: \.self) { preset in
                    Button { manager.applyPreset(live.id, preset) } label: {
                        VStack(spacing: 6) {
                            presetPreview(preset)
                            Text(preset.displayName).font(.caption)
                                .foregroundStyle(.primary)
                        }
                        .padding(8).frame(maxWidth: .infinity)
                        .background(live.stylePreset == preset.rawValue ? Color.accentColor.opacity(0.1) : Color.clear,
                                    in: RoundedRectangle(cornerRadius: 8))
                        .overlay(RoundedRectangle(cornerRadius: 8)
                            .stroke(live.stylePreset == preset.rawValue ? Color.accentColor : Color.secondary.opacity(0.2), lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(preset.displayName)
                    .accessibilityValue(live.stylePreset == preset.rawValue ? "Selected" : "Not selected")
                    .help(preset.detail)
                }
            }
            Text(live.stylePreset.flatMap(StylePreset.init(rawValue:))?.detail ?? "Custom look · open Adjust to fine-tune it.")
                .font(.caption).foregroundStyle(.secondary)
        }

    }

    @ViewBuilder
    private var basics: some View {
        SettingRow("Shape") {
            Picker("", selection: Binding(
                get: { PhotoShapeMask(rawValue: live.shapeMask) ?? .roundedRect },
                set: { manager.setShapeMask(live.id, $0) }
            )) {
                ForEach(PhotoShapeMask.allCases, id: \.self) { Text($0.displayName).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.small)
            .accessibilityLabel("Shape mask")
            .accessibilityHint("Crops the photo, its mat, border and shadow to this silhouette")
        }

        SettingRow("Corners", value: "\(Int(live.cornerRadius)) px") {
            Slider(value: Binding(
                get: { live.cornerRadius },
                set: { manager.setCornerRadius(live.id, $0) }
            ), in: 0...50, step: 1)
            .controlSize(.small)
            .accessibilityLabel("Corner radius")
            .accessibilityValue("\(Int(live.cornerRadius)) pixels")
        }

        SettingRow("Shadow", value: live.shadowEnabled ? "\(Int(live.shadowBlur))" : "Off") {
            HStack(spacing: 8) {
                Toggle("", isOn: Binding(
                    get: { live.shadowEnabled },
                    set: {
                        manager.setShadow(live.id, enabled: $0, blur: live.shadowBlur, opacity: live.shadowOpacity)
                    }
                ))
                .toggleStyle(.switch)
                .controlSize(.mini)
                .labelsHidden()
                .accessibilityLabel("Shadow")
                .accessibilityValue(live.shadowEnabled ? "On" : "Off")

                Slider(value: Binding(
                    get: { live.shadowBlur },
                    set: {
                        manager.setShadow(live.id, enabled: true, blur: $0, opacity: live.shadowOpacity)
                    }
                ), in: 0...30, step: 1)
                .controlSize(.small)
                .disabled(!live.shadowEnabled)
                .accessibilityLabel("Shadow blur")
                .accessibilityValue(live.shadowEnabled ? "\(Int(live.shadowBlur)) pixels" : "Disabled")
            }
        }

        SettingRow("Mat", value: live.matWidth > 0 ? "\(Int(live.matWidth)) px" : "Off") {
            Slider(value: Binding(
                get: { live.matWidth },
                set: { manager.setMat(live.id, width: $0, colorHex: live.matColorHex) }
            ), in: 0...40, step: 1)
            .controlSize(.small)
            .accessibilityLabel("Mat width")
            .accessibilityValue(live.matWidth > 0 ? "\(Int(live.matWidth)) pixels" : "Off")
            .accessibilityHint("A solid inset border between the frame and the photo, like a mounted print")
        } accessory: {
            ColorPicker("", selection: Binding(
                get: { Color(nsColor: live.matColor) },
                set: { manager.setMat(live.id, width: live.matWidth, colorHex: NSColor($0).hexString) }
            ))
            .labelsHidden()
            .frame(width: 42, height: 22)
            .opacity(live.matWidth > 0 ? 1 : 0.25)
            .disabled(live.matWidth == 0)
            .accessibilityLabel("Mat color")
        }

        SettingRow("Border", value: live.borderWidth > 0 ? String(format: "%.1f", live.borderWidth) : "Off") {
            Slider(value: Binding(
                get: { live.borderWidth },
                set: { manager.setBorder(live.id, width: $0, colorHex: live.borderColorHex) }
            ), in: 0...5, step: 0.5)
            .controlSize(.small)
            .accessibilityLabel("Border width")
            .accessibilityValue(live.borderWidth > 0 ? "\(String(format: "%.1f", live.borderWidth)) pixels" : "Off")
        } accessory: {
            ColorPicker("", selection: Binding(
                get: { Color(nsColor: NSColor.fromHex(live.borderColorHex) ?? .white) },
                set: { manager.setBorder(live.id, width: live.borderWidth, colorHex: NSColor($0).hexString) }
            ))
            .labelsHidden()
            .frame(width: 42, height: 22)
            .opacity(live.borderWidth > 0 ? 1 : 0.25)
            .disabled(live.borderWidth == 0)
            .accessibilityLabel("Border color")
        }
    }

    // MARK: - Advanced

    @ViewBuilder
    private var advanced: some View {
        // A hand-rolled disclosure rather than DisclosureGroup. DisclosureGroup indents its
        // content, which pushed the colour-well column past the right edge of the sheet — and
        // its label is inert, so clicking the word "Advanced" did nothing. This keeps the
        // advanced rows on exactly the same grid as the basics and makes the whole header row
        // the hit target.
        VStack(alignment: .leading, spacing: 10) {
            Button {
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.15)) { showingAdvanced.toggle() }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .rotationEffect(.degrees(showingAdvanced ? 90 : 0))
                    Text("Advanced")
                        .font(.system(size: 11, weight: .medium))
                    Spacer()
                }
                .foregroundStyle(.secondary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Advanced frame settings")
            .accessibilityValue(showingAdvanced ? "expanded" : "collapsed")
            .accessibilityHint("Shows or hides stroke, gradient, edge fade and tilt controls")
            .accessibilityIdentifier("frame-advanced-toggle")

            if showingAdvanced {
        SettingRow("Stroke") {
            Picker("", selection: Binding(
                get: { PhotoBorderStyle(rawValue: live.borderStyle) ?? .solid },
                set: { manager.setBorderStyle(live.id, $0) }
            )) {
                ForEach(PhotoBorderStyle.allCases, id: \.self) { Text($0.displayName).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.small)
            .disabled(live.borderWidth == 0)
            .accessibilityLabel("Border stroke style")
            .accessibilityHint("Choose a solid, dashed or dotted border")
            .accessibilityIdentifier("frame-border-stroke")
        }

        SettingRow("Gradient", value: live.borderGradientEnabled ? "On" : "Off") {
            Toggle("", isOn: Binding(
                get: { live.borderGradientEnabled },
                set: {
                    manager.setBorderGradient(live.id, enabled: $0, colorHex: live.borderGradientColorHex)
                }
            ))
            .toggleStyle(.switch)
            .controlSize(.mini)
            .labelsHidden()
            .disabled(live.borderWidth == 0)
            .accessibilityLabel("Gradient border")
            .accessibilityValue(live.borderGradientEnabled ? "On" : "Off")
            .help("Sweeps from the border color to a second color instead of one flat color")
            Spacer()
        } accessory: {
            ColorPicker("", selection: Binding(
                get: { Color(nsColor: live.borderGradientColor) },
                set: {
                    manager.setBorderGradient(live.id, enabled: true, colorHex: NSColor($0).hexString)
                }
            ))
            .labelsHidden()
            .frame(width: 42, height: 22)
            .opacity(live.borderGradientEnabled ? 1 : 0.25)
            .disabled(!live.borderGradientEnabled)
            .accessibilityLabel("Second border color")
        }

        SettingRow("Soft Vignette", value: live.vignetteEnabled ? "On" : "Off") {
            Toggle("", isOn: Binding(
                get: { live.vignetteEnabled },
                set: { manager.setVignette(live.id, enabled: $0) }
            ))
            .toggleStyle(.switch)
            .controlSize(.mini)
            .labelsHidden()
            .accessibilityLabel("Edge fade")
            .accessibilityValue(live.vignetteEnabled ? "On" : "Off")
            .accessibilityHint("Darkens the photo's edges and corners")
            .accessibilityIdentifier("frame-edge-fade")
            Spacer()
        }

        SettingRow("Tilt", value: "\(Int(live.tiltDegrees))°") {
            Slider(value: Binding(
                get: { CGFloat(live.tiltDegrees) },
                set: { manager.setTilt(live.id, Double($0)) }
            ), in: -12...12, step: 1)
            .controlSize(.small)
            .accessibilityLabel("Tilt")
            .accessibilityValue("\(Int(live.tiltDegrees)) degrees")
            .accessibilityHint("Rotates the frame from minus twelve to plus twelve degrees")
        }
            }
        }
    }

    #if ARRAS_APP_STORE
    // MARK: - App Store Effects (Googly Eyes, Cutout & 3D Depth, Film Lab, Frame Materials, Hanging, Back Note)

    @ViewBuilder
    private var appStoreEffectsSection: some View {
        HStack {
            Picker("Effect", selection: $selectedEffectCategory) {
                ForEach(EffectCategory.allCases) { Text($0.title).tag($0) }
            }
            Button {
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) { browsingEffects.toggle() }
            } label: {
                Label(browsingEffects ? "Hide Gallery" : "Gallery", systemImage: "square.grid.2x2")
            }
        }
        if browsingEffects {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 2), spacing: 8) {
                ForEach(EffectCategory.allCases) { category in
                    effectCategoryCard(category)
                }
            }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.15), value: selectedEffectCategory)
        }

        Divider().padding(.vertical, 2)

        effectControls
    }

    @ViewBuilder
    private var effectControls: some View {
        Group {
            switch selectedEffectCategory {
            case .googlyEyes:
                googlyEyesControls
            case .subjectCutout:
                subjectCutoutControls
            case .filmLab:
                filmLabControls
            case .frameMaterial:
                frameMaterialControls
            case .hangingFrame:
                hangingFrameControls
            case .backNote:
                backNoteControls
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            Color(nsColor: .controlBackgroundColor).opacity(0.55),
            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.primary.opacity(contrast == .increased ? 0.28 : 0.10), lineWidth: 1)
        )
    }

    private func effectCategoryCard(_ category: EffectCategory) -> some View {
        let isSelected = selectedEffectCategory == category
        let status = effectCardStatus(for: category)
        let showsProBadge = category.requiresPro && !proStore.hasProAccess && !categoryHasFreeItems(category)
        let cardShape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        let thumbShape = RoundedRectangle(cornerRadius: 5, style: .continuous)

        return Button {
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.15)) {
                selectedEffectCategory = category
                browsingEffects = false
            }
        } label: {
            HStack(alignment: .center, spacing: 10) {
                effectCardThumbnail(for: category)
                    .frame(width: 112, height: 68)
                    .background(Color(nsColor: .underPageBackgroundColor), in: thumbShape)
                    .clipShape(thumbShape)
                    .overlay(thumbShape.strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.75))
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 4) {
                    Text(category.title)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)

                    Text(status.text)
                        .font(.caption)
                        .foregroundStyle(status.isPaused ? Color.orange : (status.isActive ? Color.accentColor : Color.secondary))
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)

                    if showsProBadge {
                        ProBadge()
                            .accessibilityHidden(true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                isSelected ? Color.accentColor.opacity(0.10) : Color(nsColor: .controlBackgroundColor).opacity(0.6),
                in: cardShape
            )
            .overlay(
                cardShape.strokeBorder(
                    isSelected ? Color.accentColor : Color.primary.opacity(contrast == .increased ? 0.34 : 0.16),
                    lineWidth: isSelected ? 1.5 : 1.0
                )
            )
            .contentShape(cardShape)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(showsProBadge ? "\(category.title), Arras Pro" : category.title)
        .accessibilityValue("\(status.text), \(isSelected ? "Selected" : "Not selected")")
        .accessibilityHint("Shows \(category.title) controls")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("frame-effect-card-\(category.rawValue)")
    }

    /// Whether the free list currently opens any option in `category`, in which case the
    /// category is not shown as wholly Pro.
    private func categoryHasFreeItems(_ category: EffectCategory) -> Bool {
        proStore.activeFreeItems.contains { $0.feature == category.proFeature }
    }

    private func effectCardStatus(for category: EffectCategory) -> (text: String, isActive: Bool, isPaused: Bool) {
        switch category {
        case .googlyEyes:
            guard let g = live.googlyEyes, g.isEnabled else { return ("Off", false, false) }
            if g.style.requiresPro && !proStore.hasAccess(to: .googlyStyle(g.style)) {
                return ("\(g.style.displayName) (paused without Pro)", true, true)
            }
            return (g.style == .classic ? "On" : g.style.displayName, true, false)
        case .subjectCutout:
            guard let s = live.subjectEffect, s.isActive else { return ("Off", false, false) }
            return proStore.hasAccess(to: .subjectEffect(s.mode))
                ? (s.mode.displayName, true, false)
                : ("\(s.mode.displayName) (paused without Pro)", true, true)
        case .filmLab:
            guard let film = live.filmLab else { return ("Off", false, false) }
            return proStore.hasAccess(to: .filmStock(film.stock))
                ? (film.stock.displayName, true, false)
                : ("\(film.stock.displayName) (paused without Pro)", true, true)
        case .frameMaterial:
            let material = live.resolvedFrameMaterial
            guard material != .none else { return ("Off", false, false) }
            return proStore.hasAccess(to: .frameMaterial(material))
                ? (material.displayName, true, false)
                : ("\(material.displayName) (paused without Pro)", true, true)
        case .hangingFrame:
            guard let hanging = live.hangingFrame, hanging.isActive else { return ("Off", false, false) }
            return proStore.hasAccess(to: .hangingHardware(hanging.hardware))
                ? (hanging.hardware.displayName, true, false)
                : ("\(hanging.hardware.displayName) (paused without Pro)", true, true)
        case .backNote:
            // Flipping and showing an existing note are free; only writing needs Pro.
            guard live.backNote?.hasContent == true else { return ("Flip anytime", false, false) }
            return ("On", true, false)
        }
    }

    private func samplePhotoForCard(_ category: EffectCategory) -> PhotoItem {
        var sample = live
        switch category {
        case .googlyEyes:
            if sample.googlyEyes?.isEnabled != true {
                sample.googlyEyes = GooglyEyesSettings(isEnabled: true, style: .classic)
            }
        case .subjectCutout:
            sample.googlyEyes = nil
            sample.filmLab = nil
            sample.frameMaterial = nil
            sample.hangingFrame = nil
            if sample.subjectEffect?.isActive != true {
                sample.subjectEffect = SubjectEffectSettings(mode: .cutoutSticker)
            }
        case .filmLab:
            sample.googlyEyes = nil
            sample.frameMaterial = nil
            sample.subjectEffect = nil
            sample.hangingFrame = nil
            if let existing = live.filmLab {
                sample.filmLab = FilmLabSettings(
                    stock: existing.stock,
                    developSpeed: .instant,
                    exposureStartedAt: .distantPast,
                    shakeBoost: 0,
                    stripFilenames: existing.stripFilenames,
                    caption: existing.caption
                )
            } else {
                sample.filmLab = FilmLabSettings(
                    stock: .classicInstant,
                    developSpeed: .instant,
                    exposureStartedAt: .distantPast
                )
            }
        case .frameMaterial:
            sample.googlyEyes = nil
            sample.filmLab = nil
            sample.subjectEffect = nil
            sample.hangingFrame = nil
            if sample.resolvedFrameMaterial == .none {
                sample.frameMaterial = FrameMaterialStyle.walnut.rawValue
            }
        case .hangingFrame:
            sample.googlyEyes = nil
            if sample.hangingFrame?.isActive != true {
                sample.hangingFrame = HangingFrameSettings(hardware: .pushpin, slightlyCrooked: true)
            }
        case .backNote:
            sample.googlyEyes = nil
            sample.hangingFrame = nil
        }
        return sample
    }

    @ViewBuilder
    private func effectCardThumbnail(for category: EffectCategory) -> some View {
        let thumbSize = NSSize(width: 112, height: 68)
        switch category {
        case .subjectCutout:
            if let cutoutImage = detectedCutout?.stickerImage {
                Image(nsImage: cutoutImage)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .padding(4)
                    .frame(width: thumbSize.width, height: thumbSize.height)
            } else {
                appearancePreview(samplePhotoForCard(.subjectCutout), size: thumbSize, allowProPreview: true)
            }
        case .backNote:
            let noteForCard: PhotoBackNote = {
                if let existing = live.backNote, existing.hasContent {
                    return existing
                }
                return PhotoBackNote(
                    text: "Write a memory on the back.",
                    dateLabel: "Today",
                    locationLabel: "",
                    paperStyle: live.backNote?.paperStyle ?? .archivalCream,
                    useHandwritingFont: live.backNote?.useHandwritingFont ?? true
                )
            }()
            let backCard = PhotoBackNoteRenderer.renderBackCard(
                note: noteForCard,
                outerSize: CGSize(width: 80, height: 52),
                cornerRadius: 4,
                seed: live.id,
                scale: 2.0
            )
            ZStack {
                appearancePreview(samplePhotoForCard(.backNote), size: thumbSize, allowProPreview: true)
                    .offset(x: -14, y: -2)
                    .opacity(0.6)
                if let backCard {
                    Image(nsImage: backCard)
                        .resizable()
                        .frame(width: 80, height: 52)
                        .shadow(color: .black.opacity(0.18), radius: 2, y: 1)
                        .offset(x: 10, y: 2)
                }
            }
            .frame(width: thumbSize.width, height: thumbSize.height)
            .clipped()
        default:
            appearancePreview(samplePhotoForCard(category), size: thumbSize, allowProPreview: true)
        }
    }

    private func activeMediaFilename(for photo: PhotoItem) -> String {
        if !photo.spaceImageFilenames.isEmpty {
            let index = max(0, min(photo.folderImageIndex, photo.spaceImageFilenames.count - 1))
            return photo.spaceImageFilenames[index]
        }
        return photo.filename
    }

    private var effectDetectionKey: String {
        "\(live.id.uuidString)|\(activeMediaFilename(for: live))|\(live.reference.renderKey)"
    }

    private func runGooglyEyesDetection() async {
        let key = effectDetectionKey
        if faceDetectionKey == key, case .found = faceDetectionState { return }
        guard live.desktopCollage == nil else {
            faceDetectionKey = key
            faceDetectionState = .found([])
            return
        }
        let filename = activeMediaFilename(for: live)
        guard PhotoManager.isManagedMediaFilename(filename) else {
            faceDetectionKey = key
            faceDetectionState = .found([])
            return
        }
        faceDetectionState = .checking
        let fileURL = manager.storageDir.appendingPathComponent(filename)
        let reference = live.reference
        let fallbackCG = manager.thumbnail(for: live, size: 600).flatMap { AppStoreGraphics.cgImage(from: $0) }

        let pairs: [DetectedEyePair] = await Task.detached(priority: .userInitiated) {
            let cgImage: CGImage?
            if let loaded = NSImage(contentsOf: fileURL), loaded.size.width > 0, loaded.size.height > 0 {
                let prepared = PhotoReferenceRenderer.image(loaded, settings: reference) ?? loaded
                cgImage = AppStoreGraphics.cgImage(from: prepared)
            } else {
                cgImage = fallbackCG
            }
            guard let cgImage else { return [] }
            return await GooglyEyesFaceDetector.shared.detectEyePairs(in: cgImage, filename: filename)
        }.value

        guard !Task.isCancelled else { return }
        faceDetectionKey = key
        faceDetectionState = .found(pairs)
    }

    /// Outline colour and width are baked into the sticker bitmap, so they are part of the key.
    private var subjectDetectionTaskKey: String {
        guard let effect = live.subjectEffect, effect.isActive else { return effectDetectionKey }
        return "\(effectDetectionKey)|\(effect.mode.rawValue)|\(effect.stickerOutlineEnabled)|\(effect.stickerOutlineColorHex)|\(effect.stickerOutlineWidth)"
    }

    /// Finished detections for the photo currently shown; nil while Vision is still working.
    private var previewEyePairs: [DetectedEyePair]? {
        guard faceDetectionKey == effectDetectionKey, case .found(let pairs) = faceDetectionState else { return nil }
        return pairs
    }

    private var previewCutout: SubjectCutoutResult? {
        subjectDetectionKey == subjectDetectionTaskKey ? detectedCutout : nil
    }

    private func runSubjectCutoutDetection() async {
        let key = subjectDetectionTaskKey
        if subjectDetectionKey == key,
           subjectDetectionState == .isolated || subjectDetectionState == .noneFound {
            return
        }
        guard live.desktopCollage == nil else {
            subjectDetectionKey = key
            subjectDetectionState = .noneFound
            detectedCutout = nil
            return
        }
        let filename = activeMediaFilename(for: live)
        guard PhotoManager.isManagedMediaFilename(filename) else {
            subjectDetectionKey = key
            subjectDetectionState = .noneFound
            detectedCutout = nil
            return
        }
        subjectDetectionState = .checking
        let fileURL = manager.storageDir.appendingPathComponent(filename)
        let reference = live.reference
        let probeSettings = (live.subjectEffect?.isActive == true)
            ? (live.subjectEffect ?? SubjectEffectSettings(mode: .cutoutSticker))
            : SubjectEffectSettings(mode: .cutoutSticker)
        let fallbackCG = manager.thumbnail(for: live, size: 600).flatMap { AppStoreGraphics.cgImage(from: $0) }

        let result: SubjectCutoutResult? = await Task.detached(priority: .userInitiated) {
            let image: NSImage?
            if let loaded = NSImage(contentsOf: fileURL), loaded.size.width > 0, loaded.size.height > 0 {
                image = PhotoReferenceRenderer.image(loaded, settings: reference) ?? loaded
            } else if let fallbackCG {
                image = NSImage(cgImage: fallbackCG, size: NSSize(width: fallbackCG.width, height: fallbackCG.height))
            } else {
                image = nil
            }
            guard let image else { return nil }
            return await SubjectCutoutEngine.shared.extractLayers(
                from: image,
                filename: filename,
                settings: probeSettings,
                targetPixelSize: CGSize(width: 512, height: 512)
            )
        }.value

        guard !Task.isCancelled else { return }
        subjectDetectionKey = key
        if let result, result.hasDetectedSubject {
            subjectDetectionState = .isolated
            detectedCutout = result
        } else {
            subjectDetectionState = .noneFound
            detectedCutout = nil
        }
    }

    @ViewBuilder
    private var googlyEyesDetectionStatusLine: some View {
        switch faceDetectionState {
        case .idle, .checking:
            HStack(spacing: 6) {
                ProgressView()
                    .controlSize(.mini)
                Text("Checking for faces and pets…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("googly-eyes-detection-status")
        case .found(let pairs):
            if pairs.isEmpty {
                Text("No faces or pets found in this photo.")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .accessibilityIdentifier("googly-eyes-detection-status")
            } else if pairs.count == 1 {
                Text(pairs[0].isPet ? "Found 1 pet." : "Found 1 face.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("googly-eyes-detection-status")
            } else {
                Text("Found \(pairs.count) faces.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("googly-eyes-detection-status")
            }
        }
    }

    @ViewBuilder
    private var subjectCutoutDetectionStatusLine: some View {
        switch subjectDetectionState {
        case .idle, .checking:
            HStack(spacing: 6) {
                ProgressView()
                    .controlSize(.mini)
                Text("Checking for a subject…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("subject-cutout-detection-status")
        case .isolated:
            Text("Subject isolated on device.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("subject-cutout-detection-status")
        case .noneFound:
            Text("No distinct subject found in this photo.")
                .font(.caption)
                .foregroundStyle(.orange)
                .accessibilityIdentifier("subject-cutout-detection-status")
        }
    }

    private var googlyEyesControls: some View {
        let current = live.googlyEyes ?? GooglyEyesSettings()
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Googly Eyes")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Toggle("", isOn: Binding(
                    get: { current.isEnabled },
                    set: { enabled in
                        var updated = current
                        updated.isEnabled = enabled
                        manager.setGooglyEyes(live.id, enabled ? updated : nil)
                    }
                ))
                .toggleStyle(.switch)
                .controlSize(.small)
                .labelsHidden()
                .accessibilityLabel("Googly Eyes")
            }

            Text("Detects every face of people and pets in this photo. Eyes follow the pointer and wobble when dragged.")
                .font(.caption)
                .foregroundStyle(.secondary)

            googlyEyesDetectionStatusLine

            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 2), spacing: 8) {
                ForEach(GooglyEyeStyle.allCases, id: \.self) { style in
                    let isSelected = current.isEnabled && current.style == style
                    let isLocked = style.requiresPro && !proStore.hasAccess(to: .googlyStyle(style))
                    let freeText = style.requiresPro ? proStore.freeBadgeText(for: .googlyStyle(style)) : nil
                    Button {
                        if isLocked {
                            var preview = live
                            var previewGoogly = current
                            previewGoogly.isEnabled = true
                            previewGoogly.style = style
                            preview.googlyEyes = previewGoogly
                            proPreviewRequest = ProPreviewRequest(
                                feature: .googlyEyesStyles,
                                previewPhoto: preview
                            ) {
                                var updated = live.googlyEyes ?? GooglyEyesSettings()
                                updated.isEnabled = true
                                updated.style = style
                                manager.setGooglyEyes(live.id, updated)
                            }
                        } else {
                            var updated = current
                            updated.isEnabled = true
                            updated.style = style
                            manager.setGooglyEyes(live.id, updated)
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Text(style.displayName)
                                .font(.caption)
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Spacer(minLength: 4)
                            if isLocked {
                                ProBadge()
                            } else if let freeText, !isSelected {
                                FreeItemBadge(text: "Free").help(freeText)
                            } else if isSelected {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(Color.accentColor)
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .frame(maxWidth: .infinity)
                        .background(
                            isSelected ? Color.accentColor.opacity(0.12) : Color(nsColor: .controlBackgroundColor),
                            in: RoundedRectangle(cornerRadius: 7)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 7)
                                .stroke(isSelected ? Color.accentColor : Color.secondary.opacity(0.2), lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(isLocked ? "\(style.displayName), Pro feature" : style.displayName)
                }
            }

            if current.isEnabled {
                SettingRow("Eye Size", value: String(format: "%.1fx", current.scale)) {
                    if proStore.hasAccess(to: .feature(.googlyEyesStyles)) {
                        Slider(value: Binding(
                            get: { current.scale },
                            set: { newValue in
                                var updated = current
                                updated.scale = newValue
                                manager.setGooglyEyes(live.id, updated)
                            }
                        ), in: 0.6...1.8, step: 0.1)
                        .controlSize(.small)
                        .accessibilityLabel("Googly eye size")
                    } else {
                        HStack {
                            Button("Customize Eye Size…") {
                                var preview = live
                                var previewGoogly = current
                                previewGoogly.isEnabled = true
                                previewGoogly.scale = 1.4
                                preview.googlyEyes = previewGoogly
                                proPreviewRequest = ProPreviewRequest(
                                    feature: .googlyEyesStyles,
                                    previewPhoto: preview
                                ) {
                                    var updated = live.googlyEyes ?? GooglyEyesSettings(isEnabled: true)
                                    updated.isEnabled = true
                                    updated.scale = 1.4
                                    manager.setGooglyEyes(live.id, updated)
                                }
                            }
                            .controlSize(.small)
                            Spacer()
                        }
                    }
                } accessory: {
                    if !proStore.hasAccess(to: .feature(.googlyEyesStyles)) { ProBadge() }
                }

                SettingRow("Iris") {
                    HStack(spacing: 8) {
                        if proStore.hasAccess(to: .feature(.googlyEyesStyles)) {
                            ColorPicker("", selection: Binding(
                                get: { Color(nsColor: NSColor.fromHex(current.irisColorHex) ?? .black) },
                                set: { color in
                                    var updated = current
                                    updated.irisColorHex = NSColor(color).hexString
                                    manager.setGooglyEyes(live.id, updated)
                                }
                            ))
                            .labelsHidden()
                            .frame(width: 42, height: 22)
                            .accessibilityLabel("Googly eye iris color")
                        } else {
                            Button("Custom Iris Color…") {
                                var preview = live
                                var previewGoogly = current
                                previewGoogly.isEnabled = true
                                previewGoogly.irisColorHex = "#2563EB"
                                preview.googlyEyes = previewGoogly
                                proPreviewRequest = ProPreviewRequest(
                                    feature: .googlyEyesStyles,
                                    previewPhoto: preview
                                ) {
                                    var updated = live.googlyEyes ?? GooglyEyesSettings(isEnabled: true)
                                    updated.isEnabled = true
                                    updated.irisColorHex = "#2563EB"
                                    manager.setGooglyEyes(live.id, updated)
                                }
                            }
                            .controlSize(.small)
                        }
                        Spacer()
                    }
                } accessory: {
                    if !proStore.hasAccess(to: .feature(.googlyEyesStyles)) { ProBadge() }
                }
            }
        }
        .task(id: effectDetectionKey) {
            await runGooglyEyesDetection()
        }
    }

    private var frameMaterialControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Frame Material")
                    .font(.subheadline.weight(.semibold))
                if !proStore.hasProAccess && !categoryHasFreeItems(.frameMaterial) { ProBadge() }
                Spacer()
            }

            if live.filmLab != nil && live.subjectEffect?.mode == .cutoutSticker {
                Text("Film Lab and Sticker cutout take precedence over Frame Material. Choosing a material replaces them.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if live.filmLab != nil {
                Text("Film Lab is active and takes precedence over Frame Material. Choosing a material replaces Film Lab.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if live.subjectEffect?.mode == .cutoutSticker {
                Text("Sticker cutout is active and takes precedence over Frame Material. Choosing a material replaces Sticker cutout.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                ForEach(FrameMaterialStyle.allCases, id: \.self) { material in
                    let isSelected = live.filmLab == nil && live.subjectEffect?.mode != .cutoutSticker && live.resolvedFrameMaterial == material
                    let isLocked = material.requiresPro && !proStore.hasAccess(to: .frameMaterial(material))
                    let freeText = material.requiresPro ? proStore.freeBadgeText(for: .frameMaterial(material)) : nil
                    Button {
                        if isLocked {
                            var preview = live
                            preview.filmLab = nil
                            preview.frameMaterial = material == .none ? nil : material.rawValue
                            proPreviewRequest = ProPreviewRequest(
                                feature: .frameMaterials,
                                previewPhoto: preview
                            ) {
                                manager.setFrameMaterial(live.id, material)
                            }
                        } else {
                            manager.setFrameMaterial(live.id, material)
                        }
                    } label: {
                        VStack(spacing: 5) {
                            materialPreviewTile(material)
                            HStack(spacing: 4) {
                                Text(material.displayName)
                                    .font(.caption)
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                if isLocked { ProBadge() } else if let freeText { FreeItemBadge(text: "Free").help(freeText) }
                            }
                        }
                        .padding(6)
                        .frame(maxWidth: .infinity)
                        .background(
                            isSelected ? Color.accentColor.opacity(0.1) : Color.clear,
                            in: RoundedRectangle(cornerRadius: 8)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8)
                                .stroke(isSelected ? Color.accentColor : Color.secondary.opacity(0.2), lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(isLocked ? "\(material.displayName), Pro feature" : material.displayName)
                }
            }
        }
    }

    private func materialPreviewTile(_ material: FrameMaterialStyle) -> some View {
        var preview = live
        preview.filmLab = nil
        preview.frameMaterial = material == .none ? nil : material.rawValue
        return appearancePreview(preview, size: NSSize(width: 132, height: 72), allowProPreview: true)
            .frame(maxWidth: .infinity)
            .background(Color(nsColor: .underPageBackgroundColor), in: RoundedRectangle(cornerRadius: 5))
            .accessibilityHidden(true)
    }

    private var hangingFrameControls: some View {
        let current = live.hangingFrame ?? HangingFrameSettings()
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Hanging Frame")
                    .font(.subheadline.weight(.semibold))
                if !proStore.hasProAccess && !categoryHasFreeItems(.hangingFrame) { ProBadge() }
                Spacer()
            }

            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                ForEach(HangingHardwareKind.allCases, id: \.self) { kind in
                    let isSelected = current.hardware == kind
                    let isLocked = kind.requiresPro && !proStore.hasAccess(to: .hangingHardware(kind))
                    let freeText = kind.requiresPro ? proStore.freeBadgeText(for: .hangingHardware(kind)) : nil
                    Button {
                        if isLocked {
                            var preview = live
                            preview.hangingFrame = HangingFrameSettings(hardware: kind, slightlyCrooked: current.slightlyCrooked)
                            proPreviewRequest = ProPreviewRequest(
                                feature: .hangingFrames,
                                previewPhoto: preview
                            ) {
                                manager.setHangingFrame(live.id, HangingFrameSettings(hardware: kind, slightlyCrooked: current.slightlyCrooked))
                            }
                        } else {
                            let updated = HangingFrameSettings(hardware: kind, slightlyCrooked: current.slightlyCrooked)
                            manager.setHangingFrame(live.id, updated.isActive ? updated : nil)
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text(kind.displayName)
                                .font(.caption)
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Spacer(minLength: 2)
                            if isLocked { ProBadge() } else if let freeText { FreeItemBadge(text: "Free").help(freeText) }
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 7)
                        .frame(maxWidth: .infinity)
                        .background(
                            isSelected ? Color.accentColor.opacity(0.12) : Color(nsColor: .controlBackgroundColor),
                            in: RoundedRectangle(cornerRadius: 7)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 7)
                                .stroke(isSelected ? Color.accentColor : Color.secondary.opacity(0.2), lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(isLocked ? "\(kind.displayName), Pro feature" : kind.displayName)
                }
            }

            if current.isActive && proStore.hasAccess(to: .hangingHardware(current.hardware)) {
                Toggle("Slightly crooked", isOn: Binding(
                    get: { current.slightlyCrooked },
                    set: { crooked in
                        manager.setHangingFrame(live.id, HangingFrameSettings(hardware: current.hardware, slightlyCrooked: crooked))
                    }
                ))
                .toggleStyle(.checkbox)
                .font(.caption)
            }

            Text("Hanging frames swing gently when dragged and released.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var filmLabControls: some View {
        let currentFilm = live.filmLab
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Film Lab")
                    .font(.subheadline.weight(.semibold))
                if !proStore.hasProAccess && !categoryHasFreeItems(.filmLab) { ProBadge() }
                Spacer()
                if currentFilm != nil {
                    Button("Off") {
                        manager.setFilmLab(live.id, nil)
                    }
                    .controlSize(.mini)
                }
            }

            if live.resolvedFrameMaterial != .none {
                Text("Film Lab replaces Frame Material.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if let mode = live.subjectEffect?.mode, mode != .none {
                Text(mode == .depthParallax ? "Film Lab replaces 3D depth." : "Film Lab replaces Sticker cutout.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                ForEach(FilmStockKind.allCases, id: \.self) { stock in
                    let isSelected = currentFilm?.stock == stock
                    let isLocked = !proStore.hasAccess(to: .filmStock(stock))
                    let freeText = proStore.freeBadgeText(for: .filmStock(stock))
                    Button {
                        let speed = currentFilm?.developSpeed ?? .oneMinute
                        let nextFilm = FilmLabSettings(
                            stock: stock,
                            developSpeed: speed,
                            exposureStartedAt: Date(),
                            shakeBoost: 0,
                            stripFilenames: currentFilm?.stripFilenames ?? [],
                            caption: currentFilm?.caption
                        )
                        if isLocked {
                            var preview = live
                            preview.frameMaterial = nil
                            preview.filmLab = nextFilm
                            proPreviewRequest = ProPreviewRequest(
                                feature: .filmLab,
                                previewPhoto: preview
                            ) {
                                manager.setFilmLab(live.id, nextFilm)
                            }
                        } else {
                            manager.setFilmLab(live.id, nextFilm)
                        }
                    } label: {
                        VStack(spacing: 5) {
                            filmPreviewTile(stock)
                            HStack(spacing: 4) {
                                Text(stock.displayName)
                                    .font(.caption)
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                if isLocked { ProBadge() } else if let freeText { FreeItemBadge(text: "Free").help(freeText) }
                            }
                        }
                        .padding(6)
                        .frame(maxWidth: .infinity)
                        .background(
                            isSelected ? Color.accentColor.opacity(0.1) : Color.clear,
                            in: RoundedRectangle(cornerRadius: 8)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8)
                                .stroke(isSelected ? Color.accentColor : Color.secondary.opacity(0.2), lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(isLocked ? "\(stock.displayName), Pro feature" : stock.displayName)
                }
            }

            if let film = currentFilm, proStore.hasAccess(to: .filmStock(film.stock)) {
                SettingRow("Develop") {
                    Picker("", selection: Binding(
                        get: { film.developSpeed },
                        set: { newSpeed in
                            let updated = FilmLabSettings(
                                stock: film.stock,
                                developSpeed: newSpeed,
                                exposureStartedAt: Date(),
                                shakeBoost: 0,
                                stripFilenames: film.stripFilenames,
                                caption: film.caption
                            )
                            manager.setFilmLab(live.id, updated)
                        }
                    )) {
                        ForEach(FilmDevelopSpeed.allCases, id: \.self) { speed in
                            Text(speed.displayName).tag(speed)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .controlSize(.small)
                    .accessibilityLabel("Film develop speed")
                }

                SettingRow("Caption") {
                    TextField("Handwritten caption on bottom border", text: Binding(
                        get: { film.caption ?? "" },
                        set: { newCaption in
                            let updated = FilmLabSettings(
                                stock: film.stock,
                                developSpeed: film.developSpeed,
                                exposureStartedAt: film.exposureStartedAt,
                                shakeBoost: film.shakeBoost,
                                stripFilenames: film.stripFilenames,
                                caption: newCaption
                            )
                            manager.setFilmLab(live.id, updated)
                        }
                    ))
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.small)
                    .accessibilityLabel("Film print caption")
                }

                HStack {
                    Button("Develop Again") {
                        let fresh = FilmLabSettings(
                            stock: film.stock,
                            developSpeed: film.developSpeed,
                            exposureStartedAt: Date(),
                            shakeBoost: 0,
                            stripFilenames: film.stripFilenames,
                            caption: film.caption
                        )
                        manager.setFilmLab(live.id, fresh)
                    }
                    .controlSize(.small)
                    Spacer()
                }
            }

            Text("Drop a photo onto a Film widget to develop it like an instant print. Drag-shaking speeds it up.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var subjectCutoutControls: some View {
        let current = live.subjectEffect ?? SubjectEffectSettings()
        let isLocked = !proStore.hasProAccess && !categoryHasFreeItems(.subjectCutout)
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Cutout & 3D Depth")
                    .font(.subheadline.weight(.semibold))
                if isLocked { ProBadge() }
                Spacer()
            }

            SettingRow("Mode") {
                Picker("", selection: Binding(
                    get: { current.mode },
                    set: { newMode in
                        var next = current
                        next.mode = newMode
                        if newMode.requiresPro && !proStore.hasAccess(to: .subjectEffect(newMode)) {
                            var preview = live
                            preview.subjectEffect = next
                            proPreviewRequest = ProPreviewRequest(
                                feature: .subjectCutoutAndParallax,
                                previewPhoto: preview
                            ) {
                                manager.setSubjectEffect(live.id, next)
                            }
                        } else {
                            manager.setSubjectEffect(live.id, newMode == .none ? nil : next)
                        }
                    }
                )) {
                    ForEach(SubjectEffectMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)
                .accessibilityLabel("Subject cutout and depth mode")
            }

            if current.mode == .cutoutSticker && proStore.hasAccess(to: .subjectEffect(.cutoutSticker)) {
                Toggle("Die-cut sticker edge", isOn: Binding(
                    get: { current.stickerOutlineEnabled },
                    set: { enabled in
                        var next = current
                        next.stickerOutlineEnabled = enabled
                        manager.setSubjectEffect(live.id, next)
                    }
                ))
                .controlSize(.small)

                if current.stickerOutlineEnabled {
                    SettingRow("Edge width") {
                        Slider(
                            value: Binding(
                                get: { Double(current.stickerOutlineWidth) },
                                set: { value in
                                    var next = current
                                    next.stickerOutlineWidth = CGFloat(value)
                                    manager.setSubjectEffect(live.id, next)
                                }
                            ),
                            in: 2...14,
                            step: 1
                        )
                        .accessibilityLabel("Sticker edge width")
                    }
                }
            } else if current.mode == .depthParallax && proStore.hasAccess(to: .subjectEffect(.depthParallax)) {
                SettingRow("Depth") {
                    Slider(
                        value: Binding(
                            get: { Double(current.parallaxStrength) },
                            set: { value in
                                var next = current
                                next.parallaxStrength = CGFloat(value)
                                manager.setSubjectEffect(live.id, next)
                            }
                        ),
                        in: 0.25...1.5
                    )
                    .accessibilityLabel("3D parallax depth strength")
                }
            }

            Text("Separates the subject on device with Apple Vision. 3D depth stays still when Reduce Motion is enabled.")
                .font(.caption)
                .foregroundStyle(.secondary)

            subjectCutoutDetectionStatusLine

            if live.filmLab != nil {
                Text("Sticker cutout and 3D depth replace Film Lab.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if live.resolvedFrameMaterial != .none {
                Text("Sticker cutout replaces Frame Material.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if live.hangingFrame != nil, live.subjectEffect?.mode == .cutoutSticker {
                Text("Hanging hardware is hidden on stickers, which have no corners to hold.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .task(id: subjectDetectionTaskKey) {
            await runSubjectCutoutDetection()
        }
    }

    private var backNoteControls: some View {
        let current = live.backNote ?? PhotoBackNote()
        // Flipping is free for everyone; writing on the back is the Pro note feature.
        let isLocked = !proStore.hasAccess(to: .feature(.backNotes))
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Back-of-Photo Note")
                    .font(.subheadline.weight(.semibold))
                if isLocked { ProBadge() }
                Spacer()
                Button("Flip Frame") {
                    manager.toggleBackNoteFlip(live.id)
                }
                .controlSize(.small)
                .accessibilityLabel("Flip photo frame between front and back note")
            }

            if isLocked {
                Text("Anyone can flip a frame over. Arras Pro lets you write a date, place and short memory on the back.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Write on the Back…") {
                    var preview = live
                    var sample = current
                    if !sample.hasContent {
                        sample.dateLabel = Date().formatted(date: .long, time: .omitted)
                        sample.text = "A day worth keeping."
                    }
                    preview.backNote = sample
                    proPreviewRequest = ProPreviewRequest(feature: .backNotes, previewPhoto: preview) {}
                }
                .controlSize(.small)
            } else {
                SettingRow("Paper") {
                    Picker("", selection: Binding(
                        get: { current.paperStyle },
                        set: { style in
                            var next = current
                            next.paperStyle = style
                            manager.setBackNote(live.id, next)
                        }
                    )) {
                        ForEach(BackNotePaperStyle.allCases) { style in
                            Text(style.displayName).tag(style)
                        }
                    }
                    .labelsHidden()
                    .controlSize(.small)
                    .accessibilityLabel("Back note paper style")
                }

                SettingRow("Date") {
                    TextField("e.g. October 14, 2026", text: Binding(
                        get: { current.dateLabel },
                        set: { value in
                            var next = current
                            next.dateLabel = String(value.prefix(64))
                            manager.setBackNote(live.id, next)
                        }
                    ))
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.small)
                }

                SettingRow("Place") {
                    TextField("e.g. Kyoto", text: Binding(
                        get: { current.locationLabel },
                        set: { value in
                            var next = current
                            next.locationLabel = String(value.prefix(80))
                            manager.setBackNote(live.id, next)
                        }
                    ))
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.small)
                }

                SettingRow("Note") {
                    TextField("Write a memory for the back of this photo", text: Binding(
                        get: { current.text },
                        set: { value in
                            var next = current
                            next.text = String(value.prefix(600))
                            manager.setBackNote(live.id, next)
                        }
                    ), axis: .vertical)
                    .lineLimit(2...4)
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.small)
                }

                Toggle("Handwritten style ink", isOn: Binding(
                    get: { current.useHandwritingFont },
                    set: { enabled in
                        var next = current
                        next.useHandwritingFont = enabled
                        manager.setBackNote(live.id, next)
                    }
                ))
                .controlSize(.small)
            }
        }
    }

    private func filmPreviewTile(_ stock: FilmStockKind) -> some View {
        var preview = live
        preview.frameMaterial = nil
        preview.filmLab = FilmLabSettings(stock: stock, developSpeed: .instant)
        return appearancePreview(preview, size: NSSize(width: 132, height: 72), allowProPreview: true)
            .frame(maxWidth: .infinity)
            .background(Color(nsColor: .underPageBackgroundColor), in: RoundedRectangle(cornerRadius: 5))
            .accessibilityHidden(true)
    }
    #endif
}


/// Uses the desktop's actual layers, including masks, mats, tilt, border and shadows.
/// The source thumbnail already includes reference edits, so never apply them twice.
@MainActor
enum PhotoAppearancePreview {
    private static let renderCache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 48
        cache.totalCostLimit = 16 * 1024 * 1024
        return cache
    }()

    private static func cacheKey(photo: PhotoItem, thumbnail: NSImage, size: NSSize, allowProPreview: Bool) -> NSString {
        var parts: [String] = [
            "\(ObjectIdentifier(thumbnail))",
            "\(Int(thumbnail.size.width))x\(Int(thumbnail.size.height))",
            photo.id.uuidString,
            photo.filename,
            "\(photo.folderImageIndex)",
            photo.frameString,
            photo.reference.renderKey,
            "\(Int(size.width.rounded()))x\(Int(size.height.rounded()))",
            allowProPreview ? "p1" : "p0",
            "\(photo.cornerRadius)|\(photo.shadowEnabled)|\(photo.shadowBlur)|\(photo.shadowOpacity)",
            "\(photo.borderWidth)|\(photo.borderColorHex)|\(photo.borderStyle)|\(photo.borderGradientEnabled)|\(photo.borderGradientColorHex)",
            "\(photo.matWidth)|\(photo.matColorHex)|\(photo.shapeMask)|\(photo.tiltDegrees)|\(photo.vignetteEnabled)",
            "\(photo.focalPoint?.x ?? -1),\(photo.focalPoint?.y ?? -1)|\(photo.folderSizeMode)"
        ]
        #if ARRAS_APP_STORE
        parts.append("pro\(ArrasProStore.shared.entitlementRevision)")
        if let g = photo.googlyEyes, g.isEnabled {
            parts.append("g:\(g.style.rawValue),\(g.scale),\(g.irisColorHex)")
        }
        if photo.resolvedFrameMaterial != .none {
            parts.append("m:\(photo.resolvedFrameMaterial.rawValue)")
        }
        if let h = photo.hangingFrame, h.isActive {
            parts.append("h:\(h.hardware.rawValue),\(h.slightlyCrooked)")
        }
        if let f = photo.filmLab {
            parts.append("f:\(f.stock.rawValue),\(f.caption ?? "")")
        }
        if let s = photo.subjectEffect, s.isActive {
            parts.append("s:\(s.mode.rawValue),\(s.stickerOutlineEnabled),\(s.stickerOutlineWidth)")
        }
        #endif
        return parts.joined(separator: ";") as NSString
    }

    static func image(photo: PhotoItem, thumbnail: NSImage, size: NSSize, allowProPreview: Bool = false) -> NSImage? {
        render(photo: photo, thumbnail: thumbnail, size: size, allowProPreview: allowProPreview,
               keySuffix: "", configure: { _ in })
    }

    #if ARRAS_APP_STORE
    /// Renders with finished Vision results; see `DraggablePhotoView.applyPreviewDetections`.
    static func image(photo: PhotoItem, thumbnail: NSImage, size: NSSize, allowProPreview: Bool,
                      eyePairs: [DetectedEyePair]?, cutout: SubjectCutoutResult?) -> NSImage? {
        let eyes = eyePairs.map { pairs in
            pairs.map { "\($0.leftEyeCenter),\($0.rightEyeCenter),\($0.baseDiameter)" }.joined(separator: "/")
        } ?? "pending"
        let cutoutKey = cutout.map { "\(ObjectIdentifier($0.stickerImage))" } ?? "none"
        return render(photo: photo, thumbnail: thumbnail, size: size, allowProPreview: allowProPreview,
                      keySuffix: ";e:\(eyes);c:\(cutoutKey)") { view in
            view.applyPreviewDetections(eyePairs: eyePairs, cutout: cutout)
        }
    }
    #endif

    private static func render(photo: PhotoItem, thumbnail: NSImage, size: NSSize, allowProPreview: Bool,
                               keySuffix: String, configure: (DraggablePhotoView) -> Void) -> NSImage? {
        let saved = NSRectFromString(photo.frameString).size
        let photoSize = saved.width > 0 && saved.height > 0 ? saved : thumbnail.size
        guard photoSize.width > 0, photoSize.height > 0, size.width > 0, size.height > 0 else { return nil }
        let key = ((cacheKey(photo: photo, thumbnail: thumbnail, size: size, allowProPreview: allowProPreview) as String)
            + keySuffix) as NSString
        if let cached = renderCache.object(forKey: key) {
            return cached
        }
        #if ARRAS_APP_STORE
        let inset = DraggablePhotoView.requiredCanvasInset(
            photoSize: photoSize,
            settings: photo,
            allowProPreview: allowProPreview
        ) + 4
        #else
        let inset = PhotoCanvas.inset(photoSize: photoSize, shadowEnabled: photo.shadowEnabled,
                                     shadowBlur: photo.shadowBlur, matWidth: photo.matWidth,
                                     tiltDegrees: CGFloat(photo.tiltDegrees)) + 4
        #endif
        let canvas = NSSize(width: photoSize.width + inset * 2, height: photoSize.height + inset * 2)
        var settings = photo
        settings.reference = PhotoReferenceSettings()
        let view = DraggablePhotoView(
            frame: NSRect(origin: .zero, size: canvas),
            content: .still(thumbnail),
            locked: true,
            canvasInset: inset,
            settings: settings,
            isPreviewMode: true,
            allowProPreview: allowProPreview
        )
        configure(view)
        guard let layer = view.layer,
              let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2),
                                            pixelsHigh: Int(size.height * 2), bitsPerSample: 8,
                                            samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: bitmap)?.cgContext else { return nil }
        let scale = min(size.width / canvas.width, size.height / canvas.height)
        context.scaleBy(x: 2, y: 2)
        context.translateBy(x: (size.width - canvas.width * scale) / 2, y: (size.height - canvas.height * scale) / 2)
        context.scaleBy(x: scale, y: scale)
        layer.render(in: context)
        let result = NSImage(size: size)
        result.addRepresentation(bitmap)
        let cost = max(1, Int(size.width * 2) * Int(size.height * 2) * 4)
        renderCache.setObject(result, forKey: key, cost: cost)
        return result
    }
}
