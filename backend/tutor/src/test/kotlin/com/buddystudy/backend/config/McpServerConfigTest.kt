package com.buddystudy.backend.config

import ch.qos.logback.classic.Logger
import ch.qos.logback.classic.spi.ILoggingEvent
import ch.qos.logback.core.AppenderBase
import com.buddystudy.backend.auth.Principal
import com.buddystudy.backend.common.adapter.inbound.web.RequestLoggingFilter
import com.buddystudy.backend.common.application.json.JsonMapperProvider
import com.buddystudy.backend.mcp.adapter.inbound.BuddyStudyMcpAdapter
import com.buddystudy.backend.mcp.adapter.inbound.BuddyStudyMcpPort
import com.buddystudy.backend.mcp.adapter.inbound.McpExchangeLogger
import com.buddystudy.backend.study.application.model.SimilarStudyTopic
import com.buddystudy.backend.study.application.model.SimilarStudyTopicsResponse
import com.buddystudy.backend.mcp.application.port.inbound.BuddyStudyMcpUseCase
import com.buddystudy.backend.study.application.model.StudyPageResponse
import com.fasterxml.jackson.databind.JsonNode
import io.modelcontextprotocol.server.McpStatelessServerFeatures
import io.modelcontextprotocol.spec.McpSchema
import io.modelcontextprotocol.spec.McpError
import org.assertj.core.api.Assertions.assertThat
import org.assertj.core.api.Assertions.assertThatThrownBy
import org.junit.jupiter.api.Test
import org.slf4j.LoggerFactory
import org.springframework.http.HttpHeaders
import org.springframework.http.MediaType
import org.springframework.test.web.reactive.server.WebTestClient
import org.springframework.web.server.WebFilter
import reactor.core.publisher.Mono
import java.lang.reflect.Proxy
import java.time.Instant
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger

class McpServerConfigTest {
    private val config = McpServerConfig()

    @Test
    fun `stateless transport initializes and lists tools over the authenticated api path`() {
        val fixture = fixture()
        try {
            fixture.client.post()
                .uri(BuddyStudyMcpPort.ENDPOINT)
                .mcpHeaders()
                .bodyValue(
                    """
                    {
                      "jsonrpc":"2.0",
                      "id":1,
                      "method":"initialize",
                      "params":{
                        "protocolVersion":"2025-11-25",
                        "capabilities":{},
                        "clientInfo":{"name":"buddystudy-test","version":"1.0.0"}
                      }
                    }
                    """.trimIndent(),
                )
                .exchange()
                .expectStatus().isOk
                .expectHeader().contentTypeCompatibleWith(MediaType.APPLICATION_JSON)
                .expectBody()
                .jsonPath("$.result.serverInfo.name").isEqualTo("buddystudy-mcp")
                .jsonPath("$.result.capabilities.tools").exists()
                .jsonPath("$.result.capabilities.resources").exists()

            fixture.client.post()
                .uri(BuddyStudyMcpPort.ENDPOINT)
                .mcpHeaders()
                .bodyValue("""{"jsonrpc":"2.0","id":2,"method":"tools/list","params":{}}""")
                .exchange()
                .expectStatus().isOk
                .expectBody()
                .jsonPath("$.result.tools").isArray
        } finally {
            fixture.server.close()
        }
    }

    @Test
    fun `transport rejects browser origins unless explicitly allowlisted`() {
        val fixture = fixture()
        try {
            val body = fixture.client.post()
                .uri(BuddyStudyMcpPort.ENDPOINT)
                .mcpHeaders()
                .header(HttpHeaders.ORIGIN, "https://attacker.example")
                .bodyValue("""{"jsonrpc":"2.0","id":1,"method":"ping","params":{}}""")
                .exchange()
                .expectStatus().isForbidden
                .expectBody(String::class.java)
                .returnResult()
                .responseBody

            assertThat(body).contains("Invalid Origin header")
        } finally {
            fixture.server.close()
        }
    }

    @Test
    fun `transport routes matrix parameter variant through the mcp endpoint`() {
        val fixture = fixture()
        try {
            fixture.client.post()
                .uri("${BuddyStudyMcpPort.ENDPOINT};client=llm")
                .mcpHeaders()
                .bodyValue("""{"jsonrpc":"2.0","id":1,"method":"ping","params":{}}""")
                .exchange()
                .expectStatus().isOk
                .expectBody()
                .jsonPath("$.result").exists()
        } finally {
            fixture.server.close()
        }
    }

