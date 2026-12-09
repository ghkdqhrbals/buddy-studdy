package com.buddystudy.study.domain

import com.buddystudy.study.domain.entity.StudyRecordType
import java.time.Instant

class StudyRecord private constructor(
    val question: StudyRecordState,
    private val stats: StudyRecordStats?,
) {
    val id: Long get() = question.id
    val topic: String get() = question.topic
    val difficultyLevel: Int get() = question.difficultyLevel
    val prompt: String get() = question.question

    fun answer(answer: String, sourceLanguage: String, now: Instant = Instant.now()) = StudyRecordAnswerUpdate(
        answer = answer,
        sourceLanguage = sourceLanguage,
        answeredAt = now,
        updatedAt = now,
    )

    fun grade(
        score: Int,
        isCorrect: Boolean,
        feedback: String,
        explanation: String,
        sourceLanguage: String,
        now: Instant = Instant.now(),
    ) = StudyRecordGradeUpdate(
        score = score,
        correct = isCorrect,
        feedback = feedback,
        explanation = explanation,
        sourceLanguage = sourceLanguage,
        gradedAt = now,
        status = "graded",
        updatedAt = now,
    )

    fun skip(now: Instant = Instant.now()) = StudyRecordSkipUpdate(
        skippedAt = now,
        status = "skipped",
        updatedAt = now,
    )

    fun restrictPublicity(isPublic: Boolean, now: Instant = Instant.now()) = StudyRecordPublicityUpdate(
        publicQuestion = isPublic && when (question.recordType) {
            StudyRecordType.QUESTION -> question.score != null || question.source == "custom_question"
            StudyRecordType.VOICE_TUTOR -> question.questionStatus == "completed" && question.voiceRecordId != null &&
                question.question.isNotBlank() && !question.answer.isNullOrBlank()
        },
        updatedAt = now,
    )

    fun toProjection() = StudyRecordProjection(
        id = question.id.toString(),
        questionFormat = question.questionFormat,
        choiceOptionsJson = question.choiceOptionsJson,
        correctOptionId = question.correctOptionId,
        choiceExplanation = question.choiceExplanation,
        selectedOptionId = question.selectedOptionId,
        question = question.question,
        expectedAnswerHint = question.hint,
        createdAt = question.createdAt,
        answer = question.answer,
        score = question.score,
        correct = question.correct,
        feedback = question.feedback,
        explanation = question.explanation,
        topic = question.topic,
        difficulty = question.difficultyLevel,
        answeredAt = question.answeredAt,
        isPublic = question.publicQuestion,
        likeCount = stats?.likeCount ?: 0,
        commentCount = stats?.commentCount ?: 0,
        viewCount = stats?.viewCount ?: 0,
        studyId = question.studyId,
        parentRecordId = question.parentRecordId,
        rootRecordId = question.rootRecordId,
        followUpDepth = question.followUpDepth,
        source = question.source,
        gradingVerdict = question.gradingVerdict,
        gradingConfidence = question.gradingConfidence,
        gradingPolicyVersion = question.gradingPolicyVersion,
        gradingModel = question.gradingModel,
        gradingAssessmentJson = question.gradingAssessmentJson,
        gradingRequestId = question.gradingRequestId,
        gradingStatus = question.gradingStatus,
        gradingError = question.gradingError,
        gradingLastEventId = question.gradingLastEventId,
        questionStatus = question.questionStatus,
        questionSourceLanguage = question.questionSourceLanguage,
        answerSourceLanguage = question.answerSourceLanguage,
        aiResponseSourceLanguage = question.aiResponseSourceLanguage,
        recordType = question.recordType,
        voiceRecordId = question.voiceRecordId,
    )

    companion object {
        fun of(question: StudyRecordState, stats: StudyRecordStats? = null) = StudyRecord(question, stats)
    }
}

data class StudyRecordState(
    val id: Long,
    val question: String,
    val hint: String?,
    val createdAt: Instant,
    val answer: String?,
    val score: Int?,
    val correct: Boolean?,
    val feedback: String?,
    val explanation: String?,
    val topic: String,
    val difficultyLevel: Int,
    val answeredAt: Instant?,
    val publicQuestion: Boolean,
    val studyId: Long? = null,
    val parentRecordId: Long? = null,
    val rootRecordId: Long? = null,
    val followUpDepth: Int = 0,
    val source: String = "manual",
    val gradingVerdict: String? = null,
    val gradingConfidence: Double? = null,
    val gradingPolicyVersion: String? = null,
    val gradingModel: String? = null,
    val gradingAssessmentJson: String? = null,
    val gradingRequestId: String? = null,
    val gradingStatus: String? = null,
    val gradingError: String? = null,
    val gradingLastEventId: Long? = null,
    val questionStatus: String = "ungraded",
    val questionSourceLanguage: String = "ko",
    val answerSourceLanguage: String? = null,
    val aiResponseSourceLanguage: String? = null,
    val recordType: StudyRecordType = StudyRecordType.QUESTION,
    val voiceRecordId: Long? = null,
    val questionFormat: String = "FREE_TEXT",
    val choiceOptionsJson: String? = null,
    val correctOptionId: String? = null,
    val choiceExplanation: String? = null,
    val selectedOptionId: String? = null,
)

data class StudyRecordStats(
    val likeCount: Int,
    val commentCount: Int,
    val viewCount: Int,
)

data class StudyRecordAnswerUpdate(
    val answer: String,
    val sourceLanguage: String,
    val answeredAt: Instant,
    val updatedAt: Instant,
)

data class StudyRecordGradeUpdate(
    val score: Int,
    val correct: Boolean,
    val feedback: String,
    val explanation: String,
    val sourceLanguage: String,
    val gradedAt: Instant,
    val status: String,
    val updatedAt: Instant,
)

data class StudyRecordSkipUpdate(
    val skippedAt: Instant,
    val status: String,
    val updatedAt: Instant,
)

data class StudyRecordPublicityUpdate(
    val publicQuestion: Boolean,
    val updatedAt: Instant,
)

data class StudyRecordProjection(
    val id: String,
    val question: String,
    val expectedAnswerHint: String?,
    val createdAt: Instant,
    val answer: String?,
    val score: Int?,
    val correct: Boolean?,
    val feedback: String?,
    val explanation: String?,
    val topic: String,
    val difficulty: Int,
    val answeredAt: Instant?,
    val isPublic: Boolean,
    val likeCount: Int,
    val commentCount: Int,
    val viewCount: Int,
    val studyId: Long? = null,
    val parentRecordId: Long? = null,
    val rootRecordId: Long? = null,
    val followUpDepth: Int = 0,
    val source: String = "manual",
    val gradingVerdict: String? = null,
    val gradingConfidence: Double? = null,
    val gradingPolicyVersion: String? = null,
    val gradingModel: String? = null,
    val gradingAssessmentJson: String? = null,
    val gradingRequestId: String? = null,
    val gradingStatus: String? = null,
    val gradingError: String? = null,
    val gradingLastEventId: Long? = null,
    val questionStatus: String = "ungraded",
    val questionSourceLanguage: String = "ko",
    val answerSourceLanguage: String? = null,
    val aiResponseSourceLanguage: String? = null,
    val recordType: StudyRecordType = StudyRecordType.QUESTION,
    val voiceRecordId: Long? = null,
    val questionFormat: String = "FREE_TEXT",
    val choiceOptionsJson: String? = null,
    val correctOptionId: String? = null,
    val choiceExplanation: String? = null,
    val selectedOptionId: String? = null,
)
