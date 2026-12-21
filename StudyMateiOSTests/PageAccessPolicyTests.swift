import SwiftUI
import UIKit
import XCTest
#if os(iOS)
import Combine
import SwiftUI
import UIKit
#endif
@testable import StudyMate

final class StoreKitPurchaseAccountPolicyTests: XCTestCase {
    private let accountToken = UUID(uuidString: "7ec4cbca-03d2-45e6-91c9-e5e8931b4e52")!
    private let now = Date(timeIntervalSince1970: 1_789_628_288)
    private let productID = "io.github.ghkdqhrbals.StudyMate.tier2.monthly"

    func testFirstPurchaseAndCurrentPlanDoNotRequireAnExistingStoreSubscription() {
        for action in [MembershipPrimaryAction.subscribe, .current] {
            XCTAssertTrue(StoreKitPurchaseAccountPolicy.allowsPurchase(
                action: action,
                activeProductID: nil,
                activeOriginalTransactionID: nil,
                verifiedCurrentEntitlements: [],
                appAccountToken: accountToken,
                now: now
            ))
        }
    }

    func testPaidPlanChangeAndDowngradeRequireExistingLocalSubscription() {
        for action in [MembershipPrimaryAction.change, .downgrade] {
            XCTAssertFalse(allows(action, []))
            XCTAssertTrue(allows(action, [candidate()]))
        }
    }

    func testSameProductAndBuddyStudyAccountOnAnotherAppleChainCannotAuthorizeChange() {
        var anotherStoreAccount = candidate()
        anotherStoreAccount.originalTransactionID = 200_000_000_000_201

        XCTAssertFalse(allows(.change, [anotherStoreAccount]))
        XCTAssertFalse(allows(.downgrade, [anotherStoreAccount]))
    }

    func testAnotherBuddyStudyAccountOrProductCannotAuthorizeChange() {
        var anotherAccount = candidate()
        anotherAccount.appAccountToken = UUID()
        var anotherProduct = candidate()
        anotherProduct.productID = "io.github.ghkdqhrbals.StudyMate.tier3.monthly"

        XCTAssertFalse(allows(.change, [anotherAccount, anotherProduct]))
        anotherAccount.appAccountToken = nil
        XCTAssertFalse(allows(.change, [anotherAccount]))
    }

    func testExpiredRevokedAndSupersededTransactionsCannotAuthorizeChange() {
        var expired = candidate()
        expired.expirationDate = now
        var revoked = candidate()
        revoked.revocationDate = now
        var upgraded = candidate()
        upgraded.isUpgraded = true

        XCTAssertFalse(allows(.change, [expired, revoked, upgraded]))
    }

    func testMissingOrMalformedBackendChainFailsClosedForPaidChanges() {
        for chain in [nil, "", "not-an-apple-transaction"] as [String?] {
            XCTAssertFalse(StoreKitPurchaseAccountPolicy.allowsPurchase(
                action: .change,
                activeProductID: productID,
                activeOriginalTransactionID: chain,
                verifiedCurrentEntitlements: [candidate()],
                appAccountToken: accountToken,
                now: now
            ))
        }
    }

    func testMatchingChainCanBeFoundAmongOtherVerifiedEntitlements() {
        var unrelated = candidate()
        unrelated.originalTransactionID = 99
        unrelated.purchaseDate = now
        XCTAssertTrue(allows(.change, [unrelated, candidate()]))
    }

    func testExistingAnnualSubscriptionCanAuthorizeMonthlyChangeWithoutReturningToSale() {
        for product in MembershipProductPolicy.retiredAnnualProductIDs {
            var annual = candidate()
            annual.productID = product
            XCTAssertTrue(StoreKitPurchaseAccountPolicy.allowsPurchase(
                action: .change,
                activeProductID: product,
                activeOriginalTransactionID: "100000000000101",
                verifiedCurrentEntitlements: [annual],
                appAccountToken: accountToken,
                now: now
            ))
            XCTAssertFalse(MembershipProductPolicy.purchasableMonthlyProductIDs.contains(product))
            annual.originalTransactionID = 202
            XCTAssertFalse(StoreKitPurchaseAccountPolicy.allowsPurchase(
                action: .change,
                activeProductID: product,
                activeOriginalTransactionID: "100000000000101",
                verifiedCurrentEntitlements: [annual],
                appAccountToken: accountToken,
                now: now
            ))
        }
    }

    func testVerifiedCurrentGraceEntitlementAllowsChangeWithoutRelaxingRestore() {
        var grace = candidate()
        grace.expirationDate = now.addingTimeInterval(-60)
        for action in [MembershipPrimaryAction.change, .downgrade] {
            XCTAssertTrue(StoreKitPurchaseAccountPolicy.allowsPurchase(
                action: action,
                activeProductID: productID,
                activeOriginalTransactionID: "100000000000101",
                activeAccessStatus: "GRACE_PERIOD",
                verifiedCurrentEntitlements: [grace],
                appAccountToken: accountToken,
                now: now
            ))
        }
        XCTAssertFalse(allows(.change, [grace]))
        XCTAssertNil(StoreKitRestoreCandidateSelector.latestActiveMonthly(
            from: [grace], appAccountToken: accountToken, now: now
        ))
        grace.originalTransactionID = 202
        XCTAssertFalse(StoreKitPurchaseAccountPolicy.allowsPurchase(
            action: .change,
            activeProductID: productID,
            activeOriginalTransactionID: "100000000000101",
            activeAccessStatus: "GRACE_PERIOD",
            verifiedCurrentEntitlements: [grace],
            appAccountToken: accountToken,
            now: now
        ))
    }

