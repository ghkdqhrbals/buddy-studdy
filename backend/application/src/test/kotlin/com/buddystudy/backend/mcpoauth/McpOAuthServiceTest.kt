package com.buddystudy.backend.mcpoauth

import com.buddystudy.backend.auth.application.port.outbound.EmailVerificationSenderPort
import kotlinx.coroutines.runBlocking
import org.assertj.core.api.Assertions.assertThat
import org.assertj.core.api.Assertions.assertThatThrownBy
import org.junit.jupiter.api.Test
import java.net.URI
import java.net.URLDecoder
import java.time.Duration
import java.time.Instant

class McpOAuthServiceTest {
    private val store = MemoryStore()
    private var sentCode = ""
    private var sends = 0
    private val mail = object : EmailVerificationSenderPort {
        override suspend fun send(email: String, code: String, ttl: Duration) { sentCode = code; sends++ }
    }
    private val issuer = "https://api.example.com"
    private val redirect = "https://chatgpt.com/connector_platform_oauth_redirect"
    private val service = McpOAuthService(store, mail, issuer, "client", redirect)
    private val verifier = "v".repeat(43)
    private class SocialIdentity : McpOAuthSocialIdentityPort {
        var state = ""; var nonce = ""; var subject = "existing-user"; var valid = true
        override fun providers() = setOf("apple", "google")
        override fun authorize(provider: String, state: String, nonce: String): String {
            this.state = state; this.nonce = nonce
            return "https://provider.example/authorize"
        }
        override suspend fun verify(provider: String, code: String, idToken: String) =
            if (valid) McpOAuthSocialIdentity(subject, nonce) else null
    }

    @Test
    fun `social login uses existing provider identity and requires original browser before consent`(): Unit = runBlocking {
        for (provider in listOf("apple", "google")) {
            val identity = SocialIdentity()
            val social = McpOAuthService(store, mail, issuer, "client", redirect, identity)
            val start = social.start(request())
            assertThat(runCatching { social.startSocial(start.id, "wrong-browser", provider) }.isFailure).isTrue()
            assertThat(social.startSocial(start.id, start.browserSecret, provider)).startsWith("https://provider.example")
            val saved = store.rows[start.id]!!
            assertThat(saved.socialStateHash).isNotEqualTo(identity.state)
            assertThat(saved.socialNonceHash).isNotEqualTo(identity.nonce)
            val destination = social.socialCallback(provider, identity.state, "code", "id-token", "")
            assertThat(destination).startsWith("/oauth/connect.html?id=${start.id}&login_result=")
            val result = query(destination)["login_result"]!!
            assertThat(store.rows[start.id]!!.socialResultHash).isNotEqualTo(result)
            assertThat(social.loginState(start.id, start.browserSecret).verified).isFalse()
            assertThat(social.loginState(start.id, start.browserSecret, "wrong-result").verified).isFalse()
            assertThat(runCatching { social.consent(start.id, start.browserSecret, true) }.isFailure).isTrue()
            assertThat(runCatching { social.loginState(start.id, "another-browser", result) }.isFailure).isTrue()
            assertThat(social.loginState(start.id, start.browserSecret, result)).isEqualTo(McpOAuthLoginState(true, "user@example.com", false))
            assertThat(runCatching { social.socialCallback(provider, identity.state, "code", "id-token", "") }.isFailure).isTrue()
            val code = query(social.consent(start.id, start.browserSecret, true))["code"]!!
            assertThat(social.authenticate(social.token(exchange(code)).tokens!!.access_token)?.userId).isEqualTo(7)
        }
        assertThat(sends).isZero()
    }

