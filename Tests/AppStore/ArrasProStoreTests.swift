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

    private func utcDate(
        _ year: Int,
        _ month: Int,
        _ day: Int,
        hour: Int = 0,
        minute: Int = 0,
        second: Int = 0
    ) -> Date {
        utcCalendar.date(from: DateComponents(
            year: year,
            month: month,
            day: day,
            hour: hour,
            minute: minute,
            second: second
        ))!
    }

    // MARK: - Defaults (Non-Early Buyer)

    func testNonEarlyBuyerDefaults() {
        let now = utcDate(2026, 12, 12, hour: 12)
        let store = ArrasProStore(defaults: defaults, now: { now }, calendar: utcCalendar)

        XCTAssertFalse(store.isEarlyBuyer)
        XCTAssertFalse(store.hasPurchasedPro)
        XCTAssertFalse(store.hasProAccess)
        XCTAssertEqual(store.creditsBalance, 0)
        XCTAssertNil(store.earlyBuyerMessage)
        XCTAssertTrue(store.canStartFreeTrial)
        XCTAssertFalse(store.isTrialActive)
        XCTAssertEqual(store.trialDaysRemaining, 0)

        // Post-transition purchase does not trigger early-buyer status.
        let qualified = store.evaluateOriginalPurchase(
            originalPurchaseDate: utcDate(2026, 12, 10, hour: 0, minute: 0, second: 0),
            originalAppVersion: "2.6.0"
        )
        XCTAssertFalse(qualified)
        XCTAssertFalse(store.isEarlyBuyer)
        XCTAssertFalse(store.hasProAccess)
        XCTAssertEqual(store.creditsBalance, 0)
        XCTAssertNil(store.earlyBuyerMessage)
    }

    // MARK: - Early-Buyer Grandfathering

    func testEarlyBuyerDetectionByVersionGrantsProFourCreditsAndQuietMessage() {
        let store = ArrasProStore(defaults: defaults, calendar: utcCalendar)

        let qualified = store.evaluateOriginalPurchase(
            originalPurchaseDate: utcDate(2026, 12, 15),
            originalAppVersion: "2.5.3"
        )

        XCTAssertTrue(qualified)
        XCTAssertTrue(store.isEarlyBuyer)
        XCTAssertTrue(store.hasProAccess)
        XCTAssertFalse(store.canStartFreeTrial)
        XCTAssertGreaterThanOrEqual(store.creditsBalance, 4)
        XCTAssertEqual(store.creditsBalance, 4)
        XCTAssertEqual(store.earlyBuyerMessage, "Thanks for buying Arras early. Pro is yours.")

        // Re-evaluating never double-grants the 4 bonus credits.
        store.evaluateOriginalPurchase(
            originalPurchaseDate: utcDate(2026, 11, 1),
            originalAppVersion: "2.5.0"
        )
        XCTAssertEqual(store.creditsBalance, 4)

        // State persists cleanly across relaunch.
        let reloaded = ArrasProStore(defaults: defaults, calendar: utcCalendar)
        XCTAssertTrue(reloaded.isEarlyBuyer)
        XCTAssertTrue(reloaded.hasProAccess)
        XCTAssertEqual(reloaded.creditsBalance, 4)
        XCTAssertEqual(reloaded.earlyBuyerMessage, "Thanks for buying Arras early. Pro is yours.")
    }

    func testEarlyBuyerDetectionByPurchaseDateBeforeTransitionCutoff() {
        let store = ArrasProStore(defaults: defaults, calendar: utcCalendar)

        // One second before 2026-12-10T00:00:00Z qualifies even with version 2.6.0.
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

    // MARK: - 14-Day Free Trial

    func testFourteenDayFreeTrialLifecycleAndNonRepeatability() {
        var currentDate = utcDate(2026, 12, 10, hour: 9)
        let store = ArrasProStore(defaults: defaults, now: { currentDate }, calendar: utcCalendar)

        XCTAssertTrue(store.canStartFreeTrial)
        XCTAssertFalse(store.isTrialActive)
        XCTAssertEqual(store.trialDaysRemaining, 0)
        XCTAssertFalse(store.hasProAccess)

        // Start trial on day 0.
        XCTAssertTrue(store.startFreeTrial())
        XCTAssertFalse(store.canStartFreeTrial)
        XCTAssertTrue(store.isTrialActive)
        XCTAssertTrue(store.hasProAccess)
        XCTAssertEqual(store.trialDaysRemaining, 14)

        // Cannot start again while active.
        XCTAssertFalse(store.startFreeTrial())

        // After 3 full days: 11 days remain.
        currentDate = utcDate(2026, 12, 13, hour: 9)
        XCTAssertTrue(store.isTrialActive)
        XCTAssertTrue(store.hasProAccess)
        XCTAssertEqual(store.trialDaysRemaining, 11)

        // 12 hours before expiration: 1 day remains.
        currentDate = utcDate(2026, 12, 23, hour: 21)
        XCTAssertTrue(store.isTrialActive)
        XCTAssertTrue(store.hasProAccess)
        XCTAssertEqual(store.trialDaysRemaining, 1)

        // Exactly 14 days later: trial expired.
        currentDate = utcDate(2026, 12, 24, hour: 9)
        XCTAssertFalse(store.isTrialActive)
        XCTAssertFalse(store.hasProAccess)
        XCTAssertEqual(store.trialDaysRemaining, 0)
        XCTAssertFalse(store.canStartFreeTrial)

        // Non-repeatable after expiration and across relaunch.
        XCTAssertFalse(store.startFreeTrial())
        let reloaded = ArrasProStore(defaults: defaults, now: { currentDate }, calendar: utcCalendar)
        XCTAssertFalse(reloaded.canStartFreeTrial)
        XCTAssertFalse(reloaded.isTrialActive)
        XCTAssertFalse(reloaded.hasProAccess)
        XCTAssertFalse(reloaded.startFreeTrial())
    }

    // MARK: - Offer Deadline Cutoff (December 25 vs December 26, 2026)

    func testTwentyPercentDiscountDeadlineCutoff() {
        XCTAssertTrue(ArrasProStore.isTwentyPercentDiscountActive(
            at: utcDate(2026, 12, 9, hour: 12),
            calendar: utcCalendar
        ))
        XCTAssertTrue(ArrasProStore.isTwentyPercentDiscountActive(
            at: utcDate(2026, 12, 25, hour: 0, minute: 0, second: 0),
            calendar: utcCalendar
        ))
        XCTAssertTrue(ArrasProStore.isTwentyPercentDiscountActive(
            at: utcDate(2026, 12, 25, hour: 23, minute: 59, second: 59),
            calendar: utcCalendar
        ))

        XCTAssertFalse(ArrasProStore.isTwentyPercentDiscountActive(
            at: utcDate(2026, 12, 26, hour: 0, minute: 0, second: 0),
            calendar: utcCalendar
        ))
        XCTAssertFalse(ArrasProStore.isTwentyPercentDiscountActive(
            at: utcDate(2027, 1, 1, hour: 0, minute: 0, second: 0),
            calendar: utcCalendar
        ))

        // Instance property reflects injected clock.
        var clock = utcDate(2026, 12, 25, hour: 23, minute: 59)
        let store = ArrasProStore(defaults: defaults, now: { clock }, calendar: utcCalendar)
        XCTAssertTrue(store.isTwentyPercentDiscountActive)

        clock = utcDate(2026, 12, 26, hour: 0, minute: 0)
        XCTAssertFalse(store.isTwentyPercentDiscountActive)
    }

    func testOfferCodeRedeemOpensMacAppStoreURL() {
        var openedURLs: [URL] = []
        var now = utcDate(2026, 12, 20)
        let store = ArrasProStore(
            defaults: defaults,
            now: { now },
            calendar: utcCalendar,
            openURL: { url in
                openedURLs.append(url)
                return true
            }
        )

        XCTAssertTrue(store.presentOfferCodeRedeemSheet())
        XCTAssertEqual(openedURLs.first?.absoluteString, "macappstores://apps.apple.com/redeem?code=\(MigrationOfferPolicy.earlyUserOfferCode)")

        openedURLs.removeAll()
        now = utcDate(2026, 12, 26)
        XCTAssertTrue(store.presentOfferCodeRedeemSheet())
        XCTAssertEqual(openedURLs, [ArrasProStore.offerCodeRedeemURL])
        XCTAssertEqual(openedURLs.first?.absoluteString, "macappstores://apps.apple.com/redeem")
    }

    // MARK: - Credits Consent Gate & Failure Safety

    func testLivingPortraitCannotUploadWithoutExplicitConsent() async {
        let store = ArrasProStore(defaults: defaults, calendar: utcCalendar)
        store.addCredits(4)

        XCTAssertFalse(store.canStartLivingPortrait(hasExplicitUploadConsent: false))
        XCTAssertFalse(CreditsConsentSheet.canProceedWithUpload(
            hasExplicitConsent: false,
            creditsBalance: store.creditsBalance,
            isBackendAvailable: true
        ))

        var generatorCalled = false
        do {
            _ = try await store.performLivingPortraitGeneration(hasExplicitUploadConsent: false) {
                generatorCalled = true
                return URL(fileURLWithPath: "/tmp/portrait.mov")
            }
            XCTFail("Expected consentRequired error when explicit consent is false")
        } catch let error as ArrasProStore.CreditsError {
            XCTAssertEqual(error, .consentRequired)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        XCTAssertFalse(generatorCalled)
        XCTAssertEqual(store.creditsBalance, 4)
    }

    func testLivingPortraitFailedGenerationNeverDeductsCredit() async {
        enum StubError: Error { case serverTimeout }

        let store = ArrasProStore(defaults: defaults, calendar: utcCalendar)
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
        let store = ArrasProStore(defaults: defaults, calendar: utcCalendar)
        store.evaluateOriginalPurchase(originalPurchaseDate: nil, originalAppVersion: "2.5.3")
        XCTAssertEqual(store.creditsBalance, 4)

        let expectedOutput = URL(fileURLWithPath: "/tmp/living-portrait.mov")
        let result = try await store.performLivingPortraitGeneration(hasExplicitUploadConsent: true) {
            expectedOutput
        }

        XCTAssertEqual(result, expectedOutput)
        XCTAssertEqual(store.creditsBalance, 2)

        let reloaded = ArrasProStore(defaults: defaults, calendar: utcCalendar)
        XCTAssertEqual(reloaded.creditsBalance, 2)

        // Insufficient credits blocks upload before calling generator.
        _ = try await reloaded.performLivingPortraitGeneration(hasExplicitUploadConsent: true) {
            expectedOutput
        }
        XCTAssertEqual(reloaded.creditsBalance, 0)

        var calledWithZeroCredits = false
        do {
            _ = try await reloaded.performLivingPortraitGeneration(hasExplicitUploadConsent: true) {
                calledWithZeroCredits = true
                return expectedOutput
            }
            XCTFail("Expected insufficientCredits error")
        } catch let error as ArrasProStore.CreditsError {
            XCTAssertEqual(error, .insufficientCredits(required: 2, available: 0))
        }
        XCTAssertFalse(calledWithZeroCredits)
    }

    // MARK: - Shared Frames Model, QR Code & Moderation

    func testSharedFrameModelCodableAndModerationFlows() throws {
        let store = LocalSharedFramesStore(plan: .free)
        let frame = try XCTUnwrap(store.frames.first)

        // Codable round-trip.
        let encoded = try JSONEncoder().encode(frame)
        let decoded = try JSONDecoder().decode(SharedFrameModel.self, from: encoded)
        XCTAssertEqual(decoded, frame)

        // CoreImage QR code generation.
        let inviteURL = try XCTUnwrap(frame.inviteURL)
        let qrImage = SharedFrameQRCodeGenerator.makeImage(from: inviteURL.absoluteString, dimension: 120)
        XCTAssertNotNil(qrImage)
        XCTAssertNil(SharedFrameQRCodeGenerator.makeImage(from: "   "))

        // Approve pending sender.
        let pending = try XCTUnwrap(frame.pendingSenders.first)
        store.approveSender(pending.id, in: frame.id)
        XCTAssertTrue(store.frames[0].pendingSenders.isEmpty)
        XCTAssertTrue(store.frames[0].approvedSenders.contains(where: { $0.id == pending.id }))

        // Report hides photo.
        let photo = try XCTUnwrap(store.frames[0].visiblePhotos.first)
        store.reportPhoto(photo.id, in: frame.id, reason: .unwanted)
        XCTAssertFalse(store.frames[0].visiblePhotos.contains(where: { $0.id == photo.id }))

        // Block sender marks blocked and hides their photos.
        let approved = try XCTUnwrap(store.frames[0].approvedSenders.first)
        store.blockSender(approved.id, in: frame.id)
        XCTAssertTrue(store.frames[0].blockedSenders.contains(where: { $0.id == approved.id }))

        // Revoke invite link immediately clears active URL.
        store.revokeInviteLink(for: frame.id)
        XCTAssertNil(store.frames[0].inviteURL)
        XCTAssertFalse(store.frames[0].isInviteLinkActive)
    }

    // MARK: - Product Identifiers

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

    func testSandboxAppTransactionDoesNotGrantEarlyBuyerStatus() {
        let store = ArrasProStore(defaults: defaults, now: { self.utcDate(2026, 12, 12) })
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

    func testTrialExpirationUpdatesPublishedHasProAccess() {
        var current = utcDate(2026, 12, 10)
        let store = ArrasProStore(defaults: defaults, now: { current })
        XCTAssertFalse(store.hasProAccess)
        XCTAssertTrue(store.startFreeTrial())
        XCTAssertTrue(store.hasProAccess)

        current = utcDate(2026, 12, 25)
        store.refreshTrialExpirationState()
        XCTAssertFalse(store.isTrialActive)
        XCTAssertFalse(store.hasProAccess)
    }
}