    @MainActor
    func testFailedFreshStatusCannotReachSynchronizationCheckoutOrStorePurchase() async {
        var steps: [String] = []
        do {
            _ = try await AppleBillingStore.preparePurchase(
                resolveActionAfterSynchronization: {
                    steps.append("status")
                    throw URLError(.notConnectedToInternet)
                },
                synchronizeCurrentEntitlements: { steps.append("synchronize") },
                validateStoreAccount: { _ in steps.append("validate") },
                prepareCheckout: {
                    steps.append("checkout")
                    throw URLError(.unknown)
                }
            )
            steps.append("purchase")
            XCTFail("A failed status read must abort purchase preparation")
        } catch let error as URLError {
            XCTAssertEqual(error.code, .notConnectedToInternet)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
        XCTAssertEqual(steps, ["status"])
    }

    @MainActor
    func testFailedStatusAfterEntitlementSyncCannotUseInitialFreeDecision() async {
        var steps: [String] = []
        var statusReads = 0
        do {
            _ = try await AppleBillingStore.preparePurchase(
                resolveActionAfterSynchronization: {
                    steps.append("status")
                    statusReads += 1
                    if statusReads == 1 { return .subscribe }
                    throw URLError(.timedOut)
                },
                synchronizeCurrentEntitlements: { steps.append("synchronize") },
                validateStoreAccount: { _ in steps.append("validate") },
                prepareCheckout: {
                    steps.append("checkout")
                    throw URLError(.unknown)
                }
            )
            steps.append("purchase")
            XCTFail("A stale initial action must not authorize a purchase")
        } catch let error as URLError {
            XCTAssertEqual(error.code, .timedOut)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
        XCTAssertEqual(steps, ["status", "synchronize", "status"])
    }

    @MainActor
    func testMismatchedStoreAccountAbortsBeforeCheckoutOrPurchase() async {
        var steps: [String] = []
        do {
            _ = try await AppleBillingStore.preparePurchase(
                resolveActionAfterSynchronization: { .change },
                synchronizeCurrentEntitlements: {},
                validateStoreAccount: { _ in
                    steps.append("validate")
                    throw AppleBillingStoreError.activeSubscriptionNotOnStoreAccount
                },
                prepareCheckout: {
                    steps.append("checkout")
                    throw URLError(.unknown)
                }
            )
            steps.append("purchase")
            XCTFail("Account mismatch must stop the flow")
        } catch AppleBillingStoreError.activeSubscriptionNotOnStoreAccount {
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
        XCTAssertEqual(steps, ["validate"])
    }

    @MainActor
    func testVerifiedDowngradeStillSchedulesWithoutCheckoutOrEntitlementReplay() async throws {
        var steps: [String] = []
        let result = try await AppleBillingStore.preparePurchase(
            resolveActionAfterSynchronization: { .downgrade },
            synchronizeCurrentEntitlements: { steps.append("synchronize") },
            validateStoreAccount: { action in
                XCTAssertEqual(action, .downgrade)
                steps.append("validate")
            },
            prepareCheckout: {
                steps.append("checkout")
                throw URLError(.unknown)
            }
        )
        XCTAssertEqual(result.action, .downgrade)
        XCTAssertNil(result.checkout)
        XCTAssertEqual(steps, ["validate"])
    }

    @MainActor
    func testCancellationDuringStoreAccountValidationStopsCheckoutAndPurchase() async {
        var steps: [String] = []
        let preparation = Task { @MainActor in
            _ = try await AppleBillingStore.preparePurchase(
                resolveActionAfterSynchronization: { .change },
                synchronizeCurrentEntitlements: {},
                validateStoreAccount: { _ in
                    steps.append("validate")
                    withUnsafeCurrentTask { $0?.cancel() }
                },
                prepareCheckout: {
                    steps.append("checkout")
                    throw URLError(.unknown)
                }
            )
            steps.append("purchase")
        }
        do {
            try await preparation.value
            XCTFail("Cancellation must stop purchase preparation")
        } catch is CancellationError {
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
        XCTAssertEqual(steps, ["validate"])
    }

    func testGuidanceExplainsAppleAccountRestoreAndManagementInSupportedLanguages() {
        XCTAssertTrue(AppStrings(language: .english).billingStoreAccountMismatch.contains("Apple account"))
        XCTAssertTrue(AppStrings(language: .english).billingStoreAccountMismatch.contains("restore purchases"))
        XCTAssertTrue(AppStrings(language: .english).billingStoreAccountMismatch.contains("Manage subscription"))
        XCTAssertTrue(AppStrings(language: .korean).billingStoreAccountMismatch.contains("구매를 복원"))
        XCTAssertTrue(AppStrings(language: .japanese).billingStoreAccountMismatch.contains("購入を復元"))
    }

    private func allows(_ action: MembershipPrimaryAction, _ candidates: [StoreKitRestoreCandidate]) -> Bool {
        StoreKitPurchaseAccountPolicy.allowsPurchase(
            action: action,
            activeProductID: productID,
            activeOriginalTransactionID: "100000000000101",
            verifiedCurrentEntitlements: candidates,
            appAccountToken: accountToken,
            now: now
        )
    }

    private func candidate() -> StoreKitRestoreCandidate {
        StoreKitRestoreCandidate(
            transactionID: 100_000_000_000_102,
            originalTransactionID: 100_000_000_000_101,
            productID: productID,
            appAccountToken: accountToken,
            purchaseDate: now.addingTimeInterval(-3600),
            expirationDate: now.addingTimeInterval(3600),
            revocationDate: nil
        )
    }
}

final class BillingLocalizationTests: XCTestCase {
    func testMembershipAndBillingLabelsAreLocalizedInJapanese() {
        let strings = AppStrings(language: .japanese)

        XCTAssertEqual(strings.membershipAndBilling, "メンバーシップと支払い")
        XCTAssertEqual(strings.membershipManagement, "メンバーシップ管理")
        XCTAssertEqual(strings.membershipTierName("TIER1"), "Free")
        XCTAssertEqual(strings.membershipTierName("TIER2"), "Plus")
        XCTAssertEqual(AppStrings(language: .korean).membershipTierName("TIER1"), "Free")
        XCTAssertEqual(AppStrings(language: .korean).membershipTierName("TIER2"), "Plus")
        XCTAssertEqual(AppStrings(language: .korean).membershipTierName("TIER3"), "Pro")
        XCTAssertEqual(AppStrings(language: .english).membershipTierName("TIER1"), "Free")
        XCTAssertEqual(strings.monthlyQuestionAllowanceText(300), "毎月300問")
        XCTAssertEqual(AppStrings(language: .korean).monthlyQuestionAllowanceText(300), "매월 질문 300개")
        XCTAssertEqual(AppStrings(language: .english).monthlyQuestionAllowanceText(300), "300 questions each month")
        XCTAssertEqual(strings.noRestorablePurchases, "復元できる有効な購入はありません。")
    }

    func testRestoreCandidateSelectsLatestActiveMonthlyEntitlement() {
        let accountToken = UUID(uuidString: "7ec4cbca-03d2-45e6-91c9-e5e8931b4e52")!
        let now = Date(timeIntervalSince1970: 1_786_000_000)
        let candidates = [
            StoreKitRestoreCandidate(
                transactionID: 11,
                originalTransactionID: 1,
                productID: "io.github.ghkdqhrbals.StudyMate.tier2.monthly",
                appAccountToken: accountToken,
                purchaseDate: now.addingTimeInterval(-7_200),
                expirationDate: now.addingTimeInterval(86_400),
                revocationDate: nil
            ),
            StoreKitRestoreCandidate(
                transactionID: 12,
                originalTransactionID: 1,
                productID: "io.github.ghkdqhrbals.StudyMate.tier3.monthly",
                appAccountToken: accountToken,
                purchaseDate: now.addingTimeInterval(-3_600),
                expirationDate: now.addingTimeInterval(172_800),
                revocationDate: nil
            ),
        ]

        let selected = StoreKitRestoreCandidateSelector.latestActiveMonthly(
            from: candidates,
            appAccountToken: accountToken,
            now: now
        )

        XCTAssertEqual(selected?.transactionID, 12)
    }

    func testRestoreCandidateRejectsWrongAccountExpiredRevokedAndAnnualTransactions() {
        let accountToken = UUID(uuidString: "7ec4cbca-03d2-45e6-91c9-e5e8931b4e52")!
        let otherToken = UUID(uuidString: "c832dca9-77f6-46d1-bd76-76f8874403a5")!
        let now = Date(timeIntervalSince1970: 1_786_000_000)
        let candidates = [
            StoreKitRestoreCandidate(
                transactionID: 21,
                originalTransactionID: 2,
                productID: "io.github.ghkdqhrbals.StudyMate.tier2.monthly",
                appAccountToken: otherToken,
                purchaseDate: now,
                expirationDate: now.addingTimeInterval(86_400),
                revocationDate: nil
            ),
            StoreKitRestoreCandidate(
                transactionID: 22,
                originalTransactionID: 3,
                productID: "io.github.ghkdqhrbals.StudyMate.tier2.monthly",
                appAccountToken: accountToken,
                purchaseDate: now,
                expirationDate: now.addingTimeInterval(-1),
                revocationDate: nil
            ),
            StoreKitRestoreCandidate(
                transactionID: 23,
                originalTransactionID: 4,
                productID: "io.github.ghkdqhrbals.StudyMate.tier3.monthly",
                appAccountToken: accountToken,
                purchaseDate: now,
                expirationDate: now.addingTimeInterval(86_400),
                revocationDate: now
            ),
            StoreKitRestoreCandidate(
                transactionID: 24,
                originalTransactionID: 5,
                productID: "io.github.ghkdqhrbals.StudyMate.tier3.yearly",
                appAccountToken: accountToken,
                purchaseDate: now,
                expirationDate: now.addingTimeInterval(86_400),
                revocationDate: nil
            ),
        ]

        XCTAssertNil(StoreKitRestoreCandidateSelector.latestActiveMonthly(
            from: candidates,
            appAccountToken: accountToken,
            now: now
        ))
    }

    func testMembershipCatalogOnlyOffersMonthlyProducts() {
        let products = [
            BackendBillingTierProduct(
                tierCode: "TIER2",
                description: "Monthly",
                monthlyQuestionLimit: 300,
                productId: "io.github.ghkdqhrbals.StudyMate.tier2.monthly",
                productType: "AUTO_RENEWABLE_SUBSCRIPTION",
                billingPeriod: "P1M",
                sortOrder: 20
            ),
            BackendBillingTierProduct(
                tierCode: "TIER2",
                description: "Legacy annual",
                monthlyQuestionLimit: 300,
                productId: "io.github.ghkdqhrbals.StudyMate.tier2.yearly",
                productType: "AUTO_RENEWABLE_SUBSCRIPTION",
                billingPeriod: "P1Y",
                sortOrder: 21
            ),
            BackendBillingTierProduct(
                tierCode: "TIER3",
                description: "Legacy annual with stale period metadata",
                monthlyQuestionLimit: 1_000,
                productId: "io.github.ghkdqhrbals.StudyMate.tier3.yearly",
                productType: "AUTO_RENEWABLE_SUBSCRIPTION",
                billingPeriod: "P1M",
                sortOrder: 29
            ),
            BackendBillingTierProduct(
                tierCode: "TIER3",
                description: "Monthly",
                monthlyQuestionLimit: 1_000,
                productId: "io.github.ghkdqhrbals.StudyMate.tier3.monthly",
                productType: "AUTO_RENEWABLE_SUBSCRIPTION",
                billingPeriod: "p1m",
                sortOrder: 30
            ),
            BackendBillingTierProduct(
                tierCode: "TIER3",
                description: "Unknown monthly product",
                monthlyQuestionLimit: 1_000,
                productId: "io.github.ghkdqhrbals.StudyMate.tier3.monthly.promo",
                productType: "AUTO_RENEWABLE_SUBSCRIPTION",
                billingPeriod: "P1M",
                sortOrder: 31
            ),
        ]

        XCTAssertEqual(
            MembershipProductPolicy.monthlyProducts(products).map(\.productId),
            [
                "io.github.ghkdqhrbals.StudyMate.tier2.monthly",
                "io.github.ghkdqhrbals.StudyMate.tier3.monthly",
            ]
        )
        XCTAssertEqual(
            MembershipProductPolicy.purchasableMonthlyProductIDs,
            [
                "io.github.ghkdqhrbals.StudyMate.tier2.monthly",
                "io.github.ghkdqhrbals.StudyMate.tier3.monthly",
            ]
        )
        XCTAssertEqual(
            MembershipProductPolicy.retiredAnnualProductIDs,
            [
                "io.github.ghkdqhrbals.StudyMate.tier2.yearly",
                "io.github.ghkdqhrbals.StudyMate.tier3.yearly",
            ]
        )
    }

    func testMembershipActionDistinguishesCurrentChangeAndDowngrade() {
        XCTAssertEqual(
            MembershipPlanActionPolicy.resolve(
                activeProductID: nil,
                activeMonthlyLimit: nil,
                selectedProductID: "tier2.monthly",
                selectedMonthlyLimit: 300
            ),
            .subscribe
        )
        XCTAssertEqual(
            MembershipPlanActionPolicy.resolve(
                activeProductID: "tier2.monthly",
                activeMonthlyLimit: 300,
                selectedProductID: "tier2.monthly",
                selectedMonthlyLimit: 300
            ),
            .current
        )
        XCTAssertEqual(
            MembershipPlanActionPolicy.resolve(
                activeProductID: "tier2.monthly",
                activeMonthlyLimit: 300,
                selectedProductID: "tier3.monthly",
                selectedMonthlyLimit: 1_000
            ),
            .change
        )
        XCTAssertEqual(
            MembershipPlanActionPolicy.resolve(
                activeProductID: "tier3.monthly",
                activeMonthlyLimit: 1_000,
                selectedProductID: "tier2.monthly",
                selectedMonthlyLimit: 300
            ),
            .downgrade
        )
    }

    func testOnlyLatestMembershipRefreshMayReplaceDisplayedTier() {
        var order = MembershipRefreshOrder()
        let olderBillingRequest = order.issue()
        let newerQuotaRequest = order.issue()

        XCTAssertFalse(order.isLatest(olderBillingRequest))
        XCTAssertTrue(order.isLatest(newerQuotaRequest))

        order.invalidatePendingRequests()
        XCTAssertFalse(order.isLatest(newerQuotaRequest))
    }

    func testBackendBillingStatusDecodesAuthoritativeEntitlementAndQuota() throws {
        let payload = """
        {
          "tierCode": "TIER2",
          "adFree": true,
          "source": "APP_STORE",
          "accessStatus": "ACTIVE",
          "renewalStatus": "CANCELED",
          "productId": "io.github.ghkdqhrbals.StudyMate.tier2.monthly",
          "originalTransactionId": "100000000000101",
          "startedAt": "2026-08-01T00:00:00Z",
          "expiresAt": "2026-09-01T00:00:00Z",
          "willRenew": false,
          "pendingChange": null,
          "synchronizedAt": "2026-08-05T00:00:00Z",
          "quota": {
            "periodStartedAt": "2026-08-01T00:00:00Z",
            "resetAt": "2026-09-01T00:00:00Z",
            "anchorType": "FIRST_PAID",
            "baseLimit": 300,
            "bonusLimit": 20,
            "usedCount": 41,
            "reservedCount": 1,
            "remainingCount": 278,
            "policyVersion": 2
          }
        }
        """.data(using: .utf8)!

        let status = try RemotePushBackendClient.makeDecoder().decode(BackendBillingStatus.self, from: payload)

        XCTAssertEqual(status.tierCode, "TIER2")
        XCTAssertEqual(status.originalTransactionId, "100000000000101")
        XCTAssertTrue(status.adFree)
        XCTAssertTrue(status.isEntitlementActive)
        XCTAssertFalse(status.willRenew)
        XCTAssertEqual(status.renewalStatus, "CANCELED")
        XCTAssertEqual(status.quota.usedCount, 41)
        XCTAssertEqual(status.quota.reservedCount, 1)
        XCTAssertEqual(status.quota.remainingCount, 278)
        XCTAssertEqual(status.quota.anchorType, "FIRST_PAID")
    }

    func testBackendBillingStatusTreatsGracePeriodAsActiveButExpiredAsInactive() throws {
        func decode(accessStatus: String) throws -> BackendBillingStatus {
            let payload = """
            {
              "tierCode": "TIER2",
              "source": "APP_STORE",
              "accessStatus": "\(accessStatus)",
              "renewalStatus": "BILLING_RETRY",
              "willRenew": true,
              "synchronizedAt": "2026-08-05T00:00:00Z",
              "quota": {
                "periodStartedAt": "2026-08-01T00:00:00Z",
                "resetAt": "2026-09-01T00:00:00Z",
                "anchorType": "FIRST_PAID",
                "baseLimit": 300,
                "bonusLimit": 0,
                "usedCount": 0,
                "reservedCount": 0,
                "remainingCount": 300,
                "policyVersion": 2
              }
            }
            """.data(using: .utf8)!
            return try RemotePushBackendClient.makeDecoder().decode(BackendBillingStatus.self, from: payload)
        }

        XCTAssertTrue(try decode(accessStatus: "GRACE_PERIOD").isEntitlementActive)
        XCTAssertNil(try decode(accessStatus: "GRACE_PERIOD").originalTransactionId)
        XCTAssertFalse(try decode(accessStatus: "EXPIRED").isEntitlementActive)
    }

    func testMembershipTimelineUsesBackendScheduledPlanDates() throws {
        let payload = """
        {
          "tierCode": "TIER3",
          "source": "APP_STORE",
          "accessStatus": "ACTIVE",
          "renewalStatus": "WILL_RENEW",
          "productId": "tier3.monthly",
          "startedAt": "2026-08-06T00:00:00Z",
          "expiresAt": "2026-09-06T00:00:00Z",
          "willRenew": true,
          "pendingChange": "tier2.monthly",
          "planTransition": {
            "currentTierCode": "TIER3",
            "currentProductId": "tier3.monthly",
            "currentPlanEndsAt": "2026-09-06T00:00:00Z",
            "nextTierCode": "TIER2",
            "nextProductId": "tier2.monthly",
            "nextPlanStartsAt": "2026-09-06T00:00:00Z"
          },
          "synchronizedAt": "2026-08-06T01:00:00Z",
          "quota": {
            "periodStartedAt": "2026-08-06T00:00:00Z",
            "resetAt": "2026-09-06T00:00:00Z",
            "anchorType": "FIRST_PAID",
            "baseLimit": 1000,
            "bonusLimit": 0,
            "usedCount": 20,
            "reservedCount": 0,
            "remainingCount": 980,
            "policyVersion": 2
          }
        }
        """.data(using: .utf8)!
        let status = try RemotePushBackendClient.makeDecoder().decode(BackendBillingStatus.self, from: payload)

        let schedule = try XCTUnwrap(
            MembershipPlanTimelinePolicy.resolve(
                status: status,
                catalogProducts: [],
                at: try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-08-06T01:00:00Z"))
            )
        )
        guard case .change(let timeline) = schedule else {
            return XCTFail("Expected a scheduled plan change")
        }

        XCTAssertEqual(timeline.currentTierCode, "TIER3")
        XCTAssertEqual(timeline.nextTierCode, "TIER2")
        XCTAssertEqual(timeline.currentPlanEndsAt, timeline.nextPlanStartsAt)
    }

    func testMembershipTimelineDoesNotPresentAnUpgradeAsFutureDated() throws {
        let payload = """
        {
          "tierCode": "TIER2",
          "source": "APP_STORE",
          "accessStatus": "ACTIVE",
          "renewalStatus": "WILL_RENEW",
          "productId": "tier2.monthly",
          "expiresAt": "2026-09-06T12:34:00Z",
          "willRenew": true,
          "pendingChange": "tier3.monthly",
          "planTransition": {
            "currentTierCode": "TIER2",
            "currentProductId": "tier2.monthly",
            "currentPlanEndsAt": "2026-09-06T12:34:00Z",
            "nextTierCode": "TIER3",
            "nextProductId": "tier3.monthly",
            "nextPlanStartsAt": "2026-09-06T12:34:00Z"
          },
          "synchronizedAt": "2026-08-06T01:00:00Z",
          "quota": {
            "periodStartedAt": "2026-08-06T00:00:00Z",
            "resetAt": "2026-09-06T00:00:00Z",
            "anchorType": "FIRST_PAID",
            "baseLimit": 300,
            "bonusLimit": 0,
            "usedCount": 20,
            "reservedCount": 0,
            "remainingCount": 280,
            "policyVersion": 3
          }
        }
        """.data(using: .utf8)!
        let status = try RemotePushBackendClient.makeDecoder().decode(BackendBillingStatus.self, from: payload)
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-08-06T01:00:00Z"))

        XCTAssertNil(MembershipPlanTimelinePolicy.resolve(status: status, catalogProducts: [], at: now))
    }

    func testMembershipTimelineShowsOnlyExpiryForCancelledSubscription() throws {
        let payload = """
        {
          "tierCode": "TIER2",
          "source": "APP_STORE",
          "accessStatus": "ACTIVE",
          "renewalStatus": "CANCELED",
          "productId": "tier2.monthly",
          "expiresAt": "2026-09-06T00:00:00Z",
          "willRenew": false,
          "pendingChange": null,
          "synchronizedAt": "2026-08-06T01:00:00Z",
          "quota": {
            "periodStartedAt": "2026-08-06T00:00:00Z",
            "resetAt": "2026-09-06T00:00:00Z",
            "anchorType": "FIRST_PAID",
            "baseLimit": 300,
            "bonusLimit": 0,
            "usedCount": 0,
            "reservedCount": 0,
            "remainingCount": 300,
            "policyVersion": 2
          }
        }
        """.data(using: .utf8)!
        let status = try RemotePushBackendClient.makeDecoder().decode(BackendBillingStatus.self, from: payload)

        let schedule = try XCTUnwrap(
            MembershipPlanTimelinePolicy.resolve(
                status: status,
                catalogProducts: [],
                at: try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-08-06T01:00:00Z"))
            )
        )
        guard case .expiration(let currentTierCode, let expiresAt) = schedule else {
            return XCTFail("Expected a subscription expiration schedule")
        }

        XCTAssertEqual(currentTierCode, "TIER2")
        XCTAssertEqual(expiresAt, try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-09-06T00:00:00Z")))
    }

    func testCancelledSubscriptionIgnoresStaleDowngradeFields() throws {
        let payload = """
        {
          "tierCode": "TIER3",
          "source": "APP_STORE",
          "accessStatus": "ACTIVE",
          "renewalStatus": "CANCELED",
          "productId": "tier3.monthly",
          "expiresAt": "2026-09-06T00:00:00Z",
          "willRenew": false,
          "pendingChange": "tier2.monthly",
          "planTransition": {
            "currentTierCode": "TIER3",
            "currentProductId": "tier3.monthly",
            "currentPlanEndsAt": "2026-09-06T00:00:00Z",
            "nextTierCode": "TIER2",
            "nextProductId": "tier2.monthly",
            "nextPlanStartsAt": "2026-09-06T00:00:00Z"
          },
          "synchronizedAt": "2026-08-06T01:00:00Z",
          "quota": {
            "periodStartedAt": "2026-08-06T00:00:00Z",
            "resetAt": "2026-09-06T00:00:00Z",
            "anchorType": "FIRST_PAID",
            "baseLimit": 1000,
            "bonusLimit": 0,
            "usedCount": 0,
            "reservedCount": 0,
            "remainingCount": 1000,
            "policyVersion": 3
          }
        }
        """.data(using: .utf8)!
        let status = try RemotePushBackendClient.makeDecoder().decode(BackendBillingStatus.self, from: payload)
        let schedule = try XCTUnwrap(
            MembershipPlanTimelinePolicy.resolve(
                status: status,
                catalogProducts: [],
                at: try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-08-06T01:00:00Z"))
            )
        )

        guard case .expiration(let currentTierCode, let expiresAt) = schedule else {
            return XCTFail("Cancellation must override stale plan-change fields")
        }
        XCTAssertEqual(currentTierCode, "TIER3")
        XCTAssertEqual(expiresAt, try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-09-06T00:00:00Z")))
    }

    func testMembershipTimelineHidesAnAlreadyEffectiveTransition() throws {
        let payload = """
        {
          "tierCode": "TIER3",
          "source": "APP_STORE",
          "accessStatus": "GRACE_PERIOD",
          "renewalStatus": "WILL_RENEW",
          "productId": "tier3.monthly",
          "expiresAt": "2026-08-09T08:19:00Z",
          "willRenew": true,
          "pendingChange": "tier2.monthly",
          "planTransition": {
            "currentTierCode": "TIER3",
            "currentProductId": "tier3.monthly",
            "currentPlanEndsAt": "2026-08-09T08:19:00Z",
            "nextTierCode": "TIER2",
            "nextProductId": "tier2.monthly",
            "nextPlanStartsAt": "2026-08-09T08:19:00Z"
          },
          "synchronizedAt": "2026-08-09T08:20:00Z",
          "quota": {
            "periodStartedAt": "2026-08-04T06:30:00Z",
            "resetAt": "2026-09-04T06:30:00Z",
            "anchorType": "FIRST_PAID",
            "baseLimit": 1000,
            "bonusLimit": 0,
            "usedCount": 25,
            "reservedCount": 0,
            "remainingCount": 975,
            "policyVersion": 3
          }
        }
        """.data(using: .utf8)!
        let status = try RemotePushBackendClient.makeDecoder().decode(BackendBillingStatus.self, from: payload)
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-08-09T08:20:00Z"))

        XCTAssertNil(MembershipPlanTimelinePolicy.resolve(status: status, catalogProducts: [], at: now))
    }
}

@MainActor
final class NativeAdvertisementPolicyTests: XCTestCase {
    func testV2FeedDecodesServerOrderedNativeAdSlot() throws {
        let data = Data(
            """
            {
              "questions": [],
              "items": [{
                "type": "NATIVE_AD_SLOT",
                "nativeAdSlot": {
                  "slotId": "slot-123",
                  "placement": "COMMUNITY_FEED"
                }
              }],
              "totalCount": 0,
              "limit": 20,
              "offset": 0
            }
            """.utf8
        )

        let response = try RemotePushBackendClient.makeDecoder().decode(
            CommunityQuestionsResponse.self,
            from: data
        )
        guard case .nativeAdSlot(let slot) = try XCTUnwrap(response.items.first) else {
            return XCTFail("Expected a native AdMob slot.")
        }

        XCTAssertEqual(slot.slotID, "slot-123")
        XCTAssertEqual(slot.placement, "COMMUNITY_FEED")
        XCTAssertEqual(response.items.first?.id, "native-ad-slot-slot-123")
    }

    func testNativeAdSlotsAreLimitedToUnfilteredFirstPageWithKnownEligibility() {
        XCTAssertTrue(
            CommunityNativeAdvertisementEligibilityPolicy.allowsServerSlot(
                isSignedIn: false,
                adFree: nil,
                query: "",
                offset: 0
            )
        )
        XCTAssertTrue(
            CommunityNativeAdvertisementEligibilityPolicy.allowsServerSlot(
                isSignedIn: true,
                adFree: false,
                query: "   ",
                offset: 0
            )
        )
        XCTAssertFalse(
            CommunityNativeAdvertisementEligibilityPolicy.allowsServerSlot(
                isSignedIn: true,
                adFree: true,
                query: "",
                offset: 0
            )
        )
        XCTAssertFalse(
            CommunityNativeAdvertisementEligibilityPolicy.allowsServerSlot(
                isSignedIn: true,
                adFree: nil,
                query: "",
                offset: 0
            )
        )
        XCTAssertFalse(
            CommunityNativeAdvertisementEligibilityPolicy.allowsServerSlot(
                isSignedIn: false,
                adFree: nil,
                query: "Swift",
                offset: 0
            )
        )
        XCTAssertFalse(
            CommunityNativeAdvertisementEligibilityPolicy.allowsServerSlot(
                isSignedIn: false,
                adFree: nil,
                query: "",
                offset: 20
            )
        )
    }

    func testFeedStateDropsNativeAdSlotsWhenPageDoesNotAllowThem() {
        let slot = CommunityNativeAdvertisementSlot(
            slotID: "slot-first-page",
            placement: "COMMUNITY_FEED"
        )
        let response = CommunityQuestionsResponse(
            items: [.nativeAdSlot(slot)],
            totalCount: 0,
            limit: 20,
            offset: 0
        )
        var state = CommunityFeedStateStore()

        state.applyPage(
            response,
            offset: 0,
            reset: true,
            allowsNativeAdSlots: true
        )
        XCTAssertEqual(state.items, [.nativeAdSlot(slot)])

        state.applyPage(
            response,
            offset: 0,
            reset: true,
            allowsNativeAdSlots: false
        )
        XCTAssertTrue(state.items.isEmpty)

        state.applyPage(
            response,
            offset: 20,
            reset: false,
            allowsNativeAdSlots: true
        )
        XCTAssertTrue(state.items.isEmpty)
    }

    func testNativeAdStateMachineUsesFallbackOnceAndRejectsLateResolution() async {
        let slot = CommunityNativeAdvertisementSlot(
            slotID: "slot-timeout",
            placement: "COMMUNITY_FEED"
        )
        let fallback = CommunityNativeAdvertisement(
            selectionID: "selection-1",
            campaignID: "campaign-1",
            providerName: nil,
            disclosureLabel: "Ad",
            title: "Fallback",
            body: nil,
            imageURL: nil,
            affiliateDisclosure: nil,
            deepLink: "https://example.com"
        )
        let viewModel = MobileNativeAdvertisementSlotViewModel()
        var fallbackLoadCount = 0

        viewModel.start(
            slot: slot,
            adMobLoader: { _, _, _, completion in
                completion(nil)
                completion(nil)
            },
            fallbackLoader: {
                fallbackLoadCount += 1
                return fallback
            },
            onAdMobImpression: {},
            onAdMobClick: {}
        )

        await Task.yield()
        await Task.yield()

        XCTAssertEqual(fallbackLoadCount, 1)
        XCTAssertEqual(viewModel.resolution, .displayingFallback)

        viewModel.start(
            slot: slot,
            adMobLoader: { _, _, _, completion in completion(nil) },
            fallbackLoader: {
                fallbackLoadCount += 1
                return nil
            },
            onAdMobImpression: {},
            onAdMobClick: {}
        )
        XCTAssertEqual(fallbackLoadCount, 1)
    }

    func testNativeAdFallbackCoordinatorDeduplicatesConcurrentAndEmptyResults() async {
        let coordinator = NativeAdvertisementFallbackRequestCoordinator()
        let fallback = CommunityNativeAdvertisement(
            selectionID: "selection-1",
            campaignID: "campaign-1",
            providerName: nil,
            disclosureLabel: "Ad",
            title: "Fallback",
            body: nil,
            imageURL: nil,
            affiliateDisclosure: nil,
            deepLink: "https://example.com"
        )
        var fallbackLoadCount = 0
        var mayFinishFallbackLoad = false

        let first = Task { @MainActor in
            await coordinator.resolve(slotID: "slot-shared") {
                fallbackLoadCount += 1
                while !mayFinishFallbackLoad {
                    await Task.yield()
                }
                return fallback
            }
        }
        while fallbackLoadCount == 0 {
            await Task.yield()
        }
        let second = Task { @MainActor in
            await coordinator.resolve(slotID: "slot-shared") {
                fallbackLoadCount += 1
                return nil
            }
        }
        await Task.yield()
        mayFinishFallbackLoad = true

        let firstResult = await first.value
        let secondResult = await second.value
        XCTAssertEqual(firstResult, fallback)
        XCTAssertEqual(secondResult, fallback)
        XCTAssertEqual(fallbackLoadCount, 1)

        var emptyLoadCount = 0
        let firstEmpty = await coordinator.resolve(slotID: "slot-empty") {
            emptyLoadCount += 1
            return nil
        }
        let secondEmpty = await coordinator.resolve(slotID: "slot-empty") {
            emptyLoadCount += 1
            return fallback
        }
        XCTAssertNil(firstEmpty)
        XCTAssertNil(secondEmpty)
        XCTAssertEqual(emptyLoadCount, 1)
    }

    func testNativeAdRequestPolicyEnforcesThrottleTimeoutAndExpiry() {
        let now = Date(timeIntervalSince1970: 2_000_000_000)

        XCTAssertEqual(NativeAdvertisementRequestPolicy.loadTimeout, .seconds(5))
        XCTAssertFalse(
            NativeAdvertisementRequestPolicy.canStartRequest(
                lastRequestAt: now.addingTimeInterval(-59),
                now: now
            )
        )
        XCTAssertTrue(
            NativeAdvertisementRequestPolicy.canStartRequest(
                lastRequestAt: now.addingTimeInterval(-60),
                now: now
            )
        )
        XCTAssertTrue(
            NativeAdvertisementRequestPolicy.isFresh(
                loadedAt: now.addingTimeInterval(-(55 * 60 - 1)),
                now: now
            )
        )
        XCTAssertFalse(
            NativeAdvertisementRequestPolicy.isFresh(
                loadedAt: now.addingTimeInterval(-(55 * 60)),
                now: now
            )
        )
    }

    func testNativeAdRowLayoutUsesCompactMinimumAndExpandsForIntrinsicContent() {
        XCTAssertEqual(NativeAdvertisementRowLayoutPolicy.mediaSideLength, 64)
        XCTAssertEqual(NativeAdvertisementRowLayoutPolicy.mediaCornerRadius, 9)
        XCTAssertEqual(NativeAdvertisementRowLayoutPolicy.sectionSpacing, 10)
        XCTAssertEqual(NativeAdvertisementRowLayoutPolicy.mainContentSpacing, 10)
        XCTAssertEqual(NativeAdvertisementRowLayoutPolicy.headlineLineLimit, 2)
        XCTAssertEqual(NativeAdvertisementRowLayoutPolicy.callToActionLineLimit, 1)
        XCTAssertEqual(NativeAdvertisementRowLayoutPolicy.textStackSpacing, 6)
        XCTAssertEqual(NativeAdvertisementRowLayoutPolicy.metadataSpacing, 7)
        XCTAssertEqual(NativeAdvertisementRowLayoutPolicy.callToActionMinimumHeight, 28)
        XCTAssertEqual(MobileNativeAdvertisementRowStyle.compactSlot.thumbnailSideLength, 64)
        XCTAssertLessThan(
            MobileNativeAdvertisementRowStyle.compactSlot.thumbnailSideLength,
            MobileNativeAdvertisementRowStyle.standard.thumbnailSideLength
        )
        XCTAssertEqual(
            NativeAdvertisementRowLayoutPolicy.minimumHeight,
            NativeAdvertisementRowLayoutPolicy.mediaSideLength +
                (NativeAdvertisementRowLayoutPolicy.contentInset * 2)
        )
        XCTAssertEqual(NativeAdvertisementRowLayoutPolicy.minimumHeight, 84)
        XCTAssertLessThan(NativeAdvertisementRowLayoutPolicy.minimumHeight, 196)
        XCTAssertEqual(
            NativeAdvertisementRowLayoutPolicy.resolvedHeight(fittingHeight: 80),
            NativeAdvertisementRowLayoutPolicy.minimumHeight
        )
        XCTAssertEqual(
            NativeAdvertisementRowLayoutPolicy.resolvedHeight(fittingHeight: 184),
            184
        )
    }

    func testNativeAdSlotFallbackKeepsDisclosureWithoutRepeatingItAsBody() {
        let disclosure = "This content contains affiliate links."

        XCTAssertNil(
            MobileNativeAdvertisementRowContentPolicy.promotedBody(
                "  This content contains\n affiliate links.  ",
                affiliateDisclosure: disclosure,
                suppressMatchingDisclosure: true
            )
        )
        XCTAssertEqual(
            MobileNativeAdvertisementRowContentPolicy.promotedBody(
                "Limited-time study offer",
                affiliateDisclosure: disclosure,
                suppressMatchingDisclosure: true
            ),
            "Limited-time study offer"
        )
        XCTAssertEqual(
            MobileNativeAdvertisementRowContentPolicy.normalizedText(
                "Full affiliate\n disclosure remains visible"
            ),
            "Full affiliate disclosure remains visible"
        )
    }

    func testAdMobIdentifiersAllowSamplesOnlyOutsideReleaseValidation() {
        XCTAssertTrue(
            AdMobIdentifierPolicy.isValidAppID(
                AdMobIdentifierPolicy.sampleAppID,
                allowsSample: true
            )
        )
        XCTAssertFalse(
            AdMobIdentifierPolicy.isValidAppID(
                AdMobIdentifierPolicy.sampleAppID,
                allowsSample: false
            )
        )
        XCTAssertFalse(
            AdMobIdentifierPolicy.isValidAppID(
                "ca-app-pub-3940256099942544~0123456789",
                allowsSample: false
            )
        )
        XCTAssertTrue(
            AdMobIdentifierPolicy.isValidNativeAdUnitID(
                "ca-app-pub-1234567890123456/1234567890",
                allowsSample: false
            )
        )
        XCTAssertFalse(
            AdMobIdentifierPolicy.isValidNativeAdUnitID(
                AdMobIdentifierPolicy.sampleVideoNativeAdUnitID,
                allowsSample: false
            )
        )
        XCTAssertFalse(
            AdMobIdentifierPolicy.isValidNativeAdUnitID(
                "ca-app-pub-invalid/123",
                allowsSample: false
            )
        )
    }

    func testAdMobTestBuildUsesImageNativeDemoUnitInsteadOfNativeVideo() {
        XCTAssertEqual(
            AdMobIdentifierPolicy.sampleImageNativeAdUnitID,
            "ca-app-pub-3940256099942544/3986624511"
        )
        XCTAssertEqual(
            AdMobIdentifierPolicy.sampleVideoNativeAdUnitID,
            "ca-app-pub-3940256099942544/2521693316"
        )
        XCTAssertNotEqual(
            AdMobIdentifierPolicy.sampleImageNativeAdUnitID,
            AdMobIdentifierPolicy.sampleVideoNativeAdUnitID
        )
    }

    func testPrivacyPreparationRequiresCurrentSuccessfulConsentAndPurposeOneConsent() {
        func permits(
            refreshed: Bool = true,
            gathered: Bool = true,
            canRequestAds: Bool = true,
            status: AdMobPrivacyConsentStatus = .obtained,
            gdprApplies: Int? = 1,
            purposeConsents: String? = "1111111111",
            gppString: String? = nil
        ) -> Bool {
            AdMobPrivacyPreparationPolicy.permitsAdMobRequest(
                didRefreshConsentInformation: refreshed,
                didCompleteConsentGathering: gathered,
                canRequestAds: canRequestAds,
                consentStatus: status,
                gdprApplies: gdprApplies,
                purposeConsents: purposeConsents,
                gppString: gppString
            )
        }

        XCTAssertTrue(permits(status: .notRequired, gdprApplies: nil, purposeConsents: nil))
        XCTAssertTrue(permits(status: .obtained, gdprApplies: 1, purposeConsents: "1111111111"))
        XCTAssertTrue(permits(status: .obtained, gdprApplies: 0, purposeConsents: nil))
        XCTAssertTrue(
            permits(
                status: .obtained,
                gdprApplies: nil,
                purposeConsents: nil,
                gppString: "DBABLA~BUoAAAWA.QA"
            )
        )
        XCTAssertFalse(permits(refreshed: false))
        XCTAssertFalse(permits(gathered: false))
        XCTAssertFalse(permits(canRequestAds: false))
        XCTAssertFalse(permits(status: .unavailable))
        XCTAssertFalse(permits(status: .obtained, gdprApplies: 1, purposeConsents: "0111111111"))
        XCTAssertFalse(permits(status: .obtained, gdprApplies: 1, purposeConsents: nil))
        XCTAssertFalse(permits(status: .obtained, gdprApplies: 1, purposeConsents: ""))
        XCTAssertFalse(
            permits(
                status: .obtained,
                gdprApplies: nil,
                purposeConsents: nil,
                gppString: nil
            )
        )
        XCTAssertFalse(permits(status: .obtained, gdprApplies: 2))
    }

    func testPrivacyGenerationRejectsCachedAndLateAdsAfterChoicesChange() {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let allowed = AdMobPrivacyAuthorization(permitsRequest: true, generation: 7)
        let denied = AdMobPrivacyAuthorization(permitsRequest: false, generation: 8)

        XCTAssertTrue(allowed.permitsResult(from: 7))
        XCTAssertFalse(allowed.permitsResult(from: 6))
        XCTAssertFalse(denied.permitsResult(from: 8))
        XCTAssertTrue(
            NativeAdvertisementRequestPolicy.canUseLoadedAdvertisement(
                loadedAt: now.addingTimeInterval(-30),
                now: now,
                loadedAuthorizationGeneration: 7,
                currentAuthorization: allowed
            )
        )
        XCTAssertFalse(
            NativeAdvertisementRequestPolicy.canUseLoadedAdvertisement(
                loadedAt: now.addingTimeInterval(-30),
                now: now,
                loadedAuthorizationGeneration: 7,
                currentAuthorization: denied
            )
        )
    }

    func testNativeAdvertisementReportPayloadIsReviewableAndSanitized() {
        let advertisement = CommunityNativeAdvertisement(
            selectionID: "selection-1\nspoofed=true",
            campaignID: "campaign-1",
            providerName: String(repeating: "Coupang", count: 100),
            disclosureLabel: "Ad",
            title: "Fallback",
            body: nil,
            imageURL: nil,
            affiliateDisclosure: nil,
            deepLink: "https://example.com"
        )

        let content = NativeAdvertisementReportPayload.content(
            reason: .ageInappropriate,
            advertisement: advertisement,
            slotID: "slot-1"
        )

        XCTAssertTrue(content.hasPrefix("[AD_REPORT_V1]\n"))
        XCTAssertTrue(content.contains("reason=AGE_INAPPROPRIATE"))
        XCTAssertTrue(content.contains("selectionId=selection-1 spoofed=true"))
        XCTAssertTrue(content.contains("campaignId=campaign-1"))
        XCTAssertTrue(content.contains("slotId=slot-1"))
        XCTAssertTrue(content.contains("provider=Coupang"))
        XCTAssertLessThanOrEqual(content.count, 1_000)
    }

    func testAdFreeBenefitAndPrivacyChoicesAreLocalized() {
        XCTAssertEqual(AppStrings(language: .korean).adFreePublicFeedBenefit, "광고 없는 공개 피드")
        XCTAssertEqual(AppStrings(language: .english).adFreePublicFeedBenefit, "Ad-free public feed")
        XCTAssertEqual(AppStrings(language: .japanese).adFreePublicFeedBenefit, "広告なしの公開フィード")

        XCTAssertFalse(AppStrings(language: .korean).advertisingPrivacyChoices.isEmpty)
        XCTAssertFalse(AppStrings(language: .english).advertisingPrivacyChoices.isEmpty)
        XCTAssertFalse(AppStrings(language: .japanese).advertisingPrivacyChoices.isEmpty)

        for language in AppLanguage.allCases {
            let strings = AppStrings(language: language)
            XCTAssertFalse(strings.advertisementWhyShown.isEmpty)
            XCTAssertFalse(strings.advertisementWhyShownExplanation.isEmpty)
            XCTAssertFalse(strings.advertisementReport.isEmpty)
            XCTAssertFalse(strings.advertisementReportInappropriate.isEmpty)
            XCTAssertFalse(strings.advertisementReportAgeInappropriate.isEmpty)
            XCTAssertFalse(strings.advertisementReportSubmitted.isEmpty)
        }
    }
}

final class TermsDocumentIdentityPolicyTests: XCTestCase {
    func testKnownPrivacyIdentityUsesLocalizedImmutableDocument() {
        let serverURL = URL(string: "https://example.test/server-privacy")!
        let term = BackendTerms(
            code: BackendTermsType.privacyPolicy.rawValue,
            version: BackendTermsPresentationPolicy.localizedPrivacyPolicyVersion,
            title: "Privacy",
            url: serverURL,
            contentHash: BackendTermsPresentationPolicy.localizedPrivacyPolicyContentHash
        )

        XCTAssertEqual(
            BackendTermsPresentationPolicy.documentURL(for: term, language: .japanese),
            AppLegalLinks.privacyPolicyURL(language: .japanese)
        )
    }

    func testUnknownOrMismatchedIdentityUsesServerDocumentURL() {
        let serverURL = URL(string: "https://example.test/server-required-term")!
        let mismatchedPrivacy = BackendTerms(
            code: BackendTermsType.privacyPolicy.rawValue,
            version: BackendTermsPresentationPolicy.localizedPrivacyPolicyVersion,
            title: "Privacy",
            url: serverURL,
            contentHash: "different-content"
        )
        let terms = BackendTerms(
            code: BackendTermsType.termsOfService.rawValue,
            version: "future-version",
            title: "Terms",
            url: serverURL,
            contentHash: "future-hash"
        )

        XCTAssertEqual(
            BackendTermsPresentationPolicy.documentURL(for: mismatchedPrivacy, language: .english),
            serverURL
        )
        XCTAssertEqual(
            BackendTermsPresentationPolicy.documentURL(for: terms, language: .english),
            serverURL
        )
    }

    func testRequiredTermsIdentityCrossesErrorHandlingBoundary() {
        let requiredTerm = BackendTerms(
            code: BackendTermsType.privacyPolicy.rawValue,
            version: "2026-08-25",
            title: "Privacy",
            url: URL(string: "https://example.test/privacy")!,
            contentHash: "exact-server-hash"
        )
        let apiError = BackendAPIError(
            code: "TERMS_REAGREEMENT_REQUIRED",
            message: "Required",
            requiredTerms: [requiredTerm]
        )
        let error = RemotePushBackendError.httpStatus(403, "{}", apiError)

        XCTAssertEqual(
            AppErrorHandlingUseCase().requiredTerms(for: error),
            [requiredTerm]
        )
    }
}

final class CommunityQuestionResultPresentationTests: XCTestCase {
    func testKeepsValidScoreAndDifficulty() {
        let presentation = CommunityQuestionResultPresentation(score: 94, difficulty: 4)

        XCTAssertEqual(presentation.score, 94)
        XCTAssertEqual(presentation.difficulty, 4)
    }

    func testClampsScoreAndDifficultyToDisplayedRanges() {
        XCTAssertEqual(
            CommunityQuestionResultPresentation(score: 101, difficulty: 0),
            CommunityQuestionResultPresentation(score: 100, difficulty: 1)
        )
        XCTAssertEqual(
            CommunityQuestionResultPresentation(score: -1, difficulty: 11),
            CommunityQuestionResultPresentation(score: 0, difficulty: 10)
        )
    }

    func testCompactResultCopyIncludesScoreAndDifficultyInEveryLanguage() {
        XCTAssertEqual(
            AppStrings(language: .korean).communityQuestionResult(score: 8, difficulty: 2),
            "8점 · 난이도 2"
        )
        XCTAssertEqual(
            AppStrings(language: .english).communityQuestionResult(score: 8, difficulty: 2),
            "8 pts · Difficulty 2"
        )
        XCTAssertEqual(
            AppStrings(language: .japanese).communityQuestionResult(score: 8, difficulty: 2),
            "8点 · 難易度 2"
        )
    }
}

final class CommunityQuestionActionPolicyTests: XCTestCase {
    func testServerOwnershipShowsOwnerActionsBeforeProfileLoads() {
        let policy = CommunityQuestionActionPolicy(isSignedIn: true, isOwnedByMe: true,
                                                   authorID: 42, viewerIDs: [0])
        XCTAssertTrue(policy.canManage)
        XCTAssertFalse(policy.canReport)
        XCTAssertFalse(policy.canBlock)
    }

    func testServerOwnershipWorksWithoutAnAuthorProjectionAndOverridesStaleLocalIdentity() {
        let owned = CommunityQuestionActionPolicy(isSignedIn: true, isOwnedByMe: true,
                                                  authorID: nil, viewerIDs: [])
        XCTAssertTrue(owned.canManage)
        let other = CommunityQuestionActionPolicy(isSignedIn: true, isOwnedByMe: false,
                                                  authorID: 42, viewerIDs: [42])
        XCTAssertFalse(other.canManage)
        XCTAssertTrue(other.canReport)
    }

    func testUnresolvedLegacyOwnershipNeverShowsModerationOrManagement() {
        for ids in [Set<Int>(), Set([0]), Set([42, 43])] {
            let policy = CommunityQuestionActionPolicy(isSignedIn: true, isOwnedByMe: nil,
                                                       authorID: 42, viewerIDs: ids)
            XCTAssertFalse(policy.hasActions)
        }
        XCTAssertFalse(CommunityQuestionActionPolicy(isSignedIn: true, isOwner: nil).hasActions)
    }

    func testLegacyOwnershipRequiresOnePositiveViewerAndKnownAuthor() {
        XCTAssertTrue(CommunityQuestionActionPolicy(isSignedIn: true, isOwnedByMe: nil,
                                                    authorID: 42, viewerIDs: [42]).canManage)
        XCTAssertTrue(CommunityQuestionActionPolicy(isSignedIn: true, isOwnedByMe: nil,
                                                    authorID: 43, viewerIDs: [42]).canReport)
        XCTAssertFalse(CommunityQuestionActionPolicy(isSignedIn: true, isOwnedByMe: nil,
                                                     authorID: nil, viewerIDs: [42]).hasActions)
    }

    func testSignedOutViewerCannotReuseAnOwnedResponseToManage() {
        XCTAssertFalse(CommunityQuestionActionPolicy(isSignedIn: false, isOwnedByMe: true,
                                                     authorID: 42, viewerIDs: [42]).hasActions)
    }

    func testOwnerCanManageWithoutReportingOwnQuestion() {
        let policy = CommunityQuestionActionPolicy(isSignedIn: true, isOwner: true)

        XCTAssertTrue(policy.canManage)
        XCTAssertFalse(policy.canReport)
        XCTAssertFalse(policy.canBlock)
    }

    func testSignedInViewerCanReportAnotherUsersQuestion() {
        let policy = CommunityQuestionActionPolicy(isSignedIn: true, isOwner: false)

        XCTAssertFalse(policy.canManage)
        XCTAssertTrue(policy.canReport)
        XCTAssertTrue(policy.canBlock)
    }

    func testGuestHasNoQuestionOptions() {
        let policy = CommunityQuestionActionPolicy(isSignedIn: false, isOwner: false)

        XCTAssertFalse(policy.canManage)
        XCTAssertFalse(policy.canReport)
        XCTAssertFalse(policy.canBlock)
    }
}

@MainActor
final class CommunityFeedBlockingTests: XCTestCase {
    func testNotInterestedAdvertisementStaysHiddenAcrossFeedRefresh() throws {
        let data = Data(
            """
            {
              "questions": [],
              "items": [{
                "type": "ADVERTISEMENT",
                "advertisement": {
                  "selectionId": "selection-1",
                  "campaignId": "coupang-lamp",
                  "providerName": "쿠팡",
                  "disclosureLabel": "(광고)",
                  "title": "집중 조명",
                  "imageUrl": "https://thumbnail6.coupangcdn.com/example.jpg",
                  "affiliateDisclosure": "이 포스팅은 쿠팡 파트너스 활동의 일환으로, 이에 따른 일정액의 수수료를 제공받습니다.",
                  "deepLink": "https://link.coupang.com/a/example"
                }
              }],
              "totalCount": 0,
              "limit": 20,
              "offset": 0
            }
            """.utf8
        )
        let response = try JSONDecoder().decode(CommunityQuestionsResponse.self, from: data)
        var state = CommunityFeedStateStore()

        state.applyPage(response, offset: 0, reset: true)
        state.hideAdvertisement(campaignID: "coupang-lamp")
        state.applyPage(response, offset: 0, reset: true)

        XCTAssertTrue(state.items.isEmpty)

        state.restoreAdvertisement(campaignID: "coupang-lamp")

        XCTAssertEqual(state.items.count, 1)

        state.hideAdvertisement(campaignID: "coupang-lamp")
        state.confirmHiddenAdvertisement(campaignID: "coupang-lamp")
        state.restoreAdvertisement(campaignID: "coupang-lamp")

        XCTAssertTrue(state.items.isEmpty)
    }

    func testHiddenAuthorIsRemovedAndCannotReturnFromAnotherPage() {
        let blockedAuthor = CommunityUserProfile(
            id: 42,
            displayName: "Blocked",
            bio: "",
            avatarURL: nil
        )
        let visibleAuthor = CommunityUserProfile(
            id: 77,
            displayName: "Visible",
            bio: "",
            avatarURL: nil
        )
        var state = CommunityFeedStateStore()
        let blockedQuestion = question(id: "blocked-1", author: blockedAuthor)
        let visibleQuestion = question(id: "visible-1", author: visibleAuthor)

        state.applyPage(
            CommunityQuestionsResponse(
                questions: [blockedQuestion, visibleQuestion],
                totalCount: 2,
                limit: 20,
                offset: 0
            ),
            offset: 0,
            reset: true
        )
        state.hideAuthor(userID: blockedAuthor.id)

        XCTAssertEqual(state.questions.map(\.id), [visibleQuestion.id])
        XCTAssertEqual(state.totalCount, 1)
        XCTAssertEqual(state.offset, 0)
        XCTAssertTrue(state.isAuthorHidden(blockedAuthor.id))

        state.applyPage(
            CommunityQuestionsResponse(
                questions: [blockedQuestion, visibleQuestion],
                totalCount: 2,
                limit: 20,
                offset: 0
            ),
            offset: 0,
            reset: true
        )

        XCTAssertEqual(state.questions.map(\.id), [visibleQuestion.id])
        XCTAssertEqual(state.totalCount, 1)
    }

    func testHiddenAuthorRewindsToPageBoundaryWithoutSkippingShiftedQuestion() {
        let blockedAuthor = CommunityUserProfile(
            id: 42,
            displayName: "Blocked",
            bio: "",
            avatarURL: nil
        )
        let visibleAuthor = CommunityUserProfile(
            id: 77,
            displayName: "Visible",
            bio: "",
            avatarURL: nil
        )
        let originalQuestions = (0..<60).map { index in
            question(
                id: "question-\(index)",
                author: index == 5 ? blockedAuthor : visibleAuthor
            )
        }
        var state = CommunityFeedStateStore()

        state.applyPage(
            CommunityQuestionsResponse(
                questions: Array(originalQuestions[0..<20]),
                totalCount: originalQuestions.count,
                limit: 20,
                offset: 0
            ),
            offset: 0,
            reset: true
        )
        state.applyPage(
            CommunityQuestionsResponse(
                questions: Array(originalQuestions[20..<40]),
                totalCount: originalQuestions.count,
                limit: 20,
                offset: 20
            ),
            offset: 20,
            reset: false
        )

        state.hideAuthor(userID: blockedAuthor.id)

        XCTAssertEqual(state.offset, 20)
        XCTAssertEqual(state.offset % 20, 0)

        let serverVisibleQuestions = originalQuestions.filter { $0.author?.id != blockedAuthor.id }
        state.applyPage(
            CommunityQuestionsResponse(
                questions: Array(serverVisibleQuestions[20..<40]),
                totalCount: serverVisibleQuestions.count,
                limit: 20,
                offset: 20
            ),
            offset: state.offset,
            reset: false
        )

        let expectedIDs = serverVisibleQuestions.prefix(40).map(\.id)
        let actualIDs = state.questions.map(\.id)
        XCTAssertEqual(actualIDs, expectedIDs)
        XCTAssertEqual(Set(actualIDs).count, actualIDs.count)
        XCTAssertEqual(state.offset, 40)
    }

    private func question(id: String, author: CommunityUserProfile) -> CommunityQuestion {
        CommunityQuestion(
            id: id,
            question: "Question",
            answer: "Answer",
            gradingResult: nil,
            topic: "Topic",
            difficultyLevel: 5,
            status: "graded",
            source: "study",
            createdAt: Date(timeIntervalSince1970: 1_700_000_000),
            answeredAt: Date(timeIntervalSince1970: 1_700_000_060),
            author: author
        )
    }
}

final class MobileHomeRefreshPresentationPolicyTests: XCTestCase {
    func testShowsLoadingOnlyWhenTheInitialContentIsEmpty() {
        XCTAssertTrue(
            MobileHomeRefreshPresentationPolicy.showsInitialLoading(
                hasContent: false,
                isRefreshing: true
            )
        )
        XCTAssertFalse(
            MobileHomeRefreshPresentationPolicy.showsInitialLoading(
                hasContent: true,
                isRefreshing: true
            )
        )
    }

    func testDoesNotShowLoadingWhenThereIsNoRefreshInFlight() {
        XCTAssertFalse(
            MobileHomeRefreshPresentationPolicy.showsInitialLoading(
                hasContent: false,
                isRefreshing: false
            )
        )
    }
}

final class MobileHomeStudyPresentationPolicyTests: XCTestCase {
    func testCachedCategoriesDoNotRenderAsRootStudiesWithoutBackendRooms() {
        let root = StudyCategory(id: "11", title: "Message Queue")
        let child = StudyCategory(id: "12", title: "Retry and Dead Letter Queue")

        XCTAssertEqual(
            StudyRoomDisplayPolicy.rootCategories(
                from: [root, child],
                rooms: []
            ),
            []
        )
    }

    func testOnlyBackendRootRoomsRenderAsRootStudies() {
        let root = StudyCategory(id: "11", title: "Message Queue")
        let child = StudyCategory(id: "12", title: "Retry and Dead Letter Queue")
        let rooms = [
            backendRoom(id: 11, topic: root.title, parentStudyId: nil),
            backendRoom(id: 12, topic: child.title, parentStudyId: 11),
        ]

        XCTAssertEqual(
            StudyRoomDisplayPolicy.rootCategories(
                from: [root, child],
                rooms: rooms
            ),
            [root]
        )
    }

    func testSelectedChildResolvesToItsRootStudy() {
        let rooms = [
            backendRoom(id: 11, topic: "Message Queue", parentStudyId: nil),
            backendRoom(id: 12, topic: "Retry", parentStudyId: 11),
            backendRoom(id: 13, topic: "Dead Letter Queue", parentStudyId: 12),
        ]

        XCTAssertEqual(
            StudyRoomDisplayPolicy.rootRoomID(containing: 13, rooms: rooms),
            11
        )
    }

    func testBrokenStudyHierarchyDoesNotResolveARoot() {
        let rooms = [
            backendRoom(id: 12, topic: "Retry", parentStudyId: 99),
        ]

        XCTAssertNil(
            StudyRoomDisplayPolicy.rootRoomID(containing: 12, rooms: rooms)
        )
    }

    func testStudyPresentationShowsLoadingFailureAndContentWithoutFlatFallback() {
        XCTAssertEqual(
            MobileHomeStudyPresentationPolicy.resolve(
                hasContent: false,
                loadState: .idle
            ),
            .loading
        )
        XCTAssertEqual(
            MobileHomeStudyPresentationPolicy.resolve(
                hasContent: false,
                loadState: .failed
            ),
            .loadFailure
        )
        XCTAssertEqual(
            MobileHomeStudyPresentationPolicy.resolve(
                hasContent: true,
                loadState: .failed
            ),
            .content
        )
    }

    func testStudyLoadFailureCopyIsLocalizedForEverySupportedLanguage() {
        XCTAssertEqual(AppStrings(language: .korean).unableToLoadStudies, "학습을 불러오지 못했습니다")
        XCTAssertEqual(AppStrings(language: .english).unableToLoadStudies, "Couldn’t load your studies")
        XCTAssertEqual(AppStrings(language: .japanese).unableToLoadStudies, "学習を読み込めませんでした")
    }

    private func backendRoom(
        id: Int,
        topic: String,
        parentStudyId: Int?
    ) -> BackendStudyRoom {
        BackendStudyRoom(
            id: id,
            topic: topic,
            parentStudyId: parentStudyId,
            sortOrder: 0,
            difficultyLevel: 5,
            intervalMinutes: 60,
            enabled: true,
            activeForQuestions: true,
            notificationSound: "default",
            customPrompt: "",
            openAIModel: StudySettings.defaultOpenAIModel,
            maxHistoryCount: 100,
            nextDueAt: nil,
            lastSentAt: nil,
            lastError: nil,
            pendingQuestion: nil,
            createdAt: Date(timeIntervalSince1970: 1),
            updatedAt: Date(timeIntervalSince1970: 1)
        )
    }
}

final class HomeSearchUsabilityTests: XCTestCase {
    @MainActor
    func testErasingTheFieldStillInvalidatesTheOutstandingFilteredResponse() {
        var state = CommunityFeedStateStore()
        let oldRequest = state.beginLoading(query: "Swift")
        state.offset = 20
        state.totalCount = 42

        XCTAssertTrue(state.clearSearch(draftQuery: ""))
        XCTAssertFalse(state.isCurrentRequest(oldRequest))
        XCTAssertEqual(state.query, "")
        XCTAssertEqual(state.offset, 0)
        XCTAssertEqual(state.totalCount, 0)
        XCTAssertFalse(state.isLoading)
    }

    @MainActor
    func testClearingPublicSearchResetsFilteredPageButPreservesScope() {
        let suite = "HomeSearchUsabilityTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let appState = AppState(settingsStore: SettingsStore(defaults: defaults))
        appState.communitySearchText = "  Swift  "
        let originalScope = appState.communityFeedScope
        appState.communityOffset = 20
        appState.communityTotalCount = 42
        appState.isLoadingCommunityQuestions = true
        appState.communityErrorMessage = "previous search failed"

        XCTAssertTrue(appState.clearCommunitySearch())
        XCTAssertEqual(appState.communitySearchText, "")
        XCTAssertEqual(appState.communityOffset, 0)
        XCTAssertEqual(appState.communityTotalCount, 0)
        XCTAssertFalse(appState.isLoadingCommunityQuestions)
        XCTAssertNil(appState.communityErrorMessage)
        XCTAssertEqual(appState.communityFeedScope, originalScope)
    }

    @MainActor
    func testClosingAnEmptySearchDoesNotDiscardTheExistingUnfilteredPage() {
        let suite = "HomeSearchUsabilityTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let appState = AppState(settingsStore: SettingsStore(defaults: defaults))
        appState.communitySearchText = "  "
        appState.communityOffset = 20
        appState.communityTotalCount = 42

        XCTAssertFalse(appState.clearCommunitySearch())
        XCTAssertEqual(appState.communitySearchText, "")
        XCTAssertEqual(appState.communityOffset, 20)
        XCTAssertEqual(appState.communityTotalCount, 42)
    }
}

final class PageAccessPolicyTests: XCTestCase {
    @MainActor
    func testConsentMarksAndQuestionPreparationContrastInBothAppearances() throws {
        let strings = AppStrings(language: .korean)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        for scheme in [ColorScheme.light, .dark] {
            let sample = VStack(alignment: .leading, spacing: 16) {
                HStack {
                    TermsSelectionMark(isChecked: true)
                    Text(strings.termsOfService)
                    TermsSelectionMark(isChecked: false)
                    Text(strings.marketingNotifications)
                }
                QuestionPreparationCard(title: strings.fetchingQuestion, detail: strings.fetchingQuestionDescription)
                QuestionPreparationCard(title: strings.fetchingQuestion)
            }
            .padding(16)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(scheme == .light ? Color.white : .black)
            .environment(\.colorScheme, scheme)

            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 360, height: 320)
            window.overrideUserInterfaceStyle = scheme == .light ? .light : .dark
            let host = UIHostingController(rootView: sample)
            host.safeAreaRegions = []
            window.rootViewController = host
            window.isHidden = false
            defer { window.isHidden = true }
            host.view.layoutIfNeeded()
            let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                XCTAssertTrue(window.drawHierarchy(in: window.bounds, afterScreenUpdates: true))
            }
            let attachment = XCTAttachment(image: image)
            attachment.name = scheme == .light ? "consent-and-preparation-light" : "consent-and-preparation-dark"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
    }


    @MainActor
    func testNotificationStudyListRouteUsesExistingHomeMyStudiesScreen() {
        let suiteName = "StudyMateiOSTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer {
            defaults.removePersistentDomain(forName: suiteName)
        }

        let appState = AppState(settingsStore: SettingsStore(defaults: defaults))

        XCTAssertTrue(appState.openRouteFromNotification(.studyList))

        XCTAssertEqual(appState.mobileVisibleTab, .home)
        XCTAssertEqual(appState.appRouteRequest?.route, .studyList)
        XCTAssertEqual(appState.appRouteRequest?.presentation, .direct)
        XCTAssertNil(appState.homeStudyRoute)
    }

    @MainActor
    func testNotificationHomeRouteDoesNotCreateNestedStudyListDestination() {
        let suiteName = "StudyMateiOSTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer {
            defaults.removePersistentDomain(forName: suiteName)
        }

        let appState = AppState(settingsStore: SettingsStore(defaults: defaults))

        XCTAssertTrue(appState.openRouteFromNotification(.home))

        XCTAssertEqual(appState.mobileVisibleTab, .home)
        XCTAssertNil(appState.appRouteRequest)
        XCTAssertNil(appState.homeStudyRoute)
    }

    func testAppLanguageResolvesSupportedPreferredLanguagesInOrder() {
        XCTAssertEqual(AppLanguage.preferred(from: ["ko-KR"]), .korean)
        XCTAssertEqual(AppLanguage.preferred(from: ["en-GB"]), .english)
        XCTAssertEqual(AppLanguage.preferred(from: ["ja-JP"]), .japanese)
        XCTAssertEqual(AppLanguage.preferred(from: ["fr-FR", "ja-JP"]), .japanese)
        XCTAssertEqual(AppLanguage.preferred(from: ["zh-Hans"]), .english)
    }

    func testFreshSettingsUseCurrentSystemLanguageBeforeFirstAppStateLaunch() {
        let suiteName = "StudyMateiOSTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer {
            defaults.removePersistentDomain(forName: suiteName)
        }

        let firstStore = SettingsStore(
            defaults: defaults,
            preferredAppLanguageProvider: { .japanese }
        )
        let initialSettings = firstStore.loadSettings()

        XCTAssertEqual(initialSettings.appLanguage, .japanese)
        XCTAssertEqual(initialSettings.language, .japanese)
        XCTAssertEqual(initialSettings.topic, StudySettings.fallbackTopicJapanese)
        XCTAssertFalse(firstStore.loadHasCompletedOnboarding())

        let relaunchedStore = SettingsStore(
            defaults: defaults,
            preferredAppLanguageProvider: { .english }
        )
        XCTAssertEqual(relaunchedStore.loadSettings().appLanguage, .english)
        XCTAssertFalse(relaunchedStore.loadHasCompletedOnboarding())
    }

    func testLegacyStoredSettingsCountAsCompletedOnboarding() {
        let suiteName = "StudyMateiOSTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer {
            defaults.removePersistentDomain(forName: suiteName)
        }

        let store = SettingsStore(defaults: defaults)
        store.saveSettings(.initial(for: .korean))

        XCTAssertTrue(store.loadHasCompletedOnboarding())
    }

    @MainActor
    func testFreshAppStateEntersHomeWithoutCreatingAnInitialStudy() {
        let suiteName = "StudyMateiOSTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer {
            defaults.removePersistentDomain(forName: suiteName)
        }

        let store = SettingsStore(
            defaults: defaults,
            preferredAppLanguageProvider: { .japanese }
        )
        let appState = AppState(settingsStore: store)

        XCTAssertTrue(appState.hasCompletedOnboarding)
        XCTAssertEqual(appState.settings.appLanguage, .japanese)
        XCTAssertTrue(appState.settings.studyCategories.isEmpty)
        XCTAssertEqual(appState.mobileVisibleTab, .home)
        XCTAssertTrue(store.loadHasCompletedOnboarding())
        XCTAssertEqual(store.loadSettings().appLanguage, .japanese)
        XCTAssertTrue(store.loadSettings().studyCategories.isEmpty)
    }

