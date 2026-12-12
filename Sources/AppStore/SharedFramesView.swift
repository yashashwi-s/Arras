// Staged Shared Frames UI for a later release. Debug only, so no Release or App Review build contains it.
#if DEBUG
import AppKit
import CoreImage
import SwiftUI

// MARK: - Shared Frames Models

enum SharedFramesPlan: String, Codable, Equatable, CaseIterable, Identifiable {
    case free, shared
    var id: String { rawValue }
    var title: String { self == .free ? "Free" : "Shared" }
    var pricingSummary: String { self == .free ? "Included with Arras" : "$1.99/month or $14.99/year" }
    var maxFrames: Int { self == .free ? 1 : 10 }
    var maxSendersPerFrame: Int { self == .free ? 2 : 20 }
    var photoHistoryLimit: Int { self == .free ? 1 : 100 }
    var supportsVideoClips: Bool { self == .shared }
    var supportsQuietHours: Bool { self == .shared }
    var supportsHeartReactions: Bool { self == .shared }
}

enum SharedPhotoReportReason: String, Codable, CaseIterable, Identifiable {
    case unwanted, inappropriate, unknownSender
    var id: String { rawValue }
    var title: String {
        switch self {
        case .unwanted: return "Unwanted photo"
        case .inappropriate: return "Inappropriate content"
        case .unknownSender: return "Unknown or impersonating sender"
        }
    }
}

struct SharedFrameSender: Identifiable, Codable, Equatable {
    enum Status: String, Codable, Equatable { case pending, approved, blocked }
    var id = UUID()
    var displayName: String
    var status: Status = .pending
    var requestedAt = Date()
}

enum SharedFrameItemKind: String, Codable, CaseIterable, Identifiable {
    case photo, clip, doodle, note
    var id: String { rawValue }
    var displayName: String { metadata.0 }
    var systemImageName: String { metadata.1 }
    private var metadata: (String, String) {
        switch self {
        case .photo: return ("Photo", "photo")
        case .clip: return ("10s clip", "film")
        case .doodle: return ("Doodle", "scribble.variable")
        case .note: return ("Note", "note.text")
        }
    }
}

struct SharedFramePhoto: Identifiable, Codable, Equatable {
    let id, senderID: UUID
    var senderName, caption: String
    var receivedAt: Date
    var isClip, isHearted, isReported: Bool
    var itemKind: SharedFrameItemKind
    var noteText: String?

    init(
        id: UUID = UUID(), senderID: UUID, senderName: String, caption: String,
        receivedAt: Date = Date(), isClip: Bool = false, isHearted: Bool = false,
        isReported: Bool = false, itemKind: SharedFrameItemKind? = nil, noteText: String? = nil
    ) {
        let kind = itemKind ?? (isClip ? .clip : .photo)
        self.id = id
        self.senderID = senderID
        self.senderName = senderName
        self.caption = caption
        self.receivedAt = receivedAt
        self.itemKind = kind
        self.isClip = kind == .clip
        self.isHearted = isHearted
        self.isReported = isReported
        self.noteText = Self.sanitizeNoteText(noteText)
    }

    enum CodingKeys: String, CodingKey { case id, senderID, senderName, caption, receivedAt, isClip, isHearted, isReported, itemKind, noteText }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: try c.decode(UUID.self, forKey: .id), senderID: try c.decode(UUID.self, forKey: .senderID),
            senderName: try c.decode(String.self, forKey: .senderName), caption: try c.decodeIfPresent(String.self, forKey: .caption) ?? "",
            receivedAt: try c.decodeIfPresent(Date.self, forKey: .receivedAt) ?? Date(), isClip: try c.decodeIfPresent(Bool.self, forKey: .isClip) ?? false,
            isHearted: try c.decodeIfPresent(Bool.self, forKey: .isHearted) ?? false, isReported: try c.decodeIfPresent(Bool.self, forKey: .isReported) ?? false,
            itemKind: (try c.decodeIfPresent(String.self, forKey: .itemKind)).flatMap(SharedFrameItemKind.init(rawValue:)),
            noteText: try c.decodeIfPresent(String.self, forKey: .noteText)
        )
    }

    private static func sanitizeNoteText(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let clean = raw.replacingOccurrences(of: "\r\n", with: " ").replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return clean.isEmpty ? nil : String(clean.prefix(140))
    }
}

