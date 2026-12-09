import XCTest
@testable import Arras

@MainActor
final class ArrasProStoreTests: XCTestCase {
    private var suiteName: String!
    private var defaults: UserDefaults!
    private var utcCalendar: Calendar!

    override func setUp() {
        super.setUp()
        suiteName = "com.yashashwi.arras.proStoreTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
        utcCalendar = Calendar(identifier: .gregorian)
        utcCalendar.timeZone = TimeZone(secondsFromGMT: 0)!
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        suiteName = nil
        utcCalendar = nil
        super.tearDown()
    }

    private func utcDate(_ year: Int, _ month: Int, _ day: Int, hour: Int = 0, minute: Int = 0, second: Int = 0) -> Date {
        utcCalendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute, second: second))!
    }

    private func makeStore(
        now: @escaping () -> Date = Date.init,
        openURL: @escaping @MainActor (URL) -> Bool = { _ in true }
    ) -> ArrasProStore {
        ArrasProStore(defaults: defaults, now: now, calendar: utcCalendar, openURL: openURL)
    }

    private func assertCreditsError(
        _ expected: ArrasProStore.CreditsError,
        file: StaticString = #filePath,
        line: UInt = #line,
        _ operation: () async throws -> URL
    ) async {
        do {
            _ = try await operation()
            XCTFail("Expected \(expected)", file: file, line: line)
        } catch let error as ArrasProStore.CreditsError {
            XCTAssertEqual(error, expected, file: file, line: line)
        } catch {
            XCTFail("Unexpected error: \(error)", file: file, line: line)
        }
    }

    // MARK: - Defaults & Early-Buyer Grandfathering

    func testNonEarlyBuyerDefaults() {
        let now = utcDate(2026, 12, 12, hour: 12)
        let store = makeStore(now: { now })

        XCTAssertFalse(store.isEarlyBuyer)
        XCTAssertFalse(store.hasPurchasedPro)
        XCTAssertFalse(store.hasProAccess)
        XCTAssertEqual(store.creditsBalance, 0)
        XCTAssertNil(store.earlyBuyerMessage)
        XCTAssertTrue(store.canStartFreeTrial)
        XCTAssertFalse(store.isTrialActive)
        XCTAssertEqual(store.trialDaysRemaining, 0)

        let qualified = store.evaluateOriginalPurchase(originalPurchaseDate: utcDate(2026, 12, 10), originalAppVersion: "2.6.0")
        XCTAssertFalse(qualified)
        XCTAssertFalse(store.isEarlyBuyer)
        XCTAssertFalse(store.hasProAccess)
        XCTAssertEqual(store.creditsBalance, 0)
        XCTAssertNil(store.earlyBuyerMessage)
    }

    func testEarlyBuyerDetectionByVersionGrantsProFourCreditsAndQuietMessage() {
        let store = makeStore()
        XCTAssertTrue(store.evaluateOriginalPurchase(originalPurchaseDate: utcDate(2026, 12, 15), originalAppVersion: "2.5.3"))
        XCTAssertTrue(store.isEarlyBuyer)
        XCTAssertTrue(store.hasProAccess)
        XCTAssertFalse(store.canStartFreeTrial)
        XCTAssertEqual(store.creditsBalance, 4)
        XCTAssertEqual(store.earlyBuyerMessage, "Thanks for buying Arras early. Pro is yours.")

        // Re-evaluating never double-grants bonus credits.
        store.evaluateOriginalPurchase(originalPurchaseDate: utcDate(2026, 11, 1), originalAppVersion: "2.5.0")
        XCTAssertEqual(store.creditsBalance, 4)

        let reloaded = makeStore()
        XCTAssertTrue(reloaded.isEarlyBuyer)
        XCTAssertTrue(reloaded.hasProAccess)
        XCTAssertEqual(reloaded.creditsBalance, 4)
        XCTAssertEqual(reloaded.earlyBuyerMessage, "Thanks for buying Arras early. Pro is yours.")
    }

    func testEarlyBuyerDetectionByPurchaseDateBeforeTransitionCutoff() {
        let store = makeStore()
        let qualified = store.evaluateOriginalPurchase(
            originalPurchaseDate: utcDate(2026, 12, 9, hour: 23, minute: 59, second: 59),
            originalAppVersion: "2.6.0"
        )
        XCTAssertTrue(qualified)
        XCTAssertTrue(store.isEarlyBuyer)
        XCTAssertTrue(store.hasProAccess)
        XCTAssertEqual(store.creditsBalance, 4)
        XCTAssertEqual(store.earlyBuyerMessage, "Thanks for buying Arras early. Pro is yours.")
    }

    func testVersionComparisonHandlesMultiDigitSemanticVersions() {
        XCTAssertTrue(ArrasProStore.isVersion("2.5.9", olderThan: "2.6.0"))
        XCTAssertTrue(ArrasProStore.isVersion("2.5", olderThan: "2.6.0"))
        XCTAssertTrue(ArrasProStore.isVersion("1.0", olderThan: "2.6.0"))
        XCTAssertFalse(ArrasProStore.isVersion("2.6.0", olderThan: "2.6.0"))
        XCTAssertFalse(ArrasProStore.isVersion("2.6.1", olderThan: "2.6.0"))
        XCTAssertFalse(ArrasProStore.isVersion("2.10.0", olderThan: "2.6.0"))
        XCTAssertFalse(ArrasProStore.isVersion("", olderThan: "2.6.0"))
    }

    func testSandboxAppTransactionDoesNotGrantEarlyBuyerStatus() {
        let store = makeStore(now: { self.utcDate(2026, 12, 12) })
        let granted = store.evaluateOriginalPurchase(
            originalPurchaseDate: utcDate(2026, 10, 1),
            originalAppVersion: "2.5.3",
            isProductionEnvironment: false
        )
        XCTAssertFalse(granted)
        XCTAssertFalse(store.isEarlyBuyer)
        XCTAssertFalse(store.hasProAccess)
        XCTAssertEqual(store.creditsBalance, 0)
    }

    // MARK: - 14-Day Free Trial & Offer Deadline

    func testFourteenDayFreeTrialLifecycleAndNonRepeatability() {
        var currentDate = utcDate(2026, 12, 10, hour: 9)
        let store = makeStore(now: { currentDate })

        XCTAssertTrue(store.canStartFreeTrial)
        XCTAssertFalse(store.isTrialActive)
        XCTAssertEqual(store.trialDaysRemaining, 0)
        XCTAssertFalse(store.hasProAccess)

        XCTAssertTrue(store.startFreeTrial())
        XCTAssertFalse(store.canStartFreeTrial)
        XCTAssertTrue(store.isTrialActive)
        XCTAssertTrue(store.hasProAccess)
        XCTAssertEqual(store.trialDaysRemaining, 14)
        XCTAssertFalse(store.startFreeTrial())

        currentDate = utcDate(2026, 12, 13, hour: 9)
        XCTAssertTrue(store.isTrialActive)
        XCTAssertEqual(store.trialDaysRemaining, 11)

        currentDate = utcDate(2026, 12, 23, hour: 21)
        XCTAssertTrue(store.isTrialActive)
        XCTAssertEqual(store.trialDaysRemaining, 1)

        currentDate = utcDate(2026, 12, 24, hour: 9)
        XCTAssertFalse(store.isTrialActive)
        XCTAssertFalse(store.hasProAccess)
        XCTAssertEqual(store.trialDaysRemaining, 0)
        XCTAssertFalse(store.canStartFreeTrial)
        XCTAssertFalse(store.startFreeTrial())

        let reloaded = makeStore(now: { currentDate })
        XCTAssertFalse(reloaded.canStartFreeTrial)
        XCTAssertFalse(reloaded.isTrialActive)
        XCTAssertFalse(reloaded.hasProAccess)
        XCTAssertFalse(reloaded.startFreeTrial())
    }

    func testTrialExpirationUpdatesPublishedHasProAccess() {
        var current = utcDate(2026, 12, 10)
        let store = makeStore(now: { current })
        XCTAssertFalse(store.hasProAccess)
        XCTAssertFalse(store.cachedHasProAccess)
        XCTAssertTrue(store.startFreeTrial())
        XCTAssertTrue(store.hasProAccess)
        XCTAssertTrue(store.cachedHasProAccess)

        current = utcDate(2026, 12, 25)
        store.refreshTrialExpirationState()
        XCTAssertFalse(store.isTrialActive)
        XCTAssertFalse(store.hasProAccess)
        XCTAssertFalse(store.cachedHasProAccess)
    }

    func testTwentyPercentDiscountDeadlineCutoff() {
        XCTAssertTrue(ArrasProStore.isTwentyPercentDiscountActive(at: utcDate(2026, 12, 9, hour: 12), calendar: utcCalendar))
        XCTAssertTrue(ArrasProStore.isTwentyPercentDiscountActive(at: utcDate(2026, 12, 25), calendar: utcCalendar))
        XCTAssertTrue(ArrasProStore.isTwentyPercentDiscountActive(at: utcDate(2026, 12, 25, hour: 23, minute: 59, second: 59), calendar: utcCalendar))
        XCTAssertFalse(ArrasProStore.isTwentyPercentDiscountActive(at: utcDate(2026, 12, 26), calendar: utcCalendar))
        XCTAssertFalse(ArrasProStore.isTwentyPercentDiscountActive(at: utcDate(2027, 1, 1), calendar: utcCalendar))

        var clock = utcDate(2026, 12, 25, hour: 23, minute: 59)
        let store = makeStore(now: { clock })
        XCTAssertTrue(store.isTwentyPercentDiscountActive)
        clock = utcDate(2026, 12, 26)
        XCTAssertFalse(store.isTwentyPercentDiscountActive)
    }

    func testOfferCodeRedeemOpensMacAppStoreURL() {
        var openedURLs: [URL] = []
        var now = utcDate(2026, 12, 20)
        let store = makeStore(now: { now }, openURL: { openedURLs.append($0); return true })

        XCTAssertTrue(store.presentOfferCodeRedeemSheet())
        XCTAssertEqual(openedURLs.first?.absoluteString, "macappstores://apps.apple.com/redeem?code=\(MigrationOfferPolicy.earlyUserOfferCode)")

        openedURLs.removeAll()
        now = utcDate(2026, 12, 26)
        XCTAssertTrue(store.presentOfferCodeRedeemSheet())
        XCTAssertEqual(openedURLs, [ArrasProStore.offerCodeRedeemURL])
    }

    // MARK: - Product IDs & Starter Credits

    func testStoreKitProductIdentifiersMatchContract() {
        XCTAssertEqual(ArrasProStore.proLifetimeProductID, "com.yashashwi.arras.pro.lifetime")
        XCTAssertEqual(ArrasProStore.proTrialProductID, "com.yashashwi.arras.pro.trial14")
        XCTAssertTrue(ArrasProStore.allProductIDs.contains(ArrasProStore.proTrialProductID))
        XCTAssertEqual(ArrasProStore.credits10ProductID, "com.yashashwi.arras.credits.10")
        XCTAssertEqual(ArrasProStore.credits25ProductID, "com.yashashwi.arras.credits.25")
        XCTAssertEqual(ArrasProStore.sharedMonthlyProductID, "com.yashashwi.arras.shared.monthly")
        XCTAssertEqual(ArrasProStore.sharedYearlyProductID, "com.yashashwi.arras.shared.yearly")
        XCTAssertEqual(ArrasProStore.sharedFamilyYearlyProductID, "com.yashashwi.arras.shared.family.yearly")
    }

    func testProPurchaseGrantsFourStarterCreditsOnceIdempotently() async throws {
        let store = makeStore()
        XCTAssertEqual(ArrasProStore.proPurchaseBonusCredits, 4)

        store.grantProPurchaseStarterCreditsIfEligible()
        XCTAssertEqual(store.creditsBalance, 0)

        store.recordVerifiedProPurchase(isActive: false)
        XCTAssertFalse(store.hasPurchasedPro)
        XCTAssertEqual(store.creditsBalance, 0)

        store.recordVerifiedProPurchase(isActive: true)
        XCTAssertTrue(store.hasPurchasedPro)
        XCTAssertTrue(store.hasProAccess)
        XCTAssertTrue(store.cachedHasProAccess)
        XCTAssertEqual(store.creditsBalance, 4)

        store.recordVerifiedProPurchase(isActive: true)
        store.grantProPurchaseStarterCreditsIfEligible()
        XCTAssertEqual(store.creditsBalance, 4)

        _ = try await store.performCreditGeneration(tool: .smartUncrop, hasExplicitUploadConsent: true) {
            URL(fileURLWithPath: "/tmp/uncrop.png")
        }
        XCTAssertEqual(store.creditsBalance, 3)

        let reloaded = makeStore()
        reloaded.recordVerifiedProPurchase(isActive: true)
        reloaded.grantProPurchaseStarterCreditsIfEligible()
        XCTAssertEqual(reloaded.creditsBalance, 3)
    }

    func testEarlyBuyerIsNeverDoubleGrantedCreditsWhenProPurchaseTriggers() {
        let store = makeStore()
        XCTAssertTrue(store.evaluateOriginalPurchase(originalPurchaseDate: utcDate(2026, 11, 15), originalAppVersion: "2.5.3"))
        XCTAssertEqual(store.creditsBalance, 4)

        store.recordVerifiedProPurchase(isActive: true)
        store.grantProPurchaseStarterCreditsIfEligible()
        XCTAssertTrue(store.hasPurchasedPro)
        XCTAssertEqual(store.creditsBalance, 4)

        let reloaded = makeStore()
        reloaded.recordVerifiedProPurchase(isActive: true)
        XCTAssertEqual(reloaded.creditsBalance, 4)
    }

    func testProPurchaseThenEarlyBuyerEvaluationNeverDoubleGrantsCredits() {
        let store = makeStore()
        store.recordVerifiedProPurchase(isActive: true)
        XCTAssertEqual(store.creditsBalance, 4)

        XCTAssertTrue(store.evaluateOriginalPurchase(originalPurchaseDate: utcDate(2026, 11, 15), originalAppVersion: "2.5.3"))
        XCTAssertTrue(store.isEarlyBuyer)
        XCTAssertEqual(store.creditsBalance, 4)
    }

    // MARK: - Credits Consent Gate & Multi-Tool Execution

    func testLivingPortraitCannotUploadWithoutExplicitConsent() async {
        let store = makeStore()
        store.addCredits(4)

        XCTAssertFalse(store.canStartLivingPortrait(hasExplicitUploadConsent: false))
        XCTAssertFalse(CreditsConsentSheet.canProceedWithUpload(hasExplicitConsent: false, creditsBalance: 4, isBackendAvailable: true))

        var called = false
        await assertCreditsError(.consentRequired) {
            try await store.performLivingPortraitGeneration(hasExplicitUploadConsent: false) {
                called = true
                return URL(fileURLWithPath: "/tmp/portrait.mov")
            }
        }
        XCTAssertFalse(called)
        XCTAssertEqual(store.creditsBalance, 4)
    }

    func testLivingPortraitFailedGenerationNeverDeductsCredit() async {
        enum StubError: Error { case serverTimeout }
        let store = makeStore()
        store.addCredits(4)

        var attempts = 0
        do {
            _ = try await store.performLivingPortraitGeneration(hasExplicitUploadConsent: true) {
                attempts += 1
                throw StubError.serverTimeout
            }
            XCTFail("Expected generator failure to propagate")
        } catch is StubError {
            // Expected failure path.
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
        XCTAssertEqual(attempts, 1)
        XCTAssertEqual(store.creditsBalance, 4)
    }

    func testLivingPortraitSuccessDeductsTwoCreditsAndPersistsBalance() async throws {
        let store = makeStore()
        store.evaluateOriginalPurchase(originalPurchaseDate: nil, originalAppVersion: "2.5.3")
        XCTAssertEqual(store.creditsBalance, 4)

        let expectedOutput = URL(fileURLWithPath: "/tmp/living-portrait.mov")
        let result = try await store.performLivingPortraitGeneration(hasExplicitUploadConsent: true) { expectedOutput }
        XCTAssertEqual(result, expectedOutput)
        XCTAssertEqual(store.creditsBalance, 2)

        let reloaded = makeStore()
        XCTAssertEqual(reloaded.creditsBalance, 2)
        _ = try await reloaded.performLivingPortraitGeneration(hasExplicitUploadConsent: true) { expectedOutput }
        XCTAssertEqual(reloaded.creditsBalance, 0)

        var calledWithZeroCredits = false
        await assertCreditsError(.insufficientCredits(required: 2, available: 0)) {
            try await reloaded.performLivingPortraitGeneration(hasExplicitUploadConsent: true) {
                calledWithZeroCredits = true
                return expectedOutput
            }
        }
        XCTAssertFalse(calledWithZeroCredits)
    }

    func testAllFourCreditsToolsCostsFailureSafetyAndConsentGate() async throws {
        enum StubToolError: Error { case networkUnavailable }
        let expectedCosts: [(CreditsToolKind, Int)] = [
            (.livingPortrait, 2), (.restoreHeirloom, 2), (.smartUncrop, 1), (.cleanDistraction, 1)
        ]

        XCTAssertEqual(CreditsToolKind.allCases.count, 4)
        for (tool, cost) in expectedCosts { XCTAssertEqual(tool.creditCost, cost) }

        let store = makeStore()
        store.addCredits(6)

        for (tool, cost) in expectedCosts {
            let before = store.creditsBalance
            XCTAssertFalse(store.canStartCreditTool(tool, hasExplicitUploadConsent: false))
            var calledWithoutConsent = false
            await assertCreditsError(.consentRequired) {
                try await store.performCreditGeneration(tool: tool, hasExplicitUploadConsent: false) {
                    calledWithoutConsent = true
                    return URL(fileURLWithPath: "/tmp/\(tool.rawValue).out")
                }
            }
            XCTAssertFalse(calledWithoutConsent)
            XCTAssertEqual(store.creditsBalance, before)

            XCTAssertTrue(store.canStartCreditTool(tool, hasExplicitUploadConsent: true))
            do {
                _ = try await store.performCreditGeneration(tool: tool, hasExplicitUploadConsent: true) { throw StubToolError.networkUnavailable }
                XCTFail("Expected generator failure for \(tool.rawValue)")
            } catch is StubToolError {}
            XCTAssertEqual(store.creditsBalance, before)

            let expectedURL = URL(fileURLWithPath: "/tmp/\(tool.rawValue).out")
            let resultURL = try await store.performCreditGeneration(tool: tool, hasExplicitUploadConsent: true) { expectedURL }
            XCTAssertEqual(resultURL, expectedURL)
            XCTAssertEqual(store.creditsBalance, before - cost)
        }
        XCTAssertEqual(store.creditsBalance, 0)

        store.addCredits(1)
        XCTAssertTrue(store.canStartCreditTool(.cleanDistraction, hasExplicitUploadConsent: true))
        XCTAssertFalse(store.canStartCreditTool(.restoreHeirloom, hasExplicitUploadConsent: true))
        XCTAssertTrue(CreditsConsentSheet.canProceedWithUpload(hasExplicitConsent: true, creditsBalance: 1, isBackendAvailable: true, tool: .smartUncrop))
        XCTAssertFalse(CreditsConsentSheet.canProceedWithUpload(hasExplicitConsent: true, creditsBalance: 1, isBackendAvailable: true, tool: .restoreHeirloom))

        await assertCreditsError(.insufficientCredits(required: 2, available: 1)) {
            try await store.performCreditGeneration(tool: .restoreHeirloom, hasExplicitUploadConsent: true) {
                URL(fileURLWithPath: "/tmp/should-not-run.png")
            }
        }
        XCTAssertEqual(store.creditsBalance, 1)
    }

    // MARK: - Shared Frames Models, QR, Moderation & Recap

    func testSharedFrameModelCodableAndModerationFlows() throws {
        let store = LocalSharedFramesStore(plan: .free)
        let frame = try XCTUnwrap(store.frames.first)

        let decoded = try JSONDecoder().decode(SharedFrameModel.self, from: JSONEncoder().encode(frame))
        XCTAssertEqual(decoded, frame)

        let inviteURL = try XCTUnwrap(frame.inviteURL)
        XCTAssertNotNil(SharedFrameQRCodeGenerator.makeImage(from: inviteURL.absoluteString, dimension: 120))
        XCTAssertNil(SharedFrameQRCodeGenerator.makeImage(from: "   "))

        let pending = try XCTUnwrap(frame.pendingSenders.first)
        store.approveSender(pending.id, in: frame.id)
        XCTAssertTrue(store.frames[0].pendingSenders.isEmpty)
        XCTAssertTrue(store.frames[0].approvedSenders.contains { $0.id == pending.id })

        let photo = try XCTUnwrap(store.frames[0].visiblePhotos.first)
        store.reportPhoto(photo.id, in: frame.id, reason: .unwanted)
        XCTAssertFalse(store.frames[0].visiblePhotos.contains { $0.id == photo.id })

        let approved = try XCTUnwrap(store.frames[0].approvedSenders.first)
        store.blockSender(approved.id, in: frame.id)
        XCTAssertTrue(store.frames[0].blockedSenders.contains { $0.id == approved.id })

        store.revokeInviteLink(for: frame.id)
        XCTAssertNil(store.frames[0].inviteURL)
        XCTAssertFalse(store.frames[0].isInviteLinkActive)
    }

    func testSharedFrameInboundEmailRegeneratesOnRevokeAndLegacyPhotoJSONDecodes() throws {
        let store = LocalSharedFramesStore(plan: .shared)
        let initialFrame = try XCTUnwrap(store.frames.first)
        let originalEmail = initialFrame.inboundEmailAddress

        XCTAssertTrue(originalEmail.hasPrefix("frame-"))
        XCTAssertTrue(originalEmail.hasSuffix("@frames.tryarras.tech"))
        XCTAssertEqual(originalEmail, SharedFrameModel.makeInboundEmailAddress(from: initialFrame.inviteToken, fallbackID: initialFrame.id))
        XCTAssertTrue(initialFrame.monthlyFilmStripRecapEnabled)

        store.revokeInviteLink(for: initialFrame.id)
        let revoked = store.frames[0]
        XCTAssertNil(revoked.inviteURL)
        XCTAssertFalse(revoked.isInviteLinkActive)
        XCTAssertNotEqual(revoked.inboundEmailAddress, originalEmail)
        XCTAssertTrue(revoked.inboundEmailAddress.hasPrefix("frame-"))
        XCTAssertTrue(revoked.inboundEmailAddress.hasSuffix("@frames.tryarras.tech"))

        store.regenerateInviteLink(for: initialFrame.id)
        let regenerated = store.frames[0]
        XCTAssertEqual(regenerated.inboundEmailAddress, SharedFrameModel.makeInboundEmailAddress(from: regenerated.inviteToken, fallbackID: regenerated.id))

        let senderID = UUID(), legacyPhotoID = UUID(), legacyClipID = UUID()
        let legacyPhotoJSON = #"{"id":"\#(legacyPhotoID)","senderID":"\#(senderID)","senderName":"Grandma","caption":"Garden roses","receivedAt":0,"isClip":false,"isHearted":true,"isReported":false}"#
        let decodedPhoto = try JSONDecoder().decode(SharedFramePhoto.self, from: Data(legacyPhotoJSON.utf8))
        XCTAssertEqual(decodedPhoto.id, legacyPhotoID)
        XCTAssertEqual(decodedPhoto.itemKind, .photo)
        XCTAssertFalse(decodedPhoto.isClip)
        XCTAssertNil(decodedPhoto.noteText)

        let legacyClipJSON = #"{"id":"\#(legacyClipID)","senderID":"\#(senderID)","senderName":"Sam","caption":"Puppy wave","receivedAt":0,"isClip":true,"isHearted":false,"isReported":false}"#
        let decodedClip = try JSONDecoder().decode(SharedFramePhoto.self, from: Data(legacyClipJSON.utf8))
        XCTAssertEqual(decodedClip.id, legacyClipID)
        XCTAssertEqual(decodedClip.itemKind, .clip)
        XCTAssertTrue(decodedClip.isClip)
        XCTAssertNil(decodedClip.noteText)

        let noteItem = SharedFramePhoto(senderID: senderID, senderName: "Maya", caption: "", receivedAt: utcDate(2026, 12, 5), itemKind: .note, noteText: "Made it home safely")
        let decodedNote = try JSONDecoder().decode(SharedFramePhoto.self, from: JSONEncoder().encode(noteItem))
        XCTAssertEqual(decodedNote, noteItem)
        XCTAssertEqual(decodedNote.itemKind, .note)
        XCTAssertEqual(decodedNote.noteText, "Made it home safely")

        let legacyModelJSON = #"{"id":"\#(UUID())","title":"Family Frame","inviteToken":"abc1234567890def","isInviteLinkActive":true,"senders":[],"photos":[],"quietHours":{"isEnabled":false,"startHour":22,"endHour":7}}"#
        let decodedModel = try JSONDecoder().decode(SharedFrameModel.self, from: Data(legacyModelJSON.utf8))
        XCTAssertEqual(decodedModel.inboundEmailAddress, "frame-abc1234567@frames.tryarras.tech")
        XCTAssertTrue(decodedModel.monthlyFilmStripRecapEnabled)
    }

    func testSharedFrameRecapBuilderFilteringCappingAndFilmStripSettings() {
        let senderID = UUID()
        let decReference = utcDate(2026, 12, 31, hour: 18)

        func item(year: Int = 2026, month: Int = 12, day: Int, kind: SharedFrameItemKind = .photo, isClip: Bool = false, reported: Bool = false, note: String? = nil) -> SharedFramePhoto {
            SharedFramePhoto(senderID: senderID, senderName: "Alex", caption: "\(year)-\(month)-\(day)", receivedAt: utcDate(year, month, day, hour: 10), isClip: isClip, isReported: reported, itemKind: kind, noteText: note)
        }

        let dec1 = item(day: 1), dec5 = item(day: 5), dec12 = item(day: 12), dec18 = item(day: 18), dec24 = item(day: 24), dec30 = item(day: 30)
        let decReported = item(day: 15, reported: true)
        let decClip = item(day: 16, kind: .clip, isClip: true)
        let decDoodle = item(day: 17, kind: .doodle)
        let decNote = item(day: 19, kind: .note, note: "Happy holidays")
        let novPhoto = item(month: 11, day: 28)
        let prevYearPhoto = item(year: 2025, day: 20)

        let selected = SharedFrameRecapBuilder.selectRecapPhotos(
            from: [dec30, decReported, decClip, novPhoto, dec5, decDoodle, dec18, prevYearPhoto, decNote, dec1, dec24, dec12],
            forMonthContaining: decReference, calendar: utcCalendar
        )
        XCTAssertEqual(selected.count, 4)
        XCTAssertTrue(selected.allSatisfy { $0.itemKind == .photo && !$0.isReported && !$0.isClip })
        XCTAssertEqual(selected.first?.id, dec1.id)
        XCTAssertEqual(selected.last?.id, dec30.id)
        for i in 1..<selected.count { XCTAssertLessThanOrEqual(selected[i - 1].receivedAt, selected[i].receivedAt) }

        let small = SharedFrameRecapBuilder.selectRecapPhotos(
            from: [dec12, decReported, decNote, dec1, novPhoto],
            forMonthContaining: decReference, calendar: utcCalendar
        )
        XCTAssertEqual(small.map(\.id), [dec1.id, dec12.id])

        let settings = SharedFrameRecapBuilder.makeFilmStripSettings(for: decReference, calendar: utcCalendar)
        XCTAssertEqual(settings.stock, .photoBoothStrip)
        XCTAssertEqual(settings.developSpeed, .instant)
        XCTAssertEqual(settings.caption, "December 2026")
    }
}
