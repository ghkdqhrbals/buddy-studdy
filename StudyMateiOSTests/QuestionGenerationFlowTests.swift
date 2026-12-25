import Foundation
import Combine
import XCTest
import SwiftUI
import UIKit
@testable import StudyMate

@MainActor
final class QuestionGenerationFlowTests: XCTestCase {
    override func tearDown() {
        QuestionGenerationURLProtocol.requestHandlers.removeAll()
        QuestionGenerationURLProtocol.beforeResponseHandlers.removeAll()
        QuestionGenerationURLProtocol.responseDelayNanoseconds = 0
        QuestionGenerationURLProtocol.responseDelayHandler = nil
        super.tearDown()
    }

    func testProfileOpeningResolvesIdentityBeforeWaitingForEveryVisibleSection() async throws {
        let startedPaths = LockedValue<[String]>([])
        QuestionGenerationURLProtocol.responseDelayHandler = { request in
            let path = request.url?.path ?? ""
            startedPaths.set(startedPaths.value + [path])
            return path == "/api/v1/profile" || path == "/api/v1/voice-tutor/status" ? 250_000_000 : 0
        }
        try await withProfilePageState { appState, _ in
            XCTAssertNil(appState.communityProfile)
            var finished = false
            let opening = Task { @MainActor in
                let ready = await appState.prepareProfilePageForOpening()
                finished = true
                return ready
            }
            let profileStarted = await self.waitUntil { startedPaths.value.contains("/api/v1/profile") }
            XCTAssertTrue(profileStarted)
            XCTAssertFalse(startedPaths.value.contains("/api/v1/voice-tutor/status"))
            XCTAssertFalse(startedPaths.value.contains("/api/v1/billing/status"))
            XCTAssertFalse(finished)
            let voiceStarted = await self.waitUntil { startedPaths.value.contains("/api/v1/voice-tutor/status") }
            XCTAssertTrue(voiceStarted)
            XCTAssertEqual(appState.communityProfile?.id, 7)
            XCTAssertFalse(finished, "The profile response alone must not open a partial page.")
            let ready = await opening.value
            XCTAssertTrue(ready)
            XCTAssertNotNil(appState.questionQuota)
            XCTAssertNotNil(appState.voiceTutorStatus)
        }
    }

    func testProfileOpeningJoinsProfileReadAlreadyInFlight() async throws {
        let profileRequests = LockedRequestCounter()
        QuestionGenerationURLProtocol.responseDelayHandler = { request in
            guard request.url?.path == "/api/v1/profile" else { return 0 }
            profileRequests.increment()
            return 250_000_000
        }
        try await withProfilePageState { appState, _ in
            let refresh = Task { @MainActor in await appState.loadCommunityProfile() }
            let didStart = await self.waitUntil { profileRequests.value == 1 }
            XCTAssertTrue(didStart)
            async let secondRefresh: Void = appState.loadCommunityProfile()
            async let ready = appState.prepareProfilePageForOpening()
            let didPrepare = await ready
            _ = await secondRefresh
            await refresh.value
            XCTAssertTrue(didPrepare)
            XCTAssertEqual(profileRequests.value, 1)
        }
    }

    func testProfileOpeningJoinsVoiceStatusReadAlreadyInFlight() async throws {
        let voiceRequests = LockedRequestCounter()
        QuestionGenerationURLProtocol.responseDelayHandler = { request in
            guard request.url?.path == "/api/v1/voice-tutor/status" else { return 0 }
            voiceRequests.increment()
            return 350_000_000
        }
        try await withProfilePageState { appState, _ in
            await appState.loadCommunityProfile()
            let refresh = Task { @MainActor in await appState.refreshVoiceTutorStatus() }
            let didStart = await self.waitUntil { voiceRequests.value == 1 }
            XCTAssertTrue(didStart)
            var finished = false
            let opening = Task { @MainActor in
                let ready = await appState.prepareProfilePageForOpening()
                finished = true
                return ready
            }
            try await Task.sleep(nanoseconds: 60_000_000)
            XCTAssertFalse(finished, "An in-flight voice request must be awaited, not skipped.")
            let ready = await opening.value
            await refresh.value
            XCTAssertTrue(ready)
            XCTAssertEqual(voiceRequests.value, 1)
            XCTAssertEqual(appState.voiceTutorStatus?.quota.remainingSeconds, 3_480)
        }
    }

    func testProfileOpeningRetainsCachedContentWhenRefreshFails() async throws {
        let shouldFail = LockedValue(false)
        try await withProfilePageState(handler: { request in
            if shouldFail.value {
                return Self.response(for: request, statusCode: 503, body: "{}")
            }
            return Self.profilePageResponse(for: request)
        }) { appState, _ in
            let firstReady = await appState.prepareProfilePageForOpening()
            XCTAssertTrue(firstReady)
            let profile = appState.communityProfile
            let remainingQuestions = appState.questionQuota?.remainingCount
            let voiceStatus = appState.voiceTutorStatus
            shouldFail.set(true)
            let secondReady = await appState.prepareProfilePageForOpening(forceRefresh: true)
            XCTAssertTrue(secondReady)
            XCTAssertEqual(appState.communityProfile, profile)
            XCTAssertEqual(appState.questionQuota?.remainingCount, remainingQuestions)
            XCTAssertEqual(appState.voiceTutorStatus, voiceStatus)
        }
    }

    func testExplicitProfileRefreshUpdatesExistingProfileBeforeReturningReady() async throws {
        let profileRequests = LockedRequestCounter()
        try await withProfilePageState(handler: { request in
            if request.url?.path == "/api/v1/profile" {
                profileRequests.increment()
                if profileRequests.value > 1 {
                    return Self.response(
                        for: request, statusCode: 200,
                        body: #"{"id":7,"displayName":"New-Buddy-0007","status":"ACTIVE","provider":"GOOGLE","avatarColorSeed":"avatar-color-coral"}"#
                    )
                }
            }
            return Self.profilePageResponse(for: request)
        }) { appState, _ in
            let firstReady = await appState.prepareProfilePageForOpening()
            XCTAssertTrue(firstReady)
            let cachedReady = await appState.prepareProfilePageForOpening()
            XCTAssertTrue(cachedReady)
            XCTAssertEqual(profileRequests.value, 1)
            let refreshedReady = await appState.prepareProfilePageForOpening(forceRefresh: true)
            XCTAssertTrue(refreshedReady)
            XCTAssertEqual(profileRequests.value, 2)
            XCTAssertEqual(appState.communityProfile?.avatarColorSeed, "avatar-color-coral")
        }
    }

    func testProfileOpeningFailureDoesNotLoadDependentSectionsOrBecomeReady() async throws {
        let requestedPaths = LockedValue<[String]>([])
        try await withProfilePageState(handler: { request in
            requestedPaths.set(requestedPaths.value + [request.url?.path ?? ""])
            return Self.response(for: request, statusCode: 503, body: "{}")
        }) { appState, _ in
            let ready = await appState.prepareProfilePageForOpening()
            XCTAssertFalse(ready)
            XCTAssertNil(appState.communityProfile)
            XCTAssertFalse(requestedPaths.value.contains("/api/v1/billing/status"))
            XCTAssertFalse(requestedPaths.value.contains("/api/v1/voice-tutor/status"))
        }
    }

    func testCancelledProfileOpeningDoesNotBecomeReadyAfterSharedReadFinishes() async throws {
        let voiceStarted = LockedValue(false)
        QuestionGenerationURLProtocol.responseDelayHandler = { request in
            guard request.url?.path == "/api/v1/voice-tutor/status" else { return 0 }
            voiceStarted.set(true)
            return 200_000_000
        }
        try await withProfilePageState { appState, _ in
            let opening = Task { @MainActor in await appState.prepareProfilePageForOpening() }
            let didStart = await self.waitUntil { voiceStarted.value }
            XCTAssertTrue(didStart)
            opening.cancel()
            let ready = await opening.value
            XCTAssertFalse(ready)
            XCTAssertTrue(appState.isCommunitySessionActive)
            XCTAssertEqual(appState.communityProfile?.id, 7)
        }
    }

    func testAccountReplacementCannotPublishPreparedProfileOrOldVoiceStatus() async throws {
        let voiceStarted = LockedValue(false)
        QuestionGenerationURLProtocol.responseDelayHandler = { request in
            guard request.url?.path == "/api/v1/voice-tutor/status" else { return 0 }
            voiceStarted.set(true)
            return 200_000_000
        }
        try await withProfilePageState { appState, _ in
            let opening = Task { @MainActor in await appState.prepareProfilePageForOpening() }
            let didStart = await self.waitUntil { voiceStarted.value }
            XCTAssertTrue(didStart)
            appState.communityProfile = CommunityUserProfile(
                id: 8, displayName: "Replacement account", status: "ACTIVE", provider: "GOOGLE", bio: "", avatarURL: nil
            )
            let ready = await opening.value
            XCTAssertFalse(ready)
            XCTAssertEqual(appState.communityProfile?.id, 8)
            XCTAssertNil(appState.voiceTutorStatus)
        }
    }

    func testDelayedProfileReadCannotReplaceNewAccountIdentity() async throws {
        let profileStarted = LockedValue(false)
        QuestionGenerationURLProtocol.responseDelayHandler = { request in
            guard request.url?.path == "/api/v1/profile" else { return 0 }
            profileStarted.set(true)
            return 200_000_000
        }
        try await withProfilePageState { appState, _ in
            let opening = Task { @MainActor in await appState.prepareProfilePageForOpening() }
            let didStart = await self.waitUntil { profileStarted.value }
            XCTAssertTrue(didStart)
            appState.communityProfile = CommunityUserProfile(
                id: 8, displayName: "Replacement account", status: "ACTIVE", provider: "GOOGLE", bio: "", avatarURL: nil
            )
            let ready = await opening.value
            XCTAssertFalse(ready, "A cold-start read cannot authorize a destination after account replacement.")
            XCTAssertEqual(appState.communityProfile?.id, 8)
        }
    }

    func testVoiceTutorRecordingRetryRecoversLostCompletionResponse() async throws {
        let sessionID = "00000000-0000-4000-8000-000000000007"
        var requests: [URLRequest] = []
        let client = makeClient { request in
            requests.append(request)
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.url?.path, "/api/v1/voice-tutor/sessions/\(sessionID)")
            let response = try XCTUnwrap(HTTPURLResponse(
                url: try XCTUnwrap(request.url),
                statusCode: 200,
                httpVersion: nil,
                headerFields: ["Content-Type": "application/json"]
            ))
            let body = """
            {"sessionId":"\(sessionID)","state":"COMPLETED","recording":{"enabled":true,"available":true,"status":"AVAILABLE","recordingId":"\(sessionID)"}}
            """
            return (response, Data(body.utf8))
        }

        try await client.uploadVoiceTutorRecording(
            registration: Self.signedInRegistration,
            sessionID: sessionID,
            fileURL: URL(fileURLWithPath: "/unused-recording.m4a"),
            contentType: "audio/mp4",
            contentLength: 1,
            sha256: String(repeating: "0", count: 64),
            durationMilliseconds: 1
        )

