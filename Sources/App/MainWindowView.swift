import SwiftUI

/// Menu actions and the sidebar share one destination in the reusable window.
@MainActor
final class SettingsNavigation: ObservableObject {
    @Published var selection: MainWindowView.Tab = .photos
    @Published var updatesRequest: UUID?
    @Published var requestedEditor: UUID?
    @Published var renameID: UUID?
    @Published var renameText = ""
    @Published var homeRequest = UUID()
    #if ARRAS_APP_STORE
    @Published var proRequest: UUID?
    #endif
    private var selectionRequest = UUID()

    /// The native tab control can call its binding while SwiftUI reconciles views.
    /// Publish on the next main-queue turn, retaining only the latest request.
    func selectFromTabControl(_ tab: MainWindowView.Tab) {
        let request = UUID()
        selectionRequest = request
        DispatchQueue.main.async { [weak self] in
            guard let self, self.selectionRequest == request else { return }
            if self.selection != tab { self.selection = tab }
        }
    }

    func showUpdates() {
        selectionRequest = UUID()
        selection = .preferences
        updatesRequest = UUID()
    }

    #if ARRAS_APP_STORE
    func showDecorations() {
        selectionRequest = UUID()
        selection = .decorations
    }

    func showPro() {
        selectionRequest = UUID()
        selection = .preferences
        proRequest = UUID()
    }
    #endif
}

@MainActor
struct MainWindowView: View {
    @ObservedObject var manager: PhotoManager
    @ObservedObject var navigation: SettingsNavigation
    var onMenuUpdate: (() -> Void)?

    @State private var compact = false
    @State private var setups: [SavedDesktopSetup] = []
    @State private var pendingSetup: SavedDesktopSetup?
    @State private var showSetups = false
    @State private var showSave = false
    @State private var setupName = ""

    enum Tab: String, Hashable {
        case photos = "Desktop", reference = "Reference", preferences = "Settings"
        #if ARRAS_APP_STORE
        case decorations = "Decorations"
        #endif
    }

    var body: some View {
        GeometryReader { bounds in
            let iconsOnly = compact || bounds.size.width < 620
            HStack(spacing: 0) {
                sidebar(iconsOnly, canExpand: bounds.size.width >= 620)
                    .frame(width: iconsOnly ? 52 : 160)
                    .background(.thinMaterial)
                Divider()
                destination
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .background(Color(nsColor: .controlBackgroundColor))
            }
        }
        .frame(minWidth: Constants.settingsMinimumWidth, minHeight: Constants.settingsMinimumHeight)
        .onAppear(perform: loadSetups)
        .onChange(of: navigation.selection) { _, _ in loadSetups() }
        .sheet(isPresented: $showSetups, onDismiss: loadSetups) {
            SavedSetupsView(manager: manager, onChange: didChangeSetup)
        }
        .alert("Rename widget", isPresented: Binding(
            get: { navigation.renameID != nil },
            set: { if !$0 { navigation.renameID = nil } }
        ), presenting: navigation.renameID) { id in
            TextField("Name", text: $navigation.renameText)
            Button("Cancel", role: .cancel) {}
            Button("Save") {
                manager.renamePhoto(id, to: navigation.renameText.trimmingCharacters(in: .whitespacesAndNewlines))
                onMenuUpdate?()
            }
        }
        .alert("Save this desktop", isPresented: $showSave) {
            TextField("Setup name", text: $setupName)
            Button("Cancel", role: .cancel) {}
            Button("Save") {
                do {
                    _ = try manager.saveDesktopSetup(named: setupName)
                    didChangeSetup()
                } catch { report(error) }
            }.disabled(setupName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        } message: {
            Text("Keep your photos, collages and their positions together.")
        }
        .confirmationDialog("Switch desktop?", isPresented: Binding(
            get: { pendingSetup != nil }, set: { if !$0 { pendingSetup = nil } }
        ), presenting: pendingSetup) { setup in
            Button("Use \(setup.name)") {
                do {
                    try manager.activateDesktopSetup(setup.id)
                    navigation.selection = .photos
                    didChangeSetup()
                } catch { report(error) }
            }
        } message: { setup in
            Text("Load “\(setup.name)”? You can restore the current desktop in All Setups.")
        }
    }

    @ViewBuilder private var destination: some View {
        switch navigation.selection {
        case .photos, .reference:
            ContentView(manager: manager, section: navigation.selection, navigation: navigation,
                        onMenuUpdate: onMenuUpdate)
        case .preferences:
            PreferencesView(manager: manager, navigation: navigation, onMenuUpdate: onMenuUpdate)
        #if ARRAS_APP_STORE
        case .decorations:
            DecorationsTabView(manager: manager, onMenuUpdate: onMenuUpdate)
        #endif
        }
    }

    private func sidebar(_ small: Bool, canExpand: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            if canExpand {
                HStack {
                    if !small {
                        Text("Workspace").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        Spacer()
                    }
                    Button { compact.toggle() } label: {
                        Image(systemName: "sidebar.left").frame(width: 24, height: 24)
                    }
                    .buttonStyle(.borderless)
                    .help(small ? "Show sidebar labels" : "Hide sidebar labels")
                    .accessibilityLabel("Toggle sidebar")
                }.padding(.horizontal, small ? 5 : 8)
            }
            nav(.photos, "desktopcomputer", small)
            #if ARRAS_APP_STORE
            nav(.decorations, "sparkles", small)
            #endif
            nav(.reference, "pencil.and.ruler", small)
            Divider().padding(.vertical, 6)
            if !small {
                HStack {
                    Text("Setups").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    Spacer()
                    Button { setupName = ""; showSave = true } label: {
                        Image(systemName: "plus").frame(width: 22, height: 22)
                    }
                    .buttonStyle(.borderless)
                    .help("Save current desktop as a setup")
                    .accessibilityLabel("Save current setup")
                    .disabled(manager.photos.isEmpty || manager.libraryRecoveryRequired)
                }.padding(.horizontal, 8)
                ForEach(setups.prefix(2)) { setup in
                    Button {
                        pendingSetup = setup
                    } label: {
                        HStack(spacing: 9) {
                            if let first = setup.photos.first(where: { $0.desktopCollage == nil }),
                               let image = manager.thumbnail(for: first, size: 32) {
                                Image(nsImage: image).resizable().scaledToFill()
                                    .frame(width: 18, height: 18).clipShape(.rect(cornerRadius: 4))
                            } else {
                                Image(systemName: "rectangle.stack").frame(width: 18)
                            }
                            Text(setup.name).lineLimit(1)
                        }
                    }
                    .buttonStyle(RailStyle(selected: false, small: false))
                    .disabled(manager.libraryRecoveryRequired)
                    .help("Switch to \(setup.name)")
                }
            }
            Button { showSetups = true } label: {
                railLabel("All Setups", "square.stack.3d.up", small, false)
            }
            .buttonStyle(RailStyle(selected: false, small: small))
            .disabled(manager.libraryRecoveryRequired)
            .help("Manage saved desktops")
            Spacer(minLength: 2)
            nav(.preferences, "gearshape", small)
        }
        .padding(9)
    }

