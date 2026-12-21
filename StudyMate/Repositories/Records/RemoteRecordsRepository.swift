import Foundation

@MainActor
struct RemoteRecordsRepository: RecordsRepository {
    private let backendClient: RemotePushBackendClientProtocol

    init(backendClient: RemotePushBackendClientProtocol) {
        self.backendClient = backendClient
    }

    func updateCustomQuestion(registration: RemotePushRegistration, recordID: String, draft: CustomQuestionDraft) async throws -> StudyRecord {
        try await backendClient.updateCustomQuestion(registration: registration, recordID: recordID, draft: draft)
    }


    #if os(iOS)
    func fetchStudyLearningRecords(
        registration: RemotePushRegistration, studyID: Int, scope: StudyLearningRecordScope,
        limit: Int, cursor: String?, language: AppLanguage, view: LocalizedContentView
    ) async throws -> BackendStudyLearningRecordsPage {
        try await backendClient.fetchStudyLearningRecords(
            registration: registration, studyID: studyID, scope: scope,
            limit: limit, cursor: cursor, language: language, view: view
        )
    }

    func fetchVoiceStudyLearningRecord(
        registration: RemotePushRegistration, recordID: String,
        language: AppLanguage, view: LocalizedContentView
    ) async throws -> BackendVoiceStudyLearningRecord {
        try await backendClient.fetchVoiceStudyLearningRecord(
            registration: registration, recordID: recordID, language: language, view: view
        )
    }
    #endif

    func createCustomQuestion(registration: RemotePushRegistration, studyID: Int, draft: CustomQuestionDraft) async throws -> StudyRecord {
        try await backendClient.createCustomQuestion(registration: registration, studyID: studyID, draft: draft)
    }

    func createFollowUp(registration: RemotePushRegistration, recordID: String, idempotencyKey: String) async throws -> QuestionGenerationAccepted {
        try await backendClient.createFollowUp(registration: registration, recordID: recordID, idempotencyKey: idempotencyKey)
    }

    func fetchRecordThread(registration: RemotePushRegistration, recordID: String, language: AppLanguage) async throws -> [StudyRecord] {
        try await backendClient.fetchRecordThread(registration: registration, recordID: recordID, language: language)
    }

    func fetchRecords(
        registration: RemotePushRegistration,
        limit: Int,
        offset: Int,
        query: String,
        language: AppLanguage
    ) async throws -> BackendRecordsPage {
        try await backendClient.fetchRecords(
            registration: registration,
            limit: limit,
            offset: offset,
            query: query,
            language: language
        )
    }

    func fetchRecordsForStudy(
        registration: RemotePushRegistration,
        studyID: Int,
        limit: Int,
        offset: Int,
        language: AppLanguage
    ) async throws -> BackendRecordsPage {
        try await backendClient.fetchRecordsForStudy(
            registration: registration,
            studyID: studyID,
            limit: limit,
            offset: offset,
            language: language
        )
    }

    func gradeRecord(
        registration: RemotePushRegistration,
        recordID: String,
        answer: String,
        sourceLanguage: String
    ) async throws -> StudyRecord {
        try await backendClient.gradeRecord(
            registration: registration,
            recordID: recordID,
            answer: answer,
            sourceLanguage: sourceLanguage
        )
    }

    func submitChoice(registration: RemotePushRegistration, recordID: String, selectedOptionId: String, sourceLanguage: String) async throws -> StudyRecord {
        try await backendClient.submitRecordChoice(registration: registration, recordID: recordID, selectedOptionId: selectedOptionId, sourceLanguage: sourceLanguage)
    }

    func fetchAnswerGradingProcess(
        registration: RemotePushRegistration,
        correlationID: String,
        afterEventID: Int64
    ) async throws -> AnswerGradingProcess {
        try await backendClient.fetchAnswerGradingProcess(
            registration: registration,
            correlationID: correlationID,
            afterEventID: afterEventID
        )
    }

    func saveRecordAnswer(
        registration: RemotePushRegistration,
        recordID: String,
        answer: String,
        sourceLanguage: String
    ) async throws -> StudyRecord {
        try await backendClient.saveRecordAnswer(
            registration: registration,
            recordID: recordID,
            answer: answer,
            sourceLanguage: sourceLanguage
        )
    }

    func skipRecord(
        registration: RemotePushRegistration,
        recordID: String
    ) async throws -> StudyRecord {
        try await backendClient.skipRecord(registration: registration, recordID: recordID)
    }

    func deleteRecord(
        registration: RemotePushRegistration,
        recordID: String
    ) async throws {
        try await backendClient.deleteRecord(registration: registration, recordID: recordID)
    }

    func updateRecordPublicity(
        registration: RemotePushRegistration,
        recordID: String,
        isPublic: Bool
    ) async throws -> StudyRecord {
        try await backendClient.updateRecordPublicity(
            registration: registration,
            recordID: recordID,
            isPublic: isPublic
        )
    }

    func clearRecords(registration: RemotePushRegistration) async throws {
        try await backendClient.clearRecords(registration: registration)
    }

    func fetchRecord(
        registration: RemotePushRegistration,
        recordID: String,
        language: AppLanguage,
        view: LocalizedContentView
    ) async throws -> StudyRecord {
        try await backendClient.fetchRecord(
            registration: registration,
            recordID: recordID,
            language: language,
            view: view
        )
    }
}