    func testSavedAppLanguageOverridesCurrentSystemPreference() {
        let suiteName = "StudyMateiOSTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer {
            defaults.removePersistentDomain(forName: suiteName)
        }

        let store = SettingsStore(
            defaults: defaults,
            preferredAppLanguageProvider: { .japanese }
        )
        store.saveSettings(.initial(for: .korean))

        let relaunchedStore = SettingsStore(
            defaults: defaults,
            preferredAppLanguageProvider: { .english }
        )
        XCTAssertEqual(relaunchedStore.loadSettings().appLanguage, .korean)
    }

    @MainActor
    func testViewIndependentLoadFinishesAfterCallingTaskIsCancelled() async {
        var didFinish = false

        let callingTask = Task { @MainActor in
            await AppActionRunner().runViewIndependent {
                try? await Task.sleep(nanoseconds: 20_000_000)
                didFinish = true
            }
        }

        await Task.yield()
        callingTask.cancel()
        await callingTask.value

        XCTAssertTrue(didFinish)
    }

    func testLoginGateUsesAuthoritativeSignedInState() {
        XCTAssertFalse(
            PageAccessPolicy.shouldShowLoginGate(
                for: .statistics,
                isSignedIn: true
            )
        )
        XCTAssertTrue(
            PageAccessPolicy.shouldShowLoginGate(
                for: .records,
                isSignedIn: false
            )
        )
    }

    func testGuestSettingsHideAccountBackedPreferences() {
        XCTAssertFalse(
            SettingsAccessPolicy.canEditAccountBackedPreferences(isSignedIn: false)
        )
        XCTAssertTrue(
            SettingsAccessPolicy.canEditAccountBackedPreferences(isSignedIn: true)
        )
    }

    func testCommunitySessionStateInvalidatesInFlightRequestAfterSignOut() {
        var session = CommunitySessionStateStore(isSignedIn: true)
        let requestSnapshot = session.generation

        XCTAssertTrue(session.isCurrent(requestSnapshot))

        session.signOut()

        XCTAssertFalse(session.isCurrent(requestSnapshot))
        XCTAssertFalse(session.isCurrent(session.generation))

        session.signIn()

        XCTAssertTrue(session.isCurrent(session.generation))
    }

    func testTermsAgreementBackendErrorRoutesToAgreementGate() throws {
        let payload = """
        {
          "error": {
            "errorCode": "TERMS_AGREEMENT_REQUIRED",
            "code": 302,
            "message": "Latest terms agreement is required.",
            "requestId": "request-1",
            "status": 403
          }
        }
        """
        let envelope = try JSONDecoder().decode(
            BackendAPIErrorResponse.self,
            from: Data(payload.utf8)
        )
        let error = RemotePushBackendError.httpStatus(403, payload, envelope.error)

        let resolution = AppErrorHandlingPolicy.resolve(error, fallback: "")

        XCTAssertTrue(resolution.requiresTermsAgreement)
        XCTAssertFalse(resolution.requiresLogin)
        XCTAssertNil(resolution.featureMessage)
    }

    func testTermsAgreementBackendErrorStillRoutesWhenOptionalPayloadCannotDecode() {
        let payload = """
        {
          "error": {
            "errorCode": "TERMS_AGREEMENT_REQUIRED",
            "requiredTerms": [{"unexpected": true}]
          }
        }
        """
        let error = RemotePushBackendError.httpStatus(403, payload, nil)

        let resolution = AppErrorHandlingPolicy.resolve(error, fallback: "")

        XCTAssertTrue(resolution.requiresTermsAgreement)
        XCTAssertFalse(resolution.requiresLogin)
        XCTAssertNil(resolution.featureMessage)
    }

    func testPendingQuestionConflictUsesDedicatedErrorCode() throws {
        let payload = """
        {
          "error": {
            "errorCode": "STUDY_PENDING_QUESTION_EXISTS",
            "code": 501,
            "message": "이 주제에 답변 대기 중인 질문이 있습니다.",
            "requestId": "request-pending",
            "status": 409
          }
        }
        """
        let envelope = try JSONDecoder().decode(
            BackendAPIErrorResponse.self,
            from: Data(payload.utf8)
        )
        let error = RemotePushBackendError.httpStatus(409, payload, envelope.error)

        let resolution = AppErrorHandlingPolicy.resolve(error, fallback: "")

        XCTAssertTrue(resolution.isPendingQuestionConflict)
    }

    func testLegacyValidationErrorStillRecognizesPendingQuestionConflict() throws {
        let payload = """
        {
          "error": {
            "errorCode": "VALIDATION_ERROR",
            "code": 500,
            "message": "요청 값이 올바르지 않습니다.",
            "debugDescription": "A pending question already exists for this study.",
            "requestId": "request-legacy",
            "status": 409
          }
        }
        """
        let envelope = try JSONDecoder().decode(
            BackendAPIErrorResponse.self,
            from: Data(payload.utf8)
        )
        let error = RemotePushBackendError.httpStatus(409, payload, envelope.error)

        let resolution = AppErrorHandlingPolicy.resolve(error, fallback: "")

        XCTAssertTrue(resolution.isPendingQuestionConflict)
    }
}