        XCTAssertEqual(requests.count, 1)
    }

    func testBackendUnauthorizedNotificationCarriesFailingRequestIdentity() async throws {
        let eventProvider = DefaultAppNotificationEventProvider()
        var receivedIdentity: BackendUnauthorizedRequestIdentity?
        let observation = eventProvider.observeBackendUnauthorized { identity in
            receivedIdentity = identity
        }
        defer { observation.cancel() }
        var registration = Self.signedInRegistration
        registration.clientSecret = "notification-test-\(UUID().uuidString)"
        let client = makeClient { request in
            Self.response(for: request, statusCode: 401, body: "{}")
        }

        do {
            _ = try await client.fetchVoiceTutorSession(
                registration: registration,
                sessionID: "00000000-0000-4000-8000-000000000008"
            )
            XCTFail("The unauthorized request must fail")
        } catch {
            guard case RemotePushBackendError.httpStatus(401, _, _) = error else {
                return XCTFail("Unexpected error: \(error)")
            }
        }

        let didReceiveIdentity = await waitUntil { receivedIdentity != nil }
        XCTAssertTrue(didReceiveIdentity)
        XCTAssertTrue(try XCTUnwrap(receivedIdentity).matches(registration: registration))
        var replacementRegistration = registration
        replacementRegistration.accessToken = "replacement-account-token"
        XCTAssertFalse(try XCTUnwrap(receivedIdentity).matches(registration: replacementRegistration))
    }

    func testVoiceTutorRecordingRetryDoesNotReuploadDeletedRecording() async throws {
        let sessionID = "00000000-0000-4000-8000-000000000009"
        var requestCount = 0
        let client = makeClient { request in
            requestCount += 1
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.url?.path, "/api/v1/voice-tutor/sessions/\(sessionID)")
            return Self.response(
                for: request,
                statusCode: 200,
                body: """
                {"sessionId":"\(sessionID)","state":"COMPLETED","recording":{"enabled":true,"available":false,"status":"DELETED","recordingId":"\(sessionID)"}}
                """
            )
        }

        try await client.uploadVoiceTutorRecording(
            registration: Self.signedInRegistration,
            sessionID: sessionID,
            fileURL: URL(fileURLWithPath: "/unused-deleted-recording.m4a"),
            contentType: "audio/mp4",
            contentLength: 1,
            sha256: String(repeating: "0", count: 64),
            durationMilliseconds: 1
        )

        XCTAssertEqual(requestCount, 1)
    }

    func testDelayedVoiceTutorDetailCannotEnterReplacementAccountCache() async throws {
        let suiteName = "VoiceTutorAccountReplacementTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let databaseURL = FileManager.default.temporaryDirectory.appendingPathComponent("\(suiteName).sqlite")
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: databaseURL)
        }
        let sessionID = "00000000-0000-4000-8000-000000000010"
        let store = makeNestedStudyStore(defaults: defaults, databaseURL: databaseURL)
        var requestStarted = false
        QuestionGenerationURLProtocol.responseDelayHandler = { request in
            if request.url?.path == "/api/v1/voice-tutor/sessions/\(sessionID)" {
                requestStarted = true
                return 200_000_000
            }
            return 0
        }
        let client = makeClient { request in
            if request.url?.path == "/api/v1/voice-tutor/sessions/replacement-session" {
                return Self.response(
                    for: request,
                    statusCode: 200,
                    body: #"{"sessionId":"replacement-session","state":"COMPLETED","topic":"Account B lesson"}"#
                )
            }
            XCTAssertEqual(request.url?.path, "/api/v1/voice-tutor/sessions/\(sessionID)")
            return Self.response(
                for: request,
                statusCode: 200,
                body: """
                {"sessionId":"\(sessionID)","state":"COMPLETED","topic":"Account A private lesson"}
                """
            )
        }
        let appState = AppState(settingsStore: store, remotePushBackendClient: client)
        appState.communityProfile = CommunityUserProfile(
            id: 7, displayName: "Account A", status: "ACTIVE", provider: "GOOGLE", bio: "", avatarURL: nil
        )
        let inFlight = Task { @MainActor in
            await appState.loadVoiceTutorSessionDetail(sessionID: sessionID)
        }
        let didStart = await waitUntil { requestStarted }
        XCTAssertTrue(didStart)

        // Replace the owner while keeping the same backend instance and signed-in
        // flag. The old backend-generation-only guard incorrectly accepted this.
        var replacementRegistration = Self.signedInRegistration
        replacementRegistration.accessToken = try XCTUnwrap(Self.signedInRegistration.accessToken) + "replacement-account"
        store.saveRemotePushRegistration(replacementRegistration)
        appState.communityProfile = CommunityUserProfile(
            id: 8, displayName: "Account B", status: "ACTIVE", provider: "GOOGLE", bio: "", avatarURL: nil
        )
        let loadedReplacementDetail = await appState.loadVoiceTutorSessionDetail(sessionID: "replacement-session")
        let replacementDetail = try XCTUnwrap(loadedReplacementDetail)

        let staleDetail = await inFlight.value

        XCTAssertNil(staleDetail)
        XCTAssertNil(appState.voiceTutorSessionDetails[sessionID])
        XCTAssertEqual(appState.voiceTutorSessionDetails[replacementDetail.sessionId]?.topic, "Account B lesson")
        XCTAssertEqual(store.loadRemotePushRegistration()?.accessToken, replacementRegistration.accessToken)
        XCTAssertTrue(appState.isCommunitySessionActive)
    }

    func testQuestionStatusDecodesFailedAsTerminalBackendState() throws {
        let decoded = try JSONDecoder().decode(
            QuestionStatus.self,
            from: Data(#""FAILED""#.utf8)
        )

        XCTAssertEqual(decoded, .failed)
    }

    func testReferralLinkParserIsStrictAndSeparateFromAppRoute() throws {
        let webURL = try XCTUnwrap(
            URL(string: "https://api.ghkdqhrbals.org/referrals/BS-ABCDEFGH")
        )
        let customURL = try XCTUnwrap(
            URL(string: "buddystudy://referrals/bs-abcdefgh")
        )
        XCTAssertEqual(ReferralLink(url: webURL)?.code, "BS-ABCDEFGH")
        XCTAssertEqual(ReferralLink(url: customURL)?.code, "BS-ABCDEFGH")
        XCTAssertNil(AppRoute(url: customURL))

        let rejectedURLs = [
            "http://api.ghkdqhrbals.org/referrals/BS-ABCDEFGH",
            "https://example.com/referrals/BS-ABCDEFGH",
            "https://api%2eghkdqhrbals.org/referrals/BS-ABCDEFGH",
            "https://api.ghkdqhrbals.org:443/referrals/BS-ABCDEFGH",
            "https://api.ghkdqhrbals.org/referrals/BS-ABCDEFGH/extra",
            "https://api.ghkdqhrbals.org/referrals/BS-ABCDEFGH?campaign=1",
            "https://api.ghkdqhrbals.org/referrals/BS-ABCDEF01",
            "buddystudy://profile/BS-ABCDEFGH",
        ]
        for rawURL in rejectedURLs {
            XCTAssertNil(
                ReferralLink(url: try XCTUnwrap(URL(string: rawURL))),
                rawURL
            )
        }
    }

    func testPendingReferralPersistsThroughSettingsStoreUseCase() throws {
        let suiteName = "PendingReferralTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = SettingsStore(
            defaults: defaults,
            usesSecureBackendIdentityStorage: false
        )
        let useCase = PendingReferralUseCase(
            repository: SettingsStorePendingReferralRepository(settingsStore: store)
        )

        let initialCapturedAt = Date(timeIntervalSince1970: 1_800_000_000)
        let captured = useCase.capture(
            code: " bs-abcdefgh ",
            source: .authentication,
            capturedAt: initialCapturedAt
        )
        XCTAssertEqual(captured?.code, "BS-ABCDEFGH")
        XCTAssertEqual(captured?.source, .authentication)
        XCTAssertEqual(captured?.state, .captured)
        let relaunchedUseCase = PendingReferralUseCase(
            repository: SettingsStorePendingReferralRepository(
                settingsStore: SettingsStore(
                    defaults: defaults,
                    usesSecureBackendIdentityStorage: false
                )
            )
        )
        XCTAssertEqual(relaunchedUseCase.pendingAttribution()?.code, "BS-ABCDEFGH")
        let bound = relaunchedUseCase.capture(
            code: "BS-ABCDEFGH",
            source: .requiredTerms,
            accountID: 42,
            capturedAt: Date().addingTimeInterval(3_600)
        )
        XCTAssertEqual(bound?.capturedAt, captured?.capturedAt)
        XCTAssertEqual(bound?.accountID, 42)
        XCTAssertEqual(bound?.source, .requiredTerms)
        XCTAssertNil(
            relaunchedUseCase.markServerConfirmed(
                code: "BS-ABCDEFGH",
                accountID: 99
            )
        )
        XCTAssertEqual(
            relaunchedUseCase.markServerConfirmed(
                code: "BS-ABCDEFGH",
                accountID: 42
            )?.state,
            .serverConfirmed
        )
        XCTAssertEqual(
            relaunchedUseCase.capture(
                code: "BS-ZYXWVUTS",
                source: .authentication
            )?.code,
            "BS-ABCDEFGH"
        )
        XCTAssertEqual(relaunchedUseCase.pendingAttribution()?.accountID, 42)
        XCTAssertFalse(relaunchedUseCase.clear(ifMatching: "BS-ZYXWVUTS"))
        XCTAssertTrue(relaunchedUseCase.clear(ifMatching: "BS-ABCDEFGH"))
        XCTAssertNil(relaunchedUseCase.pendingAttribution())

        let legacyCapturedAt = Date(timeIntervalSince1970: 1_700_000_000)
        store.savePendingReferralAttribution(
            PendingReferralAttribution(
                code: "bs-abcdefgh",
                source: .requiredTerms,
                capturedAt: legacyCapturedAt,
                accountID: 42,
                state: .serverConfirmed
            )
        )
        let normalizedLegacy = relaunchedUseCase.pendingAttribution()
        XCTAssertEqual(normalizedLegacy?.code, "BS-ABCDEFGH")
        XCTAssertEqual(normalizedLegacy?.capturedAt, legacyCapturedAt)
        XCTAssertEqual(normalizedLegacy?.accountID, 42)
        XCTAssertEqual(normalizedLegacy?.state, .serverConfirmed)
    }

    func testReferralSummaryPrefersValidatedServerURLAndFallsBackToCanonicalLink() throws {
        let canonicalURL = try XCTUnwrap(
            URL(string: "https://api.ghkdqhrbals.org/referrals/BS-ABCDEFGH")
        )
        var summary = BackendReferralSummary(
            code: "BS-ABCDEFGH",
            successfulReferralCount: 0,
            rewardMonthsEarned: 0,
            rewardStartsAt: nil,
            rewardEndsAt: nil,
            hasRedeemedReferral: false,
            referralUrl: canonicalURL
        )
        XCTAssertEqual(summary.canonicalReferralURL, canonicalURL)

        summary.referralUrl = URL(
            string: "https://malicious.example/referrals/BS-ABCDEFGH"
        )
        XCTAssertEqual(summary.canonicalReferralURL, canonicalURL)
        summary.referralUrl = nil
        XCTAssertEqual(summary.canonicalReferralURL, canonicalURL)
        summary.referralUrl = URL(
            string: "buddystudy://referrals/BS-ABCDEFGH"
        )
        XCTAssertEqual(summary.canonicalReferralURL, canonicalURL)

        let malformedServerURLSummary = try JSONDecoder().decode(
            BackendReferralSummary.self,
            from: Data(
                """
                {
                  "code": "BS-ABCDEFGH",
                  "successfulReferralCount": 0,
                  "rewardMonthsEarned": 0,
                  "rewardStartsAt": null,
                  "rewardEndsAt": null,
                  "hasRedeemedReferral": false,
                  "referralUrl": "https://%"
                }
                """.utf8
            )
        )
        XCTAssertNil(malformedServerURLSummary.referralUrl)
        XCTAssertEqual(malformedServerURLSummary.canonicalReferralURL, canonicalURL)
    }

    func testGoogleAppleAndEmailAuthCarryReferralCodeAndDecodeAttribution() async throws {
        let receivedReferralCodes = LockedValue<[String]>([])
        let client = makeClient { request in
            let data = try Self.bodyData(from: request)
            let body = try XCTUnwrap(
                JSONSerialization.jsonObject(with: data) as? [String: Any]
            )
            if let referralCode = body["referralCode"] as? String {
                receivedReferralCodes.set(receivedReferralCodes.value + [referralCode])
            }
            return Self.response(
                for: request,
                statusCode: 200,
                body: """
                {
                  "profile": {
                    "id": 7,
                    "displayName": "New-Buddy-0007",
                    "status": "PENDING_TERMS"
                  },
                  "accessToken": "access-token",
                  "accessTokenExpiresAt": "2026-08-29T00:00:00Z",
                  "referralAttributed": true,
                  "isNewAccount": true
                }
                """
            )
        }

        let google = try await client.loginWithGoogle(
            registration: Self.registration,
            idToken: "google-token",
            referralCode: "BS-ABCDEFGH"
        )
        _ = try await client.loginWithApple(
            registration: Self.registration,
            idToken: "apple-token",
            referralCode: "BS-ABCDEFGH"
        )
        _ = try await client.loginWithEmail(
            registration: Self.registration,
            email: "new@example.com",
            password: "password",
            verificationCode: "123456",
            referralCode: "BS-ABCDEFGH"
        )

        XCTAssertEqual(google.referralAttributed, true)
        XCTAssertEqual(google.isNewAccount, true)
        XCTAssertEqual(
            receivedReferralCodes.value,
            ["BS-ABCDEFGH", "BS-ABCDEFGH", "BS-ABCDEFGH"]
        )
    }

    func testReferralLinkCapturePersistsWithoutReplacingDraft() throws {
        let suiteName = "ReferralAppStateTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = SettingsStore(
            defaults: defaults,
            usesSecureBackendIdentityStorage: false
        )
        let appState = AppState(settingsStore: store)
        appState.lastAnswer = "작성 중인 답변"

        appState.openDeepLink(
            try XCTUnwrap(
                URL(string: "https://api.ghkdqhrbals.org/referrals/BS-ABCDEFGH")
            )
        )

        XCTAssertEqual(appState.pendingReferralCode, "BS-ABCDEFGH")
        XCTAssertTrue(appState.shouldPresentReferralLogin)
        XCTAssertEqual(appState.lastAnswer, "작성 중인 답변")
        XCTAssertEqual(store.loadPendingReferralAttribution()?.code, "BS-ABCDEFGH")
    }

    func testTerminalReferralRejectionClearsPendingCodeWithoutReplacingDraft() async throws {
        let suiteName = "ReferralRejectionAppStateTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = SettingsStore(
            defaults: defaults,
            usesSecureBackendIdentityStorage: false
        )
        store.saveRemotePushRegistration(
            RemotePushRegistration(
                deviceID: "device-1",
                clientSecret: "client-secret",
                apnsToken: "",
                accessToken: "e30.eyJkZXZpY2VfaWQiOiJkZXZpY2UtMSIsImlzX2Fub255bW91cyI6dHJ1ZSwic3RhdHVzIjoiQU5PTllNT1VTIn0.signature",
                accessTokenExpiresAt: Date().addingTimeInterval(3_600)
            )
        )
        let submittedReferralCodes = LockedValue<[String]>([])
        let client = makeClient { request in
            guard request.url?.path == "/api/v1/auth/google" else {
                return Self.response(for: request, statusCode: 500, body: "{}")
            }
            let data = try Self.bodyData(from: request)
            let body = try XCTUnwrap(
                JSONSerialization.jsonObject(with: data) as? [String: Any]
            )
            if let referralCode = body["referralCode"] as? String {
                submittedReferralCodes.set(
                    submittedReferralCodes.value + [referralCode]
                )
            }
            return Self.response(
                for: request,
                statusCode: 200,
                body: """
                {
                  "profile": {
                    "id": 7,
                    "displayName": "Existing-Buddy-0007",
                    "status": "ACTIVE",
                    "provider": "GOOGLE"
                  },
                  "accessToken": "eyJhbGciOiJub25lIiwidHlwIjoiSldUIn0.eyJkZXZpY2VfaWQiOiJkZXZpY2UtMSIsImlzX2Fub255bW91cyI6ZmFsc2UsInN0YXR1cyI6IkFDVElWRSJ9.",
                  "accessTokenExpiresAt": "2030-08-29T00:00:00Z",
                  "referralAttributed": false,
                  "isNewAccount": false
                }
                """
            )
        }
        let appState = AppState(
            settingsStore: store,
            remotePushBackendClient: client
        )
        appState.lastAnswer = "작성 중인 답변"

        appState.openDeepLink(
            try XCTUnwrap(
                URL(string: "https://api.ghkdqhrbals.org/referrals/BS-ABCDEFGH")
            )
        )
        await appState.signInToCommunity(idToken: "google-token")

        XCTAssertEqual(submittedReferralCodes.value, ["BS-ABCDEFGH"])
        XCTAssertNil(appState.pendingReferralCode)
        XCTAssertNil(store.loadPendingReferralAttribution())
        XCTAssertEqual(appState.referralNotice, .notEligible)
        XCTAssertEqual(appState.lastAnswer, "작성 중인 답변")
    }

    func testAttributedLoginWaitsForRedeemedSummaryBeforeShowingReward() async throws {
        let suiteName = "ReferralConfirmationAppStateTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = SettingsStore(
            defaults: defaults,
            usesSecureBackendIdentityStorage: false
        )
        store.saveRemotePushRegistration(Self.anonymousRegistration)
        let client = makeClient { request in
            switch (request.httpMethod, request.url?.path) {
            case ("POST", "/api/v1/auth/google"):
                return Self.response(
                    for: request,
                    statusCode: 200,
                    body: """
                    {
                      "profile": {
                        "id": 7,
                        "displayName": "New-Buddy-0007",
                        "status": "ACTIVE",
                        "provider": "GOOGLE"
                      },
                      "accessToken": "eyJhbGciOiJub25lIiwidHlwIjoiSldUIn0.eyJkZXZpY2VfaWQiOiJkZXZpY2UtMSIsImlzX2Fub255bW91cyI6ZmFsc2UsInN0YXR1cyI6IkFDVElWRSJ9.",
                      "accessTokenExpiresAt": "2030-08-29T00:00:00Z",
                      "referralAttributed": true,
                      "isNewAccount": true
                    }
                    """
                )
            case ("GET", "/api/v1/referrals/me"):
                return Self.response(
                    for: request,
                    statusCode: 200,
                    body: """
                    {
                      "code": "BS-ZYXWVUTS",
                      "successfulReferralCount": 0,
                      "rewardMonthsEarned": 0,
                      "rewardStartsAt": null,
                      "rewardEndsAt": null,
                      "hasRedeemedReferral": false,
                      "referralUrl": "https://api.ghkdqhrbals.org/referrals/BS-ZYXWVUTS"
                    }
                    """
                )
            default:
                return Self.response(for: request, statusCode: 500, body: "{}")
            }
        }
        let appState = AppState(
            settingsStore: store,
            remotePushBackendClient: client
        )

        appState.openDeepLink(
            try XCTUnwrap(
                URL(string: "https://api.ghkdqhrbals.org/referrals/BS-ABCDEFGH")
            )
        )
        await appState.signInToCommunity(idToken: "google-token")
        let didFinishVerification = await waitUntil(maxAttempts: 250) {
            appState.referralNotice == .attributionPending
        }

        XCTAssertTrue(didFinishVerification)
        XCTAssertNotEqual(appState.referralNotice, .rewardApplied)
        XCTAssertEqual(appState.pendingReferralCode, "BS-ABCDEFGH")
        XCTAssertEqual(
            store.loadPendingReferralAttribution()?.state,
            .serverConfirmed
        )
        XCTAssertEqual(store.loadPendingReferralAttribution()?.accountID, 7)
    }

    func testStoredActiveAccountWaitsForAuthoritativeProfileBeforeRejectingReferralLink() async throws {
        let suiteName = "ActiveReferralAppStateTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = SettingsStore(
            defaults: defaults,
            usesSecureBackendIdentityStorage: false
        )
        store.saveIsCommunitySignedIn(true)
        store.saveRemotePushRegistration(Self.signedInRegistration)
        QuestionGenerationURLProtocol.responseDelayNanoseconds = 150_000_000
        let client = makeClient { request in
            XCTAssertEqual(request.url?.path, "/api/v1/profile")
            return Self.response(
                for: request,
                statusCode: 200,
                body: """
                {
                  "id": 7,
                  "displayName": "Existing-Buddy-0007",
                  "status": "ACTIVE",
                  "provider": "GOOGLE"
                }
                """
            )
        }
        let appState = AppState(
            settingsStore: store,
            remotePushBackendClient: client
        )

        appState.openDeepLink(
            try XCTUnwrap(URL(string: "buddystudy://referrals/BS-ABCDEFGH"))
        )

        XCTAssertNil(appState.referralNotice)
        XCTAssertEqual(appState.pendingReferralCode, "BS-ABCDEFGH")
        XCTAssertEqual(
            store.loadPendingReferralAttribution()?.state,
            .captured
        )
        XCTAssertFalse(appState.shouldPresentReferralLogin)
        let didResolveProfile = await waitUntil {
            appState.referralNotice == .existingAccount
        }

        XCTAssertTrue(didResolveProfile)
        XCTAssertEqual(appState.referralNotice, .existingAccount)
        XCTAssertNil(store.loadPendingReferralAttribution())
    }

    func testPendingTermsProfileUsesTermsSpecificReferralNotice() async throws {
        let suiteName = "PendingTermsReferralAppStateTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = SettingsStore(
            defaults: defaults,
            usesSecureBackendIdentityStorage: false
        )
        store.saveIsCommunitySignedIn(true)
        store.saveRemotePushRegistration(Self.signedInRegistration)
        let client = makeClient { request in
            XCTAssertEqual(request.url?.path, "/api/v1/profile")
            return Self.response(
                for: request,
                statusCode: 200,
                body: """
                {
                  "id": 8,
                  "displayName": "New-Buddy-0008",
                  "status": "PENDING_TERMS",
                  "provider": "GOOGLE"
                }
                """
            )
        }
        let appState = AppState(
            settingsStore: store,
            remotePushBackendClient: client
        )

        appState.openDeepLink(
            try XCTUnwrap(URL(string: "buddystudy://referrals/BS-ABCDEFGH"))
        )
        let didResolveProfile = await waitUntil {
            appState.referralNotice == .readyAfterTerms
        }

        XCTAssertTrue(didResolveProfile)
        XCTAssertEqual(store.loadPendingReferralAttribution()?.accountID, 8)
        XCTAssertFalse(appState.shouldPresentReferralLogin)
    }

    func testRelaunchRestoresAccountlessCapturedReferralUntilProfileIsAuthoritative() async throws {
        let suiteName = "AccountlessCapturedReferralRelaunchTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = SettingsStore(
            defaults: defaults,
            usesSecureBackendIdentityStorage: false
        )
        store.saveIsCommunitySignedIn(true)
        store.saveRemotePushRegistration(Self.signedInRegistration)
        store.savePendingReferralAttribution(
            PendingReferralAttribution(
                code: "BS-ABCDEFGH",
                source: .authentication,
                accountID: nil
            )
        )
        let client = makeClient { request in
            XCTAssertEqual(request.url?.path, "/api/v1/profile")
            return Self.pendingTermsProfileResponse(for: request)
        }
        let appState = AppState(
            settingsStore: store,
            remotePushBackendClient: client
        )

        XCTAssertNil(appState.referralNotice)
        XCTAssertEqual(appState.pendingReferralCode, "BS-ABCDEFGH")
        XCTAssertFalse(appState.shouldPresentReferralLogin)

        await appState.loadCommunityProfile()

        XCTAssertEqual(appState.referralNotice, .readyAfterTerms)
        XCTAssertEqual(store.loadPendingReferralAttribution()?.accountID, 7)
        XCTAssertEqual(store.loadPendingReferralAttribution()?.state, .captured)
    }

    func testRequiredTermsTerminalReferralFailureClearsPendingAttribution() async throws {
        let suiteName = "TerminalTermsReferralTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = SettingsStore(
            defaults: defaults,
            usesSecureBackendIdentityStorage: false
        )
        store.saveIsCommunitySignedIn(true)
        store.saveRemotePushRegistration(Self.signedInRegistration)
        store.savePendingReferralAttribution(
            PendingReferralAttribution(
                code: "BS-ABCDEFGH",
                source: .requiredTerms,
                accountID: 7
            )
        )
        let client = makeClient { request in
            switch (request.httpMethod, request.url?.path) {
            case ("GET", "/api/v1/profile"):
                return Self.pendingTermsProfileResponse(for: request)
            case ("POST", "/api/v1/referrals/redeem"):
                return Self.response(
                    for: request,
                    statusCode: 409,
                    body: """
                    {
                      "code": "REFERRAL_NOT_ELIGIBLE",
                      "message": "Referral is not eligible"
                    }
                    """
                )
            case ("GET", "/api/v1/referrals/me"):
                return Self.unredeemedReferralSummaryResponse(for: request)
            default:
                return Self.response(for: request, statusCode: 500, body: "{}")
            }
        }
        let appState = AppState(
            settingsStore: store,
            remotePushBackendClient: client
        )
        await appState.loadCommunityProfile()

        await appState.finishReferralOnboardingAfterRequiredTerms()

        XCTAssertNil(appState.pendingReferralCode)
        XCTAssertNil(store.loadPendingReferralAttribution())
        XCTAssertEqual(appState.referralNotice, .notEligible)
    }

    func testRequiredTermsTransientReferralFailureKeepsPendingAttribution() async throws {
        let suiteName = "TransientTermsReferralTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = SettingsStore(
            defaults: defaults,
            usesSecureBackendIdentityStorage: false
        )
        store.saveIsCommunitySignedIn(true)
        store.saveRemotePushRegistration(Self.signedInRegistration)
        store.savePendingReferralAttribution(
            PendingReferralAttribution(
                code: "BS-ABCDEFGH",
                source: .requiredTerms,
                accountID: 7
            )
        )
        let client = makeClient { request in
            switch (request.httpMethod, request.url?.path) {
            case ("GET", "/api/v1/profile"):
                return Self.pendingTermsProfileResponse(for: request)
            case ("POST", "/api/v1/referrals/redeem"),
                 ("GET", "/api/v1/referrals/me"):
                return Self.response(for: request, statusCode: 503, body: "{}")
            default:
                return Self.response(for: request, statusCode: 500, body: "{}")
            }
        }
        let appState = AppState(
            settingsStore: store,
            remotePushBackendClient: client
        )
        await appState.loadCommunityProfile()

        await appState.finishReferralOnboardingAfterRequiredTerms()

        XCTAssertEqual(appState.pendingReferralCode, "BS-ABCDEFGH")
        XCTAssertEqual(
            store.loadPendingReferralAttribution()?.state,
            .captured
        )
        XCTAssertEqual(appState.referralNotice, .attributionPending)
    }

    func testSuccessfulRedeemWaitsForFreshSummaryBeforeShowingReward() async throws {
        let suiteName = "UnconfirmedRedeemReferralTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = SettingsStore(
            defaults: defaults,
            usesSecureBackendIdentityStorage: false
        )
        store.saveIsCommunitySignedIn(true)
        store.saveRemotePushRegistration(Self.signedInRegistration)
        store.savePendingReferralAttribution(
            PendingReferralAttribution(
                code: "BS-ABCDEFGH",
                source: .requiredTerms,
                accountID: 7
            )
        )
        let client = makeClient { request in
            switch (request.httpMethod, request.url?.path) {
            case ("GET", "/api/v1/profile"):
                return Self.pendingTermsProfileResponse(for: request)
            case ("POST", "/api/v1/referrals/redeem"):
                return Self.redeemedReferralSummaryResponse(for: request)
            case ("GET", "/api/v1/referrals/me"):
                return Self.response(for: request, statusCode: 503, body: "{}")
            default:
                return Self.response(for: request, statusCode: 500, body: "{}")
            }
        }
        let appState = AppState(
            settingsStore: store,
            remotePushBackendClient: client
        )
        await appState.loadCommunityProfile()

        await appState.finishReferralOnboardingAfterRequiredTerms()

        XCTAssertEqual(appState.referralNotice, .attributionPending)
        XCTAssertNotEqual(appState.referralNotice, .rewardApplied)
        XCTAssertEqual(appState.pendingReferralCode, "BS-ABCDEFGH")
        XCTAssertEqual(
            store.loadPendingReferralAttribution()?.state,
            .serverConfirmed
        )
    }

    func testRequiredTermsReferralCompletionCannotRestoreNoticeAfterSignOut() async throws {
        let suiteName = "ReferralTermsSignOutRaceTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = SettingsStore(
            defaults: defaults,
            usesSecureBackendIdentityStorage: false
        )
        store.saveIsCommunitySignedIn(true)
        store.saveRemotePushRegistration(Self.signedInRegistration)
        store.savePendingReferralAttribution(
            PendingReferralAttribution(
                code: "BS-ABCDEFGH",
                source: .requiredTerms,
                accountID: 7
            )
        )
        QuestionGenerationURLProtocol.responseDelayHandler = { request in
            request.url?.path == "/api/v1/referrals/redeem" ? 150_000_000 : 0
        }
        let client = makeClient { request in
            switch (request.httpMethod, request.url?.path) {
            case ("GET", "/api/v1/profile"):
                return Self.pendingTermsProfileResponse(for: request)
            case ("POST", "/api/v1/referrals/redeem"):
                return Self.redeemedReferralSummaryResponse(for: request)
            default:
                return Self.response(for: request, statusCode: 204, body: "")
            }
        }
        let appState = AppState(
            settingsStore: store,
            remotePushBackendClient: client
        )
        await appState.loadCommunityProfile()
        let completion = Task { @MainActor in
            await appState.finishReferralOnboardingAfterRequiredTerms()
        }
        try? await Task.sleep(nanoseconds: 30_000_000)

        appState.signOutFromCommunity()
        await completion.value

        XCTAssertFalse(appState.isCommunitySessionActive)
        XCTAssertNil(store.loadPendingReferralAttribution())
        XCTAssertNil(appState.referralNotice)
    }

    func testActiveRelaunchReconcilesServerConfirmedReferralWithFreshSummary() async throws {
        let suiteName = "ConfirmedReferralRelaunchTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = SettingsStore(
            defaults: defaults,
            usesSecureBackendIdentityStorage: false
        )
        store.saveIsCommunitySignedIn(true)
        store.saveRemotePushRegistration(Self.signedInRegistration)
        store.savePendingReferralAttribution(
            PendingReferralAttribution(
                code: "BS-ABCDEFGH",
                source: .authentication,
                accountID: 7,
                state: .serverConfirmed
            )
        )
        let client = makeClient { request in
            switch (request.httpMethod, request.url?.path) {
            case ("GET", "/api/v1/profile"):
                return Self.activeProfileResponse(for: request)
            case ("GET", "/api/v1/referrals/me"):
                return Self.redeemedReferralSummaryResponse(for: request)
            default:
                return Self.response(for: request, statusCode: 500, body: "{}")
            }
        }
        let appState = AppState(
            settingsStore: store,
            remotePushBackendClient: client
        )

        await appState.loadCommunityProfile()
        let didReconcile = await waitUntil(maxAttempts: 250) {
            appState.referralNotice == .rewardApplied
        }

        XCTAssertTrue(didReconcile)
        XCTAssertNil(store.loadPendingReferralAttribution())
    }

    func testActiveRelaunchLetsServerDecideEligibilityForOldCapturedReferral() async throws {
        let suiteName = "CapturedReferralRelaunchTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = SettingsStore(
            defaults: defaults,
            usesSecureBackendIdentityStorage: false
        )
        store.saveIsCommunitySignedIn(true)
        store.saveRemotePushRegistration(Self.signedInRegistration)
        store.savePendingReferralAttribution(
            PendingReferralAttribution(
                code: "BS-ABCDEFGH",
                source: .requiredTerms,
                capturedAt: Date().addingTimeInterval(-72 * 60 * 60),
                accountID: 7
            )
        )
        let redeemRequestCount = LockedValue(0)
        let client = makeClient { request in
            switch (request.httpMethod, request.url?.path) {
            case ("GET", "/api/v1/profile"):
                return Self.activeProfileResponse(for: request)
            case ("POST", "/api/v1/referrals/redeem"):
                redeemRequestCount.set(redeemRequestCount.value + 1)
                return Self.redeemedReferralSummaryResponse(for: request)
            case ("GET", "/api/v1/referrals/me"):
                return Self.redeemedReferralSummaryResponse(for: request)
            default:
                return Self.response(for: request, statusCode: 500, body: "{}")
            }
        }
        let appState = AppState(
            settingsStore: store,
            remotePushBackendClient: client
        )

        await appState.loadCommunityProfile()
        let didRecover = await waitUntil(maxAttempts: 250) {
            appState.referralNotice == .rewardApplied
        }

        XCTAssertTrue(didRecover)
        XCTAssertEqual(redeemRequestCount.value, 1)
        XCTAssertNil(store.loadPendingReferralAttribution())
    }

    func testActiveRelaunchClearsReferralBoundToAnotherAccount() async throws {
        let suiteName = "MismatchedReferralRelaunchTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = SettingsStore(
            defaults: defaults,
            usesSecureBackendIdentityStorage: false
        )
        store.saveIsCommunitySignedIn(true)
        store.saveRemotePushRegistration(Self.signedInRegistration)
        store.savePendingReferralAttribution(
            PendingReferralAttribution(
                code: "BS-ABCDEFGH",
                source: .requiredTerms,
                accountID: 99
            )
        )
        let client = makeClient { request in
            XCTAssertEqual(request.url?.path, "/api/v1/profile")
            return Self.activeProfileResponse(for: request)
        }
        let appState = AppState(
            settingsStore: store,
            remotePushBackendClient: client
        )

        await appState.loadCommunityProfile()

        XCTAssertNil(store.loadPendingReferralAttribution())
        XCTAssertEqual(appState.referralNotice, .notEligible)
    }

    func testPendingTermsRelaunchDoesNotRebindReferralFromAnotherAccount() async throws {
        let suiteName = "MismatchedPendingTermsReferralTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = SettingsStore(
            defaults: defaults,
            usesSecureBackendIdentityStorage: false
        )
        store.saveIsCommunitySignedIn(true)
        store.saveRemotePushRegistration(Self.signedInRegistration)
        store.savePendingReferralAttribution(
            PendingReferralAttribution(
                code: "BS-ABCDEFGH",
                source: .requiredTerms,
                accountID: 99
            )
        )
        let client = makeClient { request in
            XCTAssertEqual(request.url?.path, "/api/v1/profile")
            return Self.pendingTermsProfileResponse(for: request)
        }
        let appState = AppState(
            settingsStore: store,
            remotePushBackendClient: client
        )

        await appState.loadCommunityProfile()

        XCTAssertNil(store.loadPendingReferralAttribution())
        XCTAssertNil(appState.pendingReferralCode)
        XCTAssertEqual(appState.referralNotice, .notEligible)
    }

    func testDelayedReferralSummaryCannotRestoreNoticeAfterSignOut() async throws {
        let suiteName = "ReferralSignOutRaceTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = SettingsStore(
            defaults: defaults,
            usesSecureBackendIdentityStorage: false
        )
        store.saveIsCommunitySignedIn(true)
        store.saveRemotePushRegistration(Self.signedInRegistration)
        store.savePendingReferralAttribution(
            PendingReferralAttribution(
                code: "BS-ABCDEFGH",
                source: .authentication,
                accountID: 7,
                state: .serverConfirmed
            )
        )
        QuestionGenerationURLProtocol.responseDelayHandler = { request in
            request.url?.path == "/api/v1/referrals/me" ? 150_000_000 : 0
        }
        let client = makeClient { request in
            switch (request.httpMethod, request.url?.path) {
            case ("GET", "/api/v1/profile"):
                return Self.activeProfileResponse(for: request)
            case ("GET", "/api/v1/referrals/me"):
                return Self.redeemedReferralSummaryResponse(for: request)
            case ("POST", "/api/v1/auth/logout"):
                return Self.response(for: request, statusCode: 204, body: "")
            default:
                return Self.response(for: request, statusCode: 500, body: "{}")
            }
        }
        let appState = AppState(
            settingsStore: store,
            remotePushBackendClient: client
        )
        await appState.loadCommunityProfile()
        try? await Task.sleep(nanoseconds: 30_000_000)

        appState.signOutFromCommunity()
        try? await Task.sleep(nanoseconds: 220_000_000)

        XCTAssertFalse(appState.isCommunitySessionActive)
        XCTAssertNil(store.loadPendingReferralAttribution())
        XCTAssertNil(appState.referralNotice)
    }

    func testDelayedProfileCannotReactivateSessionOrLoseReferralAfterSignOut() async throws {
        let suiteName = "ReferralProfileSignOutRaceTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = SettingsStore(
            defaults: defaults,
            usesSecureBackendIdentityStorage: false
        )
        store.saveIsCommunitySignedIn(true)
        store.saveRemotePushRegistration(Self.signedInRegistration)
        store.savePendingReferralAttribution(
            PendingReferralAttribution(
                code: "BS-ABCDEFGH",
                source: .authentication
            )
        )
        QuestionGenerationURLProtocol.responseDelayHandler = { request in
            request.url?.path == "/api/v1/profile" ? 150_000_000 : 0
        }
        let client = makeClient { request in
            if request.url?.path == "/api/v1/profile" {
                return Self.activeProfileResponse(for: request)
            }
            return Self.response(for: request, statusCode: 204, body: "")
        }
        let appState = AppState(
            settingsStore: store,
            remotePushBackendClient: client
        )
        let profileLoad = Task { @MainActor in
            await appState.loadCommunityProfile()
        }
        try? await Task.sleep(nanoseconds: 30_000_000)

        appState.signOutFromCommunity()
        await profileLoad.value

        XCTAssertFalse(appState.isCommunitySessionActive)
        XCTAssertNil(appState.communityProfile)
        XCTAssertEqual(store.loadPendingReferralAttribution()?.code, "BS-ABCDEFGH")
        XCTAssertTrue(appState.shouldPresentReferralLogin)
        XCTAssertNil(appState.referralNotice)
    }

    func testReferralNoticesAreLocalizedInKoreanEnglishAndJapanese() {
        let korean = AppStrings(language: .korean).referralRewardAppliedNotice
        let english = AppStrings(language: .english).referralRewardAppliedNotice
        let japanese = AppStrings(language: .japanese).referralRewardAppliedNotice

        XCTAssertNotEqual(korean, english)
        XCTAssertNotEqual(english, japanese)
        XCTAssertTrue(japanese.contains("Pro"))
        for language in AppLanguage.allCases {
            let strings = AppStrings(language: language)
            XCTAssertNotEqual(
                strings.referralInvitationReady,
                strings.referralReadyAfterTermsNotice
            )
        }
    }

    func testOpeningStudyOnlyPersistsSelectionWithoutUpdatingBackendSettings() async throws {
        let suiteName = "StudyNavigationSettingsTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer {
            defaults.removePersistentDomain(forName: suiteName)
        }
        let first = StudyCategory(id: "11", title: "Redis")
        let second = StudyCategory(id: "12", title: "Redis Streams")
        let store = SettingsStore(defaults: defaults, usesSecureBackendIdentityStorage: false)
        store.saveSettings(
            StudySettings(
                topic: first.title,
                difficulty: .intermediate,
                customPrompt: "",
                intervalMinutes: 30,
                studyCategories: [first, second],
                selectedStudyCategoryID: first.id
            )
        )
        store.saveRemotePushRegistration(Self.signedInRegistration)
        let requestedMethodsAndPaths = LockedValue<[String]>([])
        let client = makeClient { request in
            let requestDescription = "\(request.httpMethod ?? "") \(request.url?.path ?? "")"
            requestedMethodsAndPaths.set(requestedMethodsAndPaths.value + [requestDescription])
            switch request.url?.path {
            case "/api/v2/studies/12":
                return Self.response(
                    for: request,
                    statusCode: 200,
                    body: Self.nestedChildStudyDetailResponse
                )
            case "/api/v1/questions/quota":
                return Self.response(
                    for: request,
                    statusCode: 200,
                    body: Self.questionQuotaResponse
                )
            case "/api/v1/profile", "/api/v2/studies/12/learning-records", "/api/v2/studies/13/learning-records":
                return Self.treeOpeningResponse(for: request)
            default:
                return Self.response(for: request, statusCode: 500, body: "{}")
            }
        }
        let appState = AppState(settingsStore: store, remotePushBackendClient: client)

        appState.openStudyCategory(second.id)
        let didFinishOpening = await waitUntil {
            appState.homeStudyRoute?.categoryID == second.id
        }

        XCTAssertTrue(didFinishOpening)
        XCTAssertEqual(appState.settings.selectedStudyCategoryID, second.id)
        XCTAssertEqual(store.loadSettings().selectedStudyCategoryID, second.id)
        XCTAssertFalse(
            requestedMethodsAndPaths.value.contains(where: { $0.hasPrefix("PUT ") }),
            "Opening a study may preload its detail but must not persist backend schedule settings."
        )
    }

    func testOpeningNestedStudyRoutesToChildIdentifierWhenSettingsPersistOnlyTheRoot() async throws {
        let suiteName = "NestedStudyNavigationTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let databaseURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(suiteName).sqlite")
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: databaseURL)
        }

        let root = StudyCategory(id: "11", title: "Redis", difficulty: .level10)
        let store = SettingsStore(
            defaults: defaults,
            recordDatabaseURL: databaseURL,
            usesSecureBackendIdentityStorage: false
        )
        store.saveSettings(
            StudySettings(
                topic: root.title,
                difficulty: root.difficulty,
                customPrompt: StudySettings.defaultCustomPrompt,
                intervalMinutes: 30,
                studyCategories: [root],
                selectedStudyCategoryID: root.id
            )
        )
        store.saveRemotePushRegistration(Self.signedInRegistration)
        let client = makeClient { request in
            XCTAssertEqual(request.httpMethod, "GET")
            switch request.url?.path {
            case "/api/v2/studies":
                return Self.response(
                    for: request,
                    statusCode: 200,
                    body: Self.nestedStudyPageResponse
                )
            case "/api/v2/studies/12":
                return Self.response(
                    for: request,
                    statusCode: 200,
                    body: Self.nestedChildStudyDetailResponse
                )
            case "/api/v1/questions/quota":
                return Self.response(
                    for: request,
                    statusCode: 200,
                    body: Self.questionQuotaResponse
                )
            case "/api/v1/profile", "/api/v2/studies/12/learning-records", "/api/v2/studies/13/learning-records":
                return Self.treeOpeningResponse(for: request)
            default:
                return Self.response(for: request, statusCode: 500, body: "{}")
            }
        }
        let appState = AppState(settingsStore: store, remotePushBackendClient: client)

        await appState.refreshVisibleData()
        appState.openStudyCategory("12")
        let didFinishOpening = await waitUntil {
            appState.homeStudyRoute?.categoryID == "12"
        }

        XCTAssertTrue(didFinishOpening)
        XCTAssertEqual(appState.homeStudyRoute?.categoryID, "12")
        XCTAssertFalse(appState.homeStudyRoute?.showsTree ?? true)
        XCTAssertTrue(appState.homeStudyRoute?.isContentPrepared ?? false)
        XCTAssertEqual(
            store.loadSettings().selectedStudyCategoryID,
            root.id,
            "Opening a nested topic must not replace the persisted root-study selection."
        )
    }

    func testPreparingNestedStudyRequestsChildDetailWithoutFallingBackToRoot() async throws {
        let suiteName = "NestedStudyDetailTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let databaseURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(suiteName).sqlite")
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: databaseURL)
        }

        let root = StudyCategory(id: "11", title: "Redis", difficulty: .level10)
        let store = SettingsStore(
            defaults: defaults,
            recordDatabaseURL: databaseURL,
            usesSecureBackendIdentityStorage: false
        )
        store.saveSettings(
            StudySettings(
                topic: root.title,
                difficulty: root.difficulty,
                customPrompt: StudySettings.defaultCustomPrompt,
                intervalMinutes: 30,
                studyCategories: [root],
                selectedStudyCategoryID: root.id
            )
        )
        store.saveRemotePushRegistration(Self.signedInRegistration)
        let requestedPaths = LockedValue<[String]>([])
        let client = makeClient { request in
            let path = request.url?.path ?? ""
            requestedPaths.set(requestedPaths.value + [path])
            switch path {
            case "/api/v2/studies":
                return Self.response(
                    for: request,
                    statusCode: 200,
                    body: Self.nestedStudyPageResponse
                )
            case "/api/v2/studies/12":
                return Self.response(
                    for: request,
                    statusCode: 200,
                    body: Self.nestedChildStudyDetailResponse
                )
            case "/api/v2/studies/11":
                return Self.response(
                    for: request,
                    statusCode: 200,
                    body: Self.nestedRootStudyDetailResponse
                )
            default:
                return Self.response(for: request, statusCode: 500, body: "{}")
            }
        }
        let appState = AppState(settingsStore: store, remotePushBackendClient: client)

        await appState.refreshVisibleData()
        await appState.prepareStudyRoom(categoryID: "12")

        XCTAssertEqual(requestedPaths.value, ["/api/v2/studies", "/api/v2/studies/12"])
        let displayed = try XCTUnwrap(appState.studyRoomRecordForDisplay(categoryID: "12"))
        XCTAssertEqual(displayed.id, "latest-child-12")
        XCTAssertEqual(displayed.studyID, 12)
        XCTAssertEqual(displayed.topic, "메모리 관리와 만료 정책")
    }

    func testOpeningNestedStudyWaitsForDetailAndQuotaBeforePublishingPreparedRoute() async throws {
        let suiteName = "PreparedNestedStudyNavigationTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let databaseURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(suiteName).sqlite")
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: databaseURL)
        }

        let store = makeNestedStudyStore(
            defaults: defaults,
            databaseURL: databaseURL
        )
        let requestedPaths = LockedValue<[String]>([])
        let quotaResponseGate = QuestionGenerationResponseGate()
        let waitsForOpeningQuota = LockedValue(false)
        defer { quotaResponseGate.release() }
        let client = makeClient(beforeResponse: { request in
            if waitsForOpeningQuota.value, request.url?.path == "/api/v1/questions/quota" {
                await quotaResponseGate.wait()
            }
        }) { request in
            let path = request.url?.path ?? ""
            requestedPaths.set(requestedPaths.value + [path])
            switch path {
            case "/api/v2/studies":
                return Self.response(
                    for: request,
                    statusCode: 200,
                    body: Self.nestedStudyPageResponse
                )
            case "/api/v2/studies/12":
                return Self.response(
                    for: request,
                    statusCode: 200,
                    body: Self.nestedChildStudyDetailResponse
                )
            case "/api/v1/questions/quota":
                return Self.response(
                    for: request,
                    statusCode: 200,
                    body: Self.questionQuotaResponse
                )
            case "/api/v1/profile", "/api/v2/studies/12/learning-records", "/api/v2/studies/13/learning-records":
                return Self.treeOpeningResponse(for: request)
            default:
                return Self.response(for: request, statusCode: 500, body: "{}")
            }
        }
        let appState = AppState(settingsStore: store, remotePushBackendClient: client)
        await appState.refreshVisibleData()

        waitsForOpeningQuota.set(true)
        appState.openStudyCategory("12")

        XCTAssertNil(appState.homeStudyRoute)
        XCTAssertEqual(appState.openingStudyCategoryID, "12")

        let detailFinishedWhileQuotaWaits = await waitUntil {
            quotaResponseGate.isWaiting &&
                appState.studyRoomRecordForDisplay(categoryID: "12")?.id == "latest-child-12"
        }
        XCTAssertTrue(detailFinishedWhileQuotaWaits)
        XCTAssertTrue(requestedPaths.value.contains("/api/v2/studies/12"))
        XCTAssertNil(
            appState.homeStudyRoute,
            "The destination must remain hidden after detail finishes while quota is still loading."
        )
        quotaResponseGate.release()

        let didFinishOpening = await waitUntil {
            appState.homeStudyRoute?.categoryID == "12"
        }
        XCTAssertTrue(didFinishOpening)
        XCTAssertTrue(appState.homeStudyRoute?.isContentPrepared ?? false)
        XCTAssertNil(appState.openingStudyCategoryID)

        let detailRequestCountBeforePreparation = requestedPaths.value.filter {
            $0 == "/api/v2/studies/12"
        }.count
        await appState.prepareStudyRoom(
            categoryID: "12",
            shouldRefreshDetail: false
        )
        let detailRequestCountAfterPreparation = requestedPaths.value.filter {
            $0 == "/api/v2/studies/12"
        }.count

        XCTAssertEqual(detailRequestCountBeforePreparation, 1)
        XCTAssertEqual(
            detailRequestCountAfterPreparation,
            detailRequestCountBeforePreparation,
            "A prepared destination must not immediately request the same study detail again."
        )
    }

    func testTreePreparationWaitsForBothDetailAndQuotaWithoutReplacingTreeRoute() async throws {
        for delayedPath in ["/api/v2/studies/12", "/api/v1/questions/quota"] {
            let suiteName = "TreePreparationBarrierTests-\(UUID().uuidString)"
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
            let databaseURL = FileManager.default.temporaryDirectory.appendingPathComponent("\(suiteName).sqlite")
            defer {
                defaults.removePersistentDomain(forName: suiteName)
                try? FileManager.default.removeItem(at: databaseURL)
            }
            let store = makeNestedStudyStore(defaults: defaults, databaseURL: databaseURL)
            let finishedPaths = LockedValue<[String]>([])
            let client = makeClient { request in
                let path = request.url?.path ?? ""
                finishedPaths.set(finishedPaths.value + [path])
                return Self.treeOpeningResponse(for: request)
            }
            let appState = AppState(settingsStore: store, remotePushBackendClient: client)
            await appState.refreshVisibleData()
            let treeRoute = HomeStudyRoute(categoryID: "11", showsTree: true)
            appState.homeStudyRoute = treeRoute
            let delayedRequestStarted = LockedValue(false)
            QuestionGenerationURLProtocol.responseDelayHandler = { request in
                guard request.url?.path == delayedPath else { return 0 }
                delayedRequestStarted.set(true)
                return 250_000_000
            }
            var didFinishPreparation = false
            let preparation = Task { @MainActor in
                let ready = await appState.prepareStudyRoomForOpening(categoryID: "12")
                didFinishPreparation = true
                return ready
            }
            let didStartDelayedRequest = await waitUntil { delayedRequestStarted.value }
            XCTAssertTrue(didStartDelayedRequest)
            try await Task.sleep(nanoseconds: 60_000_000)
            XCTAssertFalse(didFinishPreparation, "The tree must stay visible while \(delayedPath) is loading.")
            XCTAssertEqual(appState.homeStudyRoute, treeRoute)
            let otherPath = delayedPath == "/api/v2/studies/12"
                ? "/api/v1/questions/quota" : "/api/v2/studies/12"
            XCTAssertTrue(finishedPaths.value.contains(otherPath))

            let ready = await preparation.value
            XCTAssertTrue(ready)
            XCTAssertEqual(appState.homeStudyRoute, treeRoute, "Preparing a tree destination must preserve its parent route.")
            XCTAssertEqual(appState.studyRoomRecordForDisplay(categoryID: "12")?.id, "latest-child-12")
            QuestionGenerationURLProtocol.responseDelayHandler = nil
        }
    }

    func testColdStartTreePreparationResolvesProfileBeforeLoadingLearningHistory() async throws {
        let suiteName = "TreePreparationProfileBarrierTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let databaseURL = FileManager.default.temporaryDirectory.appendingPathComponent("\(suiteName).sqlite")
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: databaseURL)
        }
        let store = makeNestedStudyStore(defaults: defaults, databaseURL: databaseURL)
        let requestedPaths = LockedValue<[String]>([])
        let client = makeClient { request in Self.treeOpeningResponse(for: request) }
        let appState = AppState(settingsStore: store, remotePushBackendClient: client)
        await appState.refreshVisibleData()
        XCTAssertTrue(appState.isCommunitySessionActive)
        XCTAssertNil(appState.communityProfile, "A restored signed-in session starts before its profile resolves.")
        XCTAssertNil(appState.studyLearningRecordsIdentity)
        let treeRoute = HomeStudyRoute(categoryID: "11", showsTree: true)
        appState.homeStudyRoute = treeRoute
        QuestionGenerationURLProtocol.responseDelayHandler = { request in
            let path = request.url?.path ?? ""
            requestedPaths.set(requestedPaths.value + [path])
            switch path {
            case "/api/v1/profile": return 250_000_000
            case "/api/v2/studies/12/learning-records": return 150_000_000
            default: return 0
            }
        }
        var didFinishPreparation = false
        let preparation = Task { @MainActor in
            let ready = await appState.prepareStudyRoomForOpening(categoryID: "12")
            didFinishPreparation = true
            return ready
        }
        let didStartProfile = await waitUntil { requestedPaths.value.contains("/api/v1/profile") }
        XCTAssertTrue(didStartProfile)
        XCTAssertFalse(didFinishPreparation)
        XCTAssertFalse(requestedPaths.value.contains("/api/v2/studies/12/learning-records"))
        XCTAssertEqual(appState.homeStudyRoute, treeRoute)

        let didStartHistory = await waitUntil {
            requestedPaths.value.contains("/api/v2/studies/12/learning-records")
        }
        XCTAssertTrue(didStartHistory)
        XCTAssertEqual(appState.communityProfile?.id, 7)
        XCTAssertFalse(didFinishPreparation, "Resolving the profile alone must not bypass the initial history load.")
        let ready = await preparation.value
        XCTAssertTrue(ready)
        XCTAssertEqual(appState.homeStudyRoute, treeRoute)
        let loader = try XCTUnwrap(appState.makeStudyLearningRecordsLoader(studyID: 12, scope: .node))
        XCTAssertNotNil(loader.cachedPage(nil))
        XCTAssertEqual(requestedPaths.value.filter { $0 == "/api/v1/profile" }.count, 1)
        XCTAssertEqual(requestedPaths.value.filter { $0 == "/api/v2/studies/12/learning-records" }.count, 1)
    }

    func testColdStartProfileFailureKeepsStudyDestinationClosed() async throws {
        let suiteName = "TreePreparationProfileFailureTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let databaseURL = FileManager.default.temporaryDirectory.appendingPathComponent("\(suiteName).sqlite")
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: databaseURL)
        }
        let store = makeNestedStudyStore(defaults: defaults, databaseURL: databaseURL)
        let requestedPaths = LockedValue<[String]>([])
        let client = makeClient { request in
            let path = request.url?.path ?? ""
            requestedPaths.set(requestedPaths.value + [path])
            if path == "/api/v1/profile" {
                return Self.response(for: request, statusCode: 503, body: "{}")
            }
            return Self.treeOpeningResponse(for: request)
        }
        let appState = AppState(settingsStore: store, remotePushBackendClient: client)
        await appState.refreshVisibleData()
        XCTAssertTrue(appState.isCommunitySessionActive)
        XCTAssertNil(appState.communityProfile)
        let treeRoute = HomeStudyRoute(categoryID: "11", showsTree: true)
        appState.homeStudyRoute = treeRoute

        let ready = await appState.prepareStudyRoomForOpening(categoryID: "12")

        XCTAssertFalse(ready)
        XCTAssertEqual(appState.homeStudyRoute, treeRoute)
        XCTAssertNil(appState.communityProfile)
        XCTAssertTrue(requestedPaths.value.contains("/api/v1/profile"))
        XCTAssertFalse(requestedPaths.value.contains("/api/v2/studies/12"))
        XCTAssertFalse(requestedPaths.value.contains("/api/v2/studies/12/learning-records"))
    }

    func testTreePreparationWaitsForInitialLearningHistoryBeforeBecomingReady() async throws {
        let suiteName = "TreePreparationHistoryTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let databaseURL = FileManager.default.temporaryDirectory.appendingPathComponent("\(suiteName).sqlite")
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: databaseURL)
        }
        let store = makeNestedStudyStore(defaults: defaults, databaseURL: databaseURL)
        let historyRequestCount = LockedRequestCounter()
        let client = makeClient { request in
            if request.url?.path == "/api/v2/studies/12/learning-records" {
                historyRequestCount.increment()
            }
            return Self.treeOpeningResponse(for: request)
        }
        let appState = AppState(settingsStore: store, remotePushBackendClient: client)
        await appState.refreshVisibleData()
        appState.communityProfile = CommunityUserProfile(
            id: 7, displayName: "Learner", status: "ACTIVE", provider: "GOOGLE", bio: "", avatarURL: nil
        )
        XCTAssertNotNil(appState.studyLearningRecordsIdentity)
        let historyStarted = LockedValue(false)
        QuestionGenerationURLProtocol.responseDelayHandler = { request in
            guard request.url?.path == "/api/v2/studies/12/learning-records" else { return 0 }
            historyStarted.set(true)
            return 250_000_000
        }
        var didFinishPreparation = false
        let preparation = Task { @MainActor in
            let ready = await appState.prepareStudyRoomForOpening(categoryID: "12")
            didFinishPreparation = true
            return ready
        }
        let didStartHistory = await waitUntil { historyStarted.value }
        XCTAssertTrue(didStartHistory)
        let didPrepareDetail = await waitUntil {
            appState.studyRoomRecordForDisplay(categoryID: "12") != nil
        }
        XCTAssertTrue(didPrepareDetail)
        XCTAssertFalse(didFinishPreparation, "The first history page must settle before the destination is ready.")
        let ready = await preparation.value
        XCTAssertTrue(ready)
        XCTAssertEqual(historyRequestCount.value, 1)
        let loader = try XCTUnwrap(appState.makeStudyLearningRecordsLoader(studyID: 12, scope: .node))
        XCTAssertNotNil(loader.cachedPage(nil), "The new screen must be able to render the prepared history immediately.")
    }

    func testTreePreparationReturnsFalseWhenStudyDetailFails() async throws {
        let suiteName = "TreePreparationFailureTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let databaseURL = FileManager.default.temporaryDirectory.appendingPathComponent("\(suiteName).sqlite")
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: databaseURL)
        }
        let store = makeNestedStudyStore(defaults: defaults, databaseURL: databaseURL)
        let client = makeClient { request in
            if request.url?.path == "/api/v2/studies/12" {
                return Self.response(for: request, statusCode: 503, body: "{}")
            }
            return Self.treeOpeningResponse(for: request)
        }
        let appState = AppState(settingsStore: store, remotePushBackendClient: client)
        await appState.refreshVisibleData()
        let treeRoute = HomeStudyRoute(categoryID: "11", showsTree: true)
        appState.homeStudyRoute = treeRoute

        let ready = await appState.prepareStudyRoomForOpening(categoryID: "12")

        XCTAssertFalse(ready)
        XCTAssertEqual(appState.homeStudyRoute, treeRoute)
        XCTAssertNil(appState.studyRoomRecordForDisplay(categoryID: "12"))
    }

    func testCanceledTreePreparationCannotApplyLateStudyDetailOrBecomeReady() async throws {
        let suiteName = "TreePreparationCancellationTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let databaseURL = FileManager.default.temporaryDirectory.appendingPathComponent("\(suiteName).sqlite")
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: databaseURL)
        }
        let store = makeNestedStudyStore(defaults: defaults, databaseURL: databaseURL)
        let client = makeClient { request in Self.treeOpeningResponse(for: request) }
        let appState = AppState(settingsStore: store, remotePushBackendClient: client)
        await appState.refreshVisibleData()
        let treeRoute = HomeStudyRoute(categoryID: "11", showsTree: true)
        appState.homeStudyRoute = treeRoute
        let detailStarted = LockedValue(false)
        QuestionGenerationURLProtocol.responseDelayHandler = { request in
            guard request.url?.path == "/api/v2/studies/12" else { return 0 }
            detailStarted.set(true)
            return 200_000_000
        }
        let preparation = Task { @MainActor in
            await appState.prepareStudyRoomForOpening(categoryID: "12")
        }
        let didStartDetail = await waitUntil { detailStarted.value }
        XCTAssertTrue(didStartDetail)
        preparation.cancel()
        let ready = await preparation.value
        XCTAssertFalse(ready)
        try await Task.sleep(nanoseconds: 250_000_000)

        XCTAssertEqual(appState.homeStudyRoute, treeRoute)
        XCTAssertNil(appState.studyRoomRecordForDisplay(categoryID: "12"))
        XCTAssertFalse(appState.studyRecords.contains { $0.id == "latest-child-12" })
    }

    func testPreparedTreeQuestionRestoresEditableDraftWithoutSubmittingOrReplacingOtherDrafts() async throws {
        let suiteName = "TreePreparationDraftTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let databaseURL = FileManager.default.temporaryDirectory.appendingPathComponent("\(suiteName).sqlite")
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: databaseURL)
        }
        let store = makeNestedStudyStore(defaults: defaults, databaseURL: databaseURL)
        let pendingQuestion = QuestionItem(
            question: "Redis의 만료 정책을 설명하세요.", expectedAnswerHint: nil,
            createdAt: Date(timeIntervalSince1970: 1_786_492_860)
        )
        let pendingRecord = StudyRecord(
            id: "pending-child-12", studyID: 12, question: pendingQuestion,
            topic: "메모리 관리와 만료 정책", difficulty: .level2, questionStatus: .ungraded
        )
        let otherRecord = StudyRecord(
            id: "another-draft", studyID: 11,
            question: QuestionItem(question: "Redis의 장점은?", expectedAnswerHint: nil, createdAt: Date()),
            topic: "Redis", difficulty: .level10, questionStatus: .ungraded
        )
        let draft = "TTL이 끝난 키를 제거하고, 추가로 설명할 내용이 있습니다."
        store.saveStudyRecord(pendingRecord)
        store.saveStudyRecord(otherRecord)
        store.saveAnswerDraft(draft, recordID: pendingRecord.id)
        store.saveAnswerDraft("다른 질문에서 작성하던 답변", recordID: otherRecord.id)
        store.saveQuestion(pendingQuestion)
        store.saveLastAnswer(draft)
        let client = makeClient { request in
            if request.url?.path == "/api/v2/studies/12" {
                return Self.response(for: request, statusCode: 200, body: Self.nestedPendingChildStudyDetailResponse)
            }
            return Self.treeOpeningResponse(for: request)
        }
        let appState = AppState(settingsStore: store, remotePushBackendClient: client)
        await appState.refreshVisibleData()

        let ready = await appState.prepareStudyRoomForOpening(categoryID: "12")

        XCTAssertTrue(ready)
        let record = try XCTUnwrap(appState.studyRoomRecordForDisplay(categoryID: "12"))
        XCTAssertEqual(record.id, pendingRecord.id)
        XCTAssertEqual(appState.answerDraft(for: record), draft)
        XCTAssertTrue(StudyAnswerPresentationPolicy.shouldShowEditor(for: record))
        XCTAssertNil(StudyAnswerPresentationPolicy.submittedAnswer(for: record))
        XCTAssertNil(record.answer)
        XCTAssertNil(record.gradingRequestID)
        XCTAssertEqual(store.loadAnswerDraft(recordID: otherRecord.id), "다른 질문에서 작성하던 답변")
        XCTAssertNil(store.loadStudyRecords().first { $0.id == otherRecord.id }?.answer)
    }

    func testMyStudiesQuestionActionRequestsOnlyTheChosenTopicAfterOpening() async throws {
        let suite = "StudyAddMenu-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let databaseURL = FileManager.default.temporaryDirectory.appendingPathComponent("\(suite).sqlite")
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: databaseURL)
        }
        let store = makeNestedStudyStore(defaults: defaults, databaseURL: databaseURL)
        let posts = LockedValue<[String]>([])
        let client = makeClient { request in
            let path = request.url?.path ?? ""
            if request.httpMethod == "POST" {
                posts.set(posts.value + [path])
                return Self.response(for: request, statusCode: 403, body: """
                    {"code":"QUOTA_EXCEEDED","numericCode":305,"message":"Monthly question limit reached.","status":403}
                    """)
            }
            return Self.treeOpeningResponse(for: request)
        }
        let appState = AppState(settingsStore: store, remotePushBackendClient: client)
        await appState.refreshVisibleData()
        appState.openStudyCategory("12", requestingQuestion: true)
        XCTAssertTrue(posts.value.isEmpty)
        let finished = await waitUntil { !posts.value.isEmpty && !appState.isGeneratingQuestion }
        XCTAssertTrue(finished)
        XCTAssertEqual(appState.homeStudyRoute?.categoryID, "12")
        XCTAssertEqual(posts.value, ["/api/v1/studies/12/questions"])
        XCTAssertEqual(store.loadSettings().selectedStudyCategoryID, "11")
    }

    func testRapidSecondStudySelectionCannotBeOverwrittenByStaleFirstPreload() async throws {
        let suiteName = "RapidNestedStudyNavigationTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let databaseURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(suiteName).sqlite")
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: databaseURL)
        }

        let store = makeNestedStudyStore(
            defaults: defaults,
            databaseURL: databaseURL
        )
        let client = makeClient { request in
            XCTAssertEqual(request.httpMethod, "GET")
            switch request.url?.path {
            case "/api/v2/studies":
                return Self.response(
                    for: request,
                    statusCode: 200,
                    body: Self.nestedStudyPageWithSecondChildResponse
                )
            case "/api/v2/studies/12":
                return Self.response(
                    for: request,
                    statusCode: 200,
                    body: Self.nestedChildStudyDetailResponse
                )
            case "/api/v2/studies/13":
                return Self.response(
                    for: request,
                    statusCode: 200,
                    body: Self.secondNestedChildStudyDetailResponse
                )
            case "/api/v1/questions/quota":
                return Self.response(
                    for: request,
                    statusCode: 200,
                    body: Self.questionQuotaResponse
                )
            case "/api/v1/profile", "/api/v2/studies/12/learning-records", "/api/v2/studies/13/learning-records":
                return Self.treeOpeningResponse(for: request)
            default:
                return Self.response(for: request, statusCode: 500, body: "{}")
            }
        }
        let appState = AppState(settingsStore: store, remotePushBackendClient: client)
        await appState.refreshVisibleData()

        QuestionGenerationURLProtocol.responseDelayHandler = { request in
            switch request.url?.path {
            case "/api/v2/studies/12": 350_000_000
            case "/api/v2/studies/13": 30_000_000
            case "/api/v1/questions/quota": 30_000_000
            default: 0
            }
        }

        appState.openStudyCategory("12", requestingQuestion: true)
        try await Task.sleep(nanoseconds: 20_000_000)
        appState.openStudyCategory("13")

        XCTAssertEqual(appState.openingStudyCategoryID, "13")
        let didOpenSecondSelection = await waitUntil {
            appState.homeStudyRoute?.categoryID == "13"
        }
        XCTAssertTrue(didOpenSecondSelection)
        XCTAssertTrue(appState.homeStudyRoute?.isContentPrepared ?? false)

        try await Task.sleep(nanoseconds: 450_000_000)
        XCTAssertEqual(
            appState.homeStudyRoute?.categoryID,
            "13",
            "A slower, cancelled preload must never replace the user's newer selection."
        )
    }

    func testDeletingStudyCategoryPreservesItsStudyRecords() throws {
        let suiteName = "StudyDeletionRecordLifecycleTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let databaseURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(suiteName).sqlite")
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: databaseURL)
        }

        let store = SettingsStore(
            defaults: defaults,
            recordDatabaseURL: databaseURL,
            usesSecureBackendIdentityStorage: false
        )
        store.saveSettings(
            StudySettings(
                topic: "Redis",
                difficulty: .level6,
                customPrompt: "짧게",
                intervalMinutes: 15,
                studyCategories: [StudyCategory(id: "42", title: "Redis", difficulty: .level6)],
                selectedStudyCategoryID: "42"
            )
        )
        let record = StudyRecord(
            id: "record-42",
            studyID: 42,
            question: QuestionItem(
                question: "Redis Stream의 consumer group을 설명하세요.",
                expectedAnswerHint: nil,
                createdAt: Date()
            ),
            answer: "여러 consumer가 메시지를 분담해 처리합니다.",
            topic: "Redis",
            difficulty: .level6,
            answeredAt: Date()
        )
        store.saveStudyRecord(record)
        let appState = AppState(settingsStore: store)

        appState.deleteStudyCategory(id: "42")

        XCTAssertTrue(appState.settings.studyCategories.isEmpty)
        XCTAssertEqual(appState.studyRecords.map(\.id), [record.id])
        XCTAssertEqual(store.loadStudyRecords().map(\.id), [record.id])
    }

    func testAutosavingStudyRoomDraftDoesNotPromoteItToSubmittedAnswer() {
        let suiteName = "AnswerDraftFlowTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer {
            defaults.removePersistentDomain(forName: suiteName)
        }

        let store = SettingsStore(defaults: defaults)
        let settings = StudySettings(
            topic: "운영체제",
            difficulty: .intermediate,
            customPrompt: "짧게",
            intervalMinutes: 15
        )
        let question = QuestionItem(
            question: "프로세스와 스레드의 차이는?",
            expectedAnswerHint: nil,
            createdAt: Date()
        )
        store.appendStudyRecord(question: question, settings: settings)
        let record = store.loadStudyRecords()[0]
        let appState = AppState(settingsStore: store)

        appState.updateAnswer(
            "작성 중인 답변은 아직 제출된 답변이 아닙니다.",
            for: record
        )
        appState.flushPendingAnswerDraftSave()

        let persistedRecord = store.loadStudyRecords()[0]
        XCTAssertNil(persistedRecord.answer)
        XCTAssertEqual(
            store.loadAnswerDraft(recordID: record.id),
            "작성 중인 답변은 아직 제출된 답변이 아닙니다."
        )
        XCTAssertEqual(
            appState.answerDraft(for: persistedRecord),
            "작성 중인 답변은 아직 제출된 답변이 아닙니다."
        )
        XCTAssertTrue(StudyAnswerPresentationPolicy.shouldShowEditor(for: persistedRecord))
    }

    func testReopeningPendingRecordRestoresDraftWithoutShowingSubmittedMessage() {
        let suiteName = "AnswerDraftRestoreTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer {
            defaults.removePersistentDomain(forName: suiteName)
        }

        let store = SettingsStore(defaults: defaults)
        let settings = StudySettings(
            topic: "네트워크",
            difficulty: .level5,
            customPrompt: "짧게",
            intervalMinutes: 15
        )
        let question = QuestionItem(
            question: "TCP 흐름 제어를 설명하세요.",
            expectedAnswerHint: nil,
            createdAt: Date()
        )
        store.appendStudyRecord(question: question, settings: settings)
        let record = store.loadStudyRecords()[0]
        store.saveAnswerDraft("수신 윈도우를 기준으로 전송량을 조절합니다.", recordID: record.id)
        let appState = AppState(settingsStore: store)

        appState.selectStudyRecord(record)

        XCTAssertEqual(appState.lastAnswer, "수신 윈도우를 기준으로 전송량을 조절합니다.")
        XCTAssertEqual(
            appState.answerDraft(for: appState.studyRecords.first),
            "수신 윈도우를 기준으로 전송량을 조절합니다."
        )
        XCTAssertNil(appState.studyRecords.first?.answer)
        XCTAssertTrue(StudyAnswerPresentationPolicy.shouldShowEditor(for: appState.studyRecords.first))
    }

    func testPersistedGradingRequestHidesEditorEvenWhenResponseOmitsAnswer() {
        let record = StudyRecord(
            id: "record-grading",
            question: QuestionItem(
                question: "왜 멱등성이 필요한가요?",
                expectedAnswerHint: nil,
                createdAt: Date()
            ),
            topic: "분산 시스템",
            difficulty: .intermediate,
            gradingRequestID: "grading-request",
            gradingStatus: .queued,
            questionStatus: .grading
        )

        XCTAssertEqual(
            StudyAnswerPresentationPolicy.state(for: record),
            .grading(.queued)
        )
        XCTAssertFalse(StudyAnswerPresentationPolicy.shouldShowEditor(for: record))
    }

    func testAlreadySubmittedAnswerIsRejectedBeforeAnotherRequest() async throws {
        let suiteName = "DuplicateAnswerTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let databaseURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(suiteName).sqlite")
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: databaseURL)
        }
        let requests = LockedRequestCounter()
        let client = makeClient { request in
            requests.increment()
            return Self.response(for: request, statusCode: 500, body: "{}")
        }
        let store = SettingsStore(
            defaults: defaults,
            recordDatabaseURL: databaseURL,
            usesSecureBackendIdentityStorage: false
        )
        let record = StudyRecord(
            id: "record-submitted",
            question: QuestionItem(
                question: "중복 요청은 왜 위험한가요?",
                expectedAnswerHint: nil,
                createdAt: Date()
            ),
            answer: "부작용이 두 번 실행될 수 있습니다.",
            topic: "API",
            difficulty: .intermediate,
            answeredAt: Date(),
            gradingRequestID: "grading-submitted",
            gradingStatus: .queued
        )
        store.saveStudyRecord(record)
        let appState = AppState(settingsStore: store, remotePushBackendClient: client)

        await appState.gradeStudyRoomRecord(
            record,
            answer: "답변을 바꿔서 다시 제출합니다."
        )

        XCTAssertEqual(requests.value, 0)
        XCTAssertEqual(appState.errorMessage, appState.strings.answerAlreadySubmitted)
        XCTAssertEqual(store.loadStudyRecords().first?.answer, record.answer)
    }

    func testLeavingDuringSubmissionKeepsRequestAliveUntilAnswerIsPersisted() async throws {
        let suiteName = "InFlightAnswerSubmissionTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let databaseURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(suiteName).sqlite")
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: databaseURL)
        }
        let question = QuestionItem(
            question: "트랜잭션 격리가 필요한 이유는?",
            expectedAnswerHint: nil,
            createdAt: Date(timeIntervalSince1970: 1_753_660_800)
        )
        let submittedAnswer = "동시 변경의 일관성을 지키기 위해서입니다."
        QuestionGenerationURLProtocol.responseDelayNanoseconds = 100_000_000
        let client = makeClient { request in
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.url?.path, "/api/v1/records/record-in-flight/answer")
            return Self.response(
                for: request,
                statusCode: 200,
                body: """
                {
                  "id": "record-in-flight",
                  "question": {
                    "question": "트랜잭션 격리가 필요한 이유는?",
                    "expectedAnswerHint": null,
                    "createdAt": "2025-07-28T00:00:00Z"
                  },
                  "answer": "\(submittedAnswer)",
                  "topic": "데이터베이스",
                  "difficulty": 5,
                  "answeredAt": "2025-07-28T00:01:00Z",
                  "gradingRequestId": "grading-in-flight",
                  "correlationId": "grading-in-flight",
                  "gradingStatus": "QUEUED",
                  "gradingLastEventId": 1,
                  "questionStatus": "GRADING"
                }
                """
            )
        }
        let store = SettingsStore(
            defaults: defaults,
            recordDatabaseURL: databaseURL,
            usesSecureBackendIdentityStorage: false
        )
        store.saveRemotePushRegistration(Self.signedInRegistration)
        let record = StudyRecord(
            id: "record-in-flight",
            question: question,
            topic: "데이터베이스",
            difficulty: .intermediate
        )
        store.saveStudyRecord(record)
        store.saveAnswerDraft(submittedAnswer, recordID: record.id)
        let appState = AppState(settingsStore: store, remotePushBackendClient: client)
        let ownerID = "study-view-owner"

        let submission = Task { @MainActor in
            await appState.gradeStudyRoomRecord(
                record,
                answer: submittedAnswer,
                pollingOwnerID: ownerID
            )
        }
        try await Task.sleep(nanoseconds: 20_000_000)
        appState.cancelAnswerGradingPolling(
            ownerID: ownerID,
            reason: "study-view-disappeared"
        )
        await submission.value

        let persisted = try XCTUnwrap(
            store.loadStudyRecords().first(where: { $0.id == record.id })
        )
        XCTAssertEqual(persisted.answer, submittedAnswer)
        XCTAssertEqual(persisted.gradingRequestID, "grading-in-flight")
        XCTAssertEqual(persisted.correlationID, "grading-in-flight")
        XCTAssertEqual(persisted.gradingLastEventID, 1)
        XCTAssertEqual(persisted.gradingStatus, .queued)
        XCTAssertEqual(persisted.questionStatus, .grading)
        XCTAssertTrue(
            store.loadAnswerDraft(recordID: record.id)
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .isEmpty
        )
        XCTAssertFalse(StudyAnswerPresentationPolicy.shouldShowEditor(for: persisted))
        XCTAssertTrue(appState.isAnswerGradingInProgress(for: persisted))
    }

    func testDeletedRecordIsNotReinsertedIntoAllStudiesByStaleCommunityPage() {
        let deletedQuestion = CommunityQuestion(
            id: "record-42",
            question: "삭제된 기록",
            answer: "삭제된 답변",
            gradingResult: GradingResult(
                score: 80,
                isCorrect: true,
                feedback: "좋아요.",
                explanation: "설명"
            ),
            topic: "Swift",
            difficultyLevel: 5,
            status: "GRADED",
            source: "STUDY",
            createdAt: Date(timeIntervalSince1970: 1_000),
            answeredAt: Date(timeIntervalSince1970: 1_100),
            author: nil
        )
        let response = CommunityQuestionsResponse(
            questions: [deletedQuestion],
            totalCount: 1,
            limit: 20,
            offset: 0
        )
        var state = CommunityFeedStateStore()
        state.applyPage(response, offset: 0, reset: true)

        state.removeQuestion(id: deletedQuestion.id)
        state.applyPage(response, offset: 0, reset: true)

        XCTAssertFalse(state.questions.contains { $0.id == deletedQuestion.id })
        XCTAssertEqual(state.totalCount, 0)
    }

    func testClearedRecordsAreNotReinsertedIntoAllStudiesByStaleCommunityPage() {
        let questions = (1...3).map { index in
            CommunityQuestion(
                id: "record-\(index)",
                question: "삭제된 기록 \(index)",
                answer: "삭제된 답변",
                gradingResult: nil,
                topic: "Swift",
                difficultyLevel: 5,
                status: "GRADED",
                source: "STUDY",
                createdAt: Date(timeIntervalSince1970: TimeInterval(index)),
                answeredAt: nil,
                author: nil
            )
        }
        let response = CommunityQuestionsResponse(
            questions: questions,
            totalCount: questions.count,
            limit: 20,
            offset: 0
        )
        var state = CommunityFeedStateStore()
        state.applyPage(response, offset: 0, reset: true)

        state.removeQuestions(ids: Set(questions.map(\.id)))
        state.applyPage(response, offset: 0, reset: true)

        XCTAssertTrue(state.questions.isEmpty)
        XCTAssertEqual(state.totalCount, 0)
    }

    func testAllStudiesKeepsOnlySuccessfullyGradedQuestions() {
        let questions = ["GRADED", "FAILED", "GRADING", "UNGRADED"].enumerated().map { index, status in
            CommunityQuestion(
                id: "record-\(index)",
                question: "Question \(index)",
                answer: "Answer \(index)",
                gradingResult: nil,
                topic: "Swift",
                difficultyLevel: 5,
                status: status,
                source: "STUDY",
                createdAt: Date(timeIntervalSince1970: TimeInterval(index)),
                answeredAt: Date(timeIntervalSince1970: TimeInterval(index + 10)),
                author: nil
            )
        }
        let response = CommunityQuestionsResponse(
            questions: questions,
            totalCount: questions.count,
            limit: 20,
            offset: 0
        )
        var state = CommunityFeedStateStore()

        state.applyPage(response, offset: 0, reset: true)

        XCTAssertEqual(state.questions.map(\.status), ["GRADED"])
        XCTAssertEqual(state.totalCount, 1)
        XCTAssertEqual(state.offset, 4)
    }

    func testLikedQuestionsStateRemovesUnlikeWithoutSkippingShiftedPage() {
        func question(_ id: String) -> CommunityQuestion {
            CommunityQuestion(
                id: id,
                question: "Question \(id)",
                answer: "Answer",
                gradingResult: nil,
                topic: "Swift",
                difficultyLevel: 5,
                status: "GRADED",
                source: "STUDY",
                createdAt: Date(),
                answeredAt: Date(),
                author: nil,
                likeCount: 1,
                isLikedByMe: true
            )
        }

        var state = LikedQuestionsStateStore()
        state.applyPage(
            CommunityQuestionsResponse(
                questions: [question("1"), question("2")],
                totalCount: 3,
                limit: 20,
                offset: 0
            ),
            offset: 0,
            reset: true
        )

        state.removeQuestion(id: "1")

        XCTAssertEqual(state.questions.map(\.id), ["2"])
        XCTAssertEqual(state.totalCount, 2)
        XCTAssertEqual(state.offset, 1)

        state.applyPage(
            CommunityQuestionsResponse(
                questions: [question("3")],
                totalCount: 2,
                limit: 20,
                offset: 1
            ),
            offset: 1,
            reset: false
        )

        XCTAssertEqual(state.questions.map(\.id), ["2", "3"])
        XCTAssertEqual(state.offset, 2)
        XCTAssertFalse(state.canLoadMore())
    }

    func testLikeRequestTokenFromOldIdentityCannotClearNewIdentityRequest() throws {
        var requests = CommunityQuestionLikeRequestStore()
        let oldRequestID = try XCTUnwrap(requests.begin(questionID: "shared-question"))

        requests.reset()
        let newRequestID = try XCTUnwrap(requests.begin(questionID: "shared-question"))
        requests.finish(questionID: "shared-question", requestID: oldRequestID)

        XCTAssertTrue(requests.isCurrent(questionID: "shared-question", requestID: newRequestID))
        XCTAssertTrue(requests.contains(questionID: "shared-question"))
    }

    func testPublicQuestionShareLinksUseCanonicalHTTPSAndRejectLookalikesAndPrivateRoutes() throws {
        for language in AppLanguage.allCases {
            let link = try XCTUnwrap(PublicQuestionShareLink(questionID: "42", language: language))
            XCTAssertEqual(link.url.absoluteString, "https://api.ghkdqhrbals.org/questions/42?tl=\(language.backendCode)")
            XCTAssertEqual(AppRoute(url: link.url), .publicQuestion(id: "42"))
            XCTAssertEqual(PublicQuestionShareLink(url: link.url), link)
        }
        XCTAssertEqual(AppRoute(url: try XCTUnwrap(URL(string: "https://api.ghkdqhrbals.org/questions/42"))), .publicQuestion(id: "42"))
        let invalidURLs = [
            "http://api.ghkdqhrbals.org/questions/42",
            "https://api.ghkdqhrbals.org.evil.test/questions/42",
            "https://evil.test/questions/42",
            "https://api.ghkdqhrbals.org:443/questions/42",
            "https://user@api.ghkdqhrbals.org/questions/42",
            "https://api.ghkdqhrbals.org/questions/42/extra",
            "https://api.ghkdqhrbals.org/questions/%34%32",
            "https://api.ghkdqhrbals.org/questions/42?tl=en&tl=ko",
            "https://api.ghkdqhrbals.org/questions/42?tl=fr",
            "https://api.ghkdqhrbals.org/questions/42?token=secret",
            "https://api.ghkdqhrbals.org/questions/42#answer",
            "https://api.ghkdqhrbals.org/records/42",
            "https://api.ghkdqhrbals.org/questions/-1",
            "https://api.ghkdqhrbals.org/questions/0",
            "https://api.ghkdqhrbals.org/questions/9223372036854775808"
        ]
        for raw in invalidURLs {
            XCTAssertNil(AppRoute(url: try XCTUnwrap(URL(string: raw))), raw)
        }
        XCTAssertNil(PublicQuestionShareLink(questionID: "private-record", language: .english))
        XCTAssertNil(PublicQuestionShareLink(questionID: "42/answer", language: .korean))
        XCTAssertEqual(AppRoute(url: try XCTUnwrap(URL(string: "buddystudy://public/questions/42"))), .publicQuestion(id: "42"))
    }

    func testPublicShareLinksAreStampedOnlyForQuestionsFetchedFromProduction() async throws {
        for host in ["https://api.ghkdqhrbals.org", "https://lowfidev.cloud", "https://api.ghkdqhrbals.org.evil.test"] {
            let client = makeClient(baseURL: try XCTUnwrap(URL(string: host))) { request in
                Self.response(for: request, statusCode: 200, body: Self.communityQuestionPageJSON(ids: ["42"], totalCount: 1, offset: 0))
            }
            let page = try await client.fetchPublicQuestions(registration: Self.signedInRegistration, query: nil, language: .english)
            let question = try XCTUnwrap(page.questions.first)
            if host == "https://api.ghkdqhrbals.org" {
                XCTAssertEqual(question.publicShareURL?.absoluteString, "https://api.ghkdqhrbals.org/questions/42?tl=en")
                guard case .publicQuestion(let item) = try XCTUnwrap(page.items.first) else { return XCTFail("Missing question item") }
                XCTAssertEqual(item.publicShareURL, question.publicShareURL)
            } else {
                XCTAssertNil(question.publicShareURL, "Development IDs must never produce links to unrelated production questions.")
            }
        }
    }

    func testProductionPublicVoiceShareUsesCanonicalRecordIDAndRequiresPublishableExchange() async throws {
        let voicePayload = #"""
        "recordType": "VOICE_TUTOR",
        "voiceRecord": {
            "kind": "TUTOR_QUESTION", "score": 85, "feedback": "Synthetic feedback",
            "strengths": [], "improvements": [], "depthSummary": "Synthetic depth",
            "sourceLanguage": "ko", "requestedLanguage": "en", "displayLanguage": "en",
            "translationPending": false
        },
        "status": "COMPLETED"
        """#
        let voicePage = Self.communityQuestionPageJSON(ids: ["900"], totalCount: 1, offset: 0)
            .replacingOccurrences(of: #""status": "GRADED""#, with: voicePayload)
        for host in ["https://api.ghkdqhrbals.org", "https://lowfidev.cloud"] {
            for hasAnswer in [true, false] {
                let body = hasAnswer ? voicePage : voicePage.replacingOccurrences(of: #""answer": "Answer""#, with: #""answer": """#)
                let client = makeClient(baseURL: try XCTUnwrap(URL(string: host))) { request in
                    Self.response(for: request, statusCode: 200, body: body)
                }
                let page = try await client.fetchPublicQuestions(registration: Self.signedInRegistration, query: nil, language: .english)
                let record = try XCTUnwrap(page.questions.first)
                XCTAssertEqual(record.recordType, .voiceTutor)
                if host == "https://api.ghkdqhrbals.org", hasAnswer {
                    XCTAssertEqual(record.publicShareURL?.absoluteString, "https://api.ghkdqhrbals.org/questions/900?tl=en")
                    XCTAssertEqual(AppRoute(url: try XCTUnwrap(record.publicShareURL)), .publicQuestion(id: "900"))
                } else {
                    XCTAssertNil(record.publicShareURL)
                }
            }
        }
    }

    func testInterestLoadFailureDoesNotPreventIndependentPublicFeed() async throws {
        let suiteName = "InterestFailureFeedTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let databaseURL = FileManager.default.temporaryDirectory.appendingPathComponent("\(suiteName).sqlite")
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: databaseURL)
        }
        let store = makeNestedStudyStore(defaults: defaults, databaseURL: databaseURL)
        let client = makeClient { request in
            switch request.url?.path {
            case "/api/v1/me/topic-subscriptions":
                return Self.response(for: request, statusCode: 503, body: #"{"message":"unavailable"}"#)
            case "/api/v1/billing/status":
                return Self.response(for: request, statusCode: 200, body: Self.tier1BillingStatusResponse)
            case "/api/v2/public/questions":
                return Self.response(for: request, statusCode: 200, body: Self.communityQuestionPageJSON(ids: ["recommended"], totalCount: 1, offset: 0))
            default:
                return Self.response(for: request, statusCode: 500, body: "{}")
            }
        }
        let appState = AppState(settingsStore: store, remotePushBackendClient: client)
        QuestionGenerationURLProtocol.responseDelayHandler = { request in
            request.url?.path == "/api/v1/me/topic-subscriptions" ? 200_000_000 : 0
        }
        let interests = Task { @MainActor in await appState.loadTopicSubscriptions() }
        await appState.loadCommunityQuestions(userInitiated: true)
        XCTAssertEqual(appState.communityQuestions.map(\.id), ["recommended"])
        await interests.value
        XCTAssertFalse(appState.hasLoadedTopicSubscriptions)
        XCTAssertNotNil(appState.topicSubscriptionsErrorMessage)
        XCTAssertNil(appState.communityErrorMessage)
        XCTAssertEqual(appState.communityQuestions.map(\.id), ["recommended"])
    }

    func testDirectTopicFollowPreservesOtherInterestsAndSerializesMutations() async throws {
        let suiteName = "DirectTopicFollowTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let databaseURL = FileManager.default.temporaryDirectory.appendingPathComponent("\(suiteName).sqlite")
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: databaseURL)
        }
        let store = makeNestedStudyStore(defaults: defaults, databaseURL: databaseURL)
        let serverTopics = LockedValue(["Redis"])
        let failInterestRead = LockedValue(false)
        let writes = LockedRequestCounter()
        let client = makeClient { request in
            switch (request.httpMethod, request.url?.path) {
            case ("GET", "/api/v1/me/topic-subscriptions"), ("PUT", "/api/v1/me/topic-subscriptions"):
                if request.httpMethod == "GET", failInterestRead.value {
                    return Self.response(for: request, statusCode: 503, body: #"{"message":"offline"}"#)
                }
                if request.httpMethod == "PUT" {
                    writes.increment()
                    let body = try JSONDecoder().decode(CommunityTopicSubscriptions.self, from: Self.bodyData(from: request))
                    serverTopics.set(body.topics)
                }
                let payload = try JSONEncoder().encode(CommunityTopicSubscriptions(topics: serverTopics.value))
                return Self.response(for: request, statusCode: 200, body: String(decoding: payload, as: UTF8.self))
            case ("GET", "/api/v1/billing/status"):
                return Self.response(for: request, statusCode: 200, body: Self.tier1BillingStatusResponse)
            case ("GET", "/api/v2/public/questions"):
                return Self.response(for: request, statusCode: 200, body: Self.communityQuestionPageJSON(ids: [], totalCount: 0, offset: 0))
            default:
                XCTFail("Following must not create a study or generate questions: \(request.url?.path ?? "")")
                return Self.response(for: request, statusCode: 500, body: "{}")
            }
        }
        let appState = AppState(settingsStore: store, remotePushBackendClient: client)
        appState.lastAnswer = "Unfinished answer"
        await appState.loadTopicSubscriptions()
        QuestionGenerationURLProtocol.responseDelayHandler = { request in request.httpMethod == "PUT" ? 100_000_000 : 0 }
        let follow = Task { @MainActor in await appState.toggleCommunityTopicSubscription("Swift UI") }
        let saving = await waitUntil { appState.isSavingTopicSubscriptions }
        XCTAssertTrue(saving)
        let overlapping = await appState.toggleCommunityTopicSubscription("Another topic")
        XCTAssertFalse(overlapping)
        let followed = await follow.value
        XCTAssertTrue(followed)
        XCTAssertEqual(serverTopics.value, ["Redis", "Swift UI"])
        XCTAssertEqual(writes.value, 1)
        XCTAssertTrue(appState.isCommunityTopicFollowed("swift-ui"))
        serverTopics.set(["Redis", "Swift UI", "Added on another device"])
        let unfollowed = await appState.toggleCommunityTopicSubscription("swift_ui")
        XCTAssertTrue(unfollowed)
        XCTAssertEqual(serverTopics.value, ["Redis", "Added on another device"])
        XCTAssertEqual(writes.value, 2)
        failInterestRead.set(true)
        let staleSave = await appState.toggleCommunityTopicSubscription("Swift")
        XCTAssertFalse(staleSave)
        XCTAssertEqual(writes.value, 2, "A failed refresh must never write the cached full list.")
        XCTAssertEqual(serverTopics.value, ["Redis", "Added on another device"])
        XCTAssertEqual(appState.lastAnswer, "Unfinished answer")
        XCTAssertEqual(appState.studyCategoriesForDisplay.count, 1)
    }

    func testTopicSubscriptionsNormalizeMatchingWithoutCollapsingMeaningfulPunctuation() {
        XCTAssertEqual(
            CommunityTopicSubscriptionPolicy.uniqueTopics(["  Swift  UI ", "swift-ui", "SwiftUI", "swift_ui", "C++", "C#", "　日本語　"]),
            ["Swift UI", "C++", "C#", "日本語"]
        )
        XCTAssertFalse(CommunityTopicSubscriptionPolicy.isValid([" _ - "]))
        XCTAssertFalse(CommunityTopicSubscriptionPolicy.isValid([String(repeating: "a", count: 121)]))
        XCTAssertFalse(CommunityTopicSubscriptionPolicy.isValid([String(repeating: "İ", count: 120)]))
        XCTAssertFalse(CommunityTopicSubscriptionPolicy.isValid(["Swift\u{0000}UI"]))
        XCTAssertEqual(CommunityTopicSubscriptionPolicy.displayLabel("Swift\n\tUI"), "Swift UI")
        XCTAssertFalse(CommunityTopicSubscriptionPolicy.isValid((0...30).map { "Topic \($0)" }))
        XCTAssertTrue(CommunityTopicSubscriptionPolicy.isValid([]))
        XCTAssertEqual(AppStrings(language: .japanese).feedFollowingTopics, "フォロー中")
    }

    func testTopicSubscriptionStateRejectsStaleAccountResultsAndConcurrentWrites() throws {
        var state = CommunityTopicSubscriptionStateStore()
        XCTAssertNil(state.beginSaving(), "Never overwrite server interests before loading them.")
        let firstRead = try XCTUnwrap(state.beginLoading())
        state.reset()
        state.apply(CommunityTopicSubscriptions(topics: ["Previous account"]), requestID: firstRead)
        XCTAssertTrue(state.topics.isEmpty)
        XCTAssertFalse(state.hasLoaded)

        let read = try XCTUnwrap(state.beginLoading())
        state.apply(CommunityTopicSubscriptions(topics: ["Swift"]), requestID: read)
        let save = try XCTUnwrap(state.beginSaving())
        XCTAssertNil(state.beginSaving())
        XCTAssertNil(state.beginLoading(), "A refresh must not overwrite an in-flight edit.")
        state.fail("Retry", requestID: save)
        XCTAssertEqual(state.topics, ["Swift"], "A failed save preserves the confirmed subscription list.")
        XCTAssertFalse(state.isSaving)
        let retry = try XCTUnwrap(state.beginSaving())
        state.reset()
        state.apply(CommunityTopicSubscriptions(topics: ["Delayed save"]), requestID: retry)
        XCTAssertTrue(state.topics.isEmpty)
        XCTAssertFalse(state.hasLoaded)
    }

    func testChangingFeedFiltersInvalidatesAnOlderPageWithoutClearingHiddenAuthorProtection() throws {
        var state = CommunityFeedStateStore()
        state.hideAuthor(userID: 17)
        let oldRequest = state.beginLoading()
        state.invalidatePage()
        XCTAssertFalse(state.isCurrentRequest(oldRequest))
        XCTAssertFalse(state.isLoading)
        XCTAssertTrue(state.isAuthorHidden(17))
        let newRequest = state.beginLoading()
        state.finishLoading(oldRequest)
        XCTAssertTrue(state.isCurrentRequest(newRequest))
        XCTAssertTrue(state.isLoading)
        state.reset()
        XCTAssertFalse(state.isLoading)
    }

    func testServerOrderedFeedPreservesScopeAndSearchWithoutClientSort() async throws {
        let observed = LockedValue<[String]>([])
        let client = makeClient { request in
            XCTAssertEqual(request.httpMethod, "GET")
            let items = URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false)?.queryItems ?? []
            let values = Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
            XCTAssertNil(values["sort"], "The public feed order belongs to the server.")
            observed.set(observed.value + ["\(request.url!.path)|\(values["scope"]!)|\(values["offset"]!)"])
            XCTAssertEqual(values["tl"], "ja")
            XCTAssertEqual(values["view"], "localized")
            XCTAssertEqual(values["limit"], "20")
            return Self.response(for: request, statusCode: 200, body: Self.communityQuestionPageJSON(ids: ["42", "9"], totalCount: 2, offset: 20))
        }
        let useCase = CommunityUseCase(repository: RemoteCommunityRepository(backendClient: client))
        for scope in CommunityFeedScope.allCases {
            for query: String? in [nil, "Swift"] {
                let page = try await useCase.fetchPublicQuestions(
                    registration: Self.signedInRegistration,
                    query: query,
                    limit: 20,
                    offset: 20,
                    excludeDeviceID: nil,
                    language: .japanese,
                    scope: scope
                )
                XCTAssertEqual(page.questions.map(\.id), ["42", "9"])
            }
        }
        XCTAssertEqual(Set(observed.value).count, 4)
        XCTAssertTrue(observed.value.contains("/api/v2/public/questions/search|following|20"))
        XCTAssertTrue(observed.value.contains("/api/v2/public/questions|all|20"))
    }

    func testGradingCompletionPushPreservesDraftAndOnlyOpensResultOnTap() async throws {
        let suiteName = "GradingCompletionPushTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let databaseURL = FileManager.default.temporaryDirectory.appendingPathComponent("\(suiteName).sqlite")
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: databaseURL)
            StudyRemoteNotificationBridge.shared.resetForLogout()
        }
        let paths = LockedValue<[String]>([])
        let store = makeNestedStudyStore(defaults: defaults, databaseURL: databaseURL)
        store.saveAnswerDraft("Unsubmitted answer", recordID: "other-question")
        let client = makeClient { request in
            paths.set(paths.value + [request.url?.path ?? ""])
            return Self.response(for: request, statusCode: 200, body: #"{"ok":true,"unreadCount":0}"#)
        }
        let appState = AppState(settingsStore: store, remotePushBackendClient: client)
        appState.lastAnswer = "Unsubmitted answer"
        let payload: [AnyHashable: Any] = [
            "aps": ["alert": ["title": "채점이 완료됐어요", "body": "결과와 피드백을 확인해 보세요."], "sound": "default"],
            "notificationId": "91",
            "deepLink": "buddystudy://records/42"
        ]
        StudyRemoteNotificationBridge.shared.configure(appState: appState)
        _ = await StudyRemoteNotificationBridge.shared.handleRemoteNotification(userInfo: payload, openStudy: false)
        XCTAssertNil(appState.appRouteRequest)
        XCTAssertEqual(appState.lastAnswer, "Unsubmitted answer")
        XCTAssertFalse(paths.value.contains { $0.hasSuffix("/open") })

        let opened = await appState.notificationLandingCoordinator.land(userInfo: payload)
        XCTAssertTrue(opened)
        XCTAssertEqual(appState.appRouteRequest?.route, .recordDetail(recordID: "42"))
        XCTAssertEqual(appState.lastAnswer, "Unsubmitted answer")
        XCTAssertEqual(store.loadAnswerDraft(recordID: "other-question"), "Unsubmitted answer")
        let tracked = await waitUntil { paths.value.contains("/api/v1/notifications/91/open") }
        XCTAssertTrue(tracked)
    }

    func testPushReadFinishesAfterLandingOwnerIsReleased() async throws {
        let suite = "PushLanding-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let databaseURL = FileManager.default.temporaryDirectory.appendingPathComponent("\(suite).sqlite")
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: databaseURL)
        }
        let store = makeNestedStudyStore(defaults: defaults, databaseURL: databaseURL)
        let paths = LockedValue<[String]>([])
        let client = makeClient { request in
            paths.set(paths.value + [request.url?.path ?? ""])
            return Self.response(for: request, statusCode: 200, body: #"{"ok":true,"unreadCount":0}"#)
        }
        var owner: AppState? = AppState(settingsStore: store, remotePushBackendClient: client)
        let opened = await owner?.notificationLandingCoordinator.land(userInfo: [
            "notificationId": "91", "deepLink": "buddystudy://records/42"
        ])
        owner = nil
        XCTAssertEqual(opened, true)
        let finished = await waitUntil { paths.value.contains("/api/v1/notifications/91/read") }
        XCTAssertTrue(finished)
        XCTAssertEqual(paths.value.filter { $0.hasPrefix("/api/v1/notifications/91/") },
                       ["/api/v1/notifications/91/open", "/api/v1/notifications/91/read"])
    }

    func testNotificationOpenUsesAuthenticatedSourceWithoutChangingReadState() async throws {
        let sources = LockedValue<[String]>([])
        let client = makeClient { request in
            XCTAssertEqual(request.url?.path, "/api/v1/notifications/91/open")
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer \(Self.signedInRegistration.accessToken!)")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
            let body = try JSONDecoder().decode([String: String].self, from: Self.bodyData(from: request))
            sources.set(sources.value + [try XCTUnwrap(body["source"])])
            return Self.response(for: request, statusCode: 200, body: #"{"ok":true}"#)
        }
        let useCase = NotificationsUseCase(repository: RemoteNotificationsRepository(backendClient: client))
        try await useCase.recordOpen(registration: Self.signedInRegistration, notificationID: "91", source: .push)
        try await useCase.recordOpen(registration: Self.signedInRegistration, notificationID: "91", source: .inbox)
        XCTAssertEqual(sources.value, ["PUSH", "INBOX"])
    }

    func testPassiveCampaignDeliveryAndReadAllDoNotCountAsClicks() async throws {
        let suiteName = "CampaignPassiveDeliveryTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let databaseURL = FileManager.default.temporaryDirectory.appendingPathComponent("\(suiteName).sqlite")
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: databaseURL)
            StudyRemoteNotificationBridge.shared.resetForLogout()
        }
        let paths = LockedValue<[String]>([])
        let store = makeNestedStudyStore(defaults: defaults, databaseURL: databaseURL)
        let client = makeClient { request in
            paths.set(paths.value + [request.url?.path ?? ""])
            return Self.response(for: request, statusCode: 200, body: #"{"ok":true,"unreadCount":0}"#)
        }
        let appState = AppState(settingsStore: store, remotePushBackendClient: client)
        appState.lastAnswer = "Keep this answer"
        StudyRemoteNotificationBridge.shared.configure(appState: appState)
        _ = await StudyRemoteNotificationBridge.shared.handleRemoteNotification(
            userInfo: ["notificationId": "91", "deepLink": "buddystudy://public/questions/42", "type": "MARKETING"],
            openStudy: false
        )
        await appState.markAllNotificationsRead()
        await appState.markNotificationRead(notificationID: "91")
        XCTAssertTrue(paths.value.contains("/api/v1/notifications/read-all"))
        XCTAssertTrue(paths.value.contains("/api/v1/notifications/91/read"))
        XCTAssertFalse(paths.value.contains { $0.hasSuffix("/open") })
        XCTAssertNil(appState.appRouteRequest)
        XCTAssertEqual(appState.lastAnswer, "Keep this answer")
    }

    func testExplicitCampaignTapTracksPushAndPreservesDraftWhenTrackingFails() async throws {
        let suiteName = "CampaignExplicitTapTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let databaseURL = FileManager.default.temporaryDirectory.appendingPathComponent("\(suiteName).sqlite")
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: databaseURL)
        }
        let sources = LockedValue<[String]>([])
        let paths = LockedValue<[String]>([])
        let store = makeNestedStudyStore(defaults: defaults, databaseURL: databaseURL)
        let client = makeClient { request in
            paths.set(paths.value + [request.url?.path ?? ""])
            if request.url?.path == "/api/v1/notifications/91/open" {
                let body = try JSONDecoder().decode([String: String].self, from: Self.bodyData(from: request))
                sources.set(sources.value + [try XCTUnwrap(body["source"])])
                return Self.response(for: request, statusCode: 503, body: #"{"error":"Temporarily unavailable"}"#)
            }
            return Self.response(for: request, statusCode: 200, body: #"{"ok":true,"unreadCount":0}"#)
        }
        let appState = AppState(settingsStore: store, remotePushBackendClient: client)
        appState.lastAnswer = "Keep this answer"
        let opened = await appState.notificationLandingCoordinator.land(userInfo: [
            "notificationId": "91", "deepLink": "buddystudy://public/questions/42"
        ])
        XCTAssertTrue(opened)
        XCTAssertEqual(appState.appRouteRequest?.route, .publicQuestion(id: "42"))
        let tracked = await waitUntil { !sources.value.isEmpty }
        XCTAssertTrue(tracked)
        let readFinished = await waitUntil { paths.value.contains("/api/v1/notifications/91/read") }
        XCTAssertTrue(readFinished)
        XCTAssertEqual(sources.value, ["PUSH"])
        XCTAssertNil(appState.notificationErrorMessage)
        XCTAssertEqual(appState.lastAnswer, "Keep this answer")
    }

    func testTopicSubscriptionReadAndWriteUseAuthenticatedAccountContract() async throws {
        let methods = LockedValue<[String]>([])
        let client = makeClient { request in
            XCTAssertEqual(request.url?.path, "/api/v1/me/topic-subscriptions")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer \(Self.signedInRegistration.accessToken!)")
            methods.set(methods.value + [request.httpMethod ?? ""])
            if request.httpMethod == "PUT" {
                let body = try JSONDecoder().decode(CommunityTopicSubscriptions.self, from: Self.bodyData(from: request))
                XCTAssertEqual(body.topics, ["Swift", "데이터베이스"])
                XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
            }
            return Self.response(for: request, statusCode: 200, body: #"{"topics":["Swift","데이터베이스"]}"#)
        }
        let useCase = CommunityUseCase(repository: RemoteCommunityRepository(backendClient: client))
        let read = try await useCase.fetchTopicSubscriptions(registration: Self.signedInRegistration)
        let updated = try await useCase.updateTopicSubscriptions(registration: Self.signedInRegistration, topics: read.topics)
        XCTAssertEqual(updated.topics, ["Swift", "데이터베이스"])
        XCTAssertEqual(methods.value, ["GET", "PUT"])
    }

    func testTopicSubscriptionSaveRefreshesFeedAndKeepsAnswerDraft() async throws {
        let suiteName = "TopicSubscriptionSaveTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let databaseURL = FileManager.default.temporaryDirectory.appendingPathComponent("\(suiteName).sqlite")
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: databaseURL)
        }
        let store = makeNestedStudyStore(defaults: defaults, databaseURL: databaseURL)
        let failSave = LockedValue(false)
        let client = makeClient { request in
            switch (request.httpMethod, request.url?.path) {
            case ("GET", "/api/v1/me/topic-subscriptions"):
                return Self.response(for: request, statusCode: 200, body: #"{"topics":["Swift"]}"#)
            case ("PUT", "/api/v1/me/topic-subscriptions"):
                if failSave.value {
                    return Self.response(for: request, statusCode: 503, body: #"{"message":"try later"}"#)
                }
                let body = try JSONDecoder().decode(CommunityTopicSubscriptions.self, from: Self.bodyData(from: request))
                XCTAssertEqual(body.topics, ["Swift UI", "Redis"])
                return Self.response(for: request, statusCode: 200, body: #"{"topics":["Swift UI","Redis"]}"#)
            case ("GET", "/api/v1/billing/status"):
                return Self.response(for: request, statusCode: 200, body: Self.tier1BillingStatusResponse)
            case ("GET", "/api/v2/public/questions"):
                return Self.response(for: request, statusCode: 200, body: Self.communityQuestionPageJSON(ids: ["personalized"], totalCount: 1, offset: 0))
            default:
                return Self.response(for: request, statusCode: 200, body: "{}")
            }
        }
        let appState = AppState(settingsStore: store, remotePushBackendClient: client)
        appState.lastAnswer = "Keep my unfinished answer"
        await appState.loadTopicSubscriptions()
        XCTAssertEqual(appState.subscribedCommunityTopics, ["Swift"])
        let saved = await appState.saveTopicSubscriptions([" Swift  UI ", "swift-ui", "Redis"])
        XCTAssertTrue(saved)
        let refreshed = await waitUntil { appState.communityQuestions.first?.id == "personalized" }
        XCTAssertTrue(refreshed)
        XCTAssertEqual(appState.subscribedCommunityTopics, ["Swift UI", "Redis"])
        XCTAssertEqual(appState.lastAnswer, "Keep my unfinished answer")
        failSave.set(true)
        let failedSave = await appState.saveTopicSubscriptions(["Changed"])
        XCTAssertFalse(failedSave)
        XCTAssertEqual(appState.subscribedCommunityTopics, ["Swift UI", "Redis"])
        XCTAssertNotNil(appState.topicSubscriptionsErrorMessage)
    }

    func testDirectFollowCannotCrossAccountsWhileInitialInterestLoadIsDelayed() async throws {
        let suiteName = "DirectFollowAccountSwitchTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let databaseURL = FileManager.default.temporaryDirectory.appendingPathComponent("\(suiteName).sqlite")
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: databaseURL)
        }
        let store = makeNestedStudyStore(defaults: defaults, databaseURL: databaseURL)
        let eventProvider = TestAppNotificationEventProvider()
        let interestReads = LockedRequestCounter()
        let writes = LockedRequestCounter()
        let client = makeClient { request in
            switch (request.httpMethod, request.url?.path) {
            case ("POST", "/api/v1/auth/google"):
                return Self.response(for: request, statusCode: 200, body: """
                {"profile":{"id":9,"displayName":"New Account","status":"ACTIVE","provider":"GOOGLE"},
                 "accessToken":"\(Self.signedInRegistration.accessToken!)","accessTokenExpiresAt":"2030-08-29T00:00:00Z",
                 "referralAttributed":false,"isNewAccount":false}
                """)
            case ("GET", "/api/v1/me/topic-subscriptions"):
                return Self.response(for: request, statusCode: 200, body: #"{"topics":["Current account topic"]}"#)
            case ("PUT", "/api/v1/me/topic-subscriptions"):
                writes.increment()
                return Self.response(for: request, statusCode: 200, body: #"{"topics":["Old account selection"]}"#)
            default:
                return Self.response(for: request, statusCode: 500, body: "{}")
            }
        }
        let appState = AppState(settingsStore: store, remotePushBackendClient: client, appNotificationEventProvider: eventProvider)
        QuestionGenerationURLProtocol.responseDelayHandler = { request in
            guard request.httpMethod == "GET", request.url?.path == "/api/v1/me/topic-subscriptions" else { return 0 }
            interestReads.increment()
            return interestReads.value == 1 ? 600_000_000 : 0
        }
        let oldToggle = Task { @MainActor in await appState.toggleCommunityTopicSubscription("Old account selection") }
        let firstReadStarted = await waitUntil { interestReads.value == 1 }
        XCTAssertTrue(firstReadStarted)
        try eventProvider.sendBackendUnauthorized(for: XCTUnwrap(store.loadRemotePushRegistration()))
        store.saveRemotePushRegistration(Self.anonymousRegistration)
        await appState.signInToCommunity(idToken: "new-account-token")
        XCTAssertTrue(appState.isCommunitySessionActive)
        await appState.loadTopicSubscriptions()
        let currentLoaded = await waitUntil { appState.hasLoadedTopicSubscriptions }
        XCTAssertTrue(currentLoaded)
        let appliedOldIntent = await oldToggle.value
        XCTAssertFalse(appliedOldIntent)
        XCTAssertEqual(writes.value, 0)
        XCTAssertEqual(appState.subscribedCommunityTopics, ["Current account topic"])
    }

    func testUnauthorizedSessionDiscardsDelayedSubscriptionSave() async throws {
        let suiteName = "TopicSubscriptionIdentityTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let databaseURL = FileManager.default.temporaryDirectory.appendingPathComponent("\(suiteName).sqlite")
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: databaseURL)
        }
        let store = makeNestedStudyStore(defaults: defaults, databaseURL: databaseURL)
        let eventProvider = TestAppNotificationEventProvider()
        let client = makeClient { request in
            return Self.response(for: request, statusCode: 200, body: #"{"topics":["Old account interest"]}"#)
        }
        let appState = AppState(settingsStore: store, remotePushBackendClient: client, appNotificationEventProvider: eventProvider)
        await appState.loadTopicSubscriptions()
        QuestionGenerationURLProtocol.responseDelayHandler = { request in request.httpMethod == "PUT" ? 200_000_000 : 0 }
        let save = Task { @MainActor in await appState.saveTopicSubscriptions(["Old account edit"]) }
        let saving = await waitUntil { appState.isSavingTopicSubscriptions }
        XCTAssertTrue(saving)
        try eventProvider.sendBackendUnauthorized(for: XCTUnwrap(store.loadRemotePushRegistration()))
        let saved = await save.value
        XCTAssertFalse(saved)
        XCTAssertTrue(appState.subscribedCommunityTopics.isEmpty)
        XCTAssertFalse(appState.hasLoadedTopicSubscriptions)
        XCTAssertFalse(appState.isSavingTopicSubscriptions)
        XCTAssertEqual(appState.communityFeedScope, .all)
    }

    func testFeedFilterChangeDiscardsDelayedPageAndPaginationRetainsSelectedMode() async throws {
        let suiteName = "PersonalizedFeedFilterTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let databaseURL = FileManager.default.temporaryDirectory.appendingPathComponent("\(suiteName).sqlite")
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: databaseURL)
        }
        let store = makeNestedStudyStore(defaults: defaults, databaseURL: databaseURL)
        let offsets = LockedValue<[String]>([])
        let client = makeClient { request in
            if request.url?.path == "/api/v1/billing/status" {
                return Self.response(for: request, statusCode: 200, body: Self.tier1BillingStatusResponse)
            }
            let items = URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false)?.queryItems ?? []
            let values = Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
            let offset = Int(values["offset"] ?? "0") ?? 0
            XCTAssertNil(values["sort"])
            offsets.set(offsets.value + ["\(values["scope"] ?? "")|\(offset)"])
            let id = values["scope"] == "following" ? "followed-\(offset)" : "stale"
            return Self.response(for: request, statusCode: 200, body: Self.communityQuestionPageJSON(ids: [id], totalCount: 2, offset: offset))
        }
        let appState = AppState(settingsStore: store, remotePushBackendClient: client)
        appState.communitySearchText = "Swift"
        QuestionGenerationURLProtocol.responseDelayHandler = { request in
            let items = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
            return items.contains { $0.name == "scope" && $0.value == "all" } ? 250_000_000 : 0
        }
        let staleLoad = Task { @MainActor in await appState.loadCommunityQuestions(userInitiated: true) }
        let loading = await waitUntil { appState.isLoadingCommunityQuestions }
        XCTAssertTrue(loading)
        appState.setCommunityFeedScope(.following)
        await staleLoad.value
        let refreshed = await waitUntil { appState.communityQuestions.first?.id == "followed-0" && !appState.isLoadingCommunityQuestions }
        XCTAssertTrue(refreshed)
        await appState.loadNextCommunityPage()
        XCTAssertEqual(appState.communityQuestions.map(\.id), ["followed-0", "followed-1"])
        XCTAssertEqual(appState.communityOffset, 2)
        XCTAssertTrue(offsets.value.contains("following|1"))
        XCTAssertFalse(appState.communityQuestions.contains { $0.id == "stale" })
    }

    func testLikedQuestionsRequestUsesDedicatedV1URLAndLocalizedQuery() async throws {
        let client = makeClient { request in
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.url?.path, "/api/v2/public/questions/liked")
            let items = URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false)?.queryItems ?? []
            let values = Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
            XCTAssertEqual(values["query"], "Swift concurrency")
            XCTAssertEqual(values["limit"], "100")
            XCTAssertEqual(values["offset"], "0")
            XCTAssertEqual(values["tl"], "en")
            XCTAssertEqual(values["view"], "localized")
            return Self.response(
                for: request,
                statusCode: 200,
                body: #"{"questions":[],"totalCount":0,"limit":100,"offset":0}"#
            )
        }

        _ = try await client.fetchLikedPublicQuestions(
            registration: Self.signedInRegistration,
            query: "  Swift concurrency  ",
            limit: 120,
            offset: -10,
            language: .english,
            view: .localized
        )
    }

    func testTermsAgreementRequestSendsExactDocumentIdentity() async throws {
        let client = makeClient { request in
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.url?.path, "/api/v1/terms/agreements")
            let body = try Self.bodyData(from: request)
            let payload = try XCTUnwrap(
                JSONSerialization.jsonObject(with: body) as? [String: Any]
            )
            XCTAssertEqual(payload["type"] as? String, "PRIVACY_POLICY")
            XCTAssertEqual(payload["version"] as? String, "2026-08-25")
            XCTAssertEqual(payload["contentHash"] as? String, "privacy-hash")
            XCTAssertEqual(payload["action"] as? String, "AGREED")
            XCTAssertEqual(payload["source"] as? String, "REQUIRED_GATE")
            return Self.response(
                for: request,
                statusCode: 200,
                body: #"{"permissions":[]}"#
            )
        }

        _ = try await client.saveTermsAgreement(
            registration: Self.signedInRegistration,
            type: .privacyPolicy,
            version: "2026-08-25",
            contentHash: "privacy-hash",
            action: .agreed,
            source: .requiredGate
        )
    }

    func testSignedInTier1ResolvesAdEntitlementBeforeFirstPublicFeedAndKeepsSlot() async throws {
        let suiteName = "Tier1NativeAdEntitlementTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let databaseURL = FileManager.default.temporaryDirectory.appendingPathComponent("\(suiteName).sqlite")
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: databaseURL)
        }
        let requestedPaths = LockedValue<[String]>([])
        let store = makeNestedStudyStore(defaults: defaults, databaseURL: databaseURL)
        let client = makeClient { request in
            let path = request.url?.path ?? ""
            requestedPaths.set(requestedPaths.value + [path])
            switch (request.httpMethod, path) {
            case ("GET", "/api/v1/billing/status"):
                return Self.response(
                    for: request,
                    statusCode: 200,
                    body: Self.tier1BillingStatusResponse
                )
            case ("GET", "/api/v2/public/questions"):
                return Self.response(
                    for: request,
                    statusCode: 200,
                    body: Self.nativeAdSlotFeedResponse
                )
            default:
                return Self.response(for: request, statusCode: 500, body: "{}")
            }
        }
        let appState = AppState(settingsStore: store, remotePushBackendClient: client)

        await appState.loadCommunityQuestions(reset: true, userInitiated: true)

        XCTAssertEqual(
            Array(requestedPaths.value.prefix(2)),
            ["/api/v1/billing/status", "/api/v2/public/questions"]
        )
        XCTAssertEqual(appState.billingStatus?.adFree, false)
        guard case .nativeAdSlot(let slot) = try XCTUnwrap(appState.communityFeedItems.first) else {
            return XCTFail("TIER1 should retain the server-delivered native ad slot.")
        }
        XCTAssertEqual(slot.slotID, "slot-tier1")
    }

    func testSignedInUnknownAdEntitlementDropsFirstPublicFeedSlot() async throws {
        let suiteName = "UnknownNativeAdEntitlementTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let databaseURL = FileManager.default.temporaryDirectory.appendingPathComponent("\(suiteName).sqlite")
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: databaseURL)
        }
        let store = makeNestedStudyStore(defaults: defaults, databaseURL: databaseURL)
        let client = makeClient { request in
            switch (request.httpMethod, request.url?.path) {
            case ("GET", "/api/v1/billing/status"):
                return Self.response(for: request, statusCode: 503, body: #"{"message":"unavailable"}"#)
            case ("GET", "/api/v2/public/questions"):
                return Self.response(
                    for: request,
                    statusCode: 200,
                    body: Self.nativeAdSlotFeedResponse
                )
            default:
                return Self.response(for: request, statusCode: 500, body: "{}")
            }
        }
        let appState = AppState(settingsStore: store, remotePushBackendClient: client)

        await appState.loadCommunityQuestions(reset: true, userInitiated: true)

        XCTAssertNil(appState.billingStatus)
        XCTAssertTrue(appState.communityFeedItems.isEmpty)
    }

    func testLikedQuestionsAppStateLoadsPagesSearchesAndPreservesRowsOnRefreshFailure() async throws {
        let suiteName = "LikedQuestionsAppStateTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let databaseURL = FileManager.default.temporaryDirectory.appendingPathComponent("\(suiteName).sqlite")
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: databaseURL)
        }
        let shouldFail = LockedValue(false)
        let store = makeNestedStudyStore(defaults: defaults, databaseURL: databaseURL)
        let client = makeClient { request in
            XCTAssertEqual(request.url?.path, "/api/v2/public/questions/liked")
            if shouldFail.value {
                return Self.response(for: request, statusCode: 500, body: #"{"message":"temporary failure"}"#)
            }
            let items = URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false)?.queryItems ?? []
            let values = Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
            if values["query"] == "redis" {
                return Self.response(
                    for: request,
                    statusCode: 200,
                    body: Self.communityQuestionPageJSON(ids: ["search-1"], totalCount: 1, offset: 0)
                )
            }
            if values["offset"] == "2" {
                return Self.response(
                    for: request,
                    statusCode: 200,
                    body: Self.communityQuestionPageJSON(ids: ["liked-3"], totalCount: 3, offset: 2)
                )
            }
            return Self.response(
                for: request,
                statusCode: 200,
                body: Self.communityQuestionPageJSON(ids: ["followed-1", "liked-2"], totalCount: 3, offset: 0)
            )
        }
        let appState = AppState(settingsStore: store, remotePushBackendClient: client)

        XCTAssertFalse(appState.hasLoadedLikedCommunityQuestions)
        await appState.loadLikedCommunityQuestions(userInitiated: true)
        XCTAssertEqual(appState.likedCommunityQuestions.map(\.id), ["followed-1", "liked-2"])
        XCTAssertEqual(appState.likedCommunityQuestionsOffset, 2)
        XCTAssertTrue(appState.canLoadMoreLikedCommunityQuestions)

        await appState.loadNextLikedCommunityQuestionsPage()
        XCTAssertEqual(appState.likedCommunityQuestions.map(\.id), ["followed-1", "liked-2", "liked-3"])
        XCTAssertFalse(appState.canLoadMoreLikedCommunityQuestions)

        await appState.loadLikedCommunityQuestions(query: " redis ", reset: true, userInitiated: true)
        XCTAssertEqual(appState.likedCommunityQuestions.map(\.id), ["search-1"])

        shouldFail.set(true)
        await appState.loadLikedCommunityQuestions(
            query: "redis",
            reset: true,
            userInitiated: true,
            preserveExistingOnFailure: true
        )
        XCTAssertEqual(appState.likedCommunityQuestions.map(\.id), ["search-1"])
        XCTAssertNotNil(appState.likedCommunityQuestionsErrorMessage)
    }

    func testUnlikeSynchronizesFeedsAndRejectsConcurrentLikeRequest() async throws {
        let suiteName = "LikedQuestionsUnlikeTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let databaseURL = FileManager.default.temporaryDirectory.appendingPathComponent("\(suiteName).sqlite")
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: databaseURL)
        }
        let likeRequestCount = LockedRequestCounter()
        let staleRefreshGate = QuestionGenerationResponseGate()
        let likeResponseGate = QuestionGenerationResponseGate()
        let holdsConcurrentResponses = LockedValue(false)
        defer {
            staleRefreshGate.release()
            likeResponseGate.release()
        }
        let store = makeNestedStudyStore(defaults: defaults, databaseURL: databaseURL)
        let client = makeClient(beforeResponse: { request in
            guard holdsConcurrentResponses.value else { return }
            switch (request.httpMethod, request.url?.path) {
            case ("GET", "/api/v2/public/questions/liked"):
                await staleRefreshGate.wait()
            case ("DELETE", "/api/v1/public/questions/followed-1/like"):
                await likeResponseGate.wait()
            default:
                break
            }
        }) { request in
            switch (request.httpMethod, request.url?.path) {
            case ("GET", "/api/v2/public/questions"):
                return Self.response(
                    for: request,
                    statusCode: 200,
                    body: Self.communityQuestionPageJSON(ids: ["followed-1"], totalCount: 1, offset: 0)
                )
            case ("GET", "/api/v2/public/questions/liked"):
                return Self.response(
                    for: request,
                    statusCode: 200,
                    body: Self.communityQuestionPageJSON(ids: ["followed-1"], totalCount: 1, offset: 0)
                )
            case ("DELETE", "/api/v1/public/questions/followed-1/like"):
                likeRequestCount.increment()
                return Self.response(
                    for: request,
                    statusCode: 200,
                    body: #"{"questionId":"followed-1","likeCount":0,"isLikedByMe":false}"#
                )
            default:
                return Self.response(for: request, statusCode: 500, body: "{}")
            }
        }
        let appState = AppState(settingsStore: store, remotePushBackendClient: client)
        await appState.loadCommunityQuestions(reset: true, userInitiated: true)
        await appState.loadLikedCommunityQuestions(reset: true, userInitiated: true)
        let question = try XCTUnwrap(appState.likedCommunityQuestions.first)
        holdsConcurrentResponses.set(true)

        let staleRefresh = Task { @MainActor in
            await appState.loadLikedCommunityQuestions(
                reset: true,
                userInitiated: true,
                preserveExistingOnFailure: true
            )
        }
        let didStartRefresh = await waitUntil {
            staleRefreshGate.isWaiting && appState.isLoadingLikedCommunityQuestions
        }
        XCTAssertTrue(didStartRefresh)

        let firstRequest = Task { @MainActor in
            await appState.setCommunityQuestionLike(question, isLiked: false)
        }
        let didStart = await waitUntil {
            likeResponseGate.isWaiting && appState.isCommunityQuestionLikeRequestInFlight(questionID: question.id)
        }
        XCTAssertTrue(didStart)
        let concurrentResult = await appState.setCommunityQuestionLike(question, isLiked: false)
        XCTAssertNil(concurrentResult)
        likeResponseGate.release()
        let firstResult = await firstRequest.value
        staleRefreshGate.release()
        await staleRefresh.value

        XCTAssertEqual(firstResult?.isLikedByMe, false)
        XCTAssertEqual(likeRequestCount.value, 1)
        XCTAssertTrue(appState.likedCommunityQuestions.isEmpty)
        XCTAssertEqual(appState.likedCommunityQuestionsTotalCount, 0)
        XCTAssertEqual(appState.likedCommunityQuestionsOffset, 0)
        XCTAssertEqual(appState.communityQuestions.first?.isLikedByMe, false)
        XCTAssertEqual(appState.communityQuestions.first?.likeCount, 0)
        XCTAssertFalse(appState.isCommunityQuestionLikeRequestInFlight(questionID: question.id))

        appState.signOutFromCommunity()
        XCTAssertTrue(appState.likedCommunityQuestions.isEmpty)
        XCTAssertFalse(appState.hasLoadedLikedCommunityQuestions)
    }

    func testBackendUnauthorizedEventClearsTransientLikedQuestionsState() async throws {
        let suiteName = "LikedQuestionsUnauthorizedTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let databaseURL = FileManager.default.temporaryDirectory.appendingPathComponent("\(suiteName).sqlite")
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: databaseURL)
        }
        let eventProvider = TestAppNotificationEventProvider()
        let store = makeNestedStudyStore(defaults: defaults, databaseURL: databaseURL)
        store.savePendingReferralAttribution(
            PendingReferralAttribution(
                code: "BS-ABCDEFGH",
                source: .authentication,
                accountID: 7,
                state: .serverConfirmed
            )
        )
        let client = makeClient { request in
            XCTAssertEqual(request.url?.path, "/api/v2/public/questions/liked")
            return Self.response(
                for: request,
                statusCode: 200,
                body: Self.communityQuestionPageJSON(ids: ["followed-1"], totalCount: 1, offset: 0)
            )
        }
        let appState = AppState(
            settingsStore: store,
            remotePushBackendClient: client,
            appNotificationEventProvider: eventProvider
        )
        await appState.loadLikedCommunityQuestions(reset: true, userInitiated: true)
        XCTAssertEqual(appState.likedCommunityQuestions.map(\.id), ["followed-1"])

        try eventProvider.sendBackendUnauthorized(
            for: XCTUnwrap(store.loadRemotePushRegistration())
        )

        XCTAssertTrue(appState.likedCommunityQuestions.isEmpty)
        XCTAssertFalse(appState.hasLoadedLikedCommunityQuestions)
        XCTAssertFalse(appState.isCommunitySessionActive)
        XCTAssertNil(store.loadRemotePushRegistration()?.accessToken)
        XCTAssertNil(store.loadPendingReferralAttribution())
        XCTAssertNil(appState.referralNotice)
    }

    func testStaleBackendUnauthorizedEventPreservesCurrentSignedInState() async throws {
        let suiteName = "StaleUnauthorizedTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let databaseURL = FileManager.default.temporaryDirectory.appendingPathComponent("\(suiteName).sqlite")
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: databaseURL)
        }
        let eventProvider = TestAppNotificationEventProvider()
        let store = makeNestedStudyStore(defaults: defaults, databaseURL: databaseURL)
        let client = makeClient { request in
            XCTAssertEqual(request.url?.path, "/api/v2/public/questions/liked")
            return Self.response(
                for: request,
                statusCode: 200,
                body: Self.communityQuestionPageJSON(ids: ["current-account-liked"], totalCount: 1, offset: 0)
            )
        }
        let appState = AppState(
            settingsStore: store,
            remotePushBackendClient: client,
            appNotificationEventProvider: eventProvider
        )
        await appState.loadLikedCommunityQuestions(reset: true, userInitiated: true)
        let currentRegistration = try XCTUnwrap(store.loadRemotePushRegistration())
        var staleRegistration = currentRegistration
        staleRegistration.accessToken = "previous-account-access-token"

        try eventProvider.sendBackendUnauthorized(for: staleRegistration)

        XCTAssertTrue(appState.isCommunitySessionActive)
        XCTAssertTrue(appState.hasLoadedLikedCommunityQuestions)
        XCTAssertEqual(appState.likedCommunityQuestions.map(\.id), ["current-account-liked"])
        XCTAssertEqual(store.loadRemotePushRegistration()?.accessToken, currentRegistration.accessToken)
    }

    func testCreateQuestionSendsIdempotencyKeyAndDecodesAcceptedProcess() async throws {
        let client = makeClient { request in
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.url?.path, "/api/v1/studies/16/questions")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Idempotency-Key"), "request-key-1")
            return Self.response(
                for: request,
                statusCode: 202,
                body: """
                {
                  "correlationId": "correlation-1",
                  "studyId": "16",
                  "topicId": "16",
                  "status": "QUEUED",
                  "pollAfterMs": 250,
                  "submittedAt": "2026-07-27T12:00:00Z"
                }
                """
            )
        }

        let accepted = try await client.createQuestion(
            registration: Self.registration,
            studyID: 16,
            idempotencyKey: "request-key-1"
        )

        XCTAssertEqual(accepted.correlationID, "correlation-1")
        XCTAssertEqual(accepted.status, .queued)
        XCTAssertEqual(accepted.pollAfterMilliseconds, 250)
    }

    func testFetchProcessUsesCorrelationIDAndDecodesTerminalFailure() async throws {
        let client = makeClient { request in
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(
                request.url?.path,
                "/api/v1/question-processes/correlation-1"
            )
            return Self.response(
                for: request,
                statusCode: 200,
                body: """
                {
                  "correlationId": "correlation-1",
                  "status": "FAILED",
                  "currentStep": "GENERATING",
                  "terminal": true,
                  "pollAfterMs": null,
                  "questionId": null,
                  "question": null,
                  "failedStep": "GENERATING",
                  "error": {
                    "code": "QUESTION_GENERATION_FAILED",
                    "message": "Question generation failed.",
                    "retryable": false
                  },
                  "updatedAt": "2026-07-27T12:00:01Z",
                  "completedAt": null
                }
                """
            )
        }

        let process = try await client.fetchQuestionGenerationProcess(
            registration: Self.registration,
            correlationID: "correlation-1"
        )

        XCTAssertTrue(process.terminal)
        XCTAssertEqual(process.status, .failed)
        XCTAssertEqual(process.failedStep, .generating)
        XCTAssertEqual(process.error?.retryable, false)
    }

    func testFetchAnswerGradingProcessUsesCorrelationIDAndEventCursor() async throws {
        let client = makeClient { request in
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.url?.path, "/api/v1/answer-processes/grading-77")
            XCTAssertEqual(
                request.url?.absoluteString,
                "https://example.test/api/v1/answer-processes/grading-77?after=4"
            )
            return Self.response(
                for: request,
                statusCode: 200,
                body: """
                {
                  "correlationId": "grading-77",
                  "recordId": "record-77",
                  "status": "COMPLETED",
                  "questionStatus": "GRADED",
                  "terminal": true,
                  "pollAfterMs": null,
                  "events": [
                    {
                      "id": 5,
                      "recordId": "record-77",
                      "correlationId": "grading-77",
                      "status": "COMPLETED",
                      "questionStatus": "GRADED",
                      "errorMessage": null,
                      "occurredAt": "2026-07-27T12:00:01Z"
                    }
                  ],
                  "errorMessage": null,
                  "updatedAt": "2026-07-27T12:00:01Z"
                }
                """
            )
        }

        let process = try await client.fetchAnswerGradingProcess(
            registration: Self.registration,
            correlationID: "grading-77",
            afterEventID: 4
        )

        XCTAssertEqual(process.correlationID, "grading-77")
        XCTAssertEqual(process.recordID, "record-77")
        XCTAssertEqual(process.questionStatus, .graded)
        XCTAssertTrue(process.terminal)
        XCTAssertNil(process.pollAfterMilliseconds)
        XCTAssertEqual(process.events.map(\.id), [5])
        XCTAssertEqual(process.events.first?.status, .completed)
        XCTAssertEqual(process.events.first?.questionStatus, .graded)
    }

    func testSigningOutStopsAnswerGradingProcessPolling() async {
        let suiteName = "QuestionGenerationFlowTests-\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            XCTFail("Unable to create isolated user defaults.")
            return
        }
        defer {
            defaults.removePersistentDomain(forName: suiteName)
        }
        let databaseURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(suiteName).sqlite")
        defer {
            try? FileManager.default.removeItem(at: databaseURL)
        }

        let pollCounter = LockedRequestCounter()
        let client = makeClient { request in
            switch (request.httpMethod, request.url?.path) {
            case ("POST", "/api/v1/records/record-sign-out/answer"):
                return Self.response(
                    for: request,
                    statusCode: 200,
                    body: """
                    {
                      "id": "record-sign-out",
                      "question": {
                        "question": "How should polling react to sign-out?",
                        "expectedAnswerHint": null,
                        "createdAt": "2026-07-28T00:00:00Z"
                      },
                      "answer": "It should stop.",
                      "topic": "Concurrency",
                      "difficulty": 5,
                      "gradingRequestId": "grading-sign-out",
                      "gradingStatus": "QUEUED"
                    }
                    """
                )
            case ("GET", "/api/v1/answer-processes/grading-sign-out"):
                pollCounter.increment()
                return Self.response(
                    for: request,
                    statusCode: 200,
                    body: """
                    {
                      "correlationId": "grading-sign-out",
                      "recordId": "record-sign-out",
                      "status": "QUEUED",
                      "terminal": false,
                      "pollAfterMs": 1000,
                      "events": [],
                      "errorMessage": null,
                      "updatedAt": "2026-07-28T00:00:00Z"
                    }
                    """
                )
            case ("POST", "/api/v1/auth/logout"):
                return Self.response(for: request, statusCode: 200, body: "{}")
            default:
                XCTFail("Unexpected request: \(request.httpMethod ?? "-") \(request.url?.path ?? "-")")
                return Self.response(for: request, statusCode: 500, body: "{}")
            }
        }
        let store = SettingsStore(
            defaults: defaults,
            recordDatabaseURL: databaseURL,
            usesSecureBackendIdentityStorage: false
        )
        store.saveIsCommunitySignedIn(true)
        store.saveRemotePushRegistration(
            RemotePushRegistration(
                deviceID: "device-1",
                clientSecret: "client-secret",
                apnsToken: "",
                accessToken: "eyJhbGciOiJub25lIiwidHlwIjoiSldUIn0.eyJkZXZpY2VfaWQiOiJkZXZpY2UtMSIsImlzX2Fub255bW91cyI6ZmFsc2UsInN0YXR1cyI6IkFDVElWRSJ9.",
                accessTokenExpiresAt: Date().addingTimeInterval(3_600)
            )
        )
        let appState = AppState(settingsStore: store, remotePushBackendClient: client)
        let record = StudyRecord(
            id: "record-sign-out",
            question: QuestionItem(
                question: "How should polling react to sign-out?",
                expectedAnswerHint: nil,
                createdAt: Date()
            ),
            topic: "Concurrency",
            difficulty: .intermediate
        )

        let gradingTask = Task { @MainActor in
            await appState.gradeRecord(record, answer: "It should stop.")
        }
        for _ in 0..<100 where pollCounter.value == 0 {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(
            pollCounter.value,
            1,
            "Polling did not start. error=\(appState.errorMessage ?? "nil"), status=\(appState.statusMessage ?? "nil")"
        )

        appState.signOutFromCommunity()
        await gradingTask.value
        try? await Task.sleep(nanoseconds: 200_000_000)

        XCTAssertEqual(
            pollCounter.value,
            1,
            "Polling continued or never started. error=\(appState.errorMessage ?? "nil"), status=\(appState.statusMessage ?? "nil")"
        )
        XCTAssertFalse(appState.isGradingAnswer)
        XCTAssertNil(appState.answerGradingStatusMessage)
    }

    func testLeavingAnswerScreenStopsThreeSecondPollingImmediately() async {
        let suiteName = "QuestionGenerationFlowTests-\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            XCTFail("Unable to create isolated user defaults.")
            return
        }
        defer {
            defaults.removePersistentDomain(forName: suiteName)
        }
        let databaseURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(suiteName).sqlite")
        defer {
            try? FileManager.default.removeItem(at: databaseURL)
        }

        let pollCounter = LockedRequestCounter()
        let client = makeClient { request in
            switch (request.httpMethod, request.url?.path) {
            case ("POST", "/api/v1/records/record-screen-exit/answer"):
                return Self.response(
                    for: request,
                    statusCode: 200,
                    body: """
                    {
                      "id": "record-screen-exit",
                      "question": {
                        "question": "What should happen after leaving the screen?",
                        "expectedAnswerHint": null,
                        "createdAt": "2026-07-28T00:00:00Z"
                      },
                      "answer": "Polling should stop.",
                      "topic": "Concurrency",
                      "difficulty": 5,
                      "gradingRequestId": "grading-screen-exit",
                      "gradingStatus": "QUEUED"
                    }
                    """
                )
            case ("GET", "/api/v1/answer-processes/grading-screen-exit"):
                pollCounter.increment()
                return Self.response(
                    for: request,
                    statusCode: 200,
                    body: """
                    {
                      "correlationId": "grading-screen-exit",
                      "recordId": "record-screen-exit",
                      "status": "QUEUED",
                      "terminal": false,
                      "pollAfterMs": 250,
                      "events": [],
                      "errorMessage": null,
                      "updatedAt": "2026-07-28T00:00:00Z"
                    }
                    """
                )
            default:
                XCTFail("Unexpected request: \(request.httpMethod ?? "-") \(request.url?.path ?? "-")")
                return Self.response(for: request, statusCode: 500, body: "{}")
            }
        }
        let store = SettingsStore(
            defaults: defaults,
            recordDatabaseURL: databaseURL,
            usesSecureBackendIdentityStorage: false
        )
        store.saveRemotePushRegistration(
            RemotePushRegistration(
                deviceID: "device-1",
                clientSecret: "client-secret",
                apnsToken: "",
                accessToken: "eyJhbGciOiJub25lIiwidHlwIjoiSldUIn0.eyJkZXZpY2VfaWQiOiJkZXZpY2UtMSIsImlzX2Fub255bW91cyI6ZmFsc2UsInN0YXR1cyI6IkFDVElWRSJ9.",
                accessTokenExpiresAt: Date().addingTimeInterval(3_600)
            )
        )
        let sleepProvider = BlockingRecordingAppSleepProvider()
        let appState = AppState(
            settingsStore: store,
            remotePushBackendClient: client,
            appSleepProvider: sleepProvider
        )
        let record = StudyRecord(
            id: "record-screen-exit",
            question: QuestionItem(
                question: "What should happen after leaving the screen?",
                expectedAnswerHint: nil,
                createdAt: Date()
            ),
            topic: "Concurrency",
            difficulty: .intermediate
        )
        let ownerID = UUID().uuidString
        let gradingTask = Task { @MainActor in
            await appState.gradeRecord(
                record,
                answer: "Polling should stop.",
                pollingOwnerID: ownerID
            )
        }

        for _ in 0..<100 {
            if !(await sleepProvider.requestedNanoseconds()).isEmpty {
                break
            }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }

        let requestedNanoseconds = await sleepProvider.requestedNanoseconds()
        XCTAssertEqual(requestedNanoseconds, [3_000_000_000])
        XCTAssertEqual(pollCounter.value, 1)
        let persistedQueuedRecord = try? XCTUnwrap(
            store.loadStudyRecords().first(where: { $0.id == record.id })
        )
        XCTAssertEqual(persistedQueuedRecord?.answer, "Polling should stop.")
        XCTAssertEqual(persistedQueuedRecord?.gradingRequestID, "grading-screen-exit")
        XCTAssertEqual(persistedQueuedRecord?.gradingStatus, .queued)

        appState.cancelAnswerGradingPolling(
            ownerID: ownerID,
            reason: "test-screen-disappeared"
        )
        await gradingTask.value
        try? await Task.sleep(nanoseconds: 50_000_000)

        XCTAssertEqual(pollCounter.value, 1)
        XCTAssertFalse(appState.isGradingAnswer)
        XCTAssertNil(appState.answerGradingStatusMessage)
        XCTAssertTrue(appState.isAnswerGradingInProgress(for: persistedQueuedRecord))
        XCTAssertEqual(
            appState.gradingPresentationMessage(for: persistedQueuedRecord),
            appState.strings.gradingQueued
        )
        var requestOnlyRecord = persistedQueuedRecord
        requestOnlyRecord?.gradingStatus = nil
        XCTAssertTrue(appState.isAnswerGradingInProgress(for: requestOnlyRecord))
        XCTAssertEqual(
            appState.gradingPresentationMessage(for: requestOnlyRecord),
            appState.strings.gradingQueued
        )
    }

    func testReopeningStudyRoomRestoresPersistedAnswerAndGradingState() async throws {
        let suiteName = "QuestionGenerationFlowTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let databaseURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(suiteName).sqlite")
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: databaseURL)
        }

        let category = StudyCategory(
            id: "11",
            title: "운영체제",
            difficulty: .intermediate
        )
        let question = QuestionItem(
            question: "프로세스와 스레드의 차이는 무엇인가요?",
            expectedAnswerHint: nil,
            createdAt: Date(timeIntervalSince1970: 1_753_660_800)
        )
        let store = SettingsStore(
            defaults: defaults,
            recordDatabaseURL: databaseURL,
            usesSecureBackendIdentityStorage: false
        )
        store.saveSettings(
            StudySettings(
                topic: category.title,
                difficulty: category.difficulty,
                customPrompt: StudySettings.defaultCustomPrompt,
                intervalMinutes: 15,
                studyCategories: [category],
                selectedStudyCategoryID: category.id
            )
        )
        store.saveStudyRecord(
            StudyRecord(
                id: "record-11",
                studyID: 11,
                question: question,
                topic: category.title,
                difficulty: category.difficulty
            )
        )
        store.saveQuestion(question)
        store.saveLastAnswer("")
        store.saveRemotePushRegistration(Self.signedInRegistration)

        let client = makeClient { request in
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.url?.path, "/api/v2/studies/11")
            return Self.response(
                for: request,
                statusCode: 200,
                body: """
                {
                  "id": 11,
                  "topic": "운영체제",
                  "difficultyLevel": 5,
                  "intervalMinutes": 15,
                  "enabled": true,
                  "activeForQuestions": true,
                  "notificationSound": null,
                  "customPrompt": "짧게",
                  "openaiModel": "gpt-5.4",
                  "maxHistoryCount": 100,
                  "nextDueAt": null,
                  "lastSentAt": null,
                  "lastError": null,
                  "pendingQuestion": null,
                  "latestQuestion": {
                    "id": "record-11",
                    "studyId": 11,
                    "question": {
                      "question": "프로세스와 스레드의 차이는 무엇인가요?",
                      "expectedAnswerHint": null,
                      "createdAt": "2025-07-28T00:00:00Z"
                    },
                    "answer": "프로세스는 독립된 메모리를 갖고 스레드는 메모리를 공유합니다.",
                    "gradingResult": null,
                    "topic": "운영체제",
                    "difficulty": 5,
                    "answeredAt": "2025-07-28T00:01:00Z",
                    "isPublic": true,
                    "gradingRequestId": "grading-11",
                    "questionStatus": "FAILED",
                    "gradingStatus": "FAILED",
                    "gradingError": "일시적인 채점 오류"
                  },
                  "createdAt": "2025-07-28T00:00:00Z",
                  "updatedAt": "2025-07-28T00:01:00Z"
                }
                """
            )
        }
        let appState = AppState(settingsStore: store, remotePushBackendClient: client)

        await appState.prepareStudyRoom(categoryID: category.id)

        let restored = try XCTUnwrap(
            appState.studyRoomRecordForDisplay(categoryID: category.id)
        )
        XCTAssertEqual(
            restored.answer,
            "프로세스는 독립된 메모리를 갖고 스레드는 메모리를 공유합니다."
        )
        XCTAssertEqual(restored.gradingRequestID, "grading-11")
        XCTAssertEqual(restored.gradingStatus, .failed)
        XCTAssertTrue(restored.isSubmittedRecord)
        XCTAssertFalse(restored.isPendingStudyQuestion)
        XCTAssertFalse(StudyAnswerPresentationPolicy.shouldShowEditor(for: restored))
        XCTAssertEqual(appState.recordTotalCount, 1)
        XCTAssertNil(StudyRecordScorePolicy.average(records: [restored]))
        XCTAssertEqual(store.loadStudyRecords().first?.answer, restored.answer)
        XCTAssertEqual(appState.lastAnswer, restored.answer)
    }

    func testReopeningStudyRoomUsesDetailEndpointAndShowsLatestCompletedQuestionWhenNoPendingQuestionExists() async throws {
        let suiteName = "QuestionGenerationFlowTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let databaseURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(suiteName).sqlite")
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: databaseURL)
        }

        let category = StudyCategory(id: "42", title: "Swift", difficulty: .level5)
        let store = SettingsStore(
            defaults: defaults,
            recordDatabaseURL: databaseURL,
            usesSecureBackendIdentityStorage: false
        )
        store.saveSettings(
            StudySettings(
                topic: category.title,
                difficulty: category.difficulty,
                customPrompt: StudySettings.defaultCustomPrompt,
                intervalMinutes: 30,
                studyCategories: [category],
                selectedStudyCategoryID: category.id
            )
        )
        store.saveRemotePushRegistration(Self.signedInRegistration)
        let requestedPaths = LockedValue<[String]>([])
        let client = makeClient { request in
            requestedPaths.set(requestedPaths.value + [request.url?.path ?? ""])
            return Self.response(
                for: request,
                statusCode: 200,
                body: """
                {
                  "id": 42,
                  "topic": "Swift",
                  "difficultyLevel": 5,
                  "intervalMinutes": 30,
                  "enabled": true,
                  "activeForQuestions": true,
                  "notificationSound": null,
                  "customPrompt": "",
                  "openaiModel": "gpt-5.4",
                  "maxHistoryCount": 100,
                  "nextDueAt": null,
                  "lastSentAt": null,
                  "lastError": null,
                  "pendingQuestion": null,
                  "latestQuestion": {
                    "id": "latest-42",
                    "studyId": 42,
                    "question": {
                      "question": "가장 최근 완료 질문",
                      "expectedAnswerHint": null,
                      "createdAt": "2026-07-30T00:00:00Z"
                    },
                    "answer": "사용자 답변",
                    "gradingResult": {
                      "score": 90,
                      "correct": true,
                      "feedback": "좋아요",
                      "explanation": "완료된 채점 설명"
                    },
                    "topic": "Swift",
                    "difficulty": 5,
                    "answeredAt": "2026-07-30T00:01:00Z",
                    "timeDisplay": {
                      "timestamp": "2026-07-30T00:01:00Z",
                      "relativeText": "3분 전",
                      "language": "ko",
                      "generatedAt": "2026-07-30T00:04:00Z"
                    },
                    "isPublic": true,
                    "gradingRequestId": "grading-42",
                    "gradingStatus": "COMPLETED",
                    "gradingError": null
                  },
                  "createdAt": "2026-07-30T00:00:00Z",
                  "updatedAt": "2026-07-30T00:01:00Z"
                }
                """
            )
        }
        let appState = AppState(settingsStore: store, remotePushBackendClient: client)

        await appState.prepareStudyRoom(categoryID: category.id)

        XCTAssertEqual(requestedPaths.value, ["/api/v2/studies/42"])
        let displayed = try XCTUnwrap(appState.studyRoomRecordForDisplay(categoryID: category.id))
        XCTAssertEqual(displayed.id, "latest-42")
        XCTAssertEqual(displayed.answer, "사용자 답변")
        XCTAssertEqual(displayed.gradingResult?.feedback, "좋아요")
        XCTAssertEqual(displayed.timeDisplay?.relativeText, "3분 전")
        XCTAssertEqual(displayed.timeDisplay?.timestamp, displayed.answeredAt)
        XCTAssertEqual(store.loadStudyRecords().first?.timeDisplay, displayed.timeDisplay)
    }

    func testReopeningStudyRoomResumesPersistedAnswerGrading() async throws {
        let suiteName = "QuestionGenerationFlowTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let databaseURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(suiteName).sqlite")
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: databaseURL)
        }

        let category = StudyCategory(
            id: "12",
            title: "데이터베이스",
            difficulty: .intermediate
        )
        let question = QuestionItem(
            question: "트랜잭션 격리 수준을 설명하세요.",
            expectedAnswerHint: nil,
            createdAt: Date(timeIntervalSince1970: 1_753_660_800)
        )
        let store = SettingsStore(
            defaults: defaults,
            recordDatabaseURL: databaseURL,
            usesSecureBackendIdentityStorage: false
        )
        store.saveSettings(
            StudySettings(
                topic: category.title,
                difficulty: category.difficulty,
                customPrompt: StudySettings.defaultCustomPrompt,
                intervalMinutes: 15,
                studyCategories: [category],
                selectedStudyCategoryID: category.id
            )
        )
        store.saveStudyRecord(
            StudyRecord(
                id: "record-12",
                studyID: 12,
                question: question,
                answer: "격리 수준은 동시성 문제와 일관성 사이의 균형을 정합니다.",
                topic: category.title,
                difficulty: category.difficulty,
                answeredAt: Date(timeIntervalSince1970: 1_753_660_860),
                gradingRequestID: "grading-12",
                gradingStatus: .judging,
                gradingLastEventID: 4
            )
        )
        store.saveRemotePushRegistration(Self.signedInRegistration)
        let gradingCursorQuery = LockedValue<String?>(nil)

        let client = makeClient { request in
            switch (request.httpMethod, request.url?.path) {
            case ("GET", "/api/v2/studies/12"):
                return Self.response(
                    for: request,
                    statusCode: 200,
                    body: """
                    {
                      "id": 12,
                      "topic": "데이터베이스",
                      "difficultyLevel": 5,
                      "intervalMinutes": 15,
                      "enabled": true,
                      "activeForQuestions": true,
                      "notificationSound": null,
                      "customPrompt": "짧게",
                      "openaiModel": "gpt-5.4",
                      "maxHistoryCount": 100,
                      "nextDueAt": null,
                      "lastSentAt": null,
                      "lastError": null,
                      "pendingQuestion": {
                        "id": "record-12",
                        "studyId": 12,
                        "question": {
                          "question": "트랜잭션 격리 수준을 설명하세요.",
                          "expectedAnswerHint": null,
                          "createdAt": "2025-07-28T00:00:00Z"
                        },
                        "answer": "격리 수준은 동시성 문제와 일관성 사이의 균형을 정합니다.",
                        "gradingResult": null,
                        "topic": "데이터베이스",
                        "difficulty": 5,
                        "answeredAt": "2025-07-28T00:01:00Z",
                        "isPublic": true,
                        "gradingRequestId": "grading-12",
                        "gradingStatus": "JUDGING",
                        "gradingError": null
                      },
                      "latestQuestion": null,
                      "createdAt": "2025-07-28T00:00:00Z",
                      "updatedAt": "2025-07-28T00:01:00Z"
                    }
                    """
                )
            case ("GET", "/api/v1/answer-processes/grading-12"):
                let queryItems = URLComponents(
                    url: request.url!,
                    resolvingAgainstBaseURL: false
                )?.queryItems
                gradingCursorQuery.set(
                    queryItems?.first(where: { $0.name == "after" })?.value
                )
                return Self.response(
                    for: request,
                    statusCode: 200,
                    body: """
                    {
                      "correlationId": "grading-12",
                      "recordId": "record-12",
                      "status": "COMPLETED",
                      "terminal": true,
                      "pollAfterMs": null,
                      "events": [
                        {
                          "id": 5,
                          "recordId": "record-12",
                          "correlationId": "grading-12",
                          "status": "COMPLETED",
                          "errorMessage": null,
                          "occurredAt": "2025-07-28T00:02:00Z"
                        }
                      ],
                      "errorMessage": null,
                      "updatedAt": "2025-07-28T00:02:00Z"
                    }
                    """
                )
            case ("GET", "/api/v2/records/record-12"):
                return Self.response(
                    for: request,
                    statusCode: 200,
                    body: """
                    {
                      "id": "record-12",
                      "studyId": 12,
                      "question": {
                        "question": "트랜잭션 격리 수준을 설명하세요.",
                        "expectedAnswerHint": null,
                        "createdAt": "2025-07-28T00:00:00Z"
                      },
                      "answer": "격리 수준은 동시성 문제와 일관성 사이의 균형을 정합니다.",
                      "gradingResult": {
                        "score": 91,
                        "correct": true,
                        "feedback": "핵심을 잘 설명했습니다.",
                        "explanation": "격리 수준별 현상까지 연결하면 더 좋습니다."
                      },
                      "topic": "데이터베이스",
                      "difficulty": 5,
                      "answeredAt": "2025-07-28T00:01:00Z",
                      "isPublic": true,
                      "gradingRequestId": "grading-12",
                      "gradingStatus": "COMPLETED",
                      "gradingError": null
                    }
                    """
                )
            default:
                return Self.response(for: request, statusCode: 500, body: "{}")
            }
        }
        let sleepProvider = RecordingAppSleepProvider()
        let appState = AppState(
            settingsStore: store,
            remotePushBackendClient: client,
            appSleepProvider: sleepProvider
        )

        await appState.prepareStudyRoom(
            categoryID: category.id,
            gradingPollingOwnerID: "study-view-12"
        )

        let restored = try XCTUnwrap(
            appState.studyRoomRecordForDisplay(categoryID: category.id)
        )
        XCTAssertEqual(
            restored.answer,
            "격리 수준은 동시성 문제와 일관성 사이의 균형을 정합니다."
        )
        XCTAssertEqual(restored.gradingResult?.score, 91)
        XCTAssertEqual(restored.gradingStatus, .completed)
        XCTAssertEqual(restored.gradingLastEventID, 5)
        XCTAssertEqual(
            gradingCursorQuery.value,
            "4",
            "Reopening must continue after the last persisted event instead of reading the stream from zero."
        )
        XCTAssertFalse(appState.isGradingAnswer)
        let replayDelays = await sleepProvider.requestedNanoseconds()
        XCTAssertEqual(
            replayDelays,
            [],
            "Reopening must use the process snapshot instead of replaying historical grading events."
        )
    }

    func testJapaneseLanguageUsesJapaneseLocaleAndBackendCode() {
        XCTAssertEqual(AppLanguage.japanese.locale.identifier, "ja_JP")
        XCTAssertEqual(AppLanguage.japanese.backendCode, "ja")
        XCTAssertEqual(AppLanguage.japanese.displayName, "日本語")
        XCTAssertEqual(AppStrings(language: .japanese).showOriginal, "原文を見る")
        XCTAssertEqual(AppStrings(language: .japanese).showTranslation, "翻訳を見る")
        XCTAssertEqual(AppStrings(language: .japanese).translatedIntoLanguage, "日本語に翻訳済み")
        XCTAssertEqual(AppStrings(language: .japanese).reviewCancelledPurchase, "購入確認と返金")
    }

    func testContentLanguageRecognizerSupportsKoreanEnglishAndJapanese() {
        XCTAssertEqual(
            ContentLanguageRecognizer.detect("이 답변은 한국어로 작성되었습니다.", fallback: .english),
            "ko"
        )
        XCTAssertEqual(
            ContentLanguageRecognizer.detect("This answer is written in English.", fallback: .korean),
            "en"
        )
        XCTAssertEqual(
            ContentLanguageRecognizer.detect("この回答は日本語で書かれています。", fallback: .english),
            "ja"
        )
        XCTAssertEqual(ContentLanguageRecognizer.detect("OK", fallback: .japanese), "ja")
    }

    func testActivityHeatmapAlignsWeeksAndOmitsFutureDates() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        calendar.firstWeekday = 2
        let today = try XCTUnwrap(calendar.date(from: DateComponents(year: 2024, month: 2, day: 29)))
        let current = ActivityHeatmapYear(year: 2024, calendar: calendar, now: today)
        XCTAssertEqual(current.weeks.flatMap(\.days).compactMap { $0 }.count, 60)
        XCTAssertEqual(current.weeks.last?.days[3], today)
        XCTAssertNil(try XCTUnwrap(current.weeks.last).days[4])
        XCTAssertEqual(current.weeks.compactMap(\.monthStart), [1, 2])

        let previous = ActivityHeatmapYear(year: 2023, calendar: calendar, now: today)
        let first = try XCTUnwrap(previous.weeks.first)
        XCTAssertNil(first.days[0])
        XCTAssertNotNil(first.days[6])
        XCTAssertEqual(previous.weeks.flatMap(\.days).compactMap { $0 }.count, 365)
        XCTAssertTrue(ActivityHeatmapYear(year: 2025, calendar: calendar, now: today).weeks.isEmpty)
    }

    func testStatisticsAutoRefreshIgnoresRapidTabReselection() {
        let now = Date(timeIntervalSince1970: 1_785_427_200)

        XCTAssertTrue(StatisticsAutoRefreshPolicy.shouldRefresh(lastRefreshAt: nil, now: now))
        XCTAssertFalse(
            StatisticsAutoRefreshPolicy.shouldRefresh(
                lastRefreshAt: now,
                now: now.addingTimeInterval(59)
            )
        )
        XCTAssertTrue(
            StatisticsAutoRefreshPolicy.shouldRefresh(
                lastRefreshAt: now,
                now: now.addingTimeInterval(60)
            )
        )
    }

    func testLocalizationMetadataDecodesMixedSourceAndDisplayLanguages() throws {
        let data = Data(
            """
            {
              "question": {
                "sourceLanguage": "en",
                "requestedLanguage": "ja",
                "displayLanguage": "ja",
                "translationState": "TRANSLATED",
                "isTranslated": true,
                "originalAvailable": true,
                "translationReason": "EXPLICIT_TL"
              },
              "answer": {
                "sourceLanguage": "ko",
                "requestedLanguage": "ja",
                "displayLanguage": "ko",
                "translationState": "PENDING",
                "isTranslated": false,
                "originalAvailable": true,
                "translationReason": "EXPLICIT_TL"
              },
              "aiResponse": null
            }
            """.utf8
        )

        let metadata = try JSONDecoder().decode(RecordLocalizationMetadata.self, from: data)

        XCTAssertTrue(metadata.containsTranslation)
        XCTAssertTrue(metadata.containsPendingTranslation)
        XCTAssertEqual(metadata.question.sourceLanguage, "en")
        XCTAssertEqual(metadata.question.displayLanguage, "ja")
        XCTAssertEqual(metadata.answer?.sourceLanguage, "ko")
        XCTAssertEqual(metadata.answer?.displayLanguage, "ko")
    }

    func testLocalizationMetadataDecodesLegacyTranslatedField() throws {
        let data = Data(
            """
            {
              "sourceLanguage": "ko",
              "requestedLanguage": "ko",
              "displayLanguage": "ko",
              "translationState": "ORIGINAL",
              "translated": false,
              "originalAvailable": false,
              "translationReason": "EXPLICIT_TL"
            }
            """.utf8
        )

        let metadata = try JSONDecoder().decode(ContentLocalizationMetadata.self, from: data)

        XCTAssertFalse(metadata.isTranslated)
        XCTAssertEqual(metadata.displayLanguage, "ko")
    }

    func testSubmittedBackendAnswerOverridesStaleEditableDraft() throws {
        let suiteName = "SubmittedAnswerTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let databaseURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(suiteName).sqlite")
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: databaseURL)
        }

        let store = SettingsStore(
            defaults: defaults,
            recordDatabaseURL: databaseURL,
            usesSecureBackendIdentityStorage: false
        )
        let record = StudyRecord(
            id: "submitted-answer",
            question: QuestionItem(
                question: "트랜잭션이란 무엇인가요?",
                expectedAnswerHint: nil,
                createdAt: Date()
            ),
            answer: "서버가 수락한 최종 답변",
            topic: "데이터베이스",
            difficulty: .intermediate,
            gradingRequestID: "grading-submitted",
            gradingStatus: .judging
        )
        store.saveAnswerDraft("제출 전에 남아 있던 편집 초안", recordID: record.id)
        let appState = AppState(settingsStore: store)

        XCTAssertEqual(appState.answerDraft(for: record), "서버가 수락한 최종 답변")
        XCTAssertFalse(StudyAnswerPresentationPolicy.shouldShowEditor(for: record))
        XCTAssertEqual(
            StudyAnswerPresentationPolicy.submittedAnswer(for: record),
            "서버가 수락한 최종 답변"
        )

        var unansweredRecord = record
        unansweredRecord.answer = nil
        unansweredRecord.gradingRequestID = nil
        unansweredRecord.correlationID = nil
        unansweredRecord.gradingStatus = nil
        unansweredRecord.questionStatus = .ungraded
        XCTAssertTrue(StudyAnswerPresentationPolicy.shouldShowEditor(for: unansweredRecord))
        XCTAssertEqual(appState.answerDraft(for: unansweredRecord), "제출 전에 남아 있던 편집 초안")
    }

    func testLearningRhythmUpdatesSettingsDraftAndSurvivesRelaunch() throws {
        let suiteName = "LearningRhythmTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let databaseURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(suiteName).sqlite")
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: databaseURL)
        }

        let store = SettingsStore(
            defaults: defaults,
            recordDatabaseURL: databaseURL,
            usesSecureBackendIdentityStorage: false
        )
        let appState = AppState(settingsStore: store)

        appState.setTimerInterval(47)

        XCTAssertEqual(appState.settings.intervalMinutes, 47)
        XCTAssertEqual(appState.draftSettings.intervalMinutes, 47)
        XCTAssertEqual(store.loadSettings().intervalMinutes, 47)

        let relaunchedState = AppState(settingsStore: store)
        XCTAssertEqual(relaunchedState.settings.intervalMinutes, 47)
        XCTAssertEqual(relaunchedState.draftSettings.intervalMinutes, 47)
    }

    func testBackendSettingsRefreshUsesAuthoritativeServerLearningRhythm() async throws {
        let suiteName = "BackendLearningRhythmTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let databaseURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(suiteName).sqlite")
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: databaseURL)
        }

        let store = SettingsStore(
            defaults: defaults,
            recordDatabaseURL: databaseURL,
            usesSecureBackendIdentityStorage: false
        )
        store.saveSettings(
            StudySettings(
                topic: "Redis",
                difficulty: .level6,
                customPrompt: StudySettings.defaultCustomPrompt,
                intervalMinutes: 15,
                studyCategories: [StudyCategory(title: "Redis", difficulty: .level6)]
            )
        )
        store.saveRemotePushRegistration(Self.signedInRegistration)
        let client = makeClient { request in
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.url?.path, "/api/v1/settings")
            return Self.response(
                for: request,
                statusCode: 200,
                body: """
                {
                  "topic": "Redis",
                  "difficultyLevel": 6,
                  "intervalMinutes": 47,
                  "enabled": true,
                  "notificationSound": "default",
                  "customPrompt": "",
                  "appLanguage": "ko",
                  "openAIModel": "\(StudySettings.defaultOpenAIModel)",
                  "maxHistoryCount": 100,
                  "isQuestionPublic": true,
                  "openAIKeyConfigured": true
                }
                """
            )
        }
        let appState = AppState(settingsStore: store, remotePushBackendClient: client)

        appState.beginSettingsEditing()
        await appState.loadBackendSettingsForEditing()

        XCTAssertEqual(appState.settings.intervalMinutes, 47)
        XCTAssertEqual(appState.draftSettings.intervalMinutes, 47)
        XCTAssertEqual(store.loadSettings().intervalMinutes, 47)
    }

    func testBackendSettingsWithoutLearningRhythmFailsInsteadOfDefaultingToFifteen() async throws {
        let client = makeClient { request in
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.url?.path, "/api/v1/settings")
            return Self.response(
                for: request,
                statusCode: 200,
                body: """
                {
                  "topic": "Redis",
                  "difficultyLevel": 6,
                  "enabled": true,
                  "notificationSound": "default",
                  "customPrompt": "",
                  "appLanguage": "ko",
                  "openAIModel": "\(StudySettings.defaultOpenAIModel)",
                  "maxHistoryCount": 100,
                  "isQuestionPublic": true,
                  "openAIKeyConfigured": true
                }
                """
            )
        }

        do {
            _ = try await client.fetchSettings(registration: Self.registration)
            XCTFail("Missing intervalMinutes must not silently become 15 minutes.")
        } catch DecodingError.keyNotFound(let key, _) {
            XCTAssertEqual(key.stringValue, "intervalMinutes")
        } catch {
            XCTFail("Expected a missing intervalMinutes decoding error, got \(error).")
        }
    }

    func testFirstSettingsLoadReadsServerBeforeUploadingLocalDefault() async throws {
        let suiteName = "BackendSettingsBootstrapTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let databaseURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(suiteName).sqlite")
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: databaseURL)
        }

        let store = SettingsStore(
            defaults: defaults,
            recordDatabaseURL: databaseURL,
            usesSecureBackendIdentityStorage: false
        )
        let client = makeClient { request in
            switch (request.httpMethod, request.url?.path) {
            case ("POST", "/api/v1/devices/register"):
                return Self.response(
                    for: request,
                    statusCode: 200,
                    body: """
                    {
                      "deviceId": "device-bootstrap",
                      "clientSecret": "client-secret-bootstrap",
                      "accessToken": "\(Self.signedInRegistration.accessToken ?? "")",
                      "accessTokenExpiresAt": "2027-07-30T00:00:00Z"
                    }
                    """
                )
            case ("GET", "/api/v1/settings"):
                return Self.response(
                    for: request,
                    statusCode: 200,
                    body: """
                    {
                      "topic": "Redis",
                      "difficultyLevel": 6,
                      "intervalMinutes": 47,
                      "enabled": true,
                      "notificationSound": "default",
                      "customPrompt": "",
                      "appLanguage": "ko",
                      "openAIModel": "\(StudySettings.defaultOpenAIModel)",
                      "maxHistoryCount": 100,
                      "isQuestionPublic": true,
                      "openAIKeyConfigured": true
                    }
                    """
                )
            case ("PUT", "/api/v1/settings"):
                XCTFail("Local 15-minute default was uploaded before server settings were read.")
                return Self.response(for: request, statusCode: 200, body: "{}")
            default:
                XCTFail("Unexpected request: \(request.httpMethod ?? "-") \(request.url?.path ?? "-")")
                return Self.response(for: request, statusCode: 500, body: "{}")
            }
        }
        let appState = AppState(settingsStore: store, remotePushBackendClient: client)

        appState.beginSettingsEditing()
        await appState.loadBackendSettingsForEditing()

        XCTAssertEqual(appState.settings.intervalMinutes, 47)
        XCTAssertEqual(store.loadSettings().intervalMinutes, 47)
    }

    func testPendingProcessSurvivesSettingsStoreRecreation() {
        let suiteName = "QuestionGenerationFlowTests-\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            XCTFail("Unable to create isolated user defaults.")
            return
        }
        defer {
            defaults.removePersistentDomain(forName: suiteName)
        }
        let databaseURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(suiteName).sqlite")
        defer {
            try? FileManager.default.removeItem(at: databaseURL)
        }

        let pending = PendingQuestionGenerationProcess(
            idempotencyKey: "request-key-1",
            correlationID: "correlation-1",
            studyID: 16,
            studyCategoryID: "study-16",
            submittedAt: Date(timeIntervalSince1970: 1_785_153_600)
        )
        SettingsStore(
            defaults: defaults,
            recordDatabaseURL: databaseURL,
            usesSecureBackendIdentityStorage: false
        ).savePendingQuestionGenerationProcess(pending)

        let relaunchedStore = SettingsStore(
            defaults: defaults,
            recordDatabaseURL: databaseURL,
            usesSecureBackendIdentityStorage: false
        )
        XCTAssertEqual(relaunchedStore.loadPendingQuestionGenerationProcess(), pending)

        relaunchedStore.savePendingQuestionGenerationProcess(nil)
        XCTAssertNil(relaunchedStore.loadPendingQuestionGenerationProcess())
    }

    func testQuotaExceededStopsQuestionGenerationRetryLoop() {
        let error = RemotePushBackendError.httpStatus(
            403,
            "",
            BackendAPIError(
                code: "QUOTA_EXCEEDED",
                numericCode: 305,
                message: "Monthly question limit reached.",
                status: 403
            )
        )

        XCTAssertTrue(AppErrorHandlingUseCase().isPermanentBackendOperationError(error))
    }

    func testSettingsRequestOmitsClientDefaultsWithoutRootStudies() async throws {
        let client = makeClient { request in
            XCTAssertEqual(request.httpMethod, "PUT")
            XCTAssertEqual(request.url?.path, "/api/v1/settings")
            let bodyData = try Self.bodyData(from: request)
            let body = try XCTUnwrap(
                JSONSerialization.jsonObject(with: bodyData) as? [String: Any]
            )
            XCTAssertNil(body["customPrompt"])
            XCTAssertEqual(body["topic"] as? String, "")
            let schedules = try XCTUnwrap(body["schedules"] as? [[String: Any]])
            XCTAssertTrue(schedules.isEmpty)
            return Self.response(for: request, statusCode: 200, body: "{}")
        }

        try await client.updateSchedule(
            registration: Self.registration,
            settings: StudySettings(
                topic: "Swift",
                difficulty: .level5,
                customPrompt: StudySettings.defaultCustomPrompt,
                intervalMinutes: 15
            ),
            apiKey: nil,
            enabled: true
        )
    }

    func testSettingsRequestUsesFirstRootTopicWhenStudiesExist() async throws {
        let first = StudyCategory(id: "11", title: "Redis", difficulty: .level6)
        let second = StudyCategory(id: "12", title: "Kafka", difficulty: .level7)
        let client = makeClient { request in
            XCTAssertEqual(request.httpMethod, "PUT")
            XCTAssertEqual(request.url?.path, "/api/v1/settings")
            let body = try XCTUnwrap(
                JSONSerialization.jsonObject(with: Self.bodyData(from: request)) as? [String: Any]
            )
            XCTAssertEqual(body["topic"] as? String, first.title)
            let schedules = try XCTUnwrap(body["schedules"] as? [[String: Any]])
            XCTAssertEqual(schedules.compactMap { $0["topic"] as? String }, [first.title, second.title])
            return Self.response(for: request, statusCode: 200, body: "{}")
        }

        try await client.updateSchedule(
            registration: Self.registration,
            settings: StudySettings(
                topic: second.title,
                difficulty: second.difficulty,
                customPrompt: StudySettings.defaultCustomPrompt,
                intervalMinutes: 15,
                studyCategories: [first, second],
                selectedStudyCategoryID: second.id
            ),
            apiKey: nil,
            enabled: true
        )
    }

    func testServerRefreshDoesNotPromoteLocalizedFallbackRootsIntoMyStudies() async throws {
        let suiteName = "LocalizedFallbackStudyTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let databaseURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(suiteName).sqlite")
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: databaseURL)
        }

        let store = SettingsStore(
            defaults: defaults,
            recordDatabaseURL: databaseURL,
            usesSecureBackendIdentityStorage: false,
            preferredAppLanguageProvider: { .english }
        )
        store.saveHasCompletedOnboarding(true)
        store.saveSettings(.initial(for: .english))
        store.saveRemotePushRegistration(Self.signedInRegistration)
        let client = makeClient { request in
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.url?.path, "/api/v2/studies")
            return Self.response(
                for: request,
                statusCode: 200,
                body: Self.localizedFallbackStudyPageResponse
            )
        }
        let appState = AppState(settingsStore: store, remotePushBackendClient: client)

        await appState.refreshVisibleData()

        XCTAssertEqual(appState.rootStudyCategoriesForDisplay.map(\.title), ["English"])
        XCTAssertEqual(appState.settings.studyCategories.map(\.title), ["English"])
        XCTAssertEqual(store.loadSettings().studyCategories.map(\.title), ["English"])
    }

    func testAppUpdateCheckSendsInstalledVersionAndDecodesForcedCampaign() async throws {
        let client = makeClient { request in
            XCTAssertEqual(request.url?.path, "/api/v1/app-updates/check")
            XCTAssertEqual(request.httpMethod, "POST")
            let body = try JSONSerialization.jsonObject(with: Self.bodyData(from: request)) as? [String: Any]
            XCTAssertEqual(body?["platform"] as? String, "ios")
            let expectedVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
            let expectedBuild = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
            XCTAssertEqual(body?["currentVersion"] as? String, expectedVersion)
            XCTAssertEqual(body?["currentBuild"] as? String, expectedBuild)
            XCTAssertEqual(body?["language"] as? String, "ja")
            return Self.response(
                for: request,
                statusCode: 200,
                body: """
                {
                  "updateAvailable": true,
                  "shouldPresent": true,
                  "campaignId": 9,
                  "mode": "FORCE",
                  "targetVersion": "2.0.0",
                  "targetBuild": "100",
                  "title": "更新が必要です",
                  "message": "続けるには更新してください。",
                  "appStoreUrl": "https://apps.apple.com/app/id6774108938"
                }
                """
            )
        }

        let decision = try await client.checkAppUpdate(
            registration: Self.registration,
            language: .japanese
        )

        XCTAssertTrue(decision.updateAvailable)
        XCTAssertTrue(decision.shouldPresent)
        XCTAssertEqual(decision.mode, .force)
        XCTAssertEqual(decision.campaignID, 9)
    }

    func testAppUpdateDismissalEventUsesCampaignEndpoint() async throws {
        let client = makeClient { request in
            XCTAssertEqual(request.url?.path, "/api/v1/app-updates/42/events")
            XCTAssertEqual(request.httpMethod, "POST")
            let body = try JSONSerialization.jsonObject(with: Self.bodyData(from: request)) as? [String: Any]
            XCTAssertEqual(body?["event"] as? String, "DISMISSED")
            return Self.response(for: request, statusCode: 204, body: "")
        }

        try await client.recordAppUpdateEvent(
            registration: Self.registration,
            campaignID: 42,
            event: .dismissed
        )
    }

    func testPurchaseBillingDelayedUnauthorizedCannotRecoverPreviousAccountCredentials() async throws {
        let started = LockedValue(false)
        let tokenRequests = LockedRequestCounter()
        QuestionGenerationURLProtocol.responseDelayHandler = { request in
            guard request.url?.path == "/api/v1/billing/status" else { return 0 }
            started.set(true)
            return 250_000_000
        }
        try await withPurchaseBillingState(handler: { request in
            if request.url?.path == "/api/v1/auth/token" { tokenRequests.increment() }
            return Self.response(for: request, statusCode: 401, body: #"{"code":"AUTH_INVALID_ACCESS_TOKEN"}"#)
        }) { appState, store in
            let refresh = Task { @MainActor in try await appState.refreshBillingForPurchase() }
            let didStart = await self.waitUntil { started.value }
            XCTAssertTrue(didStart)
            var replacement = Self.signedInRegistration
            replacement.accessToken = Self.signedInRegistration.accessToken! + "replacement-account"
            store.saveRemotePushRegistration(replacement)
            // Owner replacement deliberately keeps the same signed-in flag and
            // backend, so a generation-only completion guard is insufficient.
            appState.communityProfile = CommunityUserProfile(
                id: 8, displayName: "Account B", status: "ACTIVE", provider: "GOOGLE", bio: "", avatarURL: nil
            )
            do {
                try await refresh.value
                XCTFail("A previous owner's request must be cancelled")
            } catch is CancellationError {
            } catch {
                XCTFail("Expected cancellation, got \(error)")
            }
            XCTAssertEqual(tokenRequests.value, 0, "A stale 401 must not start credential recovery")
            XCTAssertEqual(store.loadRemotePushRegistration()?.accessToken, replacement.accessToken)
            XCTAssertEqual(appState.communityProfile?.id, 8)
            XCTAssertTrue(appState.isCommunitySessionActive)
            XCTAssertNil(appState.billingStatus)
        }
    }

    func testPurchaseBillingDelayedTokenBootstrapCannotOverwriteReplacementAccount() async throws {
        let started = LockedValue(false)
        let statusRequests = LockedRequestCounter()
        QuestionGenerationURLProtocol.responseDelayHandler = { request in
            guard request.url?.path == "/api/v1/auth/token" else { return 0 }
            started.set(true)
            return 250_000_000
        }
        try await withPurchaseBillingState(handler: { request in
            if request.url?.path == "/api/v1/auth/token" {
                return Self.response(for: request, statusCode: 200, body: """
                {"accessToken":"\(Self.signedInRegistration.accessToken!)","accessTokenExpiresAt":"2030-08-29T00:00:00Z"}
                """)
            }
            statusRequests.increment()
            return Self.response(for: request, statusCode: 200, body: Self.tier1BillingStatusResponse)
        }) { appState, store in
            var expired = Self.signedInRegistration
            expired.accessToken = nil
            expired.accessTokenExpiresAt = nil
            store.saveRemotePushRegistration(expired)
            let refresh = Task { @MainActor in try await appState.refreshBillingForPurchase() }
            let didStart = await self.waitUntil { started.value }
            XCTAssertTrue(didStart)
            var replacement = Self.signedInRegistration
            replacement.accessToken = Self.signedInRegistration.accessToken! + "replacement-account"
            store.saveRemotePushRegistration(replacement)
            appState.communityProfile = CommunityUserProfile(
                id: 8, displayName: "Account B", status: "ACTIVE", provider: "GOOGLE", bio: "", avatarURL: nil
            )
            do {
                try await refresh.value
                XCTFail("A previous owner's token bootstrap must be cancelled")
            } catch is CancellationError {
            } catch {
                XCTFail("Expected cancellation, got \(error)")
            }
            XCTAssertEqual(statusRequests.value, 0)
            XCTAssertEqual(store.loadRemotePushRegistration()?.accessToken, replacement.accessToken)
            XCTAssertEqual(appState.communityProfile?.id, 8)
            XCTAssertTrue(appState.isCommunitySessionActive)
            XCTAssertNil(appState.billingStatus)
        }
    }

    func testNewerPurchaseBillingRequestPreventsOldUnauthorizedCredentialRecovery() async throws {
        let oldAuthorization = "Bearer \(Self.signedInRegistration.accessToken!)"
        let started = LockedValue(false)
        let tokenRequests = LockedRequestCounter()
        QuestionGenerationURLProtocol.responseDelayHandler = { request in
            guard request.url?.path == "/api/v1/billing/status",
                  request.value(forHTTPHeaderField: "Authorization") == oldAuthorization else { return 0 }
            started.set(true)
            return 250_000_000
        }
        try await withPurchaseBillingState(handler: { request in
            if request.url?.path == "/api/v1/auth/token" { tokenRequests.increment() }
            if request.value(forHTTPHeaderField: "Authorization") == oldAuthorization {
                return Self.response(for: request, statusCode: 401, body: #"{"code":"AUTH_INVALID_ACCESS_TOKEN"}"#)
            }
            return Self.response(for: request, statusCode: 200, body: Self.tier1BillingStatusResponse)
        }) { appState, store in
            let older = Task { @MainActor in try await appState.refreshBillingForPurchase() }
            let didStart = await self.waitUntil { started.value }
            XCTAssertTrue(didStart)
            // Rotate only the token for the same owner/device; the captured
            // account remains valid, but the newer request must win.
            var current = Self.signedInRegistration
            current.accessToken = Self.signedInRegistration.accessToken! + "refreshed-token"
            store.saveRemotePushRegistration(current)
            try await appState.refreshBillingForPurchase()
            do {
                try await older.value
                XCTFail("A superseded purchase preflight must be cancelled")
            } catch is CancellationError {
            } catch {
                XCTFail("Expected cancellation, got \(error)")
            }
            XCTAssertEqual(tokenRequests.value, 0)
            XCTAssertEqual(store.loadRemotePushRegistration()?.accessToken, current.accessToken)
            XCTAssertEqual(appState.communityProfile?.id, 7)
            XCTAssertEqual(appState.billingStatus?.tierCode, "TIER1")
            XCTAssertNil(appState.billingErrorMessage)
        }
    }

    func testBillingCheckoutCreatesPendingInvoiceBeforeStoreKitPurchase() async throws {
        let client = makeClient { request in
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.url?.path, "/api/v1/billing/checkouts")
            let body = try JSONSerialization.jsonObject(with: Self.bodyData(from: request)) as? [String: String]
            XCTAssertEqual(body?["productId"], "io.github.ghkdqhrbals.StudyMate.tier2.monthly")
            XCTAssertEqual(body?["idempotencyKey"], "ios-checkout-test")
            return Self.pendingInvoiceResponse(for: request)
        }

        let invoice = try await client.createBillingCheckout(
            registration: Self.signedInRegistration,
            productID: "io.github.ghkdqhrbals.StudyMate.tier2.monthly",
            idempotencyKey: "ios-checkout-test"
        )

        XCTAssertEqual(invoice.type, "NORMAL")
        XCTAssertEqual(invoice.status, "WAITING")
        XCTAssertNil(invoice.paymentId)
    }

    func testBillingTransactionSyncIncludesPendingInvoiceNumber() async throws {
        let invoiceNumber = UUID(uuidString: "9f041446-e898-4ef7-974d-91ac70e1a89b")!
        let client = makeClient { request in
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.url?.path, "/api/v1/billing/apple/transactions")
            let body = try JSONSerialization.jsonObject(with: Self.bodyData(from: request)) as? [String: String]
            XCTAssertEqual(body?["signedTransaction"], "signed-jws")
            XCTAssertEqual(body?["environment"], "SANDBOX")
            XCTAssertEqual(body?["invoiceNumber"]?.lowercased(), invoiceNumber.uuidString.lowercased())
            return Self.pendingInvoiceResponse(for: request)
        }

        _ = try await client.syncAppleTransaction(
            registration: Self.signedInRegistration,
            signedTransaction: "signed-jws",
            environment: "SANDBOX",
            invoiceNumber: invoiceNumber
        )
    }

    func testBillingCheckoutCanBeAbandonedAfterUserCancellation() async throws {
        let invoiceNumber = UUID(uuidString: "9f041446-e898-4ef7-974d-91ac70e1a89b")!
        let client = makeClient { request in
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(
                request.url?.path,
                "/api/v1/billing/checkouts/9f041446-e898-4ef7-974d-91ac70e1a89b/abandon"
            )
            return Self.pendingInvoiceResponse(for: request)
        }

        _ = try await client.abandonBillingCheckout(
            registration: Self.signedInRegistration,
            invoiceNumber: invoiceNumber
        )
    }

    func testRevenueCatConfirmationEncodesTheExactTransactionIdentifier() async throws {
        let invoiceNumber = UUID(uuidString: "9f041446-e898-4ef7-974d-91ac70e1a89b")!
        let client = makeClient { request in
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(
                request.url?.path,
                "/api/v1/billing/invoices/9f041446-e898-4ef7-974d-91ac70e1a89b/confirm"
            )
            XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")

            let body = try JSONSerialization.jsonObject(
                with: Self.bodyData(from: request)
            ) as? [String: Any]
            XCTAssertEqual(body?["transactionId"] as? String, "200000000000002")
            return Self.pendingInvoiceResponse(for: request)
        }

        _ = try await client.confirmRevenueCatTransaction(
            registration: Self.signedInRegistration,
            invoiceNumber: invoiceNumber,
            transactionID: "200000000000002"
        )
    }

    func testBillingInvoicesDecodeCompletedNormalAndLinkedRefundStates() async throws {
        let client = makeClient { request in
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.url?.path, "/api/v1/billing/invoices")
            return Self.response(
                for: request,
                statusCode: 200,
                body: """
                {
                  "limit": 20,
                  "offset": 0,
                  "invoices": [
                    {
                      "id": 41,
                      "invoiceNumber": "9f041446-e898-4ef7-974d-91ac70e1a89b",
                      "type": "NORMAL",
                      "originalInvoiceId": null,
                      "tierCode": "TIER2",
                      "productId": "io.github.ghkdqhrbals.StudyMate.tier2.monthly",
                      "status": "COMPLETED",
                      "version": 4,
                      "paymentId": 71,
                      "transactionId": "200000000000001",
                      "originalTransactionId": "200000000000001",
                      "paymentStatus": "SETTLED",
                      "priceMilliunits": 7900000,
                      "currency": "KRW",
                      "purchaseAt": "2026-08-03T00:00:00Z",
                      "expiresAt": "2026-09-03T00:00:00Z",
                      "createdAt": "2026-08-03T00:00:00Z",
                      "updatedAt": "2026-08-03T00:00:03Z",
                      "latestEventType": "FULFILLED"
                    },
                    {
                      "id": 42,
                      "invoiceNumber": "af041446-e898-4ef7-974d-91ac70e1a89b",
                      "type": "REFUND",
                      "originalInvoiceId": 41,
                      "tierCode": "TIER2",
                      "productId": "io.github.ghkdqhrbals.StudyMate.tier2.monthly",
                      "status": "WAITING",
                      "version": 2,
                      "paymentId": 71,
                      "transactionId": "200000000000001",
                      "originalTransactionId": "200000000000001",
                      "paymentStatus": "REFUND_PENDING",
                      "priceMilliunits": 7900000,
                      "currency": "KRW",
                      "purchaseAt": "2026-08-03T00:00:00Z",
                      "expiresAt": "2026-09-03T00:00:00Z",
                      "createdAt": "2026-08-03T00:00:04Z",
                      "updatedAt": "2026-08-03T00:00:05Z"
                    }
                  ]
                }
                """
            )
        }

        let page = try await client.fetchBillingInvoices(
            registration: Self.signedInRegistration,
            limit: 20,
            offset: 0
        )

        XCTAssertEqual(page.invoices.map(\.status), ["COMPLETED", "WAITING"])
        XCTAssertTrue(page.invoices[0].isRefundable)
        XCTAssertEqual(page.invoices[0].latestEventType, "FULFILLED")
        XCTAssertFalse(page.invoices[1].isRefundable)
        XCTAssertEqual(page.invoices[1].type, "REFUND")
        XCTAssertEqual(page.invoices[1].originalInvoiceId, 41)

        var cancelledCheckout = page.invoices[0]
        cancelledCheckout.status = "FAILED"
        cancelledCheckout.paymentId = nil
        cancelledCheckout.paymentStatus = nil
        cancelledCheckout.latestEventType = "CANCELLED"
        XCTAssertTrue(cancelledCheckout.requiresCustomerCenterResolution)

        var failedFulfillment = cancelledCheckout
        failedFulfillment.latestEventType = "FULFILLMENT_FAILED"
        XCTAssertFalse(failedFulfillment.requiresCustomerCenterResolution)

        var cancelledRefund = cancelledCheckout
        cancelledRefund.type = "REFUND"
        XCTAssertFalse(cancelledRefund.requiresCustomerCenterResolution)
    }

    private static let nestedStudyPageResponse = """
        {
          "studies": [
            {
              "id": 11,
              "topic": "Redis",
              "parentStudyId": null,
              "sortOrder": 0,
              "difficultyLevel": 10,
              "intervalMinutes": 30,
              "enabled": true,
              "activeForQuestions": true,
              "notificationSound": "default",
              "customPrompt": "",
              "openaiModel": "gpt-5.4",
              "maxHistoryCount": 100,
              "nextDueAt": null,
              "lastSentAt": null,
              "lastError": null,
              "pendingQuestion": null,
              "latestQuestion": null,
              "createdAt": "2026-08-01T00:00:00Z",
              "updatedAt": "2026-08-12T00:00:00Z"
            },
            {
              "id": 12,
              "topic": "메모리 관리와 만료 정책",
              "parentStudyId": 11,
              "sortOrder": 0,
              "difficultyLevel": 2,
              "intervalMinutes": 30,
              "enabled": true,
              "activeForQuestions": true,
              "notificationSound": "default",
              "customPrompt": "",
              "openaiModel": "gpt-5.4",
              "maxHistoryCount": 100,
              "nextDueAt": null,
              "lastSentAt": null,
              "lastError": null,
              "pendingQuestion": null,
              "latestQuestion": null,
              "createdAt": "2026-08-01T00:00:00Z",
              "updatedAt": "2026-08-12T00:00:00Z"
            }
          ],
          "totalCount": 2,
          "limit": 500,
          "offset": 0,
          "serverTime": "2026-08-12T00:00:00Z"
        }
        """

    private static let localizedFallbackStudyPageResponse = """
        {
          "studies": [
            {
              "id": 31,
              "topic": "내 학습",
              "difficultyLevel": 2,
              "intervalMinutes": 15,
              "enabled": true,
              "customPrompt": "",
              "openaiModel": "gpt-5.4",
              "maxHistoryCount": 100,
              "createdAt": "2026-08-01T00:00:00Z",
              "updatedAt": "2026-08-01T00:00:00Z"
            },
            {
              "id": 32,
              "topic": "My Study",
              "difficultyLevel": 2,
              "intervalMinutes": 15,
              "enabled": true,
              "customPrompt": "",
              "openaiModel": "gpt-5.4",
              "maxHistoryCount": 100,
              "createdAt": "2026-08-01T00:00:00Z",
              "updatedAt": "2026-08-01T00:00:00Z"
            },
            {
              "id": 33,
              "topic": "マイ学習",
              "difficultyLevel": 2,
              "intervalMinutes": 15,
              "enabled": true,
              "customPrompt": "",
              "openaiModel": "gpt-5.4",
              "maxHistoryCount": 100,
              "createdAt": "2026-08-01T00:00:00Z",
              "updatedAt": "2026-08-01T00:00:00Z"
            },
            {
              "id": 34,
              "topic": "English",
              "difficultyLevel": 4,
              "intervalMinutes": 30,
              "enabled": true,
              "customPrompt": "",
              "openaiModel": "gpt-5.4",
              "maxHistoryCount": 100,
              "createdAt": "2026-08-10T00:00:00Z",
              "updatedAt": "2026-08-10T00:00:00Z"
            }
          ],
          "totalCount": 4,
          "limit": 500,
          "offset": 0,
          "serverTime": "2026-08-16T00:00:00Z"
        }
        """

    private static let nestedStudyPageWithSecondChildResponse = """
        {
          "studies": [
            {
              "id": 11,
              "topic": "Redis",
              "parentStudyId": null,
              "sortOrder": 0,
              "difficultyLevel": 10,
              "intervalMinutes": 30,
              "enabled": true,
              "activeForQuestions": true,
              "notificationSound": "default",
              "customPrompt": "",
              "openaiModel": "gpt-5.4",
              "maxHistoryCount": 100,
              "nextDueAt": null,
              "lastSentAt": null,
              "lastError": null,
              "pendingQuestion": null,
              "latestQuestion": null,
              "createdAt": "2026-08-01T00:00:00Z",
              "updatedAt": "2026-08-12T00:00:00Z"
            },
            {
              "id": 12,
              "topic": "메모리 관리와 만료 정책",
              "parentStudyId": 11,
              "sortOrder": 0,
              "difficultyLevel": 2,
              "intervalMinutes": 30,
              "enabled": true,
              "activeForQuestions": true,
              "notificationSound": "default",
              "customPrompt": "",
              "openaiModel": "gpt-5.4",
              "maxHistoryCount": 100,
              "nextDueAt": null,
              "lastSentAt": null,
              "lastError": null,
              "pendingQuestion": null,
              "latestQuestion": null,
              "createdAt": "2026-08-01T00:00:00Z",
              "updatedAt": "2026-08-12T00:00:00Z"
            },
            {
              "id": 13,
              "topic": "지속성 설정: RDB와 AOF",
              "parentStudyId": 11,
              "sortOrder": 1,
              "difficultyLevel": 3,
              "intervalMinutes": 30,
              "enabled": true,
              "activeForQuestions": true,
              "notificationSound": "default",
              "customPrompt": "",
              "openaiModel": "gpt-5.4",
              "maxHistoryCount": 100,
              "nextDueAt": null,
              "lastSentAt": null,
              "lastError": null,
              "pendingQuestion": null,
              "latestQuestion": null,
              "createdAt": "2026-08-01T00:00:00Z",
              "updatedAt": "2026-08-12T00:00:00Z"
            }
          ],
          "totalCount": 3,
          "limit": 500,
          "offset": 0,
          "serverTime": "2026-08-12T00:00:00Z"
        }
        """

    private static let nestedChildStudyDetailResponse = """
        {
          "id": 12,
          "topic": "메모리 관리와 만료 정책",
          "parentStudyId": 11,
          "sortOrder": 0,
          "difficultyLevel": 2,
          "intervalMinutes": 30,
          "enabled": true,
          "activeForQuestions": true,
          "notificationSound": "default",
          "customPrompt": "",
          "openaiModel": "gpt-5.4",
          "maxHistoryCount": 100,
          "nextDueAt": null,
          "lastSentAt": null,
          "lastError": null,
          "pendingQuestion": null,
          "latestQuestion": {
            "id": "latest-child-12",
            "studyId": 12,
            "question": {
              "question": "Redis의 만료 정책을 설명하세요.",
              "expectedAnswerHint": null,
              "createdAt": "2026-08-12T00:01:00Z"
            },
            "answer": "TTL 만료 키를 주기적으로 제거합니다.",
            "gradingResult": {
              "score": 72,
              "correct": true,
              "feedback": "핵심을 설명했습니다.",
              "explanation": "능동 만료와 지연 만료가 함께 사용됩니다."
            },
            "topic": "메모리 관리와 만료 정책",
            "difficulty": 2,
            "answeredAt": "2026-08-12T00:02:00Z",
            "isPublic": false,
            "gradingRequestId": "grading-child-12",
            "gradingStatus": "COMPLETED",
            "gradingError": null
          },
          "createdAt": "2026-08-01T00:00:00Z",
          "updatedAt": "2026-08-12T00:02:00Z"
        }
        """

    private static let nestedPendingChildStudyDetailResponse = """
        {
          "id": 12,
          "topic": "메모리 관리와 만료 정책",
          "parentStudyId": 11,
          "sortOrder": 0,
          "difficultyLevel": 2,
          "intervalMinutes": 30,
          "enabled": true,
          "activeForQuestions": true,
          "notificationSound": "default",
          "customPrompt": "",
          "openaiModel": "gpt-5.4",
          "maxHistoryCount": 100,
          "pendingQuestion": {
            "id": "pending-child-12",
            "studyId": 12,
            "question": {
              "question": "Redis의 만료 정책을 설명하세요.",
              "expectedAnswerHint": null,
              "createdAt": "2026-08-12T00:01:00Z"
            },
            "answer": null,
            "gradingResult": null,
            "topic": "메모리 관리와 만료 정책",
            "difficulty": 2,
            "questionStatus": "UNGRADED",
            "isPublic": false
          },
          "latestQuestion": null,
          "createdAt": "2026-08-01T00:00:00Z",
          "updatedAt": "2026-08-12T00:02:00Z"
        }
        """

    private static let nestedRootStudyDetailResponse = """
        {
          "id": 11,
          "topic": "Redis",
          "parentStudyId": null,
          "sortOrder": 0,
          "difficultyLevel": 10,
          "intervalMinutes": 30,
          "enabled": true,
          "activeForQuestions": true,
          "notificationSound": "default",
          "customPrompt": "",
          "openaiModel": "gpt-5.4",
          "maxHistoryCount": 100,
          "nextDueAt": null,
          "lastSentAt": null,
          "lastError": null,
          "pendingQuestion": null,
          "latestQuestion": {
            "id": "latest-root-11",
            "studyId": 11,
            "question": {
              "question": "Redis를 한 문장으로 설명하세요.",
              "expectedAnswerHint": null,
              "createdAt": "2026-08-12T00:01:00Z"
            },
            "answer": "메모리 기반 데이터 저장소입니다.",
            "gradingResult": {
              "score": 72,
              "correct": true,
              "feedback": "핵심을 설명했습니다.",
              "explanation": "루트 질문입니다."
            },
            "topic": "Redis",
            "difficulty": 10,
            "answeredAt": "2026-08-12T00:02:00Z",
            "isPublic": false,
            "gradingRequestId": "grading-root-11",
            "gradingStatus": "COMPLETED",
            "gradingError": null
          },
          "createdAt": "2026-08-01T00:00:00Z",
          "updatedAt": "2026-08-12T00:02:00Z"
        }
        """

    private static let secondNestedChildStudyDetailResponse = """
        {
          "id": 13,
          "topic": "지속성 설정: RDB와 AOF",
          "parentStudyId": 11,
          "sortOrder": 1,
          "difficultyLevel": 3,
          "intervalMinutes": 30,
          "enabled": true,
          "activeForQuestions": true,
          "notificationSound": "default",
          "customPrompt": "",
          "openaiModel": "gpt-5.4",
          "maxHistoryCount": 100,
          "nextDueAt": null,
          "lastSentAt": null,
          "lastError": null,
          "pendingQuestion": null,
          "latestQuestion": {
            "id": "latest-child-13",
            "studyId": 13,
            "question": {
              "question": "Redis의 RDB와 AOF 차이를 설명하세요.",
              "expectedAnswerHint": null,
              "createdAt": "2026-08-12T00:01:00Z"
            },
            "answer": "RDB는 스냅샷이고 AOF는 명령 로그입니다.",
            "gradingResult": {
              "score": 84,
              "correct": true,
              "feedback": "차이를 정확히 설명했습니다.",
              "explanation": "두 지속성 방식의 절충점을 이해했습니다."
            },
            "topic": "지속성 설정: RDB와 AOF",
            "difficulty": 3,
            "answeredAt": "2026-08-12T00:02:00Z",
            "isPublic": false,
            "gradingRequestId": "grading-child-13",
            "gradingStatus": "COMPLETED",
            "gradingError": null
          },
          "createdAt": "2026-08-01T00:00:00Z",
          "updatedAt": "2026-08-12T00:02:00Z"
        }
        """

    private static let questionQuotaResponse = """
        {
          "usedCount": 2,
          "monthlyLimit": 30,
          "remainingCount": 28,
          "resetAt": "2026-09-12T00:00:00Z",
          "tierCode": "TIER1",
          "periodStartedAt": "2026-08-12T00:00:00Z",
          "reservedCount": 0,
          "baseLimit": 30,
          "bonusLimit": 0,
          "anchorType": "ACCOUNT_CREATED",
          "policyVersion": 2
        }
        """

    private static let tier1BillingStatusResponse = """
        {
          "tierCode": "TIER1",
          "adFree": false,
          "source": "FREE",
          "accessStatus": "ACTIVE",
          "renewalStatus": "NONE",
          "willRenew": false,
          "synchronizedAt": "2026-08-25T00:00:00Z",
          "quota": {
            "periodStartedAt": "2026-08-25T00:00:00Z",
            "resetAt": "2026-09-25T00:00:00Z",
            "anchorType": "ACCOUNT_CREATED",
            "baseLimit": 30,
            "bonusLimit": 0,
            "usedCount": 0,
            "reservedCount": 0,
            "remainingCount": 30,
            "policyVersion": 2
          }
        }
        """

    private static let nativeAdSlotFeedResponse = """
        {
          "questions": [],
          "items": [
            {
              "type": "NATIVE_AD_SLOT",
              "nativeAdSlot": {
                "slotId": "slot-tier1",
                "placement": "COMMUNITY_FEED"
              }
            }
          ],
          "totalCount": 0,
          "limit": 20,
          "offset": 0
        }
        """

    private func withPurchaseBillingState(
        handler: @escaping (URLRequest) throws -> (HTTPURLResponse, Data),
        operation: @MainActor (AppState, SettingsStore) async throws -> Void
    ) async throws {
        let suiteName = "PurchaseBillingIdentityTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let databaseURL = FileManager.default.temporaryDirectory.appendingPathComponent("\(suiteName).sqlite")
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: databaseURL)
        }
        let store = makeNestedStudyStore(defaults: defaults, databaseURL: databaseURL)
        let appState = AppState(
            settingsStore: store,
            remotePushBackendClient: makeClient(handler: handler),
            appNotificationEventProvider: TestAppNotificationEventProvider()
        )
        appState.communityProfile = CommunityUserProfile(
            id: 7, displayName: "Account A", status: "ACTIVE", provider: "GOOGLE", bio: "", avatarURL: nil
        )
        try await operation(appState, store)
    }

    private func withProfilePageState(
        handler: ((URLRequest) throws -> (HTTPURLResponse, Data))? = nil,
        operation: @MainActor (AppState, SettingsStore) async throws -> Void
    ) async throws {
        let suiteName = "ProfilePagePreparationTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let databaseURL = FileManager.default.temporaryDirectory.appendingPathComponent("\(suiteName).sqlite")
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: databaseURL)
        }
        let store = makeNestedStudyStore(defaults: defaults, databaseURL: databaseURL)
        let client = makeClient { request in
            if let handler {
                return try handler(request)
            }
            return Self.profilePageResponse(for: request)
        }
        let appState = AppState(settingsStore: store, remotePushBackendClient: client)
        try await operation(appState, store)
    }

    private static func profilePageResponse(for request: URLRequest) -> (HTTPURLResponse, Data) {
        switch request.url?.path {
        case "/api/v1/profile":
            return activeProfileResponse(for: request)
        case "/api/v1/billing/status":
            return response(for: request, statusCode: 200, body: tier1BillingStatusResponse)
        case "/api/v1/voice-tutor/status":
            return response(
                for: request, statusCode: 200,
                body: #"{"eligible":true,"tierCode":"TIER2","quota":{"limitSeconds":3600,"usedSeconds":120,"reservedSeconds":0,"remainingSeconds":3480}}"#
            )
        default:
            // The profile does not depend on the billing catalog or invoices.
            return response(for: request, statusCode: 503, body: "{}")
        }
    }

    private static func treeOpeningResponse(for request: URLRequest) -> (HTTPURLResponse, Data) {
        let body: String
        switch request.url?.path {
        case "/api/v1/profile": return activeProfileResponse(for: request)
        case "/api/v2/studies": body = nestedStudyPageResponse
        case "/api/v2/studies/12": body = nestedChildStudyDetailResponse
        case "/api/v1/questions/quota": body = questionQuotaResponse
        case "/api/v2/studies/12/learning-records", "/api/v2/studies/13/learning-records":
            body = #"{"items":[],"nextCursor":null,"hasMore":false,"limit":30}"#
        default:
            return response(for: request, statusCode: 500, body: "{}")
        }
        return response(for: request, statusCode: 200, body: body)
    }

    private func makeNestedStudyStore(
        defaults: UserDefaults,
        databaseURL: URL
    ) -> SettingsStore {
        let root = StudyCategory(id: "11", title: "Redis", difficulty: .level10)
        let store = SettingsStore(
            defaults: defaults,
            recordDatabaseURL: databaseURL,
            usesSecureBackendIdentityStorage: false
        )
        store.saveSettings(
            StudySettings(
                topic: root.title,
                difficulty: root.difficulty,
                customPrompt: StudySettings.defaultCustomPrompt,
                intervalMinutes: 30,
                studyCategories: [root],
                selectedStudyCategoryID: root.id
            )
        )
        store.saveRemotePushRegistration(Self.signedInRegistration)
        store.saveIsCommunitySignedIn(true)
        return store
    }

    private func waitUntil(
        maxAttempts: Int = 100,
        intervalNanoseconds: UInt64 = 20_000_000,
        condition: @MainActor () -> Bool
    ) async -> Bool {
        for _ in 0..<maxAttempts {
            if condition() {
                return true
            }
            try? await Task.sleep(nanoseconds: intervalNanoseconds)
        }
        return condition()
    }

    func testLegacyRecordDecodingDefaultsToIndependentOriginal() throws {
        let encoder = JSONEncoder()
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: encoder.encode(Self.threadRecord(id: "original"))) as? [String: Any])
        for key in ["source", "parentRecordId", "rootRecordId", "followUpDepth"] { json.removeValue(forKey: key) }
        let decoded = try JSONDecoder().decode(StudyRecord.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertEqual(decoded.followUpDepth, 0)
        XCTAssertEqual(decoded.threadRootID, "original")
        XCTAssertFalse(decoded.isFollowUp)
        XCTAssertFalse(decoded.isCustomQuestion)
    }

    func testFollowUpMetadataPersistsAndForcesPrivacy() throws {
        let record = Self.threadRecord(id: "second", depth: 2)
        let decoded = try JSONDecoder().decode(StudyRecord.self, from: JSONEncoder().encode(record))
        XCTAssertEqual(decoded, record)
        XCTAssertEqual(decoded.parentRecordID, "first")
        XCTAssertEqual(decoded.threadRootID, "original")
        XCTAssertFalse(decoded.isPublic)
        XCTAssertNil(decoded.asCommunityQuestion(author: nil))
    }

    func testFollowUpRequiresLatestGradedTurnAndStopsAtTwo() {
        let original = Self.threadRecord(id: "original")
        let first = Self.threadRecord(id: "first", depth: 1)
        let second = Self.threadRecord(id: "second", depth: 2)
        var pending = first
        pending.gradingResult = nil
        pending.questionStatus = .ungraded
        XCTAssertTrue(StudyFollowUpPolicy.canRequest(after: original, thread: [original]))
        XCTAssertFalse(StudyFollowUpPolicy.canRequest(after: original, thread: [original, pending]))
        XCTAssertFalse(StudyFollowUpPolicy.canRequest(after: pending, thread: [original, pending]))
        XCTAssertTrue(StudyFollowUpPolicy.canRequest(after: first, thread: [original, first]))
        XCTAssertFalse(StudyFollowUpPolicy.canRequest(after: second, thread: [original, first, second]))
        XCTAssertEqual(StudyFollowUpPolicy.orderedThread(containing: first, records: [second, original, first]).map(\.id), ["original", "first", "second"])
    }

    func testSkippedFollowUpIsReadOnlyAndDoesNotBlockNewQuestions() {
        let original = Self.threadRecord(id: "original")
        var skipped = Self.threadRecord(id: "first", depth: 1)
        skipped.gradingResult = nil
        skipped.answer = nil
        skipped.questionStatus = .skipped
        let records = RecordsStateStore(records: [original, skipped])
        XCTAssertFalse(StudyAnswerPresentationPolicy.shouldShowEditor(for: skipped))
        XCTAssertFalse(StudyAnswerPresentationPolicy.state(for: skipped).isInProgress)
        XCTAssertFalse(StudyFollowUpPolicy.canRequest(after: skipped, thread: [original, skipped]))
        XCTAssertTrue(records.pendingRecords.isEmpty)
        XCTAssertTrue(records.pendingRecordsIncludingCurrent(currentQuestion: skipped.question, gradingResult: nil, fallbackTopic: skipped.topic, fallbackDifficulty: .level5, matches: { $0.question == $1 }).isEmpty)
        XCTAssertEqual(StudyFollowUpPolicy.orderedThread(containing: original, records: records.records).map(\.id), ["original", "first"])
    }

    func testPrivateCustomQuestionsCannotBeGradedPublishedInFeedOrFollowedUp() {
        var custom = Self.threadRecord(id: "custom")
        custom.source = "custom_question"
        custom.isPublic = false
        custom.gradingResult = nil
        custom.questionStatus = .graded
        let records = RecordsStateStore(records: [custom])
        XCTAssertTrue(custom.isCompleted)
        XCTAssertFalse(custom.isPendingStudyQuestion)
        XCTAssertFalse(StudyAnswerPresentationPolicy.shouldShowEditor(for: custom))
        XCTAssertEqual(StudyAnswerPresentationPolicy.state(for: custom), .completed)
        XCTAssertTrue(records.pendingRecords.isEmpty)
        XCTAssertTrue(records.pendingRecordsIncludingCurrent(currentQuestion: custom.question, gradingResult: nil, fallbackTopic: custom.topic, fallbackDifficulty: .level5, matches: { $0.question == $1 }).isEmpty)
        XCTAssertFalse(StudyFollowUpPolicy.canRequest(after: custom, thread: [custom]))
        XCTAssertNil(custom.asCommunityQuestion(author: nil))
    }

    func testCoachedPracticeCannotChangeOriginalAbilityEstimate() {
        let original = Self.threadRecord(id: "original")
        var followUp = Self.threadRecord(id: "first", depth: 1)
        followUp.gradingResult?.score = 100
        followUp.difficulty = .level10
        XCTAssertEqual(TopicLevelRange.calculate(records: [original, followUp]), TopicLevelRange.calculate(records: [original]))
        XCTAssertNil(TopicLevelRange.calculate(records: [followUp]))
    }

    func testIdenticalQuestionTextKeepsThreadTurnsAndCustomRecordsDistinct() throws {
        let suite = "ThreadIdentity-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = SettingsStore(defaults: defaults)
        let original = Self.threadRecord(id: "original")
        var first = Self.threadRecord(id: "first", depth: 1)
        first.question.question = original.question.question
        var custom = Self.threadRecord(id: "custom")
        custom.source = "custom_question"
        custom.question.question = original.question.question
        store.saveStudyRecord(original)
        store.saveStudyRecord(first)
        store.saveStudyRecord(custom)
        XCTAssertEqual(Set(store.loadStudyRecords().map(\.id)), ["original", "first", "custom"])
        store.deleteStudyRecord(custom)
        XCTAssertEqual(Set(store.loadStudyRecords().map(\.id)), ["original", "first"])
        XCTAssertFalse(DeletedStudyRecordMarker(record: original, deletedAt: Date()).matches(first))
    }

    func testCustomDraftAndFollowUpRequestIdentitySurviveRelaunchSeparatelyFromAnswerDraft() throws {
        let suite = "CustomDraft-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = SettingsStore(defaults: defaults)
        let draft = CustomQuestionDraft(question: "직접 만든 질문", answer: "직접 작성한 답변", language: .korean, idempotencyKey: "custom-request-key")
        let pending = PendingQuestionGenerationProcess(idempotencyKey: "follow-up-request-key", correlationID: "process-id", studyID: 16, studyCategoryID: "16", submittedAt: Date(timeIntervalSince1970: 1_800_000_000), parentRecordID: "first")
        store.saveAnswerDraft("아직 제출하지 않은 답변", recordID: "unrelated")
        store.saveCustomQuestionDraft(draft, key: "7:16")
        store.savePendingQuestionGenerationProcess(pending)
        let reopened = SettingsStore(defaults: defaults)
        XCTAssertEqual(reopened.loadCustomQuestionDraft(key: "7:16"), draft)
        XCTAssertNil(reopened.loadCustomQuestionDraft(key: "8:16"))
        XCTAssertEqual(reopened.loadPendingQuestionGenerationProcess(), pending)
        XCTAssertEqual(reopened.loadAnswerDraft(recordID: "unrelated"), "아직 제출하지 않은 답변")
        reopened.saveCustomQuestionDraft(nil, key: "7:16")
        XCTAssertNil(reopened.loadCustomQuestionDraft(key: "7:16"))
        XCTAssertEqual(reopened.loadAnswerDraft(recordID: "unrelated"), "아직 제출하지 않은 답변")
    }

    func testCurrentRecordResolutionIgnoresUnrelatedTimestampCollisions() {
        let original = Self.threadRecord(id: "original")
        let unrelated = Self.threadRecord(id: "unrelated")
        let records = RecordsStateStore(records: [original, unrelated])
        let resolved = records.record(matching: original.question, matches: {
            $0.question.createdAt == $1.createdAt || StudyRecordIdentityPolicy.questionsMatch($0.question.question, $1.question)
        })
        XCTAssertEqual(resolved?.id, original.id)
    }

    func testCustomDraftCannotLeakAcrossAccountChanges() throws {
        let suite = "CustomDraftOwnership-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = SettingsStore(defaults: defaults, usesSecureBackendIdentityStorage: false)
        let appState = AppState(settingsStore: store)
        var access = appState.backendAccessState
        access.user.id = 7
        appState.backendAccessState = access
        let ownerID = appState.customQuestionDraftOwnerID
        let draft = CustomQuestionDraft(question: "Private question", answer: "Private answer", language: .english)
        appState.saveCustomQuestionDraft(draft, studyID: 16, ownerID: ownerID)
        access.user.id = 8
        appState.backendAccessState = access
        appState.saveCustomQuestionDraft(draft, studyID: 16, ownerID: ownerID)
        XCTAssertTrue(appState.customQuestionDraft(studyID: 16).question.isEmpty)
        access.user.id = 7
        appState.backendAccessState = access
        XCTAssertEqual(appState.customQuestionDraft(studyID: 16), draft)
    }

    func testCustomDraftNamespacesSameAccountAndStudyByBackendOrigin() throws {
        let suite = "CustomDraftOrigin-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = SettingsStore(defaults: defaults, usesSecureBackendIdentityStorage: false)
        let originEnvironmentKey = "BUDDYSTUDY_BACKEND_BASE_URL"
        let previousLaunchOrigin = ProcessInfo.processInfo.environment[originEnvironmentKey]
        defer {
            if let previousLaunchOrigin {
                setenv(originEnvironmentKey, previousLaunchOrigin, 1)
            } else {
                unsetenv(originEnvironmentKey)
            }
        }
        store.saveDeveloperAccessUnlocked(true)
        store.saveIsDebuggingEnabled(true)
        let client = makeClient { _ in
            XCTFail("Draft persistence must not request a server")
            throw URLError(.unsupportedURL)
        }
        let distribution = AppDistributionContext(isTestFlight: false, buildIdentifier: "1.3.0(130)", isDebugBuild: true)
        func app(at origin: String) -> AppState {
            // Launch configuration intentionally outranks the stored debug URL.
            // Use the same effective-origin path as the app, with isolated HTTP transport.
            setenv(originEnvironmentKey, origin, 1)
            store.saveDebugBackendBaseURL(origin)
            let state = AppState(settingsStore: store, remotePushBackendClient: client, appDistributionContext: distribution)
            var access = state.backendAccessState
            access.user.id = 7
            state.backendAccessState = access
            return state
        }
        let first = app(at: "https://first.example.test")
        let firstEffectiveOrigin = AppUseCasesProvider().displayBaseURL(
            isDebuggingEnabled: first.isDebuggingEnabled, debugBackendBaseURL: first.debugBackendBaseURL
        )
        XCTAssertEqual(firstEffectiveOrigin, "https://first.example.test")
        let firstDraft = CustomQuestionDraft(question: "First server question", answer: "Private first answer", language: .english)
        first.saveCustomQuestionDraft(firstDraft, studyID: 16, ownerID: first.customQuestionDraftOwnerID)
        let second = app(at: "https://second.example.test")
        let secondEffectiveOrigin = AppUseCasesProvider().displayBaseURL(
            isDebuggingEnabled: second.isDebuggingEnabled, debugBackendBaseURL: second.debugBackendBaseURL
        )
        XCTAssertEqual(secondEffectiveOrigin, "https://second.example.test")
        XCTAssertNotEqual(firstEffectiveOrigin, secondEffectiveOrigin, "The draft isolation scenario requires two different effective server origins.")
        XCTAssertTrue(second.customQuestionDraft(studyID: 16).question.isEmpty)
        let secondDraft = CustomQuestionDraft(question: "Second server question", answer: "Private second answer", language: .english)
        second.saveCustomQuestionDraft(secondDraft, studyID: 16, ownerID: second.customQuestionDraftOwnerID)
        XCTAssertEqual(first.customQuestionDraft(studyID: 16), firstDraft)
        XCTAssertEqual(second.customQuestionDraft(studyID: 16), secondDraft)
        XCTAssertEqual(app(at: "https://first.example.test").customQuestionDraft(studyID: 16), firstDraft)
    }

    func testCustomQAPreservesVisibilityWithoutScoreOrLevel() throws {
        for visible in [true, false] {
            let data = Data(#"{"id":"92","source":"custom_question","question":{"question":"Q","createdAt":0},"topic":"DB","difficulty":null,"answer":"A","public":\#(visible)}"#.utf8)
            let record = try JSONDecoder().decode(StudyRecord.self, from: data)
            XCTAssertEqual(record.isPublic, visible)
            XCTAssertTrue(record.isCompleted)
            XCTAssertFalse(record.isPendingStudyQuestion)
            XCTAssertNil(record.difficulty)
            XCTAssertNil(record.gradingResult)
        }
    }

    func testCustomQuestionValidationUsesServerUTF16Limits() {
        XCTAssertFalse(CustomQuestionDraft(question: " ", answer: "Answer", language: .english).canSave)
        XCTAssertTrue(CustomQuestionDraft(question: String(repeating: "😀", count: 2_000), answer: "Answer", language: .english).canSave)
        XCTAssertFalse(CustomQuestionDraft(question: String(repeating: "😀", count: 2_001), answer: "Answer", language: .english).canSave)
        XCTAssertFalse(CustomQuestionDraft(question: "Question", answer: String(repeating: "😀", count: 6_001), language: .english).canSave)
    }

    func testCreateFollowUpSendsParentAndStableIdempotencyKey() async throws {
        let client = makeClient { request in
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.url?.path, "/api/v1/records/first/follow-ups")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Idempotency-Key"), "follow-up-request-key")
            return Self.response(for: request, statusCode: 202, body: """
                {"correlationId":"follow-up-process","studyId":"16","topicId":"16","status":"QUEUED","pollAfterMs":250,"submittedAt":"2026-09-24T12:00:00Z"}
                """)
        }
        let result = try await client.createFollowUp(registration: Self.registration, recordID: "first", idempotencyKey: "follow-up-request-key")
        XCTAssertEqual(result.correlationID, "follow-up-process")
    }

    func testCustomQuestionUsesSeparateEndpointAndUnchangedDraftReplaysSameIdentity() async throws {
        let client = makeClient { request in
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.url?.path, "/api/v1/studies/16/custom-questions")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Idempotency-Key"), "custom-request-key")
            let data = try Self.bodyData(from: request)
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            XCTAssertEqual(body["question"] as? String, "직접 질문")
            XCTAssertEqual(body["answer"] as? String, "직접 답변")
            XCTAssertEqual(body["language"] as? String, "ko")
            XCTAssertEqual(body["useVisibilityDefault"] as? Bool, true)
            var record = Self.threadRecord(id: "custom")
            record.source = "custom_question"
            record.isPublic = true
            record.gradingResult = nil
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            return Self.response(for: request, statusCode: 201, body: String(decoding: try encoder.encode(record), as: UTF8.self))
        }
        let draft = CustomQuestionDraft(question: "직접 질문", answer: "직접 답변", language: .korean, idempotencyKey: "custom-request-key")
        let first = try await client.createCustomQuestion(registration: Self.registration, studyID: 16, draft: draft)
        let retried = try await client.createCustomQuestion(registration: Self.registration, studyID: 16, draft: draft)
        XCTAssertEqual(first.id, retried.id)
        XCTAssertTrue(first.isCustomQuestion)
        XCTAssertTrue(first.isPublic)
        XCTAssertNil(first.gradingResult)
    }

    func testThreadRefreshReconcilesDeletedTurnsWithoutChangingUnrelatedDraft() async throws {
        let suite = "ThreadRefresh-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = SettingsStore(defaults: defaults, usesSecureBackendIdentityStorage: false)
        store.saveIsCommunitySignedIn(true)
        store.saveRemotePushRegistration(Self.signedInRegistration)
        let original = Self.threadRecord(id: "original")
        let first = Self.threadRecord(id: "first", depth: 1)
        let removed = Self.threadRecord(id: "second", depth: 2)
        var pending = Self.threadRecord(id: "unrelated")
        pending.gradingResult = nil
        pending.answer = nil
        pending.questionStatus = .ungraded
        store.replaceStudyRecords([original, first, removed, pending])
        store.saveQuestion(pending.question)
        store.saveAnswerDraft("이어 쓰던 답변", recordID: pending.id)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let recordsJSON = String(decoding: try encoder.encode([original, first]), as: UTF8.self)
        let client = makeClient { request in
            XCTAssertEqual(request.url?.path, "/api/v2/records/original/thread")
            let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
            XCTAssertTrue(query.contains(URLQueryItem(name: "view", value: "localized")))
            return Self.response(for: request, statusCode: 200, body: "{\"records\":\(recordsJSON)}")
        }
        let appState = AppState(settingsStore: store, remotePushBackendClient: client)
        let loaded = await appState.loadStudyThread(containing: original)
        XCTAssertTrue(loaded)
        XCTAssertEqual(appState.studyThread(containing: original).map(\.id), ["original", "first"])
        XCTAssertEqual(appState.currentQuestion, pending.question)
        XCTAssertEqual(store.loadAnswerDraft(recordID: pending.id), "이어 쓰던 답변")
        XCTAssertEqual(appState.studyRecords.first(where: { $0.id == "original" })?.gradingResult?.score, original.gradingResult?.score)
    }

    func testEditingCustomQuestionReplacesOnlyThatRecordAndPreservesNewDraft() async throws {
        let suite = "CustomEdit-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = SettingsStore(defaults: defaults, usesSecureBackendIdentityStorage: false)
        store.saveIsCommunitySignedIn(true)
        store.saveRemotePushRegistration(Self.signedInRegistration)
        var original = Self.threadRecord(id: "221")
        original.source = "custom_question"
        original.gradingResult = nil
        original.difficulty = nil
        original.isPublic = true
        original.commentCount = 3
        var other = original
        other.id = "222"
        store.replaceStudyRecords([original, other])
        var revised = original
        revised.question.question = "수정한 질문"
        revised.answer = "수정한 답변"
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let responseBody = String(decoding: try encoder.encode(revised), as: UTF8.self)
        let client = makeClient { request in
            XCTAssertEqual(request.httpMethod, "PATCH")
            XCTAssertEqual(request.url?.path, "/api/v1/records/221/custom-question")
            let payload = try JSONDecoder().decode([String: String].self, from: Self.bodyData(from: request))
            XCTAssertEqual(payload, ["question": "수정한 질문", "answer": "수정한 답변"])
            return Self.response(for: request, statusCode: 200, body: responseBody)
        }
        let state = AppState(settingsStore: store, remotePushBackendClient: client)
        let owner = state.customQuestionDraftOwnerID
        let newDraft = CustomQuestionDraft(question: "다음 질문", answer: "초안", language: .korean)
        state.saveCustomQuestionDraft(newDraft, studyID: 16, ownerID: owner)
        state.communityQuestions = [try XCTUnwrap(original.asCommunityQuestion(author: nil))]
        let edit = CustomQuestionDraft(question: "수정한 질문", answer: "수정한 답변", language: .korean)
        let saved = await state.updateCustomQuestion(original, draft: edit, ownerID: owner)
        XCTAssertEqual(saved?.id, original.id)
        XCTAssertEqual(state.studyRecords.count, 2)
        XCTAssertEqual(state.studyRecords.first { $0.id == original.id }?.question.question, edit.question)
        XCTAssertEqual(state.studyRecords.first { $0.id == other.id }?.answer, other.answer)
        XCTAssertEqual(state.communityQuestions.first?.answer, edit.answer)
        XCTAssertEqual(state.communityQuestions.first?.commentCount, 3)
        XCTAssertEqual(state.customQuestionDraft(studyID: 16), newDraft)
        XCTAssertEqual(store.loadStudyRecords().first { $0.id == original.id }?.answer, edit.answer)
    }

    func testCustomQuestionEditRejectsOtherTypesAndKeepsOriginalOnFailure() async throws {
        let suite = "CustomEditFailure-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = SettingsStore(defaults: defaults, usesSecureBackendIdentityStorage: false)
        store.saveIsCommunitySignedIn(true)
        store.saveRemotePushRegistration(Self.signedInRegistration)
        let graded = Self.threadRecord(id: "321")
        var custom = Self.threadRecord(id: "322")
        custom.source = "custom_question"
        custom.gradingResult = nil
        store.replaceStudyRecords([graded, custom])
        let calls = LockedValue(0)
        let client = makeClient { request in
            calls.set(calls.value + 1)
            XCTAssertEqual(request.url?.path, "/api/v1/records/322/custom-question")
            return Self.response(for: request, statusCode: 409, body: "{}")
        }
        let state = AppState(settingsStore: store, remotePushBackendClient: client)
        let owner = state.customQuestionDraftOwnerID
        let edit = CustomQuestionDraft(question: "New question", answer: "New answer", language: .english)
        let wrongType = await state.updateCustomQuestion(graded, draft: edit, ownerID: owner)
        let wrongSession = await state.updateCustomQuestion(custom, draft: edit, ownerID: "old")
        XCTAssertNil(wrongType)
        XCTAssertNil(wrongSession)
        XCTAssertEqual(calls.value, 0)
        let failed = await state.updateCustomQuestion(custom, draft: edit, ownerID: owner)
        XCTAssertNil(failed)
        XCTAssertEqual(calls.value, 1)
        XCTAssertEqual(store.loadStudyRecords().first { $0.id == custom.id }?.answer, custom.answer)
    }

    func testCustomRecordDestinationsLoadFromRecordsAndRetryAfterFailure() async throws {
        let suite = "CustomDestinations-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = SettingsStore(defaults: defaults, usesSecureBackendIdentityStorage: false)
        store.saveIsCommunitySignedIn(true)
        store.saveRemotePushRegistration(Self.signedInRegistration)
        let calls = LockedValue(0)
        let client = makeClient { request in
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.url?.path, "/api/v2/studies")
            calls.set(calls.value + 1)
            if calls.value == 1 {
                return Self.response(for: request, statusCode: 400, body: "{}")
            }
            return Self.response(for: request, statusCode: 200, body: Self.nestedStudyPageResponse)
        }
        let appState = AppState(settingsStore: store, remotePushBackendClient: client)
        await appState.loadCustomRecordDestinationsIfNeeded()
        XCTAssertEqual(appState.backendStudyLoadState, .failed)
        await appState.loadCustomRecordDestinationsIfNeeded()
        XCTAssertEqual(appState.backendStudyLoadState, .loaded)
        XCTAssertEqual(appState.backendStudyRooms.map(\.id), [11, 12])
        await appState.loadCustomRecordDestinationsIfNeeded()
        XCTAssertEqual(calls.value, 2)
    }

    func testSavingCustomQuestionPreservesActiveAnswerAndDoesNotRequestAIOrQuota() async throws {
        let suite = "CustomSaveFlow-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = SettingsStore(defaults: defaults, usesSecureBackendIdentityStorage: false)
        store.saveIsCommunitySignedIn(true)
        store.saveRemotePushRegistration(Self.signedInRegistration)
        var pending = Self.threadRecord(id: "active-draft")
        pending.gradingResult = nil
        pending.answer = nil
        pending.questionStatus = .ungraded
        store.saveStudyRecord(pending)
        store.saveQuestion(pending.question)
        store.saveLastAnswer("Current answer draft")
        store.saveAnswerDraft("Current answer draft", recordID: pending.id)
        let client = makeClient { request in
            XCTAssertEqual(request.url?.path, "/api/v1/studies/16/custom-questions")
            var custom = Self.threadRecord(id: "saved-custom")
            custom.source = "custom_question"
            custom.gradingResult = nil
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            return Self.response(for: request, statusCode: 201, body: String(decoding: try encoder.encode(custom), as: UTF8.self))
        }
        let appState = AppState(settingsStore: store, remotePushBackendClient: client)
        let draft = CustomQuestionDraft(question: "My question", answer: "My answer", language: .english)
        let saved = await appState.createCustomQuestion(studyID: 16, draft: draft, ownerID: appState.customQuestionDraftOwnerID)
        XCTAssertEqual(saved?.id, "saved-custom")
        XCTAssertEqual(appState.currentQuestion, pending.question)
        XCTAssertEqual(appState.lastAnswer, "Current answer draft")
        XCTAssertEqual(store.loadAnswerDraft(recordID: pending.id), "Current answer draft")
        XCTAssertEqual(appState.pendingStudyRecords.map(\.id), [pending.id])
        XCTAssertTrue(appState.studyRecords.contains(where: { $0.id == "saved-custom" }))
        XCTAssertTrue(appState.customQuestionDraft(studyID: 16).question.isEmpty)
    }

    func testQuestionGenerationRetriesGatewayFailuresButStopsOnQuotaAndFollowUpConflicts() {
        let policy = AppErrorHandlingUseCase()
        for status in [408, 429, 500, 502, 503, 504] {
            XCTAssertFalse(policy.isPermanentQuestionGenerationError(RemotePushBackendError.httpStatus(status, "", nil)))
        }
        for (code, numeric) in [("QUOTA_EXCEEDED", 305), ("FOLLOW_UP_NOT_AVAILABLE", 517), ("FOLLOW_UP_LIMIT_REACHED", 518)] {
            let error = RemotePushBackendError.httpStatus(409, "", BackendAPIError(code: code, numericCode: numeric, message: "Rejected"))
            XCTAssertTrue(policy.isPermanentQuestionGenerationError(error))
        }
        XCTAssertEqual(policy.followUpAvailabilityFailure(RemotePushBackendError.httpStatus(409, "", BackendAPIError(code: "FOLLOW_UP_LIMIT_REACHED", message: "Limit"))), .limitReached)
        XCTAssertEqual(policy.followUpAvailabilityFailure(RemotePushBackendError.httpStatus(409, "", BackendAPIError(code: "517", message: "Not available"))), .notAvailable)
        for voiceCode in ["511", "512"] {
            XCTAssertNil(policy.followUpAvailabilityFailure(RemotePushBackendError.httpStatus(409, "", BackendAPIError(code: voiceCode, message: "Voice tutor entitlement"))))
        }
    }

    func testFollowUpRetryReusesAcceptedRequestAndPreservesAnotherDraft() async throws {
        let suite = "FollowUpRetry-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = SettingsStore(defaults: defaults, usesSecureBackendIdentityStorage: false)
        store.saveIsCommunitySignedIn(true)
        store.saveRemotePushRegistration(Self.signedInRegistration)
        let original = Self.threadRecord(id: "original")
        var unrelated = Self.threadRecord(id: "active-draft")
        unrelated.studyID = 99
        unrelated.answer = nil
        unrelated.gradingResult = nil
        unrelated.questionStatus = .ungraded
        store.replaceStudyRecords([original, unrelated])
        store.saveQuestion(unrelated.question)
        store.saveLastAnswer("Keep writing")
        store.saveAnswerDraft("Keep writing", recordID: unrelated.id)
        let keys = LockedValue<[String]>([])
        var next = Self.threadRecord(id: "first", depth: 1)
        next.gradingResult = nil
        next.answer = nil
        next.questionStatus = .ungraded
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let nextJSON = String(decoding: try encoder.encode(next), as: UTF8.self)
        let client = makeClient { request in
            switch request.url?.path {
            case "/api/v1/records/original/follow-ups":
                let key = request.value(forHTTPHeaderField: "Idempotency-Key") ?? ""
                keys.set(keys.value + [key])
                if keys.value.count == 1 {
                    // The server may have accepted the operation before its response was lost.
                    return Self.response(for: request, statusCode: 502, body: "{}")
                }
                return Self.response(for: request, statusCode: 202, body: """
                    {"correlationId":"same-process","studyId":"16","topicId":"16","status":"QUEUED","pollAfterMs":250,"submittedAt":"2026-09-24T12:00:00Z"}
                    """)
            case "/api/v1/question-processes/same-process":
                return Self.response(for: request, statusCode: 200, body: """
                    {"correlationId":"same-process","status":"COMPLETED","currentStep":"COMPLETED","terminal":true,"question":\(nextJSON),"updatedAt":"2026-09-24T12:00:01Z"}
                    """)
            default:
                // Completing question generation refreshes the existing quota endpoint.
                return Self.response(for: request, statusCode: 200, body: "{\"usedCount\":1,\"monthlyLimit\":30,\"remainingCount\":29,\"resetAt\":\"2026-10-24T12:00:00Z\"}")
            }
        }
        let appState = AppState(settingsStore: store, remotePushBackendClient: client, appSleepProvider: ImmediateAppSleepProvider())
        await appState.generateFollowUp(after: original)
        let finished = await waitUntil { !appState.isGeneratingQuestion }
        XCTAssertTrue(finished)
        XCTAssertEqual(keys.value.count, 2)
        XCTAssertEqual(Set(keys.value).count, 1)
        XCTAssertFalse(keys.value.first?.isEmpty ?? true)
        XCTAssertNil(store.loadPendingQuestionGenerationProcess())
        XCTAssertEqual(appState.currentQuestion, unrelated.question)
        XCTAssertEqual(appState.lastAnswer, "Keep writing")
        XCTAssertEqual(appState.studyThread(containing: original).map(\.id), ["original", "first"])
        XCTAssertEqual(store.loadAnswerDraft(recordID: unrelated.id), "Keep writing")
        XCTAssertEqual(appState.studyRecords.first(where: { $0.id == original.id })?.gradingResult, original.gradingResult)
    }

    func testFollowUpAndCustomQuestionCallbacksRequireTimeAndText() {
        let followUp = Self.threadRecord(id: "first", depth: 1)
        var custom = Self.threadRecord(id: "custom")
        custom.source = "custom_question"
        for record in [followUp, custom] {
            var differentText = record.question
            differentText.question = "An unrelated question at the same time"
            var differentTime = record.question
            differentTime.createdAt = record.question.createdAt.addingTimeInterval(60)
            XCTAssertTrue(StudyRecordIdentityPolicy.recordMatchesQuestion(record, question: record.question))
            XCTAssertFalse(StudyRecordIdentityPolicy.recordMatchesQuestion(record, question: differentText))
            XCTAssertFalse(StudyRecordIdentityPolicy.recordMatchesQuestion(record, question: differentTime))
        }
        var current = custom.question
        current.question = "My active question is not the completed custom question"
        let records = RecordsStateStore(records: [custom])
        let pending = records.pendingRecordsIncludingCurrent(
            currentQuestion: current,
            gradingResult: nil,
            fallbackTopic: custom.topic,
            fallbackDifficulty: .level5,
            matches: StudyRecordIdentityPolicy.recordMatchesQuestion
        )
        XCTAssertEqual(pending.map(\.question), [current])
    }

    func testPendingRoomSelectionUsesTheActualFollowUpWhenTimestampsCollide() throws {
        let suite = "FollowUpSelectionIdentity-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = SettingsStore(defaults: defaults, usesSecureBackendIdentityStorage: false)
        let category = StudyCategory(id: "16", title: "Caching", difficulty: .level5)
        store.saveSettings(StudySettings(topic: category.title, difficulty: category.difficulty, customPrompt: "", intervalMinutes: 30, studyCategories: [category], selectedStudyCategoryID: category.id))
        var first = Self.threadRecord(id: "first", depth: 1)
        first.answer = nil
        first.gradingResult = nil
        first.questionStatus = .ungraded
        var second = first
        second.id = "another-follow-up"
        second.question.question = "A different pending follow-up at the same timestamp"
        second.rootRecordID = "another-original"
        store.replaceStudyRecords([first, second])
        store.saveQuestion(second.question)
        let appState = AppState(settingsStore: store)
        XCTAssertEqual(appState.pendingStudyRecord(categoryID: category.id)?.id, second.id)
    }

    func testSkippingAnotherFollowUpAtSameTimestampPreservesActiveDraft() throws {
        let suite = "FollowUpSkipIdentity-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = SettingsStore(defaults: defaults, usesSecureBackendIdentityStorage: false)
        var active = Self.threadRecord(id: "active")
        active.answer = nil
        active.gradingResult = nil
        active.questionStatus = .ungraded
        var skipped = Self.threadRecord(id: "first", depth: 1)
        skipped.question.createdAt = active.question.createdAt
        skipped.answer = nil
        skipped.gradingResult = nil
        skipped.questionStatus = .ungraded
        store.replaceStudyRecords([active, skipped])
        store.saveQuestion(active.question)
        store.saveLastAnswer("Keep my active answer")
        store.saveAnswerDraft("Keep my active answer", recordID: active.id)
        let appState = AppState(settingsStore: store)
        appState.skipStudyRoomRecord(skipped)
        XCTAssertEqual(appState.currentQuestion, active.question)
        XCTAssertEqual(appState.lastAnswer, "Keep my active answer")
        XCTAssertEqual(store.loadAnswerDraft(recordID: active.id), "Keep my active answer")
        XCTAssertTrue(appState.studyRecords.contains { $0.id == active.id })
        XCTAssertFalse(appState.studyRecords.contains { $0.id == skipped.id })
    }

    func testAutosavingDifferentFollowUpAtSameTimestampDoesNotReplaceCurrentAnswer() throws {
        let suite = "FollowUpDraftIdentity-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = SettingsStore(defaults: defaults, usesSecureBackendIdentityStorage: false)
        var active = Self.threadRecord(id: "active")
        active.answer = nil
        active.gradingResult = nil
        active.questionStatus = .ungraded
        var other = Self.threadRecord(id: "first", depth: 1)
        other.question.createdAt = active.question.createdAt
        other.answer = nil
        other.gradingResult = nil
        other.questionStatus = .ungraded
        store.replaceStudyRecords([active, other])
        store.saveQuestion(active.question)
        store.saveLastAnswer("Keep the active answer")
        store.saveAnswerDraft("Keep the active answer", recordID: active.id)
        let appState = AppState(settingsStore: store)
        appState.updateAnswer("Separate follow-up draft", for: other)
        appState.flushPendingAnswerDraftSave()
        XCTAssertEqual(appState.lastAnswer, "Keep the active answer")
        XCTAssertEqual(store.loadAnswerDraft(recordID: active.id), "Keep the active answer")
        XCTAssertEqual(store.loadAnswerDraft(recordID: other.id), "Separate follow-up draft")
    }

    func testDeletingCustomQuestionWithRepeatedTextKeepsDifferentActiveRecord() throws {
        let suite = "CustomDeletionIdentity-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = SettingsStore(defaults: defaults, usesSecureBackendIdentityStorage: false)
        var active = Self.threadRecord(id: "active")
        active.answer = nil
        active.gradingResult = nil
        active.questionStatus = .ungraded
        var custom = Self.threadRecord(id: "custom")
        custom.source = "custom_question"
        custom.gradingResult = nil
        custom.question.question = active.question.question
        custom.question.createdAt = active.question.createdAt.addingTimeInterval(60)
        store.replaceStudyRecords([active, custom])
        store.saveQuestion(active.question)
        store.saveLastAnswer("Keep this answer")
        let appState = AppState(settingsStore: store)
        appState.deleteStudyRecord(custom)
        XCTAssertEqual(appState.currentQuestion, active.question)
        XCTAssertEqual(appState.lastAnswer, "Keep this answer")
        XCTAssertEqual(appState.studyRecords.map(\.id), [active.id])
    }

    func testPublicAuthoredRecordHidesLegacyScoreWhileGradedZeroRemainsVisible() {
        var graded = Self.threadRecord(id: "zero")
        graded.gradingResult?.score = 0
        var question = graded.asQuestionBrowseQuestion(author: nil)
        let strings = AppStrings(language: .korean)
        XCTAssertEqual(CommunityQuestionResultPresentation(question: question)?.score, 0)
        XCTAssertEqual(CommunityQuestionStatsMeta(question: question, strings: strings).resultLabel?.text, "0점 · 난이도 5")
        question.source = "custom_question"
        XCTAssertNil(CommunityQuestionResultPresentation(question: question))
        XCTAssertEqual(CommunityQuestionStatsMeta(question: question, strings: strings).resultLabel?.text, "사용자 생성 질문")
        graded.source = "custom_question"
        XCTAssertNil(StudyRecordScorePolicy.average(records: [graded]))
        XCTAssertNil(TopicLevelRange.calculate(records: [graded]))
    }

    func testPublicAuthoredQuestionUsesLocalizedFeedLabelWithoutGradeOrDifficulty() {
        var question = Self.threadRecord(id: "authored").asQuestionBrowseQuestion(author: nil)
        question.source = "CUSTOM_QUESTION"
        question.gradingResult = nil
        let labels: [(AppLanguage, String)] = [
            (.korean, "사용자 생성 질문"),
            (.english, "User-created question"),
            (.japanese, "ユーザー作成の問題")
        ]
        for (language, expected) in labels {
            let meta = CommunityQuestionStatsMeta(question: question, strings: AppStrings(language: language))
            XCTAssertEqual(meta.resultLabel?.text, expected)
            XCTAssertEqual(meta.resultLabel?.accessibilityLabel, expected)
        }
    }

    func testPublicAuthoredQuestionPreservesFeedRowHeightAndFitsLargeText() throws {
        var question = Self.threadRecord(id: "layout").asQuestionBrowseQuestion(author: nil)
        func measure(_ language: AppLanguage, _ typeSize: DynamicTypeSize) throws -> CGSize {
            let meta = CommunityQuestionStatsMeta(question: question, strings: AppStrings(language: language))
                .environment(\.dynamicTypeSize, typeSize)
            let renderer = ImageRenderer(content: meta)
            renderer.proposedSize = ProposedViewSize(width: 320, height: nil)
            return try XCTUnwrap(renderer.uiImage).size
        }

        let graded = try measure(.korean, .large)
        question.source = "custom_question"
        question.gradingResult = nil
        XCTAssertEqual(try measure(.korean, .large), graded)
        let accessible = try measure(.english, .accessibility5)
        XCTAssertLessThanOrEqual(accessible.width, 320)
        XCTAssertGreaterThan(accessible.height, graded.height)
    }

    func testPublicUnscoredAndUnansweredQuestionsDoNotGetAnAuthoredLabel() {
        var question = Self.threadRecord(id: "quiz").asQuestionBrowseQuestion(author: nil)
        let strings = AppStrings(language: .korean)
        question.questionFormat = .multipleChoice
        XCTAssertNil(CommunityQuestionStatsMeta(question: question, strings: strings).resultLabel)
        question.questionFormat = .freeText
        question.gradingResult = nil
        XCTAssertNil(CommunityQuestionStatsMeta(question: question, strings: strings).resultLabel)
    }

    func testHistoryAverageDistinguishesNoScoreFromAnActualZero() {
        var custom = Self.threadRecord(id: "custom")
        custom.source = "custom_question"
        custom.gradingResult = nil
        var followUp = Self.threadRecord(id: "first", depth: 1)
        followUp.gradingResult?.score = 100
        var zero = Self.threadRecord(id: "zero")
        zero.gradingResult?.score = 0
        var eighty = Self.threadRecord(id: "eighty")
        eighty.gradingResult?.score = 80
        XCTAssertNil(StudyRecordScorePolicy.average(records: []))
        XCTAssertNil(StudyRecordScorePolicy.average(records: [custom]))
        XCTAssertNil(StudyRecordScorePolicy.average(records: [custom, followUp]))
        XCTAssertEqual(StudyRecordScorePolicy.average(records: [zero]), 0)
        XCTAssertEqual(StudyRecordScorePolicy.average(records: [custom, followUp, zero]), 0)
        XCTAssertEqual(StudyRecordScorePolicy.average(records: [custom, followUp, zero, eighty]), 40)
    }

    func testGrowthProjectionAndAssessmentSamplesIgnoreCoachedAndCustomRecords() throws {
        var original = Self.threadRecord(id: "original")
        original.answeredAt = original.question.createdAt.addingTimeInterval(1)
        var followUp = Self.threadRecord(id: "first", depth: 1)
        followUp.answeredAt = followUp.question.createdAt.addingTimeInterval(1)
        followUp.gradingResult?.score = 100
        followUp.difficulty = .level10
        var custom = Self.threadRecord(id: "custom")
        custom.source = "custom_question"
        custom.gradingResult = nil
        custom.answeredAt = custom.question.createdAt.addingTimeInterval(1)
        let startAt = original.question.createdAt.addingTimeInterval(-60)
        let endAt = original.question.createdAt.addingTimeInterval(600)
        let room = BackendStudyRoom(
            id: 16, topic: "Caching", difficultyLevel: 5, intervalMinutes: 30, enabled: true,
            notificationSound: nil, customPrompt: "", openAIModel: "gpt-4o-mini", maxHistoryCount: 20,
            nextDueAt: nil, lastSentAt: nil, lastError: nil, pendingQuestion: nil,
            createdAt: startAt, updatedAt: startAt
        )
        let baseline = try XCTUnwrap(LegacyStudyGrowthProjection.make(rooms: [room], records: [original], startAt: startAt, endAt: endAt))
        let mixed = try XCTUnwrap(LegacyStudyGrowthProjection.make(rooms: [room], records: [original, followUp, custom], startAt: startAt, endAt: endAt))
        XCTAssertEqual(mixed.roots, baseline.roots)
        XCTAssertEqual(mixed.nodes, baseline.nodes)
        XCTAssertEqual(mixed.roots.first?.profile?.completion, 1)
        XCTAssertEqual(TopicLevelRange.assessmentRecords(from: [original, followUp, custom]).map(\.id), [original.id])
    }

    private nonisolated static func threadRecord(id: String, depth: Int = 0) -> StudyRecord {
        StudyRecord(
            id: id,
            studyID: 16,
            question: QuestionItem(question: "Question \(id)", expectedAnswerHint: nil, createdAt: Date(timeIntervalSince1970: 1_800_000_000 + Double(depth * 60))),
            answer: "My answer",
            gradingResult: GradingResult(score: 60, isCorrect: false, feedback: "Explain the reason.", explanation: "Consider when the conditions change."),
            topic: "Caching",
            difficulty: .level5,
            questionStatus: .graded,
            parentRecordID: depth == 0 ? nil : depth == 1 ? "original" : "first",
            rootRecordID: depth == 0 ? nil : "original",
            followUpDepth: depth,
            source: depth == 0 ? "manual" : "follow_up"
        )
    }

    func testQuestionAPIVersionNegotiatesBackendButNotExternalRecordingUpload() async throws {
        let sessionID = "00000000-0000-4000-8000-000000000077"
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("synthetic-upload-\(UUID().uuidString).m4a")
        try Data("synthetic recording payload".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        var paths: [String] = []
        let client = makeClient { request in
            paths.append(request.url?.path ?? "")
            if request.url?.host == "storage.test" {
                XCTAssertEqual(request.httpMethod, "PUT")
                XCTAssertNil(request.value(forHTTPHeaderField: "X-BuddyStudy-API-Version"))
                XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
                XCTAssertNil(request.value(forHTTPHeaderField: "X-Device-Id"))
                XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "audio/mp4")
                return Self.response(for: request, statusCode: 200, body: "{}")
            }
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-BuddyStudy-API-Version"), "3")
            if request.httpMethod == "GET" {
                return Self.response(for: request, statusCode: 200, body: "{\"sessionId\":\"\(sessionID)\",\"state\":\"COMPLETED\",\"recording\":{\"available\":false}}")
            }
            if request.url?.path.hasSuffix("/complete") == true {
                return Self.response(for: request, statusCode: 204, body: "")
            }
            return Self.response(for: request, statusCode: 200, body: "{\"recordingId\":\"\(sessionID)\",\"uploadUrl\":\"https://storage.test/recording.m4a\",\"headers\":{\"Content-Type\":\"audio/mp4\",\"X-BuddyStudy-API-Version\":\"3\"}}")
        }
        try await client.uploadVoiceTutorRecording(registration: Self.signedInRegistration, sessionID: sessionID, fileURL: file, contentType: "audio/mp4", contentLength: 27, sha256: String(repeating: "0", count: 64), durationMilliseconds: 1)
        XCTAssertEqual(paths.count, 4)
        XCTAssertEqual(paths[2], "/recording.m4a")
        XCTAssertTrue(paths[3].hasSuffix("/complete"))
    }

    func testRegistrationAdvertisesQuestionAPIVersionThree() async throws {
        let client = makeClient { request in
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.url?.path, "/api/v1/devices/register")
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-BuddyStudy-API-Version"), "3")
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: Self.bodyData(from: request)) as? [String: Any])
            XCTAssertEqual(body["questionApiVersion"] as? Int, 3)
            return Self.response(for: request, statusCode: 200, body: #"{"deviceId":"device-1","clientSecret":"secret","accessToken":"token","accessTokenExpiresAt":"2030-01-01T00:00:00Z"}"#)
        }
        let result = try await client.registerDevice(installationIdentifier: "installation-v3", apnsToken: nil, language: .korean, timezone: "Asia/Seoul", apnsEnvironment: "sandbox")
        XCTAssertEqual(result.deviceID, "device-1")
    }

    func testChoiceParticipationMergePreservesDisplayedLabelsByStableID() {
        let original = MultipleChoiceQuestion(options: [MultipleChoiceOption(id: "a", text: "Read committed"), MultipleChoiceOption(id: "b", text: "Serializable")])
        let localizedResult = MultipleChoiceQuestion(options: [MultipleChoiceOption(id: "b", text: "직렬화 가능", count: 2, percentage: 66.7), MultipleChoiceOption(id: "a", text: "커밋된 읽기", count: 1, percentage: 33.3)], selectedOptionId: "b", totalParticipants: 3, correctOptionId: "b", isCorrect: true)
        let merged = original.applyingParticipation(localizedResult)
        XCTAssertEqual(merged.options.map(\.id), ["a", "b"])
        XCTAssertEqual(merged.options.map(\.text), ["Read committed", "Serializable"])
        XCTAssertEqual(merged.options.map(\.count), [1, 2])
        XCTAssertEqual(merged.selectedOptionId, "b")
        XCTAssertEqual(merged.correctOptionId, "b")
        XCTAssertEqual(merged.totalParticipants, 3)
    }

    func testMultipleChoiceRecordDecodesTopLevelMetadataAndRoundTripsStorage() throws {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let record = try decoder.decode(StudyRecord.self, from: Data(Self.choiceRecordJSON.utf8))
        XCTAssertEqual(record.question.questionFormat, .multipleChoice)
        XCTAssertEqual(record.question.multipleChoice?.options.map(\.id), ["a", "b"])
        XCTAssertNil(record.question.multipleChoice?.correctOptionId)
        XCTAssertEqual(record.question.multipleChoice?.selectedOptionId, "b")
        XCTAssertEqual(record.questionStatus, .grading)
        let stored = try JSONDecoder().decode(StudyRecord.self, from: JSONEncoder().encode(record))
        XCTAssertEqual(stored, record)
        let legacy = QuestionItem(question: "Written question", createdAt: Date())
        let legacyJSON = try JSONSerialization.jsonObject(with: JSONEncoder().encode(legacy)) as! [String: Any]
        var withoutFormat = legacyJSON
        withoutFormat.removeValue(forKey: "questionFormat")
        let decoded = try JSONDecoder().decode(QuestionItem.self, from: JSONSerialization.data(withJSONObject: withoutFormat))
        XCTAssertEqual(decoded.questionFormat, .freeText)
    }

    func testMultipleChoiceDraftMigratesLegacyTextWithoutReplacingOtherDrafts() throws {
        let suite = "ChoiceDrafts-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(try JSONEncoder().encode(["written": "Preserve my unfinished answer"]), forKey: "answerDraftsByRecordID")
        let store = SettingsStore(defaults: defaults, usesSecureBackendIdentityStorage: false)
        XCTAssertEqual(store.loadAnswerDraft(recordID: "written"), "Preserve my unfinished answer")
        store.saveStudyAnswerDraft(StudyAnswerDraft(selectedOptionId: "b"), recordID: "quiz")
        let relaunched = SettingsStore(defaults: defaults, usesSecureBackendIdentityStorage: false)
        XCTAssertEqual(relaunched.loadStudyAnswerDraft(recordID: "quiz")?.selectedOptionId, "b")
        XCTAssertEqual(relaunched.loadAnswerDraft(recordID: "written"), "Preserve my unfinished answer")
        XCTAssertEqual(relaunched.loadAnswerDraft(recordID: "quiz"), "")
        relaunched.deleteAnswerDraft(recordID: "quiz")
        XCTAssertNil(relaunched.loadStudyAnswerDraft(recordID: "quiz")?.selectedOptionId)
        XCTAssertEqual(relaunched.loadAnswerDraft(recordID: "written"), "Preserve my unfinished answer")
    }

    func testQuestionFormatPreferenceDefaultsMixedAndSurvivesCategoryNormalization() throws {
        let legacy = Data(#"{"id":"root","title":"Databases"}"#.utf8)
        XCTAssertEqual(try JSONDecoder().decode(StudyCategory.self, from: legacy).questionFormatPreference, .mixed)
        let root = StudyCategory(id: "root", title: "Databases", questionFormatPreference: .multipleChoice)
        let settings = StudySettings(topic: root.title, difficulty: .beginner, customPrompt: "", intervalMinutes: 30, studyCategories: [root])
        XCTAssertEqual(settings.studyCategories.first?.questionFormatPreference, .multipleChoice)
        let decoded = try JSONDecoder().decode(StudySettings.self, from: JSONEncoder().encode(settings))
        XCTAssertEqual(decoded.studyCategories.first?.questionFormatPreference, .multipleChoice)
        for language in AppLanguage.allCases {
            let strings = AppStrings(language: language)
            XCTAssertFalse(QuestionFormatPreference.mixed.title(strings: strings).isEmpty)
            XCTAssertFalse(strings.submitChoice.isEmpty)
        }
    }

    func testOwnerChoiceSubmissionPersistsAcceptedAsyncAnswerAfterScreenLeaves() async throws {
        let suite = "ChoiceOwner-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let database = FileManager.default.temporaryDirectory.appendingPathComponent("\(suite).sqlite")
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: database) }
        let store = makeNestedStudyStore(defaults: defaults, databaseURL: database)
        let record = StudyRecord(id: "quiz-1", question: QuestionItem(question: "Which isolation level?", createdAt: Date(), questionFormat: .multipleChoice, multipleChoice: Self.unansweredChoice), topic: "Databases", difficulty: .intermediate)
        store.saveStudyRecord(record)
        let count = LockedRequestCounter()
        QuestionGenerationURLProtocol.responseDelayHandler = { request in
            guard request.httpMethod == "POST", request.url?.path == "/api/v1/records/quiz-1/answer" else { return 0 }
            count.increment()
            return 200_000_000
        }
        let client = makeClient { request in
            guard request.httpMethod == "POST", request.url?.path == "/api/v1/records/quiz-1/answer" else {
                return Self.response(for: request, statusCode: 404, body: "{}")
            }
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-BuddyStudy-API-Version"), "3")
            XCTAssertEqual(request.url?.path, "/api/v1/records/quiz-1/answer")
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: Self.bodyData(from: request)) as? [String: Any])
            XCTAssertEqual(body["selectedOptionId"] as? String, "b")
            XCTAssertNil(body["answer"])
            return Self.response(for: request, statusCode: 202, body: Self.choiceRecordJSON)
        }
        let appState = AppState(settingsStore: store, remotePushBackendClient: client)
        let owner = "choice-screen"
        appState.selectStudyChoice("a", for: record)
        XCTAssertEqual(appState.studyChoiceDraft(for: record)?.unsubmittedOptionID, "a")
        appState.selectStudyChoice("b", for: record)
        let reopened = SettingsStore(defaults: defaults, usesSecureBackendIdentityStorage: false)
        XCTAssertEqual(reopened.loadStudyAnswerDraft(recordID: record.id)?.unsubmittedOptionID, "b")
        XCTAssertNil(reopened.loadStudyAnswerDraft(recordID: record.id)?.selectedOptionId)
        XCTAssertNil(store.loadStudyRecords().first?.question.multipleChoice?.selectedOptionId)
        XCTAssertEqual(count.value, 0)
        let submission = Task { @MainActor in await appState.submitStudyChoice(record, optionID: "b", pollingOwnerID: owner) }
        let started = await waitUntil { count.value > 0 }
        XCTAssertTrue(started)
        XCTAssertEqual(store.loadStudyAnswerDraft(recordID: record.id)?.selectedOptionId, "b")
        appState.selectStudyChoice("a", for: record)
        XCTAssertNil(store.loadStudyAnswerDraft(recordID: record.id)?.unsubmittedOptionID)
        await appState.submitStudyChoice(record, optionID: "a", pollingOwnerID: "duplicate")
        appState.cancelAnswerGradingPolling(ownerID: owner, reason: "choice-test-disappeared")
        await submission.value
        let saved = try XCTUnwrap(store.loadStudyRecords().first(where: { $0.id == record.id }))
        XCTAssertEqual(saved.question.multipleChoice?.selectedOptionId, "b")
        XCTAssertEqual(saved.gradingRequestID, "grade-choice")
        XCTAssertEqual(saved.questionStatus, .grading)
        XCTAssertNil(store.loadStudyAnswerDraft(recordID: record.id)?.selectedOptionId)
        XCTAssertEqual(count.value, 1)
    }

    func testOwnerChoiceAcceptedFromPreviousAccountIsNotPersisted() async throws {
        let suite = "ChoiceOwnerSession-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let database = FileManager.default.temporaryDirectory.appendingPathComponent("\(suite).sqlite")
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: database) }
        let store = makeNestedStudyStore(defaults: defaults, databaseURL: database)
        let record = StudyRecord(id: "quiz-1", question: QuestionItem(question: "Which isolation level?", createdAt: Date(), questionFormat: .multipleChoice, multipleChoice: Self.unansweredChoice), topic: "Databases", difficulty: .intermediate)
        store.saveStudyRecord(record)
        let events = TestAppNotificationEventProvider()
        let count = LockedRequestCounter()
        QuestionGenerationURLProtocol.responseDelayHandler = { request in
            guard request.httpMethod == "POST", request.url?.path == "/api/v1/records/quiz-1/answer" else { return 0 }
            count.increment()
            return 200_000_000
        }
        let client = makeClient { request in
            guard request.httpMethod == "POST", request.url?.path == "/api/v1/records/quiz-1/answer" else {
                return Self.response(for: request, statusCode: 404, body: "{}")
            }
            return Self.response(for: request, statusCode: 202, body: Self.choiceRecordJSON)
        }
        let appState = AppState(settingsStore: store, remotePushBackendClient: client, appNotificationEventProvider: events)
        let submission = Task { @MainActor in await appState.submitStudyChoice(record, optionID: "b", pollingOwnerID: "old-owner") }
        let started = await waitUntil { count.value > 0 }
        XCTAssertTrue(started)
        try events.sendBackendUnauthorized(for: XCTUnwrap(store.loadRemotePushRegistration()))
        await submission.value
        XCTAssertNil(store.loadStudyRecords().first(where: { $0.id == record.id })?.question.multipleChoice?.selectedOptionId)
        XCTAssertNil(store.loadStudyRecords().first(where: { $0.id == record.id })?.gradingRequestID)
    }

    func testRootQuestionFormatPreferenceUsesExistingStudySettingsAPI() async throws {
        let client = makeClient { request in
            XCTAssertEqual(request.httpMethod, "PUT")
            XCTAssertEqual(request.url?.path, "/api/v1/studies/11/settings")
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: Self.bodyData(from: request)) as? [String: Any])
            XCTAssertEqual(body["questionFormatPreference"] as? String, "MULTIPLE_CHOICE")
            return Self.response(for: request, statusCode: 200, body: "{}")
        }
        let category = StudyCategory(id: "11", title: "Databases", questionFormatPreference: .multipleChoice)
        let settings = StudySettings(topic: category.title, difficulty: .beginner, customPrompt: "", intervalMinutes: 30, studyCategories: [category])
        try await client.updateStudy(registration: Self.signedInRegistration, studyID: 11, category: category, settings: settings)
    }

    func testPublicChoiceUpdatesAllFeedStateWithoutCreatingLearningRecord() async throws {
        let suite = "ChoicePublic-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let database = FileManager.default.temporaryDirectory.appendingPathComponent("\(suite).sqlite")
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: database) }
        let store = makeNestedStudyStore(defaults: defaults, databaseURL: database)
        let count = LockedRequestCounter()
        let client = makeClient { request in
            if request.httpMethod == "GET" {
                let refreshed = Self.choicePublicJSON.replacingOccurrences(of: "\"totalParticipants\":3", with: "\"totalParticipants\":4").replacingOccurrences(of: "\"count\":2", with: "\"count\":3")
                return Self.response(for: request, statusCode: 200, body: "{\"questions\":[" + refreshed + "],\"totalCount\":1,\"limit\":20,\"offset\":0}")
            }
            XCTAssertEqual(request.httpMethod, "PUT")
            XCTAssertEqual(request.url?.path, "/api/v1/public/questions/quiz-1/vote")
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: Self.bodyData(from: request)) as? [String: Any])
            XCTAssertEqual(body["selectedOptionId"] as? String, "b")
            count.increment()
            return Self.response(for: request, statusCode: 200, body: Self.choicePublicJSON)
        }
        let appState = AppState(settingsStore: store, remotePushBackendClient: client)
        var question = Self.publicChoiceQuestion()
        question.likeCount = 6
        question.isLikedByMe = true
        appState.communityQuestions = [question]
        let originalRecordIDs = store.loadStudyRecords().map(\.id)
        await appState.submitCommunityChoice(question, optionID: "b")
        XCTAssertEqual(appState.communityQuestions.first?.multipleChoice?.selectedOptionId, "b")
        XCTAssertEqual(appState.communityQuestions.first?.likeCount, 6)
        XCTAssertEqual(appState.communityQuestions.first?.isLikedByMe, true)
        XCTAssertEqual(appState.currentCommunityQuizQuestion(question).multipleChoice?.totalParticipants, 3)
        guard case .publicQuestion(let card) = appState.communityFeedItems.first else { return XCTFail("Missing question card") }
        XCTAssertEqual(card.multipleChoice?.options.last?.count, 2)
        XCTAssertEqual(card.multipleChoice?.correctOptionId, "b")
        await appState.submitCommunityChoice(question, optionID: "a")
        XCTAssertEqual(count.value, 1)
        await appState.loadCommunityQuestions(reset: true, userInitiated: true)
        var refreshed = try XCTUnwrap(appState.communityQuestions.first)
        XCTAssertEqual(appState.currentCommunityQuizQuestion(refreshed).multipleChoice?.totalParticipants, 4)
        XCTAssertEqual(appState.currentCommunityQuizQuestion(question).multipleChoice?.totalParticipants, 4)
        refreshed.isLikedByMe = true
        refreshed.likeCount = 8
        XCTAssertEqual(appState.currentCommunityQuizQuestion(refreshed).likeCount, 8)
        XCTAssertTrue(appState.currentCommunityQuizQuestion(refreshed).isLikedByMe)
        XCTAssertEqual(store.loadStudyRecords().map(\.id), originalRecordIDs)
    }

    func testLatePublicChoiceResponseCannotRestorePreviousAccountsChoice() async throws {
        let suite = "ChoiceSession-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let database = FileManager.default.temporaryDirectory.appendingPathComponent("\(suite).sqlite")
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: database) }
        let store = makeNestedStudyStore(defaults: defaults, databaseURL: database)
        let events = TestAppNotificationEventProvider()
        let count = LockedRequestCounter()
        QuestionGenerationURLProtocol.responseDelayHandler = { request in
            guard request.httpMethod == "PUT", request.url?.path == "/api/v1/public/questions/quiz-1/vote" else { return 0 }
            count.increment()
            return 200_000_000
        }
        let client = makeClient { request in
            guard request.httpMethod == "PUT", request.url?.path == "/api/v1/public/questions/quiz-1/vote" else {
                return Self.response(for: request, statusCode: 404, body: "{}")
            }
            return Self.response(for: request, statusCode: 200, body: Self.choicePublicJSON)
        }
        let appState = AppState(settingsStore: store, remotePushBackendClient: client, appNotificationEventProvider: events)
        let question = Self.publicChoiceQuestion()
        appState.communityQuestions = [question]
        let pending = Task { @MainActor in await appState.submitCommunityChoice(question, optionID: "b") }
        let started = await waitUntil { count.value > 0 }
        XCTAssertTrue(started)
        try events.sendBackendUnauthorized(for: XCTUnwrap(store.loadRemotePushRegistration()))
        await pending.value
        XCTAssertFalse(appState.isCommunitySessionActive)
        XCTAssertNil(appState.currentCommunityQuizQuestion(question).multipleChoice?.selectedOptionId)
        XCTAssertNil(appState.communityChoiceIntent(questionID: question.id))
        XCTAssertFalse(appState.isCommunityChoicePending(questionID: question.id))
    }

    func testMultipleChoiceComponentRendersBeforeAndAfterAnswer() throws {
        func pixels(of image: UIImage) throws -> Data {
            let source = try XCTUnwrap(image.cgImage)
            let context = try XCTUnwrap(CGContext(
                data: nil, width: source.width, height: source.height,
                bitsPerComponent: 8, bytesPerRow: source.width * 4,
                space: try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            context.draw(source, in: CGRect(x: 0, y: 0, width: source.width, height: source.height))
            return Data(bytes: try XCTUnwrap(context.data), count: context.bytesPerRow * context.height)
        }

        func matches(_ first: UIImage, _ second: UIImage) throws -> Bool {
            guard first.size == second.size, first.scale == second.scale else { return false }
            // Device text antialiasing can round a channel differently between identical renders.
            return try zip(pixels(of: first), pixels(of: second)).allSatisfy { abs(Int($0) - Int($1)) <= 1 }
        }

        func snapshot(
            _ name: String, _ choice: MultipleChoiceQuestion, scheme: ColorScheme = .light,
            intent: String? = nil, draft: String? = nil, expanded: Bool = false,
            gradingExplanation: String? = nil, typeSize: DynamicTypeSize = .large
        ) throws -> UIImage {
            let content = MultipleChoiceOptionsView(
                showsAnswer: expanded, choice: choice, strings: AppStrings(language: .korean),
                gradingExplanation: gradingExplanation, isPending: intent != nil, intent: intent, savedDraftID: draft, onSubmit: { _ in }
            )
            .padding()
            .frame(width: 360)
            .background(scheme == .dark ? Color.black : .white)
            .environment(\.colorScheme, scheme)
            .dynamicTypeSize(typeSize)

            let renderer = ImageRenderer(content: content)
            renderer.scale = 2
            let image = try XCTUnwrap(renderer.uiImage)
            let attachment = XCTAttachment(image: image)
            attachment.name = name
            attachment.lifetime = .keepAlways
            add(attachment)
            return image
        }

        var choice = Self.unansweredChoice
        choice.options[0].text = "**기본값**은 `READ COMMITTED`입니다."
        choice.options[1].text = "**직렬화**를 사용하는 예시\n\n```sql\nSELECT 1;\n```"
        let before = try snapshot("multiple-choice-before-answer", choice)
        let draft = try snapshot("multiple-choice-selected-before-submit", choice, draft: "a")
        XCTAssertEqual(before.size, draft.size)
        XCTAssertFalse(try matches(before, draft))
        _ = try snapshot("multiple-choice-pending", choice, scheme: .dark, intent: "a")

        choice.selectedOptionId = "a"
        choice.correctOptionId = "b"
        choice.totalParticipants = 3
        choice.explanation = "- 두 트랜잭션의 *실행 순서*를 보장합니다.\n- `COMMIT` 시점을 확인하세요."
        choice.options[0].count = 1
        choice.options[0].percentage = 33.3
        choice.options[1].count = 2
        choice.options[1].percentage = 66.7
        let light = try snapshot("multiple-choice-light-incorrect", choice)
        let dark = try snapshot("multiple-choice-dark-incorrect", choice, scheme: .dark)
        XCTAssertEqual(light.size, dark.size)
        var extraOption = choice
        extraOption.options.append(MultipleChoiceOption(id: "c", text: "Snapshot isolation"))
        let withExtraOption = try snapshot("multiple-choice-all-submitted-options", extraOption)
        XCTAssertGreaterThanOrEqual(withExtraOption.size.height - light.size.height, 44)
        var differentSelection = choice
        differentSelection.selectedOptionId = "b"
        XCTAssertFalse(try matches(snapshot("multiple-choice-other-selection", differentSelection), light))
        let expanded = try snapshot("multiple-choice-revealed-incorrect", choice, expanded: true)
        XCTAssertGreaterThan(expanded.size.height, light.size.height)

        var fallback = choice
        fallback.explanation = "  "
        let fallbackImage = try snapshot("multiple-choice-grading-explanation", fallback, expanded: true, gradingExplanation: choice.explanation)
        XCTAssertTrue(try matches(fallbackImage, expanded))

        var otherKey = choice
        otherKey.correctOptionId = "a"
        otherKey.explanation = "This explanation should stay hidden."
        XCTAssertTrue(try matches(snapshot("multiple-choice-collapsed-correct", otherKey), light))

        choice.selectedOptionId = "b"
        choice.options.append(MultipleChoiceOption(id: "c", text: "Repeatable read with a deliberately long explanation that must wrap within the option row"))
        choice.options.append(MultipleChoiceOption(id: "d", text: "Read uncommitted"))
        let large = try snapshot("multiple-choice-large-correct", choice, expanded: true, typeSize: .accessibility2)
        XCTAssertEqual(large.size.width, before.size.width)
        XCTAssertGreaterThan(large.size.height, light.size.height)
    }

    private static var unansweredChoice: MultipleChoiceQuestion {
        MultipleChoiceQuestion(options: [MultipleChoiceOption(id: "a", text: "Read committed"), MultipleChoiceOption(id: "b", text: "Serializable")])
    }

    private static func publicChoiceQuestion() -> CommunityQuestion {
        CommunityQuestion(id: "quiz-1", question: "Which isolation level?", answer: nil, gradingResult: nil, topic: "Databases", difficultyLevel: 5, status: "graded", source: "manual", createdAt: Date(), answeredAt: Date(), author: nil, questionFormat: .multipleChoice, multipleChoice: unansweredChoice)
    }

    private static var choiceRecordJSON: String {
        #"{"id":"quiz-1","question":{"question":"Which isolation level?","createdAt":"2026-11-12T00:00:00Z"},"answer":"Serializable","topic":"Databases","difficulty":5,"questionStatus":"GRADING","gradingStatus":"QUEUED","gradingRequestId":"grade-choice","correlationId":"grade-choice","gradingLastEventId":1,"questionFormat":"MULTIPLE_CHOICE","multipleChoice":{"options":[{"id":"a","text":"Read committed"},{"id":"b","text":"Serializable"}],"selectedOptionId":"b"}}"#
    }

    private static var choicePublicJSON: String {
        #"{"id":"quiz-1","question":"Which isolation level?","topic":"Databases","difficultyLevel":5,"status":"graded","source":"manual","createdAt":"2026-11-12T00:00:00Z","questionFormat":"MULTIPLE_CHOICE","multipleChoice":{"options":[{"id":"a","text":"Read committed","count":1,"percentage":33.3},{"id":"b","text":"Serializable","count":2,"percentage":66.7}],"selectedOptionId":"b","totalParticipants":3,"correctOptionId":"b","isCorrect":true,"explanation":"Serializable prevents concurrent anomalies."}}"#
    }

    private func makeClient(
        baseURL: URL = URL(string: "https://example.test")!,
        beforeResponse: (@MainActor (URLRequest) async -> Void)? = nil,
        handler: @escaping (URLRequest) throws -> (HTTPURLResponse, Data)
    ) -> RemotePushBackendClient {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [QuestionGenerationURLProtocol.self]
        let clientID = UUID().uuidString
        configuration.httpAdditionalHeaders = [QuestionGenerationURLProtocol.clientIDHeader: clientID]
        QuestionGenerationURLProtocol.requestHandlers[clientID] = handler
        QuestionGenerationURLProtocol.beforeResponseHandlers[clientID] = beforeResponse
        return RemotePushBackendClient(
            baseURL: baseURL,
            session: URLSession(configuration: configuration)
        )
    }

    private static let registration = RemotePushRegistration(
        deviceID: "device-1",
        clientSecret: "client-secret",
        apnsToken: ""
    )

    private static let anonymousRegistration = RemotePushRegistration(
        deviceID: "device-1",
        clientSecret: "client-secret",
        apnsToken: "",
        accessToken: "e30.eyJkZXZpY2VfaWQiOiJkZXZpY2UtMSIsImlzX2Fub255bW91cyI6dHJ1ZSwic3RhdHVzIjoiQU5PTllNT1VTIn0.signature",
        accessTokenExpiresAt: Date().addingTimeInterval(3_600)
    )

    private static let signedInRegistration = RemotePushRegistration(
        deviceID: "device-1",
        clientSecret: "client-secret",
        apnsToken: "",
        accessToken: "eyJhbGciOiJub25lIiwidHlwIjoiSldUIn0.eyJkZXZpY2VfaWQiOiJkZXZpY2UtMSIsImlzX2Fub255bW91cyI6ZmFsc2UsInN0YXR1cyI6IkFDVElWRSJ9.",
        accessTokenExpiresAt: Date().addingTimeInterval(3_600)
    )

    private static func response(
        for request: URLRequest,
        statusCode: Int,
        body: String
    ) -> (HTTPURLResponse, Data) {
        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: statusCode,
            httpVersion: nil,
            headerFields: ["Content-Type": "application/json"]
        )!
        return (response, Data(body.utf8))
    }

    private static func pendingTermsProfileResponse(
        for request: URLRequest
    ) -> (HTTPURLResponse, Data) {
        response(
            for: request,
            statusCode: 200,
            body: """
            {
              "id": 7,
              "displayName": "New-Buddy-0007",
              "status": "PENDING_TERMS",
              "provider": "GOOGLE"
            }
            """
        )
    }

    private static func activeProfileResponse(
        for request: URLRequest
    ) -> (HTTPURLResponse, Data) {
        response(
            for: request,
            statusCode: 200,
            body: """
            {
              "id": 7,
              "displayName": "New-Buddy-0007",
              "status": "ACTIVE",
              "provider": "GOOGLE"
            }
            """
        )
    }

    private static func unredeemedReferralSummaryResponse(
        for request: URLRequest
    ) -> (HTTPURLResponse, Data) {
        response(
            for: request,
            statusCode: 200,
            body: """
            {
              "code": "BS-ZYXWVUTS",
              "successfulReferralCount": 0,
              "rewardMonthsEarned": 0,
              "rewardStartsAt": null,
              "rewardEndsAt": null,
              "hasRedeemedReferral": false,
              "referralUrl": "https://api.ghkdqhrbals.org/referrals/BS-ZYXWVUTS"
            }
            """
        )
    }

    private static func redeemedReferralSummaryResponse(
        for request: URLRequest
    ) -> (HTTPURLResponse, Data) {
        response(
            for: request,
            statusCode: 200,
            body: """
            {
              "code": "BS-ZYXWVUTS",
              "successfulReferralCount": 0,
              "rewardMonthsEarned": 1,
              "rewardStartsAt": "2026-08-28T00:00:00Z",
              "rewardEndsAt": "2026-09-28T00:00:00Z",
              "hasRedeemedReferral": true,
              "referralUrl": "https://api.ghkdqhrbals.org/referrals/BS-ZYXWVUTS"
            }
            """
        )
    }

    private static func communityQuestionPageJSON(
        ids: [String],
        totalCount: Int,
        offset: Int
    ) -> String {
        let questions = ids.map { id in
            """
            {
              "id": "\(id)",
              "question": "Question \(id)",
              "answer": "Answer",
              "gradingResult": null,
              "topic": "Swift",
              "difficultyLevel": 5,
              "status": "GRADED",
              "source": "STUDY",
              "createdAt": "2026-08-01T00:00:00Z",
              "answeredAt": "2026-08-01T00:01:00Z",
              "author": null,
              "likeCount": 1,
              "commentCount": 0,
              "viewCount": 0,
              "isLikedByMe": true
            }
            """
        }.joined(separator: ",")
        return """
        {
          "questions": [\(questions)],
          "totalCount": \(totalCount),
          "limit": 20,
          "offset": \(offset)
        }
        """
    }

    private static func pendingInvoiceResponse(for request: URLRequest) -> (HTTPURLResponse, Data) {
        response(
            for: request,
            statusCode: 200,
            body: """
            {
              "id": 41,
              "invoiceNumber": "9f041446-e898-4ef7-974d-91ac70e1a89b",
              "type": "NORMAL",
              "originalInvoiceId": null,
              "tierCode": "TIER2",
              "productId": "io.github.ghkdqhrbals.StudyMate.tier2.monthly",
              "status": "WAITING",
              "version": 1,
              "paymentId": null,
              "transactionId": null,
              "originalTransactionId": null,
              "paymentStatus": null,
              "priceMilliunits": null,
              "currency": null,
              "purchaseAt": null,
              "expiresAt": null,
              "createdAt": "2026-08-03T00:00:00Z",
              "updatedAt": "2026-08-03T00:00:00Z"
            }
            """
        )
    }

    private static func bodyData(from request: URLRequest) throws -> Data {
        if let body = request.httpBody {
            return body
        }
        let stream = try XCTUnwrap(request.httpBodyStream)
        stream.open()
        defer { stream.close() }

        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4_096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count >= 0 else {
                throw try XCTUnwrap(stream.streamError)
            }
            if count == 0 {
                break
            }
            data.append(contentsOf: buffer.prefix(count))
        }
        return data
    }
}