    @Test
    fun `social state provider nonce failure and unknown identity cannot authenticate`(): Unit = runBlocking {
        val identity = SocialIdentity()
        val social = McpOAuthService(store, mail, issuer, "client", redirect, identity)
        val start = social.start(request())
        social.startSocial(start.id, start.browserSecret, "google")
        assertThat(runCatching { social.socialCallback("apple", identity.state, "code", "token", "") }.isFailure).isTrue()
        assertThat(runCatching { social.socialCallback("google", "bad-state", "code", "token", "") }.isFailure).isTrue()
        for (failure in listOf("nonce", "unknown", "signature", "cancelled")) {
            identity.valid = true; identity.subject = "existing-user"
            social.startSocial(start.id, start.browserSecret, "google")
            when (failure) {
                "nonce" -> identity.nonce = "wrong-nonce"
                "unknown" -> identity.subject = "other-provider-subject-with-same-email"
                "signature" -> identity.valid = false
            }
            assertThat(social.socialCallback("google", identity.state, "code", "token", if (failure == "cancelled") "access_denied" else ""))
                .endsWith("login_error=1")
            assertThat(social.loginState(start.id, start.browserSecret).verified).isFalse()
            assertThat(store.rows[start.id]!!.userId).isNull()
            assertThat(runCatching { social.socialCallback("google", identity.state, "code", "token", "") }.isFailure).isTrue()
        }
    }

    @Test
    fun `social management login cannot authorize client and unavailable providers fail closed`(): Unit = runBlocking {
        val identity = SocialIdentity()
        val social = McpOAuthService(store, mail, issuer, "client", redirect, identity)
        val start = social.startManagement("ip")
        social.startSocial(start.id, start.browserSecret, "apple")
        val destination = social.socialCallback("apple", identity.state, "code", "token", "")
        assertThat(destination).contains("manage=1")
        assertThat(social.loginState(start.id, start.browserSecret, query(destination)["login_result"]!!)).isEqualTo(McpOAuthLoginState(true, "user@example.com", true))
        assertThat(runCatching { social.consent(start.id, start.browserSecret, true) }.isFailure).isTrue()
        val disabled = service.start(request())
        assertThat(service.loginProviders()).isEmpty()
        assertThat(runCatching { service.startSocial(disabled.id, disabled.browserSecret, "google") }.isFailure).isTrue()
    }

    private fun request() = McpOAuthRequest("client", redirect, "opaque-state", McpOAuthService.challenge(verifier),
        "$issuer/api/v1/mcp", "learning:read offline_access", "code", "S256")

    @Test
    fun `browser policy identity requires verification active owner and matching secret`(): Unit = runBlocking {
        val start = service.start(request())
        assertThat(runCatching { service.verifiedBrowserPrincipal(start.id, start.browserSecret) }.isFailure).isTrue()
        service.sendCode(start.id, start.browserSecret, "user@example.com", "ip")
        service.verifyCode(start.id, start.browserSecret, sentCode)
        assertThat(service.verifiedBrowserPrincipal(start.id, start.browserSecret).userId).isEqualTo(7)
        assertThat(runCatching { service.verifiedBrowserPrincipal(start.id, "wrong") }.isFailure).isTrue()
        store.active = false
        assertThat(runCatching { service.verifiedBrowserPrincipal(start.id, start.browserSecret) }.isFailure).isTrue()
        store.active = true
        service.consent(start.id, start.browserSecret, true)
        assertThat(runCatching { service.verifiedBrowserPrincipal(start.id, start.browserSecret) }.isFailure).isTrue()
    }

    @Test
    fun `password login verifies an existing active email identity but never bypasses consent`(): Unit = runBlocking {
        val start = service.start(request())
        assertThat(runCatching { service.passwordLogin(start.id, "wrong", "user@example.com", "fixture-password", "ip") }.isFailure).isTrue()
        assertThat(service.passwordLogin(start.id, start.browserSecret, "user@example.com", "wrong", "ip")).isFalse()
        assertThat(runCatching { service.consent(start.id, start.browserSecret, true) }.isFailure).isTrue()
        assertThat(service.passwordLogin(start.id, start.browserSecret, "USER@example.com", "fixture-password", "ip")).isTrue()
        assertThat(store.rows[start.id]!!.accessHash).isNull()
        assertThat(service.passwordLogin(start.id, start.browserSecret, "user@example.com", "fixture-password", "ip")).isFalse()
        val code = query(service.consent(start.id, start.browserSecret, true))["code"]!!
        assertThat(service.authenticate(service.token(exchange(code)).tokens!!.access_token)!!.userId).isEqualTo(7)
        assertThat(sends).isZero()
    }