struct SharedFrameQuietHours: Codable, Equatable {
    var isEnabled: Bool
    var startHour, endHour: Int

    init(isEnabled: Bool = false, startHour: Int = 22, endHour: Int = 7) {
        self.isEnabled = isEnabled
        self.startHour = AppStoreGraphics.clamp(startHour, min: 0, max: 23)
        self.endHour = AppStoreGraphics.clamp(endHour, min: 0, max: 23)
    }
}

struct SharedFrameModel: Identifiable, Codable, Equatable {
    static let inboundEmailDomain = "frames.tryarras.tech"

    let id: UUID
    var title, inviteToken, inboundEmailAddress: String
    var isInviteLinkActive, monthlyFilmStripRecapEnabled: Bool
    var senders: [SharedFrameSender]
    var photos: [SharedFramePhoto]
    var quietHours: SharedFrameQuietHours

    init(
        id: UUID = UUID(), title: String, inviteToken: String, isInviteLinkActive: Bool = true,
        senders: [SharedFrameSender] = [], photos: [SharedFramePhoto] = [],
        quietHours: SharedFrameQuietHours = SharedFrameQuietHours(),
        inboundEmailAddress: String? = nil, monthlyFilmStripRecapEnabled: Bool = true
    ) {
        self.id = id
        self.title = title
        self.inviteToken = inviteToken
        self.isInviteLinkActive = isInviteLinkActive
        self.senders = senders
        self.photos = photos
        self.quietHours = quietHours
        let trimmed = inboundEmailAddress?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.inboundEmailAddress = (trimmed?.isEmpty == false ? trimmed : nil)
            ?? Self.makeInboundEmailAddress(from: inviteToken, fallbackID: id)
        self.monthlyFilmStripRecapEnabled = monthlyFilmStripRecapEnabled
    }

    enum CodingKeys: String, CodingKey { case id, title, inviteToken, isInviteLinkActive, senders, photos, quietHours, inboundEmailAddress, monthlyFilmStripRecapEnabled }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: try c.decode(UUID.self, forKey: .id), title: try c.decode(String.self, forKey: .title),
            inviteToken: try c.decodeIfPresent(String.self, forKey: .inviteToken) ?? "", isInviteLinkActive: try c.decodeIfPresent(Bool.self, forKey: .isInviteLinkActive) ?? true,
            senders: try c.decodeIfPresent([SharedFrameSender].self, forKey: .senders) ?? [], photos: try c.decodeIfPresent([SharedFramePhoto].self, forKey: .photos) ?? [],
            quietHours: try c.decodeIfPresent(SharedFrameQuietHours.self, forKey: .quietHours) ?? SharedFrameQuietHours(),
            inboundEmailAddress: try c.decodeIfPresent(String.self, forKey: .inboundEmailAddress),
            monthlyFilmStripRecapEnabled: try c.decodeIfPresent(Bool.self, forKey: .monthlyFilmStripRecapEnabled) ?? true
        )
    }

    static func makeInboundEmailAddress(from token: String, fallbackID: UUID = UUID()) -> String {
        let alnum: (Character) -> Bool = { $0.isASCII && ($0.isLetter || $0.isNumber) }
        let slug = token.lowercased().filter(alnum)
        return "frame-\((slug.isEmpty ? fallbackID.uuidString.lowercased().filter(alnum) : slug).prefix(10))@\(inboundEmailDomain)"
    }

    mutating func revokeInviteLink() {
        let previous = inboundEmailAddress
        inviteToken = ""
        isInviteLinkActive = false
        repeat { inboundEmailAddress = Self.makeInboundEmailAddress(from: UUID().uuidString, fallbackID: id) } while inboundEmailAddress == previous
    }

    var inviteURL: URL? { isInviteLinkActive && !inviteToken.isEmpty ? URL(string: "https://tryarras.tech/share/\(inviteToken)") : nil }
    var pendingSenders: [SharedFrameSender] { senders.filter { $0.status == .pending } }
    var approvedSenders: [SharedFrameSender] { senders.filter { $0.status == .approved } }
    var blockedSenders: [SharedFrameSender] { senders.filter { $0.status == .blocked } }
    var visiblePhotos: [SharedFramePhoto] {
        let blocked = Set(blockedSenders.map(\.id))
        return photos.filter { !$0.isReported && !blocked.contains($0.senderID) }
    }
}

