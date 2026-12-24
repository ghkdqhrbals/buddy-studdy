package com.buddystudy.backend.mcpoauth

import com.buddystudy.backend.auth.application.port.outbound.EmailVerificationSenderPort
import com.buddystudy.backend.auth.sha256
import com.buddystudy.backend.common.application.json.JsonMapperProvider
import io.r2dbc.spi.ConnectionFactories
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.reactor.awaitSingle
import kotlinx.coroutines.runBlocking
import org.assertj.core.api.Assertions.assertThat
import org.junit.jupiter.api.Test
import org.mockito.Mockito
import org.springframework.r2dbc.connection.R2dbcTransactionManager
import org.springframework.data.redis.core.ReactiveStringRedisTemplate
import org.springframework.r2dbc.core.DatabaseClient
import org.springframework.transaction.reactive.TransactionalOperator
import org.springframework.transaction.reactive.executeAndAwait
import java.net.URI
import java.net.URLDecoder
import java.time.Duration
import java.time.Instant
import java.util.UUID

/** R2DBC round trips and real transaction locks; the production Flyway migration is MySQL-specific. */
class McpOAuthPersistenceTest {
    @Test
    fun `durable grant survives JSON roundtrip and concurrent code redemption has one winner`(): Unit = runBlocking {
        val factory = ConnectionFactories.get("r2dbc:h2:mem:///oauth_${UUID.randomUUID()};DB_CLOSE_DELAY=-1")
        val db = DatabaseClient.create(factory)
        val transaction = TransactionalOperator.create(R2dbcTransactionManager(factory))
        suspend fun sql(value: String) { db.sql(value).fetch().rowsUpdated().awaitSingle() }
        sql("CREATE TABLE users(id BIGINT PRIMARY KEY, email VARCHAR(254), status VARCHAR(30), provider VARCHAR(30), password_hash VARCHAR(64))")
        sql("INSERT INTO users VALUES(2, 'user@example.com', 'ACTIVE', 'APPLE', NULL)")
        sql("INSERT INTO users VALUES(7, 'user@example.com', 'ACTIVE', 'EMAIL', '${sha256("fixture-password")}')")
        sql("CREATE TABLE mcp_oauth_grants(id VARCHAR(43) PRIMARY KEY, user_id BIGINT, payload CLOB, connected BOOLEAN DEFAULT FALSE, expires_at TIMESTAMP WITH TIME ZONE, FOREIGN KEY(user_id) REFERENCES users(id) ON DELETE CASCADE)")
        sql("CREATE TABLE mcp_oauth_used_refresh_tokens(token_hash VARCHAR(64) PRIMARY KEY, grant_id VARCHAR(43), FOREIGN KEY(grant_id) REFERENCES mcp_oauth_grants(id) ON DELETE CASCADE)")
        val persistence = McpOAuthPersistenceAdapter(db, JsonMapperProvider.mapper, Mockito.mock(ReactiveStringRedisTemplate::class.java))
        assertThat(persistence.emailCredential("user@example.com")).isEqualTo(McpEmailCredential(7, sha256("fixture-password")))
        assertThat(persistence.emailCredential("missing@example.com")).isNull()
        val store = object : McpOAuthStorePort by persistence {
            override suspend fun allowToken(idHash: String) = true
            override suspend fun allowEmail(emailHash: String, remoteHash: String) = true
            override suspend fun allowStart(remoteHash: String) = true
        }
        var code = ""
        val mail = object : EmailVerificationSenderPort {
            override suspend fun send(email: String, codeValue: String, ttl: Duration) { code = codeValue }
        }
        val issuer = "https://api.example.com"
        val redirect = "https://chatgpt.com/connector_platform_oauth_redirect"
        val verifier = "a".repeat(43)
        val service = McpOAuthService(store, mail, issuer, "client", redirect)
        val start = transaction.executeAndAwait { service.start(McpOAuthRequest("client", redirect, "state",
            McpOAuthService.challenge(verifier), "$issuer/api/v1/mcp", "learning:read offline_access", "code", "S256")) }!!
        transaction.executeAndAwait { service.sendCode(start.id, start.browserSecret, " User@Example.com ", "ip") }
        assertThat(code).matches("[0-9]{8}")
        assertThat(persistence.find(start.id)?.userId).isEqualTo(7L)
        transaction.executeAndAwait { service.verifyCode(start.id, start.browserSecret, code) }
        val location = transaction.executeAndAwait { service.consent(start.id, start.browserSecret, true) }!!
        val authorizationCode = URI(location).rawQuery.split('&').single { it.startsWith("code=") }.substringAfter('=').let { URLDecoder.decode(it, Charsets.UTF_8) }
        val parameters = mapOf("grant_type" to "authorization_code", "client_id" to "client", "redirect_uri" to redirect,
            "resource" to "$issuer/api/v1/mcp", "code" to authorizationCode, "code_verifier" to verifier)
        val results = coroutineScope {
            val first = async(Dispatchers.Default) { transaction.executeAndAwait { service.token(parameters) }!! }
            val second = async(Dispatchers.Default) { transaction.executeAndAwait { service.token(parameters) }!! }
            listOf(first.await(), second.await())
        }
        assertThat(results.count { it.tokens != null }).isEqualTo(1)
        assertThat(results.count { it.error == "invalid_grant" }).isEqualTo(1)
        val tokens = results.single { it.tokens != null }.tokens!!
        assertThat(service.authenticate(tokens.access_token)!!.userId).isEqualTo(7)
        assertThat(service.connections(7)).hasSize(1)
        val rotated = transaction.executeAndAwait { service.token(mapOf("grant_type" to "refresh_token", "client_id" to "client",
            "resource" to "$issuer/api/v1/mcp", "refresh_token" to tokens.refresh_token!!)) }!!.tokens!!
        assertThat(persistence.wasRefreshUsed(start.id, sha256(tokens.refresh_token!!))).isTrue()
        assertThat(service.authenticate(rotated.access_token)).isNotNull()
        transaction.executeAndAwait { service.disconnect(7, start.id) }
        assertThat(service.authenticate(tokens.access_token)).isNull()
        assertThat(service.authenticate(rotated.access_token)).isNull()
        assertThat(service.connections(7)).isEmpty()
        sql("DELETE FROM users WHERE id = 7")
        assertThat(persistence.find(start.id)).isNull()
    }

