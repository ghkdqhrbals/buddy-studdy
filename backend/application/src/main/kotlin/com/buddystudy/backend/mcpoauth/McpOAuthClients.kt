package com.buddystudy.backend.mcpoauth

import java.net.URI

/**
 * Pinned public client metadata. A client ID is never a URL for the backend to fetch.
 * The only varying part of the native callback is the local listener port (RFC 8252).
 */
internal class McpOAuthClients(private val configuredId: String, redirects: String) {
    private val webRedirects = redirects.split(',').map(String::trim).toSet()
    val managementRedirect: String get() = webRedirects.first()

    init {
        require(configuredId.isNotBlank() && configuredId != CODEX)
        require(webRedirects.all {
            val uri = URI(it)
            uri.scheme == "https" && uri.host != null && uri.rawUserInfo == null && uri.rawFragment == null
        })
    }

    fun known(id: String): Boolean = id == configuredId || id == CODEX || id == CHATGPT

    fun accepts(id: String, redirect: String): Boolean = when (id) {
        CODEX -> loopback.matchEntire(redirect)?.groupValues?.get(1)?.toIntOrNull()?.let { it in 1024..65535 } == true
        CHATGPT -> redirect == CHATGPT_CALLBACK && redirect in webRedirects
        configuredId -> redirect in webRedirects
        else -> false
    }

    fun name(id: String): String = if (id == CODEX) "Codex" else "ChatGPT"

    companion object {
        const val CODEX = "https://chatgpt.com/oauth/codex/client.json"
        const val CHATGPT = "https://chatgpt.com/oauth/client.json"
        private const val CHATGPT_CALLBACK = "https://chatgpt.com/connector_platform_oauth_redirect"
        private val loopback = Regex("""http://(?:127\.0\.0\.1|localhost):([1-9][0-9]{3,4})/callback""")
    }
}
