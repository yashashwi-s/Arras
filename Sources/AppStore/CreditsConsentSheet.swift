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
    @State private var selectedTool: CreditsToolKind = .livingPortrait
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
            isGenerating: isGenerating,
            tool: selectedTool
        )
    }

    static func canProceedWithUpload(
        hasExplicitConsent: Bool,
        creditsBalance: Int,
        isBackendAvailable: Bool,
        isGenerating: Bool = false,
        tool: CreditsToolKind = .livingPortrait
    ) -> Bool {
        hasExplicitConsent
            && creditsBalance >= tool.creditCost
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
                    toolsSection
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
        .onChange(of: selectedTool) { _, _ in
            hasExplicitConsent = false
            localError = nil
            localFeedback = nil
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: selectedTool)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: hasExplicitConsent)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: isGenerating)
    }

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text("Credits & Photo Tools")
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
                Text("Optional one-time credit tools for Living Portrait, photo restoration, edge uncropping, and distraction removal.")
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
            VStack(alignment: .leading, spacing: 3) {
                Text("Arriving in a later release")
                    .font(.system(size: 12, weight: .semibold))
                Text("Credits tools and credit pack purchases arrive in a later release. Every failed generation never uses a credit, your original photos never leave this Mac, and your balance stays saved here.")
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
                Text("Early App Store buyers receive 4 starter credits automatically. \(ArrasProStore.earlyBuyerQuietMessage)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("credits-early-buyer-note")
            } else if store.hasPurchasedPro {
                Text("Arras Pro includes \(ArrasProStore.proPurchaseBonusCredits) starter credits. Tools use 1 or 2 credits per completed run.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Tools use 1 or 2 credits per completed run. Arras Pro includes \(ArrasProStore.proPurchaseBonusCredits) starter credits.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .settingsSectionSurface()
    }

    // MARK: - Credits Tools Selector

    private var toolsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("Upcoming Credits tools")
                    .font(.subheadline.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Text(Self.creditCostLabel(for: selectedTool))
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }

            LazyVGrid(
                columns: [
                    GridItem(.flexible(), spacing: 8),
                    GridItem(.flexible(), spacing: 8)
                ],
                spacing: 8
            ) {
                ForEach(CreditsToolKind.allCases) { tool in
                    toolButton(for: tool)
                }
            }

            Divider().padding(.vertical, 2)

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Image(systemName: selectedTool.systemImageName)
                        .font(.caption)
                        .foregroundStyle(Color.accentColor)
                        .accessibilityHidden(true)
                    Text(selectedTool.displayName)
                        .font(.system(size: 12, weight: .semibold))
                    Spacer()
                    Text(Self.creditCostLabel(for: selectedTool))
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                Text(selectedTool.summary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("credits-selected-tool-summary")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .settingsSectionSurface()
    }

    private func toolButton(for tool: CreditsToolKind) -> some View {
        let isSelected = selectedTool == tool
        return Button {
            selectedTool = tool
        } label: {
            HStack(spacing: 8) {
                Image(systemName: tool.systemImageName)
                    .font(.system(size: 12))
                    .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                    .frame(width: 16, alignment: .center)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(tool.displayName)
                        .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(Self.creditCostLabel(for: tool))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isSelected ? Color.accentColor.opacity(0.12) : Color(nsColor: .windowBackgroundColor))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(
                        isSelected ? Color.accentColor.opacity(0.55) : Color.primary.opacity(0.12),
                        lineWidth: 1
                    )
            )
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("credits-tool-\(tool.rawValue)")
        .accessibilityLabel("\(tool.displayName), \(Self.creditCostLabel(for: tool))")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    // MARK: - How Credits Work

    private var howItWorksSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("How Credits work")
                .font(.subheadline.weight(.semibold))
                .accessibilityAddTraits(.isHeader)

            factRow(
                icon: "photo",
                text: "Your original photo never leaves this Mac and stays untouched in your library."
            )
            factRow(
                icon: "checkmark.shield",
                text: "Every failed generation never uses a credit. Credits are deducted only after a result finishes."
            )
            factRow(
                icon: "hand.raised",
                text: "Explicit upload consent is required before any temporary copy is sent once the service launches."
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
                            ? "Purchases \(pack.creditCount) credits via the Mac App Store"
                            : "Credit pack purchases arrive in a later release"
                    )
                }
            }

            if !isBackendAvailable {
                Text("Credit pack purchases unlock once Credits tools are live.")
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

                Text("One temporary copy of this photo is uploaded for a single \(selectedTool.displayName) run and is deleted immediately after processing finishes.")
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
                Text("I agree to upload one copy of this photo to \(configuration.processorName) for one-time \(selectedTool.displayName) processing.")
                    .font(.system(size: 12))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .toggleStyle(.checkbox)
            .accessibilityIdentifier("credits-consent-checkbox")
            .accessibilityHint("Required before uploading a photo copy for \(selectedTool.displayName)")

            Button {
                startGeneration()
            } label: {
                HStack(spacing: 8) {
                    if isGenerating {
                        ProgressView().controlSize(.small)
                    }
                    Text(Self.actionButtonTitle(for: selectedTool))
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(!canUploadAndGenerate)
            .accessibilityIdentifier("credits-generate-button")
            .accessibilityHint(
                canUploadAndGenerate
                    ? "Uploads one temporary copy to run \(selectedTool.displayName)"
                    : "Requires explicit consent, at least \(Self.creditCostLabel(for: selectedTool)), and an active Credits service"
            )

            if !hasExplicitConsent {
                Text("Select the consent checkbox above to enable upload.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if store.creditsBalance < selectedTool.creditCost {
                Text("You need at least \(Self.creditCostLabel(for: selectedTool)) to run \(selectedTool.displayName).")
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

    private static func creditCostLabel(for tool: CreditsToolKind) -> String {
        let unit = tool.creditCost == 1 ? "credit" : "credits"
        return "\(tool.creditCost) \(unit)"
    }

    private static func actionButtonTitle(for tool: CreditsToolKind) -> String {
        let cost = creditCostLabel(for: tool)
        switch tool {
        case .livingPortrait:
            return "Create Living Portrait (\(cost))"
        case .restoreHeirloom:
            return "Restore & Colorize (\(cost))"
        case .smartUncrop:
            return "Smart Edge Uncrop (\(cost))"
        case .cleanDistraction:
            return "Clean Distraction (\(cost))"
        }
    }

    private func startGeneration() {
        let tool = selectedTool
        guard let onGenerate else {
            localError = "\(tool.displayName) arrives in a later release. No credit was used."
            return
        }

        localError = nil
        localFeedback = nil
        isGenerating = true

        Task { @MainActor in
            defer { isGenerating = false }
            do {
                let outputURL = try await store.performCreditGeneration(
                    tool: tool,
                    hasExplicitUploadConsent: hasExplicitConsent,
                    generator: onGenerate
                )
                localFeedback = "\(tool.displayName) completed. Your original photo was kept."
                onCompleted?(outputURL)
            } catch let creditsError as ArrasProStore.CreditsError {
                localError = creditsError.localizedDescription
            } catch {
                localError = "Generation failed. No credit was used."
            }
        }
    }
}