    @Test
    fun `successful reconnects leave the failed password allowance available and failures span grants`(): Unit = runBlocking {
        repeat(6) {
            val start = service.start(request())
            assertThat(service.passwordLogin(start.id, start.browserSecret, "user@example.com", "fixture-password", "ip")).isTrue()
        }
        assertThat(store.passwordFailures).isEmpty()
        assertThat(sends).isZero()
        val start = service.start(request())
        repeat(5) { assertThat(service.passwordLogin(start.id, start.browserSecret, "user@example.com", "wrong", "ip")).isFalse() }
        for (grant in listOf(start, service.start(request()))) {
            val result = runCatching { service.passwordLogin(grant.id, grant.browserSecret, "user@example.com", "fixture-password", "ip") }
            assertThat(result.exceptionOrNull()).isInstanceOf(McpOAuthLoginThrottled::class.java)
            assertThat(store.rows[grant.id]!!.verified).isFalse()
        }
    }

    @Test
    fun `the network limit also applies to correct passwords`(): Unit = runBlocking {
        val start = service.start(request())
        store.allowed = false
        val result = runCatching { service.passwordLogin(start.id, start.browserSecret, "user@example.com", "fixture-password", "ip") }
        assertThat(result.exceptionOrNull()).isInstanceOf(McpOAuthLoginThrottled::class.java)
        assertThat(store.rows[start.id]!!.verified).isFalse()
    }

    @Test
    fun `password login cannot create unknown identities or authenticate inactive owners`(): Unit = runBlocking {
        val inactive = service.start(request())
        store.active = false
        assertThat(service.passwordLogin(inactive.id, inactive.browserSecret, "user@example.com", "fixture-password", "ip")).isFalse()
        store.active = true; store.emailUser = null
        assertThat(service.passwordLogin(inactive.id, inactive.browserSecret, "missing@example.com", "fixture-password", "ip")).isFalse()
        assertThat(store.rows[inactive.id]!!.userId).isNull()
    }

    @Test
    fun `management consent grants exact requested scopes and refresh cannot widen old consent`(): Unit = runBlocking {
        val scopes = "learning:read learning:write learning:delete offline_access"
        val start = service.start(request().copy(scope = scopes))
        assertThat(service.browserSession(start.id, start.browserSecret).scopes).containsExactlyInAnyOrderElementsOf(scopes.split(' '))
        assertThat(runCatching { service.browserSession(start.id, "wrong") }.isFailure).isTrue()
        service.sendCode(start.id, start.browserSecret, "user@example.com", "ip")
        service.verifyCode(start.id, start.browserSecret, sentCode)
        val code = query(service.consent(start.id, start.browserSecret, true))["code"]!!
        val tokens = service.token(exchange(code)).tokens!!
        assertThat(service.authenticate(tokens.access_token)!!.oauthScopes).contains("learning:write", "learning:delete")
        assertThat(store.rows[start.id]!!.consentVersion).isEqualTo("learning-manage-2026-10-21")
        val (_, readCode) = authorize()
        val read = service.token(exchange(readCode)).tokens!!
        val expanded = service.token(mapOf("grant_type" to "refresh_token", "client_id" to "client", "resource" to "$issuer/api/v1/mcp", "refresh_token" to read.refresh_token!!, "scope" to scopes))
        assertThat(expanded.error).isNotNull()
        assertThat(service.authenticate(read.access_token)!!.oauthScopes).doesNotContain("learning:write", "learning:delete")
    }

    @Test
    fun `profile scope requires fresh consent and cannot be added by refresh`(): Unit = runBlocking {
        val scopes = "learning:read profile:read offline_access"
        val start = service.start(request().copy(scope = scopes))
        service.sendCode(start.id, start.browserSecret, "user@example.com", "ip")
        service.verifyCode(start.id, start.browserSecret, sentCode)
        val code = query(service.consent(start.id, start.browserSecret, true))["code"]!!
        val tokens = service.token(exchange(code)).tokens!!
        assertThat(store.rows[start.id]!!.consentVersion).isEqualTo("learning-profile-manage-2026-10-31")
        assertThat(service.authenticate(tokens.access_token)!!.oauthScopes).contains("profile:read")
        val (_, oldCode) = authorize()
        val old = service.token(exchange(oldCode)).tokens!!
        val expanded = service.token(mapOf("grant_type" to "refresh_token", "client_id" to "client",
            "resource" to "$issuer/api/v1/mcp", "refresh_token" to old.refresh_token!!, "scope" to scopes))
        assertThat(expanded.error).isEqualTo("invalid_scope")
        assertThat(service.authenticate(old.access_token)!!.oauthScopes).doesNotContain("profile:read")
    }

