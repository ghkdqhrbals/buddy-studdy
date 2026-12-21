import Foundation

struct LocalStudyRecordUseCase {
    private let repository: LocalStudyRecordRepository

    init(repository: LocalStudyRecordRepository) {
        self.repository = repository
    }

    func loadRecords() -> [StudyRecord] {
        repository.loadStudyRecords()
    }

    #if os(iOS)
    func loadLearningRecordsPage(for key: StudyLearningRecordsCacheKey) -> BackendStudyLearningRecordsPage? {
        repository.loadLearningRecordsPage(for: key)
    }

    func saveLearningRecordsPage(_ page: BackendStudyLearningRecordsPage, for key: StudyLearningRecordsCacheKey) {
        repository.saveLearningRecordsPage(page, for: key)
    }

    func clearLearningRecordsPages() { repository.clearLearningRecordsPages() }
    #endif

    func appendRecord(question: QuestionItem, settings: StudySettings) {
        repository.appendStudyRecord(question: question, settings: settings)
    }

    func saveSubmittedAnswer(question: QuestionItem, answer: String, onlyIfUngraded: Bool) {
        repository.saveSubmittedAnswer(question: question, answer: answer, onlyIfUngraded: onlyIfUngraded)
    }

    func saveRecord(_ record: StudyRecord) {
        repository.saveStudyRecord(record)
    }

    func deleteRecord(_ record: StudyRecord) {
        repository.deleteStudyRecord(record)
    }

    func clearRecords() {
        repository.clearStudyRecords()
    }

    func replaceRecords(_ records: [StudyRecord]) {
        repository.replaceStudyRecords(records)
    }

    func replaceBackendRecords(_ records: [StudyRecord]) {
        repository.replaceBackendStudyRecords(records)
    }

    func loadCustomQuestionDraft(key: String) -> CustomQuestionDraft? {
        repository.loadCustomQuestionDraft(key: key)
    }

    func saveCustomQuestionDraft(_ draft: CustomQuestionDraft?, key: String) {
        repository.saveCustomQuestionDraft(draft, key: key)
    }

    func loadAnswerDraft(recordID: String) -> String {
        repository.loadAnswerDraft(recordID: recordID)
    }

    func saveAnswerDraft(_ answer: String, recordID: String) {
        repository.saveAnswerDraft(answer, recordID: recordID)
    }

    func loadStudyAnswerDraft(recordID: String) -> StudyAnswerDraft? { repository.loadStudyAnswerDraft(recordID: recordID) }
    func saveStudyAnswerDraft(_ draft: StudyAnswerDraft, recordID: String) { repository.saveStudyAnswerDraft(draft, recordID: recordID) }

    func deleteAnswerDraft(recordID: String) {
        repository.deleteAnswerDraft(recordID: recordID)
    }

    func loadQuestionHistory() -> [QuestionItem] {
        repository.loadQuestionHistory()
    }

    func appendQuestionToHistory(_ question: QuestionItem) {
        repository.appendQuestionToHistory(question)
    }

    func saveQuestionHistory(_ questions: [QuestionItem]) {
        repository.saveQuestionHistory(questions)
    }

    func loadDeletedRecordMarkers() -> [DeletedStudyRecordMarker] {
        repository.loadDeletedStudyRecordMarkers()
    }

    func saveDeletedRecordMarkers(_ markers: [DeletedStudyRecordMarker]) {
        repository.saveDeletedStudyRecordMarkers(markers)
    }

    func limitedDeletedRecordMarkers(_ markers: [DeletedStudyRecordMarker]) -> [DeletedStudyRecordMarker] {
        Array(markers.suffix(SettingsStore.maxDeletedStudyRecordMarkerCount))
    }

    func loadRecordsClearedAt() -> Date? {
        repository.loadStudyRecordsClearedAt()
    }

    func saveRecordsClearedAt(_ date: Date?) {
        repository.saveStudyRecordsClearedAt(date)
    }
}
