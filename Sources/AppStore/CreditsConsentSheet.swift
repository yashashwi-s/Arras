import SwiftUI

// MARK: - Living Portrait Configuration

/// Configures the external image-to-video processor shown in the pre-upload consent flow.
/// Until a backend endpoint is wired in a later release, `isBackendConfigured` remains `false`.
struct LivingPortraitConfiguration: Equatable {
    static let defaultProcessorName = "the configured processing partner (named before launch)"

    let processorName: String
    let backendEndpoint: URL?

    init(
        processorName: String = LivingPortraitConfiguration.defaultProcessorName,
        backendEndpoint: URL? = nil
    ) {
        let trimmed = processorName.trimmingCharacters(in: .whitespacesAndNewlines)
        self.processorName = trimmed.isEmpty ? Self.defaultProcessorName : trimmed
        self.backendEndpoint = backendEndpoint
    }

    var isBackendConfigured: Bool {
        backendEndpoint != nil
    }

    static let unreleasedDefault = LivingPortraitConfiguration()
}

// MARK: - Credit Packs

enum CreditsPack: String, CaseIterable, Identifiable {
    case ten
    case twentyFive

    var id: String { rawValue }

    var productID: String {
        switch self {
        case .ten: return ArrasProStore.credits10ProductID
        case .twentyFive: return ArrasProStore.credits25ProductID
        }
    }

    var creditCount: Int {
        switch self {
        case .ten: return 10
        case .twentyFive: return 25
        }
    }

    var fallbackPrice: String {
        switch self {
        case .ten: return "$4.99"
        case .twentyFive: return "$9.99"
        }
    }

    @MainActor
    func displayLabel(in store: ArrasProStore) -> String {
        let price = store.productsByID[productID]?.displayPrice ?? fallbackPrice
        return "\(creditCount) credits, \(price)"
    }
}

// MARK: - Credits & Living Portrait Consent Sheet

/// Native macOS sheet covering Credits, Living Portrait details, and mandatory
/// pre-upload consent before any photo copy leaves the Mac.
struct CreditsConsentSheet: View {
    @ObservedObject var store: ArrasProStore
    let photoName: String?
    let configuration: LivingPortraitConfiguration
    var onGenerate: (() async throws -> URL)?
    var onCompleted: ((URL) -> Void)?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hasExplicitConsent = false
    @State private var isGenerating = false
    @State private var localFeedback: String?
    @State private var localError: String?

    init(
        store: ArrasProStore,
        photoName: String? = nil,
        configuration: LivingPortraitConfiguration = .unreleasedDefault,
        onGenerate: (() async throws -> URL)? = nil,
        onCompleted: ((URL) -> Void)? = nil
    ) {
        self.store = store
        self.photoName = photoName
        self.configuration = configuration
        self.onGenerate = onGenerate
        self.onCompleted = onCompleted
    }

    init(
        store: ArrasProStore,
        photoName: String? = nil,
        processorName: String,
        backendEndpoint: URL? = nil,
        onGenerate: (() async throws -> URL)? = nil,
        onCompleted: ((URL) -> Void)? = nil
    ) {
        self.init(
            store: store,
            photoName: photoName,
            configuration: LivingPortraitConfiguration(
                processorName: processorName,
                backendEndpoint: backendEndpoint
            ),
            onGenerate: onGenerate,
            onCompleted: onCompleted
        )
    }

    private var isBackendAvailable: Bool {
        configuration.isBackendConfigured || onGenerate != nil
    }

    var canUploadAndGenerate: Bool {
        Self.canProceedWithUpload(
            hasExplicitConsent: hasExplicitConsent,
            creditsBalance: store.creditsBalance,
            isBackendAvailable: isBackendAvailable,
            isGenerating: isGenerating
        )
    }

