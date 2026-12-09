import SwiftUI

// MARK: - Pro Badge

/// Compact system-styled capsule marking Pro controls across Settings and inspectors.
struct ProBadge: View {
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let capsule = Capsule(style: .continuous)
        Text("Pro")
            .font(.caption2.weight(.semibold))
            .foregroundStyle(Color.accentColor)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(capsule.fill(Color.accentColor.opacity(contrast == .increased ? 0.2 : 0.12)))
            .overlay(capsule.strokeBorder(Color.accentColor.opacity(contrast == .increased ? 0.55 : 0.28), lineWidth: 0.75))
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

    private var isBusy: Bool { isBusyAction || store.isPurchasing || store.isRestoring }
    private var ownsProPermanently: Bool { store.hasPurchasedPro || store.isEarlyBuyer }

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

    // MARK: - Sections

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(feature.title).font(.headline).accessibilityAddTraits(.isHeader)
                ProBadge()
                Spacer(minLength: 0)
            }
            Text(feature.summary)
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(20)
    }

    private var previewSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Live preview")
                .font(.caption.weight(.medium)).foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader)
            preview()
                .frame(maxWidth: .infinity, minHeight: 120)
                .padding(12)
                .settingsSectionSurface()
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(feature.title) live preview")
    }

    @ViewBuilder
    private var earlyBuyerOrTrialBanner: some View {
        if let message = store.earlyBuyerMessage {
            statusBanner(icon: "checkmark.seal.fill", text: message)
                .accessibilityIdentifier("pro-early-buyer-message")
        } else if store.hasPurchasedPro {
            statusBanner(icon: "checkmark.circle.fill", text: "Arras Pro is unlocked on this Mac.")
        } else if store.isTrialActive {
            let days = store.trialDaysRemaining
            statusBanner(
                icon: "clock",
                text: "Free trial active: \(days) \(days == 1 ? "day" : "days") remaining. Unlock once to keep Pro permanently."
            )
            .accessibilityIdentifier("pro-trial-status")
        }
    }

    private func statusBanner(icon: String, text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: icon).foregroundStyle(Color.accentColor).accessibilityHidden(true)
            Text(text).font(.callout).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .settingsSectionSurface()
    }

    private var includedFeaturesSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("What Arras Pro includes")
                .font(.subheadline.weight(.semibold))
                .accessibilityAddTraits(.isHeader)

            VStack(alignment: .leading, spacing: 8) {
                ForEach(ArrasProFeature.allCases) { item in
                    let isSelected = item == feature
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: Self.iconName(for: item))
                            .font(.system(size: 12))
                            .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                            .frame(width: 16).padding(.top, 1)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.title).font(.system(size: 12, weight: isSelected ? .semibold : .medium))
                            Text(item.summary).font(.caption).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }

            Divider().padding(.vertical, 2)

            Text("Includes 4 starter AI credits for upcoming tools, new festival decorations at no extra cost, and Universal Purchase for Mac and the upcoming iOS companion. One-time purchase, no subscription.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .settingsSectionSurface()
    }

    @ViewBuilder
    private var actionsSection: some View {
        if !ownsProPermanently {
            VStack(alignment: .leading, spacing: 10) {
                if store.canStartFreeTrial {
                    Button {
                        runAction(dismissOnSuccess: true) { await store.startFreeTrialWithStoreKit() }
                    } label: {
                        Text("Try Pro free for 14 days").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent).controlSize(.large)
                    .keyboardShortcut(.defaultAction).disabled(isBusy)
                    .accessibilityIdentifier("pro-try-free")
                    .accessibilityHint("Starts a 14-day free trial of all Pro features with no automatic charge")

                    unlockButton(isPrimary: false)
                } else {
                    unlockButton(isPrimary: true).keyboardShortcut(.defaultAction)
                }

                if store.isTwentyPercentDiscountActive, let code = MigrationOfferPolicy.activeOfferCode() {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("20% off with code \(code) until December 25 only.")
                            .font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("pro-offer-deadline-note")
                        Spacer(minLength: 8)
                        Button("Redeem Offer Code…") { _ = store.presentOfferCodeRedeemSheet() }
                            .buttonStyle(.link).font(.caption)
                            .accessibilityIdentifier("pro-redeem-offer")
                            .accessibilityHint("Opens the Mac App Store code redemption screen with the offer code")
                    }
                    .padding(.top, 2)
                }
            }
        }
    }

    @ViewBuilder
    private func unlockButton(isPrimary: Bool) -> some View {
        let button = Button {
            runAction(dismissOnSuccess: true) { await store.purchasePro() == .purchased }
        } label: {
            HStack(spacing: 8) {
                if store.isPurchasing { ProgressView().controlSize(.small) }
                Text("Unlock Pro, \(store.proDisplayPrice)")
            }
            .frame(maxWidth: .infinity)
        }
        .controlSize(.large).disabled(isBusy)
        .accessibilityIdentifier("pro-unlock")
        .accessibilityHint("Buys Arras Pro permanently as a one-time Mac App Store purchase")

        if isPrimary { button.buttonStyle(.borderedProminent) } else { button.buttonStyle(.bordered) }
    }

    @ViewBuilder
    private var feedbackSection: some View {
        if let error = store.errorMessage {
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange).accessibilityHidden(true)
                Text(error).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityIdentifier("pro-error-message")
        } else if let status = store.statusMessage {
            Text(status).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("pro-status-message")
        }
    }

    private var footer: some View {
        HStack(spacing: 12) {
            Button {
                runAction(dismissOnSuccess: false) {
                    await store.restorePurchases()
                    return ownsProPermanently
                }
            } label: {
                HStack(spacing: 6) {
                    if store.isRestoring { ProgressView().controlSize(.small) }
                    Text("Restore Purchases")
                }
            }
            .disabled(isBusy)
            .accessibilityIdentifier("pro-restore")
            .accessibilityHint("Checks your Apple Account for a previous Arras Pro purchase or early-buyer receipt")

            Spacer()

            Button(ownsProPermanently ? "Done" : "Not Now") { dismiss() }
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier("pro-not-now")
        }
        .padding(16)
    }

    // MARK: - Helpers

    private func runAction(dismissOnSuccess: Bool, _ work: @escaping @MainActor () async -> Bool) {
        isBusyAction = true
        Task { @MainActor in
            defer { isBusyAction = false }
            if await work() {
                onUnlocked?()
                if dismissOnSuccess { dismiss() }
            }
        }
    }

    fileprivate static func iconName(for feature: ArrasProFeature) -> String {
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

// MARK: - Default Live Preview

extension ProUpgradeSheet where Preview == ProFeatureDefaultPreview {
    init(feature: ArrasProFeature, store: ArrasProStore, onUnlocked: (() -> Void)? = nil) {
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
            previewBadge
                .frame(width: 96, height: 84)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 5) {
                Text(feature.title).font(.subheadline.weight(.semibold))
                Text(previewCaption)
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var previewBadge: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        let (tint, secondaryIcon) = badgeAccent
        return ZStack {
            shape.fill(tint.opacity(0.12))
            shape.strokeBorder(tint.opacity(0.28), lineWidth: 1)
            VStack(spacing: 6) {
                Image(systemName: ProUpgradeSheet<Self>.iconName(for: feature))
                    .font(.system(size: 24, weight: .medium))
                    .foregroundStyle(tint)
                if let secondaryIcon {
                    Image(systemName: secondaryIcon)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var badgeAccent: (Color, String?) {
        switch feature {
        case .decorations: return (.accentColor, "sparkles")
        case .filmLab: return (Color(red: 0.72, green: 0.45, blue: 0.22), "photo")
        case .hangingFrames: return (.secondary, "photo.on.rectangle")
        case .frameMaterials: return (Color(red: 0.48, green: 0.32, blue: 0.2), "rectangle.inset.filled")
        case .googlyEyesStyles: return (.accentColor, "eyes")
        case .subjectCutoutAndParallax: return (.accentColor, "person.crop.square")
        case .backNotes: return (Color(red: 0.56, green: 0.47, blue: 0.34), "pencil.line")
        case .smartSetups: return (.indigo, "sun.max.fill")
        }
    }

    private var previewCaption: String {
        switch feature {
        case .decorations: return "Snow, string lights, Diwali diyas, Holi dust, cobwebs, petals, leaves and monsoon rain."
        case .filmLab: return "Six analog film stocks with instant, 1-minute shake-to-develop, or next-morning reveal, plus optional chin captions."
        case .hangingFrames: return "Nail and string, washi tape, pushpins, magnets or clips with natural swing on release."
        case .frameMaterials: return "Walnut, brass, gallery white, 35mm film strip, postage stamp and torn paper edges."
        case .googlyEyesStyles: return "Sleepy blink, cross-eyed, eyes that watch each other, plus custom size and iris colour."
        case .subjectCutoutAndParallax: return "Lift foreground subjects on device into floating stickers with die-cut edges, or enable pointer-driven 3D depth parallax."
        case .backNotes: return "Flip any photo frame over to read or write a date, place and short memory note on archival paper."
        case .smartSetups: return "Switch saved setups automatically with Light and Dark appearance, daytime and evening hours, or macOS Focus filters."
        }
    }
}