final class DeveloperAccessPolicyTests: XCTestCase {
    func testHiddenDeveloperUnlockIsLimitedToDebugAndTestFlight() {
        XCTAssertTrue(
            AppDistributionContext(
                isTestFlight: false,
                buildIdentifier: "1.1.0(80)",
                isDebugBuild: true
            ).allowsHiddenDeveloperUnlock
        )
        XCTAssertTrue(
            AppDistributionContext(
                isTestFlight: true,
                buildIdentifier: "1.1.0(80)",
                isDebugBuild: false
            ).allowsHiddenDeveloperUnlock
        )
        XCTAssertFalse(
            AppDistributionContext(
                isTestFlight: false,
                buildIdentifier: "1.1.0(80)",
                isDebugBuild: false
            ).allowsHiddenDeveloperUnlock
        )
    }

    func testFiveRapidVersionTapsUnlockAndExpiredWindowRestarts() {
        var tracker = RapidDeveloperUnlockTapTracker()
        let startedAt = Date(timeIntervalSince1970: 1_000)

        for offset in 0..<4 {
            XCTAssertFalse(
                tracker.registerTap(
                    at: startedAt.addingTimeInterval(Double(offset) * 0.25)
                )
            )
        }
        XCTAssertTrue(tracker.registerTap(at: startedAt.addingTimeInterval(1)))
        XCTAssertFalse(tracker.registerTap(at: startedAt.addingTimeInterval(4)))
        XCTAssertEqual(tracker.tapCount, 1)
    }