    @Test
    fun `transport requires json and event stream accept media types`() {
        val fixture = fixture()
        try {
            fixture.client.post()
                .uri(BuddyStudyMcpPort.ENDPOINT)
                .header(HttpHeaders.HOST, "localhost")
                .contentType(MediaType.APPLICATION_JSON)
                .accept(MediaType.APPLICATION_JSON)
                .bodyValue("""{"jsonrpc":"2.0","id":1,"method":"ping","params":{}}""")
                .exchange()
                .expectStatus().isBadRequest
        } finally {
            fixture.server.close()
        }
    }

    @Test
    fun `HTTP MCP validates tool inputs with SDK Jackson3 while keeping the Jackson2 wire mapper`() {
        val calls = AtomicInteger()
        val fixture = fixture(schemaProbe(calls))
        try {
            assertThat(config.buddyStudyMcpJsonMapper(JsonMapperProvider.mapper).javaClass.name)
                .isEqualTo("io.modelcontextprotocol.json.jackson2.JacksonMcpJsonMapper")
            val invalid = listOf(
                emptyMap<String, Any>(),
                mapOf("study_id" to 0),
                mapOf("study_id" to 1.5),
                mapOf("study_id" to "PRIVATE_ARGUMENT_CANARY"),
                mapOf("study_id" to 7, "foreign" to true),
            )
            invalid.forEach { arguments ->
                fixture.client.post().uri(BuddyStudyMcpPort.ENDPOINT).mcpHeaders()
                    .bodyValue(toolCall(arguments)).exchange().expectStatus().isOk
                    .expectBody()
                    .jsonPath("$.result.isError").isEqualTo(true)
                    .jsonPath("$.result.content[0].text").value<String> {
                        assertThat(it).doesNotContain("PRIVATE_ARGUMENT_CANARY")
                    }
            }
            assertThat(calls.get()).isZero()
            fixture.client.post().uri(BuddyStudyMcpPort.ENDPOINT).mcpHeaders()
                .bodyValue(toolCall(mapOf("study_id" to 7))).exchange().expectStatus().isOk
                .expectBody().jsonPath("$.result.isError").isEqualTo(false)
            assertThat(calls.get()).isEqualTo(1)
        } finally {
            fixture.server.close()
        }
    }

    @Test
    fun `HTTP MCP output schema validation remains active and redacts invalid private result fields`() {
        val calls = AtomicInteger()
        val fixture = fixture(schemaProbe(calls, invalidOutput = true))
        try {
            fixture.client.post().uri(BuddyStudyMcpPort.ENDPOINT).mcpHeaders()
                .bodyValue(toolCall(mapOf("study_id" to 7))).exchange().expectStatus().isOk
                .expectBody()
                .jsonPath("$.result.isError").isEqualTo(true)
                .jsonPath("$.result.content[0].text").value<String> {
                    assertThat(it).doesNotContain("PRIVATE_OUTPUT_CANARY")
                }
            assertThat(calls.get()).isEqualTo(1)
        } finally {
            fixture.server.close()
        }
    }

    @Test
    fun `HTTP MCP registration rejects structurally invalid tool schema with both JSON SDKs installed`() {
        assertThatThrownBy {
            fixture(schemaProbe(AtomicInteger(), inputSchema = mapOf("type" to "INVALID_SCHEMA_TYPE")))
        }.isInstanceOf(IllegalArgumentException::class.java)
    }

