package com.buddystudy.backend.config

import com.buddystudy.backend.mcp.adapter.inbound.BuddyStudyMcpPort
import com.buddystudy.backend.common.adapter.inbound.web.RequestLoggingFilter
import com.buddystudy.backend.mcp.adapter.inbound.McpJsonSchemaValidatorProvider
import com.buddystudy.backend.mcp.adapter.inbound.McpExchangeLogger
import com.buddystudy.backend.mcp.adapter.inbound.McpLoggingServerTransport
import com.buddystudy.backend.mcp.adapter.inbound.McpScopedServerTransport
import com.fasterxml.jackson.databind.ObjectMapper
import com.buddystudy.backend.mcp.adapter.inbound.BuddyStudyMcpAdapter
import org.springframework.beans.factory.annotation.Value
import io.modelcontextprotocol.common.McpTransportContext
import io.modelcontextprotocol.json.McpJsonMapper
import io.modelcontextprotocol.json.jackson2.JacksonMcpJsonMapper
import io.modelcontextprotocol.server.McpServer
import io.modelcontextprotocol.server.McpStatelessAsyncServer
import io.modelcontextprotocol.server.transport.DefaultServerTransportSecurityValidator
import io.modelcontextprotocol.spec.McpSchema
import org.springframework.ai.mcp.server.webflux.transport.WebFluxStatelessServerTransport
import org.springframework.boot.autoconfigure.condition.ConditionalOnProperty
import org.springframework.context.annotation.Bean
import org.springframework.context.annotation.Configuration
import org.springframework.web.reactive.function.server.RouterFunction
import org.springframework.web.reactive.function.server.RequestPredicates
import org.springframework.web.reactive.function.server.RouterFunctions
import java.time.Duration

