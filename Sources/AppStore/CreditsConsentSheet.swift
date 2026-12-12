// Staged credit tools UI for a later release. Debug only, so no Release or App Review build contains it.
#if DEBUG
import SwiftUI

// MARK: - Living Portrait Configuration & Credit Packs

/// Configures the external processor shown in the pre-upload consent flow.
/// Until a backend endpoint is wired in a later release, `isBackendConfigured` remains `false`.
struct LivingPortraitConfiguration: Equatable {
    static let defaultProcessorName = "the configured processing partner (named before launch)"
    static let unreleasedDefault = LivingPortraitConfiguration()

    let processorName: String
    let backendEndpoint: URL?

    init(processorName: String = LivingPortraitConfiguration.defaultProcessorName, backendEndpoint: URL? = nil) {
        let trimmed = processorName.trimmingCharacters(in: .whitespacesAndNewlines)
        self.processorName = trimmed.isEmpty ? Self.defaultProcessorName : trimmed
        self.backendEndpoint = backendEndpoint
    }

    var isBackendConfigured: Bool { backendEndpoint != nil }
}

enum CreditsPack: String, CaseIterable, Identifiable {
    case ten, twentyFive
    var id: String { rawValue }
    var productID: String { self == .ten ? ArrasProStore.credits10ProductID : ArrasProStore.credits25ProductID }
    var creditCount: Int { self == .ten ? 10 : 25 }
    var fallbackPrice: String { self == .ten ? "$4.99" : "$9.99" }

    @MainActor
    func displayLabel(in store: ArrasProStore) -> String {
        "\(creditCount) credits, \(store.productsByID[productID]?.displayPrice ?? fallbackPrice)"
    }
}

// MARK: - Credits & Consent Sheet