    @Test
    fun `HTTP MCP registers every real catalog schema with the explicit compatible validator`() {
        val useCase = Proxy.newProxyInstance(
            BuddyStudyMcpUseCase::class.java.classLoader, arrayOf(BuddyStudyMcpUseCase::class.java),
        ) { _, method, _ -> error("Catalog registration must not call a use case: ${method.name}") } as BuddyStudyMcpUseCase
        val catalog = BuddyStudyMcpAdapter(useCase, JsonMapperProvider.mapper)
        val fixture = fixture(catalog)
        try {
            val responseBody = fixture.client.post().uri(BuddyStudyMcpPort.ENDPOINT).mcpHeaders()
                .bodyValue("""{"jsonrpc":"2.0","id":1,"method":"tools/list","params":{}}""")
                .exchange().expectStatus().isOk
                .expectBody(String::class.java).returnResult().responseBody
                ?: error("MCP tools/list returned no body")
            val names = JsonMapperProvider.mapper.readTree(responseBody)
                .path("result").path("tools").map { it.path("name").asText() }

            assertThat(names).hasSize(catalog.tools().size - 1)
            assertThat(names).doesNotContain(BuddyStudyMcpAdapter.SIMILAR_TOPICS_TOOL)
            assertThat(names).contains("create_root_study")
            assertThat(names).doesNotContain("create_study")
        } finally {
            fixture.server.close()
        }
    }

    @Test
    fun `HTTP tool and resource logs observe one final result with trusted user and parent request ID`() {
        val principal = Principal(7, "synthetic-mcp-device", 11, false)
        val calls = AtomicInteger()
        val useCase = Proxy.newProxyInstance(
            BuddyStudyMcpUseCase::class.java.classLoader, arrayOf(BuddyStudyMcpUseCase::class.java),
        ) { _, method, args ->
            assertThat(method.name).isEqualTo("listStudies")
            assertThat(args?.first()).isEqualTo(principal)
            calls.incrementAndGet()
            StudyPageResponse(emptyList(), 0, 100, 0, Instant.EPOCH)
        } as BuddyStudyMcpUseCase
        val fixture = fixture(BuddyStudyMcpAdapter(useCase, JsonMapperProvider.mapper), principal, "server-request-123")
        try {
            val exchanges = recordExchanges(2) {
                fixture.client.post().uri(BuddyStudyMcpPort.ENDPOINT).mcpHeaders()
                    .header(RequestLoggingFilter.REQUEST_ID_HEADER, "untrusted-request-id")
                    .header(HttpHeaders.AUTHORIZATION, "Bearer private-header-canary")
                    .bodyValue(mapOf("jsonrpc" to "2.0", "id" to 1, "method" to "tools/call",
                        "params" to mapOf("name" to "list_studies", "arguments" to emptyMap<String, Any>())))
                    .exchange().expectStatus().isOk.expectBody().jsonPath("$.result.isError").isEqualTo(false)
                fixture.client.post().uri(BuddyStudyMcpPort.ENDPOINT).mcpHeaders()
                    .bodyValue(mapOf("jsonrpc" to "2.0", "id" to 2, "method" to "resources/read",
                        "params" to mapOf("uri" to "buddystudy://studies")))
                    .exchange().expectStatus().isOk.expectBody().jsonPath("$.result.contents").isArray
            }
            assertThat(calls.get()).isEqualTo(2)
            assertThat(exchanges).hasSize(2)
            exchanges.forEach {
                assertThat(it.path("userId").asText()).isEqualTo("7")
                assertThat(it.path("parentRequestId").asText()).isEqualTo("server-request-123")
                assertThat(it.path("transport").asText()).isEqualTo("http")
                assertThat(it.path("status").asInt()).isEqualTo(200)
                assertThat(it.path("durationMs").asDouble()).isGreaterThanOrEqualTo(0.0)
                assertThat(it.path("responseBody").path("studies").isArray).isTrue()
                assertThat(it.toString()).doesNotContain("private-header-canary", "untrusted-request-id", "synthetic-mcp-device")
            }
            assertThat(exchanges[0].path("toolName").asText()).isEqualTo("list_studies")
            assertThat(exchanges[1].path("resourceName").asText()).isEqualTo("my-studies")
        } finally { fixture.server.close() }
    }

    @Test
    fun `HTTP input validation failure is logged once even when the tool handler does not run`() {
        val calls = AtomicInteger()
        val fixture = fixture(schemaProbe(calls))
        try {
            val exchanges = recordExchanges(1) {
                fixture.client.post().uri(BuddyStudyMcpPort.ENDPOINT).mcpHeaders()
                    .bodyValue(toolCall(mapOf("study_id" to 0))).exchange().expectStatus().isOk
                    .expectBody().jsonPath("$.result.isError").isEqualTo(true)
            }
            assertThat(calls.get()).isZero()
            assertThat(exchanges).hasSize(1)
            assertThat(exchanges.single().path("status").asInt()).isEqualTo(400)
            assertThat(exchanges.single().path("toolName").asText()).isEqualTo("schema_probe")
            assertThat(exchanges.single().path("responseBody").path("content").isArray).isTrue()
        } finally { fixture.server.close() }
    }

