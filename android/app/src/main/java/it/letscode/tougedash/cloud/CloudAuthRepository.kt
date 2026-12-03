package it.letscode.tougedash.cloud

import android.content.Context
import android.net.Uri
import androidx.security.crypto.EncryptedSharedPreferences
import androidx.security.crypto.MasterKey
import it.letscode.tougedash.BuildConfig
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.launch
import kotlinx.serialization.Serializable
import kotlinx.serialization.decodeFromString
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.put
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import java.time.Instant
import java.util.UUID

@Serializable data class CloudAccount(val id: String, val email: String, val displayName: String)
@Serializable data class CloudAuthSession(
    val accessToken: String,
    val accessTokenExpiresAt: String,
    val refreshToken: String,
    val account: CloudAccount,
    val refreshRequestId: String? = null
)

class CloudAuthRepository internal constructor(
    private val context: Context,
    private val json: Json,
    private val apiBaseUrl: String = BuildConfig.API_BASE_URL,
    private val preferencesName: String = "touge-cloud"
) {
    private val client = OkHttpClient.Builder().retryOnConnectionFailure(true).build()
    private val refreshMutex = Mutex()
    private val sessionLock = Any()
    private val preferences by lazy {
        val key = MasterKey.Builder(context).setKeyScheme(MasterKey.KeyScheme.AES256_GCM).build()
        EncryptedSharedPreferences.create(context, preferencesName, key, EncryptedSharedPreferences.PrefKeyEncryptionScheme.AES256_SIV, EncryptedSharedPreferences.PrefValueEncryptionScheme.AES256_GCM)
    }
    private val mutableSession = MutableStateFlow(load())
    val session = mutableSession.asStateFlow()
    private val mutableWorking = MutableStateFlow(false)
    val working = mutableWorking.asStateFlow()
    private val mutableError = MutableStateFlow<String?>(null)
    val error = mutableError.asStateFlow()
    val isAuthenticated get() = mutableSession.value != null

    suspend fun login(email: String, password: String, captchaToken: String) = authenticate("/api/v1/auth/login", buildJsonObject { put("email", email.trim()); put("password", password); put("captchaToken", captchaToken) })
    suspend fun register(email: String, password: String, displayName: String, captchaToken: String) = authenticate("/api/v1/auth/register", buildJsonObject { put("email", email.trim()); put("password", password); put("displayName", displayName.trim()); put("captchaToken", captchaToken) })
    suspend fun social(provider: String, token: String) = authenticate("/api/v1/auth/social", buildJsonObject {
        put("provider", provider)
        put("token", token)
    })
    suspend fun exchangeHandoff(code: String) = authenticate("/api/v1/auth/mobile-handoff/exchange", buildJsonObject { put("code", code) })

    fun handleUri(uri: Uri?) {
        if (uri?.scheme != "tougedash" || uri.host != "auth") return
        val code: String = uri.getQueryParameter("code") ?: return
        CoroutineScope(Dispatchers.Main).launch { runCatching { exchangeHandoff(code) }.onFailure { mutableError.value = it.message } }
    }

    suspend fun logout() {
        val current = synchronized(sessionLock) {
            mutableSession.value.also { clear() }
        }
        if (current != null) runCatching {
            withContext(Dispatchers.IO) {
                execute("/api/v1/auth/logout", "POST", buildJsonObject { put("refreshToken", current.refreshToken) },
                    null, current.refreshRequestId)
            }
        }
    }

    suspend fun deleteAccount(): Boolean {
        if (mutableSession.value == null) return true
        mutableWorking.value = true
        mutableError.value = null
        return runCatching {
            request("/api/v1/me", "DELETE")
            clear()
            true
        }.onFailure { mutableError.value = it.message }
            .getOrDefault(false)
            .also { mutableWorking.value = false }
    }

    suspend fun request(path: String, method: String = "GET", body: JsonElement? = null, authorized: Boolean = true): JsonElement = withContext(Dispatchers.IO) {
        val original = if (authorized) mutableSession.value ?: error("Session expired") else null
        val current = original?.let { session ->
            val expiresAt = runCatching { Instant.parse(session.accessTokenExpiresAt) }.getOrNull()
            if (expiresAt != null && expiresAt.isAfter(Instant.now().plusSeconds(30))) session else refresh(session)
        }
        var response = execute(path, method, body, current?.accessToken)
        if (current != null && current == original && response.first == 401) {
            val refreshed = refresh(current)
            response = execute(path, method, body, refreshed.accessToken)
        }
        if (response.first !in 200..299) throw responseError(response)
        if (response.second.isBlank()) buildJsonObject { } else json.parseToJsonElement(response.second)
    }

    fun clearError() { mutableError.value = null }
    fun reportError(message: String) { mutableError.value = message }

    private suspend fun authenticate(path: String, body: JsonElement): Boolean {
        mutableWorking.value = true; mutableError.value = null
        return runCatching {
            val value = request(path, "POST", body, authorized = false)
            val authenticated = json.decodeFromString<CloudAuthSession>(value.toString())
            accept(authenticated); true
        }.onFailure { mutableError.value = it.message }.getOrDefault(false).also { mutableWorking.value = false }
    }

    private suspend fun refresh(original: CloudAuthSession): CloudAuthSession = refreshMutex.withLock {
        val current = synchronized(sessionLock) {
            val latest = mutableSession.value ?: error("Session expired")
            if (latest.account.id != original.account.id) error("Session changed")
            if (latest.refreshToken != original.refreshToken || latest.accessToken != original.accessToken) return@withLock latest
            if (latest.refreshRequestId != null) latest
            else latest.copy(refreshRequestId = UUID.randomUUID().toString()).also { accept(it, durable = true) }
        }
        val token = current.refreshToken
        val response = execute("/api/v1/auth/refresh", "POST", buildJsonObject { put("refreshToken", token) },
            null, current.refreshRequestId)
        if (response.first !in 200..299) {
            val failure = responseError(response)
            if (failure.status == 401 && failure.code in setOf("invalid_refresh_token", "account_disabled")) {
                synchronized(sessionLock) {
                    if (mutableSession.value == current) clear()
                }
            }
            throw failure
        }
        val refreshed = json.decodeFromString<CloudAuthSession>(response.second)
        check(refreshed.account.id == current.account.id) { "Invalid session response" }
        synchronized(sessionLock) {
            if (mutableSession.value != current) error("Session changed")
            accept(refreshed)
        }
        refreshed
    }

    private fun responseError(response: Pair<Int, String>): CloudRequestError {
        val (status, body) = response
        val payload = runCatching { json.parseToJsonElement(body).jsonObject }.getOrNull()
        fun field(name: String) = runCatching { payload?.get(name)?.jsonPrimitive?.content }.getOrNull()
        return CloudRequestError(status, field("code"), field("message") ?: "Server error $status")
    }

    private fun execute(path: String, method: String, body: JsonElement?, token: String?, requestId: String? = null): Pair<Int, String> {
        val payload = body?.toString()?.toRequestBody("application/json".toMediaType())
        val request = Request.Builder().url(apiBaseUrl.trimEnd('/') + path)
            .method(method, if (method == "GET" || method == "DELETE" && body == null) null else payload ?: ByteArray(0).toRequestBody())
            .header("Accept", "application/json")
            .apply {
                if (token != null) header("Authorization", "Bearer $token")
                if (requestId != null) header("Idempotency-Key", requestId)
            }
            .build()
        return client.newCall(request).execute().use { it.code to (it.body?.string().orEmpty()) }
    }

    private fun accept(value: CloudAuthSession, durable: Boolean = false) = synchronized(sessionLock) {
        val edit = preferences.edit().putString(SESSION, json.encodeToString(value))
        if (durable) check(edit.commit()) { "Could not save refresh attempt" } else edit.apply()
        mutableSession.value = value
    }
    private fun load(): CloudAuthSession? = runCatching {
        val raw = preferences.getString(SESSION, null) ?: return@runCatching null
        json.decodeFromString<CloudAuthSession>(raw)
    }.getOrNull()
    private fun clear() = synchronized(sessionLock) {
        preferences.edit().remove(SESSION).apply()
        mutableSession.value = null
    }

    private class CloudRequestError(val status: Int, val code: String?, message: String) : IllegalStateException(message)

    private fun error(message: String): Nothing { throw IllegalStateException(message) }
    companion object { private const val SESSION = "session" }
}
