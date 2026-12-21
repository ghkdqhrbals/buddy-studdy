import Foundation

@MainActor
struct CommunityUseCase {
    private let repository: CommunityRepository

    init(repository: CommunityRepository) {
        self.repository = repository
    }

    func fetchPublicQuestions(
        registration: RemotePushRegistration,
        query: String?,
        limit: Int,
        offset: Int,
        excludeDeviceID: String?,
        language: AppLanguage,
        scope: CommunityFeedScope
    ) async throws -> CommunityQuestionsResponse {
        try await repository.fetchPublicQuestions(
            registration: registration,
            query: query,
            limit: limit,
            offset: offset,
            excludeDeviceID: excludeDeviceID,
            language: language,
            scope: scope
        )
    }

    func fetchTopicSubscriptions(registration: RemotePushRegistration) async throws -> CommunityTopicSubscriptions {
        try await repository.fetchTopicSubscriptions(registration: registration)
    }

    func updateTopicSubscriptions(
        registration: RemotePushRegistration,
        topics: [String]
    ) async throws -> CommunityTopicSubscriptions {
        try await repository.updateTopicSubscriptions(registration: registration, topics: topics)
    }

    func fetchNativeAdvertisementFallback(
        registration: RemotePushRegistration,
        slotID: String
    ) async throws -> CommunityNativeAdvertisement? {
        try await repository.fetchNativeAdvertisementFallback(
            registration: registration,
            slotID: slotID
        )
    }

    func recordAdMobNativeAdvertisementImpression(
        registration: RemotePushRegistration,
        slotID: String
    ) async throws {
        try await repository.recordAdMobNativeAdvertisementImpression(
            registration: registration,
            slotID: slotID
        )
    }

    func recordAdMobNativeAdvertisementClick(
        registration: RemotePushRegistration,
        slotID: String
    ) async throws {
        try await repository.recordAdMobNativeAdvertisementClick(
            registration: registration,
            slotID: slotID
        )
    }

    func fetchLikedPublicQuestions(
        registration: RemotePushRegistration,
        query: String?,
        limit: Int,
        offset: Int,
        language: AppLanguage,
        view: LocalizedContentView = .localized
    ) async throws -> CommunityQuestionsResponse {
        try await repository.fetchLikedPublicQuestions(
            registration: registration,
            query: query,
            limit: limit,
            offset: offset,
            language: language,
            view: view
        )
    }

    func fetchPublicQuestion(
        registration: RemotePushRegistration,
        questionID: String,
        language: AppLanguage,
        view: LocalizedContentView
    ) async throws -> CommunityQuestion {
        try await repository.fetchPublicQuestion(
            registration: registration,
            questionID: questionID,
            language: language,
            view: view
        )
    }

    func voteQuestion(registration: RemotePushRegistration, questionID: String, selectedOptionId: String, language: AppLanguage) async throws -> CommunityQuestion {
        try await repository.voteQuestion(registration: registration, questionID: questionID, selectedOptionId: selectedOptionId, language: language)
    }

    func loginWithGoogle(
        registration: RemotePushRegistration,
        idToken: String,
        referralCode: String? = nil
    ) async throws -> CommunityLoginResult {
        try await repository.loginWithGoogle(
            registration: registration,
            idToken: idToken,
            referralCode: referralCode
        )
    }

    func loginWithApple(
        registration: RemotePushRegistration,
        idToken: String,
        referralCode: String? = nil
    ) async throws -> CommunityLoginResult {
        try await repository.loginWithApple(
            registration: registration,
            idToken: idToken,
            referralCode: referralCode
        )
    }

    func requestEmailVerificationCode(
        registration: RemotePushRegistration,
        email: String
    ) async throws -> EmailVerificationCodeResult {
        try await repository.requestEmailVerificationCode(
            registration: registration,
            email: email
        )
    }

    func loginWithEmail(
        registration: RemotePushRegistration,
        email: String,
        password: String,
        verificationCode: String?,
        referralCode: String? = nil
    ) async throws -> CommunityLoginResult {
        try await repository.loginWithEmail(
            registration: registration,
            email: email,
            password: password,
            verificationCode: verificationCode,
            referralCode: referralCode
        )
    }

    func logout(registration: RemotePushRegistration) async throws {
        try await repository.logout(registration: registration)
    }

