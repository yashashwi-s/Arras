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
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Desktop decorations").font(.title3.weight(.semibold))
                    Text("Seasonal effects that fall around and settle on your photo widgets. Only one runs at a time, and it pauses when your desktop is covered.")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                DesktopDecorationsView(
                    controller: decorations,
                    hasAccess: { proStore.hasAccess(to: .decoration($0)) },
                    freeBadge: { proStore.freeBadgeText(for: .decoration($0)) },
                    onRequestProPreview: { pendingPreview = $0 }
                )
                .padding(14)
                .settingsSectionSurface()

                footer
            }
            .padding(20)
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
                    ProFeatureDefaultPreview(feature: .decorations)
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
            Text("Arras Pro includes every decoration, and new festival decorations arrive with updates.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("Items marked Free can be used without Pro while the offer lasts. Arras Pro unlocks every decoration with a one-time purchase.")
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