    func testDebugOverlayOffsetAccumulatesAndClampsToVisibleBounds() {
        XCTAssertEqual(
            DebugOverlayPositionPolicy.offsetAfterDrag(
                committed: CGSize(width: 12, height: 74),
                translation: CGSize(width: 500, height: -500),
                containerSize: CGSize(width: 390, height: 844),
                panelSize: CGSize(width: 300, height: 64),
                margin: 12
            ),
            CGSize(width: 78, height: 12)
        )
    }

    func testDebugOverlayMoveButtonCyclesBetweenVisibleCorners() {
        let container = CGSize(width: 390, height: 844)
        let panel = CGSize(width: 300, height: 64)
        let topLeft = CGSize(width: 12, height: 12)

        let topRight = DebugOverlayPositionPolicy.nextCornerOffset(
            current: topLeft,
            containerSize: container,
            panelSize: panel,
            margin: 12
        )
        let bottomRight = DebugOverlayPositionPolicy.nextCornerOffset(
            current: topRight,
            containerSize: container,
            panelSize: panel,
            margin: 12
        )

        XCTAssertEqual(topRight, CGSize(width: 78, height: 12))
        XCTAssertEqual(bottomRight, CGSize(width: 78, height: 768))
    }

    func testDebugOverlayCapturesTouchesOnlyInsideItsVisiblePanel() {
        let panelFrame = CGRect(x: 42, y: 100, width: 300, height: 64)

        XCTAssertTrue(
            DebugOverlayHitTestPolicy.captures(
                point: CGPoint(x: 100, y: 120),
                interactiveFrame: panelFrame
            )
        )
        XCTAssertFalse(
            DebugOverlayHitTestPolicy.captures(
                point: CGPoint(x: 20, y: 120),
                interactiveFrame: panelFrame
            )
        )
        XCTAssertFalse(
            DebugOverlayHitTestPolicy.captures(
                point: CGPoint(x: 100, y: 120),
                interactiveFrame: .null
            )
        )
    }

    @MainActor
    func testTestFlightStartsNewBuildWithDeveloperModeDisabled() {
        let suiteName = "StudyMateiOSTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer {
            defaults.removePersistentDomain(forName: suiteName)
        }

        let store = SettingsStore(defaults: defaults)
        store.saveDeveloperAccessUnlocked(true)
        store.saveIsDebuggingEnabled(true)
        store.saveDeveloperAccessBuildIdentifier("1.0.9(56)")
        let currentBuild = AppDistributionContext(
            isTestFlight: true,
            buildIdentifier: "1.1.0(57)",
            isDebugBuild: false
        )
        let appState = AppState(
            settingsStore: store,
            appDistributionContext: currentBuild
        )

        XCTAssertFalse(appState.canAccessDeveloperOptions)
        XCTAssertFalse(appState.canShowDebugPopup)
        XCTAssertFalse(appState.isAPIDebugPanelPresented)
        XCTAssertFalse(appState.isDebuggingEnabled)
        XCTAssertFalse(store.loadIsDeveloperAccessUnlocked())
        XCTAssertFalse(store.loadIsDebuggingEnabled())
        XCTAssertEqual(store.loadDeveloperAccessBuildIdentifier(), "1.1.0(57)")

        XCTAssertTrue(appState.unlockDeveloperAccessFromVersionGesture())
        store.saveIsDebuggingEnabled(true)
        let sameBuild = AppState(
            settingsStore: store,
            appDistributionContext: currentBuild
        )
        XCTAssertTrue(sameBuild.canAccessDeveloperOptions)
        XCTAssertTrue(sameBuild.canShowDebugPopup)
        XCTAssertTrue(sameBuild.isDebuggingEnabled)

        let nextBuild = AppState(
            settingsStore: store,
            appDistributionContext: AppDistributionContext(
                isTestFlight: true,
                buildIdentifier: "1.1.1(58)",
                isDebugBuild: false
            )
        )
        XCTAssertFalse(nextBuild.canAccessDeveloperOptions)
        XCTAssertFalse(nextBuild.canShowDebugPopup)
        XCTAssertFalse(nextBuild.isDebuggingEnabled)
        XCTAssertFalse(store.loadIsDeveloperAccessUnlocked())
        XCTAssertFalse(store.loadIsDebuggingEnabled())
        XCTAssertEqual(store.loadDeveloperAccessBuildIdentifier(), "1.1.1(58)")
    }

    @MainActor
    func testAppStoreBuildRejectsVersionGestureUnlock() {
        let suiteName = "StudyMateiOSTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer {
            defaults.removePersistentDomain(forName: suiteName)
        }

        let store = SettingsStore(defaults: defaults)
        let appState = AppState(
            settingsStore: store,
            appDistributionContext: AppDistributionContext(
                isTestFlight: false,
                buildIdentifier: "1.1.0(80)",
                isDebugBuild: false
            )
        )

        XCTAssertFalse(appState.unlockDeveloperAccessFromVersionGesture())
        XCTAssertFalse(appState.canAccessDeveloperOptions)
        XCTAssertFalse(store.loadIsDeveloperAccessUnlocked())
        XCTAssertNil(store.loadDeveloperAccessBuildIdentifier())
    }
}

final class NotificationStateStoreTests: XCTestCase {
    @MainActor
    func testFailedNotificationPagesPreserveRowsAndRetryModeWithoutAutomaticRetry() {
        let notification = BackendAppNotification(
            id: "kept", type: "QUESTION", title: "Question", body: "Saved notification",
            isRead: false, createdAt: Date(timeIntervalSince1970: 1)
        )
        var store = NotificationStateStore(notifications: [notification], unreadCount: 1, totalCount: 3)

        for reset in [false, true] {
            store.beginLoading()
            XCTAssertFalse(store.canLoadMore(current: notification))
            store.applyError("Please try again.")
            store.failLoading(reset: reset)
            store.finishLoading()

            XCTAssertEqual(store.notifications, [notification])
            XCTAssertEqual(store.unreadCount, 1)
            XCTAssertEqual(store.totalCount, 3)
            XCTAssertEqual(store.failedLoadReset, reset)
            XCTAssertFalse(store.canLoadMore(current: notification))
        }

        store.beginLoading()
        XCTAssertNil(store.errorMessage)
        XCTAssertNil(store.failedLoadReset)
        store.applyPage(
            BackendNotificationsPage(notifications: [notification], unreadCount: 1, totalCount: 3),
            reset: true
        )
        store.finishLoading()
        XCTAssertTrue(store.canLoadMore(current: notification))
        store.reset()
        XCTAssertTrue(store.notifications.isEmpty)
        XCTAssertNil(store.failedLoadReset)
        XCTAssertNil(store.errorMessage)
    }

    @MainActor
    func testMarkAllReadUpdatesEveryLoadedNotificationAndUnreadCount() {
        let readAt = Date(timeIntervalSince1970: 100)
        var store = NotificationStateStore(
            notifications: [
                BackendAppNotification(
                    id: "unread",
                    type: "QUESTION",
                    title: "새 질문",
                    body: "질문 본문",
                    isRead: false,
                    createdAt: Date(timeIntervalSince1970: 1)
                ),
                BackendAppNotification(
                    id: "already-read",
                    type: "QUESTION",
                    title: "읽은 질문",
                    body: "질문 본문",
                    isRead: true,
                    createdAt: Date(timeIntervalSince1970: 2),
                    readAt: Date(timeIntervalSince1970: 50)
                ),
            ],
            unreadCount: 1,
            totalCount: 2
        )

        store.markAllRead(at: readAt)

        XCTAssertEqual(store.unreadCount, 0)
        XCTAssertTrue(store.notifications.allSatisfy(\.isRead))
        XCTAssertEqual(store.notifications[0].readAt, readAt)
        XCTAssertEqual(store.notifications[1].readAt, Date(timeIntervalSince1970: 50))
    }
}

final class StudyRoomStateStoreTests: XCTestCase {
    @MainActor
    func testPendingStudyRecordIsSelectedPerTopicStudy() {
        let suiteName = "StudyMateiOSTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer {
            defaults.removePersistentDomain(forName: suiteName)
        }

        let store = SettingsStore(defaults: defaults)
        let swiftCategory = StudyCategory(id: "11", title: "Swift", difficulty: .level5)
        let kotlinCategory = StudyCategory(id: "12", title: "Kotlin", difficulty: .level6)
        store.saveSettings(
            StudySettings(
                topic: swiftCategory.title,
                difficulty: swiftCategory.difficulty,
                customPrompt: "",
                intervalMinutes: 30,
                studyCategories: [swiftCategory, kotlinCategory],
                selectedStudyCategoryID: swiftCategory.id
            )
        )
        store.replaceStudyRecords([
            StudyRecord(
                id: "swift-question",
                studyID: 11,
                question: QuestionItem(
                    question: "What is actor isolation?",
                    expectedAnswerHint: nil,
                    createdAt: Date(timeIntervalSince1970: 11)
                ),
                topic: swiftCategory.title,
                difficulty: swiftCategory.difficulty
            ),
            StudyRecord(
                id: "kotlin-question",
                studyID: 12,
                question: QuestionItem(
                    question: "What is structured concurrency?",
                    expectedAnswerHint: nil,
                    createdAt: Date(timeIntervalSince1970: 12)
                ),
                topic: kotlinCategory.title,
                difficulty: kotlinCategory.difficulty
            )
        ])
        let appState = AppState(settingsStore: store)