    @Test
    fun `login consent and code exchange issue owner-scoped independent tokens`(): Unit = runBlocking {
        val start = service.start(request())
        assertThat(service.sendCode(start.id, start.browserSecret, "USER@example.com", "ip")).isTrue()
        assertThat(sentCode).matches("[0-9]{8}")
        assertThat(store.rows[start.id]!!.emailCodeHash).doesNotContain(sentCode)
        assertThat(service.verifyCode(start.id, start.browserSecret, sentCode)).isTrue()
        val location = service.consent(start.id, start.browserSecret, true)
        assertThat(query(location)["state"]).isEqualTo("opaque-state")
        assertThat(query(location)["iss"]).isEqualTo(issuer)
        val code = query(location)["code"]!!
        val tokens = service.token(exchange(code)).tokens!!
        assertThat(tokens.access_token).startsWith("bs_mcp_a.")
        val principal = service.authenticate(tokens.access_token)!!
        assertThat(principal.userId).isEqualTo(7)
        assertThat(principal.oauthScopes).contains("learning:read")
        assertThat(principal.deviceId).startsWith("mcp:")
        assertThat(store.rows[start.id]!!.accessHash).doesNotContain(tokens.access_token)
        assertThat(store.rows[start.id]!!.consentVersion).isEqualTo("learning-read-2026-10-20")
        assertThat(service.token(exchange(code)).error).isEqualTo("invalid_grant")
    }

    @Test
    fun `rejects unregistered clients redirects targets scopes and insecure PKCE`(): Unit = runBlocking {
        for (bad in listOf(request().copy(clientId = "other"), request().copy(redirectUri = "https://attacker.example"),
            request().copy(redirectUri = "$redirect/extra"), request().copy(resource = "https://other.example"),
            request().copy(scope = "learning:read study:delete"), request().copy(challengeMethod = "plain"), request().copy(challenge = "bad"))) {
            assertThat(runCatching { service.start(bad) }.isFailure).isTrue()
        }
        assertThat(store.rows).isEmpty()
    }

    @Test
    fun `wrong verifier client audience and redirect never consume a valid code`(): Unit = runBlocking {
        val (_, code) = authorize()
        for ((key, value) in mapOf("code_verifier" to "x".repeat(43), "client_id" to "other", "resource" to issuer,
            "redirect_uri" to "https://other.example")) {
            assertThat(service.token(exchange(code) + (key to value)).error).isNotNull()
        }
        assertThat(service.token(exchange(code)).tokens).isNotNull()
    }

    @Test
    fun `browser cookie and verified identity are required before consent`(): Unit = runBlocking {
        val start = service.start(request())
        assertThat(runCatching { service.sendCode(start.id, "wrong", "user@example.com", "ip") }.isFailure).isTrue()
        assertThat(runCatching { service.consent(start.id, start.browserSecret, true) }.isFailure).isTrue()
        assertThat(sends).isZero()
        service.sendCode(start.id, start.browserSecret, "user@example.com", "ip")
        repeat(5) { assertThat(service.verifyCode(start.id, start.browserSecret, "wrong")).isFalse() }
        assertThat(service.verifyCode(start.id, start.browserSecret, sentCode)).isFalse()
    }

    @Test
    fun `unknown and ambiguous email cannot authenticate or create an account`(): Unit = runBlocking {
        store.emailUser = null
        val start = service.start(request())
        assertThat(service.sendCode(start.id, start.browserSecret, "unknown@example.com", "ip")).isTrue()
        assertThat(sends).isZero()
        assertThat(service.verifyCode(start.id, start.browserSecret, "00000000")).isFalse()
    }

