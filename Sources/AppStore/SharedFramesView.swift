import AppKit
import CoreImage
import SwiftUI

// MARK: - Shared Frames Models

enum SharedFramesPlan: String, Codable, Equatable, CaseIterable, Identifiable {
    case free
    case shared

    var id: String { rawValue }

    var title: String {
        switch self {
        case .free: return "Free"
        case .shared: return "Shared"
        }
    }

    var pricingSummary: String {
        switch self {
        case .free: return "Included with Arras"
        case .shared: return "$1.99/month or $14.99/year"
        }
    }

    var maxFrames: Int {
        switch self {
        case .free: return 1
        case .shared: return 10
        }
    }

    var maxSendersPerFrame: Int {
        switch self {
        case .free: return 2
        case .shared: return 20
        }
    }

    var photoHistoryLimit: Int {
        switch self {
        case .free: return 1
        case .shared: return 100
        }
    }

    var supportsVideoClips: Bool { self == .shared }
    var supportsQuietHours: Bool { self == .shared }
    var supportsHeartReactions: Bool { self == .shared }
}

enum SharedPhotoReportReason: String, Codable, CaseIterable, Identifiable {
    case unwanted
    case inappropriate
    case unknownSender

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
    enum Status: String, Codable, Equatable {
        case pending
        case approved
        case blocked
    }

    let id: UUID
    var displayName: String
    var status: Status
    var requestedAt: Date

    init(
        id: UUID = UUID(),
        displayName: String,
        status: Status = .pending,
        requestedAt: Date = Date()
    ) {
        self.id = id
        self.displayName = displayName
        self.status = status
        self.requestedAt = requestedAt
    }
}

enum SharedFrameItemKind: String, Codable, CaseIterable, Identifiable {
    case photo
    case clip
    case doodle
    case note

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .photo: return "Photo"
        case .clip: return "10s clip"
        case .doodle: return "Doodle"
        case .note: return "Note"
        }
    }

    var systemImageName: String {
        switch self {
        case .photo: return "photo"
        case .clip: return "film"
        case .doodle: return "scribble.variable"
        case .note: return "note.text"
        }
    }
}

struct SharedFramePhoto: Identifiable, Codable, Equatable {
    let id: UUID
    let senderID: UUID
    var senderName: String
    var caption: String
    var receivedAt: Date
    var isClip: Bool
    var isHearted: Bool
    var isReported: Bool
    var itemKind: SharedFrameItemKind
    var noteText: String?

    init(
        id: UUID = UUID(),
        senderID: UUID,
        senderName: String,
        caption: String,
        receivedAt: Date = Date(),
        isClip: Bool = false,
        isHearted: Bool = false,
        isReported: Bool = false,
        itemKind: SharedFrameItemKind? = nil,
        noteText: String? = nil
    ) {
        self.id = id
        self.senderID = senderID
        self.senderName = senderName
        self.caption = caption
        self.receivedAt = receivedAt
        let resolvedKind = itemKind ?? (isClip ? .clip : .photo)
        self.itemKind = resolvedKind
        self.isClip = resolvedKind == .clip
        self.isHearted = isHearted
        self.isReported = isReported
        self.noteText = Self.sanitizeNoteText(noteText)
    }

    enum CodingKeys: String, CodingKey {
        case id, senderID, senderName, caption, receivedAt
        case isClip, isHearted, isReported, itemKind, noteText
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        senderID = try c.decode(UUID.self, forKey: .senderID)
        senderName = try c.decode(String.self, forKey: .senderName)
        caption = try c.decodeIfPresent(String.self, forKey: .caption) ?? ""
        receivedAt = try c.decodeIfPresent(Date.self, forKey: .receivedAt) ?? Date()
        let decodedIsClip = try c.decodeIfPresent(Bool.self, forKey: .isClip) ?? false
        if let rawKind = try c.decodeIfPresent(String.self, forKey: .itemKind),
           let parsedKind = SharedFrameItemKind(rawValue: rawKind) {
            itemKind = parsedKind
        } else {
            itemKind = decodedIsClip ? .clip : .photo
        }
        isClip = itemKind == .clip
        isHearted = try c.decodeIfPresent(Bool.self, forKey: .isHearted) ?? false
        isReported = try c.decodeIfPresent(Bool.self, forKey: .isReported) ?? false
        noteText = Self.sanitizeNoteText(try c.decodeIfPresent(String.self, forKey: .noteText))
    }

    private static func sanitizeNoteText(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let singleLine = raw
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !singleLine.isEmpty else { return nil }
        return String(singleLine.prefix(140))
    }
}

struct SharedFrameQuietHours: Codable, Equatable {
    var isEnabled: Bool
    var startHour: Int
    var endHour: Int

    init(isEnabled: Bool = false, startHour: Int = 22, endHour: Int = 7) {
        self.isEnabled = isEnabled
        self.startHour = min(23, max(0, startHour))
        self.endHour = min(23, max(0, endHour))
    }
}