/// Native macOS sheet for Credits tools, balance, and mandatory pre-upload consent.
/// Strictly hides upload consent controls while `!isBackendAvailable`.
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
        store: ArrasProStore, photoName: String? = nil, configuration: LivingPortraitConfiguration = .unreleasedDefault,
        onGenerate: (() async throws -> URL)? = nil, onCompleted: ((URL) -> Void)? = nil
    ) {
        self.store = store
        self.photoName = photoName
        self.configuration = configuration
        self.onGenerate = onGenerate
        self.onCompleted = onCompleted
    }

    init(
        store: ArrasProStore, photoName: String? = nil, processorName: String, backendEndpoint: URL? = nil,
        onGenerate: (() async throws -> URL)? = nil, onCompleted: ((URL) -> Void)? = nil
    ) {
        self.init(
            store: store, photoName: photoName,
            configuration: LivingPortraitConfiguration(processorName: processorName, backendEndpoint: backendEndpoint),
            onGenerate: onGenerate, onCompleted: onCompleted
        )
    }

    private var isBackendAvailable: Bool { configuration.isBackendConfigured || onGenerate != nil }

    var canUploadAndGenerate: Bool {
        Self.canProceedWithUpload(
            hasExplicitConsent: hasExplicitConsent, creditsBalance: store.creditsBalance,
            isBackendAvailable: isBackendAvailable, isGenerating: isGenerating, tool: selectedTool
        )
    }

    static func canProceedWithUpload(
        hasExplicitConsent: Bool, creditsBalance: Int, isBackendAvailable: Bool,
        isGenerating: Bool = false, tool: CreditsToolKind = .livingPortrait
    ) -> Bool {
        hasExplicitConsent && creditsBalance >= tool.creditCost && isBackendAvailable && !isGenerating
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text("Credits & Photo Tools").font(.headline).accessibilityAddTraits(.isHeader)
                    if !isBackendAvailable {
                        Text("Later release").font(.caption2.weight(.medium)).foregroundStyle(.secondary)
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(Color.secondary.opacity(0.14), in: Capsule(style: .continuous))
                    }
                    Spacer(minLength: 0)
                }
                Text("Optional one-time credit tools for Living Portrait, photo restoration, edge uncropping, and distraction removal.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .padding(20)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if !isBackendAvailable {
                        Label("Arriving in a later release. Credits tools and pack purchases are not live yet. Originals stay on this Mac, failed runs never use a credit, and explicit upload consent is required once live.", systemImage: "clock")
                            .font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                            .padding(12).settingsSectionSurface().accessibilityIdentifier("credits-later-release-notice")
                    }
                    balanceSection
                    toolsSection
                    packsSection
                    if isBackendAvailable { consentSection }
                    if let error = localError ?? store.errorMessage {
                        Label(error, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.secondary).accessibilityIdentifier("credits-error-message")
                    } else if let feedback = localFeedback ?? store.statusMessage {
                        Text(feedback).font(.caption).foregroundStyle(.secondary).accessibilityIdentifier("credits-status-message")
                    }
                }
                .padding(20)
            }
            Divider()
            HStack {
                Spacer()
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction).accessibilityIdentifier("credits-close-button")
            }
            .padding(16)
        }
        .frame(width: 500, height: Constants.editorHeight(600))
        .onChange(of: selectedTool) { _, _ in
            hasExplicitConsent = false
            localError = nil
            localFeedback = nil
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: selectedTool)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: hasExplicitConsent)
    }

    // MARK: - Sections

    private var balanceSection: some View {
        sectionCard {
            HStack(alignment: .firstTextBaseline) {
                Text("Credit balance").font(.subheadline.weight(.semibold)).accessibilityAddTraits(.isHeader)
                Spacer()
                Text("\(store.creditsBalance) \(store.creditsBalance == 1 ? "credit" : "credits")")
                    .font(.title3.weight(.semibold)).monospacedDigit().accessibilityIdentifier("credits-balance-value")
            }
            if store.isEarlyBuyer {
                Text("Early App Store buyers receive 4 starter credits automatically. \(ArrasProStore.earlyBuyerQuietMessage)")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("credits-early-buyer-note")
            } else {
                Text("Tools use 1 or 2 credits per completed run; failed runs never deduct a credit. Arras Pro includes \(ArrasProStore.proPurchaseBonusCredits) starter credits.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var toolsSection: some View {
        sectionCard {
            HStack(alignment: .firstTextBaseline) {
                Text(isBackendAvailable ? "Credits tools" : "Upcoming Credits tools").font(.subheadline.weight(.semibold)).accessibilityAddTraits(.isHeader)
                Spacer()
                Text(Self.costLabel(for: selectedTool)).font(.caption.weight(.medium)).foregroundStyle(.secondary).monospacedDigit()
            }
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                ForEach(CreditsToolKind.allCases) { tool in
                    let selected = selectedTool == tool
                    let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
                    Button { selectedTool = tool } label: {
                        HStack(spacing: 8) {
                            Image(systemName: tool.systemImageName).font(.system(size: 12))
                                .foregroundStyle(selected ? Color.accentColor : .secondary).frame(width: 16).accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(tool.displayName).font(.system(size: 12, weight: selected ? .semibold : .medium)).foregroundStyle(.primary).lineLimit(1)
                                Text(Self.costLabel(for: tool)).font(.caption2).foregroundStyle(.secondary).monospacedDigit()
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 10).padding(.vertical, 8).frame(maxWidth: .infinity, alignment: .leading)
                        .background(selected ? Color.accentColor.opacity(0.12) : Color(nsColor: .windowBackgroundColor), in: shape)
                        .overlay(shape.strokeBorder(selected ? Color.accentColor.opacity(0.55) : Color.primary.opacity(0.12)))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("credits-tool-\(tool.rawValue)")
                    .accessibilityLabel("\(tool.displayName), \(Self.costLabel(for: tool))")
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            Divider()
            Text(selectedTool.summary).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("credits-selected-tool-summary")
        }
    }

    private var packsSection: some View {
        sectionCard("Credit packs") {
            HStack(spacing: 10) {
                ForEach(CreditsPack.allCases) { pack in
                    Button(pack.displayLabel(in: store)) {
                        localError = nil
                        localFeedback = nil
                        Task { @MainActor in _ = await store.purchaseProduct(id: pack.productID) }
                    }
                    .frame(maxWidth: .infinity).buttonStyle(.bordered)
                    .disabled(!isBackendAvailable || store.isPurchasing || isGenerating)
                    .accessibilityIdentifier("credits-pack-\(pack.creditCount)")
                }
            }
            if !isBackendAvailable {
                Text("Credit pack purchases unlock once Credits tools are live.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var consentSection: some View {
        sectionCard {
            Label("Upload consent required", systemImage: "hand.raised").font(.subheadline.weight(.semibold)).accessibilityAddTraits(.isHeader)
            if let photoName, !photoName.isEmpty { Text("Selected photo: \(photoName)").font(.caption.weight(.medium)) }
            Text("Processing company: \(configuration.processorName).").font(.caption).fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("credits-consent-processor")
            Text("One temporary copy is uploaded for a single \(selectedTool.displayName) run and deleted immediately after processing. Your original photo never leaves this Mac.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Toggle("I agree to upload one copy of this photo to \(configuration.processorName) for one-time \(selectedTool.displayName) processing.", isOn: $hasExplicitConsent)
                .font(.system(size: 12)).toggleStyle(.checkbox).accessibilityIdentifier("credits-consent-checkbox")

            Button { startGeneration() } label: {
                HStack(spacing: 8) {
                    if isGenerating { ProgressView().controlSize(.small) }
                    Text("\(selectedTool == .livingPortrait ? "Create Living Portrait" : selectedTool.displayName) (\(Self.costLabel(for: selectedTool)))")
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent).controlSize(.large).disabled(!canUploadAndGenerate)
            .accessibilityIdentifier("credits-generate-button")

            if !hasExplicitConsent {
                Text("Select the consent checkbox above to enable upload.").font(.caption).foregroundStyle(.secondary)
            } else if store.creditsBalance < selectedTool.creditCost {
                Text("You need at least \(Self.costLabel(for: selectedTool)) to run \(selectedTool.displayName).").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - Helpers & Actions

    private func sectionCard<Content: View>(_ title: String? = nil, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title { Text(title).font(.subheadline.weight(.semibold)).accessibilityAddTraits(.isHeader) }
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(14).settingsSectionSurface()
    }

    private static func costLabel(for tool: CreditsToolKind) -> String {
        "\(tool.creditCost) \(tool.creditCost == 1 ? "credit" : "credits")"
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
                let outputURL = try await store.performCreditGeneration(tool: tool, hasExplicitUploadConsent: hasExplicitConsent, generator: onGenerate)
                localFeedback = "\(tool.displayName) completed. Your original photo was kept."
                onCompleted?(outputURL)
            } catch let error as ArrasProStore.CreditsError {
                localError = error.localizedDescription
            } catch {
                localError = "Generation failed. No credit was used."
            }
        }
    }
}
#endif
