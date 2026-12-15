package com.buddystudy.backend.study.application.port.inbound

import com.buddystudy.backend.auth.Principal
import com.buddystudy.backend.study.application.model.StudyRecordResponse

interface UpdateCustomQuestionUseCase {
    suspend fun update(principal: Principal, recordId: Long, question: String, answer: String): StudyRecordResponse
}