    @Test
    fun `HTTP unknown tool JSON RPC error is logged once as a failed operation`() {
        val fixture = fixture()
        try {
            val exchanges = recordExchanges(1) {
                fixture.client.post().uri(BuddyStudyMcpPort.ENDPOINT).mcpHeaders()
                    .bodyValue(toolCall(emptyMap())).exchange().expectStatus().isOk
                    .expectBody().jsonPath("$.error.code").isEqualTo(-32602)
            }
            assertThat(exchanges).hasSize(1)
            assertThat(exchanges.single().path("status").asInt()).isEqualTo(400)
            assertThat(exchanges.single().path("errorCode").asText()).isEqualTo("-32602")
            assertThat(exchanges.single().path("responseBody").path("error").path("code").asInt()).isEqualTo(-32602)
        } finally { fixture.server.close() }
    }

    @Test
    fun `HTTP JSON RPC internal and reserved server errors retain server failure classification`() {
        val codes = listOf(McpSchema.ErrorCodes.INTERNAL_ERROR, -32099, -32000)
        val exchanges = recordExchanges(codes.size) {
            codes.forEach { code ->
                val failure = McpError.builder(code).message("Synthetic server failure").build()
                val fixture = fixture(schemaProbe(AtomicInteger(), terminalError = failure))
                try {
                    fixture.client.post().uri(BuddyStudyMcpPort.ENDPOINT).mcpHeaders()
                        .bodyValue(toolCall(mapOf("study_id" to 7))).exchange().expectStatus().isOk
                        .expectBody().jsonPath("$.error.code").isEqualTo(code)
                } finally { fixture.server.close() }
            }
        }
        assertThat(exchanges).hasSize(codes.size)
        assertThat(exchanges.map { it.path("status").asInt() }).containsOnly(500)
        assertThat(exchanges.map { it.path("errorCode").asInt() }).containsExactlyElementsOf(codes)
        exchanges.forEach { assertThat(it.path("responseBody").path("error").path("status").asInt()).isEqualTo(500) }
    }

    @Test
    fun `HTTP output validation logs the SDK error returned to the client instead of the discarded success`() {
        val calls = AtomicInteger()
        val fixture = fixture(schemaProbe(calls, invalidOutput = true))
        try {
            val exchanges = recordExchanges(1) {
                fixture.client.post().uri(BuddyStudyMcpPort.ENDPOINT).mcpHeaders()
                    .bodyValue(toolCall(mapOf("study_id" to 7))).exchange().expectStatus().isOk
                    .expectBody().jsonPath("$.result.isError").isEqualTo(true)
            }
            assertThat(calls.get()).isEqualTo(1)
            assertThat(exchanges).hasSize(1)
            assertThat(exchanges.single().path("status").asInt()).isEqualTo(400)
            assertThat(exchanges.single().path("responseBody").toString())
                .contains("output validation failed").doesNotContain("PRIVATE_OUTPUT_CANARY", "Synthetic result")
        } finally { fixture.server.close() }
    }

    @Test
    fun `HTTP discovery requests are included in MCP exchanges`() {
        val fixture = fixture()
        try {
            val exchanges = recordExchanges(2) {
                listOf("tools/list", "resources/list").forEachIndexed { index, method ->
                    fixture.client.post().uri(BuddyStudyMcpPort.ENDPOINT).mcpHeaders()
                        .bodyValue(mapOf("jsonrpc" to "2.0", "id" to index, "method" to method, "params" to emptyMap<String, Any>()))
                        .exchange().expectStatus().isOk.expectBody().jsonPath("$.result").exists()
                }
            }
            assertThat(exchanges.map { it.path("operation").asText() }).containsExactly("tools/list", "resources/list")
            assertThat(exchanges.map { it.path("status").asInt() }).containsOnly(200)
        } finally { fixture.server.close() }
    }