        XCTAssertEqual(appState.pendingStudyRecord(categoryID: swiftCategory.id)?.id, "swift-question")
        XCTAssertEqual(appState.pendingStudyRecord(categoryID: kotlinCategory.id)?.id, "kotlin-question")
    }

    func testBackendPendingQuestionCanBeClearedWithoutLocalRecordCacheEntry() {
        let record = StudyRecord(
            id: "record-42",
            question: QuestionItem(
                question: "What does SKIP LOCKED do?",
                expectedAnswerHint: nil,
                createdAt: Date(timeIntervalSince1970: 42)
            ),
            topic: "Database",
            difficulty: .intermediate
        )
        let room = BackendStudyRoom(
            id: 19,
            topic: "Database",
            difficultyLevel: 5,
            intervalMinutes: 30,
            enabled: true,
            notificationSound: nil,
            customPrompt: "",
            openAIModel: "gpt-5.4",
            maxHistoryCount: 100,
            nextDueAt: nil,
            lastSentAt: nil,
            lastError: nil,
            pendingQuestion: record,
            createdAt: Date(timeIntervalSince1970: 1),
            updatedAt: Date(timeIntervalSince1970: 1)
        )
        var state = StudyRoomStateStore()
        state.replace(with: [room])

        XCTAssertTrue(state.containsPendingQuestion(recordID: record.id))

        state.clearPendingQuestion(recordID: record.id)

        XCTAssertFalse(state.containsPendingQuestion(recordID: record.id))
        XCTAssertEqual(state.pendingQuestionCount, 0)
    }

    func testPendingQuestionCountUsesStudyIDWhenTopicsAreEqual() {
        let pendingRecord = StudyRecord(
            id: "record-11",
            studyID: 11,
            question: QuestionItem(
                question: "Root question",
                expectedAnswerHint: nil,
                createdAt: Date(timeIntervalSince1970: 11)
            ),
            topic: "Redis",
            difficulty: .intermediate
        )
        var state = StudyRoomStateStore()
        state.replace(with: [
            backendRoom(id: 11, topic: "Redis", pendingQuestion: pendingRecord),
            backendRoom(id: 12, topic: "Redis", pendingQuestion: nil)
        ])

        XCTAssertEqual(
            state.pendingQuestionCount(for: StudyCategory(id: "11", title: "Redis")),
            1
        )
        XCTAssertEqual(
            state.pendingQuestionCount(for: StudyCategory(id: "12", title: "Redis")),
            0
        )
    }

    func testExplicitMissingNumericStudyIDDoesNotFallBackToSelectedRoot() {
        let root = StudyCategory(id: "11", title: "Redis")
        let settings = StudySettings(
            topic: root.title,
            difficulty: .level5,
            customPrompt: "",
            intervalMinutes: 30,
            studyCategories: [root],
            selectedStudyCategoryID: root.id
        )
        var state = StudyRoomStateStore()
        state.replace(with: [
            backendRoom(id: 11, topic: root.title, pendingQuestion: nil)
        ])

        XCTAssertNil(
            state.room(categoryID: "999", settings: settings),
            "An explicit missing child ID must not silently resolve to the selected root study."
        )
        XCTAssertEqual(
            state.room(categoryID: nil, settings: settings)?.id,
            11,
            "The selected-root fallback remains valid only when no explicit study ID was requested."
        )
    }

    func testIncomingRecordOnlyUpdatesItsStudyID() {
        let record = StudyRecord(
            id: "record-12",
            studyID: 12,
            question: QuestionItem(
                question: "Child question",
                expectedAnswerHint: nil,
                createdAt: Date(timeIntervalSince1970: 12)
            ),
            topic: "Redis",
            difficulty: .intermediate
        )
        var state = StudyRoomStateStore()
        state.replace(with: [
            backendRoom(id: 11, topic: "Redis", pendingQuestion: nil),
            backendRoom(id: 12, topic: "Redis", pendingQuestion: nil)
        ])

        XCTAssertTrue(state.applyIncomingRecord(record))
        XCTAssertNil(state.rooms.first(where: { $0.id == 11 })?.pendingQuestion)
        XCTAssertEqual(state.rooms.first(where: { $0.id == 12 })?.pendingQuestion?.id, record.id)
    }

    @MainActor
    func testPendingLimitDoesNotFallBackFromRootToChildStudy() {
        let suiteName = "StudyMateiOSTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer {
            defaults.removePersistentDomain(forName: suiteName)
        }

        let store = SettingsStore(defaults: defaults)
        let root = StudyCategory(id: "11", title: "Redis", difficulty: .level5)
        let child = StudyCategory(id: "12", title: "Redis Streams", difficulty: .level5)
        store.saveSettings(
            StudySettings(
                topic: child.title,
                difficulty: root.difficulty,
                customPrompt: "",
                intervalMinutes: 30,
                studyCategories: [root, child],
                selectedStudyCategoryID: root.id
            )
        )
        store.replaceStudyRecords([
            StudyRecord(
                id: "root-question",
                studyID: 11,
                question: QuestionItem(
                    question: "Root question",
                    expectedAnswerHint: nil,
                    createdAt: Date(timeIntervalSince1970: 11)
                ),
                topic: root.title,
                difficulty: root.difficulty
            )
        ])
        let appState = AppState(settingsStore: store)

        XCTAssertTrue(appState.hasReachedPendingQuestionLimit(categoryID: root.id))
        XCTAssertFalse(appState.hasReachedPendingQuestionLimit(categoryID: child.id))
        XCTAssertNil(appState.pendingStudyRecord(categoryID: child.id))
    }

    private func backendRoom(
        id: Int,
        topic: String,
        pendingQuestion: StudyRecord?
    ) -> BackendStudyRoom {
        BackendStudyRoom(
            id: id,
            topic: topic,
            difficultyLevel: 5,
            intervalMinutes: 30,
            enabled: true,
            notificationSound: nil,
            customPrompt: "",
            openAIModel: "gpt-5.4",
            maxHistoryCount: 100,
            nextDueAt: nil,
            lastSentAt: nil,
            lastError: nil,
            pendingQuestion: pendingQuestion,
            createdAt: Date(timeIntervalSince1970: 1),
            updatedAt: Date(timeIntervalSince1970: 1)
        )
    }
}

final class StudyTreeViewportPersistenceTests: XCTestCase {
    func testViewportPersistsPerRootStudyAndSanitizesValues() {
        let suiteName = "StudyMateiOSTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer {
            defaults.removePersistentDomain(forName: suiteName)
        }

        let store = SettingsStore(defaults: defaults)
        XCTAssertFalse(store.hasStudyTreeViewport(rootStudyID: 7))
        store.saveStudyTreeViewport(
            StudyTreeViewportState(
                zoomScale: 1.45,
                contentOffsetX: 180,
                contentOffsetY: 96,
                canvasAlignmentX: 24,
                canvasAlignmentY: 80
            ),
            rootStudyID: 7
        )
        XCTAssertTrue(store.hasStudyTreeViewport(rootStudyID: 7))

        XCTAssertEqual(
            store.loadStudyTreeViewport(rootStudyID: 7),
            StudyTreeViewportState(
                zoomScale: 1.45,
                contentOffsetX: 180,
                contentOffsetY: 96,
                canvasAlignmentX: 24,
                canvasAlignmentY: 80
            )
        )
        XCTAssertEqual(store.loadStudyTreeViewport(rootStudyID: 8), .default)

        store.saveStudyTreeViewport(
            StudyTreeViewportState(
                zoomScale: 4,
                contentOffsetX: -20,
                contentOffsetY: .infinity,
                canvasAlignmentX: -.infinity,
                canvasAlignmentY: .infinity
            ),
            rootStudyID: 9
        )
        XCTAssertEqual(
            store.loadStudyTreeViewport(rootStudyID: 9),
            StudyTreeViewportState(
                zoomScale: 1.8,
                contentOffsetX: 0,
                contentOffsetY: 0,
                canvasAlignmentX: 0,
                canvasAlignmentY: 0
            )
        )
    }
}

final class StudyTreeLayoutPolicyTests: XCTestCase {
    func testTopicCreationStopsAtFourDescendantLevelsAndKeepsUnknownOrCyclicAncestryClosed() {
        let parents = [2: 1, 3: 2, 4: 3, 5: 4, 6: 5]
        let ids = Set(1...6)
        for id in 1...4 { XCTAssertTrue(StudyTopicDepthPolicy.canAddChild(studyID: id, parents: parents, knownIDs: ids)) }
        for id in 5...6 { XCTAssertFalse(StudyTopicDepthPolicy.canAddChild(studyID: id, parents: parents, knownIDs: ids)) }
        XCTAssertFalse(StudyTopicDepthPolicy.canAddChild(studyID: 10, parents: [:], knownIDs: ids))
        XCTAssertFalse(StudyTopicDepthPolicy.canAddChild(studyID: 1, parents: [1: 2, 2: 1], knownIDs: ids))
        XCTAssertFalse(StudyTopicDepthPolicy.canAddChild(studyID: 1, parents: [1: 10], knownIDs: ids))
    }

    func testNodeLevelProgressUsesClampedTenPointScale() {
        XCTAssertEqual(StudyTreeNodeStylePolicy.levelFillFraction(1), 0.1)
        XCTAssertEqual(StudyTreeNodeStylePolicy.levelFillFraction(5), 0.5)
        XCTAssertEqual(StudyTreeNodeStylePolicy.levelFillFraction(10), 1)
        XCTAssertEqual(StudyTreeNodeStylePolicy.levelText(0), "1/10")
        XCTAssertEqual(StudyTreeNodeStylePolicy.levelText(3), "3/10")
        XCTAssertEqual(StudyTreeNodeStylePolicy.levelText(11), "10/10")
    }

    func testCanvasExpandsToIncludeMovedNodesAndRecoversInvalidValues() {
        let baseCenters = [7: CGPoint(x: 100, y: 100)]

        XCTAssertEqual(
            StudyTreeCanvasPolicy.expandedLayout(
                baseCenters: baseCenters,
                nodeOffsets: [7: CGSize(width: 1_000, height: -1_000)],
                baseCanvasSize: CGSize(width: 320, height: 320),
                nodeSize: CGSize(width: 112, height: 112)
            ),
            StudyTreeCanvasLayout(
                size: CGSize(width: 1_164, height: 1_284),
                translation: CGSize(width: 0, height: 964)
            )
        )
        XCTAssertEqual(
            StudyTreeCanvasPolicy.expandedLayout(
                baseCenters: baseCenters,
                nodeOffsets: [7: CGSize(width: 100_000, height: 100_000)],
                baseCanvasSize: CGSize(width: 320, height: 320),
                nodeSize: CGSize(width: 112, height: 112)
            ),
            StudyTreeCanvasLayout(
                size: CGSize(width: 100_164, height: 100_164),
                translation: .zero
            )
        )
        XCTAssertEqual(
            StudyTreeCanvasPolicy.sanitizedOffset(
                CGSize(width: CGFloat.infinity, height: CGFloat.nan)
            ),
            .zero
        )
    }

    func testInitialFitStopsAsSoonAsTheUserMovesTheTree() {
        let viewportSize = CGSize(width: 390, height: 700)

        XCTAssertTrue(
            StudyTreeViewportPolicy.shouldApplyInitialFit(
                isRequested: true,
                hasApplied: false,
                hasUserInteracted: false,
                hasFinishedRefresh: true,
                viewportSize: viewportSize
            )
        )
        XCTAssertFalse(
            StudyTreeViewportPolicy.shouldApplyInitialFit(
                isRequested: true,
                hasApplied: false,
                hasUserInteracted: true,
                hasFinishedRefresh: true,
                viewportSize: viewportSize
            )
        )
    }

    func testScrollOffsetPreservesSafeAreaInsetAtLogicalOrigin() {
        let leadingInset = CGSize(width: 0, height: 116)

        XCTAssertEqual(
            StudyTreeViewportPolicy.normalizedContentOffset(
                rawContentOffset: CGPoint(x: 0, y: -116),
                leadingInset: leadingInset
            ),
            .zero
        )
        XCTAssertEqual(
            StudyTreeViewportPolicy.rawContentOffset(
                normalizedContentOffset: .zero,
                leadingInset: leadingInset
            ),
            CGPoint(x: 0, y: -116)
        )
        XCTAssertEqual(
            StudyTreeViewportPolicy.maximumNormalizedContentOffset(
                contentSize: CGSize(width: 390, height: 800),
                viewportSize: CGSize(width: 390, height: 700),
                totalInset: CGSize(width: 0, height: 116)
            ),
            CGPoint(x: 0, y: 216)
        )
    }

    func testNewNodesMoveAsideFromExistingNodesAtTheSameLevel() {
        let baseCenters = [
            1: CGPoint(x: 100, y: 100),
            2: CGPoint(x: 254, y: 100),
            3: CGPoint(x: 408, y: 100),
            4: CGPoint(x: 408, y: 286)
        ]
        let offsets = StudyTreeCanvasPolicy.offsetsPlacingNewNodesWithoutSameLevelOverlap(
            newRoomIDs: [3, 4],
            baseCenters: baseCenters,
            nodeOffsets: [1: CGSize(width: 308, height: 0)],
            nodeSize: CGSize(width: 112, height: 112)
        )

        XCTAssertEqual(offsets[3], CGSize(width: 128, height: 0))
        XCTAssertEqual(offsets[4], .zero)
        XCTAssertEqual(offsets[1], CGSize(width: 308, height: 0))
    }

    func testTreeEdgesPointFromParentTowardChild() throws {
        let geometry = try XCTUnwrap(
            StudyTreeEdgePolicy.directionalGeometry(
                parent: CGPoint(x: 100, y: 100),
                child: CGPoint(x: 100, y: 286),
                nodeRadius: 60
            )
        )

        XCTAssertEqual(geometry.start, CGPoint(x: 100, y: 160))
        XCTAssertEqual(geometry.end, CGPoint(x: 100, y: 226))
        XCTAssertEqual(geometry.arrowLeft, CGPoint(x: 95, y: 216))
        XCTAssertEqual(geometry.arrowRight, CGPoint(x: 105, y: 216))
    }

    func testStudySubtreeDeletesChildrenBeforeTheirParent() {
        let parentByRoomID = [
            2: 1,
            3: 2,
            4: 1,
            9: 8
        ]
        let subtree = StudyTreeDeletionPolicy.subtreeIDs(
            rootIDs: [1],
            parentByRoomID: parentByRoomID
        )

        XCTAssertEqual(subtree, [1, 2, 3, 4])
        XCTAssertEqual(
            StudyTreeDeletionPolicy.childFirstDeletionOrder(
                studyIDs: subtree,
                parentByRoomID: parentByRoomID
            ),
            [3, 2, 4, 1]
        )
    }

    func testInitialZoomFitsEntireCanvasWithoutEnlargingSmallTrees() {
        XCTAssertEqual(
            StudyTreeViewportPolicy.fittedZoomScale(
                canvasSize: CGSize(width: 1_000, height: 500),
                viewportSize: CGSize(width: 400, height: 300),
                padding: 20
            ),
            0.36,
            accuracy: 0.0001
        )
        XCTAssertEqual(
            StudyTreeViewportPolicy.fittedZoomScale(
                canvasSize: CGSize(width: 200, height: 200),
                viewportSize: CGSize(width: 400, height: 500)
            ),
            1
        )
    }

    func testZoomKeepsGestureAnchorStationary() {
        XCTAssertEqual(
            StudyTreeViewportPolicy.contentOffsetPreservingAnchor(
                startOffset: CGPoint(x: 100, y: 50),
                anchor: CGPoint(x: 200, y: 300),
                canvasSize: CGSize(width: 1_000, height: 800),
                viewportSize: CGSize(width: 400, height: 600),
                startAlignmentInset: .zero,
                targetAlignmentInset: .zero,
                startScale: 1,
                targetScale: 2
            ),
            CGPoint(x: 400, y: 400)
        )
        XCTAssertEqual(
            StudyTreeViewportPolicy.contentOffsetPreservingAnchor(
                startOffset: .zero,
                anchor: CGPoint(x: 200, y: 300),
                canvasSize: CGSize(width: 1_000, height: 1_000),
                viewportSize: CGSize(width: 400, height: 600),
                startAlignmentInset: .zero,
                targetAlignmentInset: .zero,
                startScale: 1,
                targetScale: 0.5
            ),
            .zero
        )
    }

    func testZoomCrossingViewportBoundaryKeepsCenteredCanvasStable() {
        let canvasSize = CGSize(width: 200, height: 200)
        let viewportSize = CGSize(width: 400, height: 600)
        let viewportCenter = CGPoint(x: 200, y: 300)
        let centeredInset = StudyTreeViewportPolicy.centeredCanvasAlignmentInset(
            canvasSize: canvasSize,
            viewportSize: viewportSize,
            zoomScale: 1
        )

        let zoomedInOffset = StudyTreeViewportPolicy.contentOffsetPreservingAnchor(
            startOffset: .zero,
            anchor: viewportCenter,
            canvasSize: canvasSize,
            viewportSize: viewportSize,
            startAlignmentInset: centeredInset,
            targetAlignmentInset: .zero,
            startScale: 1,
            targetScale: 3
        )
        XCTAssertEqual(zoomedInOffset, CGPoint(x: 100, y: 0))

        XCTAssertEqual(
            StudyTreeViewportPolicy.contentOffsetPreservingAnchor(
                startOffset: zoomedInOffset,
                anchor: viewportCenter,
                canvasSize: canvasSize,
                viewportSize: viewportSize,
                startAlignmentInset: .zero,
                targetAlignmentInset: centeredInset,
                startScale: 3,
                targetScale: 1
            ),
            .zero
        )
    }

