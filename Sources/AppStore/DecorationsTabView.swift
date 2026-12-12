import SwiftUI

// MARK: - Decorations Tab

/// Settings tab for Desktop Decorations. It is wider than a Preferences section so each
/// decoration gets a readable preview, and it shows which items are free this season.
struct DecorationsTabView: View {
    @ObservedObject var manager: PhotoManager
    var onMenuUpdate: (() -> Void)?

    @ObservedObject private var proStore = ArrasProStore.shared
    @ObservedObject private var decorations = DesktopDecorationsController.shared
    @State private var pendingPreview: DesktopDecorationKind?
    @State private var showingProSheet = false

    var body: some View {
        // Reading the revision keeps the grid in step with purchases and free-list changes.
        let _ = proStore.entitlementRevision
        VStack(spacing: 0) {
            HStack {
                Text("Decorations").font(.system(size: 19, weight: .semibold))
                Spacer()
                if decorations.activeDecoration != .none {
                    Button("Turn Off") { decorations.setActiveDecoration(.none) }
                }
            }
            .frame(height: 51)
            DesktopDecorationsView(
                controller: decorations,
                hasAccess: { proStore.hasAccess(to: .decoration($0)) },
                freeBadge: { proStore.freeBadgeText(for: .decoration($0)) },
                onRequestProPreview: { pendingPreview = $0 }
            )
            Divider()
            footer.padding(.vertical, 9)
        }
        .padding(.horizontal, 17)
        .onChange(of: decorations.activeDecoration) { _, _ in
            manager.syncDesktopDecorationsAndFilmScheduler()
            onMenuUpdate?()
        }
        .accessibilityIdentifier("settings-decorations-tab")
        .sheet(item: $pendingPreview) { lockedKind in
            ProUpgradeSheet(
                feature: .decorations,
                store: proStore,
                onUnlocked: {
                    decorations.setActiveDecoration(lockedKind)
                    decorations.reconcileProAccess()
                    manager.syncDesktopDecorationsAndFilmScheduler()
                    onMenuUpdate?()
                }
            ) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(lockedKind.displayName)
                        .font(.subheadline.weight(.semibold))
                    Text(lockedKind.detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    DecorationPreviewSwatch(kind: lockedKind, stringLightsMode: decorations.stringLightsMode)
                        .frame(height: 134).clipShape(.rect(cornerRadius: 12))
                }
            }
        }
        .sheet(isPresented: $showingProSheet) {
            ProUpgradeSheet(
                feature: .decorations,
                store: proStore,
                onUnlocked: {
                    decorations.reconcileProAccess()
                    manager.refreshAllLiveAppearancesForProAccessChange()
                    onMenuUpdate?()
                }
            )
        }
    }

    @ViewBuilder
    private var footer: some View {
        if proStore.hasProAccess {
            Text("Decorations pause while your desktop is covered.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("Select a Pro decoration to preview it. One purchase unlocks the full collection.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Button("Arras Pro…") { showingProSheet = true }
                    .controlSize(.small)
                    .accessibilityHint("Shows what Arras Pro includes")
            }
        }
    }
}