    private fun recordExchanges(expected: Int, action: () -> Unit): List<JsonNode> {
        val records = CopyOnWriteArrayList<JsonNode>()
        val received = CountDownLatch(expected)
        val logger = LoggerFactory.getLogger(McpExchangeLogger::class.java) as Logger
        val appender = object : AppenderBase<ILoggingEvent>() {
            override fun append(event: ILoggingEvent) {
                if (event.formattedMessage.startsWith("mcp_exchange ")) {
                    records.add(JsonMapperProvider.mapper.readTree(event.formattedMessage.removePrefix("mcp_exchange ")))
                    received.countDown()
                }
            }
        }.apply { start() }
        logger.addAppender(appender)
        return try {
            action()
            assertThat(received.await(5, TimeUnit.SECONDS)).isTrue()
            records.toList()
        } finally {
            logger.detachAppender(appender)
            appender.stop()
        }
    }

    @Test
    fun `OAuth catalog exposes learning operations and separately scoped profile read`() {
        val useCase = Proxy.newProxyInstance(
            BuddyStudyMcpUseCase::class.java.classLoader, arrayOf(BuddyStudyMcpUseCase::class.java),
        ) { _, method, _ -> error("Catalog must not call ${method.name}") } as BuddyStudyMcpUseCase
        val fixture = fixture(BuddyStudyMcpAdapter(useCase, JsonMapperProvider.mapper), config = McpServerConfig(true))
        try {
            val body = fixture.client.post().uri(BuddyStudyMcpPort.ENDPOINT).mcpHeaders()
                .bodyValue("""{"jsonrpc":"2.0","id":1,"method":"tools/list","params":{}}""")
                .exchange().expectStatus().isOk.expectBody(String::class.java).returnResult().responseBody!!
            val names = JsonMapperProvider.mapper.readTree(body).path("result").path("tools").map { it.path("name").asText() }
            assertThat(names.toSet()).isEqualTo(BuddyStudyMcpAdapter.OAUTH_TOOL_SCOPES.keys - BuddyStudyMcpAdapter.SIMILAR_TOPICS_TOOL)
            val current = fixture.client.post().uri(BuddyStudyMcpPort.ENDPOINT + "?catalog=0.3").mcpHeaders()
                .bodyValue("""{"jsonrpc":"2.0","id":2,"method":"tools/list","params":{}}""")
                .exchange().expectStatus().isOk.expectBody(String::class.java).returnResult().responseBody!!
            val currentNames = JsonMapperProvider.mapper.readTree(current).path("result").path("tools").map { it.path("name").asText() }
            assertThat(currentNames.toSet()).isEqualTo(names.toSet() + BuddyStudyMcpAdapter.SIMILAR_TOPICS_TOOL)
            assertThat(names).contains("get_my_context", "request_question", "submit_answer")
            assertThat(names).doesNotContain("update_my_learning_context")
            assertThat(BuddyStudyMcpAdapter.OAUTH_TOOL_SCOPES["get_my_context"]).isEqualTo("profile:read")
        } finally { fixture.server.close() }
    }