@MainActor
private final class TestAppNotificationEventProvider: AppNotificationEventProviding {
    private var unauthorizedHandler: ((BackendUnauthorizedRequestIdentity) -> Void)?

    func observeAPITrafficLogs(
        _ handler: @MainActor @escaping (APITrafficLogEntry) -> Void
    ) -> AnyCancellable {
        AnyCancellable {}
    }

    func observeBackendUnauthorized(
        _ handler: @MainActor @escaping (BackendUnauthorizedRequestIdentity) -> Void
    ) -> AnyCancellable {
        unauthorizedHandler = handler
        return AnyCancellable {}
    }

    func sendBackendUnauthorized(for registration: RemotePushRegistration) throws {
        var request = URLRequest(url: URL(string: "https://example.test/api/v1/voice-tutor/quota")!)
        request.setValue(registration.deviceID, forHTTPHeaderField: "X-Device-Id")
        request.setValue(registration.clientSecret, forHTTPHeaderField: "X-Client-Secret")
        if let token = registration.accessToken {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        unauthorizedHandler?(try XCTUnwrap(BackendUnauthorizedRequestIdentity(request: request)))
    }
}

private final class QuestionGenerationURLProtocol: URLProtocol, @unchecked Sendable {
    static let clientIDHeader = "X-BuddyStudy-Test-Client-ID"
    nonisolated(unsafe) static var requestHandlers:
        [String: (URLRequest) throws -> (HTTPURLResponse, Data)] = [:]
    nonisolated(unsafe) static var beforeResponseHandlers: [String: @MainActor (URLRequest) async -> Void] = [:]
    nonisolated(unsafe) static var responseDelayNanoseconds: UInt64 = 0
    nonisolated(unsafe) static var responseDelayHandler: ((URLRequest) -> UInt64)?