    @Test
    fun `refresh rotates tokens and replay revokes the connection`(): Unit = runBlocking {
        val (_, code) = authorize()
        val first = service.token(exchange(code)).tokens!!
        val refresh = mapOf("grant_type" to "refresh_token", "client_id" to "client", "resource" to "$issuer/api/v1/mcp", "refresh_token" to first.refresh_token!!, "scope" to "offline_access learning:read")
        val next = service.token(refresh).tokens!!
        assertThat(next.refresh_token).isNotEqualTo(first.refresh_token)
        assertThat(service.authenticate(first.access_token)).isNull()
        assertThat(service.authenticate(next.access_token)).isNotNull()
        assertThat(service.token(refresh).error).isEqualTo("invalid_grant")
        assertThat(service.authenticate(next.access_token)).isNull()
    }

    @Test
    fun `revocation withdrawal and expiration stop access and foreign users cannot disconnect`(): Unit = runBlocking {
        val (start, code) = authorize()
        val tokens = service.token(exchange(code)).tokens!!
        service.disconnect(99, start.id)
        assertThat(service.authenticate(tokens.access_token)).isNotNull()
        store.active = false
        assertThat(service.authenticate(tokens.access_token)).isNull()
        store.active = true
        store.rows[start.id] = store.rows[start.id]!!.copy(accessExpiresAt = Instant.now().minusSeconds(1))
        assertThat(service.authenticate(tokens.access_token)).isNull()
        service.revoke(tokens.refresh_token!!, "client")
        assertThat(service.connections(7)).isEmpty()
    }

    @Test
    fun `deny and expired code do not grant access`(): Unit = runBlocking {
        val start = service.start(request())
        service.sendCode(start.id, start.browserSecret, "user@example.com", "ip")
        service.verifyCode(start.id, start.browserSecret, sentCode)
        val denial = service.consent(start.id, start.browserSecret, false)
        assertThat(query(denial)["error"]).isEqualTo("access_denied")
        assertThat(query(denial)["iss"]).isEqualTo(issuer)
        val (next, code) = authorize()
        store.rows[next.id] = store.rows[next.id]!!.copy(codeExpiresAt = Instant.now().minusSeconds(1))
        assertThat(service.token(exchange(code)).error).isEqualTo("invalid_grant")
    }

    @Test
    fun `rate limits prevent email and authorization abuse`(): Unit = runBlocking {
        store.allowed = false
        assertThat(runCatching { service.start(request()) }.isFailure).isTrue()
        store.allowed = true
        val start = service.start(request())
        store.allowed = false
        assertThat(service.sendCode(start.id, start.browserSecret, "user@example.com", "ip")).isFalse()
        assertThat(sends).isZero()
    }

    @Test
    fun `management login can revoke owned connections but cannot authorize a client`(): Unit = runBlocking {
        val (_, code) = authorize()
        val tokens = service.token(exchange(code)).tokens!!
        val manage = service.startManagement("ip")
        service.sendCode(manage.id, manage.browserSecret, "user@example.com", "ip")
        service.verifyCode(manage.id, manage.browserSecret, sentCode)
        val connection = service.browserConnections(manage.id, manage.browserSecret).single()
        assertThat(runCatching { service.consent(manage.id, manage.browserSecret, true) }.isFailure).isTrue()
        service.browserDisconnect(manage.id, manage.browserSecret, connection.id)
        assertThat(service.authenticate(tokens.access_token)).isNull()
    }

    @Test
    fun `access without offline scope cannot refresh and never exceeds fifteen minutes`(): Unit = runBlocking {
        val start = service.start(request().copy(scope = "learning:read"))
        service.sendCode(start.id, start.browserSecret, "user@example.com", "ip")
        service.verifyCode(start.id, start.browserSecret, sentCode)
        val code = query(service.consent(start.id, start.browserSecret, true))["code"]!!
        val tokens = service.token(exchange(code)).tokens!!
        assertThat(tokens.refresh_token).isNull()
        assertThat(tokens.scope).isEqualTo("learning:read")
        assertThat(tokens.expires_in).isLessThanOrEqualTo(900)
    }