    @Test
    fun `discovery copy changes only descriptions in the current OAuth catalog`() {
        val useCase = Proxy.newProxyInstance(
            BuddyStudyMcpUseCase::class.java.classLoader, arrayOf(BuddyStudyMcpUseCase::class.java),
        ) { _, method, _ -> error("Discovery must not call ${method.name}") } as BuddyStudyMcpUseCase
        val port = BuddyStudyMcpAdapter(useCase, JsonMapperProvider.mapper)
        val shared = port.tools().associateBy { it.tool().name() }
        val fixture = fixture(port, config = McpServerConfig(true))
        try {
            fun discovery(suffix: String): Map<String, JsonNode> {
                val body = fixture.client.post().uri(BuddyStudyMcpPort.ENDPOINT + suffix).mcpHeaders()
                    .bodyValue("""{"jsonrpc":"2.0","id":1,"method":"tools/list","params":{}}""")
                    .exchange().expectStatus().isOk.expectBody(String::class.java).returnResult().responseBody!!
                return JsonMapperProvider.mapper.readTree(body).path("result").path("tools")
                    .associateBy { it.path("name").asText() }
            }
            val current = discovery("?catalog=0.3")
            val legacy = discovery("")
            assertThat(current.keys).hasSize(30).isEqualTo(BuddyStudyMcpAdapter.OAUTH_TOOL_SCOPES.keys)
            assertThat(current.values.map { it.path("description").asText() }).doesNotHaveDuplicates()
            current.forEach { (name, node) ->
                val original = shared.getValue(name)
                val described = McpCatalogDescriptions.describe(original)
                assertThat(described.callHandler()).isSameAs(original.callHandler())
                val description = node.path("description").asText()
                assertThat(description).`as`(name).isNotBlank().isNotEqualTo(original.tool().description())
                assertThat(description).isEqualTo(described.tool().description())
                assertThat(description.length).isLessThanOrEqualTo(1024)
                for (field in listOf("readOnlyHint", "destructiveHint", "openWorldHint")) {
                    assertThat(node.path("annotations").path(field).isBoolean).`as`("$name.$field").isTrue()
                }
                if (name != BuddyStudyMcpAdapter.SIMILAR_TOPICS_TOOL) {
                    val old = legacy.getValue(name)
                    assertThat(old.path("description").asText()).isEqualTo(original.tool().description())
                    assertThat(node.properties().filter { it.key != "description" }.toSet())
                        .isEqualTo(old.properties().filter { it.key != "description" }.toSet())
                }
            }
            fun copy(name: String) = current.getValue(name).path("description").asText()
            assertThat(copy("request_question")).contains("면접", "list_pending_questions", "question quota", "get_question_process")
            assertThat(copy("submit_answer")).contains("active", "drafts", "selected_option_id", "get_grading_process")
            for (name in listOf("create_custom_question", "save_custom_records")) {
                assertThat(copy(name)).contains("public by default", "question quota")
            }
            assertThat(copy("list_records")).contains("틀린 문제", "ungraded")
            assertThat(copy("get_topic_stats")).contains("복습", "difficulty")
            assertThat(copy("get_my_context")).contains("profile:read")
            for (name in BuddyStudyMcpAdapter.OAUTH_DELETE_TOOLS) {
                assertThat(copy(name)).contains("explicit confirmation", "confirm=true")
            }
        } finally { fixture.server.close() }
    }

    @Test
    fun `only the new catalog with a learning read grant can call similar topics`() {
        val calls = AtomicInteger()
        val useCase = Proxy.newProxyInstance(
            BuddyStudyMcpUseCase::class.java.classLoader, arrayOf(BuddyStudyMcpUseCase::class.java),
        ) { _, method, _ ->
            check(method.name == "similarTopics")
            calls.incrementAndGet()
            SimilarStudyTopicsResponse(listOf(SimilarStudyTopic(42, "Redis", listOf("Redis"))))
        } as BuddyStudyMcpUseCase
        val fixture = fixture(BuddyStudyMcpAdapter(useCase, JsonMapperProvider.mapper), config = McpServerConfig(true),
            principalProvider = { exchange ->
                Principal(7, "mcp:catalog", 0, false, oauthScopes = setOf(exchange.request.headers.getFirst("X-Test-Scope").orEmpty()))
            })
        try {
            fun lookup(suffix: String, scope: String) = fixture.client.post().uri(BuddyStudyMcpPort.ENDPOINT + suffix).mcpHeaders()
                .header("X-Test-Scope", scope)
                .bodyValue(mapOf("jsonrpc" to "2.0", "id" to 1, "method" to "tools/call", "params" to
                    mapOf("name" to "find_similar_study_topics_v1", "arguments" to mapOf("topics" to listOf("레디스")))))
                .exchange().expectStatus().isOk.expectBody()
            lookup("", "learning:read").jsonPath("$.error").exists()
            lookup("?catalog=0.3", "learning:write").jsonPath("$.result.structuredContent.error.status").isEqualTo(403)
            lookup("?catalog=0.3", "learning:read").jsonPath("$.result.structuredContent.matches[0].topic").isEqualTo("Redis")
            assertThat(calls.get()).isEqualTo(1)
        } finally { fixture.server.close() }
    }