    func testFiveHundredDragUpdatesNeverTeleportTheTree() {
        let baseCenters = [
            1: CGPoint(x: 100, y: 100),
            2: CGPoint(x: 260, y: 100)
        ]
        let baseCanvasSize = CGSize(width: 320, height: 320)
        let nodeSize = CGSize(width: 112, height: 112)
        let zoomScale: CGFloat = 0.75
        let fixedAlignmentInset = CGSize(width: 35, height: 90)
        let startViewportOffset = CGPoint(x: 40, y: 30)
        let startLayout = StudyTreeCanvasPolicy.expandedLayout(
            baseCenters: baseCenters,
            nodeOffsets: [:],
            baseCanvasSize: baseCanvasSize,
            nodeSize: nodeSize
        )
        let stationaryNodeStart = CGPoint(
            x: (baseCenters[2]!.x + startLayout.translation.width) * zoomScale
                + fixedAlignmentInset.width
                - startViewportOffset.x,
            y: (baseCenters[2]!.y + startLayout.translation.height) * zoomScale
                + fixedAlignmentInset.height
                - startViewportOffset.y
        )
        let draggedNodeStart = CGPoint(
            x: (baseCenters[1]!.x + startLayout.translation.width) * zoomScale
                + fixedAlignmentInset.width
                - startViewportOffset.x,
            y: (baseCenters[1]!.y + startLayout.translation.height) * zoomScale
                + fixedAlignmentInset.height
                - startViewportOffset.y
        )

        for step in 0...500 {
            let progress = CGFloat(step) / 500
            let triangularProgress = progress <= 0.5
                ? progress * 2
                : (1 - progress) * 2
            let draggedOffset = CGSize(
                width: -1_200 * triangularProgress,
                height: -800 * triangularProgress
            )
            let layout = StudyTreeCanvasPolicy.expandedLayout(
                baseCenters: baseCenters,
                nodeOffsets: [1: draggedOffset],
                baseCanvasSize: baseCanvasSize,
                nodeSize: nodeSize
            )
            let compensation =
                StudyTreeViewportPolicy.compensationPreservingCanvasTranslation(
                    startOffset: startViewportOffset,
                    startAlignmentInset: fixedAlignmentInset,
                    startCanvasTranslation: startLayout.translation,
                    targetCanvasTranslation: layout.translation,
                    zoomScale: zoomScale
                )
            let viewportOffset = compensation.viewportOffset
            let alignmentInset = compensation.alignmentInset
            let stationaryNode = CGPoint(
                x: (baseCenters[2]!.x + layout.translation.width) * zoomScale
                    + alignmentInset.width
                    - viewportOffset.x,
                y: (baseCenters[2]!.y + layout.translation.height) * zoomScale
                    + alignmentInset.height
                    - viewportOffset.y
            )
            let draggedNode = CGPoint(
                x: (
                    baseCenters[1]!.x
                        + draggedOffset.width
                        + layout.translation.width
                ) * zoomScale
                    + alignmentInset.width
                    - viewportOffset.x,
                y: (
                    baseCenters[1]!.y
                        + draggedOffset.height
                        + layout.translation.height
                ) * zoomScale
                    + alignmentInset.height
                    - viewportOffset.y
            )

            XCTAssertEqual(stationaryNode.x, stationaryNodeStart.x, accuracy: 0.0001)
            XCTAssertEqual(stationaryNode.y, stationaryNodeStart.y, accuracy: 0.0001)
            XCTAssertEqual(
                draggedNode.x,
                draggedNodeStart.x + draggedOffset.width * zoomScale,
                accuracy: 0.0001
            )
            XCTAssertEqual(
                draggedNode.y,
                draggedNodeStart.y + draggedOffset.height * zoomScale,
                accuracy: 0.0001
            )
        }
    }

    func testFiveHundredInwardDragUpdatesNeverTeleportTheTree() {
        let baseCenters = [
            1: CGPoint(x: 100, y: 100),
            2: CGPoint(x: 260, y: 100)
        ]
        let initialDraggedOffset = CGSize(width: -1_200, height: -800)
        let baseCanvasSize = CGSize(width: 320, height: 320)
        let nodeSize = CGSize(width: 112, height: 112)
        let zoomScale: CGFloat = 0.75
        let startAlignmentInset = CGSize(width: 35, height: 90)
        let startViewportOffset = CGPoint.zero
        let startLayout = StudyTreeCanvasPolicy.expandedLayout(
            baseCenters: baseCenters,
            nodeOffsets: [1: initialDraggedOffset],
            baseCanvasSize: baseCanvasSize,
            nodeSize: nodeSize
        )
        let stationaryNodeStart = CGPoint(
            x: (baseCenters[2]!.x + startLayout.translation.width) * zoomScale
                + startAlignmentInset.width,
            y: (baseCenters[2]!.y + startLayout.translation.height) * zoomScale
                + startAlignmentInset.height
        )
        let draggedNodeStart = CGPoint(
            x: (
                baseCenters[1]!.x
                    + initialDraggedOffset.width
                    + startLayout.translation.width
            ) * zoomScale
                + startAlignmentInset.width,
            y: (
                baseCenters[1]!.y
                    + initialDraggedOffset.height
                    + startLayout.translation.height
            ) * zoomScale
                + startAlignmentInset.height
        )

        for step in 0...500 {
            let progress = CGFloat(step) / 500
            let draggedOffset = CGSize(
                width: initialDraggedOffset.width * (1 - progress),
                height: initialDraggedOffset.height * (1 - progress)
            )
            let layout = StudyTreeCanvasPolicy.expandedLayout(
                baseCenters: baseCenters,
                nodeOffsets: [1: draggedOffset],
                baseCanvasSize: baseCanvasSize,
                nodeSize: nodeSize
            )
            let compensation =
                StudyTreeViewportPolicy.compensationPreservingCanvasTranslation(
                    startOffset: startViewportOffset,
                    startAlignmentInset: startAlignmentInset,
                    startCanvasTranslation: startLayout.translation,
                    targetCanvasTranslation: layout.translation,
                    zoomScale: zoomScale
                )
            let stationaryNode = CGPoint(
                x: (baseCenters[2]!.x + layout.translation.width) * zoomScale
                    + compensation.alignmentInset.width
                    - compensation.viewportOffset.x,
                y: (baseCenters[2]!.y + layout.translation.height) * zoomScale
                    + compensation.alignmentInset.height
                    - compensation.viewportOffset.y
            )
            let draggedNode = CGPoint(
                x: (
                    baseCenters[1]!.x
                        + draggedOffset.width
                        + layout.translation.width
                ) * zoomScale
                    + compensation.alignmentInset.width
                    - compensation.viewportOffset.x,
                y: (
                    baseCenters[1]!.y
                        + draggedOffset.height
                        + layout.translation.height
                ) * zoomScale
                    + compensation.alignmentInset.height
                    - compensation.viewportOffset.y
            )

            XCTAssertEqual(stationaryNode.x, stationaryNodeStart.x, accuracy: 0.0001)
            XCTAssertEqual(stationaryNode.y, stationaryNodeStart.y, accuracy: 0.0001)
            XCTAssertEqual(
                draggedNode.x,
                draggedNodeStart.x
                    + (draggedOffset.width - initialDraggedOffset.width) * zoomScale,
                accuracy: 0.0001
            )
            XCTAssertEqual(
                draggedNode.y,
                draggedNodeStart.y
                    + (draggedOffset.height - initialDraggedOffset.height) * zoomScale,
                accuracy: 0.0001
            )
        }
    }
}

final class StudyOutlinePolicyTests: XCTestCase {
    func testTopicPreviewIsBoundedForLongTrees() {
        XCTAssertEqual(StudyOutlinePolicy.visibleCount(totalTopicCount: 0), 0)
        XCTAssertEqual(StudyOutlinePolicy.visibleCount(totalTopicCount: 2), 2)
        XCTAssertEqual(StudyOutlinePolicy.visibleCount(totalTopicCount: 12), 5)
        XCTAssertEqual(StudyOutlinePolicy.remainingCount(totalTopicCount: 2), 0)
        XCTAssertEqual(StudyOutlinePolicy.remainingCount(totalTopicCount: 12), 7)
    }

    func testAncestorPathSupportsDeepTreesWithoutGrowingIndentation() {
        let parentByID = [
            2: 1,
            3: 2,
            4: 3,
            5: 4,
            6: 5,
            7: 6
        ]

        XCTAssertEqual(
            StudyOutlinePolicy.ancestorPath(
                rootID: 1,
                targetID: 7,
                parentByID: parentByID
            ),
            [1, 2, 3, 4, 5, 6, 7]
        )
        XCTAssertEqual(
            StudyOutlinePolicy.ancestorPath(
                rootID: 1,
                targetID: 99,
                parentByID: parentByID
            ),
            [1]
        )
    }
}

final class RecordsPaginationTests: XCTestCase {
    @MainActor
    func testDestructiveClearShowsLoadedEmptyStateWhileIdentityClearReturnsToInitialState() {
        let record = recoveryTestRecord(id: "deleted")
        var state = RecordsStateStore(records: [record])
        state.applyPage(BackendRecordsPage(records: [record], totalCount: 3, limit: 30, offset: 0), reset: true)
        state.failPageLoad(reset: false)

        state.clear(loaded: true)

        XCTAssertTrue(state.records.isEmpty)
        XCTAssertTrue(state.hasLoadedPage)
        XCTAssertFalse(state.isLoadingPage)
        XCTAssertNil(state.failedPageReset)
        XCTAssertEqual(state.totalCount, 0)
        XCTAssertEqual(state.loadedBackendCount, 0)
        XCTAssertFalse(state.canLoadMore)

        state.clear()
        XCTAssertFalse(state.hasLoadedPage)
        XCTAssertFalse(state.isLoadingPage)
        XCTAssertNil(state.failedPageReset)
    }

    @MainActor
    func testInitialRecordFailureIsDistinctFromSuccessfullyLoadedEmptyPage() {
        var state = RecordsStateStore()
        XCTAssertFalse(state.hasLoadedPage)
        XCTAssertTrue(state.beginPageLoad())
        state.failPageLoad(reset: true)
        state.finishPageLoad()
        XCTAssertFalse(state.hasLoadedPage)
        XCTAssertEqual(state.failedPageReset, true)
        XCTAssertFalse(state.isLoadingPage)

        XCTAssertTrue(state.beginPageLoad())
        XCTAssertNil(state.failedPageReset)
        state.applyPage(BackendRecordsPage(records: [], totalCount: 0, limit: 30, offset: 0), reset: true)
        state.finishPageLoad()
        XCTAssertTrue(state.hasLoadedPage)
        XCTAssertFalse(state.canLoadMore)
        state.clear()
        XCTAssertFalse(state.hasLoadedPage)
        XCTAssertNil(state.failedPageReset)
    }

    @MainActor
    func testFailedRecordPagePreservesLoadedRowsAndOffsetUntilRetrySucceeds() {
        let record = recoveryTestRecord(id: "kept")
        var state = RecordsStateStore(records: [record])
        state.applyPage(BackendRecordsPage(records: [record], totalCount: 3, limit: 30, offset: 0), reset: true)

        XCTAssertTrue(state.beginPageLoad())
        state.failPageLoad(reset: false)
        state.finishPageLoad()
        XCTAssertEqual(state.records, [record])
        XCTAssertEqual(state.loadedBackendCount, 1)
        XCTAssertEqual(state.totalCount, 3)
        XCTAssertEqual(state.failedPageReset, false)

        XCTAssertTrue(state.beginPageLoad())
        state.applyPage(
            BackendRecordsPage(records: [recoveryTestRecord(id: "next")], totalCount: 3, limit: 30, offset: 1),
            reset: false
        )
        state.finishPageLoad()
        XCTAssertEqual(state.loadedBackendCount, 2)
        XCTAssertNil(state.failedPageReset)
        XCTAssertTrue(state.canLoadMore)
    }

    @MainActor
    func testSearchFailurePreservesRowsAndOffsetForAppendAndRefresh() throws {
        var state = SearchStateStore()
        let record = recoveryTestRecord(id: "search-kept")
        let first = try XCTUnwrap(state.beginRecordPage(query: "Swift", reset: true))
        state.applyRecordPage(
            BackendRecordsPage(records: [record], totalCount: 3, limit: 30, offset: 0),
            query: "Swift", reset: true, requestID: first
        )
        state.finishRecordPage(query: "Swift", requestID: first)

        for reset in [false, true] {
            let request = try XCTUnwrap(state.beginRecordPage(query: "Swift", reset: reset))
            XCTAssertEqual(state.recordResults, [record])
            state.failRecordPage(query: "Swift", reset: reset, requestID: request)
            state.finishRecordPage(query: "Swift", requestID: request)
            XCTAssertEqual(state.failedRecordPageReset, reset)
            XCTAssertEqual(state.recordResults, [record])
            XCTAssertEqual(state.recordLoadedCount, 1)
            XCTAssertEqual(state.recordTotalCount, 3)
            XCTAssertFalse(state.isLoadingRecordPage)
        }

        let retry = try XCTUnwrap(state.beginRecordPage(query: "Swift", reset: true))
        state.applyRecordPage(
            BackendRecordsPage(records: [], totalCount: 0, limit: 30, offset: 0),
            query: "Swift", reset: true, requestID: retry
        )
        state.finishRecordPage(query: "Swift", requestID: retry)
        XCTAssertEqual(state.recordResults, [])
        XCTAssertNil(state.failedRecordPageReset)
        XCTAssertFalse(state.canLoadMoreRecordResults)
    }

    @MainActor
    func testStaleSearchFailureCannotReplaceNewQueryOrSurviveClear() throws {
        var state = SearchStateStore()
        let old = try XCTUnwrap(state.beginRecordPage(query: "old", reset: true))
        let current = try XCTUnwrap(state.beginRecordPage(query: "new", reset: true))
        state.failRecordPage(query: "old", reset: true, requestID: old)
        state.finishRecordPage(query: "old", requestID: old)
        XCTAssertEqual(state.recordQuery, "new")
        XCTAssertTrue(state.isLoadingRecordPage)
        XCTAssertNil(state.failedRecordPageReset)

        state.failRecordPage(query: "new", reset: true, requestID: current)
        state.finishRecordPage(query: "new", requestID: current)
        XCTAssertEqual(state.failedRecordPageReset, true)
        state.clearRecordResults()
        state.failRecordPage(query: "new", reset: true, requestID: current)
        XCTAssertNil(state.recordResults)
        XCTAssertNil(state.failedRecordPageReset)
        XCTAssertFalse(state.isLoadingRecordPage)
    }

    private func recoveryTestRecord(id: String) -> StudyRecord {
        StudyRecord(
            id: id,
            question: QuestionItem(question: "Saved question", expectedAnswerHint: nil, createdAt: Date(timeIntervalSince1970: 1)),
            topic: "Swift",
            difficulty: .level5
        )
    }

    func testStudyRecordsAreNotTrimmedByLegacyHistoryPreference() {
        let suiteName = "StudyMateiOSTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        let databaseURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("StudyMateiOSTests-\(UUID().uuidString).sqlite")
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: databaseURL)
        }

        let store = SettingsStore(defaults: defaults, recordDatabaseURL: databaseURL)
        let settings = StudySettings(
            topic: "운영체제",
            difficulty: .intermediate,
            customPrompt: "짧게",
            intervalMinutes: 15,
            maxHistoryCount: 10
        )

        store.saveSettings(settings)
        for index in 1...12 {
            store.appendStudyRecord(
                question: QuestionItem(
                    question: "Question \(index)",
                    expectedAnswerHint: nil,
                    createdAt: Date()
                ),
                settings: settings
            )
        }

        let records = store.loadStudyRecords()

        XCTAssertEqual(records.count, 12)
        XCTAssertEqual(records.first?.question.question, "Question 1")
    }

    @MainActor
    func testRecordsStateTracksBackendPagesWithoutTreatingPageSizeAsRetention() {
        var state = RecordsStateStore()
        let firstRecords = (1...30).map { index in
            StudyRecord(
                id: "\(index)",
                question: QuestionItem(
                    question: "Question \(index)",
                    expectedAnswerHint: nil,
                    createdAt: Date()
                ),
                gradingResult: GradingResult(
                    score: 80,
                    isCorrect: true,
                    feedback: "좋아요.",
                    explanation: "핵심을 설명했습니다."
                ),
                topic: "Swift",
                difficulty: .level5
            )
        }
        let firstPage = BackendRecordsPage(
            records: firstRecords,
            totalCount: 75,
            limit: 30,
            offset: 0
        )

        XCTAssertTrue(state.beginPageLoad())
        state.applyPage(firstPage, reset: true)
        state.finishPageLoad()

        XCTAssertEqual(state.totalCount, 75)
        XCTAssertEqual(state.loadedBackendCount, 30)
        XCTAssertTrue(state.canLoadMore)

        let finalPage = BackendRecordsPage(
            records: Array(firstRecords.prefix(15)),
            totalCount: 75,
            limit: 30,
            offset: 60
        )
        XCTAssertTrue(state.beginPageLoad())
        state.applyPage(finalPage, reset: false)
        state.finishPageLoad()

        XCTAssertEqual(state.loadedBackendCount, 75)
        XCTAssertFalse(state.canLoadMore)

        state.removeLoadedBackendRecord(firstRecords[0])

        XCTAssertEqual(state.totalCount, 74)
        XCTAssertEqual(state.loadedBackendCount, 74)
    }

    @MainActor
    func testDeletingLoadedSearchResultUpdatesSearchPagination() throws {
        var state = SearchStateStore()
        let record = StudyRecord(
            id: "42",
            question: QuestionItem(
                question: "검색 결과",
                expectedAnswerHint: nil,
                createdAt: Date()
            ),
            topic: "Swift",
            difficulty: .level5
        )
        let requestID = try XCTUnwrap(state.beginRecordPage(query: "Swift", reset: true))
        state.applyRecordPage(
            BackendRecordsPage(records: [record], totalCount: 4, limit: 30, offset: 0),
            query: "Swift",
            reset: true,
            requestID: requestID
        )
        state.finishRecordPage(query: "Swift", requestID: requestID)

        state.removeRecordResult(id: record.id)

        XCTAssertTrue(state.recordResults?.isEmpty == true)
        XCTAssertEqual(state.recordTotalCount, 3)
        XCTAssertEqual(state.recordLoadedCount, 0)
        XCTAssertTrue(state.canLoadMoreRecordResults)
    }
}

#if os(iOS)
/// A prepared destination must render its actual editor in the first layout,
/// before SwiftUI runs the detail task. Only synthetic drafts are displayed.
@MainActor
final class StudyPreparedPresentationTests: XCTestCase {
    func testPreparedQuestionShowsEmptyAnswerEditorInFirstLayout() async throws {
        try await assertPreparedEditorIsStable(draft: "", attachmentName: "prepared-empty-answer")
    }

    func testPreparedQuestionLaysOutSavedMultilineDraftBeforeItsTaskStarts() async throws {
        try await assertPreparedEditorIsStable(
            draft: "서버 A의 데이터를 서버 B에도 복사합니다.\n복제본은 장애가 발생했을 때 사용할 수 있습니다.\n복제가 곧 백업을 의미하지는 않습니다.\n동기화 방식에 따라 최신 데이터가 다를 수 있습니다.",
            attachmentName: "prepared-saved-answer"
        )
    }