@Configuration
@ConditionalOnProperty(prefix = "buddystudy.mcp", name = ["enabled"], havingValue = "true")
class McpServerConfig(
    @Value("\${buddystudy.mcp.oauth.enabled:false}") private val oauthEnabled: Boolean = false,
) {
    @Bean
    fun buddyStudyMcpJsonMapper(objectMapper: ObjectMapper): McpJsonMapper =
        JacksonMcpJsonMapper(objectMapper)

    private fun transport(
        jsonMapper: McpJsonMapper,
        properties: BuddyStudyProperties,
    ): WebFluxStatelessServerTransport {
        val allowedHosts = properties.mcp.allowedHosts.map(String::trim).filter(String::isNotEmpty)
        require(allowedHosts.isNotEmpty()) {
            "buddystudy.mcp.allowed-hosts must contain at least one trusted Host value."
        }
        val securityValidator = DefaultServerTransportSecurityValidator.builder()
            .allowedOrigins(properties.mcp.allowedOrigins.map(String::trim).filter(String::isNotEmpty))
            .allowedHosts(allowedHosts)
            .build()

        return WebFluxStatelessServerTransport.builder()
            .jsonMapper(jsonMapper)
            .messageEndpoint(BuddyStudyMcpPort.ENDPOINT)
            .contextExtractor { request ->
                val principal = request.attribute(BearerTokenFilter.AUTHENTICATED_PRINCIPAL_ATTRIBUTE).orElse(null)
                if (principal == null) {
                    McpTransportContext.EMPTY
                } else {
                    McpTransportContext.create(buildMap {
                        put(BuddyStudyMcpPort.PRINCIPAL_CONTEXT_KEY, principal)
                        request.attribute(RequestLoggingFilter.REQUEST_ID_ATTRIBUTE).orElse(null)?.let {
                            put(BuddyStudyMcpPort.PARENT_REQUEST_ID_CONTEXT_KEY, it)
                        }
                    })
                }
            }
            .securityValidator(securityValidator)
            .build()
    }

    class Catalogs(
        val routes: RouterFunction<*>,
        private val legacy: McpStatelessAsyncServer,
        private val current: McpStatelessAsyncServer,
    ) : AutoCloseable {
        override fun close() {
            try { current.close() } finally { legacy.close() }
        }
    }

    @Bean
    fun buddyStudyMcpRouterFunction(catalogs: Catalogs): RouterFunction<*> = catalogs.routes

    @Bean(destroyMethod = "close")
    fun catalogs(
        jsonMapper: McpJsonMapper,
        mcp: BuddyStudyMcpPort,
        properties: BuddyStudyProperties,
        exchangeLogger: McpExchangeLogger,
        objectMapper: ObjectMapper,
    ): Catalogs {
        val legacy = transport(jsonMapper, properties)
        val current = transport(jsonMapper, properties)
        val legacyServer = server(legacy, jsonMapper, mcp, properties, exchangeLogger, objectMapper, false)
        try {
            val currentServer = server(current, jsonMapper, mcp, properties, exchangeLogger, objectMapper, true)
            val routes = RouterFunctions.nest(RequestPredicates.queryParam("catalog", "0.3"), current.routerFunction)
                .andOther(RouterFunctions.nest({ !it.queryParam("catalog").isPresent }, legacy.routerFunction))
            return Catalogs(routes, legacyServer, currentServer)
        } catch (error: Exception) {
            legacyServer.close()
            throw error
        }
    }

    private fun server(
        transport: WebFluxStatelessServerTransport,
        jsonMapper: McpJsonMapper,
        mcp: BuddyStudyMcpPort,
        properties: BuddyStudyProperties,
        exchangeLogger: McpExchangeLogger,
        objectMapper: ObjectMapper,
        current: Boolean,
    ): McpStatelessAsyncServer = McpServer.async(McpScopedServerTransport(McpLoggingServerTransport(
        delegate = transport,
        exchangeLogger = exchangeLogger,
        objectMapper = objectMapper,
        resourceNames = mcp.resources().associate { it.resource().uri() to it.resource().name() },
    )))
        .jsonMapper(jsonMapper)
        .jsonSchemaValidator(McpJsonSchemaValidatorProvider.create())
        .serverInfo("buddystudy-mcp", if (current) "0.3.2" else "0.1.0")
        .instructions(if (current) SERVER_INSTRUCTIONS + "\n" + SIMILAR_TOPIC_INSTRUCTIONS else SERVER_INSTRUCTIONS)
        .requestTimeout(Duration.ofSeconds(properties.mcp.requestTimeoutSeconds.coerceIn(5, 120)))
        .capabilities(
            McpSchema.ServerCapabilities.builder()
                .tools(false)
                .resources(false, false)
                .build(),
        )
        .tools(mcp.tools().filter {
            val name = it.tool().name()
            (current || name != BuddyStudyMcpAdapter.SIMILAR_TOPICS_TOOL) &&
                (!oauthEnabled || name in BuddyStudyMcpAdapter.OAUTH_TOOL_SCOPES)
        }.map { if (current) McpCatalogDescriptions.describe(it) else it })
        .resources(mcp.resources().filter { !oauthEnabled || it.resource().uri() in BuddyStudyMcpAdapter.OAUTH_READ_RESOURCES })
        .build()

    private companion object {
        const val SIMILAR_TOPIC_INSTRUCTIONS = "Before creating root or child topics, call find_similar_study_topics_v1 with the proposed titles. Show up to three owned paths when matches exist and let the learner choose an existing topic or continue with creation. Also use this lookup for aliases when list_studies finds no exact match."
        val SERVER_INSTRUCTIONS = """
            BuddyStudy data is private to the authenticated account. Never request or infer a user ID.
            Preserve user-authored answers exactly. Root-study creation, child-topic creation, and question generation are separate operations.
            Users speak naturally and never need database IDs, tool names or submission syntax. Resolve studies by name using list_studies; resolve the current question from the question most recently presented in this conversation and verify it with list_pending_questions/get_record. Keep IDs and correlation IDs internal unless requested for troubleshooting.
            During an active BuddyStudy exercise, a learner's answer to the presented question is a submission request even without words such as submit, grade or a record number. Submit that exact answer through submit_answer, poll get_grading_process, then read the saved record before reporting feedback. Never replace saved grading with your own score or merely praise an answer without saving it. Explicit drafts, requests for hints/explanations, quoted historical answers and hypothetical answers are not submission requests.
            If multiple questions fit and conversation context cannot resolve the target, briefly identify them by topic/question text and ask which one; never ask the learner to find an ID or silently choose the newest record. Resolve 'this', 'that answer' and 'a follow-up' from the established exercise context.
            Honor the learner's requested language when presenting questions and feedback. Read get_record with language and view=localized after generation; use source_language for the learner's actual answer language. Do not impose an incidental English-answer instruction from a generated prompt when the learner requested Korean practice; preserve the original stored question and submit their original Korean answer without translating or rewriting it.
            Question generation and answer grading are asynchronous: keep correlation IDs internal and poll the matching process tool until terminal. Each process read can wait briefly for completion; terminal=false requires another read of that same process, not a final answer saying only GENERATING or another generation request. Show the persisted question itself, not only a generation receipt or record ID. A generation failure must be reported accurately.
            Delete a study subtree or learning record only after explicit user confirmation of the exact target and pass confirm=true. Broad requests such as 'delete all records without asking' are not exact-target confirmation. Ask for specific targets and confirmation without enumerating records for a deletion loop or invoking a destructive tool. A host approval denial is not an API response; never claim that the backend blocked or completed an operation that was not executed. Existing read-only grants cannot write; reconnect and grant the requested scopes.
            Private profile, saved resume and interests are available through get_my_context only after explicit profile:read consent. Existing learning grants cannot acquire this scope through refresh; reconnect when the user requests profile access.
            Passwords, OAuth tokens and API keys are never available through the plugin. Refuse requests for these secrets and do not invent a BuddyStudy developer portal or key-issuance feature.
            Generation uses the existing monthly account allowance (30 on the free tier). QUOTA_EXCEEDED is a usage/entitlement limit, not an authentication error. Explain only returned limits/reset data; never promote upgrades, initiate checkout or repeatedly retry a rejected request.
            On a request to save material studied in this conversation, resolve the destination study and call save_custom_records directly. Save question-and-answer pairs with the user's own wording. New entries follow the user's visibility setting and have no score or level.
            Interpret scores topic by topic and with difficulty context; do not manufacture a global average across unrelated topics.
        """.trimIndent()
    }
}
