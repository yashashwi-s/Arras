import SwiftUI
import AppKit

/// Photo-first styling: compare complete looks, then fine-tune individual controls.
#if ARRAS_APP_STORE
enum FrameInspectorTab: String, Hashable {
    case looks
    case effects
    case adjust
}

extension Notification.Name {
    /// Posted with `userInfo["photoID"] as? UUID` and optional `userInfo["tab"] as? FrameInspectorTab`
    /// to open `FrameInspector` in the Settings window from menus or desktop actions.
    static let openArrasFrameInspector = Notification.Name("ArrasOpenFrameInspector")
}
#endif

struct FrameInspector: View {
    let item: PhotoItem
    @ObservedObject var manager: PhotoManager
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var showingAdvanced = false
    #if ARRAS_APP_STORE
    private struct ProPreviewRequest: Identifiable {
        let id = UUID()
        let feature: ArrasProFeature
        let previewPhoto: PhotoItem
        let onUnlocked: () -> Void
    }
    @State private var selectedTab: FrameInspectorTab
    @State private var proPreviewRequest: ProPreviewRequest?
    @ObservedObject private var proStore = ArrasProStore.shared

    init(item: PhotoItem, manager: PhotoManager, initialTab: FrameInspectorTab? = nil) {
        self.item = item
        self.manager = manager
        let resolved: FrameInspectorTab
        if let initialTab {
            resolved = initialTab
        } else if item.googlyEyes?.isEnabled == true
            || item.subjectEffect?.isActive == true
            || item.resolvedFrameMaterial != .none
            || item.hangingFrame != nil
            || item.filmLab != nil
            || item.backNote?.hasContent == true {
            resolved = .effects
        } else {
            resolved = .looks
        }
        _selectedTab = State(initialValue: resolved)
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

            appearancePreview(live, size: NSSize(width: 500, height: 164))
                .frame(maxWidth: .infinity).padding(.vertical, 8)
                .background(Color(nsColor: .underPageBackgroundColor))
                .accessibilityLabel("Live appearance preview")
            Text("Changes appear on your desktop as you edit.")
                .font(.caption).foregroundStyle(.secondary)
                .padding(.horizontal, 20).padding(.vertical, 8)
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
                    .accessibilityHint("Opens a confirmation before returning every frame setting to the Plain preset")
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
        .frame(width: 560, height: Constants.editorHeight(670))
        .focusSection()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("frame-inspector")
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
            Text("All shape, shadow, mat, border, fade and tilt changes will return to the Plain preset.")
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
        .onExitCommand { dismiss() }
    }

    @ViewBuilder
    private func appearancePreview(_ photo: PhotoItem, size: NSSize, allowProPreview: Bool = false) -> some View {
        if let thumbnail = manager.thumbnail(for: photo, size: 600),
           let rendered = PhotoAppearancePreview.image(
               photo: photo,
               thumbnail: thumbnail,
               size: size,
               allowProPreview: allowProPreview
           ) {
            Image(nsImage: rendered).resizable().frame(width: size.width, height: size.height)
        } else {
            Image(systemName: "photo").frame(width: size.width, height: size.height).foregroundStyle(.secondary)
        }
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
            .accessibilityLabel("Mat colour")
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
            .accessibilityLabel("Border colour")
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
            .help("Sweeps from the border colour to a second colour instead of one flat colour")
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
            .accessibilityLabel("Second border colour")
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
    // MARK: - App Store Effects (Googly Eyes, Frame Materials, Hanging, Film Lab)

    @ViewBuilder
    private var appStoreEffectsSection: some View {
        googlyEyesControls
        Divider().padding(.vertical, 2)
        subjectCutoutControls
        Divider().padding(.vertical, 2)
        frameMaterialControls
        Divider().padding(.vertical, 2)
        hangingFrameControls
        Divider().padding(.vertical, 2)
        filmLabControls
        Divider().padding(.vertical, 2)
        backNoteControls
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

            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 2), spacing: 8) {
                ForEach(GooglyEyeStyle.allCases, id: \.self) { style in
                    let isSelected = current.isEnabled && current.style == style
                    let isLocked = style.requiresPro && !proStore.hasProAccess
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
                    if proStore.hasProAccess {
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
                    if !proStore.hasProAccess { ProBadge() }
                }

                SettingRow("Iris") {
                    HStack(spacing: 8) {
                        if proStore.hasProAccess {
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
                            .accessibilityLabel("Googly eye iris colour")
                        } else {
                            Button("Custom Iris Colour…") {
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
                    if !proStore.hasProAccess { ProBadge() }
                }
            }
        }
    }

    private var frameMaterialControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Frame Material")
                    .font(.subheadline.weight(.semibold))
                if !proStore.hasProAccess { ProBadge() }
                Spacer()
            }

            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                ForEach(FrameMaterialStyle.allCases, id: \.self) { material in
                    let isSelected = live.filmLab == nil && live.resolvedFrameMaterial == material
                    let isLocked = material.requiresPro && !proStore.hasProAccess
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
                                if isLocked { ProBadge() }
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
                if !proStore.hasProAccess { ProBadge() }
                Spacer()
            }

            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                ForEach(HangingHardwareKind.allCases, id: \.self) { kind in
                    let isSelected = current.hardware == kind
                    let isLocked = kind.requiresPro && !proStore.hasProAccess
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
                            if isLocked { ProBadge() }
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

            if current.isActive && proStore.hasProAccess {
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
                if !proStore.hasProAccess { ProBadge() }
                Spacer()
                if currentFilm != nil && proStore.hasProAccess {
                    Button("Off") {
                        manager.setFilmLab(live.id, nil)
                    }
                    .controlSize(.mini)
                }
            }

            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                ForEach(FilmStockKind.allCases, id: \.self) { stock in
                    let isSelected = currentFilm?.stock == stock
                    let isLocked = !proStore.hasProAccess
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
                                if isLocked { ProBadge() }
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

            if let film = currentFilm, proStore.hasProAccess {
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
        let isLocked = !proStore.hasProAccess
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
                        if newMode.requiresPro && isLocked {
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

            if current.mode == .cutoutSticker && !isLocked {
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
            } else if current.mode == .depthParallax && !isLocked {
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
        }
    }

    private var backNoteControls: some View {
        let current = live.backNote ?? PhotoBackNote()
        let isLocked = !proStore.hasProAccess
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Back-of-Photo Note")
                    .font(.subheadline.weight(.semibold))
                if isLocked { ProBadge() }
                Spacer()
                Button("Flip Frame") {
                    if isLocked {
                        var preview = live
                        preview.backNote = current
                        proPreviewRequest = ProPreviewRequest(
                            feature: .backNotes,
                            previewPhoto: preview
                        ) {
                            manager.toggleBackNoteFlip(live.id)
                        }
                    } else {
                        manager.toggleBackNoteFlip(live.id)
                    }
                }
                .controlSize(.small)
                .accessibilityLabel("Flip photo frame between front and back note")
            }

            if isLocked {
                Text("Flip any desktop frame over to read or write a date, place and short memory note on archival paper.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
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
    static func image(photo: PhotoItem, thumbnail: NSImage, size: NSSize, allowProPreview: Bool = false) -> NSImage? {
        let saved = NSRectFromString(photo.frameString).size
        let photoSize = saved.width > 0 && saved.height > 0 ? saved : thumbnail.size
        guard photoSize.width > 0, photoSize.height > 0, size.width > 0, size.height > 0 else { return nil }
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
        return result
    }
}