    @Test
    fun `changing account creates a fresh login without inheriting the verified identity`(): Unit = runBlocking {
        val first = service.start(request())
        service.sendCode(first.id, first.browserSecret, "user@example.com", "ip")
        service.verifyCode(first.id, first.browserSecret, sentCode)
        val next = service.restart(first.id, first.browserSecret, "ip")
        assertThat(next.id).isNotEqualTo(first.id)
        assertThat(store.rows[next.id]!!.verified).isFalse()
        assertThat(store.rows[next.id]!!.userId).isNull()
        assertThat(store.rows[first.id]!!.revoked).isTrue()
        assertThat(store.rows[next.id]!!.challenge).isEqualTo(request().challenge)
        assertThat(store.rows[next.id]!!.state).isEqualTo(request().state)
        assertThat(runCatching { service.consent(next.id, next.browserSecret, true) }.isFailure).isTrue()
    }

    @Test
    fun `Codex metadata client keeps its own callback identity permissions refresh and revocation`(): Unit = runBlocking {
        val codex = "https://chatgpt.com/oauth/codex/client.json"
        val callback = "http://127.0.0.1:53473/callback"
        val scopes = "learning:read learning:write offline_access"
        val first = service.start(request().copy(clientId = codex, redirectUri = callback, scope = scopes))
        val start = service.restart(first.id, first.browserSecret, "ip")
        val session = service.browserSession(start.id, start.browserSecret)
        assertThat(session.clientName).isEqualTo("Codex")
        assertThat(session.scopes).containsExactlyInAnyOrderElementsOf(scopes.split(' '))
        check(service.passwordLogin(start.id, start.browserSecret, "user@example.com", "fixture-password", "ip"))
        val destination = service.consent(start.id, start.browserSecret, true)
        assertThat(destination.substringBefore('?')).isEqualTo(callback)
        assertThat(query(destination)).containsEntry("iss", issuer).containsEntry("state", request().state)
        assertThat(store.rows[start.id]!!.consentVersion).isEqualTo("codex-learning-2026-12-24")
        val code = query(destination).getValue("code")
        val redemption = exchange(code) + mapOf("client_id" to codex, "redirect_uri" to callback)
        for (change in listOf(
            "client_id" to "client", "client_id" to McpOAuthClients.CHATGPT,
            "redirect_uri" to "http://127.0.0.1:53474/callback",
            "code_verifier" to "a".repeat(43), "resource" to "https://other.example/mcp"
        )) assertThat(service.token(redemption + change).tokens).isNull()
        val tokens = service.token(redemption).tokens!!
        assertThat(service.token(redemption).tokens).isNull()
        assertThat(service.authenticate(tokens.access_token)!!.oauthScopes).containsExactlyInAnyOrderElementsOf(session.scopes)
        val connection = service.connections(7).single()
        assertThat(connection.clientName).isEqualTo("Codex")
        assertThat(connection.clientId).isEqualTo(codex)
        val refresh = mapOf("client_id" to codex, "refresh_token" to tokens.refresh_token!!,
            "resource" to service.resource, "grant_type" to "refresh_token")
        assertThat(service.token(refresh + ("client_id" to "client")).tokens).isNull()
        assertThat(service.token(refresh + ("scope" to "$scopes learning:delete")).tokens).isNull()
        val replacement = service.token(refresh).tokens!!
        assertThat(service.authenticate(tokens.access_token)).isNull()
        service.revoke(replacement.access_token, "client")
        assertThat(service.authenticate(replacement.access_token)).isNotNull()
        service.revoke(replacement.access_token, codex)
        assertThat(service.authenticate(replacement.access_token)).isNull()
    }