struct SharedFrameModel: Identifiable, Codable, Equatable {
    static let inboundEmailDomain = "frames.tryarras.tech"

    let id: UUID
    var title: String
    var inviteToken: String
    var isInviteLinkActive: Bool
    var senders: [SharedFrameSender]
    var photos: [SharedFramePhoto]
    var quietHours: SharedFrameQuietHours
    var inboundEmailAddress: String
    var monthlyFilmStripRecapEnabled: Bool

    init(
        id: UUID = UUID(),
        title: String,
        inviteToken: String,
        isInviteLinkActive: Bool = true,
        senders: [SharedFrameSender] = [],
        photos: [SharedFramePhoto] = [],
        quietHours: SharedFrameQuietHours = SharedFrameQuietHours(),
        inboundEmailAddress: String? = nil,
        monthlyFilmStripRecapEnabled: Bool = true
    ) {
        self.id = id
        self.title = title
        self.inviteToken = inviteToken
        self.isInviteLinkActive = isInviteLinkActive
        self.senders = senders
        self.photos = photos
        self.quietHours = quietHours
        let trimmedEmail = inboundEmailAddress?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let trimmedEmail, !trimmedEmail.isEmpty {
            self.inboundEmailAddress = trimmedEmail
        } else {
            self.inboundEmailAddress = Self.makeInboundEmailAddress(from: inviteToken, fallbackID: id)
        }
        self.monthlyFilmStripRecapEnabled = monthlyFilmStripRecapEnabled
    }

    enum CodingKeys: String, CodingKey {
        case id, title, inviteToken, isInviteLinkActive, senders, photos, quietHours
        case inboundEmailAddress, monthlyFilmStripRecapEnabled
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let decodedID = try c.decode(UUID.self, forKey: .id)
        let decodedTitle = try c.decode(String.self, forKey: .title)
        let decodedToken = try c.decodeIfPresent(String.self, forKey: .inviteToken) ?? ""
        let decodedActive = try c.decodeIfPresent(Bool.self, forKey: .isInviteLinkActive) ?? true
        let decodedSenders = try c.decodeIfPresent([SharedFrameSender].self, forKey: .senders) ?? []
        let decodedPhotos = try c.decodeIfPresent([SharedFramePhoto].self, forKey: .photos) ?? []
        let decodedQuietHours = try c.decodeIfPresent(SharedFrameQuietHours.self, forKey: .quietHours) ?? SharedFrameQuietHours()
        let decodedEmail = try c.decodeIfPresent(String.self, forKey: .inboundEmailAddress)
        let decodedRecap = try c.decodeIfPresent(Bool.self, forKey: .monthlyFilmStripRecapEnabled) ?? true

        self.init(
            id: decodedID,
            title: decodedTitle,
            inviteToken: decodedToken,
            isInviteLinkActive: decodedActive,
            senders: decodedSenders,
            photos: decodedPhotos,
            quietHours: decodedQuietHours,
            inboundEmailAddress: decodedEmail,
            monthlyFilmStripRecapEnabled: decodedRecap
        )
    }

    static func makeInboundEmailAddress(from token: String, fallbackID: UUID = UUID()) -> String {
        let filtered = token.lowercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
        let source = filtered.isEmpty
            ? fallbackID.uuidString.replacingOccurrences(of: "-", with: "").lowercased()
            : filtered
        let shortSlug = String(source.prefix(10))
        return "frame-\(shortSlug)@\(inboundEmailDomain)"
    }

    mutating func revokeInviteLink() {
        let previousEmail = inboundEmailAddress
        inviteToken = ""
        isInviteLinkActive = false
        var candidate = Self.makeInboundEmailAddress(
            from: UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased(),
            fallbackID: id
        )
        if candidate == previousEmail {
            candidate = Self.makeInboundEmailAddress(
                from: UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased(),
                fallbackID: id
            )
        }
        inboundEmailAddress = candidate
    }

    var inviteURL: URL? {
        guard isInviteLinkActive, !inviteToken.isEmpty else { return nil }
        return URL(string: "https://tryarras.tech/share/\(inviteToken)")
    }

    var pendingSenders: [SharedFrameSender] {
        senders.filter { $0.status == .pending }
    }

    var approvedSenders: [SharedFrameSender] {
        senders.filter { $0.status == .approved }
    }

    var blockedSenders: [SharedFrameSender] {
        senders.filter { $0.status == .blocked }
    }

    var visiblePhotos: [SharedFramePhoto] {
        let blockedIDs = Set(blockedSenders.map(\.id))
        return photos.filter { !$0.isReported && !blockedIDs.contains($0.senderID) }
    }
}

// MARK: - Month-End 4-Photo Film Strip Recap Builder

enum SharedFrameRecapBuilder {
    static let maxRecapPhotos = 4

