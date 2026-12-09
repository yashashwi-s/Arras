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

    // MARK: - Pro Purchase Starter Credits & No Double-Grant

    func testProPurchaseGrantsFourStarterCreditsOnceIdempotently() async throws {
        let store = ArrasProStore(defaults: defaults, calendar: utcCalendar)
        XCTAssertEqual(ArrasProStore.proPurchaseBonusCredits, 4)
        XCTAssertEqual(store.creditsBalance, 0)

        // Calling grant before purchase is a no-op.
        store.grantProPurchaseStarterCreditsIfEligible()
        XCTAssertEqual(store.creditsBalance, 0)

        // Inactive/revoked Pro status never grants starter credits.
        store.recordVerifiedProPurchase(isActive: false)
        XCTAssertFalse(store.hasPurchasedPro)
        XCTAssertEqual(store.creditsBalance, 0)

        // Verified Pro purchase grants 4 starter credits once.
        store.recordVerifiedProPurchase(isActive: true)
        XCTAssertTrue(store.hasPurchasedPro)
        XCTAssertTrue(store.hasProAccess)
        XCTAssertTrue(store.cachedHasProAccess)
        XCTAssertEqual(store.creditsBalance, 4)

        // Repeated triggers never double-grant.
        store.recordVerifiedProPurchase(isActive: true)
        store.grantProPurchaseStarterCreditsIfEligible()
        XCTAssertEqual(store.creditsBalance, 4)

        // Spend 1 credit and verify reload + re-trigger never re-grants starter credits.
        _ = try await store.performCreditGeneration(tool: .smartUncrop, hasExplicitUploadConsent: true) {
            URL(fileURLWithPath: "/tmp/uncrop.png")
        }
        XCTAssertEqual(store.creditsBalance, 3)

        let reloaded = ArrasProStore(defaults: defaults, calendar: utcCalendar)
        reloaded.recordVerifiedProPurchase(isActive: true)
        reloaded.grantProPurchaseStarterCreditsIfEligible()
        XCTAssertEqual(reloaded.creditsBalance, 3)
    }

    func testEarlyBuyerIsNeverDoubleGrantedCreditsWhenProPurchaseTriggers() {
        let store = ArrasProStore(defaults: defaults, calendar: utcCalendar)

        let qualified = store.evaluateOriginalPurchase(
            originalPurchaseDate: utcDate(2026, 11, 15),
            originalAppVersion: "2.5.3"
        )
        XCTAssertTrue(qualified)
        XCTAssertTrue(store.isEarlyBuyer)
        XCTAssertEqual(store.creditsBalance, 4)

        // Triggering Pro purchase afterwards must NOT grant another 4 credits.
        store.recordVerifiedProPurchase(isActive: true)
        store.grantProPurchaseStarterCreditsIfEligible()
        XCTAssertTrue(store.hasPurchasedPro)
        XCTAssertEqual(store.creditsBalance, 4)

        // Reload and verify balance remains 4.
        let reloaded = ArrasProStore(defaults: defaults, calendar: utcCalendar)
        reloaded.recordVerifiedProPurchase(isActive: true)
        XCTAssertEqual(reloaded.creditsBalance, 4)
    }

    func testProPurchaseThenEarlyBuyerEvaluationNeverDoubleGrantsCredits() {
        let store = ArrasProStore(defaults: defaults, calendar: utcCalendar)

        store.recordVerifiedProPurchase(isActive: true)
        XCTAssertEqual(store.creditsBalance, 4)

        let qualified = store.evaluateOriginalPurchase(
            originalPurchaseDate: utcDate(2026, 11, 15),
            originalAppVersion: "2.5.3"
        )
        XCTAssertTrue(qualified)
        XCTAssertTrue(store.isEarlyBuyer)
        XCTAssertEqual(store.creditsBalance, 4)
    }

    // MARK: - Multi-Tool Credits Execution (2, 2, 1, 1)

    func testAllFourCreditsToolsCostsFailureSafetyAndConsentGate() async throws {
        enum StubToolError: Error { case networkUnavailable }

        let expectedCosts: [(CreditsToolKind, Int)] = [
            (.livingPortrait, 2),
            (.restoreHeirloom, 2),
            (.smartUncrop, 1),
            (.cleanDistraction, 1)
        ]

        XCTAssertEqual(CreditsToolKind.allCases.count, 4)
        for (tool, expectedCost) in expectedCosts {
            XCTAssertEqual(tool.creditCost, expectedCost)
        }

        let store = ArrasProStore(defaults: defaults, calendar: utcCalendar)
        store.addCredits(6) // Exactly 2 + 2 + 1 + 1.

        for (tool, expectedCost) in expectedCosts {
            let balanceBefore = store.creditsBalance

            // 1. Missing consent blocks execution and deducts 0 credits.
            XCTAssertFalse(store.canStartCreditTool(tool, hasExplicitUploadConsent: false))
            var calledWithoutConsent = false
            do {
                _ = try await store.performCreditGeneration(
                    tool: tool,
                    hasExplicitUploadConsent: false
                ) {
                    calledWithoutConsent = true
                    return URL(fileURLWithPath: "/tmp/\(tool.rawValue).out")
                }
                XCTFail("Expected consentRequired for \(tool.rawValue)")
            } catch let error as ArrasProStore.CreditsError {
                XCTAssertEqual(error, .consentRequired)
            }
            XCTAssertFalse(calledWithoutConsent)
            XCTAssertEqual(store.creditsBalance, balanceBefore)

            // 2. Generator error propagates and deducts 0 credits.
            XCTAssertTrue(store.canStartCreditTool(tool, hasExplicitUploadConsent: true))
            do {
                _ = try await store.performCreditGeneration(
                    tool: tool,
                    hasExplicitUploadConsent: true
                ) {
                    throw StubToolError.networkUnavailable
                }
                XCTFail("Expected generator failure for \(tool.rawValue)")
            } catch is StubToolError {
                // Expected failure path.
            }
            XCTAssertEqual(store.creditsBalance, balanceBefore)

            // 3. Successful run deducts exact tool cost.
            let expectedURL = URL(fileURLWithPath: "/tmp/\(tool.rawValue).out")
            let resultURL = try await store.performCreditGeneration(
                tool: tool,
                hasExplicitUploadConsent: true
            ) {
                expectedURL
            }
            XCTAssertEqual(resultURL, expectedURL)
            XCTAssertEqual(store.creditsBalance, balanceBefore - expectedCost)
        }

        XCTAssertEqual(store.creditsBalance, 0)

        // Insufficient credits check with 1 credit available: 1-credit tool allowed, 2-credit tool blocked.
        store.addCredits(1)
        XCTAssertTrue(store.canStartCreditTool(.cleanDistraction, hasExplicitUploadConsent: true))
        XCTAssertFalse(store.canStartCreditTool(.restoreHeirloom, hasExplicitUploadConsent: true))
        XCTAssertTrue(CreditsConsentSheet.canProceedWithUpload(
            hasExplicitConsent: true,
            creditsBalance: 1,
            isBackendAvailable: true,
            tool: .smartUncrop
        ))
        XCTAssertFalse(CreditsConsentSheet.canProceedWithUpload(
            hasExplicitConsent: true,
            creditsBalance: 1,
            isBackendAvailable: true,
            tool: .restoreHeirloom
        ))

        do {
            _ = try await store.performCreditGeneration(
                tool: .restoreHeirloom,
                hasExplicitUploadConsent: true
            ) {
                URL(fileURLWithPath: "/tmp/should-not-run.png")
            }
            XCTFail("Expected insufficientCredits for 2-credit tool with 1 credit available")
        } catch let error as ArrasProStore.CreditsError {
            XCTAssertEqual(error, .insufficientCredits(required: 2, available: 1))
        }
        XCTAssertEqual(store.creditsBalance, 1)
    }

    // MARK: - Shared Frames Inbound Email, Legacy Decoding & Monthly Recap

    func testSharedFrameInboundEmailRegeneratesOnRevokeAndLegacyPhotoJSONDecodes() throws {
        let store = LocalSharedFramesStore(plan: .shared)
        let initialFrame = try XCTUnwrap(store.frames.first)
        let originalEmail = initialFrame.inboundEmailAddress

        XCTAssertTrue(originalEmail.hasPrefix("frame-"))
        XCTAssertTrue(originalEmail.hasSuffix("@frames.tryarras.tech"))
        XCTAssertEqual(
            originalEmail,
            SharedFrameModel.makeInboundEmailAddress(from: initialFrame.inviteToken, fallbackID: initialFrame.id)
        )
        XCTAssertTrue(initialFrame.monthlyFilmStripRecapEnabled)

        // Revoking invite link clears active invite URL AND rotates inboundEmailAddress.
        store.revokeInviteLink(for: initialFrame.id)
        let revokedFrame = store.frames[0]
        XCTAssertNil(revokedFrame.inviteURL)
        XCTAssertFalse(revokedFrame.isInviteLinkActive)
        XCTAssertNotEqual(revokedFrame.inboundEmailAddress, originalEmail)
        XCTAssertTrue(revokedFrame.inboundEmailAddress.hasPrefix("frame-"))
        XCTAssertTrue(revokedFrame.inboundEmailAddress.hasSuffix("@frames.tryarras.tech"))

        // Regenerating invite link updates inboundEmailAddress deterministically to the new token.
        store.regenerateInviteLink(for: initialFrame.id)
        let regenerated = store.frames[0]
        XCTAssertEqual(
            regenerated.inboundEmailAddress,
            SharedFrameModel.makeInboundEmailAddress(from: regenerated.inviteToken, fallbackID: regenerated.id)
        )

        // Legacy SharedFramePhoto JSON without itemKind or noteText decodes cleanly as .photo or .clip.
        let senderID = UUID()
        let legacyPhotoID = UUID()
        let legacyClipID = UUID()

        let legacyPhotoJSON = """
        {
            "id": "\(legacyPhotoID.uuidString)",
            "senderID": "\(senderID.uuidString)",
            "senderName": "Grandma",
            "caption": "Garden roses",
            "receivedAt": 0,
            "isClip": false,
            "isHearted": true,
            "isReported": false
        }
        """
        let decodedPhoto = try JSONDecoder().decode(SharedFramePhoto.self, from: Data(legacyPhotoJSON.utf8))
        XCTAssertEqual(decodedPhoto.id, legacyPhotoID)
        XCTAssertEqual(decodedPhoto.itemKind, .photo)
        XCTAssertFalse(decodedPhoto.isClip)
        XCTAssertNil(decodedPhoto.noteText)

        let legacyClipJSON = """
        {
            "id": "\(legacyClipID.uuidString)",
            "senderID": "\(senderID.uuidString)",
            "senderName": "Sam",
            "caption": "Puppy wave",
            "receivedAt": 0,
            "isClip": true,
            "isHearted": false,
            "isReported": false
        }
        """
        let decodedClip = try JSONDecoder().decode(SharedFramePhoto.self, from: Data(legacyClipJSON.utf8))
        XCTAssertEqual(decodedClip.id, legacyClipID)
        XCTAssertEqual(decodedClip.itemKind, .clip)
        XCTAssertTrue(decodedClip.isClip)
        XCTAssertNil(decodedClip.noteText)

        // Round-trip doodle and note items with noteText.
        let noteItem = SharedFramePhoto(
            senderID: senderID,
            senderName: "Maya",
            caption: "",
            receivedAt: utcDate(2026, 12, 5),
            itemKind: .note,
            noteText: "Made it home safely"
        )
        let encodedNote = try JSONEncoder().encode(noteItem)
        let decodedNote = try JSONDecoder().decode(SharedFramePhoto.self, from: encodedNote)
        XCTAssertEqual(decodedNote, noteItem)
        XCTAssertEqual(decodedNote.itemKind, .note)
        XCTAssertEqual(decodedNote.noteText, "Made it home safely")

        // Legacy SharedFrameModel JSON without inboundEmailAddress or monthlyFilmStripRecapEnabled.
        let legacyModelID = UUID()
        let legacyModelJSON = """
        {
            "id": "\(legacyModelID.uuidString)",
            "title": "Family Frame",
            "inviteToken": "abc1234567890def",
            "isInviteLinkActive": true,
            "senders": [],
            "photos": [],
            "quietHours": { "isEnabled": false, "startHour": 22, "endHour": 7 }
        }
        """
        let decodedModel = try JSONDecoder().decode(SharedFrameModel.self, from: Data(legacyModelJSON.utf8))
        XCTAssertEqual(decodedModel.inboundEmailAddress, "frame-abc1234567@frames.tryarras.tech")
        XCTAssertTrue(decodedModel.monthlyFilmStripRecapEnabled)
    }

    func testSharedFrameRecapBuilderFilteringCappingAndFilmStripSettings() {
        let senderID = UUID()
        let decReference = utcDate(2026, 12, 31, hour: 18)

        let decPhoto1 = SharedFramePhoto(
            senderID: senderID,
            senderName: "Alex",
            caption: "Dec 1",
            receivedAt: utcDate(2026, 12, 1, hour: 10),
            itemKind: .photo
        )
        let decPhoto2 = SharedFramePhoto(
            senderID: senderID,
            senderName: "Alex",
            caption: "Dec 5",
            receivedAt: utcDate(2026, 12, 5, hour: 10),
            itemKind: .photo
        )
        let decPhoto3 = SharedFramePhoto(
            senderID: senderID,
            senderName: "Alex",
            caption: "Dec 12",
            receivedAt: utcDate(2026, 12, 12, hour: 10),
            itemKind: .photo
        )
        let decPhoto4 = SharedFramePhoto(
            senderID: senderID,
            senderName: "Alex",
            caption: "Dec 18",
            receivedAt: utcDate(2026, 12, 18, hour: 10),
            itemKind: .photo
        )
        let decPhoto5 = SharedFramePhoto(
            senderID: senderID,
            senderName: "Alex",
            caption: "Dec 24",
            receivedAt: utcDate(2026, 12, 24, hour: 10),
            itemKind: .photo
        )
        let decPhoto6 = SharedFramePhoto(
            senderID: senderID,
            senderName: "Alex",
            caption: "Dec 30",
            receivedAt: utcDate(2026, 12, 30, hour: 10),
            itemKind: .photo
        )
        let decReported = SharedFramePhoto(
            senderID: senderID,
            senderName: "Alex",
            caption: "Reported",
            receivedAt: utcDate(2026, 12, 15, hour: 10),
            isReported: true,
            itemKind: .photo
        )
        let decClip = SharedFramePhoto(
            senderID: senderID,
            senderName: "Alex",
            caption: "Clip",
            receivedAt: utcDate(2026, 12, 16, hour: 10),
            isClip: true,
            itemKind: .clip
        )
        let decDoodle = SharedFramePhoto(
            senderID: senderID,
            senderName: "Alex",
            caption: "Doodle",
            receivedAt: utcDate(2026, 12, 17, hour: 10),
            itemKind: .doodle
        )
        let decNote = SharedFramePhoto(
            senderID: senderID,
            senderName: "Alex",
            caption: "",
            receivedAt: utcDate(2026, 12, 19, hour: 10),
            itemKind: .note,
            noteText: "Happy holidays"
        )
        let novPhoto = SharedFramePhoto(
            senderID: senderID,
            senderName: "Alex",
            caption: "Nov 28",
            receivedAt: utcDate(2026, 11, 28, hour: 10),
            itemKind: .photo
        )
        let prevYearDecPhoto = SharedFramePhoto(
            senderID: senderID,
            senderName: "Alex",
            caption: "Dec 2025",
            receivedAt: utcDate(2025, 12, 20, hour: 10),
            itemKind: .photo
        )

        // Unsorted mixed input with >4 eligible December 2026 photos.
        let allItems = [
            decPhoto6, decReported, decClip, novPhoto, decPhoto2,
            decDoodle, decPhoto4, prevYearDecPhoto, decNote, decPhoto1, decPhoto5, decPhoto3
        ]

        let selected = SharedFrameRecapBuilder.selectRecapPhotos(
            from: allItems,
            forMonthContaining: decReference,
            calendar: utcCalendar
        )

        XCTAssertEqual(selected.count, 4)
        XCTAssertTrue(selected.allSatisfy { $0.itemKind == .photo && !$0.isReported && !$0.isClip })
        XCTAssertEqual(selected.first?.id, decPhoto1.id)
        XCTAssertEqual(selected.last?.id, decPhoto6.id)
        // Verify strictly chronological order.
        for index in 1..<selected.count {
            XCTAssertLessThanOrEqual(selected[index - 1].receivedAt, selected[index].receivedAt)
        }

        // Fewer than 4 eligible photos returns all eligible in chronological order.
        let smallSelection = SharedFrameRecapBuilder.selectRecapPhotos(
            from: [decPhoto3, decReported, decNote, decPhoto1, novPhoto],
            forMonthContaining: decReference,
            calendar: utcCalendar
        )
        XCTAssertEqual(smallSelection.map(\.id), [decPhoto1.id, decPhoto3.id])

        // Film Lab settings output for December 2026.
        let settings = SharedFrameRecapBuilder.makeFilmStripSettings(
            for: decReference,
            calendar: utcCalendar
        )
        XCTAssertEqual(settings.stock, .photoBoothStrip)
        XCTAssertEqual(settings.developSpeed, .instant)
        XCTAssertEqual(settings.caption, "December 2026")
    }
}