    @Test
    fun `OAuth discovery follows each request grant without caching another grants tools`() {
        val useCase = Proxy.newProxyInstance(
            BuddyStudyMcpUseCase::class.java.classLoader, arrayOf(BuddyStudyMcpUseCase::class.java),
        ) { _, method, _ -> error("Discovery must not execute ${method.name}") } as BuddyStudyMcpUseCase
        val fixture = fixture(
            BuddyStudyMcpAdapter(useCase, JsonMapperProvider.mapper),
            config = McpServerConfig(true),
            principalProvider = { exchange -> Principal(7, "mcp:catalog", 0, false,
                oauthScopes = exchange.request.headers.getFirst("X-Test-Scopes").orEmpty()
                    .split(',').filter(String::isNotBlank).toSet()) },
        )
        try {
            // One server serves alternating grants; a broader grant must never widen the next one.
            val cases = listOf(
                Triple("learning:read", 15, 2),
                Triple("learning:read,learning:write,learning:delete,profile:read", 29, 3),
                Triple("learning:read", 15, 2),
                Triple("learning:read,profile:read", 16, 3),
                Triple("learning:read,learning:write", 26, 2),
                Triple("learning:read,learning:write,offline_access", 26, 2),
                Triple("", 0, 0),
            )
            cases.forEach { (scopes, toolCount, resourceCount) ->
                fun discover(method: String, field: String, suffix: String = ""): List<String> {
                    val body = fixture.client.post().uri(BuddyStudyMcpPort.ENDPOINT + suffix).mcpHeaders()
                        .header("X-Test-Scopes", scopes)
                        .bodyValue(mapOf("jsonrpc" to "2.0", "id" to 1, "method" to method))
                        .exchange().expectStatus().isOk.expectBody(String::class.java).returnResult().responseBody!!
                    return JsonMapperProvider.mapper.readTree(body).path("result").path(field)
                        .map { it.path(if (field == "tools") "name" else "uri").asText() }
                }
                val tools = discover("tools/list", "tools")
                assertThat(tools).`as`("tools for [$scopes]").hasSize(toolCount)
                assertThat("get_my_context" in tools).isEqualTo("profile:read" in scopes)
                assertThat("save_custom_records" in tools).isEqualTo("learning:write" in scopes)
                assertThat("create_root_study" in tools).isEqualTo("learning:write" in scopes)
                assertThat("delete_record" in tools).isEqualTo("learning:delete" in scopes)
                assertThat(tools).doesNotContain("update_my_learning_context")
                val current = discover("tools/list", "tools", "?catalog=0.3")
                val expected = if ("learning:read" in scopes)
                    tools + BuddyStudyMcpAdapter.SIMILAR_TOPICS_TOOL else tools
                assertThat(current).`as`("0.3 tools for [$scopes]").containsExactlyInAnyOrderElementsOf(expected)
                if (scopes == "learning:read,learning:write,offline_access") {
                    assertThat(current).hasSize(27).contains("save_custom_records", "list_studies")
                    assertThat(BuddyStudyMcpAdapter.OAUTH_TOOL_SCOPES.keys - current.toSet())
                        .containsExactlyInAnyOrder("get_my_context", "delete_study", "delete_record")
                }
                val resources = discover("resources/list", "resources")
                assertThat(resources).`as`("resources for [$scopes]").hasSize(resourceCount)
                assertThat("buddystudy://me/context" in resources).isEqualTo("profile:read" in scopes)
            }
            fixture.client.post().uri(BuddyStudyMcpPort.ENDPOINT).mcpHeaders()
                .header("X-Test-Scopes", "learning:read")
                .bodyValue(mapOf("jsonrpc" to "2.0", "id" to 2, "method" to "tools/call",
                    "params" to mapOf("name" to "get_my_context", "arguments" to emptyMap<String, Any>())))
                .exchange().expectStatus().isOk.expectBody()
                .jsonPath("$.result.isError").isEqualTo(true)
                .jsonPath("$.result.structuredContent.error.status").isEqualTo(403)
        } finally { fixture.server.close() }
    }

    @Test
    fun `native session discovery keeps its existing profile editing contract`() {
        val useCase = Proxy.newProxyInstance(
            BuddyStudyMcpUseCase::class.java.classLoader, arrayOf(BuddyStudyMcpUseCase::class.java),
        ) { _, method, _ -> error("Discovery must not execute ${method.name}") } as BuddyStudyMcpUseCase
        val fixture = fixture(BuddyStudyMcpAdapter(useCase, JsonMapperProvider.mapper),
            principal = Principal(7, "native-session", 11, false))
        try {
            fixture.client.post().uri(BuddyStudyMcpPort.ENDPOINT).mcpHeaders()
                .bodyValue(mapOf("jsonrpc" to "2.0", "id" to 1, "method" to "tools/list"))
                .exchange().expectStatus().isOk.expectBody()
                .jsonPath("$.result.tools[?(@.name == 'update_my_learning_context')]").isNotEmpty
        } finally { fixture.server.close() }
    }