    /// Selects up to 4 non-reported `.photo` items from the calendar month containing
    /// `referenceDate` (evenly spaced when more than 4 exist), returned in chronological order.
    static func selectRecapPhotos(
        from photos: [SharedFramePhoto],
        forMonthContaining referenceDate: Date = Date(),
        calendar: Calendar = .current
    ) -> [SharedFramePhoto] {
        let targetMonth = calendar.dateComponents([.era, .year, .month], from: referenceDate)
        let eligible = photos
            .filter { photo in
                guard !photo.isReported, photo.itemKind == .photo, !photo.isClip else {
                    return false
                }
                let photoMonth = calendar.dateComponents([.era, .year, .month], from: photo.receivedAt)
                return photoMonth.era == targetMonth.era
                    && photoMonth.year == targetMonth.year
                    && photoMonth.month == targetMonth.month
            }
            .sorted { lhs, rhs in
                if lhs.receivedAt != rhs.receivedAt {
                    return lhs.receivedAt < rhs.receivedAt
                }
                return lhs.id.uuidString < rhs.id.uuidString
            }

        guard eligible.count > maxRecapPhotos else {
            return eligible
        }

        let lastIndex = eligible.count - 1
        return (0..<maxRecapPhotos).map { slot in
            let position = Double(slot) * Double(lastIndex) / Double(maxRecapPhotos - 1)
            let index = min(lastIndex, max(0, Int(position.rounded())))
            return eligible[index]
        }
    }

    /// Creates instant `.photoBoothStrip` Film Lab settings stamped with the formatted month caption.
    static func makeFilmStripSettings(
        for referenceDate: Date = Date(),
        calendar: Calendar = .current
    ) -> FilmLabSettings {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        if let locale = calendar.locale, !locale.identifier.isEmpty {
            formatter.locale = locale
        } else {
            formatter.locale = Locale(identifier: "en_US_POSIX")
        }
        formatter.dateFormat = "MMMM yyyy"
        let caption = formatter.string(from: referenceDate)
        return FilmLabSettings(
            stock: .photoBoothStrip,
            developSpeed: .instant,
            exposureStartedAt: referenceDate,
            caption: caption
        )
    }
}

// MARK: - CoreImage QR Code Generator

enum SharedFrameQRCodeGenerator {
    private static let context = CIContext(options: [.useSoftwareRenderer: false])

    /// Generates a crisp nearest-neighbor QR code image for an invite URL.
    static func makeImage(from text: String, dimension: CGFloat = 180) -> NSImage? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let data = trimmed.data(using: .utf8),
              let filter = CIFilter(name: "CIQRCodeGenerator") else {
            return nil
        }

        filter.setValue(data, forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")

        guard let outputImage = filter.outputImage,
              outputImage.extent.width > 0,
              outputImage.extent.height > 0 else {
            return nil
        }

        let targetPixels = max(64, dimension * 2)
        let scale = max(1, floor(targetPixels / max(outputImage.extent.width, outputImage.extent.height)))
        let scaled = outputImage.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        guard let cgImage = context.createCGImage(scaled, from: scaled.extent) else {
            return nil
        }

        return NSImage(cgImage: cgImage, size: NSSize(width: dimension, height: dimension))
    }
}