    override class func canInit(with request: URLRequest) -> Bool {
        true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        let protocolReference = UncheckedSendableBox(self)
        Task { @MainActor in
            let protocolInstance = protocolReference.value
            guard let clientID = protocolInstance.request.value(forHTTPHeaderField: Self.clientIDHeader),
                  Self.requestHandlers[clientID] != nil else {
                protocolInstance.client?.urlProtocol(protocolInstance, didFailWithError: URLError(.cancelled))
                return
            }
            await Self.beforeResponseHandlers[clientID]?(protocolInstance.request)
            let responseDelay = Self.responseDelayHandler?(protocolInstance.request)
                ?? Self.responseDelayNanoseconds
            if responseDelay > 0 {
                try? await Task.sleep(nanoseconds: responseDelay)
            }
            // Logout/registration cleanup can outlive its test. Never deliver
            // an old client's request to the next test's response fixture.
            guard let requestHandler = Self.requestHandlers[clientID] else {
                protocolInstance.client?.urlProtocol(
                    protocolInstance,
                    didFailWithError: URLError(.cancelled)
                )
                return
            }

            do {
                let (response, data) = try requestHandler(protocolInstance.request)
                protocolInstance.client?.urlProtocol(
                    protocolInstance,
                    didReceive: response,
                    cacheStoragePolicy: .notAllowed
                )
                protocolInstance.client?.urlProtocol(protocolInstance, didLoad: data)
                protocolInstance.client?.urlProtocolDidFinishLoading(protocolInstance)
            } catch {
                protocolInstance.client?.urlProtocol(protocolInstance, didFailWithError: error)
            }
        }
    }