// MARK: - Month-End Recap & QR Generator

enum SharedFrameRecapBuilder {
    static let maxRecapPhotos = 4

    static func selectRecapPhotos(
        from photos: [SharedFramePhoto], forMonthContaining referenceDate: Date = Date(), calendar: Calendar = .current
    ) -> [SharedFramePhoto] {
        let eligible = photos
            .filter { !$0.isReported && $0.itemKind == .photo && !$0.isClip && calendar.isDate($0.receivedAt, equalTo: referenceDate, toGranularity: .month) }
            .sorted { $0.receivedAt != $1.receivedAt ? $0.receivedAt < $1.receivedAt : $0.id.uuidString < $1.id.uuidString }
        guard eligible.count > maxRecapPhotos else { return eligible }
        let last = eligible.count - 1
        return (0..<maxRecapPhotos).map { slot in
            eligible[AppStoreGraphics.clamp(Int((Double(slot) * Double(last) / Double(maxRecapPhotos - 1)).rounded()), min: 0, max: last)]
        }
    }

    static func makeFilmStripSettings(for referenceDate: Date = Date(), calendar: Calendar = .current) -> FilmLabSettings {
        let f = DateFormatter()
        f.calendar = calendar
        f.timeZone = calendar.timeZone
        f.locale = (calendar.locale?.identifier.isEmpty == false ? calendar.locale : nil) ?? Locale(identifier: "en_US_POSIX")
        f.dateFormat = "MMMM yyyy"
        return FilmLabSettings(stock: .photoBoothStrip, developSpeed: .instant, exposureStartedAt: referenceDate, caption: f.string(from: referenceDate))
    }
}

enum SharedFrameQRCodeGenerator {
    /// Generates a nearest-neighbor QR code using the shared app-wide `CIContext`.
    static func makeImage(from text: String, dimension: CGFloat = 180) -> NSImage? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let data = trimmed.data(using: .utf8),
              let filter = CIFilter(name: "CIQRCodeGenerator", parameters: ["inputMessage": data, "inputCorrectionLevel": "M"]),
              let out = filter.outputImage, out.extent.width > 0, out.extent.height > 0 else { return nil }
        let scale = max(1, floor(max(64, dimension * 2) / max(out.extent.width, out.extent.height)))
        let scaled = out.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        guard let cg = AppStoreGraphics.ciContext.createCGImage(scaled, from: scaled.extent) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: dimension, height: dimension))
    }
}

// MARK: - Store Protocol & Local Store

@MainActor
protocol SharedFramesStore: ObservableObject {
    var plan: SharedFramesPlan { get }
    var frames: [SharedFrameModel] { get }
    var isServiceLive: Bool { get }
    var lastActionMessage: String? { get }
    func regenerateInviteLink(for frameID: UUID)
    func revokeInviteLink(for frameID: UUID)
    func approveSender(_ senderID: UUID, in frameID: UUID)
    func declineSender(_ senderID: UUID, in frameID: UUID)
    func blockSender(_ senderID: UUID, in frameID: UUID)
    func unblockSender(_ senderID: UUID, in frameID: UUID)
    func reportPhoto(_ photoID: UUID, in frameID: UUID, reason: SharedPhotoReportReason)
    func toggleHeart(for photoID: UUID, in frameID: UUID)
    func updateQuietHours(_ quietHours: SharedFrameQuietHours, for frameID: UUID)
    func setMonthlyFilmStripRecapEnabled(_ enabled: Bool, for frameID: UUID)
}

@MainActor
final class LocalSharedFramesStore: SharedFramesStore {
    static let shared = LocalSharedFramesStore()
    @Published var plan: SharedFramesPlan
    @Published var frames: [SharedFrameModel]
    @Published var isServiceLive: Bool
    @Published var lastActionMessage: String?