    func fetchMyProfile(registration: RemotePushRegistration) async throws -> CommunityUserProfile {
        try await repository.fetchMyProfile(registration: registration)
    }

    func fetchAvatarCatalog(registration: RemotePushRegistration) async throws -> AvatarCatalogResponse {
        try await repository.fetchAvatarCatalog(registration: registration)
    }

    func updateProfileAvatar(
        registration: RemotePushRegistration,
        avatarMode: String,
        avatarConfig: [String: String],
        avatarColorSeed: String?
    ) async throws -> CommunityUserProfile {
        try await repository.updateProfileAvatar(
            registration: registration,
            avatarMode: avatarMode,
            avatarConfig: avatarConfig,
            avatarColorSeed: avatarColorSeed
        )
    }

    func updateMyProfile(
        registration: RemotePushRegistration,
        displayName: String?,
        bio: String?,
        avatarSymbolName: String?,
        avatarColorSeed: String?,
        avatarMode: String? = nil,
        avatarConfig: [String: String]? = nil,
        allowPublicQuestions: Bool? = nil,
        customQuestionsPublicByDefault: Bool? = nil
    ) async throws -> CommunityUserProfile {
        try await repository.updateMyProfile(
            registration: registration,
            displayName: displayName,
            bio: bio,
            avatarSymbolName: avatarSymbolName,
            avatarColorSeed: avatarColorSeed,
            avatarMode: avatarMode,
            avatarConfig: avatarConfig,
            allowPublicQuestions: allowPublicQuestions,
            customQuestionsPublicByDefault: customQuestionsPublicByDefault
        )
    }

    func withdrawMyProfile(registration: RemotePushRegistration) async throws -> RemotePushRegistration {
        try await repository.withdrawMyProfile(registration: registration)
    }

    func reportQuestion(
        registration: RemotePushRegistration,
        questionID: String,
        reason: String,
        message: String
    ) async throws {
        try await repository.reportQuestion(
            registration: registration,
            questionID: questionID,
            reason: reason,
            message: message
        )
    }

    func setUserBlocked(
        registration: RemotePushRegistration,
        userID: Int,
        blocked: Bool
    ) async throws -> CommunityUserBlockState {
        try await repository.setUserBlocked(
            registration: registration,
            userID: userID,
            blocked: blocked
        )
    }

    func submitFeedback(
        registration: RemotePushRegistration,
        content: String
    ) async throws {
        try await repository.submitFeedback(
            registration: registration,
            content: content
        )
    }

    func recordNativeAdvertisementView(
        registration: RemotePushRegistration,
        selectionID: String
    ) async throws {
        try await repository.recordNativeAdvertisementView(
            registration: registration,
            selectionID: selectionID
        )
    }

    func recordNativeAdvertisementImpression(
        registration: RemotePushRegistration,
        selectionID: String
    ) async throws {
        try await repository.recordNativeAdvertisementImpression(
            registration: registration,
            selectionID: selectionID
        )
    }

    func suppressNativeAdvertisement(
        registration: RemotePushRegistration,
        selectionID: String
    ) async throws {
        try await repository.suppressNativeAdvertisement(
            registration: registration,
            selectionID: selectionID
        )
    }

    func setQuestionLike(
        registration: RemotePushRegistration,
        questionID: String,
        isLiked: Bool
    ) async throws -> CommunityLikeState {
        try await repository.setQuestionLike(
            registration: registration,
            questionID: questionID,
            isLiked: isLiked
        )
    }

    func fetchComments(
        registration: RemotePushRegistration,
        questionID: String,
        limit: Int,
        offset: Int,
        language: AppLanguage,
        view: LocalizedContentView
    ) async throws -> CommunityCommentsResponse {
        try await repository.fetchComments(
            registration: registration,
            questionID: questionID,
            limit: limit,
            offset: offset,
            language: language,
            view: view
        )
    }

    func createComment(
        registration: RemotePushRegistration,
        questionID: String,
        body: String,
        sourceLanguage: String
    ) async throws -> CommunityQuestionComment {
        try await repository.createComment(
            registration: registration,
            questionID: questionID,
            body: body,
            sourceLanguage: sourceLanguage
        )
    }

    func deleteComment(
        registration: RemotePushRegistration,
        questionID: String,
        commentID: String
    ) async throws {
        try await repository.deleteComment(
            registration: registration,
            questionID: questionID,
            commentID: commentID
        )
    }
}