    @Test
    fun `only pinned public clients may use their own exact callbacks`(): Unit = runBlocking {
        val codex = McpOAuthClients.CODEX
        val callback = "http://127.0.0.1:54218/callback"
        for (bad in listOf(redirect, "http://localhost/callback", "http://127.0.0.1:0/callback",
            "http://localhost:80/callback", "http://127.0.0.1:65536/callback", "http://localhost:05432/callback",
            "https://localhost:1234/callback", "http://localhost.example:1234/callback",
            "http://127.0.0.1@other.example:4321/callback", "http://127.0.0.2:5432/callback",
            "http://localhost:2222/other", "$callback?x=1", "$callback#fragment", "$callback/")) {
            assertThat(runCatching { service.start(request().copy(clientId = codex, redirectUri = bad)) }.isFailure).isTrue()
        }
        for (wrong in listOf("client", McpOAuthClients.CHATGPT, "$codex?client=1", "https://other.example/client.json"))
            assertThat(runCatching { service.start(request().copy(clientId = wrong, redirectUri = callback)) }.isFailure).isTrue()
        assertThat(store.rows).isEmpty()
        val web = service.start(request().copy(clientId = McpOAuthClients.CHATGPT))
        assertThat(service.browserSession(web.id, web.browserSecret).clientName).isEqualTo("ChatGPT")
        val local = service.start(request().copy(clientId = codex, redirectUri = "http://localhost:65535/callback"))
        check(service.passwordLogin(local.id, local.browserSecret, "user@example.com", "fixture-password", "ip"))
        val denied = service.consent(local.id, local.browserSecret, false)
        assertThat(query(denied)).containsEntry("error", "access_denied").doesNotContainKey("code")
        val (_, webCode) = authorize()
        assertThat(service.token(exchange(webCode) + ("client_id" to codex)).tokens).isNull()
        assertThat(service.token(exchange(webCode)).tokens).isNotNull()
    }

    private suspend fun authorize(): Pair<McpOAuthStart, String> {
        val start = service.start(request())
        service.sendCode(start.id, start.browserSecret, "user@example.com", "ip")
        check(service.verifyCode(start.id, start.browserSecret, sentCode))
        return start to query(service.consent(start.id, start.browserSecret, true))["code"]!!
    }
    private fun exchange(code: String) = mapOf("grant_type" to "authorization_code", "client_id" to "client", "resource" to "$issuer/api/v1/mcp",
        "redirect_uri" to redirect, "code" to code, "code_verifier" to verifier)
    private fun query(uri: String) = URI(uri).rawQuery.split('&').associate { field ->
        val parts = field.split('=', limit = 2); parts[0] to URLDecoder.decode(parts[1], Charsets.UTF_8)
    }
    private class MemoryStore : McpOAuthStorePort {
        override suspend fun socialAccount(provider: String, providerId: String) = if (active && providerId == "existing-user") McpOAuthAccount(7, "user@example.com") else null
        val rows = mutableMapOf<String, McpOAuthGrant>()
        var emailUser: Long? = 7; var active = true; var allowed = true
        override suspend fun insert(grant: McpOAuthGrant) { rows[grant.id] = grant }
        override suspend fun find(id: String, lock: Boolean) = rows[id]
        override suspend fun save(grant: McpOAuthGrant) { rows[grant.id] = grant }
        override suspend fun uniqueUserByEmail(email: String) = emailUser
        override suspend fun emailCredential(email: String) = if (emailUser != null) McpEmailCredential(emailUser!!, com.buddystudy.backend.auth.sha256("fixture-password")) else null
        override suspend fun activeUser(userId: Long) = active
        override suspend fun list(userId: Long) = rows.values.filter { it.userId == userId }
        val used = mutableSetOf<Pair<String, String>>()
        override suspend fun wasRefreshUsed(id: String, tokenHash: String) = (id to tokenHash) in used
        override suspend fun rememberRefresh(id: String, tokenHash: String) { used += id to tokenHash }
        override suspend fun allowToken(idHash: String) = allowed
        override suspend fun purgeExpired() = 0L
        override suspend fun allowEmail(emailHash: String, remoteHash: String) = allowed
        override suspend fun allowLoginFrom(remoteHash: String) = allowed
        val passwordFailures = mutableMapOf<String, Int>()
        override suspend fun allowPasswordResult(emailHash: String, matched: Boolean): Boolean {
            val failures = passwordFailures.getOrDefault(emailHash, 0)
            if (!matched) passwordFailures[emailHash] = failures + 1
            return failures < 5
        }
        override suspend fun allowStart(remoteHash: String) = allowed
    }
}