// MARK: - Store Protocol & Local Implementation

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

    init(
        plan: SharedFramesPlan = .free,
        frames: [SharedFrameModel]? = nil,
        isServiceLive: Bool = false
    ) {
        self.plan = plan
        self.frames = frames ?? [Self.makeDefaultFrame()]
        self.isServiceLive = isServiceLive
    }

    nonisolated static func makeDefaultFrame() -> SharedFrameModel {
        let approvedID = UUID()
        let pendingID = UUID()
        let now = Date()
        return SharedFrameModel(
            title: "Sample Frame (Preview)",
            inviteToken: Self.generateToken(),
            isInviteLinkActive: true,
            senders: [
                SharedFrameSender(
                    id: approvedID,
                    displayName: "Sample sender 1",
                    status: .approved,
                    requestedAt: now.addingTimeInterval(-86_400 * 3)
                ),
                SharedFrameSender(
                    id: pendingID,
                    displayName: "Sample sender 2",
                    status: .pending,
                    requestedAt: now.addingTimeInterval(-3_600)
                )
            ],
            photos: [
                SharedFramePhoto(
                    senderID: approvedID,
                    senderName: "Sample sender 1",
                    caption: "Sample photo caption",
                    receivedAt: now.addingTimeInterval(-7_200),
                    isClip: false,
                    isHearted: false,
                    itemKind: .photo
                ),
                SharedFramePhoto(
                    senderID: approvedID,
                    senderName: "Sample sender 1",
                    caption: "",
                    receivedAt: now.addingTimeInterval(-3_600),
                    isClip: false,
                    isHearted: false,
                    itemKind: .note,
                    noteText: "Sample one-line note preview"
                )
            ],
            quietHours: SharedFrameQuietHours(isEnabled: false, startHour: 22, endHour: 7)
        )
    }

    func regenerateInviteLink(for frameID: UUID) {
        guard let index = frames.firstIndex(where: { $0.id == frameID }) else { return }
        let newToken = Self.generateToken()
        frames[index].inviteToken = newToken
        frames[index].isInviteLinkActive = true
        frames[index].inboundEmailAddress = SharedFrameModel.makeInboundEmailAddress(
            from: newToken,
            fallbackID: frames[index].id
        )
        lastActionMessage = "Created a new private link and email address. Previous links no longer work."
    }

    func revokeInviteLink(for frameID: UUID) {
        guard let index = frames.firstIndex(where: { $0.id == frameID }) else { return }
        frames[index].revokeInviteLink()
        lastActionMessage = "Invite link revoked and private email rotated. Existing approved senders can still send photos."
    }

    func approveSender(_ senderID: UUID, in frameID: UUID) {
        guard let frameIndex = frames.firstIndex(where: { $0.id == frameID }),
              let senderIndex = frames[frameIndex].senders.firstIndex(where: { $0.id == senderID }) else {
            return
        }
        let approvedCount = frames[frameIndex].approvedSenders.count
        guard approvedCount < plan.maxSendersPerFrame else {
            lastActionMessage = "This frame has reached the \(plan.maxSendersPerFrame)-sender limit for the \(plan.title) plan."
            return
        }
        frames[frameIndex].senders[senderIndex].status = .approved
        let name = frames[frameIndex].senders[senderIndex].displayName
        lastActionMessage = "Approved \(name). Future photos from \(name) appear automatically."
    }

    func declineSender(_ senderID: UUID, in frameID: UUID) {
        guard let frameIndex = frames.firstIndex(where: { $0.id == frameID }),
              let senderIndex = frames[frameIndex].senders.firstIndex(where: { $0.id == senderID }) else {
            return
        }
        let name = frames[frameIndex].senders[senderIndex].displayName
        frames[frameIndex].senders.remove(at: senderIndex)
        lastActionMessage = "Declined request from \(name)."
    }

    func blockSender(_ senderID: UUID, in frameID: UUID) {
        guard let frameIndex = frames.firstIndex(where: { $0.id == frameID }),
              let senderIndex = frames[frameIndex].senders.firstIndex(where: { $0.id == senderID }) else {
            return
        }
        frames[frameIndex].senders[senderIndex].status = .blocked
        let name = frames[frameIndex].senders[senderIndex].displayName
        lastActionMessage = "Blocked \(name). Their photos are hidden and they cannot send to this frame."
    }

    func unblockSender(_ senderID: UUID, in frameID: UUID) {
        guard let frameIndex = frames.firstIndex(where: { $0.id == frameID }),
              let senderIndex = frames[frameIndex].senders.firstIndex(where: { $0.id == senderID }) else {
            return
        }
        frames[frameIndex].senders[senderIndex].status = .approved
        let name = frames[frameIndex].senders[senderIndex].displayName
        lastActionMessage = "Unblocked \(name)."
    }

    func reportPhoto(_ photoID: UUID, in frameID: UUID, reason: SharedPhotoReportReason) {
        guard let frameIndex = frames.firstIndex(where: { $0.id == frameID }),
              let photoIndex = frames[frameIndex].photos.firstIndex(where: { $0.id == photoID }) else {
            return
        }
        frames[frameIndex].photos[photoIndex].isReported = true
        lastActionMessage = "Photo reported (\(reason.title.lowercased())) and removed from this frame."
    }

    func toggleHeart(for photoID: UUID, in frameID: UUID) {
        guard plan.supportsHeartReactions,
              let frameIndex = frames.firstIndex(where: { $0.id == frameID }),
              let photoIndex = frames[frameIndex].photos.firstIndex(where: { $0.id == photoID }) else {
            return
        }
        frames[frameIndex].photos[photoIndex].isHearted.toggle()
    }

    func updateQuietHours(_ quietHours: SharedFrameQuietHours, for frameID: UUID) {
        guard plan.supportsQuietHours,
              let frameIndex = frames.firstIndex(where: { $0.id == frameID }) else {
            return
        }
        frames[frameIndex].quietHours = quietHours
    }

    func setMonthlyFilmStripRecapEnabled(_ enabled: Bool, for frameID: UUID) {
        guard let frameIndex = frames.firstIndex(where: { $0.id == frameID }) else {
            return
        }
        frames[frameIndex].monthlyFilmStripRecapEnabled = enabled
    }

    nonisolated private static func generateToken() -> String {
        let raw = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        return String(raw.prefix(16))
    }
}

// MARK: - Shared Frames View

/// Native macOS sheet/view for managing Shared Frames, private QR invites,
/// one-time sender approvals, moderation controls, and Free vs Shared plan comparison.
struct SharedFramesView<Store: SharedFramesStore>: View {
    @ObservedObject var store: Store
    @ObservedObject var proStore: ArrasProStore
    var showsDismissFooter: Bool

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var selectedFrameID: UUID?
    @State private var copiedLinkConfirmation = false
    @State private var copyConfirmationID = UUID()
    @State private var copiedEmailConfirmation = false
    @State private var emailCopyConfirmationID = UUID()
    @State private var pendingBlockTarget: SharedFrameSender?
    @State private var pendingRevokeFrameID: UUID?

