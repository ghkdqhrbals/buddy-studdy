package com.buddystudy.backend.study.application.port.inbound

import com.buddystudy.backend.auth.Principal
import com.buddystudy.backend.study.application.model.StudyRecordResponse

data class CustomRecordInput(val key: String, val question: String, val answer: String)

interface CreateCustomQuestionUseCase {
    suspend fun saveRecords(principal: Principal, studyId: Long, language: String, records: List<CustomRecordInput>): List<StudyRecordResponse>
    suspend fun create(principal: Principal, studyId: Long, idempotencyKey: String, question: String, answer: String, language: String, useVisibilityDefault: Boolean = false): StudyRecordResponse
}