    static func canProceedWithUpload(
        hasExplicitConsent: Bool,
        creditsBalance: Int,
        isBackendAvailable: Bool,
        isGenerating: Bool = false
    ) -> Bool {
        hasExplicitConsent
            && creditsBalance >= ArrasProStore.livingPortraitCreditCost
            && isBackendAvailable
            && !isGenerating
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if !isBackendAvailable {
                        laterReleaseNotice
                    }
                    balanceSection
                    howItWorksSection
                    packsSection
                    if isBackendAvailable {
                        consentSection
                    }
                    feedbackSection
                }
                .padding(20)
            }
            Divider()
            footer
        }
        .frame(width: 500, height: Constants.editorHeight(650))
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: hasExplicitConsent)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: isGenerating)
    }

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text("Living Portrait & Credits")
                        .font(.headline)
                        .accessibilityAddTraits(.isHeader)
                    if !isBackendAvailable {
                        Text("Later release")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(Color.secondary.opacity(0.14))
                            )
                            .accessibilityLabel("Planned for a later release")
                    }
                }
                Text("Turn a still portrait into a subtle 4-second muted video widget using credits.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(20)
    }

    // MARK: - Later-Release Notice

    private var laterReleaseNotice: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "clock")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.top, 1)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("Arriving in a later release")
                    .font(.system(size: 12, weight: .semibold))
                Text("Living Portrait generation and credit pack purchases are not enabled yet. Your credit balance stays saved on this Mac.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .settingsSectionSurface()
        .accessibilityIdentifier("credits-later-release-notice")
    }

    // MARK: - Balance

    private var balanceSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text("Credit balance")
                    .font(.subheadline.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                let unit = store.creditsBalance == 1 ? "credit" : "credits"
                Text("\(store.creditsBalance) \(unit)")
                    .font(.title3.weight(.semibold))
                    .monospacedDigit()
                    .accessibilityIdentifier("credits-balance-value")
            }

            if store.isEarlyBuyer {
                Text("Early App Store buyers receive 4 credits automatically. \(ArrasProStore.earlyBuyerQuietMessage)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("credits-early-buyer-note")
            } else {
                Text("Each Living Portrait uses \(ArrasProStore.livingPortraitCreditCost) credits.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .settingsSectionSurface()
    }

    // MARK: - How Living Portrait Works

    private var howItWorksSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("What Living Portrait creates")
                .font(.subheadline.weight(.semibold))
                .accessibilityAddTraits(.isHeader)

            factRow(
                icon: "film",
                text: "Uses 2 credits to create a 4-second subtle motion loop as a muted desktop video widget."
            )
            factRow(
                icon: "photo",
                text: "Your original photo is kept untouched in your library."
            )
            factRow(
                icon: "checkmark.shield",
                text: "If generation fails for any reason, no credit is used."
            )
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .settingsSectionSurface()
    }

    // MARK: - Credit Packs

    private var packsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Credit packs")
                .font(.subheadline.weight(.semibold))
                .accessibilityAddTraits(.isHeader)

            HStack(spacing: 10) {
                ForEach(CreditsPack.allCases) { pack in
                    Button {
                        purchasePack(pack)
                    } label: {
                        Text(pack.displayLabel(in: store))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.regular)
                    .disabled(!isBackendAvailable || store.isPurchasing || isGenerating)
                    .accessibilityIdentifier("credits-pack-\(pack.creditCount)")
                    .accessibilityHint(
                        isBackendAvailable
                            ? "Purchases \(pack.creditCount) Living Portrait credits via the Mac App Store"
                            : "Credit pack purchases arrive in a later release"
                    )
                }
            }

            if !isBackendAvailable {
                Text("Credit pack purchases unlock once Living Portrait is live.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .settingsSectionSurface()
    }

    // MARK: - Pre-Upload Consent

    private var consentSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Upload consent required", systemImage: "hand.raised")
                .font(.subheadline.weight(.semibold))
                .accessibilityAddTraits(.isHeader)

            if let photoName, !photoName.isEmpty {
                Text("Selected photo: \(photoName)")
                    .font(.caption.weight(.medium))
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Processing company: \(configuration.processorName).")
                    .font(.caption)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("credits-consent-processor")

                Text("One temporary copy of this photo is uploaded for a single generation and is deleted immediately after processing finishes.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                Text("Your original photo never leaves this Mac.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Divider().padding(.vertical, 2)

            Toggle(isOn: $hasExplicitConsent) {
                Text("I agree to upload one copy of this photo to \(configuration.processorName) for one-time Living Portrait generation.")
                    .font(.system(size: 12))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .toggleStyle(.checkbox)
            .accessibilityIdentifier("credits-consent-checkbox")
            .accessibilityHint("Required before uploading a photo copy for Living Portrait")

            Button {
                startGeneration()
            } label: {
                HStack(spacing: 8) {
                    if isGenerating {
                        ProgressView().controlSize(.small)
                    }
                    Text("Create Living Portrait (2 credits)")
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(!canUploadAndGenerate)
            .accessibilityIdentifier("credits-generate-button")
            .accessibilityHint(
                canUploadAndGenerate
                    ? "Uploads one temporary copy and creates a 4-second muted video widget"
                    : "Requires explicit consent, at least 2 credits, and an active Living Portrait service"
            )

            if !hasExplicitConsent {
                Text("Select the consent checkbox above to enable upload.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if store.creditsBalance < ArrasProStore.livingPortraitCreditCost {
                Text("You need at least \(ArrasProStore.livingPortraitCreditCost) credits to generate a Living Portrait.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .settingsSectionSurface()
    }

    // MARK: - Feedback

    @ViewBuilder
    private var feedbackSection: some View {
        if let error = localError ?? store.errorMessage {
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
            .accessibilityIdentifier("credits-error-message")
        } else if let feedback = localFeedback ?? store.statusMessage {
            Text(feedback)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("credits-status-message")
        }
    }

    // MARK: - Footer

    private var footer: some View {
        HStack {
            Spacer()
            Button("Close") {
                dismiss()
            }
            .keyboardShortcut(.cancelAction)
            .accessibilityIdentifier("credits-close-button")
        }
        .padding(16)
    }

    // MARK: - Helpers & Actions

    private func factRow(icon: String, text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .frame(width: 14, alignment: .center)
                .padding(.top, 2)
                .accessibilityHidden(true)
            Text(text)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func purchasePack(_ pack: CreditsPack) {
        localError = nil
        localFeedback = nil
        Task { @MainActor in
            _ = await store.purchaseProduct(id: pack.productID)
        }
    }

    private func startGeneration() {
        guard let onGenerate else {
            localError = "Living Portrait generation arrives in a later release. No credit was used."
            return
        }

        localError = nil
        localFeedback = nil
        isGenerating = true

        Task { @MainActor in
            defer { isGenerating = false }
            do {
                let outputURL = try await store.performLivingPortraitGeneration(
                    hasExplicitUploadConsent: hasExplicitConsent,
                    generator: onGenerate
                )
                localFeedback = "Living Portrait created. Your original photo was kept."
                onCompleted?(outputURL)
            } catch let creditsError as ArrasProStore.CreditsError {
                localError = creditsError.localizedDescription
            } catch {
                localError = "Generation failed. No credit was used."
            }
        }
    }
}