    private func nav(_ tab: Tab, _ icon: String, _ small: Bool) -> some View {
        let active = tab == navigation.selection
        return Button { navigation.selection = tab } label: {
            railLabel(tab.rawValue, icon, small, active)
        }
        .buttonStyle(RailStyle(selected: active, small: small))
        .accessibilityAddTraits(active ? [.isSelected] : [])
        .help(tab.rawValue)
    }

    private func railLabel(_ label: String, _ icon: String, _ small: Bool, _ selected: Bool) -> some View {
        HStack(spacing: 9) {
            Image(systemName: icon).font(.system(size: 14, weight: .medium))
                .foregroundStyle(selected ? Color.white : Color.accentColor).frame(width: 18)
            if !small { Text(label).lineLimit(1) }
        }.accessibilityElement(children: .ignore).accessibilityLabel(label)
    }

    private func loadSetups() {
        setups = (try? DesktopSetupLibrary.read(in: manager.storageDir).setups.sorted { $0.savedAt > $1.savedAt }) ?? []
    }

    private func didChangeSetup() {
        loadSetups()
        onMenuUpdate?()
    }

    private func report(_ error: Error) {
        AppDialog.inform(title: "Couldn’t change setup", message: error.localizedDescription, style: .warning)
    }
}

private struct RailStyle: ButtonStyle {
    let selected: Bool
    let small: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: selected ? .semibold : .regular))
            .frame(maxWidth: .infinity, minHeight: 31, alignment: small ? .center : .leading)
            .padding(.horizontal, 8)
            .foregroundStyle(selected ? Color.white : Color.primary)
            .background(selected ? Color.accentColor : Color.primary.opacity(configuration.isPressed ? 0.09 : 0),
                        in: .rect(cornerRadius: 8))
    }
}

// MARK: - Settings sections

/// System control backgrounds can match the window in dark mode. Give every
/// Settings section a visible surface without adding blur or animated effects.
private struct SettingsSectionSurface: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        content
            .background {
                shape.fill(Color(nsColor: .controlBackgroundColor))
                    .overlay {
                        shape.fill(Color.primary.opacity(colorScheme == .dark ? 0.045 : 0.015))
                    }
            }
            .overlay {
                shape.strokeBorder(Color.primary.opacity(contrast == .increased ? 0.3 : 0.1), lineWidth: 1)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
    }
}

extension View {
    func settingsSectionSurface() -> some View {
        modifier(SettingsSectionSurface())
    }
}