    private fun toolCall(arguments: Map<String, Any>) = mapOf(
        "jsonrpc" to "2.0", "id" to 1, "method" to "tools/call",
        "params" to mapOf("name" to "schema_probe", "arguments" to arguments),
    )

    private fun schemaProbe(
        calls: AtomicInteger,
        invalidOutput: Boolean = false,
        terminalError: Throwable? = null,
        inputSchema: Map<String, Any> = mapOf(
            "type" to "object", "properties" to mapOf("study_id" to mapOf("type" to "integer", "minimum" to 1)),
            "required" to listOf("study_id"), "additionalProperties" to false,
        ),
    ): BuddyStudyMcpPort = object : BuddyStudyMcpPort {
        override fun tools(): List<McpStatelessServerFeatures.AsyncToolSpecification> {
            val tool = McpSchema.Tool.builder("schema_probe", inputSchema)
                .description("Synthetic schema contract probe")
                .apply { if (invalidOutput) outputSchema(inputSchema) }
                .build()
            return listOf(McpStatelessServerFeatures.AsyncToolSpecification(tool) { _, _ ->
                calls.incrementAndGet()
                if (terminalError != null) Mono.error(terminalError)
                else Mono.just(McpSchema.CallToolResult.builder()
                    .content(listOf(McpSchema.TextContent("Synthetic result")))
                    .structuredContent(mapOf("study_id" to if (invalidOutput) "PRIVATE_OUTPUT_CANARY" else 7))
                    .isError(false).build())
            })
        }

        override fun resources(): List<McpStatelessServerFeatures.AsyncResourceSpecification> = emptyList()
    }

    private fun fixture(
        mcp: BuddyStudyMcpPort = EmptyMcpPort,
        principal: Principal? = null,
        parentRequestId: String? = null,
        config: McpServerConfig = this.config,
        principalProvider: (org.springframework.web.server.ServerWebExchange) -> Principal? = { principal },
    ): Fixture {
        val properties = BuddyStudyProperties().apply {
            this.mcp.allowedHosts = listOf("localhost", "localhost:*")
            this.mcp.allowedOrigins = emptyList()
        }
        val jsonMapper = config.buddyStudyMcpJsonMapper(JsonMapperProvider.mapper)
        val server = config.catalogs(
            jsonMapper = jsonMapper,
            mcp = mcp,
            properties = properties,
            exchangeLogger = McpExchangeLogger(JsonMapperProvider.mapper),
            objectMapper = JsonMapperProvider.mapper,
        )
        return Fixture(
            client = WebTestClient.bindToRouterFunction(config.buddyStudyMcpRouterFunction(server))
                .webFilter<WebTestClient.RouterFunctionSpec>(WebFilter { exchange, chain ->
                    principalProvider(exchange)?.let { exchange.attributes[BearerTokenFilter.AUTHENTICATED_PRINCIPAL_ATTRIBUTE] = it }
                    parentRequestId?.let { exchange.attributes[RequestLoggingFilter.REQUEST_ID_ATTRIBUTE] = it }
                    chain.filter(exchange)
                }).build(),
            server = server,
        )
    }

    private fun WebTestClient.RequestBodySpec.mcpHeaders(): WebTestClient.RequestBodySpec =
        header(HttpHeaders.HOST, "localhost")
            .contentType(MediaType.APPLICATION_JSON)
            .accept(MediaType.APPLICATION_JSON, MediaType.TEXT_EVENT_STREAM)

    private data class Fixture(
        val client: WebTestClient,
        val server: McpServerConfig.Catalogs,
    )

    private object EmptyMcpPort : BuddyStudyMcpPort {
        override fun tools(): List<McpStatelessServerFeatures.AsyncToolSpecification> = emptyList()
        override fun resources(): List<McpStatelessServerFeatures.AsyncResourceSpecification> = emptyList()
    }
}