    @Test
    fun `social account lookup requires active exact provider subject instead of matching email`(): Unit = runBlocking {
        val db = DatabaseClient.create(ConnectionFactories.get("r2dbc:h2:mem:///social_${UUID.randomUUID()};DB_CLOSE_DELAY=-1"))
        db.sql("CREATE TABLE users(id BIGINT PRIMARY KEY, email VARCHAR(254), status VARCHAR(30), provider VARCHAR(30), provider_id VARCHAR(255))").fetch().rowsUpdated().awaitSingle()
        db.sql("INSERT INTO users VALUES(7, 'same@example.com', 'ACTIVE', 'GOOGLE', 'google-sub'), (8, 'same@example.com', 'ACTIVE', 'APPLE', 'apple-sub'), (9, 'other@example.com', 'WITHDRAWN', 'GOOGLE', 'withdrawn-sub')").fetch().rowsUpdated().awaitSingle()
        val persistence = McpOAuthPersistenceAdapter(db, JsonMapperProvider.mapper, Mockito.mock(ReactiveStringRedisTemplate::class.java))
        assertThat(persistence.socialAccount("GOOGLE", "google-sub")).isEqualTo(McpOAuthAccount(7, "same@example.com"))
        assertThat(persistence.socialAccount("APPLE", "apple-sub")).isEqualTo(McpOAuthAccount(8, "same@example.com"))
        assertThat(persistence.socialAccount("APPLE", "google-sub")).isNull()
        assertThat(persistence.socialAccount("GOOGLE", "same@example.com")).isNull()
        assertThat(persistence.socialAccount("GOOGLE", "withdrawn-sub")).isNull()
    }

    @Test
    fun `email codes prefer a single active email registration and reject unresolved addresses`(): Unit = runBlocking {
        val db = DatabaseClient.create(ConnectionFactories.get("r2dbc:h2:mem:///oauth_${UUID.randomUUID()};DB_CLOSE_DELAY=-1"))
        db.sql("CREATE TABLE users(id BIGINT PRIMARY KEY, email VARCHAR(254), status VARCHAR(30), provider VARCHAR(30))").fetch().rowsUpdated().awaitSingle()
        db.sql(
            """
            INSERT INTO users(id, email, status, provider) VALUES
              (1, 'same@example.com', 'ACTIVE', 'GOOGLE'),
              (2, 'same@example.com', 'ACTIVE', 'APPLE'),
              (3, 'Same@example.com', 'ACTIVE', 'EMAIL'),
              (4, 'old@example.com', 'WITHDRAWN', 'APPLE'),
              (5, 'social@example.com', 'ACTIVE', 'APPLE'),
              (6, 'social@example.com', 'WITHDRAWN', 'EMAIL'),
              (7, 'multiple@example.com', 'ACTIVE', 'GOOGLE'),
              (8, 'multiple@example.com', 'ACTIVE', 'APPLE'),
              (9, 'duplicate@example.com', 'ACTIVE', 'EMAIL'),
              (10, 'duplicate@example.com', 'ACTIVE', 'EMAIL'),
              (11, 'duplicate@example.com', 'ACTIVE', 'GOOGLE'),
              (12, 'email@example.com', 'ACTIVE', 'EMAIL')
            """.trimIndent()
        ).fetch().rowsUpdated().awaitSingle()
        val adapter = McpOAuthPersistenceAdapter(db, JsonMapperProvider.mapper, Mockito.mock(ReactiveStringRedisTemplate::class.java))
        assertThat(adapter.emailCodeUserId("same@example.com")).isEqualTo(3L)
        assertThat(adapter.emailCodeUserId("email@example.com")).isEqualTo(12L)
        assertThat(adapter.emailCodeUserId("social@example.com")).isEqualTo(5L)
        assertThat(adapter.emailCodeUserId("multiple@example.com")).isNull()
        assertThat(adapter.emailCodeUserId("duplicate@example.com")).isNull()
        assertThat(adapter.emailCodeUserId("old@example.com")).isNull()
        assertThat(adapter.emailCodeUserId("missing@example.com")).isNull()
        assertThat(adapter.activeUser(4)).isFalse()
    }
}