    init(plan: SharedFramesPlan = .free, frames: [SharedFrameModel]? = nil, isServiceLive: Bool = false) {
        self.plan = plan
        self.frames = frames ?? [Self.makeDefaultFrame()]
        self.isServiceLive = isServiceLive
    }

    nonisolated static func makeDefaultFrame() -> SharedFrameModel {
        let approvedID = UUID(), now = Date()
        return SharedFrameModel(
            title: "Sample Frame (Preview)", inviteToken: generateToken(),
            senders: [
                SharedFrameSender(id: approvedID, displayName: "Sample sender 1", status: .approved, requestedAt: now.addingTimeInterval(-259_200)),
                SharedFrameSender(displayName: "Sample sender 2", status: .pending, requestedAt: now.addingTimeInterval(-3_600))
            ],
            photos: [
                SharedFramePhoto(senderID: approvedID, senderName: "Sample sender 1", caption: "Sample photo caption", receivedAt: now.addingTimeInterval(-7_200), itemKind: .photo),
                SharedFramePhoto(senderID: approvedID, senderName: "Sample sender 1", caption: "", receivedAt: now.addingTimeInterval(-3_600), itemKind: .note, noteText: "Sample one-line note preview")
            ]
        )
    }

    func regenerateInviteLink(for frameID: UUID) {
        mutateFrame(frameID) { frame in
            let token = Self.generateToken()
            frame.inviteToken = token
            frame.isInviteLinkActive = true
            frame.inboundEmailAddress = SharedFrameModel.makeInboundEmailAddress(from: token, fallbackID: frame.id)
            lastActionMessage = "Created a new private link and email address."
        }
    }
    func revokeInviteLink(for frameID: UUID) {
        mutateFrame(frameID) { $0.revokeInviteLink(); lastActionMessage = "Invite link revoked and private email rotated. Approved senders still work." }
    }
    func approveSender(_ senderID: UUID, in frameID: UUID) {
        mutateSender(senderID, in: frameID) { frame, idx in
            guard frame.approvedSenders.count < plan.maxSendersPerFrame else {
                lastActionMessage = "Reached the \(plan.maxSendersPerFrame)-sender limit for the \(plan.title) plan."
                return
            }
            frame.senders[idx].status = .approved
            lastActionMessage = "Approved \(frame.senders[idx].displayName)."
        }
    }
    func declineSender(_ senderID: UUID, in frameID: UUID) {
        mutateSender(senderID, in: frameID) { lastActionMessage = "Declined request from \($0.senders.remove(at: $1).displayName)." }
    }
    func blockSender(_ senderID: UUID, in frameID: UUID) { setSender(senderID, in: frameID, status: .blocked, verb: "Blocked") }
    func unblockSender(_ senderID: UUID, in frameID: UUID) { setSender(senderID, in: frameID, status: .approved, verb: "Unblocked") }
    func reportPhoto(_ photoID: UUID, in frameID: UUID, reason: SharedPhotoReportReason) {
        mutateFrame(frameID) { if let i = $0.photos.firstIndex(where: { $0.id == photoID }) { $0.photos[i].isReported = true; lastActionMessage = "Photo reported (\(reason.title.lowercased())) and removed." } }
    }
    func toggleHeart(for photoID: UUID, in frameID: UUID) {
        if plan.supportsHeartReactions { mutateFrame(frameID) { if let i = $0.photos.firstIndex(where: { $0.id == photoID }) { $0.photos[i].isHearted.toggle() } } }
    }
    func updateQuietHours(_ quietHours: SharedFrameQuietHours, for frameID: UUID) { if plan.supportsQuietHours { mutateFrame(frameID) { $0.quietHours = quietHours } } }
    func setMonthlyFilmStripRecapEnabled(_ enabled: Bool, for frameID: UUID) { mutateFrame(frameID) { $0.monthlyFilmStripRecapEnabled = enabled } }