    @MainActor
    init(
        store: Store,
        proStore: ArrasProStore? = nil,
        showsDismissFooter: Bool = true
    ) {
        self.store = store
        self._proStore = ObservedObject(wrappedValue: proStore ?? ArrasProStore.shared)
        self.showsDismissFooter = showsDismissFooter
    }

    private var selectedFrame: SharedFrameModel? {
        if let selectedFrameID,
           let match = store.frames.first(where: { $0.id == selectedFrameID }) {
            return match
        }
        return store.frames.first
    }

    private var hasSharedPlanAccess: Bool {
        store.plan == .shared || proStore.hasSharedFramesSubscription
    }

    private var canConfigureMonthlyRecap: Bool {
        hasSharedPlanAccess && proStore.hasProAccess
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if !store.isServiceLive {
                        laterReleaseBanner
                    }
                    planComparisonSection
                    if let frame = selectedFrame {
                        if store.frames.count > 1 {
                            framePicker
                        }
                        inviteSection(for: frame)
                        pendingSendersSection(for: frame)
                        sendersModerationSection(for: frame)
                        recentPhotosSection(for: frame)
                        quietHoursSection(for: frame)
                    }
                    if let status = store.lastActionMessage {
                        Text(status)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("shared-frames-status")
                    }
                }
                .padding(20)
            }
            if showsDismissFooter {
                Divider()
                HStack {
                    Spacer()
                    Button("Done") { dismiss() }
                        .keyboardShortcut(.cancelAction)
                        .accessibilityIdentifier("shared-frames-done")
                }
                .padding(16)
            }
        }
        .frame(minWidth: 520, idealWidth: 560, minHeight: 500, idealHeight: Constants.editorHeight(680))
        .onAppear {
            if selectedFrameID == nil {
                selectedFrameID = store.frames.first?.id
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.16), value: copiedLinkConfirmation)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.16), value: copiedEmailConfirmation)
        .confirmationDialog(
            "Block \(pendingBlockTarget?.displayName ?? "sender")?",
            isPresented: Binding(
                get: { pendingBlockTarget != nil },
                set: { if !$0 { pendingBlockTarget = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Block Sender", role: .destructive) {
                if let sender = pendingBlockTarget, let frame = selectedFrame {
                    store.blockSender(sender.id, in: frame.id)
                }
                pendingBlockTarget = nil
            }
            Button("Cancel", role: .cancel) {
                pendingBlockTarget = nil
            }
        } message: {
            Text("Blocked senders cannot send new photos to this frame, and their existing photos are hidden.")
        }
        .confirmationDialog(
            "Revoke this private invite link?",
            isPresented: Binding(
                get: { pendingRevokeFrameID != nil },
                set: { if !$0 { pendingRevokeFrameID = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Revoke Link", role: .destructive) {
                if let frameID = pendingRevokeFrameID {
                    store.revokeInviteLink(for: frameID)
                }
                pendingRevokeFrameID = nil
            }
            Button("Cancel", role: .cancel) {
                pendingRevokeFrameID = nil
            }
        } message: {
            Text("Anyone who has the old link or QR code will not be able to request access. Already approved senders keep working.")
        }
    }

    // MARK: - Header & Release Notice

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text("Shared Frames")
                        .font(.headline)
                        .accessibilityAddTraits(.isHeader)
                    if !store.isServiceLive {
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
                Text("Let approved family and friends send photos straight to a private frame on your desktop.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(20)
    }

    private var laterReleaseBanner: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "clock")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.top, 1)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("Planned for a later release")
                    .font(.system(size: 12, weight: .semibold))
                Text("Shared Frames hosting is not active yet. You can preview how invites, one-time approvals, reporting and blocking work here.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .settingsSectionSurface()
        .accessibilityIdentifier("shared-frames-later-release")
    }

    // MARK: - Plan Comparison

    private var planComparisonSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Plans")
                .font(.subheadline.weight(.semibold))
                .accessibilityAddTraits(.isHeader)

            HStack(alignment: .top, spacing: 12) {
                planCard(
                    title: "Free",
                    price: "Included",
                    isCurrent: store.plan == .free,
                    bullets: [
                        "1 shared frame",
                        "Up to 2 senders",
                        "Newest photo only",
                        "One-time sender approval, report and block"
                    ]
                )

                planCard(
                    title: "Shared",
                    price: "$1.99/month or $14.99/year",
                    isCurrent: hasSharedPlanAccess,
                    bullets: [
                        "Family plan covers everyone",
                        "Up to 10 shared frames, 20 senders each",
                        "History of the last 100 photos and month-end 4-photo film strip recaps",
                        "10-second clips, doodles, 1-line notes, quiet hours and heart reactions"
                    ]
                )
            }

            if store.isServiceLive && !proStore.hasSharedFramesSubscription {
                HStack(spacing: 8) {
                    Button("Subscribe Monthly ($1.99/mo)") {
                        Task { @MainActor in
                            _ = await proStore.purchaseProduct(id: ArrasProStore.sharedMonthlyProductID)
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Button("Subscribe Yearly ($14.99/yr)") {
                        Task { @MainActor in
                            _ = await proStore.purchaseProduct(id: ArrasProStore.sharedYearlyProductID)
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
            }

            Divider().padding(.vertical, 2)

            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "gift")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Gift a year of Shared Frames ($14.99)")
                        .font(.system(size: 12, weight: .medium))
                    Text(
                        store.isServiceLive
                            ? "Send a one-year Shared Frames pass to family or friends through the Mac App Store."
                            : "Available when Shared Frames launches."
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .accessibilityIdentifier("shared-frames-gift-row")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .settingsSectionSurface()
    }

    private func planCard(title: String, price: String, isCurrent: Bool, bullets: [String]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                if isCurrent {
                    Text("Current")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(Color.accentColor)
                }
            }
            Text(price)
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
            Divider().padding(.vertical, 2)
            ForEach(bullets, id: \.self) { line in
                Text("• \(line)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color(nsColor: .windowBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(
                    isCurrent ? Color.accentColor.opacity(0.45) : Color.primary.opacity(0.1),
                    lineWidth: 1
                )
        )
    }

    // MARK: - Frame Picker

    private var framePicker: some View {
        Picker("Frame", selection: $selectedFrameID) {
            ForEach(store.frames) { frame in
                Text(frame.title).tag(Optional(frame.id))
            }
        }
        .pickerStyle(.menu)
        .accessibilityIdentifier("shared-frames-picker")
    }

    // MARK: - Private Invite Link & QR Code

    private func inviteSection(for frame: SharedFrameModel) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Private invite link")
                .font(.subheadline.weight(.semibold))
                .accessibilityAddTraits(.isHeader)

            HStack(alignment: .top, spacing: 16) {
                if store.isServiceLive {
                    qrCodeBox(for: frame)
                } else {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color(nsColor: .underPageBackgroundColor))
                        .frame(width: 112, height: 112)
                        .overlay(
                            VStack(spacing: 4) {
                                Image(systemName: "qrcode")
                                    .font(.title2)
                                    .foregroundStyle(.secondary)
                                Text("Preview")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        )
                        .accessibilityLabel("Sample invite QR code preview")
                }

                VStack(alignment: .leading, spacing: 8) {
                    if !store.isServiceLive {
                        Text("Private invite links, QR codes, and frame email addresses activate when Shared Frames launches in a later release. Invited senders upload from a private web page with no app or account required.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    } else if let url = frame.inviteURL {
                        Text(url.absoluteString)
                            .font(.system(size: 11, design: .monospaced))
                            .textSelection(.enabled)
                            .lineLimit(2)
                            .accessibilityIdentifier("shared-frame-invite-url")

                        Text("Share this link or QR code privately. Invited senders use a private web page with no app or account required, and you approve each new sender once.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)

                        HStack(spacing: 8) {
                            Button(copiedLinkConfirmation ? "Copied" : "Copy Link") {
                                copyInviteLink(url)
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .accessibilityIdentifier("shared-frame-copy-link")
                            .accessibilityHint("Copies the private invite link to the clipboard")

                            Button("New Link") {
                                store.regenerateInviteLink(for: frame.id)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .accessibilityIdentifier("shared-frame-new-link")

                            Button("Revoke Link", role: .destructive) {
                                pendingRevokeFrameID = frame.id
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .accessibilityIdentifier("shared-frame-revoke-link")
                        }
                    } else {
                        Text("Invite link revoked.")
                            .font(.callout.weight(.medium))
                            .accessibilityIdentifier("shared-frame-link-revoked")
                        Text("Create a new private link whenever you want to invite another sender. Invited senders use a private web page with no app or account required.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Button("Create New Link") {
                            store.regenerateInviteLink(for: frame.id)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .accessibilityIdentifier("shared-frame-create-link")
                    }
                }
                Spacer(minLength: 0)
            }

            Divider().padding(.vertical, 2)

            inboundEmailRow(for: frame)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .settingsSectionSurface()
    }

    private func inboundEmailRow(for frame: SharedFrameModel) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "envelope")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Text("Private email address")
                    .font(.caption.weight(.semibold))
                if !store.isServiceLive {
                    Text("Preview")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(
                            Capsule(style: .continuous)
                                .fill(Color.secondary.opacity(0.14))
                        )
                }
                Spacer(minLength: 0)
                if store.isServiceLive {
                    Button(copiedEmailConfirmation ? "Copied" : "Copy Email") {
                        copyInboundEmail(frame.inboundEmailAddress)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .accessibilityIdentifier("shared-frame-copy-email")
                    .accessibilityHint("Copies the private frame email address to the clipboard")
                }
            }

            if store.isServiceLive {
                Text(frame.inboundEmailAddress)
                    .font(.system(size: 11, design: .monospaced))
                    .textSelection(.enabled)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .accessibilityIdentifier("shared-frame-inbound-email")
            } else {
                Text(frame.inboundEmailAddress)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .accessibilityIdentifier("shared-frame-inbound-email")
            }

            Text(
                store.isServiceLive
                    ? "Approved senders can email photos to this address directly. Revoking the invite link rotates this address automatically."
                    : "Email-to-frame delivery becomes active when Shared Frames launches. Revoking the invite link rotates this address."
            )
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private func qrCodeBox(for frame: SharedFrameModel) -> some View {
        if let url = frame.inviteURL,
           let qrImage = SharedFrameQRCodeGenerator.makeImage(from: url.absoluteString, dimension: 112) {
            Image(nsImage: qrImage)
                .interpolation(.none)
                .resizable()
                .frame(width: 112, height: 112)
                .padding(8)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.white)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.15), lineWidth: 1)
                )
                .accessibilityLabel("Invite QR code for \(frame.title)")
                .accessibilityHint("Scan with a phone camera to request access to this shared frame")
        } else {
            VStack(spacing: 6) {
                Image(systemName: "qrcode")
                    .font(.title2)
                    .foregroundStyle(.secondary)
                Text("Revoked")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .frame(width: 128, height: 128)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color(nsColor: .windowBackgroundColor))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
            )
            .accessibilityLabel("Invite QR code inactive")
        }
    }

    // MARK: - Pending Sender Approvals

    private func pendingSendersSection(for frame: SharedFrameModel) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Waiting for one-time approval")
                .font(.subheadline.weight(.semibold))
                .accessibilityAddTraits(.isHeader)

            if frame.pendingSenders.isEmpty {
                Text("No pending sender requests.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(frame.pendingSenders) { sender in
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(sender.displayName)
                                .font(.system(size: 12, weight: .medium))
                            Text("Requested access to \(frame.title)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Approve") {
                            store.approveSender(sender.id, in: frame.id)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .accessibilityIdentifier("shared-approve-\(sender.id.uuidString)")

                        Button("Decline") {
                            store.declineSender(sender.id, in: frame.id)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Button("Block", role: .destructive) {
                            pendingBlockTarget = sender
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .settingsSectionSurface()
    }

    // MARK: - Approved & Blocked Senders

    private func sendersModerationSection(for frame: SharedFrameModel) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Approved senders")
                    .font(.subheadline.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Text("\(frame.approvedSenders.count) of \(store.plan.maxSendersPerFrame)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }

            if frame.approvedSenders.isEmpty {
                Text("No approved senders yet.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(frame.approvedSenders) { sender in
                    HStack {
                        Text(sender.displayName)
                            .font(.system(size: 12))
                        Spacer()
                        Button("Block", role: .destructive) {
                            pendingBlockTarget = sender
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .accessibilityHint("Blocks \(sender.displayName) from sending photos to this frame")
                    }
                }
            }

            if !frame.blockedSenders.isEmpty {
                Divider().padding(.vertical, 2)
                Text("Blocked senders")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                ForEach(frame.blockedSenders) { sender in
                    HStack {
                        Text(sender.displayName)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Unblock") {
                            store.unblockSender(sender.id, in: frame.id)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .settingsSectionSurface()
    }

    // MARK: - Recent Photos (Report & Reactions)

    private func recentPhotosSection(for frame: SharedFrameModel) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Recent photos")
                .font(.subheadline.weight(.semibold))
                .accessibilityAddTraits(.isHeader)

            if frame.visiblePhotos.isEmpty {
                Text("No photos received yet.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(frame.visiblePhotos) { photo in
                    HStack(alignment: .center, spacing: 10) {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text(photo.senderName)
                                    .font(.system(size: 12, weight: .medium))
                                itemKindBadge(for: photo.itemKind)
                            }
                            if !photo.caption.isEmpty {
                                Text(photo.caption)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            if let noteText = photo.noteText, !noteText.isEmpty {
                                Text(noteText)
                                    .font(.caption)
                                    .foregroundStyle(photo.itemKind == .note ? .primary : .secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        Spacer()

                        if store.plan.supportsHeartReactions {
                            Button {
                                store.toggleHeart(for: photo.id, in: frame.id)
                            } label: {
                                Image(systemName: photo.isHearted ? "heart.fill" : "heart")
                                    .foregroundStyle(photo.isHearted ? Color.red : Color.secondary)
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel(photo.isHearted ? "Remove heart reaction" : "Send heart reaction")
                            .accessibilityValue(photo.isHearted ? "Hearted" : "Not hearted")
                        }

                        Menu("Report") {
                            ForEach(SharedPhotoReportReason.allCases) { reason in
                                Button(reason.title, role: .destructive) {
                                    store.reportPhoto(photo.id, in: frame.id, reason: reason)
                                }
                            }
                        }
                        .controlSize(.small)
                        .accessibilityLabel("Report item from \(photo.senderName)")
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .settingsSectionSurface()
    }

    private func itemKindBadge(for kind: SharedFrameItemKind) -> some View {
        HStack(spacing: 3) {
            Image(systemName: kind.systemImageName)
                .font(.system(size: 9))
                .accessibilityHidden(true)
            Text(kind.displayName)
                .font(.caption2.weight(.medium))
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(
            Capsule(style: .continuous)
                .fill(Color.secondary.opacity(0.12))
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(kind.displayName)
        .accessibilityIdentifier("shared-item-kind-\(kind.rawValue)")
    }

    // MARK: - Frame Settings (Quiet Hours & Monthly Recap)

    private func quietHoursSection(for frame: SharedFrameModel) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Frame settings")
                .font(.subheadline.weight(.semibold))
                .accessibilityAddTraits(.isHeader)

            Toggle("Pause incoming frame updates during quiet hours", isOn: Binding(
                get: { frame.quietHours.isEnabled },
                set: { enabled in
                    var updated = frame.quietHours
                    updated.isEnabled = enabled
                    store.updateQuietHours(updated, for: frame.id)
                }
            ))
            .toggleStyle(.checkbox)
            .disabled(!store.plan.supportsQuietHours)

            if !store.plan.supportsQuietHours {
                Text("Quiet hours, 10-second clips, 100-photo history and heart reactions are included in the Shared plan.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else if frame.quietHours.isEnabled {
                HStack(spacing: 12) {
                    Picker("From", selection: Binding(
                        get: { frame.quietHours.startHour },
                        set: { hour in
                            var updated = frame.quietHours
                            updated.startHour = hour
                            store.updateQuietHours(updated, for: frame.id)
                        }
                    )) {
                        ForEach(0..<24, id: \.self) { hour in
                            Text(Self.formattedHour(hour)).tag(hour)
                        }
                    }
                    .fixedSize()

                    Picker("To", selection: Binding(
                        get: { frame.quietHours.endHour },
                        set: { hour in
                            var updated = frame.quietHours
                            updated.endHour = hour
                            store.updateQuietHours(updated, for: frame.id)
                        }
                    )) {
                        ForEach(0..<24, id: \.self) { hour in
                            Text(Self.formattedHour(hour)).tag(hour)
                        }
                    }
                    .fixedSize()
                }
            }

            Divider().padding(.vertical, 2)

            Toggle("Month-end 4-photo film strip recap", isOn: Binding(
                get: { frame.monthlyFilmStripRecapEnabled },
                set: { enabled in
                    store.setMonthlyFilmStripRecapEnabled(enabled, for: frame.id)
                }
            ))
            .toggleStyle(.checkbox)
            .disabled(!canConfigureMonthlyRecap)
            .accessibilityIdentifier("shared-frame-monthly-recap-toggle")

            Text(monthlyRecapCaption)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .settingsSectionSurface()
    }

    private var monthlyRecapCaption: String {
        if canConfigureMonthlyRecap {
            if store.isServiceLive {
                return "Creates a 4-photo Film Lab strip at the end of each month from photos sent to this frame."
            }
            return "Creates a 4-photo Film Lab strip at the end of each month once Shared Frames launches."
        }
        if !hasSharedPlanAccess && !proStore.hasProAccess {
            return "Creates a 4-photo Film Lab strip at the end of each month. Requires Arras Pro and the Shared plan."
        }
        if !hasSharedPlanAccess {
            return "Requires the Shared plan for monthly photo history."
        }
        return "Requires Arras Pro for Film Lab photo-booth strips."
    }

    // MARK: - Helpers

    private func copyInviteLink(_ url: URL) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(url.absoluteString, forType: .string)
        let token = UUID()
        copyConfirmationID = token
        copiedLinkConfirmation = true
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            if copyConfirmationID == token {
                copiedLinkConfirmation = false
            }
        }
    }

    private func copyInboundEmail(_ email: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(email, forType: .string)
        let token = UUID()
        emailCopyConfirmationID = token
        copiedEmailConfirmation = true
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            if emailCopyConfirmationID == token {
                copiedEmailConfirmation = false
            }
        }
    }

    private static func formattedHour(_ hour: Int) -> String {
        let clamped = min(23, max(0, hour))
        let display = clamped % 12 == 0 ? 12 : clamped % 12
        let period = clamped < 12 ? "AM" : "PM"
        return "\(display):00 \(period)"
    }
}

// MARK: - Convenience Initializer

extension SharedFramesView where Store == LocalSharedFramesStore {
    @MainActor
    init(
        proStore: ArrasProStore? = nil,
        showsDismissFooter: Bool = true
    ) {
        self.init(
            store: LocalSharedFramesStore.shared,
            proStore: proStore,
            showsDismissFooter: showsDismissFooter
        )
    }
}
