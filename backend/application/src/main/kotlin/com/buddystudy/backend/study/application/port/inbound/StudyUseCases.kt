package com.buddystudy.backend.study.application.port.inbound

import com.buddystudy.backend.study.application.model.SimilarStudyTopicsResponse
import com.buddystudy.backend.auth.Principal
import com.buddystudy.backend.study.application.model.RecordsPageResponse
import com.buddystudy.backend.study.application.model.RootStudyCreationResponse
import com.buddystudy.backend.study.application.model.StudyPageResponse
import com.buddystudy.backend.study.application.model.StudyRecordResponse
import com.buddystudy.backend.study.application.model.StudyRoomResponse
import com.buddystudy.backend.study.application.model.StudyTopicCreationResponse
import com.buddystudy.backend.study.application.model.StudyTopicsCreationResponse
import com.buddystudy.backend.study.application.model.StudyTopicSuggestionsResponse
import com.buddystudy.backend.study.application.model.QuestionGenerationAcceptedResponse
import com.buddystudy.backend.study.application.model.QuestionGenerationProcessResponse
import com.buddystudy.backend.study.application.model.QuestionGenerationRequestedEvent
import com.buddystudy.backend.study.application.model.QuestionGenerationRollbackRequestedEvent

interface StudyUseCase {
    suspend fun answerChoice(principal: Principal, recordId: Long, selectedOptionId: String): StudyRecordResponse =
        error("Multiple choice answers are not implemented.")
    suspend fun answer(
        principal: Principal,
        recordId: Long,
        answer: String,
        sourceLanguage: String? = null,
        grade: Boolean,
    ): StudyRecordResponse
    suspend fun skip(principal: Principal, id: Long): StudyRecordResponse
    suspend fun delete(principal: Principal, id: Long)
    suspend fun clear(principal: Principal)
    suspend fun publicity(principal: Principal, id: Long, isPublic: Boolean): StudyRecordResponse
}

interface RequestQuestionGenerationUseCase {
    suspend fun request(
        principal: Principal,
        studyId: Long,
        idempotencyKey: String,
    ): QuestionGenerationAcceptedResponse
}

interface GetQuestionGenerationProcessUseCase {
    suspend fun get(principal: Principal, correlationId: String): QuestionGenerationProcessResponse
}

interface ProcessQuestionGenerationUseCase {
    suspend fun process(event: QuestionGenerationRequestedEvent, streamKey: String = "test")
}

interface ProcessQuestionGenerationRollbackUseCase {
    suspend fun process(event: QuestionGenerationRollbackRequestedEvent, streamKey: String = "test")
}

interface BrowseRecordsUseCase {
    suspend fun recordsByIds(
        principal: Principal,
        ids: Collection<Long>,
        language: String,
        view: String,
    ): List<StudyRecordResponse> = ids.distinct().take(100).map { record(principal, it, language, view) }

    suspend fun records(
        principal: Principal,
        limit: Int,
        offset: Int,
        query: String? = null,
        studyId: Long? = null,
        language: String = "ko",
        view: String = "localized",
    ): RecordsPageResponse
    suspend fun pending(principal: Principal, limit: Int, offset: Int): RecordsPageResponse
    suspend fun pending(principal: Principal, limit: Int, offset: Int, studyId: Long): RecordsPageResponse =
        throw UnsupportedOperationException("Exact study pending-question lookup is not implemented.")
    suspend fun record(
        principal: Principal,
        id: Long,
        language: String = "ko",
        view: String = "localized",
    ): StudyRecordResponse
    /** Thread history keeps skipped turns visible without changing ordinary history visibility. */
    suspend fun recordForThread(
        principal: Principal,
        id: Long,
        language: String,
        view: String,
    ): StudyRecordResponse = record(principal, id, language, view)
}

interface StudySyncUseCase {
    suspend fun study(principal: Principal, limit: Int, offset: Int, query: String? = null): StudyPageResponse
    suspend fun study(
        principal: Principal,
        limit: Int,
        offset: Int,
        query: String? = null,
        language: String,
    ): StudyPageResponse = study(principal, limit, offset, query)
    suspend fun study(
        principal: Principal,
        limit: Int,
        offset: Int,
        query: String?,
        language: String,
        parentStudyId: Long,
    ): StudyPageResponse = throw UnsupportedOperationException("Owned child study pages are not supported.")
    suspend fun study(principal: Principal, studyId: Long, language: String): StudyRoomResponse
    suspend fun createStudy(principal: Principal, command: CreateStudyCommand): StudyRoomResponse
    suspend fun createRootStudy(
        principal: Principal,
        command: CreateRootStudyCommand,
    ): RootStudyCreationResponse
    suspend fun createStudyTopic(
        principal: Principal,
        parentStudyId: Long,
        command: CreateStudyTopicCommand,
    ): StudyRoomResponse
    suspend fun createStudyTopicWithOutcome(
        principal: Principal,
        parentStudyId: Long,
        command: CreateStudyTopicCommand,
    ): StudyTopicCreationResponse
    suspend fun createStudyTopics(
        principal: Principal,
        parentStudyId: Long,
        command: CreateStudyTopicsCommand,
    ): StudyTopicsCreationResponse
    suspend fun updateStudy(principal: Principal, studyId: Long, command: UpdateStudyCommand): StudyRoomResponse =
        throw UnsupportedOperationException("Metadata-only study updates are not supported.")
    suspend fun deleteStudy(principal: Principal, studyId: Long, expectedStudyIds: List<Long>? = null)
}

interface StudyTreeUseCase {
    suspend fun similarTopics(principal: Principal, topics: List<String>): SimilarStudyTopicsResponse

    suspend fun suggestTopics(
        principal: Principal,
        parentStudyId: Long,
        count: Int,
    ): StudyTopicSuggestionsResponse

    suspend fun updateTopicActivation(
        principal: Principal,
        studyId: Long,
        command: UpdateStudyTopicActivationCommand,
    ): StudyRoomResponse
}

interface RunQuestionScheduleUseCase {
    suspend fun runDueQuestions()
}
