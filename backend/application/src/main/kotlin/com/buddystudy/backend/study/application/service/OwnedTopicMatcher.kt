package com.buddystudy.backend.study.application.service

import com.buddystudy.backend.study.application.model.SimilarStudyTopic
import com.buddystudy.backend.study.application.model.SimilarStudyTopicsResponse
import com.buddystudy.study.domain.entity.StudyEntity
import java.text.Normalizer
import java.util.Locale

internal object OwnedTopicMatcher {
    private val wordBoundary = Regex("""(?<=[a-z0-9])(?=[A-Z])|(?<=[a-zA-Z0-9])(?=[가-힣])|(?<=[가-힣])(?=[a-zA-Z0-9])""")
    private val token = Regex("""[\p{L}\p{N}]+(?:\+\+|#)?""")
    private val aliases = mapOf(
        "레디스" to "redis", "스프링" to "spring", "자바" to "java", "코틀린" to "kotlin",
        "카프카" to "kafka", "도커" to "docker", "쿠버네티스" to "kubernetes", "k8s" to "kubernetes",
        "파이썬" to "python", "리액트" to "react", "스위프트" to "swift",
    )
    private val stopWords = setOf("the", "and", "for", "of", "in", "to", "및")

    private fun words(name: String): List<String> {
        val normalized = Normalizer.normalize(name, Normalizer.Form.NFKC)
        val spaced = wordBoundary.replace(normalized, " ").lowercase(Locale.ROOT)
        return token.findAll(spaced).map { aliases[it.value] ?: it.value }.toList()
    }

    private class Title(words: List<String>) {
        val compact = words.joinToString("")
        val keywords = words.filter { it.length >= 2 && it !in stopWords }.toSet()

        fun score(other: Title): Double {
            if (compact.isEmpty() || other.compact.isEmpty()) return 0.0
            if (compact == other.compact) return 2.0
            val common = keywords.intersect(other.keywords).size
            if (common == 0) return 0.0
            return 2.0 * common / (keywords.size + other.keywords.size)
        }
    }

    fun find(names: List<String>, rooms: List<StudyEntity>): SimilarStudyTopicsResponse {
        val queries = names.map { Title(words(it)) }
        val matches = rooms.mapNotNull { room ->
            val title = Title(words(room.topic))
            val score = queries.maxOf { it.score(title) }
            if (score > 0) room to score else null
        }.sortedWith(compareByDescending<Pair<StudyEntity, Double>> { it.second }.thenBy { it.first.id })
            .take(3)
            .map { (room, _) ->
                SimilarStudyTopic(room.id, room.topic, StudyTreeSelector.pathFromRoot(room, rooms).map { it.topic })
            }
        return SimilarStudyTopicsResponse(matches)
    }
}
