import SwiftUI

// MARK: - Pro Badge

/// Compact system-styled capsule marking Pro controls across Settings and inspectors.
struct ProBadge: View {
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        Text("Pro")
            .font(.caption2.weight(.semibold))
            .foregroundStyle(Color.accentColor)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(
                Capsule(style: .continuous)
                    .fill(Color.accentColor.opacity(contrast == .increased ? 0.2 : 0.12))
            )
            .overlay(
                Capsule(style: .continuous)
                    .strokeBorder(
                        Color.accentColor.opacity(contrast == .increased ? 0.55 : 0.28),
                        lineWidth: 0.75
                    )
            )
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Pro feature")
    }
}

// MARK: - Pro Upgrade Sheet

/// Native macOS sheet presenting a live preview of a Pro feature alongside a
/// 14-day free trial and one-time Pro unlock.
struct ProUpgradeSheet<Preview: View>: View {
    let feature: ArrasProFeature
    @ObservedObject var store: ArrasProStore
    var onUnlocked: (() -> Void)?
    private let preview: () -> Preview

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isBusyAction = false

    init(
        feature: ArrasProFeature,
        store: ArrasProStore,
        onUnlocked: (() -> Void)? = nil,
        @ViewBuilder preview: @escaping () -> Preview
    ) {
        self.feature = feature
        self.store = store
        self.onUnlocked = onUnlocked
        self.preview = preview
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    previewSection
                    earlyBuyerOrTrialBanner
                    includedFeaturesSection
                    actionsSection
                    feedbackSection
                }
                .padding(20)
            }
            Divider()
            footer
        }
        .frame(width: 480, height: Constants.editorHeight(620))
        .task {
            let isTestHost = ProcessInfo.processInfo.environment["ARRAS_UNIT_TESTING"] == "1"
            guard !isTestHost, store.proProduct == nil else { return }
            await store.loadProducts()
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: store.hasProAccess)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: store.errorMessage)
    }

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(feature.title)
                        .font(.headline)
                        .accessibilityAddTraits(.isHeader)
                    ProBadge()
                }
                Text(feature.summary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(20)
    }

    // MARK: - Live Preview Area

    private var previewSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Live preview")
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader)

            preview()
                .frame(maxWidth: .infinity, minHeight: 132)
                .padding(12)
                .settingsSectionSurface()
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(feature.title) live preview")
    }

    // MARK: - Status Banner

    @ViewBuilder
    private var earlyBuyerOrTrialBanner: some View {
        if let message = store.earlyBuyerMessage {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "checkmark.seal.fill")
                    .foregroundStyle(Color.accentColor)
                    .accessibilityHidden(true)
                Text(message)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .settingsSectionSurface()
            .accessibilityIdentifier("pro-early-buyer-message")
        } else if store.hasPurchasedPro {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(Color.accentColor)
                    .accessibilityHidden(true)
                Text("Arras Pro is unlocked on this Mac.")
                    .font(.callout)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .settingsSectionSurface()
        } else if store.isTrialActive {
            let days = store.trialDaysRemaining
            let dayUnit = days == 1 ? "day" : "days"
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "clock")
                    .foregroundStyle(Color.accentColor)
                    .accessibilityHidden(true)
                Text("Free trial active: \(days) \(dayUnit) remaining. Unlock once to keep Pro permanently.")
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .settingsSectionSurface()
            .accessibilityIdentifier("pro-trial-status")
        }
    }

    // MARK: - Included Features

    private var includedFeaturesSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("What Arras Pro includes")
                .font(.subheadline.weight(.semibold))
                .accessibilityAddTraits(.isHeader)

            VStack(alignment: .leading, spacing: 8) {
                ForEach(ArrasProFeature.allCases) { item in
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: Self.iconName(for: item))
                            .font(.system(size: 12))
                            .foregroundStyle(item == feature ? Color.accentColor : .secondary)
                            .frame(width: 16, alignment: .center)
                            .padding(.top, 1)
                            .accessibilityHidden(true)

                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.title)
                                .font(.system(size: 12, weight: item == feature ? .semibold : .medium))
                            Text(item.summary)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }

            Divider().padding(.vertical, 2)

            Text("Includes 4 starter AI credits for upcoming tools, new festival decorations at no extra cost, and Universal Purchase for Mac and the upcoming iOS companion. One-time purchase, no subscription.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .settingsSectionSurface()
    }

    // MARK: - Primary & Secondary Actions

    @ViewBuilder
    private var actionsSection: some View {
        if !store.hasPurchasedPro && !store.isEarlyBuyer {
            VStack(alignment: .leading, spacing: 10) {
                if store.canStartFreeTrial {
                    Button {
                        startFreeTrial()
                    } label: {
                        Text("Try Pro free for 14 days")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .keyboardShortcut(.defaultAction)
                    .disabled(isBusyAction || store.isPurchasing || store.isRestoring)
                    .accessibilityIdentifier("pro-try-free")
                    .accessibilityHint("Starts a 14-day free trial of all Pro features with no automatic charge")

                    Button {
                        purchasePro()
                    } label: {
                        HStack(spacing: 8) {
                            if store.isPurchasing {
                                ProgressView().controlSize(.small)
                            }
                            Text("Unlock Pro, \(store.proDisplayPrice)")
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                    .disabled(isBusyAction || store.isPurchasing || store.isRestoring)
                    .accessibilityIdentifier("pro-unlock")
                    .accessibilityHint("Buys Arras Pro permanently as a one-time Mac App Store purchase")
                } else {
                    Button {
                        purchasePro()
                    } label: {
                        HStack(spacing: 8) {
                            if store.isPurchasing {
                                ProgressView().controlSize(.small)
                            }
                            Text("Unlock Pro, \(store.proDisplayPrice)")
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .keyboardShortcut(.defaultAction)
                    .disabled(isBusyAction || store.isPurchasing || store.isRestoring)
                    .accessibilityIdentifier("pro-unlock")
                    .accessibilityHint("Buys Arras Pro permanently as a one-time Mac App Store purchase")
                }

                if store.isTwentyPercentDiscountActive,
                   let code = MigrationOfferPolicy.activeOfferCode() {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("20% off with code \(code) until December 25 only.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("pro-offer-deadline-note")
                        Spacer(minLength: 8)
                        Button("Redeem Offer Code…") {
                            store.presentOfferCodeRedeemSheet()
                        }
                        .buttonStyle(.link)
                        .font(.caption)
                        .accessibilityIdentifier("pro-redeem-offer")
                        .accessibilityHint("Opens the Mac App Store code redemption screen with the offer code")
                    }
                    .padding(.top, 2)
                }
            }
        }
    }

    // MARK: - Feedback

    @ViewBuilder
    private var feedbackSection: some View {
        if let error = store.errorMessage {
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .accessibilityHidden(true)
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityIdentifier("pro-error-message")
        } else if let status = store.statusMessage {
            Text(status)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("pro-status-message")
        }
    }

    // MARK: - Footer

    private var footer: some View {
        HStack(spacing: 12) {
            Button {
                restorePurchases()
            } label: {
                HStack(spacing: 6) {
                    if store.isRestoring {
                        ProgressView().controlSize(.small)
                    }
                    Text("Restore Purchases")
                }
            }
            .disabled(isBusyAction || store.isPurchasing || store.isRestoring)
            .accessibilityIdentifier("pro-restore")
            .accessibilityHint("Checks your Apple Account for a previous Arras Pro purchase or early-buyer receipt")

            Spacer()

            Button(store.hasPurchasedPro || store.isEarlyBuyer ? "Done" : "Not Now") {
                dismiss()
            }
            .keyboardShortcut(.cancelAction)
            .accessibilityIdentifier("pro-not-now")
        }
        .padding(16)
    }

    // MARK: - Actions

    private func startFreeTrial() {
        isBusyAction = true
        Task { @MainActor in
            defer { isBusyAction = false }
            if await store.startFreeTrialWithStoreKit() {
                onUnlocked?()
                dismiss()
            }
        }
    }

    private func purchasePro() {
        isBusyAction = true
        Task { @MainActor in
            defer { isBusyAction = false }
            let outcome = await store.purchasePro()
            if outcome == .purchased {
                onUnlocked?()
                dismiss()
            }
        }
    }

    private func restorePurchases() {
        isBusyAction = true
        Task { @MainActor in
            defer { isBusyAction = false }
            await store.restorePurchases()
            if store.hasPurchasedPro || store.isEarlyBuyer {
                onUnlocked?()
            }
        }
    }

    // MARK: - Feature Icons

    private static func iconName(for feature: ArrasProFeature) -> String {
        switch feature {
        case .decorations: return "snowflake"
        case .filmLab: return "camera.filters"
        case .hangingFrames: return "pin"
        case .frameMaterials: return "square.on.square"
        case .googlyEyesStyles: return "eye"
        case .subjectCutoutAndParallax: return "square.3.layers.3d"
        case .backNotes: return "note.text"
        case .smartSetups: return "rectangle.stack.badge.play"
        }
    }
}

// MARK: - Default Live Preview Extension

extension ProUpgradeSheet where Preview == ProFeatureDefaultPreview {
    init(
        feature: ArrasProFeature,
        store: ArrasProStore,
        onUnlocked: (() -> Void)? = nil
    ) {
        self.init(feature: feature, store: store, onUnlocked: onUnlocked) {
            ProFeatureDefaultPreview(feature: feature)
        }
    }
}

/// Built-in minimalist preview shown when a caller opens `ProUpgradeSheet` without custom preview content.
struct ProFeatureDefaultPreview: View {
    let feature: ArrasProFeature

    var body: some View {
        HStack(spacing: 16) {
            previewGraphic
                .frame(width: 112, height: 96)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 6) {
                Text(feature.title)
                    .font(.subheadline.weight(.semibold))
                Text(previewCaption)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var previewGraphic: some View {
        switch feature {
        case .decorations:
            ZStack(alignment: .top) {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color(nsColor: .windowBackgroundColor))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.14), lineWidth: 1)
                    )
                VStack(spacing: 6) {
                    HStack(spacing: 10) {
                        ForEach(0..<4, id: \.self) { index in
                            Circle()
                                .fill(index.isMultiple(of: 2) ? Color.orange.opacity(0.85) : Color.yellow.opacity(0.85))
                                .frame(width: 7, height: 7)
                        }
                    }
                    .padding(.top, 8)
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(Color.accentColor.opacity(0.18))
                        .frame(width: 72, height: 52)
                        .overlay(
                            Image(systemName: "snowflake")
                                .foregroundStyle(Color.accentColor)
                        )
                }
            }
        case .filmLab:
            VStack(spacing: 6) {
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(Color.accentColor.opacity(0.22))
                    .frame(width: 72, height: 56)
                    .overlay(
                        Image(systemName: "photo")
                            .foregroundStyle(Color(red: 0.34, green: 0.34, blue: 0.38))
                    )
                Text("Summer 2026")
                    .font(.system(size: 8.5, weight: .medium, design: .serif))
                    .italic()
                    .foregroundStyle(Color(red: 0.28, green: 0.26, blue: 0.24))
                Spacer(minLength: 0)
            }
            .padding(.top, 8)
            .padding(.horizontal, 8)
            .frame(width: 88, height: 92)
            .background(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(Color.white)
                    .shadow(color: .black.opacity(0.14), radius: 3, y: 1)
            )
        case .hangingFrames:
            VStack(spacing: 0) {
                Circle()
                    .fill(Color.secondary)
                    .frame(width: 7, height: 7)
                Path { path in
                    path.move(to: CGPoint(x: 56, y: 0))
                    path.addLine(to: CGPoint(x: 24, y: 18))
                    path.move(to: CGPoint(x: 56, y: 0))
                    path.addLine(to: CGPoint(x: 88, y: 18))
                }
                .stroke(Color.secondary.opacity(0.7), lineWidth: 1.2)
                .frame(width: 112, height: 18)
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(Color.accentColor.opacity(0.18))
                    .frame(width: 74, height: 58)
                    .overlay(
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.25), lineWidth: 2)
                    )
            }
        case .frameMaterials:
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(Color(red: 0.36, green: 0.24, blue: 0.16))
                .frame(width: 88, height: 76)
                .padding(4)
                .overlay {
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(Color(nsColor: .windowBackgroundColor))
                        .frame(width: 66, height: 54)
                        .overlay(
                            Image(systemName: "photo")
                                .foregroundStyle(.secondary)
                        )
                }
        case .googlyEyesStyles:
            HStack(spacing: 10) {
                ForEach(0..<2, id: \.self) { index in
                    ZStack {
                        Circle()
                            .fill(Color.white)
                            .overlay(Circle().strokeBorder(Color.primary.opacity(0.25), lineWidth: 1))
                        Circle()
                            .fill(Color.accentColor)
                            .frame(width: 12, height: 12)
                            .offset(x: index == 0 ? 4 : -4, y: 2)
                    }
                    .frame(width: 34, height: 34)
                }
            }
        case .subjectCutoutAndParallax:
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [Color.accentColor.opacity(0.18), Color.secondary.opacity(0.12)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
                    )
                    .frame(width: 78, height: 64)
                    .offset(x: -7, y: 6)

                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.white)
                    .frame(width: 46, height: 54)
                    .overlay(
                        Image(systemName: "person.fill")
                            .font(.system(size: 26))
                            .foregroundStyle(Color.accentColor)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.75)
                    )
                    .shadow(color: .black.opacity(0.16), radius: 4, x: 0, y: 2)
                    .offset(x: 9, y: -5)
            }
        case .backNotes:
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Oct 14 · Kyoto")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(Color(red: 0.24, green: 0.21, blue: 0.18))
                    Spacer(minLength: 0)
                    RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                        .strokeBorder(Color(red: 0.56, green: 0.51, blue: 0.44), lineWidth: 0.75)
                        .frame(width: 11, height: 13)
                }
                RoundedRectangle(cornerRadius: 1)
                    .fill(Color(red: 0.28, green: 0.25, blue: 0.21).opacity(0.32))
                    .frame(height: 2)
                RoundedRectangle(cornerRadius: 1)
                    .fill(Color(red: 0.28, green: 0.25, blue: 0.21).opacity(0.24))
                    .frame(width: 58, height: 2)
                RoundedRectangle(cornerRadius: 1)
                    .fill(Color(red: 0.28, green: 0.25, blue: 0.21).opacity(0.24))
                    .frame(width: 44, height: 2)
            }
            .padding(10)
            .frame(width: 92, height: 76, alignment: .topLeading)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color(red: 0.98, green: 0.96, blue: 0.91))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(Color.black.opacity(0.12), lineWidth: 0.75)
                    )
                    .shadow(color: .black.opacity(0.12), radius: 2.5, y: 1)
            )
        case .smartSetups:
            HStack(spacing: 6) {
                VStack(spacing: 5) {
                    Image(systemName: "sun.max.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(.orange)
                    HStack(spacing: 3) {
                        RoundedRectangle(cornerRadius: 2).fill(Color.accentColor.opacity(0.35)).frame(width: 12, height: 16)
                        RoundedRectangle(cornerRadius: 2).fill(Color.secondary.opacity(0.28)).frame(width: 12, height: 12)
                    }
                }
                .frame(width: 42, height: 54)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color(red: 0.96, green: 0.96, blue: 0.98))
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.75)
                        )
                )

                Image(systemName: "arrow.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)

                VStack(spacing: 5) {
                    Image(systemName: "moon.stars.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(Color.accentColor)
                    HStack(spacing: 3) {
                        RoundedRectangle(cornerRadius: 2).fill(Color.accentColor.opacity(0.45)).frame(width: 14, height: 14)
                        RoundedRectangle(cornerRadius: 2).fill(Color.white.opacity(0.28)).frame(width: 10, height: 16)
                    }
                }
                .frame(width: 42, height: 54)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color(red: 0.16, green: 0.18, blue: 0.24))
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.16), lineWidth: 0.75)
                        )
                )
            }
        }
    }

    private var previewCaption: String {
        switch feature {
        case .decorations:
            return "Snow, string lights, Diwali diyas, Holi dust, cobwebs, petals, leaves and monsoon rain."
        case .filmLab:
            return "Six analog film stocks with instant, 1-minute shake-to-develop, or next-morning reveal, plus optional chin captions."
        case .hangingFrames:
            return "Nail and string, washi tape, pushpins, magnets or clips with natural swing on release."
        case .frameMaterials:
            return "Walnut, brass, gallery white, 35mm film strip, postage stamp and torn paper edges."
        case .googlyEyesStyles:
            return "Sleepy blink, cross-eyed, eyes that watch each other, plus custom size and iris colour."
        case .subjectCutoutAndParallax:
            return "Lift foreground subjects on device into floating stickers with die-cut edges, or enable pointer-driven 3D depth parallax."
        case .backNotes:
            return "Flip any photo frame over to read or write a date, place and short memory note on archival paper."
        case .smartSetups:
            return "Switch saved setups automatically with Light and Dark appearance, daytime and evening hours, or macOS Focus filters."
        }
    }
}