    override func stopLoading() {}
}

/// Test-owned response release makes ordering assertions independent of simulator speed.
@MainActor
private final class QuestionGenerationResponseGate {
    private(set) var isWaiting = false
    private var isReleased = false
    private var continuations: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        guard !isReleased else { return }
        isWaiting = true
        await withCheckedContinuation { continuations.append($0) }
    }

    func release() {
        isReleased = true
        let waiting = continuations
        continuations.removeAll()
        for continuation in waiting { continuation.resume() }
    }
}

private final class UncheckedSendableBox<Value>: @unchecked Sendable {
    let value: Value

    init(_ value: Value) {
        self.value = value
    }
}

private final class LockedRequestCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    var value: Int {
        lock.lock()
        defer {
            lock.unlock()
        }
        return count
    }

    func increment() {
        lock.lock()
        count += 1
        lock.unlock()
    }
}

private final class LockedValue<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var storedValue: Value

    init(_ value: Value) {
        storedValue = value
    }

    var value: Value {
        lock.lock()
        defer { lock.unlock() }
        return storedValue
    }

    func set(_ value: Value) {
        lock.lock()
        storedValue = value
        lock.unlock()
    }
}

private actor BlockingRecordingAppSleepProvider: AppSleepProviding {
    private var values: [UInt64] = []

    func sleep(nanoseconds: UInt64) async throws {
        values.append(nanoseconds)
        try await Task.sleep(nanoseconds: 60_000_000_000)
    }

    func requestedNanoseconds() -> [UInt64] {
        values
    }
}

private actor RecordingAppSleepProvider: AppSleepProviding {
    private var values: [UInt64] = []

    func sleep(nanoseconds: UInt64) async throws {
        values.append(nanoseconds)
    }

    func requestedNanoseconds() -> [UInt64] {
        values
    }
}

private struct ImmediateAppSleepProvider: AppSleepProviding {
    func sleep(nanoseconds: UInt64) async throws {}
}
