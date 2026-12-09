package com.buddystudy.backend.study.application.model
import com.buddystudy.study.domain.entity.QuestionFormat

import com.buddystudy.backend.common.application.json.JsonMapperProvider
import com.buddystudy.backend.study.application.port.outbound.AiGradingAssessment
import com.buddystudy.study.domain.StudyRecordProjection
import com.buddystudy.study.domain.entity.AnswerGradingStatus
import com.buddystudy.study.domain.entity.QuestionStatus
import com.buddystudy.study.domain.entity.StudyRecordType

fun StudyRecordProjection.toRecordResponse(
    requestedLanguage: String = questionSourceLanguage,
    viewMode: TranslationViewMode = TranslationViewMode.LOCALIZED,
    questionDisplayLanguage: String = questionSourceLanguage,
    answerDisplayLanguage: String = answerSourceLanguage ?: questionSourceLanguage,
    aiResponseDisplayLanguage: String = aiResponseSourceLanguage ?: questionSourceLanguage,
    questionTranslationPending: Boolean = true,
    answerTranslationPending: Boolean = true,
    aiResponseTranslationPending: Boolean = true,
    answerAuthorOriginal: Boolean = false,
): StudyRecordResponse {
    val displayMode = if (source == "custom_question") TranslationViewMode.ORIGINAL else viewMode
    val assessment = gradingAssessmentJson?.let { json ->
        runCatching { JsonMapperProvider.mapper.readValue(json, AiGradingAssessment::class.java) }.getOrNull()
    }
    return StudyRecordResponse(
        id = id,
        questionFormat = QuestionFormat.valueOf(questionFormat),
        multipleChoice = if (questionFormat == "MULTIPLE_CHOICE") MultipleChoiceResponse(
            options = QuestionChoiceCodec().decode(choiceOptionsJson).map { MultipleChoiceOptionResponse(it.id, it.text) },
            selectedOptionId = selectedOptionId,
            correctOptionId = correctOptionId.takeIf { selectedOptionId != null },
            isCorrect = selectedOptionId?.let { it == correctOptionId },
            explanation = (explanation ?: choiceExplanation).takeIf { selectedOptionId != null },
        ) else null,
        question = QuestionItemResponse(question = question, expectedAnswerHint = expectedAnswerHint, createdAt = createdAt),
        answer = answer,
        gradingResult = score?.takeIf { recordType == StudyRecordType.QUESTION && source != "custom_question" }?.let {
            GradingResultResponse(
                score = it,
                isCorrect = correct ?: (it >= 70),
                feedback = feedback ?: "",
                explanation = explanation ?: "",
                verdict = gradingVerdict,
                confidence = gradingConfidence,
                criteria = assessment?.criteria.orEmpty().map { criterion ->
                    GradingCriterionResponse(
                        criterionId = criterion.criterionId,
                        satisfied = criterion.satisfied,
                        evidence = criterion.evidence,
                        missing = criterion.missing,
                        reason = criterion.reason,
                    )
                },
                contradictions = assessment?.contradictions.orEmpty(),
                misconceptions = assessment?.misconceptions.orEmpty(),
                unsupportedClaims = assessment?.unsupportedClaims.orEmpty(),
                auditReason = assessment?.judgeReason,
                policyVersion = gradingPolicyVersion,
                model = gradingModel,
            )
        },
        topic = topic,
        difficulty = difficulty.takeUnless { source == "custom_question" },
        answeredAt = answeredAt,
        isPublic = isPublic,
        likeCount = likeCount,
        commentCount = commentCount,
        viewCount = viewCount,
        studyId = studyId,
        parentRecordId = parentRecordId?.toString(),
        rootRecordId = rootRecordId?.toString(),
        followUpDepth = followUpDepth,
        source = source,
        gradingRequestId = gradingRequestId,
        correlationId = gradingRequestId,
        gradingStatus = gradingStatus?.let { runCatching { AnswerGradingStatus.valueOf(it) }.getOrNull() },
        gradingError = gradingError,
        gradingLastEventId = gradingLastEventId,
        questionStatus = QuestionStatus.fromDatabaseValue(questionStatus),
        recordType = recordType,
        localization = RecordLocalizationResponse(
            question = localeMetadata(
                sourceLanguage = questionSourceLanguage,
                requestedLanguage = requestedLanguage,
                displayLanguage = questionDisplayLanguage,
                viewMode = displayMode,
                pending = questionTranslationPending,
            ),
            answer = answer?.let {
                localeMetadata(
                    sourceLanguage = answerSourceLanguage ?: questionSourceLanguage,
                    requestedLanguage = requestedLanguage,
                    displayLanguage = answerDisplayLanguage,
                    viewMode = displayMode,
                    pending = answerTranslationPending,
                    authorOriginal = answerAuthorOriginal,
                )
            },
            aiResponse = score?.takeUnless { source == "custom_question" }?.let {
                localeMetadata(
                    sourceLanguage = aiResponseSourceLanguage ?: questionSourceLanguage,
                    requestedLanguage = requestedLanguage,
                    displayLanguage = aiResponseDisplayLanguage,
                    viewMode = displayMode,
                    pending = aiResponseTranslationPending,
                )
            },
        ),
    )
}

private fun localeMetadata(
    sourceLanguage: String,
    requestedLanguage: String,
    displayLanguage: String,
    viewMode: TranslationViewMode,
    pending: Boolean,
    authorOriginal: Boolean = false,
): ContentLocalizationResponse {
    val source = com.buddystudy.study.domain.QuestionLanguage.normalize(sourceLanguage)
    val requested = com.buddystudy.study.domain.QuestionLanguage.normalize(requestedLanguage)
    val display = com.buddystudy.study.domain.QuestionLanguage.normalize(displayLanguage)
    return when {
        authorOriginal -> authorOriginalLocalization(source, requested)
        viewMode == TranslationViewMode.ORIGINAL || source == requested ->
            originalLocalization(source, requested, viewMode)
        display == requested -> translatedLocalization(source, requested)
        else -> originalLocalization(source, requested, viewMode, pending = pending)
    }
}