    private func setSender(_ senderID: UUID, in frameID: UUID, status: SharedFrameSender.Status, verb: String) {
        mutateSender(senderID, in: frameID) { $0.senders[$1].status = status; lastActionMessage = "\(verb) \($0.senders[$1].displayName)." }
    }
    private func mutateFrame(_ frameID: UUID, _ body: (inout SharedFrameModel) -> Void) {
        if let idx = frames.firstIndex(where: { $0.id == frameID }) { body(&frames[idx]) }
    }
    private func mutateSender(_ senderID: UUID, in frameID: UUID, _ body: (inout SharedFrameModel, Int) -> Void) {
        mutateFrame(frameID) { if let idx = $0.senders.firstIndex(where: { $0.id == senderID }) { body(&$0, idx) } }
    }
    nonisolated private static func generateToken() -> String { String(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased().prefix(16)) }
}

// MARK: - Shared Frames View

/// Native macOS grouped preview and management sheet for Shared Frames.
/// Strictly honest while `!store.isServiceLive` (no dead copy links or checkout buttons).
struct SharedFramesView<Store: SharedFramesStore>: View {
    @ObservedObject var store: Store
    @ObservedObject var proStore: ArrasProStore
    var showsDismissFooter: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var selectedFrameID: UUID?

    @MainActor
    init(store: Store, proStore: ArrasProStore? = nil, showsDismissFooter: Bool = true) {
        self.store = store
        self._proStore = ObservedObject(wrappedValue: proStore ?? ArrasProStore.shared)
        self.showsDismissFooter = showsDismissFooter
    }