    private func assertPreparedEditorIsStable(draft: String, attachmentName: String) async throws {
        let suiteName = "StudyPreparedPresentationTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let store = SettingsStore(defaults: defaults, usesSecureBackendIdentityStorage: false)
        let category = StudyCategory(id: "713", title: "복제와 고가용성", difficulty: .level6)
        var settings = StudySettings(
            topic: category.title,
            difficulty: category.difficulty,
            customPrompt: "",
            intervalMinutes: 30,
            studyCategories: [category],
            selectedStudyCategoryID: category.id
        )
        settings.appLanguage = .korean
        store.saveSettings(settings)
        let record = StudyRecord(
            id: "prepared-synthetic-question",
            studyID: 713,
            question: QuestionItem(
                question: "서버 A의 데이터를 서버 B에도 유지한다면, 이 상황에서 복제는 무엇을 뜻하나요?",
                expectedAnswerHint: "데이터의 사본을 생각해 보세요.",
                createdAt: Date(timeIntervalSince1970: 713)
            ),
            topic: category.title,
            difficulty: category.difficulty
        )
        store.replaceStudyRecords([record])
        store.saveQuestion(record.question)
        store.saveLastAnswer(draft)
        store.saveAnswerDraft(draft, recordID: record.id)

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StudyPreparedPresentationRejectingURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer {
            session.invalidateAndCancel()
            defaults.removePersistentDomain(forName: suiteName)
        }
        let appState = AppState(
            settingsStore: store,
            remotePushBackendClient: RemotePushBackendClient(
                baseURL: try XCTUnwrap(URL(string: "https://prepared-presentation.invalid")),
                session: session
            ),
            appNotificationEventProvider: StudyPreparedPresentationNotificationEvents()
        )
        XCTAssertEqual(appState.studyRoomRecordForDisplay(categoryID: category.id)?.id, record.id)
        XCTAssertEqual(appState.answerDraft(for: record), draft)

        // Mount the destination directly so a navigation controller's own
        // initial animation cannot obscure the destination's layout contract.
        let root = StudyView(
            preferredCategoryID: category.id,
            isContentPrepared: true,
            initialAnswerDraft: appState.answerDraft(for: record)
        )
        .padding(.horizontal, 16)
        .environmentObject(appState)
        .environment(\.colorScheme, .dark)
        .environment(\.locale, Locale(identifier: "ko_KR"))
        .dynamicTypeSize(.large)
        let controller = UIHostingController(rootView: root)
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = try XCTUnwrap(scenes.first { $0.activationState == .foregroundActive } ?? scenes.first)
        let previousKeyWindow = scene.windows.first { $0.isKeyWindow }
        let window = UIWindow(windowScene: scene)
        window.overrideUserInterfaceStyle = .dark
        window.rootViewController = controller
        // Never replace the real app's root controller or retain its key window.
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previousKeyWindow?.makeKey()
        }
        window.makeKeyAndVisible()
        controller.loadViewIfNeeded()
        let bounds = CGRect(x: 0, y: 0, width: 393, height: 852)
        window.frame = bounds
        controller.view.frame = bounds
        layout(window: window, controller: controller)

        // No suspension precedes this lookup: the editor and its final draft
        // dimensions must already exist before the asynchronous .task runs.
        let initialEditor = try XCTUnwrap(editableInputs(in: controller.view).first,
            "Prepared study content must contain an editable answer in its first layout")
        XCTAssertEqual(editableInputs(in: controller.view).count, 1)
        XCTAssertEqual(text(in: initialEditor), draft)
        let initialFrame = initialEditor.convert(initialEditor.bounds, to: window)
        XCTAssertGreaterThan(initialFrame.width, 100)
        let editorFont = try XCTUnwrap((initialEditor as? UITextField)?.font
            ?? (initialEditor as? UITextView)?.font)
        // SwiftUI owns the 32-point outer minimum; UIKit's inner control may
        // be shorter. It must still fit a readable line of its actual font.
        XCTAssertGreaterThanOrEqual(initialFrame.height + 1, editorFont.lineHeight)
        XCTAssertTrue(bounds.intersects(initialFrame), "The answer must be visible without a second layout phase")
        if draft.contains("\n") {
            XCTAssertGreaterThan(initialFrame.height, 50, "A saved multiline draft must not first render as one empty line")
        }
        attach(window: window, name: "\(attachmentName)-initial", afterScreenUpdates: false)

        await Task.yield()
        try await Task.sleep(for: .milliseconds(350))
        layout(window: window, controller: controller)
        let settledEditor = try XCTUnwrap(editableInputs(in: controller.view).first)
        let settledFrame = settledEditor.convert(settledEditor.bounds, to: window)
        XCTAssertEqual(text(in: settledEditor), draft)
        XCTAssertEqual(settledFrame.minX, initialFrame.minX, accuracy: 1)
        XCTAssertEqual(settledFrame.minY, initialFrame.minY, accuracy: 1)
        XCTAssertEqual(settledFrame.width, initialFrame.width, accuracy: 1)
        XCTAssertEqual(settledFrame.height, initialFrame.height, accuracy: 1,
            "Starting the prepared detail task must not insert or resize the answer editor")
        XCTAssertEqual(store.loadAnswerDraft(recordID: record.id), draft)
        XCTAssertEqual(appState.studyRoomRecordForDisplay(categoryID: category.id)?.id, record.id)
        attach(window: window, name: "\(attachmentName)-settled", afterScreenUpdates: true)
    }

    private func layout(window: UIWindow, controller: UIViewController) {
        UIView.performWithoutAnimation {
            window.setNeedsLayout()
            window.layoutIfNeeded()
            controller.view.setNeedsLayout()
            controller.view.layoutIfNeeded()
        }
        CATransaction.flush()
    }

    private func editableInputs(in view: UIView) -> [UIView] {
        if let field = view as? UITextField, field.isEnabled { return [field] }
        if let editor = view as? UITextView, editor.isEditable { return [editor] }
        return view.subviews.flatMap { editableInputs(in: $0) }
    }

    private func text(in view: UIView) -> String? {
        if let field = view as? UITextField { return field.text }
        return (view as? UITextView)?.text
    }

    private func attach(window: UIWindow, name: String, afterScreenUpdates: Bool) {
        let image = UIGraphicsImageRenderer(size: window.bounds.size).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: afterScreenUpdates)
        }
        let attachment = XCTAttachment(image: image)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}

@MainActor
private struct StudyPreparedPresentationNotificationEvents: AppNotificationEventProviding {
    func observeAPITrafficLogs(_ handler: @MainActor @escaping (APITrafficLogEntry) -> Void) -> AnyCancellable {
        AnyCancellable {}
    }
    func observeBackendUnauthorized(_ handler: @MainActor @escaping (BackendUnauthorizedRequestIdentity) -> Void) -> AnyCancellable {
        AnyCancellable {}
    }
}

/// Every request is rejected, including an accidental detail/quota refresh.
/// The synthetic host and injected session can never reach a real backend.
private final class StudyPreparedPresentationRejectingURLProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        XCTFail("Prepared study presentation must not request data again: \(request.url?.path ?? "unknown")")
        client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
    }
    override func stopLoading() {}
}
#endif

#if os(iOS)
@MainActor
final class TopicSubscriptionEditorPolicyTests: XCTestCase {
    func testSuggestionPreservesTypedInputAndBothAreIncludedWhenSaving() {
        var draft = CommunityTopicSubscriptionEditorDraft()
        draft.prepareIfNeeded(["Swift"])
        draft.input = "  Database   design  "

        XCTAssertTrue(draft.addSuggestion("C++"))
        XCTAssertEqual(draft.input, "  Database   design  ")
        XCTAssertEqual(draft.topicsForSaving(), ["Swift", "C++", "Database design"])
        XCTAssertEqual(draft.input, "")
    }

    func testUnchangedOrRevertedDraftDoesNotProduceSavePayload() {
        var draft = CommunityTopicSubscriptionEditorDraft()
        XCTAssertFalse(draft.hasChanges)
        XCTAssertNil(draft.topicsForSaving())
        draft.prepareIfNeeded(["Swift"])
        draft.input = " \n\t "
        XCTAssertFalse(draft.hasChanges)
        XCTAssertNil(draft.topicsForSaving())

        draft.remove("Swift")
        XCTAssertTrue(draft.hasChanges)
        XCTAssertEqual(draft.topicsForSaving(), [])
        XCTAssertTrue(draft.addSuggestion("Swift"))
        XCTAssertFalse(draft.hasChanges)
        XCTAssertNil(draft.topicsForSaving())
    }

    func testDraftSnapshotAndSavePayloadSurviveRefreshAndRetry() {
        var draft = CommunityTopicSubscriptionEditorDraft()
        draft.prepareIfNeeded(["Swift"])
        draft.input = "Redis"
        let firstAttempt = draft.topicsForSaving()

        // A failed network save leaves the editor in place. A background refresh
        // must not replace its local additions or establish a new baseline.
        draft.prepareIfNeeded(["Server topic"])
        XCTAssertEqual(firstAttempt, ["Swift", "Redis"])
        XCTAssertEqual(draft.topicsForSaving(), firstAttempt)
        XCTAssertTrue(draft.hasChanges)
    }

    func testDuplicateAtCapacityReportsDuplicateBeforeCapacityAndKeepsInput() {
        let topics = ["Swift UI"] + (1..<30).map { "Topic \($0)" }
        var draft = CommunityTopicSubscriptionEditorDraft()
        draft.prepareIfNeeded(topics)
        draft.input = "swift-ui"

        XCTAssertFalse(draft.addInput())
        XCTAssertEqual(draft.validationError, .duplicate)
        XCTAssertEqual(draft.topics, topics)
        XCTAssertEqual(draft.input, "swift-ui")
        draft.input = "New topic"
        XCTAssertNil(draft.validationError)
        XCTAssertNil(draft.topicsForSaving())
        XCTAssertEqual(draft.validationError, .limitReached)
        XCTAssertEqual(draft.input, "New topic")

        draft.remove("Swift UI")
        XCTAssertNil(draft.validationError)
        XCTAssertEqual(draft.topicsForSaving()?.count, 30)
        XCTAssertEqual(draft.topics.last, "New topic")
    }

    func testInvalidNamesCharactersAndLengthsHaveDistinctErrorsWithoutMutation() {
        let invalidInputs: [(String, CommunityTopicSubscriptionPolicy.AdditionError)] = [
            (" _ - \t", .invalidName),
            ("Swift\u{0000}UI", .invalidCharacters),
            (String(repeating: "a", count: 121), .tooLong),
            (String(repeating: "İ", count: 120), .tooLong)
        ]
        for (input, error) in invalidInputs {
            var draft = CommunityTopicSubscriptionEditorDraft()
            draft.prepareIfNeeded(["C++"])
            draft.input = input
            XCTAssertFalse(draft.addInput())
            XCTAssertEqual(draft.validationError, error)
            XCTAssertEqual(draft.topics, ["C++"])
            XCTAssertEqual(draft.input, input)
            draft.input = "C#"
            XCTAssertNil(draft.validationError)
            XCTAssertTrue(draft.addInput())
            XCTAssertEqual(draft.topics, ["C++", "C#"])
        }
    }

    func testAdditionAcceptsLengthBoundaryAndNormalizesWhitespace() {
        var draft = CommunityTopicSubscriptionEditorDraft()
        draft.prepareIfNeeded([])
        draft.input = String(repeating: "a", count: 120)
        XCTAssertTrue(draft.addInput())
        draft.input = "　Swift\n\tUI　"
        XCTAssertTrue(draft.addInput())
        XCTAssertEqual(draft.topics.last, "Swift UI")
        XCTAssertTrue(CommunityTopicSubscriptionPolicy.isValid(draft.topics))
    }

    func testSuggestionsExcludeSelectedBeforeApplyingLimit() {
        let selected = (0..<20).map { "Selected \($0)" }
        let available = (0..<25).map { "Available \($0)" }
        let candidates = selected + ["selected-0", "---", "Bad\u{0000}topic"] + available

        XCTAssertEqual(
            CommunityTopicSubscriptionPolicy.suggestions(from: candidates, excluding: selected),
            Array(available.prefix(20))
        )
        XCTAssertEqual(
            CommunityTopicSubscriptionPolicy.suggestions(
                from: [" C++ ", "C++", "C#", "Swift UI", "swift-ui"], excluding: ["SWIFT_UI"]
            ),
            ["C++", "C#"]
        )
        XCTAssertTrue(CommunityTopicSubscriptionPolicy.suggestions(from: available, excluding: [], limit: 0).isEmpty)
    }
}

@MainActor
final class ProfileEditorDraftTests: XCTestCase {
    func testPreparedProfileHasFinalNameAndAvatarBeforeAppearance() {
        let draft = CommunityProfileEditorDraft(profile: profile())

        XCTAssertTrue(draft.isPrepared)
        XCTAssertEqual(draft.profileID, 801)
        XCTAssertEqual(draft.displayName, "테스트 프로필")
        XCTAssertEqual(draft.avatarSymbolName, "pixel-cat")
        XCTAssertEqual(draft.avatarColorSeed, "avatar-color-mint")
        XCTAssertFalse(draft.hasChanges)
    }

    func testMissingProfileCanBePreparedAfterRetryWithoutAnEmptyEditableDraft() {
        var draft = CommunityProfileEditorDraft()
        XCTAssertFalse(draft.isPrepared)
        XCTAssertFalse(draft.hasChanges)

        draft.prepareIfNeeded(nil)
        XCTAssertFalse(draft.isPrepared)
        draft.prepareIfNeeded(profile())

        XCTAssertTrue(draft.isPrepared)
        XCTAssertEqual(draft.displayName, "테스트 프로필")
        XCTAssertFalse(draft.hasChanges)
    }

    func testBackgroundRefreshNeverReplacesTypedNameOrChosenAvatar() {
        var draft = CommunityProfileEditorDraft(profile: profile())
        draft.displayName = "수정 중인 이름"
        draft.avatarSymbolName = "pixel-rabbit"
        draft.avatarColorSeed = "avatar-color-sage"
        var refreshed = profile()
        refreshed.displayName = "서버에서 갱신된 이름"
        refreshed.avatarSymbolName = "pixel-penguin"
        refreshed.avatarColorSeed = "avatar-color-blue"

        draft.prepareIfNeeded(refreshed)
        draft.prepareIfNeeded(nil)

        XCTAssertEqual(draft.displayName, "수정 중인 이름")
        XCTAssertEqual(draft.avatarSymbolName, "pixel-rabbit")
        XCTAssertEqual(draft.avatarColorSeed, "avatar-color-sage")
        XCTAssertTrue(draft.hasChanges)
    }

    func testDirtyTrackingUsesOpeningBaselineEvenIfBackgroundProfileMatchesDraft() {
        let initial = profile()
        var draft = CommunityProfileEditorDraft(profile: initial)
        draft.displayName = "내가 수정한 이름"
        var refreshed = initial
        refreshed.displayName = draft.displayName

        draft.prepareIfNeeded(refreshed)

        XCTAssertTrue(draft.hasChanges,
            "A changing server profile must not decide whether the user has edited this draft")
        draft.displayName = initial.displayName
        XCTAssertFalse(draft.hasChanges)
    }

    func testUntouchedSnapshotDoesNotChangeDuringSameAccountRefresh() {
        var draft = CommunityProfileEditorDraft(profile: profile())
        var refreshed = profile()
        refreshed.displayName = "새 서버 이름"
        draft.prepareIfNeeded(refreshed)

        XCTAssertEqual(draft.profileID, 801)
        XCTAssertEqual(draft.displayName, "테스트 프로필")
        XCTAssertFalse(draft.hasChanges)
    }

    func testAccountReplacementIsDetectedButTransientMissingProfileDoesNotHideDraft() {
        let draft = CommunityProfileEditorDraft(profile: profile())
        XCTAssertFalse(draft.belongsToDifferentProfile(nil))
        XCTAssertFalse(draft.belongsToDifferentProfile(profile()))
        var other = profile()
        other.id = 802
        XCTAssertTrue(draft.belongsToDifferentProfile(other))
        other.id = 0
        XCTAssertFalse(draft.belongsToDifferentProfile(other))
    }

    func testSigningOutPermanentlyClearsThisEditorEvenIfAnotherSessionArrives() {
        var draft = CommunityProfileEditorDraft(profile: profile())
        draft.displayName = "이전 계정의 작성 중 이름"

        draft.invalidate()
        var other = profile()
        other.id = 802
        draft.prepareIfNeeded(other)

        XCTAssertTrue(draft.isInvalidated)
        XCTAssertFalse(draft.isPrepared)
        XCTAssertFalse(draft.hasChanges)
        XCTAssertNil(draft.profileID)
        XCTAssertEqual(draft.displayName, "")
        XCTAssertEqual(draft.avatarSymbolName, ProfileAvatarOption.defaultSymbolName)
    }

    func testLegacyAvatarAndEmptyColorAreNormalizedBeforeSettingTheBaseline() {
        var initial = profile()
        initial.displayName = "  테스트 프로필  "
        initial.avatarSymbolName = " CAT "
        initial.avatarColorSeed = ""
        var draft = CommunityProfileEditorDraft(profile: initial)

        XCTAssertEqual(draft.avatarSymbolName, "pixel-cat")
        XCTAssertEqual(draft.avatarColorSeed, "avatar-color-sage")
        XCTAssertFalse(draft.hasChanges)
        draft.displayName = "테스트 프로필"
        XCTAssertFalse(draft.hasChanges)
        draft.avatarColorSeed = "avatar-color-mint"
        XCTAssertTrue(draft.hasChanges)
    }

    private func profile() -> CommunityUserProfile {
        CommunityUserProfile(
            id: 801,
            displayName: "테스트 프로필",
            status: "ACTIVE",
            provider: "APPLE",
            bio: "",
            avatarURL: nil,
            avatarSymbolName: "pixel-cat",
            avatarColorSeed: "avatar-color-mint"
        )
    }
}
#endif