    private var selectedFrame: SharedFrameModel? {
        selectedFrameID.flatMap { id in store.frames.first { $0.id == id } } ?? store.frames.first
    }
    private var hasSharedPlanAccess: Bool { store.plan == .shared || proStore.hasSharedFramesSubscription }
    private var canConfigureMonthlyRecap: Bool { hasSharedPlanAccess && proStore.hasProAccess }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("Shared Frames").font(.headline).accessibilityAddTraits(.isHeader)
                if !store.isServiceLive { pillBadge("Later release") }
                Spacer(minLength: 0)
            }
            .padding([.horizontal, .top], 18).padding(.bottom, 10)
            Divider()
            Form {
                if !store.isServiceLive {
                    Section { Label("Planned for a later release. Hosting is not active yet; preview invites, approvals, reporting, and blocking below.", systemImage: "clock").font(.caption).foregroundStyle(.secondary).accessibilityIdentifier("shared-frames-later-release") }
                }
                plansSection
                if let frame = selectedFrame {
                    if store.frames.count > 1 {
                        Section { Picker("Frame", selection: $selectedFrameID) { ForEach(store.frames) { Text($0.title).tag(Optional($0.id)) } }.accessibilityIdentifier("shared-frames-picker") }
                    }
                    inviteSection(for: frame)
                    moderationSection(for: frame)
                    settingsSection(for: frame)
                }
                if let status = store.lastActionMessage {
                    Section { Text(status).font(.caption).foregroundStyle(.secondary).accessibilityIdentifier("shared-frames-status") }
                }
            }
            .formStyle(.grouped)
            if showsDismissFooter {
                Divider()
                HStack { Spacer(); Button("Done") { dismiss() }.keyboardShortcut(.cancelAction).accessibilityIdentifier("shared-frames-done") }.padding(14)
            }
        }
        .frame(minWidth: 500, idealWidth: 540, minHeight: 480, idealHeight: Constants.editorHeight(620))
        .onAppear { if selectedFrameID == nil { selectedFrameID = store.frames.first?.id } }
    }

    // MARK: - Sections

    private var plansSection: some View {
        Section("Plans") {
            Text("Free (Included): 1 frame, up to 2 senders, newest photo only, one-time approval, report & block.")
                .font(.caption).foregroundStyle(store.plan == .free ? .primary : .secondary)
            Text("Shared ($1.99/mo or $14.99/yr): Family plan — 10 frames, 20 senders each, 100-photo history, 10s clips, doodles, notes, quiet hours, hearts & month-end recaps.")
                .font(.caption).foregroundStyle(hasSharedPlanAccess ? .primary : .secondary)
            if store.isServiceLive && !proStore.hasSharedFramesSubscription {
                HStack(spacing: 8) {
                    Button("Monthly ($1.99/mo)") { Task { @MainActor in _ = await proStore.purchaseProduct(id: ArrasProStore.sharedMonthlyProductID) } }.buttonStyle(.bordered)
                    Button("Yearly ($14.99/yr)") { Task { @MainActor in _ = await proStore.purchaseProduct(id: ArrasProStore.sharedYearlyProductID) } }.buttonStyle(.borderedProminent)
                }.controlSize(.small)
            }
            Label("Gift a year of Shared Frames ($14.99) — \(store.isServiceLive ? "available in the Mac App Store." : "available at launch.")", systemImage: "gift")
                .font(.caption).foregroundStyle(.secondary).accessibilityIdentifier("shared-frames-gift-row")
        }
    }

    private func inviteSection(for frame: SharedFrameModel) -> some View {
        Section("Private invite & email") {
            if !store.isServiceLive {
                Label("Invite links, QR codes, and email-to-frame delivery activate at launch. Senders upload from a private web page with no app or account required.", systemImage: "qrcode")
                    .font(.caption).foregroundStyle(.secondary)
            } else if let url = frame.inviteURL {
                HStack(alignment: .top, spacing: 12) {
                    if let qr = SharedFrameQRCodeGenerator.makeImage(from: url.absoluteString, dimension: 72) {
                        Image(nsImage: qr).interpolation(.none).resizable().frame(width: 72, height: 72).padding(4)
                            .background(.white, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Text(url.absoluteString).font(.system(size: 11, design: .monospaced)).textSelection(.enabled).lineLimit(2).accessibilityIdentifier("shared-frame-invite-url")
                        HStack(spacing: 6) {
                            Button("Copy Link") { copyText(url.absoluteString) }.buttonStyle(.borderedProminent)
                            Button("New Link") { store.regenerateInviteLink(for: frame.id) }.buttonStyle(.bordered)
                            Button("Revoke", role: .destructive) { store.revokeInviteLink(for: frame.id) }.buttonStyle(.bordered)
                        }.controlSize(.small)
                    }
                }
            } else {
                HStack {
                    Text("Invite link revoked.").font(.callout.weight(.medium))
                    Spacer()
                    Button("Create New Link") { store.regenerateInviteLink(for: frame.id) }.buttonStyle(.borderedProminent).controlSize(.small)
                }
            }
            HStack(spacing: 6) {
                Label(frame.inboundEmailAddress, systemImage: "envelope").font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(store.isServiceLive ? .primary : .secondary).lineLimit(1).truncationMode(.middle)
                    .accessibilityIdentifier("shared-frame-inbound-email")
                if !store.isServiceLive { pillBadge("Preview") }
                Spacer(minLength: 0)
                if store.isServiceLive { Button("Copy Email") { copyText(frame.inboundEmailAddress) }.buttonStyle(.bordered).controlSize(.small) }
            }
            Text("Approved senders can email photos here once live; revoking the invite link rotates this address.").font(.caption).foregroundStyle(.secondary)
        }
    }

    private func moderationSection(for frame: SharedFrameModel) -> some View {
        let orderedSenders = frame.pendingSenders + frame.approvedSenders + frame.blockedSenders
        return Section("Senders (\(frame.approvedSenders.count)/\(store.plan.maxSendersPerFrame) approved) & recent items") {
            ForEach(orderedSenders) { sender in
                HStack(spacing: 6) {
                    Text(sender.status == .blocked ? "\(sender.displayName) (Blocked)" : sender.displayName)
                        .font(.system(size: 12, weight: sender.status == .pending ? .medium : .regular))
                        .foregroundStyle(sender.status == .blocked ? .secondary : .primary)
                    if sender.status == .pending { pillBadge("Pending") }
                    Spacer()
                    if sender.status == .pending {
                        Button("Approve") { store.approveSender(sender.id, in: frame.id) }.buttonStyle(.borderedProminent).accessibilityIdentifier("shared-approve-\(sender.id.uuidString)")
                        Button("Decline") { store.declineSender(sender.id, in: frame.id) }.buttonStyle(.bordered)
                    }
                    if sender.status == .blocked {
                        Button("Unblock") { store.unblockSender(sender.id, in: frame.id) }.buttonStyle(.bordered)
                    } else {
                        Button("Block", role: .destructive) { store.blockSender(sender.id, in: frame.id) }.buttonStyle(.bordered)
                    }
                }.controlSize(.small)
            }
            if frame.visiblePhotos.isEmpty {
                Text("No items received yet.").font(.caption).foregroundStyle(.secondary)
            } else {
                ForEach(frame.visiblePhotos) { photo in
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(photo.senderName).font(.system(size: 12, weight: .medium))
                                pillBadge(photo.itemKind.displayName, icon: photo.itemKind.systemImageName)
                                    .accessibilityElement(children: .ignore).accessibilityLabel(photo.itemKind.displayName)
                                    .accessibilityIdentifier("shared-item-kind-\(photo.itemKind.rawValue)")
                            }
                            let detail = photo.noteText ?? photo.caption
                            if !detail.isEmpty { Text(detail).font(.caption).foregroundStyle(photo.itemKind == .note ? .primary : .secondary) }
                        }
                        Spacer()
                        if store.plan.supportsHeartReactions {
                            Button { store.toggleHeart(for: photo.id, in: frame.id) } label: {
                                Image(systemName: photo.isHearted ? "heart.fill" : "heart").foregroundStyle(photo.isHearted ? Color.red : Color.secondary)
                            }.buttonStyle(.borderless)
                        }
                        Menu("Report") {
                            ForEach(SharedPhotoReportReason.allCases) { reason in
                                Button(reason.title, role: .destructive) { store.reportPhoto(photo.id, in: frame.id, reason: reason) }
                            }
                        }.controlSize(.small)
                    }
                }
            }
        }
    }

    private func settingsSection(for frame: SharedFrameModel) -> some View {
        let setQuiet: (Bool?, Int?, Int?) -> Void = { e, s, end in
            store.updateQuietHours(SharedFrameQuietHours(isEnabled: e ?? frame.quietHours.isEnabled, startHour: s ?? frame.quietHours.startHour, endHour: end ?? frame.quietHours.endHour), for: frame.id)
        }
        return Section("Frame settings") {
            Toggle("Pause updates during quiet hours", isOn: Binding(get: { frame.quietHours.isEnabled }, set: { setQuiet($0, nil, nil) })).disabled(!store.plan.supportsQuietHours)
            if store.plan.supportsQuietHours && frame.quietHours.isEnabled {
                HStack(spacing: 12) {
                    hourPicker("From", selection: frame.quietHours.startHour) { setQuiet(nil, $0, nil) }
                    hourPicker("To", selection: frame.quietHours.endHour) { setQuiet(nil, nil, $0) }
                }
            }
            Toggle("Month-end 4-photo film strip recap", isOn: Binding(get: { frame.monthlyFilmStripRecapEnabled }, set: { store.setMonthlyFilmStripRecapEnabled($0, for: frame.id) }))
                .disabled(!canConfigureMonthlyRecap).accessibilityIdentifier("shared-frame-monthly-recap-toggle")
            Text(canConfigureMonthlyRecap
                 ? "Creates a 4-photo Film Lab strip at month end\(store.isServiceLive ? " from photos sent to this frame." : " once Shared Frames launches.")"
                 : "Requires Arras Pro and the Shared plan for monthly Film Lab strips.").font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func pillBadge(_ label: String, icon: String? = nil) -> some View {
        Group {
            if let icon { Label(label, systemImage: icon) } else { Text(label) }
        }
        .font(.caption2.weight(.medium)).foregroundStyle(.secondary)
        .padding(.horizontal, 6).padding(.vertical, 2)
        .background(Color.secondary.opacity(0.14), in: Capsule(style: .continuous))
    }

    private func hourPicker(_ label: String, selection: Int, onChange: @escaping (Int) -> Void) -> some View {
        Picker(label, selection: Binding(get: { selection }, set: onChange)) {
            ForEach(0..<24, id: \.self) { h in Text("\(h % 12 == 0 ? 12 : h % 12):00 \(h < 12 ? "AM" : "PM")").tag(h) }
        }.fixedSize()
    }

    private func copyText(_ value: String) { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(value, forType: .string) }
}

extension SharedFramesView where Store == LocalSharedFramesStore {
    @MainActor
    init(proStore: ArrasProStore? = nil, showsDismissFooter: Bool = true) {
        self.init(store: LocalSharedFramesStore.shared, proStore: proStore, showsDismissFooter: showsDismissFooter)
    }
}
#endif
